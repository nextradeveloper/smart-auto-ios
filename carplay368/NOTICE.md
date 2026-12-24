# Licensing and third-party sources

This folder (**carplay368**) is a native on-dash wireless CarPlay receiver for the ZONTES 368G
instrument, **licensed under the GNU Affero General Public License v3.0 only (AGPL-3.0-only)**; full
text in [LICENSE](LICENSE).

It is a **derivative / port of [evoking6/zontes-carplay](https://github.com/evoking6/zontes-carplay)**
(AGPL-3.0-only), which targets the 703T. All of that project's copyright notices, SPDX headers and
its own NOTICE are preserved in the files taken from it; new 368G-specific code carries AGPL SPDX
headers. Keeping this component AGPL and its source public is what lets us build on their work
legally — their license requires it, and we honour it.

## Upstream chain (preserve, do not relicense)

- **evoking6/zontes-carplay** — AGPL-3.0-only. The 703T receiver, GT theme hook, lifecycle, Cedar
  decode IPC and DE display-layer compositing this port is based on.
- **DiPlay** (https://github.com/shihabal3amri/DiPlay) — GPL-3.0-only. Wireless CarPlay / iAP2 /
  AirPlay protocol code, carried through zontes-carplay (port base commit `615b32ce…`). Its file
  headers and NOTICE stay intact; GPL and AGPL combine under section 13 of each.
- Linked into the static programs in `payload/`, unchanged, from Alpine Linux 3.21: libsodium
  1.0.20 (ISC), libplist 2.6.0 (LGPL-2.1-or-later), OpenSSL 3.3.7 (Apache-2.0), musl (MIT). Their
  sources and build scripts: <https://gitlab.alpinelinux.org/alpine/aports/-/tree/3.21-stable>.
  `src/rx368/Makefile` links `rx368` again with another libplist.
- `mdnsd368` is Apple mDNSResponder (Apache-2.0) with `src/receiver/bonjour/apple-gt.patch`;
  `src/receiver/bonjour/build.sh` names the exact source.

## Changes to the upstream files

- `c703_ram_log.h`: the folder is `/tmp/carplay368-run`.
- `info.c`: the name of the input device.
- `hci.c`, `c703_hci.h`, `gt_pair.c`, `c703_gt_pair.h` (2026-12-23): a Bluetooth key that the phone no
  longer has is forgotten.
- `session.c` (2026-12-23): a phone that finds its AirPlay pairing out of date may pair again on the
  same connection.
- 2026-12-24, after the first tries on a 368G:
  - `iap2.c`, `radio.c`, `l2cap.c`, `hci.c`, `classic.c`, `ap_peer.c`, `wireless.c`: say in the log what
    they are at (`c703_trace.h`, new), without names, addresses or keys;
  - `hci.c`, `c703_hci.h`: the dash has a name in Bluetooth; a connection is ended, not only dropped;
  - `l2cap.c`, `classic.c`: a channel that a phone just paired refuses is asked for again;
  - `ap_peer.c`: a phone that is on the hotspot already counts as come over;
  - `wireless.c`: more time, and the phone is asked again to start CarPlay while it does not come;
  - `gt_discovery.c`, `c703_gt_discovery.h`: one search, which lists the phones with how near they are.
- 2026-12-24, after an iPhone's first pictures on a 368G (build 4):
  - `rtsp.c`, `c703_rtsp.h`: a header may hold anything, such as a name that is not in English letters;
    what is not known is answered as DiPlay does; a stream may be set up again;
  - `session.c`, `c703_session.h`, `setup.c`, `airplay.c`: more than one connection of a phone until it
    settles on one, refusals in the pairing's own words, a line in the log for each request, a phone
    that sends no picture;
  - `net.c`, `receiver.c`, `wireless.c`: the listener stays open for that; the end of the screen stream
    does not end the session;
  - `screen.c`, `c703_video_pacing.h`, `cedar_client.c`, `c703_cedar.h`, `c703_cedar_protocol.h`: no
    picture is thrown away, late ones are only decoded, black ones are not shown, times are measured.
- `control_link` (a part of the 703T's theme module) is left out.
- `src/rx368`, `install`, `tests` and `tools` are new (2026-12-23).

## Not in this repository

No firmware or closed library of the maker, no decompiled source, and in this folder no MFi
accessory identity, private key or phone pairing data. The dash's own libraries were read for their
interface and are used where they are, on the dash.

## How the Smart Auto app uses this

The app brings one build, a folder of `payload/`, as files, and installs it on the dash when the owner
asks. The two are separate programs that talk through a shell and text files. The source of that build
is this folder: <https://github.com/nextradeveloper/smart-auto-ios/tree/main/carplay368>.
