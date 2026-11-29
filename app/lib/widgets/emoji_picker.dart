import 'package:material_ui/material_ui.dart';

import '../src/rust/api/emoji.dart';
import '../src/rust/api/timeline.dart';
import 'emoji_data.dart';
import '../state/pack_usage.dart';
import 'mxc_image.dart';

/// Sticker tiles in the picker: cell size and the image inside it (logical px).
const stickerCell = 104.0;
const stickerImage = stickerCell - 8;

/// Warms up the frames of the stickers the picker shows first on its Stickers tab
/// (the pack it would open on), so opening it is instant. Background priority;
/// the keys match what the picker's tiles ask for.
void prefetchPickerStickers(
  BuildContext context,
  List<ImagePack> packs, {
  int count = 12,
}) {
  final media = MediaScope.maybeOf(context);
  if (media == null) return;
  final usage = PackUsageScope.maybeOf(context);
  final stickerPacks = [
    for (final p in packs)
      if (p.items.any((i) => i.sticker)) p,
  ];
  if (stickerPacks.isEmpty) return;
  final chosen = EmojiPickerState.lastPack[PickerTab.stickers];
  final recent = PackUsage.sortByRecent(
    stickerPacks,
    (p) => p,
    usage?.snapshot() ?? const {},
  );
  final pack = recent.firstWhere(
    (p) => packKey(p) == chosen,
    orElse: () => recent.first,
  );
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final maxSize = (stickerCell * dpr).ceil();
  final box = Size(stickerImage * dpr, stickerImage * dpr);
  for (final item in pack.items.where((i) => i.sticker).take(count)) {
    media.get(item.url, maxSize: maxSize, animated: true).then((bytes) {
      if (bytes.isEmpty) return;
      if (isJpeg(bytes)) {
        // A still image's plain thumbnail; the tile will use the original.
        media.get(item.url).then((original) {
          if (original.isEmpty) return;
          media.frames.prefetch(
            mediaFramesKey(item.url, null),
            original,
            box: box,
          );
        }, onError: (Object _) {});
        return;
      }
      media.frames.prefetch(mediaFramesKey(item.url, maxSize), bytes, box: box);
    }, onError: (Object _) {});
  }
}

enum PickerTab { emoji, custom, stickers }

/// Standard emoji, the user's custom emoji and stickers, with search.
class EmojiPicker extends StatefulWidget {
  const EmojiPicker({
    super.key,
    required this.packs,
    required this.onEmoji,
    required this.onCustomEmoji,
    this.onSticker,
    this.isEverywhere,
    this.onSetEverywhere,
  });

  final List<ImagePack> packs;

  /// Whether a pack is offered in all chats; defaults to the pack's own flag.
  final bool Function(ImagePack)? isEverywhere;

  /// Lets room packs be offered in all chats; hidden when `null`.
  final void Function(ImagePack, bool enabled)? onSetEverywhere;
  final void Function(String emoji) onEmoji;
  final void Function(PackItem) onCustomEmoji;

  /// `null` hides the stickers tab (picking a reaction).
  final void Function(PackItem)? onSticker;

  @override
  State<EmojiPicker> createState() => EmojiPickerState();
}

class EmojiPickerState extends State<EmojiPicker> {
  /// Remembered while the app runs, so sticker users land on stickers.
  static PickerTab lastTab = PickerTab.emoji;

  /// The pack last shown per tab, also remembered while the app runs.
  static final lastPack = <PickerTab, String>{};

  late PickerTab _tab = _allowed(lastTab);

  bool get _withStickers => widget.onSticker != null;

  PickerTab _allowed(PickerTab t) =>
      t == PickerTab.stickers && !_withStickers ? PickerTab.emoji : t;
  String _query = '';

  void _select(PickerTab tab) => setState(() {
    _tab = tab;
    // The composer's picker remembers; a reaction picker only follows.
    if (_withStickers) lastTab = tab;
  });

  static String packId(ImagePack p) => packKey(p);

  /// When packs were last used, as of opening the picker: the order shouldn't
  /// shift under the pointer while it's open.
  Map<String, int> _recent = const {};
  PackUsage? _usage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final usage = PackUsageScope.maybeOf(context);
    if (!identical(usage, _usage)) {
      _usage = usage;
      _recent = usage?.snapshot() ?? const {};
    }
  }

  bool get _searching => _query.trim().isNotEmpty;

  /// What the pack tabs show: everything when searching, else the selected pack.
  List<(ImagePack, List<PackItem>)> _shownSections(
    List<(ImagePack, List<PackItem>)> all,
  ) {
    if (_searching || all.isEmpty) return all;
    final selected = lastPack[_tab];
    return [
      all.firstWhere((s) => packId(s.$1) == selected, orElse: () => all.first),
    ];
  }

  /// Packs with items for [stickers] (or custom emoji) matching the search.
  List<(ImagePack, List<PackItem>)> _packSections({required bool stickers}) {
    final q = _query.trim().toLowerCase();
    final seen = <String>{};
    final out = <(ImagePack, List<PackItem>)>[];
    for (final p in widget.packs) {
      final items = p.items.where((i) {
        if (stickers ? !i.sticker : !i.emoticon) return false;
        // The same image in several packs shows once, under its first pack.
        if (!seen.add('${i.url}|${i.shortcode}')) return false;
        return q.isEmpty ||
            i.shortcode.toLowerCase().contains(q) ||
            i.description.toLowerCase().contains(q);
      }).toList();
      if (items.isNotEmpty) out.add((p, items));
    }
    return out;
  }

  List<(String, List<UnicodeEmoji>)> get _emojiSections {
    final q = _query.trim().toLowerCase();
    final byCategory = <EmojiCategory, List<UnicodeEmoji>>{};
    for (final e in StandardEmoji.all) {
      final matches =
          q.isEmpty ||
          e.name.contains(q) ||
          e.shortcodes.any((c) => c.contains(q));
      if (!matches) continue;
      byCategory.putIfAbsent(e.category, () => []).add(e);
    }
    return [
      for (final MapEntry(key: c, value: list) in byCategory.entries)
        (StandardEmoji.categoryNames[c] ?? '', list),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stickers = _tab == PickerTab.stickers;
    final packs = _tab == PickerTab.emoji
        ? const <(ImagePack, List<PackItem>)>[]
        : PackUsage.sortByRecent(
            _packSections(stickers: stickers),
            (s) => s.$1,
            _recent,
          );
    final shown = _shownSections(packs);
    final sliver = switch (_tab) {
      PickerTab.emoji => _emojiSlivers(context),
      PickerTab.custom ||
      PickerTab.stickers => _packSlivers(context, shown, stickers: stickers),
    };
    final showBar = packs.length > 1 && !_searching;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: 340,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: SegmentedButton<PickerTab>(
                segments: [
                  const ButtonSegment(
                    value: PickerTab.emoji,
                    label: Text('Emoji'),
                  ),
                  const ButtonSegment(
                    value: PickerTab.custom,
                    label: Text('Custom'),
                  ),
                  if (_withStickers)
                    const ButtonSegment(
                      value: PickerTab.stickers,
                      label: Text('Stickers'),
                    ),
                ],
                selected: {_tab},
                showSelectedIcon: false,
                onSelectionChanged: (v) => _select(v.first),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search',
                  prefixIcon: Icon(Icons.search, size: 20),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 10),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            if (showBar)
              _packBar(
                context,
                packs,
                selected: shown.first.$1,
                stickers: stickers,
              ),
            Expanded(
              child: sliver.isEmpty
                  ? _Empty(tab: _tab, searching: _query.trim().isNotEmpty)
                  : CustomScrollView(slivers: sliver),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context, String title, {ImagePack? pack}) {
    final theme = Theme.of(context);
    final toggle = widget.onSetEverywhere;
    Widget? action;
    if (pack != null && pack.roomId != null && toggle != null) {
      final on = widget.isEverywhere?.call(pack) ?? pack.everywhere;
      action = TextButton.icon(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => toggle(pack, !on),
        icon: Icon(
          on ? Icons.check_circle : Icons.add_circle_outline,
          size: 18,
        ),
        label: Text(on ? 'In all chats' : 'Use in all chats'),
      );
    }
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        12,
        action == null ? 10 : 2,
        4,
        action == null ? 4 : 0,
      ),
      sliver: SliverToBoxAdapter(
        child: Row(
          children: [
            Expanded(child: Text(title, style: theme.textTheme.labelLarge)),
            ?action,
          ],
        ),
      ),
    );
  }

  List<Widget> _emojiSlivers(BuildContext context) => [
    for (final (title, list) in _emojiSections) ...[
      _header(context, title),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 44,
          ),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final e = list[i];
            return Tooltip(
              message: e.shortcodes.isEmpty
                  ? e.name
                  : ':${e.shortcodes.first}:',
              waitDuration: const Duration(milliseconds: 600),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => widget.onEmoji(e.emoji),
                child: Center(
                  child: Text(e.emoji, style: const TextStyle(fontSize: 26)),
                ),
              ),
            );
          },
        ),
      ),
    ],
  ];

  /// One small button per pack (its avatar, else its first image).
  Widget _packBar(
    BuildContext context,
    List<(ImagePack, List<PackItem>)> packs, {
    required ImagePack selected,
    required bool stickers,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        children: [
          for (final (pack, items) in packs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Tooltip(
                message: pack.name,
                child: Material(
                  color: identical(pack, selected)
                      ? scheme.secondaryContainer
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => lastPack[_tab] = packId(pack)),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      // A still preview: the bar shouldn't cost animation work.
                      child: MxcImage(
                        transparent: true,
                        handle: pack.avatarUrl ?? items.first.url,
                        maxSize: (32 * dpr).ceil(),
                        width: 32,
                        height: 32,
                        fit: BoxFit.contain,
                        semanticLabel: pack.name,
                        placeholder: Center(
                          child: Text(
                            pack.name.isEmpty
                                ? '?'
                                : pack.name.characters.first,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _packSlivers(
    BuildContext context,
    List<(ImagePack, List<PackItem>)> sections, {
    required bool stickers,
  }) {
    final cell = stickers ? stickerCell : 48.0;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return [
      for (final (pack, items) in sections) ...[
        _header(context, pack.name, pack: pack),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: cell,
            ),
            itemCount: items.length,
            itemBuilder: (context, i) {
              final item = items[i];
              return Tooltip(
                message: ':${item.shortcode}:',
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    _usage?.used(pack);
                    stickers
                        ? widget.onSticker?.call(item)
                        : widget.onCustomEmoji(item);
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: MxcImage(
                      transparent: true,
                      handle: item.url,
                      maxSize: (cell * dpr).ceil(),
                      // Animated, but a still preview shows first (see MxcImage).
                      animated: true,
                      width: cell - 8,
                      height: cell - 8,
                      fit: BoxFit.contain,
                      semanticLabel: item.shortcode,
                      placeholder: Center(
                        child: Text(
                          item.shortcode,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 9),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    ];
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.tab, required this.searching});
  final PickerTab tab;
  final bool searching;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = searching
        ? 'Nothing matches your search.'
        : switch (tab) {
            PickerTab.stickers => 'No stickers yet. Sticker packs from this chat, its spaces, and packs you enabled everywhere show up here.',
            PickerTab.custom => 'No custom emoji yet. Emoji packs from this chat, its spaces, and packs you enabled everywhere show up here.',
            PickerTab.emoji => 'No emoji.',
          };
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
