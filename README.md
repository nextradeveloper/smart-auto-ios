# Smart Auto for iPhone

แสดง CarPlay จริงของ iPhone ขึ้นจอ Zontes 368G ผ่านโปรโตคอล EasyConn โดยใช้ iPhone เครื่องเดียว
ด้วยวิธีของ [CarWithin](https://github.com/xmz28/CarWithin)

Shows this iPhone's own CarPlay on a Zontes 368G motorcycle dash over EasyConn, the way
CarWithin does it.

## How it works

```
SameDeviceProbe ── private CoreAccessories transport: a virtual CarPlay accessory (iAP2, MFi auth)
        │ the iPhone's CarPlay connects back over the dash's Wi-Fi
        ▼
NativeReceiver ── RTSP, pairing, MFiSAP, screen stream: CarPlay's H.264 at 1280x528
        │                                   └─► phone view (H264Surface) for touch
        ▼
CarPlayTranscoder (Baseline 20 fps, default) or passthrough
        ▼
DashSession ── wake probe :10930 → EC init → Go hudlib (dash connects back on 10920-10922)
        ▼
Zontes 368G dash
```

- Needs an MFi accessory identity (`certificate.p7b`, `leaf.cer`, `private.x963`), imported in
  the app; none is in this repository, and without one CarPlay does not start.
- Uses private iOS interfaces: sideload only (CI uploads `SmartAuto-unsigned-ipa`), not App Store.
- `SmartAuto/CarPlay/` — ported from CarWithin commit b01f34f (AGPL-3.0-only, with GPL-3.0-or-later
  parts from PlayPort/DiPlay/xcertplay, BigInt MIT); see `SmartAuto/CarPlay/Licenses/`.

- `SmartAuto/` — the app: start button (system broadcast picker), dash test, settings, log.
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

1. Smart Auto › จอรถ: tap **เริ่ม CarPlay**. The app joins the bike's Wi-Fi (any `ZT_…`
   network, with the dash's factory password `12345678`) and iOS keeps it, so later rides start
   by themselves. A changed dash password goes under "ตั้งค่า Wi-Fi เอง" (typed or from a QR code).
2. CarPlay opens full screen on the phone and appears on the dash.
3. If the dash stays black with "ส่งภาพ CarPlay ตรง" on, turn it off (re-encoded is the default).
