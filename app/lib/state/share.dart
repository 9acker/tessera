import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Files shared into the app from other apps (Android's "Share" → Tessera).
///
/// Android copies them into the cache first (`ShareActivity`), so these are
/// plain paths. They wait here until a chat was chosen for them.
class SharedFiles {
  SharedFiles._();

  /// Paths waiting to be sent; null when nothing is shared.
  static final pending = ValueNotifier<List<String>?>(null);

  static const _channel = MethodChannel('tessera/share');
  static bool _started = false;

  /// Listens for shares (Android only); takes one that started the app.
  static void start() {
    if (_started || !Platform.isAndroid) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shared') await _take();
    });
    _take();
  }

  static Future<void> _take() async {
    try {
      final paths = await _channel.invokeListMethod<String>('take');
      if (paths != null && paths.isNotEmpty) pending.value = paths;
    } on PlatformException catch (e) {
      debugPrint('share: $e');
    }
  }

  /// The pending files, once: the caller sends them (or drops them).
  static List<String>? take() {
    final paths = pending.value;
    pending.value = null;
    return paths;
  }
}

/// Files to send in a chat right after it opens (shared from another app). The
/// composer takes them once, so rebuilding the chat doesn't ask again.
class ShareRequest {
  ShareRequest(this.roomId, List<String> paths) : _paths = paths;

  final String roomId;
  List<String>? _paths;

  List<String>? take() {
    final paths = _paths;
    _paths = null;
    return paths;
  }
}
