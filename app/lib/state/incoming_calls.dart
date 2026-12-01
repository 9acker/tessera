import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/calls.dart';
import '../src/rust/api/client.dart';
import 'call.dart';
import 'ringtone.dart';

/// The call ringing right now, if any. Rings stop when they expire, when the
/// user answers or declines (here or on another device), or when the caller
/// hangs up.
class IncomingCalls extends ChangeNotifier {
  IncomingCalls(this.client) {
    _rings = client.watchRings().listen(_onRing);
  }

  final TesseraClient client;
  late final StreamSubscription<CallRing> _rings;
  StreamSubscription<List<String>>? _participants;
  Timer? _expiry;

  /// What rings now.
  CallRing? get ringing => _ringing;
  CallRing? _ringing;

  void _onRing(CallRing r) {
    if (r.rejected) return; // about a call we started (CallController)
    if (r.declined) {
      if (_ringing?.eventId == r.eventId) _stop();
      return;
    }
    // Already in that call (joined before the ring arrived).
    if (CallController.current.value?.roomId == r.roomId) return;
    final left = r.expiresAt.toInt() - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0) return;
    _stop(notify: false);
    _ringing = r;
    _expiry = Timer(Duration(milliseconds: left), _stop);
    unawaited(Ringtone.start());
    var seenCaller = false;
    final me = client.userId();
    _participants = client.watchCall(roomId: r.roomId).listen((users) {
      if (users.contains(me)) return _stop(); // answered on another device
      if (users.isNotEmpty) seenCaller = true;
      if (seenCaller && users.isEmpty) _stop(); // the caller hung up
    });
    notifyListeners();
  }

  void _stop({bool notify = true}) {
    _expiry?.cancel();
    _expiry = null;
    _participants?.cancel();
    _participants = null;
    if (_ringing == null) return;
    _ringing = null;
    unawaited(Ringtone.stop());
    if (notify) notifyListeners();
  }

  /// Answers the ringing call; returns it (to show).
  CallController? accept({required bool video}) {
    final r = _ringing;
    if (r == null) return null;
    _stop();
    return CallController.start(
      client: client,
      roomId: r.roomId,
      roomName: r.roomName,
      video: video,
    );
  }

  Future<void> decline() async {
    final r = _ringing;
    if (r == null) return;
    _stop();
    try {
      await client.declineCall(roomId: r.roomId, eventId: r.eventId);
    } catch (e) {
      debugPrint('decline failed: $e');
    }
  }

  @override
  void dispose() {
    _rings.cancel();
    _stop(notify: false);
    super.dispose();
  }
}
