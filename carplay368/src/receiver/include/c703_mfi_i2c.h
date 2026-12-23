/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_MFI_I2C_H
#define C703_MFI_I2C_H

#include "c703_mfi_v3.h"

/* One complete read or write followed by STOP. Return zero on success,
 * -EAGAIN for a transient NACK, or another error to stop. */
typedef int (*c703_mfi_i2c_transfer)(void *context, const uint8_t *output, size_t output_size,
                                     uint8_t *input, size_t input_size);

typedef struct {
    c703_mfi_identity identity;
    c703_mfi_i2c_transfer transfer;
    void *context;
    uint8_t *certificate;
    int fd;
} c703_mfi_i2c;

/* Initialize a zeroed instance on a worker thread. Keep the addressed
 * device exclusive and serialize access until close. Instances cannot move. */
int c703_mfi_i2c_open(c703_mfi_i2c *, c703_mfi_i2c_transfer, void *context);

/* Linux adapter for the caller's already-open, verified authentication bus.
 * The caller retains the fd. Only the supplied 7-bit address is selected. */
int c703_mfi_i2c_open_fd(c703_mfi_i2c *, int fd, unsigned address);
void c703_mfi_i2c_close(c703_mfi_i2c *);

#endif
