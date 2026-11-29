import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import 'emoji_picker.dart';

/// A reaction: an emoji, or a custom emoji's `mxc://` URL with its shortcode.
typedef ReactionChoice = ({String reaction, String? shortcode});

/// Any emoji or custom emoji to react with: a bottom sheet on touch, a dialog
/// with a mouse. `null` if dismissed.
Future<ReactionChoice?> pickReaction(
  BuildContext context,
  List<ImagePack> packs, {
  required bool touch,
}) {
  Widget picker(BuildContext context) => EmojiPicker(
    key: const ValueKey('reaction-picker'),
    packs: packs,
    onEmoji: (e) => Navigator.of(context).pop((reaction: e, shortcode: null)),
    onCustomEmoji: (i) =>
        Navigator.of(context).pop((reaction: i.url, shortcode: i.shortcode)),
  );
  if (touch) {
    return showModalBottomSheet<ReactionChoice>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(child: picker(context)),
    );
  }
  return showDialog<ReactionChoice>(
    context: context,
    builder: (context) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 380, child: picker(context)),
    ),
  );
}
