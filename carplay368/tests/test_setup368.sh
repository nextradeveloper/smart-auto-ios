#!/bin/sh
# SPDX-License-Identifier: AGPL-3.0-or-later
# carplay368_setup.sh with stand-in programs, in a BusyBox root (Alpine) that is not a dash:
#   sh tests/test_setup368.sh
[ ! -e /usr/bin/Launcher ] && [ ! -e /data/carplay368 ] || { echo "not a test machine"; exit 1; }
here=$(cd "$(dirname "$0")" && pwd); setup=$here/../install/carplay368_setup.sh
S=/tmp/carplay368; W=/tmp/setup368; bad=0
mkdir -p $W /data /etc/init.d
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: '$2', not '$3'"; bad=1; fi; }
last() { tail -n 1 $W/out; }
run() { sh $setup "$@" > $W/out 2>&1; }
before() { (ls /usr/bin /etc /etc/init.d /data; cat /etc/passwd) | md5sum; }
echo launcher > /usr/bin/Launcher
# rx368: does what $W/<command> says; "run" stays, as the real one does
cat > $W/rx368.c <<'C'
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static void end(int s) { (void)s; _exit(0); }
int main(int c, char **v) {
    char path[64], text[512] = "OK\n";
    const char *w = NULL;
    for (int i = 1; i < c; ++i) { if (v[i][0] == '-') { ++i; continue; } w = v[i]; break; }
    if (!w) return 2;
    if (!strcmp(w, "run")) { if (!access("/tmp/setup368/nostart", F_OK)) return 1; signal(SIGTERM, end); for (;;) pause(); }
    snprintf(path, sizeof path, "/tmp/setup368/%s", w);
    FILE *f = fopen(path, "r");
    if (f) { text[fread(text, 1, sizeof text - 1, f)] = 0; fclose(f); }
    fputs(text, stdout);
    return 0;
}
C
cc -O1 -Wno-unused-result $W/rx368.c -o $W/rx368 && printf '#include <unistd.h>\nint main(void){for(;;)pause();}' > $W/k.c && cc -w $W/k.c -o $W/zt_keyd || exit 1
cp $W/rx368 $W/worker368; cp $W/rx368 $W/mdnsd368
stage() {
    rm -rf $S; mkdir -p $S/mfi
    cp $W/rx368 $W/worker368 $W/mdnsd368 $here/../install/S98carplay368 $S/
    (cd $S && md5sum rx368 worker368 mdnsd368 S98carplay368 > md5.txt && gzip rx368 worker368 mdnsd368)
    echo certificate > $S/mfi/certificate.p7b; echo key > $S/mfi/key.pem; echo page=4 > $S/carplay368.conf
    echo words | gzip > $S/guide368.gz
}
printf 'HOTSPOT ok\nBLUETOOTH ok hci 13\nSCREEN ok channel 2 z 6\nDECODER ok\nPICTURE ok 20 of 1280x524\nMFI none\nOK\n' > $W/probe
clean=$(before)

run check; ok "nothing sent" "$(last)" "FAIL nothing sent"
stage; run check; ok "check without zt_keyd" "$(last)" "FAIL nokeyd"
$W/zt_keyd & keyd=$!
run check; ok "check" "$(last)" "OK check"
mount --bind $S $S && mount -o remount,bind,noexec $S; $S/rx368 2> /dev/null; ok "a /tmp that runs no programs" "$?" 126
run check; ok "check from /data then, which is cleared again" "$(last)$(ls -d /data/carplay368.try 2>/dev/null)" "OK check"; umount $S
sed -i 's/^BLUETOOTH.*/BLUETOOTH BLUETOOTH_SILENT/; $s/.*/FAIL 1 missing/' $W/probe; run check; ok "no Bluetooth" "$(last)" "FAIL nobluetooth"
printf 'HOTSPOT ok\nBLUETOOTH ok\nSCREEN none-free\nDECODER ok\nPICTURE ok\nFAIL 1 missing\n' > $W/probe; run check; ok "no screen" "$(last)" "FAIL noscreen"
printf 'HOTSPOT ok\nBLUETOOTH ok\nSCREEN ok\nDECODER ok\nPICTURE wrong 20\nFAIL 1 missing\n' > $W/probe; run check; ok "wrong picture: the rider sees the demo and says so" "$(last)" "OK check"
sed -i 's/^PICTURE.*/PICTURE none/' $W/probe; run check; ok "no picture" "$(last)" "FAIL noscreen"
printf 'HOTSPOT HOTSPOT_OFF\nBLUETOOTH ok\nSCREEN ok\nDECODER ok\nPICTURE ok\nFAIL 1 missing\n' > $W/probe; run check; ok "no hotspot" "$(last)" "FAIL nohotspot"
printf 'SHOWN 80\nOK\n' > $W/demo; run demo 8; ok "demo" "$(last)" "OK demo"
printf 'FAIL no picture\n' > $W/demo; run demo 8; ok "demo without a picture" "$(last)" "FAIL no picture"
run forget; ok "forget before it is installed" "$(last)" "FAIL notinstalled"
rm -rf $S; ok "so far nothing on the dash" "$(before)" "$clean"

stage; rm $S/mfi/key.pem; run install; ok "install without the identity" "$(last)" "FAIL nomfi"
stage; echo 'FAIL badmfi' > $W/mfi; run install; ok "install with one that cannot be used" "$(last)$(pidof rx368)" "FAIL badmfi"; rm $W/mfi
stage; { gzip -dc $S/worker368.gz; echo x; } | gzip > $W/bad.gz; mv $W/bad.gz $S/worker368.gz; run install; case "$(last)" in FAIL*worker368*) ok "damaged file" 1 1 ;; *) ok "damaged file" "$(last)" FAIL ;; esac
stage; touch $W/nostart; run install; ok "does not start" "$(last)" "FAIL did not start, nothing left installed"
ok "and is gone" "$(ls /usr/bin/rx368 /etc/init.d/S98carplay368 /etc/carplay368.conf 2>/dev/null)" ""; rm $W/nostart
stage; run install; ok "install" "$(last)" "OK install"
ok "running" "$(pidof rx368 > /dev/null && echo yes)" yes
ok "identity only for root" "$(stat -c %a /data/carplay368/mfi/key.pem /data/carplay368 | tr '\n' ' ')" "600 700 "
ok "identity not left in /tmp" "$(ls -d $S/mfi 2>/dev/null)" ""
ok "the words for the page" "$(cat /data/carplay368/guide)" words
mkdir -p /data/carplay368/pair /tmp/carplay368-run; echo 'A B' > /data/carplay368/phone; echo x > /data/carplay368/pair/pair-state; echo 'A' > /data/carplay368/scan
printf '  12 STAGE WAIT_PAGE\n  13 from a4:55:66:77:88:99\n  14 ssid=Mine\n' > /tmp/carplay368-run/log
rm -rf $S; run status; ok "status" "$(last)" "OK status"
ok "status: the phone, and the log without names and addresses" "$(grep -E '^(phone|log) ' $W/out | tr '\n' '|')" "phone known|log   12 STAGE WAIT_PAGE|log   13 from (address)|"
run forget; ok "forget" "$(last)$(ls /data/carplay368 | tr '\n' ' ')" "OK forgetguide mfi scan "
ok "receiver back after it" "$(pidof rx368 > /dev/null && echo yes)" yes
stage; rm -rf $S/mfi; echo rubbish > $S/guide368.gz; run install
ok "install again keeps the identity, and clears what an earlier version left; words that cannot be unpacked do not stop it" "$(last)$(cat /data/carplay368/mfi/key.pem)$(ls /data/carplay368)" "OK installkeymfi"
run remove; ok "remove" "$(last)" "OK remove"
rm -rf $S; ok "everything as before" "$(before)$(pidof rx368)" "$clean"
mkdir -p $S /tmp/carplay368-run; echo '2 0 0 66 1280 524' > /tmp/carplay368-run/layer; run remove; ok "remove with nothing installed and a note of a layer" "$(last)" "OK remove"
rm -rf $S; ok "and the note is gone" "$(ls -d /tmp/carplay368-run 2>/dev/null)" ""
kill $keyd; rm -rf $W /usr/bin/Launcher
[ $bad = 0 ] && echo "all passed" || echo "FAILED"
exit $bad
