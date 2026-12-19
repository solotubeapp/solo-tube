#!/usr/bin/env python3
"""Build a static-snapshot dictionary with the pronunciation data applied.

The static web preview reads data/dict.<lang>.json. This applies the same
changes `stctl import-pronunciation` makes in the database, without one:
tips, IPA corrections and meaning corrections (pos / meaning / definition)
from backend/data/pron_tips/<lang>.jsonl, and audio URLs from the generator's
manifest (only for lemmas with all four clips). Running it again on its own
output changes nothing.

  python preview_dict.py --dict base/dict.vi.json \
      --tips ../../backend/data/pron_tips/vi.jsonl \
      --manifest out/v1/manifest.json --base-url data/audio \
      --out preview/dict.vi.json
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

CLIPS = ("us", "uk", "us-slow", "uk-slow")


def join(base: str, path: str) -> str:
    return f"{base.rstrip('/')}/{path.lstrip('/')}" if base else path


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dict", type=Path, required=True)
    ap.add_argument("--tips", type=Path, required=True)
    ap.add_argument("--manifest", type=Path, required=True)
    ap.add_argument("--base-url", default="data/audio")
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    d = json.loads(args.dict.read_text(encoding="utf-8"))
    entries: dict = d["entries"]
    tips = [json.loads(line) for line in args.tips.read_text(encoding="utf-8").splitlines() if line.strip()]
    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))["entries"]

    missing, tipped, ipa_fixed, meaning_fixed, with_audio = [], 0, 0, 0, 0
    for t in tips:
        e = entries.get(t["lemma"])
        if e is None:
            missing.append(t["lemma"])
            continue
        e["tip"] = t["tip"]
        tipped += 1
        for k in ("ipa_us", "ipa_uk"):
            if t.get(k):
                ipa_fixed += e.get(k) != t[k]
                e[k] = t[k]
        changed = False
        for k in ("pos", "meaning", "definition"):
            if t.get(k):
                changed |= e.get(k) != t[k]
                e[k] = t[k]
        meaning_fixed += changed
    for lemma, e in entries.items():
        files = manifest.get(lemma, {}).get("files", {})
        if all(c in files for c in CLIPS):
            e["audio_us"] = join(args.base_url, files["us"]["path"])
            e["audio_uk"] = join(args.base_url, files["uk"]["path"])
            e["audio_us_slow"] = join(args.base_url, files["us-slow"]["path"])
            e["audio_uk_slow"] = join(args.base_url, files["uk-slow"]["path"])
            with_audio += 1

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(d, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"{len(entries)} entries: {tipped} tips, {ipa_fixed} IPA changes, {meaning_fixed} meaning changes, {with_audio} with audio; "
          f"{len(missing)} tip lemmas not in the dictionary {missing[:10]}")
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main())
