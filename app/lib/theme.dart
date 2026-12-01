import 'package:material_ui/material_ui.dart';

/// Brand colour; everything else is derived from it.
const tesseraSeed = Color(0xFF2E7D6B);

ThemeData buildTheme(Brightness brightness) {
  final scheme = ColorScheme.fromSeed(
    seedColor: tesseraSeed,
    brightness: brightness,
  );
  // Button labels start from the theme's own text style, so they keep its font
  // family (a bare TextStyle would get the platform's default font).
  final labelLarge = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
  ).textTheme.labelLarge!;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    visualDensity: VisualDensity.standard,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: labelLarge.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

/// Filled buttons are full width by default (screens like login); in a
/// dialog's actions they sit next to "Cancel" instead.
final dialogFilledButton = FilledButton.styleFrom(
  minimumSize: const Size(64, 40),
);
