#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Pack the built programs as the folder the app downloads, and give the app their SHA-256.

  build_payload.py <folder with rx368, worker368, mdnsd368> <payload/N> [DashCarPlaySetup.swift]

A published payload folder is never changed: apps already out check these sums. A new build gets
the next number, and DashCarPlay.source in the app names it.
"""
import gzip, hashlib, os, sys

PROGRAMS = ('rx368', 'worker368', 'mdnsd368')
here = os.path.dirname(os.path.abspath(__file__))
built, out = sys.argv[1:3]
os.makedirs(out, exist_ok=True)


def text(name):
    with open(os.path.join(here, '..', 'install', name), 'rb') as f:
        return f.read().replace(b'\r\n', b'\n')


files, sums = {}, []
for name in PROGRAMS:
    with open(os.path.join(built, name), 'rb') as f:
        data = f.read()
    assert data[:4] == b'\x7fELF' and data[18:20] == b'\xb7\x00', name + ' is not an ARM64 program'
    files[name + '.gz'] = gzip.compress(data, 9, mtime=0)
    sums.append((hashlib.md5(data).hexdigest(), name))
files['S98carplay368'] = text('S98carplay368')
sums.append((hashlib.md5(files['S98carplay368']).hexdigest(), 'S98carplay368'))
files['md5.txt'] = ''.join('%s  %s\n' % s for s in sums).encode()
files['carplay368_setup.sh'] = text('carplay368_setup.sh')

for name, data in files.items():
    with open(os.path.join(out, name), 'wb') as f:
        f.write(data)
rows = ''.join('        ("%s", "%s"),\n' % (n, hashlib.sha256(d).hexdigest()) for n, d in files.items())
print(rows, end='')
if len(sys.argv) > 3:
    with open(sys.argv[3], encoding='utf-8', newline='') as f:
        s = f.read()
    head, rest = s.split('// payload-begin', 1)
    tail = rest.split('// payload-end', 1)[1]
    nl = '\r\n' if '\r\n' in s else '\n'
    with open(sys.argv[3], 'w', encoding='utf-8', newline='') as f:
        f.write(head + '// payload-begin' + nl + rows.replace('\n', nl) + '        // payload-end' + tail)
