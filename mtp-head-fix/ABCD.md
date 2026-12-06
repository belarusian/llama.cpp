# A/B/C/D — Qwen3.8-Flash-Next build comparison

One page to run the four builds and compare them **objectively** (not by feel).
The runs happen on **Studio**; the test script (`bench/run_bench.py`) sits on
**this machine** and you run it after each build is up.

## The matrix (what each letter IS)

Two axes, crossed:

|            | **MTP build** (b11098, proven MTP path) | **llama.cpp head** (b13001, latest) |
|------------|------------------------------------------|--------------------------------------|
| **original model** (Aug 28 quant) | **A** — the known baseline | **D** |
| **v3.1 model** (Nov 4 re-quant)   | **B** | **C** |

- **A** = original model + MTP build. This is the one you already know
  (your v2 command). It is the reference.
- **B** = v3.1 model + MTP build.
- **C** = v3.1 model + llama.cpp head.
- **D** = original model + llama.cpp head.

Every run uses the **same reasoning config** (low effort + reasoning-preserve +
MTP on) so the only thing that changes between letters is the **model** and/or
the **binary**. That is what makes the comparison apples-to-apples.

## Which script is which (the confusion, resolved)

You asked *"which one is B or C: `qwen38-flash-next-v3.1-reasoning-server.sh`
or `qwen38-flash-next-v3.1-server.sh`?"*

- **`qwen38-flash-next-v3.1-reasoning-server.sh`** is the one in the matrix.
  - **B** = run it plain (`--coding`).
  - **C** = run it with `--master` (points the binary at b13001).
  - It bakes in **low + preserve**, so it matches A's reasoning config.
- **`qwen38-flash-next-v3.1-server.sh`** (the plain v3.1 runner) is **NOT in
  the matrix**. Its `--coding` default is **xhigh + no-preserve** — that is the
  config that over-reasons and loops on hard tasks. It is not apples-to-apples
  with A, so do not use it for this comparison. (It stays for its original
  purpose; it is untouched.)

So: **the reasoning fork is both B and C** (B = default, C = `--master`). The
plain v3.1 runner is neither.

## The commands (run on Studio)

All four use port 8080. **Stop the live server before each run** — only one
llama-server can hold the model in RAM at a time.

```bash
ssh studio
# stop whatever is on 8080 (repeat before each letter):
pkill -f "llama-server.*8080"
```

**A — original model + MTP build (the known baseline):**
```bash
~/model-runner/qwen38-flash-next-v2-server.sh --coding --port 8080 \
  --reasoning-preserve --think-level 1
```

**B — v3.1 model + MTP build:**
```bash
~/model-runner-v3.1/qwen38-flash-next-v3.1-reasoning-server.sh --coding --port 8080
```

**C — v3.1 model + llama.cpp head (b13001):**
```bash
~/model-runner-v3.1/qwen38-flash-next-v3.1-reasoning-server.sh --coding --port 8080 --master
```
> master + MTP against the shared pack is untested (different llama.cpp
> version). If the draft fails to load, add `--no-mtp` and note it.

**D — original model + llama.cpp head (b13001):**
```bash
LLAMA_SERVER=~/llama.cpp/build/bin/llama-server \
  ~/model-runner/qwen38-flash-next-v2-server.sh --coding --port 8080 \
  --reasoning-preserve --think-level 1
```
> `LLAMA_SERVER` overrides the binary the v2 script picks (it normally uses the
> MTP build). Same model + reasoning config as A, only the binary changes.

**Preview any command without launching** (safe — does not touch the live
server). The reasoning fork has `--dry-run`:
```bash
~/model-runner-v3.1/qwen38-flash-next-v3.1-reasoning-server.sh --coding --port 8080 --dry-run
```

## What the test measures (run on THIS machine, after each build is up)

`bench/run_bench.py` hits the server on Studio:8080 with a fixed prompt set and
records, per run:

- **ttft** — time to first token (seconds).
- **t/s** — generation throughput (tokens/second) over the measured span.
- **total** — wall-clock seconds for the full response.
- **n_tokens** — tokens generated.
- **ok** — did it return content (not the 0-content loop)?

It writes one JSON line per run to `bench/results.jsonl` and prints a table.
Run it once per letter, tagging the letter:

```bash
python3 bench/run_bench.py --tag A
python3 bench/run_bench.py --tag B
python3 bench/run_bench.py --tag C
python3 bench/run_bench.py --tag D
```

Then read the comparison:
```bash
python3 bench/run_bench.py --report
```

The `--report` view groups by letter and shows mean ttft / mean t/s / mean
total / ok-rate, so "is it actually faster?" is a number, not a feeling.

## Verified on Studio (2026-12-05, read-only)

- MTP build present: `~/llama.cpp-mtp/build/bin/llama-server` (b11098).
- master build present: `~/llama.cpp/build/bin/llama-server` (b13001).
- v3.1 model dir present: `~/models/unsloth/Qwen3.8-Flash-Next-GGUF-v3.1`.
- reasoning runner deployed: `~/model-runner-v3.1/qwen38-flash-next-v3.1-reasoning-server.sh`.

## Notes

- The v2 script's MTP flags (`-- -md … --spec-type draft-mtp …`) are redundant
  with its built-in MTP; the short form above is enough.
- If a run stalls (the xhigh loop), that is a finding: record `ok=false` and
  move on — the report's ok-rate captures it.
- Nothing here is pushed. The bench plane is local, like every other plane.
