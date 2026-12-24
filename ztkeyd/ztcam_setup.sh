#!/bin/sh
# Install, show or remove the rear camera while a turn signal is on, on the cluster:
# zt_cam (says when) and zt_dvr.so (draws a box in mid-screen, mirrored), see zt_cam.c, zt_dvr.c.
#
#   sh ztcam_setup.sh install   needs the files and md5.txt in $SRC, and zt_keyd running. Installs,
#                               starts the dash's camera program, DVR, again with zt_dvr.so and shows
#                               the rear camera for 8 s. If a step fails, everything is as it was.
#   sh ztcam_setup.sh show      the 8 s again, of what is installed
#   sh ztcam_setup.sh status    what is installed, and what it has done until now
#   sh ztcam_setup.sh blind     adds the blind-spot warning (zt_blind, this dash's zt_blind.lic and md5.txt in
#                               $SRC) to an installed camera: tries it, shows each of its tabs once and leaves it on
#   sh ztcam_setup.sh noblind   takes only that away
#   sh ztcam_setup.sh remove    everything
#
# install adds /usr/bin/zt_cam, /usr/lib/zt_dvr.so and /etc/init.d/S98ztcam, and puts
# "LD_PRELOAD=/usr/lib/zt_dvr.so " in front of the one line of /etc/start_dvr.sh that starts DVR.
# If the library is missing the loader skips it and DVR starts as before. remove takes all of
# that away again. DVR stops recording for the few seconds it takes to start; its recordings are
# not touched. What is seen on the way is printed, for the report. The last line is always
# "OK <command>" or "FAIL <reason>".
BIN=/usr/bin/zt_cam
BLIND=/usr/bin/zt_blind
LICENCE=/etc/zt_blind.lic
STOP=/tmp/zt_blind.stop   # S98ztcam: do not start it again
INIT=/etc/init.d/S98ztcam
LIB=/usr/lib/zt_dvr.so
START=/etc/start_dvr.sh
SRC=${ZT_SRC:-/tmp/ztcam}
LOG=/tmp/zt_cam_show.log
KEPT=/etc/zt_cam.log   # what went wrong with the display, also before the last start; written by zt_cam
SEEN=/etc/zt_blind.log   # what zt_blind did, in numbers; and the part before it, .old
DVR=/tmp/DVR_Server
LINE='FRAMEBUFFER=/dev/fb0 DVR &'

fail() { echo "FAIL $*"; exit 1; }
md5() { md5sum < "$1" | cut -d' ' -f1; }
stop_daemon() {   # asked to end, zt_cam closes the box first
    for p in $(pidof zt_cam); do kill $p; done
    for _ in 1 2 3 4 5; do pidof zt_cam > /dev/null || return 0; sleep 1; done
    for p in $(pidof zt_cam); do kill -9 $p; done
}
stop_blind() {
    : > $STOP
    for p in $(pidof zt_blind); do kill $p; done
    for _ in 1 2 3 4 5; do pidof zt_blind > /dev/null || return 0; sleep 1; done
    for p in $(pidof zt_blind); do kill -9 $p; done
}
no_blind() { stop_blind; rm -f $BLIND $BLIND.new $LICENCE $LICENCE.new $SEEN $SEEN.old; }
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

# Starts DVR again as $START does, $1 (or nothing) loaded into it. True when it answers.
restart_dvr() {
    for p in $(pidof DVR); do kill $p; done
    for _ in 1 2 3; do pidof DVR > /dev/null || break; sleep 1; done
    for p in $(pidof DVR); do kill -9 $p; done
    [ ! -x $BIN ] || $BIN close > /dev/null 2>&1   # a box that DVR left on the screen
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
        [ -S $DVR ] && pidof DVR > /dev/null && { rm -f /tmp/zt_dvr.env; echo "DVR answers after $((n + 1)) s"; return 0; }
        n=$((n + 1))
    done
    rm -f /tmp/zt_dvr.env
    echo "DVR does not answer"
    return 1
}
loaded() { p=$($BIN ready 2> /dev/null) && [ -n "$p" ] && grep -q $LIB /proc/$p/maps 2> /dev/null; }   # in the DVR that has the cameras

# ---- for the report ----
system() {
    echo "== system"
    uname -r
    md5sum /usr/bin/Launcher /usr/bin/DVR /usr/bin/zt_keyd $START 2>&1
    ls -l /dev/disp /dev/g2d /dev/ion /dev/cedar_dev /dev/video* /tmp 2>&1
    tail -n 3 /tmp/zt_keyd.log 2> /dev/null
    for p in zt_keyd rx368 worker368 DVR Launcher; do echo "$p $(pidof $p || echo no)"; done
}
files() {
    for f in $BIN $LIB $INIT $BLIND; do if [ -e $f ]; then echo "$(md5 $f) $f"; else echo "none $f"; fi; done
    if hooked; then echo "startscript yes"; else echo "startscript no"; fi
    if loaded; then echo "loaded yes"; else echo "loaded no"; fi
    echo "running $(pidof zt_cam || echo no)"
    [ ! -x $BIN ] || $BIN state 2>&1
    [ ! -s $KEPT ] || { echo "kept:"; tail -n 20 $KEPT; }
    p=$(pidof zt_blind) && { kill -USR1 $p; sleep 1; }   # writes down what it still keeps
    [ ! -x $BLIND ] || { echo "blind $(pidof zt_blind || echo no)"; $BLIND state 2>&1; cat $SEEN.old $SEEN 2> /dev/null | tail -n 400; }
}
layers() { cat /sys/class/disp/disp/attr/sys 2>&1; }
program() {
    for p in $(pidof DVR); do
        echo "DVR $p, ticks $(cut -d' ' -f14,15 /proc/$p/stat), up $(cut -d' ' -f1 /proc/uptime), load $(cat /proc/loadavg)"
        ls -l /proc/$p/fd 2> /dev/null | grep -o '/dev/[a-z].*' | sort | uniq -c
    done
}
kernel() {
    echo "== kernel"
    echo "dma map fail $(dmesg 2> /dev/null | grep -c 'dma map fail'), iommu $(dmesg 2> /dev/null | grep -ic 'iommu.*\(fault\|invalid\)')"
    dmesg 2> /dev/null | grep -i 'disp\|iommu\|dma_buf\|\[VIN\|csi\|cedar\|ion_\|DVR' | tail -n 30
}

# The box for 8 s. When it was not there: false, and $why.
show() {
    $BIN show 8 > $LOG 2>&1 &
    show=$!
    n=0
    while [ $n -lt 25 ] && kill -0 $show 2> /dev/null && ! grep -q '^picture' $LOG; do sleep 1; n=$((n + 1)); done
    echo "== during, after $n s"; program; layers
    sleep 4; program
    wait $show; code=$?
    echo "== after, zt_cam $code"; cat $LOG; layers
    rm -f $LOG
    case $code in
        0) loaded && return 0; why=ended ;;
        4) why=nopicture ;;
        5) why=nodraw ;;
        *) why=nohook ;;
    esac
    return 1
}

undo() {   # reason; "dvr" when it runs with the library by now
    kernel
    echo "== back"
    no_blind
    stop_daemon
    unhook || echo "cannot change $START back"
    if [ "$2" = dvr ]; then
        for p in $(pidof DVR); do awk '/\.so/ { print $6 }' /proc/$p/maps; done | sort | uniq -c | grep -v ' /usr/lib/libQt'
        restart_dvr "" || set -- nostart
    fi
    rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new $KEPT; sync
    fail "$1"
}

case "$1" in
install)
    for f in zt_cam zt_dvr.so S98ztcam md5.txt; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    for f in zt_cam zt_dvr.so S98ztcam; do
        [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
    done
    system
    echo "== before"; files; program; layers
    camera
    hookable
    pidof zt_keyd > /dev/null || fail "nokeyd"
    trap '' HUP   # to the end, also when the phone goes away: DVR is not left stopped
    stop_blind   # started again by $INIT; one that does not fit the new library finds nothing to do
    stop_daemon
    cp $SRC/zt_cam $BIN.new && chmod 755 $BIN.new && runs $BIN.new && mv -f $BIN.new $BIN || undo "cannot install $BIN"
    cp $SRC/zt_dvr.so $LIB.new && chmod 755 $LIB.new && [ "$(md5 $LIB.new)" = "$(md5 $SRC/zt_dvr.so)" ] &&
        mv -f $LIB.new $LIB || undo "cannot install $LIB"
    cp $SRC/S98ztcam $INIT.new && chmod 755 $INIT.new && mv -f $INIT.new $INIT || undo "cannot write $INIT"
    hook && hooked || undo "cannot change $START"
    sync
    restart_dvr $LIB && loaded || undo nohook dvr
    show || undo $why dvr
    $INIT start
    sleep 2
    pidof zt_cam > /dev/null && loaded || undo "zt_cam does not start" dvr
    echo "== installed"; files
    kernel
    rm -rf $SRC
    echo "OK install"
    ;;

show)
    system
    echo "== before"; files; layers
    camera
    loaded || fail "nohook"
    trap '' HUP   # zt_cam is started again, also when the phone goes away
    stop_blind
    stop_daemon
    show; shown=$?
    $INIT start
    kernel
    [ $shown -eq 0 ] || fail $why
    echo "OK show"
    ;;

status)
    system
    echo "== now"; files; program; layers
    kernel
    echo "OK status"
    ;;

blind)
    for f in zt_blind zt_blind.lic md5.txt; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    for f in zt_blind zt_blind.lic; do
        [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
    done
    system
    echo "== before"; files; df -k /usr | tail -n 1; layers
    camera
    loaded && [ -x $INIT ] || fail "nohook"
    trap '' HUP
    stop_blind
    why=
    cp $SRC/zt_blind $BLIND.new && chmod 755 $BLIND.new && runs $BLIND.new && mv -f $BLIND.new $BLIND &&
        cp $SRC/zt_blind.lic $LICENCE.new && [ -s $LICENCE.new ] && mv -f $LICENCE.new $LICENCE || why=noroom
    [ -n "$why" ] || { $BLIND test; case $? in 0) ;; 6) why=nolicence ;; *) why=nopicture ;; esac; }
    [ -n "$why" ] || { $BLIND demo & sleep 1; echo "== during"; layers; wait $!; } || why=nodraw
    stop_daemon
    [ -z "$why" ] || no_blind
    $INIT start
    sleep 2
    [ -n "$why" ] || pidof zt_blind > /dev/null || { why=ended; no_blind; }
    sync
    echo "== now"; files
    kernel
    rm -rf $SRC
    [ -z "$why" ] || fail $why
    echo "OK blind"
    ;;

noblind)
    no_blind
    sync
    [ -e $BLIND ] && fail "could not remove everything"
    echo "OK noblind"
    ;;

remove)
    no_blind
    stop_daemon
    [ ! -x $BIN ] || $BIN close > /dev/null 2>&1
    unhook
    rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new $KEPT
    sync
    # DVR may go on with the library until the next start: it does nothing without zt_cam
    [ -e $BIN ] || [ -e $LIB ] || [ -e $INIT ] || hooked && fail "could not remove everything"
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 install|show|status|blind|noblind|remove"
    exit 2
    ;;
esac
