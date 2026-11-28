#!/usr/bin/env bash
# SECONDARY path: serve the safetensors checkpoint with vLLM.
#
# Use this to answer "how fast can this model actually go", not to fill the
# comparison table — those numbers belong to 02_serve_llamacpp.sh, whose stack
# matches the reference Qwen3.6-27B measurement.
#
# Two reasons to run it anyway:
#   1. deepseek-v4-flash-bench's numbers are all vLLM. A vLLM Glimmer column is
#      the only stack-matched comparison against DeepSeek-V4-Flash.
#   2. The tool-call and reasoning parsers only exist on this path, so it is
#      where you find out what the model's raw output format actually is.
set -euo pipefail
cd "$(dirname "$0")"
[ -f llama_env.sh ] && . ./llama_env.sh || . ./llama_env.example.sh

ARGS=(
  --model "${VLLM_MODEL:-$HF_BASE_REPO}"
  --served-model-name "$SERVED_NAME"
  --max-model-len "$VLLM_MAX_MODEL_LEN"
  --gpu-memory-utilization "${GPU_MEM_UTIL:-0.92}"
  --host 127.0.0.1 --port "$PORT"
  # The upstream recipe passes this; without it vLLM does not pick up the
  # model's own sampling defaults and you silently serve vLLM's.
  --generation-config auto
)

# This model emits an XML-style output format, not JSON. Both parsers are
# required and they must be used together — the reasoning parser additionally
# needs skip_special_tokens=False on the request, which the bench scripts set
# when BASE_URL points at vLLM.
[ -n "${VLLM_TOOL_PARSER:-}" ] && ARGS+=(--enable-auto-tool-choice --tool-call-parser "$VLLM_TOOL_PARSER")
[ -n "${VLLM_REASONING_PARSER:-}" ] && ARGS+=(--reasoning-parser "$VLLM_REASONING_PARSER")

# BF16 is 59.58 GB, FP8 32.78 GB, NVFP4 25.42 GB (Blackwell only). On one
# 32 GB card only FP8 or NVFP4 fit, and neither is the same weights as the
# GGUF column — say which one a report used.
echo "vllm serve ${ARGS[*]}"
echo "---"
exec vllm serve "${ARGS[@]}"
