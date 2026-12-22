<p align="center">
  <img src="flatpak/chat.tessera.tessera.svg" width="112" alt="Tessera icon">
</p>

<h1 align="center">Tessera</h1>

<p align="center">
  <b>A Matrix messenger that feels as easy as the one you already use,<br>
  with encrypted voice and video calls and custom emoji and sticker packs built in.</b>
</p>

<p align="center">
  <a href="https://github.com/9acker/tessera/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/9acker/tessera?label=download&color=2E7D6B"></a>
  <img alt="Linux, Android, Windows" src="https://img.shields.io/badge/Linux%20%C2%B7%20Android%20%C2%B7%20Windows-555">
  <a href="LICENSE"><img alt="License: GPL-3.0-or-later" src="https://img.shields.io/badge/license-GPL--3.0--or--later-555"></a>
</p>

<p align="center">
  <img src="docs/screenshots/desktop.png" alt="Tessera on the desktop: the chat list next to a group chat with a photo, custom emoji, reactions and a sticker">
</p>

Tessera is a chat app for [Matrix](https://matrix.org), the open, decentralised network
where no single company owns your conversations. Use any Matrix account, talk to
people on any server, and keep your messages end-to-end encrypted.

The goal: a Matrix app you can hand to friends and family. A tidy chat list, smooth
scrolling, and what people expect from a messenger today: calls that ring like a phone
call, and the fun parts too, from stickers to your community's own emoji.

## What you can do

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/screenshots/phone-chats.png" alt="The chat list on a phone"></td>
    <td align="center" width="25%"><img src="docs/screenshots/phone-call.png" alt="A video call with four people in a group"></td>
    <td align="center" width="25%"><img src="docs/screenshots/phone-stickers.png" alt="The sticker picker in dark mode"></td>
    <td align="center" width="25%"><img src="docs/screenshots/phone-verify.png" alt="Verifying someone by comparing emoji"></td>
  </tr>
  <tr>
    <td align="center" valign="top"><b>Your chats, tidy</b><br>Pin chats to the top, move noisy ones to “Low priority”, mark as read or unread.</td>
    <td align="center" valign="top"><b>Voice and video calls</b><br>One-to-one or in groups, end-to-end encrypted, with screen sharing. They ring even when the app is closed.</td>
    <td align="center" valign="top"><b>Stickers and custom emoji</b><br>The packs from your groups and spaces work in every chat, in reactions too.</td>
    <td align="center" valign="top"><b>Private by default</b><br>End-to-end encrypted. Checking who you talk to takes a glance at seven emoji.</td>
  </tr>
</table>

- **Chat the way you're used to**: replies, edits, reactions, read receipts, typing
  indicators, formatted messages, mentions (type `@` to pick someone) and spoilers;
  select any part of a message's text right in its bubble.
- **Search a chat**: find messages by their words, encrypted chats included. The
  search runs on your device (your server can't read encrypted messages), so it
  finds what your device has loaded.
- **Custom emoji and stickers**: Tessera understands Matrix image packs (the new
  standard and the older `im.ponies` format), so the packs your communities already
  use just work. Type `:` and a name to find one, or open the picker.
- **Photos, videos and files**: send them straight from the chat. Location and other
  hidden details are removed from photos before they leave your device. Videos and
  voice messages play right in the chat.
- **Calls**: voice and video, one-to-one and in groups, end-to-end encrypted, with
  screen sharing. They use Matrix's own calling standard (MatrixRTC), so they work
  with other Matrix apps. Calls ring even when the app is closed, on Android over
  the lock screen too. Your server needs a call service (a LiveKit server with
  its Matrix authorisation service).
- **Groups and direct chats**: start a chat with anyone, create groups, join by address
  or link, accept invitations, invite and remove people.
- **Spaces**: narrow the chat list to one of your spaces, from a sidebar on the
  desktop (hide it when you don't need it) or from the list's title.
- **Security without the jargon**: confirm a new login from your other device, get your
  message history back with a recovery key, and see a warning when someone's identity
  changes.
- **Notifications that respect you**: they follow your Matrix notification settings,
  per chat. On Android they arrive through [UnifiedPush](https://unifiedpush.org)
  with a distributor app of your choice: no Google services, and no message text
  on any push server.
- **Several accounts**: add as many as you like; all stay signed in and notify you,
  and the avatar in the corner switches between them.
- **Your colour**: pick any accent colour; light, dark or following your system.
- **Phone and desktop alike**: on a wide screen the chat list and the chat sit side by
  side.

## Get Tessera

Download the latest version from the
**[releases page](https://github.com/9acker/tessera/releases/latest)**:

| Platform | File | Install |
|---|---|---|
| Linux | `tessera-…-x86_64.flatpak` | `flatpak install --user tessera-…-x86_64.flatpak` (uses the GNOME runtime from [Flathub](https://flathub.org/setup)) |
| Android | `tessera-…-android-arm64.apk` | open it on your phone and allow the install |
| Windows | `tessera-…-windows-x64.zip` | unzip and run `tessera.exe` (videos open in your usual player for now) |

macOS and iOS will follow; the app already runs there, there are just no builds yet.

**Your server** needs *sliding sync*: matrix.org has it, as do Synapse 1.114 or newer,
Conduit/continuwuity and Zendrite. Log in with your Matrix ID (like `@you:matrix.org`)
and password.

> Tessera is young. Expect rough edges, and please
> [open an issue](https://github.com/9acker/tessera/issues) when you hit one.

## Coming next

- Making and editing your own emoji and sticker packs.
- Logging in through your server's web page (OIDC).
- Dropping or pasting files into a chat.
- Builds for macOS and iOS.

## For developers

Tessera is written in Rust and Flutter: all Matrix logic lives in a plain Rust crate on
top of [matrix-rust-sdk](https://github.com/matrix-org/matrix-rust-sdk), and Flutter
draws the interface on every platform. How the code is organised and how to build it:
**[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)**. How releases are made:
[RELEASING.md](RELEASING.md).

## License

Copyright © 2026 The Tessera contributors

Tessera is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License as published by the Free Software Foundation,
either version 3 of the License, or (at your option) any later version. It is
distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without
even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
See [LICENSE](LICENSE) for the full text.

**Additional permission under GNU GPL version 3 section 7:** If you modify this
Program, or any covered work, by linking or combining it with OpenSSL or BoringSSL
(or a modified version of those libraries), containing parts covered by the terms
of the OpenSSL License or the SSLeay License, the licensors of this Program grant
you additional permission to convey the resulting work. Corresponding Source for a
non-source form of such a combination shall include the source code for the parts
of OpenSSL or BoringSSL used as well as that of the covered work.

(Why: UnifiedPush pulls in `webcrypto`, which builds an older BoringSSL under the
OpenSSL/SSLeay licenses; those are not GPL-compatible on their own.)

Contributions are accepted under the same terms, including the additional
permission above.

Third-party licenses: the app's *Settings → About Tessera → View licenses* lists
every Dart package and Rust crate built in. Releases also carry the sources of
libmpv, libplacebo and libass that the Flatpak ships.
