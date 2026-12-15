#!/bin/sh
# Install or remove zt_keyd (handlebar buttons for Smart Auto) on the cluster.
#
#   sh ztkeyd_setup.sh check      can zt_keyd read this cluster's Launcher? (reads only)
#   sh ztkeyd_setup.sh backup     record what is there now (always before install)
#   sh ztkeyd_setup.sh install    needs a backup, and zt_keyd + S97ztkeyd + md5.txt in $SRC
#                                 (and zt_keyd.prof, the newest profiles the app has, if any)
#   sh ztkeyd_setup.sh status
#   sh ztkeyd_setup.sh remove     puts everything back as the backup recorded it
#
# Everything install adds: /usr/bin/zt_keyd, /etc/init.d/S97ztkeyd and
# /etc/zt_keyd.prof. It changes no file that was there before: not the Launcher
# (which is also the dashboard theme), not another init script. remove deletes
# exactly those files. The last line is "OK <command>" or "FAIL <reason>".
BAK=/data/bootbak/ztkeyd
BIN=/usr/bin/zt_keyd
INIT=/etc/init.d/S97ztkeyd
PROF=/etc/zt_keyd.prof
SRC=${ZT_SRC:-/tmp/ztkeyd}

fail() { echo "FAIL $*"; exit 1; }
md5() { md5sum < "$1" | cut -d' ' -f1; }
installed() { [ -e $BIN ] || [ -e $INIT ] || [ -e $PROF ]; }
# zt_keyd's profile option when the app sent a profile file
profile_opt() { [ -s $SRC/zt_keyd.prof ] && echo "-f $SRC/zt_keyd.prof"; }
stop_daemon() {
    for p in $(pidof zt_keyd); do kill $p; done
    for _ in 1 2 3 4 5; do pidof zt_keyd > /dev/null || return 0; sleep 1; done
    for p in $(pidof zt_keyd); do kill -9 $p; done
}

snapshot() {
    echo "# before zt_keyd, $(date)"
    for f in /etc/init.d/*; do [ -f "$f" ] && echo "$(md5 "$f") $f"; done
    echo "# $(ls -l /usr/bin/Launcher 2>&1)"
}

case "$1" in
check)
    [ -s $SRC/zt_keyd ] || fail "$SRC/zt_keyd missing"
    chmod 755 $SRC/zt_keyd
    out=$($SRC/zt_keyd $(profile_opt) -c 2>&1); code=$?
    if [ $code -eq 126 ] || [ $code -eq 127 ]; then   # /tmp may not allow running programs
        mkdir -p $BAK && cp $SRC/zt_keyd $BAK/zt_keyd.check && chmod 755 $BAK/zt_keyd.check
        out=$($BAK/zt_keyd.check $(profile_opt) -c 2>&1); code=$?
        rm -f $BAK/zt_keyd.check
    fi
    echo "$out"
    case $code in
        0) echo "OK check" ;;
        3) fail "unsupported" ;;
        4|6) fail "starting" ;;
        *) fail "check $code" ;;
    esac
    ;;

backup)
    mkdir -p $BAK || fail "cannot create $BAK"
    # while installed, the record from before the install stays the one to go back to
    if ! installed || [ ! -s $BAK/before.txt ]; then
        snapshot > $BAK/before.txt.new && mv -f $BAK/before.txt.new $BAK/before.txt || fail "cannot write $BAK"
        sync
    fi
    cat $BAK/before.txt
    echo "OK backup"
    ;;

install)
    [ -s $BAK/before.txt ] || fail "no backup yet"
    for f in zt_keyd S97ztkeyd md5.txt; do [ -s $SRC/$f ] || fail "$SRC/$f missing"; done
    files="zt_keyd S97ztkeyd"
    [ -s $SRC/zt_keyd.prof ] && files="$files zt_keyd.prof"
    for f in $files; do
        [ "$(md5 $SRC/$f)" = "$(awk -v f=$f '$2 == f { print $1 }' $SRC/md5.txt)" ] || fail "$f damaged in transfer"
    done
    cp $SRC/zt_keyd $BIN.new && chmod 755 $BIN.new || { rm -f $BIN.new; fail "cannot write $BIN"; }
    $BIN.new -h > /dev/null 2>&1
    [ $? -eq 2 ] || { rm -f $BIN.new; sync; fail "zt_keyd does not run on this cluster"; }
    stop_daemon
    mv -f $BIN.new $BIN || fail "cannot write $BIN"
    cp $SRC/S97ztkeyd $INIT.new && chmod 755 $INIT.new && mv -f $INIT.new $INIT || {
        rm -f $BIN $BIN.new; sync; fail "cannot write $INIT"; }
    if [ -s $SRC/zt_keyd.prof ]; then
        cp $SRC/zt_keyd.prof $PROF.new && mv -f $PROF.new $PROF || {
            rm -f $BIN $INIT $PROF.new; sync; fail "cannot write $PROF"; }
    fi
    sync
    $INIT start
    sleep 2
    if ! pidof zt_keyd > /dev/null; then
        log=$(tail -n 3 /tmp/zt_keyd.log 2>/dev/null | tr '\n' ' ')
        rm -f $BIN $INIT $PROF; sync
        fail "zt_keyd did not start, nothing left installed: $log"
    fi
    rm -rf $SRC
    echo "OK install"
    ;;

status)
    if [ -e $BIN ]; then echo "binary $(md5 $BIN)"; else echo "binary none"; fi
    if [ -e $INIT ]; then echo "init $(md5 $INIT)"; else echo "init none"; fi
    if [ -e $PROF ]; then echo "profiles $(head -n 1 $PROF)"; else echo "profiles none"; fi
    echo "running $(pidof zt_keyd || echo no)"
    [ -s $BAK/before.txt ] && echo "backup yes" || echo "backup no"
    tail -n 5 /tmp/zt_keyd.log 2>/dev/null | sed 's/^/log /'
    echo "OK status"
    ;;

remove)
    stop_daemon
    rm -f $BIN $BIN.new $INIT $INIT.new $PROF $PROF.new
    sync
    installed && fail "could not remove $BIN / $INIT / $PROF"
    # compare the init scripts with the record from before the install
    if [ -s $BAK/before.txt ]; then
        grep -v '^#' $BAK/before.txt | while read sum f; do
            # differences zt_keyd did not make (it never touches these files)
            if [ ! -e "$f" ]; then echo "note gone $f"
            elif [ "$(md5 "$f")" != "$sum" ]; then echo "note changed $f"; fi
        done
    fi
    echo "OK remove"
    ;;

*)
    echo "usage: sh $0 backup|install|status|remove"
    exit 2
    ;;
esac
