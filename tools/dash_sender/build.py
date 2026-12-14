"""Build the independent dashboard component with Zig cc. Never installs to a vehicle."""
import argparse
from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parent
OUTPUT = ROOT.parents[1] / "build" / "dash-sender"
SOURCES = ["smartauto_buttons.c", "smartauto_display.c"]


def build(zig, target):
    folder = OUTPUT / target
    folder.mkdir(parents=True, exist_ok=True)
    cc = [zig, "cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-Os"]
    if target == "test":
        flags = ["-shared", "-fPIC", "-o", folder / "sender.so"]
        if sys.platform == "win32":
            flags = ["-target", "x86_64-windows-gnu", "-shared", "-Wl,--export-all-symbols",
                     "-lws2_32", "-o", folder / "sender.dll"]
        subprocess.run([*cc, *SOURCES, *flags], cwd=ROOT, check=True)
        return
    cc.extend(["-target", target, "-fPIC"])
    objects = []
    for name in SOURCES:
        obj = folder / Path(name).with_suffix(".o")
        subprocess.run([*cc, "-c", name, "-o", obj], cwd=ROOT, check=True)
        objects.append(obj)
    # Always replace the archive so removed objects cannot survive incremental builds.
    archive = folder / "libsmartauto_buttons.a"
    fresh = folder / "libsmartauto_buttons.tmp"
    fresh.unlink(missing_ok=True)
    subprocess.run([zig, "ar", "rcs", fresh, *objects], cwd=ROOT, check=True)
    fresh.replace(archive)
    subprocess.run([*cc, "-static", "-s", "display_main.c", *objects, "-o", folder / "smartauto-buttons"],
                   cwd=ROOT, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig")
    parser.add_argument("target", choices=["test", "aarch64-linux-musl", "arm-linux-musleabihf", "x86_64-linux-musl"])
    args = parser.parse_args()
    build(args.zig, args.target)
