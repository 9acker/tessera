import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tessera/widgets/about.dart';

void main() {
  test(
    'licenses page has Tessera with the OpenSSL exception, and Rust crates',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      registerLicenses();
      final entries = await LicenseRegistry.licenses.toList();
      String textOf(LicenseEntry e) =>
          e.paragraphs.map((p) => p.text).join('\n');

      final tessera = entries.firstWhere((e) => e.packages.contains('Tessera'));
      final text = textOf(tessera);
      expect(text, contains('either version 3 of the License'));
      expect(text, contains('OpenSSL or BoringSSL'));
      expect(text, contains('TERMS AND CONDITIONS')); // the full GPL text

      final crates = {for (final e in entries) ...e.packages};
      expect(crates, containsAll(['matrix-sdk', 'tokio', 'ruma']));
      expect(crates, isNot(contains('tessera-core')));
    },
  );

  testWidgets('settings tile shows the version and the GPL notice', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'Tessera',
      packageName: 'chat.tessera.tessera',
      version: '0.1.7',
      buildNumber: '42',
      buildSignature: '',
    );
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: AboutTile())),
    );
    await tester.pumpAndSettle();
    expect(find.text('About Tessera 0.1.7'), findsOneWidget);

    await tester.tap(find.text('About Tessera 0.1.7'));
    await tester.pumpAndSettle();
    expect(find.textContaining('GNU GPL, version 3 or later'), findsOneWidget);
    expect(find.text('Source code'), findsOneWidget);
  });
}
