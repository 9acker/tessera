import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:unifiedpush/unifiedpush.dart';

import '../src/rust/api/client.dart' as rust;
import '../src/rust/api/notifications.dart';
import 'notifications.dart';
import 'session.dart';

/// The app's ID towards the homeserver (its Android package name).
const pushAppId = 'chat.tessera.tessera';

/// Started by a push while the app wasn't running (see `main`).
const backgroundArg = '--unifiedpush-bg';

/// What the app needs from the UnifiedPush distributor (e.g. the ntfy app).
/// Tests replace it.
abstract class PushDistributor {
  Future<void> initialize({
    required void Function(String endpoint) onNewEndpoint,
    required void Function() onUnregistered,
    required void Function(Uint8List message) onMessage,
  });

  /// Picks the user's distributor (or the only one installed) and registers;
  /// `false` if none is installed.
  Future<bool> register();

  Future<void> unregister();
}

class UnifiedPushDistributor implements PushDistributor {
  @override
  Future<void> initialize({
    required void Function(String endpoint) onNewEndpoint,
    required void Function() onUnregistered,
    required void Function(Uint8List message) onMessage,
  }) async {
    await UnifiedPush.initialize(
      onNewEndpoint: (endpoint, _) => onNewEndpoint(endpoint.url),
      onUnregistered: (_) => onUnregistered(),
      onMessage: (message, _) => onMessage(message.content),
      onRegistrationFailed: (reason, _) =>
          debugPrint('push registration failed: $reason'),
    );
  }

  @override
  Future<bool> register() async {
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
    await UnifiedPush.register();
    return true;
  }

  @override
  Future<void> unregister() => UnifiedPush.unregister();
}

/// Push notifications on Android through UnifiedPush: gets an endpoint from the
/// distributor, has the homeserver push there, and shows what arrives, also when
/// the app isn't running.
class PushService {
  PushService(
    this._session, {
    PushDistributor? distributor,
    this.background = false,
  }) : _distributor = distributor ?? UnifiedPushDistributor();

  final SessionController _session;
  final PushDistributor _distributor;

  /// Running headless for a push: no UI, no sync.
  final bool background;

  /// Off the main app, a client of our own for handling pushes.
  rust.TesseraClient? _headless;
  NotificationController? _headlessNotifications;

  /// No distributor app is installed; worth telling the user.
  final missingDistributor = ValueNotifier<bool>(false);

  String? _endpoint;
  bool _registered = false;

  Future<void> start() async {
    await _distributor.initialize(
      onNewEndpoint: (e) {
        _endpoint = e;
        unawaited(_registerPusher());
      },
      onUnregistered: () => unawaited(_forget()),
      onMessage: (m) => unawaited(_onMessage(m)),
    );
    if (background) return;
    _session.addListener(_onSession);
    _session.beforeLogout.add(_onLogout);
    _onSession();
  }

  Future<File> _savedFile() async =>
      File('${await _session.dataDir()}/push.json');

  void _onSession() {
    if (_session.status != SessionStatus.loggedIn || _registered) return;
    _registered = true;
    unawaited(() async {
      try {
        // The endpoint comes back through onNewEndpoint.
        missingDistributor.value = !await _distributor.register();
      } catch (e) {
        debugPrint('push: $e');
      }
      // Registering with the distributor may not repeat the endpoint.
      await _registerPusher();
    }());
  }

  Future<rust.TesseraClient?> _client() async {
    final c = _session.client;
    if (c != null || !background) return c;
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

  Future<void> _onMessage(Uint8List payload) async {
    try {
      final client = await _client();
      if (client == null) return;
      final n = await client.notificationForPush(payload: payload);
      if (n == null) return;
      final notifications =
          _session.notifications ??
          (_headlessNotifications ??= NotificationController(client));
      notifications.showPush(n);
    } catch (e) {
      debugPrint('push: could not show: $e');
    }
  }

  /// The distributor dropped us (e.g. ntfy uninstalled).
  Future<void> _forget() async {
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
    _registered = false;
    try {
      await _forget();
      await _distributor.unregister();
    } catch (e) {
      debugPrint('push: logout: $e');
    }
  }
}
