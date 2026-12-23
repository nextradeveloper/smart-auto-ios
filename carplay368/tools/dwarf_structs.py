#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Print C structs and enums from a library's own DWARF, with offsets.

    python -I dwarf_structs.py /path/to/libvdecoder.so VideoPicture VConfig ScMemOpsS

Reads the file only. This is how src/rx368 got the decoder's layout: the
368G's libvdecoder.so was shipped with its debug information.
"""
import sys

from elftools.elf.elffile import ELFFile


def name(d):
    a = d.attributes.get('DW_AT_name')
    return a.value.decode() if a else None


def target(d):
    return d.get_DIE_from_attribute('DW_AT_type') if 'DW_AT_type' in d.attributes else None


def spell(d, depth=0):
    if d is None:
        return 'void'
    t = d.tag
    if t == 'DW_TAG_pointer_type':
        i = target(d)
        return 'fn*' if i is not None and i.tag == 'DW_TAG_subroutine_type' else spell(i, depth + 1) + '*'
    if t == 'DW_TAG_const_type':
        return 'const ' + spell(target(d), depth + 1)
    if t == 'DW_TAG_array_type':
        n = [c.attributes['DW_AT_upper_bound'].value + 1 for c in d.iter_children() if 'DW_AT_upper_bound' in c.attributes]
        return spell(target(d), depth + 1) + ''.join('[%d]' % x for x in n)
    return name(d) or t.replace('DW_TAG_', '')


def main():
    path, wanted = sys.argv[1], set(sys.argv[2:])
    seen = set()
    with open(path, 'rb') as f:
        for cu in ELFFile(f).get_dwarf_info().iter_CUs():
            for d in cu.iter_DIEs():
                n = name(d)
                if n not in wanted or n in seen:
                    continue
                s = d
                while s is not None and s.tag == 'DW_TAG_typedef':
                    s = target(s)
                if s is None or 'DW_AT_declaration' in s.attributes or \
                        s.tag not in ('DW_TAG_structure_type', 'DW_TAG_enumeration_type'):
                    continue
                seen.add(n)
                print('%s %s size=%d' % (s.tag.replace('DW_TAG_', '').replace('_type', ''), n, s.attributes['DW_AT_byte_size'].value))
                for c in s.iter_children():
                    if c.tag == 'DW_TAG_member':
                        print('  +0x%03x %-28s %s' % (c.attributes['DW_AT_data_member_location'].value, spell(target(c)), name(c)))
                    elif c.tag == 'DW_TAG_enumerator':
                        print('  %-44s %s' % (name(c), hex(c.attributes['DW_AT_const_value'].value)))
            if seen == wanted:
                break
    for n in sorted(wanted - seen):
        print('not found: ' + n)


if __name__ == '__main__':
    main()
