# Switchboard

One native iOS app for all your smart lights and devices. v0.1.0 shows and controls Philips Hue lights.

- SwiftUI, iOS 17+, liquid-glass look (materials, specular edges, tinted glass)
- Talks to the Hue Bridge directly over the local network (CLIP API v2), no cloud account
- The `-demo` launch argument (or "Try the demo" in the app) runs on sample data

## Build

The Xcode project is generated from `project.yml`:

```bash
brew install xcodegen
xcodegen generate
open Switchboard.xcodeproj
```

CI (`.github/workflows/ios.yml`) builds, runs unit and UI tests on a simulator, and uploads screenshots of every screen.
