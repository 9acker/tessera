import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Family name of the bundled emoji font.
const _family = 'Tessera Emoji';

/// What fontconfig falls back to for emoji on Linux depends on the fonts
/// installed: often Symbola or the monochrome Noto Emoji, hard to make out. So
/// Linux brings Noto Color Emoji (the font Android uses) and puts it first in the
/// theme's fallback list; other platforms keep their system emoji.
List<String>? get emojiFontFallback =>
    defaultTargetPlatform == TargetPlatform.linux ? const [_family] : null;

/// Loads the bundled emoji font (Linux only; the asset exists only there).
Future<void> loadEmojiFont() async {
  if (defaultTargetPlatform != TargetPlatform.linux) return;
  try {
    await (FontLoader(
      _family,
    )..addFont(rootBundle.load('assets/fonts/Noto-COLRv1.ttf'))).load();
  } catch (e) {
    debugPrint('emoji font not loaded: $e');
  }
}
