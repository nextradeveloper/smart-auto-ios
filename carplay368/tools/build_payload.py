#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Pack the built programs as the folder the app brings.

  build_payload.py <folder with rx368, worker368, mdnsd368> <payload/N>

A payload folder that is out is never changed: the app compares its number with the one it put on
the dash. A new build gets the next number, in project.yml and in DashCarPlay.build.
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
    print(name, len(data))
