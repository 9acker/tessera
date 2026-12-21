import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:video_player_media_kit/video_player_media_kit.dart';

import 'app.dart';
import 'emoji_font.dart';
import 'perf.dart';
import 'src/rust/frb_generated.dart';
import 'state/accounts.dart';
import 'state/appearance.dart';
import 'state/push.dart';
import 'state/share.dart';
import 'widgets/about.dart';

Future<void> main(List<String> args) async {
  Perf.appStart; // start the clock
  WidgetsFlutterBinding.ensureInitialized();
  final emojiFont = loadEmojiFont();
  await RustLib.init();
  Perf.mark('rust ready', Perf.appStart);
  final accounts = await Accounts.open(appearance: await Appearance.open());

  // On Android, a push can start the app without UI: then only show it.
  final background = args.contains(backgroundArg);
  if (Platform.isAndroid) {
    await PushService(accounts, background: background).start();
  }
  if (background) return;

  // Linux plays video and audio through libmpv; Android keeps ExoPlayer;
  // Windows opens them in the system player (PlayerPlatform.inApp).
  VideoPlayerMediaKit.ensureInitialized(linux: true);
  registerLicenses();
  await emojiFont;
  Perf.watchFrames();
  runApp(TesseraApp(accounts: accounts));
  SharedFiles.start();
  await accounts.restore();
}
