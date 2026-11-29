import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';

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

/// When each pack was last used, so the picker can put recent packs first.
///
/// Kept in a small file in the account's data folder (deleted on sign-out with
/// the rest of it). Local only: there's no standard for syncing this.
class PackUsage extends ChangeNotifier {
  PackUsage({this.file}) {
    _load();
  }

  /// `null` keeps it in memory only.
  final File? file;
  final _lastUsed = <String, int>{};

  /// Saves run one after another, so an older one can't overwrite a newer one.
  Future<void> _saving = Future.value();
  bool _closed = false;

  /// Stops saving (on sign-out, so the deleted account folder isn't recreated).
  void close() => _closed = true;

  /// Milliseconds since the epoch, or `null` if never used.
  int? lastUsed(ImagePack p) => _lastUsed[packKey(p)];

  /// Saved right away: the app exits without exit handlers (see linux main.cc),
  /// so a delayed save could be lost when the window closes.
  void used(ImagePack p) {
    _lastUsed[packKey(p)] = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _saving = _saving.then((_) => _save());
  }

  /// A frozen copy, for orderings that shouldn't shift while on screen.
  Map<String, int> snapshot() => Map.of(_lastUsed);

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
        notifyListeners();
      }
    } catch (e) {
      debugPrint('pack usage: could not read ${f.path}: $e');
    }
  }

  Future<void> _save() async {
    final f = file;
    if (f == null || _closed) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(_lastUsed));
    } catch (e) {
      debugPrint('pack usage: could not save ${f.path}: $e');
    }
  }
}
