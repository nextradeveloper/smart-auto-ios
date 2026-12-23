# carplay368: wireless CarPlay on the ZONTES 368G dash

A port of [evoking6/zontes-carplay](https://github.com/evoking6/zontes-carplay) (made for the 703T)
to the 368G. A program on the dash talks to the iPhone over Bluetooth and the dash's own Wi-Fi,
decodes the picture with the dash's decoder, and shows it on a hardware video layer over the
Connection page. The iPhone needs no app running for this.

**It has not run on a real dash yet.** [What was checked, and what was not](#what-was-checked).

**License:** AGPL-3.0, see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). The Smart Auto app does
not contain this program. It downloads one build from [payload/](payload/), checks its SHA-256 and
installs it when the owner asks for that.

## Programs

| Program | What it does |
|---|---|
| `rx368` | Bluetooth, pairing, iAP2, AirPlay, the page and the handlebar keys. Static. |
| `worker368` | The decoder and the screen, in a process of its own: a decoder that hangs or crashes is ended and its layer taken off. Uses the dash's own libraries. |
| `mdnsd368` | Apple's mDNSResponder, for finding the receiver on the Wi-Fi. Static. |

- The picture shows only while the Connection page is open (`MODE 4` from
  [zt_keyd](https://github.com/nextradeveloper/smart-auto-ios/blob/main/docs/dash-button-compatibility.md),
  which is needed). On any other page, or without zt_keyd, it is hidden.
- It covers y 66–589 of the 1280 × 720 screen, the area the stock Launcher leaves for projection.
  `area=` in `/etc/carplay368.conf` changes that.
- The Launcher is not changed, restarted or loaded into.
- The owner's MFi accessory identity is needed and is not in this repository. The app copies it from
  the phone to `/data/carplay368/mfi`, readable only by root. Anyone who can open the dash's telnet
  can read it, so the bike's Wi-Fi password protects it. `remove` deletes it.

## Install and remove

`install/carplay368_setup.sh` in a folder with the payload's files, on the dash:

```
check            is everything there that it needs? Changes nothing.
demo [seconds]   a moving test picture. Installs nothing.
scan             phones in Bluetooth range
use <address>    the phone to use, from the last scan
install          needs the two above, and mfi/certificate.p7b and mfi/key.pem (PKCS#8)
status
remove           deletes everything it added
```

It adds `/usr/bin/{rx368,worker368,mdnsd368}`, `/etc/init.d/S98carplay368`, `/etc/carplay368.conf`
and `/data/carplay368`, and changes no other file.

## Build

ARM64 Alpine 3.21 with `build-base openssl-dev openssl-libs-static libsodium-dev libsodium-static
libplist-dev libplist-static`:

```
git clone https://github.com/apple-oss-distributions/mDNSResponder /tmp/mdns
ARM_CC=gcc ARM_STRIP=strip ARM_AR=ar bash src/receiver/bonjour/build.sh /tmp/mdns
mkdir -p build && cp -r src/receiver/build/bonjour build/
make -C src/rx368 OUT=$PWD/build
```

`worker368` is linked against the dash's own C library, from the owner's backup of the dash:

```
make -C src/rx368 OUT=$PWD/build DASH_LIB=/path/to/dash/lib worker368
tools/build_payload.py <folder with rx368, worker368, mdnsd368> payload/<next number>
```

(`mdnsd368` is `build/bonjour/mdnsd`.)

Never change a payload folder that is out: apps in use check its sums.

## What was checked

On an ARM64 virtual machine:

- `tests/test_rx368.py`: `rx368` against stand-ins for the display, the decoder, the Bluetooth chip,
  the hotspot and zt_keyd. The layer's settings, taking it off after a crash or a hang, search,
  choosing a phone, that nothing is sent before the page is open, and that it then calls the phone.
  The stand-in for the phone does not answer: a session is not covered.
- Upstream's own unit tests, on the files as they are here.
- `tests/test_setup368.sh`: install, a damaged file, a program that does not start, remove.
- `tests/test_dash368.c`: the page and the keys.
- `worker368` with the 368G's own C library and decoder libraries: loads, and registers the H.264
  decoder. There was no video engine to decode with.

Only a bike can show: whether the Bluetooth chip answers on `/dev/ttyS1`, the picture and its
colours, pairing and a session with an iPhone, sound staying on the phone, and the joystick's
directions. The app checks the first two before it installs anything.
