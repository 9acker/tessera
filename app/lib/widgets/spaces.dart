import 'package:material_ui/material_ui.dart';

import '../src/rust/api/client.dart';
import '../state/chat_list_changes.dart';
import '../theme.dart';
import 'avatar.dart';

/// What's new in the chats of a space, for its badge.
class SpaceNews {
  const SpaceNews({this.mentions = 0, this.news = false});

  final int mentions;

  /// Something new outside low priority (or a mention anywhere).
  final bool news;

  static const none = SpaceNews();

  static SpaceNews of(SpaceEntry space, Map<String, ChatListEntry> rooms) {
    var mentions = 0;
    var news = false;
    for (final id in space.roomIds) {
      final r = rooms[id];
      if (r == null) continue;
      mentions += r.unreadMentions;
      if (r.hasNews && !r.isLowPriority) news = true;
    }
    return SpaceNews(mentions: mentions, news: news || mentions > 0);
  }
}

/// The chats [space] covers, in list order (all of them for `null`).
List<ChatListEntry> chatsIn(SpaceEntry? space, List<ChatListEntry> rooms) {
  if (space == null) return rooms;
  final ids = space.roomIds.toSet();
  return [
    for (final r in rooms)
      if (ids.contains(r.id)) r,
  ];
}

/// The sub-spaces listed after the top-level space at [index].
Iterable<SpaceEntry> subSpacesAt(List<SpaceEntry> spaces, int index) sync* {
  for (var i = index + 1; i < spaces.length && spaces[i].level > 0; i++) {
    yield spaces[i];
  }
}

/// The top-level space [id] belongs to (itself when it is one).
String? topLevelOf(List<SpaceEntry> spaces, String? id) {
  String? top;
  for (final s in spaces) {
    if (s.level == 0) top = s.id;
    if (s.id == id) return top;
  }
  return null;
}

/// The bar of spaces left of the chat list (wide windows): "All chats" on top,
/// then the spaces; the chosen one shows its sub-spaces below it.
class SpaceRail extends StatelessWidget {
  const SpaceRail({
    super.key,
    required this.spaces,
    required this.rooms,
    required this.selected,
    required this.onSelect,
    required this.onHide,
  });

  static const width = 68.0;

  final List<SpaceEntry> spaces;
  final Map<String, ChatListEntry> rooms;
  final String? selected;
  final void Function(String? spaceId) onSelect;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final openTop = topLevelOf(spaces, selected);
    return Material(
      color: scheme.surfaceContainerLow,
      child: SizedBox(
        width: width,
        child: SafeArea(
          right: false,
          child: Column(
            children: [
              const SizedBox(height: 8),
              _RailTile(
                key: const ValueKey('space-all'),
                tooltip: 'All chats',
                selected: selected == null,
                size: 44,
                onTap: () => onSelect(null),
                child: _AllChatsIcon(size: 44, selected: selected == null),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 6,
                ),
                child: Divider(
                  height: 1,
                  color: scheme.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 8),
                  children: [
                    for (final (i, s) in spaces.indexed)
                      if (s.level == 0) ...[
                        _tile(s, 44),
                        if (s.id == openTop)
                          for (final sub in subSpacesAt(spaces, i))
                            _tile(sub, 32),
                      ],
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('hide-spaces'),
                tooltip: 'Hide spaces',
                icon: const Icon(Icons.keyboard_double_arrow_left),
                color: scheme.onSurfaceVariant,
                onPressed: onHide,
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tile(SpaceEntry s, double size) => _RailTile(
    key: ValueKey('space-${s.id}'),
    tooltip: s.name,
    selected: s.id == selected,
    size: size,
    news: SpaceNews.of(s, rooms),
    onTap: () => onSelect(s.id),
    child: InitialsAvatar(
      name: s.name,
      seed: s.id,
      size: size,
      image: s.avatarUrl,
    ),
  );
}

class _RailTile extends StatelessWidget {
  const _RailTile({
    super.key,
    required this.tooltip,
    required this.selected,
    required this.size,
    required this.onTap,
    required this.child,
    this.news = SpaceNews.none,
  });

  final String tooltip;
  final bool selected;
  final double size;
  final VoidCallback onTap;
  final Widget child;
  final SpaceNews news;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(size * avatarRadiusFactor);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // The marker of the chosen space, at the bar's edge.
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 4,
            height: selected ? size * 0.8 : 0,
            decoration: BoxDecoration(
              color: scheme.primary,
              borderRadius: const BorderRadius.horizontal(
                right: Radius.circular(2),
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: Tooltip(
                message: tooltip,
                preferBelow: false,
                waitDuration: const Duration(milliseconds: 400),
                child: Badge(
                  isLabelVisible: news.news,
                  label: news.mentions > 0
                      ? Text(news.mentions > 99 ? '99+' : '${news.mentions}')
                      : null,
                  smallSize: 10,
                  backgroundColor: news.mentions > 0
                      ? scheme.error
                      : scheme.primary,
                  child: Material(
                    type: MaterialType.transparency,
                    shape: RoundedRectangleBorder(
                      borderRadius: radius,
                      side: selected
                          ? BorderSide(color: scheme.primary, width: 2)
                          : BorderSide.none,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onTap,
                      child: Opacity(
                        opacity: selected ? 1 : 0.85,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }
}

class _AllChatsIcon extends StatelessWidget {
  const _AllChatsIcon({required this.size, required this.selected});

  final double size;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: selected ? scheme.primaryContainer : scheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(size * avatarRadiusFactor),
      ),
      child: Icon(
        Icons.forum_outlined,
        size: size * 0.5,
        color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
      ),
    );
  }
}

/// The list's title when the spaces aren't in a bar: the chosen space (or
/// "Chats") with a ▾ that opens the choice.
class SpaceTitle extends StatelessWidget {
  const SpaceTitle({super.key, required this.title, required this.onTap});

  final String title;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: const ValueKey('space-title'),
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }
}

/// What the space picker returns: a space (or all chats), or the wish to show
/// the bar again.
sealed class SpaceChoice {
  const SpaceChoice();
}

class ChoseSpace extends SpaceChoice {
  const ChoseSpace(this.id);

  /// `null` = all chats.
  final String? id;
}

class ShowSpaceRail extends SpaceChoice {
  const ShowSpaceRail();
}

/// Asks which space to show: a sheet on phones, a menu under the title on wide
/// windows (which also offers to show the bar again).
Future<SpaceChoice?> pickSpace(
  BuildContext context, {
  required List<SpaceEntry> spaces,
  required Map<String, ChatListEntry> rooms,
  required String? selected,
  required bool wide,
}) {
  final rows = [
    _PickerRow(
      key: const ValueKey('pick-all'),
      name: 'All chats',
      selected: selected == null,
      leading: _AllChatsIcon(size: 32, selected: selected == null),
    ),
    for (final s in spaces)
      _PickerRow(
        key: ValueKey('pick-${s.id}'),
        name: s.name,
        selected: s.id == selected,
        indent: s.level > 0,
        news: SpaceNews.of(s, rooms),
        leading: InitialsAvatar(
          name: s.name,
          seed: s.id,
          size: s.level > 0 ? 26 : 32,
          image: s.avatarUrl,
        ),
      ),
  ];
  final ids = <String?>[null, for (final s in spaces) s.id];

  if (!wide) {
    return showModalBottomSheet<SpaceChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            for (final (i, row) in rows.indexed)
              InkWell(
                onTap: () => Navigator.of(ctx).pop(ChoseSpace(ids[i])),
                child: row,
              ),
          ],
        ),
      ),
    );
  }

  final box = context.findRenderObject() as RenderBox;
  final at = box.localToGlobal(Offset(0, box.size.height));
  return showMenu<SpaceChoice>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx + 1, at.dy + 1),
    items: [
      for (final (i, row) in rows.indexed)
        PopupMenuItem(
          value: ChoseSpace(ids[i]),
          padding: EdgeInsets.zero,
          // A fixed width: the menu measures its items, and the name's
          // Expanded has no width of its own.
          child: SizedBox(width: 280, child: row),
        ),
      const PopupMenuDivider(),
      const PopupMenuItem(
        key: ValueKey('show-spaces'),
        value: ShowSpaceRail(),
        child: Row(
          children: [
            Icon(Icons.keyboard_double_arrow_right, size: 20),
            SizedBox(width: 12),
            Flexible(
              child: Text(
                'Show spaces sidebar',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _PickerRow extends StatelessWidget {
  const _PickerRow({
    super.key,
    required this.name,
    required this.selected,
    required this.leading,
    this.indent = false,
    this.news = SpaceNews.none,
  });

  final String name;
  final bool selected;
  final Widget leading;
  final bool indent;
  final SpaceNews news;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(indent ? 40 : 16, 8, 16, 8),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              name.isEmpty ? 'Unnamed space' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          if (news.mentions > 0)
            Badge(
              label: Text(news.mentions > 99 ? '99+' : '${news.mentions}'),
              backgroundColor: scheme.error,
            )
          else if (news.news)
            Badge(smallSize: 10, backgroundColor: scheme.primary),
          if (selected)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Icon(Icons.check, size: 20, color: scheme.primary),
            ),
        ],
      ),
    );
  }
}
