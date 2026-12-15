#!/usr/bin/env bash
set -euo pipefail

DEPLOY_HOST="${DEPLOY_HOST:-ubuntu-dev}"
MANDY_REPO_DIR="${MANDY_REPO_DIR:-$HOME/dev/mandy}"
OT_DIR="${OT_DIR:-/srv/open-terminal}"
MANDY_MCP_URL="${MANDY_MCP_URL:-http://192.168.9.201:8001/mcp}"
OPEN_WEBUI_URL="${OPEN_WEBUI_URL:-http://192.168.9.8:3010}"
OP_OPEN_WEBUI_ITEM="${OP_OPEN_WEBUI_ITEM:-open-webui-api}"
OP_VAULT="${OP_VAULT:-dev}"
OPEN_WEBUI_SKILL_ID="${OPEN_WEBUI_SKILL_ID:-mandy-ubuntu-discovery}"
OPEN_WEBUI_SKILL_NAME="${OPEN_WEBUI_SKILL_NAME:-Mandy OS Discovery & Guardrail}"

BRANCH="dev"
WITH_BASH_CNF=0
ROLLBACK=0
SKIP_BUILD=0
SKIP_OPENWEBUI=0
DRY_RUN=0
LOCAL_MODE=0
ORIG_ARGS=("$@")

usage() {
  cat <<'EOF'
Usage: deploy-openwebui-dev.sh [options]

Deploy Mandy from a git branch (default: dev) on ubuntu-dev into the live
Open Terminal MCP container (mandy-mcp) and sync the runtime skill + MCP
tool schemas into Open WebUI via its REST API.

Options:
  --branch <name>     Git branch to deploy (default: dev)
  --with-bash-cnf     Also install adapters/bash/mandy-cnf.sh into Open Terminal .bashrc
  --rollback          Restore mandy-bin.prev, SKILL.md.prev, and previous Open WebUI skill
  --skip-build        Skip `make mandy` (use existing native binary in repo)
  --skip-openwebui    Only update mandy-bin / mandy-mcp; skip Open WebUI REST API sync
  --dry-run           Print planned actions and check git/host state without mutating
  --local             Run locally without SSH-forwarding to DEPLOY_HOST
  -h, --help          Show this help message

Environment overrides:
  DEPLOY_HOST         SSH host for build & Open Terminal (default: ubuntu-dev)
  MANDY_REPO_DIR      Repo path on DEPLOY_HOST (default: $HOME/dev/mandy)
  OT_DIR              Open Terminal stack dir (default: /srv/open-terminal)
  MANDY_MCP_URL       Live MCP URL to probe (default: http://192.168.9.201:8001/mcp)
  OPEN_WEBUI_URL      Open WebUI base URL (default: http://192.168.9.8:3010)
  OPEN_WEBUI_API_KEY  Admin API key (if unset, read from 1Password item below)
  OP_OPEN_WEBUI_ITEM  1Password item title/ID (default: open-webui-api)
  OP_VAULT            1Password vault (default: dev)
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --branch)
      [ "$#" -ge 2 ] || { echo "Error: --branch requires a value" >&2; exit 1; }
      BRANCH="$2"
      shift 2
      ;;
    --with-bash-cnf)
      WITH_BASH_CNF=1
      shift
      ;;
    --rollback)
      ROLLBACK=1
      shift
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --skip-openwebui)
      SKIP_OPENWEBUI=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --local)
      LOCAL_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

CURRENT_HOST="$(hostname -s 2>/dev/null || hostname)"
if [ "$LOCAL_MODE" -eq 0 ] && [ "$CURRENT_HOST" != "$DEPLOY_HOST" ]; then
  echo "Forwarding deploy to ${DEPLOY_HOST} (current host: ${CURRENT_HOST})..."
  REMOTE_ENV=""
  for var in OPEN_WEBUI_URL OPEN_WEBUI_API_KEY OP_OPEN_WEBUI_ITEM MANDY_MCP_URL OP_VAULT; do
    if [ -n "${!var:-}" ]; then
      REMOTE_ENV+="${var}=$(printf '%q' "${!var}") "
    fi
  done
  REMOTE_ARGS=""
  for arg in "${ORIG_ARGS[@]}"; do
    REMOTE_ARGS+=" $(printf '%q' "$arg")"
  done
  exec ssh "$DEPLOY_HOST" "${REMOTE_ENV}bash -s -- --local${REMOTE_ARGS}" < "$0"
fi

resolve_openwebui_key() {
  if [ -n "${OPEN_WEBUI_API_KEY:-}" ]; then
    return 0
  fi

  if [ -z "${OP_SERVICE_ACCOUNT_TOKEN:-}" ] && [ -r "$HOME/.zshrc" ]; then
    eval "$(grep -m1 'export OP_SERVICE_ACCOUNT_TOKEN=' "$HOME/.zshrc" || true)"
  fi

  if command -v op >/dev/null 2>&1; then
    local val=""
    for field in "label=api_key" "label=credential" "label=password"; do
      val="$(op item get "$OP_OPEN_WEBUI_ITEM" --vault="$OP_VAULT" --fields "$field" --reveal </dev/null 2>/dev/null || true)"
      if [ -n "$val" ]; then
        OPEN_WEBUI_API_KEY="$val"
        export OPEN_WEBUI_API_KEY
        return 0
      fi
    done
  fi

  cat >&2 <<EOF
Error: OPEN_WEBUI_API_KEY is not set and could not be read from 1Password item '${OP_OPEN_WEBUI_ITEM}' (--vault=${OP_VAULT}).

To configure it:
1. In Open WebUI (${OPEN_WEBUI_URL}), open Settings -> Account -> API Keys and create a key.
2. Save it to 1Password (--vault=${OP_VAULT}):
   op item create \\
     --vault=${OP_VAULT} \\
     --category="API Credential" \\
     --title="${OP_OPEN_WEBUI_ITEM}" \\
     "api_key=<your-open-webui-api-key>"

Or pass OPEN_WEBUI_API_KEY="..." inline, or use --skip-openwebui.
EOF
  return 1
}

probe_live_mcp() {
  python3 - "$MANDY_MCP_URL" <<'PY'
import json, sys, time, urllib.request

url = sys.argv[1]

def parse_mcp_response(raw_bytes):
    text = raw_bytes.decode("utf-8", errors="replace").strip()
    if not text:
        raise RuntimeError("Empty MCP response")
    if text.startswith("{"):
        return json.loads(text)
    for line in text.splitlines():
        if line.startswith("data:"):
            payload = line[5:].strip()
            if payload:
                return json.loads(payload)
    raise RuntimeError(f"Unrecognized MCP response: {text[:200]}")

def post_mcp(payload, session_id=None):
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
    }
    if session_id:
        headers["Mcp-Session-Id"] = session_id
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"), headers=headers, method="POST"
    )
    with urllib.request.urlopen(req, timeout=5) as resp:
        sid = resp.headers.get("Mcp-Session-Id") or resp.headers.get("mcp-session-id")
        body = resp.read()
        return sid, resp.status, body

last_err = None
for _ in range(15):
    try:
        sid, status, body = post_mcp({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": {"name": "mandy-deploy-probe", "version": "1.0"},
            },
        })
        init_msg = parse_mcp_response(body)
        instructions = (init_msg.get("result") or {}).get("instructions", "")
        if not instructions:
            raise RuntimeError(f"initialize missing instructions: {init_msg}")

        try:
            post_mcp({"jsonrpc": "2.0", "method": "notifications/initialized"}, session_id=sid)
        except Exception:
            pass

        _, _, list_body = post_mcp({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, session_id=sid)
        list_msg = parse_mcp_response(list_body)
        tools = {t["name"]: t for t in (list_msg.get("result") or {}).get("tools", [])}
        if "discover_local_tool" not in tools or "check_local_command" not in tools:
            raise RuntimeError(f"Expected both tools, got: {sorted(tools.keys())}")
        d_desc = tools["discover_local_tool"].get("description", "")
        c_desc = tools["check_local_command"].get("description", "")
        if "exit 127" not in d_desc:
            raise RuntimeError(f"discover_local_tool description looks stale: {d_desc!r}")
        if "PreToolUse" in c_desc:
            raise RuntimeError(f"check_local_command description still contains PreToolUse: {c_desc!r}")

        print(f"MCP probe OK: {len(tools)} tools ({', '.join(sorted(tools.keys()))}), instructions={len(instructions)} chars")
        sys.exit(0)
    except Exception as exc:
        last_err = exc
        time.sleep(1)

print(f"MCP probe FAILED after 15s: {last_err}", file=sys.stderr)
sys.exit(1)
PY
}

sync_openwebui_skill_and_tools() {
  local mode="$1" # deploy | rollback
  local skill_file="$2"
  local state_prev="$3"
  local commit_msg="$4"
  python3 - "$mode" "$OPEN_WEBUI_URL" "$OPEN_WEBUI_API_KEY" "$OPEN_WEBUI_SKILL_ID" "$OPEN_WEBUI_SKILL_NAME" "$skill_file" "$state_prev" "$commit_msg" <<'PY'
import json, pathlib, re, sys, urllib.error, urllib.request

mode, base_url, api_key, skill_id, skill_name, skill_file, state_prev, commit_msg = sys.argv[1:]
base_url = base_url.rstrip("/")

def api_req(method, path, payload=None):
    headers = {"Authorization": f"Bearer {api_key}"}
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(f"{base_url}{path}", data=data, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=15) as resp:
        raw = resp.read().decode("utf-8", errors="replace")
        return resp.status, (json.loads(raw) if raw.strip() else None)

def parse_skill_md(path):
    raw = pathlib.Path(path).read_text(encoding="utf-8")
    desc = "Runtime CLI discovery and pre-execution safety rules."
    body = raw
    m = re.match(r"^---\s*\n(.*?)\n---\s*\n(.*)$", raw, re.DOTALL)
    if m:
        fm, body = m.group(1), m.group(2).lstrip("\n")
        dm = re.search(r"^description:\s*(.+)$", fm, re.MULTILINE)
        if dm:
            desc = dm.group(1).strip().strip('"').strip("'")
    return desc, body

if mode == "deploy":
    existing = None
    try:
        _, fetched = api_req("GET", f"/api/v1/skills/id/{skill_id}")
        if isinstance(fetched, dict):
            existing = fetched
            pathlib.Path(state_prev).write_text(json.dumps({
                "id": fetched.get("id", skill_id),
                "name": fetched.get("name", skill_name),
                "description": fetched.get("description"),
                "content": fetched.get("content"),
                "version_id": fetched.get("version_id"),
                "meta": fetched.get("meta"),
                "access_grants": fetched.get("access_grants"),
                "is_active": fetched.get("is_active", True),
            }, indent=2), encoding="utf-8")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise

    desc, content = parse_skill_md(skill_file)
    form = {
        "id": skill_id,
        "name": skill_name,
        "description": desc,
        "content": content,
        "commit_message": commit_msg,
        "is_active": True,
    }
    if isinstance(existing, dict):
        if existing.get("meta") is not None:
            form["meta"] = existing["meta"]
        if existing.get("access_grants") is not None:
            form["access_grants"] = existing["access_grants"]

    try:
        _, updated = api_req("POST", f"/api/v1/skills/id/{skill_id}/update", form)
        action = "updated"
    except urllib.error.HTTPError as e:
        if e.code == 404:
            _, updated = api_req("POST", "/api/v1/skills/create", form)
            action = "created"
        elif e.code == 400 and isinstance(existing, dict) and existing.get("version_id") is None:
            api_req("DELETE", f"/api/v1/skills/id/{skill_id}/delete")
            _, updated = api_req("POST", "/api/v1/skills/create", form)
            action = "recreated (migrated unversioned skill)"
        else:
            raise
    print(f"Open WebUI skill '{skill_id}' {action} (content={len(content)} chars)")
else:
    prev = json.loads(pathlib.Path(state_prev).read_text(encoding="utf-8"))
    form = {
        "id": prev.get("id", skill_id),
        "name": prev.get("name", skill_name),
        "description": prev.get("description"),
        "content": prev.get("content"),
        "commit_message": commit_msg,
        "is_active": prev.get("is_active", True),
    }
    if prev.get("meta") is not None:
        form["meta"] = prev["meta"]
    if prev.get("access_grants") is not None:
        form["access_grants"] = prev["access_grants"]
    api_req("POST", f"/api/v1/skills/id/{skill_id}/update", form)
    print(f"Open WebUI skill '{skill_id}' rolled back")

_, cfg = api_req("GET", "/api/v1/configs/tool_servers")
conns = (cfg or {}).get("TOOL_SERVER_CONNECTIONS") or []
mandy_conn = None
for c in conns:
    info = c.get("info") or {}
    if info.get("id") == "mandy" or ":8001" in str(c.get("url", "")):
        mandy_conn = c
        break

if mandy_conn is None:
    print("Warning: No Mandy tool_server connection found in Open WebUI config", file=sys.stderr)
else:
    api_req("POST", "/api/v1/configs/tool_servers", {"TOOL_SERVER_CONNECTIONS": conns})
    v_status, _ = api_req("POST", "/api/v1/configs/tool_servers/verify", mandy_conn)
    print(f"Open WebUI tool_servers refreshed & verified (HTTP {v_status})")
PY
}

append_deploy_marker() {
  local log_file="$1"
  local event="$2"
  local branch="$3"
  local sha="$4"
  local with_cnf="$5"
  local owui_synced="$6"
  python3 - "$log_file" "$event" "$branch" "$sha" "$with_cnf" "$owui_synced" <<'PY'
import datetime, json, pathlib, sys
log_file, event, branch, sha, with_cnf, owui_synced = sys.argv[1:]
p = pathlib.Path(log_file)
p.parent.mkdir(parents=True, exist_ok=True)
rec = {
    "ts": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "mode": "deploy",
    "event": event,
    "branch": branch,
    "sha": sha,
    "with_bash_cnf": with_cnf == "1",
    "open_webui_synced": owui_synced == "1",
}
with p.open("a", encoding="utf-8") as f:
    f.write(json.dumps(rec) + "\n")
PY
}

BIN_DST="$OT_DIR/workspace/.local/bin/mandy-bin"
BIN_PREV="$OT_DIR/workspace/.local/bin/mandy-bin.prev"
SKILL_SRC="$MANDY_REPO_DIR/skills/mandy-ubuntu-discovery/SKILL.md"
SKILL_DST="$OT_DIR/workspace/.mandy/SKILL.md"
SKILL_PREV="$OT_DIR/workspace/.mandy/SKILL.md.prev"
STATE_PREV="$OT_DIR/workspace/.mandy/deploy-state.prev.json"
LOG_FILE="$OT_DIR/workspace/.mandy/logs/mandy-mcp.jsonl"

if [ "$SKIP_OPENWEBUI" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
  resolve_openwebui_key
fi

if [ "$ROLLBACK" -eq 1 ]; then
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "[dry-run] Would restore $BIN_PREV -> $BIN_DST"
    echo "[dry-run] Would restore $SKILL_PREV -> $SKILL_DST"
    echo "[dry-run] Would restart mandy-mcp in $OT_DIR/docker-compose.yml and probe $MANDY_MCP_URL"
    [ "$SKIP_OPENWEBUI" -eq 0 ] && echo "[dry-run] Would restore Open WebUI skill '$OPEN_WEBUI_SKILL_ID' from $STATE_PREV and verify tool_servers"
    exit 0
  fi

  [ -x "$BIN_PREV" ] || { echo "Error: Backup binary not found at $BIN_PREV" >&2; exit 1; }
  install -m 0755 "$BIN_PREV" "${BIN_DST}.new"
  mv -f "${BIN_DST}.new" "$BIN_DST"
  if [ -f "$SKILL_PREV" ]; then
    cp -f "$SKILL_PREV" "$SKILL_DST"
  fi
  docker compose -f "$OT_DIR/docker-compose.yml" restart mandy-mcp
  probe_live_mcp
  OWUI_SYNCED=0
  if [ "$SKIP_OPENWEBUI" -eq 0 ] && [ -f "$STATE_PREV" ]; then
    sync_openwebui_skill_and_tools "rollback" "$SKILL_DST" "$STATE_PREV" "rollback mandy"
    OWUI_SYNCED=1
  fi
  append_deploy_marker "$LOG_FILE" "rollback" "$BRANCH" "prev" "$WITH_BASH_CNF" "$OWUI_SYNCED"
  echo "Rollback complete."
  exit 0
fi

[ -d "$MANDY_REPO_DIR/.git" ] || { echo "Error: Git repo not found at $MANDY_REPO_DIR" >&2; exit 1; }
cd "$MANDY_REPO_DIR"

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "Error: Tracked working tree changes exist in $MANDY_REPO_DIR; aborting." >&2
  git status -sb >&2
  exit 1
fi

if [ "$DRY_RUN" -eq 1 ]; then
  echo "[dry-run] Host: $(hostname -s), Repo: $MANDY_REPO_DIR (current: $(git rev-parse --abbrev-ref HEAD) @ $(git rev-parse --short HEAD))"
  echo "[dry-run] Would fetch origin, checkout '$BRANCH', and pull --ff-only"
  [ "$SKIP_BUILD" -eq 0 ] && echo "[dry-run] Would run: make mandy"
  echo "[dry-run] Would run gate: make test-mcp && make test-adapters"
  echo "[dry-run] Would stage binary -> $BIN_DST (backup: $BIN_PREV)"
  echo "[dry-run] Would stage skill  -> $SKILL_DST (backup: $SKILL_PREV)"
  [ "$WITH_BASH_CNF" -eq 1 ] && echo "[dry-run] Would install mandy-cnf.sh and source block in $OT_DIR/workspace/.bashrc"
  echo "[dry-run] Would restart mandy-mcp and probe $MANDY_MCP_URL"
  [ "$SKIP_OPENWEBUI" -eq 0 ] && echo "[dry-run] Would sync Open WebUI skill '$OPEN_WEBUI_SKILL_ID' and verify tool_servers at $OPEN_WEBUI_URL"
  echo "[dry-run] Would append deploy marker to $LOG_FILE"
  exit 0
fi

git fetch origin --prune
git checkout "$BRANCH"
git pull --ff-only origin "$BRANCH"
DEPLOY_SHA="$(git rev-parse --short HEAD)"

if [ "$SKIP_BUILD" -eq 0 ]; then
  make mandy
fi

make test-mcp
make test-adapters

[ -x "$MANDY_REPO_DIR/mandy" ] || { echo "Error: Native binary missing at $MANDY_REPO_DIR/mandy" >&2; exit 1; }
[ -f "$SKILL_SRC" ] || { echo "Error: Runtime skill missing at $SKILL_SRC" >&2; exit 1; }

mkdir -p "$(dirname "$BIN_DST")" "$(dirname "$SKILL_DST")"
[ -f "$BIN_DST" ] && cp -f "$BIN_DST" "$BIN_PREV"
[ -f "$SKILL_DST" ] && cp -f "$SKILL_DST" "$SKILL_PREV"

install -m 0755 "$MANDY_REPO_DIR/mandy" "${BIN_DST}.new"
mv -f "${BIN_DST}.new" "$BIN_DST"
cp -f "$SKILL_SRC" "$SKILL_DST"

if [ "$WITH_BASH_CNF" -eq 1 ]; then
  CNF_SRC="$MANDY_REPO_DIR/adapters/bash/mandy-cnf.sh"
  CNF_DST="$OT_DIR/workspace/.mandy/mandy-cnf.sh"
  BASHRC="$OT_DIR/workspace/.bashrc"
  cp -f "$CNF_SRC" "$CNF_DST"
  if ! grep -q "# >>> mandy-cnf >>>" "$BASHRC" 2>/dev/null; then
    cat >> "$BASHRC" <<'EOF'

# >>> mandy-cnf >>>
if [ -r "$HOME/.mandy/mandy-cnf.sh" ]; then
  source "$HOME/.mandy/mandy-cnf.sh"
fi
# <<< mandy-cnf <<<
EOF
  fi
fi

docker compose -f "$OT_DIR/docker-compose.yml" restart mandy-mcp
probe_live_mcp

OWUI_SYNCED=0
if [ "$SKIP_OPENWEBUI" -eq 0 ]; then
  sync_openwebui_skill_and_tools "deploy" "$SKILL_SRC" "$STATE_PREV" "deploy mandy ${BRANCH} ${DEPLOY_SHA}"
  OWUI_SYNCED=1
fi

append_deploy_marker "$LOG_FILE" "deploy" "$BRANCH" "$DEPLOY_SHA" "$WITH_BASH_CNF" "$OWUI_SYNCED"

echo ""
echo "=== Mandy Open WebUI Deploy Summary ==="
echo "Branch / SHA : ${BRANCH} @ ${DEPLOY_SHA}"
echo "Binary       : $(ls -lh "$BIN_DST" | awk '{print $5, $6, $7, $8, $9}')"
echo "Skill        : ${SKILL_DST}"
echo "Bash CNF     : $([ "$WITH_BASH_CNF" -eq 1 ] && echo 'enabled' || echo 'unchanged')"
echo "Open WebUI   : $([ "$OWUI_SYNCED" -eq 1 ] && echo "synced (${OPEN_WEBUI_URL})" || echo 'skipped')"
echo "Telemetry    : tail -f ${LOG_FILE}"
