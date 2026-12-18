#!/usr/bin/env python3
"""Pre-generate word pronunciation clips with Kokoro (US af_heart, UK bf_emma, Slow = speed 0.7).

For every lemma it writes   <out>/<version>/<slug>/{us,uk,us-slow,uk-slow}.mp3
and a manifest              <out>/<version>/manifest.json
(lemma -> files with sha256, duration, phonemes and where the phonemes came from).

Phonemes, in order of preference:
  1. tools/tts/phoneme_overrides.json  (hand-checked Kokoro phonemes for a lemma/accent),
  2. the dictionary IPA (corrected by the pronunciation data file when it carries ipa_us/ipa_uk),
     converted to Kokoro's phoneme set by ipa.to_kokoro,
  3. espeak-ng's reading of the spelling (Kokoro's own G2P) when the IPA cannot be converted.

The run is incremental: a clip whose inputs (phonemes, voice, speed, pipeline version) are unchanged
and whose file still exists is kept. Failures are listed in the manifest and on stderr; nothing is
skipped silently.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import multiprocessing as mp
import os
import re
import subprocess
import sys
import time
import unicodedata
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ipa  # noqa: E402

PIPELINE = "kokoro-v1.0/p4"  # bump when processing changes so every clip is re-rendered
SR = 24000
VOICES = {"us": ("af_heart", "en-us"), "uk": ("bf_emma", "en-gb")}
SLOW_SPEED = 0.7
LEAD_IN = 0.09  # seconds of silence before speech (iOS / Bluetooth swallow the first ms)
TAIL = 0.15
TARGET_MEAN_DB = -18.0
PEAK_CEIL_DB = -2.0  # sample peak after limiting; MP3 encoding adds up to ~1 dB on top
MAX_LIMIT_DB = 8.0  # most a peak is pulled down to reach the loudness target
BITRATE = "40k"
MAX_SECONDS = {"": 4.0, "-slow": 6.0}  # per clip, per word (multi-word entries scale by word count)

HERE = Path(__file__).resolve().parent


# ---------------------------------------------------------------- input


def load_entries(dict_path: Path) -> dict[str, dict]:
    data = json.loads(dict_path.read_text(encoding="utf-8"))
    if isinstance(data, dict) and "entries" in data:
        data = data["entries"]
    if isinstance(data, list):
        return {e["lemma"]: e for e in data}
    return data


def load_pron(path: Path | None) -> dict[str, dict]:
    out: dict[str, dict] = {}
    if not path:
        return out
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if not line:
            continue
        row = json.loads(line)
        if "lemma" not in row:
            raise SystemExit(f"{path}:{n}: missing lemma")
        out[row["lemma"]] = row
    return out


def slug(lemma: str) -> str:
    """Stable URL path segment. Lemmas with capitals or non-ASCII letters get a short hash suffix
    so "Pixel" and "pixel" never share a folder."""
    base = unicodedata.normalize("NFKD", lemma).encode("ascii", "ignore").decode().lower()
    base = re.sub(r"[^a-z0-9]+", "-", base).strip("-")
    if not base or lemma != lemma.lower() or not lemma.isascii():
        h = hashlib.sha1(lemma.encode("utf-8")).hexdigest()[:6]
        base = f"{base}-{h}" if base else h
    return base


def plan(entries: dict[str, dict], pron: dict[str, dict], overrides: dict, vocab: dict, espeak) -> list[dict]:
    jobs = []
    for lemma in sorted(entries, key=str.lower):
        e = entries[lemma]
        p = pron.get(lemma, {})
        for acc in ("us", "uk"):
            shown = p.get(f"ipa_{acc}") or e.get(f"ipa_{acc}") or ""
            ov = overrides.get(lemma, {}).get(acc)
            note = ""
            if ov:
                ph, src = ov, "override"
            else:
                try:
                    ph, src = ipa.to_kokoro(shown, acc, vocab), "ipa"
                except ipa.ConversionError as ex:
                    ph, src, note = espeak(lemma, VOICES[acc][1]), "espeak", str(ex)
            for tag, speed in (("", 1.0), ("-slow", SLOW_SPEED)):
                jobs.append(
                    dict(lemma=lemma, slug=slug(lemma), accent=acc, tag=tag, speed=speed, ipa=shown,
                         phonemes=ph, source=src, note=note, words=max(1, len(lemma.split())))
                )
    return jobs


def job_key(j: dict) -> str:
    voice = VOICES[j["accent"]][0]
    return hashlib.sha256(f"{PIPELINE}|{voice}|{j['speed']}|{j['phonemes']}".encode()).hexdigest()[:16]


# ---------------------------------------------------------------- audio


def _db(x: float) -> float:
    return 20 * np.log10(max(x, 1e-9))


def trim(a: np.ndarray, thresh_db: float = -50.0) -> np.ndarray:
    frame = int(SR * 0.005)
    n = len(a) // frame
    if n == 0:
        return a
    rms = np.sqrt(np.mean(a[: n * frame].reshape(n, frame) ** 2, axis=1) + 1e-12)
    on = np.where(20 * np.log10(rms) > thresh_db)[0]
    if len(on) == 0:
        return a[:0]
    s, e = max(on[0] - 1, 0) * frame, min(on[-1] + 2, n) * frame
    return a[s:e]


def loudness(a: np.ndarray) -> tuple[float, float]:
    """(mean dB as RMS over the clip, peak dBFS) — the same numbers ffmpeg's volumedetect reports."""
    return _db(float(np.sqrt(np.mean(a**2)))), _db(float(np.max(np.abs(a))))


def atempo(a: np.ndarray, factor: float) -> np.ndarray:
    p = subprocess.run(
        ["ffmpeg", "-loglevel", "error", "-f", "f32le", "-ar", str(SR), "-ac", "1", "-i", "pipe:0",
         "-af", f"atempo={factor:.4f}", "-f", "f32le", "pipe:1"],
        input=a.astype(np.float32).tobytes(), capture_output=True, check=True)
    return np.frombuffer(p.stdout, dtype=np.float32)


def limit(a: np.ndarray, ceil: float, ms: float = 3.0) -> np.ndarray:
    """Look-ahead peak limiter: |out| <= ceil, gain changes smoothed over ~2*ms.

    The needed gain per sample is min-filtered and then averaged over the same centred
    window, so the smoothed gain never exceeds what any sample needs (no overshoot) and
    words with one loud plosive reach the loudness target without clipping.
    """
    need = np.minimum(1.0, ceil / np.maximum(np.abs(a), 1e-9))
    if need.min() >= 1.0:
        return a
    w = max(1, int(SR * ms / 1000))
    padded = np.pad(need, w, constant_values=1.0)
    g = np.lib.stride_tricks.sliding_window_view(padded, 2 * w + 1).min(axis=1)
    g = np.convolve(np.pad(g, w, mode="edge"), np.ones(2 * w + 1) / (2 * w + 1), mode="valid")
    return a * np.minimum(g, need)


def finish(a: np.ndarray, ref_seconds: float | None) -> tuple[np.ndarray, float]:
    """Trim, slow down further if Slow came out too close to normal, loudness-normalise, pad."""
    a = trim(a)
    if len(a) == 0:
        raise ValueError("silent output")
    speech = len(a) / SR
    if ref_seconds and speech < 1.3 * ref_seconds:
        a = atempo(a, max(speech / (1.4 * ref_seconds), 0.5))
        speech = len(a) / SR
    mean, peak = loudness(a)
    gain = min(TARGET_MEAN_DB - mean, PEAK_CEIL_DB - peak + MAX_LIMIT_DB)
    a = limit(a * (10 ** (gain / 20)), 10 ** (PEAK_CEIL_DB / 20))
    fade = int(SR * 0.005)
    a[:fade] *= np.linspace(0, 1, fade)
    a[-fade:] *= np.linspace(1, 0, fade)
    out = np.concatenate([np.zeros(int(SR * LEAD_IN)), a, np.zeros(int(SR * TAIL))]).astype(np.float32)
    return out, speech


def encode(a: np.ndarray, path: Path) -> None:
    tmp = path.with_suffix(".tmp.mp3")
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error", "-f", "f32le", "-ar", str(SR), "-ac", "1", "-i", "pipe:0",
         "-c:a", "libmp3lame", "-b:a", BITRATE, "-ar", str(SR), "-ac", "1", "-map_metadata", "-1",
         "-write_xing", "1", str(tmp)],
        input=a.tobytes(), check=True)
    os.replace(tmp, path)


def decode(path: Path) -> np.ndarray:
    p = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(path), "-f", "f32le", "-ac", "1", "-ar", str(SR), "pipe:1"],
                       capture_output=True, check=True)
    return np.frombuffer(p.stdout, dtype=np.float32)


def measure(path: Path) -> dict:
    """Quality numbers of an encoded clip: duration, lead-in silence, speech mean dB, peak dBFS."""
    a = decode(path)
    frame = int(SR * 0.005)
    n = len(a) // frame
    rms = np.sqrt(np.mean(a[: n * frame].reshape(n, frame) ** 2, axis=1) + 1e-12)
    on = np.where(20 * np.log10(rms) > -45)[0]
    lead = (on[0] * frame / SR) if len(on) else 0.0
    speech = a[on[0] * frame : (on[-1] + 1) * frame] if len(on) else a
    mean, peak = loudness(speech) if len(speech) else (-120.0, -120.0)
    return dict(duration=round(len(a) / SR, 3), lead_in=round(lead, 3), mean_db=round(mean, 1), peak_db=round(peak, 2))


# ---------------------------------------------------------------- workers

_K = None


def _init_worker(model: str, voices: str, threads: int) -> None:
    global _K
    import onnxruntime as rt
    from kokoro_onnx import Kokoro

    so = rt.SessionOptions()
    so.intra_op_num_threads = threads
    so.inter_op_num_threads = 1
    sess = rt.InferenceSession(model, sess_options=so, providers=["CPUExecutionProvider"])
    _K = Kokoro.from_session(sess, voices)


def _render(group: list[dict], out_root: Path) -> list[dict]:
    """Render one lemma/accent (normal first, then Slow measured against it)."""
    results = []
    ref = None
    for j in group:
        path = out_root / j["slug"] / f"{j['accent']}{j['tag']}.mp3"
        res = dict(j, file=f"{j['slug']}/{j['accent']}{j['tag']}.mp3", key=job_key(j))
        try:
            voice, lang = VOICES[j["accent"]]
            try:
                audio, sr = _K.create(j["phonemes"], voice=voice, speed=j["speed"], lang=lang, is_phonemes=True)
            except Exception as ex:  # phonemes the model rejects -> read the spelling instead
                res["note"] = f"phonemes rejected ({ex}); spelling used"
                res["source"] = "espeak"
                audio, sr = _K.create(j["lemma"], voice=voice, speed=j["speed"], lang=lang)
            assert sr == SR, sr
            a, speech = finish(np.asarray(audio, dtype=np.float32), ref if j["tag"] else None)
            if not j["tag"]:
                ref = speech
            limit = MAX_SECONDS[j["tag"]] * j["words"]
            if speech > limit:
                raise ValueError(f"speech {speech:.2f}s exceeds {limit:.1f}s")
            path.parent.mkdir(parents=True, exist_ok=True)
            encode(a, path)
            res.update(measure(path), speech=round(speech, 3), ok=True)
        except Exception as ex:
            res.update(ok=False, error=f"{type(ex).__name__}: {ex}")
        results.append(res)
    return results


def _render_star(args):
    return _render(*args)


# ---------------------------------------------------------------- main


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dict", required=True, type=Path, help="dict.<lang>.json (static export) or a JSON list of entries")
    ap.add_argument("--pron", type=Path, help="pronunciation data jsonl (lemma, tip, optional ipa_us/ipa_uk)")
    ap.add_argument("--out", required=True, type=Path, help="audio root; clips go to <out>/<version>/")
    ap.add_argument("--version", default="v1")
    ap.add_argument("--model", default=os.environ.get("KOKORO_MODEL", "models/kokoro-v1.0.onnx"))
    ap.add_argument("--voices", default=os.environ.get("KOKORO_VOICES", "models/voices-v1.0.bin"))
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--threads", type=int, default=1, help="onnxruntime threads per worker")
    ap.add_argument("--only", default="", help="comma-separated lemmas to (re)generate")
    ap.add_argument("--force", action="store_true", help="re-render even when inputs are unchanged")
    ap.add_argument("--plan-only", action="store_true", help="print the phoneme plan and exit")
    args = ap.parse_args()

    from kokoro_onnx.config import DEFAULT_VOCAB
    from kokoro_onnx.tokenizer import Tokenizer

    tok = Tokenizer(vocab=DEFAULT_VOCAB)
    entries = load_entries(args.dict)
    pron = load_pron(args.pron)
    overrides = json.loads((HERE / "phoneme_overrides.json").read_text(encoding="utf-8"))
    jobs = plan(entries, pron, overrides, tok.vocab, tok.phonemize)
    if args.plan_only:
        for j in jobs:
            if not j["tag"]:
                print(f"{j['lemma']}\t{j['accent']}\t{j['source']}\t{j['ipa']}\t{j['phonemes']}\t{j['note']}")
        return 0

    root = args.out / args.version
    root.mkdir(parents=True, exist_ok=True)
    mpath = root / "manifest.json"
    old = json.loads(mpath.read_text(encoding="utf-8")) if mpath.exists() else {"entries": {}}
    only = {w.strip() for w in args.only.split(",") if w.strip()}

    groups: dict[tuple[str, str], list[dict]] = {}
    for j in jobs:
        groups.setdefault((j["lemma"], j["accent"]), []).append(j)

    def unchanged(g: list[dict]) -> bool:
        prev = old["entries"].get(g[0]["lemma"], {}).get("files", {})
        for j in g:
            f = prev.get(f"{j['accent']}{j['tag']}")
            if not f or f.get("key") != job_key(j) or not (root / f["path"].split("/", 1)[1]).exists():
                return False
        return True

    todo = [g for k, g in groups.items() if (not only or k[0] in only) and (args.force or only or not unchanged(g))]
    print(f"{len(entries)} lemmas, {len(groups)} lemma/accent groups, {len(todo)} to render", flush=True)

    results: dict[tuple[str, str], dict] = {}
    for lemma, data in old["entries"].items():
        for name, f in data.get("files", {}).items():
            results[(lemma, name)] = f
    failures: list[dict] = []

    def save() -> dict:
        """Write the manifest atomically (also mid-run, so an interrupted run resumes)."""
        manifest = {
            "version": args.version,
            "pipeline": PIPELINE,
            "model": "kokoro-v1.0.onnx (Apache-2.0)",
            "voices": {"us": VOICES["us"][0], "uk": VOICES["uk"][0], "slow_speed": SLOW_SPEED},
            "format": {"codec": "mp3", "bitrate": BITRATE, "sample_rate": SR, "channels": 1, "lead_in": LEAD_IN},
            "entries": {},
            "failures": failures,
        }
        for lemma in sorted(entries, key=str.lower):
            files = {n: results[(lemma, n)] for n in ("us", "uk", "us-slow", "uk-slow") if (lemma, n) in results}
            manifest["entries"][lemma] = {"slug": slug(lemma), "files": files}
        tmp = mpath.with_suffix(".tmp")
        tmp.write_text(json.dumps(manifest, ensure_ascii=False, indent=1), encoding="utf-8")
        os.replace(tmp, mpath)
        return manifest

    t0 = time.time()
    if todo:
        ctx = mp.get_context("spawn")
        with ctx.Pool(args.workers, initializer=_init_worker, initargs=(args.model, args.voices, args.threads)) as pool:
            for n, res in enumerate(pool.imap_unordered(_render_star, [(g, root) for g in todo]), 1):
                for r in res:
                    name = f"{r['accent']}{r['tag']}"
                    if r["ok"]:
                        results[(r["lemma"], name)] = {
                            "path": f"{args.version}/{r['file']}", "sha256": sha256(root / r["file"]),
                            "bytes": (root / r["file"]).stat().st_size, "duration": r["duration"], "speech": r["speech"],
                            "lead_in": r["lead_in"], "mean_db": r["mean_db"], "peak_db": r["peak_db"],
                            "phonemes": r["phonemes"], "source": r["source"], "key": r["key"],
                        }
                    else:
                        results.pop((r["lemma"], name), None)
                        failures.append({k: r[k] for k in ("lemma", "accent", "tag", "phonemes", "source", "error")})
                        print(f"FAIL {r['lemma']} {name}: {r['error']}", file=sys.stderr, flush=True)
                if n % 50 == 0 or n == len(todo):
                    rate = n / (time.time() - t0)
                    print(f"[{n}/{len(todo)}] {rate:.2f} groups/s, eta {(len(todo) - n) / rate:.0f}s, failures {len(failures)}", flush=True)
                if n % 200 == 0:
                    save()

    manifest = save()
    complete = sum(1 for v in manifest["entries"].values() if len(v["files"]) == 4)
    print(f"manifest: {mpath} — {complete}/{len(entries)} lemmas with all 4 clips, {len(failures)} failures", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
