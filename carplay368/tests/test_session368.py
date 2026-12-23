# SPDX-License-Identifier: AGPL-3.0-or-later
"""Whole CarPlay sessions between the shipped programs and the test phone (phone368.py): Bluetooth
pairing, the identity, the Wi-Fi hand-over, AirPlay, the picture on the screen, the keys.
Needs what bench368.py needs, and hostapd, wpa_supplicant, busybox (udhcpc), udhcpd, iw, wireless-regdb,
ffmpeg and mac80211_hwsim. As root:
    python3 tests/test_session368.py [part ...]
"""
import os, re, shutil, signal, sys, time

import bench368 as b
import phone368 as ph
import screen368
from bench368 import AREA, DASHBOARD, RUN, check, colour, read, stage, wait

PAGE = 4                                     # the dash's Connection page
SCALE = float(os.environ.get('SLOW', '1'))   # a slow test machine: more time for the phone's own work
REST = b'\0\0\0\0'
CONF = b.ROOT + '/etc/carplay368.conf'


class Dash:
    """The dash with its hotspot, its chip and its key reader, and the owner's phone beside it."""

    def __init__(self):
        b.prepare()
        b.clean_screen()
        shutil.rmtree(b.DATA, ignore_errors=True)
        if os.path.exists(CONF): os.remove(CONF)
        self.hotspot = b.Hotspot()
        self.certificate = b.identity(b.DATA + '/mfi')
        self.end, self.port = b.serial_port()
        self.phone = ph.Phone(name='iPhone ของแม่', accepts=self.certificate)
        self.chip = ph.Bluetooth(self.end, [self.phone, ph.Phone('Other', 'A4:01:02:03:04:05')])
        self.keyd = b.Keyd()
        self.run = None

    def start(self, **k):
        self.log = open(b.WORK + '/run.log', 'w')
        self.run = b.start('run', stdout=self.log, **k)

    def text(self): return read(b.WORK + '/run.log')

    def stages(self, since=0): return re.findall(r'^STAGE (\w+)', self.text()[since:], re.M)

    def stop(self):
        """The receiver ends as at a service stop. Its answer."""
        if not self.run: return 0
        b.kill(signal.SIGTERM, 'rx368')
        code = self.run.wait(25)
        self.run = None
        wait(lambda: not self.phone.air or self.phone.air.over, 5)
        return code

    def scan(self):
        self.phone.discoverable = True
        try: return b.rx('scan')
        finally: self.phone.discoverable = False

    def open(self, **k):
        """A session, whatever was before: the phone is chosen, the program runs, the page is open."""
        if not os.path.exists(b.DATA + '/phone'):
            self.stop()
            self.scan(); b.rx('use', self.phone.mac)
        if not self.run: self.start(**k)
        self.keyd.mode(PAGE)
        if not self.up(): sys.exit('no session: ' + self.told())
        return self.phone.air

    def up(self, seconds=60):
        """The phone's screen session is open."""
        return wait(lambda: self.phone.air and self.phone.air.playing.is_set(), seconds * SCALE)

    def told(self): return self.text()[-700:] + '\n' + '\n'.join(map(str, self.phone.log[-16:]))


def right_picture(clip, whole=False):
    """What the screen must show of a film's last picture."""
    return screen368.colours(clip.final_whole if whole else clip.final, clip.width, clip.height, clip.color == 'bt709', False)


def area_of(screen, area=AREA): return screen[area[1]:area[1] + area[3], area[0]:area[0] + area[2]]


def shown(clip, area=AREA, whole=False):
    """How far the screen is from the right picture; 1 is rounding."""
    s = area_of(screen368.screen(), area)
    want = right_picture(clip, whole)
    return screen368.difference(s, want) if s.shape == want.shape else 999


def becomes(clip, seconds=20, whole=False, area=AREA):
    """`whole`: the last picture as the phone sends it again when the dash asks for a whole one."""
    return wait(lambda: b.carplay() and shown(clip, area, whole) <= 1, seconds * SCALE, .1)


def dashboard_only():
    s = screen368.screen()
    return bool((s == colour(DASHBOARD[4])).all())


def gone(seconds):
    """How long until nothing covers the dashboard, or None."""
    t = time.time()
    return time.time() - t if wait(lambda: not {(2, 0), (3, 0)} & set(screen368.layers()), seconds, .005) else None


def fds(): return {n: [len(os.listdir(f'/proc/{p}/fd')) for p in b.pids(n)] for n in ('rx368', 'worker368', 'mdnsd368')}


def part_first(d):
    d.start()
    check('waits for the page', wait(lambda: stage() == 'WAIT_PAGE', 10), d.told())
    time.sleep(1)
    check('nothing is sent to the chip before the page is open', not d.chip.seen, [hex(x) for x in d.chip.seen])
    d.keyd.mode(PAGE)
    check('no phone chosen: says so', wait(lambda: stage() == 'NEED_PHONE', 5), d.told())
    d.keyd.mode(1)
    check('ends when told', d.stop() == 0 and d.text().endswith('OK\n'), d.text())
    code, text = d.scan()
    check('the phone is found, with its name', code == 0 and f'PHONE {d.phone.mac} iPhone ของแม่\n' in text and 'Other' not in text, text)
    check('the phone is chosen', b.rx('use', d.phone.mac)[0] == 0)
    d.start()
    d.keyd.mode(PAGE)
    if not check('page opened: the phone\'s screen session opens', d.up(), d.told()): return
    check('in the order an iPhone wants', wait(lambda: [s for s in d.stages() if s != 'WAIT_PAGE'] ==
          ['BLUETOOTH', 'BLUETOOTH', 'IAP2_READY', 'AUTHENTICATED', 'WAIT_WIFI', 'CONTROL', 'WIFI_IAP2'], 5), d.stages())
    check('the phone was asked to pair, once', len(d.phone.said('bluetooth number')) == 1 and len(d.phone.said('carplay paired')) == 1, d.told())
    check('the screen offered is the space between the dash\'s strips', d.phone.air.size == (AREA[2], AREA[3]), d.phone.air.size)
    check('nothing covers the dashboard before the phone sends a picture', dashboard_only(), screen368.layers())
    clip = ph.Clip(b.WORK, 'first')
    d.phone.air.show(clip)
    check('the film ends on the right picture, pixel by pixel', becomes(clip), (shown(clip), d.told()))
    check('every picture was decoded', len(b.decoded(clip.width, clip.height)) == len(clip.pictures), (len(b.decoded(clip.width, clip.height)), len(clip.pictures)))
    s = screen368.screen()
    check('nothing outside the area', bool((s[:AREA[1]] == colour(DASHBOARD[4])).all() and (s[AREA[1] + AREA[3]:] == colour(DASHBOARD[4])).all()))
    check('the state says so', stage() == 'PICTURE' and f'PICTURE {clip.width} {clip.height}' in d.text(), (stage(), d.text()))
    check('Bluetooth is left to rest', wait(lambda: d.phone.said('bluetooth closed') == ['dash left'], 5), d.told())
    whole = len(b.decoded(clip.width, clip.height))
    d.keyd.mode(1)
    after = gone(3)
    check('page left: the picture is gone at once', after is not None and after < .4, after)
    d.keyd.key('OK')
    time.sleep(3)
    check('page left: the session stays, keys do not reach the phone', not d.phone.air.over and not d.phone.air.reports, d.told())
    d.keyd.mode(PAGE)
    t = time.time()
    check('page back: the picture is back without waiting for the phone', wait(lambda: b.carplay(), 1) and shown(clip) <= 1 and
          len(b.decoded(clip.width, clip.height)) == whole, (time.time() - t, shown(clip)))
    check('nothing the display would mind', b.errors() == '', b.errors())
    text = d.text()
    check('no password, key or number of the owner in what is written', b.Hotspot.PASSWORD not in text and 'PRIVATE' not in text and d.phone.mac not in text, text)


def part_keys(d):
    air = d.open()
    clip = ph.Clip(b.WORK, 'first')
    air.show(clip)
    becomes(clip)
    del air.reports[:]
    want = [('SET', 'SHORT', '00000001'), ('SET', 'LONG', '000000ff'), ('OK', 'SHORT', '01000000'), ('OK', 'LONG', '04000000'),
            ('BACK', 'SHORT', '04000000'), ('BACK', 'LONG', '02000000')]
    for key, length, _ in want: d.keyd.key(key, length); time.sleep(.25)
    wait(lambda: len(air.reports) >= 2 * len(want), 5)
    check('the keys of the dash: turn, press, back, home; each let go again',
          air.reports == [r for _, _, x in want for r in (bytes.fromhex(x), REST)], air.reports)
    del air.reports[:]
    d.keyd.key('MOD'); d.keyd.key('J1'); time.sleep(1)
    check('MODE stays the dash\'s own; a way nobody taught does nothing', not air.reports, air.reports)
    n = d.phone.said('screen open')
    d.stop()
    with open(CONF, 'w') as f: f.write('# from the app\nkey=J1 SHORT up\nkey=J2 SHORT right\nkey=J3 SHORT down\nkey=J4 SHORT left\nkey=J1 LONG siri\n')
    d.start()
    check('a changed setting: the session comes back', wait(lambda: len(d.phone.said('screen open')) > len(n), 60 * SCALE), d.told())
    air = d.phone.air
    air.show(clip)
    becomes(clip)
    del air.reports[:]
    for k in ('J1', 'J2', 'J3', 'J4'): d.keyd.key(k); time.sleep(.25)
    wait(lambda: len(air.reports) >= 8, 5)
    check('the ways the owner taught', air.reports == [r for x in ('00008100', '007f0000', '00007f00', '00810000') for r in (bytes.fromhex(x), REST)], air.reports)
    d.keyd.key('J1', 'LONG')
    siri = lambda: [c.get('params') for _, c in air.commands if c['type'] == 'requestSiri']
    check('Siri: pressed and let go', wait(lambda: len(siri()) == 2, 5), [c for _, c in air.commands])
    d.keyd.key('OK'); d.keyd.key('SET'); d.keyd.key('SET')
    wait(lambda: len(air.reports) >= 14, 5)
    check('three fast presses: none is lost', air.reports[8:] == [bytes.fromhex(x) for x in ('01000000', '00000000', '00000001', '00000000', '00000001', '00000000')], air.reports[8:])
    os.remove(CONF)
    d.stop()


def part_again(d):
    """The phone ends the session, or goes away without a word."""
    air = d.open()
    clip = ph.Clip(b.WORK, 'first')
    air.show(clip)
    becomes(clip)
    pairs = len(d.phone.said('bluetooth number')), len(d.phone.said('carplay paired'))
    air.end()
    after = gone(5)
    check('phone ends the session: the picture goes', after is not None and after < 1.5, (after, d.told()))
    t = time.time()
    check('and the next session comes by itself', wait(lambda: d.phone.air is not air and d.up(1), 60 * SCALE), d.told())
    print(f'       {time.time() - t:.1f} s until the next session')
    check('without asking the owner again', pairs == (len(d.phone.said('bluetooth number')), len(d.phone.said('carplay paired'))) and
          d.phone.said('bluetooth key accepted'), d.told())
    air = d.phone.air
    d.phone.air.show(clip)
    check('with the right picture', becomes(clip), d.told())
    d.phone.leave()
    after = gone(25)
    check('phone out of range: the picture goes within twelve seconds', after is not None and after < 12, (after, d.told()))
    calls = d.chip.seen.count(0x0405)
    time.sleep(8)
    check('the dash goes on calling, not too often', 1 <= d.chip.seen.count(0x0405) - calls <= 5, d.chip.seen.count(0x0405) - calls)
    check('the state says that the phone does not answer', '"last_wireless_stage":"BLUETOOTH"' in read(RUN + '/status'), read(RUN + '/status'))
    d.phone.come_back()
    t = time.time()
    check('phone back: the next session comes by itself', wait(lambda: d.phone.air is not air and d.up(1), 90 * SCALE), d.told())
    print(f'       {time.time() - t:.1f} s after it came back')
    d.phone.air.show(clip)
    check('with the right picture again', becomes(clip), d.told())
    check('nothing the display would mind', b.errors() == '', b.errors())


def part_nowifi(d):
    """The phone answers, but does not come over Wi-Fi."""
    d.stop()
    if not os.path.exists(b.DATA + '/phone'): d.scan(); b.rx('use', d.phone.mac)
    d.phone.leave(); d.phone.come_back()
    d.phone.wifi_on = False
    d.start()
    d.keyd.mode(PAGE)
    check('said, once the dash has waited a minute', wait(lambda: '"last_wireless_stage":"WAIT_WIFI"' in read(RUN + '/status'), 60 + 40 * SCALE), (read(RUN + '/status'), d.told()))
    check('nothing covers the dashboard', dashboard_only())
    d.phone.wifi_on = True
    check('Wi-Fi on again: a session', d.up(100), d.told())


def part_refuse(d):
    """What iOS does with an identity Apple does not know; and an owner who says no."""
    d.stop()
    d.keyd.mode(1)
    d.phone.trust_identity = False
    if not os.path.exists(b.DATA + '/phone'): d.scan(); b.rx('use', d.phone.mac)
    d.start()
    d.keyd.mode(PAGE)
    check('the phone refuses the identity: said', wait(lambda: stage() == 'MFI_REFUSED', 40 * SCALE), d.told())
    n = d.chip.seen.count(0x0405)
    time.sleep(6)
    check('and it is not asked again', d.chip.seen.count(0x0405) == n, d.told())
    check('nothing covers the dashboard', dashboard_only())
    d.phone.trust_identity = True
    d.keyd.mode(1); time.sleep(.5); d.keyd.mode(PAGE)
    check('page opened again: asked again, and accepted', d.up(), d.told())


def part_forget(d):
    """One of the two no longer knows the other."""
    d.open()
    asked = lambda: len(d.phone.said('bluetooth number'))
    d.stop()
    d.phone.link_keys.clear(); d.phone.pairings.clear()      # "Forget This Device" on the phone
    n, d.phone.owner_agrees = asked(), False
    d.start()
    check('forgotten by the phone, and its owner says no: asked once, then said', wait(lambda: stage() == 'PAIRING_REFUSED', 60 * SCALE) and asked() == n + 1, d.told())
    time.sleep(5)
    check('and not asked again', asked() == n + 1, d.told())
    d.phone.owner_agrees = True
    air = d.phone.air
    d.keyd.mode(1); time.sleep(.5); d.keyd.mode(PAGE)
    check('page opened again, the owner says yes: a session', wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 60 * SCALE), d.told())
    d.stop()
    shutil.rmtree(b.DATA + '/pair'); os.remove(b.DATA + '/phone')      # CarPlay taken off the dash, and put on again
    air = d.phone.air
    d.scan(); b.rx('use', d.phone.mac)
    d.start()
    check('forgotten by the dash: paired again, a session', wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 60 * SCALE) and
          d.phone.said('carplay pairing out of date'), d.told())
    d.stop()
    air = d.phone.air
    d.phone.accepts = b.identity(b.DATA + '/mfi', 'ANOTHER TEST IDENTITY')
    d.start()
    check('another identity is installed: paired again, a session', wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 60 * SCALE), d.told())
    d.stop()
    with open(b.DATA + '/pair/pair-state', 'r+b') as f: f.seek(100); f.write(b'damaged!')
    air = d.phone.air
    d.start()
    check('the pairing file is damaged: paired again, a session', wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 60 * SCALE), d.told())


def part_crash(d):
    """Any of the programs dies or hangs during a session."""
    clip = ph.Clip(b.WORK, 'first')
    for name, number, limit in (('worker368', signal.SIGKILL, 2.5), ('worker368', signal.SIGSTOP, 12), ('rx368', signal.SIGSEGV, 1), ('rx368', signal.SIGSTOP, 4)):
        air = d.open()
        air.show(clip)
        what = f'{name} {number.name}'
        if not check(f'{what}: a session with a picture before', becomes(clip), d.told()): continue
        child = max(b.pids(name))
        os.kill(child, number)
        if name == 'worker368' and number == signal.SIGSTOP: air.show(clip)     # it is noticed at the next picture
        after = gone(limit + 10)
        if not check(f'{what}: the dashboard is free again', after is not None and after < limit, (after, d.told())): continue
        print(f'       {after:.2f} s')
        if name == 'rx368' and number == signal.SIGSTOP:
            time.sleep(1)
            os.kill(child, signal.SIGCONT)
            check(f'{what}: goes on, the picture is back', becomes(clip) or d.up(), d.told())
            continue
        t = time.time()
        ok = wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 90 * SCALE)
        check(f'{what}: the next session comes by itself', ok, d.told())
        print(f'       {time.time() - t:.1f} s')
        if ok:
            d.phone.air.show(clip)
            check(f'{what}: with the right picture', becomes(clip), d.told())
    air = d.phone.air
    check('Bonjour program runs during a session', b.pids('mdnsd368'))
    b.kill(signal.SIGKILL, 'mdnsd368')
    time.sleep(2)
    air.show(clip)
    time.sleep(3)
    check('Bonjour program dies: the session does not mind', not air.over and shown(clip) <= 1, d.told())
    air.end()
    check('Bonjour program dies: started again for the next session', wait(lambda: d.phone.air is not air and d.phone.air.playing.is_set(), 60 * SCALE), d.told())
    air = d.phone.air
    air.show(clip)
    becomes(clip)
    d.keyd.close()
    after = gone(5)
    check('key reader dies: the picture goes at once', after is not None and after < 1, after)
    d.keyd = b.Keyd(PAGE)
    check('key reader back: the picture is back', becomes(clip, 6), d.told())
    d.keyd.speaking = False
    after = gone(20)
    check('key reader hangs: the picture goes', after is not None and after < 14, after)
    print(f'       {after:.1f} s')
    d.keyd.speaking = True
    check('key reader goes on: the picture is back', becomes(clip, 10), d.told())
    check('nothing the display would mind', b.errors() == '', b.errors())
    check('all of it in the same session', d.phone.air is air and not air.over, d.told())


def part_formats(d):
    air = d.open()
    n = 0
    for name, k in (('main', dict(profile='main', source='testsrc')), ('baseline', dict(profile='baseline', source='mandelbrot', frames=8)),
                    ('bt601', dict(color='smpte170m', source='smptehdbars', frames=8)), ('first', {})):
        clip = ph.Clip(b.WORK, name, **k)
        air.show(clip)
        check(f'{name}: the right picture', becomes(clip), (shown(clip), d.told()))
        n += 1
    want = ph.Clip(b.WORK, 'first')
    air.want_whole = True
    check('the same settings again, a whole picture: the right one', becomes(want, 10, whole=True), (shown(want, whole=True), d.told()))
    before = fds(), b.memory()
    clip, asked = ph.Clip(b.WORK, 'long', frames=300), len([1 for _, c in air.commands if c['type'] == 'forceKeyFrame'])
    d.phone.fps, slow = 60, d.phone.fps
    air.show(clip)
    check('300 pictures faster than this machine decodes: it asks for a whole one, and ends on the right one', becomes(clip, 40, whole=True) and
          len([1 for _, c in air.commands if c['type'] == 'forceKeyFrame']) > asked, (shown(clip, whole=True), read(RUN + '/video-stats'), d.told()))
    d.phone.fps = slow
    check('nothing piles up', (fds(), b.memory()) == before, (before, fds(), b.memory()))
    check('nothing the display would mind', b.errors() == '', b.errors())
    check('all of it in one session', not air.over, d.told())


def part_box(d):
    """The rear camera's box comes and goes during a session."""
    box, box_colour = (400, 180, 480, 270), 'ffe01080'
    clip = ph.Clip(b.WORK, 'first')
    air = d.open()
    air.show(clip)
    becomes(clip)
    b.paint(3, 0, 7, box, box_colour)
    air.show(ph.Clip(b.WORK, 'main', profile='main', source='testsrc')); air.show(clip)
    time.sleep(3)
    s = screen368.screen()
    inside = s[box[1]:box[1] + box[3], box[0]:box[0] + box[2]]
    check('the box is on top while CarPlay plays', bool((inside == colour(box_colour)).all()), screen368.layers())
    b.paint_off(3)
    check('the box goes: CarPlay is whole', becomes(clip), screen368.layers())
    d.keyd.mode(1); gone(2)
    b.paint(2, 0, 6, box, box_colour)
    d.keyd.mode(PAGE)
    check('the box was first: CarPlay under it, over the dashboard', wait(lambda: b.carplay() == (3, 0), 3) and screen368.layers()[3, 0]['z'] == 5, screen368.layers())
    b.paint_off(2)
    check('and it goes: CarPlay is whole', becomes(clip, 5), screen368.layers())
    check('nothing the display would mind', b.errors() == '', b.errors())


def part_area(d):
    """Another place on the screen, as the settings file may say."""
    d.stop()
    area = (0, 66, 1280, 496)
    with open(CONF, 'w') as f: f.write('area=%d,%d,%d,%d\n' % area)
    air = d.open()
    check('the phone is offered that size', air.size == area[2:], air.size)
    clip = ph.Clip(b.WORK, 'area', height=area[3], frames=8)
    air.show(clip)
    check('and its picture is right there', becomes(clip, area=area), d.told())
    os.remove(CONF)
    d.stop()


def part_end(d):
    """The service stops during a session: engine off, or the owner takes CarPlay out."""
    clip = ph.Clip(b.WORK, 'first')
    air = d.open()
    air.show(clip)
    becomes(clip)
    t = time.time()
    code = d.stop()
    check('stopped during a session: ends well', code == 0 and time.time() - t < 6, (code, time.time() - t, d.told()))
    check('nothing left on the screen, nothing left running', dashboard_only() and not any(b.pids(n) for n in ('rx368', 'worker368', 'mdnsd368')) and
          not os.path.exists(RUN + '/layer'), (screen368.layers(), fds()))
    check('the chip is reset for whoever comes next', d.chip.seen[-1] == 0x0c03, [hex(x) for x in d.chip.seen[-3:]])
    check('display memory is given back', wait(lambda: b.memory() == 0 or len(screen368.layers()) == 2, 2), b.memory())


parts = {n[5:]: f for n, f in list(globals().items()) if n.startswith('part_')}
if __name__ == '__main__':
    dash = Dash()
    for name in sys.argv[1:] or parts:
        print('--', name, flush=True)
        parts[name](dash)
    dash.stop()
    dash.hotspot.stop()
    b.clean_screen(mirror=False)
    b.finish()
