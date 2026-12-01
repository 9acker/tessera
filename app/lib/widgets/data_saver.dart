import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart' show ChatMessage;
import '../state/files.dart';
import '../state/media_player.dart';
import '../theme.dart';

/// From this size on, downloads and uploads over mobile data are asked about.
const largeOnMobileData = 5 * 1000 * 1000;

/// Whether a transfer of [bytes] may go ahead: always, unless it's large and
/// the phone is on mobile data; then the user is asked. [name] is the file's,
/// if it's one file. Unknown sizes go ahead.
Future<bool> allowOnMobileData(
  BuildContext context, {
  required int? bytes,
  required bool sending,
  String? name,
}) async {
  if (bytes == null || bytes < largeOnMobileData) return true;
  if (!await NetworkPlatform.onMobileData()) return true;
  if (!context.mounted) return false;
  final size = formatBytes(bytes);
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.signal_cellular_alt),
      title: Text(
        sending ? 'Send over mobile data?' : 'Download over mobile data?',
      ),
      content: Text(
        '${name == null ? 'This is' : '“$name” is'} $size, and you’re not on '
        'Wi-Fi.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('mobile-data-ok'),
          style: dialogFilledButton,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(sending ? 'Send anyway' : 'Download anyway'),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// [allowOnMobileData] for downloading message [m]'s file: nothing to ask if
/// it's here already.
Future<bool> allowDownload(
  BuildContext context,
  Downloads downloads,
  ChatMessage m,
) async {
  final handle = m.media;
  if (handle == null || await downloads.isLocal(handle)) return true;
  if (!context.mounted) return false;
  return allowOnMobileData(
    context,
    bytes: m.size?.toInt(),
    sending: false,
    name: m.text,
  );
}
