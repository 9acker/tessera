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

  /// Recently used emoji keys, also as of opening the picker.
  List<String> _recentEmoji = const [];
  PackUsage? _usage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final usage = PackUsageScope.maybeOf(context);
    if (!identical(usage, _usage)) {
      _usage = usage;
      _recent = usage?.snapshot() ?? const {};
      _recentEmoji = usage?.recentEmoji() ?? const [];
    }
  }

  bool get _searching => _query.trim().isNotEmpty;

  /// The search field replaces the tab bar while open.
  bool _searchOpen = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _toggleSearch() => setState(() {
    _searchOpen = !_searchOpen;
    if (_searchOpen) {
      _searchFocus.requestFocus();
    } else {
      _search.clear();
      _query = '';
    }
  });

  /// What a tab shows: everything when searching, else the selected section
  /// (a pack, or an emoji category).
  List<T> _shownSections<T>(List<T> all, String Function(T) id) {
    if (_searching || all.isEmpty) return all;
    final selected = lastPack[_tab];
    return [all.firstWhere((s) => id(s) == selected, orElse: () => all.first)];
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

  List<(EmojiCategory, List<UnicodeEmoji>)> get _emojiSections {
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
      for (final MapEntry(key: c, value: list) in byCategory.entries) (c, list),
    ];
  }

  static String _categoryName(EmojiCategory c) =>
      StandardEmoji.categoryNames[c] ?? '';

  static const _recentName = 'Recently used';

  /// The recently used emoji this chat can show: custom emoji only while one
  /// of its packs offers them.
  List<_RecentEmoji> get _recentShown {
    final custom = <String, PackItem>{};
    for (final p in widget.packs) {
      for (final i in p.items.where((i) => i.emoticon)) {
        custom.putIfAbsent(
          PackUsage.emojiKey(emoji: i.url, shortcode: i.shortcode),
          () => i,
        );
      }
    }
    return [
      for (final key in _recentEmoji)
        if (!key.startsWith('mxc://'))
          (emoji: key, item: null)
        else if (custom[key] case final item?)
          (emoji: null, item: item),
    ];
  }

  void _pickEmoji(String emoji) {
    _usage?.usedEmoji(PackUsage.emojiKey(emoji: emoji));
    widget.onEmoji(emoji);
  }

  void _pickCustom(ImagePack? pack, PackItem item) {
    if (pack != null) _usage?.used(pack);
    _usage?.usedEmoji(
      PackUsage.emojiKey(emoji: item.url, shortcode: item.shortcode),
    );
    widget.onCustomEmoji(item);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stickers = _tab == PickerTab.stickers;
    final List<_BarTab> tabs;
    final List<Widget> sliver;
    String? selected;
    if (_tab == PickerTab.emoji) {
      final all = _emojiSections;
      final recent = _searching ? const <_RecentEmoji>[] : _recentShown;
      final ids = [
        if (recent.isNotEmpty) _recentName,
        for (final (c, _) in all) _categoryName(c),
      ];
      final showRecent =
          recent.isNotEmpty &&
          (lastPack[_tab] == _recentName || !ids.contains(lastPack[_tab]));
      final shown = showRecent
          ? const <(EmojiCategory, List<UnicodeEmoji>)>[]
          : _shownSections(all, (s) => _categoryName(s.$1));
      if (showRecent) {
        selected = _recentName;
      } else if (shown.isNotEmpty) {
        selected = _categoryName(shown.first.$1);
      }
      tabs = [
        if (recent.isNotEmpty)
          _BarTab(
            _recentName,
            Icon(Icons.history, color: theme.colorScheme.onSurfaceVariant),
          ),
        for (final (c, _) in all)
          _BarTab(
            _categoryName(c),
            Icon(_categoryIcons[c], color: theme.colorScheme.onSurfaceVariant),
          ),
      ];
      sliver = showRecent
          ? _recentSlivers(context, recent)
          : _emojiSlivers(context, shown);
    } else {
      final all = PackUsage.sortByRecent(
        _packSections(stickers: stickers),
        (s) => s.$1,
        _recent,
      );
      final shown = _shownSections(all, (s) => packId(s.$1));
      selected = shown.isEmpty ? null : packId(shown.first.$1);
      tabs = [for (final (pack, items) in all) _packTab(context, pack, items)];
      sliver = _packSlivers(context, shown, stickers: stickers);
    }
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: 340,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
              child: Row(
                children: [
                  Expanded(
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
                  IconButton(
                    tooltip: 'Search',
                    isSelected: _searchOpen,
                    onPressed: _toggleSearch,
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
            ),
            if (_searchOpen)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 2),
                child: TextField(
                  controller: _search,
                  focusNode: _searchFocus,
                  decoration: InputDecoration(
                    hintText: 'Search',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    prefixIcon: const Icon(Icons.search, size: 20),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 32,
                    ),
                    suffixIcon: IconButton(
                      tooltip: 'Close search',
                      visualDensity: VisualDensity.compact,
                      iconSize: 18,
                      onPressed: _toggleSearch,
                      icon: const Icon(Icons.close),
                    ),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              )
            else if (tabs.length > 1)
              _tabBar(context, tabs, selected: selected),
            Expanded(
              child: sliver.isEmpty
                  ? _Empty(tab: _tab, searching: _searching)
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

  List<Widget> _emojiSlivers(
    BuildContext context,
    List<(EmojiCategory, List<UnicodeEmoji>)> sections,
  ) => [
    for (final (category, list) in sections) ...[
      _header(context, _categoryName(category)),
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
                onTap: () => _pickEmoji(e.emoji),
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

  /// Standard and custom emoji used last, most recent first.
  List<Widget> _recentSlivers(BuildContext context, List<_RecentEmoji> list) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return [
      _header(context, _recentName),
      SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 44,
          ),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final item = list[i].item;
            if (list[i].emoji case final emoji?) {
              return InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _pickEmoji(emoji),
                child: Center(
                  child: Text(emoji, style: const TextStyle(fontSize: 26)),
                ),
              );
            }
            if (item == null) return const SizedBox.shrink();
            return Tooltip(
              message: ':${item.shortcode}:',
              waitDuration: const Duration(milliseconds: 600),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _pickCustom(null, item),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: MxcImage(
                    transparent: true,
                    handle: item.url,
                    maxSize: (48 * dpr).ceil(),
                    animated: true,
                    width: 34,
                    height: 34,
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
    ];
  }

  /// A pack's tab: its avatar, else its first image.
  _BarTab _packTab(BuildContext context, ImagePack pack, List<PackItem> items) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return _BarTab(
      packId(pack),
      // A still preview: the bar shouldn't cost animation work.
      MxcImage(
        transparent: true,
        handle: pack.avatarUrl ?? items.first.url,
        maxSize: (32 * dpr).ceil(),
        width: 32,
        height: 32,
        fit: BoxFit.contain,
        semanticLabel: pack.name,
        placeholder: Center(
          child: Text(
            pack.name.isEmpty ? '?' : pack.name.characters.first,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
        ),
      ),
      tooltip: pack.name,
    );
  }

  /// One small button per section (pack or emoji category).
  Widget _tabBar(
    BuildContext context,
    List<_BarTab> tabs, {
    required String? selected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        children: [
          for (final tab in tabs)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Tooltip(
                message: tab.tooltip ?? tab.id,
                child: Material(
                  color: tab.id == selected
                      ? scheme.secondaryContainer
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => setState(() => lastPack[_tab] = tab.id),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: SizedBox.square(
                        dimension: 32,
                        child: Center(child: tab.icon),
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
                    if (stickers) {
                      _usage?.used(pack);
                      widget.onSticker?.call(item);
                    } else {
                      _pickCustom(pack, item);
                    }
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

/// A recently used emoji: a standard [emoji] or a custom [item].
typedef _RecentEmoji = ({String? emoji, PackItem? item});

/// A button in the tab bar: [id] is what [EmojiPickerState.lastPack] keeps.
class _BarTab {
  const _BarTab(this.id, this.icon, {this.tooltip});
  final String id;
  final Widget icon;
  final String? tooltip;
}

const _categoryIcons = {
  EmojiCategory.smileys: Icons.emoji_emotions_outlined,
  EmojiCategory.people: Icons.emoji_people_outlined,
  EmojiCategory.animals: Icons.emoji_nature_outlined,
  EmojiCategory.food: Icons.emoji_food_beverage_outlined,
  EmojiCategory.travel: Icons.emoji_transportation_outlined,
  EmojiCategory.activities: Icons.emoji_events_outlined,
  EmojiCategory.objects: Icons.emoji_objects_outlined,
  EmojiCategory.symbols: Icons.emoji_symbols_outlined,
  EmojiCategory.flags: Icons.emoji_flags_outlined,
};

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
