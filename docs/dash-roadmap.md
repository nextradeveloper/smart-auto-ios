# Dash roadmap: handlebar control, camera, compatibility, on-dash CarPlay

One working document for the multi-phase dash work (the six requested tracking files —
implementation plan, progress, compatibility, test report, blockers, changelog — are the sections
below, kept together so there are no empty stub files to drift out of sync). The app is this repo;
the dash programs and their tests live in `D:\Project\Zontes\tools` (not a git repo). Nothing here
is released until all validated features ship together in one build.

## Status at a glance

| Phase | What | State |
|---|---|---|
| A | zt_keyd 8 + profile set 3, joystick directions, rear camera on turn signal (try first) | code done, **CI compile of the camera page + bike tests pending** |
| B | reach dashes with telnet closed (150X/350) via the factory OTA port | **finding + detection done; installer design pending a real-bike port scan** |
| C | CarPlay drawn on the dash screen | **design/feasibility only; large, needs a dash shell + hardware** |
| D | day/night, media, diagnostics, reconnection, plugins | backlog, folded in below |

## Phase A — OBD and vehicle controls

Done this round (not yet compiled — no local Swift toolchain, CI is the only check):

- **zt_keyd 8** bundled in `ztkeyd/zt_keyd` (ARM64, built and VM-tested in the Zontes repo) with
  signed **profile set 3** `ztkeyd/zt_keyd.prof` (`ZTPROF 1 3`, 11 Launcher builds). It reads the
  ETC joystick byte (`KEY J1..J4`), the BACK bit, the turn signals (`TURN`) and `SD`.
- **Joystick directions**: `JoystickWays` / `JoystickLesson` — the button test asks the rider for
  up/down/left/right in turn and remembers which signal is which; the mapping drives CarPlay and
  rides in the keys report (`ASK`/`ASKED` lines) so the team can tell directions apart.
- `DashKeyClient.currentVersion = 8`; joystick models are asked to update to 8.
- **Rear camera while signalling** (`RearCameraSetup`, `RearCameraView`; `zt_cam`, `S98ztcam`,
  `ztcam_setup.sh` in `ztkeyd/`): shows the camera for 8 s from memory, asks what the rider saw,
  and installs only a picture that was seen, leaves the speed in sight and has its sides right.
  Otherwise the rider can send `<model>-cam-<id>.zip`. **No picture has been seen on a bike yet.**
- The turn-signal-left-on chime was dropped at the owner's wish.
- SET/MODE/OK and debounce/gesture/mapping already existed (`HandlebarMapping`,
  `HandlebarGestureReader`, `HandlebarGate`); conflicts with the dash's own menu are avoided by the
  `MODE 14–18` gate. No change needed.

Tests: `test_profiles.py` 285/285 and `test_zt_keyd.py` (real V1 Launcher) all pass in the VM;
old zt_keyd 7 still accepts the set-3 file. App unit tests added for the joystick lesson, taught
signals, TURN parsing and the rear camera's files and answers — these run in CI only.

Rear camera on turn signal (`tools/zt_cam` in the Zontes repo): `zt_cam.c` sends the dash's own
`DVR_Server` show/hide commands and follows `TURN`; `test_zt_cam.py` and `test_ztcam_setup.py`
(try, install, remove) pass in the VM (commands
only — no picture can be shown without the real dash). See `docs/dash-button-compatibility.md`.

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

## Phase C — CarPlay on the dash (feasibility)

Feasible in principle on 368G: the stock dash has Cedar VPU (`/usr/lib/cedarx/`), the sunxi DE
display engine with a hardware video layer under the Qt UI, G2D, and the Carbit/EasyConn
projection SDK. The `evoking6/zontes-carplay` project (AGPL — **study only, do not copy**) proves
the shape on 703T: a native ARM64 receiver decodes H.264 on Cedar, publishes NV21 to a DE layer in
the content rectangle `(0,66,1280,496)` under the stock Qt, which punches the video region's alpha;
the stock dash keeps drawing speed/gear/RPM/warnings; the handlebar joystick drives it.

Cost/blockers: our CarPlay receiver runs on the **phone** today; on-dash means a new native dash
binary (receiver + Cedar + DE + input), weeks of clean-room reverse engineering of the 368G
binaries we have in `bike_backup`, a shell on the dash (Phase B), and bench hardware. Apple MFi and
CarPlay terms apply to any receiver. **This phase stays design-only until Phase A/B ship and we
decide to commit.** A graceful fallback (phone-screen CarPlay, which we already have) always
remains.

## Phase D — backlog (do when justified and safe)

Day/night auto (dash already reports a night flag in the frame), CarPlay media/nav are inherent to
CarPlay, connection monitoring + auto-reconnect already in `DashKeyClient`/`CarPlayLinkRecovery`,
configurable joystick shortcuts already in `HandlebarMapping`. Candidates worth adding:
auto-captured clip on hard braking/fall (needs the camera path), a configurable dash data strip.

## Blockers (exact)

1. **No local Swift compiler.** Phase A code is written but unverified until a CI build (~20 min).
   Pushing is gated on the user's go (we ship one unified release).
2. **Rear camera** needs the app's try on a real 368G (DVR second-client? layer position? the
   Launcher's periodic `closeDVR`? mirror via G2D?). Cannot be shown in the VM.
3. **Phase B installer** needs a real 150X/350 port scan to confirm 8081, then bench testing before
   any OTA write.
4. **Phase C** needs a dash shell + hardware + multi-week RE; design-only for now.
5. Signing key `C:\Users\PC\.smartauto\ztprof_ed25519.key` is local-only; the user uploads the
   signed `zt_keyd.prof` to Supabase `dash-config`.

## Unreleased changelog

- Dash: zt_keyd 8 + profile set 3 (joystick directions, BACK, TURN, SD).
- App: guided joystick-direction setup; rear camera while signalling, tried before it is installed;
  dash port scan now probes the factory OTA port (8081/8082); `currentVersion`/`requiredVersion` 8.
- Docs: this roadmap; compatibility doc updated for zt_keyd 8 and the camera experiment.
