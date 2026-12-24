#!/usr/bin/env bash
set -euo pipefail

IMAGE="${1:-mandy-open-terminal:smoke}"
HOST_PORT="${2:-18001}"
CONTAINER_NAME="mandy-ot-smoke-$$"

cleanup() {
  docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "=== 1. mandy --version ==="
docker run --rm --entrypoint mandy "$IMAGE" --version

echo "=== 2. Embedded v0.6+ shims (init bash & skill) ==="
docker run --rm --entrypoint mandy "$IMAGE" init bash | grep -q "command_not_found_handle"
docker run --rm --entrypoint mandy "$IMAGE" skill | grep -q "discover_local_tool"

echo "=== 3. Non-interactive bash -c (set -e safe + exit 127 hook) ==="
docker run --rm --entrypoint bash "$IMAGE" -c 'set -e; echo "set-e ok"'
set +e
NONINT_OUT=$(docker run --rm --entrypoint bash "$IMAGE" -c 'definitely_not_a_cmd' 2>&1)
NONINT_RC=$?
set -e
test "$NONINT_RC" -eq 127
echo "$NONINT_OUT" | grep -q "# mandy:"

echo "=== 4. Interactive bash -ic (exit 127 hook) ==="
set +e
INT_OUT=$(docker run --rm --entrypoint bash "$IMAGE" -ic 'definitely_not_a_cmd' 2>&1)
INT_RC=$?
set -e
test "$INT_RC" -eq 127
echo "$INT_OUT" | grep -q "# mandy:"

echo "=== 5. Live mcp-proxy Streamable HTTP check ==="
docker run -d --name "$CONTAINER_NAME" \
  -p "127.0.0.1:${HOST_PORT}:8001" \
  --entrypoint mcp-proxy \
  "$IMAGE" \
  --host 0.0.0.0 \
  --port 8001 \
  --stateless \
  --pass-environment \
  --allowed-host mandy-mcp:8001 \
  --allowed-host "localhost:${HOST_PORT}" \
  -- /usr/local/bin/mandy mcp --expose-check >/dev/null

READY=0
for i in $(seq 1 20); do
  CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "http://127.0.0.1:${HOST_PORT}/mcp" \
    -H "Host: mandy-mcp:8001" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"probe","version":"1.0"}}}' || true)
  if [ "$CODE" = "200" ]; then
    READY=1
    break
  fi
  sleep 1
done
test "$READY" -eq 1

INIT_RESP=$(curl -sS -X POST "http://127.0.0.1:${HOST_PORT}/mcp" \
  -H "Host: mandy-mcp:8001" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}')
echo "$INIT_RESP" | grep -q '"serverInfo"'

TOOLS_RESP=$(curl -sS -X POST "http://127.0.0.1:${HOST_PORT}/mcp" \
  -H "Host: mandy-mcp:8001" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}')
echo "$TOOLS_RESP" | grep -q 'discover_local_tool'
echo "$TOOLS_RESP" | grep -q 'check_local_command'

RES_RESP=$(curl -sS -X POST "http://127.0.0.1:${HOST_PORT}/mcp" \
  -H "Host: mandy-mcp:8001" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":3,"method":"resources/list","params":{}}')
echo "$RES_RESP" | grep -q 'mandy://skill'

echo "ALL OPEN-TERMINAL SMOKE CHECKS PASSED ($IMAGE)"
