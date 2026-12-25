# Dash roadmap: handlebar control, camera, compatibility, on-dash CarPlay

One working document for the multi-phase dash work (the six requested tracking files —
implementation plan, progress, compatibility, test report, blockers, changelog — are the sections
below, kept together so there are no empty stub files to drift out of sync). The app is this repo;
the dash programs and their tests live in `D:\Project\Zontes\tools` (not a git repo). Nothing here
is released until all validated features ship together in one build.

## Status at a glance

| Phase | What | State |
|---|---|---|
| A | zt_keyd 10 + profile set 4, joystick directions, rear camera on turn signal | **camera confirmed on the 368G (build 173, 2026-12-24)** |
| B | reach dashes with telnet closed (150X/350) via the factory OTA port | **finding + detection done; installer design pending a real-bike port scan** |
| C | CarPlay drawn on the dash screen | **368G confirmed on the bike (build 173/payload 4, 2026-12-24): auto connect, keys, no black. The app's only CarPlay now** |
| D | day/night, media, diagnostics, reconnection, plugins | backlog, folded in below |

## Phase A — OBD and vehicle controls

Done this round (not yet compiled — no local Swift toolchain, CI is the only check):

- **zt_keyd 8** bundled in `ztkeyd/zt_keyd` (ARM64, built and VM-tested in the Zontes repo) with
  signed **profile set 3** `ztkeyd/zt_keyd.prof` (`ZTPROF 1 3`, 11 Launcher builds). It reads the
  ETC joystick byte (`KEY J1..J4`), the BACK bit, the turn signals (`TURN`) and `SD`.
- **Joystick directions**: `JoystickWays` / `JoystickLesson` — the button test asks the rider for
  up/down/left/right in turn and remembers which signal is which; the mapping drives CarPlay and
  rides in the keys report (`ASK`/`ASKED` lines) so the team can tell directions apart.
- **zt_keyd 9** (`DashKeyClient.currentVersion`): 8 listeners instead of 4, drops who does not answer,
  and always keeps the dash's own programs. The camera and CarPlay pages bring it by themselves.
- **zt_keyd 10 and set 4**: tyres, service distance, altitude and byte 89 on the ETC dashes too.
- **Rear camera while signalling** (`RearCameraSetup`, `RearCameraView`; `zt_cam`, `zt_dvr.so`,
  `S98ztcam`, `ztcam_setup.sh` in `ztkeyd/`): one press installs it, the rider turns the key once
  (the camera program may hang when it is ended while it runs), the camera shows for 8 s, one question, and what was not seen is taken off again. The rider can send `<model>-cam-<id>.zip` from
  every state. Three tries on a 368G: full screen in one theme with the sides swapped (2026-12-23),
  nothing (the Launcher keeps telling DVR to stop showing), and nothing again on 2026-12-24 with the
  mirrored box in a layer of its own. The fourth, later that day, sent a report: DVR ended at the
  first rear picture, because the bike's kernel (`buffer_prepare`) writes the camera's address over
  the lower half of the one `VIDIOC_DQBUF` answers. The library now takes the address DVR gives with
  `VIDIOC_QBUF`, and checks it first. **The box has not been seen on a bike yet.**
- **Reports from beside the bike**: its Wi-Fi has no internet, so `DashReports` sends over mobile
  data there (`MobileData`), and what still waits goes out when the app is next opened.
- The turn-signal-left-on chime was dropped at the owner's wish.
- SET/MODE/OK and debounce/gesture/mapping already existed (`HandlebarMapping`,
  and on the dash `dash368.c`); SET held stays the dash's own menu.

Tests: `test_profiles.py` 285/285 and `test_zt_keyd.py` (real V1 Launcher) all pass in the VM;
old zt_keyd 7 still accepts the set-3 file. App unit tests added for the joystick lesson, taught
signals, TURN parsing and the rear camera's files and answers — these run in CI only.

Rear camera on turn signal (`tools/zt_cam` in the Zontes repo): `zt_dvr.c`, loaded into the dash's
DVR, draws the rear picture in a layer of its own; `zt_cam.c` follows `TURN` and says until when.
`test_zt_cam.py` builds both and passes in the VM with the bike's DVR: the box, faults of the
display and memory, signals, try, install, remove, and the pictures against numpy and ffmpeg. The
stand-in kernel spoils the picture's address as the bike's does; with it the old library ended DVR
in the VM just as on the bike.
See `docs/dash-button-compatibility.md`.

## Phase B — reaching more models

**Key finding (2026-12-22).** The MIT-licensed `evoking6/zontes-703t` project reaches the dash not
over telnet but through the **factory Wi-Fi OTA receiver on `192.168.3.1:8081`**. It speaks a
simple framed protocol (`len u16 BE | type u8 | payload | 'JC'`), and after a TAR is sent and
confirmed the stock updater **unpacks it and runs `/etc/updateFile/updateFile*.sh` as root**,
choosing the script by `/proc/lcdv`. The factory receiver does **not** verify any signature; the
703t client signs packages only to check provenance on the phone. This is the manufacturer's own
update channel, usable by the owner on their own bike.

Why this matters: our port scan never probed 8081, so "150X/350 telnet closed → nothing
installable" may be wrong — the OTA door can be open. **Done:** `DashPorts.candidates` now includes
8081/8082. **Next:** a rider with a 150X/350 runs the updated port scan; if 8081 answers, design a
minimal, baseline-checked OTA bundle that installs zt_keyd (and only that), with the same
careful entry-point handling the 703t bootstrap uses (remove replay entry points, `sync`, forced
reboot, never fall back into the factory MCU tail), tested on a bench first.

Capability model (the "hardware abstraction layer" asked for already exists, extend it): zt_keyd
matches the running Launcher against per-build profiles (`gen_profiles.py`), `DashModel.pad` says
modSet vs joystick, `DashConfig` carries models+profiles from Supabase. Add an **access method**
dimension (telnet-23 vs OTA-8081) to `DashModel`/reports rather than hardcoding per model.

**Files from riders (2026-12-24).** Account › "ส่งไฟล์จอรถ" reads what the owner's own 368G gave for this work:
the Launcher with its theme, DVR, JCE_*, MCU.bin, start-up scripts, drivers, the kernel partition and the
libraries those programs have open (`ztkeyd/dashfiles.sh`, `DashFiles`). Read-only; nothing of `/data`, the memory
card or the Wi-Fi settings. Blocks of 4 MiB named by MD5 (`part-<md5>.zip`: `block.gz`), then
`<model>-files-<md5 of the list>.zip` (`files.txt`, `info.txt`, `small.tgz`); a block that is held already is not
read again. About 170 MB for the first dash of a kind. A dash that lets nobody in sends its ports instead.

## Phase C — CarPlay on the dash

A port of evoking6/zontes-carplay to the 368G, in [carplay368/](../carplay368/README.md) (AGPL-3.0;
the owner of this app chose to port that code). The app brings one build of it, a folder of
`carplay368/payload/` (`DashCarPlay.build`), and installs it when the rider asks.

- App: `DashCarPlaySetup`, `DashCarPlayView` (the จอรถ tab).
  One press installs it: check, an 8 s test picture, one question. Then the page ticks off the way to
  the first connection as the dash goes it. Nobody chooses an iPhone. Update, another iPhone and
  removal at any time; removing zt_keyd removes it too. A report can be sent from every state:
  `<model>-carplay-<id>.zip`.
- The dash's own Connection page says what to do next, in the rider's language: the app draws the
  words, rx368 shows them.
- The app sends its own MFi identity (`EmbeddedMFiIdentity`) with the install; without one no iPhone
  opens CarPlay. An iPhone accepted it on 2026-12-24.
- An iPhone shows CarPlay in one place only, and iOS 27.4 closed the private transport that the app's
  own receiver used (CarWithin issue #369). That receiver, its encoder, its Live Activity and silent
  audio were taken out on 2026-12-24. **What it costs:** riders of other models, who had the app's own
  on iOS 27.3 and earlier, have no CarPlay from this version until the dash program runs on theirs.
- The bike's Wi-Fi is joined by the app from any page that needs it (`DashNetwork`), without the
  iPhone's settings. Trips and the bike's figures follow from being on it (`RideSession`).
- The rider's button choices go to the dash as `/etc/carplay368.conf` (`DashCarPlaySettings`).
- Build 1 wanted a second video channel, which this dash does not have. Build 2 draws in a free UI
  channel, under the rear camera box: test picture right on a 368G on 2026-12-24, 32 ms a picture; the
  iPhone paired and accepted the identity, and then did not come over to the dash's Wi-Fi in time.
  Build 3 gives it more time, asks again, ends connections properly and finds the iPhone by itself: an
  iPhone's CarPlay came on. It looped with an iPhone whose name was not in English letters, was black until
  opened again, and MOD did nothing. Build 4 answers these, connects as soon as the key is on, has
  keys for bikes without OK and BACK, and measures each step of a picture.
- Checked in the VM with stand-ins for the hardware and a test phone that does the real protocols,
  from the check to the removal: see "What was checked" in its README. Open, on a bike only: build 4,
  a connection that lasts a ride, the sound staying on the phone, joystick directions, other models.
- Build 6 leaves room for the rear ABS graphic on 368G (1280 × 496 at y 94) and on 368K/D
  (1024 × 396 at y 84, with the exposed QR strip masked). ETC uses 1088 × 504 at (96,76)
  between the lamps. The receiver calls back sooner when the iPhone hangs up. Check the new
  rectangles on real bikes and confirm that the selected Bluetooth intercom keeps playing.
- A new build: a new folder `payload/<n+1>` with `carplay368/tools/build_payload.py`; then its number
  in `project.yml` and as `DashCarPlay.build`. Never change a folder that is out.

## Phase D — backlog (do when justified and safe)

Day/night auto (dash already reports a night flag in the frame), CarPlay media/nav are inherent to
CarPlay, connection monitoring + auto-reconnect already in `DashKeyClient`,
configurable joystick shortcuts already in `HandlebarMapping`. Candidates worth adding:
auto-captured clip on hard braking/fall (needs the camera path), a configurable dash data strip.

## Blockers (exact)

1. **No local Swift compiler.** Phase A code is written but unverified until a CI build (~20 min).
   Pushing is gated on the user's go (we ship one unified release).
2. **Rear camera**: the box has only been seen in the VM; needs another try on a real 368G, and its
   report if nothing shows.
3. **Phase B installer** needs a real 150X/350 port scan to confirm 8081, then bench testing before
   any OTA write.
4. **Phase C**, build 6, needs a try on a real 368K, 368D and 368G ETC 2026.
5. Signing key `~/.smartauto/ztprof_ed25519.key` is local-only; the user uploads the
   signed `zt_keyd.prof` to Supabase `dash-config`.

## Unreleased changelog

- Dash: zt_keyd 10 + profile set 4 (tyres, service distance and altitude on the ETC dashes); CarPlay build 6
  (368K, 368D); the rear camera no longer restarts the dash's camera program: the rider turns the key once.
- App: the service distance is what is left, as on the dash; Wi-Fi joins say when the copy of the app has no
  permission for it.
- Dash: zt_keyd 9 + profile set 3 (joystick directions, BACK, TURN, SD, 8 listeners).
- App: guided joystick-direction setup; rear camera while signalling, installed and shown in one step;
  CarPlay on the 368G's own screen (build 4), with what to do next on the dash itself; reports over
  mobile data beside the bike; dash port scan now probes the factory OTA port (8081/8082).
- App: the จอรถ tab is CarPlay on the dash, the bike's Wi-Fi in one press, the buttons and the camera;
  the receiver in the app is gone.
- Docs: this roadmap; compatibility doc updated for zt_keyd 9 and the camera.
