# PidgOS

Native macOS (SwiftUI + AppKit) XMPP client in the spirit of Pidgin. It uses the smiley themes in `~/.purple/smileys`.

## Build & run

    ./build-app.sh && open build/PidgOS.app

Requires macOS 14+ and Xcode / Swift 5.10+. It has no third-party dependencies.

## Features
- XMPP over STARTTLS (TLS is required), DNS SRV lookup, SASL SCRAM-SHA-256/SHA-1/PLAIN, auto-reconnect
- Buddy list with roster groups and presence, a status selector and status message, and authorization requests
- Tabbed conversation window for 1:1 chats and multi-user chat rooms (MUC), with an occupant list, topics and private messages
- Message carbons, chat states (typing), and room history on join
- **Pidgin smiley themes**: reads the `theme` file and renders animated GIFs inline. Includes a searchable picker and
  `:shortcut` autocompletion (Tab or click)
- Imports from `~/.purple`: the account (password goes to the macOS Keychain), saved chats with auto-join, the selected smiley theme,
  and the certificate you accepted in Pidgin
- Commands: `/me`, `/join`, `/part`, `/nick`, `/topic`, `/msg`, `/clear`, `/help`

## Diagnostics

    .build/release/PidgOS --probe example.com      # TLS + SASL mechanisms, no login
    .build/release/PidgOS --smileys 'hi :beer:'    # smiley rendering
    PIDGOS_DEBUG=1 build/PidgOS.app/Contents/MacOS/PidgOS   # XML stream log (auth payloads masked)
