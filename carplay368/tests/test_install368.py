# SPDX-License-Identifier: AGPL-3.0-or-later
"""The files the app brings, from the check to the removal, driven as DashCarPlaySetup.swift does it:
over telnet, each command between two marks, files as base64 through the terminal. The sessions are
those of two test phones. BusyBox stands in for the dash's own shell and telnetd.
Needs what test_session368.py needs, and a static busybox that has telnetd. As root:
    PAYLOAD=../payload/2 python3 tests/test_install368.py
"""
import base64, ctypes, hashlib, os, re, shutil, signal, socket, stat, subprocess, sys, threading, time

import bench368 as b
import phone368 as ph
import screen368
from bench368 import DASHBOARD, DATA, ROOT, RUN, check, colour, stage, wait
from test_session368 import PAGE, REST, SCALE, becomes, dashboard_only, gone

PAYLOAD = os.environ.get('PAYLOAD', os.path.join(b.HERE, '..', 'payload', '2'))
FILES = ('rx368.gz', 'worker368.gz', 'mdnsd368.gz', 'S98carplay368', 'md5.txt', 'carplay368_setup.sh')
PROGRAMS = ('rx368', 'worker368', 'mdnsd368')
SRC = '/tmp/carplay368'
SCRIPT = f'sh {SRC}/carplay368_setup.sh '
INIT = '/etc/init.d/S98carplay368'
AS_INIT = {'PATH': '/sbin:/usr/sbin:/bin:/usr/bin', 'HOME': '/', 'SHELL': '/bin/sh', 'TERM': 'linux'}
times = []


class Shell:
    """ClusterShell.swift."""

    def __init__(self):
        def connect():
            ph.enter_net(b.NET)
            self.s = socket.create_connection(('127.0.0.1', 23), 10)
        t = threading.Thread(target=connect); t.start(); t.join()
        self.n, self.echo = 0, True
        self.run('true')

    def run(self, command, typed=None, timeout=60):
        """Exit status and output. `timeout`: for the longest silence, as in the app."""
        self.n += 1
        begin, end, buf = b'__B%d__' % self.n, re.compile(rb'__E%d__(\d+)\r?\n' % self.n), b''
        self.s.settimeout(timeout)
        self.s.sendall(f"echo __B''{self.n}__; {command}; echo __E''{self.n}__$?\n".encode())
        while True:
            if begin in buf:
                if typed is not None: self.s.sendall(typed + b'\x04'); typed = None
                m = end.search(buf)
                if m: return int(m[1]), buf[buf.index(begin) + len(begin):m.start()].decode().replace('\r\n', '\n').lstrip('\n')
            more = self.s.recv(65536)
            if not more: sys.exit('the terminal closed at ' + command)
            buf += re.sub(rb'\xff[\xfb-\xfe].', b'', more, flags=re.S)       # telnet's own talk

    def put(self, data, path):
        if self.echo: self.run('stty -echo'); self.echo = False
        self.run(f'base64 -d > {path}', base64.encodebytes(data), 120)
        if self.run(f'md5sum {path}')[1].split()[0] != hashlib.md5(data).hexdigest(): sys.exit(path + ' did not arrive whole')

    def close(self): self.s.close()


def with_shell(what):
    s = Shell()
    try: return what(s)
    finally: s.close()


def timed(name, what):
    t = time.time()
    got = what()
    times.append(f'{time.time() - t:6.1f} s  {name}')
    return got


def script(shell, command):
    """What a command of the script says, and its last line."""
    out = timed(command, lambda: shell.run(SCRIPT + command)[1])
    return out, out.rstrip('\n').split('\n')[-1]


def upload(shell, names=FILES):
    shell.run(f'rm -rf {SRC} && mkdir -p {SRC}')
    for name in names:
        with open(os.path.join(PAYLOAD, name), 'rb') as f: shell.put(f.read(), f'{SRC}/{name}')


def upload_all(shell):
    upload(shell)
    shell.put(b'# Smart Auto\nkey=J1 SHORT up\n', SRC + '/carplay368.conf')


def demo(shell):
    """The test picture, and whether it was on the screen."""
    out = []
    t = threading.Thread(target=lambda: out.append(script(shell, 'demo 8')))
    t.start()
    seen = wait(b.carplay, 30, .1)
    t.join()
    return out[0], seen


def scan(phone):
    """The app starts it, goes away, because its owner opens the Bluetooth settings, and asks later."""
    with_shell(lambda s: s.run(f'({SCRIPT}scan > {SRC}/scan.out 2>&1 < /dev/null &)'))
    phone.discoverable = True

    def ended():
        out = with_shell(lambda s: s.run(f'cat {SRC}/scan.out')[1])
        return out if re.search(r'^(OK|FAIL)', out, re.M) else ''
    out = timed('scan', lambda: wait(ended, 180, 2))
    phone.discoverable = False
    return out


def tree():
    """What lies on the dash: names, modes, sums."""
    out = {}
    for top in ('bin', 'usr', 'lib', 'etc', 'data', 'tmp', 'var'):
        for folder, dirs, files in os.walk(f'{ROOT}/{top}'):
            for path in (os.path.join(folder, n) for n in dirs + files):
                if path.endswith('/var/run/utmp'): continue          # telnetd's own
                mode = os.lstat(path).st_mode
                out[path[len(ROOT):]] = mode, hashlib.md5(open(path, 'rb').read()).hexdigest() if stat.S_ISREG(mode) else ''
    return out


def session(phone, after=None, seconds=90):
    """The next session of that phone, once it wants to send its screen."""
    ok = wait(lambda: phone.air and phone.air is not after and phone.air.playing.is_set(), seconds * SCALE)
    return ok and phone.air


def told(): return b.read(RUN + '/log')[-900:] + '\n' + '\n'.join(map(str, phone.log[-10:] + other.log[-10:]))


def paired(p): return len(p.said('bluetooth number')), len(p.said('carplay paired'))


# ---- the dash as it is before ----
b.prepare()
b.clean_screen()
shutil.rmtree(DATA, ignore_errors=True)
for path in [f'/usr/bin/{n}' for n in PROGRAMS] + [INIT, '/etc/carplay368.conf']:
    if os.path.exists(ROOT + path): os.remove(ROOT + path)
shutil.rmtree(ROOT + '/bin', ignore_errors=True)
os.makedirs(ROOT + '/bin')
shutil.copy(shutil.which('busybox'), ROOT + '/bin/busybox')
for name in subprocess.check_output(['busybox', '--list']).decode().split():
    if name != 'busybox': os.symlink('busybox', f'{ROOT}/bin/{name}')
with open(ROOT + '/usr/bin/Launcher', 'w') as f: f.write('in place of the Launcher\n')
ctypes.CDLL(None).prctl(15, b'zt_keyd', 0, 0, 0)       # the script looks for a program of that name; Keyd is in this one
hotspot = b.Hotspot()
end, port = b.serial_port()
certificate = b.identity(b.WORK + '/mfi')
phone, other = ph.Phone('iPhone ของแม่', accepts=certificate), ph.Phone('iPhone ใหม่', 'A4:01:02:03:04:05', accepts=certificate)
chip = ph.Bluetooth(end, [phone, other])
keyd = b.Keyd(PAGE)
telnetd = subprocess.Popen(b.on_dash('/bin/busybox', 'telnetd', '-F', '-p', '23', '-l', '/bin/sh'), env=AS_INIT)
time.sleep(1)
clip = ph.Clip(b.WORK, 'first')
before, memory = tree(), b.memory()

# ---- the check, the test picture, the phone ----
app = Shell()
timed('sending the files', lambda: upload_all(app))
out, last = script(app, 'check')
check('check', last == 'OK check' and all(f'\n{w}' in out for w in ('HOTSPOT ok', 'BLUETOOTH ok', 'SCREEN ok channel 2 z 6', 'DECODER ok', 'PICTURE ok', 'MFI none')), out)
print('       ' + re.search(r'decode \d+ us colours \d+ us', out)[0])
(out, last), seen = demo(app)
check('demo: the picture was on the screen, and is gone', last == 'OK demo' and seen and dashboard_only(), (out, seen, screen368.layers()))
app.close()
out = scan(phone)
check('scan: goes on without the app, finds the iPhone', out == f'PHONE {phone.mac} iPhone ของแม่\nOK scan\n', out)
check('nothing on the dash so far but the scan', {p for p in set(tree()) ^ set(before) if not p.startswith(SRC)} == {'/data/carplay368', '/data/carplay368/scan', '/data/carplay368/pair'},
      set(tree()) ^ set(before))
app = Shell()
check('use', script(app, 'use ' + phone.mac)[1] == 'OK use')

# ---- install ----
app.run(f'mkdir -p {SRC}/mfi && chmod 700 {SRC}/mfi')
for name in ('certificate.p7b', 'key.pem'):
    with open(f'{b.WORK}/mfi/{name}', 'rb') as f: app.put(f.read(), f'{SRC}/mfi/{name}')
keyd.mode(1)
out, last = script(app, 'install')
check('install', last == 'OK install', out)
app.run(f'rm -rf {SRC}/mfi; rm -rf {SRC}')
app.close()
time.sleep(1)
running = b.pids('rx368')
check('runs on after the app has closed its terminal', len(running) == 2 and stage() == 'WAIT_PAGE', (running, stage()))
subprocess.run(b.on_dash(INIT, 'start'), env=AS_INIT)
time.sleep(1)
check('started once more: still the same one', b.pids('rx368') == running, (running, b.pids('rx368')))
added = {p for p in set(tree()) - set(before) if not p.startswith(RUN[len(ROOT):])}
check('added: what README says and no more', added == {f'/usr/bin/{n}' for n in PROGRAMS} | {INIT, '/etc/carplay368.conf', '/data/carplay368'} |
      {'/data/carplay368/' + n for n in ('mfi', 'mfi/certificate.p7b', 'mfi/key.pem', 'pair', 'phone', 'scan')}, added)
check('the identity is for root alone', [oct(os.stat(f'{DATA}/{n}').st_mode & 0o777) for n in ('', 'mfi', 'mfi/key.pem')] == ['0o700', '0o700', '0o600'])

# ---- a session ----
t = time.time()
keyd.mode(PAGE)
air = session(phone)
if not check('page opened: a session', air, told()): sys.exit(1)
times.append(f'{time.time() - t:6.1f} s  page opened, until the phone may send its screen (paired for the first time)')
first = time.time()
air.show(clip)
wait(b.carplay, 20, .01)
times.append(f'{time.time() - first:6.1f} s  from the phone\'s first picture to one on the screen')
check('the right picture, pixel by pixel', becomes(clip), told())
keyd.key('OK'); keyd.key('J1')
wait(lambda: len(air.reports) >= 4, 5)
check('the keys, and the way that came with the app\'s settings', air.reports == [bytes.fromhex('01000000'), REST, bytes.fromhex('00008100'), REST], air.reports)
app = Shell()
out = app.run('pidof rx368 > /dev/null || echo running no; cat /tmp/carplay368-run/status')[1]
check('what the app asks every three seconds', out.startswith('{"stage":"PICTURE"'), out)
upload(app, ['carplay368_setup.sh'])
out, last = script(app, f'status; rm -rf {SRC}')
sums = open(os.path.join(PAYLOAD, 'md5.txt')).read()
check('status', out.rstrip().endswith('OK status') and f'installed {sums.split()[0]}\n' in out and '"stage":"PICTURE"' in out and 'phone chosen' in out, out)
check('status: no password, address or key in it', not any(w in out for w in (hotspot.PASSWORD, phone.mac, ph.DASH_MAC, 'PRIVATE')), out)
t = time.time()
keyd.mode(1)
after = gone(3)
check('page left: the picture goes', after is not None and after < .4, after)
times.append(f'{after * 1000:6.0f} ms page left, until the dashboard is free')
t = time.time()
keyd.mode(PAGE)
wait(b.carplay, 3, .005)
times.append(f'{(time.time() - t) * 1000:6.0f} ms page opened again, until the picture is back')

# ---- another iPhone ----
upload(app, ['carplay368_setup.sh'])
app.close()
out = scan(other)
check('scan while installed', out == f'PHONE {other.mac} iPhone ใหม่\nOK scan\n', out)
app = Shell()
check('use while installed', script(app, 'use ' + other.mac)[1] == 'OK use' and len(b.pids('rx368')) == 2, told())
app.run(f'rm -rf {SRC}')
air = session(other)
check('a session with the other iPhone', air, told())
if air: air.show(clip)
check('and its picture', becomes(clip), told())

# ---- an update: the app has no identity to send any more ----
pairs, air = paired(other), other.air
timed('sending the files again', lambda: upload_all(app))
out, last = script(app, 'check')
check('update: check, with the identity that is there', last == 'OK check' and '\nMFI ok' in out, out)
(out, last), seen = demo(app)
check('update: demo', last == 'OK demo' and seen, out)
air = other.air
out, last = script(app, 'install')
check('update: installed', last == 'OK install', out)
app.run(f'rm -rf {SRC}')
app.close()
air = session(other, air)
check('update: a session, without pairing again', air and paired(other) == pairs, (pairs, paired(other), told()))
if air: air.show(clip)
check('update: and its picture', becomes(clip), told())

check('nothing the display would mind so far', b.errors() == '', b.errors())

# ---- the key is turned off, and on again ----
other.leave()
keyd.close()
b.clean_screen()                                       # everything stops where it is; /tmp is memory
hotspot.stop()
other.come_back()
start = time.time()
subprocess.run(b.on_dash(INIT, 'start'), env=AS_INIT, stdin=subprocess.DEVNULL)
times.append(f'{(time.time() - start) * 1000:6.0f} ms the start file holds up the boot')
subprocess.run('chmod 777 ' + ROOT + '/data/*', shell=True)          # as rcS does after the start files
time.sleep(2)
check('at boot, before the key reader is there: waits', stage() == 'NO_KEY_READER' and dashboard_only(), told())
keyd = b.Keyd(PAGE)
check('before the hotspot is there: waits', wait(lambda: stage() == 'HOTSPOT_OFF', 10) and dashboard_only(), told())
hotspot.start()
air = session(other, other.air)
check('then a session, without pairing again', air and paired(other) == pairs, (pairs, paired(other), told()))
if air: air.show(clip)
check('and its picture', becomes(clip), told())

# ---- removed in the middle of a session ----
app = Shell()
upload(app, ['carplay368_setup.sh'])
out, last = script(app, f'remove; rm -rf {SRC}')
check('remove in the middle of a session', last == 'OK remove', out)
app.close()
check('nothing left: files', tree() == before, set(tree().items()) ^ set(before.items()))
check('nothing left: programs', not any(b.pids(n) for n in PROGRAMS), {n: b.pids(n) for n in PROGRAMS})
check('nothing left: on the screen', set(screen368.layers()) == {(0, 0), (1, 0)} and dashboard_only(), screen368.layers())
check('nothing left: memory of the display', wait(lambda: b.memory() == memory, 3), (memory, b.memory()))
calls = chip.seen.count(0x0405)
time.sleep(8)
check('nobody calls the iPhone any more', wait(lambda: other.air.over, 10) and chip.seen.count(0x0405) == calls, chip.seen[-5:])
check('nothing the display would mind', b.errors() == '', b.errors())

telnetd.kill()
hotspot.stop()
shutil.rmtree(ROOT + '/bin')
os.remove(ROOT + '/usr/bin/Launcher')
b.clean_screen(mirror=False)
print('\n'.join(times))
b.finish()
