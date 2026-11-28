import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../src/rust/api/security.dart';

/// This session's trust state and verification requests from the user's other
/// sessions.
class SecurityController extends ChangeNotifier {
  SecurityController(this.client) {
    _status = client.watchSecurity().listen((s) {
      info = s;
      _notify();
    }, onError: (Object e) => debugPrint('security status: $e'));
    _requests = client.watchVerificationRequests().listen((v) {
      incoming = v;
      _notify();
    }, onError: (Object e) => debugPrint('verification requests: $e'));
  }

  final TesseraClient client;
  late final StreamSubscription<SecurityInfo> _status;
  late final StreamSubscription<SessionVerification> _requests;
  bool _disposed = false;

  /// `null` until the first status arrives.
  SecurityInfo? info;

  /// A request from another session that the UI hasn't shown yet.
  SessionVerification? incoming;

  /// The user closed the banner for this run of the app.
  bool bannerDismissed = false;

  bool get needsConfirmation => info?.needsConfirmation ?? false;

  /// Confirmed, but the recovery key is needed to finish (e.g. backup access).
  bool get needsRecoveryKey => info?.needsRecoveryKey ?? false;

  bool get canSetUpRecovery =>
      info?.verified == true && info?.recovery == RecoveryState.notSetUp;

  /// Hands the pending request to the caller, once.
  SessionVerification? takeIncoming() {
    final v = incoming;
    incoming = null;
    return v;
  }

  void dismissBanner() {
    bannerDismissed = true;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _status.cancel();
    _requests.cancel();
    super.dispose();
  }
}
