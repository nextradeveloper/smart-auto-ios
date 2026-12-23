/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_PROJECTION_H
#define C703_PROJECTION_H

#include "c703_wireless.h"

/* Run in the receiver process. Supply the sealed writable frame descriptor
 * and one cancellation descriptor for the lifetime of the selected theme.
 * Takes no descriptor ownership. Uses the existing session's screen buffer
 * or allocates one when it is omitted. On return the renderer sees no frame. */
int c703_projection_run(const c703_wireless_config *, int frame_fd, int stop_fd);

/* Same rendering and cancellation lifecycle, with the trusted local RFCOMM
 * stream accepted by c703_wireless_run_rfcomm instead of a USB controller. */
int c703_projection_run_rfcomm(const c703_wireless_config *, int stream_fd, int frame_fd, int stop_fd);

/* Same lifecycle with the on-board Bluetooth controller on a verified H4
 * tty. The controller and tty are owned by the caller. */
int c703_projection_run_h4(const c703_wireless_config *, int tty_fd, int frame_fd, int stop_fd);

/* Use an authorized MFi v3 P-256 signing handle and PKCS#7 certificate from
 * the caller. Both must remain available through return. No I2C fd is used.
 * config->session.mfi must be unset. */
int c703_projection_run_h4_signer(const c703_wireless_config *, int tty_fd,
                                  struct evp_pkey_st *, const uint8_t *certificate, size_t certificate_size,
                                  int frame_fd, int stop_fd);

/* Bind the authorized board coprocessor to both stages of H4 projection.
 * config->session.mfi must be unset. Run on the receiver worker with the
 * verified, exclusive auth bus fd and its provisioned 7-bit address. */
int c703_projection_run_h4_mfi(const c703_wireless_config *, int tty_fd, int auth_fd,
                               unsigned auth_address, int frame_fd, int stop_fd);

#endif
