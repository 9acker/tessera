import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'src/rust/frb_generated.dart';
import 'state/session.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final session = SessionController();
  runApp(TesseraApp(session: session));
  await session.restore();
}
