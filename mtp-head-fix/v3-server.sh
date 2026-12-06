# Qwen3.8-Flash-Next runner (v3) - the OFFICIAL llama.cpp build + the
# SELF-CONTAINED MTP draft.
#
# Why this script exists:
#   The v2 runner (qwen38-flash-next-v2-server.sh) is INTACT and untouched.
#   It runs the FORK build (~/llama.cpp-mtp, b11098) with the SHARED MTP draft
#   (mtp-...-shared-Q8_0.gguf, which borrows token_embd from the target).
#   This v3 runner runs the OFFICIAL build (~/llama.cpp, b13001) with the
#   SELF-CONTAINED MTP draft (mtp-...-selfcontained-Q8_0.gguf, which carries
#   its own token_embd.weight). That is the "new server" the human asked for:
#   the official build's qwen4exp.cpp registers token_embd.weight as REQUIRED
#   (no shared fallback), so it needs the self-contained draft to load MTP.
#
#   draft-mtp IS upstream in the official build (common/speculative.cpp +
#   --spec-type draft-mtp + --spec-draft-n-max), so MTP works here without the
#   fork. The fork can be retired once this is validated.
#
# What it uses (defaults; all overridable via env or flags):
#   - binary:    ~/llama.cpp/build/bin/llama-server   (OFFICIAL, b13001)
#   - model:     ~/models/unsloth/Qwen3.8-Flash-Next-GGUF/<quant>/...
#   - MTP draft: ~/models/unsloth/Qwen3.8-Flash-Next-GGUF/MTP/
#                mtp-Qwen3.8-Flash-Next-selfcontained-Q8_0.gguf
#   - mmproj:    ~/models/unsloth/Qwen3.8-Flash-Next-GGUF/mmproj-F16.gguf
#
# Usage:
#   # The new server (official build + self-contained MTP draft):
#   ./qwen38-flash-next-v3-server.sh --coding --port 8080 --reasoning-preserve --think-level 1
#
#   # A different port (so it can run alongside the current server):
#   ./qwen38-flash-next-v3-server.sh --coding --port 8081
#
#   # No MTP (slower, isolates the official build's plain generation):
#   ./qwen38-flash-next-v3-server.sh --coding --port 8080 --no-mtp
#
#   # Force a specific binary (e.g. the fork, to compare):
#   LLAMA_SERVER=~/llama.cpp-mtp/build/bin/llama-server ./qwen38-flash-next-v3-server.sh --coding
#
#   # Force the SHARED draft (only valid under the fork build, not official):
#   ./qwen38-flash-next-v3-server.sh --coding --mtp-pack ~/models/unsloth/Qwen3.8-Flash-Next-GGUF/MTP/mtp-Qwen3.8-Flash-Next-shared-Q8_0.gguf
#
# To go back to the current setup, just run the v2 runner as before:
#   ./qwen38-flash-next-v2-server.sh --coding --port 8080

set -eu

MODEL_DIR="${MODEL_DIR:-$HOME/models/unsloth}"
# v3 default: the OFFICIAL build (b13001). draft-mtp is upstream, so MTP works.
OFFICIAL_SERVER="${OFFICIAL_SERVER:-$HOME/llama.cpp/build/bin/llama-server}"
# The fork build (b11098) - kept as a fallback only if the official binary is
# missing. The fork is the proven MTP path; the official is the new one.
FORK_SERVER="${FORK_SERVER:-$HOME/llama.cpp-mtp/build/bin/llama-server}"
SERVER_IS_FALLBACK=0
if [ -z "${LLAMA_SERVER:-}" ]; then
    if [ -x "$OFFICIAL_SERVER" ]; then
        LLAMA_SERVER="$OFFICIAL_SERVER"
    else
        LLAMA_SERVER="$FORK_SERVER"
        SERVER_IS_FALLBACK=1
    fi
fi
export GGML_METAL_TENSOR_ENABLE=1

PORT=8080
HOST=0.0.0.0
QUANT="UD-IQ4_XS"
MTP_ENABLED=1
SPEC_N_MAX=2
# v3 default: the SELF-CONTAINED + HEAD draft (carries its own token_embd.weight
# AND output.weight). The official build's graph_mtp projects the draft's hidden
# state through model.output (the LM head). A draft that carries only token_embd
# (the INPUT embedding) and no output.weight gets model.output == token_embd, so
# the draft's logits are computed against the wrong matrix whenever the target's
# LM head is UNTIED from its input embedding (this model: output.weight is IQ4_XS,
# token_embd.weight is Q8_0) -> "draft acceptance = 0.00000". bench/inject_output_weight.py
# produces this draft by copying the target's output.weight into the self-contained draft.
MTP_PACK="${MTP_PACK:-$HOME/models/unsloth/Qwen3.8-Flash-Next-GGUF/MTP/mtp-Qwen3.8-Flash-Next-selfcontained-head-Q8_0.gguf}"
EXPLICIT_MTP=0
KV_QUANT=1
API_KEY=""

USE_CASE=""
MODEL_SUBDIR="${MODEL_DIR}/Qwen3.8-Flash-Next-GGUF"

resolve_model() {
    case "$QUANT" in
        UD-IQ1_S)    MODEL="${MODEL_SUBDIR}/UD-IQ1_S/Qwen3.8-Flash-Next-UD-IQ1_S-00001-of-00003.gguf" ;;
        UD-IQ1_M)    MODEL="${MODEL_SUBDIR}/UD-IQ1_M/Qwen3.8-Flash-Next-UD-IQ1_M-00001-of-00003.gguf" ;;
        UD-Q2_K_XL)  MODEL="${MODEL_SUBDIR}/UD-Q2_K_XL/Qwen3.8-Flash-Next-UD-Q2_K_XL-00001-of-00003.gguf" ;;
        UD-IQ3_XXS)  MODEL="${MODEL_SUBDIR}/UD-IQ3_XXS/Qwen3.8-Flash-Next-UD-IQ3_XXS-00001-of-00003.gguf" ;;
        UD-Q3_K_XL)  MODEL="${MODEL_SUBDIR}/UD-Q3_K_XL/Qwen3.8-Flash-Next-UD-Q3_K_XL-00001-of-00003.gguf" ;;
        UD-IQ4_XS)   MODEL="${MODEL_SUBDIR}/UD-IQ4_XS/Qwen3.8-Flash-Next-UD-IQ4_XS-00001-of-00003.gguf" ;;
        UD-Q4_K_XL)  MODEL="${MODEL_SUBDIR}/UD-Q4_K_XL/Qwen3.8-Flash-Next-UD-Q4_K_XL-00001-of-00004.gguf" ;;
        UD-Q5_K_XL)  MODEL="${MODEL_SUBDIR}/UD-Q5_K_XL/Qwen3.8-Flash-Next-UD-Q5_K_XL-00001-of-00006.gguf" ;;
        UD-Q6_K_XL)  MODEL="${MODEL_SUBDIR}/UD-Q6_K_XL/Qwen3.8-Flash-Next-UD-Q6_K_XL-00001-of-00006.gguf" ;;
        Q8_0)        MODEL="${MODEL_SUBDIR}/Q8_0/Qwen3.8-Flash-Next-Q8_0-00001-of-00006.gguf" ;;
        BF16)        MODEL="${MODEL_SUBDIR}/BF16/Qwen3.8-Flash-Next-BF16-00001-of-00008.gguf" ;;
        *)           echo "ERROR: Unknown quant '$QUANT'. Use UD-Q4_K_XL, UD-Q3_K_XL, UD-IQ4_XS, Q8_0, BF16, etc." >&2; exit 1 ;;
    esac
}

resolve_model

MMPROJ="${MODEL_SUBDIR}/mmproj-F16.gguf"

TEMP=1.0
TOP_P=0.95
TOP_K=20
MIN_P=0.0
PRESENCE=0.0
REPEAT=1.0
CTX=262144
ENABLE_THINKING=1
REASONING_BUDGET=-1
REASONING_PRESERVE=0
METRICS=0
THINK_LEVEL=3

while [ $# -gt 0 ]; do
    case "$1" in
        --coding)
            USE_CASE="coding"
            ENABLE_THINKING=1
            THINK_LEVEL=3
            TEMP=1.0
            TOP_P=0.95
            PRESENCE=0.0
            shift ;;
        --agentic)
            USE_CASE="agentic"
            ENABLE_THINKING=0
            THINK_LEVEL=0
            TEMP=0.7
            TOP_P=0.8
            PRESENCE=1.5
            shift ;;
        --no-thinking)          ENABLE_THINKING=0; shift ;;
        --thinking|--think)     ENABLE_THINKING=1; shift ;;
        --think-level|-tl)      THINK_LEVEL="$2"; shift 2 ;;
        --reasoning-budget|-rb) REASONING_BUDGET="$2"; shift 2 ;;
        --reasoning-preserve)   REASONING_PRESERVE=1; shift ;;
        --no-reasoning-preserve) REASONING_PRESERVE=0; shift ;;
        --temp|-t)              TEMP="$2"; shift 2 ;;
        --top-p)                TOP_P="$2"; shift 2 ;;
        --top-k|-k)             TOP_K="$2"; shift 2 ;;
        --min-p)                MIN_P="$2"; shift 2 ;;
        --presence-penalty)     PRESENCE="$2"; shift 2 ;;
        --repeat-penalty)       REPEAT="$2"; shift 2 ;;
        --ctx-size|-c)          CTX="$2"; shift 2 ;;
        --port)                 PORT="$2"; shift 2 ;;
        --host)                 HOST="$2"; shift 2 ;;
        --mmproj-path)          MMPROJ="$2"; shift 2 ;;
        --no-mmproj|--text-only) MMPROJ=""; shift ;;
        --metrics)                METRICS=1; shift ;;
        --no-metrics)             METRICS=0; shift ;;
        --kv-quant)               KV_QUANT=1; shift ;;
        --api-key)                API_KEY="$2"; shift 2 ;;
        --mtp|--enable-mtp)       MTP_ENABLED=1; EXPLICIT_MTP=1; shift ;;
        --no-mtp)               MTP_ENABLED=0; shift ;;
        --mtp-pack)             MTP_PACK="$2"; shift 2 ;;
        --spec-n-max|-sn)       SPEC_N_MAX="$2"; shift 2 ;;
        --quant|-q)             QUANT="$2"; resolve_model; shift 2 ;;
        --) shift; CUSTOM_EXTRA="$*"; break ;;
        *) echo "Unknown arg: $1"; exit 1 ;;
    esac
done

if [ -z "$USE_CASE" ]; then
    USE_CASE="coding"
    ENABLE_THINKING=1
    THINK_LEVEL=3
    TEMP=1.0
    TOP_P=0.95
    PRESENCE=0.0
fi

MTP_NOTE=""
if [ "$MTP_ENABLED" -eq 1 ]; then
    if [ ! -f "$MTP_PACK" ]; then
        echo "WARNING: MTP draft pack not found: $MTP_PACK" >&2
        echo "         the self-contained draft is produced by bench/inject_token_embd.py" >&2
        echo "         (copies token_embd.weight out of the main model into the shared draft);" >&2
        echo "         the head-carrying draft (the default) is produced by bench/inject_output_weight.py" >&2
        echo "         (copies output.weight out of the main model into the self-contained draft)." >&2
        MTP_ENABLED=0
        MTP_NOTE="(draft pack missing)"
    fi
fi

BASE="-m $MODEL --jinja -np 1 -fa on -ngl 99 -c $CTX --load-mode mmap --fit off --top-k $TOP_K --top-p $TOP_P --min-p $MIN_P --temp $TEMP --presence-penalty $PRESENCE --repeat-penalty $REPEAT --host $HOST --port $PORT"
EXTRA="$BASE"

if [ -n "${MMPROJ}" ]; then
    EXTRA+=" --mmproj $MMPROJ --image-min-tokens 1024"
fi

if [ "$KV_QUANT" -eq 1 ]; then
    EXTRA+=" -ctk q8_0 -ctv q8_0"
fi

if [ "$ENABLE_THINKING" -eq 0 ]; then
    EXTRA+=" --reasoning off"
elif [ "$THINK_LEVEL" -eq 1 ]; then
    EXTRA+=" --reasoning on --chat-template-kwargs {\"reasoning_effort\":\"low\"}"
elif [ "$THINK_LEVEL" -eq 2 ]; then
    EXTRA+=" --reasoning on --chat-template-kwargs {\"reasoning_effort\":\"medium\"}"
elif [ "$THINK_LEVEL" -eq 3 ]; then
    EXTRA+=" --reasoning on --chat-template-kwargs {\"reasoning_effort\":\"xhigh\"}"
fi

EXTRA+=" --reasoning-budget $REASONING_BUDGET"

if [ "$REASONING_PRESERVE" -eq 1 ]; then
    EXTRA+=" --reasoning-preserve"
fi

if [ "$METRICS" -eq 1 ]; then
    EXTRA+=" --metrics"
fi

if [ -n "$API_KEY" ]; then
    EXTRA+=" --api-key $API_KEY"
fi

if [ "$MTP_ENABLED" -eq 1 ]; then
    EXTRA+=" --spec-type draft-mtp --spec-draft-n-max $SPEC_N_MAX --spec-draft-model $MTP_PACK"
fi

[ -n "${CUSTOM_EXTRA:-}" ] && EXTRA+=" $CUSTOM_EXTRA"

echo "=== Qwen3.8-Flash-Next Atomic Runner (v3 - official build + self-contained MTP) ==="
echo "use-case: $USE_CASE"
echo "model:    $MODEL"
echo "quant:    $QUANT"
echo "binary:   $LLAMA_SERVER$( [ "$SERVER_IS_FALLBACK" -eq 1 ] && echo "  (FALLBACK: official build missing, using fork)" )"
echo "mmproj:   ${MMPROJ:-none}"
echo "port:     $PORT"
echo "temp:     $TEMP  top_p: $TOP_P  top_k: $TOP_K"
echo "think:    $(if [ $ENABLE_THINKING -eq 1 ]; then echo ON; else echo OFF; fi) (level: $THINK_LEVEL)"
echo "budget:   $REASONING_BUDGET tokens"
echo "preserve: $(if [ $REASONING_PRESERVE -eq 1 ]; then echo ON; else echo OFF; fi)"
echo "metrics:  $(if [ $METRICS -eq 1 ]; then echo ON; else echo OFF; fi)"
echo "kv-quant: $(if [ $KV_QUANT -eq 1 ]; then echo 'q8_0'; else echo OFF; fi)"
echo "auth:     $(if [ -n "$API_KEY" ]; then echo ON; else echo OFF; fi)"
echo "mtp:      $(if [ $MTP_ENABLED -eq 1 ]; then echo "ON (n_max=$SPEC_N_MAX, pack=$(basename "$MTP_PACK"))"; else echo "OFF $MTP_NOTE"; fi)"

if [ -n "${MMPROJ}" ] && [ "${MMPROJ}" != "" ]; then
    VISION_STR="ON (image-min-tokens 1024)"
else
    VISION_STR="OFF"
fi
echo "vision:   $VISION_STR"
echo "presence: $PRESENCE  repeat: $REPEAT"
echo "loading:  mmap + fit off (n-gram table stays on SSD)"
echo ""
[ ! -f "$MODEL" ] && echo "WARNING: Model file not found at $MODEL" >&2
echo "Config: $EXTRA"
echo ""

exec "$LLAMA_SERVER" $EXTRA
