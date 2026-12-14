"""Read only diagnostics.json from Smart Auto ZIPs. Render a local Markdown review."""
import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import zipfile

MODELS = {"368G", "368G-ETC-2026", "368D", "368K", "368E-ETC", "703F", "350E", "350D", "150X"}
LIMIT = 1024 * 1024


def read_report(path):
    with zipfile.ZipFile(path) as z:
        entries = [i for i in z.infolist() if i.filename.rsplit("/", 1)[-1] == "diagnostics.json"]
        if not entries:
            return None
        if len(entries) != 1 or entries[0].file_size > LIMIT:
            raise ValueError("ambiguous or oversized diagnostics")
        data = z.read(entries[0])
        doc = json.loads(data)
        if not isinstance(doc, dict):
            raise ValueError("bad diagnostics")
        return doc, hashlib.sha256(data).digest()


def field(value, pattern=r"[a-zA-Z0-9_-]{1,38}"):
    return str(value) if type(value) in (str, int) and re.fullmatch(pattern, str(value)) else "?"


def count(value):
    if type(value) is not int or value < 0:
        raise ValueError("bad counter")
    return value


def show_step(step, measured):
    events = step.get("events", [])
    if not isinstance(events, list) or len(events) > 32:
        raise ValueError("bad event list")
    details = []
    for e in events:
        source = field(e.get("source"))
        code = e.get("code")
        button = f"0x{count(code):02X}" if code is not None else field(e.get("button"))
        press = field(e.get("press") or e.get("type"))
        details.append(f"{count(e['ms'])}ms {source} {button} {press}")
    if step.get("dropped"):
        details.append(f"เกินเพดานอีก {count(step['dropped'])} ข้อความ")
    if measured:
        samples = step["samples"]
        issues = step["issues"]
        if not isinstance(samples, list) or len(samples) > 32 or not isinstance(issues, list) or len(issues) > 64:
            raise ValueError("bad sample list")
        total = count(step["sampleCount"])
        if total < len(samples):
            raise ValueError("bad sample count")
        if total:
            timeline = " ".join(f"{count(s['ms'])}ms/0x{count(s['value']):02X}" for s in samples)
            details.append(f"RAW {len(samples)}/{total} {timeline}")
        for error in issues:
            details.append(f"{field(error['source'])} {field(error['reason'])} ×{count(error['count'])} "
                           f"({count(error['firstMS'])}–{count(error['lastMS'])}ms)")
        if not details:
            details.append("แอปไม่พบข้อความปุ่มที่ตรวจรองรับ")
        details.append(f"ACK {count(step['appStatusAcks'])} · ข้อความอื่น {count(step['otherAppMessages'])}")
        for key, label in [("senderAtStart", "เริ่ม"), ("senderAtEnd", "จบ")]:
            sender = step.get(key)
            if sender:
                name = field(sender.get("model")) if sender.get("model") else "v" + field(sender.get("legacyVersion"))
                layout = f" ผัง {field(sender['layout'])}" if sender.get("layout") else ""
                details.append(f"{label} {name}{layout} {field(sender.get('status'))}")
    else:
        details.append("บิลด์เดิมไม่มีการตรวจแยก RAW และข้อผิดพลาด")
    return f"**{field(step.get('prompt'))}** · " + " · ".join(details)


def review(paths):
    groups = defaultdict(list)
    stats = Counter()
    seen = set()
    for path in sorted(paths):
        stats["files"] += 1
        try:
            result = read_report(path)
            if result is None:
                stats["no_trial"] += 1
                continue
            doc, digest = result
            trial = doc.get("buttonTrial")
            if not trial or not trial.get("steps"):
                stats["no_trial"] += 1
                continue
            if digest in seen:
                stats["duplicate"] += 1
                continue
            seen.add(digest)
            steps = trial["steps"]
            prompts = trial.get("prompts")
            if (trial.get("outcome") != "completed" or not 1 <= len(steps) <= 5
                    or prompts != [s["prompt"] for s in steps]
                    or not all(s.get("confirmed") is True and s.get("endMS") is not None for s in steps)):
                stats["incomplete"] += 1
                continue
            model = doc.get("model")
            if model not in MODELS:
                model = "ไม่ทราบรุ่น"
            checksum = field(doc.get("launcherMD5"), r"[0-9a-fA-F]{32}").lower()
            build = field(doc.get("build"), r"[0-9]{1,10}")
            measured = trial.get("evidenceVersion") == 1
            lines = [show_step(s, measured) for s in steps]
            groups[(model, build, checksum)].append(lines)
            stats["complete"] += 1
            stats["steps"] += len(steps)
            stats["measured"] += int(measured)
            stats["events"] += sum(len(s.get("events", [])) for s in steps)
        except (OSError, ValueError, RuntimeError, KeyError, AttributeError, TypeError, zipfile.BadZipFile):
            stats["unreadable"] += 1
    output = ["# ผลลองปุ่มที่ผู้ใช้ยืนยันครบ", "",
              f"อ่าน {stats['files']} ไฟล์ · ยืนยันครบ {stats['complete']} รายงาน ({stats['steps']} ขั้น) · "
              f"บันทึกเหตุการณ์ปุ่ม {stats['events']} รายการ · มีการตรวจแยกสาเหตุ {stats['measured']} รายงาน", "",
              f"ไม่มีขั้นทดลอง {stats['no_trial']} · ยืนยันไม่ครบ {stats['incomplete']} · "
              f"ข้อมูลซ้ำ {stats['duplicate']} · อ่านไม่ได้ {stats['unreadable']}", "",
              "รุ่นมาจากตัวเลือกของผู้ใช้ รหัส Launcher ระบุไฟล์ที่ตรวจได้เท่านั้น "
              "เครื่องหมาย ? หมายถึงไม่มีข้อมูลยืนยัน จึงสรุปว่าเป็นเฟิร์มแวร์เดียวกันไม่ได้ "
              "ACK และข้อความอื่นบอกกิจกรรมของการเชื่อมต่อเท่านั้น", ""]
    for (model, build, checksum), reports in sorted(groups.items()):
        output += [f"## {model} · บิลด์ {build} · Launcher {checksum}", ""]
        for i, lines in enumerate(reports, 1):
            output += [f"รายงาน {i}", ""] + ["- " + line for line in lines] + [""]
    return "\n".join(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    args = parser.parse_args()
    if not args.folder.is_dir():
        parser.error("Expected a folder containing ZIP reports")
    print(review(args.folder.glob("*.zip")))
