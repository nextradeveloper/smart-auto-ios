# carplay368: wireless CarPlay on the ZONTES 368G dash

A port of [evoking6/zontes-carplay](https://github.com/evoking6/zontes-carplay) (made for the 703T)
to the 368G. A program on the dash talks to the iPhone over Bluetooth and the dash's own Wi-Fi,
decodes the picture with the dash's decoder, turns it into RGB, and shows it in a display layer of
its own over the Connection page. The iPhone needs no app running for this.

**An iPhone's CarPlay was on a 368G for the first time on 2026-12-24, with build 3.** Three things
went wrong on the way: it began again and again with an iPhone whose name was not in English letters,
the picture was black until CarPlay was opened once more, and MOD did nothing. Build 4 is made from
those reports. Build 5 asks the display only while the camera box does not (`disp368.c`, "one at a
time"): together they could switch each other's layer off, and the dashboard's. It has only run in the
test machine.
[What was checked, and what was not](#what-was-checked).

**License:** AGPL-3.0, see [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md). The Smart Auto app brings
one build, a folder of [payload/](payload/), and installs it on the dash when the owner asks for that.

## Programs

| Program | What it does |
|---|---|
| `rx368` | Bluetooth, pairing, iAP2, AirPlay, the page, the words on it, and the handlebar keys. Static. |
| `worker368` | The decoder and the screen, in a process of its own: if it hangs or dies, it is ended and its layer taken off. Uses the dash's own libraries. |
| `mdnsd368` | Apple's mDNSResponder, for finding the receiver on the Wi-Fi. Static. |

- The picture shows only while the Connection page is open (`MODE 4` from
  [zt_keyd](https://github.com/nextradeveloper/smart-auto-ios/blob/main/docs/dash-button-compatibility.md),
  which is needed). On any other page, or without zt_keyd, it is hidden.
- Nobody chooses an iPhone. With none paired, the dash looks for one whose Bluetooth settings are open
  while the Connection page is; its owner agrees to pair on the iPhone. From then on the dash calls it
  by itself as soon as the key is on, whatever page is open, and CarPlay is there when the page is.
- Until CarPlay is there, the page says what to do next, in the rider's language. The words are seven
  small pictures that the app draws and sends (`/data/carplay368/guide`, see
  [guide368.h](src/rx368/guide368.h)); without them the page stays as it is. While the dash itself
  mirrors a phone there, they stay away
  ([how that is told](docs/ABI_368G.md#whether-the-launcher-mirrors-a-phone)).
- The keys, while the page is open: MOD next (held: previous), SET or OK select, BACK back (held:
  home), OK held back. SET held is the dash's own menu. A bike without OK and BACK goes back with SET
  pressed twice; `rx368` takes that away once it hears one of the two (`/data/carplay368/buttons`).
  `key=<key> <SHORT|LONG|DOUBLE> <action>` in `/etc/carplay368.conf` changes them; a key with an
  action for two presses answers a single one 350 ms later.
- It covers y 66–589 of the 1280 × 720 screen, the area the stock Launcher leaves for projection.
  `area=` in `/etc/carplay368.conf` changes that.
- It takes a UI channel of the display that nobody uses, right over the dashboard. Whatever else is
  shown, such as the box of the rear camera, stays on top. [Why, and what it costs](docs/ABI_368G.md#why-a-ui-channel).
- The Launcher is not changed, restarted or loaded into.
- An MFi accessory identity is needed; there is none in this folder. The app sends the one it has
  to `/data/carplay368/mfi`, readable only by root. Anyone who can open the dash's telnet can read
  it, so the bike's Wi-Fi password protects it. `remove` deletes it.

## Install and remove

`install/carplay368_setup.sh` in a folder with the payload's files, on the dash:

```
check            is everything there that it needs? Installs nothing.
demo [seconds]   a moving test picture. Installs nothing.
install          needs check, and mfi/certificate.p7b and mfi/key.pem (PKCS#8); takes guide368.gz
                 and carplay368.conf if they are there. Again with newer files is an update, and
                 keeps the pairing
settings         takes a new carplay368.conf; CarPlay is away for a moment, and one that rx368 does
                 not accept is taken back
forget           the iPhone it is paired with, so that it looks for another one
status
remove           deletes everything it added
```

It adds `/usr/bin/{rx368,worker368,mdnsd368}`, `/etc/init.d/S98carplay368`, `/etc/carplay368.conf`
and `/data/carplay368`, and changes no other file. An empty `/tmp/zt_disp.lock` stays until the
bike is switched off: the camera box may be using it.

## Build

ARM64 Alpine 3.21 with `bash git python3 build-base openssl-dev openssl-libs-static libsodium-dev
libsodium-static libplist-dev libplist-static`. `worker368` is linked against the dash's own C
library, from the owner's backup of the dash:

```
git clone https://github.com/apple-oss-distributions/mDNSResponder /tmp/mdns
ARM_CC=gcc ARM_STRIP=strip ARM_AR=ar bash src/receiver/bonjour/build.sh /tmp/mdns
mkdir -p build && cp -r src/receiver/build/bonjour build/
make -C src/rx368 OUT=$PWD/build
make -C src/rx368 OUT=$PWD/build DASH_LIB=/path/to/dash/lib $PWD/build/worker368
cp build/bonjour/mdnsd build/mdnsd368
tools/build_payload.py build payload/<next number>
```

Never change a payload folder that is out. The app that brings a new one names its number twice: in
`project.yml` and as `DashCarPlay.build`.

## What was checked

On an ARM64 virtual machine, with the files of `payload/5`, the dash's own C library, and stand-ins
for its hardware: a kernel module with the display's rules as read from the dash's kernel, a decoder
with the interface of the dash's, a Bluetooth chip on a serial port, and a test phone that does the
real protocols from Bluetooth pairing to the screen session, with an identity made for the test.

- `tests/test_install368.py`: what the app does from the check to the removal, over telnet, with
  sessions of two phones, an update, also from `payload/2`, and the key turned off and on. Nothing is
  left afterwards.
- `tests/test_session368.py`: whole sessions, the picture compared pixel by pixel, the keys, several
  phones at once, a phone that is slow, leaves, comes back, forgets or refuses, a program that crashes
  or hangs, the words on the page, the camera box on top.
- `tests/test_picture368.py`: the place on the display, other layers coming and going, the check.
- `tests/test_rx368.py`: the check, the identity, the settings, starting and ending.
- `tests/test_setup368.sh`: the script with damaged or missing files and a program that does not start.
- `tests/test_pixels368.c`, `tests/test_dash368.c`: the colours against the standards; page and keys.
- Upstream's own unit tests, on the files as they are here.

Run them one after the other: they share one dash, and the script stops `rx368` by its name.

`worker368` also loads the 368G's own decoder libraries there and registers the H.264 decoder. There
was no video engine to decode with, and BusyBox 1.35 stood in for the dash's 1.29.

**Only a bike can show** what is still open, in the order the rider meets it: whether an
iPhone stays connected for a whole ride, that the picture is never black, the keys, the sound staying on
the phone, which joystick way is which, and what the dash itself does with the same keys. The real
decoder and its colours were seen on 2026-12-24.
