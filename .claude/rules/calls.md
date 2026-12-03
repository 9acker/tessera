---
paths:
  - crates/tessera-core/src/calls.rs
  - crates/tessera-core/src/call_keys.rs
  - crates/tessera-core/tests/core/calls.rs
  - crates/tessera-core/tests/core/call_keys.rs
  - crates/tessera-core/tests/core/live_calls.rs
  - app/rust/src/api/calls.rs
  - app/lib/state/call.dart
  - app/lib/state/incoming_calls.dart
  - app/lib/state/ringtone.dart
  - app/lib/screens/call_screen.dart
  - app/android/app/src/main/kotlin/chat/tessera/tessera/CallService.kt
  - app/android/app/src/main/kotlin/chat/tessera/tessera/MainActivity.kt
  - app/integration_test/call_media_test.dart
  - scripts/call-stack
  - scripts/call-media-test
  - scripts/e2e/**
---

# Calls (MatrixRTC)

Matrix side in `tessera-core/src/calls.rs`, media in Dart with `livekit_client`
(flutter_webrtc ships a prebuilt libwebrtc; FrameCryptor for E2EE on every
platform). Wire format = Element Call's, so calls are shared with Element X/Web:
`org.matrix.msc3401.call.member` state per device (`_@user:server_DEVICE_m.call`),
focus = the oldest member's `livekit_service_url`, else our homeserver's
(`/rtc/transports`, well-known fallback); JWT from lk-jwt-service `/sfu/get`
(LiveKit identity `@user:server:DEVICE`). Leaving on a crash: a delayed empty
membership (MSC4140) restarted every 5 s. matrix-sdk 0.20's `into_delayed` and
`update_delayed_event` use a newer MSC4140 revision than Synapse, so we send the
query-parameter variant ourselves and update via the v1 endpoint first.

**Why still `/sfu/get`** (checked 2026-12-01): lk-jwt-service 0.10 calls it
legacy, but its successor `/get_token` (MSC4195) hands out a *hashed* LiveKit
identity and belongs to MatrixRTC's "Matrix 2.0" mode (other membership events,
member IDs). Element Call 0.29's default ("Compatibility") still uses `/sfu/get`
with `@user:server:DEVICE`, which its E2EE keys are bound to. Move together with
Element Call's default, membership format and identity at once, not the endpoint
alone.

Starting a call sends `m.rtc.notification` (ring in DMs). In DMs the call ends
when the other one leaves (after 2 s alone, a reconnect may follow), declines our
ring (`m.rtc.decline` from them, `CallRing.rejected`) or doesn't answer within the
ring's 30 s ("No answer"); group calls go on.

**No call service of our own** (homeserver without LiveKit): joining still works,
through the oldest member's service. Starting doesn't, so the call buttons check
`calls_available` first and explain it in a dialog; in DMs it offers to send "could
you call me?" (only on the user's click, never automatically). Refusals from a
call service name its host, status and its `error` text (`calls::refusal`).
In the timeline, rings are a line ("Bob started a video call · declined") and
call membership state is filtered out (it showed as "Chat settings changed").

**Heartbeat**: Dart calls `ActiveCall.heartbeat()` every 5 s; once they stop for
20 s, Rust stops restarting the delayed leave, so the server ends the membership.
Needed on Android: swiping the app away kills the Flutter engine (media, UI) but
the call's foreground service keeps the process, and with it the Rust keep-alive,
which left a ghost membership ("Join · 1") for minutes. `CallService.onTaskRemoved`
leaves the calls right away through JNI (`NativeInit.leaveCalls` →
`api::calls::leave_all_calls`) and stops the service. The other side of a direct
call also ends when our Matrix membership goes, not only our LiveKit connection
(which may linger after the engine died).

**Ringing in the background / closed / locked (Android)**: a ring that arrives by
push (headless engine; `NotificationController(headless: true)`, which never
counts as "on screen") or by sync while in the background becomes a call
notification (`showCall`: channel `incoming_calls`, ringtone with FLAG_INSISTENT,
call vibration, `fullScreenIntent`, Answer/Decline, payload `call|{json}` =
`CallNotice`). The app, opened by it, rings in its card instead (`IncomingCalls`;
the notification is cancelled; in the background only the notification rings). On
a locked phone the card becomes an opaque full-screen page *before*
`overLockScreen` (setShowWhenLocked) shows the app there, so the chats never show
without unlocking; Answer asks to unlock (requestDismissKeyguard), Decline doesn't.
Android 14+ needs the user's permission for full-screen intents (Settings shows a
tile while it's missing).

**Screen sharing**: `CallController.toggleScreenShare`; Android asks the system's
consent first (`Helper.requestCapturePermission`), then restarts `CallService` with
the mediaProjection type (Android 14+ wants it before capturing), desktop picks a
screen/window (`ScreenPicker`, flutter_webrtc's `desktopCapturer`). **Linux lists
screens only**: windows come from X11, which a Flatpak on Wayland doesn't get, and
libwebrtc then calls its missing window capturer (SIGSEGV in
`RTCDesktopMediaListImpl`); screens go through the desktop portal (PipeWire), whose
dialog picks screen or window, so with one source our picker steps aside.
**Android "stop sharing"**: flutter_webrtc ignores `MediaProjection.Callback.onStop`
(the call kept a black screen); `MainActivity.watchScreenCapture` reaches the
capturer by reflection (its classes are kept from R8) and reports it
(`CallPlatform.screenCaptureStopped`). Windows/macOS: enabled, untried. Received
screens are a tile of their own (`CallTile.screen`, shown large and whole).
`scripts/call-media-test --screen` has Element Call share a fake screen that
Tessera must decode.

Group calls don't ring; their start notifies only through the standard push rules
(`m.mentions.room`: only if the starter may notify the room, moderators by
default). The user chose to keep that standard (2026-12-01), not to notify every
group call start. While the app is open, a ringing call gets no system
notification (the card rings; `NewNotification.isCall`); Android vibrates like a
call (ringtone vibration, not in silent mode). One call at a time
(`CallController.current`); closing the call screen keeps it (`OngoingCallBar`).
Tiles show the chat member's display name (and picture without camera), the
Matrix ID small below it (names can repeat); `CallController` loads the chat's
members on connect and again when someone unknown joins. Camera in the Flatpak
needs `--device=all` (V4L2, no portal in libwebrtc).

**E2EE** (in encrypted chats, like Element Call): `call_keys.rs` sends each
device's random 16-byte key as an Olm-encrypted to-device
`io.element.call.encryption_keys` (`member.claimed_device_id` must match the Olm
sender device), sends the current key to newcomers, rotates on leave and uses the
new key after 5 s. Dart builds the key provider itself (livekit_client doesn't
expose it): HKDF, no ratchet, key ring 256, keys per identity
`@user:server:DEVICE`. Keys sent as room events (older Element Call) are not read.

**Incoming**: `m.rtc.notification` with `notification_type: ring` from others,
still within its lifetime, rings (`IncomingCalls`, a card above the navigator, so
no tooltips there); it stops on our own `m.rtc.decline`, when our user shows up in
the call (answered elsewhere), when the caller's membership goes, or at expiry.
System notifications say "📞 Incoming call". Ringtone (`Ringtone`): Android plays
the user's ringtone (`MainActivity`, channel `tessera/call_service`), Linux/macOS a
chime synthesized in Dart (no sound file to license), Windows none. Android keeps
calls alive in the background with `CallService` (foreground service, types
microphone|camera as granted).

**Other call decisions**
- Groups let members join calls: `create_group` sets the power level of
  `org.matrix.msc3401.call.member` to 0 (like Element); otherwise only moderators
  could send the membership (Element Call got 403 in such a room).
- Leaving a call must not wait for the key stream: cancelling the Dart
  subscription to `watchMediaKeys` only completes once Rust ends the stream, which
  happens when the call is left; awaiting it first meant hanging up never left.
- livekit_client asks NetworkManager (connectivity_plus, system D-Bus) before
  connecting: the Flatpak has `--system-talk-name=org.freedesktop.NetworkManager`;
  the dev container has no system bus of its own, so the media test uses the host's.

**Verified (2026-12-01)**: encrypted media both ways with Element Call 0.29 on the
local stack, from Linux and from an Android phone. By hand on Android against the
desktop and Element Call: DM video calls both ways, mic/camera toggles, background
with the service, ringing with ringtone and vibration, decline, no answer, hang-up
ending both sides, swiping the app away, a group call of three, ringing in the
background / over the lock screen / app closed (push), screen sharing from the
phone (incl. "stop sharing") and from Linux (portal). Not tried (user's choice):
Element X, a real server. Screen sharing on Windows/macOS untried.

Testing calls: see `.claude/rules/testing.md` (call stack, media test).
