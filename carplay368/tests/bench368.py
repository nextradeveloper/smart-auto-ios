# SPDX-License-Identifier: AGPL-3.0-or-later
"""The machine the tests run on: an ARM64 Linux 6.1 as root, with nothing of a real dash.

The programs run as they are shipped, in a folder that holds the dash's own C library (from your
own backup of a 368G) and in a network of their own. The dash's hardware is stood in for by
dash_kernel (display, its memory, the page) and fake_cedar.c (decoder).

  DASH_ROOT   that folder, with /lib and /usr/lib of the dash (default /opt/dash)
  BUILD       the folder with rx368, worker368 and bonjour/mdnsd (default ../build)
  WORK        where the stand-ins are built (default /root/bench368)
"""
import ctypes
import fcntl, mmap, os, re, shutil, signal, socket, struct, subprocess, sys, threading, time, tty
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.environ.get('DASH_ROOT', '/opt/dash')
BUILD = os.environ.get('BUILD', os.path.join(HERE, '..', 'build'))
WORK = os.environ.get('WORK', '/root/bench368')
PROC = '/proc/dash368/'
DECODED = WORK + '/decoded.i420'
RUN = ROOT + '/tmp/carplay368-run'
DATA = ROOT + '/data/carplay368'
NET = 'dash'

sys.path.insert(0, HERE)
import screen368                                             # noqa: E402

# SMALL=1: the screen of a 368K. The iPhone's picture is the same, and is made to fit.
SMALL = screen368.SIZE[0] == 1024
# ETC=1: a dash with a joystick, whose bars are elsewhere on the same screen as a 368G's, and lamps at the sides.
ETC = os.environ.get('ETC') == '1' and not SMALL
DASHBOARD = (1, 0, 5, (0, 0) + screen368.SIZE, 'ff203040')
AREA = (0, 84, 1024, 396) if SMALL else (96, 76, 1088, 504) if ETC else (0, 94, 1280, 496)
WINDOW = (0, 60, 1024, 420) if SMALL else AREA
MIRROR = (0, 60, 1024, 420) if SMALL else (0, 65, 1280, 535)     # the layer of a phone the dash mirrors
PICTURE = AREA[2:] if ETC else (1280, 496)     # phone368.PICTURE
CLOSE = 6 if SMALL else 1                                    # rounding; places between samples are 128ths (test_pixels368.c)
with open('/sys/module/dash368_kernel/parameters/small', 'w') as f: f.write(str(int(SMALL)))

JOY = 'JOY 00\n' if ETC else ''                                 # zt_keyd's hello
failures = []


def check(name, ok, detail=''):
    if not ok: failures.append(name)
    print(('ok   ' if ok else 'FAIL ') + name + ('' if ok else '\n       ' + str(detail)[:1500].replace('\n', '\n       ')), flush=True)
    return ok


def finish():
    print('all passed' if not failures else f'{len(failures)} failed: ' + ', '.join(failures))
    sys.exit(bool(failures))


def wait(what, seconds=8.0, every=.02):
    """What `what` answers when it is true, or its last answer."""
    end = time.time() + seconds
    while True:
        got = what()
        if got or time.time() > end: return got
        time.sleep(every)


def sh(command, **k):
    return subprocess.run(command, shell=True, check=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k).stdout.decode()


def read(path, default=''):
    try: return open(path, encoding='utf-8', errors='replace').read()
    except OSError: return default


# ---- the machine ----

def newer(target, *sources):
    return os.path.exists(target) and all(os.path.getmtime(target) >= os.path.getmtime(s) for s in sources)


def prepare():
    if os.uname().machine != 'aarch64' or os.path.exists('/dev/disp') and not os.path.exists(PROC): sys.exit('not a test machine')
    os.makedirs(WORK, exist_ok=True)
    src = os.path.join(HERE, '..', 'src')
    k = HERE + '/dash_kernel/dash368_kernel.c'
    if not newer(WORK + '/k/dash368_kernel.ko', k):
        shutil.copytree(HERE + '/dash_kernel', WORK + '/k', dirs_exist_ok=True)
        sh(f'make -C {WORK}/k')
        if os.path.exists(PROC):
            kill(signal.SIGKILL, 'rx368', 'worker368', 'mdnsd368')
            for n in range(16): paint_off(n // 4, n % 4)         # a picture that is on keeps the module
            time.sleep(.2)
            sh('rmmod dash368_kernel')
    if not os.path.exists(PROC): sh(f'insmod {WORK}/k/dash368_kernel.ko')
    jobs = [
        (WORK + '/libvdecoder.so', [HERE + '/fake_cedar.c', HERE + '/fake_cedar.h'], ['-shared', '-fPIC', '-O1', '-Wall', '-Wextra']),
        (WORK + '/h264d368', [HERE + '/h264d368.c', HERE + '/fake_cedar.h'], ['-O2', '-lavcodec', '-lavutil', '-lpthread']),
        (WORK + '/paint368', [HERE + '/paint368.c', src + '/rx368/disp368.c'], ['-O1', '-static', '-I' + src + '/rx368']),
    ]
    for target, sources, flags in jobs:
        if newer(target, *sources): continue
        subprocess.run(['pkill', '-x', os.path.basename(target)[:15]])
        subprocess.run(['cc', '-o', target, *[s for s in sources if s.endswith('.c')], *flags], check=True)
    for d in ('dev', 'proc', 'tmp', 'run', 'usr/bin', 'usr/lib/cedarx', 'data', 'etc/init.d'): os.makedirs(f'{ROOT}/{d}', exist_ok=True)
    os.chmod(ROOT + '/tmp', 0o1777)
    if not os.path.ismount(ROOT + '/proc'): sh(f'mount -t proc proc {ROOT}/proc')
    os.makedirs(ROOT + '/sys', exist_ok=True)
    if not os.path.ismount(ROOT + '/sys'): sh(f'mount -t sysfs -o ro sysfs {ROOT}/sys')
    if not os.path.ismount(ROOT + '/dev'):
        sh(f'mount -t tmpfs -o mode=755 tmpfs {ROOT}/dev && mkdir {ROOT}/dev/pts && '
           f'mount -t devpts -o newinstance,ptmxmode=0666,mode=620 devpts {ROOT}/dev/pts && ln -s pts/ptmx {ROOT}/dev/ptmx')
        for name, minor in (('null', 3), ('zero', 5), ('random', 8), ('urandom', 9)):
            sh(f'mknod -m 666 {ROOT}/dev/{name} c 1 {minor}')
    for line in open('/proc/misc'):
        minor, name = line.split()
        if name in ('disp', 'ion', 'dash368-fb0'):
            at = f'{ROOT}/dev/' + name.replace('dash368-', '')
            subprocess.run(['rm', '-f', at])
            sh(f'mknod -m 666 {at} c 10 {minor}')
    for a, b in ((BUILD + '/rx368', 'usr/bin/rx368'), (BUILD + '/worker368', 'usr/bin/worker368'),
                 (BUILD + '/bonjour/mdnsd', 'usr/bin/mdnsd368'), (WORK + '/paint368', 'usr/bin/paint368'),
                 (WORK + '/libvdecoder.so', 'usr/lib/cedarx/libvdecoder.so'), (WORK + '/libvdecoder.so', 'usr/lib/cedarx/libawh264.so')):
        put(a, f'{ROOT}/{b}')
    if subprocess.run(['ip', 'netns', 'add', NET], stderr=subprocess.DEVNULL).returncode == 0:
        sh(f'ip -n {NET} link set lo up')
    if subprocess.run(['pgrep', '-x', 'h264d368'], stdout=subprocess.DEVNULL).returncode:
        subprocess.Popen(in_net(WORK + '/h264d368', DECODED), cwd=WORK, start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=open(WORK + '/h264d.log', 'w'))


def put(a, b):
    """A copy under a new inode: the old program may still be running."""
    if os.path.exists(b) and open(a, 'rb').read() == open(b, 'rb').read(): return
    shutil.copy(a, b + '.new')
    os.chmod(b + '.new', 0o755)
    os.rename(b + '.new', b)


# ---- programs on the dash ----

def in_net(*args):
    """Not `ip netns exec`: its mounts are its own, and the dash's programs look at each other in /proc."""
    return ['nsenter', f'--net=/run/netns/{NET}', *args]


def on_dash(*args): return in_net('chroot', ROOT, *args)


def start(*args, env=None, **k):
    k.setdefault('stdout', subprocess.PIPE)
    return subprocess.Popen(on_dash('/usr/bin/rx368', *args), stderr=subprocess.STDOUT, env={**os.environ, **(env or {})}, **k)


def rx(*args, timeout=50, env=None):
    p = start(*args, env=env)
    text = p.communicate(timeout=timeout)[0].decode()
    return p.returncode, text


def pids(name): return [int(x) for x in subprocess.run(['pgrep', '-x', name], stdout=subprocess.PIPE).stdout.split()]


def kill(number, *names):
    for name in names:
        for pid in pids(name):
            try: os.kill(pid, number)
            except ProcessLookupError: pass


# ---- the screen ----

def paint(channel, layer, z, at, colour, *alpha):
    sh(' '.join(on_dash('/usr/bin/paint368', str(channel), str(layer), str(z), ','.join(map(str, at)), colour, *map(str, alpha))))


def paint_off(channel, layer=0): sh(' '.join(on_dash('/usr/bin/paint368', 'off', str(channel), str(layer))))


def colour(text): return [int(text[i:i + 2], 16) for i in (6, 4, 2)]         # AARRGGBB to B, G, R


def errors(): return read(PROC + 'errors')


def number(name): return int(re.search(rf'^{name} (\d+)', read(PROC + 'numbers'), re.M)[1])


def memory(): return number('memory')


def ghost(channel):
    """A layer without a size that is on, as reports show it: what mixed up requests leave behind."""
    l = bytearray(0xe0)
    struct.pack_into('<I', l, 0, 1)          # no memory
    struct.pack_into('<i', l, 0xac, -1)
    struct.pack_into('<III', l, 0xd0, 1, channel, 0)
    at = ctypes.create_string_buffer(bytes(l), len(l))
    with open(f'{ROOT}/dev/disp', 'rb', buffering=0) as f:
        fcntl.ioctl(f, 0x49, struct.pack('<4Q', 0, ctypes.addressof(at), 1, 0))


class Page:
    """The Launcher's Connection page in /dev/fb0. While it mirrors a phone the middle is see-through."""
    LINE, ROWS = screen368.SIZE[0] * 4, screen368.SIZE[1]
    MIDDLE = AREA[1] * LINE, (AREA[1] + AREA[3]) * LINE

    def __init__(self):
        self.file = open('/dev/dash368-fb0', 'r+b', buffering=0)
        self.memory = mmap.mmap(self.file.fileno(), self.LINE * self.ROWS * 2)

    def draw(self, half, phone):
        at, to = (n + half * self.ROWS * self.LINE for n in self.MIDDLE)
        self.memory[at:to] = (b'\0\0\0\0' if phone else b'\0\0\0\xff') * ((to - at) // 4)

    def show(self, half):
        view = bytearray(160)                    # struct fb_var_screeninfo, with yoffset at 20
        fcntl.ioctl(self.file, 0x4600, view)
        struct.pack_into('I', view, 20, half * self.ROWS)
        fcntl.ioctl(self.file, 0x4606, view)

    def set(self, phone, half=0):
        """Shown is this one; the half that is not shown holds the opposite."""
        self.draw(half, phone)
        self.draw(1 - half, not phone)
        self.show(half)

    def play(self, seconds, phone=False):
        """As the Launcher draws, picture after picture: it clears the half that is not shown, and paints it."""
        end, half = time.time() + seconds, 0
        while time.time() < end:
            half = 1 - half
            self.draw(half, True)
            time.sleep(.003)
            self.draw(half, phone)
            self.show(half)
            time.sleep(.012)


def page(phone, half=0): Page().set(phone, half)


def clean_screen(mirror=True):
    """Only what the dash had on in the report of the owner's bike: the dashboard, and under it the
    layer for a mirrored phone, fully opaque. On the page there is no phone."""
    kill(signal.SIGKILL, 'rx368', 'worker368', 'mdnsd368')
    open(PROC + 'refuse', 'w').write('0')
    for c in range(4):
        for n in range(4): paint_off(c, n)
    paint(*DASHBOARD)
    if mirror: paint(0, 0, 0, MIRROR, 'ff000000', 1, 255)
    page(False)
    time.sleep(.05)
    open(PROC + 'errors', 'w').write('clear')
    shutil.rmtree(RUN, ignore_errors=True)
    open(DECODED, 'w').close()


def outside_picture(screen):
    """Every dashboard pixel outside the phone survives, including rear ABS. Only hide the QR strip."""
    x, y, w, h = AREA
    expected = np.empty_like(screen)
    expected[:] = colour(DASHBOARD[4])
    if SMALL: expected[64:84, 355:670] = 0
    expected[y:y+h, x:x+w] = screen[y:y+h, x:x+w]
    return bool((expected == screen).all())


def carplay():
    """CarPlay's layer: the one that is neither the dashboard nor the mirrored phone, by the note of the picture process."""
    text = read(RUN + '/layer').split()
    return screen368.layers().get((int(text[0]), int(text[1]))) and (int(text[0]), int(text[1])) if text else None


def decoded(width, height):
    n = width * height * 3 // 2
    d = open(DECODED, 'rb').read()
    return [d[i * n:(i + 1) * n] for i in range(len(d) // n)]


def newest(width, height, bt709=False, full=False, to=None):
    """The last picture the decoder gave, in the display's colours."""
    n = width * height * 3 // 2
    with open(DECODED, 'rb') as f:
        f.seek(0, 2)
        if f.tell() < n: return None
        f.seek(f.tell() // n * n - n)
        return screen368.colours(f.read(n), width, height, bt709, full, to)


# ---- the other devices and programs of the dash ----

def serial_port(name='ttyS1'):
    """A pty in place of a serial port of the dash: its other end, and the end itself, kept open."""
    end = os.open(ROOT + '/dev/pts/ptmx', os.O_RDWR | os.O_NOCTTY)
    number = struct.unpack('i', fcntl.ioctl(end, 0x80045430, bytes(4)))[0]
    fcntl.ioctl(end, 0x40045431, bytes(4))
    port = os.open(f'{ROOT}/dev/pts/{number}', os.O_RDWR | os.O_NOCTTY)
    tty.setraw(port)
    at = f'{ROOT}/dev/{name}'
    while subprocess.run(['umount', at], stderr=subprocess.DEVNULL).returncode == 0: pass
    if os.path.lexists(at): os.remove(at)
    open(at, 'w').close()
    sh(f'mount --bind {ROOT}/dev/pts/{number} {at}')
    return end, port


class Keyd:
    """zt_keyd as its clients see it: hello, then what changes, and ALIVE every five seconds."""

    def __init__(self, mode=1):
        self.now, self.clients, self.speaking = mode, [], True
        ready = threading.Event()

        def serve():
            from phone368 import enter_net
            enter_net(NET)
            self.server = socket.create_server(('0.0.0.0', 7790))
            ready.set()
            while True:
                try: c = self.server.accept()[0]
                except OSError: return
                c.sendall(f'ZTKEYD 8\nPROFILES 3\nSTATUS ready\nMODE {self.now}\n{JOY}TURN off\nDATA odo=1234 spd=0\n'.encode())
                self.clients.append(c)

        def alive():
            while True:
                time.sleep(5)
                if self.speaking: self.say('ALIVE')
        for f in (serve, alive): threading.Thread(target=f, daemon=True).start()
        ready.wait(5)

    def say(self, *lines):
        for c in list(self.clients):
            try: c.sendall(''.join(l + '\n' for l in lines).encode())
            except OSError: self.clients.remove(c)

    def mode(self, n):
        self.now = n
        self.say(f'MODE {n}')

    def key(self, name, length='SHORT'):
        """As zt_keyd reports one press: the byte, the key, and the byte at rest."""
        raw = 'JOY' if name[0] == 'J' else 'RAW'
        names = ('J1', 'J2', 'J3', 'J4') if raw == 'JOY' else ('MOD', 'SET', 'OK', 'BACK')
        self.say('%s %02x' % (raw, (1 if length == 'SHORT' else 2) << 2 * names.index(name)), f'KEY {name} {length}', f'{raw} 00')

    def close(self):
        self.server.shutdown(socket.SHUT_RDWR); self.server.close()
        for c in self.clients: c.close()
        self.clients = []


HOSTAPD_CLI = r"""
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
static char text[8192];
static ssize_t ask(int s, const char *what) {
    if (send(s, what, strlen(what), 0) < 0) return -1;
    ssize_t n = recv(s, text, sizeof text - 1, 0);
    text[n > 0 ? n : 0] = 0;
    return n;
}
int main(int c, char **v) {   /* hostapd_cli -p <folder> -i <interface> status|all_sta */
    struct sockaddr_un a = {.sun_family = AF_UNIX}, me = {.sun_family = AF_UNIX};
    if (c != 6 || strcmp(v[1], "-p") || strcmp(v[3], "-i") || (strcmp(v[5], "status") && strcmp(v[5], "all_sta"))) return 255;
    snprintf(a.sun_path, sizeof a.sun_path, "%s/%s", v[2], v[4]);
    int s = socket(AF_UNIX, SOCK_DGRAM, 0);
    ssize_t n = -1;
    if (!bind(s, (void *)&me, offsetof(struct sockaddr_un, sun_path)) && !connect(s, (void *)&a, sizeof a))
        n = ask(s, *v[5] == 's' ? "STATUS" : "STA-FIRST");
    if (n < 0) {
        printf("Failed to connect to hostapd - wpa_ctrl_open: %s\n", "No such file or directory");
        return 255;
    }
    if (*v[5] == 's') return !n || write(1, text, (size_t)n) < 0;
    for (char next[32]; n > 0 && strncmp(text, "FAIL", 4) && strncmp(text, "UNKNOWN", 7); n = ask(s, next)) {
        if (write(1, text, (size_t)n) < 0) return 1;
        snprintf(next, sizeof next, "STA-NEXT %.17s", text);
    }
    return 0;
}
"""


class Hotspot:
    """The dash's own Wi-Fi, with its settings file as JCE_ECMS writes it, and the radio of a phone, on mac80211_hwsim."""
    SSID, PASSWORD = 'ZONTES-368G-TEST', 'correct horse 368'
    CONF = """interface=wlan0
ctrl_interface={control}
ssid={ssid}
channel=36
wpa=2
wpa_passphrase={password}
driver=nl80211
beacon_int=100
hw_mode=a
{extra}wpa_key_mgmt=WPA-PSK
wpa_pairwise=CCMP
max_num_sta=8
wpa_group_rekey=86400
vendor_elements=dd3000a0400000020021020961726B6D6963726F0003064C696E75780004030102030606ffffffffffff070656fadde250c0
preamble=1
wmm_enabled=1
"""

    def __init__(self, phone_net='phone'):
        subprocess.run(['ip', 'netns', 'add', phone_net], stderr=subprocess.DEVNULL)
        sh(f'ip -n {phone_net} link set lo up')
        if 'wlan0' not in subprocess.run(['ip', '-n', NET, 'link'], stdout=subprocess.PIPE).stdout.decode():
            sh('modprobe -r mac80211_hwsim; modprobe mac80211_hwsim radios=2; iw reg reload; iw reg set US; sleep 1')
            phys = sorted(os.listdir('/sys/class/ieee80211'))
            for phy, net in zip(phys[-2:], (NET, phone_net)):
                name = os.listdir(f'/sys/class/ieee80211/{phy}/device/net')[0]
                sh(f'ip link set {name} down; iw phy {phy} set netns name {net}; ip -n {net} link set {name} name wlan0')
        sh(f'ip -n {NET} addr flush dev wlan0; ip -n {NET} addr add 192.168.3.1/24 dev wlan0; ip -n {NET} link set wlan0 up; '
           f'ip -n {NET} route replace 224.0.0.0/4 dev wlan0')
        put('/usr/sbin/hostapd', ROOT + '/usr/bin/hostapd')
        cli = WORK + '/hostapd_cli'
        if read(cli + '.c') != HOSTAPD_CLI or not os.path.exists(cli):
            open(cli + '.c', 'w').write(HOSTAPD_CLI)
            sh(f'cc -static -D_GNU_SOURCE -o {cli} {cli}.c')
        put(cli, ROOT + '/usr/bin/hostapd_cli')
        self.ap = self.dhcp = None
        self.start()

    def start(self):
        kill(signal.SIGKILL, 'hostapd', 'udhcpd')
        text = dict(ssid=self.SSID, password=self.PASSWORD)
        with open(ROOT + '/tmp/hostapd.conf', 'w') as f: f.write(self.CONF.format(control='/var/run/hostapd', extra='wme_enabled=1\n', **text))
        with open('/tmp/hostapd.conf', 'w') as f: f.write(self.CONF.format(control=ROOT + '/run/hostapd', extra='country_code=US\nieee80211d=1\n', **text))
        shutil.rmtree(ROOT + '/run/hostapd', ignore_errors=True)
        self.ap = subprocess.Popen(in_net(ROOT + '/usr/bin/hostapd', '/tmp/hostapd.conf'), stdout=open(WORK + '/hostapd.log', 'w'), stderr=subprocess.STDOUT)
        with open(WORK + '/udhcpd.conf', 'w') as f:
            f.write(f'start 192.168.3.20\nend 192.168.3.60\ninterface wlan0\nlease_file {WORK}/leases\npidfile {WORK}/udhcpd.pid\noption subnet 255.255.255.0\noption router 192.168.3.1\noption lease 864000\n')
        open(WORK + '/leases', 'a').close()
        self.dhcp = subprocess.Popen(in_net('udhcpd', '-f', WORK + '/udhcpd.conf'), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if not wait(lambda: 'AP-ENABLED' in read(WORK + '/hostapd.log'), 10): sys.exit('no hotspot: ' + read(WORK + '/hostapd.log')[-500:])

    def stop(self):
        kill(signal.SIGKILL, 'hostapd', 'udhcpd')
        shutil.rmtree(ROOT + '/run/hostapd', ignore_errors=True)


def identity(folder, name='SMART AUTO TEST ONLY'):
    """A throw-away accessory identity in the two files the app sends; its certificate, to be told apart by."""
    os.makedirs(folder, mode=0o700, exist_ok=True)
    sh(f"""cd {folder} && openssl ecparam -name prime256v1 -genkey -noout | openssl pkcs8 -topk8 -nocrypt -out key.pem &&
        openssl req -new -x509 -key key.pem -subj "/CN={name}" -days 30 -out c.pem 2>/dev/null &&
        openssl crl2pkcs7 -nocrl -certfile c.pem -outform DER -out certificate.p7b && rm c.pem && chmod 600 *""")
    from cryptography.hazmat.primitives.serialization import pkcs7
    return pkcs7.load_der_pkcs7_certificates(open(folder + '/certificate.p7b', 'rb').read())[0]


def stage():
    m = re.search(r'"stage":"([A-Z0-9_]+)"', read(RUN + '/status'))
    return m[1] if m else ''
