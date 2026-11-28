#!/usr/bin/env python3
"""Serving throughput across concurrency levels, against any OpenAI-compatible
endpoint.

deepseek-v4-flash-bench used `vllm bench serve` for this. That tool is not
available on the llama.cpp path and it also loads the tokenizer by repo id,
which fails for a served-name that is not a HuggingFace repo. This is a
stdlib replacement so the same numbers can be taken from both servers and
compared to each other.

Two numbers matter for the OpenCode question and they are different:
  - single-stream tok/s  -> how fast one agent turn feels
  - aggregate tok/s      -> how many agents the box can host
A 30B on one consumer card is expected to lose the second badly to a 284B on
two RTX PRO 6000s. Whether it loses the first is the actual question.

Concurrency here is bounded by the server's -np slots. Requesting concurrency 8
against `-np 4` does not measure 8-way concurrency: four requests queue, and the
aggregate figure flattens for a reason that has nothing to do with the GPU. The
script warns when concurrency exceeds --slots.

Stdlib only.
"""
import argparse
import json
import statistics
import threading
import time
import urllib.request

PROMPT = ("Write a detailed technical explanation of how a block-diffusion "
          "speculative decoder differs from an autoregressive draft model. "
          "Cover the verification step, the acceptance criterion, and why the "
          "block size bounds the maximum speedup. Be thorough.")


def one(base_url, model, max_tokens, temperature, top_p, top_k, reasoning):
    # Reasoning strength rides in chat_template_kwargs, not a hand-written
    # system line: the template appends its own `Reasoning strength: <x>.`
    # (default 'high') after any system content, which overrides ours. See
    # run_coding_task.reasoning_kwargs for the measurements.
    messages = [{"role": "user", "content": PROMPT}]
    body = {"model": model, "messages": messages, "temperature": temperature,
            "top_p": top_p, "top_k": top_k, "max_tokens": max_tokens,
            "stream": True, "stream_options": {"include_usage": True}}
    if reasoning and reasoning != "off":
        body["chat_template_kwargs"] = {"reasoning_strength": reasoning}
    req = urllib.request.Request(
        base_url.rstrip("/") + "/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json", "Authorization": "Bearer no-key"})
    ttft, n, usage = None, 0, {}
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
            for ch in chunk.get("choices", []):
                d = ch.get("delta") or {}
                if d.get("content") or d.get("reasoning_content"):
                    n += 1
                    if ttft is None:
                        ttft = time.perf_counter() - t0
    total = time.perf_counter() - t0
    completion = usage.get("completion_tokens") or n
    return {"ttft_s": ttft, "total_s": total, "completion_tokens": completion,
            "tok_s": completion / max(total - (ttft or 0), 1e-6)}


def level(base_url, model, conc, reqs, max_tokens, sampling, reasoning):
    results, lock = [], threading.Lock()

    def worker():
        for _ in range(reqs // conc):
            try:
                r = one(base_url, model, max_tokens, *sampling, reasoning)
            except Exception as e:                                  # noqa: BLE001
                r = {"error": str(e)[:200]}
            with lock:
                results.append(r)

    # Wall clock spans the whole level, so aggregate throughput includes any
    # queueing. That is the point: it is what a fleet of agents would see.
    threads = [threading.Thread(target=worker) for _ in range(conc)]
    t0 = time.perf_counter()
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    wall = time.perf_counter() - t0

    ok = [r for r in results if "error" not in r]
    if not ok:
        return {"concurrency": conc, "errors": len(results), "note": "all requests failed"}
    toks = sum(r["completion_tokens"] for r in ok)
    return {
        "concurrency": conc,
        "requests": len(ok),
        "errors": len(results) - len(ok),
        "wall_s": round(wall, 2),
        "aggregate_tok_s": round(toks / wall, 2),
        "per_stream_tok_s_median": round(statistics.median(r["tok_s"] for r in ok), 2),
        "ttft_s_median": round(statistics.median(r["ttft_s"] for r in ok if r["ttft_s"]), 3),
        "ttft_s_max": round(max(r["ttft_s"] for r in ok if r["ttft_s"]), 3),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8080")
    ap.add_argument("--model", default="muse-glimmer-30B")
    ap.add_argument("--concurrency", default="1,2,4,8")
    ap.add_argument("--slots", type=int, default=4, help="the server's -np value")
    ap.add_argument("--requests-per-level", type=int, default=8)
    ap.add_argument("--max-tokens", type=int, default=1024)
    ap.add_argument("--temperature", type=float, default=1.0)
    ap.add_argument("--top-p", type=float, default=0.95)
    ap.add_argument("--top-k", type=int, default=64)
    # Deliberation would dominate the token count and make the throughput
    # figure depend on the reasoning setting rather than the server. Keep this
    # axis at "low" and vary it deliberately in reasoning_sweep.sh instead.
    ap.add_argument("--reasoning-strength", default="low",
                    choices=["low", "medium", "high", "xhigh", "off"])
    ap.add_argument("--out", default=None)
    a = ap.parse_args()
    if a.temperature == 0:
        raise SystemExit("refusing temperature=0: greedy decoding is unsupported on this model")

    rows = []
    for c in [int(x) for x in a.concurrency.split(",")]:
        if c > a.slots:
            print(f"!! concurrency {c} > server slots {a.slots}: "
                  f"{c - a.slots} request(s) will queue, not run concurrently")
        reqs = max(a.requests_per_level, c)
        print(f"##### concurrency={c} ({reqs} requests) #####", flush=True)
        row = level(a.base_url, a.model, c, reqs, a.max_tokens,
                    (a.temperature, a.top_p, a.top_k), a.reasoning_strength)
        print(json.dumps(row), flush=True)
        rows.append(row)

    print("\n=== summary ===")
    print(f"{'conc':>5} {'agg tok/s':>11} {'per-stream':>11} {'ttft med':>9} {'ttft max':>9} {'err':>4}")
    for r in rows:
        f = lambda v: f"{v:.1f}" if isinstance(v, (int, float)) else "-"
        print(f"{r['concurrency']:>5} {f(r.get('aggregate_tok_s')):>11} "
              f"{f(r.get('per_stream_tok_s_median')):>11} {f(r.get('ttft_s_median')):>9} "
              f"{f(r.get('ttft_s_max')):>9} {r.get('errors', 0):>4}")
    if a.out:
        with open(a.out, "w", encoding="utf-8") as fh:
            json.dump({"slots": a.slots, "reasoning_strength": a.reasoning_strength,
                       "levels": rows}, fh, indent=2)


if __name__ == "__main__":
    main()
