#!/usr/bin/env python3
"""Measure what DFlash speculative decoding is actually buying on this model.

This axis does not exist in coding-agent-bench and is inherited from
deepseek-v4-flash-bench, where it earned its place: MTP was worth +36% there,
and the failure mode when a drafter breaks is that the OUTPUT STAYS CORRECT and
only the speed disappears. Nothing else in the harness notices.

DFlash is not a small autoregressive draft model. It is a block-diffusion
drafter that proposes an entire 16-token block per forward pass, which the main
model then verifies in parallel. Two consequences for this script:
  - acceptance is per block, so a low per-token acceptance rate can still be a
    large speedup, and a high one can be a small speedup. Wall-clock decode
    tok/s is the number that decides, not the ratio.
  - the only honest reading comes from running this twice, SPEC_MODE=dflash and
    SPEC_MODE=off, restarting the server in between.

Counters are read from two places, because the two servers report differently:
  llama-server : the `timings` object on the final SSE chunk (draft_n,
                 draft_n_accepted), present when -md is in use.
  vLLM         : Prometheus counters on /metrics.
Where neither is available we fall back to wall-clock decode tok/s, which is
what we actually care about anyway.

Note: no temperature-0 path. Greedy decoding is unsupported on this model, and
acceptance measured under an unsupported sampling mode would not describe any
run you would actually serve.

Stdlib only.
"""
import argparse
import json
import re
import statistics
import time
import urllib.request

PROMPTS = [
    "Write a Rust function that parses an RFC3339 timestamp into (year, month, day). No explanation.",
    "Explain in three sentences why block-diffusion drafters can accept more tokens per step than autoregressive ones.",
    "Write a Scala 3 http4s route that returns 201 with a Location header. Code only.",
    "List the first 30 primes as a JSON array. Output only the array.",
    "Refactor this into a fold: `var s = 0; for (x <- xs) s += x * x`. Code only.",
]


def get(url, timeout=10):
    with urllib.request.urlopen(url, timeout=timeout) as r:
        return r.read().decode("utf-8", "replace")


def scrape_vllm_metrics(base_url):
    """vLLM's speculative-decoding counters, if this build exposes them."""
    try:
        text = get(base_url.rstrip("/") + "/metrics")
    except Exception:
        return {}
    out = {}
    for key in ("spec_decode_num_accepted_tokens_total",
                "spec_decode_num_draft_tokens_total",
                "spec_decode_num_drafts_total"):
        # vLLM exports these as `vllm:spec_decode_...`. Anchoring on the bare
        # name matches nothing and acceptance silently comes back as None,
        # which reads as "this build has no counters" when it does have them.
        m = re.search(rf"^(?:vllm:)?{key}(?:\{{[^}}]*\}})?\s+([0-9.eE+]+)$",
                      text, re.MULTILINE)
        if m:
            out[key] = float(m.group(1))
    return out


def one(base_url, model, prompt, max_tokens, temperature, top_p, top_k, reasoning):
    # Reasoning strength rides in chat_template_kwargs, not a hand-written
    # system line, which the template's own appended line overrides. See
    # run_coding_task.reasoning_kwargs for the measurements.
    messages = [{"role": "user", "content": prompt}]
    body = {
        "model": model,
        "messages": messages,
        "temperature": temperature, "top_p": top_p, "top_k": top_k,
        "max_tokens": max_tokens,
        "stream": True,
        "stream_options": {"include_usage": True},
    }
    if reasoning and reasoning != "off":
        body["chat_template_kwargs"] = {"reasoning_strength": reasoning}
    req = urllib.request.Request(
        base_url.rstrip("/") + "/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "Authorization": "Bearer no-key"},
    )
    ttft, n, usage, timings = None, 0, {}, {}
    t0 = time.perf_counter()
    with urllib.request.urlopen(req, timeout=1800) as resp:
        for raw in resp:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            if payload == "[DONE]":
                break
            try:
                chunk = json.loads(payload)
            except json.JSONDecodeError:
                continue
            if chunk.get("usage"):
                usage = chunk["usage"]
            if chunk.get("timings"):
                timings.update(chunk["timings"])
            for ch in chunk.get("choices", []):
                d = ch.get("delta") or {}
                if d.get("content") or d.get("reasoning_content"):
                    n += 1
                    if ttft is None:
                        ttft = time.perf_counter() - t0
    total = time.perf_counter() - t0
    completion = usage.get("completion_tokens") or timings.get("predicted_n") or n
    decode_s = max(total - (ttft or 0), 1e-6)
    r = {
        "ttft_s": round(ttft, 3) if ttft else None,
        "total_s": round(total, 3),
        "completion_tokens": completion,
        # Decode-only rate: excludes prefill, so it is the number speculative
        # decoding is supposed to move.
        "decode_tok_s": round(completion / decode_s, 2),
    }
    # llama-server's per-request draft counters. Present only when -md is set,
    # so their absence on a SPEC_MODE=dflash run means the drafter did not load
    # — check the server log rather than reporting acceptance as zero.
    if "draft_n" in timings:
        r["draft_n"] = timings.get("draft_n")
        r["draft_n_accepted"] = timings.get("draft_n_accepted")
        if timings.get("draft_n"):
            r["acceptance_rate"] = round(timings["draft_n_accepted"] / timings["draft_n"], 4)
    return r


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8080")
    ap.add_argument("--model", default="muse-glimmer-30B")
    ap.add_argument("--max-tokens", type=int, default=512)
    ap.add_argument("--temperature", type=float, default=1.0)
    ap.add_argument("--top-p", type=float, default=0.95)
    ap.add_argument("--top-k", type=int, default=64)
    # Deliberation tokens are decoded the same way as answer tokens, so the
    # drafter's effect shows up regardless. "low" keeps each probe short.
    ap.add_argument("--reasoning-strength", default="low",
                    choices=["low", "medium", "high", "xhigh", "off"])
    ap.add_argument("--label", required=True, help="e.g. dflash15 / off")
    ap.add_argument("--out", default=None)
    args = ap.parse_args()
    if args.temperature == 0:
        raise SystemExit("refusing temperature=0: greedy decoding is unsupported on this model")

    before = scrape_vllm_metrics(args.base_url)
    runs = []
    for i, p in enumerate(PROMPTS, 1):
        r = one(args.base_url, args.model, p, args.max_tokens,
                args.temperature, args.top_p, args.top_k, args.reasoning_strength)
        r["prompt_index"] = i
        runs.append(r)
        acc = r.get("acceptance_rate")
        print(f"  [{i}/{len(PROMPTS)}] {r['decode_tok_s']:>7} tok/s decode  "
              f"ttft={r['ttft_s']}s  n={r['completion_tokens']}"
              + (f"  accept={acc}" if acc is not None else ""), flush=True)
    after = scrape_vllm_metrics(args.base_url)

    rates = [r["decode_tok_s"] for r in runs]
    result = {
        "label": args.label,
        "reasoning_strength": args.reasoning_strength,
        "decode_tok_s_median": round(statistics.median(rates), 2),
        "decode_tok_s_mean": round(statistics.fmean(rates), 2),
        "runs": runs,
    }

    # Prefer the per-request llama-server counters; fall back to vLLM's.
    d_tot = sum(r.get("draft_n") or 0 for r in runs)
    a_tot = sum(r.get("draft_n_accepted") or 0 for r in runs)
    if d_tot:
        result["draft_tokens"] = d_tot
        result["accepted_tokens"] = a_tot
        result["acceptance_rate"] = round(a_tot / d_tot, 4)
        result["counter_source"] = "llama-server timings"
    else:
        draft = after.get("spec_decode_num_draft_tokens_total", 0) - before.get("spec_decode_num_draft_tokens_total", 0)
        acc = after.get("spec_decode_num_accepted_tokens_total", 0) - before.get("spec_decode_num_accepted_tokens_total", 0)
        drafts = after.get("spec_decode_num_drafts_total", 0) - before.get("spec_decode_num_drafts_total", 0)
        if draft > 0:
            result["draft_tokens"] = draft
            result["accepted_tokens"] = acc
            result["acceptance_rate"] = round(acc / draft, 4)
            result["counter_source"] = "vllm /metrics"
            if drafts > 0:
                # Extra tokens won per verification step — the figure that maps
                # to wall-clock speedup, unlike the raw acceptance rate.
                result["accepted_per_draft_step"] = round(acc / drafts, 3)
        else:
            result["acceptance_rate"] = None
            result["note"] = ("no draft counters from either source — either the drafter "
                              "is not loaded, or this build does not report them. Compare "
                              "decode_tok_s against the SPEC_MODE=off run and check the "
                              "server log for the draft model load line.")

    print(json.dumps(result, indent=2))
    if args.out:
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump(result, f, indent=2)


if __name__ == "__main__":
    main()
