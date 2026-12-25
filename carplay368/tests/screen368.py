# SPDX-License-Identifier: AGPL-3.0-or-later
"""What the rider would see: puts the layers of tests/dash_kernel together as the display does, and
turns decoded pictures into the same colours by the equations of the standards.

  python3 screen368.py OUT.ppm        the screen now
"""
import os, re, sys
import numpy as np

PROC = '/proc/dash368/'
SIZE = (1024, 600) if os.environ.get('SMALL') else (1280, 720)     # a 368K has the smaller one
LINE = re.compile(r'(\d)\.(\d) z (\d+) alpha (\d+)/(\d+) at (-?\d+),(-?\d+) (\d+)x(\d+) size (\d+)x(\d+) '
                  r'crop (\d+),(\d+) (\d+)x(\d+) format 0x([0-9a-f]+) space 0x([0-9a-f]+)')


def layers():
    out = {}
    for l in open(PROC + 'layers'):
        v = LINE.match(l)
        n = [int(x) for x in v.groups()[:15]]
        out[n[0], n[1]] = dict(z=n[2], alpha=(n[3], n[4]), at=tuple(n[5:9]), size=tuple(n[9:11]), crop=tuple(n[11:15]),
                               format=int(v[16], 16), space=int(v[17], 16))
    return out


class Changed(Exception):
    """A layer went while the screen was read."""


def pixels(c, n, l):
    """The picture of one layer as B, G, R, A."""
    w, h = l['size']
    data = open(PROC + f'{c}.{n}', 'rb').read()
    if len(data) < w * h * 4: raise Changed
    a = np.frombuffer(data[:w * h * 4], np.uint8).reshape(h, w, 4)
    x, y, cw, ch = l['crop']
    return a[y:y + ch, x:x + cw]


def screen():
    while True:
        try: return put_together()
        except Changed: pass


def put_together(width=SIZE[0], height=SIZE[1]):
    """Lowest zorder first; of two the same, the lower channel first (de_rtmx_layer_apply)."""
    out = np.zeros((height, width, 3), np.float64)
    for (c, n), l in sorted(layers().items(), key=lambda i: (i[1]['z'], i[0])):
        if l['format'] != 0: continue                     # a mirrored phone: not modelled
        p = pixels(c, n, l).astype(np.float64)
        x, y, w, h = l['at']
        if p.shape[:2] != (h, w): raise ValueError('scaled layer')
        mode, value = l['alpha']
        a = {0: p[..., 3:] / 255, 1: value / 255, 2: p[..., 3:] / 255 * value / 255}[mode]
        out[y:y + h, x:x + w] = out[y:y + h, x:x + w] * (1 - a) + p[..., :3] * a
    return np.rint(out).astype(np.uint8)


def resized(plane, width, height):
    """The slow way: every sample mixed from the four around its place."""
    def spots(to, start):
        at = np.clip((np.arange(to) + .5) * start / to - .5, 0, start - 1)
        low = np.floor(at).astype(int)
        # The NEON scaler addresses the two adjacent samples in steps of 1/128.
        fraction = np.floor((at - low) * 128) / 128
        return low, np.minimum(low + 1, start - 1), fraction
    y0, y1, fy = spots(height, plane.shape[0])
    x0, x1, fx = spots(width, plane.shape[1])
    p = plane.astype(np.float64)
    rows = p[y0] * (1 - fy)[:, None] + p[y1] * fy[:, None]
    return np.floor(rows[:, x0] * (1 - fx) + rows[:, x1] * fx + .5).astype(np.uint8)


def at_size(i420, width, height, to):
    """A decoded picture as the dash makes it fit an area of another size."""
    cw, ch, tw, th = (width + 1) // 2, (height + 1) // 2, (to[0] + 1) // 2, (to[1] + 1) // 2
    d = np.frombuffer(i420, np.uint8)
    out = [resized(d[:width * height].reshape(height, width), *to)]
    out += [resized(d[width * height + i * cw * ch:][:cw * ch].reshape(ch, cw), tw, th) for i in range(2)]
    return b''.join(p.tobytes() for p in out)


def colours(i420, width, height, bt709=False, full=False, to=None):
    """One decoded picture as B, G, R; `to`: the size it has on the screen."""
    if to and tuple(to) != (width, height): i420, width, height = at_size(i420, width, height, to), *to
    cw, ch = (width + 1) // 2, (height + 1) // 2
    d = np.frombuffer(i420, np.uint8)
    y = d[:width * height].reshape(height, width).astype(np.float64)
    planes = []
    for i in range(2):
        s = d[width * height + i * cw * ch:][:cw * ch].reshape(ch, cw).astype(np.int32)
        beside = np.concatenate([s[:, 1:], s[:, -1:]], 1)
        wide = np.empty((ch, cw * 2), np.int32)
        wide[:, 0::2], wide[:, 1::2] = s, (s + beside + 1) // 2     # every other pixel lies between two samples
        planes.append(np.repeat(wide, 2, 0)[:height, :width] - 128.0)
    u, v = planes
    kr, kb = (0.2126, 0.0722) if bt709 else (0.299, 0.114)
    kg = 1 - kr - kb
    luma, c = (y, 1) if full else ((y - 16) * 255 / 219, 255 / 224)
    rgb = [luma + 2 * (1 - kb) * c * u, luma - 2 * (1 - kb) * kb / kg * c * u - 2 * (1 - kr) * kr / kg * c * v,
           luma + 2 * (1 - kr) * c * v]
    return np.clip(np.floor(np.stack(rgb, 2) + .5), 0, 255).astype(np.uint8)


def difference(a, b): return int(np.abs(a.astype(np.int16) - b.astype(np.int16)).max())


def ppm(path, bgr):
    with open(path, 'wb') as f:
        f.write(b'P6\n%d %d\n255\n' % (bgr.shape[1], bgr.shape[0]) + bgr[..., ::-1].tobytes())


if __name__ == '__main__':
    ppm(sys.argv[1], screen())
