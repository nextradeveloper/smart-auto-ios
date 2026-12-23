#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail

if [ "$#" -ne 1 ]; then
    printf 'Usage: %s /path/to/apple-mDNSResponder-checkout\n' "$0" >&2
    exit 2
fi

upstream=$1
revision=d4658af3f5f291311c6aee4210aa6d39bda82bbe
directory=$(cd -- "$(dirname -- "$0")" && pwd)
out="$directory/../build/bonjour"
mkdir -p -- "$out"
work=$(mktemp -d "$out/apple.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
git -C "$upstream" archive "$revision" | tar -x -C "$work"
patch -s -p1 -d "$work" < "$directory/apple-gt.patch"

client_objects=(
    objects/prod/dnssd_clientlib.c.so.o
    objects/prod/dnssd_clientstub.c.so.o
    objects/prod/dnssd_ipc.c.so.o
    objects/prod/dnssd_errstring.c.so.o
)
make -C "$work/mDNSPosix" os=linux tls=no \
    CC="${ARM_CC:-aarch64-linux-musl-gcc}" STRIP="${ARM_STRIP:-aarch64-linux-musl-strip}" \
    CFLAGS_OS='-D_GNU_SOURCE -DHAVE_IPV6=0 -DNOT_HAVE_SA_LEN -DUSES_NETLINK -DHAVE_LINUX -DTARGET_OS_LINUX -ftabstop=4 -Wno-expansion-to-defined' \
    CFLAGS='-O2 -DUNICAST_DISABLED -DPLATFORM_NO_RLIMIT -DNO_PID_FILE' LINKOPTS=-static \
    Daemon "${client_objects[@]}"
"${ARM_AR:-aarch64-linux-musl-ar}" rcs "$work/libdns_sd.a" "${client_objects[@]/#/$work/mDNSPosix/}"
mkdir -p -- "$out/include"
install -m 0755 -- "$work/mDNSPosix/build/prod/mdnsd" "$out/mdnsd"
install -m 0644 -- "$work/libdns_sd.a" "$out/libdns_sd.a"
install -m 0644 -- "$work/mDNSShared/dns_sd.h" "$out/include/dns_sd.h"
