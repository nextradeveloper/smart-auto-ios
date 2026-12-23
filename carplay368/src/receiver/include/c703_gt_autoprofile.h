/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_AUTOPROFILE_H
#define C703_GT_AUTOPROFILE_H

/* Create or replace the private profile after explicit handset selection.
 * The caller owns the configured, exclusive H4 UART and the operator's stdin
 * and stdout. Returns 0 on success, or 1 after a diagnostic on stderr. */
int c703_gt_autoprofile(const char *output, int uart_fd);

#endif
