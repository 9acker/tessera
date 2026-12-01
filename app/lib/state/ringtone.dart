import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:path_provider/path_provider.dart';

/// The sound of an incoming call. Android plays the user's ringtone (silent
/// mode applies); Linux and macOS a two-tone chime made here, so no sound file
/// with its own license ships. Windows has no in-app player yet: silent.
class Ringtone {
  Ringtone._();

  /// Swappable in tests.
  static Future<void> Function() start = _start;
  static Future<void> Function() stop = _stop;

  static const _android = MethodChannel('tessera/call_service');
  static mk.Player? _player;

  static Future<void> _start() async {
    try {
      if (Platform.isAndroid) {
        await _android.invokeMethod('ring');
      } else if (Platform.isLinux || Platform.isMacOS) {
        await _stop();
        final player = _player = mk.Player();
        await player.setPlaylistMode(mk.PlaylistMode.single);
        await player.open(mk.Media((await _chimeFile()).path));
      }
    } catch (e) {
      debugPrint('ringtone: $e');
    }
  }

  static Future<void> _stop() async {
    try {
      if (Platform.isAndroid) {
        await _android.invokeMethod('silence');
      } else {
        final player = _player;
        _player = null;
        await player?.dispose();
      }
    } catch (e) {
      debugPrint('ringtone: $e');
    }
  }

  static File? _chime;

  static Future<File> _chimeFile() async {
    final existing = _chime;
    if (existing != null && existing.existsSync()) return existing;
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/tessera-ring.wav');
    await file.writeAsBytes(chimeWav());
    return _chime = file;
  }
}

/// "Ding-dong, ding-dong", then a pause: 3.2 s, made to loop. 16-bit mono WAV.
@visibleForTesting
Uint8List chimeWav() {
  const rate = 16000;
  final samples = Float64List(rate * 32 ~/ 10);
  void tone(double at, double hz, double length) {
    final start = (at * rate).round();
    final n = (length * rate).round();
    for (var i = 0; i < n && start + i < samples.length; i++) {
      final t = i / rate;
      // Quick attack, bell-like decay; no clicks at either end.
      final envelope = min(1.0, t / 0.01) * exp(-t * 6);
      samples[start + i] +=
          0.35 *
          envelope *
          (sin(2 * pi * hz * t) + 0.3 * sin(2 * pi * 2 * hz * t));
    }
  }

  for (final at in [0.0, 0.8]) {
    tone(at, 880, 0.5);
    tone(at + 0.25, 660, 0.55);
  }

  final data = ByteData(44 + samples.length * 2);
  void ascii(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      data.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + samples.length * 2, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little); // PCM
  data.setUint16(22, 1, Endian.little); // mono
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, samples.length * 2, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final v = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    data.setInt16(44 + i * 2, v, Endian.little);
  }
  return data.buffer.asUint8List();
}
