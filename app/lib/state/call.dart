import 'dart:async';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/calls.dart';
import '../src/rust/api/client.dart';

/// One person's picture in a call.
@immutable
class CallTile {
  const CallTile({
    required this.id,
    required this.userId,
    this.local = false,
    this.speaking = false,
    this.muted = false,
    this.video,
  });

  /// Unique per device in the call.
  final String id;
  final String userId;
  final bool local;
  final bool speaking;

  /// Microphone off.
  final bool muted;

  /// Builds the camera picture; null while the camera is off.
  final WidgetBuilder? video;
}

/// A connected media session. Listen for changes to [tiles] and the toggles.
abstract class CallMedia extends ChangeNotifier {
  /// Everyone in the call, the user first.
  List<CallTile> get tiles;
  bool get micOn;
  bool get cameraOn;

  /// Completes when the server ends the connection (not on [disconnect]).
  Future<void> get lost;
  Future<void> setMic(bool on);
  Future<void> setCamera(bool on);
  Future<void> disconnect();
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
  /// notification.
  static Future<void> Function(bool on, String title) keepAlive = _keepAlive;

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

  static Future<void> _keepAlive(bool on, String title) async {
    if (!Platform.isAndroid) return;
    try {
      await _service.invokeMethod(on ? 'start' : 'stop', {'title': title});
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

  void _mediaChanged() {
    _mediaOthers = _media?.tiles.where((t) => !t.local).length ?? 0;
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
    for (final p in _room.remoteParticipants.values) _tile(p),
  ];

  CallTile _tile(lk.Participant p, {bool local = false}) {
    final camera = p.videoTrackPublications
        .where((t) => t.source == lk.TrackSource.camera && !t.muted)
        .map((t) => t.track)
        .whereType<lk.VideoTrack>()
        .firstOrNull;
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

/// The Matrix user behind a LiveKit identity (`@user:server:DEVICE`).
String userIdOf(String identity) {
  final last = identity.lastIndexOf(':');
  final first = identity.indexOf(':');
  return last > first ? identity.substring(0, last) : identity;
}
