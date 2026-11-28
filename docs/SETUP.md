# Setup

**English** | [日本語](SETUP.ja.md)

Host preparation through to a working OpenCode session.

> **§0 first.** This document was first written from upstream sources (model
> card, GGUF repo, vLLM recipe) before anything had been run. It was reconciled
> against a real run on 2026-08-11; §0 now records what held, what did not, and
> what broke on the way.

## 0. What actually happened

The claims below were taken from documentation and ranked by how much damage a
wrong one does. All of them were checked against a live server on 2026-08-11
(RTX 5090 32GB, llama.cpp b10365). See
[`reports/2026-08-11-first-measurements.md`](reports/2026-08-11-first-measurements.md).

| Claim | Source | Verdict |
|---|---|---|
| llama.cpp b10353+ supports this model | GGUF repo README | **Holds.** b10365 from master works. `00_preflight.sh`'s check greps for `build: N` but current `llama-server` prints `version: N`, so it emits a WARN and you must confirm by hand |
| `--jinja` is mandatory | GGUF repo README | **Holds.** With it, `tool_calls` comes back as a proper array |
| Effort is `Reasoning strength: <level>` in the system prompt | model card, vLLM recipe | **Wrong in practice — see below.** The line is right, the delivery mechanism is not |
| Greedy decoding is unsupported | vLLM recipe | Not exercised; the drivers still refuse `temperature 0` |
| `-c` is total, `-np` divides it | llama.cpp semantics | **Holds.** `-c 524288 -np 4` reports `n_ctx_slot = 131072` |
| `--spec-type draft-dflash --spec-draft-n-max 15` | HF blog | **Holds.** Server logs `block_size=16, n_extract=5`; worth +88% on wall-clock |
| Tool/reasoning parser names are `muse_glimmer` | vLLM recipe | Not exercised — no vLLM column yet |

### The reasoning knob: the third-party claim was right

§0 previously carried an unverified community post asserting that the chat
template's reasoning control overrides the `Reasoning strength:` line the model
card documents, and warning against publishing numbers before understanding the
difference. **It was correct, and this harness was on the wrong side of it.**

`chat_template.jinja` contains:

```jinja
{%- macro render_reasoning() -%}
  {%- set rs = reasoning_strength if reasoning_strength is defined and reasoning_strength else 'high' -%}
  {{- 'Reasoning strength: ' + rs + '.' -}}
{%- endmacro -%}
```

The template appends its own line to the system message *after* whatever content
you supply, defaulting to `high`. Writing the line by hand therefore produces
two contradicting instructions, and the template's wins by position:

```
<|start|>system<|message|>Reasoning strength: low

Reasoning strength: high.
```

Measured effect (n=5, temp 1.0, median completion tokens):

| knob | low | medium | high | xhigh |
|---|---:|---:|---:|---:|
| system-prompt line | 654 | — | 1154 | 1099 |
| `chat_template_kwargs` | 602 | 845 | 1193 | 1305 |

The hand-written line moves `low` but **cannot separate `high` from `xhigh`** —
the two levels the model card recommends for coding and agentic work. All five
drivers now send `chat_template_kwargs.reasoning_strength`.

Verify the rendering yourself rather than trusting either route — `/apply-template`
returns the exact prompt:

```bash
curl -s http://127.0.0.1:8080/apply-template -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"hi"}],
       "chat_template_kwargs":{"reasoning_strength":"low"}}' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["prompt"])'
```

Exactly one `Reasoning strength:` line should appear, carrying your value.
deepseek-v4-flash-bench lost its most valuable axis to the same class of bug:
`chat_template_kwargs.thinking` existed, was accepted by the server, and did
nothing. **Confirm the knob moves the token count before running a sweep on it.**

### Failures hit on the way up

Six things broke before any number was produced. None of them named its real
cause.

**The host's egress was dead.** The first GPU box transferred at
0–9 KB/s to every host tried (HF, GitHub, PyPI, Ubuntu, Cloudflare) while small
API responses returned normally. The 21 GB pull would never have finished.
Measure bandwidth *before* downloading:

```bash
curl -sSL -o /dev/null -w '%{speed_download} B/s\n' \
  'https://speed.cloudflare.com/__down?bytes=52428800'
```

**Use `-L` when timing an HF download.** `resolve/main/...` answers 302 and the
CDN body is behind the redirect. Without `-L` you time a ~1 KB redirect body and
conclude HF is throttling you, on a perfectly healthy link. This produced a
wrong diagnosis on the first host before the other four sources settled it.

**cmake 3.22 cannot parse `CUDA_ARCHITECTURES=native`.** Ubuntu 22.04 ships it,
and the failure is a `CMakeDetermineCompilerId` error *with an empty message
body*, which reads as a broken CUDA install — `nvcc` compiles a trivial `.cu`
file fine. Needs cmake >= 3.24. Ubuntu 24.04's 3.28 is fine.

**PEP 668 blocks `pip install`.** On both 22.04 and 24.04 the system Python is
"externally managed" and the plain install aborts. `--break-system-packages` is
required. `01_download_model.sh` already retries with it; anything installing
`huggingface_hub` ahead of that script does not.

**The scala-cli installer reports success and leaves nothing on `PATH`.** It
prints `Scala CLI x.y.z is already installed and up-to-date` while the binary
sits in a nested coursier cache path. Symlink it, or `00_preflight.sh` warns and
the Scala task scores a false `build=fail`.

**A task's own runtime dependencies are not in §1's list.** `python-fastapi-rest`
returned a clean `0/5` with `build=fail` on all five runs because `fastapi` was
not installed — `ModuleNotFoundError` inside the import check. This is the trap
§1 describes, and §1 itself was incomplete: `python3` and `pytest` are not
enough. Install what the task imports:

```bash
pip install --break-system-packages fastapi httpx uvicorn
```

**`01_download_model.sh` runs `df` on `MODEL_DIR` before creating it.** On a
fresh host the script aborts with `df: ...: No such file or directory` before
downloading anything. `mkdir -p "$MODEL_DIR"` first.

## 1. Host

One GPU with enough VRAM for the build you chose (see the README table). The
target is an RTX 5090 32GB, because that is the reference Qwen3.6-27B machine.

Toolchains, because `bench/tasks/*/verify.sh` compiles what the model writes.
A missing one does not announce itself — the task simply fails, and it reads as
the model being bad at that language:

- `cargo` (Rust)
- `go`
- `scala-cli` + JDK
- `python3` with `pytest` (for `agent_loop.py`'s sandbox)
- **the tasks' own runtime dependencies**: `fastapi`, `httpx`, `uvicorn` for
  `python-fastapi-rest`. These are as load-bearing as the compilers and fail the
  same silent way — see §0

Pin the versions and put them in the report. deepseek-v4-flash-bench used
cargo 1.97.1, scala-cli 1.15.0, JDK 21.0.11, go 1.23.4 — **match these** if the
pass@1 numbers are meant to be comparable, since a different compiler version
changes what compiles.

## 2. Build llama.cpp

Muse Glimmer support merged on 2026-08-10 in build **b10353**. Older builds load
the GGUF and then either abort on the template or emit garbage, and neither
failure names the version as the cause.

```bash
git clone https://github.com/ggml-org/llama.cpp ~/llama.cpp
cd ~/llama.cpp
cmake -B build -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native
cmake --build build --config Release -j
build/bin/llama-server --version    # record this in every report
```

`-DCMAKE_CUDA_ARCHITECTURES=native` matters on Blackwell (sm_120): a build
targeting an older architecture runs, slowly, through PTX JIT, and the
throughput numbers are then meaningless.

## 3. Configure and preflight

```bash
cd serving
cp llama_env.example.sh llama_env.sh    # gitignored; host-specific values go here
$EDITOR llama_env.sh                    # MODEL_DIR, LLAMA_CPP_DIR, QUANT
./00_preflight.sh                       # do not proceed while this is red
```

Read the comments in `llama_env.example.sh` before editing. The one about
appending overrides to the end of the file is not decoration — both wrong
spellings were hit for real in the predecessor repository, and each cost a full
sweep that looked like a valid flat result.

## 4. Download

```bash
./01_download_model.sh                  # ~21 GB for one quant + drafter
BOTH_QUANTS=1 ./01_download_model.sh    # ~38 GB, if you want the quant delta too
```

## 5. Serve

```bash
./02_serve_llamacpp.sh                  # foreground; use tmux for long benches
```

The script prints the per-slot context before launching. Read that line. It is
the number that matters, and it is not the number you passed to `-c`.

### On per-slot context

In llama.cpp, `-c` is the **total** KV budget shared across `-np` slots, so
per-request context is `-c / -np`. The upstream example is `-c 524288 -np 4` —
131,072 each, which is the model's real 128K window, not a 512K one.

Two ways this goes wrong, both silent:

- `-c 131072 -np 4` gives every request a 32K window. Long agent loops get
  truncated from the left and no error is raised.
- Putting `CTX_TOTAL` into `opencode.json`'s `limit.context` makes OpenCode
  send requests four times longer than the server will keep.

`bench/scripts/ctx_vram_sweep.sh` sweeps per-slot values and reports both
columns for this reason.

### On reasoning strength

Muse Glimmer has no thinking on/off toggle. Deliberation is controlled by a line
in the **system prompt**:

```
Reasoning strength: high
```

Valid values are `low`, `medium`, `high`, `xhigh`. The model card recommends
`high` or `xhigh` for coding and agentic work. Every driver in `bench/scripts/`
takes `--reasoning-strength` and injects this line; `off` sends no system
message at all, which is the only way to see what the template's own default
does.

**Verify the knob moves before sweeping it.** `03_smoke.sh` runs the same
arithmetic word problem at `low` and at `xhigh` and prints both completion token
counts. If they are close, the line is not reaching the template, and every
number from `reasoning_sweep.sh` would be noise around a single setting.

### On sampling profiles

```bash
SAMPLING_PROFILE=card ...   # temp 1.0 / top_p 0.95 / top_k 64  (model card)
SAMPLING_PROFILE=cab  ...   # temp 0.6 / top_p 0.95 / top_k 20  (existing columns)
```

Run both. `card` is Glimmer at its intended operating point; `cab` is the only
setting that can share a table with the Qwen3.6-27B and DeepSeek-V4-Flash
numbers. They flatter opposite sides, so publishing one alone is a mistake with
a predictable direction.

Never `temperature 0`: the vLLM recipe states greedy decoding is unsupported on
this model and that identical temp-0 requests returned different lengths. All
three Python drivers refuse it.

## 6. Smoke test

```bash
./03_smoke.sh                           # from a second shell
```

Four sections, and all four have to pass before any bench result means anything:

1. `/v1/models` — the server is up and the alias matches `SERVED_NAME`.
2. Single completion — content comes back, and `reasoning_content` shows
   whether reasoning is being separated or is landing inline in `content`.
3. Reasoning strength — `low` and `xhigh` must produce clearly different token
   counts.
4. Tool call — `tool_calls` must be a populated array, not `NONE`.

If (4) is `NONE`, look at the printed `content`. This model emits an XML-style
tool call rather than JSON, so seeing the call as plain text means the parser is
absent (`--jinja` missing, or too old a build), **not** that the model failed.
This distinction is the entire reason `03_smoke.sh` exists.

## 7. Speculative decoding

Before spending hours on coding tasks, establish that the drafter works.

```bash
# with SPEC_MODE=dflash (the default)
python3 bench/scripts/spec_decode_accept.py --label dflash15 --out "$BENCH_OUT/spec-dflash15.json"
# restart with SPEC_MODE=off and run again
python3 bench/scripts/spec_decode_accept.py --label off --out "$BENCH_OUT/spec-off.json"
```

If `decode_tok_s` is roughly the same in both, the drafter is doing nothing.
Output stays correct, so nothing else in the harness will notice.

DFlash is a block-diffusion drafter — it proposes a whole 16-token block per
forward pass rather than one token at a time. Consequently a low per-token
acceptance rate can still be a large speedup and vice versa; **wall-clock
`decode_tok_s` decides**, not the ratio.

## 8. vLLM (secondary column)

```bash
./02b_serve_vllm.sh
```

From the upstream recipe: `--tool-call-parser muse_glimmer` and
`--reasoning-parser muse_glimmer` are both required and must be used together,
and the reasoning parser needs `skip_special_tokens=False` on requests.

Weight sizes: BF16 59.58 GB, FP8 32.78 GB, NVFP4 25.42 GB (Blackwell only). On a
single 32 GB card only FP8 or NVFP4 fit, and **neither is the same weights as
the GGUF column** — say which one a report used, or the row is not comparable to
anything.

## 9. OpenCode

See [`opencode/README.md`](../opencode/README.md).

## 10. Reports

`docs/reports/YYYY-MM-DD-<topic>.md`, same naming as cab and
deepseek-v4-flash-bench. Put the measurement conditions at the top — llama.cpp
build, quant, `SPEC_MODE`, `CTX_TOTAL`/`N_PARALLEL` and the resulting per-slot
context, `SAMPLING_PROFILE` with the actual temp/top_p/top_k,
`REASONING_STRENGTH`, and n. `bench/scripts/run_all.sh` prints this block as
step 0/4 for copying. **A number without its conditions is not reproducible.**

**Save `$BENCH_OUT` before tearing the host down.** deepseek-v4-flash-bench lost
its 2026-08-02 artefacts with the pod and had to reconstruct the report tables
from terminal scrollback.
