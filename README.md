# muse-glimmer-bench

**English** | [日本語](README.ja.md)

A benchmark for deciding, on our own GPU, whether **Meta's Muse Glimmer 30B is
usable as an OpenCode backend** — and whether it changes the answer that
[deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench)
arrived at.

The tasks and evaluation axes come **unmodified** from
[letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench)
(cab), by way of deepseek-v4-flash-bench. `bench/tasks/` is byte-identical to
both, so the numbers line up directly against the existing Qwen3.6-27B,
Qwen3-Coder-Next 80B and DeepSeek-V4-Flash results.

> **Status: first measurements are in** (2026-08-11, RTX 5090 32GB,
> llama.cpp b10365) —
> [`docs/reports/2026-08-11-first-measurements.md`](docs/reports/2026-08-11-first-measurements.md).
> Headline: **18/18 agent episodes with zero malformed tool calls**, the full
> 128K window serving four slots wide on one 32GB card, and DFlash worth +88%.
> That run also found the reasoning-strength knob was not connected — numbers
> produced by this harness before 2026-08-11 were pinned near `high` regardless
> of the configured strength. See [`docs/SETUP.md`](docs/SETUP.md) §0.
>
> Still unmeasured: the vLLM column, the `17gb` quant, and the OpenCode axis.

## The question

deepseek-v4-flash-bench asked whether 192 GiB of GPU buys anything over one
RTX 5090 running a 27B, and answered: **not decisively.** DeepSeek-V4-Flash
(284B MoE) beat Qwen3.6-27B on Rust and on repairing its own compile errors,
lost slightly on Python, and was **statistically indistinguishable on the agent
loop** — 18/18 episodes completed for both, zero malformed tool calls for both.
The 10x hardware cost did not show up on the axis that matters for agent use.

That result has an obvious follow-up. Qwen3.6-27B is a general model that
happens to code. Muse Glimmer is a 30B **built for agentic work**, on the same
single-consumer-GPU footprint. So:

**Does the small-model side of that comparison get materially stronger when the
small model is purpose-built for agents?**

If Glimmer also completes 18/18, the "cheap local box is enough" conclusion
hardens considerably. If it beats DeepSeek on the agent axis, that is a
different and more interesting story. Either way the answer is worth the GPU
hours.

## Subject

| | |
|---|---|
| Model | `meta-models/Muse-Glimmer-30B` — 29.6B dense (28B decoder + ~1.8B ViT-G/14 perception encoder), 52 layers, 128K context, Apache 2.0 |
| Weights | `meta-models/Muse-Glimmer-30B-GGUF` — `muse-glimmer-30B-kquant-dynamic.gguf` (19.7 GB) or `-17gb.gguf` (16.8 GB) |
| Drafter | `dflash-kquant.gguf` (1.6 GB) — DFlash block-diffusion, 16-token blocks |
| Hardware | One consumer GPU. **RTX 5090 32GB** is the target, because that is what the reference Qwen3.6-27B column ran on |
| Server | llama.cpp `llama-server`, build **b10353 or newer** |
| Client | OpenCode, as an OpenAI-compatible provider |

## Why llama.cpp and not vLLM

deepseek-v4-flash-bench is a vLLM repository. This one is not, deliberately.

The column we most want to compare against — cab's Qwen3.6-27B on an RTX 5090 —
was measured on **llama.cpp with a Q4_K_M GGUF**. Serving Glimmer on vLLM
instead would change the model and the inference stack at the same time, and any
difference in latency or throughput would be unattributable. So the primary path
is `serving/02_serve_llamacpp.sh`.

`serving/02b_serve_vllm.sh` exists as a **second, separate column**, for two
reasons: it is the only stack-matched comparison against DeepSeek-V4-Flash, and
the tool-call and reasoning parsers (`muse_glimmer`) only exist there, which
makes it the place to find out what the model's raw output format actually is.
Do not mix rows from the two into one table.

## What fits on one card

From the model card's own VRAM table:

| Build | text only | + vision | + vision + drafter |
|---|---:|---:|---:|
| `kquant-17gb` | ~17 GiB | ~19 GiB | ~20 GiB |
| `kquant-dynamic` | ~20 GiB | ~22 GiB | ~23 GiB |

The bench tasks are all text, so `WITH_MMPROJ=0` is the default and the
perception encoder is not loaded — that VRAM is better spent on KV. On a 32 GB
card, `dynamic` + drafter leaves roughly 10 GiB for KV and activations, which is
what `bench/scripts/ctx_vram_sweep.sh` exists to turn into a real number.

Disk: ~60 GiB (both quants, drafter, encoder, and bench artefacts).

## Layout

```
serving/
  llama_env.example.sh   config sourced by every script. Copy to llama_env.sh
  00_preflight.sh        VRAM, llama.cpp build, disk, toolchains — before downloading
  01_download_model.sh   GGUF + drafter into MODEL_DIR
  02_serve_llamacpp.sh   primary path: llama-server + DFlash
  02b_serve_vllm.sh      secondary path: vLLM + muse_glimmer parsers
  03_smoke.sh            /v1/models, generation, reasoning knob, tool call
bench/
  scripts/
    ctx_vram_sweep.sh      [rewritten] per-slot context that actually fits
    bench_throughput.py    [new] stdlib concurrency sweep, works on both servers
    spec_decode_accept.py  [rewritten] DFlash acceptance and decode tok/s
    reasoning_sweep.sh     [new] quality vs tokens across the four strengths
    run_coding_task.py     generation task -> files on disk (from cab)
    run_repeat.sh          N repetitions -> pass@1 (from cab)
    run_repair.sh          hand back the build error, regenerate (from cab)
    run_prompt_variants.sh prompt variant comparison (from cab)
    tool_call_fidelity.py  single-turn tool call JSON/schema/selection (from cab)
    agent_loop.py          multi-turn agent loop on a real sandbox (from cab)
  tasks/                   byte-identical to cab. Comparable to existing numbers
opencode/
  opencode.json.example  point OpenCode at the local server
docs/
  SETUP.md               host preparation through OpenCode
  RESUMING.md            handover to the next session
  reports/               measurement reports (empty)
results/                 artefacts and raw logs (commit summaries only)
```

Every document is bilingual: English at the default filename, Japanese at
`*.ja.md`. **Fix one and fix the other in the same commit.** A stale translation
is worse than none, because it disagrees with the code silently.

## Axes

cab's six, plus two inherited from deepseek-v4-flash-bench, plus one new.

| Axis | What it asks | Origin |
|---|---|---|
| Throughput | Single-stream tok/s, aggregate tok/s, TTFT | cab |
| VRAM / context | Per-slot context that fits next to the weights and drafter | cab (rewritten for llama.cpp) |
| pass@1 | Does the generated code build and test unmodified | cab |
| Instruction following | Does it honour the output format (file splitting) | cab |
| Tool calling | Tool call JSON validity, schema conformance, selection accuracy | cab |
| Agent completion | Does a multi-turn loop on real files finish | cab |
| Speculative decoding | Is DFlash actually accepting anything | deepseek-v4-flash-bench |
| OpenCode in practice | Does a real OpenCode session finish the task | deepseek-v4-flash-bench |
| **Reasoning strength** | **Quality vs tokens across low/medium/high/xhigh** | **new** |

## Measurement discipline

Three rules inherited from cab and deepseek-v4-flash-bench. All three were
learned by getting them wrong.

**Do not measure pass@1 with one attempt.** cab's first run had n=1 land
opposite to n=5 (Rust: n=1 pass, n=5 gave 0/5; Go: n=1 fail, n=5 gave 5/5).
Between-attempt variance is larger than the difference between quantisations.
Use `run_repeat.sh`.

**Align the sampling settings.** Compare without aligning them and you are
measuring sampling, not the model.

**When output looks wrong, suspect the harness first.** An episode once read as
"the Q2 quant is broken" and the real cause was a parser that could not read the
model's output format. Hit the raw API with `03_smoke.sh` and establish that the
model is fine before interpreting any harness result.

**Speculative decoding dies quietly.** When a drafter breaks, the output stays
correct and only the speed disappears, so nothing notices. Run
`spec_decode_accept.py` with `SPEC_MODE=dflash` and `SPEC_MODE=off` and compare.

Three more that this repository adds, all specific to this model.

**Never send `temperature: 0`.** The vLLM recipe states greedy decoding is not
supported on Muse Glimmer, and that identical requests at temperature 0 came
back with different lengths (70–86 tokens). cab's `tool_call_fidelity.py` and
`spec_decode_accept.py` both used temperature 0; both were changed here, and all
three drivers now refuse `--temperature 0` outright.

**Report both sampling profiles, or neither.** The model card says temp 1.0 /
top_p 0.95 / top_k 64. cab and deepseek-v4-flash-bench used 0.6 / 0.95 / 20. The
first is Glimmer at its intended operating point; only the second can be placed
in the same table as the existing columns. `SAMPLING_PROFILE=card|cab` selects,
and the output directory is named after it. **The two profiles flatter opposite
sides**, which is exactly why reporting one alone is a mistake with a direction.

**State the reasoning strength on every number.** Muse Glimmer has no
thinking on/off switch; effort is the line `Reasoning strength:
low|medium|high|xhigh` in the system prompt. deepseek-v4-flash-bench's M4
comparison is permanently asterisked because DeepSeek ran with zero reasoning
tokens against a Qwen column that spent ~80% of its output thinking. That
asterisk is avoidable here and `reasoning_sweep.sh` is how: it produces the
quality-vs-tokens curve, and identifies which strength lands in DeepSeek's
846–2,326 completion-token band so there is a **token-budget-matched** row to
compare.

## References

- [meta-models/Muse-Glimmer-30B](https://huggingface.co/meta-models/Muse-Glimmer-30B)
- [meta-models/Muse-Glimmer-30B-GGUF](https://huggingface.co/meta-models/Muse-Glimmer-30B-GGUF)
- [vLLM Recipes — Muse-Glimmer-30B](https://recipes.vllm.ai/meta-models/Muse-Glimmer-30B)
- [Introducing Muse Glimmer — Meta AI Research](https://research.meta.ai/blog/introducing-muse-glimmer-open-agentic-model)
- [Meta is back with Muse Glimmer — Hugging Face blog](https://huggingface.co/blog/muse-glimmer)
- [wonder-soft/deepseek-v4-flash-bench](https://github.com/wonder-soft/deepseek-v4-flash-bench) — the comparison target and the source of this harness
- [letusfly85/coding-agent-bench](https://github.com/letusfly85/coding-agent-bench) — the origin of the tasks and axes

## License

Apache-2.0. See `LICENSE`.
