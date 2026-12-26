# SPDX-License-Identifier: AGPL-3.0-or-later
"""Whole CarPlay sessions between the shipped programs and the test phone (phone368.py): Bluetooth
pairing, the identity, the Wi-Fi hand-over, AirPlay, the picture on the screen, the keys.
Needs what bench368.py needs, and hostapd, wpa_supplicant, busybox (udhcpc), udhcpd, iw, wireless-regdb,
ffmpeg and mac80211_hwsim. As root:
    [SMALL=1] python3 tests/test_session368.py [part ...]
"""
import os, re, shutil, signal, subprocess, sys, threading, time

import numpy as np

import bench368 as b
import phone368 as ph
import screen368
from bench368 import AREA, DASHBOARD, RUN, check, colour, read, stage, wait

PAGE = 4                                     # the dash's Connection page
SCALE = float(os.environ.get('SLOW', '1'))   # a slow test machine: more time for the phone's own work
REST = b'\0\0\0\0'
CONF = b.ROOT + '/etc/carplay368.conf'
GUIDE = b.DATA + '/guide'
PLACES = (210, 384, 860, 140), (82, 380, 860, 86)   # where the app puts the words, on the two screens
WORDS = PLACES[b.SMALL]
SETTINGS, CALLING, PAIR, ALLOW, APP, OPENING, RESTART = range(7)   # guide368.h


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
        self.other = ph.Phone('Other', 'A4:01:02:03:04:05', dbm=-70)           # somebody else's, farther away
        self.chip = ph.Bluetooth(self.end, [self.other, self.phone])
        self.keyd = b.Keyd()
        self.run = None

    def start(self, **k):
        self.log = open(b.WORK + '/run.log', 'w')
        self.run = b.start('run', stdout=self.log, **k)

    def text(self): return read(b.WORK + '/run.log')

    def stages(self, since=0): return re.findall(r'^ *\d+ STAGE (\w+)', self.text()[since:], re.M)

    def words(self): return re.findall(r'^ *\d+ WORDS (.+)', self.text(), re.M)

    def calls(self): return self.chip.seen.count(0x0405)

    def asked(self): return len(self.phone.said('bluetooth number'))

    def stop(self):
        """The receiver ends as at a service stop. Its answer."""
        if not self.run: return 0
        b.kill(signal.SIGTERM, 'rx368')
        code = self.run.wait(25)
        self.run = None
        wait(lambda: not self.phone.air or self.phone.air.over, 5)
        return code

    def pages(self):
        """The rider leaves the page and opens it again."""
        self.keyd.mode(1); time.sleep(.5); self.keyd.mode(PAGE)

    def forget(self):
        """As the script does it for another iPhone."""
        self.stop()
        shutil.rmtree(b.DATA + '/pair', ignore_errors=True)
        if os.path.exists(b.DATA + '/phone'): os.remove(b.DATA + '/phone')

    def open(self, **k):
        """A session, whatever was before: the program runs, the page is open, and so are the phone's
        Bluetooth settings if the two do not know each other."""
        self.phone.discoverable = not os.path.exists(b.DATA + '/phone')
        if not self.run: self.start(**k)
        self.keyd.mode(PAGE)
        if not self.up(): sys.exit('no session: ' + self.told())
        self.phone.discoverable = False
        return self.phone.air

    def another(self, air, seconds=60):
        """The next session after `air`."""
        return wait(lambda: self.phone.air is not air and self.phone.air.playing.is_set(), seconds * SCALE)

    def up(self, seconds=60):
        """The phone's screen session is open."""
        return wait(lambda: self.phone.air and self.phone.air.playing.is_set(), seconds * SCALE)

    def told(self): return self.text()[-700:] + '\n' + '\n'.join(map(str, self.phone.log[-16:]))


def right_picture(clip, whole=False, to=AREA[2:]):
    """What the screen must show of a film's last picture."""
    return screen368.colours(clip.final_whole if whole else clip.final, clip.width, clip.height, clip.color == 'bt709', False, to)


def area_of(screen, area=AREA): return screen[area[1]:area[1] + area[3], area[0]:area[0] + area[2]]


def shown(clip, area=AREA, whole=False):
    """How far the screen is from the right picture; 1 is rounding."""
    s = area_of(screen368.screen(), area)
    want = right_picture(clip, whole, area[2:])
    return screen368.difference(s, want) if s.shape == want.shape else 999


def becomes(clip, seconds=20, whole=False, area=AREA):
    """`whole`: the last picture as the phone sends it again when the dash asks for a whole one."""
    return wait(lambda: b.carplay() and shown(clip, area, whole) <= b.CLOSE, seconds * SCALE, .1)


def dashboard_only():
    s = screen368.screen()
    return bool((s == colour(DASHBOARD[4])).all())


def gone(seconds):
    """How long until nothing covers the dashboard, or None."""
    t = time.time()
    return time.time() - t if wait(lambda: not {(2, 0), (3, 0)} & set(screen368.layers()), seconds, .005) else None


def words(n, place=WORDS):
    """In place of message n: no two rows, columns or messages alike."""
    y, x = np.mgrid[0:place[3], 0:place[2]]
    return ((x * (n + 3) + y * 5 + n * 40) & 255).astype(np.uint8)


def guide_file(places=PLACES, count=7, cut=0):
    """What the app sends, unpacked: the words for each of the screens."""
    data = b''.join(b'G368 %d %d %d %d %d\n' % (*p, count) + b''.join(words(n, p).tobytes() for n in range(count)) for p in places)
    return data[:len(data) - cut]


def write_words(**how):
    with open(GUIDE, 'wb') as f: f.write(guide_file(**how))


def reads(n):
    """The page says message n, and the dashboard is whole around it."""
    s = screen368.screen()
    x, y, w, h = WORDS
    right = bool((s[y:y + h, x:x + w] == words(n)[..., None]).all())
    s[y:y + h, x:x + w] = colour(DASHBOARD[4])
    return right and bool((s == colour(DASHBOARD[4])).all())


def fds(): return {n: [len(os.listdir(f'/proc/{p}/fd')) for p in b.pids(n)] for n in ('rx368', 'worker368', 'mdnsd368')}


def part_first(d):
    d.start()
    check('waits for the page', wait(lambda: stage() == 'WAIT_PAGE', 10), d.told())
    time.sleep(1)
    check('nothing is sent to the chip before the page is open', not d.chip.seen, [hex(x) for x in d.chip.seen])
    d.keyd.mode(PAGE)
    check('no phone paired: looks for one', wait(lambda: d.chip.seen.count(0x0401) > 1, 20) and stage() == 'SEARCH', (stage(), d.told()))
    check('and calls nobody: the phone\'s settings are closed, the headset is no phone', not d.calls(), [hex(x) for x in d.chip.seen])
    d.phone.owner_takes = 2
    d.phone.discoverable = d.other.discoverable = True       # the owner opens the Bluetooth settings; so does somebody farther away
    check('they are open: asked to pair', wait(d.asked, 20) and wait(lambda: stage() == 'CONFIRM', 1), (stage(), d.told()))
    time.sleep(1)
    check('and the app is told so until the owner has answered', stage() == 'CONFIRM' and not os.path.exists(b.DATA + '/phone'), (stage(), d.told()))
    check('the phone names the dash', d.chip.name == 'ZONTES %s%s' % tuple(ph.DASH_MAC.split(':')[4:]), d.chip.name)
    check('the phone is kept as soon as it is paired', wait(lambda: read(b.DATA + '/phone') == f'{ph.DASH_MAC} {d.phone.mac}\n', 4) and
          not d.up(0), (read(b.DATA + '/phone'), d.told()))
    d.phone.discoverable = d.other.discoverable = False      # what else the phone asks covers the settings
    if not check('the phone\'s screen session opens', d.up(), d.told()): return
    check('in the order an iPhone wants', wait(lambda: [s for s in d.stages() if s != 'WAIT_PAGE'] ==
          ['SEARCH', 'CONFIRM', 'IAP2_READY', 'AUTHENTICATED', 'WAIT_WIFI', 'CONTROL', 'WIFI_IAP2'], 5), d.stages())
    check('the phone was asked to pair, once; the other not at all', d.asked() == 1 and len(d.phone.said('carplay paired')) == 1 and not d.other.log, d.told())
    check('the screen offered is the space between the dash\'s strips', d.phone.air.size == b.PICTURE, d.phone.air.size)
    check('nothing covers the dashboard before the phone sends a picture', dashboard_only(), screen368.layers())
    clip = ph.Clip(b.WORK, 'first')
    d.phone.air.show(clip)
    check('the film ends on the right picture, pixel by pixel', becomes(clip), (shown(clip), d.told()))
    check('every picture was decoded', len(b.decoded(clip.width, clip.height)) == len(clip.pictures), (len(b.decoded(clip.width, clip.height)), len(clip.pictures)))
    s = screen368.screen()
    check('only the phone and QR covered, rear ABS clear', b.outside_picture(s))
    check('the state says so', stage() == 'PICTURE' and f'PICTURE {clip.width} {clip.height}' in d.text(), (stage(), d.text()))
    check('Bluetooth is left to rest', wait(lambda: d.phone.said('bluetooth closed') == ['dash left'], 5), d.told())
    check('the log: how strong the phone was, and that it came from the hotspot', 'PHONES 2, trying one at -55 dBm, after ' in d.text() and
          re.search(r'VISITOR \d+, on the hotspot 1, known to hostapd 1\n', d.text()), d.text())
    whole = len(b.decoded(clip.width, clip.height))
    d.keyd.mode(1)
    after = gone(3)
    check('page left: the picture is gone at once', after is not None and after < .4, after)
    d.keyd.key('OK')
    time.sleep(3)
    check('page left: the session stays, keys do not reach the phone', not d.phone.air.over and not d.phone.air.reports, d.told())
    d.keyd.mode(PAGE)
    t = time.time()
    check('page back: the picture is back without waiting for the phone', wait(lambda: b.carplay(), 1) and shown(clip) <= b.CLOSE and
          len(b.decoded(clip.width, clip.height)) == whole, (time.time() - t, shown(clip)))
    check('nothing the display would mind', b.errors() == '', b.errors())
    text = d.text()
    check('no password, key or address in what is written', not any(w in text for w in (b.Hotspot.PASSWORD, b.Hotspot.SSID, 'PRIVATE', d.phone.mac, ph.DASH_MAC)), text)


def part_called(d):
    """The owner chose the dash in the app's list: the phone calls, and its Bluetooth settings stay closed."""
    for how in ('', 'pair', 'encrypt'):
        d.forget()
        d.phone.discoverable = d.other.discoverable = False
        d.phone.forgets_to_pair, d.phone.forgets_to_encrypt = how == 'pair', how == 'encrypt'
        n, calls, air = d.asked(), d.calls(), d.phone.air
        d.start()
        d.keyd.mode(PAGE)
        check('looks for a phone, and can be found: ' + how, wait(lambda: stage() == 'SEARCH' and d.chip.offered() == d.chip.name and d.chip.name.startswith('ZONTES '), 10), (d.chip.scan, d.chip.extended))
        if not how: check('nobody there: the search goes on without a fault', wait(lambda: d.chip.seen.count(0x0401) >= 3, 30) and 'SEARCH failed' not in d.text(), d.told())
        d.phone.chooses = True
        d.chip.look()
        if not check('chosen: a session, without the settings', d.another(air), d.told()): return
        check('asked to pair once, called by the phone alone', d.asked() == n + 1 and d.calls() == calls and 'PHONE calls' in d.text(),
              (d.asked() - n, d.calls() - calls, d.told()))
        check('the phone is kept', read(b.DATA + '/phone') == f'{ph.DASH_MAC} {d.phone.mac}\n')
    check('every call answered, ready for the safest pairing', d.phone.said('dash answers')[-3:] == ['True'] * 3 and not d.phone.said('call lost'), d.told())
    d.phone.forgets_to_pair = d.phone.forgets_to_encrypt = False
    air = d.phone.air
    d.stop()
    d.start()
    d.keyd.mode(PAGE)
    check('the next start: the dash calls it, nobody is asked', d.another(air) and d.asked() == n + 1, d.told())
    d.forget()
    n = d.asked()
    d.phone.owner_agrees, d.phone.chooses = False, True
    d.start()
    d.keyd.mode(PAGE)
    check('its owner says no: not kept, looks again', wait(lambda: d.asked() == n + 1, 20) and wait(lambda: stage() == 'SEARCH', 15) and not os.path.exists(b.DATA + '/phone'), (stage(), d.told()))
    d.phone.owner_agrees = True
    d.stop()


def part_visible(d):
    """What riders met with build 7: the name came and went in the app's list, and a call was lost."""
    d.forget()
    d.phone.discoverable = d.other.discoverable = False
    d.chip.search_takes = 3.84
    n = len(d.chip.seen)
    d.start()
    d.keyd.mode(PAGE)
    wait(lambda: d.chip.offered() and 0x0401 in d.chip.seen[n:], 10)
    t, n = time.time(), len(d.chip.seen)
    time.sleep(33)
    since = d.chip.seen[n:]
    check('the chip is set up once and not reset while the page is open', 0x0c03 not in since and since.count(0x0401) in (2, 3, 4), [hex(x) for x in since])
    check('never away for as long as a phone calls', d.chip.deaf(t) < 4.5, (d.chip.deaf(t), d.chip.heard[-5:]))
    check('listens often, on two channels', d.chip.fast == {0x0c1c: b'\0\1\x12\0', 0x0c1e: b'\0\2\x12\0', 0x0c43: b'\1', 0x0c47: b'\1'}, d.chip.fast)
    d.keyd.mode(1)
    check('page left in the middle of it: soon silent', wait(lambda: d.chip.seen[-1] == 0x0c03, 3) and not d.chip.offered(), [hex(x) for x in d.chip.seen[-3:]])
    d.keyd.mode(PAGE)
    check('and back again: at once there', wait(lambda: d.chip.offered(), 3), d.told())
    air = d.phone.air
    wait(lambda: d.chip.searching, 12)
    d.phone.chooses = True
    check('chosen in the middle of a search: a session', d.another(air), d.told())
    d.forget()
    d.chip.refuses = (0x0c1c, 0x0c1e, 0x0c43, 0x0c47, 0x0c7a)
    d.phone.chooses, air = True, d.phone.air
    d.start()
    d.keyd.mode(PAGE)
    check('a chip that cannot listen more often: works too', d.another(air), d.told())
    d.chip.refuses, d.chip.search_takes = (), .5
    d.stop()


def part_forgotten(d):
    """A pairing that only the dash kept: the phone never answers it, and its owner chooses the dash in the app."""
    d.open()
    d.stop()
    d.phone.link_keys.clear()
    d.phone.discoverable = False
    n, air = d.asked(), d.phone.air
    d.start()
    d.keyd.mode(PAGE)
    check('called in vain: then the dash can be found', wait(lambda: d.chip.offered(), 25), d.told())
    d.other.chooses = True
    d.chip.look()
    time.sleep(1)
    check('somebody else is not let in', 'PHONE calls' not in d.text() and not d.other.said('bluetooth connected')[1:], d.told())
    d.chip.calling = None
    wait(lambda: not d.chip.offered(), 10)
    d.phone.chooses = True
    check('chosen: asked to pair again, and a session', d.another(air) and d.asked() == n + 1 and 'PHONE calls again' in d.text(), d.told())
    d.stop()
    d.start()
    d.keyd.mode(PAGE)
    air = d.phone.air
    check('the next start: nobody is asked', d.another(air) and d.asked() == n + 1, d.told())
    d.stop()


def part_choose(d):
    """Several phones have their Bluetooth settings open, and their owners say no."""
    d.forget()
    n = d.asked()
    order = lambda: [p for _, p in sorted((t, p.name) for p in (d.phone, d.other) for t, w, _ in p.log[seen[p]:] if w == 'bluetooth number')]
    seen = {p: len(p.log) for p in (d.phone, d.other)}
    for p in (d.phone, d.other): p.discoverable, p.owner_agrees = True, False
    d.start()
    d.keyd.mode(PAGE)
    check('said no three times: said', wait(lambda: stage() == 'PAIRING_REFUSED', 60 * SCALE), (stage(), d.told()))
    check('the nearer was asked first, then the other, then the nearer again', order() == [d.phone.name, d.other.name, d.phone.name], order())
    n, since = d.calls(), len(d.chip.seen)
    time.sleep(8)
    check('and nobody is asked any more, but the dash takes a call', d.calls() == n and 0x0401 not in d.chip.seen[since:] and d.chip.offered() and
          stage() == 'PAIRING_REFUSED', [hex(x) for x in d.chip.seen[-6:]])
    d.phone.owner_agrees, d.phone.chooses, d.phone.discoverable, air = True, True, False, d.phone.air
    d.chip.look()
    check('its owner thinks again and chooses the dash: a session', d.another(air), d.told())
    d.forget()
    d.phone.discoverable, d.phone.owner_agrees = True, False
    n = d.asked()
    d.start()
    check('no three times again', wait(lambda: stage() == 'PAIRING_REFUSED', 60 * SCALE), (stage(), d.told()))
    d.phone.discoverable, d.other.owner_agrees, d.other.is_iphone = False, True, False
    d.pages()
    check('page opened again: asked again; one that is no iPhone is given up', wait(lambda: 'WIRELESS -14' in d.text(), 30 * SCALE) and
          wait(lambda: not os.path.exists(b.DATA + '/phone'), 2), (d.text(), d.other.log[-8:]))
    d.phone.discoverable = d.phone.owner_agrees = True
    air = d.phone.air
    check('and the iPhone is asked, as soon as it can be', d.another(air), (d.told(), d.other.log[-8:]))
    d.phone.discoverable = d.other.discoverable = False
    d.other.is_iphone = True


def part_shy(d):
    """What the iPhone of the first try on a bike did: it refused the first channel after it was paired."""
    d.forget()
    d.phone.shy = 2
    calls, air = d.calls(), d.phone.air
    d.phone.discoverable = True
    d.start()
    d.keyd.mode(PAGE)
    check('a session all the same', d.another(air), d.told())
    d.phone.discoverable = False
    check('in the same call, asked once', d.calls() == calls + 1 and len(d.phone.said('bluetooth channel refused')) >= 2, d.told())


def part_busy(d):
    """What the owner's iPhone did on 2026-12-25: known to the dash, it answers every call, refuses the channel and hangs up."""
    d.open()
    d.stop()
    d.phone.shy = d.phone.busy = 6
    calls, air, t = d.calls(), d.phone.air, time.time()
    d.start()
    d.keyd.mode(PAGE)
    check('a session once the phone is ready', d.another(air), d.told())
    print(f'       {time.time() - t:.1f} s and {d.calls() - calls} calls')
    check('it was called again soon each time', d.calls() == calls + 7 and time.time() - t < 25 * SCALE, (d.calls() - calls, time.time() - t, d.told()))
    check('what the phone asked for is in the log', 'L2CAP phone wants channel 1, refused' in d.text() or 'L2CAP phone wants channel 112, refused' in d.text(), d.told())


def part_slow(d):
    """The owner takes half a minute to agree to CarPlay; the phone has passed over the first requests by then."""
    d.forget()
    d.phone.starts_missed = 3
    calls, air, offers = d.calls(), d.phone.air, len(d.phone.said('carplay offered'))
    d.phone.discoverable = True
    d.start()
    d.keyd.mode(PAGE)
    check('the app is told what it waits for', wait(lambda: stage() == 'WAIT_WIFI', 30 * SCALE), (stage(), d.told()))
    d.phone.discoverable = False
    check('a session as soon as the phone wants one', d.another(air, 60), d.told())
    check('in the same call: asked every ten seconds', d.calls() == calls + 1 and len(d.phone.said('carplay offered')) == offers + 4 and
          re.search(r'ASKED again 3, on the hotspot \d, spoken to \d\n', d.text()), (d.phone.said('carplay offered'), d.told()))


def part_keys(d):
    air = d.open()
    clip = ph.Clip(b.WORK, 'first')
    air.show(clip)
    becomes(clip)
    del air.reports[:]
    want = [('MOD', 'SHORT', '00000001'), ('MOD', 'LONG', '000000ff'), ('SET', 'SHORT', '01000000'), ('OK', 'SHORT', '01000000'), ('OK', 'LONG', '04000000'),
            ('BACK', 'SHORT', '04000000'), ('BACK', 'LONG', '02000000')]
    for key, length, _ in want: d.keyd.key(key, length); time.sleep(.25)
    wait(lambda: len(air.reports) >= 2 * len(want), 5)
    check('the keys of the dash: turn, press, back, home; each let go again',
          air.reports == [r for _, _, x in want for r in (bytes.fromhex(x), REST)], air.reports)
    del air.reports[:]
    d.keyd.key('SET', 'LONG'); d.keyd.key('J1'); time.sleep(1)
    check('SET held is the dash\'s own; a way nobody taught does nothing', not air.reports, air.reports)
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
    d.keyd.key('OK'); d.keyd.key('MOD'); d.keyd.key('MOD')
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


def part_auto(d):
    """The key is turned; the rider looks at the speed."""
    air, clip = d.open(), ph.Clip(b.WORK, 'first')
    air.show(clip)
    becomes(clip)
    d.stop()
    d.keyd.mode(1)
    t = time.time()
    d.start()
    check('a phone that was here before is called whatever page is open', d.another(air), d.told())
    print(f'       {time.time() - t:.1f} s')
    d.phone.air.show(clip)
    check('its picture waits and the dashboard is free', wait(lambda: stage() == 'PICTURE', 10) and dashboard_only(), (stage(), d.told()))
    time.sleep(6)     # the film is over, so what is there at once is its last picture
    d.keyd.mode(PAGE)
    t = time.time()
    there = wait(b.carplay, 5, .01)
    print(f'       {time.time() - t:.2f} s')
    check('page opened: it is there at once', there and time.time() - t < 1.5 and shown(clip) <= b.CLOSE, (shown(clip), d.told()))
    d.forget()
    d.keyd.mode(1)
    n = len(d.chip.seen)
    d.start()
    time.sleep(4)
    check('a new phone is not looked for until the page is open', stage() == 'WAIT_PAGE' and len(d.chip.seen) == n, (stage(), d.told()))


def part_elsewhere(d):
    """The rider is on another page while the phone goes on: nothing is converted, and back on the
    page the newest picture is there, not the one from before."""
    air = d.open()
    before, after = ph.Clip(b.WORK, 'first'), ph.Clip(b.WORK, 'main', profile='main', source='testsrc')
    air.show(before)
    check('a picture before', becomes(before), d.told())
    numbers = lambda: [int(n) for n in re.search(r'"frames":(\d+),"shown":(\d+)', read(RUN + '/video-stats')).groups()]
    time.sleep(1.5)
    frames, converted = numbers()
    d.keyd.mode(1)
    check('another page: the picture goes', gone(2) is not None, screen368.layers())
    air.show(after)
    check('its pictures are decoded', wait(lambda: numbers()[0] > frames + 5, 20 * SCALE), numbers())
    time.sleep(3)
    check('and not converted while no one looks', numbers()[1] <= converted + 1 and dashboard_only(), (frames, converted, numbers()))
    d.keyd.mode(PAGE)
    seen = wait(lambda: b.carplay() and (shown(before), shown(after), shown(after, whole=True)), 5, .001)
    check('back: at once the newest picture, not the one from before', seen and min(seen[1:]) <= b.CLOSE < seen[0], seen)
    d.stop()


def part_storm(d):
    """The rider goes from page to page without a pause while every processor is busy: nothing hangs,
    nothing stays on the dashboard, nothing is used up."""
    air, clip = d.open(), ph.Clip(b.WORK, 'first')
    air.show(clip)
    check('a picture before', becomes(clip), d.told())
    worker, before, open_files = b.pids('worker368'), b.memory(), fds()
    busy = [subprocess.Popen([sys.executable, '-c', 'while True: pass']) for _ in range(os.cpu_count())]
    try:
        stays = 0
        for n in range(150):
            if air.pictures.empty(): air.show(clip)     # always some on the way, and no more
            d.keyd.mode(1); time.sleep((n % 7) * .03)
            if n % 10 == 9: stays += gone(3) is None
            d.keyd.mode(PAGE); time.sleep((n % 4) * .05)
        check('every time another page came, the picture went', not stays, stays)
        check('the same session and the same picture process', not air.over and b.pids('worker368') == worker, d.told())
    finally:
        for p in busy: p.kill(); p.wait()
    check('the pictures on the way arrive', wait(air.pictures.empty, 20 * SCALE), air.pictures.qsize())
    air.show(clip)
    check('afterwards the right picture', becomes(clip), (shown(clip), d.told()))
    check('nothing used up: memory of the display, files', b.memory() == before and fds() == open_files, (before, b.memory(), open_files, fds()))
    check('nothing the display would mind', b.errors() == '', b.errors())
    d.stop()


def part_blank(d):
    """A phone that connects and shows nothing, and a decoder that keeps the newest picture."""
    write_words()
    air, black, clip = d.open(), ph.Clip(b.WORK, 'black', source='color'), ph.Clip(b.WORK, 'first')
    air.show(black)
    check('only black pictures: a whole one is asked for, then the session ends', wait(lambda: 'SESSION no_picture' in d.text(), 25) and
          len([1 for _, c in air.commands if c['type'] == 'forceKeyFrame']) >= 4, d.told())
    check('the next comes by itself', d.another(air), d.told())
    air = d.phone.air
    air.show(clip)
    check('and has its picture', becomes(clip), d.told())
    d.stop()
    d.start()
    for _ in range(3):
        if not check('one more without a picture', d.another(air), d.told()): break
        air = d.phone.air
        air.show(black)
        wait(lambda: air.over, 25)
    check('three in a row: restart the iPhone', wait(lambda: reads(RESTART), 5) and stage() == 'NO_PICTURE', (stage(), d.told()))
    d.pages()
    check('page opened again: tried again at once', d.another(air, 20), d.told())
    d.stop()
    air = d.phone.air
    d.start(env={'FAKE_CEDAR_HOLDS': '1'})
    d.another(air)
    d.phone.air.show(clip)
    # asked twice on a slow machine, the phone's second whole one pushes out its first: the same picture, coded again
    check('a decoder that keeps the last picture: it comes out all the same',
          wait(lambda: b.carplay() and min(shown(clip), shown(clip, whole=True)) <= b.CLOSE, 20 * SCALE, .1), (shown(clip), shown(clip, whole=True), read(RUN + '/video-stats'), d.told()))
    # its pictures come slowly here: each could be the last, so each is asked for whole, once
    asks = lambda: len([1 for _, c in d.phone.air.commands if c['type'] == 'forceKeyFrame'])
    before = asks()
    check('no more often than there are pictures', 1 <= before <= len(clip.pictures), before)
    time.sleep(3)
    check('and nothing more is asked for once it is there', asks() == before, (before, asks()))
    d.stop()
    os.remove(GUIDE)


def part_habits(d):
    """What some iPhones do otherwise."""
    clip = ph.Clip(b.WORK, 'first')
    for habit in 'looks around', 'info first', 'events first', 'tunnel first', 'offers sound', 'says more', 'one by one':
        d.stop()
        d.phone.habits = {habit}
        air = d.phone.air
        d.start()
        d.keyd.mode(PAGE)
        d.phone.discoverable = not os.path.exists(b.DATA + '/phone')
        ok = d.another(air)
        d.phone.discoverable = False
        if ok: d.phone.air.show(clip)
        check(f'{habit}: a session with the right picture', ok and becomes(clip), d.told())
        if habit == 'offers sound':
            check('helmet audio: all six stream offers declined', ok and bool(d.phone.said('all audio declined')), d.told())
    d.phone.habits = set()
    air = d.phone.air
    air.anew.set()
    time.sleep(2)
    air.show(clip)
    check('the screen stream is begun anew: the right picture', becomes(clip) and not air.over, d.told())


def part_nowifi(d):
    """The phone answers, but does not come over Wi-Fi."""
    d.stop()
    d.phone.leave(); d.phone.come_back()
    d.phone.discoverable, d.phone.wifi_on = not os.path.exists(b.DATA + '/phone'), False
    d.start()
    d.keyd.mode(PAGE)
    check('it is asked again and again', wait(lambda: re.search(r'ASKED again 2, on the hotspot 0, spoken to \d\n', d.text()), 60 * SCALE) and stage() == 'WAIT_WIFI', d.told())
    d.phone.discoverable = False
    check('nothing covers the dashboard', dashboard_only())
    calls = d.calls()
    t = time.time()
    check('at last the dash lets go', wait(lambda: 'WIRELESS -8' in d.text(), 190), (read(RUN + '/status'), d.told()))
    d.phone.wifi_on = True
    check('and tells the phone, so that the next call is answered at once', wait(lambda: d.calls() > calls, 5) and d.up(30), d.told())
    print(f'       {time.time() - t:.0f} s')


def part_refuse(d):
    """What iOS does with an identity Apple does not know; and an owner who says no."""
    d.stop()
    d.keyd.mode(1)
    d.phone.trust_identity = False
    d.phone.discoverable = not os.path.exists(b.DATA + '/phone')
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
    d.phone.discoverable = False


def part_forget(d):
    """One of the two no longer knows the other."""
    d.open()
    d.stop()
    d.phone.link_keys.clear(); d.phone.pairings.clear()      # "Forget This Device" on the phone
    n, air = d.asked(), d.phone.air
    d.start()
    check('forgotten by the phone, its settings closed: the dash calls', wait(lambda: 'WIRELESS -17' in d.text(), 20) and stage() == 'BLUETOOTH' and d.asked() == n, d.told())
    d.phone.discoverable = True
    check('settings opened: paired again, a session', d.another(air) and d.asked() == n + 1, d.told())
    d.phone.discoverable = False
    d.forget()                                               # another iPhone is wanted, and it is the same one again
    air = d.phone.air
    d.phone.discoverable = True
    d.start()
    check('forgotten by the dash: paired again, a session', d.another(air) and d.phone.said('carplay pairing out of date'), d.told())
    d.stop()
    air = d.phone.air
    d.phone.accepts = b.identity(b.DATA + '/mfi', 'ANOTHER TEST IDENTITY')
    d.start()
    check('another identity is installed: paired again, a session', d.another(air), d.told())
    d.stop()
    with open(b.DATA + '/pair/pair-state', 'r+b') as f: f.seek(100); f.write(b'damaged!')
    air = d.phone.air
    d.start()
    check('the pairing file is damaged: paired again, a session', d.another(air), d.told())
    d.phone.discoverable = False
    n, air = d.asked(), d.phone.air
    d.stop(); d.start()
    check('and then it needs no pairing any more', d.another(air) and d.asked() == n, d.told())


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
    check('the picture goes before other programs', {os.getpriority(os.PRIO_PROCESS, p) for n in ('rx368', 'worker368') for p in b.pids(n)} == {-5})
    b.kill(signal.SIGKILL, 'mdnsd368')
    time.sleep(2)
    film = ph.Clip(b.WORK, 'main', profile='main', source='testsrc')      # not the one that is on the screen
    air.show(film)
    check('Bonjour program dies: the session does not mind', becomes(film) and not air.over, (shown(film), d.told()))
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
    check('300 pictures faster than this machine decodes: none is thrown away, and it ends on the right one', becomes(clip, 120) and
          len([1 for _, c in air.commands if c['type'] == 'forceKeyFrame']) == asked, (shown(clip), read(RUN + '/video-stats'), d.told()))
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
    area = (0, 60, 1024, 400) if b.SMALL else (0, 66, 1280, 524)
    with open(CONF, 'w') as f: f.write('area=%d,%d,%d,%d\n' % area)
    air = d.open()
    check('the phone is offered that size', air.size == area[2:], air.size)
    clip = ph.Clip(b.WORK, 'area', width=area[2], height=area[3], frames=8)
    air.show(clip)
    check('and its picture is right there', becomes(clip, area=area), d.told())
    os.remove(CONF)
    d.stop()


def part_guide(d):
    """The page says what to do until CarPlay is there."""
    d.forget()
    d.keyd.mode(1)
    write_words()
    memory, clip = b.memory(), ph.Clip(b.WORK, 'first')
    black = ph.Clip(b.WORK, 'black', source='color')     # made before: the dash waits 14 s for a picture
    d.start()
    check('page closed: no words', wait(lambda: stage() == 'WAIT_PAGE', 10) and wait(lambda: 'GUIDE ok' in d.text(), 2) and dashboard_only(), d.told())
    d.keyd.mode(PAGE)
    check('looks for a phone: open its settings', wait(lambda: reads(SETTINGS), 5) and stage() == 'SEARCH', (stage(), screen368.layers(), d.told()))
    d.keyd.mode(1)
    after = gone(3)
    check('page left: the words go at once', after is not None and after < .3 and dashboard_only(), after)
    d.keyd.mode(PAGE)
    check('page back: so are they', wait(lambda: reads(SETTINGS), 1), screen368.layers())
    page = b.Page()
    for half in 0, 1:
        page.set(True, half)
        check('the dash mirrors a phone: no words over it', wait(dashboard_only, 2) and d.words()[-1] == 'phone mirrored', (screen368.layers(), d.told()))
        page.set(False, half)
        check('and no longer, its last picture still on below: they are back', wait(lambda: reads(SETTINGS), 2) and d.words()[-1] == 'on', (screen368.layers(), d.told()))
    before, drawing = d.words(), threading.Thread(target=page.play, args=(4,))
    drawing.start()
    stayed = [reads(SETTINGS) for _ in iter(drawing.is_alive, False)]
    check('the Launcher draws its page again and again: the words stay', len(stayed) > 2 and all(stayed) and d.words() == before, (stayed, before, d.words()))
    page.set(False)
    child = max(b.pids('rx368'))
    os.kill(child, signal.SIGSTOP)
    after = gone(8)
    check('the receiver hangs: they go', after is not None and after < 5, after)
    os.kill(child, signal.SIGCONT)
    check('it goes on: they are back', wait(lambda: reads(SETTINGS), 3), screen368.layers())
    os.kill(child, signal.SIGSEGV)
    after = gone(3)
    check('it crashes: they go', after is not None and after < 1, after)
    check('it is started again: they are back', wait(lambda: reads(SETTINGS), 15), d.told())
    d.phone.owner_takes, d.phone.starts_missed = 2, 2
    air = d.phone.air
    d.phone.discoverable = True
    check('the phone shows its question: press Pair', wait(lambda: reads(PAIR), 15 * SCALE) and stage() == 'CONFIRM', (stage(), d.told()))
    check('then the one about CarPlay', wait(lambda: reads(ALLOW), 15 * SCALE) and stage() in ('IAP2_READY', 'AUTHENTICATED', 'WAIT_WIFI'), (stage(), d.told()))
    d.phone.discoverable, d.phone.owner_takes = False, .2
    check('the phone has come: its picture is next', d.another(air) and wait(lambda: reads(OPENING), 2), (stage(), screen368.layers(), d.told()))
    air = d.phone.air
    air.show(black)
    time.sleep(2)
    check('a phone begins with black ones: the words stay', reads(OPENING) and wait(lambda: '"black":10,' in read(RUN + '/video-stats'), 8), (screen368.layers(), read(RUN + '/video-stats')))
    air.show(clip)
    check('and CarPlay in their place, pixel by pixel', becomes(clip), (shown(clip), d.told()))
    d.keyd.mode(1); gone(2); d.keyd.mode(PAGE)
    check('page left and back: CarPlay, no words', becomes(clip, 3), (shown(clip), screen368.layers()))
    d.phone.leave()
    check('the phone goes away: the dash calls it, and says so', wait(lambda: reads(CALLING), 30 * SCALE) and stage() == 'BLUETOOTH', (stage(), d.told()))
    d.phone.starts_missed = 2
    d.phone.come_back()
    asks = []
    check('it is back, and slow: a session again', wait(lambda: asks.append(reads(ALLOW)) or d.another(air, 0), 60 * SCALE), d.told())
    check('and its owner, who agreed long ago, is not told to', not any(asks) and 'ASKED again 2' in d.text(), d.told())
    d.phone.air.show(clip)
    check('with the right picture', becomes(clip), d.told())
    d.stop()
    check('ended: nothing on the screen, its memory given back', dashboard_only() and not os.path.exists(RUN + '/layer') and
          wait(lambda: b.memory() == memory, 2), (screen368.layers(), memory, b.memory()))
    d.forget()
    d.phone.discoverable, d.phone.owner_agrees = True, False
    d.start()
    check('refused: the app knows what to do', wait(lambda: reads(APP), 60 * SCALE) and stage() == 'PAIRING_REFUSED', (stage(), d.told()))
    d.phone.discoverable, d.phone.owner_agrees = False, True
    for what, how in (('half a file', dict(cut=9, places=[WORDS])), ('one message too few', dict(count=4)), ('a place outside CarPlay\'s', dict(places=[(82, 40, 860, 86)]))):
        d.stop()
        write_words(**how)
        d.start()
        looks = wait(lambda: d.stages()[-1:] == ['SEARCH'], 10)      # stage() may still be the last run's
        time.sleep(1.5)
        check(what + ': no words, and all else as ever', looks and 'GUIDE none' in d.text() and dashboard_only(), d.told())
    d.stop()
    write_words(count=5)
    d.start()
    check('the words of an older app: those it has', wait(lambda: reads(SETTINGS), 10), d.told())
    d.stop()
    write_words()
    os.rename(b.ROOT + '/dev/fb0', b.ROOT + '/dev/fb0.away')
    d.start()
    looks = wait(lambda: d.stages()[-1:] == ['SEARCH'], 10)
    time.sleep(1.5)
    check('no way to see whether a phone is mirrored: no words, and all else as ever', looks and 'GUIDE none' in d.text() and dashboard_only(), d.told())
    d.stop()
    os.rename(b.ROOT + '/dev/fb0.away', b.ROOT + '/dev/fb0')
    os.remove(GUIDE)
    check('nothing the display would mind', b.errors() == '', b.errors())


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
    d.forget()
    d.phone.discoverable, d.phone.owner_takes = True, 8
    n, since = d.asked(), len(d.phone.log)
    d.start()
    d.keyd.mode(PAGE)
    check('stopped while the phone asks its owner: ends, and the phone knows', wait(lambda: d.asked() > n, 20) and d.stop() == 0 and
          d.phone.said('bluetooth closed', since) == ['dash left'], d.phone.log[since:])
    d.phone.owner_takes = .2
    d.chip.search_takes = 5.1
    n = d.chip.seen.count(0x0401)
    d.start()
    t = wait(lambda: d.chip.seen.count(0x0401) > n, 20) and time.time()
    check('stopped in the middle of a search: at once', d.stop() == 0 and time.time() - t < 2 and d.chip.seen[-2:] == [0x0402, 0x0c03], (time.time() - t, d.chip.seen[-3:]))
    d.chip.search_takes = .5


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
