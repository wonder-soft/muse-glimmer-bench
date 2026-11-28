#!/usr/bin/env bash
# Copy to serving/llama_env.sh (gitignored) and adjust. Sourced by every script.
#
# NOTE: host-specific values (hostnames, ports, paths, tokens) belong in the
# gitignored copy, never here. This repo is expected to stay free of infra
# details so it can be published.
#
# CHANGING A VALUE: edit the assignment in place. Do NOT append overrides to the
# end of llama_env.sh. Inherited from deepseek-v4-flash-bench, where both
# spellings were hit for real and each cost a full sweep:
#   export CTX_TOTAL=131072                       # wins over the sweep scripts,
#                                                 # which set it in the
#                                                 # environment. Every row comes
#                                                 # back identical and looks
#                                                 # like a real flat result.
#   export CTX_TOTAL=${CTX_TOTAL:-131072}         # no-op: the assignment above
#                                                 # already set it, so :- never
#                                                 # fires and the ORIGINAL
#                                                 # default wins.

# --- where things live -------------------------------------------------------
# Local disk. Small enough (~22 GiB) that this is rarely a problem here, unlike
# the 157 GiB DeepSeek checkpoint, but keep the habit.
export HF_HOME=${HF_HOME:-$HOME/.cache/huggingface}
export MODEL_DIR=${MODEL_DIR:-$HOME/models/Muse-Glimmer-30B-GGUF}
export BENCH_REPO=${BENCH_REPO:-$HOME/muse-glimmer-bench}
export BENCH_OUT=${BENCH_OUT:-$HOME/results}

# llama.cpp checkout/build. Support for this model merged 2026-08-10; builds
# older than b10353 load the GGUF and then produce garbage or refuse the
# template. Pin and record the build in every report.
export LLAMA_CPP_DIR=${LLAMA_CPP_DIR:-$HOME/llama.cpp}
export LLAMA_SERVER=${LLAMA_SERVER:-$LLAMA_CPP_DIR/build/bin/llama-server}
export LLAMA_MIN_BUILD=${LLAMA_MIN_BUILD:-10353}

# --- model -------------------------------------------------------------------
# meta-models/Muse-Glimmer-30B-GGUF ships four files:
#   muse-glimmer-30B-kquant-17gb.gguf     16.8 GB  text, fits 24 GB comfortably
#   muse-glimmer-30B-kquant-dynamic.gguf  19.7 GB  higher quality, wants 32 GB
#   mmproj-kquant.gguf                     1.4 GB  perception encoder (images)
#   dflash-kquant.gguf                     1.6 GB  DFlash drafter (spec decode)
#
# QUANT=dynamic is the default because the reference column we are comparing
# against (coding-agent-bench's Qwen3.6-27B) ran on a 32 GB RTX 5090, and on
# that card the dynamic build + drafter fits at ~23 GB with the encoder off.
# Switch to 17gb on a 24 GB card.
export QUANT=${QUANT:-dynamic}          # dynamic | 17gb
case "$QUANT" in
  dynamic) export MODEL_GGUF=${MODEL_GGUF:-$MODEL_DIR/muse-glimmer-30B-kquant-dynamic.gguf} ;;
  17gb)    export MODEL_GGUF=${MODEL_GGUF:-$MODEL_DIR/muse-glimmer-30B-kquant-17gb.gguf} ;;
  *)       echo "QUANT must be dynamic|17gb" >&2 ;;
esac
export DRAFT_GGUF=${DRAFT_GGUF:-$MODEL_DIR/dflash-kquant.gguf}
export MMPROJ_GGUF=${MMPROJ_GGUF:-$MODEL_DIR/mmproj-kquant.gguf}

export HF_GGUF_REPO=${HF_GGUF_REPO:-meta-models/Muse-Glimmer-30B-GGUF}
export HF_BASE_REPO=${HF_BASE_REPO:-meta-models/Muse-Glimmer-30B}

# `-a` in the launch command. The API requires the request's "model" field to
# match this on vLLM (llama-server ignores it), so every bench script passes it.
export SERVED_NAME=${SERVED_NAME:-muse-glimmer-30B}

# --- serving -----------------------------------------------------------------
export PORT=${PORT:-8080}
export NGL=${NGL:-99}                   # main model layers on GPU
export NGLD=${NGLD:-99}                 # draft model layers on GPU

# TRAP: in llama.cpp, -c is the TOTAL KV budget shared across -np slots, so the
# per-request context is CTX_TOTAL / N_PARALLEL. The upstream example uses
# `-c 524288 -np 4`, which is 131,072 per slot — the model's actual 128K window,
# not a 512K one. Setting -c 131072 -np 4 silently gives every request a 32K
# window and long agent loops start truncating with no error.
export CTX_TOTAL=${CTX_TOTAL:-524288}
export N_PARALLEL=${N_PARALLEL:-4}

# Load the perception encoder? The bench tasks are all text, so the default is
# off: it costs ~1.4-2 GiB of VRAM that is better spent on KV. Turn on only to
# measure the multimodal axis.
export WITH_MMPROJ=${WITH_MMPROJ:-0}

# --- speculative decoding ----------------------------------------------------
# DFlash is a block-diffusion drafter: it proposes a whole block of 16 tokens in
# one forward pass, and the main model verifies them in parallel. Trained at
# block size 16, so the documented max is 15.
# Set SPEC_MODE=off to measure the no-drafter baseline. Do that at least once —
# in deepseek-v4-flash-bench the speculative path was worth +36%, and when it
# silently breaks the output stays correct and only the speed disappears.
export SPEC_MODE=${SPEC_MODE:-dflash}   # dflash | off
export SPEC_TYPE=${SPEC_TYPE:-draft-dflash}
export SPEC_DRAFT_N_MAX=${SPEC_DRAFT_N_MAX:-15}

# --- reasoning ---------------------------------------------------------------
# Muse Glimmer has no thinking on/off toggle. Deliberation is set with a line in
# the SYSTEM PROMPT: "Reasoning strength: <low|medium|high|xhigh>". The model
# card recommends high or xhigh for coding and agentic work.
#
# Every bench script injects this, so it is a first-class variable here rather
# than a per-invocation flag. See docs/SETUP.md "On reasoning strength" for why
# this axis exists and what it is for.
export REASONING_STRENGTH=${REASONING_STRENGTH:-high}   # low|medium|high|xhigh|off

# --- sampling ----------------------------------------------------------------
# TWO PROFILES, AND YOU NEED BOTH. See README "計測の作法".
#
#   card : temp 1.0 / top_p 0.95 / top_k 64 — the model card's values, i.e. the
#          model at its intended operating point.
#   cab  : temp 0.6 / top_p 0.95 / top_k 20 — what coding-agent-bench used for
#          Qwen3.6-27B and what deepseek-v4-flash-bench used for DeepSeek. Only
#          this profile lets the numbers be placed in the same table.
#
# Reporting one without the other is a mistake in a predictable direction:
# `card` flatters Glimmer, `cab` flatters the incumbents.
export SAMPLING_PROFILE=${SAMPLING_PROFILE:-card}   # card | cab
case "$SAMPLING_PROFILE" in
  card) export TEMP=${TEMP:-1.0}; export TOP_P=${TOP_P:-0.95}; export TOP_K=${TOP_K:-64} ;;
  cab)  export TEMP=${TEMP:-0.6}; export TOP_P=${TOP_P:-0.95}; export TOP_K=${TOP_K:-20} ;;
  *)    echo "SAMPLING_PROFILE must be card|cab" >&2 ;;
esac
export MAX_TOKENS=${MAX_TOKENS:-24000}

# DO NOT set TEMP=0. The vLLM recipe for this model states that greedy decoding
# is not supported and that identical requests at temperature 0 came back with
# different lengths. The upstream bench harness used temperature 0 for the tool
# call and speculative decoding probes; both were changed here for that reason.
# If you reintroduce a temperature-0 path, you are measuring an unsupported mode.

# --- vLLM (secondary path, see docs/SETUP.md) --------------------------------
# Only needed if you also want a vLLM column. The GGUF/llama.cpp path is the
# primary one because it matches the reference Qwen3.6-27B measurement.
export VLLM_TOOL_PARSER=${VLLM_TOOL_PARSER:-muse_glimmer}
export VLLM_REASONING_PARSER=${VLLM_REASONING_PARSER:-muse_glimmer}
export VLLM_MAX_MODEL_LEN=${VLLM_MAX_MODEL_LEN:-131072}
