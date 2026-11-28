import 'package:material_ui/material_ui.dart';

/// Initials on a stable colour derived from [seed]. Image avatars come later
/// (they need authenticated media from the Rust side).
class InitialsAvatar extends StatelessWidget {
  const InitialsAvatar({
    super.key,
    required this.name,
    required this.seed,
    this.size = 48,
  });

  final String name;
  final String seed;
  final double size;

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

  @override
  Widget build(BuildContext context) {
    final color = _palette[seed.hashCode.abs() % _palette.length];
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: color,
      child: Text(
        _initials,
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w600,
          fontSize: size * 0.36,
        ),
      ),
    );
  }
}
