#!/usr/bin/env bash
# Start llama-server on the local GPU. Foreground; run under tmux/nohup for
# long benches.
#
# This is the PRIMARY serving path for this repo. Not because llama.cpp is the
# best server for the model, but because the column we are comparing against —
# coding-agent-bench's Qwen3.6-27B on an RTX 5090 — was measured on
# llama.cpp with a Q4_K_M GGUF. Changing the inference stack and the model at
# the same time would make the difference unattributable.
#
# The vLLM path is 02b_serve_vllm.sh and is a second, separate column.
set -euo pipefail
cd "$(dirname "$0")"
[ -f llama_env.sh ] && . ./llama_env.sh || . ./llama_env.example.sh

ARGS=(
  -m "$MODEL_GGUF"
  -a "$SERVED_NAME"
  -ngl "$NGL"
  -c "$CTX_TOTAL"
  -np "$N_PARALLEL"
  --host 127.0.0.1 --port "$PORT"
  # Mandatory. Without --jinja the model's chat template is not applied: the
  # multimodal path aborts outright with an unsupported-template error, and the
  # text path silently loses the tool-call and reasoning formatting, which shows
  # up much later as empty tool_calls in 03_smoke.sh.
  --jinja
  --temp "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K"
)

# The perception encoder is off by default: every task in bench/tasks is text,
# and it costs ~1.4-2 GiB that KV wants.
if [ "$WITH_MMPROJ" = 1 ]; then
  ARGS+=(--mmproj "$MMPROJ_GGUF")
else
  ARGS+=(--no-mmproj)
fi

case "$SPEC_MODE" in
  dflash)
    # DFlash proposes a 16-token block per forward pass and the main model
    # verifies the block in parallel. Trained at block size 16, so 15 is the
    # documented maximum draft length; asking for more is not a bigger speedup.
    ARGS+=(-md "$DRAFT_GGUF" -ngld "$NGLD"
           --spec-type "$SPEC_TYPE" --spec-draft-n-max "$SPEC_DRAFT_N_MAX")
    ;;
  off)
    echo "!! speculative decoding disabled — baseline run"
    ;;
  *)
    echo "SPEC_MODE must be dflash|off" >&2; exit 2 ;;
esac

echo "per-slot context: $((CTX_TOTAL / N_PARALLEL)) tokens  (-c $CTX_TOTAL / -np $N_PARALLEL)"
if [ $((CTX_TOTAL / N_PARALLEL)) -lt 131072 ]; then
  echo "   note: below the model's 131,072 window. Long agent loops will be"
  echo "   truncated from the left and llama-server does not warn about it."
fi
echo "$LLAMA_SERVER ${ARGS[*]}"
echo "---"

exec "$LLAMA_SERVER" "${ARGS[@]}"
