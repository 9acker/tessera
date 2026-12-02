import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/timeline.dart';
import '../state/files.dart';
import '../state/media_player.dart';
import 'data_saver.dart';
import 'mxc_image.dart';

/// A video in the chat: its preview frame (or a dark box), a play button and
/// its length. Tapping opens [VideoScreen].
class VideoTile extends StatefulWidget {
  const VideoTile({
    super.key,
    required this.message,
    this.maxBox = 280,
    this.box,
    this.radius = 12,
  });
  final ChatMessage message;
  final double maxBox;

  /// A fixed size (a gallery tile); else the video's own shape.
  final Size? box;
  final double radius;

  @override
  State<VideoTile> createState() => _VideoTileState();
}

class _VideoTileState extends State<VideoTile> {
  /// Made here when the message has no preview (see [LocalPreviews]).
  LocalPreview? _local;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(VideoTile old) {
    super.didUpdateWidget(old);
    if (old.message.media != widget.message.media) {
      _local = null;
      _schedule();
    }
  }

  /// Small videos get a preview right away, others once played. After the
  /// frame: the download notifies listeners, which mustn't happen in a build.
  void _schedule() {
    final size = widget.message.size?.toInt();
    if (size == null || size > LocalPreviews.maxBytes) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _makePreview(unasked: true);
    });
  }

  void _makePreview({bool unasked = false}) {
    final m = widget.message;
    final handle = m.media;
    final downloads = DownloadsScope.maybeOf(context);
    if (m.thumbnail != null || handle == null || downloads == null) return;
    LocalPreviews.of(downloads, handle, m.text, unasked: unasked).then((p) {
      if (mounted && p != null) setState(() => _local = p);
    });
  }

  Future<void> _play() async {
    await openVideo(context, widget.message);
    // Downloaded now: a preview costs nothing more.
    if (mounted && _local == null) _makePreview();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final local = _local;
    final maxBox = widget.maxBox;
    var w = (m.width ?? local?.width ?? 16).toDouble();
    var h = (m.height ?? local?.height ?? 9).toDouble();
    final scale = maxBox / (w > h ? w : h);
    w = (w * scale).clamp(120, maxBox);
    h = (h * scale).clamp(90, maxBox);
    if (widget.box case final box?) {
      w = box.width;
      h = box.height;
    }
    final dark = Container(color: const Color(0xFF202124));
    final thumb = m.thumbnail;
    final px = (maxBox * MediaQuery.devicePixelRatioOf(context)).ceil();
    final duration = m.durationMs ?? local?.durationMs;
    return Semantics(
      button: true,
      label: 'Play video ${m.text}',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: _play,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (thumb != null)
                  MxcImage(
                    handle: thumb,
                    maxSize: px,
                    width: w,
                    height: h,
                    placeholder: dark,
                  )
                else if (local != null)
                  Image.file(
                    local.image,
                    key: const ValueKey('local-preview'),
                    fit: BoxFit.cover,
                    cacheWidth: px,
                    errorBuilder: (_, _, _) => dark,
                  )
                else
                  dark,
                Center(
                  child: _DownloadAware(
                    handle: m.media,
                    child: const _RoundButton(icon: Icons.play_arrow_rounded),
                  ),
                ),
                if (duration != null)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: _Badge(
                      formatDuration(Duration(milliseconds: duration)),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// [child], or a spinner while [handle] downloads.
class _DownloadAware extends StatelessWidget {
  const _DownloadAware({required this.handle, required this.child});
  final String? handle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final downloads = DownloadsScope.maybeOf(context);
    final h = handle;
    if (downloads == null || h == null) return child;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) =>
          downloads.isSaving(h) ? const _RoundButton(spinner: true) : child,
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({this.icon, this.spinner = false});
  final IconData? icon;
  final bool spinner;

  @override
  Widget build(BuildContext context) => Container(
    width: 52,
    height: 52,
    decoration: const BoxDecoration(
      color: Color(0x99000000),
      shape: BoxShape.circle,
    ),
    alignment: Alignment.center,
    child: spinner
        ? const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(
              strokeWidth: 2.5,
              color: Colors.white,
            ),
          )
        : Icon(icon, color: Colors.white, size: 34),
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0x99000000),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: const TextStyle(color: Colors.white, fontSize: 12),
    ),
  );
}

/// Downloads (once) and plays a video full screen.
Future<void> openVideo(BuildContext context, ChatMessage m) async {
  final handle = m.media;
  final downloads = DownloadsScope.maybeOf(context);
  if (handle == null || downloads == null) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final navigator = Navigator.of(context);
  if (!await allowDownload(context, downloads, m)) return;
  try {
    final path = await downloads.playable(handle, m.text);
    if (!PlayerPlatform.inApp) return await FilePlatform.open(path);
    final player = await PlayerPlatform.open(path);
    NowPlaying.start(m.key, player);
    await navigator.push(
      PageRouteBuilder<void>(
        barrierColor: Colors.black,
        pageBuilder: (_, _, _) => DownloadsScope(
          downloads: downloads,
          child: VideoScreen(message: m, player: player),
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
    NowPlaying.release(player);
  } catch (e) {
    messenger?.showSnackBar(
      SnackBar(content: Text('Could not play ${m.text}: $e')),
    );
  }
}

/// A video full screen: tap shows or hides the controls; space plays/pauses.
class VideoScreen extends StatefulWidget {
  const VideoScreen({super.key, required this.message, required this.player});
  final ChatMessage message;
  final MediaPlayer player;

  @override
  State<VideoScreen> createState() => _VideoScreenState();
}

class _VideoScreenState extends State<VideoScreen> {
  bool _controls = true;

  @override
  void initState() {
    super.initState();
    widget.player.play();
  }

  void _toggle() {
    final p = widget.player;
    p.state.playing ? p.pause() : p.play();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.space): _toggle},
      child: Focus(
        autofocus: true,
        child: ScaffoldMessenger(
          child: Scaffold(
            backgroundColor: Colors.black,
            extendBodyBehindAppBar: true,
            appBar: _controls
                ? AppBar(
                    backgroundColor: const Color(0x66000000),
                    foregroundColor: Colors.white,
                    title: Text(
                      widget.message.text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    actions: [SaveMediaButton(message: widget.message)],
                  )
                : null,
            body: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _controls = !_controls),
              child: Stack(
                children: [
                  Center(child: p.view()),
                  if (_controls)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: SafeArea(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                          child: PlayerControls(player: p, color: Colors.white),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Play/pause, a seek bar and the time.
class PlayerControls extends StatefulWidget {
  const PlayerControls({
    super.key,
    required this.player,
    required this.color,
    this.compact = false,
  });
  final MediaPlayer player;
  final Color color;

  /// In a message bubble: a smaller button, the time under the bar.
  final bool compact;

  @override
  State<PlayerControls> createState() => _PlayerControlsState();
}

class _PlayerControlsState extends State<PlayerControls> {
  /// While dragging the bar: where to, so it doesn't jump back meanwhile.
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final p = widget.player;
    return ListenableBuilder(
      listenable: p,
      builder: (context, _) {
        final s = p.state;
        final total = s.duration.inMilliseconds.toDouble();
        final at = _dragging ?? s.position.inMilliseconds.toDouble();
        final value = total <= 0 ? 0.0 : at.clamp(0, total).toDouble();
        final color = widget.color;
        final time = Text(
          '${formatDuration(Duration(milliseconds: value.round()))} / '
          '${formatDuration(s.duration)}',
          style: TextStyle(
            color: color.withValues(alpha: 0.85),
            fontSize: 12,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        );
        final slider = SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            activeTrackColor: color,
            thumbColor: color,
            inactiveTrackColor: color.withValues(alpha: 0.3),
          ),
          child: Slider(
            value: value,
            max: total <= 0 ? 1 : total,
            onChanged: total <= 0 ? null : (v) => setState(() => _dragging = v),
            onChangeEnd: (v) async {
              await p.seek(Duration(milliseconds: v.round()));
              if (mounted) setState(() => _dragging = null);
            },
          ),
        );
        final button = IconButton(
          tooltip: s.playing ? 'Pause' : 'Play',
          iconSize: widget.compact ? 30 : 36,
          color: color,
          icon: Icon(
            s.playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
          ),
          onPressed: () => s.playing ? p.pause() : p.play(),
        );
        if (s.error != null) {
          return Text(
            'Can’t play this: ${s.error}',
            style: TextStyle(color: color),
          );
        }
        if (widget.compact) {
          return Row(
            children: [
              button,
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    slider,
                    Padding(
                      padding: const EdgeInsets.only(left: 14),
                      child: time,
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return Row(
          children: [
            button,
            Expanded(child: slider),
            time,
            const SizedBox(width: 8),
          ],
        );
      },
    );
  }
}

/// A voice message or song in the chat, played in place.
class AudioTile extends StatefulWidget {
  const AudioTile({super.key, required this.message, required this.color});
  final ChatMessage message;
  final Color color;

  @override
  State<AudioTile> createState() => _AudioTileState();
}

class _AudioTileState extends State<AudioTile> {
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    NowPlaying.current.addListener(_changed);
  }

  @override
  void dispose() {
    NowPlaying.current.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    final m = widget.message;
    final handle = m.media;
    final downloads = DownloadsScope.maybeOf(context);
    if (handle == null || downloads == null || _loading) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (!await allowDownload(context, downloads, m)) return;
    setState(() => _loading = true);
    try {
      final path = await downloads.playable(handle, m.text);
      if (!PlayerPlatform.inApp) return await FilePlatform.open(path);
      final player = await PlayerPlatform.open(path);
      NowPlaying.start(m.key, player);
      await player.play();
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Could not play ${m.text}: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.message;
    final color = widget.color;
    final player = NowPlaying.of(m.key);
    final name = Text(
      m.text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: color, fontSize: 13),
    );
    final Widget controls;
    if (player != null) {
      controls = PlayerControls(player: player, color: color, compact: true);
    } else {
      final length = m.durationMs;
      controls = Row(
        children: [
          IconButton(
            tooltip: 'Play',
            iconSize: 30,
            color: color,
            onPressed: _loading ? null : _start,
            icon: _loading
                ? SizedBox.square(
                    dimension: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: color,
                    ),
                  )
                : const Icon(Icons.play_arrow_rounded),
          ),
          Expanded(
            child: Container(
              height: 3,
              margin: const EdgeInsets.symmetric(horizontal: 14),
              color: color.withValues(alpha: 0.3),
            ),
          ),
          if (length != null)
            Text(
              formatDuration(Duration(milliseconds: length)),
              style: TextStyle(
                color: color.withValues(alpha: 0.85),
                fontSize: 12,
              ),
            ),
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          controls,
          Padding(padding: const EdgeInsets.only(left: 12), child: name),
        ],
      ),
    );
  }
}

/// Saves a photo or video to the downloads folder (with "Open" afterwards).
class SaveMediaButton extends StatelessWidget {
  const SaveMediaButton({super.key, required this.message});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final downloads = DownloadsScope.maybeOf(context);
    final handle = message.media;
    if (downloads == null || handle == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) => IconButton(
        tooltip: 'Save',
        icon: downloads.isSaving(handle)
            ? const SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(Icons.download_outlined),
        onPressed: () => saveMedia(context, message),
      ),
    );
  }
}

/// Saves the message's file to the downloads folder and offers to open it.
Future<void> saveMedia(BuildContext context, ChatMessage m) async {
  final downloads = DownloadsScope.maybeOf(context);
  final handle = m.media;
  if (downloads == null || handle == null) return;
  final messenger = ScaffoldMessenger.of(context);
  if (!await allowDownload(context, downloads, m)) return;
  try {
    final path = await downloads.save(handle, m.text);
    messenger.showSnackBar(
      SnackBar(
        content: Text('Saved to $path'),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => FilePlatform.open(path),
        ),
      ),
    );
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not save: $e')));
  }
}
