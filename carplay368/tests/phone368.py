# SPDX-License-Identifier: GPL-3.0-only
"""An iPhone for the tests, from the radio up: the dash's Bluetooth chip with the phone behind it
(HCI, L2CAP, SDP, RFCOMM, iAP2), the phone's Wi-Fi, and its side of an AirPlay screen session.

It is written from the protocols, not from the dash's sources, and it is strict: whatever a real
phone would not accept ends the session, with the reason in `log`. Its media part follows
session_tcp.py and airplay_fixture.py of evoking6/zontes-carplay (GPL-3.0). What it cannot show is
Apple's own judgement of an accessory identity: it accepts the one identity the test made.
"""
import ctypes, hashlib, os, plistlib, queue, random, re, shutil, socket, struct, subprocess, sys, threading, time

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, ed25519, utils, x25519
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import pkcs7

DASH_MAC = '0A:11:22:33:44:55'
UNHEARD = 20                                     # seconds until a phone gives up a dash that said nothing any more


class Refused(Exception): pass


def need(what, why):
    if not what: raise Refused(why)


def wire(mac): return bytes(int(x, 16) for x in reversed(mac.split(':')))


def text_mac(b): return ':'.join('%02X' % x for x in reversed(b))


# ---- Bluetooth ----

class Bluetooth:
    """The chip on a serial port, answering as the AIC8800D80 does, and the phones it can reach."""

    def __init__(self, fd, phones):
        self.fd, self.phones, self.lock = fd, {p.mac: p for p in phones}, threading.RLock()
        self.seen, self.speak, self.link = [], True, None
        self.name, self.with_dbm, self.search_takes, self.searching = '', False, .5, None
        self.scan, self.extended, self.kind, self.calling = 0, b'', b'', None
        self.secure, self.fast, self.refuses, self.heard = False, {}, (), []         # heard: since when a phone hears the dash, and until when
        threading.Thread(target=self.read, daemon=True).start()

    def event(self, code, body):
        if self.speak: self.write(bytes([4, code, len(body)]) + body)

    def write(self, data):
        with self.lock:
            while data: data = data[os.write(self.fd, data):]

    def read(self):
        buf = b''
        while True:
            try: buf += os.read(self.fd, 4096)
            except OSError: return
            while buf:
                if buf[0] not in (1, 2): buf = buf[1:]; continue
                head = 4 if buf[0] == 1 else 5
                if len(buf) < head: break
                size = buf[3] if buf[0] == 1 else struct.unpack_from('<H', buf, 3)[0]
                if len(buf) < head + size: break
                body, kind, first = buf[head:head + size], buf[0], struct.unpack_from('<H', buf, 1)[0]
                buf = buf[head + size:]
                with self.lock:
                    try:
                        if kind == 1: self.command(first, body)
                        elif self.link: self.link.acl(first, body)
                    except Refused as e:
                        link = self.link
                        if link: link.phone.say('refused', e); link.drop()

    def later(self, seconds, what):
        t = threading.Timer(seconds, what)
        t.daemon = True
        t.start()

    def command(self, op, arg):
        self.seen.append(op)
        if op in self.refuses: self.event(0x0e, struct.pack('<BHB', 1, op, 1)); return      # a chip that does not know it

        def done(body=b'', status=0): self.event(0x0e, struct.pack('<BHB', 1, op, status) + body)
        def started(status=0): self.event(0x0f, struct.pack('<BBH', status, 1, op))
        link = self.link
        if op == 0x0c03:
            if link:                                         # the phone does not hear of it
                link.phone.unheard = time.time() + UNHEARD
                link.gone('chip reset')
            self.link, self.with_dbm, self.searching, self.secure = None, False, None, False
            self.scan, self.extended, self.kind, self.fast = 0, b'', b'', {}
            self.hears()
            if self.calling: self.calling.say('call lost'); self.calling = None
            done()
        elif op == 0x0c7a:                                   # as the dash's chip did to the riders of build 7
            if self.scan or self.calling or link: done(status=0x0c)
            else: self.secure = True; done()
        elif op == 0x0c13:
            need(len(arg) == 248, 'name length')
            self.name = arg.split(b'\0')[0].decode()
            done()
        elif op == 0x0c1a: self.scan = arg[0]; done(); self.hears(); self.look()
        elif op in (0x0c1c, 0x0c1e, 0x0c43, 0x0c47):
            if op < 0x0c40:
                every, long = struct.unpack('<HH', arg)
                need(0x12 <= every <= 0x1000 and 0x11 <= long <= every and not every & 1, 'how often the chip listens')
            else: need(arg in (b'\0', b'\1'), 'how the chip listens')
            self.fast[op] = arg; done()
        elif op == 0x0c52:
            need(len(arg) == 241, 'extended answer length')
            self.extended = arg[1:]; done()
        elif op == 0x0c24: self.kind = arg; done()
        elif op == 0x0409:
            started()
            p, self.calling = self.calling, None
            need(p and arg == wire(p.mac) + b'\1', 'nobody called')
            p.say('dash answers', self.secure)
            self.link = Link(self, p, called=True)
            self.event(0x03, struct.pack('<BH', 0, self.link.handle) + arg[:6] + b'\1\0')
            self.link.first()
        elif op == 0x0c45: self.with_dbm = arg == b'\1'; done()
        elif op == 0x1001: done(struct.pack('<BHBHH', 13, 1, 13, 2875, 1))
        elif op == 0x1009: done(wire(DASH_MAC))
        elif op == 0x1005: done(struct.pack('<HBHH', 1021, 64, 8, 8))
        elif op == 0x0401:
            started()
            search = self.searching = object()
            self.hears()

            def answers():
                with self.lock:
                    if self.searching is not search: return
                    self.searching = None
                    self.hears(); self.look()
                    self.found('00:1B:DC:0F:0F:0F', (0x04, 0x04, 0x24), -30)          # a headset, nearer than any phone
                    for p in self.phones.values():
                        if p.near and p.bluetooth_on and p.discoverable:
                            for dbm in (p.dbm - 9, p.dbm): self.found(p.mac, (0x0c, 0x02, 0x7a), dbm)     # a smartphone, heard twice
                    self.event(0x01, b'\0')
                    self.later(.5, lambda: self.searching or (self.event(0x0e, b'\1\0\0'), self.event(0x0f, b'\0\1\0\0')))      # as chips do at any time: it takes commands
            self.later(self.search_takes, answers)
        elif op == 0x0402: self.searching = None; done(); self.hears(); self.look()
        elif op == 0x0419:                                   # names: only build 2 asked for them
            started()
            p = self.phones.get(text_mac(arg[:6]))
            self.event(0x07, (b'\0' + arg[:6] + p.name.encode().ljust(248, b'\0')) if p and p.near else b'\x04' + arg[:6] + bytes(248))
        elif op == 0x0405:
            started()
            p = self.phones.get(text_mac(arg[:6]))
            # One it is not paired with, an iPhone lets in only while its Bluetooth settings are open.
            if p and p.near and p.bluetooth_on and (p.discoverable or DASH_MAC in p.link_keys) and time.time() > p.unheard:
                self.link = Link(self, p)
                self.event(0x03, struct.pack('<BH', 0, self.link.handle) + arg[:6] + b'\1\0')
            else: self.later(1, lambda: self.event(0x03, struct.pack('<BH', 4, 0) + arg[:6] + b'\1\0'))   # page timeout
        elif op in (0x0411, 0x0413, 0x0406, 0x040b, 0x040c, 0x042b, 0x042c, 0x042d, 0x1408):
            if not link: started(2) if op in (0x0411, 0x0413, 0x0406) else done(arg[:6], 2)
            else: link.command(op, arg, started, done)
        else: done()


    def offered(self):
        """What a phone's list of accessories says of the dash: its name, if it is to be found and one for iAP2."""
        at, said = 0, {}
        while at < len(self.extended) and self.extended[at]:
            n = self.extended[at]; said[self.extended[at + 1]] = self.extended[at + 2:at + 1 + n]; at += 1 + n
        services = [said.get(7, b'')[i:i + 16][::-1] for i in range(0, len(said.get(7, b'')), 16)]
        if self.scan == 3 and self.kind[1:2] == b'\4' and Queries.IAP2 in services and Queries.CARPLAY in services: return said[9].decode()

    def hears(self):
        """Keeps when the dash could be found and called: a chip that searches does not listen."""
        now, there = time.time(), bool(self.offered()) and not self.searching and not self.link
        if there and (not self.heard or self.heard[-1][1]): self.heard.append([now, None])
        elif not there and self.heard and not self.heard[-1][1]: self.heard[-1][1] = now

    def deaf(self, since):
        """The longest time since then in which the dash could not be called."""
        times = [(max(a, since), z or time.time()) for a, z in self.heard if (z or time.time()) > since]
        ends = [since] + [z for _, z in times]
        return max(a - z for z, a in zip(ends, [a for a, _ in times] + [time.time()]))

    def look(self):
        """A phone whose owner chose the dash calls as soon as it can."""
        for p in self.phones.values():
            if p.chooses and not self.searching and p.near and p.bluetooth_on and not self.link and not self.calling and self.offered():
                p.say('chosen', self.offered())
                self.calling, p.chooses = p, False
                self.later(.3, lambda: self.calling is p and self.event(0x04, wire(p.mac) + bytes([0x0c, 2, 0x7a, 1])))

    def found(self, mac, kind, dbm):
        """One answer to a search; with its strength, if the dash asked for that."""
        if self.with_dbm: self.event(0x22, bytes([1]) + wire(mac) + bytes([1, 0, *kind, 0, 0, dbm & 255]))
        else: self.event(0x02, bytes([1]) + wire(mac) + bytes([1, 0, 0, *kind, 0, 0]))


class Link:
    """One connection between the dash and a phone: security, then L2CAP."""

    def __init__(self, chip, phone, called=False):
        self.chip, self.phone, self.handle, self.called, self.queries, self.asks = chip, phone, 0x0080, called, None, False
        self.rx, self.secure, self.serial, self.channels, self.next_cid = b'', False, 0, {}, 0x0041
        self.waiting, self.open = {}, True
        phone.link = self
        phone.say('bluetooth connected')

    def first(self):
        """The phone called: it asks what the dash is, then it pairs."""
        self.signal(0x0a, struct.pack('<H', 2))
        self.queries = Queries(self, self.pair)

    def pair(self):
        if self.phone.forgets_to_pair: self.phone.say('waits for the dash'); return    # then the dash begins
        self.chip.event(0x32, wire(self.phone.mac) + bytes([1, 0, 3]))
        self.chip.event(0x31, wire(self.phone.mac))

    def command(self, op, arg, started, done):
        chip, phone, mac = self.chip, self.phone, wire(self.phone.mac)
        known = phone.link_keys.get(DASH_MAC)
        if op == 0x0411:                                     # authenticate: does the dash have a key?
            self.asks = True
            started(); chip.event(0x17, mac)
        elif op == 0x040b:
            done(mac)
            ok = known is not None and arg[6:] == known
            phone.say('bluetooth key ' + ('accepted' if ok else 'refused'))
            chip.event(0x06, struct.pack('<BH', 0 if ok else 5, self.handle))
        elif op == 0x040c:
            done(mac); chip.event(0x31, mac)
        elif op == 0x042b:
            need(arg[6] == 1 and arg[8] & 1, 'pairing without a number to compare')
            done(mac)
            chip.event(0x32, mac + bytes([1, 0, 5]))
            self.number = random.randrange(1000000)
            phone.say('bluetooth number', self.number)
            chip.event(0x33, mac + struct.pack('<I', self.number))
        elif op == 0x042c:
            done(mac)
            def answered():
                with chip.lock:
                    ok = phone.owner_agrees
                    chip.event(0x36, bytes([0 if ok else 5]) + mac)
                    if ok:
                        phone.link_keys[DASH_MAC] = os.urandom(16)
                        chip.event(0x18, mac + phone.link_keys[DASH_MAC] + b'\x08')
                        phone.say('bluetooth paired')
                    if not self.called or self.asks: chip.event(0x06, struct.pack('<BH', 0 if ok else 5, self.handle))
                    elif not ok: self.drop()
                    elif not phone.forgets_to_encrypt: chip.event(0x08, struct.pack('<BHB', 0, self.handle, 2)); self.secure = True
            chip.later(phone.owner_takes, answered)
        elif op == 0x042d: done(mac); chip.event(0x36, b'\5' + mac)
        elif op == 0x0413: started(); chip.event(0x08, struct.pack('<BHB', 0, self.handle, 2)); self.secure = True
        elif op == 0x1408: done(struct.pack('<HB', self.handle, 16)); self.start()
        elif op == 0x0406: started(); self.gone('dash left'); chip.event(0x05, struct.pack('<BHB', 0, self.handle, 0x16))

    def gone(self, why):
        if self.open: self.phone.say('bluetooth closed', why)
        self.open = False
        if self.chip.link is self: self.chip.link = None

    def drop(self):
        """The phone goes out of range or ends the connection."""
        with self.chip.lock:
            if self.open: self.gone('phone left'); self.chip.event(0x05, struct.pack('<BHB', 0, self.handle, 0x13))

    # L2CAP

    def acl(self, first, body):
        chip = self.chip
        chip.event(0x13, struct.pack('<BHH', 1, self.handle, 1))
        need((self.secure or self.called) and first & 0xfff == self.handle, 'data before encryption')
        self.rx = body if first >> 12 & 3 == 0 else self.rx + body
        if len(self.rx) < 4 or len(self.rx) < 4 + struct.unpack_from('<H', self.rx)[0]: return
        size, cid = struct.unpack_from('<HH', self.rx)
        need(len(self.rx) == size + 4, 'L2CAP length')
        data, self.rx = self.rx[4:], b''
        if self.queries and self.queries.feed(cid, data): return
        if cid == 1: self.signals(data)
        elif cid in self.channels: self.channels[cid]['feed'](data)

    def pdu(self, cid, data):
        data, flag = struct.pack('<HH', len(data), cid) + data, 2
        while data:                                          # smaller than the buffer, as phones do
            piece, data = data[:339], data[339:]
            self.chip.write(b'\2' + struct.pack('<HH', self.handle | flag << 12, len(piece)) + piece)
            flag = 1

    def signal(self, code, body, reply_to=None):
        if reply_to is None:
            self.serial = self.serial % 255 + 1
            reply_to = self.serial
        self.pdu(1, struct.pack('<BBH', code, reply_to, len(body)) + body)
        return reply_to

    def start(self):
        self.signal(0x0a, struct.pack('<H', 2))              # which extended features?
        if self.called: self.queries = Queries(self, lambda: None)               # asks again, while the dash asks it
        else: self.waiting['sdp'] = self.signal(0x02, struct.pack('<HH', 1, 0x0070))   # the phone looks for services, too

    def signals(self, data):
        while data:
            code, number, size = struct.unpack_from('<BBH', data)
            body, data = data[4:4 + size], data[4 + size:]
            need(len(body) == size, 'L2CAP signal length')
            if code == 0x02:
                psm, peer = struct.unpack('<HH', body)
                need(self.secure, 'channel before encryption')
                cid, self.next_cid = self.next_cid, self.next_cid + 1
                self.signal(0x03, struct.pack('<HHHH', 0, peer, 1, 2), number)       # pending: asking
                if psm not in (1, 3) or self.phone.shy:
                    if psm in (1, 3): self.phone.shy -= 1; self.phone.say('bluetooth channel refused', psm)
                    self.signal(0x03, struct.pack('<HHHH', 0, peer, 2 if psm not in (1, 3) else 4, 0), number)
                    if psm in (1, 3) and self.phone.busy: self.phone.busy -= 1; self.drop(); return
                    continue
                c = self.channels[cid] = {'psm': psm, 'peer': peer, 'configured': 0}
                send = lambda sdu, peer=peer: self.pdu(peer, sdu)
                c['feed'] = Services(send, self.phone.is_iphone).feed if psm == 1 else Serial(send, self.phone, self).feed
                self.signal(0x03, struct.pack('<HHHH', cid, peer, 0, 0), number)
                self.signal(0x04, struct.pack('<HH', peer, 0) + struct.pack('<BBH', 1, 2, 1010))
            elif code == 0x03:
                need(struct.unpack('<HHHH', body)[2] == 2, 'the dash has no services of its own')
            elif code == 0x04:
                cid, flags = struct.unpack_from('<HH', body)
                need(cid in self.channels and not flags, 'L2CAP configuration')
                self.signal(0x05, struct.pack('<HHH', self.channels[cid]['peer'], 0, 0), number)
            elif code == 0x05: need(struct.unpack_from('<H', body, 4)[0] == 0, 'L2CAP configuration refused')
            elif code == 0x06:
                cid, peer = struct.unpack('<HH', body)
                self.channels.pop(cid, None)
                self.signal(0x07, body, number)
            elif code == 0x0a:
                self.signal(0x0b, body + struct.pack('<HI', 0, 0x80), number)
            elif code == 0x08: self.signal(0x09, body, number)


class Queries:
    """A phone that called looks at the dash's services on a channel of its own, as an iPhone does before it pairs."""
    IAP2 = bytes.fromhex('00000000decafadedecadeafdecacaff')
    CARPLAY = bytes.fromhex('ec884348cd4140a29727575d50bf1fd3')
    CID = 0x0060

    def __init__(self, link, then):
        self.link, self.then, self.peer, self.ready, self.got, self.step = link, then, 0, set(), b'', 0
        self.number = link.signal(0x02, struct.pack('<HH', 1, self.CID))

    def ask(self, more=b'\0'):
        uuid, count = ((b'\x35\3\x19\1\0', 60), (b'\x35\x11\x1c' + self.IAP2, 400), (b'\x35\x11\x1c' + self.CARPLAY, 20), (b'\x35\3\x19\x12\0', 400))[self.step]
        body = uuid + struct.pack('>H', count) + b'\x35\5\x0a\0\0\xff\xff' + more
        self.link.pdu(self.peer, struct.pack('>BHH', 6, 7 + self.step, len(body)) + body)

    def feed(self, cid, p):
        link = self.link
        if cid == self.CID:
            code, number, size = struct.unpack_from('>BHH', p)
            need(code == 7 and number == 7 + self.step and size == len(p) - 5, 'answer of the dash')
            n = struct.unpack_from('>H', p, 5)[0]
            self.got += p[7:7 + n]
            if p[7 + n]: self.ask(p[7 + n:]); return True
            need(self.got[0] == 0x36 and struct.unpack_from('>H', self.got, 1)[0] == len(self.got) - 3, 'whole list')
            link.phone.say('dash service', self.step)
            need((self.IAP2 in self.got, self.CARPLAY in self.got, len(self.got) == 3) ==
                 ((True, False, False), (True, False, False), (False, True, False), (False, False, True))[self.step], f'services {self.step}')
            self.got, self.step = b'', self.step + 1
            if self.step < 4: self.ask()
            else: self.number = link.signal(0x06, struct.pack('<HH', self.peer, self.CID))
            return True
        if cid != 1: return False
        code, number, size = struct.unpack_from('<BBH', p)
        body = p[4:]
        if code == 0x03 and number == self.number:
            self.peer, mine, result, _ = struct.unpack('<HHHH', body)
            need(mine == self.CID and result == 0, 'dash has a list of services')
            link.signal(0x04, struct.pack('<HHBBH', self.peer, 0, 1, 2, 256))
        elif code == 0x04 and struct.unpack_from('<H', body)[0] == self.CID:
            link.signal(0x05, struct.pack('<HHH', self.peer, 0, 0), number); self.ready.add('dash')
        elif code == 0x05 and struct.unpack_from('<H', body)[0] == self.CID:
            need(struct.unpack_from('<H', body, 4)[0] == 0, 'configuration'); self.ready.add('phone')
        elif code == 0x07 and body == struct.pack('<HH', self.peer, self.CID):
            link.queries = None; self.then(); return True
        elif code == 0x0b: return True
        else: return False
        if self.ready == {'dash', 'phone'} and not self.step and not self.got: self.ask(); self.ready.add('asked')
        return True


class Services:
    """The phone's list of services: iAP2 is on a serial channel. In small pieces."""
    CHANNEL = 1
    UUID = bytes.fromhex('00000000decafadedecadeafdecacafe')

    def __init__(self, send, is_iphone): self.send, self.is_iphone = send, is_iphone

    def feed(self, p):
        code, number, size = struct.unpack_from('>BHH', p)
        need(code == 6 and size == len(p) - 5 and p[5:8] == b'\x35\x11\x1c' and p[8:24] == self.UUID, 'service search')
        room = struct.unpack_from('>H', p, 24)[0]
        need(p[26:31] == b'\x35\x03\x09\x00\x04', 'service attributes')
        at = struct.unpack('>H', p[32:34])[0] if p[31] else 0
        def seq(*x): b = b''.join(x); return bytes([0x35, len(b)]) + b
        record = seq(b'\x09\x00\x04', seq(seq(b'\x19\x01\x00'), seq(b'\x19\x00\x03', b'\x08' + bytes([self.CHANNEL]))))
        whole = seq(record) if self.is_iphone else seq()
        piece = whole[at:at + min(room, 9)]
        rest = struct.pack('>BH', 2, at + len(piece)) if at + len(piece) < len(whole) else b'\0'
        body = struct.pack('>H', len(piece)) + piece + rest
        self.send(struct.pack('>BHH', 7, number, len(body)) + body)


def crc(data):
    v = 0xff
    for b in data:
        v ^= b
        for _ in range(8): v = v >> 1 ^ (0xe0 if v & 1 else 0)
    return 0xff - v


class Serial:
    """RFCOMM, called side, with credits; iAP2 above it."""

    def __init__(self, send, phone, link):
        self.send, self.phone, self.link = send, phone, link
        self.dlci, self.mtu, self.credits, self.given, self.out, self.iap = 0, 127, 0, 0, b'', None

    def frame(self, dlci, kind, data=b'', credits=None, answer=False):
        head = bytes([dlci << 2 | (3 if answer else 1), kind | (0x10 if credits is not None or kind != 0xef else 0)])
        size = bytes([len(data) << 1 | 1]) if len(data) < 128 else struct.pack('<H', len(data) << 1)
        body = head + size + (bytes([credits]) if credits is not None else b'') + data
        self.send(body + bytes([crc(head if kind == 0xef else head + size)]))

    def feed(self, p):
        dlci, kind, size, at = p[0] >> 2, p[1] & 0xef, p[2] >> 1, 3
        if not p[2] & 1: size, at = size | p[3] << 7, 4
        data_frame = kind == 0xef
        credit = data_frame and p[1] & 0x10
        need(len(p) == at + size + (2 if credit else 1) and crc(p[:2] if data_frame else p[:3]) == p[-1], 'RFCOMM frame')
        if kind == 0x2f: self.frame(dlci, 0x63, answer=True)
        elif kind == 0x43:
            self.frame(dlci, 0x63, answer=True)
            if dlci and self.iap: self.phone.say('bluetooth iAP2 closed'); self.iap = None
        elif data_frame and not dlci: self.control(p[at:at + size])
        elif data_frame:
            need(dlci == self.dlci, 'RFCOMM channel')
            if credit: self.credits += p[at]; at += 1
            if size:
                self.given -= 1
                need(self.given >= 0, 'RFCOMM data without credit')
                if self.given < 3: self.frame(self.dlci, 0xef, credits=7 - self.given); self.given = 7
                if self.iap: self.iap.feed(p[at:at + size])
            self.flush()

    def control(self, p):
        kind, data = p[0] & 0xfc, p[2:]
        command = p[0] & 2
        if kind == 0x80 and command:
            self.dlci, self.mtu = data[0], min(struct.unpack_from('<H', data, 4)[0], 660)
            need(data[1] == 0xf0 and self.dlci >> 1 == Services.CHANNEL, 'RFCOMM channel')
            self.credits, self.given = data[7], 7
            self.frame(0, 0xef, b'\x81\x11' + struct.pack('<BBBBHBB', self.dlci, 0xe0, 7, 0, self.mtu, 0, 7))
        elif kind == 0xe0 and command:
            self.frame(0, 0xef, b'\xe1' + p[1:2] + data)
            self.frame(0, 0xef, b'\xe3\x05' + bytes([self.dlci << 2 | 3, 0x8d]))
        elif kind == 0xe0:
            self.iap = Iap2(self.write, self.phone, 'bluetooth')
        elif kind == 0x20 and command: self.frame(0, 0xef, b'\x21' + p[1:])

    def write(self, data):
        with self.link.chip.lock:
            self.out += data
            self.flush()

    def flush(self):
        while self.out and self.credits:
            piece, self.out = self.out[:self.mtu], self.out[self.mtu:]
            self.credits -= 1
            self.frame(self.dlci, 0xef, piece)


# ---- iAP2 ----

class Iap2:
    """The phone's end of an iAP2 link and the messages in it."""
    MARK = bytes.fromhex('ff550200ee10')

    def __init__(self, write, phone, path):
        self.write, self.phone, self.path, self.tunnel = write, phone, path, path != 'bluetooth'
        self.buf, self.seq, self.peer, self.ready, self.csm, self.payload = b'', 1, None, False, b'', 100
        self.marked = self.asked = False

    def packet(self, flags, session=0, data=b''):
        head = struct.pack('>HHBBBB', 0xff5a, 9 + (len(data) + 1 if data else 0), flags, self.seq, self.peer or 0, session)
        self.write(head + bytes([-sum(head) & 255]) + (data + bytes([-sum(data) & 255]) if data else b''))

    def feed(self, data):
        self.buf += data
        while True:
            if self.buf[:6] == self.MARK:
                self.buf = self.buf[6:]
                if not self.marked: self.marked = True; self.write(self.MARK)
                continue
            if len(self.buf) < 9 or self.buf[:2] == b'\xff\x55': return
            need(self.buf[:2] == b'\xff\x5a' and not sum(self.buf[:9]) & 255, 'iAP2 header')
            size = struct.unpack_from('>H', self.buf, 2)[0]
            if len(self.buf) < size: return
            p, self.buf = self.buf[:size], self.buf[size:]
            flags, seq, ack, session, body = p[4], p[5], p[6], p[7], p[9:-1]
            need(size == 9 or not sum(p[9:]) & 255, 'iAP2 checksum')
            if flags & 0x80:
                need(body[0] == 1 and body[10:13] == b'\x0a\0\2', 'iAP2 offer')
                self.payload = min(struct.unpack_from('>H', body, 2)[0], 2048) - 10
                self.peer = seq
                quiet = self.tunnel
                self.packet(0xc0, 0, struct.pack('>BBHHHBB', 1, 5, 2048, 0 if quiet else 2000, 0 if quiet else 22,
                                                 0 if quiet else 4, 0 if quiet else 3) + b'\x0a\0\2\x0b\2\1\x0c\1\2')
            elif flags & 0x40 and not self.ready and ack == self.seq:
                self.ready = True
                self.phone.say('iap2 ready', self.path)
                self.send(0x1d00)
            if session == 10 and flags == 0x40 and size > 9:
                need(self.ready and seq == (self.peer + 1) & 255, 'iAP2 sequence')
                self.peer = seq
                if not self.tunnel: self.packet(0x40)
                self.csm += body
                while len(self.csm) >= 6 and len(self.csm) >= struct.unpack_from('>H', self.csm, 2)[0]:
                    n, code = struct.unpack_from('>HH', self.csm, 2)
                    need(self.csm[:2] == b'\x40\x40' and n >= 6, 'iAP2 message')
                    message, self.csm = self.csm[6:n], self.csm[n:]
                    self.phone.message(self, code, tlvs(message))

    def send(self, code, *items):
        body = b''.join(struct.pack('>HH', len(v) + 4, k) + v for k, v in items)
        data = struct.pack('>HHH', 0x4040, len(body) + 6, code) + body
        while data:
            piece, data = data[:self.payload], data[self.payload:]
            self.seq = (self.seq + 1) & 255
            self.packet(0x40, 10, piece)


def tlvs(b):
    out = []
    while b:
        n, k = struct.unpack_from('>HH', b)
        need(4 <= n <= len(b), 'iAP2 parameter')
        out.append((k, b[4:n]))
        b = b[n:]
    return out


def one(items, k):
    got = [v for i, v in items if i == k]
    need(len(got) == 1, f'iAP2 parameter {k}')
    return got[0]


def string(b):
    need(b[-1:] == b'\0', 'iAP2 text')
    return b[:-1].decode()


# ---- the phone ----

class Phone:
    def __init__(self, name='iPhone', mac='A4:55:66:77:88:99', net='phone', accepts=None, dbm=-55, is_iphone=True):
        self.name, self.mac, self.net, self.accepts, self.dbm, self.is_iphone = name, mac, net, accepts, dbm, is_iphone
        self.near = self.bluetooth_on = self.wifi_on = self.owner_agrees = True
        self.owner_takes = .2                    # until they have pressed "Pair", or "Cancel"
        self.discoverable = False                # its Bluetooth settings are open
        self.chooses = False                     # its owner chose the dash in a list of accessories
        self.forgets_to_pair = self.forgets_to_encrypt = False
        self.unheard = 0                         # until then it believes the last connection is still there
        self.busy = 0                            # ends so many connections once it has refused a channel (shy)
        self.shy = 0                             # refuses so many channels first, as an iPhone just paired did
        self.starts_missed = 0                   # and passes over so many requests to start CarPlay
        self.returns = 3                         # how often it opens a connection again by itself that the dash closed
        self.habits = set()                      # what this phone does otherwise than most: see Air.session
        self.link_keys, self.pairings = {}, {}
        self.key = ed25519.Ed25519PrivateKey.generate()
        self.id = b'5C0C1A2E-0000-4000-8000-0000000368AA'
        self.log, self.link, self.air, self.t0 = [], None, None, time.time()
        self.accessory = {}
        self.fps = 2.5                           # a test machine decodes a picture in a third of a second
        self.trust_identity, self.gone_dark = True, False
        self.verbose = bool(os.environ.get('PHONE_LOG'))

    def say(self, what, detail=''):
        self.log.append((round(time.time() - self.t0, 2), what, str(detail)))
        if self.verbose: print('   phone', *self.log[-1], flush=True)

    def said(self, what, since=0): return [d for _, w, d in self.log[since:] if w == what]

    def message(self, iap, code, items):
        """What the phone does with each message of the accessory."""
        if code == 0x1d01:
            sent, taken = one(items, 6), one(items, 7)
            for want in (0xaa01, 0xaa03, 0x4301, 0x5703): need(struct.pack('>H', want) in [sent[i:i + 2] for i in range(0, len(sent), 2)], f'accessory sends {want:04x}')
            for want in (0xaa00, 0xaa02, 0xaa05, 0x4300, 0x5702): need(struct.pack('>H', want) in [taken[i:i + 2] for i in range(0, len(taken), 2)], f'accessory takes {want:04x}')
            self.accessory = {'name': string(one(items, 0)), 'model': string(one(items, 1)), 'maker': string(one(items, 2)), 'serial': string(one(items, 3))}
            self.say('accessory', self.accessory)
            iap.send(0x1d02)
            iap.send(0xaa00)
        elif code == 0xaa01:
            iap.certificate = one(items, 0)
            iap.challenge = os.urandom(32)
            iap.send(0xaa02, (0, iap.challenge))
        elif code == 0xaa03:
            ok = self.check_identity(iap.certificate, iap.challenge, one(items, 0))
            self.say('identity ' + ('accepted' if ok else 'refused'), iap.path)
            iap.send(0xaa05 if ok else 0xaa04)
            if ok and not iap.tunnel: iap.send(0x4e0d, (0, b'\1')); iap.send(0x5702)
        elif code == 0x5703:
            bssid, ssid, password = one(items, 0), string(one(items, 1)), string(one(items, 2))
            need(len(bssid) == 6 and one(items, 3) == b'\2', 'Wi-Fi security')
            self.wifi = {'ssid': ssid, 'password': password, 'channel': one(items, 4)[0], 'bssid': ':'.join('%02x' % b for b in bssid)}
            self.say('wifi offered', f"{ssid} channel {self.wifi['channel']}")
            if iap.asked: return                             # the dash says it again when the phone reports its state
            iap.asked = True
            iap.send(0x4e0e, (0, b'\0'), (1, os.urandom(6)))
            iap.send(0x4300, (1, struct.pack('>HH', 5, 0) + b'\1'))
        elif code == 0x4301:
            offer = tlvs(one(items, 1))
            need(string(one(offer, 0)) == self.wifi['ssid'], 'CarPlay offer')
            self.start = {'address': string(one(offer, 3)), 'port': struct.unpack('>I', one(items, 2))[0], 'device': string(one(items, 3)),
                          'pk': string(one(items, 4)), 'version': string(one(items, 5))}
            self.say('carplay offered', f"{self.start['address']} port {self.start['port']}")
            if self.starts_missed: self.starts_missed -= 1; return
            if self.air and not self.air.over:
                if self.air.asked_on is iap: return          # asked again, while it is on its way
                self.air.give_up()
            self.air = Air(self, iap)
            self.air.thread.start()

    def check_identity(self, bag, challenge, signature):
        """As the phone does it: the signature belongs to a certificate in the bag; and in place of Apple's root, the
        certificate is the one the test made."""
        if len(signature) != 64: return False
        der = utils.encode_dss_signature(int.from_bytes(signature[:32], 'big'), int.from_bytes(signature[32:], 'big'))
        for c in pkcs7.load_der_pkcs7_certificates(bag):
            try: c.public_key().verify(der, challenge, ec.ECDSA(utils.Prehashed(hashes.SHA256())))
            except Exception: continue
            return self.trust_identity and self.accepts is not None and c.fingerprint(hashes.SHA256()) == self.accepts.fingerprint(hashes.SHA256())
        return False

    def leave(self):
        """Out of range: nobody says goodbye."""
        self.near, self.gone_dark = False, True
        if self.air: self.air.lost.set()
        subprocess.run(['pkill', '-9', '-f', f'wpa_supplicant.*{self.net}'])
        subprocess.run(['ip', '-n', self.net, 'link', 'set', 'wlan0', 'down'])
        if self.link: self.link.drop()

    def come_back(self): self.near, self.gone_dark = True, False


# ---- Wi-Fi and Bonjour ----

def enter_net(name):
    """This thread's sockets from now on are in that network."""
    fd = os.open(f'/run/netns/{name}', os.O_RDONLY)
    if ctypes.CDLL(None, use_errno=True).setns(fd, 0x40000000): raise OSError(ctypes.get_errno(), 'setns')
    os.close(fd)


def in_net(name, *args, **k):
    return subprocess.run(['nsenter', f'--net=/run/netns/{name}', *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, **k)


def join(phone, folder='/tmp'):
    """What the phone does with the name and password it was given."""
    need(phone.wifi_on, 'Wi-Fi is off')
    net, w = phone.net, phone.wifi
    state = in_net(net, 'wpa_cli', '-p', f'/run/wpa-{net}', '-i', 'wlan0', 'status').stdout.decode()
    if 'wpa_state=COMPLETED' not in state or 'ssid=' + w['ssid'] not in state:
        subprocess.run(['pkill', '-9', '-f', f'wpa_supplicant.*{net}'])
        time.sleep(.1)
        conf = f'{folder}/wpa_supplicant-{net}.conf'
        with open(conf, 'w') as f:
            f.write(f'ctrl_interface=/run/wpa-{net}\nnetwork={{\n ssid="{w["ssid"]}"\n psk="{w["password"]}"\n scan_freq={5000 + 5 * w["channel"] if w["channel"] > 14 else 2407 + 5 * w["channel"]}\n scan_ssid=1\n}}\n')
        in_net(net, 'ip', 'link', 'set', 'wlan0', 'up')
        in_net(net, 'wpa_supplicant', '-B', '-Dnl80211', '-iwlan0', '-c', conf)
        end = time.time() + 20
        while 'wpa_state=COMPLETED' not in in_net(net, 'wpa_cli', '-p', f'/run/wpa-{net}', '-i', 'wlan0', 'status').stdout.decode():
            need(time.time() < end, 'could not join the Wi-Fi')
            time.sleep(.1)
    phone.say('wifi joined')
    script = f'{folder}/dhcp-{net}.sh'
    with open(script, 'w') as f:
        f.write('#!/bin/sh\n[ "$1" = bound ] && { ip addr flush dev $interface; ip addr add $ip/${mask:-24} dev $interface; ip route replace 224.0.0.0/4 dev $interface; }\nexit 0\n')
    os.chmod(script, 0o755)
    got = in_net(net, 'busybox', 'udhcpc', '-i', 'wlan0', '-n', '-q', '-t', '10', '-T', '1', '-s', script)
    need(got.returncode == 0, 'no address: ' + got.stdout.decode()[-200:])
    address = re.search(r'inet ([\d.]+)', in_net(net, 'ip', '-4', 'addr', 'show', 'wlan0').stdout.decode())[1]
    phone.say('wifi address', address)
    return address


def dns_name(p, at):
    out, end = [], None
    while p[at]:
        if p[at] & 0xc0:
            end = end or at + 2
            at = struct.unpack_from('>H', p, at)[0] & 0x3fff
        else:
            out.append(p[at + 1:at + 1 + p[at]].decode())
            at += 1 + p[at]
    return '.'.join(out), end or at + 1


def bonjour(address, service='_airplay._tcp.local', seconds=8):
    """Ask as a phone does, by multicast; the answers' records: {(name, type): value}."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(('', 5353))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton('224.0.0.251') + socket.inet_aton(address))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(address))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
    question = struct.pack('>HHHHHH', 0, 0, 1, 0, 0, 0) + b''.join(bytes([len(x)]) + x.encode() for x in service.split('.')) + b'\0' + struct.pack('>HH', 12, 1)
    records, end, ask = {}, time.time() + seconds, 0
    while time.time() < end:
        if time.time() >= ask:
            s.sendto(question, ('224.0.0.251', 5353))
            ask = time.time() + 1
        s.settimeout(.3)
        try: p, sender = s.recvfrom(9000)
        except socket.timeout: continue
        if sender[0] == address or not p[2] & 0x80: continue
        counts, at = struct.unpack_from('>4H', p, 4), 12
        for _ in range(counts[0]): at = dns_name(p, at)[1] + 4
        for _ in range(sum(counts[1:])):
            name, at = dns_name(p, at)
            kind, _, ttl, size = struct.unpack_from('>HHIH', p, at)
            at += 10
            if kind == 12: value = dns_name(p, at)[0]
            elif kind == 33: value = struct.unpack_from('>H', p, at + 4)[0]
            elif kind == 16:
                value, i = {}, at
                while i < at + size:
                    k, _, v = p[i + 1:i + 1 + p[i]].partition(b'=')
                    value[k.decode()] = v.decode(errors='replace')
                    i += 1 + p[i]
            elif kind == 1: value = socket.inet_ntoa(p[at:at + 4])
            else: value = None
            if ttl: records[name, kind] = value
            at += size
        found = records.get((service, 12))
        if found and (found, 33) in records and (found, 16) in records:
            s.close()
            return found, records[found, 33], records[found, 16]
    s.close()
    return None


# ---- AirPlay ----

N = int('FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437'
        '4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05'
        '98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B'
        'E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33'
        'A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864'
        'D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF', 16)


def derive(secret, salt, info): return HKDF(algorithm=hashes.SHA512(), length=32, salt=salt, info=info).derive(secret)
def nonce(n): return struct.pack('<IQ', 0, n)
def raw(public): return public.public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
def tlv(t, v): return b''.join(bytes([t, len(v[i:i + 255])]) + v[i:i + 255] for i in range(0, max(len(v), 1), 255))


def untlv(b):
    out = {}
    while b:
        out[b[0]] = out.get(b[0], b'') + b[2:2 + b[1]]
        b = b[2 + b[1]:]
    return out


class Records:
    """One direction or both of an encrypted channel: length, ChaCha20-Poly1305, a counter."""

    def __init__(self, sock, out=None, into=None):
        self.sock, self.lock = sock, threading.Lock()
        self.out, self.into = out and ChaCha20Poly1305(out), into and ChaCha20Poly1305(into)
        self.sent = self.got = 0
        self.buf = b''

    def send(self, data, split=16384):
        with self.lock:
            for i in range(0, len(data), split):
                piece = data[i:i + split]
                aad = struct.pack('<H', len(piece))
                self.sock.sendall(aad + self.out.encrypt(nonce(self.sent), piece, aad))
                self.sent += 1

    def recv(self):
        """The next record, or b'' at the end."""
        def exactly(n):
            while len(self.buf) < n:
                d = self.sock.recv(65536)
                if not d: return None
                self.buf += d
            d, self.buf = self.buf[:n], self.buf[n:]
            return d
        aad = exactly(2)
        body = aad and exactly(struct.unpack('<H', aad)[0] + 16)
        if not body: return b''
        plain = self.into.decrypt(nonce(self.got), body, aad)
        self.got += 1
        return plain


class Closed(Refused): """The dash closed a connection that the phone wanted to keep."""


PLIST = 'application/x-apple-binary-plist'
FEATURES = ['uiContext', 'viewAreas', 'cornerMasks', 'focusTransfer', 'h.264Level5.1', 'mainBuffered', 'altScreen', 'enhancedSiri',
            'hevc', 'vehicleStateProtocol', 'sessionManagement', 'videoPlayback', 'logTransfer', 'iAPChannel']


def signed(n): return n - 2 ** 64 if n >> 63 else n


class Air:
    """The screen session of one connection, from joining the Wi-Fi to its end.

    What is sent is what iPhones with iOS 26 sent in published captures (AirPlay/950.7.1): the lines of a request and
    their order, the requests and their order, and what is in them. Among it is what its owner wrote, in any script:
    the name of the phone, in the first request of each connection. Phone.habits has what other phones do."""

    def __init__(self, phone, asked_on):
        self.phone, self.asked_on, self.over, self.lost, self.closed = phone, asked_on, False, threading.Event(), False
        self.thread = threading.Thread(target=self.run, daemon=True)
        self.reports, self.commands, self.why = [], [], None
        self.sock = self.events_sock = self.video = self.tunnel = self.idle_sock = None
        self.control, self.info = None, None
        self.playing = threading.Event()         # the screen may be sent
        self.stop = threading.Event()            # the phone ends the session
        self.anew = threading.Event()            # the phone ends the screen, and begins it again
        self.want_whole = False                  # the dash asked for a whole picture
        self.sent_pictures = self.screens_opened = 0
        self.pictures = queue.Queue()
        self.early, self.early_lock, self.iap = [], threading.Lock(), None   # iAP2 from the dash before our end is up

    # requests

    def connect(self):
        if self.sock: self.sock.close()
        need(not self.lost.is_set(), 'out of range')
        start = self.phone.start
        self.sock, self.buf, self.cseq = socket.create_connection((start['address'], start['port']), timeout=20), b'', 0
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.phone.say('control connected')

    def request(self, method, target, body=b'', kind=None, pairing=None, name=None):
        """One request as the phone writes it."""
        first, lines = not self.cseq, []
        if first: lines.append(f'X-Apple-AbsoluteTime: {int(time.time()) - 978307200}')
        if pairing is not None: lines.append(f'X-Apple-HKP: {pairing}')
        if first: lines.append(f'X-Apple-Client-Name: {name or self.phone.name}')
        if pairing == 2: lines.append('X-Apple-PD: 1')
        if target == '/info': lines.append('X-Apple-ProtocolVersion: 1')
        if body: lines += [f'Content-Length: {len(body)}', f'Content-Type: {kind}']
        lines.append(f'CSeq: {self.cseq}')
        if first: lines.append('User-Agent: AirPlay/950.7.1')
        return '\r\n'.join([f'{method} {target} RTSP/1.0', *lines, '', '']).encode() + body

    def ask(self, method, target, body=b'', want=200, kind=None, pairing=None):
        data = self.request(method, target, body, kind, pairing)
        number, self.cseq = self.cseq, self.cseq + 1
        try:
            if self.control: self.control.send(data)
            else: self.sock.sendall(data)
            while True:
                head, sep, rest = self.buf.partition(b'\r\n\r\n')
                if sep:
                    fields = dict(l.split(': ', 1) for l in head.decode().split('\r\n')[1:])
                    n = int(fields['Content-Length'])
                    if len(rest) >= n: break
                more = self.control.recv() if self.control else self.sock.recv(65536)
                if not more: raise Closed(f'the dash closed the connection at {method} {target}')
                self.buf += more
        except (ConnectionError, BrokenPipeError) as e: raise Closed(f'{e} at {method} {target}')
        self.buf = rest[n:]
        status = int(head.split()[1])
        need(status == want and int(fields['CSeq']) == number, f'{method} {target}: {status}')
        return rest[:n]

    def plist(self, method, target, value=None, want=200):
        got = self.ask(method, target, plistlib.dumps(value, fmt=plistlib.FMT_BINARY) if value is not None else b'', want, PLIST)
        return plistlib.loads(got) if got else None

    def command(self, kind, **params): self.plist('POST', '/command', {'type': kind, 'params': params})

    def modes(self, screen, sound):
        """Whose the screen and the sound are now: 1 the phone's, 2 the car's."""
        self.command('modesChanged', appStates=[{'appStateID': 1, 'entity': 0, 'speechMode': -1}, {'appStateID': 2, 'entity': 0}, {'appStateID': 3, 'entity': 0}],
                     resources=[{'resourceID': n, 'entity': of, 'permanentEntity': of} for n, of in ((1, screen), (2, sound))])

    # the session

    def run(self):
        phone, back = self.phone, False
        try:
            enter_net(phone.net)
            self.session()
            self.why = 'teardown'
        except (Refused, OSError, AssertionError) as e:
            self.why, back = f'{type(e).__name__}: {e}', isinstance(e, Closed)
        except Exception as e:
            self.why = f'{type(e).__name__}: {e}'
            import traceback; traceback.print_exc()
        self.over = True
        self.playing.clear()
        if not self.phone.gone_dark: self.give_up()
        phone.say('session over', self.why)
        if back and phone.returns and phone.air is self and not phone.gone_dark:     # an iPhone does so by itself, at once
            phone.returns -= 1
            phone.say('comes back')
            phone.air = Air(phone, self.asked_on)
            phone.air.thread.start()

    def give_up(self):
        """Close what is open, without a goodbye."""
        self.lost.set()
        for s in (self.sock, self.events_sock, self.video, self.tunnel, self.idle_sock):
            if s:
                try: s.shutdown(socket.SHUT_RDWR)
                except OSError: pass
                s.close()

    def session(self):
        phone, start, habits = self.phone, self.phone.start, self.phone.habits
        self.address = join(phone)
        found = bonjour(self.address)
        need(found, 'no AirPlay service on this Wi-Fi')
        name, port, txt = found
        need(port == start['port'] and txt.get('deviceid') == start['device'] and txt.get('pk') == start['pk'], f'Bonjour says something else: {port} {txt}')
        phone.say('bonjour', name)
        self.features = [int(x, 16) for x in txt['features'].split(',')]
        if 'looks around' in habits:                         # another part of the phone asks what this is, and stays
            self.connect()
            self.ask('GET', '/info')
            self.idle_sock, self.sock = self.sock, None
        self.connect()
        if 'info first' in habits:
            self.info = self.plist('GET', '/info')
            self.ask('OPTIONS', '*')
        if 'breaks off' in habits:                           # and begins again on a new connection
            habits.discard('breaks off')
            self.first_step()
            self.connect()
        known = phone.pairings.get(start['device'])
        shared = known and self.verify(known)
        if not shared:                                       # never paired, or with a receiver that is no more
            if known and 'new connection to pair' in habits: self.connect()
            shared = self.verify(self.pair())
        need(shared, 'another receiver than the one just paired')
        self.shared = shared
        self.control = Records(self.sock, derive(shared, b'Control-Salt', b'Control-Write-Encryption-Key'),
                               derive(shared, b'Control-Salt', b'Control-Read-Encryption-Key'))
        phone.say('paired connection')
        self.check_mfi()
        self.target = f"rtsp://{start['address']}/{random.getrandbits(63)}"
        clock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        clock.bind((self.address, 0))
        threading.Thread(target=self.clock, args=(clock,), daemon=True).start()
        base = self.plist('SETUP', self.target, {
            'deviceID': phone.mac, 'macAddress': phone.mac[:-2] + '9A', 'model': 'iPhone17,1', 'name': phone.name, 'osName': 'iPhone OS', 'osVersion': '26.5',
            'osBuildVersion': '23F77', 'sourceVersion': '950.7.1', 'sessionUUID': '3F1C0F0E-92A5-4D9C-9D0B-0D4E2C5A7B11', 'timingProtocol': 'NTP',
            'timingPort': clock.getsockname()[1], 'keepAliveLowPower': 1, 'statsCollectionEnabled': 1, 'updateSessionRequest': 0, 'features': FEATURES})
        need(base.get('eventPort') and base.get('timingPort') and base.get('keepAlivePort') and isinstance(base.get('enabledFeatures'), list), f'session set-up: {base}')
        if 'events first' in habits: self.open_events(base['eventPort'])
        info = self.plist('GET', '/info', {'uiContextURLs': ['maps:', 'mobilephone:', 'nowplaying:', 'messages:']})
        need(self.info in (None, info), 'info changed')
        self.info = info
        self.screens()
        self.plist('RECORD', self.target)
        if 'events first' not in habits: self.open_events(base['eventPort'])
        self.modes(screen=2, sound=1)
        if 'iAPChannel' in base['enabledFeatures']:          # iAP2 moves from Bluetooth to this connection
            if 'tunnel first' in habits: self.open_tunnel()
            self.command('disableBluetooth', deviceID=DASH_MAC)
            if 'tunnel first' not in habits: self.open_tunnel()
        else:
            phone.say('iAP2 stays on Bluetooth')
            self.command('disableBluetooth', deviceID=DASH_MAC)
        self.modes(screen=1, sound=1)
        if 'offers sound' in habits:
            # A helmet is paired to the phone. No sink on the dash, including when the
            # phone offers a navigation prompt, a call or a buffered stream anyway.
            for stream, use, fmt in ((100, 'default', 0x8000), (100, 'media', 0x8000),
                                     (100, 'telephony', 0x40), (100, 'speechRecognition', 0x40),
                                     (101, 'default', 0x800), (102, 'media', 0x400000)):
                offer = {'type': stream, 'audioType': use, 'audioFormat': fmt, 'streamConnectionID': random.getrandbits(62)}
                sound = self.plist('SETUP', self.target, {'streams': [offer]})
                need(sound == {'streams': []}, f'the dash took {stream}/{use}: {sound}')
            self.phone.say('all audio declined')
        if 'says more' in habits: self.more()
        self.open_screen()
        phone.returns = 3
        asked = time.time()
        while not self.stop.wait(.2):
            if self.lost.is_set(): raise Refused('out of range')
            if self.closed: raise Closed('the dash closed the connection')
            if self.anew.is_set():
                self.anew.clear()
                self.close_screen()
                self.open_screen()
            if time.time() - asked > 2:
                asked = time.time()
                self.ask('POST', '/feedback')
        self.playing.clear()
        if 'one by one' in habits: self.close_screen()
        self.ask('TEARDOWN', self.target)

    def end(self): self.stop.set()

    def open_events(self, port):
        self.events_sock = socket.create_connection((self.phone.start['address'], port), timeout=20)
        self.events_sock.settimeout(None)
        self.events = Records(self.events_sock, derive(self.shared, b'Events-Salt', b'Events-Read-Encryption-Key'),
                              derive(self.shared, b'Events-Salt', b'Events-Write-Encryption-Key'))
        threading.Thread(target=self.read_events, daemon=True).start()

    def open_tunnel(self):
        seed = random.getrandbits(63) | 1 << 63
        got = self.plist('SETUP', self.target, {'streams': [{'type': 130, 'seed': signed(seed), 'streamConnectionID': signed(random.getrandbits(64)), 'controlType': 2,
                                                            'clientTypeUUID': 'E9459FD0-BCAD-4C45-820F-1E72447EF2F2'}]})['streams']
        need(len(got) == 1 and got[0]['type'] == 130 and got[0]['streamID'] == 1, f'no iAP2 stream: {got}')
        self.tunnel = socket.create_connection((self.phone.start['address'], got[0]['dataPort']), timeout=20)
        channel = Records(self.tunnel, derive(self.shared, f'DataStream-Salt{seed}'.encode(), b'DataStream-Output-Encryption-Key'))
        self.iap = Iap2(lambda data: channel.send(struct.pack('>I12x4s12x', 32 + len(data), b'comm') + data), self.phone, 'wifi')
        with self.early_lock:
            for data in self.early: self.iap.feed(data)
            self.early = None

    def open_screen(self):
        """Every other number has its highest bit set, and is a negative one in the plist."""
        self.screens_opened += 1
        sid = random.getrandbits(63) | (self.screens_opened & 1) << 63
        got = self.plist('SETUP', self.target, {'streams': [{'type': 110, 'streamConnectionID': signed(sid), 'latencyMs': 75, 'timestampInfo': [
            {'name': n} for n in ('SubSu', 'BePxT', 'AfPxT', 'BefEn', 'EmEnc')]}]})['streams']
        need(len(got) == 1 and got[0]['type'] == 110, f'no screen stream: {got}')
        self.video = socket.create_connection((self.phone.start['address'], got[0]['dataPort']), timeout=20)
        self.screen_key, self.screen_count = ChaCha20Poly1305(derive(self.shared, f'DataStream-Salt{sid}'.encode(), b'DataStream-Output-Encryption-Key')), 0
        self.phone.say('screen open')
        self.playing.set()
        self.pumping = threading.Thread(target=self.pump, args=(self.playing,), daemon=True)
        self.pumping.start()

    def close_screen(self):
        self.playing.clear()
        self.playing = threading.Event()
        self.pumping.join(5)
        self.plist('TEARDOWN', self.target, {'streams': [{'type': 110}]})
        self.video.close()
        self.phone.say('screen closed')

    def more(self):
        """What a later iOS may say: other requests, other lines, more in them, and nothing this dash knows."""
        self.plist('SET_PARAMETER', self.target, {'topLeftCornerMask': os.urandom(300)})
        self.ask('POST', '/audioMode', os.urandom(40), kind='application/octet-stream')
        self.ask('POST', '/command', os.urandom(33), kind=PLIST)                         # not even a plist
        self.command('aCommandOfAnotherYear', deep=[[[{'a': [1, 2.5, True, b'x', {'b': 'ก'}]}]]], many=list(range(600)))
        self.plist('POST', '/command', {'type': 'large', 'params': {'data': os.urandom(200000)}})
        for lines in (['Upgrade: h2c', 'Odd_Name(1): x', 'no colon here', 'X-Empty:', 'X-Bytes: \x01\x7f'], ['X-Long: ' + 'ก' * 2000]):
            data = self.request('POST', '/feedback').replace(b'\r\nCSeq', '\r\n'.join(['', *lines, 'CSeq']).encode())
            self.control.send(data)
            self.cseq += 1
            while b'\r\n\r\n' not in self.buf: self.buf += self.control.recv()
            head, _, self.buf = self.buf.partition(b'\r\n\r\n')
            need(head.startswith(b'RTSP/1.0 200 ') and f'CSeq: {self.cseq - 1}'.encode() in head, f'odd lines: {head}')
        again = self.plist('SETUP', self.target, {'updateSessionRequest': 1, 'sessionUUID': '3F1C0F0E-92A5-4D9C-9D0B-0D4E2C5A7B11'})
        need(again.get('eventPort'), f'an update of the session: {again}')
        need(self.plist('SETUP', self.target, {'streams': [{'type': 111, 'streamConnectionID': 7}, {'type': 130, 'streamConnectionID': 8, 'seed': 9, 'controlType': 1,
             'clientTypeUUID': '1910A70F-DBC0-4242-AF95-115DB30604E1'}]}) == {'streams': []}, 'streams the dash does not know')
        self.plist('TEARDOWN', self.target, {'streams': [{'type': 130, 'streamID': 3}]})
        self.phone.say('said more')

    # who is who

    def first_step(self): return untlv(self.ask('POST', '/pair-setup', tlv(0, b'\0') + tlv(6, b'\1'), kind=PLIST, pairing=0))

    def pair(self):
        """Pair-Setup with the number of the dash's program, RFC 5054 group 15 with SHA-512."""
        def H(*x): return hashlib.sha512(b''.join(x)).digest()
        def I(b): return int.from_bytes(b, 'big')
        def pad(x): return x.to_bytes(384, 'big')
        def step(v): return untlv(self.ask('POST', '/pair-setup', v, kind=PLIST, pairing=0))     # it says so, though it is none
        m2 = self.first_step()
        need(m2.get(6) == b'\2' and len(m2[3]) == 384 and I(m2[3]) % N, 'pair-setup 2')
        a, salt, B = I(os.urandom(32)), m2[2], I(m2[3])
        A = pow(5, a, N)
        u, k, x = I(H(pad(A), m2[3])), I(H(pad(N), pad(5))), I(H(salt, H(b'Pair-Setup:3939')))
        S = pow((B - k * pow(5, x, N)) % N, a + u * x, N)
        K = H(S.to_bytes((S.bit_length() + 7) // 8, 'big'))
        proof = H(bytes(p ^ q for p, q in zip(H(pad(N)), H(b'\5'))), H(b'Pair-Setup'), salt, pad(A), m2[3], K)
        m4 = step(tlv(6, b'\3') + tlv(3, pad(A)) + tlv(4, proof))
        need(m4.get(6) == b'\4' and m4.get(4) == H(pad(A), proof, K), 'pair-setup 4: ' + repr(m4.get(7)))
        me = raw(self.phone.key.public_key())
        sign = self.phone.key.sign(derive(K, b'Pair-Setup-Controller-Sign-Salt', b'Pair-Setup-Controller-Sign-Info') + self.phone.id + me)
        box = ChaCha20Poly1305(derive(K, b'Pair-Setup-Encrypt-Salt', b'Pair-Setup-Encrypt-Info'))
        more = tlv(17, b'\xe1\x43abc') if 'says more' in self.phone.habits else b''
        m6 = step(tlv(6, b'\5') + tlv(5, box.encrypt(bytes(4) + b'PS-Msg05', tlv(1, self.phone.id) + tlv(3, me) + tlv(10, sign) + more, None)))
        need(m6.get(6) == b'\6' and 7 not in m6, 'pair-setup 6')
        dash = untlv(box.decrypt(bytes(4) + b'PS-Msg06', m6[5], None))
        ed25519.Ed25519PublicKey.from_public_bytes(dash[3]).verify(dash[10], derive(K, b'Pair-Setup-Accessory-Sign-Salt', b'Pair-Setup-Accessory-Sign-Info') + dash[1] + dash[3])
        need(dash[3].hex() == self.phone.start['pk'], 'another key than Bluetooth said')
        self.phone.pairings[self.phone.start['device']] = (dash[1], dash[3])
        self.phone.say('carplay paired')
        return dash[1], dash[3]

    def verify(self, known):
        """The keys of this connection; None if the two no longer know each other."""
        mine = x25519.X25519PrivateKey.generate()
        def step(v): return untlv(self.ask('POST', '/pair-verify', v, kind='application/octet-stream', pairing=2))
        m2 = step(tlv(6, b'\1') + tlv(3, raw(mine.public_key())))
        shared = mine.exchange(x25519.X25519PublicKey.from_public_bytes(m2[3]))
        box = ChaCha20Poly1305(derive(shared, b'Pair-Verify-Encrypt-Salt', b'Pair-Verify-Encrypt-Info'))
        dash = untlv(box.decrypt(bytes(4) + b'PV-Msg02', m2[5], None))
        if dash[1] != known[0]: self.phone.say('carplay pairing out of date', 'said the phone'); return None
        ed25519.Ed25519PublicKey.from_public_bytes(known[1]).verify(dash[10], m2[3] + dash[1] + raw(mine.public_key()))
        sign = self.phone.key.sign(raw(mine.public_key()) + self.phone.id + m2[3])
        m4 = step(tlv(6, b'\3') + tlv(5, box.encrypt(bytes(4) + b'PV-Msg03', tlv(1, self.phone.id) + tlv(10, sign), None)))
        if m4.get(7): self.phone.say('carplay pairing out of date', 'said the dash'); return None
        need(m4 == {6: b'\4'}, f'pair-verify: {m4}')
        return shared

    def check_mfi(self):
        """The identity again, over this connection."""
        mine = x25519.X25519PrivateKey.generate()
        got = self.ask('POST', '/auth-setup', b'\1' + raw(mine.public_key()), kind='application/octet-stream')
        n = struct.unpack_from('>I', got, 32)[0]
        theirs, bag, rest = got[:32], got[36:36 + n], got[36 + n:]
        need(struct.unpack_from('>I', rest)[0] == 64 and len(rest) == 68, 'auth-setup')
        shared = mine.exchange(x25519.X25519PublicKey.from_public_bytes(theirs))
        c = Cipher(algorithms.AES(hashlib.sha1(b'AES-KEY' + shared).digest()[:16]), modes.CTR(hashlib.sha1(b'AES-IV' + shared).digest()[:16])).decryptor()
        need(self.phone.check_identity(bag, hashlib.sha256(theirs + raw(mine.public_key())).digest(), c.update(rest[4:]) + c.finalize()), 'identity over Wi-Fi')
        self.phone.say('identity accepted', 'airplay')

    def screens(self):
        d = self.info['displays']
        need(len(d) == 1 and d[0]['type'] == 110, 'one screen')
        self.size = d[0]['widthPixels'], d[0]['heightPixels']
        need(not self.size[0] % 2 and not self.size[1] % 2 and d[0]['viewAreas'][d[0]['initialViewArea']]['widthPixels'] == self.size[0], 'screen size')
        hid = self.info['hidDevices']
        need(len(hid) == 1 and hid[0]['displayUUID'] == d[0]['uuid'], 'one input device')
        need([r['resourceID'] for r in self.info['modes']['resources']] == [1], 'expected only the display resource')
        need('audioFormats' not in self.info and 'audioLatencies' not in self.info, 'dash advertises audio')
        advertised = sum(word << (32 * i) for i, word in enumerate(self.features))
        need(advertised == self.info['features'] and not (advertised & 0x10004540a00), 'audio in Bonjour or /info')
        self.hid = hid[0]['uuid']
        self.phone.say('screen offered', '%dx%d' % self.size)

    def clock(self, s):
        while True:
            try: p, peer = s.recvfrom(128)
            except OSError: return
            now = int((time.time() + 2208988800) * 2 ** 32)
            if len(p) == 32 and p[1] == 210: s.sendto(b'\x80\xd3\0\7' + bytes(4) + p[24:32] + struct.pack('>QQ', now, now), peer)

    def read_events(self):
        """What the dash says by itself."""
        buf = b''
        try:
            while True:
                d = self.events.recv()
                if not d: return
                buf += d
                while b'\r\n\r\n' in buf:
                    head, _, rest = buf.partition(b'\r\n\r\n')
                    n = int(re.search(rb'Content-Length: (\d+)', head)[1])
                    if len(rest) < n: break
                    body, buf = rest[:n], rest[n:]
                    need(head.startswith(b'POST /command RTSP/1.0'), 'event')
                    number = re.search(rb'CSeq: (\d+)', head)[1]
                    self.events.send(b'RTSP/1.0 200 OK\r\nContent-Length: 0\r\nDate: Thu, 26 Nov 2026 11:29:55 GMT\r\nCSeq: ' + number + b'\r\n\r\n')
                    c = plistlib.loads(body)
                    self.commands.append((time.time(), c))
                    if c['type'] == 'hidSendReport':
                        need(c['uuid'] == self.hid, 'input from an unknown device')
                        self.reports.append(c['hidReport'])
                    elif c['type'] == 'forceKeyFrame': self.want_whole = True
                    elif c['type'] == 'iAPSendMessage':
                        with self.early_lock:
                            if self.early is not None: self.early.append(c['params']['data'])
                            else: self.iap.feed(c['params']['data'])
        except (OSError, Refused) as e:
            if not self.over: self.phone.say('events ended', e)
        finally: self.closed = True

    # the picture

    def screen_packet(self, kind, body):
        t = time.monotonic()                                 # seconds since the phone was started, and their fraction
        head = struct.pack('<IB3xII112x', len(body) + (16 if kind == 0 else 0), kind, int(t % 1 * 2 ** 32), int(t))
        if kind: return head + body
        self.screen_count += 1
        return head + self.screen_key.encrypt(nonce(self.screen_count - 1), body, head)

    def send_settings(self, clip):
        s, p = clip.sps, clip.pps
        record = bytes([1, *s[1:4], 0xff, 0xe1]) + struct.pack('>H', len(s)) + s + b'\1' + struct.pack('>H', len(p)) + p
        if s[1] >= 100: record += b'\2\0\0\0'                # as live iPhones do
        self.video.sendall(self.screen_packet(1, record))

    def send_picture(self, nals):
        self.video.sendall(self.screen_packet(0, b''.join(struct.pack('>I', len(n)) + n for n in nals)))
        self.sent_pictures += 1
        if self.sent_pictures % 10 == 1: self.video.sendall(self.screen_packet(5, os.urandom(48)))      # no picture; nobody knows what it says

    def pump(self, playing):
        """Pictures as they are asked for by `show`; and the last one again, whole, when the dash asks. When nothing
        changes on the phone it sends none, only that it is still there."""
        clip, still = self.last_clip, time.time()
        try:
            while playing.is_set():
                try: item = self.pictures.get(timeout=.05)
                except queue.Empty:
                    if self.want_whole and clip:
                        self.want_whole = False
                        self.send_settings(clip)
                        self.send_picture(clip.last_whole)
                    elif time.time() - still > 1: self.video.sendall(self.screen_packet(2, b'')); still = time.time()
                    continue
                if isinstance(item, Clip):
                    clip = self.last_clip = item
                    self.want_whole = False
                    self.send_settings(clip)
                else:
                    self.send_picture(item)
                    time.sleep(1 / self.phone.fps)
                still = time.time()
        except OSError as e:
            if not self.over: self.phone.say('video ended', e)

    last_clip = None

    def show(self, clip):
        self.pictures.put(clip)
        for p in clip.pictures: self.pictures.put(p)


# what the dash asks for (bench368.AREA): an ETC dash has lamps beside the picture
PICTURE = (1088, 504) if os.environ.get('ETC') == '1' and not os.environ.get('SMALL') else (1280, 496)


class Clip:
    """A small film in H.264 as an iPhone sends it: one whole picture, then changes; and its last picture whole."""

    def __init__(self, folder, name, width=PICTURE[0], height=PICTURE[1], source='testsrc2', frames=10, profile='high', extra='', color='bt709'):
        base = f'{folder}/{name}-{width}x{height}'
        if not os.path.exists(base + '.done'):
            x264 = 'aud=1:repeat-headers=1:scenecut=0:bframes=0:slices=1:ref=1:keyint=1000' + extra
            tags = ['-vf', f'format=yuv420p,setparams=colorspace={color}:color_primaries=bt709:color_trc=bt709:range=tv']
            common = ['ffmpeg', '-y', '-hide_banner', '-loglevel', 'error', '-threads', '2']
            film = ['-c:v', 'libx264', '-profile:v', profile, '-preset', 'veryfast', '-tune', 'zerolatency', '-crf', '20']
            subprocess.run([*common, '-f', 'lavfi', '-i', f'{source}=size={width}x{height}:rate=15', *tags, '-frames:v', str(frames), *film,
                            '-x264-params', x264, base + '.h264'], check=True)
            subprocess.run([*common, '-i', base + '.h264', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', base + '.yuv'], check=True)
            size = width * height * 3 // 2
            with open(base + '.yuv', 'rb') as f:
                f.seek(size * (frames - 1))
                open(base + '.last', 'wb').write(f.read(size))
            subprocess.run([*common, '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', f'{width}x{height}', '-i', base + '.last', *tags, *film,
                            '-x264-params', x264, base + '.whole.h264'], check=True)
            subprocess.run([*common, '-i', base + '.whole.h264', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', base + '.whole.yuv'], check=True)
            open(base + '.done', 'w').close()
        self.width, self.height, self.color = width, height, color
        self.sps, self.pps, self.pictures = self.units(base + '.h264')
        whole = self.units(base + '.whole.h264')
        self.last_whole = whole[2][0]
        self.same_settings = whole[:2] == (self.sps, self.pps)
        self.final, self.final_whole = open(base + '.last', 'rb').read(), open(base + '.whole.yuv', 'rb').read()

    @staticmethod
    def units(path):
        units = [u.rstrip(b'\0') if i else u for i, u in enumerate(re.split(b'\0\0\0?\1', open(path, 'rb').read()))][1:]
        sps = next(u for u in units if u[0] & 31 == 7)
        pps = next(u for u in units if u[0] & 31 == 8)
        pictures = []
        for u in units:
            kind = u[0] & 31
            if kind == 9: pictures.append([])
            elif kind not in (7, 8): pictures[-1].append(u)
        return sps, pps, pictures
