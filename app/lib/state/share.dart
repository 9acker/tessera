import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// What another app shared: files, text (a browser's link), or both (then
/// the text is the caption).
class Shared {
  const Shared({this.paths = const [], this.text});

  /// Plain paths: Android copies the files into the cache first.
  final List<String> paths;
  final String? text;

  bool get isEmpty => paths.isEmpty && (text == null || text!.isEmpty);
}

/// Content shared into the app from other apps (Android's "Share" → Tessera),
/// waiting here until a chat was chosen for it.
class SharedFiles {
  SharedFiles._();

  /// The share waiting to be sent; null when nothing is shared.
  static final pending = ValueNotifier<Shared?>(null);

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
      final map = await _channel.invokeMapMethod<String, Object?>('take');
      if (map == null) return;
      final shared = Shared(
        paths: [...(map['paths'] as List?)?.cast<String>() ?? const []],
        text: map['text'] as String?,
      );
      if (!shared.isEmpty) pending.value = shared;
    } on PlatformException catch (e) {
      debugPrint('share: $e');
    }
  }

  /// The pending share, once: the caller sends it (or drops it).
  static Shared? take() {
    final shared = pending.value;
    pending.value = null;
    return shared;
  }
}

/// A share for a chat, used right after it opens: files to confirm and send,
/// text for the composer. The composer takes it once, so rebuilding the chat
/// doesn't ask again.
class ShareRequest {
  ShareRequest(this.roomId, Shared shared) : _shared = shared;

  final String roomId;
  Shared? _shared;

  Shared? take() {
    final shared = _shared;
    _shared = null;
    return shared;
  }
}

/// A file for [ShareOut]: its path and MIME type, if known.
typedef OutgoingFile = ({String path, String? type});

/// Hands messages to another app through the system's share sheet. Android
/// only; desktops copy instead. Tests replace [send].
class ShareOut {
  ShareOut._();

  static bool available = Platform.isAndroid;

  static Future<void> Function({String? text, List<OutgoingFile> files}) send =
      _send;

  static Future<void> _send({
    String? text,
    List<OutgoingFile> files = const [],
  }) => SharedFiles._channel.invokeMethod<void>('send', {
    'text': text,
    'paths': [for (final f in files) f.path],
    'types': [for (final f in files) f.type],
  });
}
