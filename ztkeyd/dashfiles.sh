#!/bin/sh
# Smart Auto: the files a ZONTES dash is made of, for making other models work. Read-only: nothing
# on the dash is changed; what is put together lies in /tmp, which is memory, for a moment.
#   list             F <size> <path>, then B <md5> for each 4 MiB of it; S <size> <path> for a small
#                    one; END when that was all
#   block <path> <n> its n-th 4 MiB, packed: M <md5 of the packed bytes>, then they in base64
#   small            the small ones as one .tgz, in the same form
# Never the rider's own: nothing of /data or of the memory card, no Wi-Fi settings.
D=/tmp/smartauto-files
MB=1048576
SMALL=131072

# The dash's own programs, theme, start-up scripts and drivers, and the libraries its programs use.
names() {
    for f in /usr/bin/Launcher /usr/bin/DVR /usr/bin/JCE_* /usr/bin/CameraUI /usr/bin/MediaUI \
        /usr/bin/MCU.bin /etc/MCU.bin /animation.fex /usr/bin/animation.fex /etc/inittab /etc/init.d/* /etc/*.sh \
        /etc/os-release /etc/version /etc/jceConfig.ini /etc/switchShow /usr/lib/libvdecoder.so /usr/lib/libVE.so \
        /usr/lib/libMemAdapter.so /usr/lib/libaw*.so /usr/lib/libcdc_base.so /usr/lib/libEC*.so /lib/modules/*/*.ko \
        /lib/libc.so.6 /lib/libpthread.so.0 /lib/ld-linux-aarch64.so.1; do
        [ -f "$f" ] && readlink -f "$f"
    done
    for p in $(pidof Launcher DVR JCE_ECMS JCE_ECUI); do
        sed -n 's|^[^/]* \(/[^ ]*\)$|\1|p' /proc/$p/maps
    done
}

# Only from the system's folders, and none that can hold a password, whatever a program has open.
allowed() {
    grep -E '^/(usr|lib|etc|animation\.fex)' | grep -E '^[A-Za-z0-9._+/-]+$' |
        grep -v -i -E 'hostapd|wpa|passwd|shadow|random-seed|dhcp|\.conf$|/ssl/|/usr/bin/(zt_|rx368|worker368|mdnsd368)'
}

files() { names | allowed | sort -u; }

size() {
    case "$1" in
    /dev/*) echo $(($(cat /sys/class/block/${1#/dev/}/size) * 512)) ;;
    *) ls -lnL "$1" | awk '{print $5}' ;;
    esac
}

# The partition with the kernel, as the kernel was told its name.
kernel() {
    p=$(sed -n 's/.*partitions=\([^ ]*\).*/\1/p' /proc/cmdline | tr ':' '\n' | sed -n 's/^boot@//p')
    [ -n "$p" ] && [ -b "/dev/$p" ] && echo "/dev/$p"
}

block() { dd if="$1" bs=$MB skip=$(($2 * 4)) count=4 2>/dev/null; }

whole() {
    echo "F $1 $2"
    i=0
    while [ $((i * 4 * MB)) -lt "$1" ]; do
        echo "B $(block "$2" $i | md5sum | cut -d' ' -f1)"
        i=$((i + 1))
    done
}

packed() { echo "M $(md5sum < "$1" | cut -d' ' -f1)"; base64 "$1"; rm -f "$1"; }

mkdir -p $D || exit 1
case "$1" in
list)
    files > $D/files
    : > $D/small
    while read -r f; do
        [ -f "$f" ] || continue
        n=$(size "$f")
        if [ "$n" -lt $SMALL ]; then echo "$f" >> $D/small; echo "S $n $f"; else whole "$n" "$f"; fi
    done < $D/files
    k=$(kernel) && whole "$(size "$k")" "$k"
    echo END
    ;;
block)
    { [ "$2" = "$(kernel)" ] || grep -qxF "$2" $D/files; } || { echo "not one of them"; exit 1; }
    block "$2" "$3" | gzip -c > $D/block.gz && packed $D/block.gz
    ;;
small)
    [ -s $D/small ] || exit 1
    (cd / && tar -cf - $(sed 's|^/||' $D/small) 2>/dev/null) | gzip -c > $D/small.tgz
    packed $D/small.tgz
    ;;
*) echo "usage: sh $0 list|block <path> <n>|small"; exit 2 ;;
esac
