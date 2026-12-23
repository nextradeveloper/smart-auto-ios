#!/bin/sh
# Try, install or remove the rear camera while a turn signal is on, on the cluster:
# zt_cam (says when) and zt_dvr.so (draws a box in mid-screen, mirrored), see zt_cam.c, zt_dvr.c.
#
#   sh ztcam_setup.sh try       show the rear camera for 8 s from /tmp (memory); installs nothing.
#                               The dash's camera program, DVR, is started again with zt_dvr.so,
#                               and once more as it was at the end, whatever happens in between.
#   sh ztcam_setup.sh install   needs the files and md5.txt in $SRC, and zt_keyd running
#   sh ztcam_setup.sh status    what is installed, and what it has done until now
#   sh ztcam_setup.sh remove
#
# install adds /usr/bin/zt_cam, /usr/lib/zt_dvr.so and /etc/init.d/S98ztcam, and puts
# "LD_PRELOAD=/usr/lib/zt_dvr.so " in front of the one line of /etc/start_dvr.sh that starts DVR.
# If the library is missing the loader skips it and DVR starts as before. remove takes all of
# that away again. DVR stops recording for the few seconds it takes to start; its recordings are
# not touched. The last line is "OK <command>" or "FAIL <reason>".
BIN=/usr/bin/zt_cam
INIT=/etc/init.d/S98ztcam
LIB=/usr/lib/zt_dvr.so
START=/etc/start_dvr.sh
SRC=${ZT_SRC:-/tmp/ztcam}
DVR=/tmp/DVR_Server
LINE='FRAMEBUFFER=/dev/fb0 DVR &'

fail() { echo "FAIL $*"; exit 1; }
md5() { md5sum < "$1" | cut -d' ' -f1; }
stop_daemon() {   # asked to end, zt_cam closes the box first
    for p in $(pidof zt_cam); do kill $p; done
    for _ in 1 2 3 4 5; do pidof zt_cam > /dev/null || return 0; sleep 1; done
    for p in $(pidof zt_cam); do kill -9 $p; done
}
runs() { "$1" > /dev/null 2>&1; [ $? -eq 2 ]; }   # no command: says how to use it
camera() { [ -S $DVR ] && pidof DVR > /dev/null || fail "nocamera"; }

hooked() { grep -q "^LD_PRELOAD=$LIB $LINE" $START 2> /dev/null; }
hookable() { hooked || [ "$(grep -c "^$LINE" $START 2> /dev/null)" = 1 ] || fail "startscript"; }
rewrite() {   # sed expression: the start script changed in one step, same mode
    rm -f $START.zt
    cp -p $START $START.zt && sed "$1" $START > $START.zt && [ -s $START.zt ] && mv -f $START.zt $START && return 0
    rm -f $START.zt
    return 1
}
hook() { hooked || rewrite "s|^$LINE|LD_PRELOAD=$LIB &|"; }
unhook() { ! hooked || rewrite "s|^LD_PRELOAD=$LIB ||"; }

close_box() {   # one that DVR may have left on the screen when it was stopped
    for b in $SRC/zt_cam $BIN; do
        [ -x $b ] && { $b close > /dev/null 2>&1; return; }
    done
}
# Starts DVR again as $START does, $1 (or nothing) loaded into it. True when it answers.
restart_dvr() {
    for p in $(pidof DVR); do kill $p; done
    for _ in 1 2 3; do pidof DVR > /dev/null || break; sleep 1; done
    for p in $(pidof DVR); do kill -9 $p; done
    close_box
    rm -f $DVR
    sed -n '/^export /p' $START > /tmp/zt_dvr.env
    (
        trap '' HUP   # must outlive this script and its telnet session
        cd /
        . /tmp/zt_dvr.env
        [ -z "$1" ] || export LD_PRELOAD="$1"
        FRAMEBUFFER=/dev/fb0 exec DVR
    ) > /dev/null 2>&1 < /dev/null &
    n=0
    while [ $n -lt 20 ]; do
        sleep 1
        [ -S $DVR ] && pidof DVR > /dev/null && { rm -f /tmp/zt_dvr.env; return 0; }
        n=$((n + 1))
    done
    rm -f /tmp/zt_dvr.env
    return 1
}
loaded() {   # library, zt_cam: the library is in the DVR that has the cameras
    p=$($2 ready 2> /dev/null) && [ -n "$p" ] && grep -q "$1" /proc/$p/maps 2> /dev/null
}
restore() {
    trap - EXIT
    trap '' HUP INT TERM
    stop_daemon
    if hooked; then restart_dvr $LIB; else restart_dvr ""; fi || echo "DVR did not answer after the try"
    [ ! -x $INIT ] || $INIT start
}

# ---- for the report ----
files() {
    for f in $BIN $LIB $INIT; do if [ -e $f ]; then echo "$(md5 $f) $f"; else echo "none $f"; fi; done
    if hooked; then echo "startscript yes"; else echo "startscript no"; fi
    if loaded $LIB $BIN; then echo "loaded yes"; else echo "loaded no"; fi
    echo "running $(pidof zt_cam || echo no)"
    [ ! -x $BIN ] || $BIN state 2>&1
}
layers() { echo "== layers $1"; cat /sys/class/disp/disp/attr/sys 2>&1; }
program() {
    echo "== camera program $1"
    for p in $(pidof DVR); do
        echo "pid $p, ticks $(cut -d' ' -f14,15 /proc/$p/stat), up $(cut -d' ' -f1 /proc/uptime), load $(cat /proc/loadavg)"
        ls -l /proc/$p/fd 2> /dev/null | grep -o '/dev/[a-z].*' | sort | uniq -c
    done
}

case "$1" in
try)
    for f in zt_cam zt_dvr.so; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    chmod 755 $SRC/zt_cam
    echo "== system"
    uname -r
    md5sum /usr/bin/Launcher /usr/bin/DVR $START 2>&1
    ls -l /dev/disp /dev/g2d /dev/ion /dev/cedar_dev /dev/video* /tmp 2>&1
    echo "== installed"
    files
    program before
    camera
    runs $SRC/zt_cam || fail "zt_cam does not run on this cluster"
    hookable
    layers before
    stop_daemon
    trap restore EXIT
    trap 'exit 1' HUP INT TERM
    restart_dvr $SRC/zt_dvr.so || fail "nostart"
    loaded $SRC/zt_dvr.so $SRC/zt_cam || { for p in $(pidof DVR); do awk '/\.so/ { print $6 }' /proc/$p/maps; done | sort | uniq -c; fail "nohook"; }
    $SRC/zt_cam show 8 > $SRC/log 2>&1 &
    show=$!
    n=0
    while [ $n -lt 25 ] && kill -0 $show 2> /dev/null && ! grep -q '^picture' $SRC/log; do sleep 1; n=$((n + 1)); done
    program during; layers during; sleep 4; program during; layers during
    wait $show; code=$?
    layers after
    echo "== zt_cam $code"
    cat $SRC/log
    rm -f $SRC/log
    echo "== kernel"
    dmesg 2> /dev/null | grep -i 'iommu\|\[DISP\]\|DVR\|ion' | tail -n 20
    loaded $SRC/zt_dvr.so $SRC/zt_cam || fail "ended"
    case $code in
        0) ;;
        4) fail "nopicture" ;;
        5) fail "nodraw" ;;
        *) fail "nohook" ;;
    esac
    restore
    echo "OK try"
    ;;

install)
    for f in zt_cam zt_dvr.so S98ztcam md5.txt; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    for f in zt_cam zt_dvr.so S98ztcam; do
        [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
    done
    camera
    pidof zt_keyd > /dev/null || fail "nokeyd"
    hookable
    stop_daemon
    undo() {
        unhook
        [ -z "$1" ] || restart_dvr ""
        rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new; sync
    }
    cp $SRC/zt_cam $BIN.new && chmod 755 $BIN.new && runs $BIN.new && mv -f $BIN.new $BIN || { undo; fail "cannot install $BIN"; }
    cp $SRC/zt_dvr.so $LIB.new && chmod 755 $LIB.new && [ "$(md5 $LIB.new)" = "$(md5 $SRC/zt_dvr.so)" ] &&
        mv -f $LIB.new $LIB || { undo; fail "cannot install $LIB"; }
    cp $SRC/S98ztcam $INIT.new && chmod 755 $INIT.new && mv -f $INIT.new $INIT || { undo; fail "cannot write $INIT"; }
    hook && hooked || { undo; fail "cannot change $START"; }
    sync
    trap '' HUP INT TERM   # to the end: DVR is not left stopped
    restart_dvr $LIB && loaded $LIB $BIN || { undo again; fail "the camera program does not run with $LIB, nothing left installed"; }
    $INIT start
    sleep 2
    pidof zt_cam > /dev/null && loaded $LIB $BIN || { stop_daemon; undo again; fail "zt_cam did not start, nothing left installed"; }
    rm -rf $SRC
    echo "OK install"
    ;;

status)
    echo "== installed"
    files
    program now
    layers now
    echo "OK status"
    ;;

remove)
    stop_daemon
    close_box
    unhook
    rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new
    sync
    # DVR may go on with the library until the next start: it does nothing without zt_cam
    [ -e $BIN ] || [ -e $LIB ] || [ -e $INIT ] || hooked && fail "could not remove everything"
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 try|install|status|remove"
    exit 2
    ;;
esac
