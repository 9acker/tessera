// Real call media against scripts/call-stack: Tessera (as alice) joins a call
// someone else (Element Call in a headless browser, as bob) is already in, and
// checks that the other side's end-to-end encrypted video and audio decode.
// Our own audio goes the other way; the browser side checks that.
//
// Driven by scripts/call-media-test, which sets up the room and the browser:
//
//   flutter test integration_test/call_media_test.dart -d linux \
//     --dart-define=ROOM_ID=!room:localhost:18448
//
// Without ROOM_ID the test does nothing (so a plain `flutter test
// integration_test` stays offline).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:livekit_client/src/stats/stats.dart'
    show AudioReceiverStats, VideoReceiverStats;
import 'package:material_ui/material_ui.dart';
import 'package:tessera/src/rust/api/client.dart';
import 'package:tessera/src/rust/frb_generated.dart';
import 'package:tessera/state/call.dart';

const roomId = String.fromEnvironment('ROOM_ID');
const homeserver = String.fromEnvironment(
  'HOMESERVER',
  defaultValue: 'http://localhost:18008',
);
const user = String.fromEnvironment('USER', defaultValue: 'alice');
const peer = String.fromEnvironment('PEER', defaultValue: '@bob:');

/// Publish our camera too (the real webcam: off unless asked for).
const camera = bool.fromEnvironment('CAMERA');

/// The other side shares its screen: it must decode too.
const screen = bool.fromEnvironment('SCREEN');

/// How long to stay after our checks passed, so the other side can check ours.
const stay = int.fromEnvironment('STAY_SECONDS', defaultValue: 15);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'encrypted video and audio from Element Call decode in Tessera',
    (tester) async {
      await RustLib.init();
      late TesseraClient client;
      late CallController call;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('tessera-media-');
        client = await login(
          dataDir: dir.path,
          server: homeserver,
          user: user,
          password: 'tessera',
        );
        await client.startSync();
        // The other side is in the call already: we join on its SFU.
        await _until('the room synced', 60, () async {
          try {
            await client.roomDetails(roomId: roomId);
            return true;
          } catch (_) {
            return false;
          }
        });
        await _until('$peer… in the call', 60, () async {
          final users = await client
              .watchCall(roomId: roomId)
              .first
              .catchError((_) => <String>[]);
          return users.any((u) => u.startsWith(peer));
        });
        call = CallController.start(
          client: client,
          roomId: roomId,
          roomName: 'Media test',
          video: camera,
        );
        await _until('connected', 30, () async {
          if (call.status == CallStatus.failed) {
            fail('call failed: ${call.error}');
          }
          return call.status == CallStatus.connected;
        });
      });
      final room = (call.media! as LiveKitMedia).room;
      final e2ee = <String>[];
      final events = room.createListener()
        ..on<lk.TrackE2EEStateEvent>((e) {
          e2ee.add('${e.participant.identity}: ${e.state.name}');
        });

      lk.RemoteParticipant? other() => room.remoteParticipants.values
          .where((p) => p.identity.startsWith(peer))
          .firstOrNull;
      T? track<T extends lk.Track>(lk.TrackSource source) => other()
          ?.trackPublications
          .values
          .where((t) => t.source == source)
          .map((t) => t.track)
          .whereType<T>()
          .firstOrNull;

      // Video only flows while shown (adaptive stream): show it.
      Future<void> show() async {
        final video = track<lk.RemoteVideoTrack>(lk.TrackSource.camera);
        final shared = track<lk.RemoteVideoTrack>(
          lk.TrackSource.screenShareVideo,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Row(
              children: [
                for (final t in [video, shared])
                  if (t != null)
                    SizedBox(
                      width: 320,
                      height: 240,
                      child: lk.VideoTrackRenderer(t),
                    ),
              ],
            ),
          ),
        );
      }

      VideoReceiverStats? videoStats;
      VideoReceiverStats? screenStats;
      AudioReceiverStats? audioStats;
      var ok = false;
      for (var i = 0; i < 90 && !ok; i++) {
        await show();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          videoStats = await track<lk.RemoteVideoTrack>(lk.TrackSource.camera)
              ?.getReceiverStats();
          screenStats = await track<lk.RemoteVideoTrack>(
            lk.TrackSource.screenShareVideo,
          )?.getReceiverStats();
          audioStats = await track<lk.RemoteAudioTrack>(
            lk.TrackSource.microphone,
          )?.getReceiverStats();
        });
        ok =
            (videoStats?.framesDecoded ?? 0) > 30 &&
            (audioStats?.totalAudioEnergy ?? 0) > 0.001 &&
            (!screen || (screenStats?.framesDecoded ?? 0) > 10);
      }
      final summary =
          'participants: ${room.remoteParticipants.values.map((p) => p.identity).toList()}\n'
          'video: decoded ${videoStats?.framesDecoded}, received '
          '${videoStats?.framesReceived}, ${videoStats?.frameWidth}x${videoStats?.frameHeight}\n'
          'screen: decoded ${screenStats?.framesDecoded}, '
          '${screenStats?.frameWidth}x${screenStats?.frameHeight}\n'
          'audio: energy ${audioStats?.totalAudioEnergy}, duration '
          '${audioStats?.totalSamplesDuration} s, concealed ${audioStats?.concealedSamples}\n'
          'e2ee: $e2ee';
      debugPrint('call media: $summary');
      expect(room.e2eeManager, isNotNull, reason: 'the call is encrypted');
      expect(ok, isTrue, reason: summary);
      expect(
        e2ee.where((s) => s.endsWith('kDecryptionFailed')),
        isEmpty,
        reason: summary,
      );

      // Let the other side check our audio, then hang up.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(seconds: stay));
        await _step('events', events.dispose);
        await _step('hang up', call.hangUp);
        // Hanging up leaves the call for the others too.
        final me = client.userId();
        await _until('our membership gone', 20, () async {
          final users = await client.watchCall(roomId: roomId).first;
          return !users.contains(me);
        });
        await _step('stop sync', client.stopSync);
      });
      await tester.pumpWidget(const SizedBox());
    },
    skip: roomId.isEmpty,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Future<void> _until(
  String what,
  int seconds,
  Future<bool> Function() check,
) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!await check()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 300));
  }
}

/// Runs a teardown step; hanging is a bug, so it fails after 20 s.
Future<void> _step(String name, Future<void> Function() step) async {
  final watch = Stopwatch()..start();
  await step().timeout(
    const Duration(seconds: 20),
    onTimeout: () => fail('$name hangs'),
  );
  debugPrint('call media: $name took ${watch.elapsedMilliseconds} ms');
}
