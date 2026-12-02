---
paths:
  - crates/tessera-core/src/notifications.rs
  - crates/tessera-core/src/push.rs
  - crates/tessera-core/tests/core/notifications.rs
  - crates/tessera-core/tests/core/push.rs
  - app/rust/src/api/notifications.rs
  - app/lib/state/notifications.dart
  - app/lib/state/push.dart
  - app/lib/state/incoming_calls.dart
  - app/lib/state/settings.dart
---

# Notifications

- Notifications follow the server's push rules (`register_notification_handler` in
  sync); one notification per chat (last 4 lines), none for the chat on screen
  while focused, none for events from before app start; deduplicated by event ID.
- Notifications on/off per device live in `settings.json`; turning them off also
  removes the pusher.
- Push (UnifiedPush, Android only) and headless starts: see `android.md`. Call
  rings as notifications: see `calls.md`.
