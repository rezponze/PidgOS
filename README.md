# PidgOS

Native macOS (SwiftUI + AppKit) XMPP client in the spirit of Pidgin. It reads your existing Pidgin setup from `~/.purple`:
account, saved chats, smiley theme, sounds and logging settings.

## Build & run

    ./build-app.sh && open build/PidgOS.app

Requires macOS 14+ and Xcode / Swift 5.10+. It has no third-party dependencies.

## Features

**Chat**
- Buddy list with roster groups and presence, a status selector and status message, and authorization requests
- Tabbed conversation window for 1:1 chats and multi-user chat rooms (MUC), with an occupant list, topics and private messages
- Drag tabs to reorder them; the order is kept between launches
- Room List (⇧⌘L): finds the server's chat services, then lists, searches and joins their rooms
- Tab completes room members' names, most recent speaker first
- Nickname colors chosen per room so the people present are easy to tell apart, in light and dark mode
- Message carbons, chat states (typing), and room history on join
- Commands: `/me`, `/join`, `/part`, `/nick`, `/topic`, `/msg`, `/buzz`, `/clear`, `/help`

**Like Pidgin**
- Smiley themes from `~/.purple/smileys`: animated GIFs inline, a searchable picker and `:shortcut` completion (Tab or click)
- Sound alerts with Pidgin's events and options. Pidgin's own sounds are bundled at build time if Pidgin is installed with Homebrew
- Join/part hiding, following the rules of Pidgin's Join/Part Hiding plugin
- Logs in Pidgin's HTML format, written to `~/.purple/logs/jabber` alongside Pidgin's own

**Connection**
- XMPP over STARTTLS (TLS is required), DNS SRV lookup, SASL SCRAM-SHA-256/SHA-1/PLAIN, auto-reconnect
- The password is stored in the macOS Keychain
- Accepts a server certificate you already accepted in Pidgin

**Settings (⌘,)**
- General: light/dark override, logging, join/part messages
- Account: address, server and smiley theme
- Sounds: method, volume, and a sound per event

## Emote pack

`emotes/gsf-emote-pack.zip` is an optional smiley theme. See [emotes/README.md](emotes/README.md) for how to install it and its
separate terms.

## Diagnostics

    .build/release/PidgOS --probe example.com      # TLS + SASL mechanisms, no login
    .build/release/PidgOS --smileys 'hi :beer:'    # smiley rendering
    .build/release/PidgOS --sounds                 # sound settings read from Pidgin
    build/PidgOS.app/Contents/MacOS/PidgOS --rooms          # logs in and lists the server's rooms
    PIDGOS_DEBUG=1 build/PidgOS.app/Contents/MacOS/PidgOS   # XML stream log (auth payloads masked)

## App icon

`Resources/AppIcon.icns` is generated from a smiley image:

    swift scripts/make-icon.swift path/to/smiley.gif

## License

PidgOS is licensed under the [GNU General Public License v3.0](LICENSE).

**The emote pack and the app icon are not covered by this license.** `emotes/gsf-emote-pack.zip` contains third-party images that
belong to their respective owners, and the app icon is based on its `:smug:` smiley. See the [disclaimer](emotes/README.md).

PidgOS is an independent project, not affiliated with or endorsed by Pidgin.
