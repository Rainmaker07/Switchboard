# Switchboard

One native iOS app for all your smart lights and devices. v0.1.0 shows and controls Philips Hue lights.

- SwiftUI, iOS 17+, liquid-glass look (materials, specular edges, tinted glass)
- Talks to the Hue Bridge directly over the local network (CLIP API v2), no cloud account
- The `-demo` launch argument (or "Try the demo" in the app) runs on sample data

## Build

`Switchboard.xcodeproj` is committed, so you can just open it. It is generated from `project.yml`; to regenerate after editing that file:

```bash
brew install xcodegen
xcodegen generate
open Switchboard.xcodeproj
```

## Run on your iPhone

1. Clone the repo and double-click `Switchboard.xcodeproj` (CI regenerates it from `project.yml` with XcodeGen on every green run).
2. Select the **Switchboard** target, **Signing & Capabilities**: tick *Automatically manage signing*, pick your Team (a free Apple ID works) and change the bundle identifier to something unique.
3. Plug in the iPhone, enable *Settings > Privacy & Security > Developer Mode*, choose the phone as the run destination and press Run.
4. First launch: *Settings > General > VPN & Device Management* > trust your developer certificate. Allow Local Network access when asked.

CI (`.github/workflows/ios.yml`) builds, runs unit and UI tests on a simulator, and uploads screenshots of every screen.
