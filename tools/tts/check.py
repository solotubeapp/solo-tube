#!/usr/bin/env python3
"""Quality report for a generated audio manifest: completeness and the numbers we can measure
(duration, lead-in silence, loudness, clipping, Slow/normal ratio). Exits 1 if anything is off.

    python check.py out/audio/v1/manifest.json [--dict dict.vi.json]
"""

from __future__ import annotations

import argparse
import json
import statistics
import sys
from pathlib import Path

NAMES = ("us", "uk", "us-slow", "uk-slow")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("manifest", type=Path)
    ap.add_argument("--dict", type=Path, help="dictionary the clips were made for (to list lemmas without audio)")
    args = ap.parse_args()
    m = json.loads(args.manifest.read_text(encoding="utf-8"))
    root = args.manifest.parent.parent
    problems: list[str] = []

    want = set(m["entries"])
    if args.dict:
        d = json.loads(args.dict.read_text(encoding="utf-8"))
        want = set(d.get("entries", d))
    for lemma in sorted(want, key=str.lower):
        files = m["entries"].get(lemma, {}).get("files", {})
        for n in NAMES:
            f = files.get(n)
            if not f:
                problems.append(f"{lemma} {n}: missing")
                continue
            p = root / f["path"]
            if not p.exists() or p.stat().st_size != f["bytes"]:
                problems.append(f"{lemma} {n}: file missing or changed ({p})")
            words = max(1, len(lemma.split()))
            if f["speech"] < 0.15:
                problems.append(f"{lemma} {n}: speech only {f['speech']}s")
            if f["speech"] > (2.2 if "slow" not in n else 3.4) * words:
                problems.append(f"{lemma} {n}: speech {f['speech']}s is too long")
            if not 0.07 <= f["lead_in"] <= 0.2:
                problems.append(f"{lemma} {n}: lead-in {f['lead_in']}s")
            if f["peak_db"] > -1.0:
                problems.append(f"{lemma} {n}: peak {f['peak_db']} dBFS (clipping risk)")
            if not -22.5 <= f["mean_db"] <= -15.5:
                problems.append(f"{lemma} {n}: loudness {f['mean_db']} dB")
        for acc in ("us", "uk"):
            a, b = files.get(acc), files.get(acc + "-slow")
            if a and b and b["speech"] < 1.25 * a["speech"]:
                problems.append(f"{lemma} {acc}-slow: only {b['speech'] / a['speech']:.2f}x the normal clip")

    clips = [f for e in m["entries"].values() for f in e["files"].values()]
    complete = sum(1 for lemma in want if len(m["entries"].get(lemma, {}).get("files", {})) == 4)

    def stat(key: str, sel=lambda n: True) -> str:
        v = [f[key] for e in m["entries"].values() for n, f in e["files"].items() if sel(n)]
        if not v:
            return "-"
        return f"min {min(v):.2f} / median {statistics.median(v):.2f} / max {max(v):.2f}"

    print(f"lemmas: {len(want)}, with all 4 clips: {complete}, clips: {len(clips)}, "
          f"total {sum(f['bytes'] for f in clips) / 1e6:.1f} MB, generator failures: {len(m.get('failures', []))}")
    print("speech s (normal):", stat("speech", lambda n: "slow" not in n))
    print("speech s (slow):  ", stat("speech", lambda n: "slow" in n))
    print("lead-in s:        ", stat("lead_in"))
    print("loudness dB:      ", stat("mean_db"))
    print("peak dBFS:        ", stat("peak_db"))
    print("bytes:            ", stat("bytes"))
    src: dict[str, int] = {}
    for f in clips:
        src[f["source"]] = src.get(f["source"], 0) + 1
    print("phoneme source:   ", src)
    for p in problems:
        print("PROBLEM", p)
    print(f"{len(problems)} problems")
    return 1 if problems or m.get("failures") else 0


if __name__ == "__main__":
    sys.exit(main())
