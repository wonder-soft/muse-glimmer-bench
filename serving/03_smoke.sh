#!/usr/bin/env bash
# Prove the endpoint works before blaming the model for anything the harness did.
#
# Inherited rule from coding-agent-bench: garbled output was once attributed to
# a Q2 quant when the real cause was a parser that could not read the model's
# output format. Always hit the raw API first.
#
# Note the absence of "temperature": 0 anywhere below. The vLLM recipe for this
# model states greedy decoding is not supported and that identical temperature-0
# requests came back with different lengths, so a temperature-0 smoke test can
# fail for reasons that have nothing to do with the server being wrong.
set -uo pipefail
cd "$(dirname "$0")"
[ -f llama_env.sh ] && . ./llama_env.sh || . ./llama_env.example.sh
BASE="http://127.0.0.1:$PORT"

SYS="Reasoning strength: $REASONING_STRENGTH"

echo "== /v1/models =="
curl -s "$BASE/v1/models" | python3 -m json.tool || exit 1

echo
echo "== single completion (reasoning strength: $REASONING_STRENGTH) =="
curl -s "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "{
  \"model\": \"$SERVED_NAME\",
  \"messages\": [{\"role\":\"system\",\"content\":\"$SYS\"},
                 {\"role\":\"user\",\"content\":\"Reply with exactly: PONG\"}],
  \"max_tokens\": 512, \"temperature\": $TEMP, \"top_p\": $TOP_P, \"top_k\": $TOP_K
}" | python3 -c '
import json,sys
d=json.load(sys.stdin)
m=d["choices"][0]["message"]
print("content  :", repr(m.get("content"))[:300])
print("reasoning:", repr(m.get("reasoning_content"))[:300])
print("usage    :", d.get("usage"))
'

echo
echo "== reasoning strength actually does something =="
# The whole point of the reasoning axis is that this knob moves. If low and
# xhigh produce the same completion_tokens on a problem that needs thought, the
# system-prompt line is not reaching the template and every reasoning-swept
# number in the report is meaningless.
for S in low xhigh; do
  N=$(curl -s "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "{
    \"model\": \"$SERVED_NAME\",
    \"messages\": [{\"role\":\"system\",\"content\":\"Reasoning strength: $S\"},
                   {\"role\":\"user\",\"content\":\"A train leaves A at 14:05 going 82 km/h. Another leaves B, 400 km away, at 14:35 going 118 km/h toward A. At what clock time do they meet? Show your working.\"}],
    \"max_tokens\": 8000, \"temperature\": $TEMP, \"top_p\": $TOP_P, \"top_k\": $TOP_K
  }" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("usage",{}).get("completion_tokens"))')
  echo "  reasoning strength=$S -> completion_tokens=$N"
done
echo "  If those two numbers are close, the knob is not wired up. See docs/SETUP.md."

echo
echo "== tool call round-trip =="
curl -s "$BASE/v1/chat/completions" -H 'Content-Type: application/json' -d "{
  \"model\": \"$SERVED_NAME\",
  \"messages\": [{\"role\":\"system\",\"content\":\"$SYS\"},
                 {\"role\":\"user\",\"content\":\"What is the weather in Tokyo? Use the tool.\"}],
  \"tools\": [{\"type\":\"function\",\"function\":{\"name\":\"get_weather\",
    \"description\":\"Get weather for a city\",
    \"parameters\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}}}],
  \"max_tokens\": 2048, \"temperature\": $TEMP, \"top_p\": $TOP_P, \"top_k\": $TOP_K
}" | python3 -c '
import json,sys
d=json.load(sys.stdin)
msg=d["choices"][0]["message"]
tc=(msg.get("tool_calls") or [])
print("tool_calls:", json.dumps(tc, indent=2)[:600] or "NONE")
if not tc:
    print("content   :", repr(msg.get("content"))[:400])
'

echo
echo "If tool_calls came back NONE:"
echo "  llama.cpp -> --jinja is missing, or the build is older than b$LLAMA_MIN_BUILD."
echo "  vLLM      -> needs --enable-auto-tool-choice --tool-call-parser $VLLM_TOOL_PARSER."
echo "Look at the printed content: this model emits an XML-style call, so seeing"
echo "the call as plain text means the parser is absent, not that the model failed."
