#!/usr/bin/env bash
# Find how much context actually fits on this card, by restarting the server at
# each setting.
#
# The model's window is 131,072 tokens. Whether you can SERVE that is a
# different question: weights are ~20 GiB (dynamic) or ~17 GiB (17gb), the
# DFlash drafter adds ~2 GiB, and the rest of the card has to cover KV,
# activations and CUDA graphs.
#
# THE TRAP THIS SWEEP EXISTS TO CATCH: in llama.cpp, -c is the TOTAL KV budget
# shared across -np slots. Per-request context is -c / -np. The upstream example
# is `-c 524288 -np 4`, which is 131,072 each — not a 512K window. Sweeping -c
# while leaving -np at 4 therefore measures quarters, and the numbers look
# four times worse than they are. This script sweeps and reports BOTH.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/../../serving" && pwd)"
[ -f "$HERE/llama_env.sh" ] && . "$HERE/llama_env.sh" || . "$HERE/llama_env.example.sh"

OUT=${OUT:-$BENCH_OUT/ctx_sweep}
# Expressed as PER-SLOT context; the script multiplies by N_PARALLEL itself, so
# the rows mean what they say.
PER_SLOT=${PER_SLOT:-"16384 32768 65536 131072"}
mkdir -p "$OUT"

# This sweep works by exporting CTX_TOTAL per iteration, so llama_env.sh MUST
# declare it as ${CTX_TOTAL:-...}. A bare `export CTX_TOTAL=N` there overrides
# the sweep on every iteration and every row comes back identical — it reads as
# a real (flat) result rather than a broken run. Inherited check, from a real
# failure in deepseek-v4-flash-bench.
_probe=$(CTX_TOTAL=999999 bash -c ". '$HERE/llama_env.sh' 2>/dev/null || . '$HERE/llama_env.example.sh'; echo \$CTX_TOTAL")
if [ "$_probe" != "999999" ]; then
  echo "ERROR: llama_env.sh pins CTX_TOTAL unconditionally (got '$_probe')." >&2
  echo "       Change it to: export CTX_TOTAL=\${CTX_TOTAL:-<value>}" >&2
  exit 2
fi

echo "n_parallel=$N_PARALLEL quant=$QUANT spec=$SPEC_MODE mmproj=$WITH_MMPROJ"
printf '%-12s %-12s %-8s %s\n' "per_slot" "ctx_total" "boot" "vram_used_mib"
echo "per_slot,ctx_total,boot,vram_mib" > "$OUT/summary.csv"

for S in $PER_SLOT; do
  TOTAL=$((S * N_PARALLEL))
  LOG="$OUT/ctx-$S.log"
  CTX_TOTAL=$TOTAL "$HERE/02_serve_llamacpp.sh" > "$LOG" 2>&1 &
  PID=$!

  BOOT=fail
  for _ in $(seq 1 120); do
    sleep 5
    kill -0 $PID 2>/dev/null || break
    if curl -sf "http://127.0.0.1:$PORT/v1/models" >/dev/null 2>&1; then BOOT=ok; break; fi
  done

  VRAM=""
  if [ "$BOOT" = ok ]; then
    # awk, not `paste | bc` — bc is absent from many of these images and the
    # failure is silent, leaving the column blank.
    VRAM=$(nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits | awk '{s+=$1} END {print s+0}')
  fi

  printf '%-12s %-12s %-8s %s\n' "$S" "$TOTAL" "$BOOT" "${VRAM:--}"
  echo "$S,$TOTAL,$BOOT,${VRAM:-}" >> "$OUT/summary.csv"

  kill $PID 2>/dev/null; wait $PID 2>/dev/null
  sleep 15   # let VRAM actually drain before the next boot
done

echo
echo "summary: $OUT/summary.csv"
echo
echo "Pin the largest per-slot value that booted, as CTX_TOTAL = per_slot * N_PARALLEL"
echo "in serving/llama_env.sh, and put the PER-SLOT number (not CTX_TOTAL) into"
echo "opencode/opencode.json as limit.context. Those two are different numbers and"
echo "putting CTX_TOTAL in OpenCode makes it send requests the server will truncate."
