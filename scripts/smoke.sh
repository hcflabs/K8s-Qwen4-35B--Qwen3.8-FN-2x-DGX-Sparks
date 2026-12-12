#!/usr/bin/env bash
# k8s-only smoke test through a kubectl port-forward to an instance Service (no
# SSH, no pod exec): /health, the served model in /v1/models, auth (401 without a
# key, the primary key accepted), a chat reply, response_format json_schema, a
# tool call, and a vision reply. Exit 0 = healthy.
#
# Usage: scripts/smoke.sh [-n NAMESPACE] -s SERVICE [--model NAME]
#                         [--service-port N] [--skip-vision]
# Env: API_KEY (bearer token; required for the auth checks), LOCAL_PORT (default 18000)
set -euo pipefail
NAMESPACE="inference"
SERVICE=""
MODEL=""
SERVICE_PORT=8000
PORT="${LOCAL_PORT:-18000}"
SKIP_VISION=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n) NAMESPACE="${2:?}"; shift 2 ;;
    -s) SERVICE="${2:?}"; shift 2 ;;
    --model) MODEL="${2:?}"; shift 2 ;;
    --service-port) SERVICE_PORT="${2:?}"; shift 2 ;;
    --skip-vision) SKIP_VISION=1; shift ;;
    -h | --help) sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "${SERVICE}" ]] || { echo "error: -s SERVICE is required" >&2; exit 2; }

kubectl port-forward -n "${NAMESPACE}" "svc/${SERVICE}" "${PORT}:${SERVICE_PORT}" >/dev/null 2>&1 &
PF=$!
trap 'kill ${PF} 2>/dev/null || true' EXIT
URL="http://127.0.0.1:${PORT}"
for _ in $(seq 1 30); do
  curl -fsS -o /dev/null --max-time 2 "${URL}/health" 2>/dev/null && break
  sleep 1
done
curl -fsS -o /dev/null --max-time 5 "${URL}/health" || { echo "FAIL: /health did not answer" >&2; exit 1; }
echo "OK: /health"

KEY="${API_KEY:-}"
auth=()
[[ -z "${KEY}" ]] || auth=(-H "Authorization: Bearer ${KEY}")

# /v1/models + resolve the model id
models="$(curl -fsS --max-time 10 "${auth[@]}" "${URL}/v1/models")" || { echo "FAIL: /v1/models" >&2; exit 1; }
[[ -n "${MODEL}" ]] || MODEL="$(printf '%s' "${models}" | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"][0]["id"])')"
printf '%s' "${models}" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert any(m["id"]=="'"${MODEL}"'" for m in d["data"]), "model not listed"' \
  || { echo "FAIL: ${MODEL} not in /v1/models" >&2; exit 1; }
echo "OK: /v1/models lists ${MODEL}"

# auth: 401 without a key (only meaningful when a key is configured)
if [[ -n "${KEY}" ]]; then
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${URL}/v1/models")"
  [[ "${code}" = 401 ]] || { echo "FAIL: /v1/models without a key returned ${code}, expected 401" >&2; exit 1; }
  echo "OK: 401 without a key"
fi

chat() { curl -fsS --max-time 120 "${auth[@]}" -H 'Content-Type: application/json' "${URL}/v1/chat/completions" -d "$1"; }

# a plain chat reply
reply="$(chat '{"model":"'"${MODEL}"'","messages":[{"role":"user","content":"Reply with the single word: pong"}],"max_tokens":16}')" \
  || { echo "FAIL: chat completion" >&2; exit 1; }
printf '%s' "${reply}" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["choices"][0]["message"].get("content") is not None' \
  || { echo "FAIL: empty chat reply" >&2; exit 1; }
echo "OK: chat completion"

# response_format json_schema (native constrained decoding)
rf="$(chat '{"model":"'"${MODEL}"'","messages":[{"role":"user","content":"What is the capital of France? Answer in JSON."}],"max_tokens":64,"response_format":{"type":"json_schema","json_schema":{"name":"answer","strict":true,"schema":{"type":"object","properties":{"capital":{"type":"string"}},"required":["capital"],"additionalProperties":false}}}}')" \
  || { echo "FAIL: response_format request" >&2; exit 1; }
printf '%s' "${rf}" | python3 -c 'import json,sys; d=json.load(sys.stdin); c=json.loads(d["choices"][0]["message"]["content"]); assert "capital" in c' \
  || { echo "FAIL: response_format did not return the schema JSON" >&2; exit 1; }
echo "OK: response_format json_schema"

# a tool call
tc="$(chat '{"model":"'"${MODEL}"'","messages":[{"role":"user","content":"What is the weather in Paris? Use the get_weather tool."}],"max_tokens":128,"tools":[{"type":"function","function":{"name":"get_weather","description":"Get current weather","parameters":{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}}}],"tool_choice":"auto"}')" \
  || { echo "FAIL: tool-call request" >&2; exit 1; }
printf '%s' "${tc}" | python3 -c 'import json,sys; d=json.load(sys.stdin); m=d["choices"][0]["message"]; assert m.get("tool_calls"), "no tool_calls emitted"' \
  || { echo "FAIL: model did not emit a tool call" >&2; exit 1; }
echo "OK: tool call"

# vision: a 1x1 red PNG data URL; assert the vision path produces a reply
if [[ "${SKIP_VISION}" -eq 0 ]]; then
  IMG="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
  vis="$(chat '{"model":"'"${MODEL}"'","messages":[{"role":"user","content":[{"type":"text","text":"Describe this image in one word."},{"type":"image_url","image_url":{"url":"'"${IMG}"'"}}]}],"max_tokens":16}')" \
    || { echo "FAIL: vision request" >&2; exit 1; }
  printf '%s' "${vis}" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["choices"][0]["message"].get("content") is not None' \
    || { echo "FAIL: empty vision reply" >&2; exit 1; }
  echo "OK: vision"
fi

echo "smoke passed: ${SERVICE} (${MODEL})"