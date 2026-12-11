#!/usr/bin/env python3
"""Mirror the Thai ZONTES line-up's artwork from the official catalog into Supabase Storage.

The official app's catalog (tayo.zontesmotor.com getMotorType/{001,010,020}) lists every model and
colour sold worldwide, and its pictures come from www.sharpon.com, which is slow from Thailand.
thai_lineup.json names the models and colours ZONTES Thailand sells (zontes.co.th) and the catalog
item that carries each one's artwork. This script downloads every picture of those items and
uploads them to the public bucket, one folder per model:

    motor-images/<model>/<itemCode>/<image>.png     index, small, name, top-view, car-light, ...
    motor-images/<model>/<itemCode>/index-lit.png   optional, made by hand: lamps on
    motor-images/catalog/th.json                    what the app reads

and writes the same th.json into the app bundle as its offline copy.

    SUPABASE_URL=... SUPABASE_SECRET_KEY=... python tools/catalog/sync_thai_catalog.py

The secret key stays in the environment; it is never written anywhere.
"""
from __future__ import annotations

import concurrent.futures
import datetime
import json
import os
import pathlib
import sys
import time
import urllib.error
import urllib.request

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent
LINEUP = HERE / "thai_lineup.json"
BUNDLED = REPO / "SmartAuto" / "Resources" / "ThaiMotorCatalog.json"
BUCKET = "motor-images"
CATALOG_API = "https://tayo.zontesmotor.com/zontespkeapp/api/GX/PKE/MotorImg/getMotorType/{}"
FAMILIES = ("020", "001", "010")
DEFAULT_IMAGE_BASE = "https://www.sharpon.com/Tayoimg/GX/Box/MotorPic/"

# Catalog field -> file name in our bucket.
IMAGES = {
    "indexImg": "index",
    "smallImg": "small",
    "nameImg": "name",
    "indexTopViewImg": "top-view",
    "carLightImg": "car-light",
    "corneringLampImg": "cornering-lamp",
    "pressureFrontAlertImg": "pressure-front-alert",
    "pressureRearAlertImg": "pressure-rear-alert",
    "appComponentImg": "app-component",
}


def fetch(url: str, attempts: int = 4) -> bytes:
    for attempt in range(attempts):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": "SmartAuto-catalog-sync"})
            with urllib.request.urlopen(request, timeout=60) as response:
                return response.read()
        except (urllib.error.URLError, TimeoutError) as error:
            if attempt == attempts - 1:
                raise RuntimeError(f"{url}: {error}") from error
            time.sleep(2 * (attempt + 1))
    raise AssertionError


def official_items() -> dict[str, tuple[dict, str]]:
    """itemCode -> (catalog item, image base URL)."""
    items: dict[str, tuple[dict, str]] = {}
    for family in FAMILIES:
        payload = json.loads(fetch(CATALOG_API.format(family)))
        if payload.get("code") != 200:
            raise RuntimeError(f"catalog {family}: {payload.get('msg')}")
        for category in payload["data"]:
            base = category.get("imagePath") or DEFAULT_IMAGE_BASE
            if not base.endswith("/"):
                base += "/"
            for item in category.get("gxpkeMotorImgs") or []:
                items.setdefault(item["itemCode"], (item, base))
    return items


class Storage:
    def __init__(self, url: str, key: str):
        self.root = url.rstrip("/") + "/storage/v1"
        self.headers = {"apikey": key, "Authorization": f"Bearer {key}"}

    def call(self, method: str, path: str, body: bytes | None = None, headers: dict | None = None) -> bytes:
        request = urllib.request.Request(
            self.root + path, data=body, method=method, headers={**self.headers, **(headers or {})}
        )
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                return response.read()
        except urllib.error.HTTPError as error:
            raise RuntimeError(f"{method} {path}: {error.code} {error.read().decode(errors='replace')}") from error

    def ensure_public_bucket(self) -> None:
        buckets = json.loads(self.call("GET", "/bucket"))
        if any(bucket["id"] == BUCKET for bucket in buckets):
            self.call("PUT", f"/bucket/{BUCKET}", json.dumps({"public": True}).encode(),
                      {"Content-Type": "application/json"})
            return
        self.call("POST", "/bucket", json.dumps({
            "id": BUCKET, "name": BUCKET, "public": True,
            "allowed_mime_types": ["image/png", "image/jpeg", "image/webp", "application/json"],
        }).encode(), {"Content-Type": "application/json"})

    def upload(self, path: str, data: bytes, content_type: str, max_age: int) -> None:
        self.call("POST", f"/object/{BUCKET}/{path}", data, {
            "Content-Type": content_type,
            "Cache-Control": f"max-age={max_age}",
            "x-upsert": "true",
        })

    def exists(self, path: str) -> bool:
        request = urllib.request.Request(self.public_url(path), method="HEAD")
        try:
            with urllib.request.urlopen(request, timeout=30) as response:
                return response.status == 200
        except urllib.error.HTTPError:
            return False

    def public_url(self, path: str) -> str:
        return f"{self.root}/object/public/{BUCKET}/{path}"


def main() -> int:
    url = os.environ.get("SUPABASE_URL")
    key = os.environ.get("SUPABASE_SECRET_KEY")
    if not url or not key:
        print("Set SUPABASE_URL and SUPABASE_SECRET_KEY.", file=sys.stderr)
        return 2
    storage = Storage(url, key)
    lineup = json.loads(LINEUP.read_text(encoding="utf-8"))
    catalog = official_items()

    jobs = []          # (bucket path, source url)
    models = []
    for model in lineup["models"]:
        styles = []
        for colour in model["colors"]:
            code = colour.get("itemCode")
            if not code:
                continue  # sold in Thailand, but the official catalog has no artwork for it
            if code not in catalog:
                raise RuntimeError(f"{model['id']} {colour['name']}: {code} is not in the official catalog")
            item, base = catalog[code]
            images = {}
            for field, name in IMAGES.items():
                file = (item.get(field) or "").strip()
                if not file:
                    continue
                path = f"{model['id']}/{code}/{name}.png"
                images[name] = path
                jobs.append((path, base + file))
            if "index" not in images:
                raise RuntimeError(f"{code} has no index picture")
            styles.append({
                "itemCode": code,
                "name": colour["name"],
                "nameTH": colour.get("nameTH", ""),
                "catalogName": (item.get("enItemName") or item.get("itemName") or "").strip(),
                "year": item.get("iyear"),
                "sourceIndexFile": item["indexImg"].strip(),
                "images": images,
            })
        models.append({
            "id": model["id"],
            "name": model["name"],
            "series": model["series"],
            "styles": styles,
        })

    storage.ensure_public_bucket()

    def mirror(job):
        path, source = job
        data = fetch(source)
        if not data.startswith(b"\x89PNG"):
            raise RuntimeError(f"{source} is not a PNG")
        storage.upload(path, data, "image/png", 31_536_000)
        return path, len(data)

    total = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for done, (path, size) in enumerate(pool.map(mirror, jobs), 1):
            total += size
            print(f"[{done}/{len(jobs)}] {path} {size // 1024} KB", flush=True)

    # A lit picture made by hand (the bike with its lamps on, same canvas as index.png) is
    # uploaded to <model>/<itemCode>/index-lit.png; keep listing it.
    for model in models:
        for style in model["styles"]:
            path = f"{model['id']}/{style['itemCode']}/index-lit.png"
            if storage.exists(path):
                style["images"]["index-lit"] = path
                print(f"lit picture: {path}")

    document = {
        "version": 1,
        "updated": datetime.date.today().isoformat(),
        "imageBase": storage.public_url(""),
        "models": models,
    }
    body = (json.dumps(document, ensure_ascii=False, indent=1) + "\n").encode()
    storage.upload("catalog/th.json", body, "application/json", 300)
    BUNDLED.parent.mkdir(parents=True, exist_ok=True)
    BUNDLED.write_bytes(body)
    styles = sum(len(model["styles"]) for model in models)
    print(f"OK {len(models)} models, {styles} colours, {len(jobs)} pictures, {total // 1024} KB")
    print(storage.public_url("catalog/th.json"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
