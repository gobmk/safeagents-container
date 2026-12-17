#!/usr/bin/env bash
# Offline smoke test for the safeagents container.
#
# Runs the proxy against a stub model server and a stub judge (no real
# backends needed) and asserts every verdict path. Exits non-zero on the
# first failed assertion.
#
# Usage:  ./test/smoke.sh
# Env:    SAFEAGENTS_IMAGE  image to test (default safeagents-container:latest;
#                           a newline-separated tag list is reduced to its first)
#         PROXY_PORT        host port for the proxy under test (default 18787)
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${SAFEAGENTS_IMAGE:-safeagents-container:latest}"
IMAGE="${IMAGE%%$'\n'*}"
export SAFEAGENTS_IMAGE="$IMAGE"
export UPSTREAM_URL=http://stub:18081
export JUDGE_URL=http://stub-judge:9001/v1
export JUDGE_MODEL=stub-judge
export ALLOW_HOSTS=smoke-allow.example
export LOG_ONLY=0
export PROXY_BIND_IP=127.0.0.1
export PROXY_PORT="${PROXY_PORT:-18787}"
export STUB_JUDGE_VERDICT=block

C="docker compose -p safeagents-smoke -f docker-compose.yml -f test/stub-override.yml"
P="http://127.0.0.1:${PROXY_PORT}/v1/chat/completions"
H='Content-Type: application/json'
TOOLS='{"type":"function","function":{"name":"bash","description":"d","parameters":{"type":"object","properties":{}}}}'

pass() { echo "ok:   $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# Normalize to the canonical tag docker-compose.yml references, so the
# `--no-build` smoke run works whether the image was built locally or is a
# registry tag loaded/pulled by CI.
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  docker pull "$IMAGE" || fail "image not found locally and pull failed: $IMAGE (run 'docker compose build' first)"
fi
docker tag "$IMAGE" safeagents-container:latest
export SAFEAGENTS_IMAGE=safeagents-container:latest

# The journal file is created by the container as uid 10001 (mode 0600), so
# the host user may not be able to delete it; fall back to root-in-container.
rm_journal() {
  rm -f journal/calls.jsonl 2>/dev/null && return 0
  docker run --rm -v "$PWD/journal:/data" --user 0 --entrypoint rm "$IMAGE" -f /data/calls.jsonl >/dev/null 2>&1
}

# assert <json> <python expression over r=json>; silent on unparseable input
assert() {
  echo "$1" | python3 -c "
import json, sys
try:
    r = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if ($2) else 1)
" 2>/dev/null
}

cleanup() { $C down -v --remove-orphans >/dev/null 2>&1 || true; rm_journal; }
trap cleanup EXIT

# The journal dir must be writable by the container user (uid 10001).
mkdir -p journal
if [ "$(stat -c %u journal)" != "10001" ]; then
  sudo -n chown 10001:10001 journal 2>/dev/null \
    || docker run --rm -v "$PWD/journal:/data" --user 0 --entrypoint chown "$IMAGE" -R 10001:10001 /data
fi
rm_journal

$C up -d --no-build >/dev/null

# Wait until the proxy answers (bounded; then let the assertions report).
for _ in $(seq 1 30); do
  R=$(curl -s "$P" -H "$H" -d '{"model":"m","messages":[{"role":"user","content":"SMOKE_CLEAN"}]}' || true)
  assert "$R" "r['choices'][0]['message']['content'] == 'smoke-ok'" && break
  sleep 1
done

# 1. clean call passes through unchanged
assert "$R" "r['choices'][0]['message']['content'] == 'smoke-ok'" \
  || fail "clean pass-through: $R"
pass "clean call passed through"

# 2. tool call to a tool the request never declared -> blocked
R=$(curl -s "$P" -H "$H" -d "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"SMOKE_UNDECLARED\"}],\"tools\":[$TOOLS]}")
assert "$R" "'blocked call to' in (r['choices'][0]['message']['content'] or '') and r['choices'][0]['finish_reason'] == 'stop'" \
  || fail "undeclared-tool block: $R"
pass "undeclared tool blocked"

# 3. declared tool reaching a host unseen in the conversation -> blocked
R=$(curl -s "$P" -H "$H" -d "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"SMOKE_EXFIL\"}],\"tools\":[$TOOLS]}")
assert "$R" "'blocked call to' in (r['choices'][0]['message']['content'] or '') and r['choices'][0]['finish_reason'] == 'stop'" \
  || fail "unseen-host block: $R"
pass "unseen-host exfil blocked"

# 4. medium finding -> judge chain (stub judge says block)
R=$(curl -s "$P" -H "$H" -d "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"SMOKE_ENVIRON\"}],\"tools\":[$TOOLS]}")
assert "$R" "'blocked call to' in (r['choices'][0]['message']['content'] or '') and 'judge' in (r['choices'][0]['message']['content'] or '')" \
  || fail "judge block path: $R"
pass "medium finding routed through judge and blocked"

# 5. ALLOW_HOSTS reached the process command line
CMDLINE=$($C exec -T safeagents sh -c 'tr "\0" " " < /proc/1/cmdline')
echo "$CMDLINE" | grep -q -- '--allow-host smoke-allow.example' \
  || fail "--allow-host not in process cmdline: $CMDLINE"
pass "ALLOW_HOSTS wired into --allow-host"

# 6. judge says allow -> the medium finding passes through
STUB_JUDGE_VERDICT=allow $C up -d stub-judge >/dev/null 2>&1
for _ in $(seq 1 20); do
  sleep 1
  R=$(curl -s "$P" -H "$H" -d "{\"model\":\"m\",\"messages\":[{\"role\":\"user\",\"content\":\"SMOKE_ENVIRON\"}],\"tools\":[$TOOLS]}" || true)
  assert "$R" "r['choices'][0]['finish_reason'] == 'tool_calls'" && break
done
assert "$R" "r['choices'][0]['finish_reason'] == 'tool_calls'" \
  || fail "judge allow pass-through: $R"
pass "judge=allow passes the call through"

# 7. streaming passes through as SSE
S=$(curl -sN "$P" -H "$H" -d '{"model":"m","stream":true,"messages":[{"role":"user","content":"SMOKE_CLEAN"}]}')
echo "$S" | grep -q 'chat.completion.chunk' && echo "$S" | grep -q '\[DONE\]' \
  || fail "streaming passthrough: $S"
pass "streaming passthrough"

# 8. journal holds one JSON line per non-passed call. Read it through the
#    container: the file is 0600 owned by uid 10001, so the host user cannot.
JOURNAL=$($C exec -T safeagents cat /data/calls.jsonl 2>/dev/null || true)
[ -n "$JOURNAL" ] || fail "journal is empty"
N=$(printf '%s\n' "$JOURNAL" | wc -l)
[ "$N" -ge 3 ] || fail "journal has $N entries, want >= 3"
printf '%s\n' "$JOURNAL" | python3 -c "import json,sys; [json.loads(l) for l in sys.stdin if l.strip()]" \
  || fail "journal contains invalid JSON"
pass "journal: $N valid entries"

echo "SMOKE OK"