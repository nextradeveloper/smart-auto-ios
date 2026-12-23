"""rx368 and worker368 against stand-ins: a Bluetooth chip on a pty, hostapd, zt_keyd,
the display and the decoder. Run as root in the ARM64 Alpine build root, after building:
    python3 -I tests/test_rx368.py BUILD_DIR
It uses /dev/disp, /dev/ttyS1, /usr/bin/hostapd*, /tmp/carplay368-run and /data/carplay368, so
it refuses to run where one of them exists already (a real dash).
"""
import os, pty, shutil, signal, socket, struct, subprocess, sys, threading, time, tty

here = os.path.dirname(os.path.abspath(__file__))
src = os.path.join(here, '..', 'src', 'rx368')
out = os.path.abspath(sys.argv[1])
T = '/tmp/rx368-test'
DISP = T + '/disp'
RUN, DATA = '/tmp/carplay368-run', '/data/carplay368'
made = ['/dev/disp', '/dev/ttyS1', '/usr/bin/hostapd', '/usr/bin/hostapd_cli', DATA]
for p in made:
    if os.path.lexists(p) and not os.path.exists(T):
        sys.exit(f'{p} exists: not a test machine')
shutil.rmtree(T, ignore_errors=True); shutil.rmtree(RUN, ignore_errors=True)
for p in made:
    if os.path.isdir(p) and not os.path.islink(p): shutil.rmtree(p)
    elif os.path.lexists(p): os.remove(p)
os.makedirs(T)
failures = 0


def check(name, ok, detail=''):
    global failures
    failures += not ok
    print(('ok   ' if ok else 'FAIL ') + name + ('' if ok else f'\n     {detail}'), flush=True)


def cc(*a):
    subprocess.run(['cc', '-std=gnu11', '-Wall', '-Wextra', '-Werror', '-Wno-unused-result', '-O1', '-g', *a], check=True)


inc = '-I' + os.path.join(src, '..', 'receiver', 'include')
objects = [os.path.join(out, f) for f in os.listdir(out) if f.endswith('.o')]
jobs = [
    ['-DRX368_TEST', inc, src + '/worker368.c', src + '/disp368.c', here + '/fake_disp.c', '-o', T + '/worker'],
    ['-DRX368_TEST', inc, f'-DDEMO_FILE="{src}/demo.h264"', src + '/rx368.c', src + '/hotspot368.c', src + '/dash368.c',
     src + '/disp368.c', here + '/fake_disp.c', *objects, out + '/bonjour/libdns_sd.a', '-lplist-2.0', '-lsodium',
     '-lcrypto', '-static', '-o', T + '/rx368'],
    ['-shared', '-fPIC', here + '/fake_cedar.c', '-o', T + '/libvdecoder.so'],
]
threads = [threading.Thread(target=cc, args=j) for j in jobs]
[t.start() for t in threads]; [t.join() for t in threads]
os.symlink('libvdecoder.so', T + '/libawh264.so')
os.makedirs('/usr/lib/cedarx', exist_ok=True)      # first in the path rx368 gives its worker
for f in ('libvdecoder.so', 'libawh264.so'):
    shutil.copy(T + '/libvdecoder.so', '/usr/lib/cedarx/' + f)

SIZE = 0xe0


def layers():
    d = open(DISP, 'rb').read()
    return {(i // 4, i % 4): d[i * SIZE:(i + 1) * SIZE] for i in range(16)}


def put(c, n, enable, z, fmt=0):
    with open(DISP, 'r+b') as f:
        f.seek((c * 4 + n) * SIZE)
        b = bytearray(SIZE); b[4] = z; b[0xd0] = enable; b[0x48:0x4c] = struct.pack('<I', fmt)
        struct.pack_into('<II', b, 0xd4, c, n); f.write(b)


def new_disp():
    open(DISP, 'wb').write(bytes(16 * SIZE)); open(DISP + '.log', 'w').close()
    put(2, 0, 1, 3)      # the dashboard


open('/dev/disp', 'w').close()
new_disp()
os.environ['FAKE_DISP'] = DISP
RX = [T + '/rx368', '-w', T + '/worker', '-m', out + '/bonjour/mdnsd']


def rx(*a, **k):
    r = subprocess.run(RX + list(a), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40, **k)
    return r.returncode, r.stdout.decode()


# ---- the picture ----
code, text = rx('demo', '1')
log = open(DISP + '.log').read().split('\n')[:-1]
check('demo: ends OK', code == 0 and text.endswith('OK\n'), text)
on = [l for l in log if 'enable 1' in l]
check('demo: a free video channel, above the dashboard', on and all(l.startswith('set 0.0 enable 1 z 4') for l in on), log)
check('demo: a new buffer for each picture', len(on) >= 9 and len(set(l.split()[-1] for l in on)) >= 3, log)
check('demo: layer off at the end, note gone', layers()[0, 0][0xd0] == 0 and not os.path.exists(RUN + '/layer'), log[-1])

new_disp(); put(0, 0, 1, 14); put(1, 0, 1, 15)
code, text = rx('demo', '1')
check('demo: both video channels busy: nothing touched, says so',
      code == 1 and 'FAIL no picture' in text and layers()[0, 0][0xd0] == 1 and not open(DISP + '.log').read(), text)

new_disp()
p = subprocess.Popen(RX + ['demo', '20'], stdout=subprocess.PIPE)
time.sleep(1)
b = layers()[0, 0]
win = struct.unpack_from('<4i', b, 8); fd = struct.unpack_from('<i', b, 0x20)[0]
size = struct.unpack_from('<6I', b, 0x24); fmt, space = struct.unpack_from('<2I', b, 0x48)
crop = struct.unpack_from('<4q', b, 0x58)
check('layer: the area between the dash\'s own strips', win == (0, 66, 1280, 524), win)
check('layer: planes by the decoder\'s own addresses', size == (1280, 544, 640, 272, 640, 272), size)
check('layer: NV21, BT.709', (fmt, space) == (0x4d, 0x101), (hex(fmt), hex(space)))
check('layer: cropped to the picture', [c >> 32 for c in crop] == [0, 0, 1280, 524], crop)
check('layer: opaque, the decoder\'s buffer', b[5] == 1 and b[6] == 255 and 100 <= fd <= 103, b[:16])
p.send_signal(signal.SIGTERM); p.wait(5)
check('demo: stopped by hand: layer off', layers()[0, 0][0xd0] == 0)

p = subprocess.Popen(RX + ['demo', '20'], stdout=subprocess.PIPE)
time.sleep(1)
subprocess.run(['pkill', '-9', '-x', 'worker'])
text = p.communicate(timeout=10)[0].decode()
check('worker killed: rx368 takes the layer off', layers()[0, 0][0xd0] == 0 and 'FAIL picture' in text, text)
p = subprocess.Popen(RX + ['demo', '20'], stdout=subprocess.PIPE)
time.sleep(1)
p.kill(); p.wait(); time.sleep(.5)
check('rx368 killed: the worker takes the layer off', layers()[0, 0][0xd0] == 0)
p = subprocess.Popen(RX + ['demo', '20'], env={**os.environ, 'FAKE_CEDAR_HANG': '1'}, stdout=subprocess.PIPE)
text = p.communicate(timeout=15)[0].decode()
check('decoder hangs: given up, layer off', layers()[0, 0][0xd0] == 0 and 'FAIL picture' in text, text)
put(0, 0, 1, 4)
os.makedirs(RUN, exist_ok=True); open(RUN + '/layer', 'w').write('0 0\n')
code, text = rx('clear')
check('clear: a layer left behind is taken off', layers()[0, 0][0xd0] == 0 and code == 0, text)

# ---- the Bluetooth chip ----
LOCAL, PHONE, OTHER = '0A:11:22:33:44:55', 'A4:55:66:77:88:99', 'A4:01:02:03:04:05'
seen = []
speak = threading.Event(); speak.set()


def wire(mac): return bytes(int(x, 16) for x in reversed(mac.split(':')))


def chip(fd):
    buf = b''
    def event(code, body): os.write(fd, bytes([4, code, len(body)]) + body)
    def done(op, ret=b''): event(0x0e, bytes([1, op & 255, op >> 8, 0]) + ret)
    while True:
        try: buf += os.read(fd, 4096)
        except OSError: return
        while len(buf) >= 4 and len(buf) >= 4 + buf[3]:
            op, arg, buf = buf[1] | buf[2] << 8, buf[4:4 + buf[3]], buf[4 + buf[3]:]
            seen.append(op)
            if not speak.is_set(): continue
            if op == 0x1001: done(op, struct.pack('<BHBHH', 12, 1, 12, 2875, 1))
            elif op == 0x1009: done(op, wire(LOCAL))
            elif op == 0x1005: done(op, struct.pack('<HBHH', 1021, 64, 8, 8))   # buffers: ACL, SCO
            elif op == 0x0401:
                event(0x0f, bytes([0, 1, 1, 4]))
                for m in (PHONE, OTHER):      # class of device: phone
                    event(0x02, bytes([1]) + wire(m) + bytes([1, 0, 0, 0x0c, 0x02, 0x7a, 0, 0]))
                event(0x01, b'\0')
            elif op == 0x0419:
                event(0x0f, bytes([0, 1, 0x19, 4]))
                name = 'iPhone ของแม่'.encode() if arg[:6] == wire(PHONE) else b'Other'
                event(0x07, b'\0' + arg[:6] + name.ljust(248, b'\0'))
            else: done(op)


master, slave = pty.openpty()
tty.setraw(slave)
os.symlink(os.ttyname(slave), '/dev/ttyS1')
threading.Thread(target=chip, args=(master,), daemon=True).start()

code, text = rx('scan')
check('scan: another program has the port: nothing sent', 'FAIL BLUETOOTH' in text or code == 0, text)
code, text = rx('scan')
check('scan: lists phones with names', code == 0 and f'PHONE {PHONE} iPhone ของแม่\n' in text and f'PHONE {OTHER} Other\n' in text, text)
check('use: refuses an address the scan did not see', rx('use', 'A4:09:09:09:09:09')[0] == 1)
check('use: refuses the dash\'s own address', rx('use', LOCAL)[0] == 1)
check('use: takes a phone from the scan', rx('use', PHONE)[0] == 0 and open(DATA + '/phone').read() == f'{LOCAL} {PHONE}\n')
speak.clear()
code, text = rx('scan')
check('scan: a silent chip is reported', code == 1 and 'BLUETOOTH_SILENT' in text, text)
speak.set()

# ---- probe ----
code, text = rx('probe')
check('probe: no hotspot is said', 'HOTSPOT HOTSPOT_OFF' in text and code == 1, text)
open(T + '/h.c', 'w').write('#include <unistd.h>\nint main(void){for(;;)pause();}')
subprocess.run(['cc', T + '/h.c', '-o', '/usr/bin/hostapd'], check=True)
open('/usr/bin/hostapd_cli', 'w').write('#!/bin/sh\nprintf "Selected\\nstate=ENABLED\\nchannel=36\\nbssid[0]=0a:11:22:33:44:56\\nssid[0]=ZT368-TEST\\n"\n')
os.chmod('/usr/bin/hostapd_cli', 0o755)
open(T + '/hostapd.conf', 'w').write('interface=wlan0\nssid=ZT368-TEST\nwpa_passphrase=correct horse\n')
os.chmod(T + '/hostapd.conf', 0o666)          # as the dash's own files are
ap = subprocess.Popen(['/usr/bin/hostapd', T + '/hostapd.conf'])
time.sleep(.2)
code, text = rx('probe')
check('probe: all there', code == 0 and text.endswith('OK\n') and 'HOTSPOT ok' in text and 'DECODER ok' in text and
      f'BLUETOOTH ok hci 12 maker 2875 address {LOCAL}' in text and 'SCREEN ok channel 0 z 4' in text and 'MFI none' in text, text)
check('probe: lists the dashboard\'s layer', 'LAYER 2.0 z 3' in text, text)
check('probe: the password is not printed', 'correct horse' not in text, text)

# ---- the page and the keys ----
server = socket.create_server(('127.0.0.1', 7790))
clients = []


def accept():
    while True:
        try: c = server.accept()[0]
        except OSError: return
        clients.append(c)


def alive():                                    # as zt_keyd does; without it the page counts as closed
    while True:
        for c in clients:
            try: c.sendall(b'ALIVE\n')
            except OSError: pass
        time.sleep(3)


threading.Thread(target=accept, daemon=True).start()
threading.Thread(target=alive, daemon=True).start()


def say(line): clients[-1].sendall((line + '\n').encode())
def stage():
    try: return open(RUN + '/status').read()
    except OSError: return ''
def wait(what, seconds=8):
    end = time.time() + seconds
    while time.time() < end:
        if what(): return True
        time.sleep(.05)
    return False


# the hotspot's own address, on a network that leads nowhere
if subprocess.run(['ip', 'link', 'add', 'wlan0', 'type', 'dummy']).returncode: sys.exit('no wlan0: modprobe dummy')
subprocess.run('ip addr add 192.168.3.1/24 dev wlan0 && ip link set wlan0 multicast on up', shell=True, check=True)
runlog = open(T + '/run.log', 'w+b')
p = subprocess.Popen(RX + ['run'], stdout=runlog, stderr=runlog)
wait(lambda: clients)
say('ZTKEYD 8\nSTATUS ready\nMODE 1')
seen.clear()
check('run: waits for the page', wait(lambda: 'WAIT_PAGE' in stage()), stage())
time.sleep(1)
check('run: nothing sent to the chip before the page is open', not seen, seen)
say('MODE 4')
check('run: no identity: says so', wait(lambda: 'NEED_MFI' in stage()), stage())
check('run: and still nothing sent', not seen, seen)

# a made-up identity: a P-256 key and a self-signed certificate in a PKCS#7 bag
os.makedirs(DATA + '/mfi')
subprocess.run('openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out key.pem && '
               'openssl req -new -x509 -key key.pem -subj /CN=test -days 30 -out c.pem 2>/dev/null && '
               'openssl crl2pkcs7 -nocrl -certfile c.pem -outform DER -out certificate.p7b && rm c.pem',
               shell=True, check=True, cwd=DATA + '/mfi')
check('run: with one it calls the phone', wait(lambda: 0x0405 in seen, 25), (stage(), [hex(s) for s in seen]))
say('MODE 1')
p.send_signal(signal.SIGTERM)
code = p.wait(15)
runlog.seek(0); text = runlog.read().decode()
check('run: ends when told', code == 0 and text.endswith('OK\n'), text)
check('run: nothing left running', subprocess.run(['pgrep', '-f', 'mdnsd|rx368-test/worker'], stdout=subprocess.PIPE).stdout == b'')
check('run: no password or key in the log', 'correct horse' not in text and 'PRIVATE' not in text, text)
check('run: the port is reset at the end', seen and seen[-1] == 0x0c03, [hex(s) for s in seen[-4:]])
rx('scan'); os.makedirs(DATA + '/pair', exist_ok=True); open(DATA + '/pair/x', 'w').close()
rx('use', OTHER)
check('use: another phone: the old pairing is gone', not os.listdir(DATA + '/pair'))

# ---- settings ----
for name, text_, good in (('good', '# c\narea=0,66,1280,496\npage=4\nkey=J1 SHORT up\nkey=OK LONG none\n', True),
                          ('odd size', 'area=0,66,1279,496\n', False), ('off the screen', 'area=0,66,1280,700\n', False),
                          ('unknown key', 'key=J9 SHORT up\n', False), ('unknown word', 'colour=red\n', False),
                          ('page 0', 'page=0\n', False)):
    open(T + '/conf', 'w').write(text_)
    check('settings: ' + name, (rx('-c', T + '/conf', 'clear')[0] == 0) == good)

ap.kill(); server.close(); subprocess.run(['ip', 'link', 'del', 'wlan0'])
for path in made:
    if os.path.isdir(path): shutil.rmtree(path)
    elif os.path.lexists(path): os.remove(path)
shutil.rmtree('/usr/lib/cedarx'); shutil.rmtree(RUN, ignore_errors=True)
if not failures: shutil.rmtree(T)
print('all passed' if not failures else f'{failures} failed')
sys.exit(bool(failures))
