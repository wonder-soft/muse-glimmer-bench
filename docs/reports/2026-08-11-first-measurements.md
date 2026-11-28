# 2026-08-11 — First measurements

**English** | [日本語](2026-08-11-first-measurements.ja.md)

The first numbers this repository has ever produced. Until today `docs/reports/`
was empty and every claim in `README.md` and `docs/SETUP.md` came from primary
documentation rather than from a running server.

## Conditions

Everything below was measured on one host in one session.

| | |
|---|---|
| GPU | NVIDIA GeForce RTX 5090, 32607 MiB, driver 580.126.20, compute cap 12.0 (sm_120) |
| Host | Ubuntu 24.04.3, 120 cores, 944 GB RAM, CUDA 12.8 |
| Server | `llama-server` **version 10365 (9afff1b74)**, built with GNU 13.3.0, `-DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native` |
| Weights | `muse-glimmer-30B-kquant-dynamic.gguf` (19 GB), `ftype Q4_K - Medium`, `n_params` 27,854,794,240 |
| `SPEC_MODE` | `dflash` — `--spec-type draft-dflash --spec-draft-n-max 15`, drafter `dflash-kquant.gguf` (1.6 GB), server reports `block_size=16, n_extract=5` |
| `CTX_TOTAL` / `N_PARALLEL` | 524288 / 4 → **131,072 tokens per slot** (the model's full window) |
| `WITH_MMPROJ` | 0 (all bench tasks are text) |
| `SAMPLING_PROFILE` | `card` = 1.0 / 0.95 / 64 and `cab` = 0.6 / 0.95 / 20, both reported |
| `REASONING_STRENGTH` | `high` for the headline axes; `low`/`medium`/`high`/`xhigh` for the sweep |
| n | 5 for every pass@1 cell; 18 episodes for the agent axis |
| Toolchains | cargo 1.97.1, go 1.23.4, JDK 21.0.11, scala-cli 1.16.0, python 3.12.3, fastapi 0.141.1, httpx 0.28.1 |

`cargo`, `go` and the JDK are exact matches for the versions the reference
column used. `scala-cli` is 1.16.0 against the reference's 1.15.0.

> **Read the reasoning-strength correction below before comparing any of these
> numbers to another run.** Every number in this report was produced *after*
> that fix. Numbers produced by this harness before 2026-08-11 were effectively
> pinned near `high` regardless of the configured strength.

## The correction: the reasoning knob was not connected

`docs/SETUP.md` §0 carried an unverified third-party claim that the chat
template's reasoning control overrides the model card's `Reasoning strength:`
system-prompt line, with a warning not to publish numbers before understanding
the difference. **The claim is correct**, and the harness was on the wrong side
of it.

`chat_template.jinja` contains:

```jinja
{%- macro render_reasoning() -%}
  {%- set rs = reasoning_strength if reasoning_strength is defined and reasoning_strength else 'high' -%}
  {{- 'Reasoning strength: ' + rs + '.' -}}
{%- endmacro -%}
```

The template appends its own line to the system message *after* whatever
content the caller supplies, defaulting to `high`. Every driver in
`bench/scripts/` injected the line by hand, so the rendered prompt was:

```
<|start|>system<|message|>Reasoning strength: low

Reasoning strength: high.
```

Two contradicting instructions, with the template's winning by position.
Confirmed directly against `/apply-template`.

Measured effect (n=5, temp 1.0, median completion tokens on a fixed word
problem):

| knob | low | medium | high | xhigh |
|---|---:|---:|---:|---:|
| system-prompt line (old behaviour) | 654 | — | 1154 | 1099 |
| `chat_template_kwargs` (fixed) | 602 | 845 | 1193 | 1305 |

The system-prompt route does move `low`, but **collapses `high` and `xhigh`** —
1154 vs 1099, well inside run-to-run spread. Those are precisely the two levels
the model card recommends for coding and agentic work. The template kwarg is
monotonic across all four.

A baseline with no system message at all returned a median of 1268 tokens,
consistent with the template's `high` default and confirming that
`REASONING_STRENGTH=off` means "template default", not "no deliberation".

All five drivers (`run_coding_task.py`, `bench_throughput.py`, `agent_loop.py`,
`tool_call_fidelity.py`, `spec_decode_accept.py`) now send
`chat_template_kwargs.reasoning_strength` and no longer write the line by hand.

## VRAM and context

The headline structural result: **the full 128K window fits, four slots wide,
on a 32 GB consumer card, with the drafter loaded.**

| per-slot ctx | `CTX_TOTAL` | boot | VRAM used |
|---:|---:|:--|---:|
| 16,384 | 65,536 | ok | 22,118 MiB |
| 32,768 | 131,072 | ok | 22,966 MiB |
| 65,536 | 262,144 | ok | 24,662 MiB |
| **131,072** | **524,288** | **ok** | **28,054 MiB** |

`README.md` estimated ~10 GiB left for KV after weights and drafter and treated
128K × 4 as the open question. It is not close: the upstream `-c 524288 -np 4`
example boots with roughly 4.5 GiB to spare. KV is far more compact than the
README assumed, and the "what actually fits on one card" question resolves in
the model's favour.

## Speculative decoding

Measured on wall-clock, both directions, same prompts:

| `SPEC_MODE` | median decode | mean decode | acceptance |
|---|---:|---:|---:|
| `dflash` (n_max 15) | **134.1 tok/s** | 171.1 | 0.2358 |
| `off` | 71.2 tok/s | 71.1 | — |

**+88% on the median.** Note the acceptance rate is only 23.6% — exactly the
case `docs/SETUP.md` §7 predicted, where a block-diffusion drafter proposing 16
tokens per forward pass wins substantially on wall-clock despite low
token-level acceptance. Judging this axis by the ratio alone would have got it
backwards.

## Throughput

`card` sampling, `--reasoning-strength low`, 1024 max tokens, server `-np 4`.

| concurrency | aggregate tok/s | per-stream median | TTFT median | TTFT max | errors |
|---:|---:|---:|---:|---:|---:|
| 1 | 94.9 | 97.8 | 0.2 s | 0.5 s | 0 |
| 2 | 141.5 | 75.4 | 0.4 s | 1.1 s | 0 |
| 4 | 171.5 | 44.7 | 0.7 s | 1.3 s | 0 |
| 8 | 180.1 | 47.0 | 10.2 s | 24.6 s | 0 |

Concurrency 8 against 4 slots is queuing, not parallelism — aggregate barely
moves while TTFT goes up 14×. The driver warns about this at run time.

## pass@1

n=5 per cell. Every cell is `build` then `test`; a build failure skips the test.

### `card` profile (1.0 / 0.95 / 64), reasoning `high`

| task | build | test | pass@1 | per-run |
|---|---:|---:|---:|---|
| rust-axum-rest | 4/5 | 2/5 | 40% | `PFPFB` |
| go-nethttp-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| python-fastapi-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| scala-http4s-rest | 0/5 | 0/5 | 0% | `BBBBB` |

### `cab` profile (0.6 / 0.95 / 20), reasoning `high`

| task | build | test | pass@1 | per-run |
|---|---:|---:|---:|---|
| rust-axum-rest | 2/5 | 0/5 | 0% | `BBFBF` |
| go-nethttp-rest | 5/5 | 4/5 | 80% | `FPPPP` |
| python-fastapi-rest | 5/5 | 5/5 | **100%** | `PPPPP` |
| scala-http4s-rest | 0/5 | 0/5 | 0% | `BBBBB` |

`P` = test pass, `F` = test fail, `B` = build fail.

Two things worth stating plainly.

**The `card` profile beats `cab`.** Rust goes 0% → 40% and Go 80% → 100% simply
by running the model at its own documented operating point. This is the
direction `README.md` predicted (`card` flatters Glimmer) but the size of it on
Rust is larger than "flatters" suggests. Any table placing Glimmer beside the
Qwen3.6-27B and DeepSeek-V4-Flash columns must use the `cab` rows, and must say
so.

**The repo's own n=1 warning is vindicated hard.** Rust at `card` returned
`PFPFB` — pass, fail, pass, fail, build-fail. A single sample could have
reported this task as anything from 0% to 100%.

### Scala is a real failure

0/5 in both profiles, and it is not the harness. Five runs produced five
distinct compiler errors — a `Map[Long, Task]` pattern-matched against
booleans, a missing import, a mis-scoped `Ok(t)`, `value circe is not a member
of org.http4s.dsl.io`, and one more. Dependencies resolved from Maven Central
normally. The model simply cannot write compiling http4s code at this quant.

### Python was a false zero, and was re-run

The first `card` pass returned 0/5 with `build=fail` on all five. The cause was
`ModuleNotFoundError: No module named 'fastapi'` — the package was not
installed on the host. This is exactly the trap `docs/SETUP.md` §1 describes: a
missing dependency does not announce itself, the task simply fails, and it
reads as the model being bad at that language. After installing
`fastapi`/`httpx` the task returned 5/5 in both profiles. The table above is
the re-run.

`docs/SETUP.md` §1 lists `python3` and `pytest` as the Python requirements. It
should list the task's own runtime dependencies too.

## Tool calling

30 single-shot cases, `card` sampling, reasoning `high`.

| | |
|---|---:|
| JSON validity | **30/30** |
| schema compliance (`args_detail`) | **24/24 checked** |
| truncated by `max_tokens` | 0 |
| **selection accuracy** | **14/30 (46.7%)** |
| median latency | 0.92 s |

The model never emitted a malformed call or a schema violation. Every one of
the 16 failures — 13 `wrong_tool` and 3 `false_positive` — was **the same
behaviour: calling `list_dir`**.

This is not a parsing artifact; the raw output confirms it is deliberate. Asked
to "Save the text hello into notes.txt", the model's own reasoning reads:

> Probably just write_file path="notes.txt" content="hello". … Safer to list
> dir first? … Let's list dir to see current directory.

`tool_call_fidelity.py` scores the *first* call against one expected tool. For a
model trained to run multi-turn agent loops, orienting before acting is
reasonable behaviour that this metric records as a miss. The 46.7% is therefore
not comparable to the same figure from a model that answers single-shot, and it
should not be read as "poor tool selection" without that caveat. The agent-loop
axis below is the one that measures whether the behaviour actually costs
anything.

## Agent completion

The axis that decided the predecessor's conclusion.

| task | solved | malformed turns | turns |
|---|---:|---:|---:|
| agent-fix-bug | 9/9 | 0 | 90 |
| agent-multi-bug | 9/9 | 0 | 122 |
| **total** | **18/18** | **0** | **212** |

18 episodes, 30-turn cap, real filesystem tools, real pytest runs. **Every
episode solved, zero malformed tool calls**, median 10–13 turns per episode.

This matches the predecessor exactly: DeepSeek-V4-Flash and Qwen3.6-27B both
went 18/18 with 0 malformed calls. Muse Glimmer 30B joins them on a single
consumer card.

Scope note: `agent_loop.py`'s `tests_pass()` runs pytest only, so of the five
`bench/tasks/agent-*` directories only the two Python ones can be scored by
this driver. The Rust, Go and Scala agent tasks would report tests failing
regardless of what the model did. 18/18 is 9 episodes each on two tasks, not
18 distinct tasks.

## Reasoning strength sweep

The axis this repository adds. `card` sampling, n=5, per-task median completion
tokens.

| task | strength | pass@1 | median tokens |
|---|---|---:|---:|
| rust-axum-rest | low | 0/5 | 1,786 |
| rust-axum-rest | medium | 1/5 | 2,656 |
| rust-axum-rest | high | 1/5 | 5,848 |
| rust-axum-rest | xhigh | 1/5 | 7,605 |
| go-nethttp-rest | low | 1/5 | 1,985 |
| go-nethttp-rest | medium | 4/5 | 2,651 |
| go-nethttp-rest | high | 4/5 | 5,655 |
| go-nethttp-rest | xhigh | **5/5** | 7,179 |

Tokens scale cleanly — roughly 4× from `low` to `xhigh` — and on Go quality
tracks them to a perfect score. On Rust the extra deliberation buys almost
nothing: `medium` through `xhigh` all sit at 1/5 while tokens nearly triple.
Whatever blocks Rust is not solved by thinking longer.

### The token-budget-matched comparison

This is what the axis was built for. DeepSeek-V4-Flash spent 846–2,326
completion tokens per task at `reasoning_chars = 0`. The rows that land in that
band are **`low`** (1,786 / 1,985) and, just above it, **`medium`** (2,656 /
2,651).

At a matched budget Glimmer scores Go 1/5–4/5 and Rust 0/5–1/5 — well below its
own `xhigh` headline. The 5/5 on Go costs 7,179 tokens, roughly 3.5× DeepSeek's
upper bound. **Any comparison that puts Glimmer's best row next to DeepSeek's
numbers is comparing unequal budgets**, which is the exact asterisk this axis
exists to remove.

## What this says about the question

`README.md` asks whether an agent-specialised 30B on one consumer card changes
the conclusion that 192 GiB of GPU buys nothing decisive over a single RTX 5090.

On the axis that mattered most there, it does not change: **18/18, zero
malformed calls**, same as both incumbents, on one 32 GB card, serving the full
128K window four slots wide at 134 tok/s. The "a cheap local box is enough"
conclusion gets stronger, not weaker.

It does not clearly *beat* DeepSeek on the agent axis either — there is no
headroom above 18/18 to beat it in. Separating these models will need a harder
agent task set than the one inherited here.

The generation axis is more mixed than the agent axis: perfect Python, perfect
Go at `card`, volatile Rust, and a flat zero on Scala.

## Caveats

- Everything is one quant (`dynamic`). The `17gb` build was not measured, so
  there is no quantisation-delta row.
- No vLLM column. The FP8 and NVFP4 weights are different weights from the
  GGUF, and mixing them into these tables would make the rows unattributable.
- No OpenCode session axis — the harness was exercised, the real client was not.
- The agent axis covers two Python tasks, not five languages (see scope note).
- `scala-cli` is 1.16.0 here against the reference column's 1.15.0.
- `00_preflight.sh`'s build-number check emits a WARN because it greps for
  `build: N` while current `llama-server` prints `version: N`. Harmless, but the
  regex is stale.

## Artefacts

`/root/results` on the pod, pulled off before termination and extracted to
`muse-glimmer-bench-artefacts/` (252 MB, build outputs excluded):

```
results/agent18-*.json          agent episodes, per-turn traces
results/toolcall-card-high.json 30 tool-call records with verdicts
results/spec-{dflash15,off}.json speculative decoding, per-run counters
results/throughput-card-rlow.json
results/ctx_sweep/summary.csv
results/repeat-{card,cab}-rhigh/  40 generations + verify logs
results/reasoning_knob_probe.json
logs/                            server, bootstrap and driver logs
```
