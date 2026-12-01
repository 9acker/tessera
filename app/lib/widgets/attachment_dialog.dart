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
///
/// Phones get a full-screen page (big preview, caption and send button right
/// above the keyboard, like other messengers): a dialog has no room there once
/// the keyboard is up. Wider screens get a dialog.
Future<ConfirmedAttachments?> confirmAttachments(
  BuildContext context,
  List<String> paths, {
  String caption = '',
}) {
  if (MediaQuery.sizeOf(context).width < 600) {
    return Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) =>
            _AttachmentDialog(paths: paths, caption: caption, fullScreen: true),
      ),
    );
  }
  return showDialog<ConfirmedAttachments>(
    context: context,
    builder: (context) => _AttachmentDialog(paths: paths, caption: caption),
  );
}

class _AttachmentDialog extends StatefulWidget {
  const _AttachmentDialog({
    required this.paths,
    required this.caption,
    this.fullScreen = false,
  });

  final List<String> paths;
  final String caption;
  final bool fullScreen;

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

  VoidCallback? _editorFor(int i) =>
      canEditPhoto(widget.paths[i]) ? () => _edit(i) : null;

  Widget _captionField({InputDecoration? decoration}) => TextField(
    key: const ValueKey('caption'),
    controller: _caption,
    autofocus: !widget.fullScreen,
    minLines: 1,
    maxLines: 4,
    textCapitalization: TextCapitalization.sentences,
    decoration: decoration ?? const InputDecoration(hintText: 'Add a caption'),
    onSubmitted: (_) => _send(),
  );

  @override
  Widget build(BuildContext context) =>
      widget.fullScreen ? _page(context) : _dialog(context);

  /// Phones: the preview takes what the keyboard leaves.
  Widget _page(BuildContext context) {
    final paths = _paths;
    final photos = paths.every(looksLikePhoto);
    final scheme = Theme.of(context).colorScheme;
    final preview = photos
        ? (paths.length == 1
              ? _SinglePhoto(
                  path: paths.single,
                  busy: _busy.contains(0),
                  onEdit: _editorFor(0),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: _PhotoGrid(
                    paths: paths,
                    busy: _busy,
                    onEdit: _editorFor,
                    columns: 2,
                    shrinkWrap: false,
                  ),
                ))
        : ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [for (final p in paths) _FileRow(path: p)],
          );
    return Scaffold(
      appBar: AppBar(
        leading: const CloseButton(),
        title: Text('Send ${describeAttachments(paths)}'),
        actions: [
          if (paths.any(_shrinks))
            IconButton(
              key: const ValueKey('original-quality'),
              tooltip: _original
                  ? 'Original quality (on)'
                  : 'Send in original quality',
              isSelected: _original,
              icon: const Icon(Icons.hd_outlined),
              selectedIcon: const Icon(Icons.hd),
              onPressed: () => setState(() => _original = !_original),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(child: preview),
            if (_original)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  'Original quality: sent as it is, larger',
                  style: Theme.of(context).textTheme.labelMedium
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: _captionField(
                      decoration: InputDecoration(
                        hintText: 'Add a caption',
                        filled: true,
                        fillColor: scheme.surfaceContainerHigh,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    key: const ValueKey('send-attachments'),
                    tooltip: 'Send',
                    iconSize: 22,
                    style: IconButton.styleFrom(
                      minimumSize: const Size.square(48),
                    ),
                    onPressed: _busy.isEmpty ? _send : null,
                    icon: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dialog(BuildContext context) {
    final paths = _paths;
    final photos = paths.every(looksLikePhoto);
    return AlertDialog(
      title: Text('Send ${describeAttachments(paths)}'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: photos
                    ? _PhotoGrid(paths: paths, busy: _busy, onEdit: _editorFor)
                    : ListView(
                        shrinkWrap: true,
                        children: [for (final p in paths) _FileRow(path: p)],
                      ),
              ),
              const SizedBox(height: 12),
              _captionField(),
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

/// One photo as large as fits, whole (phones' full-screen page).
class _SinglePhoto extends StatelessWidget {
  const _SinglePhoto({
    required this.path,
    required this.busy,
    required this.onEdit,
  });
  final String path;
  final bool busy;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final px =
        (MediaQuery.sizeOf(context).longestSide *
                MediaQuery.devicePixelRatioOf(context))
            .ceil();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.file(
            File(path),
            key: ValueKey(path),
            cacheWidth: px,
            fit: BoxFit.contain,
            semanticLabel: _name(path),
            errorBuilder: (context, _, _) =>
                const Center(child: Icon(Icons.broken_image_outlined)),
          ),
          if (busy) const Center(child: CircularProgressIndicator()),
          if (!busy && onEdit != null)
            Positioned(
              right: 0,
              bottom: 0,
              child: IconButton.filledTonal(
                key: const ValueKey('edit-photo-0'),
                tooltip: 'Crop and rotate',
                icon: const Icon(Icons.crop_rotate),
                onPressed: onEdit,
              ),
            ),
        ],
      ),
    );
  }
}

class _PhotoGrid extends StatelessWidget {
  const _PhotoGrid({
    required this.paths,
    required this.busy,
    required this.onEdit,
    this.columns = 3,
    this.shrinkWrap = true,
  });
  final List<String> paths;
  final Set<int> busy;
  final int columns;

  /// In a dialog (sized by its content); the page's grid fills its room.
  final bool shrinkWrap;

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
      shrinkWrap: shrinkWrap,
      crossAxisCount: columns,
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
