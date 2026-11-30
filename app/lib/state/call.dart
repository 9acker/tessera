import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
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
  static Future<CallMedia> Function({
    required String url,
    required String token,
    required bool video,
  })
  connect = LiveKitMedia.connect;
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
  ActiveCall? _membership;
  CallMedia? _media;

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
      final media = await CallPlatform.connect(
        url: membership.livekitUrl(),
        token: membership.livekitToken(),
        video: video,
      );
      if (status != CallStatus.connecting) {
        await media.disconnect();
        return;
      }
      _media = media..addListener(notifyListeners);
      status = CallStatus.connected;
      notifyListeners();
      unawaited(media.lost.then((_) => _end(CallStatus.ended)));
    } catch (e) {
      error = '$e';
      await _end(CallStatus.failed);
    }
  }

  Future<void> hangUp() => _end(CallStatus.ended);

  Future<void> _end(CallStatus to) async {
    if (status == CallStatus.ended || status == CallStatus.failed) return;
    status = to;
    if (current.value == this) current.value = null;
    notifyListeners();
    final media = _media;
    _media = null;
    media?.removeListener(notifyListeners);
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
  }) async {
    final room = lk.Room(
      roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true),
    );
    try {
      await room.connect(url, token);
      final media = LiveKitMedia._(room);
      await media.setMic(true);
      if (video) await media.setCamera(true);
      return media;
    } catch (_) {
      await room.disconnect();
      await room.dispose();
      rethrow;
    }
  }

  final lk.Room _room;
  late final lk.EventsListener<lk.RoomEvent> _events;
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
