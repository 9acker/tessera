import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tessera/app.dart';
import 'package:tessera/src/rust/frb_generated.dart';
import 'package:tessera/state/accounts.dart';
import 'package:tessera/state/session.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());

  testWidgets('shows the login screen when nobody is logged in', (
    tester,
  ) async {
    final session = SessionController(dataDir: () async => '/tmp/tessera-it')
      ..status = SessionStatus.loggedOut;
    await tester.pumpWidget(TesseraApp(accounts: Accounts.single(session)));
    await tester.pumpAndSettle();
    expect(find.text('Welcome to Tessera'), findsOneWidget);
  });
}
