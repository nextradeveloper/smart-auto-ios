# Smart Auto for iPhone

แอป iPhone สำหรับรถ ZONTES: ควบคุมรถผ่านบลูทูธ บันทึกทริป ดูแลรถ และ CarPlay บนจอรถโดยตรง

An iPhone app for ZONTES motorcycles: controls the bike over Bluetooth, records trips, keeps the
service book, and puts CarPlay on the bike's own dash.

## CarPlay on the dash

The app installs a program on the dash once ([carplay368/](carplay368/README.md), AGPL-3.0, a port of
[evoking6/zontes-carplay](https://github.com/evoking6/zontes-carplay)). From then on the iPhone
connects to the dash by itself when the key is on, wirelessly and without this app, and the
handlebar buttons control it.

- Runs on the 368G; other models with the same dash platform are being checked. Dashes that let
  nothing in (150X, 350E, 368E ETC) are not supported yet, and the app says so.
- Until 2026-12-24 the app itself received CarPlay and sent it to the dash, the way
  [CarWithin](https://github.com/xmz28/CarWithin) does. iOS 27.4 closed the private interface that
  needs, so it was taken out.

## Parts

- `SmartAuto/` — the app. `DashKeys/` is everything that talks to the dash's own programs.
- `carplay368/` — CarPlay on the dash; `ztkeyd/` — the button reader and the rear camera box.
- `SmartAutoBroadcast/` — the broadcast extension. iOS keeps it running whichever app is in
  front, so the dash link lives here. Memory limit is about 50 MB.
- `Shared/` — settings/status/log through the app group, dash identity profiles, dash locator.
- `hudlib/` — snapshot of the ridedaemon-lib fork (GPLv3) used by the Android app; see
  `hudlib/SOURCE.txt`. CI turns it into `Frameworks/Api.xcframework` with gomobile.
- `docs/easyconn-port-spec.md` — what the Android app does around the Go library, which this
  port reproduces.

The dash identity defaults to profile **G** (the official ZONTES companion, version 1.12 (3034),
echoing the dash's supportFunction); E and F can be picked in Settings.

## Building

There is no Mac in the loop: `.github/workflows/ios.yml` builds on a GitHub macOS runner.

1. `gomobile bind -target=ios` builds `Api.xcframework` from `hudlib/`.
2. `xcodegen generate` creates `SmartAuto.xcodeproj` from `project.yml`.
3. `xcodebuild` builds the app (unsigned for now; TestFlight signing comes once the Apple
   Developer account and an App Store Connect API key are in the repository secrets).

## Using it

1. Turn the key on. Smart Auto › จอรถ joins the bike's Wi-Fi (any `ZT_…` network, with the dash's
   factory password `12345678`), and iOS keeps it. A changed password goes under "ตั้งค่า Wi-Fi รถ"
   (typed or from the QR code on the dash).
2. จอรถ › CarPlay บนจอรถ › **ติดตั้ง**, and pair the iPhone once when it asks.
3. After that, turn the key on and open the dash's Connection page.
