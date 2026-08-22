# Mac DLNA Server

A lightweight native macOS menu-bar app that acts as a UPnP/DLNA Digital Media Server (DMS). LG webOS TVs and other DLNA renderers on the local network can discover this Mac, browse a chosen folder, and stream `.mkv`, `.mp4`, and other common media with HTTP Range / seek support.

**Requirements:** macOS 13+, Apple Silicon (arm64) or Intel. Swift 5.9+.

## Download (testers)

Prebuilt app and zip live in [`release/`](release/) and on the [GitHub Releases](https://github.com/LimitlessRam/MacDLNAServer/releases) page.

- [Mac-DLNA-Server-1.0.0.zip](release/Mac-DLNA-Server-1.0.0.zip) — app + How to Test
- Unzip, then **right-click → Open** the first time (ad-hoc signed).
- There is no Dock icon; look for the TV icon in the menu bar.

## Features

- SSDP multicast discovery (`239.255.255.250:1900`) — `NOTIFY` alive/byebye and `M-SEARCH` unicast replies
- UPnP MediaServer:1 with ContentDirectory:1 and ConnectionManager:1
- DIDL-Lite browse of the selected folder (nested directories + media items)
- HTTP streaming with `206 Partial Content` via `FileHandle` chunked reads
- SwiftUI `MenuBarExtra` UI: status, folder picker, drag-and-drop, stream activity, start/stop, launch at login

## Build & run

### From Terminal (Command Line Tools)

```bash
cd MacDLNAServer
swift run DLNACoreSmoke    # range / DIDL / HTTP 206 checks
swift run                  # menu-bar app
```

`swift run` is fine for the DLNA core smoke tests. For the menu-bar app, prefer the Xcode project so SwiftUI `MenuBarExtra` links against the full SDK.

To wrap a double-clickable app bundle for testers (copies `.app` + `.zip` to `~/Downloads`):

```bash
./scripts/distribute.sh
```

### From Xcode

Open `MacDLNAServer.xcodeproj`, select the **MacDLNAServer** scheme, destination **My Mac**, then Run (⌘R). A TV icon appears in the menu bar.

Command line (uses Xcode, not Command Line Tools):

```bash
export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer   # or Xcode.app
xcodebuild -project MacDLNAServer.xcodeproj -scheme MacDLNAServer \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY="-" build
open build/DerivedData/Build/Products/Debug/MacDLNAServer.app
```

The app is a SwiftUI `MenuBarExtra` (window style). Entitlements are in `AppBundle/MacDLNAServer.entitlements`.

## Use with an LG webOS TV

1. Mac and TV on the same LAN (Wi-Fi or Ethernet). Disable VPN if discovery fails.
2. Start the server with a folder that contains `.mp4` / `.mkv` / audio / photos.
3. On the TV, open **Photo & Video** (or **Music**) → look under connected devices for **Mac DLNA Server**.
4. Browse and play. Seeking uses HTTP Range (`DLNA.ORG_OP=01`).

If the TV never sees the Mac:

- Allow incoming connections if macOS Firewall prompts.
- Confirm the menu bar shows **Active** and a LAN IPv4 (not `—`).
- Some guest / AP-isolation Wi-Fi networks block multicast; use the same subnet without client isolation.

## Architecture

| Module | Role |
| --- | --- |
| `SSDPEngine` | UDP multicast join, `NOTIFY`, `M-SEARCH` 200 OK |
| `HTTPServer` | `Network.framework` `NWListener` + Range streaming |
| `MediaLibrary` | Folder → UPnP object IDs, MIME types |
| `DLNAServer` | Device/SCPD XML, SOAP Browse, media routes |
| `AppState` + `MenuBarView` | Menu bar lifecycle |

HTTP endpoints:

- `GET /description.xml`
- `GET /ContentDirectory/scpd.xml`, `GET /ConnectionManager/scpd.xml`
- `POST /ContentDirectory/control` (`Browse`, `GetSystemUpdateID`, …)
- `POST /ConnectionManager/control` (`GetProtocolInfo`, …)
- `GET /media/<objectID>` with `Range: bytes=`

App Sandbox is **off** so SSDP multicast works without Apple’s separately provisioned multicast entitlement. `com.apple.security.network.server` / `.client` are still present in the entitlements file for a future sandboxed build.

## License

Private project — use as you wish on your own machines.
