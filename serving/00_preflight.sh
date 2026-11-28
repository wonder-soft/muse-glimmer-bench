#!/usr/bin/env bash
# Verify the box can hold this model before spending the download.
# Every check corresponds to a way this run is known to fail.
set -uo pipefail
cd "$(dirname "$0")"
[ -f llama_env.sh ] && . ./llama_env.sh || . ./llama_env.example.sh

FAIL=0
ok()   { printf '  \033[32mOK\033[0m   %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m %s\n' "$1"; FAIL=1; }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$1"; }

# VRAM the chosen build needs, from the model card's own table:
#   17gb    : ~17 text / ~19 +vision / ~20 +vision+drafter
#   dynamic : ~20 text / ~22 +vision / ~23 +vision+drafter
case "$QUANT" in
  dynamic) NEED_GIB=20; [ "$SPEC_MODE" != off ] && NEED_GIB=22; [ "$WITH_MMPROJ" = 1 ] && NEED_GIB=23 ;;
  *)       NEED_GIB=17; [ "$SPEC_MODE" != off ] && NEED_GIB=19; [ "$WITH_MMPROJ" = 1 ] && NEED_GIB=20 ;;
esac

echo "== GPU =="
if ! command -v nvidia-smi >/dev/null; then
  bad "nvidia-smi not found"
else
  nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader | sed 's/^/  /'
  # Single largest card, not the aggregate. This model is meant to run on one
  # GPU and the whole point of the comparison is that it does; summing two
  # cards would let a config pass preflight and then OOM.
  MAX_MIB=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | sort -n | tail -1)
  MAX_GIB=$((MAX_MIB / 1024))
  [ "$MAX_GIB" -ge "$NEED_GIB" ] \
    && ok "largest GPU ${MAX_GIB} GiB, need ~${NEED_GIB} GiB for QUANT=$QUANT (spec=$SPEC_MODE mmproj=$WITH_MMPROJ)" \
    || bad "largest GPU ${MAX_GIB} GiB but QUANT=$QUANT needs ~${NEED_GIB} GiB. Use QUANT=17gb or SPEC_MODE=off."

  # KV also has to fit, and it is not small at 128K. Rough guide only — the
  # real answer comes from bench/scripts/ctx_vram_sweep.sh.
  HEADROOM=$((MAX_GIB - NEED_GIB))
  [ "$HEADROOM" -ge 6 ] && ok "~${HEADROOM} GiB left for KV/activations" \
                        || warn "~${HEADROOM} GiB left for KV. CTX_TOTAL=$CTX_TOTAL over $N_PARALLEL slots may not fit — run ctx_vram_sweep.sh."
fi

echo "== llama.cpp =="
if [ ! -x "$LLAMA_SERVER" ]; then
  bad "llama-server not found at $LLAMA_SERVER (set LLAMA_SERVER / LLAMA_CPP_DIR)"
else
  ok "llama-server: $LLAMA_SERVER"
  # Support for this model merged 2026-08-10 in b10353. An older build will
  # load the GGUF and then either abort on the template or emit garbage, and
  # neither failure names the version as the cause.
  VER=$("$LLAMA_SERVER" --version 2>&1 | head -3)
  echo "$VER" | sed 's/^/    /'
  BUILD=$(echo "$VER" | grep -oE 'build: *[0-9]+' | grep -oE '[0-9]+' | head -1)
  if [ -z "$BUILD" ]; then
    warn "could not parse the build number — confirm it is >= b$LLAMA_MIN_BUILD by hand"
  elif [ "$BUILD" -ge "$LLAMA_MIN_BUILD" ]; then
    ok "build $BUILD >= $LLAMA_MIN_BUILD"
  else
    bad "build $BUILD < $LLAMA_MIN_BUILD — Muse Glimmer support merged in b$LLAMA_MIN_BUILD"
  fi
fi

echo "== disk =="
# 19.7 (dynamic) + 16.8 (17gb) + 1.6 (drafter) + 1.4 (mmproj) ~= 40 GiB if you
# pull everything, plus bench artefacts.
mkdir -p "$MODEL_DIR" 2>/dev/null || true
MNT=$(df -P "$MODEL_DIR" 2>/dev/null | tail -1 | awk '{print $6}')
AVAIL_GIB=$(df -P "$MODEL_DIR" 2>/dev/null | tail -1 | awk '{print int($4/1024/1024)}')
echo "  MODEL_DIR=$MODEL_DIR  (mount $MNT, ${AVAIL_GIB} GiB free)"
[ "${AVAIL_GIB:-0}" -ge 60 ] && ok "${AVAIL_GIB} GiB free, need >=60" \
                             || bad "${AVAIL_GIB} GiB free — need >=60 GiB (both quants + drafter + mmproj + results)"
FSTYPE=$(df -PT "$MODEL_DIR" 2>/dev/null | tail -1 | awk '{print $2}')
case "$FSTYPE" in
  fuse*|nfs*|9p|cifs) warn "MODEL_DIR is on $FSTYPE. Prefer a local disk." ;;
  *) ok "MODEL_DIR filesystem: ${FSTYPE:-unknown}" ;;
esac

echo "== toolchains (needed by bench/tasks/*/verify.sh) =="
# The pass@1 axis compiles what the model writes. A missing toolchain does not
# report itself as missing — the task just fails, and it reads as the model
# being bad at that language.
for c in cargo go scala-cli python3; do
  command -v "$c" >/dev/null && ok "$c $($c --version 2>&1 | head -1 | awk '{print $NF}')" \
                             || warn "$c missing — its task will fail as build=fail"
done

echo "== sampling / reasoning =="
ok "SAMPLING_PROFILE=$SAMPLING_PROFILE (temp=$TEMP top_p=$TOP_P top_k=$TOP_K)"
[ "${TEMP%.*}" = "0" ] && [ "${TEMP#*.}" = "0" ] \
  && bad "TEMP=0 — greedy decoding is unsupported on this model, see llama_env.example.sh" \
  || ok "TEMP=$TEMP (not greedy)"
ok "REASONING_STRENGTH=$REASONING_STRENGTH"

echo
[ "$FAIL" -eq 0 ] && echo "PREFLIGHT: pass" || { echo "PREFLIGHT: FAIL — fix the above before downloading"; exit 1; }
