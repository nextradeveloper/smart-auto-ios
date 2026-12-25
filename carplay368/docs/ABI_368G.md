# What rx368 relies on in the 368G

Read from the owner's own backup of a 368G and its kernel image (no file of them is in this
repository), and from the check of one bike on 2026-12-23. Allwinner sun50iw9p1, four Cortex-A53,
Linux 4.9.170, ARM64, glibc 2.25, Qt 5.12.5 on `eglfs`.

## Display: `/dev/disp`

- From `HwDisplay::aut_hwd_layer_set_src` in `/usr/lib/libsdk_disp.so`: ioctl `0x49` sets and `0x4a`
  reads a layer's configuration, `0xe0` bytes, with the picture as a dma-buf. The layout is
  `struct disp_layer` in [disp368.h](../src/rx368/disp368.h).
- Screen 0 has **one video channel, 0, and three UI channels, 1 to 3**, with four layers each. The
  Launcher draws the dashboard on 1.0 and puts a mirrored phone on 0.0. On the bike that was checked
  the dashboard had zorder 5, and nothing was on channels 2 and 3.
- A UI channel takes RGB only, formats 0 to `0x17`. YUV works on channel 0 alone.
- Reading a layer that does not exist answers 0 and writes nothing, so `disp_get` puts a mark in the
  struct first. Setting such a layer is not checked by the kernel, so it is never done.
- Setting answers 0 even if the kernel cannot use the memory; then it switches the layer off. So the
  layer is read back.
- A layer stays on after its program has died. So `worker368` writes down which one it uses
  (`/tmp/carplay368-run/layer`), and `rx368` can take it off.
- Layers are put together from the lowest zorder up. Of two with the same zorder, the lower channel
  is below.

### Why a UI channel

Channel 0 would take the decoder's picture as it is, but it belongs to the Launcher, which sets it
for a mirrored phone whenever it likes. Nobody uses channels 2 and 3. So CarPlay takes a UI channel
with no layer on, and looks twice a second whether that is still so.

Its zorder is one above the dashboard and never more. The box of the rear camera takes one above the
highest, so it stays on top. If another layer is right over the dashboard already, CarPlay takes the
dashboard's own zorder on its higher channel: over the dashboard, under that layer.

The words on the page ([guide368.h](../src/rx368/guide368.h)) take the same place until the first
picture is there. Only one of the two is ever on.

### Whether the Launcher mirrors a phone

Its layer 0.0 does not tell: on the bike it was on and fully opaque in the check of 2026-12-23, and
nothing says that a phone was mirrored at that moment. The page itself tells. `UIECView::Drawbg`
paints y 60–599 black (or white) around the QR code, and leaves it transparent when a phone is
connected, so that the video channel below shows through. So `rx368` reads the alpha of 32 pixels
of the Launcher's picture, `/dev/fb0`: 1280 × 1440, B, G, R, A, of which `yoffset` names the half
that is shown. In the dash's kernel, opening, mapping and closing it changes nothing
(`sunxi_fb_open`, `sunxi_fb_mmap`, `sunxi_fb_release`).

While the page is transparent there are no words. The log says `WORDS on`, `WORDS phone mirrored`,
or why there was no place for them.

In a report, the kernel's lines tell when the dash began to show a phone's own projection:
`cedar_ve: VE real_fre=…`, and within 50 ms `disp dma map fail!` twice. The first is any decoder
starting. The other two come from a program that sets a layer on both of the dash's screens before
it has a picture. `worker368` cannot cause them: it sets one screen, and stops when that fails.

The two reports of build 2 with an iPhone that did not come over have this 395 and 436 s after the
start of the dash, and the end of another one at 347 s. No decoder started after that, so the test
picture came before: a phone was projecting again and again while CarPlay was being connected.

### The screen of 1024 × 600

The Launcher `e2c80c3f`, which 368K and 368D have, draws on one layer of 1024 × 600 (`LAYER 1.0 … 1024x600`
in the reports of 21 checks). Its `UIECView::Drawbg` fills y 0–59 and y 480–599 on every way through, and
in between only when no phone is mirrored: with 1280 × 720 the same calls have 0–64 and 590–719. So the
area is y 60–479. The page's QR code is on white, x 355–669, y 64–378; the lines under it begin at y 441
and end at y 491. `rx368` tells the two screens apart by the width `/dev/fb0` gives.

The rear ABS graphic extends beyond the bar. In `UIECView::Icon_ec` its image starts at (164,11)
on 368G and (137,11) on 368K/D. The 67 × 80 and 54 × 72 images end at y 90 and 82. Build 6 requests
1280 × 496 and places the picture at y 94 on 368G. On 368K/D the picture is scaled to 1024 × 396
at y 84. The layer still begins at y 60. Per-pixel alpha leaves its first 24 rows transparent except
for a black rectangle at x 355–669, y 64–83, which conceals the exposed strip of the QR code.
The strip is prepared once per display buffer. A custom `area=` uses the exact rectangle supplied.

The five known Launchers of the ETC dash (368G ETC 2026, 368E ETC) are for 1280 × 720 as well, but paint
their bar at the bottom from y 600 on, and three of them the one at the top down to y 77. Down
both sides of the page are lamps: TCS, ABS and the camera at x 9–83, high beam and fog at x 1201–1271; the
gauges begin at y 581. The Launcher draws them over a mirrored phone, but CarPlay's layer is in front of the
Launcher's, so CarPlay goes to x 96–1183, y 76–579 and the iPhone is asked for 1088 × 504 (not yet seen on
a bike; 1280 × 524 at y 66 was). Only the cruise sign at 598,545 is still under it. `rx368` knows them by the joystick that zt_keyd tells of (`JOY`).

That a UI channel can make a picture smaller by itself was never seen, so `worker368` does it: every
sample is mixed from the four around its place, then turned into RGB as before.

### What it costs

Every picture is turned from YUV into RGB on one core, with NEON, by
[pixels368.c](../src/rx368/pixels368.c). LLVM's model of a Cortex-A53 (`llvm-mca`) gives about 190
cycles for 16 × 2 pixels, so 4 million for a picture of 1280 × 524: 4 ms at 1.0 GHz, 2.6 ms at
1.5 GHz. Waiting for memory comes on top; 1 MB is read and 2.7 MB written. **This is an estimate, not
a measurement.** The check prints what it takes on the dash: `PICTURE ok … colours <n> us`. An
iPhone sends at most 30 pictures a second, and none while nothing moves.

Measured on a 368G on 2026-12-24, over the 80 pictures of the test clip: 32 ms on average, 118 ms at
most, from handing a picture to `worker368` until it is on the screen (`video-stats`).

### Memory

From `/dev/ion`: `0xc0204900` new, `0xc0084902` as a dma-buf, `0xc0044901` free, as in
`libMemAdapter.so`. It is not cached, so the display sees what was written.

## Decoder: `/usr/lib/libvdecoder.so`, `libawh264.so`, `libMemAdapter.so`

- `libvdecoder.so` was shipped with its debug information. `tools/dwarf_structs.py` prints
  `VideoPicture`, `VConfig`, `VideoStreamInfo` and the memory operations from it; they match
  [c703_cedar_vendor.h](../src/receiver/include/c703_cedar_vendor.h), written upstream for the 703T.
- H.264 is codec `0x115`: `libawh264.so` registers itself with that number.
- It is asked for planar YUV 4:2:0, as upstream does on the 703T. NV21 and NV12 are taken too.
- Its memory is cached, and the video engine writes past the cache: it is flushed before it is read.
- `libawh264.so` gives a picture out only when the next one is there, unless `VConfig.commonConfigFlag`
  has bit 0 (`IS_MIRACAST_STREAM`). An iPhone sends no next one while nothing moves, so without that bit
  the newest picture stays inside. `worker368` sets it. Read in the library, not yet seen on a bike;
  `held` in `video-stats` says how many pictures it keeps, and while it keeps one `rx368` asks the
  iPhone for a whole picture, which brings it out.

## Launcher

- `UIECView::Drawbg` fills y 0–64 and y 590–719 around the projected picture, so y 65–589 is free.
- The page comes from the motor controller (`MODE 4` is Connection) and is read by zt_keyd.

## Bluetooth and Wi-Fi

- One AIC8800D80 chip, as on the 703T, on `ttyS1` with CTS and RTS. On the bike that was checked it
  answers there (HCI 13, maker 2875). No other program of the dash has that port open.
- `ttyS0` is the console, `ttyS2` the motor controller, `ttyS3` the headset module.
- The hotspot is `hostapd` with `/tmp/hostapd.conf` on `wlan0`, 192.168.3.1, and answers in
  `/run/hostapd`.
