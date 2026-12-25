#!/bin/sh
# Install, show or remove the rear camera while a turn signal is on, on the cluster:
# zt_cam (says when) and zt_dvr.so (draws a box in mid-screen, mirrored), see zt_cam.c, zt_dvr.c.
#
#   sh ztcam_setup.sh install   needs the files and md5.txt in $SRC, and zt_keyd running. Installs. The
#                               dash's camera program, DVR, has zt_dvr.so from its next start on, so the
#                               last line is "OK key": the rider turns the key off and on. Without a new
#                               library the rear camera is shown at once, and it is "OK install".
#   sh ztcam_setup.sh show      the rear camera for 8 s. "FAIL key": the key was not turned yet. If it does
#                               not work at the first start, everything is taken away again.
#   sh ztcam_setup.sh status    what is installed, and what it has done until now
#   sh ztcam_setup.sh blind     adds the blind-spot warning (zt_blind, this dash's zt_blind.lic and md5.txt in
#                               $SRC) to an installed camera: tries it, shows each of its tabs once and leaves it on
#   sh ztcam_setup.sh noblind   takes only that away
#   sh ztcam_setup.sh remove    everything
#
# install adds /usr/bin/zt_cam, /usr/lib/zt_dvr.so and /etc/init.d/S98ztcam, and puts
# "LD_PRELOAD=/usr/lib/zt_dvr.so " in front of the one line of /etc/start_dvr.sh that starts DVR.
# If the library is missing the loader skips it and DVR starts as before. remove takes all of
# that away again. Before that line is changed a copy of the file is kept in $BAK; remove compares
# the two, and puts the copy back if the file is gone, empty or could not be changed back. DVR is never ended here: until build 183 it was, and on six dashes (five 368G, one
# 368K; DVR c887133f) it hung in the kernel while it ended, so that no new one got the cameras before
# the key was turned. What is seen on the way is printed, for the report. The last line is always
# "OK <command>" or "FAIL <reason>".
BIN=/usr/bin/zt_cam
BLIND=/usr/bin/zt_blind
LICENCE=/etc/zt_blind.lic
STOP=/tmp/zt_blind.stop   # S98ztcam: do not start it again
INIT=/etc/init.d/S98ztcam
LIB=/usr/lib/zt_dvr.so
START=/etc/start_dvr.sh
BAK=/data/bootbak/ztcam
COPY=$BAK/start_dvr.sh   # $START as the dash had it
SRC=${ZT_SRC:-/tmp/ztcam}
LOG=/tmp/zt_cam_show.log
KEPT=/etc/zt_cam.log   # what went wrong with the display, also before the last start; written by zt_cam
FIRST=/etc/zt_cam.first   # there until the camera was seen after an install; holds which start of the dash that was
START_ID=/proc/sys/kernel/random/boot_id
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
first() { [ -e $FIRST ]; }
same_start() { [ "$(cat $FIRST 2> /dev/null)" = "$(cat $START_ID)" ]; }   # the key was not turned since the install

hooked() { grep -q "^LD_PRELOAD=$LIB $LINE" $START 2> /dev/null; }
hookable() { hooked || [ "$(grep -c "^$LINE" $START 2> /dev/null)" = 1 ] || fail "startscript"; }
rewrite() {   # sed expression: the start script changed in one step, same mode
    rm -f $START.zt
    cp -p $START $START.zt && sed "$1" $START > $START.zt && [ -s $START.zt ] && mv -f $START.zt $START && return 0
    rm -f $START.zt
    return 1
}
keep() {
    mkdir -p $BAK && cp -p $START $COPY.new && [ "$(md5 $COPY.new)" = "$(md5 $START)" ] && mv -f $COPY.new $COPY && sync && return 0
    rm -f $COPY.new
    return 1
}
drop() { rm -f $COPY $COPY.new; rmdir $BAK /data/bootbak 2> /dev/null; return 0; }   # the folder is zt_keyd's too
hook() { hooked || { keep && rewrite "s|^$LINE|LD_PRELOAD=$LIB &|"; }; }
unhook() {
    ! hooked || rewrite "s|^LD_PRELOAD=$LIB ||"
    if [ -s $COPY ]; then
        if [ ! -s $START ] || hooked; then
            rm -f $START.zt
            cp -p $COPY $START.zt && [ "$(md5 $START.zt)" = "$(md5 $COPY)" ] && mv -f $START.zt $START || { rm -f $START.zt; return 1; }
            echo "note restored $START"
        fi
        # another program has changed it since: that stays, and so does the copy
        if [ "$(md5 $START)" = "$(md5 $COPY)" ]; then drop; else echo "note changed $START"; fi
    fi
    ! hooked
}

loaded() { p=$($BIN ready 2> /dev/null) && [ -n "$p" ] && grep -q "$LIB\$" /proc/$p/maps 2> /dev/null; }   # in the DVR that has the cameras; an older one says "(deleted)"
wait_loaded() {   # DVR starts some seconds after the hotspot
    n=0
    while ! loaded; do [ $n -lt 40 ] || return 1; sleep 1; n=$((n + 1)); done
    echo "loaded after $n s"
}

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
    if [ -s $COPY ]; then echo "startcopy yes"; else echo "startcopy no"; fi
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

undo() {   # reason. A DVR that has the library goes on with it until the next start: it does nothing without zt_cam
    kernel
    echo "== back"
    no_blind
    stop_daemon
    unhook || echo "cannot change $START back"
    for p in $(pidof DVR); do awk '/\.so/ { print $6 }' /proc/$p/maps; done | sort | uniq -c | grep -v ' /usr/lib/libQt'
    rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new $KEPT $FIRST; sync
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
    [ -x /usr/bin/DVR ] || fail "nocamera"
    hookable
    pidof zt_keyd > /dev/null || fail "nokeyd"
    trap '' HUP   # to the end, also when the phone goes away
    had=no
    ! loaded || [ "$(md5 $LIB)" != "$(md5 $SRC/zt_dvr.so)" ] || had=yes
    stop_blind   # started again by $INIT; one that does not fit the new library finds nothing to do
    stop_daemon
    cp $SRC/zt_cam $BIN.new && chmod 755 $BIN.new && runs $BIN.new && mv -f $BIN.new $BIN || undo "cannot install $BIN"
    [ $had = yes ] || {
        cp $SRC/zt_dvr.so $LIB.new && chmod 755 $LIB.new && [ "$(md5 $LIB.new)" = "$(md5 $SRC/zt_dvr.so)" ] &&
            mv -f $LIB.new $LIB
    } || undo "cannot install $LIB"
    cp $SRC/S98ztcam $INIT.new && chmod 755 $INIT.new && mv -f $INIT.new $INIT || undo "cannot write $INIT"
    [ $had = yes ] || cat $START_ID > $FIRST || undo "cannot write $FIRST"
    hook && hooked || undo "cannot change $START"
    sync
    if [ $had = no ]; then
        echo "== installed"; files
        rm -rf $SRC
        echo "OK key"
        exit 0
    fi
    show || undo $why
    $INIT start
    sleep 2
    pidof zt_cam > /dev/null && loaded || undo "zt_cam does not start"
    rm -f $FIRST; sync
    echo "== installed"; files
    kernel
    rm -rf $SRC
    echo "OK install"
    ;;

show)
    system
    echo "== before"; files; layers
    ! same_start || fail "key"
    trap '' HUP   # zt_cam is started again, also when the phone goes away
    if first; then
        hooked && wait_loaded || { program; undo nostart; }   # not hooked: $INIT has given up already
        stop_daemon
        show || undo $why
        rm -f $FIRST; sync
    else
        hooked || fail "nohook"
        wait_loaded || fail "nocamera"
        stop_blind
        stop_daemon
        show; shown=$?
    fi
    $INIT start
    kernel
    [ "${shown:-0}" -eq 0 ] || fail $why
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
    rm -f $BIN $BIN.new $LIB $LIB.new $INIT $INIT.new $KEPT $FIRST
    sync
    [ -e $BIN ] || [ -e $LIB ] || [ -e $INIT ] || hooked && fail "could not remove everything"
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 install|show|status|blind|noblind|remove"
    exit 2
    ;;
esac
