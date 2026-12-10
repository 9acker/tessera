import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import 'save_file.dart';

/// Identifies a pack across reloads.
String packKey(ImagePack p) => '${p.roomId}|${p.stateKey}|${p.name}';

/// Makes [PackUsage] available below it (above the navigator, like media).
class PackUsageScope extends InheritedWidget {
  const PackUsageScope({super.key, required this.usage, required super.child});

  final PackUsage usage;

  static PackUsage? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PackUsageScope>()?.usage;

  @override
  bool updateShouldNotify(PackUsageScope old) => old.usage != usage;
}

/// When each pack was last used, so the picker can put recent packs first, and
/// the emoji used last, for the picker's "Recently used" section.
///
/// Kept in a small file in the account's data folder (deleted on sign-out with
/// the rest of it). Local only: there's no standard for syncing this.
class PackUsage extends ChangeNotifier {
  PackUsage({this.file}) {
    _loading = _load();
  }

  late final Future<void> _loading;

  /// Completes when the file has been read.
  @visibleForTesting
  Future<void> get loaded => _loading;

  /// `null` keeps it in memory only.
  final File? file;
  final _lastUsed = <String, int>{};

  /// Emoji keys (see [emojiKey]), most recent first.
  final _recentEmoji = <String>[];

  /// How many emoji "Recently used" keeps.
  static const maxRecentEmoji = 32;

  /// The file's key for [_recentEmoji]; pack keys always contain a `|`.
  static const _emojiField = 'recentEmoji';

  /// Saves run one after another, so an older one can't overwrite a newer one.
  Future<void> _saving = Future.value();

  /// A save is queued and hasn't started yet; later changes ride along.
  bool _savePending = false;
  bool _closed = false;

  /// Completes when the saves queued so far are done.
  @visibleForTesting
  Future<void> get saved => _saving;

  /// Stops saving (on sign-out, so the deleted account folder isn't recreated).
  void close() => _closed = true;

  /// Milliseconds since the epoch, or `null` if never used.
  int? lastUsed(ImagePack p) => _lastUsed[packKey(p)];

  /// Saved right away: the app exits without exit handlers (see linux main.cc),
  /// so a delayed save could be lost when the window closes.
  void used(ImagePack p) {
    _lastUsed[packKey(p)] = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _queueSave();
  }

  /// A frozen copy, for orderings that shouldn't shift while on screen.
  Map<String, int> snapshot() => Map.of(_lastUsed);

  /// A standard emoji's key is the emoji itself; a custom emoji's is its
  /// `mxc://` URL and shortcode (URLs have no spaces).
  static String emojiKey({required String emoji, String? shortcode}) =>
      shortcode == null ? emoji : '$emoji $shortcode';

  /// Moves an emoji (see [emojiKey]) to the front of the recent ones.
  void usedEmoji(String key) {
    _recentEmoji
      ..remove(key)
      ..insert(0, key);
    if (_recentEmoji.length > maxRecentEmoji) {
      _recentEmoji.removeRange(maxRecentEmoji, _recentEmoji.length);
    }
    notifyListeners();
    _queueSave();
  }

  /// Recently used emoji keys, most recent first (a copy).
  List<String> recentEmoji() => List.of(_recentEmoji);

  /// [items] with recently used packs first (per [recent], e.g. a [snapshot]),
  /// the rest in their given order.
  static List<T> sortByRecent<T>(
    List<T> items,
    ImagePack Function(T) packOf,
    Map<String, int> recent,
  ) {
    final indexed = items.indexed.toList();
    indexed.sort((a, b) {
      final ua = recent[packKey(packOf(a.$2))],
          ub = recent[packKey(packOf(b.$2))];
      if (ua != null && ub != null && ua != ub) return ub.compareTo(ua);
      if (ua != null && ub == null) return -1;
      if (ua == null && ub != null) return 1;
      return a.$1.compareTo(b.$1);
    });
    return [for (final (_, item) in indexed) item];
  }

  Future<void> _load() async {
    final f = file;
    if (f == null) return;
    try {
      if (!await f.exists()) return;
      final data = jsonDecode(await f.readAsString());
      if (data is Map<String, dynamic>) {
        for (final MapEntry(:key, :value) in data.entries) {
          // Choices made before loading finished win.
          if (value is int) _lastUsed.putIfAbsent(key, () => value);
        }
        final emoji = data[_emojiField];
        if (emoji is List) {
          for (final e in emoji.whereType<String>()) {
            if (_recentEmoji.length >= maxRecentEmoji) break;
            if (!_recentEmoji.contains(e)) _recentEmoji.add(e);
          }
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('pack usage: could not read ${f.path}: $e');
    }
  }

  void _queueSave() {
    if (_savePending) return;
    _savePending = true;
    _saving = _saving.then((_) {
      _savePending = false;
      return _save();
    });
  }

  Future<void> _save() async {
    final f = file;
    if (f == null || _closed) return;
    try {
      await saveFile(f, jsonEncode({..._lastUsed, _emojiField: _recentEmoji}));
    } catch (e) {
      debugPrint('pack usage: could not save ${f.path}: $e');
    }
  }
}
