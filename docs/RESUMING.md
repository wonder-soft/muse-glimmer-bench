# Resuming

**English** | [日本語](RESUMING.ja.md)

**Nothing has been measured.** The harness is complete and the serving path is
documented, but **no script in this repository has been executed against a real
server, and no GPU has been provisioned.** Everything below §1 is unverified.
Start at M0.

## 0. Read first

| Document | Contents |
|---|---|
| [`README.md`](../README.md) | What is being measured, the question, hardware and disk, measurement discipline |
| [`docs/SETUP.md`](SETUP.md) | Host preparation through OpenCode — **read §0 before trusting any of it** |
| [`opencode/README.md`](../opencode/README.md) | What to measure on the OpenCode side |
| [wonder-soft/deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench) | The comparison target. Its M4 report is the thing this repo is answering |
| [letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench) | Origin of the tasks and axes; the Qwen3.6-27B column |

## 1. Where this stands

| Item | State |
|---|---|
| Hardware selection | **Decided on paper.** One consumer GPU, RTX 5090 32GB target. Not provisioned |
| VRAM / disk sizing | **Derived from the model card**, not measured. ~20-23 GiB VRAM, ~60 GiB disk |
| `serving/` scripts 00–03, 02b | **Written, never run.** Every line is from upstream documentation |
| `bench/scripts/` | **Written.** The six cab-derived scripts are adapted; four are new or rewritten (see §3) |
| `bench/tasks/` | **Byte-identical to cab**, via deepseek-v4-flash-bench. Do not modify — that is what makes the numbers comparable |
| llama.cpp build requirement | b10353+, from the GGUF repo README. Unverified |
| Reasoning-strength mechanism | System prompt line, from the model card. **Unverified, and one third-party report disputes it** — see SETUP §0 |
| Any measurement | **None** |

## 2. What to do, in this order

### M0. Get it serving

```bash
cd serving
cp llama_env.example.sh llama_env.sh
$EDITOR llama_env.sh            # MODEL_DIR, LLAMA_CPP_DIR, QUANT
./00_preflight.sh               # do not proceed while red
./01_download_model.sh          # ~21 GB
./02_serve_llamacpp.sh          # foreground
./03_smoke.sh                   # from a second shell
```

**M0 is not done until all four sections of `03_smoke.sh` pass**, including
section 3 (reasoning strength changes the token count) and section 4
(`tool_calls` is populated, not `NONE`).

Then do the thing this repository cannot do for you: **work through SETUP §0**
and record, in `docs/SETUP.md`, which claims held and which did not. That table
is the deliverable of M0, more than the running server is. The predecessor
repository's §0 — six failures, each reporting something other than its cause —
is the single most useful page in it, and it only exists because someone wrote
down what actually happened.

### M1. Confirm the reasoning knob is real

Before M2–M6, because a whole axis depends on it and because there is an
outstanding claim that the documented mechanism is the weaker of two.

1. `03_smoke.sh` section 3 must show a clear token-count gap between `low` and
   `xhigh`.
2. Dump the chat template (command in SETUP §0) and look for any branch a
   `chat_template_kwargs` field could target.
3. If the template exposes a stronger control, **switch the axis to that one**
   and note the change in SETUP.

If the knob does not move at all, say so in the report and drop the reasoning
axis rather than sweeping noise. deepseek-v4-flash-bench's thinking mode is
still unresolved for exactly this reason and it is honest about it.

### M2. Context ceiling

```bash
bash bench/scripts/ctx_vram_sweep.sh
```

Reports per-slot and total separately. Pin the largest per-slot value that
booted as `CTX_TOTAL = per_slot * N_PARALLEL` in `serving/llama_env.sh`, and put
the **per-slot** number in `opencode/opencode.json`'s `limit.context`. Those are
different numbers; conflating them makes OpenCode send requests the server
truncates in silence.

Expect this to be less interesting than it was for DeepSeek — 131,072 is the
model's whole window, so the question is only whether the card can hold it, not
how far short of 1M it falls.

### M3. Is DFlash accepting anything

```bash
python3 bench/scripts/spec_decode_accept.py --label dflash15 --out "$BENCH_OUT/spec-dflash15.json"
# restart with SPEC_MODE=off
python3 bench/scripts/spec_decode_accept.py --label off --out "$BENCH_OUT/spec-off.json"
```

Same `decode_tok_s` in both means the drafter is dead. Output stays correct, so
nothing else will tell you. MTP was worth +36% in the predecessor repo, so this
is worth an hour before spending a day on tasks measured against a crippled
server.

### M4. Throughput baseline

```bash
python3 bench/scripts/bench_throughput.py --slots "$N_PARALLEL" --out "$BENCH_OUT/throughput.json"
```

Do not request more concurrency than the server's `-np` slots — the excess
queues, and the aggregate figure flattens for a reason that has nothing to do
with the GPU. The script warns, but the warning is easy to scroll past.

For orientation: DeepSeek-V4-Flash on 2x RTX PRO 6000 measured **674 tok/s
aggregate, ~106 tok/s single-stream**. A 30B on one consumer card should lose
the aggregate figure decisively. Whether it loses the single-stream one is the
question that decides how a single OpenCode session feels.

### M5. Coding quality, and the comparison that matters

```bash
SAMPLING_PROFILE=card N=5 bash bench/scripts/run_repeat.sh
SAMPLING_PROFILE=cab  N=5 bash bench/scripts/run_repeat.sh
bash bench/scripts/reasoning_sweep.sh
python3 bench/scripts/tool_call_fidelity.py --out "$BENCH_OUT/tool_call.json"
python3 bench/scripts/agent_loop.py \
  --task-dir bench/tasks/agent-multi-bug/project \
  --work-root "$BENCH_OUT/agent/multi-bug" \
  --out "$BENCH_OUT/agent_loop_multi.json" \
  --episodes 5 --pytest-bin "$(command -v python3)"
```

`bench/scripts/run_all.sh` chains the single-profile subset.

**Do not report pass@1 from n=1.** cab has a documented case of n=1 landing
opposite to n=5.

**The row to build the report around** is not the best row. It is the one from
`reasoning_sweep.sh` whose median completion tokens land in DeepSeek's
846–2,326 band, compared against DeepSeek at `SAMPLING_PROFILE=cab`. That is the
token-budget-matched comparison, and it is the one thing this repository can do
that deepseek-v4-flash-bench could not.

Reference figures to beat, from that repo's M4 (DeepSeek, non-thinking, n=5):

| | DeepSeek-V4-Flash | Qwen3.6-27B |
|---|---:|---:|
| Go pass@1 | 5/5 | 5/5 |
| Python pass@1 | 4/5 | 5/5 |
| Rust pass@1 | 2/5 | 0/5 |
| Scala pass@1 | 0/5 | 0/5 |
| Tool selection accuracy | 28/30 | 27/30 |
| Agent episodes completed | 18/18 | 18/18 |
| Malformed tool calls | 0/169 | 0/166 |

Rust is where model scale showed up. Scala defeated both. The agent loop
separated nothing.

### M6. OpenCode in practice

[`opencode/README.md`](../opencode/README.md). Use the **same tasks** as
`agent_loop.py` so a disagreement between the two isolates the client's
scaffolding from the model.

## 3. What differs from deepseek-v4-flash-bench

If you know that repository, these are the deltas. Everything else is the same
on purpose.

| | |
|---|---|
| Server | llama.cpp `llama-server`, not vLLM. Reason: the Qwen3.6-27B reference column is llama.cpp, and changing model and stack together makes differences unattributable. vLLM is a separate second column in `02b_serve_vllm.sh` |
| Env file | `serving/llama_env.sh`, not `vllm_env.sh`. Same gitignore treatment |
| `temperature: 0` | **Removed everywhere.** Greedy decoding is unsupported on this model. cab's `tool_call_fidelity.py` and `spec_decode_accept.py` both used it; all three Python drivers now refuse `--temperature 0` |
| Sampling | Two profiles (`card` 1.0/0.95/64, `cab` 0.6/0.95/20) instead of one fixed set. The output directory is named after the profile so runs cannot silently merge |
| `--reasoning-strength` | New flag on all three drivers, injected as a system-prompt line. Recorded into every `metrics.json` and every summary |
| `--max-tokens` | Raised (4096→16384 for tool calls, 8192→16384 for the agent loop). At `high`/`xhigh` the model deliberates before a one-line tool call, and a truncated response scores as "no tool call emitted" — a harness artefact that reads as a model failure |
| `ctx_vram_sweep.sh` | Rewritten for llama.cpp, sweeping **per-slot** context and reporting both columns, because `-c` is divided by `-np` |
| `bench_throughput.sh` | Replaced by `bench_throughput.py`. `vllm bench serve` does not exist on this path and resolves `--model` as a HF repo id |
| `spec_decode_accept.py` | Reads llama-server's per-request `draft_n`/`draft_n_accepted` timings first, vLLM `/metrics` second |
| `reasoning_sweep.sh` | New. The quality-vs-tokens curve and the token-budget-matched row |
| `agent_loop.py --pytest-bin` | Defaults to `sys.executable` instead of cab's hardcoded `/workspace/venv/bin/python`, which does not exist here and makes every turn's `run_tests` fail |
| `bench/tasks/` | **Unchanged, deliberately.** Do not touch |

## 4. How far one session gets

| | | Estimate |
|---|---|---:|
| M0 | Host prep, llama.cpp build, download, first boot, smoke | **1–2.5 h** |
| M1 | Reasoning knob verification + template inspection | 30–45 min |
| M2 | Context sweep (restarts per setting) | 45 min–1 h |
| M3 | Speculative decoding (one restart for the `off` comparison) | 30–45 min |
| M4 | Throughput | 30 min |
| M5 | Coding: 4 tasks x n=5 x 2 profiles, plus the reasoning sweep | **4–6 h** |
| M6 | OpenCode | 1 h+ |

**M0 is the unpredictable one**, as it was in the predecessor repo. The download
is small (~21 GB) and the model is claimed to have day-0 llama.cpp support, so
the plausible range is genuinely short — but it is unverified, and "supported"
has meant "supported with a patch" before.

**With two hours, target M0 and M1 only.** Get the server up, get all four smoke
sections green, establish whether the reasoning knob is real, and write the
SETUP §0 results back. That is a complete session. Weights and build cache
persist, so M2–M4 can run back-to-back next time.

**M5 is the long pole** and it is longer here than in the predecessor repo,
because two sampling profiles and a four-point reasoning sweep multiply the run
count. Budget a session for it alone.

## 5. Where reports go

`docs/reports/YYYY-MM-DD-<topic>.md`, bilingual, same naming as cab and
deepseek-v4-flash-bench. Conditions block at the top — `run_all.sh` prints it as
step 0/4. **A number without its conditions is not reproducible.**

Currently empty.

**Save `$BENCH_OUT` before tearing the host down.**

## 6. Language

Documents are bilingual: English at the default filename, Japanese at `*.ja.md`.
**Fix one and fix the other in the same commit.** A stale translation is worse
than none, because it disagrees with the code silently.
