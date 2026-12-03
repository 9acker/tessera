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
  None for what the user has read (`notifications::Reads`: own read receipt on
  the event or a later one, or an own event after it; a phone catching up got
  what was read or answered elsewhere), and a shown one is taken back when its
  chat is read elsewhere. Synapse's sliding sync counts are always 0, so
  receipts it is; a push asks the server once (own sliding sync with receipts
  on a notification client, 5 s at most; unsure means notify).
- **Several accounts**: notification IDs and payloads carry the account's user ID
  (`room|<account>|<room>`; a bare room ID is from before and goes to the first
  account); the plugin is initialised once and clicks are routed to the
  account's controller (kept until it is restored). A click on another
  account's notification switches to it. Messages from another own account
  don't notify, and an event seen by two own accounts (a shared chat) notifies
  once. Every account's incoming calls ring in the app.
- Notifications on/off per device live in `settings.json`; turning them off also
  removes the pusher.
- Push (UnifiedPush, Android only) and headless starts: see `android.md`. Call
  rings as notifications: see `calls.md`.
