---
paths:
  - crates/tessera-core/src/packs.rs
  - crates/tessera-core/src/image_pack.rs
  - crates/tessera-core/src/compose.rs
  - crates/tessera-core/tests/core/packs.rs
  - app/rust/src/api/emoji.rs
  - app/lib/state/pack_usage.dart
  - app/lib/widgets/emoji_picker.dart
  - app/lib/widgets/reaction_picker.dart
  - app/lib/widgets/animated_frames.dart
  - app/lib/widgets/mxc_image.dart
  - app/lib/widgets/composer.dart
---

# Image packs, stickers, custom reactions

- **Image packs**: stable `m.room.image_pack` + `m.image_pack.rooms`, legacy
  `im.ponies.*` (legacy room packs fetched from the server: sliding sync doesn't
  sync them; the answers, "no pack" included, are kept in the state store
  (`packs::Fetch`): opening a chat uses them and refreshes ones older than 10 min
  in the background, opening the picker asks the server). Order: personal →
  enabled-everywhere → room → canonical spaces. Picker tabs per pack, recently used
  packs first (`pack_usage.json` in the account folder). The Emoji tab starts
  with "Recently used" (last 32 standard and custom emoji, newest first, same
  file under `recentEmoji`; custom ones only while a pack of the chat offers
  them); like the pack order it is frozen while the picker is open. Own pack creation/editing
  is postponed. Sending never waits for packs to load (legacy packs come from the
  server): cached packs are used, a refresh keeps the old ones meanwhile, and with
  none loaded only a message with `:` waits, at most 2 s. An open chat reloads its
  packs when a pack event arrives for it, a space or a room whose pack it offers,
  or the enabled-everywhere list changes (`RoomTimeline::watch_packs`, ended by
  `close`). Copies of a pack (same images, or same name and shortcodes) show once
  (`merge_packs`).
- **Sticker/animation performance**: `FrameCache` decodes once at display size
  (boxes rounded up to 16 px; a decode up to 1.5× larger, or at the image's own
  size, serves smaller boxes), at most 2 decodes at a time, stills (pack tabs)
  ahead of animations, background prefetch; decoded frames live in memory only;
  `MxcImage(transparent: true)` skips JPEG thumbnails (they lose transparency) and
  uses the original file. GIF/WebP decoding is CPU-only; that's expected.
- **Reactions with custom emoji**: key = `mxc://` URL, plus `shortcode` and
  `com.beeper.reaction.shortcode` (MSC4027).
