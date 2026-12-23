/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GPU_PAINTER_H
#define C703_GPU_PAINTER_H
#include "c703_view.h"

/* One renderer on the Launcher's UI thread, reused across sessions. Its
 * three textures/program/VAO live with the OEM Qt context and process. */
void c703_gpu_painter_attach(struct c703_qt_view *, void *qt_library);
bool c703_gpu_painter_failed(void);
#endif
