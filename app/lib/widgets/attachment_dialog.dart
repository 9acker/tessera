import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../state/files.dart';
import '../state/media_player.dart' show looksLikeVideo;
import '../theme.dart';
import 'photo_editor.dart';

/// What the user confirmed: the files to send (photos possibly cropped, then
/// new files), the caption (possibly empty), and whether photos and videos go
/// in original quality (else made smaller).
typedef ConfirmedAttachments = ({
  List<String> paths,
  String caption,
  bool originalQuality,
});

/// Shows the chosen files before they're sent, with a caption field; photos can
/// be cropped and turned. Null if the user cancelled.
Future<ConfirmedAttachments?> confirmAttachments(
  BuildContext context,
  List<String> paths, {
  String caption = '',
}) => showDialog<ConfirmedAttachments>(
  context: context,
  builder: (context) => _AttachmentDialog(paths: paths, caption: caption),
);

class _AttachmentDialog extends StatefulWidget {
  const _AttachmentDialog({required this.paths, required this.caption});

  final List<String> paths;
  final String caption;

  @override
  State<_AttachmentDialog> createState() => _AttachmentDialogState();
}

/// A photo's edit and the file made from it.
typedef _Edited = ({PhotoEdit edit, String path});

class _AttachmentDialogState extends State<_AttachmentDialog> {
  late final _caption = TextEditingController(text: widget.caption);

  /// Edited photos by their index; always made from the original file, so
  /// editing again doesn't lose quality.
  final _edited = <int, _Edited>{};

  /// Photos whose edited file is being written.
  final _busy = <int>{};

  /// Send photos and videos as they are (only when the user asks).
  bool _original = false;

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  List<String> get _paths => [
    for (final (i, p) in widget.paths.indexed) _edited[i]?.path ?? p,
  ];

  void _send() {
    if (_busy.isNotEmpty) return;
    Navigator.of(
      context,
    ).pop((paths: _paths, caption: _caption.text, originalQuality: _original));
  }

  Future<void> _edit(int i) async {
    final original = widget.paths[i];
    final edit = await editPhoto(
      context,
      original,
      initial: _edited[i]?.edit ?? const PhotoEdit(),
    );
    if (edit == null || !mounted || edit == _edited[i]?.edit) return;
    if (edit.isNone) {
      setState(() => _edited.remove(i));
      return;
    }
    setState(() => _busy.add(i));
    try {
      final path = await FilePlatform.editImage(original, edit);
      if (mounted) setState(() => _edited[i] = (edit: edit, path: path));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('Could not edit the photo: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(i));
    }
  }

  @override
  Widget build(BuildContext context) {
    final paths = _paths;
    final photos = paths.every(looksLikePhoto);
    // The keyboard (caption) takes half a phone's screen: the preview gives way
    // so the caption, the switch and the buttons stay in view.
    final media = MediaQuery.of(context);
    final room = media.size.height - media.viewInsets.bottom;
    final previewHeight = (room - 360).clamp(96.0, 320.0);
    return AlertDialog(
      title: Text('Send ${describeAttachments(paths)}'),
      // Scrolls if even the smaller preview doesn't leave room.
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: previewHeight),
                child: photos
                    ? _PhotoGrid(
                        paths: paths,
                        busy: _busy,
                        onEdit: (i) => canEditPhoto(widget.paths[i])
                            ? () => _edit(i)
                            : null,
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [for (final p in paths) _FileRow(path: p)],
                      ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('caption'),
                controller: _caption,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Add a caption'),
                onSubmitted: (_) => _send(),
              ),
              if (paths.any(_shrinks))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: SwitchListTile(
                    key: const ValueKey('original-quality'),
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    secondary: const Icon(Icons.hd_outlined),
                    title: const Text('Original quality'),
                    subtitle: Text(
                      _original
                          ? 'Sent as it is: larger'
                          : 'Made smaller, fine for any phone',
                    ),
                    value: _original,
                    onChanged: (v) => setState(() => _original = v),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: dialogFilledButton,
          onPressed: _busy.isEmpty ? _send : null,
          child: const Text('Send'),
        ),
      ],
    );
  }
}

/// Photos and videos are made smaller unless the user wants the original
/// (GIFs never are: they'd lose their animation).
bool _shrinks(String path) => canEditPhoto(path) || looksLikeVideo(path);

String _name(String path) => path.split(Platform.pathSeparator).last;

int? _size(String path) {
  try {
    return File(path).lengthSync();
  } on FileSystemException {
    return null;
  }
}

class _PhotoGrid extends StatelessWidget {
  const _PhotoGrid({
    required this.paths,
    required this.busy,
    required this.onEdit,
  });
  final List<String> paths;
  final Set<int> busy;

  /// What tapping photo `i`'s crop button does; null: not editable.
  final VoidCallback? Function(int i) onEdit;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final px = (200 * MediaQuery.devicePixelRatioOf(context)).ceil();
    Widget tile(int i) {
      final path = paths[i];
      final edit = onEdit(i);
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.file(
              File(path),
              key: ValueKey(path),
              cacheWidth: px,
              fit: BoxFit.cover,
              semanticLabel: _name(path),
              errorBuilder: (context, _, _) => ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: const Center(child: Icon(Icons.broken_image_outlined)),
              ),
            ),
            if (busy.contains(i))
              const ColoredBox(
                color: Colors.black38,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (edit != null)
              Positioned(
                right: 4,
                bottom: 4,
                child: IconButton.filledTonal(
                  key: ValueKey('edit-photo-$i'),
                  tooltip: 'Crop and rotate',
                  iconSize: 20,
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.crop_rotate),
                  onPressed: edit,
                ),
              ),
          ],
        ),
      );
    }

    if (paths.length == 1) {
      return AspectRatio(aspectRatio: 4 / 3, child: tile(0));
    }
    return GridView.count(
      shrinkWrap: true,
      crossAxisCount: 3,
      mainAxisSpacing: 4,
      crossAxisSpacing: 4,
      children: [for (var i = 0; i < paths.length; i++) tile(i)],
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow({required this.path});
  final String path;

  @override
  Widget build(BuildContext context) {
    final name = _name(path);
    final size = _size(path);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        looksLikePhoto(path)
            ? Icons.image_outlined
            : Icons.insert_drive_file_outlined,
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          if (size != null) formatBytes(size),
          fileTypeLabel(name, null),
        ].join(' · '),
      ),
    );
  }
}
