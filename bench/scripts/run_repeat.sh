#!/usr/bin/env bash
# Repeat every task N times against an already-running llama-server.
#
# One sample per task cannot separate "this quant is worse" from "temperature 0.6
# rolled badly". Anything reported as a pass rate needs this.
set -uo pipefail

# Sampling: source serving/llama_env.sh so SAMPLING_PROFILE decides, rather than
# hardcoding one profile here. card = 1.0/0.95/64 (model card), cab =
# 0.6/0.95/20 (what the Qwen3.6-27B and DeepSeek-V4-Flash columns used).
# Report both or neither — see README "計測の作法".
HERE="$(cd "$(dirname "$0")" && pwd)"
SERVING="$(cd "$HERE/../../serving" && pwd)"
[ -f "$SERVING/llama_env.sh" ] && . "$SERVING/llama_env.sh" || . "$SERVING/llama_env.example.sh"

REPO=${BENCH_REPO:-$(cd "$HERE/../.." && pwd)}
OUT=${OUT:-$BENCH_OUT/repeat-${SAMPLING_PROFILE}-r${REASONING_STRENGTH}}
N=${N:-5}
TASKS=${TASKS:-"rust-axum-rest go-nethttp-rest python-fastapi-rest scala-http4s-rest"}

mkdir -p "$OUT"
# The output directory carries the profile and strength because the same task
# run at two settings is two different measurements. Writing both into one
# directory silently overwrites the first and the pass@1 table is then a mix.
echo "profile=$SAMPLING_PROFILE temp=$TEMP top_p=$TOP_P top_k=$TOP_K reasoning=$REASONING_STRENGTH n=$N"
echo "out=$OUT"
for T in $TASKS; do
  for i in $(seq 1 "$N"); do
    L="${T}-run${i}"
    echo "##################### $L #####################"
    python3 "$REPO/bench/scripts/run_coding_task.py" \
      --base-url "http://127.0.0.1:$PORT" --model "$SERVED_NAME" \
      --prompt-file "$REPO/bench/tasks/$T/PROMPT.md" \
      --out-dir "$OUT" --label "$L" \
      --temperature "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" --max-tokens "$MAX_TOKENS" \
      --reasoning-strength "$REASONING_STRENGTH" \
      > "$OUT/$L.gen.log" 2>&1
    bash "$REPO/bench/tasks/$T/verify.sh" "$OUT/$L/project" > "$OUT/$L/verify.log" 2>&1
    echo "$L $(grep -hE '^VERDICT' "$OUT/$L/verify.log" 2>/dev/null || echo 'VERDICT build=? test=?')"
  done
done

echo "=== REPEAT DONE ==="
echo "profile=$SAMPLING_PROFILE reasoning=$REASONING_STRENGTH"
for T in $TASKS; do
  P=0
  for i in $(seq 1 "$N"); do
    grep -q "VERDICT build=pass test=pass" "$OUT/${T}-run${i}/verify.log" 2>/dev/null && P=$((P+1))
  done
  # Median completion tokens alongside pass@1. Reasoning strength buys accuracy
  # with tokens, and a pass rate quoted without the token cost hides the whole
  # trade — the same mistake as comparing a thinking model against a
  # non-thinking one on pass@1 alone.
  MED=$(python3 - "$OUT" "$T" "$N" <<'PY'
import json, os, statistics, sys
out, task, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
vals = []
for i in range(1, n + 1):
    p = os.path.join(out, f"{task}-run{i}", "metrics.json")
    try:
        v = json.load(open(p)).get("completion_tokens")
        if v: vals.append(v)
    except OSError:
        pass
print(int(statistics.median(vals)) if vals else "-")
PY
)
  printf "%-24s pass@1: %d/%d   median completion tokens: %s\n" "$T" "$P" "$N" "$MED"
done
