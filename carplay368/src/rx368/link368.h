/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* What rx368 and its picture process (worker368) share besides upstream's decoder
 * protocol on descriptor 3. Descriptor 4 is a socket on which rx368 sends one byte
 * at a time: SHOW or HIDE. The picture starts hidden. SHOW holds for three seconds and
 * is said again every second, so that a picture never outlives a receiver that hangs. */
#ifndef LINK368_H
#define LINK368_H

enum { LINK_HIDE = 'H', LINK_SHOW = 'S', LINK_AGAIN_MS = 1000, LINK_HOLDS_MS = 3000 };

#define RUN_DIR "/tmp/carplay368-run"
/* The layer in use, "channel layer x y w h\n", kept while the layer may be on, so that
 * rx368 can switch it off if worker368 hangs or was killed. */
#define LAYER_FILE RUN_DIR "/layer"
/* The picture area on the screen, "x,y,w,h", handed to worker368. */
#define AREA_ENV "RX368_AREA"
/* If set, worker368 writes about each picture in the file it names (struct measure). */
#define MEASURE_ENV "RX368_MEASURE"
#define MEASURE_FILE RUN_DIR "/picture"

struct measure {
    int width, height, format, stride, rows, left, top, matrix, full_range;
    unsigned pictures, sum;             /* sum: of the picture as decoded (FNV-1a over Y, U, V) */
    unsigned decode_us, colours_us;     /* on average */
};

#endif
