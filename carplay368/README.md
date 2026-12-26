# carplay368: wireless CarPlay on the ZONTES 368G dash

A port of [evoking6/zontes-carplay](https://github.com/evoking6/zontes-carplay) (made for the 703T)
to the 368G. A program on the dash talks to the iPhone over Bluetooth and the dash's own Wi-Fi,
decodes the picture with the dash's decoder, turns it into RGB, and shows it in a display layer of
its own over the Connection page. The iPhone needs no app running for this.

**An iPhone's CarPlay was on a 368G for the first time on 2026-12-24, with build 3.** Three things
went wrong on the way: it began again and again with an iPhone whose name was not in English letters,
the picture was black until CarPlay was opened once more, and MOD did nothing. Build 4 is made from
those reports. Build 5 asks the display only while the camera box does not (`disp368.c`, "one at a
time"): together they could switch each other's layer off, and the dashboard's. Build 6 adds the 368K and
the 368D, whose screen is 1024 × 600, and calls an iPhone that hangs up again after one second in place
of up to four. Both have only run in the test machine: **CarPlay was not on a 368K or 368D yet.**
Build 7 is for pictures that came late: on the bikes one took 35 to 39 ms, and thirty a second leave 33.
It asks the decoder once for each picture, not twice, runs before the Launcher when the processors are
busy, and `video-stats` says where the time of a picture goes. It sets its layer with one request to the
display a picture, where 18 were made before, and learns what others show from the kernel's own list: the
kernel mixes up requests that two programs make at once. And an iPhone can call the dash to be paired.
What all this gives, only a bike can show.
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
- With no iPhone paired, and while the Connection page is open, the dash can be found as `ZONTES` and
  four characters, by iOS's list of accessories in an app (`showBluetoothAccessoryPicker`) too. The
  iPhone that chooses it calls, and the dash answers. It stays in that list for as long as the page is
  open: the chip is set up once, and listens for six seconds or more after each short search for an
  iPhone whose Bluetooth settings are open. An iPhone that lost the pairing can be chosen again there.
  The owner agrees to pair on the iPhone. From then on the dash calls it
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
- The 368G picture occupies y 94–589. On 368K and 368D it occupies y 84–479. Both leave the entire
  rear ABS indicator visible. The phone sends 1280 × 496 and `worker368` scales it to 1024 × 396 on
  the smaller screen. The ETC dash has lamps at both sides (ABS, TCS, high beam),
  so there it is x 96–1183, y 76–579, and the iPhone is asked for 1088 × 504. `area=` in `/etc/carplay368.conf` changes the place,
  and then the iPhone is asked for a picture of that size.
- Pair the helmet intercom with the iPhone. The dash requests only the display resource and declines
  audio streams. iOS chooses the audio output. Select the headset in the app's dash tab or iPhone
  Control Center if it changes. Audio routing still needs a ride with a real iPhone and headset.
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

On an ARM64 virtual machine, with the files of `payload/9`, the dash's own C library, and stand-ins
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
  This and the sessions also with `SMALL=1`, the screen of a 368K; the sessions with `ETC=1` too.
- `tests/test_rx368.py`: the check, the identity, the settings, starting and ending.
- `tests/test_setup368.sh`: the script with damaged or missing files and a program that does not start.
- `tests/test_pixels368.c`, `tests/test_dash368.c`, `tests/test_crew368.c`: the colours and the smaller picture against the
  standards; page and keys; the threads that share the work on a picture.
- Upstream's own unit tests, on the files as they are here.

Run them one after the other: they share one dash, and the script stops `rx368` by its name.

`worker368` also loads the 368G's own decoder libraries there and registers the H.264 decoder. There
was no video engine to decode with, and BusyBox 1.35 stood in for the dash's 1.29.

**Only a bike can show** what is still open, in the order the rider meets it: whether an
iPhone stays connected for a whole ride, that the picture is never black, the keys, the sound staying on
the phone, which joystick way is which, and what the dash itself does with the same keys. The real
decoder and its colours were seen on 2026-12-24.
