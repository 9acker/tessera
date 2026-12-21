import 'package:material_ui/material_ui.dart';

import 'emoji_font.dart';

/// Lapis blue: the default accent. The user can pick any other in Settings.
const defaultAccent = Color(0xFF2F4FA8);

/// Corner radius of bubbles, fields, buttons and chips: square-ish tiles
/// ("Mosaik" look) rather than round bubbles.
const tileRadius = 6.0;

/// The corner where messages of one sender meet.
const tileRadiusTight = 2.0;

/// Avatars are rounded squares; their radius relative to their size.
const avatarRadiusFactor = 0.28;

/// Colours the Material scheme has no slot for.
class TesseraColors extends ThemeExtension<TesseraColors> {
  const TesseraColors({
    required this.ownBubble,
    required this.onOwnBubble,
    required this.otherBubble,
    required this.onOtherBubble,
    required this.otherBorder,
    required this.chatBackground,
    required this.chatGrid,
  });

  /// Own messages: the accent itself.
  final Color ownBubble;
  final Color onOwnBubble;

  /// Others' messages: a light tile with a thin border.
  final Color otherBubble;
  final Color onOtherBubble;
  final Color otherBorder;

  /// Behind the timeline, with a fine grid of [chatGrid] lines.
  final Color chatBackground;
  final Color chatGrid;

  static TesseraColors of(BuildContext context) =>
      Theme.of(context).extension<TesseraColors>()!;

  @override
  TesseraColors copyWith() => this;

  @override
  TesseraColors lerp(TesseraColors? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return TesseraColors(
      ownBubble: l(ownBubble, other.ownBubble),
      onOwnBubble: l(onOwnBubble, other.onOwnBubble),
      otherBubble: l(otherBubble, other.otherBubble),
      onOtherBubble: l(onOtherBubble, other.onOtherBubble),
      otherBorder: l(otherBorder, other.otherBorder),
      chatBackground: l(chatBackground, other.chatBackground),
      chatGrid: l(chatGrid, other.chatGrid),
    );
  }
}

/// White or near-black, whichever reads better on [color].
Color readableOn(Color color) =>
    ThemeData.estimateBrightnessForColor(color) == Brightness.dark
    ? Colors.white
    : const Color(0xFF14161C);

ThemeData buildTheme(Brightness brightness, {Color accent = defaultAccent}) {
  final dark = brightness == Brightness.dark;
  // Fidelity keeps the primary close to the chosen colour, also for bright ones.
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.fidelity,
  );
  final colors = TesseraColors(
    ownBubble: accent,
    onOwnBubble: readableOn(accent),
    otherBubble: dark
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerLowest,
    onOtherBubble: scheme.onSurface,
    otherBorder: scheme.outlineVariant.withValues(alpha: dark ? 0.5 : 0.8),
    chatBackground: dark
        ? scheme.surfaceContainerLowest
        : scheme.surfaceContainer,
    chatGrid: dark
        ? Colors.white.withValues(alpha: 0.025)
        : accent.withValues(alpha: 0.07),
  );
  const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(tileRadius)),
  );
  // Button labels start from the theme's own text style, so they keep its font
  // family (a bare TextStyle would get the platform's default font).
  final labelLarge = ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamilyFallback: emojiFontFallback,
  ).textTheme.labelLarge!;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamilyFallback: emojiFontFallback,
    visualDensity: VisualDensity.standard,
    extensions: [colors],
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: const OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(tileRadius)),
        borderSide: BorderSide.none,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
        shape: shape,
        textStyle: labelLarge.copyWith(
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: shape),
    ),
    segmentedButtonTheme: const SegmentedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(shape)),
    ),
    dialogTheme: const DialogThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
      ),
    ),
    popupMenuTheme: const PopupMenuThemeData(shape: shape),
    chipTheme: const ChipThemeData(shape: shape),
    cardTheme: const CardThemeData(shape: shape),
    snackBarTheme: const SnackBarThemeData(shape: shape),
  );
}

/// Filled buttons are full width by default (screens like login); in a
/// dialog's actions they sit next to "Cancel" instead.
final dialogFilledButton = FilledButton.styleFrom(
  minimumSize: const Size(64, 40),
);
