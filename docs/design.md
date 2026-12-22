# Quick Drop — design

## Intent
A free, public macOS app (Apple Silicon first) that lets anyone exchange files with
Android phones using the phone's built-in Quick Share. Nothing is installed on the phone.
Google ships no Mac client; existing options are partial or un-notarized.

## Goals
- Receive: the Mac appears in Android's Quick Share sheet; user sees sender, file list,
  and a 4-digit PIN, and accepts or declines. Files land in Downloads (or a chosen folder).
- Send: drop files on the window / Dock icon, or choose them; pick a nearby phone, or show a
  QR code the phone scans with its camera, then the transfer runs with progress.
- Follow Apple's Human Interface Guidelines: native menu bar, menu bar extra, sheets,
  a floating request panel, light/dark mode, keyboard shortcuts.

## Non-goals (v1)
- Bluetooth, Wi-Fi Direct, or internet relay mediums (LAN only).
- "Contacts" visibility (needs Google account certificates).
- Finder Share extension (later; Dock-icon drop and Open With cover it for now).

## Anti-goals
- Auto-accepting incoming files. Every incoming transfer is user-approved.
- Writing outside the destination folder (file names are sanitized).
- Using Google's "Quick Share" name as the product name.

## Constraints found
- macOS apps cannot set BLE service data, so the Mac cannot send the BLE "wake" that makes
  phones advertise. Sending therefore uses: (a) phones already advertising (Receive screen
  open), and (b) a QR code (Google's own supported trigger) which makes the phone advertise
  with a token Quick Drop recognises, then Quick Drop connects automatically.
- Both devices must be on the same network.

## Approaches considered
1. **Protocol in Dart + small Swift layer (chosen).** One main codebase, testable end to end
   (Quick Drop's sender talks to Quick Drop's receiver in tests), clean licensing.
2. Wrap NearDrop's Swift code. Faster start, but partial and two languages; its author asks
   that it not be used with AI tooling, so we do not use its code.
3. Wrap rquickshare (Rust). More complete but GPL, and adds a Rust toolchain.

## Architecture
- `lib/src/protocol/` — pure Dart: framing, UKEY2 (P-256, SHA-512 commitment), SecureMessage
  (AES-256-CBC + HMAC-SHA256 via CommonCrypto over FFI), endpoint info, QR keys, inbound
  (server) and outbound (client) sessions.
- `lib/src/services/` — app state: TCP server, advertising, discovery, transfer list, settings.
- `macos/Runner/QuickDropUI.swift` — native SwiftUI interface (AirDrop-style window, Send sheet, Settings); the Dart engine runs headless and talks to it over a method channel.
- `macos/Runner/NativeServices.swift` — Bonjour publish/browse/resolve (NetService),
  menu bar extra (SF Symbol), floating request panel with Accept/Decline, folder bookmarks,
  launch at login (SMAppService), Finder reveal, Dock/Open With file intake.
- Sources: Google `nearby` (Apache-2.0) proto files and reference C++, Google `ukey2` spec.

## Distribution
Developer ID signed + notarized DMG. App Sandbox on (network client/server, user-selected
files, Downloads), so a Mac App Store build stays possible.
