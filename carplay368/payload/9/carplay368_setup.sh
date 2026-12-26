#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# Try, install or remove CarPlay on the dash (rx368). The Smart Auto app runs this over
# its own connection to the dash; the files are in $SRC, which is memory there.
#
#   check            is everything there that it needs? Changes nothing.
#   demo [seconds]   a moving test picture on the dash. Installs nothing.
#   install          needs check, and the owner's identity in $SRC/mfi
#   settings         what the buttons do, from $SRC/carplay368.conf; the picture goes for a moment
#   forget           the iPhone it is paired with: the dash will look for another one
#   status
#   remove           deletes everything install added
#
# Nobody has to choose an iPhone: while the Connection page is open, the dash asks one whose
# Bluetooth settings are open to pair, and calls it by itself from then on. What the page says
# meanwhile is in $SRC/guide368.gz, if the app sent it: words in the rider's language.
#
# Everything it adds: $FILES, $CONF and $DATA. It changes no file that was there before, and
# never touches the Launcher, which is also the theme. The last line is "OK <command>" or
# "FAIL <reason>". A dash with telnet open to anyone is as private as its Wi-Fi password:
# the identity is stored readable only by root, and remove deletes it.
SRC=${CP_SRC:-/tmp/carplay368}
DATA=/data/carplay368
RUN=/tmp/carplay368-run
CONF=/etc/carplay368.conf
INIT=/etc/init.d/S98carplay368
FILES="/usr/bin/rx368 /usr/bin/worker368 /usr/bin/mdnsd368 $INIT"
PROGRAMS="rx368 worker368 mdnsd368"

fail() { echo "FAIL $*"; exit 1; }
md5() { md5sum < "$1" | cut -d' ' -f1; }
installed() { [ -x /usr/bin/rx368 ] && [ -e $INIT ]; }
running() { pidof rx368 > /dev/null; }
stop() {   # asked to end, it takes the picture off first
    for p in $(pidof rx368); do kill $p; done
    for _ in 1 2 3 4 5 6; do running || break; sleep 1; done
    for p in $(pidof rx368 worker368 mdnsd368); do kill -9 $p 2> /dev/null; done
    [ -s $RUN/layer ] && (rx clear) > /dev/null     # in a shell of its own: remove goes on without a program
    return 0
}
start() { installed && ! running && $INIT start; return 0; }

# The programs just sent if there are any, else the installed ones. /tmp may refuse to run
# programs; then a copy in /data does, gone again when this script ends.
place=
find_programs() {
    [ -z "$place" ] || return 0
    if [ -s $SRC/md5.txt ]; then
        for f in $PROGRAMS S98carplay368; do
            [ -s $SRC/$f.gz ] && { gzip -dc $SRC/$f.gz > $SRC/$f.part && mv -f $SRC/$f.part $SRC/$f && rm -f $SRC/$f.gz || fail "cannot unpack $f"; }
            [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
        done
        cd $SRC && chmod 755 $PROGRAMS || fail "cannot use $SRC"
        place=$SRC
        $SRC/rx368 > /dev/null 2>&1
        [ $? -eq 2 ] && return 0           # no command: says how to use it
        place=/data/carplay368.try
        trap 'rm -rf /data/carplay368.try' EXIT
        rm -rf $place && mkdir -p $place && cp $PROGRAMS $place/ && cd $place && chmod 755 $PROGRAMS || fail "no room in /data"
        $place/rx368 > /dev/null 2>&1
        [ $? -eq 2 ] || fail "does not run on this dash"
    elif installed; then place=/usr/bin
    else fail "nothing sent"
    fi
}
rx() {
    find_programs
    c=$CONF; [ -s $SRC/carplay368.conf ] && c=$SRC/carplay368.conf
    if [ -s $c ]; then set -- -c $c "$@"; fi
    m=$place/mdnsd368
    $place/rx368 -w $place/worker368 -m $m "$@" 2>&1
}
# Run one command of rx368 with the receiver out of the way, and end as it ended.
once() {
    name=$1
    was=; running && was=1
    stop
    out=$(rx "$@")
    [ -z "$was" ] || start
    echo "$out" | sed '$d'
    last=$(echo "$out" | tail -n 1)
    [ "$last" = OK ] || fail "${last#FAIL }"
    echo "OK $name"
}

case "$1" in
check)
    find_programs
    echo "launcher $(md5 /usr/bin/Launcher)"
    pidof zt_keyd > /dev/null || fail nokeyd
    was=; running && was=1
    stop
    out=$(rx probe)
    [ -z "$was" ] || start
    echo "$out" | sed '$d'
    # the hotspot may still be coming up; the rest cannot change
    echo "$out" | grep -q '^BLUETOOTH ok' || fail nobluetooth
    # "PICTURE wrong" is not the last word: the rider sees the demo next, and says so
    echo "$out" | grep -q '^SCREEN ok' && echo "$out" | grep -qE '^PICTURE (ok|wrong)' || fail noscreen
    echo "$out" | grep -q '^HOTSPOT ok' || fail nohotspot
    echo "OK check"
    ;;

demo)
    find_programs
    once demo "${2:-8}"
    ;;

install)
    [ -s $SRC/md5.txt ] || fail "nothing sent"
    find_programs
    mfi=$SRC/mfi; [ -s $mfi/key.pem ] || mfi=$DATA/mfi
    [ -s $mfi/certificate.p7b ] && [ -s $mfi/key.pem ] || fail nomfi
    [ "$(rx mfi $mfi)" = OK ] || fail badmfi
    pidof zt_keyd > /dev/null || fail nokeyd
    need=0; for f in $PROGRAMS; do need=$((need + $(wc -c < $place/$f) / 1024 + 64)); done
    free=$(df -k /usr/bin | awk 'NR > 1 { n = $(NF - 2) } END { print n }')
    # a df that says nothing does not stop it: each copy below is compared, and undone if it is short
    [ -z "$free" ] || [ "$free" -gt $((need + 2048)) ] || fail "no room: $free kB free, $need needed"
    stop
    undo() { stop; rm -f $FILES $CONF; for f in $FILES $CONF; do rm -f $f.new; done; sync; }
    for f in $PROGRAMS; do
        cp $place/$f /usr/bin/$f.new && chmod 755 /usr/bin/$f.new && [ "$(md5 /usr/bin/$f.new)" = "$(md5 $place/$f)" ] || {
            undo; fail "cannot write /usr/bin/$f"; }
    done
    cp $SRC/S98carplay368 $INIT.new && chmod 755 $INIT.new || { undo; fail "cannot write $INIT"; }
    rm -f $CONF.new
    [ ! -s $SRC/carplay368.conf ] || cp $SRC/carplay368.conf $CONF.new || { undo; fail "cannot write $CONF"; }
    if [ -s $SRC/mfi/key.pem ]; then
        mkdir -p $DATA/mfi && chmod 700 $DATA $DATA/mfi && cp $SRC/mfi/certificate.p7b $SRC/mfi/key.pem $DATA/mfi/ &&
            chmod 600 $DATA/mfi/* && rm -rf $SRC/mfi || { undo; fail "cannot write $DATA"; }
    fi
    for f in $PROGRAMS; do mv -f /usr/bin/$f.new /usr/bin/$f || { undo; fail "cannot write /usr/bin/$f"; }; done
    [ ! -e $CONF.new ] || mv -f $CONF.new $CONF
    mv -f $INIT.new $INIT || { undo; fail "cannot write $INIT"; }
    rm -f $DATA/scan $DATA/guide           # of an earlier version
    if [ -s $SRC/guide368.gz ]; then       # CarPlay works without it too
        mkdir -p $DATA && gzip -dc $SRC/guide368.gz > $DATA/guide || rm -f $DATA/guide
    fi
    sync
    $INIT start
    sleep 3
    running || { undo; fail "did not start, nothing left installed"; }
    echo "OK install"
    ;;

settings)
    installed || fail notinstalled
    [ -s $SRC/carplay368.conf ] || fail "nothing sent"
    rm -f $CONF.old
    cp $SRC/carplay368.conf $CONF.new || { rm -f $CONF.new; fail "cannot write $CONF"; }
    stop
    [ ! -e $CONF ] || mv -f $CONF $CONF.old
    mv -f $CONF.new $CONF
    start
    sleep 2
    running || {                           # rx368 ends at a line it does not know
        rm -f $CONF; [ ! -e $CONF.old ] || mv -f $CONF.old $CONF
        start; fail badsettings; }
    rm -f $CONF.old
    sync
    echo "OK settings"
    ;;

forget)
    installed || fail notinstalled
    stop
    rm -rf $DATA/phone $DATA/pair
    start
    echo "OK forget"
    ;;

status)            # also what the app sends the team when CarPlay does not come up
    echo "uptime $(cut -d. -f1 /proc/uptime)"
    echo "load $(cat /proc/loadavg)"
    # what keeps the processor busy: ticks used, tick it was started at, name
    cat /proc/[0-9]*/stat 2> /dev/null | awk '{ print $14 + $15, $22, $2 }' | sort -rn | head -n 8 | sed 's/^/cpu /'
    installed && echo "installed $(md5 /usr/bin/rx368)" || echo "installed no"
    echo "launcher $(md5 /usr/bin/Launcher)"
    echo "running $(pidof rx368 || echo no)"
    for p in worker368 mdnsd368 zt_keyd hostapd; do echo "$p $(pidof $p || echo no)"; done
    [ -s $DATA/phone ] && echo "phone known" || echo "phone none"
    [ -s $RUN/status ] && cat $RUN/status
    [ -s $RUN/cedar-error ] && echo "screen $(cat $RUN/cedar-error)"
    [ -s $RUN/video-stats ] && echo "video $(cat $RUN/video-stats)"
    grep BUF /sys/class/disp/disp/attr/sys 2> /dev/null | sed 's/^ */display /'
    # no name, address or password of the hotspot or of a phone in any of it
    hidden() { grep -vi ssid | sed -E 's/([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}/(address)/g'; }
    hostapd_cli -p /run/hostapd -i wlan0 status 2> /dev/null |
        grep -E '^(state|freq|channel|secondary_channel|ieee80211[a-z]+|num_sta\[0\])=' | sed 's/^/hotspot /'
    echo "hotspot spoken to $(grep -c '0x2 .* wlan0$' /proc/net/arp)"
    netstat -lnup 2> /dev/null | awk '/:5353 / { print "bonjour " $NF }'
    iptables -S 2> /dev/null | head -n 40 | hidden | sed 's/^/firewall /'
    tail -n 200 $RUN/log 2> /dev/null | hidden | sed 's/^/log /'
    dmesg 2> /dev/null | grep -iE 'disp|cedar|ion_|\bve\b' | tail -n 12 | hidden | sed 's/^/kernel /'
    dmesg 2> /dev/null | grep -iE 'rwnx|aic|wlan0' | tail -n 30 | hidden | sed 's/^/radio /'
    echo "OK status"
    ;;

remove)
    stop
    rm -f $FILES $CONF
    for f in $FILES $CONF; do rm -f $f.new $f.old; done
    rm -rf $DATA /data/carplay368.try $RUN
    sync
    for f in $FILES $CONF $DATA; do [ ! -e $f ] || fail "could not remove $f"; done
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 check|demo|install|settings|forget|status|remove"
    exit 2
    ;;
esac
