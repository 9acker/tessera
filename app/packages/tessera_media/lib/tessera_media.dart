/// Android's media framework, for what Tessera can't do in Rust.
library;

import 'package:flutter/services.dart';

/// What [probeMedia] found out about a video or audio file.
class ProbedMedia {
  const ProbedMedia({this.frame, this.width, this.height, this.durationMs});

  /// A JPEG frame a little into a video (null for audio).
  final Uint8List? frame;
  final int? width;
  final int? height;
  final int? durationMs;
}

const _channel = MethodChannel('tessera/media');

/// Size, length and (for videos, at most [maxSide] px) a frame of the file at
/// [path], from Android's MediaMetadataRetriever. Android only.
Future<ProbedMedia> probeMedia(
  String path, {
  required bool video,
  int maxSide = 800,
}) async {
  final m = await _channel.invokeMapMethod<String, Object?>('probe', {
    'path': path,
    'video': video,
    'maxSide': maxSide,
  });
  return ProbedMedia(
    frame: m?['frame'] as Uint8List?,
    width: m?['width'] as int?,
    height: m?['height'] as int?,
    durationMs: m?['durationMs'] as int?,
  );
}
