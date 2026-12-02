import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Whether the app can reach the server, for the "No connection" bar.
///
/// The sync knows (it retries by itself while it can't). Short drops, like a
/// sync restarting after an error, don't show: the bar waits for [grace].
class ConnectionController extends ChangeNotifier {
  ConnectionController(
    Stream<bool> online, {
    this.grace = const Duration(seconds: 3),
  }) {
    _sub = online.listen(_changed, onError: (Object e) => debugPrint('$e'));
  }

  final Duration grace;
  late final StreamSubscription<bool> _sub;
  Timer? _pending;

  /// Show the bar.
  bool offline = false;

  void _changed(bool online) {
    if (online) {
      _pending?.cancel();
      _pending = null;
      if (offline) {
        offline = false;
        notifyListeners();
      }
    } else if (!offline && _pending == null) {
      _pending = Timer(grace, () {
        _pending = null;
        offline = true;
        notifyListeners();
      });
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    _sub.cancel();
    super.dispose();
  }
}

/// "No connection" across the top while the server can't be reached.
class OfflineBar extends StatelessWidget {
  const OfflineBar({super.key, required this.connection});

  final ConnectionController connection;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: connection,
      builder: (context, _) {
        if (!connection.offline) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Material(
          key: const ValueKey('offline-bar'),
          color: scheme.inverseSurface,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.cloud_off,
                    size: 18,
                    color: scheme.onInverseSurface,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'No connection to the server · trying again',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onInverseSurface),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
