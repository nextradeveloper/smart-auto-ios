"""Build the independent dashboard component with Zig cc. Never installs to a vehicle."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import zipfile


ROOT = Path(__file__).resolve().parent
OUTPUT = ROOT.parents[1] / "build" / "dash-sender"
SOURCES = ["smartauto_buttons.c", "smartauto_display.c", "smartauto_easyconn.c", "smartauto_dk.c"]
LINUX_TARGETS = ("aarch64-linux-musl", "arm-linux-musleabihf", "x86_64-linux-musl")
PROJECTION_SOURCES = ("smartauto_buttons", "smartauto_easyconn", "smartauto_dk")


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
    # The projection integration does not include the standalone TCP server.
    driver = folder / "libsmartauto_dk.a"
    fresh = driver.with_suffix(".tmp")
    fresh.unlink(missing_ok=True)
    subprocess.run([zig, "ar", "rcs", fresh, *(folder / (s + ".o") for s in PROJECTION_SOURCES)],
                   cwd=ROOT, check=True)
    fresh.replace(driver)
    subprocess.run([*cc, "-static", "-s", "display_main.c", *objects, "-o", folder / "smartauto-buttons"],
                   cwd=ROOT, check=True)


def package_dk(zig):
    """Bundle the projection library, source, offline smoke test and integration notes only."""
    files = {name: ROOT / name for name in ("DK.md", "EASYCONN.md", "test_dk.c")}
    for stem in PROJECTION_SOURCES:
        for suffix in (".c", ".h"):
            files[stem + suffix] = ROOT / (stem + suffix)
    for target in LINUX_TARGETS:
        build(zig, target)
        library = OUTPUT / target / "libsmartauto_dk.a"
        subprocess.run([zig, "cc", "-target", target, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-static", "test_dk.c", library, "-o", library.parent / "test-dk"],
                       cwd=ROOT, check=True)
        files[f"lib/{target}/{library.name}"] = library
    output = OUTPUT / "SmartAuto-368G-V1-368D-368K-Developer-Kit.zip"
    temp = output.with_suffix(".tmp")
    manifest = []
    with zipfile.ZipFile(temp, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, path in sorted(files.items()):
            data = path.read_bytes()
            manifest.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
            archive.writestr(name, data)
        archive.writestr("SHA256SUMS", "".join(manifest))
    temp.replace(output)
    print(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", default="zig")
    parser.add_argument("target", choices=["test", "dk-kit", *LINUX_TARGETS])
    args = parser.parse_args()
    if args.target == "dk-kit":
        package_dk(args.zig)
    else:
        build(args.zig, args.target)
