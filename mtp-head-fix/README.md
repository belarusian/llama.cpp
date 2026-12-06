# MTP Head Fix: Qwen3.8-Flash-Next Self-Contained Draft

## The Problem

The official llama.cpp build (b13001) with `--spec-type draft-mtp` showed
**0.00000 draft acceptance** (0 accepted / 3520 generated) on the
Qwen3.8-Flash-Next model, halving throughput from ~42 t/s to ~21 t/s.

## Root Cause

The self-contained MTP draft (`mtp-Qwen3.8-Flash-Next-selfcontained-Q8_0.gguf`)
carries `token_embd.weight` (the input embedding) but **no `output.weight`**
(the LM head). The official build's `graph_mtp` ends with:

```cpp
res->t_logits = build_lora_mm(model.output, cur);
```

When `model.output` is null (the draft has no `output.weight`), it falls back
to `create_tensor(TOKEN_EMBD, weight, DUPLICATED)` — the **input embedding**.
But the target's LM head is **untied** from its input embedding:

- `output.weight`: IQ4_XS (type=14)
- `token_embd.weight`: Q8_0 (type=8)

So the draft's logits are computed against the **wrong matrix** → garbage →
the target rejects **every** draft token → a perfect `0.00000`.

The fork (b11098) sidesteps this by borrowing the target's `output.weight` at
runtime (`qwen4exp_shared_model(..., "output.weight")`). The official build
(b13001) has no such borrow path — the draft must carry its own head.

## The Fix

`inject_output_weight.py` performs memory-safe byte surgery on the GGUF file:
it copies the target's `output.weight` tensor into the self-contained draft so
`model.output` is non-null and correct.

```bash
python3 inject_output_weight.py \
  --draft mtp-Qwen3.8-Flash-Next-selfcontained-Q8_0.gguf \
  --target Qwen3.8-Flash-Next-UD-IQ4_XS-00002-of-00003.gguf \
  --output mtp-Qwen3.8-Flash-Next-selfcontained-head-Q8_0.gguf
```

The resulting draft (3.7 GB) carries both `token_embd.weight` and
`output.weight` (34 tensors total).

## Results

| Config | t/s | draft_n | draft_n_accepted | acceptance |
|--------|-----|---------|-----------------|------------|
| MTP OFF (baseline) | ~42 | — | — | — |
| MTP ON, headless draft (broken) | 21.2 | 3520 | 0 | 0.00000 |
| **MTP ON, head-carrying draft (fixed)** | **59.4** | **99** | **77** | **0.778** |

The fix not only restores MTP acceptance — it **exceeds** the no-MTP baseline
by ~40%, because speculative decoding with a healthy draft is faster than
autoregressive generation.

## Files

- `inject_output_weight.py` — the fix tool (byte surgery on GGUF)
- `inject_token_embd.py` — the earlier tool (adds token_embd to the draft)
- `bench-results.jsonl` — the E-tag bench results (fixed server)
- `ABCD.md` — the A/B/C/D build comparison matrix
- `v3-server.sh` — the server launch script (default MTP_PACK = head draft)

## Server Launch

```bash
llama-server \
  -m Qwen3.8-Flash-Next-UD-IQ4_XS-00001-of-00003.gguf \
  --jinja -np 1 -fa on -ngl 99 -c 262144 \
  --load-mode mmap --fit off \
  --top-k 20 --top-p 0.95 --min-p 0.0 --temp 1.0 \
  --presence-penalty 0.0 --repeat-penalty 1.0 \
  --host 0.0.0.0 --port 8080 \
  --mmproj mmproj-F16.gguf --image-min-tokens 1024 \
  -ctk q8_0 -ctv q8_0 \
  --reasoning on \
  --chat-template-kwargs '{"reasoning_effort":"low"}' \
  --reasoning-budget -1 --reasoning-preserve \
  --spec-type draft-mtp \
  --spec-draft-n-max 2 \
  --spec-draft-model mtp-Qwen3.8-Flash-Next-selfcontained-head-Q8_0.gguf
```

## Verification

The fix was verified on a live server (Studio, macOS, Apple Silicon):

```json
{
  "predicted_per_second": 59.39,
  "draft_n": 99,
  "draft_n_accepted": 77
}
```

Acceptance rate: 77/99 = **0.778** (healthy; the broken draft was 0.00000).
Throughput: **59.4 t/s** (up from 21.2 t/s broken, ~42 t/s no-MTP baseline).

---
*Dec 6, 2026 — verified on the plane, not assumed.*
