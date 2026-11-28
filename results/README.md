# results/

**English** | [日本語](README.ja.md)

Benchmark artefacts. Currently empty — nothing has been measured.

## What is committed

| | |
|---|---|
| `YYYY-MM-DD-<topic>-results.tgz` | **one archive per measurement run, via git-lfs** |
| loose raw logs, build output | **gitignored** — do not commit these unpacked |

This policy is inherited from deepseek-v4-flash-bench, where it was changed
mid-project after the first run's raw artefacts were destroyed with the pod,
forcing the report's tables to be transcribed from terminal scrollback. An
archive is cheap; losing the evidence behind a published number is not.

Archive contents, per run: the raw model responses (`raw/answer.md`,
`raw/reasoning.md`), the extracted sources that were actually built, the full
`verify.log` for every trial, `metrics.json`, and the run logs. **Build output
is excluded** — in the predecessor repo the Rust `target/` dirs alone were
1.6 GB against 22 MB for everything else.

Set up git-lfs before the first archive:

```bash
git lfs install
git lfs track "*.tgz"
git add .gitattributes
```

**Copy `$BENCH_OUT` off the host before you tear it down.** Nothing in this
directory can be reconstructed afterwards.

## Conditions every committed number must carry

`bench/scripts/run_all.sh` prints this block as step 0/4 — copy it verbatim.

- llama.cpp build number (`llama-server --version`)
- `QUANT` (which GGUF file), and `WITH_MMPROJ`
- `SPEC_MODE` and `SPEC_DRAFT_N_MAX`
- `CTX_TOTAL` / `N_PARALLEL`, **and the resulting per-slot context**
- `SAMPLING_PROFILE` and the actual `TEMP` / `TOP_P` / `TOP_K` / `MAX_TOKENS`
- `REASONING_STRENGTH`
- number of trials, n

The last two are the ones this repository adds, and they are the two that a
reader coming from the DeepSeek or Qwen tables will not think to ask for.
Omitting either makes the row look comparable when it is not.

**A number without its conditions cannot be reproduced.**
