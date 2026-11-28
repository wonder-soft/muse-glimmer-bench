#!/usr/bin/env bash
# Full sweep against an already-running server. Assumes serving/03_smoke.sh passed.
#
# Order matters. Establish that the drafter works BEFORE spending hours on
# coding tasks, otherwise every throughput number is measured on a crippled
# server and has to be thrown away. Inherited from deepseek-v4-flash-bench,
# where exactly that happened.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SERVING="$(cd "$HERE/../../serving" && pwd)"
[ -f "$SERVING/llama_env.sh" ] && . "$SERVING/llama_env.sh" || . "$SERVING/llama_env.example.sh"
mkdir -p "$BENCH_OUT"

echo "############ 0/4 conditions ############"
echo "quant=$QUANT spec=$SPEC_MODE mmproj=$WITH_MMPROJ"
echo "ctx_total=$CTX_TOTAL n_parallel=$N_PARALLEL per_slot=$((CTX_TOTAL / N_PARALLEL))"
echo "profile=$SAMPLING_PROFILE temp=$TEMP top_p=$TOP_P top_k=$TOP_K"
echo "reasoning=$REASONING_STRENGTH"
"$LLAMA_SERVER" --version 2>&1 | head -2
echo
echo ">> Copy this block into the report. A number without its conditions is not reproducible."
echo

echo "############ 1/4 speculative decoding ############"
python3 "$HERE/spec_decode_accept.py" \
  --base-url "http://127.0.0.1:$PORT" --model "$SERVED_NAME" \
  --label "${SPEC_MODE}${SPEC_DRAFT_N_MAX}" \
  --temperature "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" \
  --out "$BENCH_OUT/spec-${SPEC_MODE}${SPEC_DRAFT_N_MAX}.json"
echo
echo ">> Compare this against a SPEC_MODE=off run before trusting anything below."
echo

echo "############ 2/4 throughput ############"
python3 "$HERE/bench_throughput.py" \
  --base-url "http://127.0.0.1:$PORT" --model "$SERVED_NAME" \
  --slots "$N_PARALLEL" --concurrency "1,2,4" \
  --temperature "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" \
  --out "$BENCH_OUT/throughput.json"

echo "############ 3/4 tool call fidelity ############"
python3 "$HERE/tool_call_fidelity.py" \
  --base-url "http://127.0.0.1:$PORT" --model "$SERVED_NAME" \
  --temperature "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" \
  --reasoning-strength "$REASONING_STRENGTH" \
  --out "$BENCH_OUT/tool_call-r${REASONING_STRENGTH}.json" 2>&1 | tail -30

echo "############ 4/4 coding tasks (n=${N:-5}) ############"
N=${N:-5} bash "$HERE/run_repeat.sh"

echo
echo "=== DONE. results in $BENCH_OUT ==="
echo
echo "Not covered by this script, and both are needed before the comparison report:"
echo "  bash $HERE/reasoning_sweep.sh    the quality-vs-tokens curve and the"
echo "                                   token-budget-matched row vs DeepSeek"
echo "  SAMPLING_PROFILE=cab             the second sampling profile. Reporting"
echo "                                   only 'card' flatters this model."
echo "  python3 $HERE/agent_loop.py      the agent completion axis (see docs/RESUMING.md)"
echo
echo "Write these up under docs/reports/ with the full 0/4 conditions block."
