import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'mxc_image.dart';

/// A rounded-square avatar: the picture at [image] (a media handle) when there is one,
/// otherwise initials on a stable colour derived from [seed]. The initials also
/// show while the picture loads or if it fails.
class InitialsAvatar extends StatelessWidget {
  const InitialsAvatar({
    super.key,
    required this.name,
    required this.seed,
    this.size = 48,
    this.image,
  });

  final String name;
  final String seed;
  final double size;
  final String? image;

  static const _palette = [
    Color(0xFF2E7D6B),
    Color(0xFF3F6FD8),
    Color(0xFF8E4EC6),
    Color(0xFFD0476B),
    Color(0xFFDB7B2B),
    Color(0xFF3E8E41),
    Color(0xFF00838F),
    Color(0xFF6D4C41),
  ];

  String get _initials {
    final words = name
        .replaceAll(RegExp(r'[#@!]'), '')
        .trim()
        .split(RegExp(r'\s+'));
    final letters = words
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w.characters.first);
    final s = letters.join().toUpperCase();
    return s.isEmpty ? '?' : s;
  }

  /// Stable per [seed] across runs (`String.hashCode` is not guaranteed to be).
  static Color colorFor(String seed) {
    var h = 0;
    for (final c in seed.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _palette[h % _palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final color = colorFor(seed);
    final shape = BorderRadius.circular(size * avatarRadiusFactor);
    final initials = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color, borderRadius: shape),
      child: Text(
        _initials,
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w600,
          fontSize: size * 0.36,
        ),
      ),
    );
    final image = this.image;
    if (image == null || image.isEmpty) return initials;
    final px = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    return ClipRRect(
      borderRadius: shape,
      child: MxcImage(
        handle: image,
        maxSize: px,
        width: size,
        height: size,
        placeholder: initials,
      ),
    );
  }
}
