#!/usr/bin/env bash
# Pull the GGUF files into MODEL_DIR. ~40 GiB if you take both quants.
#
# Unlike the 157 GiB DeepSeek checkpoint this is small enough to --local-dir
# without worrying about the copy-vs-symlink behaviour, and llama-server needs
# real paths anyway.
set -euo pipefail
cd "$(dirname "$0")"
[ -f llama_env.sh ] && . ./llama_env.sh || . ./llama_env.example.sh

# huggingface_hub >= 1.0 dropped the [cli] and [hf_transfer] extras (pip only
# warns, so the install silently succeeds without them) and replaced hf_transfer
# with Xet. HF_HUB_ENABLE_HF_TRANSFER is now a no-op deprecation warning;
# HF_XET_HIGH_PERFORMANCE is the switch that still works.
# The --break-system-packages retry is not optional on Ubuntu 24.04, where the
# system Python is PEP 668 "externally managed" and the plain install aborts.
command -v hf >/dev/null \
  || pip install -q -U huggingface_hub \
  || pip install -q -U --break-system-packages huggingface_hub
export HF_XET_HIGH_PERFORMANCE=1

# BOTH_QUANTS=1 to also fetch the one you are not serving, e.g. to measure the
# quantisation delta. Default is just what QUANT selects.
BOTH_QUANTS=${BOTH_QUANTS:-0}

FILES=("$(basename "$MODEL_GGUF")" "$(basename "$DRAFT_GGUF")")
[ "$WITH_MMPROJ" = 1 ] && FILES+=("$(basename "$MMPROJ_GGUF")")
if [ "$BOTH_QUANTS" = 1 ]; then
  FILES+=(muse-glimmer-30B-kquant-17gb.gguf muse-glimmer-30B-kquant-dynamic.gguf)
fi

echo "repo      = $HF_GGUF_REPO"
echo "dest      = $MODEL_DIR"
echo "files     = ${FILES[*]}"
df -h "$MODEL_DIR" | tail -1

# One file per invocation. Passing several positional FILENAMES to `hf download`
# works, but a typo in any one of them aborts the whole batch after the earlier
# files have already transferred; looping makes a retry cheap.
for F in "${FILES[@]}"; do
  echo "--- $F"
  time hf download "$HF_GGUF_REPO" "$F" --local-dir "$MODEL_DIR"
done

echo
echo "downloaded:"
ls -lh "$MODEL_DIR"/*.gguf

# Fail loudly here rather than inside llama-server, which reports a missing
# draft model as a generic load error 20 seconds into startup.
[ -f "$MODEL_GGUF" ] || { echo "!! expected $MODEL_GGUF" >&2; exit 1; }
if [ "$SPEC_MODE" != off ] && [ ! -f "$DRAFT_GGUF" ]; then
  echo "!! SPEC_MODE=$SPEC_MODE but $DRAFT_GGUF is missing" >&2; exit 1
fi
