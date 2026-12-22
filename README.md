# Quick Drop

Send and receive files between your Mac and Android phones, using the phone's built-in Quick Share. Nothing to install on the phone.

Quick Drop is a native macOS app for Apple silicon Macs, with an AirDrop-style window and a menu bar item.

## Features

- **Receive:** Quick Drop shows up in Quick Share on nearby Android phones. A floating panel at the top right asks you to accept, even when the window is closed; accepted files go straight to Downloads (or a folder you choose in Settings).
- **Send:** drop files on a nearby phone, or choose Send Files and pick a phone. Phones that aren't listed can scan a QR code.
- **Menu bar:** Accept / Decline for waiting requests (the icon shows a red dot), a progress ring around the icon during transfers, discovery on/off, Send Files and recent transfers.

Your Mac and the phone must be on the same Wi-Fi network.

## Install

Download the latest `.dmg` from [Releases](https://github.com/iamusamaiqbal/quick-drop/releases), open it and drag Quick Drop to Applications. Builds are ad-hoc signed and not notarized: the first time, right-click Quick Drop and choose Open, or allow it in System Settings → Privacy & Security → Open Anyway.

Requires an Apple silicon Mac with macOS 14 or later.

## How it works

- `macos/Runner/QuickDropUI.swift`: the SwiftUI interface (main window, Send sheet, Settings).
- `macos/Runner/NativeServices.swift`: Bonjour, menu bar item, folder access.
- `lib/`: a headless Flutter/Dart engine implementing the Quick Share LAN protocol (UKEY2 handshake, encrypted frames, file payloads), built from Google's Apache-2.0 `nearby` and `ukey2` protocol definitions in `protos/`.

See `docs/design.md` for the design.

## Build

Requires Flutter and Xcode on an Apple silicon Mac.

```sh
flutter pub get
flutter test
flutter build macos --release
open "build/macos/Build/Products/Release/Quick Drop.app"
```

`tool/fake_phone.dart` acts like an Android phone sending files, for testing receiving without a phone.

## Notes

Quick Drop isn't affiliated with or endorsed by Google. Quick Share is a trademark of its owner.

Files in `protos/` are from Google's `nearby` and `ukey2` projects and remain under the Apache License 2.0 (`protos/LICENSE-Apache-2.0`). The rest of the code is under the MIT License (`LICENSE`).
