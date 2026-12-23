# What rx368 relies on in the 368G

Read from the owner's own backup of a 368G (no file of it is in this repository). Allwinner
sun50iw9p1, ARM64, glibc 2.25, Qt 5.12.5 on `eglfs`.

## Display: `/dev/disp`

- From `HwDisplay::aut_hwd_layer_set_src` in `/usr/lib/libsdk_disp.so`: ioctl `0x49` sets and `0x4a`
  reads a layer's configuration, `0xe0` bytes, with the picture as a dma-buf. The layout is
  `struct disp_layer` in [disp368.h](../src/rx368/disp368.h).
- Channels 0 and 1 are video channels. `rx368` takes one with no layer on, and a zorder above every
  layer shown at that moment.

## Decoder: `/usr/lib/libvdecoder.so`, `libawh264.so`, `libMemAdapter.so`

- `libvdecoder.so` was shipped with its debug information. `tools/dwarf_structs.py` prints
  `VideoPicture`, `VConfig`, `VideoStreamInfo` and the memory operations from it; they match
  [c703_cedar_vendor.h](../src/receiver/include/c703_cedar_vendor.h), written upstream for the 703T.
- H.264 is codec `0x115`: `libawh264.so` registers itself with that number.
- The output is NV21 in ION memory; its dma-buf goes to the display with no copy.

## Launcher

- `UIECView::Drawbg` fills y 0–64 and y 590–719 around the projected picture, so y 65–589 is free.
- The page comes from the motor controller (`MODE 4` is Connection) and is read by zt_keyd.

## Bluetooth and Wi-Fi

- One AIC8800D80 chip, as on the 703T. The device tree enables `ttyS1` with CTS and RTS, which is
  where the 703T's chip is. **That it answers there on a 368G is not confirmed**; `check` asks it.
- `ttyS0` is the console, `ttyS2` the motor controller, `ttyS3` the headset module.
- The hotspot is `hostapd` with `/tmp/hostapd.conf` on `wlan0`, 192.168.3.1.
