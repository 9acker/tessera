import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// One text field of [askFields].
class DialogField {
  const DialogField(
    this.label, {
    this.initial = '',
    this.key,
    this.obscure = false,
    this.maxLines = 1,
    this.error,
  });
  final String label;
  final String initial;
  final Key? key;
  final bool obscure;
  final int maxLines;
  final String? error;
}

/// A dialog with text [fields] (and an optional [message] above them); the
/// entered texts, or null when cancelled. Owns its controllers, so they live
/// as long as the dialog (also through its closing animation).
Future<List<String>?> askFields(
  BuildContext context, {
  required String title,
  required List<DialogField> fields,
  String? message,
  String action = 'Save',
  bool tonal = false,
}) => showDialog<List<String>>(
  context: context,
  builder: (_) => _FieldsDialog(
    title: title,
    fields: fields,
    message: message,
    action: action,
    tonal: tonal,
  ),
);

/// [askFields] with one field.
Future<String?> askText(
  BuildContext context, {
  required String title,
  required String label,
  String initial = '',
  String action = 'Save',
}) async => (await askFields(
  context,
  title: title,
  action: action,
  fields: [DialogField(label, initial: initial)],
))?.single;

class _FieldsDialog extends StatefulWidget {
  const _FieldsDialog({
    required this.title,
    required this.fields,
    required this.message,
    required this.action,
    required this.tonal,
  });
  final String title;
  final List<DialogField> fields;
  final String? message;
  final String action;
  final bool tonal;

  @override
  State<_FieldsDialog> createState() => _FieldsDialogState();
}

class _FieldsDialogState extends State<_FieldsDialog> {
  late final _controllers = [
    for (final f in widget.fields) TextEditingController(text: f.initial),
  ];

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() =>
      Navigator.pop(context, [for (final c in _controllers) c.text]);

  @override
  Widget build(BuildContext context) {
    final fields = widget.fields;
    final button = widget.tonal
        ? FilledButton.tonal(
            style: dialogFilledButton,
            onPressed: _done,
            child: Text(widget.action),
          )
        : FilledButton(
            style: dialogFilledButton,
            onPressed: _done,
            child: Text(widget.action),
          );
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          if (widget.message != null) Text(widget.message!),
          for (var i = 0; i < fields.length; i++)
            TextField(
              key: fields[i].key,
              controller: _controllers[i],
              autofocus: i == 0,
              obscureText: fields[i].obscure,
              minLines: 1,
              maxLines: fields[i].obscure ? 1 : fields[i].maxLines,
              decoration: InputDecoration(
                labelText: fields[i].label,
                errorText: fields[i].error,
              ),
              onSubmitted: fields.length == 1 ? (_) => _done() : null,
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        button,
      ],
    );
  }
}
