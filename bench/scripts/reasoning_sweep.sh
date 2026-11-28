#!/usr/bin/env bash
# Sweep reasoning strength across the coding tasks. NEW AXIS — this one does not
# exist in coding-agent-bench or deepseek-v4-flash-bench.
#
# WHY IT EXISTS
#
# The M4 report in deepseek-v4-flash-bench ends on an unresolved caveat: every
# DeepSeek generation came back with reasoning_chars = 0, while the Qwen3.6-27B
# column it was compared against spent roughly 80% of its output on thinking.
# The two models were therefore never compared at equal effort, and the
# conclusion ("284B does not decisively beat 27B") carries that asterisk.
# DeepSeek's three modes could not be reached at all: the checkpoint ships no
# chat template, so there was nothing for the usual toggle to attach to.
#
# Muse Glimmer does not have that problem. Effort is a line in the system
# prompt, so it is trivially settable, and it is a four-point scale rather than
# on/off. That makes two things possible here that were not possible there:
#
#   1. A quality-vs-tokens curve instead of a single point.
#   2. A TOKEN-BUDGET-MATCHED comparison. DeepSeek spent 846-2,326 completion
#      tokens per task with zero reasoning. Find the strength whose median
#      completion tokens land in that band and compare THAT row against
#      DeepSeek, rather than comparing whatever default each model happens to
#      ship with.
#
# The second is the honest comparison and the reason to run this before writing
# any report that puts the three models in one table.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SERVING="$(cd "$HERE/../../serving" && pwd)"
[ -f "$SERVING/llama_env.sh" ] && . "$SERVING/llama_env.sh" || . "$SERVING/llama_env.example.sh"

REPO=${BENCH_REPO:-$(cd "$HERE/../.." && pwd)}
STRENGTHS=${STRENGTHS:-"low medium high xhigh"}
# Fewer tasks than run_repeat.sh by default: this is n x |strengths| runs and
# four strengths over four tasks at n=5 is 80 generations.
TASKS=${TASKS:-"rust-axum-rest go-nethttp-rest"}
N=${N:-5}

echo "strengths='$STRENGTHS' tasks='$TASKS' n=$N profile=$SAMPLING_PROFILE"
echo

for S in $STRENGTHS; do
  echo "############################################################"
  echo "# reasoning strength: $S"
  echo "############################################################"
  REASONING_STRENGTH=$S TASKS="$TASKS" N="$N" bash "$HERE/run_repeat.sh"
  echo
done

echo "=== REASONING SWEEP DONE ==="
echo
# One table, so the trade is visible in a single glance rather than by paging
# back through four separate run_repeat summaries.
python3 - "$BENCH_OUT" "$SAMPLING_PROFILE" "$STRENGTHS" "$TASKS" "$N" <<'PY'
import json, os, statistics, sys
out_root, profile, strengths, tasks, n = sys.argv[1], sys.argv[2], sys.argv[3].split(), sys.argv[4].split(), int(sys.argv[5])
print(f"{'task':<24} {'strength':<10} {'pass@1':>8} {'median tokens':>15}")
for task in tasks:
    for s in strengths:
        d = os.path.join(out_root, f"repeat-{profile}-r{s}")
        p, toks = 0, []
        for i in range(1, n + 1):
            run = os.path.join(d, f"{task}-run{i}")
            try:
                if "VERDICT build=pass test=pass" in open(os.path.join(run, "verify.log")).read():
                    p += 1
            except OSError:
                pass
            try:
                v = json.load(open(os.path.join(run, "metrics.json"))).get("completion_tokens")
                if v: toks.append(v)
            except OSError:
                pass
        med = int(statistics.median(toks)) if toks else "-"
        print(f"{task:<24} {s:<10} {p:>6}/{n} {str(med):>15}")
    print()
print("DeepSeek-V4-Flash spent 846-2,326 completion tokens per task at reasoning_chars=0.")
print("The row closest to that band is the token-budget-matched comparison.")
PY
