import 'dart:io';

/// Replaces [file]'s content with [data] in one step: written next to it, then
/// renamed over it. Readers never see a half-written file, and an exit while
/// writing leaves the old content.
Future<void> saveFile(File file, String data) async {
  await file.parent.create(recursive: true);
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(data, flush: true);
  await tmp.rename(file.path);
}

/// [saveFile], synchronously.
void saveFileSync(File file, String data) {
  file.parent.createSync(recursive: true);
  final tmp = File('${file.path}.tmp');
  tmp.writeAsStringSync(data, flush: true);
  tmp.renameSync(file.path);
}
