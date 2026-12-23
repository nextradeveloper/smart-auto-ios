# SPDX-License-Identifier: GPL-2.0-only
# make [KERNEL=/lib/modules/.../build]; then: insmod dash368_kernel.ko
KERNEL ?= /lib/modules/$(shell uname -r)/build
obj-m := dash368_kernel.o
all:
	$(MAKE) -C $(KERNEL) M=$(CURDIR) modules
clean:
	$(MAKE) -C $(KERNEL) M=$(CURDIR) clean
