# SPDX-License-Identifier: AGPL-3.0-or-later
"""The files the app brings, from the check to the removal, driven as DashCarPlaySetup.swift does it:
over telnet, each command between two marks, files as base64 through the terminal. The sessions are
those of two test phones. BusyBox stands in for the dash's own shell and telnetd.
Needs what test_session368.py needs, and a static busybox that has telnetd. As root:
    PAYLOAD=../payload/7 python3 tests/test_install368.py
"""
import base64, ctypes, gzip, hashlib, os, re, shutil, signal, socket, stat, subprocess, sys, threading, time

import bench368 as b
import phone368 as ph
import screen368
from bench368 import DASHBOARD, DATA, ROOT, RUN, check, colour, stage, wait
from test_session368 import CALLING, PAGE, REST, SCALE, SETTINGS, becomes, dashboard_only, gone, guide_file, reads

PAYLOAD = os.environ.get('PAYLOAD', os.path.join(b.HERE, '..', 'payload', '7'))
BEFORE = '2', '3', '4', '5', '6'                               # the builds that are on dashes already
FILES = ('rx368.gz', 'worker368.gz', 'mdnsd368.gz', 'S98carplay368', 'md5.txt', 'carplay368_setup.sh')
PROGRAMS = ('rx368', 'worker368', 'mdnsd368')
SRC = '/tmp/carplay368'
SCRIPT = f'sh {SRC}/carplay368_setup.sh '
LOOK = ('pidof rx368 > /dev/null || echo running no; [ -s /data/carplay368/phone ] && echo phone known; '
        'cat /tmp/carplay368-run/status')             # DashCarPlay.look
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


def upload(shell, names=FILES, folder=PAYLOAD):
    shell.run(f'rm -rf {SRC} && mkdir -p {SRC}')
    for name in names:
        with open(os.path.join(folder, name), 'rb') as f: shell.put(f.read(), f'{SRC}/{name}')


def upload_all(shell, folder=PAYLOAD):
    upload(shell, folder=folder)
    shell.put(b'# Smart Auto\nkey=J1 SHORT up\n', SRC + '/carplay368.conf')
    shell.put(gzip.compress(guide_file()), SRC + '/guide368.gz')


def put_on(shell):
    """The identity goes last, and nothing that was sent stays."""
    shell.run(f'mkdir -p {SRC}/mfi && chmod 700 {SRC}/mfi')
    for name in ('certificate.p7b', 'key.pem'):
        with open(f'{b.WORK}/mfi/{name}', 'rb') as f: shell.put(f.read(), f'{SRC}/mfi/{name}')
    return script(shell, f'install; rm -rf {SRC}')


def alone(command):
    """A command that needs only the script, over a connection of its own."""
    def what(shell):
        upload(shell, ['carplay368_setup.sh'])
        return script(shell, f'{command}; rm -rf {SRC}')
    return with_shell(what)


def demo(shell):
    """The test picture, and whether it was on the screen."""
    out = []
    t = threading.Thread(target=lambda: out.append(script(shell, 'demo 8')))
    t.start()
    seen = wait(b.carplay, 30, .1)
    t.join()
    return out[0], seen


def tree():
    """What lies on the dash: names, modes, sums."""
    out = {}
    for top in ('bin', 'usr', 'lib', 'etc', 'data', 'tmp', 'var'):
        for folder, dirs, files in os.walk(f'{ROOT}/{top}'):
            for path in (os.path.join(folder, n) for n in dirs + files):
                if path.endswith('/var/run/utmp'): continue          # telnetd's own
                if path.endswith('/tmp/zt_disp.lock'): continue      # empty, shared with the camera box (disp368.c)
                mode = os.lstat(path).st_mode
                out[path[len(ROOT):]] = mode, hashlib.md5(open(path, 'rb').read()).hexdigest() if stat.S_ISREG(mode) else ''
    return out


def session(phone, after=None, seconds=90, new=False):
    """The next session of that phone, once it wants to send its screen. `new`: its owner opens the
    Bluetooth settings for it."""
    phone.discoverable = new
    ok = wait(lambda: phone.air and phone.air is not after and phone.air.playing.is_set(), seconds * SCALE)
    phone.discoverable = False
    return ok and phone.air


def told(): return b.read(RUN + '/log')[-900:] + '\n' + '\n'.join(map(str, phone.log[-10:] + other.log[-10:]))


def paired(p): return len(p.said('bluetooth number')), len(p.said('carplay paired'))


# ---- the dash as it is before ----
b.prepare()
b.clean_screen()
for left in DATA, ROOT + SRC: shutil.rmtree(left, ignore_errors=True)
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

# ---- the check, the test picture ----
app = Shell()
timed('sending the files', lambda: upload_all(app))
out, last = script(app, 'check')
check('check', last == 'OK check' and all(f'\n{w}' in out for w in ('HOTSPOT ok', 'BLUETOOTH ok', 'SCREEN ok channel 2 z 6', 'DECODER ok', 'PICTURE ok', 'MFI none')), out)
print('       ' + re.search(r'decode \d+ us colours \d+ us', out)[0])
(out, last), seen = demo(app)
check('demo: the picture was on the screen, and is gone', last == 'OK demo' and seen and dashboard_only(), (out, seen, screen368.layers()))
check('nothing on the dash so far', not {p for p in set(tree()) ^ set(before) if not p.startswith(SRC)}, set(tree()) ^ set(before))

# ---- install ----
keyd.mode(1)
out, last = put_on(app)
check('install', last == 'OK install', out)
app.close()
time.sleep(1)
running = b.pids('rx368')
check('runs on after the app has closed its terminal', len(running) == 2 and stage() == 'WAIT_PAGE', (running, stage()))
subprocess.run(b.on_dash(INIT, 'start'), env=AS_INIT)
time.sleep(1)
check('started once more: still the same one', b.pids('rx368') == running, (running, b.pids('rx368')))
added = {p for p in set(tree()) - set(before) if not p.startswith(RUN[len(ROOT):])}
check('added: what README says and no more', added == {f'/usr/bin/{n}' for n in PROGRAMS} | {INIT, '/etc/carplay368.conf', '/data/carplay368'} |
      {'/data/carplay368/' + n for n in ('mfi', 'mfi/certificate.p7b', 'mfi/key.pem', 'pair', 'guide')}, added)
check('the identity is for root alone', [oct(os.stat(f'{DATA}/{n}').st_mode & 0o777) for n in ('', 'mfi', 'mfi/key.pem')] == ['0o700', '0o700', '0o600'])

# ---- a session ----
keyd.mode(PAGE)
check('page opened: it says what to do', wait(lambda: reads(SETTINGS), 10), (stage(), screen368.layers(), told()))
t = time.time()
air = session(phone, new=True)
if not check('the iPhone\'s Bluetooth settings opened: a session', air, told()): sys.exit(1)
times.append(f'{time.time() - t:6.1f} s  settings opened, until the phone may send its screen (paired for the first time)')
first = time.time()
air.show(clip)
wait(b.carplay, 20, .01)
times.append(f'{time.time() - first:6.1f} s  from the phone\'s first picture to one on the screen')
check('the right picture, pixel by pixel', becomes(clip), told())
keyd.key('OK'); keyd.key('J1')
wait(lambda: len(air.reports) >= 4, 5)
check('the keys, and the way that came with the app\'s settings', air.reports == [bytes.fromhex('01000000'), REST, bytes.fromhex('00008100'), REST], air.reports)
app = Shell()
out = app.run(LOOK)[1]
check('what the app asks every second', out.startswith('phone known\n{"stage":"PICTURE"'), out)
app.close()
out, last = alone('status')
sums = open(os.path.join(PAYLOAD, 'md5.txt')).read()
check('status', last == 'OK status' and f'installed {sums.split()[0]}\n' in out and '"stage":"PICTURE"' in out and 'phone known' in out, out)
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
calls = chip.seen.count(0x0405)
out, last = alone('forget')
check('forget', last == 'OK forget' and len(b.pids('rx368')) == 2, (out, told()))
check('looks for another one, and says so', wait(lambda: reads(SETTINGS), 15) and stage() == 'SEARCH' and chip.seen.count(0x0405) == calls, (stage(), told()))
app = Shell()
out = app.run(LOOK)[1]
check('and the app is told', out.startswith('{"stage":"SEARCH"'), out)
air = session(other, new=True)
check('a session with the other iPhone', air, told())
if air: air.show(clip)
check('and its picture', becomes(clip), told())

# ---- an update ----
pairs, air = paired(other), other.air
timed('sending the files again', lambda: upload_all(app))
other.starts_missed = 1                                # so that the words stay long enough to be read
out, last = put_on(app)
check('update: installed', last == 'OK install', out)
app.close()
check('update: calls the iPhone it knows, and says so', wait(lambda: reads(CALLING), 20), (stage(), told()))
air = session(other, air)
check('update: a session, without pairing again', air and paired(other) == pairs, (pairs, paired(other), told()))
if air: air.show(clip)
check('update: and its picture', becomes(clip), told())

# ---- the rider gives a button something else to do ----
def settings(text):
    app = Shell()
    upload(app, ['carplay368_setup.sh'])
    app.put(text, SRC + '/carplay368.conf')
    out = script(app, f'settings; rm -rf {SRC}')
    app.close()
    return out


out, last = settings(b'# Smart Auto\nkey=MOD SHORT home\nkey=MOD LONG somewhere\n')
check('a setting it does not know: the ones before stay', last == 'FAIL badsettings' and len(b.pids('rx368')) == 2 and
      open(ROOT + '/etc/carplay368.conf').read() == '# Smart Auto\nkey=J1 SHORT up\n', (out, told()))
air = other.air
out, last = settings(b'# Smart Auto\nkey=MOD SHORT home\n')
check('new settings', last == 'OK settings' and not os.path.exists(ROOT + '/etc/carplay368.conf.old'), (out, told()))
air = session(other, air)
if air: air.show(clip)
check('comes back by itself', air and becomes(clip), told())
if air:
    keyd.key('MOD')
    check('and the button does it', wait(lambda: len(air.reports) >= 2, 5) and air.reports[0] == bytes.fromhex('02000000'), air.reports)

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
out, last = alone('remove')
check('remove in the middle of a session', last == 'OK remove', out)
check('nothing left: files', tree() == before, set(tree().items()) ^ set(before.items()))
check('nothing left: programs', not any(b.pids(n) for n in PROGRAMS), {n: b.pids(n) for n in PROGRAMS})
check('nothing left: on the screen', set(screen368.layers()) == {(0, 0), (1, 0)} and dashboard_only(), screen368.layers())
check('nothing left: memory of the display', wait(lambda: b.memory() == memory, 3), (memory, b.memory()))
calls = chip.seen.count(0x0405)
time.sleep(8)
check('nobody calls the iPhone any more', wait(lambda: other.air.over, 10) and chip.seen.count(0x0405) == calls, chip.seen[-5:])

# ---- a dash that has a build from before, with an iPhone paired. Those only took names in plain English;
# with build 2 its owner had searched and chosen it ----
theirs = phone.name
for build in BEFORE:
    folder = os.path.join(b.HERE, '..', 'payload', build)
    phone.name = 'iPhone'
    app = Shell()
    if build == '2':
        upload(app, folder=folder)
        app.run(f'({SCRIPT}scan > {SRC}/scan.out 2>&1 < /dev/null &)')
        phone.discoverable = True
        wait(lambda: 'OK scan' in app.run(f'cat {SRC}/scan.out')[1], 90, 2)
        phone.discoverable = False
        out, last = script(app, 'use ' + phone.mac)
        check('build 2: an iPhone chosen', last == 'OK use', out)
    else: upload_all(app, folder)
    air = phone.air                                    # its next session may come before the script ends
    out, last = put_on(app)
    air = session(phone, air, new=build != '2')
    check(f'build {build}: a session', last == 'OK install' and air, (out, told()))
    pairs = paired(phone)
    phone.name = theirs
    upload_all(app)
    air = phone.air
    out, last = put_on(app)
    check(f'build {build}: updated', last == 'OK install' and not os.path.exists(DATA + '/scan') and os.path.exists(DATA + '/guide'), out)
    app.close()
    air = session(phone, air)
    check('a session with the iPhone it knew, without pairing again', air and paired(phone) == pairs, (pairs, paired(phone), told()))
    if air: air.show(clip)
    check('with its picture', becomes(clip), told())
    check('and gone again', alone('remove')[1] == 'OK remove' and tree() == before, set(tree().items()) ^ set(before.items()))
check('nothing the display would mind', b.errors() == '', b.errors())

telnetd.kill()
hotspot.stop()
shutil.rmtree(ROOT + '/bin')
os.remove(ROOT + '/usr/bin/Launcher')
b.clean_screen(mirror=False)
print('\n'.join(times))
b.finish()
