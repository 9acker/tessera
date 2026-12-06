import 'dart:ui' show AppExitResponse;

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'screens/call_screen.dart';
import 'screens/chat_list_screen.dart';
import 'screens/login_screen.dart';
import 'screens/security_screens.dart';
import 'state/accounts.dart';
import 'state/call.dart';
import 'state/connection.dart';
import 'state/files.dart';
import 'state/drafts.dart';
import 'state/pack_usage.dart';
import 'state/security.dart';
import 'state/session.dart';
import 'theme.dart';
import 'widgets/mxc_image.dart';

class TesseraApp extends StatefulWidget {
  const TesseraApp({super.key, required this.accounts});

  final Accounts accounts;

  @override
  State<TesseraApp> createState() => _TesseraAppState();
}

class _TesseraAppState extends State<TesseraApp> {
  final _navigator = GlobalKey<NavigatorState>();

  Accounts get accounts => widget.accounts;

  /// The account on screen.
  SessionController get session => accounts.active;

  /// Stops syncing before the app exits, so no request is cut off half-way
  /// (the Linux runner then leaves without exit handlers, see main.cc).
  late final _lifecycle = AppLifecycleListener(
    // Back in front (a phone wakes the app): sync now instead of waiting for the
    // offline check to notice the network is back. A no-op while running.
    onResume: accounts.startSync,
    onExitRequested: () async {
      try {
        await accounts.stopSync().timeout(const Duration(seconds: 2));
      } catch (_) {
        // Slow or failed: exit anyway.
      }
      return AppExitResponse.exit;
    },
  );

  /// What was on screen, to notice a switch.
  late SessionController _shown = session;

  @override
  void initState() {
    super.initState();
    _lifecycle; // start listening
    accounts.addListener(_onAccounts);
  }

  @override
  void dispose() {
    accounts.removeListener(_onAccounts);
    _lifecycle.dispose();
    super.dispose();
  }

  /// Another account on screen: what was open (a chat, settings) belongs to
  /// the old one.
  void _onAccounts() {
    if (session == _shown) return;
    _shown = session;
    _navigator.currentState?.popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: accounts.appearance,
    builder: (context, _) => _app(),
  );

  Widget _app() {
    final look = accounts.appearance;
    return MaterialApp(
      navigatorKey: _navigator,
      title: 'Tessera',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, accent: look.accent),
      darkTheme: buildTheme(Brightness.dark, accent: look.accent),
      themeMode: look.mode,
      // Above the navigator, so pushed routes (chats on phones, image viewer) see it.
      builder: (context, child) => ListenableBuilder(
        listenable: accounts,
        builder: (context, _) {
          final media = session.media;
          final security = session.security;
          var content = child!;
          if (security != null) {
            content = _IncomingVerifications(
              security: security,
              navigator: _navigator,
              child: content,
            );
          }
          final connection = session.connection;
          final below = content;
          content = Column(
            children: [
              if (connection != null) OfflineBar(connection: connection),
              // Only the topmost bar pads for the status bar.
              _BelowBar(
                connection: connection,
                child: OngoingCallBar(navigator: _navigator),
              ),
              Expanded(
                child: _BelowBar(
                  connection: connection,
                  call: true,
                  child: below,
                ),
              ),
            ],
          );
          // Every account rings, not just the one on screen.
          final incoming = [for (final s in accounts.all) ?s.incomingCalls];
          if (incoming.isNotEmpty) {
            content = Stack(
              children: [
                content,
                for (final calls in incoming)
                  IncomingCallCard(calls: calls, navigator: _navigator),
              ],
            );
          }
          final downloads = session.downloads;
          if (downloads != null) {
            content = DownloadsScope(downloads: downloads, child: content);
          }
          final drafts = session.drafts;
          if (drafts != null) {
            content = DraftsScope(drafts: drafts, child: content);
          }
          final usage = session.packUsage;
          if (usage != null) {
            content = PackUsageScope(usage: usage, child: content);
          }
          if (media != null) {
            content = MediaScope(cache: media, child: content);
          }
          return _BackKeys(navigator: _navigator, child: content);
        },
      ),
      home: ListenableBuilder(
        listenable: accounts,
        builder: (context, _) => AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: switch ((accounts.adding, session.status)) {
            (final adding?, _) => PopScope(
              key: ObjectKey(adding),
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) accounts.cancelAdd();
              },
              child: LoginScreen(session: adding, onCancel: accounts.cancelAdd),
            ),
            (null, SessionStatus.restoring) => const _Splash(),
            (null, SessionStatus.loggedOut) => LoginScreen(
              key: ObjectKey(session),
              session: session,
            ),
            (null, SessionStatus.loggedIn) => ChatListScreen(
              key: ObjectKey(session),
              session: session,
              accounts: accounts,
            ),
          },
        ),
      ),
    );
  }
}

/// Shows requests from the user's other devices wherever they are in the app.
class _IncomingVerifications extends StatefulWidget {
  const _IncomingVerifications({
    required this.security,
    required this.navigator,
    required this.child,
  });
  final SecurityController security;
  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  @override
  State<_IncomingVerifications> createState() => _IncomingVerificationsState();
}

class _IncomingVerificationsState extends State<_IncomingVerifications> {
  @override
  void initState() {
    super.initState();
    widget.security.addListener(_check);
  }

  @override
  void didUpdateWidget(_IncomingVerifications old) {
    super.didUpdateWidget(old);
    if (old.security != widget.security) {
      old.security.removeListener(_check);
      widget.security.addListener(_check);
    }
  }

  @override
  void dispose() {
    widget.security.removeListener(_check);
    super.dispose();
  }

  void _check() {
    final v = widget.security.takeIncoming();
    if (v == null) return;
    widget.navigator.currentState?.push(
      MaterialPageRoute<bool>(
        builder: (_) => VerificationScreen(verification: v),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

/// [child] without the status bar's padding while a bar above it (offline,
/// ongoing call when [call]) already covers the status bar.
class _BelowBar extends StatelessWidget {
  const _BelowBar({
    required this.connection,
    required this.child,
    this.call = false,
  });

  final ConnectionController? connection;
  final bool call;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final connection = this.connection;
    return ListenableBuilder(
      listenable: Listenable.merge([
        ?connection,
        if (call) CallController.current,
        if (call) CallScreen.shown,
      ]),
      builder: (context, _) {
        final covered =
            (connection?.offline ?? false) ||
            (call &&
                CallController.current.value != null &&
                CallScreen.shown.value == 0);
        if (!covered) return child;
        return MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: child,
        );
      },
    );
  }
}

/// The mouse's back button and Alt+← go back like Android's back: they close
/// what's on top, or whatever a [PopScope] does first (fold the low-priority
/// chats, leave a space, end a selection).
class _BackKeys extends StatelessWidget {
  const _BackKeys({required this.navigator, required this.child});

  final GlobalKey<NavigatorState> navigator;
  final Widget child;

  void _back() => navigator.currentState?.maybePop();

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (e) {
      if (e.buttons & kBackMouseButton != 0) _back();
    },
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): _back,
        const SingleActivator(LogicalKeyboardKey.browserBack): _back,
      },
      child: child,
    ),
  );
}
