import 'dart:async';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/calls.dart';
import '../src/rust/api/client.dart';
import '../src/rust/api/members.dart';

/// One person's picture in a call.
@immutable
class CallTile {
  const CallTile({
    required this.id,
    required this.userId,
    this.local = false,
    this.speaking = false,
    this.muted = false,
    this.screen = false,
    this.video,
  });

  /// Unique per device in the call.
  final String id;
  final String userId;
  final bool local;
  final bool speaking;

  /// Microphone off.
  final bool muted;

  /// A shared screen (shown large and whole), not a person's camera.
  final bool screen;

  /// Builds the camera picture; null while the camera is off.
  final WidgetBuilder? video;
}

/// A connected media session. Listen for changes to [tiles] and the toggles.
abstract class CallMedia extends ChangeNotifier {
  /// Everyone in the call, the user first.
  List<CallTile> get tiles;
  bool get micOn;
  bool get cameraOn;
  bool get screenShareOn;

  /// Completes when the server ends the connection (not on [disconnect]).
  Future<void> get lost;
  Future<void> setMic(bool on);
  Future<void> setCamera(bool on);

  /// Shares the screen (or the window [sourceId], from the desktop picker).
  Future<void> setScreenShare(bool on, {String? sourceId});
  Future<void> disconnect();
}

/// What to share, chosen by the user.
@immutable
class ScreenChoice {
  const ScreenChoice([this.sourceId]);

  /// Desktop: the screen or window; Android: null (the system asked).
  final String? sourceId;
}

/// Platform parts, swappable in tests.
class CallPlatform {
  /// [keys]: the media keys when the call is end-to-end encrypted.
  static Future<CallMedia> Function({
    required String url,
    required String token,
    required bool video,
    Stream<CallMediaKey>? keys,
  })
  connect = LiveKitMedia.connect;

  /// Keeps the call alive in the background (Android: a foreground service),
  /// or lets go of that ([on] false). [title] names the call in the system's
  /// notification; [screen]: the screen is shared (Android needs that in the
  /// service's type).
  static Future<void> Function(bool on, String title, {bool screen}) keepAlive =
      _keepAlive;

  /// Whether this platform can share its screen.
  static bool Function() canShareScreen = () =>
      Platform.isAndroid ||
      Platform.isLinux ||
      Platform.isWindows ||
      Platform.isMacOS;

  /// The system stopped the screen capture (Android's "stop sharing").
  static final screenCaptureStopped = StreamController<void>.broadcast();

  /// Android: report the system stopping the capture that just started, on
  /// [screenCaptureStopped].
  static Future<void> Function() watchScreenCapture = () async {
    if (!Platform.isAndroid) return;
    _service.setMethodCallHandler((call) async {
      if (call.method == 'screenShareStopped') screenCaptureStopped.add(null);
    });
    if (!await _ask<bool>('watchScreenCapture', false)) {
      debugPrint('call: the system stopping the screen capture goes unseen');
    }
  };

  /// Asks what to share: the desktop picker, or Android's own consent dialog.
  /// Null when the user cancels.
  static Future<ScreenChoice?> Function(BuildContext context) chooseScreen =
      _chooseScreen;

  static Future<ScreenChoice?> _chooseScreen(BuildContext context) async {
    if (Platform.isAndroid) {
      return await rtc.Helper.requestCapturePermission()
          ? const ScreenChoice()
          : null;
    }
    final id = await showDialog<String>(
      context: context,
      builder: (_) => const ScreenPicker(),
    );
    return id == null ? null : ScreenChoice(id);
  }

  static const _service = MethodChannel('tessera/call_service');

  /// Android: the phone is locked (the app may only show a call page over it).
  static Future<bool> Function() isLocked = () => _ask<bool>('isLocked', false);

  /// Android: shows the app over the lock screen (and wakes the screen), or
  /// not any more. Only while a call rings or runs, with nothing else visible.
  static Future<void> Function(bool on) showOverLockScreen = (on) =>
      _ask<void>('overLockScreen', null, {'on': on});

  /// Android: asks the user to unlock (fingerprint, PIN); true once unlocked.
  static Future<bool> Function() unlock = () => _ask<bool>('unlock', true);

  /// Android: moves the app to the background (after declining from the lock
  /// screen or a notification).
  static Future<void> Function() toBackground = () =>
      _ask<void>('toBackground', null);

  /// Android 14+: whether calls may ring over the lock screen (full-screen
  /// intents need the user's permission there).
  static Future<bool> Function() canRingWhenLocked = () =>
      _ask<bool>('canRingWhenLocked', true);

  /// Opens the system setting for [canRingWhenLocked].
  static Future<void> Function() allowRingWhenLocked = () =>
      _ask<void>('allowRingWhenLocked', null);

  static Future<T> _ask<T>(
    String method,
    T otherwise, [
    Map<String, Object?>? args,
  ]) async {
    if (!Platform.isAndroid) return otherwise;
    try {
      return (await _service.invokeMethod<T>(method, args)) ?? otherwise;
    } catch (e) {
      debugPrint('call: $method failed: $e');
      return otherwise;
    }
  }

  static Future<void> _keepAlive(
    bool on,
    String title, {
    bool screen = false,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _service.invokeMethod(on ? 'start' : 'stop', {
        'title': title,
        'screen': screen,
      });
    } catch (e) {
      debugPrint('call: keep-alive ${on ? 'start' : 'stop'} failed: $e');
    }
  }
}

enum CallStatus { connecting, connected, ended, failed }

/// The call the user is in (at most one). Lives outside any screen, so the call
/// goes on while the user reads other chats.
class CallController extends ChangeNotifier {
  CallController._(this.client, this.roomId, this.roomName, this.video);

  /// The ongoing call, if any.
  static final current = ValueNotifier<CallController?>(null);

  /// Joins (or starts) the call in [roomId]; hangs up a call elsewhere first.
  static CallController start({
    required TesseraClient client,
    required String roomId,
    required String roomName,
    required bool video,
  }) {
    final existing = current.value;
    if (existing != null && existing.roomId == roomId) return existing;
    existing?.hangUp();
    final call = CallController._(client, roomId, roomName, video);
    current.value = call;
    call._connect();
    return call;
  }

  final TesseraClient client;
  final String roomId;
  final String roomName;
  final bool video;

  CallStatus status = CallStatus.connecting;
  String? error;

  /// Why the other side ended it, to tell the user ("… declined").
  String? endNote;
  ActiveCall? _membership;
  CallMedia? _media;

  /// A direct chat: the call ends when the other one leaves or declines.
  bool _direct = false;
  bool _hadOthers = false;
  Timer? _alone;
  Timer? _unanswered;
  Timer? _heartbeat;
  StreamSubscription<void>? _captureStops;
  StreamSubscription<CallRing>? _declines;
  StreamSubscription<List<String>>? _members;

  /// Others in the LiveKit room, and (direct calls) in the Matrix call: when
  /// an app dies, its LiveKit connection may linger while the membership goes.
  int _mediaOthers = 0;
  bool _membersSeen = false;
  int _memberOthers = 0;

  /// How long a direct call rings before the caller gives up (the ring's
  /// lifetime, `RING_LIFETIME` in tessera-core's calls.rs).
  static const ringFor = Duration(seconds: 30);

  /// How often we tell Rust the app is still there (it gives up after 20 s).
  static const heartbeatEvery = Duration(seconds: 5);

  /// How long we stay alone in a direct call before it ends (the other one may
  /// just be reconnecting).
  static const aloneGrace = Duration(seconds: 2);

  CallMedia? get media => _media;

  /// The chat's members, for names and pictures on the tiles.
  final _people = <String, Member>{};
  final _askedAbout = <String>{};
  bool _loadingMembers = false;

  /// Who [userId] is in this chat, once known.
  Member? member(String userId) => _people[userId];

  Future<void> _loadMembers() async {
    if (_loadingMembers) return;
    _loadingMembers = true;
    try {
      for (final m in await client.roomMembers(roomId: roomId)) {
        _people[m.userId] = m;
      }
      notifyListeners();
    } catch (e) {
      debugPrint('call: members unknown: $e');
    } finally {
      _loadingMembers = false;
    }
  }

  Future<void> _connect() async {
    try {
      final membership = await client.joinCall(roomId: roomId, video: video);
      _membership = membership;
      if (status != CallStatus.connecting) {
        // Hung up while joining.
        await membership.leave();
        return;
      }
      membership.heartbeat();
      _heartbeat = Timer.periodic(
        heartbeatEvery,
        (_) => membership.heartbeat(),
      );
      unawaited(_loadMembers());
      _direct = membership.isDirect();
      if (_direct) {
        final me = client.userId();
        _members = client.watchCall(roomId: roomId).listen((users) {
          _membersSeen = true;
          _memberOthers = users.where((u) => u != me).length;
          _checkAlone();
        });
      }
      final ring = membership.ringEventId();
      if (ring != null) {
        _unanswered = Timer(ringFor, () {
          if (_hadOthers) return;
          endNote = 'No answer';
          unawaited(_end(CallStatus.ended));
        });
        // The other one declines our ring: nobody to talk to.
        _declines = client.watchRings().listen((r) {
          if (r.rejected && r.eventId == ring && !_hadOthers) {
            endNote = '$roomName declined the call';
            unawaited(_end(CallStatus.ended));
          }
        });
      }
      final media = await CallPlatform.connect(
        url: membership.livekitUrl(),
        token: membership.livekitToken(),
        video: video,
        keys: membership.encrypted() ? membership.watchMediaKeys() : null,
      );
      if (status != CallStatus.connecting) {
        await media.disconnect();
        return;
      }
      _media = media..addListener(_mediaChanged);
      _captureStops = CallPlatform.screenCaptureStopped.stream.listen((_) {
        if (media.screenShareOn) unawaited(_stopSharing(media));
      });
      status = CallStatus.connected;
      unawaited(CallPlatform.keepAlive(true, roomName));
      notifyListeners();
      unawaited(media.lost.then((_) => _end(CallStatus.ended)));
    } catch (e) {
      error = '$e';
      await _end(CallStatus.failed);
    }
  }

  Future<void> hangUp() => _end(CallStatus.ended);

  /// Starts or stops sharing the screen. Throws when sharing fails.
  Future<void> toggleScreenShare(BuildContext context) async {
    final media = _media;
    if (media == null) return;
    if (media.screenShareOn) return _stopSharing(media);
    final choice = await CallPlatform.chooseScreen(context);
    if (choice == null || _media != media) return;
    // Android: the service must be of the screen's type before capturing.
    await CallPlatform.keepAlive(true, roomName, screen: true);
    try {
      await media.setScreenShare(true, sourceId: choice.sourceId);
    } catch (_) {
      await CallPlatform.keepAlive(true, roomName);
      rethrow;
    }
    await CallPlatform.watchScreenCapture();
  }

  Future<void> _stopSharing(CallMedia media) async {
    await media.setScreenShare(false);
    await CallPlatform.keepAlive(true, roomName);
  }

  bool _sharing = false;

  void _mediaChanged() {
    final sharing = _media?.screenShareOn ?? false;
    if (_sharing && !sharing) {
      // Stopped elsewhere too (Android's "stop sharing"): plain call again.
      unawaited(CallPlatform.keepAlive(true, roomName));
    }
    _sharing = sharing;
    final tiles = _media?.tiles ?? const <CallTile>[];
    _mediaOthers = tiles.where((t) => !t.local && !t.screen).length;
    // Someone new (joined the chat after we loaded it): ask once more.
    final unknown = tiles
        .map((t) => t.userId)
        .where((u) => !_people.containsKey(u) && _askedAbout.add(u))
        .toList();
    if (unknown.isNotEmpty) unawaited(_loadMembers());
    _checkAlone();
    notifyListeners();
  }

  void _checkAlone() {
    final gone = _membersSeen && _memberOthers == 0;
    if (_mediaOthers > 0 && !gone) {
      _hadOthers = true;
      _alone?.cancel();
      _alone = null;
    } else if (_direct && _hadOthers && _alone == null) {
      _alone = Timer(aloneGrace, () {
        endNote = '$roomName left the call';
        unawaited(_end(CallStatus.ended));
      });
    }
  }

  Future<void> _end(CallStatus to) async {
    if (status == CallStatus.ended || status == CallStatus.failed) return;
    status = to;
    if (current.value == this) current.value = null;
    _alone?.cancel();
    _unanswered?.cancel();
    _heartbeat?.cancel();
    unawaited(_captureStops?.cancel());
    unawaited(_declines?.cancel());
    unawaited(_members?.cancel());
    notifyListeners();
    final media = _media;
    _media = null;
    media?.removeListener(_mediaChanged);
    if (media != null) unawaited(CallPlatform.keepAlive(false, roomName));
    try {
      await media?.disconnect();
    } catch (e) {
      debugPrint('call: disconnect failed: $e');
    }
    try {
      await _membership?.leave();
    } catch (e) {
      debugPrint('call: leave failed: $e');
    }
  }
}

/// [CallMedia] over LiveKit.
class LiveKitMedia extends CallMedia {
  LiveKitMedia._(this._room) {
    _room.addListener(_changed);
    _events = _room.createListener()
      ..on<lk.RoomDisconnectedEvent>((_) {
        if (!_lost.isCompleted && !_leaving) _lost.complete();
      });
  }

  static Future<CallMedia> connect({
    required String url,
    required String token,
    required bool video,
    Stream<CallMediaKey>? keys,
  }) async {
    final provider = keys == null ? null : await _keyProvider();
    final room = lk.Room(
      roomOptions: lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        encryption: provider == null
            ? null
            : lk.E2EEOptions(keyProvider: provider),
      ),
    );
    // Keys may come before and after connecting; our own first of all.
    StreamSubscription<CallMediaKey>? listening;
    if (provider != null && keys != null) {
      listening = keys.listen((k) async {
        final participant = k.own
            ? (room.localParticipant?.identity ?? k.participant)
            : k.participant;
        await provider.setRawKey(
          k.key,
          participantId: participant,
          keyIndex: k.index,
        );
        if (k.own) await room.e2eeManager?.setKeyIndex(k.index);
      });
    }
    try {
      await room.connect(url, token);
      final media = LiveKitMedia._(room).._keys = listening;
      await media.setMic(true);
      if (video) await media.setCamera(true);
      return media;
    } catch (_) {
      await listening?.cancel();
      await room.disconnect();
      await room.dispose();
      rethrow;
    }
  }

  /// Per-participant keys as Element Call uses them: the raw key goes through
  /// HKDF (like livekit-client's `createKeyMaterialFromBuffer`), no ratcheting,
  /// a key ring for every index (0-255).
  static Future<lk.BaseKeyProvider> _keyProvider() async {
    final options = rtc.KeyProviderOptions(
      sharedKey: false,
      ratchetSalt: Uint8List.fromList(lk.defaultRatchetSalt.codeUnits),
      ratchetWindowSize: 0,
      uncryptedMagicBytes: Uint8List.fromList(lk.defaultMagicBytes.codeUnits),
      failureTolerance: lk.defaultFailureTolerance,
      keyRingSize: 256,
      keyDerivationAlgorithm: rtc.KeyDerivationAlgorithm.kHKDF,
    );
    final native = await rtc.frameCryptorFactory.createDefaultKeyProvider(
      options,
    );
    return lk.BaseKeyProvider(native, options);
  }

  final lk.Room _room;

  /// The LiveKit room, for tests that look at the media itself.
  @visibleForTesting
  lk.Room get room => _room;
  late final lk.EventsListener<lk.RoomEvent> _events;
  StreamSubscription<CallMediaKey>? _keys;
  final _lost = Completer<void>();
  bool _leaving = false;

  void _changed() => notifyListeners();

  @override
  Future<void> get lost => _lost.future;

  @override
  bool get micOn => _room.localParticipant?.isMicrophoneEnabled() ?? false;

  @override
  bool get cameraOn => _room.localParticipant?.isCameraEnabled() ?? false;

  @override
  bool get screenShareOn =>
      _room.localParticipant?.isScreenShareEnabled() ?? false;

  @override
  Future<void> setScreenShare(bool on, {String? sourceId}) async {
    await _room.localParticipant?.setScreenShareEnabled(
      on,
      screenShareCaptureOptions: ScreenShareOptions.of(sourceId),
    );
    notifyListeners();
  }

  @override
  Future<void> setMic(bool on) async {
    await _room.localParticipant?.setMicrophoneEnabled(on);
    notifyListeners();
  }

  @override
  Future<void> setCamera(bool on) async {
    await _room.localParticipant?.setCameraEnabled(on);
    notifyListeners();
  }

  @override
  List<CallTile> get tiles => [
    if (_room.localParticipant case final me?) _tile(me, local: true),
    for (final p in _room.remoteParticipants.values) ...[
      _tile(p),
      if (_screen(p) case final screen?)
        CallTile(
          id: '${p.sid}:screen',
          userId: userIdOf(p.identity),
          screen: true,
          video: (_) => lk.VideoTrackRenderer(
            screen,
            key: ValueKey(screen.sid),
            fit: lk.VideoViewFit.contain,
          ),
        ),
    ],
  ];

  lk.VideoTrack? _video(lk.Participant p, lk.TrackSource source) => p
      .videoTrackPublications
      .where((t) => t.source == source && !t.muted)
      .map((t) => t.track)
      .whereType<lk.VideoTrack>()
      .firstOrNull;

  lk.VideoTrack? _screen(lk.Participant p) =>
      _video(p, lk.TrackSource.screenShareVideo);

  CallTile _tile(lk.Participant p, {bool local = false}) {
    final camera = _video(p, lk.TrackSource.camera);
    return CallTile(
      id: p.sid,
      userId: userIdOf(p.identity),
      local: local,
      speaking: p.isSpeaking,
      muted: !p.isMicrophoneEnabled(),
      video: camera == null
          ? null
          : (_) => lk.VideoTrackRenderer(
              camera,
              key: ValueKey(camera.sid),
              fit: lk.VideoViewFit.cover,
            ),
    );
  }

  @override
  Future<void> disconnect() async {
    _leaving = true;
    // Not awaited: the key stream from Rust only ends once the call is left
    // (after this), so waiting for the cancel here never finished, and the
    // call was never left.
    unawaited(_keys?.cancel());
    _room.removeListener(_changed);
    await _events.dispose();
    await _room.disconnect();
    await _room.dispose();
  }
}

/// Screen share capture settings: 1080p at 15 fps (text stays sharp).
abstract final class ScreenShareOptions {
  static lk.ScreenShareCaptureOptions of(String? sourceId) =>
      lk.ScreenShareCaptureOptions(sourceId: sourceId, maxFrameRate: 15);
}

/// The desktop's screens and windows to share, with previews.
class ScreenPicker extends StatefulWidget {
  const ScreenPicker({super.key});

  @override
  State<ScreenPicker> createState() => _ScreenPickerState();
}

class _ScreenPickerState extends State<ScreenPicker> {
  List<rtc.DesktopCapturerSource>? _sources;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      // Linux: screens only. Windows there come from X11, which a Flatpak on
      // Wayland doesn't have: libwebrtc then crashes on its missing window
      // capturer. Screens go through the desktop portal, whose own dialog lets
      // the user pick a screen or a window.
      final sources = await rtc.desktopCapturer.getSources(
        types: [
          rtc.SourceType.Screen,
          if (!Platform.isLinux) rtc.SourceType.Window,
        ],
        thumbnailSize: rtc.ThumbnailSize(320, 180),
      );
      if (!mounted) return;
      if (Platform.isLinux && sources.length == 1) {
        // The portal's (the only "screen" there): its dialog chooses.
        Navigator.of(context).pop(sources.single.id);
        return;
      }
      setState(() => _sources = sources);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final sources = _sources;
    return AlertDialog(
      title: const Text('Share your screen'),
      content: SizedBox(
        width: 560,
        height: 360,
        child: _error != null
            ? Center(child: Text('Can\'t list screens: $_error'))
            : sources == null
            ? const Center(child: CircularProgressIndicator())
            : sources.isEmpty
            ? const Center(child: Text('Nothing to share found.'))
            : GridView.extent(
                maxCrossAxisExtent: 180,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                children: [
                  for (final s in sources)
                    InkWell(
                      key: ValueKey('screen-${s.id}'),
                      onTap: () => Navigator.of(context).pop(s.id),
                      child: Column(
                        children: [
                          Expanded(
                            child: s.thumbnail == null
                                ? Icon(
                                    s.type == rtc.SourceType.Screen
                                        ? Icons.monitor
                                        : Icons.web_asset,
                                    size: 48,
                                  )
                                : Image.memory(
                                    s.thumbnail!,
                                    fit: BoxFit.contain,
                                  ),
                          ),
                          Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

/// The Matrix user behind a LiveKit identity (`@user:server:DEVICE`).
String userIdOf(String identity) {
  final last = identity.lastIndexOf(':');
  final first = identity.indexOf(':');
  return last > first ? identity.substring(0, last) : identity;
}
