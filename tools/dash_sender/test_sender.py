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
