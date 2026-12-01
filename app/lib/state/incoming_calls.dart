import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/calls.dart';
import '../src/rust/api/client.dart';
import 'call.dart';
import 'notifications.dart';
import 'ringtone.dart';

/// The call ringing right now, if any. Rings stop when they expire, when the
/// user answers or declines (here or on another device), or when the caller
/// hangs up.
///
/// Where it rings: in the app (card and ringtone) while the app is in front;
/// on Android in the background, the call's system notification rings instead
/// (it came by sync or push), and takes the app over the lock screen. There
/// the app shows only a full-screen ringing page ([overLockScreen]) and asks to
/// unlock before answering, so the chats never show on a locked phone.
class IncomingCalls extends ChangeNotifier {
  IncomingCalls(this.client, {this.notifications}) {
    _rings = client.watchRings().listen(_onRing);
    final state = WidgetsBinding.instance.lifecycleState;
    _inFront = state == null || state == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(onStateChange: _lifecycleChanged);
    final requests = notifications?.callRequests;
    if (requests != null) {
      requests.addListener(_onNotice);
      // The notification may have started the app before we were made.
      if (requests.value != null) scheduleMicrotask(_onNotice);
    }
  }

  final TesseraClient client;

  /// The call notifications (and what the user did with them).
  final NotificationController? notifications;
  late final StreamSubscription<CallRing> _rings;
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<List<String>>? _participants;
  Timer? _expiry;

  /// What rings now.
  CallRing? get ringing => _ringing;
  CallRing? _ringing;

  /// The phone is locked: the ringing page fills the screen over the lock
  /// screen, and answering asks to unlock first.
  bool get overLockScreen => _overLockScreen;
  bool _overLockScreen = false;

  /// The user tapped Answer in the notification: answer as soon as shown.
  bool answerNow = false;

  bool _inFront = true;
  bool _ringtone = false;

  void _onRing(CallRing r) {
    if (r.rejected) return; // about a call we started (CallController)
    if (r.declined) {
      if (_ringing?.eventId == r.eventId) _stop();
      return;
    }
    // Already ringing (it came by sync and by the notification).
    if (_ringing?.eventId == r.eventId) return;
    // Already in that call (joined before the ring arrived).
    if (CallController.current.value?.roomId == r.roomId) return;
    final left = r.expiresAt.toInt() - DateTime.now().millisecondsSinceEpoch;
    if (left <= 0) return;
    _stop(notify: false);
    _ringing = r;
    _expiry = Timer(Duration(milliseconds: left), _stop);
    _ringHere();
    var seenCaller = false;
    final me = client.userId();
    _participants = client.watchCall(roomId: r.roomId).listen((users) {
      if (users.contains(me)) return _stop(); // answered on another device
      if (users.isNotEmpty) seenCaller = true;
      if (seenCaller && users.isEmpty) _stop(); // the caller hung up
    });
    notifyListeners();
    unawaited(_showOverLockIfLocked());
  }

  /// Rings in the app, unless (Android, in the background) the system
  /// notification does.
  void _ringHere() {
    final r = _ringing;
    if (r == null || _ringtone) return;
    if (Platform.isAndroid && !_inFront) return;
    _ringtone = true;
    notifications?.clearCall(r.roomId);
    unawaited(Ringtone.start());
  }

  Future<void> _showOverLockIfLocked() async {
    if (_ringing == null || !await CallPlatform.isLocked()) return;
    if (_ringing == null) return;
    _overLockScreen = true;
    notifyListeners();
    // The ringing page first, then over the lock screen: never the chats.
    await WidgetsBinding.instance.endOfFrame;
    if (_overLockScreen) await CallPlatform.showOverLockScreen(true);
  }

  void _lifecycleChanged(AppLifecycleState state) {
    _inFront = state == AppLifecycleState.resumed;
    if (_inFront) _ringHere();
  }

  void _onNotice() {
    final requests = notifications?.callRequests;
    final n = requests?.value;
    if (n == null) return;
    requests!.value = null;
    final ring = CallRing(
      declined: false,
      rejected: false,
      eventId: n.eventId,
      roomId: n.roomId,
      roomName: n.roomName,
      senderId: n.senderId,
      senderName: n.senderName,
      video: n.video,
      expiresAt: BigInt.from(n.expiresAt),
    );
    switch (n.action) {
      case CallNoticeAction.open:
        _onRing(ring);
      case CallNoticeAction.answer:
        _onRing(ring);
        if (_ringing?.eventId == n.eventId) {
          answerNow = true;
          notifyListeners();
        }
      case CallNoticeAction.decline:
        notifications?.clearCall(n.roomId);
        if (_ringing?.eventId == n.eventId) _stop();
        unawaited(_decline(n.roomId, n.eventId));
        // Declined from the notification: back to what the user was doing.
        unawaited(CallPlatform.toBackground());
    }
  }

  void _stop({bool notify = true}) {
    _expiry?.cancel();
    _expiry = null;
    _participants?.cancel();
    _participants = null;
    final r = _ringing;
    if (r == null) return;
    _ringing = null;
    answerNow = false;
    notifications?.clearCall(r.roomId);
    if (_ringtone) {
      _ringtone = false;
      unawaited(Ringtone.stop());
    }
    if (_overLockScreen) {
      _overLockScreen = false;
      unawaited(CallPlatform.showOverLockScreen(false));
    }
    if (notify) notifyListeners();
  }

  /// Answers the ringing call; returns it (to show). Over the lock screen the
  /// user unlocks first; null if they don't (it keeps ringing).
  Future<CallController?> accept({required bool video}) async {
    final r = _ringing;
    if (r == null) return null;
    if (_overLockScreen) {
      if (!await CallPlatform.unlock()) return null;
      if (_ringing?.eventId != r.eventId) return null; // over meanwhile
    }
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
    await _decline(r.roomId, r.eventId);
  }

  Future<void> _decline(String roomId, String eventId) async {
    try {
      await client.declineCall(roomId: roomId, eventId: eventId);
    } catch (e) {
      debugPrint('decline failed: $e');
    }
  }

  @override
  void dispose() {
    _rings.cancel();
    _lifecycle.dispose();
    notifications?.callRequests.removeListener(_onNotice);
    _stop(notify: false);
    super.dispose();
  }
}
