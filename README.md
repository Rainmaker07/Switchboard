# Switchboard

One native iOS app for all your smart lights and devices: **Philips Hue** lights, **Smart Life** (Tuya) lights, plugs, fans and air conditioners, and **SwitchBot** thermometers, lights, plugs, curtains, locks and more.

Current version: **0.9.0 (build 19)**. The version is bumped on every update (see the changelog below) and shown in the app under Settings.

## Features

- **Home**: a summary line, running timers, favorites, your own scenes, and every room and Hue zone as a glass row with an on/off switch and a brightness slider. A room that is on takes the color of its light.
- **Rooms of every brand**: open a room and tap **+** to put Smart Life and SwitchBot lights, air conditioners, fans, thermometers and other devices in it. Make your own rooms with Home > "..." > New room. Lights in a Hue room stay arranged by the Hue app.
- **Long-press menu** on rooms, lights, devices and scenes: favorites, off timer, quick colors, scenes, move to a room, rename, delete.
- **Your own scenes** remember how lights and air conditioners of any brand are set right now. Hue scenes show which one is active.
- **Timers**: "Turn off in..." 15 minutes to 8 hours. See [Timers](#timers) for what runs without the phone.
- **Light**: color wheel, white color temperature (in the range the lamp really has), brightness and the colors you used last.
- **Widgets, Control Center, Siri and Shortcuts**: see [below](#widgets-control-center-siri).
- **Smooth sliders**: swiping up or down over a slider scrolls the page. Brightness, color and temperature change on screen while you drag, and are sent when you lift your finger. A room slider dims the lights that are on together and keeps their differences (or turns the whole room on if it was off).
- **Offline lights** are marked and disabled.
- **Hue Bridge pairing**: find the bridge, press its link button, tap Pair. Talks to the bridge directly over your local network (Hue CLIP API v2), no cloud account.
- **Smart Life lights and plugs**: on/off, brightness, color and color temperature. Each socket of a power strip and each button of a wall switch is its own entry. Switching a room or "all lights" leaves plugs alone.
- **Fans** (Smart Life): on/off, speed and direction, separate from the lamp of a ceiling fan.
- **Home network control**: Smart Life devices are read and controlled directly over your Wi-Fi when possible, so changes are instant and don't use the Tuya cloud quota. The cloud is only a fallback.
- **Air conditioners** (Tuya): the Devices tab shows each AC with on/off, target temperature, current temperature, mode (cool, heat, dry, fan, auto) and fan speed. The options come from the device itself.
- **Demo mode**: "Try the demo" in the app (or the `-demo` launch argument) runs on sample data without a bridge.
- **SwitchBot thermometers**: live readings and their age, charts, alerts, Bluetooth history download and CSV import (see below).
- **Other SwitchBot devices**: bulbs, light strips, plugs, Bot, Curtain, Blind Tilt, Roller Shade, Lock, fans, humidifiers, air purifiers, vacuums, garage door, motion / contact / water sensors, and on/off for infrared remotes. Unlocking and the garage door ask first.
- **Five app icons** (Dial, Tiles, Faders, Hub, Gauge), switchable in Settings.
- **Liquid Glass**: Apple's own on iOS 26 and later, a frosted look-alike on iOS 17 and 18. Text follows the iOS text size setting, and controls answer with light haptic taps.

### Screenshots

Taken by CI on every green run and kept on the [`screenshots`](https://github.com/Rainmaker07/Switchboard/tree/screenshots) branch.

| Home | Room | Light | Settings |
| --- | --- | --- | --- |
| ![Home](https://github.com/Rainmaker07/Switchboard/blob/screenshots/01-home.png?raw=true) | ![Room](https://github.com/Rainmaker07/Switchboard/blob/screenshots/03-room.png?raw=true) | ![Light](https://github.com/Rainmaker07/Switchboard/blob/screenshots/04-light.png?raw=true) | ![Settings](https://github.com/Rainmaker07/Switchboard/blob/screenshots/06-settings.png?raw=true) |

| Devices | Thermometer |
| --- | --- |
| ![Devices](https://github.com/Rainmaker07/Switchboard/blob/screenshots/05-devices.png?raw=true) | ![Thermometer](https://github.com/Rainmaker07/Switchboard/blob/screenshots/05b-thermometer.png?raw=true) |

| Widgets | Setup |
| --- | --- |
| ![Widget](https://github.com/Rainmaker07/Switchboard/blob/screenshots/21-widget-medium.png?raw=true) | ![Setup](https://github.com/Rainmaker07/Switchboard/blob/screenshots/08-setup.png?raw=true) |

## Widgets, Control Center, Siri

- **Home Screen**: *Controls* (small, medium, large) switches your favorites, or the rooms and devices you pick; *Thermometer* shows a SwitchBot thermometer.
- **Lock Screen**: *One Device* and *Thermometer*.
- **Control Center** (iOS 18 and later): *Light or Device*, *Scene* and *All Lights*. They also work on the Lock Screen's corners and the Action button.
- **Siri and Shortcuts**: turn on / off, all lights off, run scene, brightness, air conditioner temperature, read thermometer, turn off later. For example: "Turn off all lights in Switchboard".

Widgets refresh about every 30 minutes (iOS decides exactly when), after each tap, and whenever you leave the app. They read the app's saved connections from a keychain group both share (`app.switchboards.shared`).

## Timers

| What | Who counts down |
| --- | --- |
| Hue lights and rooms | the Hue Bridge |
| Smart Life lights and plugs with a countdown, air conditioners with an hour timer | the device |
| everything else | the phone: it is switched off if the app is open; otherwise you get a reminder with a "Switch off now" button |

iOS doesn't let apps run in the background at an exact time, so the last group can't be fully automatic.

## Connecting Smart Life (Tuya cloud)

The Tuya Cloud is used to sign in and to fetch each device's local key (free for personal use, but with a monthly API-call quota):

1. Sign in at [iot.tuya.com](https://iot.tuya.com) with a developer account and create a **Cloud project** in the data center your Smart Life / Tuya Smart account uses (subscribe it to the *Smart Home* APIs).
2. In the project, open *Devices > Link App Account* and scan the QR code with the Smart Life / Tuya Smart app, so your lights show up in the project.
3. Copy the project's **Access ID** and **Access Secret** (Overview tab) and the linked account's **UID** (Devices > Link App Account).
4. In Switchboard: Settings > **Connect Smart Life**, pick the same data center and paste the three values. The secret is stored in the iOS Keychain.

### Home network control and the cloud quota

Once connected, Switchboard talks to your Smart Life lights and AC **directly over your Wi-Fi** (Tuya's local protocol, versions 3.3 and 3.4). That is faster and uses no cloud calls, so the quota does not matter for everyday use. The cloud is only asked:

- when you open the app and when you pull down to refresh (about one call, plus a one-time lookup of each device's data point numbers, which is cached),
- every 10 minutes for devices that cannot be reached locally,
- as a fallback when a local command fails.

Local control needs the local-network permission (iOS asks the first time) and your phone on the same Wi-Fi as the devices. The app finds devices by trying their port on your Wi-Fi subnet and keeps each device's key in the iOS Keychain, so local control keeps working if the Tuya cloud is unavailable. Settings > Smart Life shows how many devices are controlled locally. Devices that use protocol 3.5 (some newer ones) are not supported locally yet and keep using the cloud.

**Error 28841107 ("data center is suspended")** comes from Tuya. On iot.tuya.com open your project, tap *Edit*, remove all data centers and save, then add yours back and save. Also check that the IoT Core trial has not expired.

## SwitchBot thermometers

1. In the SwitchBot app: Profile > Preferences > About, tap *App Version* 10 times, open *Developer Options*, and copy the Token and Secret Key.
2. In Switchboard: Settings > Connect SwitchBot. Everything the account has appears on the Devices tab; lights and plugs also appear under Rooms.

- **Current values** (temperature, humidity, CO2, light level, battery, firmware) come from SwitchBot's cloud, so they need a SwitchBot Hub with Cloud Services on. Dew point, absolute humidity and VPD are calculated.
- **History**: open a thermometer and tap *Download from thermometer* while standing near it. This reads what the thermometer has stored, over Bluetooth; later downloads fetch only what is new. You can also *Import CSV* exported from the SwitchBot app. The app keeps history on your phone and adds current values while it is open.
- **Alerts**: open a thermometer and set limits for temperature and humidity. A limit warns once, and again only after things were back to normal. While the app is closed iOS decides when it may check, so a warning can come late or, if you rarely open the app, not at all.
- SwitchBot does not document the Bluetooth history format. It is based on community work ([UzukiLab/SwitchBot.Meter.Web](https://github.com/UzukiLab/SwitchBot.Meter.Web), [python-host issue 41](https://github.com/OpenWonderLabs/python-host/issues/41), [co2-switch-bot-ble-ctrl](https://github.com/calvincramer/co2-switch-bot-ble-ctrl)) and has not been tried on real hardware. Hubs (Hub 2/3) have no downloadable history.

## TestFlight

You need a paid [Apple Developer Program](https://developer.apple.com/programs/) membership.

1. [Register the App ID](https://developer.apple.com/account/resources/identifiers/list): Identifiers > + > App IDs > App, explicit bundle ID `app.switchboards.Switchboard`.
2. In [App Store Connect](https://appstoreconnect.apple.com) > Apps > + > New App: iOS, that bundle ID, any SKU, and a name nobody else uses (this can differ from "Switchboard", the name under the icon on your phone).
3. App Store Connect > Users and Access > Integrations > App Store Connect API: create a **Team key** with the **Admin** role and download the `.p8` file (only possible once).
4. In GitHub: repository Settings > Secrets and variables > Actions > New repository secret, four times:

| Secret | Value |
| --- | --- |
| `APPLE_TEAM_ID` | 10-character Team ID, under Membership details on developer.apple.com |
| `APPSTORE_KEY_ID` | Key ID shown next to the API key |
| `APPSTORE_ISSUER_ID` | Issuer ID shown above the keys list |
| `APPSTORE_PRIVATE_KEY` | The whole contents of the `.p8` file, including the BEGIN and END lines |

5. Actions tab > **Upload to TestFlight** > Run workflow.
   The first upload with widgets registers a second App ID, `app.switchboards.Switchboard.Widgets`, by itself. The workflow signs the app and the widgets for their shared keychain group and checks that it is still there before uploading.
6. After Apple finishes processing, open the app's TestFlight tab, add yourself to an internal testing group, and install with the TestFlight app.

## Run it on your iPhone

`Switchboard.xcodeproj` is committed, so you can open it directly.

1. Clone the repo and double-click `Switchboard.xcodeproj`.
2. Select the **Switchboard** target, then **Signing & Capabilities**. Tick *Automatically manage signing* and pick your Team (a free Apple ID works). Do the same for the **SwitchboardWidgets** target. The bundle identifier is `app.switchboards.Switchboard`; change it if you need your own.
3. Plug in the iPhone, turn on *Settings > Privacy & Security > Developer Mode*, choose the phone as the run destination and press Run.
4. First launch: *Settings > General > VPN & Device Management* > trust your developer certificate. Allow Local Network access when asked.

With a free Apple ID the app expires after 7 days and is re-installed from Xcode.

## Project layout

```
project.yml                 XcodeGen spec (source of truth for the Xcode project)
Switchboard.xcodeproj       generated by CI from project.yml and committed
Switchboard/                app sources
  Model/                    Room, Light, Fan, HomeLayout (own rooms, scenes, favorites), LightChange, ColorMath, DemoData
  Hue/                      HueClient (CLIP v2 over HTTPS), Keychain (shared with the widgets)
  Tuya/                     Smart Life: cloud client, home network protocol, device mapping and commands
  SwitchBot/                cloud client, devices, Bluetooth history, CSV import, alerts
  Store/                    HomeStore and its parts (+Hue, +Tuya, +Lights, +Devices, +Layout, +Timers), SensorStore, Outbox
  Intents/                  actions for widgets, Control Center, Siri and Shortcuts
  Views/                    Home, Room, Light, Devices, Thermometer, Setup, Settings, shared components
  Assets.xcassets/          app icons and in-app icon previews
SwitchboardWidgets/         widgets and Control Center buttons
SwitchboardTests/           unit tests (color math, Hue JSON decoding, store, icons)
SwitchboardUITests/         UI walkthrough that takes the screenshots
tools/generate_icons.py     draws the five app icons (numpy + Pillow)
.github/workflows/ios.yml   CI
```

Edit `project.yml`, not the `.xcodeproj`; CI regenerates the project and commits it. To regenerate locally: `brew install xcodegen && xcodegen generate`.

## CI

On every push (`.github/workflows/ios.yml`, macOS runner):

1. Generates the Xcode project, builds the app and runs the unit and UI tests on an iPhone simulator.
2. Checks that all five icon sets were compiled into the app.
3. Commits the regenerated Xcode project.
4. Publishes the screenshots to the `screenshots` branch.
5. When everything is green, copies the commit to `main`.

## Known limitations

- Not yet tested by CI against real devices: Hue, Smart Life and SwitchBot are only tested with sample data, their documentation and a simulated Smart Life device. Widgets, Control Center, Siri, notifications and haptics can only be tried on an iPhone.
- Sending values to the bridge continuously while dragging (tried in 0.1.1) made control laggy, probably because it floods the bridge with HTTPS requests (up to ~10 a second per light). A future attempt should keep only one request in flight per light and send just the newest value when it finishes, and needs testing against a real bridge.
- Switching the app icon cannot be tested in the CI simulator (iOS can't show its "icon changed" alert there), so the picker shows a note instead. It needs a check on a device.
- Hue's bridge certificate is accepted for the paired bridge's address only (it uses Signify's private CA); certificate pinning is a possible improvement.
- Smart Life home network control follows the community-documented protocol; protocol 3.5 devices use the cloud. Scenes made in the Smart Life app are not shown.
- SwitchBot devices other than thermometers are controlled through the cloud only, and need a hub. Their state is read every 5 minutes, and shortly after you change something.
- Air conditioners assume Celsius and the standard Tuya `kt` data points (`switch`, `mode`, `temp_set`, `temp_current`, `fan_speed_enum` / `windspeed`); odd devices may need adjustments. Tuya's cloud can take a few seconds to report a change.
- Not included: schedules, editing Hue scenes, iPad and Apple Watch, Fahrenheit.

## Changelog

- **0.3.0 (8)**: Tuya air conditioners: the Devices tab controls power, target temperature, mode and fan speed of a Tuya / Smart Life AC (new `TuyaClimate`, `DevicesView`). Mode and fan options are read from the device's specification.
- **0.3.1 (9)**: Renamed everything the app shows from "Tuya" to "Smart Life" (settings, tags, room name, setup text). Smart Life is the Tuya cloud's own consumer app, so the same connection controls Smart Life lights and ACs.
- **0.4.0 (10)**: Smart Life home network control (Tuya local protocol 3.3 / 3.4: UDP discovery, a short conversation per command, cloud fallback) and far fewer cloud calls: the cloud is only asked when the app opens, on pull-to-refresh, and every 10 minutes for devices that can't be reached locally (was every minute). Pull to refresh on Home and Devices; Settings shows how many devices are local.
- **0.5.0 (11)**: Fixes: Smart Life lights and ACs no longer jump back after a change; home network control now finds devices on a real iPhone (subnet search, since iOS blocks the broadcasts); colors over Wi-Fi use the right format; sliders aren't moved by refreshes; a Hue Bridge can be added from Settings; commands arrive in order; AC display lights aren't listed as lamps; AC temperatures can't be off by ten; offline lights are marked; a mistyped bridge address no longer crashes; a bridge with a new address is found again; the version shown in the app is now correct. Smoother: screens only redraw on changes, Hue changes arrive by event stream, one connection per Smart Life device, nothing runs in the background. Device keys are saved in the Keychain, error 28841107 shows how to fix it, and there is a TestFlight upload workflow.
- **0.9.0 (19)**: Fixes: Hue smart plugs are no longer switched as lamps; the brand tag fits on light and plug cards; Siri and Shortcuts say when something is offline; switching something off by hand cancels its timer; a timer says when no reminder can be set; one refused command no longer drops the others; a SwitchBot light needs several missed readings to show as offline; SwitchBot lights and locks are read again when the app is opened or refreshed; thermometer times read "checked", since that is when the reading was asked for; alerts survive reconnecting SwitchBot; scrolled content no longer runs under the clock; the color wheel lets the page scroll. New: edit your own scenes, reorder favorites, scenes, rooms and zones, Fahrenheit. A slow service no longer delays the others, and state is saved off the main thread. Scenes in a Hue room are headed "Hue scenes".
- **0.8.1 (18)**: Tapping a Hue scene moves the brightness bars and colors in the app at once, instead of after the lights have been read back; reloading rooms and scenes no longer holds up that reading. The "Smart Life" tag on a device card is no longer cut off next to a longer name. The "New scene" and "Add devices" lists only build the rows on screen.
- **0.8.0 (17)**:
  - New: Home and Lock Screen widgets, Control Center buttons, Siri and Shortcuts, favorites, own scenes across brands, off timers, Hue zones, thermometer alerts, smart plugs, ceiling fan speed and direction, other SwitchBot devices, rooms that mix brands, renaming, long-press menus, a Home summary, step-by-step setup with links.
  - Better: Apple's Liquid Glass on iOS 26, text follows the iOS text size, haptic feedback, the percentage shows while you drag, active scenes are marked, room dimming keeps the differences between lights, thermometers show how old a reading is, disconnecting asks first. The empty Automations tab is gone.
  - Faster: only the newest change per device is sent, so nothing piles up when a device doesn't answer; the last known state shows right away at launch; thermometer history is loaded only when you open it, and new readings are added to the file instead of rewriting it.
  - Fixed: the page could not be scrolled from a brightness bar; CSV files with US dates or AM/PM; offline lights could be changed on their own page; cool white lights had a yellowish card; "Recent colors" was a fixed list; the White/Color switch didn't follow scenes; the color temperature slider offered values a lamp doesn't have; the first Bluetooth download failed while iOS asked for permission; download messages could show under another thermometer.
  - Inside: `HomeStore` is split by service, shared buttons, fields and text styles, tests for all of the above.
- **0.7.1 (16)**: New slider look: a slimmer bar, a smaller knob and a fill that brightens towards it; lights that are off show only a faint bar.
- **0.7.0 (15)**: Full code review.
  - Smoother: thermometer charts are worked out in the background; dragging the color wheel redraws only the wheel; thermometer history is read and saved off the main thread and new readings no longer re-sort all of it; long lists build only what is visible.
  - Less waiting: Hue and Smart Life refresh side by side, thermometers are asked all at once, motion sensors and scenes no longer trigger extra Hue reloads, and missing Smart Life devices are searched for less and less often.
  - Fixed: an interrupted thermometer download keeps everything that arrived, falls back to searching if the saved thermometer doesn't answer, and the phone stays awake during it; an AC temperature set just before leaving the app could get lost; Smart Life devices stayed marked as missing after one failure; an expired Smart Life token made one command fail; a Smart Life cloud problem was shown as an error although every device answered at home; blank screens after disconnecting; scrolling over a slider changed the brightness; the color temperature gradient was covered; odd numbers in a CSV file could crash the import.
  - New: Hue lights without a room appear under "Other lights"; on/off plugs have no brightness slider.
- **0.6.2 (14)**: The app declares that it only uses the encryption built into iOS, so TestFlight uploads no longer ask about it.
- **0.6.1 (13)**: The name is Switchboard again, because "Control Center" was too long for the home screen.
- **0.6.0 (12)**: Renamed to Control Center, five new icons (Dial is the default), and SwitchBot thermometers with current values, charts, Bluetooth history download and CSV import.
- **0.2.1 (7)**: Tuya ceiling fan lights (category `fsd`) are recognised: their light switch is `light` instead of `switch_led`, they use 10-1000 brightness and 0-1000 temperature scales, and they have no `work_mode`. Fan speed is not controlled yet.
- **0.2.0 (6)**: Tuya lights: connect a Tuya / Smart Life account in Settings and control its lights next to Hue (on/off, brightness, color, temperature). The store was renamed `HomeStore` and now routes commands per service. Settings shows both services and lets you disconnect each.
- **0.1.4 (5)**: live sending while dragging removed again (it made control laggy); brightness, color and temperature are sent when you lift your finger, as in 0.1.0.
- **0.1.3 (4)**: README rewritten and now updated with every change.
- **0.1.2 (3)**: clearer message when the simulator can't switch icons; CI verifies the icons are compiled.
- **0.1.1 (2)**: five new glass-style icons (Prism, Lumen, Switch, Orbit, Haven); bundle identifier changed to `app.switchboards.Switchboard`; sliders and the color wheel update the lights live while dragging; version shown in Settings.
- **0.1.0 (1)**: first version: Home, Room and Light screens, Hue pairing, demo mode, liquid-glass UI, tests and CI.
