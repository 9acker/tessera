import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'app.dart';
import 'perf.dart';
import 'src/rust/frb_generated.dart';
import 'state/push.dart';
import 'state/session.dart';

Future<void> main(List<String> args) async {
  Perf.appStart; // start the clock
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  Perf.mark('rust ready', Perf.appStart);
  final session = SessionController();

  // On Android, a push can start the app without UI: then only show it.
  final background = args.contains(backgroundArg);
  if (Platform.isAndroid) {
    await PushService(session, background: background).start();
  }
  if (background) return;

  // Desktop plays video and audio through libmpv; Android keeps ExoPlayer.
  VideoPlayerMediaKit.ensureInitialized(linux: true, windows: true);
  Perf.watchFrames();
  runApp(TesseraApp(session: session));
  await session.restore();
}
