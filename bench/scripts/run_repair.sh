#!/usr/bin/env bash
# Repair round: hand the model its own output plus the compiler's complaint.
# This is the signal that actually matters for agent use — an agent always gets
# to see the build output and try again.
#
#   TASKS="go-nethttp-rest" FROM="" TO="-repair1" run_repair.sh
#   TASKS="go-nethttp-rest" FROM="-repair1" TO="-repair2" run_repair.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVING="$(cd "$HERE/../../serving" && pwd)"
[ -f "$SERVING/llama_env.sh" ] && . "$SERVING/llama_env.sh" || . "$SERVING/llama_env.example.sh"

REPO=${BENCH_REPO:-$(cd "$HERE/../.." && pwd)}
# Defaults to the directory run_repeat.sh just wrote, so a repair round operates
# on the attempts that actually failed rather than a stale earlier sweep.
OUT=${OUT:-$BENCH_OUT/repeat-${SAMPLING_PROFILE}-r${REASONING_STRENGTH}}
TASKS=${TASKS:-"go-nethttp-rest scala-http4s-rest"}
FROM=${FROM:-""}       # label suffix of the attempt being repaired
TO=${TO:-"-repair1"}   # label suffix to write

for T in $TASKS; do
  SRC="$OUT/${T}${FROM}"
  DST_LABEL="${T}${TO}"
  echo "##################### repair: $T (${FROM:-attempt1} -> $TO) #####################"

  if [ ! -f "$SRC/raw/answer.md" ]; then
    echo "  skip: no previous attempt at $SRC (run run_repeat.sh first, or set FROM/OUT)"
    continue
  fi

  P=/tmp/repair-$DST_LABEL.md
  {
    cat "$REPO/bench/tasks/$T/PROMPT.md"
    echo; echo "---"; echo
    echo "## Your previous attempt"; echo
    cat "$SRC/raw/answer.md"
    echo; echo "---"; echo
    echo "## It failed to build"; echo
    echo '```'
    sed 's/\x1b\[[0-9;]*m//g' "$SRC/verify.log" | head -60
    echo '```'
    echo
    echo "Fix **every** error, including any that are the same kind of mistake on other lines."
    echo "Output the complete corrected files again, in the same \`### FILE: <path>\` format."
    echo "Output only the files, no commentary."
  } > "$P"

  python3 "$REPO/bench/scripts/run_coding_task.py" \
    --base-url "http://127.0.0.1:$PORT" --model "$SERVED_NAME" \
    --prompt-file "$P" \
    --out-dir "$OUT" --label "$DST_LABEL" \
    --temperature "$TEMP" --top-p "$TOP_P" --top-k "$TOP_K" --max-tokens "$MAX_TOKENS" \
    --reasoning-strength "$REASONING_STRENGTH"

  echo "----- verify $DST_LABEL -----"
  bash "$REPO/bench/tasks/$T/verify.sh" "$OUT/$DST_LABEL/project" \
    > "$OUT/$DST_LABEL/verify.log" 2>&1
  grep -E "^VERDICT" "$OUT/$DST_LABEL/verify.log" || echo "VERDICT build=? test=?"
done

echo "=== REPAIR DONE ==="
