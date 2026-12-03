import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:unifiedpush/unifiedpush.dart';

import '../src/rust/api/client.dart' as rust;
import '../src/rust/api/notifications.dart';
import 'accounts.dart';
import 'notifications.dart';
import 'session.dart';
import 'settings.dart';

/// The app's ID towards the homeserver (its Android package name).
const pushAppId = 'chat.tessera.tessera';

/// Started by a push while the app wasn't running (see `main`).
const backgroundArg = '--unifiedpush-bg';

/// What the app needs from the UnifiedPush distributor (e.g. the ntfy app).
/// Each account is its own registration ("instance"). Tests replace it.
abstract class PushDistributor {
  Future<void> initialize({
    required void Function(String instance, String endpoint) onNewEndpoint,
    required void Function(String instance) onUnregistered,
    required void Function(String instance, Uint8List message) onMessage,
  });

  /// Picks the user's distributor (or the only one installed) and registers
  /// [instance]; `false` if none is installed.
  Future<bool> register(String instance);

  Future<void> unregister(String instance);

  /// Installed distributor apps (package names), and the one in use.
  Future<List<String>> installed();
  Future<String?> current();

  /// Makes [distributor] (from [installed]) the one to register with.
  Future<void> use(String distributor);
}

class UnifiedPushDistributor implements PushDistributor {
  @override
  Future<void> initialize({
    required void Function(String instance, String endpoint) onNewEndpoint,
    required void Function(String instance) onUnregistered,
    required void Function(String instance, Uint8List message) onMessage,
  }) async {
    await UnifiedPush.initialize(
      onNewEndpoint: (endpoint, instance) =>
          onNewEndpoint(instance, endpoint.url),
      onUnregistered: onUnregistered,
      onMessage: (message, instance) => onMessage(instance, message.content),
      onRegistrationFailed: (reason, instance) =>
          debugPrint('push registration failed ($instance): $reason'),
    );
  }

  @override
  Future<bool> register(String instance) async {
    if (!await UnifiedPush.tryUseCurrentOrDefaultDistributor()) {
      final installed = await UnifiedPush.getDistributors();
      if (installed.isEmpty) return false;
      // Prefer ntfy when several are installed.
      await UnifiedPush.saveDistributor(
        installed.firstWhere(
          (d) => d.contains('ntfy'),
          orElse: () => installed.first,
        ),
      );
    }
    await UnifiedPush.register(instance: instance);
    return true;
  }

  @override
  Future<void> unregister(String instance) => UnifiedPush.unregister(instance);

  @override
  Future<List<String>> installed() => UnifiedPush.getDistributors();

  @override
  Future<String?> current() => UnifiedPush.getDistributor();

  @override
  Future<void> use(String distributor) =>
      UnifiedPush.saveDistributor(distributor);
}

/// Push notifications on Android through UnifiedPush: gets an endpoint per
/// account from the distributor, has each homeserver push there, and shows
/// what arrives, also when the app isn't running.
class PushService {
  PushService(
    this._accounts, {
    PushDistributor? distributor,
    this.background = false,
  }) : _distributor = distributor ?? UnifiedPushDistributor();

  final Accounts _accounts;
  final PushDistributor _distributor;

  /// Running headless for a push: no UI, no sync.
  final bool background;

  /// No distributor app is installed; worth telling the user.
  final missingDistributor = ValueNotifier<bool>(false);

  final _pushes = <SessionController, _AccountPush>{};

  /// The first account keeps the registration from before there were several.
  String _instanceOf(SessionController session) {
    final key = _accounts.keyOf(session);
    return key == 'account' ? 'default' : key.replaceAll('/', '-');
  }

  _AccountPush? _forInstance(String instance) {
    for (final s in _accounts.all) {
      if (_instanceOf(s) == instance) return _pushFor(s);
    }
    debugPrint('push: no account for $instance');
    return null;
  }

  _AccountPush _pushFor(SessionController session) => _pushes.putIfAbsent(
    session,
    () => _AccountPush(this, session, _instanceOf(session)),
  );

  Future<void> start() async {
    await _distributor.initialize(
      onNewEndpoint: (instance, e) => _forInstance(instance)?.newEndpoint(e),
      onUnregistered: (instance) => unawaited(_forInstance(instance)?.forget()),
      onMessage: (instance, m) =>
          unawaited(_forInstance(instance)?.onMessage(m)),
    );
    if (background) return;
    _accounts.addListener(_onAccounts);
    _onAccounts();
  }

  /// Follows accounts coming and going, and each one's state.
  void _onAccounts() {
    final all = _accounts.all;
    for (final gone in _pushes.keys.where((s) => !all.contains(s)).toList()) {
      _pushes.remove(gone)!.detach();
    }
    for (final s in all) {
      _pushFor(s).onSession();
    }
  }

  /// Distributor apps installed (e.g. `io.heckel.ntfy`), for the settings.
  Future<List<String>> installedDistributors() => _distributor.installed();
  Future<String?> currentDistributor() => _distributor.current();

  /// Moves every account's pushes to another distributor app.
  Future<void> useDistributor(String distributor) async {
    final pushes = [for (final s in _accounts.all) _pushFor(s)];
    for (final p in pushes) {
      await p.forget();
      await _distributor.unregister(p.instance);
    }
    await _distributor.use(distributor);
    missingDistributor.value = false;
    for (final p in pushes) {
      p.registered = false;
      p.onSession();
    }
    // The new endpoints arrive through onNewEndpoint.
  }
}

/// One account's registration with the distributor and its pusher.
class _AccountPush {
  _AccountPush(this._service, this._session, this.instance) {
    if (_service.background) return;
    _session.push = _service;
    _session.addListener(onSession);
    _session.beforeLogout.add(_onLogout);
  }

  final PushService _service;
  final SessionController _session;
  final String instance;

  PushDistributor get _distributor => _service._distributor;

  /// Off the main app, a client of our own for handling pushes.
  rust.TesseraClient? _headless;
  NotificationController? _headlessNotifications;

  String? _endpoint;
  bool registered = false;
  DeviceSettings? _watched;

  void detach() {
    _session.removeListener(onSession);
    _session.beforeLogout.remove(_onLogout);
    _watched?.removeListener(_onSettings);
  }

  Future<File> _savedFile() async =>
      File('${await _session.dataDir()}/push.json');

  void onSession() {
    final settings = _session.settings;
    if (settings != _watched) {
      _watched?.removeListener(_onSettings);
      _watched = settings?..addListener(_onSettings);
    }
    if (_session.status != SessionStatus.loggedIn || registered) return;
    // Switched off on this device: no pusher, so the server doesn't push.
    if (settings?.notifications == false) return;
    registered = true;
    unawaited(() async {
      try {
        // The endpoint comes back through onNewEndpoint.
        _service.missingDistributor.value = !await _distributor.register(
          instance,
        );
      } catch (e) {
        debugPrint('push: $e');
      }
      // Registering with the distributor may not repeat the endpoint.
      await _registerPusher();
    }());
  }

  void _onSettings() {
    final on = _session.settings?.notifications ?? true;
    if (on) {
      onSession();
    } else if (registered) {
      final client = _session.client;
      if (client != null) unawaited(_onLogout(client));
    }
  }

  void newEndpoint(String endpoint) {
    _endpoint = endpoint;
    unawaited(_registerPusher());
  }

  Future<rust.TesseraClient?> _client() async {
    final c = _session.client;
    if (c != null || !_service.background) return c;
    return _headless ??= await rust.restore(dataDir: await _session.dataDir());
  }

  /// Tells the homeserver about the endpoint, replacing an older one.
  Future<void> _registerPusher() async {
    final client = await _client();
    if (client == null) return;
    final file = await _savedFile();
    final saved = _readSaved(file);
    final endpoint = _endpoint ?? saved;
    if (endpoint == null) return;
    try {
      if (saved != null && saved != endpoint) {
        await client
            .unregisterPusher(endpoint: saved, appId: pushAppId)
            .catchError((Object e) => debugPrint('push: old pusher: $e'));
      }
      final gateway = await discoverPushGateway(endpoint: endpoint);
      await client.registerPusher(
        endpoint: endpoint,
        gateway: gateway,
        appId: pushAppId,
        deviceName: 'Tessera on ${_deviceKind()}',
        lang: Platform.localeName.split(RegExp('[_-]')).first,
      );
      file.parent.createSync(recursive: true);
      await file.writeAsString(
        jsonEncode({'endpoint': endpoint, 'gateway': gateway}),
      );
    } catch (e) {
      debugPrint('push: could not register: $e');
    }
  }

  static String _deviceKind() =>
      Platform.isAndroid ? 'Android' : Platform.operatingSystem;

  String? _readSaved(File file) {
    try {
      return (jsonDecode(file.readAsStringSync()) as Map)['endpoint']
          as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> onMessage(Uint8List payload) async {
    try {
      final client = await _client();
      if (client == null) return;
      final n = await client.notificationForPush(payload: payload);
      if (n == null) return;
      final notifications =
          _session.notifications ??
          (_headlessNotifications ??= NotificationController(
            client,
            headless: true,
          ));
      await notifications.showPush(n);
    } catch (e) {
      debugPrint('push: could not show: $e');
    }
  }

  /// The distributor dropped this registration (e.g. ntfy uninstalled).
  Future<void> forget() async {
    final client = await _client();
    final file = await _savedFile();
    final saved = _readSaved(file);
    _endpoint = null;
    if (saved != null && client != null) {
      await client
          .unregisterPusher(endpoint: saved, appId: pushAppId)
          .catchError((Object e) => debugPrint('push: $e'));
    }
    if (file.existsSync()) await file.delete();
  }

  Future<void> _onLogout(rust.TesseraClient client) async {
    registered = false;
    try {
      await forget();
      await _distributor.unregister(instance);
    } catch (e) {
      debugPrint('push: logout: $e');
    }
  }
}
