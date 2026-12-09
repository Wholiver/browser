#!/usr/bin/env python3
"""
Fetch and package AdGuard Safari-optimized filter lists, @adguard/scriptlets,
and @adguard/extended-css into gzipped baseline assets under lino/Resources/AdBlock/.
"""

import gzip
import hashlib
import json
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "lino/Resources/AdBlock"

FILTER_SOURCES = {
    "2_optimized": "https://filters.adtidy.org/extension/safari/filters/2_optimized.txt",
    "204_optimized": "https://filters.adtidy.org/extension/safari/filters/204_optimized.txt",
    "3_optimized": "https://filters.adtidy.org/extension/safari/filters/3_optimized.txt",
    "118_optimized": "https://filters.adtidy.org/extension/safari/filters/118_optimized.txt",
    "224_optimized": "https://filters.adtidy.org/extension/safari/filters/224_optimized.txt",
    "14_optimized": "https://filters.adtidy.org/extension/safari/filters/14_optimized.txt",
}

SCRIPTLETS_URL = "https://cdn.jsdelivr.net/npm/@adguard/scriptlets@2.3.1/dist/scriptlets.corelibs.json"
EXTENDED_CSS_URL = "https://cdn.jsdelivr.net/npm/@adguard/extended-css@2.1.1/dist/extended-css.min.js"


def download_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": "LinoBrowser/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.read()


def write_gzip(path: Path, data: bytes) -> int:
    compressed = gzip.compress(data, compresslevel=9, mtime=0)
    path.write_bytes(compressed)
    return len(compressed)


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    manifest: dict[str, object] = {
        "generatedAt": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "filters": {},
    }

    filters_meta: dict[str, dict[str, object]] = {}
    for name, url in FILTER_SOURCES.items():
        print(f"Downloading {name} from {url}...")
        raw = download_bytes(url)
        sha256 = hashlib.sha256(raw).hexdigest()
        text = raw.decode("utf-8", errors="replace")
        rule_count = sum(1 for line in text.splitlines() if line.strip() and not line.lstrip().startswith("!"))
        gz_path = OUT_DIR / f"{name}.txt.gz"
        gz_size = write_gzip(gz_path, raw)
        filters_meta[name] = {
            "url": url,
            "sha256": sha256,
            "rawBytes": len(raw),
            "gzipBytes": gz_size,
            "ruleCount": rule_count,
        }
        print(f"  -> {gz_path.name}: {gz_size / 1024:.1f} KB ({rule_count} rules)")

    manifest["filters"] = filters_meta

    print(f"Downloading scriptlets from {SCRIPTLETS_URL}...")
    scriptlets_raw = download_bytes(SCRIPTLETS_URL)
    scriptlets_gz = OUT_DIR / "scriptlets.corelibs.json.gz"
    scriptlets_gz_size = write_gzip(scriptlets_gz, scriptlets_raw)
    print(f"  -> {scriptlets_gz.name}: {scriptlets_gz_size / 1024:.1f} KB")

    print(f"Downloading extended-css from {EXTENDED_CSS_URL}...")
    ext_css_raw = download_bytes(EXTENDED_CSS_URL)
    ext_css_path = OUT_DIR / "extended-css.min.js"
    ext_css_path.write_bytes(ext_css_raw)
    print(f"  -> {ext_css_path.name}: {len(ext_css_raw) / 1024:.1f} KB")

    manifest_path = OUT_DIR / "baseline-manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Wrote {manifest_path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
