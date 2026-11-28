import 'package:material_ui/material_ui.dart';

import 'screens/chat_list_screen.dart';
import 'screens/login_screen.dart';
import 'state/session.dart';
import 'theme.dart';
import 'widgets/mxc_image.dart';

class TesseraApp extends StatelessWidget {
  const TesseraApp({super.key, required this.session});

  final SessionController session;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tessera',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      // Above the navigator, so pushed routes (chats on phones, image viewer) see it.
      builder: (context, child) => ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          final media = session.media;
          return media == null
              ? child!
              : MediaScope(cache: media, child: child!);
        },
      ),
      home: ListenableBuilder(
        listenable: session,
        builder: (context, _) => AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          child: switch (session.status) {
            SessionStatus.restoring => const _Splash(),
            SessionStatus.loggedOut => LoginScreen(session: session),
            SessionStatus.loggedIn => ChatListScreen(session: session),
          },
        ),
      ),
    );
  }
}

class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}
