#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# The test picture "rx368 demo" shows: colour bars, a frame round the edge (is any side
# cut off?) and a bar that moves (is it live?). Two seconds, ten pictures a second.
cd "$(dirname "$0")/../src/rx368" || exit 1
ffmpeg -loglevel error -y -f lavfi -i "smptebars=s=1280x524:r=10:d=2" -f lavfi -i "color=white:s=24x140:r=10:d=2" \
  -filter_complex "[0]drawbox=c=white:t=6[a];[a][1]overlay=x='40+mod(t*590,1180)':y=192:shortest=1,format=yuv420p" \
  -c:v libx264 -profile:v high -preset veryslow -crf 24 -bf 0 -g 10 -keyint_min 10 -sc_threshold 0 -slices 1 -refs 1 \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -color_range tv -x264-params "aud=0:sei=0" \
  -bsf:v filter_units=remove_types=6 -f h264 demo.h264
# every unit with the long start code, as CarPlay's pictures have
${PYTHON:-python3} - <<'PY'
import re
d = open('demo.h264', 'rb').read()
open('demo.h264', 'wb').write(b''.join(b'\0\0\0\1' + u.rstrip(b'\0') for u in re.split(b'\0\0\0?\1', d) if u))
PY
# its last picture as any decoder must give it: "rx368 probe" compares the dash's
ffmpeg -loglevel error -y -i demo.h264 -f rawvideo -pix_fmt yuv420p demo.yuv && ${PYTHON:-python3} - <<'PY'
size, h = 1280 * 524 * 3 // 2, 2166136261
d = open('demo.yuv', 'rb').read()
assert len(d) == 20 * size
for b in d[-size:]: h = (h ^ b) * 16777619 & 0xffffffff
open('demo_sum.h', 'w', newline='\n').write('/* SPDX-License-Identifier: AGPL-3.0-or-later */\n'
    '/* Written by tools/make_demo.sh: the FNV-1a sum of the last picture of demo.h264. */\n#define DEMO_SUM 0x%08xu\n' % h)
PY
rm -f demo.yuv
ls -l demo.h264
