# OpenCode against local Muse Glimmer

[**English**](README.md) | [日本語](README.ja.md)

`agent_loop.py` measures a loop we wrote. This measures the loop a real client
drives. They fail differently, and when they disagree the disagreement is the
finding: it separates "the model cannot do this" from "the client's scaffolding
does not suit this model".

## Setup

```bash
cp opencode.json.example opencode.json     # gitignored
export LLAMA_API_KEY=dummy                 # llama-server ignores it; the SDK requires one
opencode
```

Then `/models` and pick `glimmer-local/muse-glimmer-30B`.

`limit.context` must be the **per-slot** context, i.e. `CTX_TOTAL / N_PARALLEL`,
not `CTX_TOTAL`. See `bench/scripts/ctx_vram_sweep.sh` — llama.cpp shares `-c`
across `-np` slots, and putting the total here makes OpenCode send requests the
server silently truncates from the left.

## Reasoning strength

There is no field for it. Effort is a line in the system prompt
(`Reasoning strength: low|medium|high|xhigh`), so with OpenCode it goes in
`AGENTS.md` or the instructions for the agent you are running. Record which
value was in effect — a session run at `low` is not comparable to a bench run at
`high`, and nothing in the transcript will tell you afterwards.

## What to measure

Run the **same tasks** as `bench/scripts/agent_loop.py`
(`bench/tasks/agent-fix-bug`, `bench/tasks/agent-multi-bug`) so the two are
directly comparable.

| | |
|---|---|
| Completion | Does the task finish, judged by the task's own `verify.sh`, not by the model saying it is done |
| Turns | Compared against `agent_loop.py` on the same task |
| Malformed tool calls | OpenCode retries some of these silently — check the server log, not just the UI |
| Perceived latency | Time to first visible token per turn |
| Context growth | Where the session lands against the 131,072-token per-slot window |

## Recording it

A screen recording is evidence of nothing measurable, but it is worth having
alongside the numbers — deepseek-v4-flash-bench keeps one under `assets/`. Put
any capture in `assets/` and commit it with git-lfs. **Blur or avoid anything
host-specific in frame**: endpoint URLs, tokens, internal hostnames.
