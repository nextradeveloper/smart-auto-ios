# SPDX-License-Identifier: AGPL-3.0-or-later
# rx368 is static (musl): build it in an ARM64 Alpine with openssl, libsodium and
# libplist static libraries. worker368 uses the dash's own libraries, so it is
# linked against the dash's glibc: DASH_LIB is a folder with the dash's libc.so.6,
# ld-linux-aarch64.so.1, libdl.so.2 and libpthread.so.0 (from your own backup).
R = ../receiver
OUT ?= ../../build
WARN = -std=gnu11 -Wall -Wextra -Werror -Wno-unused-result
MODULES = airplay ap_peer audio cedar_client classic clock discovery gt_discovery gt_pair gt_serial \
	gt_status h4 hci hid hid_queue iap2 info l2cap link mfi_sap mfi_v3 net radio receiver rfcomm rfcomm_radio rtsp \
	screen sdp services session setup usb_frames usb_hci wireless
OBJECTS = $(MODULES:%=$(OUT)/%.o)

all: $(OUT)/rx368
$(OUT)/%.o: $(R)/src/%.c $(wildcard $(R)/include/*.h)
	@mkdir -p $(OUT)
	$(CC) $(WARN) -O2 -I$(R)/include -c $< -o $@
$(OUT)/bonjour_client.o: $(R)/bonjour/client.c $(OUT)/bonjour/libdns_sd.a $(wildcard $(R)/include/*.h)
	$(CC) $(WARN) -O2 -I$(R)/include -I$(OUT)/bonjour/include -c $< -o $@
$(OUT)/rx368: rx368.c hotspot368.c dash368.c disp368.c guide368.c $(wildcard *.h $(R)/include/*.h) demo.h264 $(OBJECTS) $(OUT)/bonjour_client.o
	$(CC) $(WARN) -O2 -static -s -I$(R)/include -DDEMO_FILE='"demo.h264"' $(filter %.c %.o,$^) \
		$(OUT)/bonjour/libdns_sd.a -lplist-2.0 -lsodium -lcrypto -lpthread -o $@

$(OUT)/worker368: worker368.c crew368.c disp368.c pixels368.c $(wildcard *.h $(R)/include/*.h)
	@mkdir -p $(OUT)
	$(CC) $(WARN) -O2 -fno-stack-protector -mno-outline-atomics -U_FORTIFY_SOURCE -I$(R)/include -nostdlib -no-pie \
		-Wl,-z,defs -Wl,--dynamic-linker=/lib/ld-linux-aarch64.so.1 $(filter %.c,$^) -L$(DASH_LIB) \
		-Wl,-rpath-link,$(DASH_LIB) -l:libpthread.so.0 -l:libdl.so.2 -l:libc.so.6 -l:ld-linux-aarch64.so.1 -lgcc -s -o $@
clean:
	rm -rf $(OUT)
.PHONY: all clean
