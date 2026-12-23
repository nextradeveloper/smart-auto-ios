# SPDX-License-Identifier: AGPL-3.0-or-later
"""rx368's own commands, without a session: finding the phone, what the check says about each thing
that can be missing, the identity, the settings file, starting and ending. The machine is that of
bench368.py; with the hotspot, as test_session368.py needs it.
    python3 tests/test_rx368.py
"""
import os, shutil, signal, socket, subprocess, sys, time

import bench368 as b
import phone368 as ph
from bench368 import DATA, ROOT, check, read, rx, stage, wait

PHONE, OTHER, LOCAL = 'A4:55:66:77:88:99', 'A4:01:02:03:04:05', ph.DASH_MAC

b.prepare()
b.clean_screen()
shutil.rmtree(DATA, ignore_errors=True)
if os.path.exists(ROOT + '/etc/carplay368.conf'): os.remove(ROOT + '/etc/carplay368.conf')
hotspot = b.Hotspot()
end, port = b.serial_port()
phone, other = ph.Phone('iPhone ของแม่', PHONE), ph.Phone('Other', OTHER)
phone.discoverable = other.discoverable = True
chip = ph.Bluetooth(end, [phone, other])

# ---- the phone ----
code, text = rx('scan')
check('scan: lists phones with names', code == 0 and f'PHONE {PHONE} iPhone ของแม่\n' in text and f'PHONE {OTHER} Other\n' in text, text)
check('use: refuses an address the scan did not see', rx('use', 'A4:09:09:09:09:09')[0] == 1)
check('use: refuses the dash\'s own address', rx('use', LOCAL)[0] == 1)
check('use: refuses rubbish', rx('use', 'x')[0] == rx('use')[0] == 1)
check('use: takes a phone from the scan', rx('use', PHONE)[0] == 0 and read(DATA + '/phone') == f'{LOCAL} {PHONE}\n')
phone.discoverable = other.discoverable = False
code, text = rx('scan')
check('scan: nobody there', code == 0 and 'PHONE' not in text, text)
chip.speak = False
code, text = rx('scan')
check('scan: a silent chip is reported', code == 1 and 'BLUETOOTH_SILENT' in text, text)
chip.speak = True
holder = subprocess.Popen(b.on_dash('/usr/bin/paint368', 'hold', '/dev/ttyS1'))
time.sleep(.3)
code, text = rx('scan')
check('scan: another program has the port: said, nothing sent', code == 1 and 'BLUETOOTH_BUSY' in text and 'held by paint368' in text, text)
holder.kill(); holder.wait()

# ---- the check ----
code, text = rx('probe')
check('probe: all there', code == 0 and text.endswith('OK\n') and 'HOTSPOT ok' in text and 'PICTURE ok' in text and 'SCREEN ok' in text and
      f'BLUETOOTH ok hci 13 maker 2875 address {LOCAL}' in text and 'MFI none' in text, text)
check('probe: the password is not printed', hotspot.PASSWORD not in text, text)
b.identity(DATA + '/mfi')
os.chmod(DATA, 0o777)                                # as the dash's own start-up leaves everything in /data
check('probe: with an identity', 'MFI ok' in rx('probe')[1])
hotspot.stop()
code, text = rx('probe')
check('probe: no hotspot is said', 'HOTSPOT HOTSPOT_OFF' in text and code == 1, text)
hotspot.start()

# ---- the identity ----
inside = lambda p: p[len(ROOT):]
T = ROOT + '/tmp/mfi-test'
shutil.rmtree(T, ignore_errors=True)
b.identity(T + '/a'); b.identity(T + '/b')
check('mfi: a key and its certificate', rx('mfi', inside(T + '/a')) == (0, 'OK\n'))
check('mfi: an older form of the same key', b.sh(f'cd {T}/a && cp key.pem pkcs8 && openssl ec -in pkcs8 -out key.pem 2>/dev/null; grep -c "BEGIN EC PRIVATE" key.pem') == '1\n' and
      rx('mfi', inside(T + '/a'))[0] == 0)
shutil.copy(T + '/b/key.pem', T + '/a/key.pem')
check('mfi: the key of another certificate', rx('mfi', inside(T + '/a')) == (1, 'FAIL badmfi\n'))
os.remove(T + '/a/key.pem')
check('mfi: no key', rx('mfi', inside(T + '/a')) == (1, 'FAIL badmfi\n'))
b.sh(f'cd {T}/b && openssl genrsa -out key.pem 2048 2>/dev/null && openssl req -new -x509 -key key.pem -subj /CN=x -days 3 -out c.pem && '
     'openssl crl2pkcs7 -nocrl -certfile c.pem -outform DER -out certificate.p7b')
check('mfi: another kind of key', rx('mfi', inside(T + '/b'))[0] == 1)
b.sh(f'head -c 300 {T}/a/certificate.p7b > {T}/b/certificate.p7b')
check('mfi: half a file', rx('mfi', inside(T + '/b'))[0] == 1)
shutil.rmtree(T)

# ---- the receiver without what it needs ----
def run(**k):
    log = open(b.WORK + '/run.log', 'w')
    return b.start('run', stdout=log, **k)


def left(): return [n for n in ('rx368', 'worker368', 'mdnsd', 'mdnsd368') if b.pids(n)]


p = run()
check('run: no key reader: says so, shows nothing', wait(lambda: stage() == 'NO_KEY_READER', 5), stage())
keyd = b.Keyd()
check('run: key reader comes later: waits for the page', wait(lambda: stage() == 'WAIT_PAGE', 6), stage())
del chip.seen[:]
time.sleep(1)
check('run: nothing sent to the chip before the page is open', not chip.seen, chip.seen)
shutil.move(DATA + '/mfi', DATA + '/away')
keyd.mode(4)
check('run: no identity: says so', wait(lambda: stage() == 'NEED_MFI', 5), stage())
shutil.move(DATA + '/away', DATA + '/mfi')
hotspot.stop()
check('run: no hotspot: says so', wait(lambda: stage() == 'HOTSPOT_OFF', 8), stage())
check('run: and still nothing sent', not chip.seen, chip.seen)
hotspot.start()
check('run: with all of it, it calls the phone', wait(lambda: 0x0405 in chip.seen, 12), (stage(), chip.seen))
keyd.mode(1)
os.kill(min(b.pids('rx368')), signal.SIGTERM)        # only the one that waits, as "service stop" of some systems
code = p.wait(20)
check('run: ends when told', code == 0 and wait(lambda: not left(), 3), (code, left(), read(b.WORK + '/run.log')))
check('run: the chip is reset at the end', chip.seen[-1] == 0x0c03, chip.seen[-3:])
text = read(b.WORK + '/run.log')
check('run: no password, key or address in what is written', hotspot.PASSWORD not in text and 'PRIVATE' not in text and PHONE not in text, text)
p = run()
wait(lambda: len(b.pids('rx368')) == 2, 5)
b.kill(signal.SIGKILL, 'rx368')
p.wait()
check('run: killed: nothing left running', wait(lambda: not left(), 3), left())

# ---- the settings file ----
for name, words, good in (('good', '# c\narea=0,66,1280,496\npage=4\nkey=J1 SHORT up\nkey=OK LONG none\n', True), ('empty', '', True),
                          ('odd size', 'area=0,66,1279,496\n', False), ('off the screen', 'area=0,66,1280,700\n', False),
                          ('unknown key', 'key=J9 SHORT up\n', False), ('unknown word', 'colour=red\n', False), ('page 0', 'page=0\n', False)):
    with open(ROOT + '/tmp/conf', 'w') as f: f.write(words)
    check('settings: ' + name, (rx('-c', '/tmp/conf', 'clear')[0] == 0) == good)
check('settings: a file that is not there', rx('-c', '/tmp/none', 'clear')[0] == 1)
check('no command: how to use it', rx()[0] == 2)

hotspot.stop()
b.clean_screen(mirror=False)
b.finish()
