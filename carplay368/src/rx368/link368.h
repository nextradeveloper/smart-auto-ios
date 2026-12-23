/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* What rx368 and its picture process (worker368) share besides upstream's decoder
 * protocol on descriptor 3. Descriptor 4 is a socket on which rx368 sends one byte
 * at a time: SHOW or HIDE. The picture starts hidden. */
#ifndef LINK368_H
#define LINK368_H

enum { LINK_HIDE = 'H', LINK_SHOW = 'S' };

/* The layer in use, "channel layer\n", kept while the layer may be on, so that
 * rx368 can switch it off if worker368 was killed. */
#define RUN_DIR "/tmp/carplay368-run"
#define LAYER_FILE RUN_DIR "/layer"
/* The picture area on the screen, "x,y,w,h", handed to worker368. */
#define AREA_ENV "RX368_AREA"

#endif
