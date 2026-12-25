# SPDX-License-Identifier: AGPL-3.0-or-later
"""The picture: where it goes, that it is the right one, and that nothing can leave it over the
dashboard. The programs are the shipped ones; see bench368.py for the machine.
    [SMALL=1] python3 tests/test_picture368.py [part ...]
"""
import os, re, signal, sys, time
import numpy as np
from bench368 import *

BOX = (400, 180, 480, 270)                   # like the box of the rear camera
BOX_COLOUR = 'ffe01080'
W, H = 1280, 524             # fixed clip in demo.h264, independent of the phone's negotiated size


def area_of(screen): return screen[AREA[1]:AREA[1] + AREA[3]]


def is_colour(part, text): return bool((part == colour(text)).all())


def box_of(screen): return screen[BOX[1]:BOX[1] + BOX[3], BOX[0]:BOX[0] + BOX[2]]


def demo_shown(p=None):
    """The layer of CarPlay, once there is one."""
    return wait(lambda: carplay() or (p and p.poll() is not None), 10)


def matches():
    """The screen's area against every picture decoded so far: the smallest difference."""
    a = area_of(screen368.screen())
    return min((screen368.difference(screen368.colours(d, W, H, bt709=True, to=AREA[2:]), a) for d in decoded(W, H)[-12:]), default=999)


def gone(seconds):
    """How long until only the dashboard is left, or None."""
    t = time.time()
    return time.time() - t if wait(lambda: (2, 0) not in screen368.layers() and (3, 0) not in screen368.layers(), seconds) else None


def part_demo():
    clean_screen()
    before = memory()
    p = start('demo', '4')
    where = demo_shown(p)
    time.sleep(1)
    layers = screen368.layers()
    check('demo: a free UI channel, right over the dashboard', where == (2, 0) and layers[2, 0]['z'] == 6, layers)
    check('demo: the area between the dash\'s own strips', layers[2, 0]['at'] == WINDOW and layers[2, 0]['crop'] == (0, 0, *WINDOW[2:]), layers)
    check('demo: the picture on the screen is the decoded one', matches() <= CLOSE, matches())
    s = screen368.screen()
    check('demo: only the phone and QR covered, rear ABS clear', outside_picture(s))
    check('demo: the layer of the mirrored phone is as it was', layers[0, 0]['alpha'] == (1, 255) and layers[0, 0]['at'] == MIRROR, layers)
    text = p.communicate()[0].decode()
    check('demo: ends OK', p.returncode == 0 and text.endswith('OK\n') and f'PICTURE {W} {H}' in text, text)
    check('demo: layer off, note gone, memory back', gone(1) is not None and not os.path.exists(RUN + '/layer') and
          wait(lambda: memory() == before, 2), (screen368.layers(), memory(), before))
    check('demo: nothing the display would mind', errors() == '', errors())
    check('demo: every picture decoded', len(decoded(W, H)) == 40, len(decoded(W, H)))


def part_probe():
    clean_screen()
    before = memory()
    code, text = rx('probe')
    # Probe reports the display layer including the transparent strip above a 368K picture.
    # part_demo independently checks its visible pixels and the exact QR mask.
    check('probe: names the layer window', 'AREA %d,%d %dx%d\n' % WINDOW in text and 'SCREEN ok channel 2 z 6' in text and 'DECODER ok' in text, text)
    check('probe: the decoder gives the right picture, to the bit', 'PICTURE ok 20 of 1280x524 at 0,0 format 1 stride 1280 rows 528 matrix 1 range 0' in text, text)
    check('probe: lists what is on', 'LAYER 1.0 z 5 ' in text and 'LAYER 0.0 z 0 ' in text and text.count('LAYER') == 2, text)
    check('probe: leaves nothing', set(screen368.layers()) == {(0, 0), (1, 0)} and wait(lambda: memory() == before, 2) and not errors() and
          not os.path.exists(RUN + '/layer'), (screen368.layers(), errors()))
    code, text = rx('probe', env={'FAKE_CEDAR_NV21': '1'})
    check('probe: and so in the decoder\'s other format', 'PICTURE ok 20 of 1280x524 at 0,0 format 5' in text, text)
    code, text = rx('probe', env={'FAKE_CEDAR_WRONG': '1'})
    check('probe: one sample wrong by one step is found', 'PICTURE wrong 20 of 1280x524' in text and code == 1, text)
    code, text = rx('probe', env={'FAKE_CEDAR_HANG': '5'}, timeout=60)
    check('probe: a decoder that hangs is found', 'PICTURE none' in text and code == 1 and not pids('worker368'), text)
    open(PROC + 'refuse', 'w').write('1')
    code, text = rx('probe')
    check('probe: a display that takes no memory of ours', 'SCREEN refused' in text and code == 1, text)
    open(PROC + 'refuse', 'w').write('0')
    paint(2, 0, 6, BOX, BOX_COLOUR); paint(3, 0, 7, BOX, BOX_COLOUR)
    check('probe: no free channel', 'SCREEN none-free' in rx('probe')[1])
    paint_off(2); paint_off(3); paint_off(1)
    check('probe: no dashboard', 'SCREEN no-dashboard' in rx('probe')[1])


def part_box():
    clean_screen()
    paint(2, 0, 6, BOX, BOX_COLOUR)          # the camera was first: highest zorder + 1
    p = start('demo', '6')
    where = demo_shown(p)
    time.sleep(.5)
    s = screen368.screen()
    check('box first: CarPlay takes the other channel, under the box', where == (3, 0) and screen368.layers()[3, 0]['z'] == 5 and
          is_colour(box_of(s), BOX_COLOUR), screen368.layers())
    check('box first: CarPlay is over the dashboard all the same', not (area_of(s)[:100] == colour(DASHBOARD[4])).all(2).any())
    paint_off(2)
    check('box gone: CarPlay right over the dashboard again', wait(lambda: screen368.layers().get((3, 0), {}).get('z') == 6, 2), screen368.layers())
    check('box gone: the picture is whole', matches() <= CLOSE, matches())
    p.send_signal(signal.SIGTERM); p.wait(5)
    p = start('demo', '6')
    demo_shown(p)
    time.sleep(.5)
    paint(3, 0, 7, BOX, BOX_COLOUR)          # now CarPlay was first
    time.sleep(.8)
    s = screen368.screen()
    check('box second: on top, CarPlay stays where it is', is_colour(box_of(s), BOX_COLOUR) and screen368.layers()[2, 0]['z'] == 6, screen368.layers())
    paint(3, 0, 8, BOX, BOX_COLOUR); time.sleep(.6); paint(3, 0, 9, BOX, BOX_COLOUR); time.sleep(.6)
    check('box second: CarPlay does not climb after it', screen368.layers()[2, 0]['z'] == 6, screen368.layers())
    p.send_signal(signal.SIGTERM); p.wait(5)
    check('box: still there when CarPlay ends', set(screen368.layers()) == {(0, 0), (1, 0), (3, 0)}, screen368.layers())
    check('box: nothing the display would mind', errors() == '', errors())


def part_launcher():
    """The Launcher and others change their layers while CarPlay shows."""
    clean_screen()
    p = start('demo', '12')
    demo_shown(p)
    paint(1, 0, 8, DASHBOARD[3], DASHBOARD[4])
    check('dashboard moves up: CarPlay follows', wait(lambda: screen368.layers().get((2, 0), {}).get('z') == 9, 1.5), screen368.layers())
    paint_off(1)
    check('no dashboard: no CarPlay', wait(lambda: (2, 0) not in screen368.layers(), 1.5), screen368.layers())
    paint(1, 0, 5, DASHBOARD[3], DASHBOARD[4])
    check('dashboard back: CarPlay back', wait(lambda: screen368.layers().get((2, 0), {}).get('z') == 6, 1.5), screen368.layers())
    paint(2, 0, 9, BOX, BOX_COLOUR)          # over CarPlay's own layer
    check('channel taken: CarPlay moves, the other layer stays', wait(lambda: carplay() == (3, 0), 1.5) and
          screen368.layers()[2, 0]['at'] == BOX, screen368.layers())
    paint(0, 0, 0, MIRROR, 'ff000000', 1, 255)
    time.sleep(.6)
    check('a mirrored phone under it changes nothing', matches() <= CLOSE or is_colour(box_of(screen368.screen()), BOX_COLOUR), screen368.layers())
    paint(3, 0, 10, (0, 0, 64, 64), BOX_COLOUR)
    check('no channel left: CarPlay gives way', wait(lambda: 'none-free' in read(RUN + '/cedar-error') and carplay() is None, 1.5) and
          screen368.layers()[3, 0]['at'] == (0, 0, 64, 64) and screen368.layers()[2, 0]['at'] == BOX, screen368.layers())
    paint_off(2); paint_off(3)
    check('a channel free again: CarPlay back', wait(lambda: carplay() == (2, 0), 1.5), screen368.layers())
    p.send_signal(signal.SIGTERM); p.wait(5)
    check('launcher: nothing the display would mind', errors() == '', errors())


def part_refuse():
    clean_screen()
    p = start('demo', '20')
    demo_shown(p)
    open(PROC + 'refuse', 'w').write('1')
    text = p.communicate(timeout=15)[0].decode()
    check('display refuses a picture: said, layer off', 'FAIL picture' in text and '"stage":"set-layer"' in text and gone(1) is not None, text)
    open(PROC + 'refuse', 'w').write('0')
    check('display takes pictures again: works again', rx('demo', '1')[1].endswith('OK\n'))


def part_requests():
    """Every request to the display can spoil one of the Launcher's: few, and none about its layers."""
    for nolist in (False, True):
        clean_screen()
        open('/sys/module/dash368_kernel/parameters/nolist', 'w').write('NY'[nolist])
        try:
            before = {n: number(n) for n in ('gets', 'dashboard_gets', 'sets')}
            p = start('demo', '4')
            demo_shown(p)
            p.communicate(timeout=20)
            n = {k: number(k) - v for k, v in before.items()}
            if nolist: check('a kernel without the list: works as before', n['sets'] > 20 and errors() == '', n)
            else: check('requests: one for a picture, none about the dashboard', n['dashboard_gets'] == 0 and n['sets'] > 20 and n['gets'] <= 8, n)
        finally: open('/sys/module/dash368_kernel/parameters/nolist', 'w').write('N')
    clean_screen()
    ghost(2)
    paint(3, 0, 7, BOX, BOX_COLOUR)
    check('a layer without a size is on in channel 2', 'lyr[0] z[0]' in read('/sys/class/disp/disp/attr/sys').split('ch[2]')[1])
    p = start('demo', '3')
    check('and another program has 3: CarPlay takes 2', demo_shown(p) == (2, 0) and screen368.layers()[2, 0]['z'] == 6, screen368.layers())
    p.communicate(timeout=20)
    check('and it is gone afterwards', (2, 0) not in screen368.layers() and errors() == '', (screen368.layers(), errors()))


def part_kill():
    clean_screen()
    p = start('demo', '20')
    demo_shown(p)
    kill(signal.SIGKILL, 'worker368')
    after = gone(5)
    text = p.communicate(timeout=10)[0].decode()
    check('picture process killed: rx368 takes the picture off', after is not None and after < 1.5 and 'FAIL picture' in text, (after, text))
    p = start('demo', '20')
    demo_shown(p)
    kill(signal.SIGKILL, 'rx368')
    after = gone(5)
    check('rx368 killed: the picture process takes it off', after is not None and after < .5, after)
    check('rx368 killed: the picture process ends', wait(lambda: not pids('worker368'), 5))
    p.wait()
    p = start('demo', '20')
    demo_shown(p)
    kill(signal.SIGSTOP, 'rx368')
    after = gone(6)
    check('rx368 hangs: the picture goes after three seconds', after is not None and 1.5 < after < 3.8, after)
    kill(signal.SIGCONT, 'rx368')
    check('rx368 goes on: the picture comes back', demo_shown() == (2, 0))
    kill(signal.SIGSTOP, 'rx368', 'worker368')
    kill(signal.SIGKILL, 'rx368', 'worker368')
    p.wait()
    time.sleep(.3)
    check('both killed at once: the layer stays (the kernel keeps it)', (2, 0) in screen368.layers())
    code, text = rx('clear')
    check('clear: takes it off', code == 0 and gone(.5) is not None and not os.path.exists(RUN + '/layer'), text)
    check('clear: again, with nothing to do', rx('clear')[0] == 0 and set(screen368.layers()) == {(0, 0), (1, 0)})


def part_hang():
    clean_screen()
    p = start('demo', '20', env={'FAKE_CEDAR_HANG': '5'})
    demo_shown(p)
    t = time.time()
    text = p.communicate(timeout=25)[0].decode()
    check('decoder hangs: given up, layer off', 'FAIL picture' in text and gone(.5) is not None and not pids('worker368'), (time.time() - t, text))
    p = start('demo', '20')
    demo_shown(p)
    kill(signal.SIGSTOP, 'worker368')
    text = p.communicate(timeout=25)[0].decode()
    check('picture process hangs: given up, layer off', 'FAIL picture' in text and gone(.5) is not None and not pids('worker368'), text)


def part_formats():
    clean_screen()
    p = start('demo', '3', env={'FAKE_CEDAR_NV21': '1'})
    demo_shown(p)
    time.sleep(1)
    check('decoder gives NV21 though planar was asked: the same picture', matches() <= CLOSE, matches())
    p.communicate()
    check('formats: nothing the display would mind', errors() == '', errors())


prepare()
parts = [n[5:] for n in dir() if n.startswith('part_')]
for part in sys.argv[1:] or parts:
    print('--', part, flush=True)
    globals()['part_' + part]()
clean_screen(mirror=False)
finish()
