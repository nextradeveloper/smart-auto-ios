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
    if (!strcmp(w, "use")) { system("mkdir -p /data/carplay368; echo 'A B' > /data/carplay368/phone"); }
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
}
printf 'HOTSPOT ok\nBLUETOOTH ok hci 12\nSCREEN ok channel 0 z 4\nDECODER ok\nMFI none\nOK\n' > $W/probe
clean=$(before)

run check; ok "nothing sent" "$(last)" "FAIL nothing sent"
stage; run check; ok "check without zt_keyd" "$(last)" "FAIL nokeyd"
$W/zt_keyd & keyd=$!
run check; ok "check" "$(last)" "OK check"
sed -i 's/^BLUETOOTH.*/BLUETOOTH BLUETOOTH_SILENT/; $s/.*/FAIL 1 missing/' $W/probe; run check; ok "no Bluetooth" "$(last)" "FAIL nobluetooth"
printf 'HOTSPOT ok\nBLUETOOTH ok\nSCREEN none free\nDECODER ok\nFAIL 1 missing\n' > $W/probe; run check; ok "no screen" "$(last)" "FAIL noscreen"
printf 'HOTSPOT HOTSPOT_OFF\nBLUETOOTH ok\nSCREEN ok\nDECODER ok\nFAIL 1 missing\n' > $W/probe; run check; ok "no hotspot" "$(last)" "FAIL nohotspot"
printf 'SHOWN 80\nOK\n' > $W/demo; run demo 8; ok "demo" "$(last)" "OK demo"
printf 'FAIL no picture\n' > $W/demo; run demo 8; ok "demo without a picture" "$(last)" "FAIL no picture"
printf 'OK\n' > $W/scan; run scan; ok "scan finds nobody" "$(last)" "FAIL nophones"
printf 'PHONE A4:55:66:77:88:99 iPhone\nOK\n' > $W/scan; run scan; ok "scan" "$(cat $W/out)" "PHONE A4:55:66:77:88:99 iPhone
OK scan"
run install; ok "install before a phone is chosen" "$(last)" "FAIL nophone"
rm -rf $S; ok "so far nothing on the dash but the scan" "$(before)" "$clean"

stage; run use A4:55:66:77:88:99; ok "use" "$(last)" "OK use"
rm $S/mfi/key.pem; run install; ok "install without the identity" "$(last)" "FAIL nomfi"
stage; { gzip -dc $S/worker368.gz; echo x; } | gzip > $W/bad.gz; mv $W/bad.gz $S/worker368.gz; run install; case "$(last)" in FAIL*worker368*) ok "damaged file" 1 1 ;; *) ok "damaged file" "$(last)" FAIL ;; esac
stage; touch $W/nostart; run install; ok "does not start" "$(last)" "FAIL did not start, nothing left installed"
ok "and is gone" "$(ls /usr/bin/rx368 /etc/init.d/S98carplay368 /etc/carplay368.conf 2>/dev/null)" ""; rm $W/nostart
stage; run install; ok "install" "$(last)" "OK install"
ok "running" "$(pidof rx368 > /dev/null && echo yes)" yes
ok "identity only for root" "$(stat -c %a /data/carplay368/mfi/key.pem /data/carplay368 | tr '\n' ' ')" "600 700 "
ok "identity not left in /tmp" "$(ls -d $S/mfi 2>/dev/null)" ""
rm -rf $S; run status; ok "status" "$(last)" "OK status"
run scan; ok "scan with the installed programs" "$(last)" "OK scan"
ok "receiver back after the scan" "$(pidof rx368 > /dev/null && echo yes)" yes
stage; rm -rf $S/mfi; run install; ok "install again keeps the identity" "$(last)$(cat /data/carplay368/mfi/key.pem)" "OK installkey"
run remove; ok "remove" "$(last)" "OK remove"
rm -rf $S; ok "everything as before" "$(before)$(pidof rx368)" "$clean"
kill $keyd; rm -rf $W /usr/bin/Launcher
[ $bad = 0 ] && echo "all passed" || echo "FAILED"
exit $bad
