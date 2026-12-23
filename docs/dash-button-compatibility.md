# Handlebar buttons and bike data: which dashes

One way in: **zt_keyd**, a small read-only program the app installs on the dash over telnet
(port 23). It reads the buttons (field 0x17), the page shown and the bike's values from the
dashboard program's memory and serves them on TCP 7790. Source, profiles and tests live in the
Zontes project, `tools/zt_keyd`.

zt_keyd 8 knows every dashboard-program (Launcher) build seen in the riders' reports. All of them
are built on the same parser framework, linked at different addresses; `gen_profiles.py` finds
each build's addresses from its report and checks them through the build's own vtables and
relocations. On the bike zt_keyd compares the running Launcher's code with each profile and reads
nothing unless one matches in full.

| Launcher (md5) | Reported on | Buttons + fields | Tyres, service, altitude |
|---|---|---|---|
| 088745f0, 13c10c55 | 368G (V1, MODE / SET) | yes, used on bikes | yes |
| bfe15f82, f25364be | 368G (later firmware), one 368D | yes | yes |
| 81a3b48c, e2c80c3f | 368D, 368K | yes | yes |
| 58674363 | 368K | yes | yes |
| e0a133c4 | 368G ETC 2026 = 368E ETC (same dash, OK joystick) | yes | no (its decoder differs) |
| 9d873090 | 368G | yes | yes |
| 42f3ce36 | 368G, 368G ETC 2026 | yes | no (its decoder differs) |
| 40099261 | 368G ETC 2026 | yes | no (its decoder differs) |
| 7919846a, d9773964 | 368G ETC 2026 = 368E ETC | yes, from set 3 | no (its decoder differs) |

Profile set 2 (2026-12-16): the first 9 builds. Set 3 (2026-12-22): 11, and where the joystick byte
is on the 5 ETC builds (`#J` lines, which zt_keyd 6 and 7 skip). On the ETC builds the odometer, trip, range, fuel
and battery come through (a rider's screen confirms it); tyres, service and altitude do not.

Tested: every profile against a stand-in at that build's addresses (`test_profiles.py`), and the
real V1 Launcher in the emulator (`test_zt_keyd.py`). Not yet seen on a bike: which bits the
368D / 368K / ETC switches set. The button test shows `RAW xx` for that.

## The ETC joystick (368G ETC 2026 = 368E ETC)

Pushing the joystick changes nothing in field 0x17, which carries MOD / SET / OK. The ADC the
first check pointed at never moves with it either (70 checks from riders, December 2026).

- **Where it should be.** The ETC Launchers keep a second key byte, byte 106 of the MCU's frame
  (`preShortcutKey`), with room for four signals of two bits each. Found by reading the programs;
  not yet seen on a bike, and nothing says which signal is up, down, left or right.
- **zt_keyd 8** reads it on the 5 ETC builds: `JOY xx` as it changes and `KEY J1`…`J4 SHORT|LONG`.
  It also says `KEY BACK` (bits 6-7 of the buttons byte) and `TURN off|left|right|both`.
- **The app asks.** The button test asks for up, down, left and right in turn, keeps which signal
  came (`JoystickWays`) and uses it in CarPlay. A way without a signal can be skipped. The rider
  sends the check as `<model>-keys-<id>.zip`: `keys.txt` marks every question (`ASK UP`), so what
  the dash reported (`JOY`, `SD`, `FIELD`, `INPUT`) can be told apart by way even if byte 106 is
  not the joystick.
- **In CarPlay** the joystick works as on add-on CarPlay modules for these bikes: it stays the
  dash's until the rider takes it (for now OK held; the add-on modules use the turn-signal middle
  button held 3 s), then up / down step through the list, OK picks, left goes back. OK held again
  gives it back. Every ride starts with it on the dash.

## Rear camera while a turn signal is on (BETA)

The turn signals are read (`TURN`, all 11 builds). The picture belongs to the dash's own camera
program, `/usr/bin/DVR`; the Launcher asks it to show or hide a camera with 4-byte commands on the
local socket `DVR_Server`. `tools/zt_cam` in the Zontes project sends the same commands and follows
`TURN`.

**First try on a bike (368G, 2026-12-23):** the picture came, but full screen, only with the theme
that has a see-through middle, and with left and right swapped. Why, from the dash's own
`libsdk_camera.so`, `libsdk_disp.so` and kernel: DVR puts its layer at zorder 1 and the dashboard is
at zorder 5; nothing mirrors the picture.

- **`zt_dvr.so`** is loaded into DVR (`LD_PRELOAD` on the line of `/etc/start_dvr.sh` that starts it).
  While `zt_cam` asks for it (`/tmp/zt_overlay`), each frame DVR gives the display becomes a box half
  the screen high, in the middle, one zorder above everything else, from a copy mirrored by the 2D
  engine (`/dev/g2d`). DVR's own frames are only read, so recordings are not mirrored, and the dash's
  camera page stays as it was. If a frame cannot be mirrored it is not shown.
- **In the app** (Handlebar buttons › Rear camera; needs zt_keyd 8): starts DVR again with the library
  from memory, shows the picture for 8 s, starts DVR again without it, then asks whether it was seen
  and which side the bike's left is on. Installs only when both are right. Otherwise the rider sends
  `<model>-cam-<id>.zip` (`camera.txt`: layers, what the library saw, the answers; `DVR`).
- **Recording** stops for the seconds DVR takes to start: twice in a try, once in an install.
- **Tested** in the VM with the dash's own loader, libc, camera and display libraries against a
  stand-in for the kernel's devices. **The box has not been seen on a bike yet**, nor has the real
  DVR program been seen: the script checks that the library is really in it, or puts all back.
- The box can cover the speed on some themes while signalling.
- **Which bikes.** Needs telnet, like zt_keyd, and a rear camera: not 150X, 350D, 350E.

## Dashes that refuse the installer

150X, 350D, 350E, and some 368E ETC dashes: every report so far ended with the dash refusing
port 23 (ECONNREFUSED) while its Wi-Fi and the projection link worked. With telnet closed nothing
can be installed. Pressing the buttons during projection sends the phone nothing either (EasyConn
button events: none in any report). The way forward is another way in:

1. **Find what else the dash listens on.** The app now offers "send check to team" there: a
   connect-only scan of a few ports (ssh, adb, alternate telnet, web, RTSP, EasyConn), sent as
   `<model>-ports-<id>.zip`.
2. If none is open: a one-time unlock with physical access (the dash's serial console or USB),
   or a firmware build from ZONTES with telnet on. Once a shell is reachable, the same report
   (`<model>-fw-<md5>.zip`) gives what `gen_profiles.py` needs.

## The 368G ETC 2026 "network down" failures

44 of 46 setup attempts on that dash failed with posix 50 (ENETDOWN) with Wi-Fi joined and
projection running. The installer required the Wi-Fi interface (`requiredInterfaceType = .wifi`);
the projection, which works, sets no interface. The installer and the button link now only
prohibit cellular.

## Reports

Each Launcher build is reported once: `<model>-fw-<md5>.zip` (info.txt, launcher.json,
launcher.parts: the program without its theme data). A rider whose dash runs a new build gets
"new dash software" with a button to send it.

## Supporting a new build or model without an app update

The app takes two things from Supabase (`supabase/dash_config.sql`, run once), fetched whenever
the phone has internet and kept for the bike's Wi-Fi:

- **Table `dash_models`**: the models the installer lists, their status (works / trial / closed /
  unknown) and switch (modSet / joystick). Edit rows in Table Editor; the app shows them at its
  next launch.
- **Bucket `dash-config`, file `zt_keyd.prof`**: the profiles as a signed text file. zt_keyd 6
  reads `/etc/zt_keyd.prof` first and falls back to the builds it was made with; the app sends
  the newest file it has at every install, and offers "update" when the dash cannot read its
  Launcher and the app has a newer set. A file whose signature is not good is ignored by the app;
  zt_keyd refuses a damaged one whole and keeps its own profiles.

A new build, from the Zontes project's folder:

    python -I tools/zt_keyd/gen_profiles.py --version <N> bike_backup/Launcher_stock_md5_088745f0 <reports folder>
    python -I tools/zt_keyd/test_profiles.py
    python -I tools/zt_keyd/sign_profiles.py sign tools/zt_keyd/zt_keyd.prof %USERPROFILE%\.smartauto\ztprof_ed25519.key

`<N>` is the set number: one more than the one in Supabase now (the first line of
`zt_keyd.prof`, `ZTPROF 1 <N>`). Upload the signed `zt_keyd.prof` to Storage › dash-config,
replacing the old one, then set the model's status in `dash_models`. Copy it into the app's
`ztkeyd/` too, so the next app version carries it.

The signing key is `%USERPROFILE%\.smartauto\ztprof_ed25519.key` on the developer's PC. Keep a
copy offline: without it no new file can be signed for this app (a new key needs an app update
with its public key in `DashConfig.profilesKey`). Never commit or upload it.

A change to zt_keyd itself (a new field, a different switch) still needs an app update: the app
carries the program.
