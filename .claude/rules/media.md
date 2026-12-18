---
paths:
  - crates/tessera-core/src/media.rs
  - crates/tessera-core/src/attachments.rs
  - crates/tessera-core/tests/core/media.rs
  - app/lib/state/files.dart
  - app/lib/state/media_player.dart
  - app/lib/widgets/attachment_dialog.dart
  - app/lib/widgets/data_saver.dart
  - app/lib/widgets/media_players.dart
  - app/lib/widgets/mxc_image.dart
  - app/lib/widgets/animated_frames.dart
  - app/lib/widgets/photo_editor.dart
  - app/lib/widgets/message_bubble.dart
  - app/lib/screens/chat_view.dart
  - app/lib/screens/forward.dart
  - app/android/app/src/main/kotlin/chat/tessera/tessera/VideoCompressor.kt
  - app/third_party/media_kit_video/**
---

# Media, attachments, video

- **Media** by opaque handles (`mxc://` or encrypted-file JSON), authenticated
  media, thumbnails in fixed sizes (64/128/320/800) so caches are reused.
- **Photos/files**: EXIF/GPS/XMP/IPTC stripped before upload, 800 px thumbnail,
  sent through the send queue (local echo at once). **Standard quality** (the
  default; the attachment dialog's "Original quality" switch turns it off): photos
  at most 2048 px, JPEG 82 unless transparent (then PNG), kept as they are if
  re-encoding saves less than a fifth; GIFs never touched (`attachments::Quality`).
  Videos on Android go through Media3 Transformer first (`VideoCompressor.kt`:
  H.264 ≤ 720 px short side, 2.5 Mbit/s, AAC; skipped if already that small; same
  Media3 version as video_player_android's ExoPlayer, they must match), with
  progress above the composer; desktop has no encoder (no FFmpeg linking) and
  sends videos as they are. Original quality: pixels kept (lossless unless the
  photo must be rotated upright). Received files: saved to Downloads, never
  overwriting, opened with the system app.
- **Mobile data** (`widgets/data_saver.dart`, `NetworkPlatform.onMobileData`:
  Android without Wi-Fi/Ethernet; desktops never): transfers from 5 MB on ask
  first, they're never blocked. Downloads: playing video/audio, opening or saving a
  file (not when it's here already, `Downloads.isLocal`), the image viewer's
  original (declined: the 800 px thumbnail). Uploads: after videos are compressed,
  the estimate (photos in standard quality count ≤ 1.5 MB each); declined, nothing
  is sent and the caption returns. Unasked downloads (video previews) happen on
  Wi-Fi only.
- **Attachment confirmation**: phones (< 600 dp wide) get a full-screen page
  (preview takes what the keyboard leaves, caption + round send button at the
  bottom, keyboard up at once, "HD" toggle for original quality in the app bar),
  wider screens a dialog. A dialog had no room above a phone's keyboard. Filled
  buttons are full width by theme (login and the like); dialogs use
  `dialogFilledButton`.
- **Cropping photos before sending**: the attachment dialog (also for shares)
  opens `PhotoEditorScreen` per photo (not GIFs): crop with free or fixed ratio,
  quarter turns. Rust (`attachments::edit_image_file`) applies it to the *original*
  each time (re-editing doesn't stack losses): upright, turn, crop, JPEG stays JPEG
  (quality 95), others become PNG; written to a folder of its own in the temp dir
  so the name stays.
- **Galleries** (`ChatView._galleries`): photos/videos next to each other from one
  sender within 2 min of the first show as one bubble with a grid (the user's
  choice); only the first may carry a caption or reply (Tessera sends several files
  that way). Each tile keeps its own menu; reactions are shown added up; selecting
  takes the gallery as a unit. Display only: each photo is still its own event (no
  MSC4274 `m.gallery`).
- **Image viewer** (`widgets/image_viewer.dart`): pages through the chat's
  loaded photos (`ChatImages` above the timeline; videos not included), by swipe,
  mouse wheel, ←/→ and arrow buttons on desktops. Zoom (up to 6×): pinch, double
  tap/click (2.5× at that spot, again = whole photo), Ctrl+wheel, +/−/0, and
  zoom buttons in the app bar on desktops; each page's `TransformationController`
  is the viewer's. While zoomed in, paging is off and the plain wheel zooms; with
  two fingers down paging is off too (a pinch must never turn the page). A photo
  left behind is whole again. On mobile data only the tapped photo asks for its original;
  the others load their original only if that needs no asking (< 5 MB), else the
  800 px thumbnail.
- **Forwarding** (`RoomTimeline::forward`) sends the original content (as last
  edited, no reply/thread/mentions) through the target room's send queue: media
  keep their file and key, nothing is downloaded or uploaded again, and it works on
  desktop. Not through Android's share sheet (the user asked): that would re-upload
  in "standard quality" and lose stickers/formatting. Messages can be selected
  (menu "Select", then tap) to copy, share or forward several at once.
- **Video/audio**: one API (`video_player`) everywhere; Android uses ExoPlayer,
  Linux libmpv via `video_player_media_kit` (libmpv comes with the Flatpak; the dev
  container has its headers to build against). mimalloc from media_kit is off.
  Media is downloaded once into `<account>/media/` and played from there; one
  player at a time (`NowPlaying`). Rust can't decode video, so for sending the app
  probes size, length and a frame (Linux: mpv screenshot; Android:
  `video_thumbnail`) and Rust scales and attaches it. Received videos without a
  preview (some bridges send none) get one made locally (`LocalPreviews`: ≤ 20 MB
  right away, bigger once played; saved as `.tessera-preview.*` next to the cached
  file). `third_party/media_kit_video` is patched so Linux video renders on the GPU
  (Flutter's EGL context isn't current on the platform thread); see its "Tessera
  patch" comments, drop when upstream fixes it. **Don't add plugins that link
  FFmpeg directly**: the FFmpeg they'd build against isn't the one the app runs
  with.
- **Windows has no in-app player** (`PlayerPlatform.inApp`): media_kit's prebuilt
  Windows libmpv is from 2023 with no sources at hand; media opens in the system
  player until we build our own libmpv.
- Sticker/animation decoding (`FrameCache`): see `packs.md`.
