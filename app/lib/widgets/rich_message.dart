import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../src/rust/api/timeline.dart';
import 'mxc_image.dart';

/// Opens links; replaceable in tests.
typedef LinkOpener = Future<void> Function(String url);

/// What tapping a link does app-wide (tests swap it out).
LinkOpener linkOpener = openExternalLink;

Future<void> openExternalLink(String url) async {
  final uri = Uri.tryParse(url);
  const allowed = {'https', 'http', 'mailto'};
  if (uri == null || !allowed.contains(uri.scheme.toLowerCase())) {
    return;
  }
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Formatted message text: blocks of styled spans with custom emoji and mentions.
class RichMessage extends StatefulWidget {
  const RichMessage({
    super.key,
    required this.blocks,
    required this.style,
    this.jumbo = false,
    this.ownUserId,
    this.openLink,
    this.openUser,
  });

  /// Tapping a mention opens that person; without, mentions act as links.
  final void Function(String userId)? openUser;

  final List<RichBlock> blocks;
  final TextStyle style;

  /// Only a few emoji: draw them large.
  final bool jumbo;

  /// Mentions of this user are highlighted.
  final String? ownUserId;

  /// Defaults to [linkOpener].
  final LinkOpener? openLink;

  @override
  State<RichMessage> createState() => _RichMessageState();
}

class _RichMessageState extends State<RichMessage> {
  /// Spoilers the user tapped to reveal, by (block, span) index.
  final _revealed = <(int, int)>{};
  final _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  TapGestureRecognizer _tap(VoidCallback onTap) {
    final r = TapGestureRecognizer()..onTap = onTap;
    _recognizers.add(r);
    return r;
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    final base = widget.jumbo
        ? widget.style.copyWith(fontSize: 42, height: 1.15)
        : widget.style;
    final children = <Widget>[];
    for (var b = 0; b < widget.blocks.length; b++) {
      children.add(_block(context, b, widget.blocks[b], base));
    }
    if (children.length == 1) return children.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: children,
    );
  }

  Widget _block(
    BuildContext context,
    int index,
    RichBlock block,
    TextStyle base,
  ) {
    final scheme = Theme.of(context).colorScheme;
    Widget content;
    switch (block.kind) {
      case RichBlockKind.rule:
        content = Divider(height: 8, color: base.color?.withValues(alpha: 0.3));
      case RichBlockKind.code:
        content = Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Text(
              block.spans.map((s) => s.text).join(),
              style: base.copyWith(
                fontFamily: 'monospace',
                fontSize: (base.fontSize ?? 15) - 1.5,
                height: 1.4,
              ),
            ),
          ),
        );
      case RichBlockKind.heading:
        final scale = switch (block.level) {
          1 => 1.45,
          2 => 1.3,
          3 => 1.15,
          _ => 1.05,
        };
        content = Text.rich(
          _spans(
            context,
            index,
            block,
            base.copyWith(
              fontWeight: FontWeight.w700,
              fontSize: (base.fontSize ?? 15) * scale,
            ),
          ),
        );
      case RichBlockKind.listItem:
        final marker = block.number != null
            ? '${block.number}.'
            : (block.level.isEven ? '•' : '◦');
        content = Padding(
          padding: EdgeInsets.only(left: 4 + block.level * 16.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: block.number != null ? 24 : 16,
                child: Text(marker, style: base),
              ),
              Flexible(child: Text.rich(_spans(context, index, block, base))),
            ],
          ),
        );
      case RichBlockKind.paragraph:
        content = Text.rich(_spans(context, index, block, base));
    }
    for (var q = 0; q < block.quoteDepth; q++) {
      content = Container(
        padding: const EdgeInsets.only(left: 10),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: base.color?.withValues(alpha: 0.35) ?? scheme.outline,
              width: 3,
            ),
          ),
        ),
        child: content,
      );
    }
    return content;
  }

  TextSpan _spans(
    BuildContext context,
    int blockIndex,
    RichBlock block,
    TextStyle base,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final fontSize = base.fontSize ?? 15;
    final children = <InlineSpan>[];
    for (var i = 0; i < block.spans.length; i++) {
      final s = block.spans[i];
      if (s.emoteUrl != null) {
        final size = widget.jumbo ? 48.0 : fontSize * 1.45;
        final px = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Tooltip(
              message: s.emoteShortcode ?? '',
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: MxcImage(
                  transparent: true,
                  handle: s.emoteUrl!,
                  maxSize: px,
                  animated: true,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  semanticLabel: s.emoteShortcode,
                  placeholder: Text(
                    s.emoteShortcode ?? '',
                    style: base.copyWith(fontSize: fontSize * 0.8),
                  ),
                ),
              ),
            ),
          ),
        );
        continue;
      }
      var style = base.copyWith(
        fontWeight: s.bold ? FontWeight.w700 : null,
        fontStyle: s.italic ? FontStyle.italic : null,
        decoration: TextDecoration.combine([
          if (s.underline || s.link != null) TextDecoration.underline,
          if (s.strike) TextDecoration.lineThrough,
        ]),
      );
      if (s.code) {
        style = style.copyWith(
          fontFamily: 'monospace',
          fontSize: fontSize - 1,
          backgroundColor: scheme.onSurface.withValues(alpha: 0.08),
        );
      }
      if (s.link != null) {
        style = style.copyWith(
          color: scheme.primary,
          decorationColor: scheme.primary,
        );
      }
      if (s.mention != null) {
        final me = s.mention == widget.ownUserId;
        style = style.copyWith(
          fontWeight: FontWeight.w600,
          color: me ? scheme.onTertiaryContainer : scheme.primary,
          backgroundColor: me
              ? scheme.tertiaryContainer
              : scheme.primary.withValues(alpha: 0.12),
        );
      }
      final key = (blockIndex, i);
      if (s.spoiler && !_revealed.contains(key)) {
        children.add(
          TextSpan(
            text: s.text,
            style: style.copyWith(
              color: Colors.transparent,
              backgroundColor: base.color?.withValues(alpha: 0.85),
            ),
            recognizer: _tap(() => setState(() => _revealed.add(key))),
            semanticsLabel: 'Spoiler, tap to reveal',
          ),
        );
        continue;
      }
      final link = s.link;
      final mention = s.mention;
      final openUser = widget.openUser;
      final VoidCallback? onTap = mention != null && openUser != null
          ? () => openUser(mention)
          : link != null
          ? () => (widget.openLink ?? linkOpener)(link)
          : null;
      children.add(
        TextSpan(
          text: s.text,
          style: style,
          recognizer: onTap == null ? null : _tap(onTap),
          mouseCursor: onTap == null ? null : SystemMouseCursors.click,
        ),
      );
    }
    return TextSpan(children: children);
  }
}
