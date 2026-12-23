#!/bin/sh
# Try, install or remove zt_cam (rear camera while a turn signal is on) on the cluster.
#
#   sh ztcam_setup.sh try       show the rear camera for 8 s from /tmp (memory); installs
#                               nothing. Also prints the display layers before, during and
#                               after, to learn where the picture lies.
#   sh ztcam_setup.sh install   needs zt_cam + S98ztcam + md5.txt in $SRC, and zt_keyd running
#   sh ztcam_setup.sh status
#   sh ztcam_setup.sh remove
#
# Everything install adds: /usr/bin/zt_cam and /etc/init.d/S98ztcam. It changes no
# file that was there before; remove deletes exactly those two. zt_cam only asks the
# dash's own camera program to show or hide the picture: it never touches the
# recordings. The last line is "OK <command>" or "FAIL <reason>".
BIN=/usr/bin/zt_cam
INIT=/etc/init.d/S98ztcam
SRC=${ZT_SRC:-/tmp/ztcam}
DVR=/tmp/DVR_Server

fail() { echo "FAIL $*"; exit 1; }
md5() { md5sum < "$1" | cut -d' ' -f1; }
stop_daemon() {   # asked to end, zt_cam hides the picture first
    for p in $(pidof zt_cam); do kill $p; done
    for _ in 1 2 3 4 5; do pidof zt_cam > /dev/null || return 0; sleep 1; done
    for p in $(pidof zt_cam); do kill -9 $p; done
}
runs() { "$1" > /dev/null 2>&1; [ $? -eq 2 ]; }   # no command: says how to use it
camera() { [ -S $DVR ] || fail "nocamera"; }
layers() { echo "== layers $1"; cat /sys/class/disp/disp/attr/sys 2>&1; }

case "$1" in
try)
    [ -s $SRC/zt_cam ] || fail "$SRC/zt_cam missing"
    echo "== system"
    md5sum /usr/bin/Launcher /usr/bin/DVR 2>&1
    ls -l /dev/disp /dev/g2d /dev/ion /dev/video* /tmp 2>&1
    camera
    chmod 755 $SRC/zt_cam
    runs $SRC/zt_cam || fail "zt_cam does not run on this cluster"
    layers before
    $SRC/zt_cam show rear 8 > $SRC/log 2>&1 &
    show=$!
    sleep 2; layers during; sleep 3; layers during
    wait $show; code=$?
    layers after
    echo "== zt_cam"
    # DVR answers every request: keep each different line once
    sort $SRC/log | uniq -c
    rm -f $SRC/log
    [ $code -eq 0 ] || fail "noanswer"
    echo "OK try"
    ;;

install)
    for f in zt_cam S98ztcam md5.txt; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    for f in zt_cam S98ztcam; do
        [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
    done
    camera
    pidof zt_keyd > /dev/null || fail "nokeyd"
    stop_daemon
    cp $SRC/zt_cam $BIN.new && chmod 755 $BIN.new && runs $BIN.new && mv -f $BIN.new $BIN || {
        rm -f $BIN $BIN.new $INIT; sync; fail "cannot install $BIN"; }
    cp $SRC/S98ztcam $INIT.new && chmod 755 $INIT.new && mv -f $INIT.new $INIT || {
        rm -f $BIN $INIT $INIT.new; sync; fail "cannot write $INIT"; }
    sync
    $INIT start
    sleep 2
    if ! pidof zt_cam > /dev/null; then
        rm -f $BIN $INIT; sync
        fail "zt_cam did not start, nothing left installed"
    fi
    rm -rf $SRC
    echo "OK install"
    ;;

status)
    if [ -e $BIN ]; then echo "binary $(md5 $BIN)"; else echo "binary none"; fi
    if [ -e $INIT ]; then echo "init $(md5 $INIT)"; else echo "init none"; fi
    echo "running $(pidof zt_cam || echo no)"
    [ -S $DVR ] && echo "camera yes" || echo "camera no"
    echo "OK status"
    ;;

remove)
    stop_daemon
    rm -f $BIN $BIN.new $INIT $INIT.new
    sync
    [ -e $BIN ] || [ -e $INIT ] && fail "could not remove $BIN / $INIT"
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 try|install|status|remove"
    exit 2
    ;;
esac
