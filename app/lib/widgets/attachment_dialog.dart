import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../state/files.dart';

/// Shows the chosen files before they're sent, with a caption field. Returns the
/// caption (possibly empty), or `null` if the user cancelled.
Future<String?> confirmAttachments(
  BuildContext context,
  List<String> paths, {
  String caption = '',
}) => showDialog<String>(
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

class _AttachmentDialogState extends State<_AttachmentDialog> {
  late final _caption = TextEditingController(text: widget.caption);

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  void _send() => Navigator.of(context).pop(_caption.text);

  @override
  Widget build(BuildContext context) {
    final paths = widget.paths;
    final photos = paths.every(looksLikePhoto);
    final count = paths.length;
    final what = photos
        ? (count == 1 ? 'photo' : '$count photos')
        : (count == 1 ? 'file' : '$count files');
    return AlertDialog(
      title: Text('Send $what'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: photos
                  ? _PhotoGrid(paths: paths)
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
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _send, child: const Text('Send')),
      ],
    );
  }
}

String _name(String path) => path.split(Platform.pathSeparator).last;

int? _size(String path) {
  try {
    return File(path).lengthSync();
  } on FileSystemException {
    return null;
  }
}

class _PhotoGrid extends StatelessWidget {
  const _PhotoGrid({required this.paths});
  final List<String> paths;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final px = (200 * MediaQuery.devicePixelRatioOf(context)).ceil();
    Widget tile(String path) => ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.file(
        File(path),
        cacheWidth: px,
        fit: BoxFit.cover,
        semanticLabel: _name(path),
        errorBuilder: (context, _, _) => ColoredBox(
          color: scheme.surfaceContainerHighest,
          child: const Center(child: Icon(Icons.broken_image_outlined)),
        ),
      ),
    );
    if (paths.length == 1) {
      return AspectRatio(aspectRatio: 4 / 3, child: tile(paths.single));
    }
    return GridView.count(
      shrinkWrap: true,
      crossAxisCount: 3,
      mainAxisSpacing: 4,
      crossAxisSpacing: 4,
      children: [for (final p in paths) tile(p)],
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
