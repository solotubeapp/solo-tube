# Word pronunciation clips (Kokoro)

Pre-generates the US / UK / Slow clips played on the tap-word sheet. Offline, open source,
no runtime API: [Kokoro-82M v1.0](https://huggingface.co/hexgrad/Kokoro-82M) (Apache-2.0)
through [kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx) (MIT).

| clip | voice | speed |
|---|---|---|
| `us.mp3` | `af_heart` | 1.0 |
| `uk.mp3` | `bf_emma` | 1.0 |
| `us-slow.mp3` / `uk-slow.mp3` | same | 0.7 (stretched further if it came out < 1.3x the normal clip) |

Every clip: silence trimmed, loudness normalised (speech RMS -18 dB; a look-ahead limiter keeps sample peaks <= -2 dBFS, ~-1 dBFS after MP3),
90 ms of silence before the word (iOS / Bluetooth swallow the first milliseconds), 150 ms after,
5 ms fades, mono 24 kHz MP3 at 40 kbps (~4-9 KB per clip).

## What is spoken

Kokoro is driven with phonemes, not spelling, so the clip says what the card's IPA shows:

1. `phoneme_overrides.json` — hand-checked Kokoro phonemes per lemma/accent (empty today),
2. else the dictionary IPA, corrected by `ipa_us`/`ipa_uk` in `backend/data/pron_tips/<lang>.jsonl`,
   converted by `ipa.py` to Kokoro's espeak-style set (stress before the vowel, `ɾ` flap in US,
   en-gb `a`/`iə`, syllabic `n`/`l` as `ən`/`əl`, ...),
3. else (IPA that cannot be converted) espeak-ng's reading of the spelling.

espeak alone is wrong for some words (UK BATH vowel in *ask*, *Laplace*, *live* as a verb,
abbreviations); the dictionary IPA alone was sometimes written for an inflected form (*think*
-> /ˈθɪŋkɪŋ/). The IPA corrections in the tips file came from comparing both and reviewing every
disagreement by hand.

## Run

```sh
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
mkdir -p models && cd models
curl -LO https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.onnx
curl -LO https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin
sha256sum -c ../models.sha256 && cd ..
.venv/bin/python generate.py --dict <dict.vi.json> --pron ../../backend/data/pron_tips/vi.jsonl \
    --out out/audio --workers 4            # --only "word,other" to redo some, --plan-only to inspect
.venv/bin/python check.py out/audio/v1/manifest.json   # quality report
```

`--dict` takes a `stctl export-static` `dict.<lang>.json`. Output: `out/audio/v1/<slug>/{us,uk,us-slow,uk-slow}.mp3`
and `out/audio/v1/manifest.json` (lemma -> slug, files with sha256, bytes, duration, speech
length, lead-in, loudness, phonemes, phoneme source; plus `failures`). Slugs are the lower-cased
lemma (`i am` -> `i-am`); lemmas with capitals get a short hash suffix so `Pixel` and `pixel`
never collide. Runs are incremental (a clip is re-rendered only when its phonemes, voice, speed
or `PIPELINE` version change) and exit non-zero when any clip failed.

Upload `out/audio/v1/` to the bucket, then `stctl import-pronunciation` (see backend/README.md).
For a new render that changes existing clips use `--version v2` so CDN caches never serve old audio.

For the static web preview (no database), `preview_dict.py` applies the same tips, IPA and
meaning corrections and audio URLs to an exported `dict.<lang>.json` (it can be re-run on its own
output, e.g. `deploy/web-preview/data/dict.vi.json` after editing the tips file):

```sh
python3 preview_dict.py --dict <dict.vi.json> --tips ../../backend/data/pron_tips/vi.jsonl \
    --manifest out/audio/v1/manifest.json --base-url data/audio --out <web>/data/dict.vi.json
```
