import 'package:material_ui/material_ui.dart';

import '../state/appearance.dart';
import '../theme.dart';

/// Ready-made accents; any other colour comes from [pickAccent].
const accentSwatches = [
  (defaultAccent, 'Lapis'),
  (Color(0xFF0E6E8C), 'Petrol'),
  (Color(0xFF2E7D6B), 'Teal'),
  (Color(0xFF5B7F2A), 'Moss'),
  (Color(0xFFA87A12), 'Ochre'),
  (Color(0xFFB5562B), 'Copper'),
  (Color(0xFFC2416B), 'Rose'),
  (Color(0xFF7A3E8E), 'Plum'),
  (Color(0xFF4A5263), 'Graphite'),
];

/// Light/dark mode and accent colour, for the settings.
class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, required this.appearance});
  final Appearance appearance;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appearance,
      builder: (context, _) {
        final accent = appearance.accent.toARGB32();
        final custom = !accentSwatches.any((s) => s.$1.toARGB32() == accent);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<ThemeMode>(
                key: const ValueKey('theme-mode'),
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: ThemeMode.system,
                    label: Text('System'),
                    icon: Icon(Icons.brightness_auto_outlined),
                  ),
                  ButtonSegment(
                    value: ThemeMode.light,
                    label: Text('Light'),
                    icon: Icon(Icons.light_mode_outlined),
                  ),
                  ButtonSegment(
                    value: ThemeMode.dark,
                    label: Text('Dark'),
                    icon: Icon(Icons.dark_mode_outlined),
                  ),
                ],
                selected: {appearance.mode},
                onSelectionChanged: (s) => appearance.mode = s.single,
              ),
              const SizedBox(height: 16),
              Text(
                'Accent colour',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final (color, name) in accentSwatches)
                    _Swatch(
                      key: ValueKey('accent-$name'),
                      color: color,
                      label: name,
                      selected: color.toARGB32() == accent,
                      onTap: () => appearance.accent = color,
                    ),
                  _Swatch(
                    key: const ValueKey('accent-custom'),
                    color: custom ? appearance.accent : null,
                    label: 'Other colour',
                    selected: custom,
                    onTap: () async {
                      final c = await pickAccent(context, appearance.accent);
                      if (c != null) appearance.accent = c;
                    },
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    super.key,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  /// `null`: the "any colour" swatch before one is chosen.
  final Color? color;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = this.color;
    final radius = BorderRadius.circular(40 * avatarRadiusFactor);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: radius,
              color: color,
              gradient: color == null
                  ? const SweepGradient(
                      colors: [
                        Color(0xFFD0476B),
                        Color(0xFFDB7B2B),
                        Color(0xFFA8A012),
                        Color(0xFF3E8E41),
                        Color(0xFF0E6E8C),
                        Color(0xFF2F4FA8),
                        Color(0xFF7A3E8E),
                        Color(0xFFD0476B),
                      ],
                    )
                  : null,
              border: Border.all(
                color: selected ? scheme.onSurface : Colors.transparent,
                width: 2.5,
              ),
            ),
            child: selected
                ? Icon(
                    Icons.check,
                    size: 20,
                    color: readableOn(color ?? Colors.grey),
                  )
                : color == null
                ? const Icon(Icons.colorize, size: 18, color: Colors.white)
                : null,
          ),
        ),
      ),
    );
  }
}

/// Any colour: hue, colourfulness and lightness, with a preview of an own
/// message in it. `null` when cancelled.
Future<Color?> pickAccent(BuildContext context, Color initial) =>
    showDialog<Color>(
      context: context,
      builder: (_) => _PickerDialog(initial: initial),
    );

class _PickerDialog extends StatefulWidget {
  const _PickerDialog({required this.initial});
  final Color initial;

  @override
  State<_PickerDialog> createState() => _PickerDialogState();
}

class _PickerDialogState extends State<_PickerDialog> {
  late HSLColor _hsl = HSLColor.fromColor(widget.initial);

  /// Very light or dark accents make poor bubbles and buttons.
  static const _minL = 0.2, _maxL = 0.7;

  @override
  void initState() {
    super.initState();
    _hsl = _hsl.withLightness(_hsl.lightness.clamp(_minL, _maxL));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = _hsl.toColor();
    final on = readableOn(color);
    final hex =
        '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return AlertDialog(
      title: const Text('Accent colour'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(tileRadius),
                ),
                child: Text(
                  'This is how your messages look',
                  style: TextStyle(color: on),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              hex,
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 8),
            _Slider(
              key: const ValueKey('accent-hue'),
              label: 'Hue',
              value: _hsl.hue,
              max: 360,
              track: [
                for (var h = 0; h <= 360; h += 60)
                  HSLColor.fromAHSL(1, h.toDouble(), 0.6, 0.45).toColor(),
              ],
              onChanged: (v) => setState(() => _hsl = _hsl.withHue(v)),
            ),
            _Slider(
              key: const ValueKey('accent-saturation'),
              label: 'Colourfulness',
              value: _hsl.saturation,
              max: 1,
              track: [
                _hsl.withSaturation(0).toColor(),
                _hsl.withSaturation(1).toColor(),
              ],
              onChanged: (v) => setState(() => _hsl = _hsl.withSaturation(v)),
            ),
            _Slider(
              key: const ValueKey('accent-lightness'),
              label: 'Lightness',
              value: _hsl.lightness,
              min: _minL,
              max: _maxL,
              track: [
                _hsl.withLightness(_minL).toColor(),
                _hsl.withLightness(_maxL).toColor(),
              ],
              onChanged: (v) => setState(() => _hsl = _hsl.withLightness(v)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: dialogFilledButton,
          onPressed: () => Navigator.pop(context, color),
          child: const Text('Use'),
        ),
      ],
    );
  }
}

/// A slider over a gradient of what its values look like.
class _Slider extends StatelessWidget {
  const _Slider({
    super.key,
    required this.label,
    required this.value,
    required this.track,
    required this.onChanged,
    this.min = 0,
    required this.max,
  });
  final String label;
  final double value, min, max;
  final List<Color> track;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Text(label, style: theme.textTheme.labelMedium),
        ),
        Stack(
          alignment: Alignment.center,
          children: [
            Container(
              height: 12,
              margin: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                gradient: LinearGradient(colors: track),
              ),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: Colors.transparent,
                inactiveTrackColor: Colors.transparent,
                thumbColor: theme.colorScheme.onSurface,
                overlayColor: theme.colorScheme.onSurface.withValues(
                  alpha: 0.1,
                ),
              ),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                semanticFormatterCallback: (v) =>
                    '$label ${((v - min) / (max - min) * 100).round()} %',
                onChanged: onChanged,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
