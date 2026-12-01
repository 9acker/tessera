import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;
import 'package:video_player/video_player.dart';
import 'package:tessera_media/tessera_media.dart';

import '../src/rust/api/timeline.dart' show MediaPreview;
import 'files.dart';

/// Where a player stands.
@immutable
class PlayerState {
  const PlayerState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.ended = false,
    this.size,
    this.error,
  });
  final Duration position;
  final Duration duration;
  final bool playing;

  /// Played to the end (pressing play starts over).
  final bool ended;

  /// The video's size; null for audio.
  final Size? size;
  final String? error;
}

/// A video or audio file being played. Listen for [state] changes.
abstract class MediaPlayer extends ChangeNotifier {
  PlayerState get state;
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// The picture, for videos.
  Widget view();
}

/// Platform parts, swappable in tests.
class PlayerPlatform {
  /// Whether videos and audio play in the app. Windows has no player yet: the
  /// prebuilt libmpv for it is old (2023 FFmpeg) and its GPL sources aren't at
  /// hand, so there they open in the system's player.
  static bool inApp = !Platform.isWindows;

  /// Opens the local file at [path] for playing.
  static Future<MediaPlayer> Function(String path) open = _open;

  /// For sending: a video's size, length and a preview frame, or an audio
  /// file's length. Null if the file can't be read.
  static Future<MediaPreview?> Function(String path, {required bool video})
  probe = _probe;

  static Future<MediaPlayer> _open(String path) async {
    final c = VideoPlayerController.file(File(path));
    await c.initialize();
    return _VideoPlayerMedia(c);
  }

  static Future<MediaPreview?> _probe(
    String path, {
    required bool video,
  }) async {
    try {
      if (Platform.isAndroid) {
        final p = await probeMedia(path, video: video);
        return MediaPreview(
          thumbnail: p.frame,
          width: p.width,
          height: p.height,
          durationMs: p.durationMs,
        );
      }
      if (video) return await _probeWithMpv(path);
      // Audio on the desktop: the player reads the length.
      final c = VideoPlayerController.file(File(path));
      try {
        await c.initialize().timeout(const Duration(seconds: 10));
        final duration = c.value.duration.inMilliseconds;
        return MediaPreview(durationMs: duration > 0 ? duration : null);
      } finally {
        await c.dispose();
      }
    } catch (e) {
      debugPrint('media preview of $path: $e');
      return null;
    }
  }

  /// libmpv decodes a frame and takes a screenshot of it.
  static Future<MediaPreview?> _probeWithMpv(String path) async {
    final player = mk.Player();
    // The video output: without it, mpv decodes no pictures to screenshot.
    mkv.VideoController(player);
    try {
      await player.open(mk.Media(path), play: false);
      const wait = Duration(seconds: 10);
      final width = await player.stream.width
          .firstWhere((w) => (w ?? 0) > 0)
          .timeout(wait);
      final height = player.state.height;
      var duration = player.state.duration;
      if (duration == Duration.zero) {
        duration = await player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(wait, onTimeout: () => Duration.zero);
      }
      final at = _frameAt(duration);
      if (at > Duration.zero) {
        await player.seek(at);
        await player.stream.position
            .firstWhere((p) => p >= at - const Duration(milliseconds: 200))
            .timeout(wait, onTimeout: () => at);
      }
      final frame = await player.screenshot(format: 'image/jpeg');
      return MediaPreview(
        thumbnail: frame,
        width: width,
        height: height,
        durationMs: duration > Duration.zero ? duration.inMilliseconds : null,
      );
    } finally {
      await player.dispose();
    }
  }

  /// A frame a little in, past fade-ins and black first frames.
  static Duration _frameAt(Duration length) {
    final tenth = length ~/ 10;
    return tenth < const Duration(seconds: 1)
        ? tenth
        : const Duration(seconds: 1);
  }
}

class _VideoPlayerMedia extends MediaPlayer {
  _VideoPlayerMedia(this._c) {
    _c.addListener(notifyListeners);
  }
  final VideoPlayerController _c;

  @override
  PlayerState get state {
    final v = _c.value;
    final ended =
        v.isCompleted ||
        (!v.isPlaying &&
            v.duration > Duration.zero &&
            v.position >= v.duration);
    return PlayerState(
      position: v.position,
      duration: v.duration,
      playing: v.isPlaying,
      ended: ended,
      size: v.size.width > 0 ? v.size : null,
      error: v.hasError ? v.errorDescription : null,
    );
  }

  @override
  Future<void> play() async {
    if (state.ended) await _c.seekTo(Duration.zero);
    await _c.play();
  }

  @override
  Future<void> pause() => _c.pause();

  @override
  Future<void> seek(Duration to) => _c.seekTo(to);

  @override
  Widget view() =>
      AspectRatio(aspectRatio: _c.value.aspectRatio, child: VideoPlayer(_c));

  @override
  void dispose() {
    _c.removeListener(notifyListeners);
    _c.dispose();
    super.dispose();
  }
}

/// What plays right now. Starting one stops the other; the current one stays
/// alive while its message scrolls out of view, until another starts or the
/// chat closes. Listen to [current] (the message key) to notice either.
class NowPlaying {
  NowPlaying._();

  static final current = ValueNotifier<String?>(null);
  static MediaPlayer? _player;

  /// The player for message [key], if it's the current one.
  static MediaPlayer? of(String key) => key == current.value ? _player : null;

  /// Makes [player] (for message [key]) the current one; the previous one is
  /// stopped and released.
  static void start(String key, MediaPlayer player) {
    if (_player == player) return;
    final old = _player;
    _player = player;
    current.value = key;
    old?.pause();
    old?.dispose();
  }

  /// [player] is going away (its screen closed): release it if it's current.
  static void release(MediaPlayer player) {
    if (_player != player) return;
    _player = null;
    current.value = null;
    player.dispose();
  }

  /// Stops whatever plays (the chat closed).
  static void stop() {
    final p = _player;
    if (p != null) release(p);
  }
}

/// What the network allows, swappable in tests.
class NetworkPlatform {
  /// Whether media may be downloaded unasked (for previews): on phones only
  /// over Wi-Fi or Ethernet, not mobile data. Desktops always.
  static Future<bool> Function() autoDownloadAllowed = _allowed;

  /// Whether big transfers should be asked about first: on phones when not on
  /// Wi-Fi or Ethernet (or when that can't be told). Desktops never.
  static Future<bool> Function() onMobileData = () async =>
      Platform.isAndroid && !await _allowed();

  static Future<bool> _allowed() async {
    if (!Platform.isAndroid) return true;
    try {
      final kinds = await Connectivity().checkConnectivity();
      return kinds.any(
        (k) => k == ConnectivityResult.wifi || k == ConnectivityResult.ethernet,
      );
    } catch (e) {
      debugPrint('network: $e');
      return false;
    }
  }
}

/// A preview made here, for videos sent without one (some bridges do that): a
/// frame, plus the size and length the message may lack.
@immutable
class LocalPreview {
  const LocalPreview({
    required this.image,
    this.width,
    this.height,
    this.durationMs,
  });
  final File image;
  final int? width;
  final int? height;
  final int? durationMs;
}

/// Makes [LocalPreview]s: downloads the video (into the media cache, where
/// playing it later finds it), takes a frame, and keeps both next to it. One
/// video at a time, each once per run (and once ever, thanks to the files).
class LocalPreviews {
  LocalPreviews._();

  /// Larger videos only get a preview once played (no big downloads unasked).
  static const maxBytes = 20 * 1000 * 1000;

  static final _made = <String, Future<LocalPreview?>>{};

  /// Set while a probe runs; the next one waits for it.
  static Future<void>? _running;

  /// [unasked]: the user didn't play the video, so only on Wi-Fi (on phones);
  /// on mobile data nothing happens, and a later call tries again.
  static Future<LocalPreview?> of(
    Downloads downloads,
    String handle,
    String filename, {
    bool unasked = false,
  }) async {
    final made = _made[handle];
    if (made != null) return made;
    if (unasked && !await NetworkPlatform.autoDownloadAllowed()) return null;
    return _made[handle] ??= _make(downloads, handle, filename);
  }

  static Future<LocalPreview?> _make(
    Downloads downloads,
    String handle,
    String filename,
  ) async {
    try {
      final video = await downloads.playable(handle, filename);
      final dir = File(video).parent.path;
      final image = File('$dir/.tessera-preview.jpg');
      final info = File('$dir/.tessera-preview.json');
      if (image.existsSync() && info.existsSync()) {
        return _read(image, info);
      }
      // One at a time: each probe runs a decoder.
      while (_running != null) {
        await _running;
      }
      final done = Completer<void>();
      _running = done.future;
      try {
        final p = await PlayerPlatform.probe(video, video: true);
        final frame = p?.thumbnail;
        if (p == null || frame == null || frame.isEmpty) return null;
        image.writeAsBytesSync(frame);
        info.writeAsStringSync(
          jsonEncode({'w': p.width, 'h': p.height, 'ms': p.durationMs}),
        );
        return LocalPreview(
          image: image,
          width: p.width,
          height: p.height,
          durationMs: p.durationMs,
        );
      } finally {
        _running = null;
        done.complete();
      }
    } catch (e) {
      debugPrint('local preview of $filename: $e');
      return null;
    }
  }

  static LocalPreview _read(File image, File info) {
    final j = jsonDecode(info.readAsStringSync()) as Map<String, dynamic>;
    return LocalPreview(
      image: image,
      width: j['w'] as int?,
      height: j['h'] as int?,
      durationMs: j['ms'] as int?,
    );
  }

  /// Forgets what was made this run (tests).
  @visibleForTesting
  static void reset() {
    _made.clear();
    _running = null;
  }
}

/// `0:07`, `3:25`, `1:02:03`.
String formatDuration(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
}

/// File extensions sent as video or audio (with a preview / length).
const videoExtensions = {'mp4', 'm4v', 'mov', 'webm', 'mkv'};
const audioExtensions = {
  'mp3',
  'm4a',
  'aac',
  'ogg',
  'oga',
  'opus',
  'wav',
  'flac',
};

String _ext(String path) => path.split('.').last.toLowerCase();
bool looksLikeVideo(String path) => videoExtensions.contains(_ext(path));
bool looksLikeAudio(String path) => audioExtensions.contains(_ext(path));
