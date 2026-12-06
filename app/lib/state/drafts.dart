import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// Makes [Drafts] available below it (above the navigator, like media).
class DraftsScope extends InheritedWidget {
  const DraftsScope({super.key, required this.drafts, required super.child});

  final Drafts drafts;

  static Drafts? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DraftsScope>()?.drafts;

  @override
  bool updateShouldNotify(DraftsScope old) => old.drafts != drafts;
}

/// What was typed into each chat's message field and not sent, so leaving a
/// chat (or closing the app) doesn't lose it.
///
/// Kept in a small file in the account's data folder (deleted on sign-out with
/// the rest of it). Local only, on this device.
class Drafts {
  Drafts({this.file}) {
    // Read at once (a small file): an opened chat shows its draft right away.
    final f = file;
    if (f == null) return;
    try {
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync());
      if (data is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in data.entries) {
          if (value is String && value.isNotEmpty) _texts[key] = value;
        }
      }
    } catch (e) {
      debugPrint('drafts: could not read ${f.path}: $e');
    }
  }

  /// `null` keeps them in memory only.
  final File? file;
  final _texts = <String, String>{};

  /// Typing changes the draft with every key; it's written shortly after.
  static const saveDelay = Duration(milliseconds: 500);
  Timer? _timer;

  /// Saves run one after another, so an older one can't overwrite a newer one.
  Future<void> _saving = Future.value();
  bool _closed = false;

  /// The unsent text of [roomId], or `''`.
  String of(String roomId) => _texts[roomId] ?? '';

  /// Keeps [text] as [roomId]'s draft; an empty or blank one drops it.
  void set(String roomId, String text) {
    final had = _texts[roomId];
    if (text.trim().isEmpty) {
      if (had == null) return;
      _texts.remove(roomId);
    } else {
      if (had == text) return;
      _texts[roomId] = text;
    }
    _timer?.cancel();
    _timer = Timer(saveDelay, flush);
  }

  /// Writes a pending change now (when a chat closes: the app exits without
  /// exit handlers, see linux main.cc).
  void flush() {
    if (_timer == null) return;
    _timer?.cancel();
    _timer = null;
    final data = jsonEncode(_texts);
    _saving = _saving.then((_) => _save(data));
  }

  /// Stops saving (on sign-out, so the deleted account folder isn't recreated).
  void close() {
    _timer?.cancel();
    _timer = null;
    _closed = true;
  }

  Future<void> _save(String data) async {
    final f = file;
    if (f == null || _closed) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(data);
    } catch (e) {
      debugPrint('drafts: could not save: $e');
    }
  }
}
