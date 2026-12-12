# ZONTES Smart integration notes

Research date: 2026-11-07. Sources used were the user's `Zontes Smart 1.12` XAPK,
the live web assets referenced by that app, the user's iOS network captures, and the
provided iOS stackshot. No account credentials or live vehicle commands were used while
researching or testing.

## Confirmed account/data flow

The 1.12 app embeds the web app rooted at:

`https://m.zontes.com/BoxApp/ABROAD/`

Login is a form POST to `ashx/UserCenter/UserInfo.ashx` with:

- `method=login`
- `logintype=SPLogin`
- `name=<account email>`
- `pwd=<lowercase MD5 of the password>`
- `language=en`

Successful responses include `accessToken`, `tokenTime`, `UserCode`, `SignCode`,
`MyMotorCode`, `mcuid`, `imsi`, and ownership state. Smart Auto does not retain the
plain-text password. The returned session is stored in the iOS Keychain.

The home snapshot is a form POST to `ashx/Index/Index.ashx` with `method=getIndex`,
`ACCESSTOKEN`, and `language`. Its response includes `myCarData`, `CarLocation`, online
state, and `imgPath`. Vehicle artwork is constructed from `imgPath`,
`/GX/Box/MotorPic/`, and the vehicle's `IndexImg` (falling back to `NameImg`). The official
Android client also stores and displays `IndexImg`; `NameImg` can be a model wordmark rather
than vehicle artwork.

Observed telemetry fields include fuel percentage, estimated range, lock state, battery
voltage, tire pressures, maintenance distance, satellite count, and update time.

## Confirmed control transport

Remote controls do not use the home REST endpoint. The official app opens a TCP connection
to the vendor command service on port 4510, sends a user/device handshake, then a vehicle
command. Each lock, unlock, or find command contains the authenticated user code, bound PKE
code, and a time-based proof derived from the bound MCU identifier. The implementation in
`VehicleCommandClient.swift` mirrors the 1.12 client format, requires an explicit UI
confirmation, and waits for the matching `*AO` acknowledgement (`1` lock, `2` unlock,
`3` find) before reporting success.

The acknowledgement proves that the vendor command service accepted the command; the app then
refreshes the home snapshot because this still does not prove the physical action completed.

## Bluetooth controls

The official client uses Nordic UART service `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` for
lock (1), unlock (2), fuel lid (5) and seat (6): `*BT,{PKE},10,008#` asks for a 4-byte
challenge, then `*BT,{PKE},10,001,{action},{signature}#` (1.12 `vf9.a`). The AES key is
`AES-ECB("TAYOBTa1YCWc2gTS", MCUID)` with the challenge XORed into bytes 12–15 and the
vehicle's **Bluetooth password** (6 digits read as 3 hex bytes) XORed into bytes 0–2.

The owner reports that the ZONTES vehicles use the Bluetooth password `000000`, so Smart Auto
signs with it and does not ask for one. (The 1.12 bind screen can set another password with
`…,10,001,11,{signature},{new password}#`; a vehicle with a different one answers
`*AT,{PKE},10,001,{action},0#`.)

The vehicle also reports state without an action: every challenge reply carries the battery
voltage in tenths of a volt (`*AT,{PKE},10,008,{challenge},126…#` is 12.6 V), and the reply to
the prime frame `*BT,{PKE},10,001,7#` carries the lock state (`…,7,1#` locked, `…,7,2#`
unlocked). Smart Auto primes on connect, asks for one challenge 1.2 s later to read the
battery, and lights Lock or Unlock from those replies and from acknowledged commands. Frames are
written to the app log with the PKE code masked and signatures dropped.

## Pairing without an account (2026-11-14)

ZONTES Smart 1.13 (App Store, 12 Nov 2026) no longer offers email sign-up or sign-in; it binds the
vehicle over Bluetooth instead. The 1.12 client already bound vehicles locally: it scans the QR code
of the vehicle's PKE module and keeps the vehicle in its local `motor_db` (`BindMotorActivity`,
`vf9.Z`). The QR text is `;`-separated: index 0 firmware version, 1 hardware/model code,
**2 PKE code**, 3–6 other fields, **7 MCU ID** (32 hex), 8 IMSI. PKE code and MCU ID are all the
Bluetooth signing needs, so Smart Auto's "เชื่อมรถด้วย QR Code" reads that code and works without an
account (`VehiclePairingCode`, `PairingScannerView`). The session it stores has no access token
(`isBluetoothOnly`), and the app never asks the cloud for it: no fuel, range or tyres, but lock,
unlock, seat, fuel lid, lock state and battery over Bluetooth.

The official app's "share vehicle" QR is `{"type":"ZontesShare","motoData":"<Base64>"}`; the data
is AES-256-CBC (zero IV, PKCS7, key `TAYOBTa1YCWc2gTS` zero-padded to 32 bytes) of JSON whose
`scanData` is the same PKE label text (`MotorInfoAdapter`, `s0`). Smart Auto reads it too, from the
camera or a screenshot. How 1.13 itself pairs has not been checked against its binary.

## Vehicle artwork

The official app does not show the account's `IndexImg`. While binding, the owner picks a
model and colour from `GET https://tayo.zontesmotor.com/zontespkeapp/api/GX/PKE/MotorImg/getMotorType/{code}`
(`{code}` is the model-family field of the PKE's QR label), and the app keeps that style's
`imagePath + indexImg` locally. The service groups codes by tens: `001` (350/368/703 ranges),
`010` (125–175 scooters) and `020` (368G/400G/250G). For example the account may return the
2024 high-seat "368G Gray" render while the owner picked "368G Gray (ETC)". Smart Auto
lets the owner pick from the same catalog and stores the choice per PKE code. The same catalog
names the model ("ZONTES 368G") when the account has no name for the vehicle.

## Other findings

- The `.ips` is a system stackshot, not an HTTP archive. It confirms the foreground
  `ZONTESSmart` process and widget extension but contains no request bodies or API schema.
- The IP-based HTTP endpoint seen in the capture is still reachable, but app 1.12 uses the
  HTTPS hostname `tayo.zontesmotor.com` for its newer REST constants. Smart Auto uses the
  live HTTPS web-account flow above and does not embed the captured Basic authorization
  value or Mapbox token.
- Carbit and Mapbox requests in the captures serve projection/navigation and map rendering;
  they are not required for account login or the vehicle image.

## Finding the vehicle (Thai models)

The remote find command (`*UF` over TCP 4510) needs the vehicle's 4G module, which Thai models
do not have (the account shows them offline). The 1.12 BLE protocol has no find, horn or beep
action either: its actions are 1/2/5/6, plus `AT+` frames for ambient light, settings, APN and
reset. Smart Auto finds the vehicle from the phone instead (`FindVehicleView`):

- **Parked spot.** `ParkingSpotTracker` saves the phone's location when Lock is acknowledged
  (the phone is beside the vehicle) and when the Bluetooth link drops as the rider walks away,
  also in the background (`bluetooth-central` background mode, "Always" location). After a drop
  the Lock spot from the same connection is kept if it is within 80 m, since the drop happens
  20–50 m from the vehicle; otherwise the drop spot is used.
- **Signal.** While the screen is open the app reads the link RSSI twice a second and shows a
  rough distance band, vibrating quicker as it gets closer.
- **Chirp.** The vehicle beeps and flashes only when its lock state changes: a Lock sent to a
  locked vehicle is acknowledged (`…,001,1,1#`) but silent (seen on the owner's 368G with the
  engine off). So "make the vehicle beep" unlocks and locks again (retrying the lock up to three
  times), or just locks an unlocked vehicle. It is not recorded as a parking event.

A challenge request can be answered late, after the next one: the vehicle then refuses an action
signed with the earlier challenge (`…,001,5,0#` right after an extra `…,10,008,…#`). The app
keeps the newest challenge seen while waiting for the acknowledgement and signs once more with it.

If the app is force-quit, iOS does not wake it when Bluetooth drops; the spot then updates at the
next Lock.

## Smart Auto's own dash screen (2026-11-08)

Screen share stops when the phone locks, and iOS takes the hardware video encoder from an app in
the background. Step 1 tests the alternative: `SmartAuto/OwnDash/` draws its own picture with Core
Graphics, converts it with Accelerate, encodes it in software with minih264e
(`Vendor/minih264`, CC0: Baseline level 3.1 at 1280x528, the same SPS bytes screen share sends),
and sends it through the same DashSession as screen share; location updates keep the app running
when locked. The log tag is `OWNDASH`: one line every 10 s with fps, draw/encode time, frame size
and whether the phone is locked.

The phone-locked test worked on the 368G. Round A of the real screen (`DashScreenService`,
`DashRenderer`, `DashMap`) replaces it: a CarPlay-Dashboard-style layout (Apple Maps snapshot on
the left, time and ride/bike cards on the right) at 12 fps, opened from the new **จอรถ** tab. The
Bluetooth monitor now lives in `MainShellView` so the dash can show battery and lock state. The log
records whether `MKMapSnapshotter` renders with the phone locked ("Map snapshot ok/failed (phone
locked)"), which decides how much round B (navigation) relies on maps prepared in advance.

Round B (2026-11-08): place search (`MKLocalSearchCompleter`) and turn-by-turn guidance on the
dash (`DashNavigation.swift` logic, `DashNavigator.swift` state). Apple's route steps carry no turn
type, so the arrow comes from the change of heading 25 m either side of each step. Guidance turns
the map to our heading (2048 px square pictures at 1.25 m/px) and draws the route over it; pictures
every 300 m along the first 15 km are made when guidance starts and kept in Caches/DashMaps for when
the phone is locked. Movement between GPS fixes is carried forward and eased (`DashMotion`) at
20 fps; without that the map jumped once a second.

Field log 2026-11-08 17:00 (photos on the bike): 20 fps steady, draw 3-20 ms, encode 2-6 ms, so the
stutter was not the encoder. Parked, GPS wandered a few metres a second and the map followed it;
`DashMotion` now holds still under the fix's accuracy when the speed is under 0.8 m/s. The first
map snapshot took 107 s and blocked all others: snapshots now give up after 12 s, and the last
overview picture is kept on disk (per theme) and shown at once on start. Added: map theme (dark /
light / follow the iPhone), route options (avoid highways, avoid tolls via
`MKDirections.Request.highwayPreference/tollPreference`), and the จอรถ tab shows a live preview of
the dash with the search bar, recent places and the turn card under it.

Heading (2026-11-08): the map turned late because GPS course updates once a second and only when
moving, and the Dashboard map did not turn at all. `DashMotion` now learns, while riding above
4 m/s, the angle between the phone's compass and the GPS course; once that holds steady (phone in a
mount) compass plus the angle is the heading, live and also stopped. In a pocket it never steadies
and GPS course is used. The Dashboard map turns too (square 1280 px pictures). The phone's
full-screen map is landscape with the dash's layout (OrientationLock in SmartAutoApp.swift).

## Camera unit (DVR) on the bike's Wi-Fi

`http://192.168.3.1:7686`, JSON POST to the root, as the official app's `a/cb3.java` sends it:
`{"METHOD":"VIDEO.DATE","previewType":"front|rear"}` → `dateList`; `VIDEO.TIME` with `date` →
`timeBeanList`; `VIDEO.INFO.LIST` with `date`, `time`, `index`, `num`, `sort` → `videoBeanList`
(`playUrl`, `thumbUrl`, `title`, `name`; URLs may lack the scheme); `PICTURE.INFO.LIST` with
`previewType: all` → `pictureBeanList` (`pictureUrl`); `LOG.FILE.LIST` → `logList`. The official
app has no live view (its only RTSP reference is ExoPlayer's timeout constant). Smart Auto's
camera page (`SmartAuto/Dashcam/`) plays and saves recordings, and "ทดสอบภาพสด" probes ports,
RTSP and HTTP paths and JSON methods for a live stream; results go to the log under `CAM`.

2026-11-10, Dashcam library UI: load dates, then times for the selected day only, then clips
for the selected time. Video and photo lists now send subsequent `index` values in row offsets
(120 videos / 100 pictures), deduplicate URLs and stop when a page repeats. The offset behavior
still needs confirmation against a physical camera; the earlier evidence established only the
first page. Photo day filters use a valid date embedded in the filename when present; the
camera's photo response does not provide a separate capture-date field. Unknown dates stay
unknown. Searching older photos loads metadata until a match, failure, cancellation or list end.

Playback uses AVKit with a shared AVPlayer across inline/full-screen views, skip controls,
rate selection and retry states. Photos use a paged viewer with pinch/double-tap zoom. Image
decoding is limited to 360px thumbnails / 4096px full photos with memory-only camera caching;
only the selected photo loads the larger image. Downloads use cancellable temporary files with
unique directories and a longer resource timeout than metadata calls. DashcamUXTests covers
selection/loading races, pagination, photo-date parsing, URL handling and seek boundaries.
Native XCTest, actual media codec/range-seek support and camera paging remain unverified on
the Windows development host.

2026-11-08, second camera log: the camera answers VIDEO.DATE and PICTURE.INFO.LIST, so the
recordings page's failure was in reading the next replies; parsing now accepts strings, numbers or
objects, and the first reply of each method is logged under CAM. No live view exists: only 7686 and
8081 are open, and 8081 is the dash firmware-update socket in the official app (`a/ap8.java`,
`a/bm5.java`, "仪表升级"). The probe was removed.

3D guidance on the dash: no GPU behind the lock screen, so `DashRenderer.drawPerspective` draws the
map and route from above into a 1832x600 buffer and copies it to the frame in 8-row bands scaled
from 0.7 (top, far) to 1.3 (bottom, near), with 1/scale linear in the row (`Perspective`). One
2D/3D setting (`dash.threeD`) drives the dash and the phone's full-screen map.

Maps behind the lock screen: every snapshot in the field logs that worked was taken with the app
in front. `DashTiles` saves 1024 px map tiles on a fixed Web Mercator grid (Caches/DashTiles, 60
days, 400 MB) while the app is in front: 3 km around us close up, 15 km wide, and along the whole
route. Behind the lock screen the picture is composed from them with Core Graphics; a live snapshot
is still tried once there and used if it works.

Ride data: the fuel percentage (`Oil`), range (`Range`) and tyres (`PressureFront/Rear` × 2 = kPa)
from the home snapshot feed the dash (ride card, warnings in `RideAlerts`) and the route preview's
"fuel may not last" check with a station on the route (`FuelPlanner`); the snapshot is refreshed
every 3 minutes while the dash screen is on. Trips (`SmartAuto/Ride/TripLog.swift`) are recorded
while the dash screen is on; lean is estimated as atan(speed × yaw rate / g). Fill-ups
(`FuelLog.swift`) give km per litre from full tank to full tank.

Trip review: Apple's maps give no speed limits to other apps, so after a trip the roads within 30 m
of it come from OpenStreetMap (Overpass, `way(around:30, line)[highway]`, `out tags geom`), kept as
`<trip>-roads.json`. `TripRoads` puts each point on its nearest road (grid of ~110 m cells, short
crossings smoothed out), sums distance and speed per road, and lists stretches over the limit
(`maxspeed:motorcycle`, `maxspeed`, TH:urban 80, TH:rural 90; the rider's default where none) by
more than 5 km/h for 5 s or longer.

Speed cameras: `highway=speed_camera` nodes from OpenStreetMap (Overpass), 15 km around us (again
after 5 km) and within 60 m along each route (`SpeedCameraWatch`). Guiding: the next one on the
route by distance along it; otherwise within 1 km and 25 degrees of our heading, facing our way
when `direction` is mapped. Dash pill "กล้อง 450 ม. · 90" (red over the limit), spoken at about
1 km and 300 m. Thailand's cameras are only partly mapped.

## YouTube on the dash (2026-11-15)

First built over screen share, which the owner turned down: the phone cannot lock while sharing. Now
the video goes into Smart Auto's own dash picture like the map, so it keeps playing with the phone
locked:

- **Choosing.** `DashYouTubeView` shows m.youtube.com in a WKWebView for browsing and search. Its
  pages change with `history.pushState`, so the web view's `url` is observed; a watch, Shorts, live
  or youtu.be link (`YouTubeLink`) is played by our player, and the page is muted, paused and sent
  back to the list. The page never plays by itself (`mediaTypesRequiringUserActionForPlayback`).
- **Stream.** YouTubeKit 0.4.10 (SPM) gets the stream URLs: local extraction first, then the
  library's remote server (`remote-production.youtubekit.dev`, which then sees the video ID). This
  is outside YouTube's player and terms, so it is for the owner's own TestFlight build, not the App
  Store, and it can break when YouTube changes. Muxed streams top out at 360p, so a natively playable
  video-only stream up to 720p plus an m4a audio stream are joined in an `AVMutableComposition`;
  the muxed stream is the fallback.
- **Pictures.** `DashVideoPlayer` plays it in AVPlayer (no layer) with an `AVPlayerItemVideoOutput`
  (BGRA). `DashFrameLoop` pulls the newest picture each frame, fits it to 1280x528 with black bars
  (`DashVideoLayout`) and draws a red progress line at the bottom, then encodes as usual.
- **Riding.** From 10 km/h GPS speed (under 3 km/h to go back, `StandstillRule`) the dash draws the
  map instead; the sound plays on. The owner asked for video while riding; that was declined.
- **Sound.** AVAudioSession `.playback`/`.moviePlayback`; Now Playing info and remote commands, so
  helmet headset buttons play/pause and skip 10 s. While it plays the navigation voice speaks over
  it in the same session and does not deactivate it (`DashVoice.videoHoldsAudio`).
- **To check in the field.** Whether the player keeps handing over pictures with the phone locked
  (hardware decoding in the background): the 10-second `OWNDASH` log line adds "Video: N new
  pictures". If N falls to 0 when locked, the pictures need a software decoder.

## Handlebar keys to CarPlay (2026-12-10)

The EasyConn SDK in the official app (`sdk_communication/C2P/ECP_C2P_SEND_BTN_EVENT_TO_PHONE`)
receives handlebar keys as PXC request `0x10350` with JSON `{"code": Int, "type": Int}`; type 2
is a click, 3 a double click (the official app drops it), 4 a long press. Codes are
`MultifunctionKey.ECP_BTN_KEY_*`: MODE 4208, BACK 4224, focus backward/forward/left/right/up/down/
enter 4353-4359, media 4160-4167, voice 4144, top/bottom left/right 4192-4195. The phone sends
nothing to enable them. hudlib acks it as an unknown request (`0x10351`); `DashSession` emits
`.button` and `CarPlayDash` maps it with `CarPlayControl(dashKey:press:)` to the CarPlay knob:
MOD/forward → next item, SET/enter → select, held MOD → back, held SET → home.

**To check in the field.** Whether the 368G sends `0x10350` for MOD/SET while it shows the phone's
picture, and which codes. Every key is logged as `Handlebar key <code> type <type>`, mapped or not.
If none appear, the dash keeps the keys for its own menu.

**Field result 2026-12-10 (build 125, 368G V1, dash `JCDZ34-1522`, Wi-Fi, mirrorMode 1).** No
`0x10350` and no other unexpected PXC request arrived while CarPlay streamed: the stock dash does
not forward MOD/SET. Holding SET opened the dash's own menu and the dash closed the EasyConn link
(`Go fatal: … EOF`, reconnected 2 s later). Its CLIENT_INFO says `supportHID: true`, but the official
app uses that only over USB (`transportType` 1); this link is Wi-Fi (2). The mapping stays for
dashes that do forward keys (newer firmware, V2's 5-way OK key: untested).

**BLE result 2026-12-11 (build 126).** The dash's BLE module is a Feasycom BT930
(`FSC-BT930-LE-9D65`, FW `V3.7.1,20241223`) exposing the EasyConn HUD service
`0000B360-D6D8-C7EC-BDF0-EAB1BFC6BCBC` (one notify/write characteristic `B362`) and Device
Information `180A`. The read-only sniffer subscribed to `B362`: nothing arrived while MOD/SET were
pressed (no handshake was sent). The official app's HUD BLE protocol (`hud/protocol/Command.java`,
frames `$`…`\n`) has no key message either: dash→phone traffic is time/weather/GPS queries, navi HUD,
Wi-Fi provisioning (80), VAN vehicle data (50/51), handshakes (48/88/89) and virtual views (100/101);
`COMMAND_KEYBOARD` (35) has an empty handler. The app's handlebar keys (`BleDispatcher` WRC: `0xA1`
single / `0xA3` long, bitmask 1/2/4/8/16) come only from EasyConn's separate BLE remotes (WRC1S /
MINI, advertising `474D`/`474E`/`1C00-D102-…`). So the stock dash forwards MOD/SET on neither link.

### Handlebar buttons through our own dash program (zt_keyd, 2026-12-11)

Since the stock dash forwards MOD/SET on no link, the app installs a small read-only program on
the dash (Settings › ปุ่มแฮนด์คุม CarPlay). Source, tests and the reverse engineering live in the
Zontes project (`tools/zt_keyd/`: `zt_keyd.c`, `S97ztkeyd`, `ztkeyd_setup.sh`, `test_zt_keyd.py`);
`ztkeyd/` here holds the exact files the app uploads (folder reference in `project.yml`, `-text` in
`.gitattributes` so the scripts keep Unix line ends).

- **Where the buttons are.** The MCU sends them in byte 44 of its status frame on `/dev/ttyS2`. The
  Launcher's parser keeps it as field `0x17`: `*(*(GOT 0x7e8dcc0)) + 0x50` is a `CMpPackBase` whose
  `std::map<int, CMpFieldBase*>` (root `+0x30`; node left `+0x10`, right `+0x18`, key `+0x20`, value
  `+0x28`) gives a `CMpfTypeU8Base` with the value at `+0x23`. Bits 0-1 MOD (1 short, 2 long), 2-3
  SET (4, 8), 4-5 OK on the V2 pad (0x10, 0x20), named by the Launcher's own log lines.
  `JceMainWidget::CheckMcuKeyEvent` only acts on DVR pages (`this+0xfc > 9`); on the dashboards the
  MCU walks the menus itself, which is also why the dash reacts to the buttons whatever we do.
- **Read-only.** zt_keyd reads `/proc/<Launcher>/mem`; it never writes to the Launcher, never opens
  `/dev/ttyS2` (a second reader takes bytes from the Launcher), never traces it. It first compares
  the Launcher's code at each place it relies on (stock `088745f0…` and the themes
  `patch_launcher_res.py` builds, which keep size and layout) and does nothing on any other.
- **Install footprint.** Only `/usr/bin/zt_keyd` and `/etc/init.d/S97ztkeyd`. The Launcher file is
  the user's dashboard theme and is never touched. `ztkeyd_setup.sh check` (read-only) runs first;
  `install` refuses without `backup` (init scripts' MD5s in `/data/bootbak/ztkeyd/before.txt`, also
  saved in the app's Documents/DashBackups); `remove` deletes the two files and compares the init
  scripts with the backup. A failed install or a dash that does not report `ready` within 20 s is
  rolled back.
- **Discovery.** CarPlay listens after EasyConn links. The buttons, bike data and service
  screens also listen on the bike's Wi-Fi. Each TCP 7790 connection needs a known
  `ZTKEYD` greeting (versions 1–4) and `STATUS ready` before the app adopts the sender.
  Versions 1–2 provide buttons, 3 adds readings and 4 adds warning fields. Only an actual
  reading starts live mode. A heartbeat can extend it while the same sender stays ready.
- **Offline data.** The selected bike's normalized PKE code is hashed locally to scope the
  model, last Launcher checksum, sender version, installation state and readings. Old global
  readings have no vehicle identity and stay unused. A different selection invalidates old feeds.
- **Compatibility.** Every install still requires a fresh check and backup. Its log records
  the model, short Launcher checksum, bundled sender version and outcome. The checksum identifies
  the complete Launcher file, so a theme change can generate a new key. Check results are cached
  by model, checksum and sender version for diagnostics only.
- **368D trial.** The Build 138 report identifies one Launcher file on the 368D. Its
  checksum only prevents collecting that same report twice. The 368D can run the bundled
  sender's compatibility check. A failed check ends setup before backup or installation.
  Reading buttons and telemetry on a real 368D still requires validation.
- **Reports.** After the rider opts in, the app checks for a matching queued or uploaded
  report. It keeps unsent reports in Documents/DashReports for retry from Handlebar Buttons.
  Storage uses `<model>-fw-<checksum>.zip`. Legacy `<model>.zip` files still work and do
  not block new versions. No report service is needed for install or normal use.
- **In CarPlay** (`CarPlayControl(handlebar:)`): MOD short = next item, MOD long = back, SET short
  (V1) or OK (V2) = select. SET long is not used: it opens the dash's settings menu and drops the
  CarPlay link (field test, build 125).
- **Tested** in the Zontes emulator only (stock Launcher, simulated MCU, all six codes, the same
  Launcher process alive throughout, nothing left after remove). Still to see on the bike: whether
  MOD while CarPlay shows also switches the dash page, and the V2 pad's direction bits.

To rebuild the dash files: in the Zontes project run `python tools\emu_launcher.py run`, then
`python tools\zt_keyd\test_zt_keyd.py` (builds `to_bike\zt_keyd` in the VM and tests it), then copy
`to_bike\zt_keyd`, `tools\zt_keyd\S97ztkeyd` and `tools\zt_keyd\ztkeyd_setup.sh` into `ztkeyd/`.

## Thai line-up artwork on Supabase (2026-12-11)

The model and colour picker uses the Thai model list. `tools/catalog/thai_lineup.json` maps its
finishes to official ZONTES catalog items. For the 368D it offers four standard and three explicitly
labelled ETC finishes from the 001 catalog. These are the available artwork choices. The three
Thai two-tone finishes have no matching renders in that catalog.
`tools/catalog/sync_thai_catalog.py` copies every picture of those items (index, small, name,
top-view, car-light, cornering-lamp, pressure-front/rear-alert, app-component) from sharpon.com to
the public Supabase bucket `motor-images/<model>/<itemCode>/`, publishes `motor-images/catalog/th.json`,
and writes the same file to `SmartAuto/Resources/ThaiMotorCatalog.json` for offline use. The app
reads th.json without a key. Run it with `SUPABASE_URL` and `SUPABASE_SECRET_KEY` in the
environment after changing the line-up. A picture loads in about 0.4 s from Supabase, against
about 3 s from sharpon.com.

The 368D images also ship under `MotorImages/368D/<itemCode>/` as a folder resource. Keep each
item's six PNGs together. The front view uses `indexImg`, `carLightImg` and `corneringLampImg`.
The tyre view uses `indexTopViewImg`, `pressureFrontAlertImg` and `pressureRearAlertImg`.
These come directly from the item's `imagePath` on sharpon.com, with the same file names in
the app as in the mirror. The app supplements older online lists with missing bundled choices.
Only images listed in the bundled catalog can resolve to files in this folder.

Other Thai colours with no catalog artwork include 368G ETC Glacier Blue, 368E ETC Flashing Blue,
368K Pearl White, 350E Dark Grey and Ruby Red.
