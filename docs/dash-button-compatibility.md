# Handlebar buttons and bike data: which dashes

One way in: **zt_keyd**, a small read-only program the app installs on the dash over telnet
(port 23). It reads the buttons (field 0x17), the page shown and the bike's values from the
dashboard program's memory and serves them on TCP 7790. Source, profiles and tests live in the
Zontes project, `tools/zt_keyd`.

zt_keyd 10 knows every dashboard-program (Launcher) build seen in the riders' reports. All of them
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
| e0a133c4 | 368G ETC 2026 = 368E ETC (same dash, OK joystick) | yes | yes, from zt_keyd 10 and set 4 |
| 9d873090 | 368G | yes | yes |
| 42f3ce36 | 368G, 368G ETC 2026 | yes | yes, from zt_keyd 10 and set 4 |
| 40099261 | 368G ETC 2026 | yes | yes, from zt_keyd 10 and set 4 |
| 7919846a, d9773964 | 368G ETC 2026 = 368E ETC | yes, from set 3 | yes, from zt_keyd 10 and set 4 |

Profile set 2 (2026-12-16): the first 9 builds. Set 3 (2026-12-22): 11, and where the joystick byte
is on the 5 ETC builds (`#J` lines, which zt_keyd 6 and 7 skip). On the ETC builds the odometer, trip, range, fuel
and battery come through (a rider's screen confirms it). Set 4 (2026-12-25) adds their tyres, service
distance, altitude and byte 89, found in the full program of an ETC dash (e0a133c4): the same bytes of the
frame, kept further apart than zt_keyd 9 reads, so both the new set and zt_keyd 10 are needed. Not yet
seen on an ETC bike.

The service value is the odometer reading at which maintenance is due (0 and 0xFFFE: none). The dash
shows it minus the odometer, and so does the app; until build 183 the app showed the reading itself.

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
- **In CarPlay on the dash** (carplay368) the keys go to CarPlay while the Connection page is open: up /
  down step through the list, OK picks, left goes back. On a bike with MOD / SET / OK / BACK: MOD next
  (held: previous), SET or OK select, BACK back (held: home), OK held back. With MOD and SET only, SET
  twice goes back. The rider can change all of them in the app.

## The remote on the Lock Screen (BETA, iOS 18)

zt_keyd 11 takes `PRESS J1 SHORT` from the phone and tells every listener of a `KEY` as if a button had
been pressed; it still writes nothing to the Launcher. The app uses the names of buttons the bike does
not have (J1-J3 with a MOD/SET switch; MOD, SET and BACK with the joystick), and tells rx368 in its
settings file what they do, so the rider's own buttons keep theirs. rx368 is unchanged and takes keys
only on the Connection page. Works on the owner's bike (2026-12-26); not yet reported from one with the
joystick.

## Rear camera while a turn signal is on (BETA)

The turn signals are read (`TURN`, all 11 builds). The cameras belong to the dash's own camera
program, `/usr/bin/DVR`; the Launcher tells it over the local socket `DVR_Server` when to show one.

**Two tries on a 368G (2026-12-23)** used DVR's own picture, moved on top and mirrored; a third
(2026-12-24) had the box that is described below:

1. it came full screen, only with the theme that has a see-through middle, left and right swapped;
2. as a box over the dashboard it did not come at all. The Launcher tells DVR to stop showing
   (`55 AA 12 00`) about once a second, on every page but the camera page, and DVR obeys whoever
   spoke last. Showing DVR's picture against the Launcher cannot work;
3. nothing was seen, and no report came, so the reason is not known. That try took about 45 s and two
   starts of DVR, and led nowhere if the iPhone locked meanwhile or if zt_keyd had no place left for
   one more listener (it had 4, and a phone that left the Wi-Fi kept its own for a quarter of an hour).
   None of that is so any more: see "In the app", and zt_keyd 9, which has 8 places, drops who does
   not answer, and always keeps the dash's own programs.

**Now DVR is not asked for anything.** What runs on the dash (`tools/zt_cam` in the Zontes project):

- **`zt_dvr.so`** is loaded into DVR (`LD_PRELOAD` on the line of `/etc/start_dvr.sh` that starts it). A copy of that file is kept in `/data/bootbak/ztcam` first; removal compares the two and puts the copy back if the file is gone, empty or cannot be changed back.
  Each time DVR takes a picture from the rear camera, the library makes its own copy of it: 800x450
  in the middle of the 1280x720 screen, mirrored, with a light border and round corners. It shows
  the copy in a layer of its own, in a display channel nothing else uses, one zorder above the
  highest. DVR's pictures are only read, so recordings are not mirrored, and the dash's camera page
  works as before, also at the same time.
- **`zt_cam`** follows zt_keyd's `TURN` and says until when the box may stay (`/tmp/zt_overlay`). No
  box with the hazard lights, on the settings pages, or longer than 3 minutes. If zt_cam ends the
  library takes the box away; if DVR ends zt_cam does; if the camera stops the box goes within a
  second, so no picture stands still.
- **In the app** (Handlebar buttons › Rear camera): one press brings zt_keyd 10 if the dash has none or
  an older one and installs the camera. When the library changes, the app waits for the rider to turn
  the key off and on. DVR starts with the library, then the app shows the picture for 8 s.
  Closing the camera checks the display's layer list and retries a lost request on older CarPlay builds.
  A step that fails puts everything back. Then one question; a picture that was not seen is taken off
  again. The page of an installed camera says which signal the dash hears. From every state the rider
  can send `<model>-cam-<id>.zip` (`camera.txt`: layers, what the library did, what happened on the
  page). The iPhone stays awake meanwhile.
- **Recording** stops for the seconds DVR takes to start: once in an install, once more if it fails.
- **Tested** in the VM with the 368G's own DVR, Launcher, start script, loader, libc, camera and
  display libraries; the cameras, display and memory drivers are stand-ins. From signal to box:
  about 50 ms. **The box has not been seen on a bike yet.**
- The box covers a speed shown in the middle of the screen while signalling.
- **Which bikes.** Needs telnet, like zt_keyd, and a rear camera: not 150X, 350D, 350E. Built on the
  368G's DVR; on another dash the app says whether it works, and leaves nothing if not.

## Dashes that refuse the installer

150X, 350D, 350E, and nearly every 368E ETC dash: every report so far ended with the dash refusing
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
