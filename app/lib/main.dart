import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'perf.dart';
import 'src/rust/frb_generated.dart';
import 'state/session.dart';

Future<void> main() async {
  Perf.appStart; // start the clock
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  Perf.mark('rust ready', Perf.appStart);
  Perf.watchFrames();
  final session = SessionController();
  runApp(TesseraApp(session: session));
  await session.restore();
}
