import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where Tessera's source code is published (the GPL asks to say so).
const sourceUrl = 'https://github.com/9acker/tessera';

const _copyright = 'Copyright © 2026 The Tessera contributors';

/// Tessera's licence notice, with the additional permission for OpenSSL-licensed
/// code (BoringSSL in `webcrypto`, used by UnifiedPush). Same text as README.md.
const licenseNotice = '''Tessera is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version.

Tessera is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more details.

Additional permission under GNU GPL version 3 section 7: If you modify this Program, or any covered work, by linking or combining it with OpenSSL or BoringSSL (or a modified version of those libraries), containing parts covered by the terms of the OpenSSL License or the SSLeay License, the licensors of this Program grant you additional permission to convey the resulting work. Corresponding Source for a non-source form of such a combination shall include the source code for the parts of OpenSSL or BoringSSL used as well as that of the covered work.''';

/// Adds Tessera's own licence and the Rust crates' to Flutter's licence page
/// (it collects the Dart packages' itself). Read only when the page opens.
void registerLicenses() {
  LicenseRegistry.addLicense(() async* {
    final gpl = await rootBundle.loadString('assets/licenses/GPL-3.0.txt');
    yield LicenseEntryWithLineBreaks(const [
      'Tessera',
    ], '$_copyright\n\n$licenseNotice\n\n$gpl');
    final rust = jsonDecode(
      await rootBundle.loadString('assets/licenses/rust.json'),
    );
    for (final entry in rust as List) {
      yield LicenseEntryWithLineBreaks(
        (entry['crates'] as List).cast<String>(),
        entry['text'] as String,
      );
    }
    // The bundled emoji font (lib/emoji_font.dart; Linux only).
    if (defaultTargetPlatform == TargetPlatform.linux) {
      yield LicenseEntryWithLineBreaks(
        const ['Noto Color Emoji'],
        await rootBundle.loadString('assets/fonts/OFL-1.1-NotoColorEmoji.txt'),
      );
    }
  });
}

/// Settings entry: version, licence, source code, and the licences page.
class AboutTile extends StatelessWidget {
  const AboutTile({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PackageInfo>(
      future: PackageInfo.fromPlatform(),
      builder: (context, info) {
        final version = info.data?.version;
        return AboutListTile(
          icon: const Icon(Icons.info_outline),
          applicationName: 'Tessera',
          applicationVersion: version,
          applicationLegalese:
              '$_copyright\nFree software under the GNU GPL, version 3 or '
              'later. It comes with no warranty.',
          aboutBoxChildren: [
            const SizedBox(height: 16),
            TextButton.icon(
              icon: const Icon(Icons.code),
              label: const Text('Source code'),
              onPressed: () => launchUrl(
                Uri.parse(sourceUrl),
                mode: LaunchMode.externalApplication,
              ),
            ),
          ],
          child: Text(
            version == null ? 'About Tessera' : 'About Tessera $version',
          ),
        );
      },
    );
  }
}
