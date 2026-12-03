import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/members.dart';
import '../state/call.dart';
import '../state/incoming_calls.dart';
import '../widgets/avatar.dart';

/// The call in full: everyone's picture and the controls. Closing the screen
/// keeps the call going ([OngoingCallBar] brings it back); hanging up ends it.
class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.call});

  final CallController call;

  /// How many call screens are open (the ongoing-call bar hides meanwhile).
  static final shown = ValueNotifier<int>(0);

  /// Opens the call screen for [call] on top of the current route.
  static Future<void> open(BuildContext context, CallController call) =>
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => CallScreen(call: call)));

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  CallController get call => widget.call;
  bool _closing = false;

  // Not right away: the bar listening to it may be building right now.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => CallScreen.shown.value++,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => CallScreen.shown.value--,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: call,
      builder: (context, _) {
        if ((call.status == CallStatus.ended ||
                call.status == CallStatus.failed) &&
            !_closing) {
          _closing = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            final error = call.error;
            final note = error != null ? 'Call failed: $error' : call.endNote;
            if (note != null) {
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                SnackBar(
                  content: Text(note),
                  // Errors explain what to do; give time to read them.
                  duration: Duration(seconds: error != null ? 10 : 4),
                  showCloseIcon: error != null,
                ),
              );
            }
            Navigator.of(context).maybePop();
          });
        }
        final media = call.media;
        return Scaffold(
          backgroundColor: const Color(0xFF101214),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            foregroundColor: Colors.white,
            title: Text(call.roomName),
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: media == null
                      ? const Center(
                          child: Text(
                            'Connecting…',
                            style: TextStyle(color: Colors.white70),
                          ),
                        )
                      : _Grid(tiles: media.tiles, who: call.member),
                ),
                _Controls(call: call),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Grid extends StatelessWidget {
  const _Grid({required this.tiles, required this.who});
  final List<CallTile> tiles;

  /// The chat member behind a user ID, for name and picture.
  final Member? Function(String userId) who;

  Widget _tile(CallTile t) => _Tile(tile: t, member: who(t.userId));

  @override
  Widget build(BuildContext context) {
    final screens = tiles.where((t) => t.screen).toList();
    if (screens.isNotEmpty) {
      // A shared screen gets the room; the people a strip below it.
      final people = tiles.where((t) => !t.screen).toList();
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            Expanded(child: _tile(screens.first)),
            const SizedBox(height: 8),
            SizedBox(
              height: 120,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: people.length + screens.length - 1,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => AspectRatio(
                  aspectRatio: 4 / 3,
                  child: _tile([...people, ...screens.skip(1)][i]),
                ),
              ),
            ),
          ],
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final n = tiles.length;
        final wide = box.maxWidth > box.maxHeight;
        // Columns so tiles stay roughly square-ish whatever the window shape.
        final columns = n <= 1
            ? 1
            : n <= 2
            ? (wide ? 2 : 1)
            : n <= 4
            ? 2
            : 3;
        final rows = (n / columns).ceil().clamp(1, 99);
        final ratio = (box.maxWidth / columns) / (box.maxHeight / rows);
        return GridView.count(
          padding: const EdgeInsets.all(8),
          crossAxisCount: columns,
          childAspectRatio: ratio.isFinite && ratio > 0 ? ratio : 1,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          physics: const NeverScrollableScrollPhysics(),
          children: [for (final t in tiles) _tile(t)],
        );
      },
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.tile, this.member});
  final CallTile tile;
  final Member? member;

  @override
  Widget build(BuildContext context) {
    final displayName = member?.displayName;
    final person = tile.local
        ? 'You'
        : (displayName == null || displayName.isEmpty
              ? _localpart(tile.userId)
              : displayName);
    final name = tile.screen ? '$person · screen' : person;
    return AnimatedContainer(
      key: ValueKey('call-tile-${tile.id}'),
      duration: const Duration(milliseconds: 150),
      decoration: BoxDecoration(
        color: const Color(0xFF22262A),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: tile.speaking ? const Color(0xFF4CAF50) : Colors.transparent,
          width: 3,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (tile.video case final video?)
            video(context)
          else
            Center(
              child: InitialsAvatar(
                name: person,
                seed: tile.userId,
                size: 88,
                image: member?.avatarUrl,
              ),
            ),
          Positioned(
            left: 8,
            right: 8,
            bottom: 8,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (tile.muted) ...[
                      const Icon(Icons.mic_off, size: 16, color: Colors.white),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          // The account, small: names can repeat, IDs don't.
                          if (!tile.local)
                            Text(
                              tile.userId,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.call});
  final CallController call;

  Future<void> _share(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await call.toggleScreenShare(context);
    } catch (e) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Couldn\'t share the screen: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = call.media;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _RoundButton(
            key: const ValueKey('call-mic'),
            icon: (media?.micOn ?? true) ? Icons.mic : Icons.mic_off,
            tooltip: (media?.micOn ?? true) ? 'Mute' : 'Unmute',
            active: media?.micOn ?? true,
            onPressed: media == null ? null : () => media.setMic(!media.micOn),
          ),
          const SizedBox(width: 20),
          _RoundButton(
            key: const ValueKey('call-camera'),
            icon: (media?.cameraOn ?? false)
                ? Icons.videocam
                : Icons.videocam_off,
            tooltip: (media?.cameraOn ?? false)
                ? 'Turn camera off'
                : 'Turn camera on',
            active: media?.cameraOn ?? false,
            onPressed: media == null
                ? null
                : () => media.setCamera(!media.cameraOn),
          ),
          if (CallPlatform.canShareScreen()) ...[
            const SizedBox(width: 20),
            _RoundButton(
              key: const ValueKey('call-screen-share'),
              icon: (media?.screenShareOn ?? false)
                  ? Icons.stop_screen_share
                  : Icons.screen_share,
              tooltip: (media?.screenShareOn ?? false)
                  ? 'Stop sharing your screen'
                  : 'Share your screen',
              active: !(media?.screenShareOn ?? false),
              onPressed: media == null ? null : () => _share(context),
            ),
          ],
          const SizedBox(width: 20),
          _RoundButton(
            key: const ValueKey('call-hang-up'),
            icon: Icons.call_end,
            tooltip: 'Hang up',
            color: const Color(0xFFE53935),
            active: true,
            onPressed: call.hangUp,
          ),
        ],
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    super.key,
    required this.icon,
    this.tooltip,
    this.label,
    required this.active,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String? tooltip;

  /// For screen readers where no tooltip can show (above the navigator).
  final String? label;
  final bool active;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton.filled(
      tooltip: tooltip,
      iconSize: 28,
      padding: const EdgeInsets.all(16),
      style: IconButton.styleFrom(
        backgroundColor:
            color ?? (active ? const Color(0xFF3A3F44) : Colors.white),
        foregroundColor: color != null || active ? Colors.white : Colors.black,
      ),
      onPressed: onPressed,
      icon: Icon(icon, semanticLabel: label),
    );
  }
}

/// A slim bar while a call runs and its screen is closed: tap to go back.
class OngoingCallBar extends StatelessWidget {
  const OngoingCallBar({super.key, required this.navigator});

  final GlobalKey<NavigatorState> navigator;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([CallController.current, CallScreen.shown]),
      builder: (context, _) {
        final call = CallController.current.value;
        if (call == null || CallScreen.shown.value > 0) {
          return const SizedBox.shrink();
        }
        return Material(
          color: const Color(0xFF2E7D32),
          child: SafeArea(
            bottom: false,
            child: InkWell(
              key: const ValueKey('ongoing-call'),
              onTap: () {
                final nav = navigator.currentState;
                if (nav != null) {
                  nav.push(
                    MaterialPageRoute<void>(
                      builder: (_) => CallScreen(call: call),
                    ),
                  );
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(Icons.call, color: Colors.white, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Call in ${call.roomName} · tap to return',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    TextButton(
                      onPressed: call.hangUp,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Hang up'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

String _localpart(String userId) {
  final colon = userId.indexOf(':');
  final start = userId.startsWith('@') ? 1 : 0;
  return colon > start ? userId.substring(start, colon) : userId;
}

/// The ringing call on top of everything: who calls, decline or answer.
class IncomingCallCard extends StatelessWidget {
  const IncomingCallCard({
    super.key,
    required this.calls,
    required this.navigator,
  });

  final IncomingCalls calls;
  final GlobalKey<NavigatorState> navigator;

  Future<void> _accept({required bool video}) async {
    final call = await calls.accept(video: video);
    final nav = navigator.currentState;
    if (call == null || nav == null) return;
    await nav.push(
      MaterialPageRoute<void>(builder: (_) => CallScreen(call: call)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: calls,
      builder: (context, _) {
        final r = calls.ringing;
        if (r == null) return const SizedBox.shrink();
        if (calls.answerNow) {
          // Answer tapped in the notification.
          calls.answerNow = false;
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _accept(video: r.video),
          );
        }
        final what = r.video ? 'Video call' : 'Voice call';
        final where = r.roomName.isEmpty || r.roomName == r.senderName
            ? what
            : '$what · ${r.roomName}';
        final avatar = InitialsAvatar(
          name: r.senderName,
          seed: r.senderId,
          size: calls.overLockScreen ? 120 : 48,
          image: r.senderAvatar,
        );
        final name = Text(
          r.senderName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: calls.overLockScreen ? 28 : 16,
          ),
        );
        final subtitle = Text(
          where,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white70),
        );
        final decline = _RoundButton(
          key: const ValueKey('decline-call'),
          icon: Icons.call_end,
          label: 'Decline',
          color: const Color(0xFFE53935),
          active: true,
          onPressed: calls.decline,
        );
        final answer = _RoundButton(
          key: const ValueKey('accept-call'),
          icon: r.video ? Icons.videocam : Icons.call,
          label: 'Answer',
          color: const Color(0xFF2E7D32),
          active: true,
          onPressed: () => _accept(video: r.video),
        );
        if (calls.overLockScreen) {
          // Over the lock screen: opaque, all of the screen, nothing behind
          // it shows (the chats stay private until unlocked).
          return SizedBox.expand(
            key: const ValueKey('incoming-call'),
            child: Material(
              color: const Color(0xFF101214),
              child: SafeArea(
                child: Column(
                  children: [
                    const Spacer(),
                    avatar,
                    const SizedBox(height: 24),
                    name,
                    const SizedBox(height: 8),
                    subtitle,
                    const Spacer(flex: 2),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 48),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [decline, answer],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Card(
                key: const ValueKey('incoming-call'),
                margin: const EdgeInsets.all(12),
                color: const Color(0xFF22262A),
                elevation: 8,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      avatar,
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [name, subtitle],
                        ),
                      ),
                      decline,
                      const SizedBox(width: 12),
                      answer,
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
