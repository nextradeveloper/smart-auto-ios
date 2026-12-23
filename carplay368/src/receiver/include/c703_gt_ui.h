/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_UI_H
#define C703_GT_UI_H

#include "c703_view.h"

/* UIECView projection background begins at y=65. Keep the even-sized stream
 * above the native shortcut menu at y=563. */
#define C703_GT_CONTENT ((struct c703_rect){0, 66, 1280, 496})
/* Left inset of the projection area, below the native top indicators. */
#define C703_GT_QR_LABEL ((struct c703_rect){24, 82, 340, 42})

#endif
