"""Exercise the compiled display transport over real loopback sockets. No motorcycle required."""
import ctypes as c
from pathlib import Path
import socket
import sys
import unittest


OUTPUT = Path(__file__).resolve().parents[2] / "build" / "dash-sender"
lib = c.CDLL(str(OUTPUT / "test" / ("sender.dll" if sys.platform == "win32" else "sender.so")))


def api(name, result, *args):
    fn = getattr(lib, "sa_display_" + name)
    fn.restype, fn.argtypes = result, args
    return fn


ptr, u32 = c.c_void_p, c.c_uint32
create = api("create", ptr, c.c_int, c.c_char_p, c.c_char_p, c.c_uint16)
u16 = c.c_uint16
create_map = api("create_controls", ptr, c.c_int, c.c_char_p, c.c_char_p, u16, u16, c.POINTER(u16), c.c_size_t)
control_press = api("control_press", c.c_int, ptr, u16, c.c_int, u32, u32)
control_edge = api("control_edge", c.c_int, ptr, u16, c.c_int, u32, u32)
port = api("port", c.c_uint16, ptr)
poll = api("poll", c.c_int, ptr, u32)
state = api("source", None, ptr, c.c_int, u32)
press = api("press", c.c_int, ptr, c.c_int, c.c_int, u32, u32)
edge = api("edge", c.c_int, ptr, c.c_int, c.c_int, u32, u32)
destroy = api("destroy", None, ptr)
LOCAL = b"127.0.0.1"
MODELS = ["368G", "368G-ETC-2026", "368D", "368K", "368E-ETC", "703F", "350D", "350E", "150X"]
JOYSTICKS = {"368G-ETC-2026", "368E-ETC", "703F"}
KEYS = ["MOD", "SET", "OK", "UP", "DOWN", "LEFT", "RIGHT"]


def create_controls(model, local, phone, number, layout, *codes):
    return create_map(model, local, phone, number, layout, (u16 * len(codes))(*codes), len(codes))


ECWrite = c.CFUNCTYPE(c.c_int, ptr, u32, ptr, c.c_size_t)


class ECSession(c.Structure):
    _fields_ = [('send', ECWrite), ('host', ptr), ('model', c.c_int),
                ('last_id', u32), ('has_id', c.c_int), ('active', c.c_int)]


lib.sa_ec_open.argtypes = [c.POINTER(ECSession), c.c_int, ECWrite, ptr]
lib.sa_ec_focus.argtypes = [c.POINTER(ECSession), c.c_int]
lib.sa_ec_focus.restype = None
lib.sa_ec_click.argtypes = [c.POINTER(ECSession), c.c_int, c.c_int, u32]
lib.sa_ec_close.argtypes = [c.POINTER(ECSession)]
lib.sa_ec_close.restype = None


class EasyConnTests(unittest.TestCase):
    def setUp(self):
        self.session = ECSession()
        self.events = []
        self.ready = True

        def receive(host, command, body, size):
            self.events.append((command, c.string_at(body, size)))
            return int(self.ready)

        self.write = ECWrite(receive)

    def test_original_pads_emit_easyconn_navigation_clicks(self):
        codes = [4208, 4359, 4359, 4357, 4358, 4355, 4356]
        for model, name in enumerate(MODELS):
            self.events.clear()
            self.assertEqual(lib.sa_ec_open(self.session, model, self.write, None), 1)
            lib.sa_ec_focus(self.session, 1)
            for key in range(7):
                valid = (key >= 2) == (name in JOYSTICKS)
                self.assertEqual(lib.sa_ec_click(self.session, key, 0, key), int(valid))
            expected = codes[2:] if name in JOYSTICKS else codes[:2]
            self.assertEqual(self.events, [(0x10350, b'{"code":%d,"type":2}' % code) for code in expected])
            lib.sa_ec_close(self.session)

    def test_no_replay_after_menu_or_link_loss(self):
        s = self.session
        self.assertEqual(lib.sa_ec_open(s, MODELS.index("368D"), self.write, None), 1)
        self.assertEqual(lib.sa_ec_click(s, 0, 0, 0xfffffffe), 0)
        lib.sa_ec_focus(s, 1)
        self.assertEqual(lib.sa_ec_click(s, 0, 0, 0xfffffffe), 0)
        self.assertEqual(lib.sa_ec_click(s, 0, 0, 0xffffffff), 1)
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 0), 1)
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 0), 0)
        self.assertEqual(lib.sa_ec_click(s, 1, 1, 1), 0)
        lib.sa_ec_focus(s, 0)
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 2), 0)
        lib.sa_ec_focus(s, 1)
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 2), 0)
        self.assertEqual(len(self.events), 2)
        self.ready = False
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 3), 0)
        self.ready = True
        lib.sa_ec_focus(s, 1)
        self.assertEqual(lib.sa_ec_click(s, 1, 0, 4), 0)
        self.assertEqual(len(self.events), 3)


class DKSession(c.Structure):
    _fields_ = [("projection", ECSession), ("mode_id", u32), ("set_id", u32), ("hold_ms", u32),
                ("last_seq", u32), ("down_ms", u32), ("held", c.c_uint),
                ("seen", c.c_int), ("armed", c.c_int)]


lib.sa_dk_open.argtypes = [c.POINTER(DKSession), c.c_int, u32, u32, u32, ECWrite, ptr]
lib.sa_dk_focus.argtypes = [c.POINTER(DKSession), c.c_int]
lib.sa_dk_focus.restype = None
lib.sa_dk_event.argtypes = [c.POINTER(DKSession), u32, c.c_int, u32, u32]
lib.sa_dk_close.argtypes = [c.POINTER(DKSession)]
lib.sa_dk_close.restype = None


class DKTests(unittest.TestCase):
    DOWN, UP, CANCEL = range(3)

    def setUp(self):
        self.s = DKSession()
        self.sent = []
        self.ok = True

        def send(ctx, cmd, body, size):
            self.sent.append((cmd, c.string_at(body, size)))
            return int(self.ok)

        self.send = ECWrite(send)
        self.addCleanup(lib.sa_dk_close, self.s)

    def test_only_supported_models_and_host_assignments(self):
        for model, name in enumerate(MODELS):
            self.assertEqual(lib.sa_dk_open(self.s, model, 50, 10, 500, self.send, None),
                             int(name in ("368G", "368D", "368K")))
        for mode, select, threshold in [(0, 9, 500), (1, 0, 500), (3, 3, 500), (5, 4, 0), (4, 5, 10001)]:
            self.assertEqual(lib.sa_dk_open(self.s, 2, mode, select, threshold, self.send, None), 0)
            self.assertEqual(lib.sa_dk_event(self.s, 5, self.DOWN, 1, 0), -1)

    def test_three_pads_report_same_actions_despite_different_host_ids(self):
        for name, mode, select in [("368G", 907, 325), ("368D", 98760, 11), ("368K", 11, 98760)]:
            self.sent.clear()
            self.assertEqual(lib.sa_dk_open(self.s, MODELS.index(name), mode, select, 450, self.send, None), 1)
            lib.sa_dk_focus(self.s, 1)
            event = lib.sa_dk_event
            self.assertEqual(event(self.s, mode, self.DOWN, 0xfffffffc, 0xfffffffe), 0)
            self.assertEqual(event(self.s, mode, self.DOWN, 0xfffffffd, 15), 0)
            self.assertEqual(event(self.s, mode, self.UP, 0xfffffffe, 30), 1)
            self.assertEqual(event(self.s, mode, self.UP, 0xfffffffe, 31), 0)
            self.assertEqual(event(self.s, select, self.DOWN, 0xffffffff, 40), 0)
            self.assertEqual(event(self.s, select, self.UP, 0, 80), 1)
            self.assertEqual(self.sent, [(0x10350, b'{"code":4208,"type":2}'),
                                         (0x10350, b'{"code":4359,"type":2}')])

    def test_chords_menu_holds_and_cancel_never_generate_commands(self):
        for name in ("368G", "368D", "368K"):
            self.assertTrue(lib.sa_dk_open(self.s, MODELS.index(name), 10, 20, 500, self.send, None))
            seq = 0

            def ignored(key, phase, ms):
                nonlocal seq
                seq += 1
                self.assertEqual(lib.sa_dk_event(self.s, key, phase, seq, ms), 0)

            ignored(10, self.DOWN, 1)
            lib.sa_dk_focus(self.s, 1)
            ignored(10, self.UP, 50)
            ignored(20, self.DOWN, 100)
            ignored(20, self.DOWN, 550)
            ignored(20, self.UP, 600)
            ignored(10, self.DOWN, 610)
            ignored(20, self.DOWN, 630)
            ignored(10, self.UP, 670)
            ignored(20, self.UP, 690)
            ignored(10, self.DOWN, 700)
            lib.sa_dk_focus(self.s, 0)
            ignored(10, self.UP, 800)
            lib.sa_dk_focus(self.s, 1)
            self.assertEqual(lib.sa_dk_event(self.s, 10, self.DOWN, seq - 1, 810), 0)
            ignored(10, self.UP, 830)
            ignored(20, self.DOWN, 850)
            ignored(20, self.CANCEL, 910)
            ignored(20, self.UP, 920)
            ignored(777, self.DOWN, 930)
            ignored(777, self.UP, 990)
            self.assertEqual(self.sent, [])

    def test_transport_failure_requires_a_new_session(self):
        self.assertTrue(lib.sa_dk_open(self.s, 3, 1, 2, 400, self.send, None))
        lib.sa_dk_focus(self.s, 1)
        self.ok = False
        self.assertEqual(lib.sa_dk_event(self.s, 1, self.DOWN, 1, 5), 0)
        self.assertEqual(lib.sa_dk_event(self.s, 1, self.UP, 2, 85), -1)
        self.ok = True
        lib.sa_dk_focus(self.s, 1)
        self.assertEqual(lib.sa_dk_event(self.s, 2, self.DOWN, 3, 150), -1)
        self.assertEqual(lib.sa_dk_event(self.s, 2, self.UP, 4, 200), -1)
        self.assertEqual(len(self.sent), 1)


class DisplayTests(unittest.TestCase):
    def display(self, model=0):
        d = create(model, LOCAL, LOCAL, 0)
        self.assertTrue(d)
        self.addCleanup(destroy, d)
        return d

    def attach(self, d, now=0):
        client = socket.create_connection(("127.0.0.1", port(d)), timeout=2)
        self.addCleanup(client.close)
        self.assertTrue(poll(d, now))
        reader = client.makefile("rb")
        self.addCleanup(reader.close)
        return reader

    def test_controls_need_explicit_model_revision_and_two_navigation_ids(self):
        for model in range(len(MODELS)):
            if MODELS[model] not in ("368D", "368K"):
                self.assertFalse(create_controls(model, LOCAL, LOCAL, 0, 7, 31, 92))
        for config in [(0, 31, 92), (7, 0, 92), (7, 31, 0), (7, 31, 31)]:
            self.assertFalse(create_controls(2, LOCAL, LOCAL, 0, *config))
        named = self.display(2)
        self.attach(named)
        state(named, 1, 1)
        self.assertEqual(control_press(named, 31, 0, 1, 2), 0)

    def test_five_distinct_etc_navigation_ids(self):
        ids = [513, 12, 92, 31, 60000]
        for model, invalid in [(0, ids), (2, ids), (1, ids[:4]), (1, ids + [1]),
                               (1, ids[:4] + [12]), (1, ids[:4] + [0])]:
            self.assertFalse(create_controls(model, LOCAL, LOCAL, 0, 5, *invalid))
        d = create_controls(1, LOCAL, LOCAL, 0, 5, *ids)
        self.assertTrue(d)
        self.addCleanup(destroy, d)
        stream = self.attach(d)
        state(d, 1, 0)
        self.assertEqual(stream.readline(), b"CONTROLS 1 368G-ETC-2026 5\n")
        self.assertEqual(stream.readline(), b"STATUS waiting\n")
        self.assertEqual(stream.readline(), b"STATUS ready\n")
        self.assertEqual(control_press(d, 16, 0, 1, 1), 0)
        for i, code in enumerate(reversed(ids), 2):
            self.assertEqual(control_press(d, code, 0, i, i), 1)
            self.assertEqual(stream.readline().decode(), f"CONTROL {code} SHORT\n")

    def test_only_configured_controls_no_named_fallback_no_replay(self):
        for model in (2, 3):
            d = create_controls(model, LOCAL, LOCAL, 0, 7, 31, 92)
            self.assertTrue(d)
            self.addCleanup(destroy, d)
            stream = self.attach(d)
            self.assertEqual(control_press(d, 31, 0, 1, 0), 0)
            state(d, 1, 1)
            self.assertEqual(control_press(d, 31, 0, 1, 2), 0)
            self.assertEqual(press(d, 0, 0, 2, 3), 0)
            self.assertEqual(control_press(d, 777, 0, 3, 4), 0)
            self.assertEqual(control_press(d, 92, 0, 4, 5), 1)
            self.assertEqual(control_press(d, 92, 0, 4, 6), 0)
            self.assertEqual(control_edge(d, 31, 1, 5, 10), 0)
            second = self.attach(d, 12)
            self.assertEqual(control_edge(d, 31, 0, 6, 610), 1)
            self.assertEqual(control_edge(d, 92, 1, 7, 800), 0)
            state(d, 0, 810)
            state(d, 1, 850)
            self.assertEqual(control_edge(d, 92, 0, 8, 900), 0)
            self.assertEqual(control_press(d, 31, 0, 9, 920), 2)
            for client in (stream, second):
                expected = [f"CONTROLS 1 {MODELS[model]} 7", "STATUS waiting", "STATUS ready"]
                if client is stream:
                    expected += ["CONTROL 92 SHORT", "CONTROL 31 LONG"]
                expected += ["STATUS waiting", "STATUS ready", "CONTROL 31 SHORT"]
                self.assertEqual([client.readline().decode().strip() for _ in expected], expected)

    def test_all_profiles(self):
        frames = []
        for i, model in enumerate(MODELS):
            with self.subTest(model=model):
                d = self.display(i)
                stream = self.attach(d)
                expected = [f"BUTTONS 1 {model}", "STATUS waiting"]
                keys = range(2, 7) if model in JOYSTICKS else range(2)
                self.assertEqual(press(d, keys[0], 0, 0, 10), 0)
                state(d, 1, 20)
                expected.append("STATUS ready")
                seq = 0
                for k, key in enumerate(KEYS):
                    for gesture, kind in enumerate(["SHORT", "LONG"]):
                        seq += 1
                        self.assertEqual(press(d, k, gesture, seq, 30), int(k in keys))
                        if k in keys:
                            expected.append(f"KEY {key} {kind}")
                            self.assertEqual(press(d, k, gesture, seq, 31), 0)
                state(d, 0, 40)
                self.assertEqual(press(d, keys[0], 0, seq + 1, 42), 0)
                state(d, 2, 53)
                self.assertEqual(press(d, keys[0], 0, seq + 2, 54), 0)
                self.assertTrue(poll(d, 5053))
                expected += ["STATUS waiting", "STATUS unsupported", "ALIVE"]
                actual = [stream.readline().decode("ascii").rstrip("\n") for _ in expected]
                self.assertEqual(actual, expected)
                frames.extend(actual)
        (OUTPUT / "loopback.txt").write_text("\n".join(frames) + "\n", encoding="ascii")

    def test_reconnect_no_history_and_sequence_wrap(self):
        d = self.display()
        state(d, 1, 0)
        first = self.attach(d)
        self.assertEqual(press(d, 0, 0, 0xffffffff, 1), 1)
        second = self.attach(d, 2)
        for stream in first, second:
            self.assertEqual([stream.readline() for _ in range(3)],
                             [b"BUTTONS 1 368G\n", b"STATUS waiting\n", b"STATUS ready\n"])
        self.assertEqual(first.readline(), b"KEY MOD SHORT\n")
        self.assertEqual(press(d, 0, 0, 0xffffffff, 3), 0)
        self.assertEqual(press(d, 1, 0, 0, 5), 2)
        self.assertEqual(press(d, 0, 0, 0xffffffff, 6), 0)
        self.assertEqual(first.readline(), b"KEY SET SHORT\n")
        self.assertEqual(second.readline(), b"KEY SET SHORT\n")

    def test_no_stale_replay_after_focus_loss_or_late_connection(self):
        d = self.display()
        state(d, 1, 0)
        self.assertEqual(press(d, 0, 0, 1, 1), 0)
        self.attach(d, 2)
        self.assertEqual(press(d, 0, 0, 1, 3), 0)
        state(d, 0, 4)
        self.assertEqual(press(d, 1, 1, 2, 5), 0)
        state(d, 1, 6)
        self.assertEqual(press(d, 1, 1, 2, 7), 0)
        self.assertEqual(press(d, 1, 1, 3, 8), 1)

    def test_named_press_and_release_classification(self):
        for i, model in enumerate(MODELS):
            with self.subTest(model=model):
                d = self.display(i)
                state(d, 1, 0)
                stream = self.attach(d)
                for _ in range(3):
                    stream.readline()
                seq, now = 1, 10
                for k in range(2, 7) if model in JOYSTICKS else range(2):
                    for duration, expected in [(19, None), (20, "SHORT"), (599, "SHORT"),
                                               (600, "LONG"), (10001, None)]:
                        self.assertEqual(edge(d, k, 1, seq, now), 0)
                        self.assertEqual(edge(d, k, 1, seq + 1, now + 10), 0)
                        self.assertEqual(edge(d, k, 0, seq + 2, now + duration), int(expected is not None))
                        self.assertEqual(edge(d, k, 0, seq + 3, now + duration), 0)
                        if expected:
                            self.assertEqual(stream.readline().decode(), f"KEY {KEYS[k]} {expected}\n")
                        now += duration + 100
                        seq += 4

    def test_release_requires_same_focus_and_subscriber(self):
        d = self.display(1)
        state(d, 1, 0)
        self.attach(d)
        self.assertEqual(edge(d, 2, 1, 1, 10), 0)
        self.attach(d, 20)
        self.assertEqual(edge(d, 2, 0, 2, 60), 1)
        self.assertEqual(edge(d, 2, 1, 3, 100), 0)
        state(d, 0, 120)
        state(d, 1, 130)
        self.assertEqual(edge(d, 2, 0, 4, 200), 0)
        for seq, (key, down) in enumerate([(2, 1), (3, 1), (3, 0), (2, 0)], 5):
            self.assertEqual(edge(d, key, down, seq, 100 * seq), 0)
        self.assertEqual(edge(d, 4, 1, 9, 0xfffffff0), 0)
        self.assertEqual(edge(d, 4, 0, 10, 100), 2)

    def test_invalid_source_and_malformed_events_stay_silent(self):
        self.assertFalse(create(90, LOCAL, LOCAL, 0))
        self.assertFalse(create(0, b"0.0.0.0", LOCAL, 0))
        self.assertFalse(create(0, LOCAL, b"0.0.0.0", 0))
        d = self.display()
        self.attach(d)
        state(d, 1, 0)
        for key, kind in [(-1, 0), (1000, 0), (1, -1), (1, 2)]:
            self.assertEqual(press(d, key, kind, 12, 4), 0)
        state(d, 1000, 5)
        self.assertEqual(press(d, 0, 0, 13, 6), 0)

    def test_inbound_data_ends_subscription(self):
        d = self.display()
        with socket.create_connection(("127.0.0.1", port(d)), timeout=2) as client:
            self.assertTrue(poll(d, 0))
            self.assertTrue(client.recv(128))
            client.sendall(b"unexpected\n")
            for tick in range(10):
                self.assertTrue(poll(d, tick))
            state(d, 1, 22)
            self.assertEqual(press(d, 0, 0, 1, 23), 0)


if __name__ == "__main__":
    unittest.main()
