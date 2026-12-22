import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Family names of the bundled emoji fonts.
const _emoji = 'Tessera Emoji';
const _keycaps = 'Tessera Emoji Keycaps';

/// On Linux, Flutter's text styles fall back to a list of desktop fonts
/// (Typography's Helsinki list: Ubuntu, Adwaita Sans, Cantarell, DejaVu Sans,
/// …); these draw many emoji in black and white (Adwaita Sans ❤, DejaVu Sans
/// even 😀), and what fontconfig adds after that depends on the installed fonts.
/// So Linux brings Noto Color Emoji (the font Android uses) and puts it first.
/// The theme's list replaces Flutter's, so it repeats that one after it.
///
/// `scripts/emoji-font` makes the two files: the emoji font has no character
/// mappings for text characters (space, digits, `#`, `*`, ©, ®, ™), so text
/// stays in the text font; keycaps (1️⃣) need those, so they come from a small
/// second font after the text fonts. Other platforms keep their system emoji.
List<String>? get emojiFontFallback =>
    defaultTargetPlatform == TargetPlatform.linux ? _linuxFallback : null;

const _linuxFallback = [
  _emoji,
  'Ubuntu',
  'Adwaita Sans',
  'Cantarell',
  _keycaps,
  'DejaVu Sans',
  'Liberation Sans',
  'Arial',
];

/// Loads the bundled emoji fonts (Linux only; the assets exist only there).
Future<void> loadEmojiFont() async {
  if (defaultTargetPlatform != TargetPlatform.linux) return;
  try {
    await Future.wait([
      (FontLoader(
        _emoji,
      )..addFont(rootBundle.load('assets/fonts/Noto-COLRv1.ttf'))).load(),
      (FontLoader(_keycaps)
            ..addFont(rootBundle.load('assets/fonts/Noto-COLRv1-keycaps.ttf')))
          .load(),
    ]);
  } catch (e) {
    debugPrint('emoji font not loaded: $e');
  }
}
