# Open WebUI Adapter

Integrate Mandy with Open WebUI via **Open Terminal + Mandy MCP** (turnkey Docker Compose recipe), standalone **`mandy mcp`**, and/or the optional **Guardrail Filter Function** (`mandy_guardrail_filter.py`), without modifying your admin-owned system prompt.

## Quickstart: Open Terminal + Mandy MCP (Docker Compose)

This recipe layers the static multi-arch `ghcr.io/aaronbronow/mandy:latest` binary (`amd64` / `arm64`, zero JVM, zero telemetry) directly onto `ghcr.io/open-webui/open-terminal:latest`. Both containers share the exact same OS packages, man pages, and `/home/user` workspace.

**What's included:**
- `discover_local_tool` + `check_local_command` via stateless Streamable HTTP MCP (`mcp-proxy --stateless`, pre-installed in the image for instant offline startup)
- Zero-config `exit 127` bash fallback (`BASH_ENV=/etc/profile.d/mandy-cnf.sh` + `/etc/bash.bashrc`)

### 1. Start the Containers

```bash
cd adapters/open-webui && \
  cp .env.example .env && \
  docker compose up -d --build
```

If you don't have Open WebUI running yet and want a full local demo stack on port `3000`, enable the `demo` profile:

```bash
cd adapters/open-webui && \
  cp .env.example .env && \
  docker compose --profile demo up -d --build
```

*(Cross-host setup: if Open WebUI runs on a different host, set `MANDY_MCP_ALLOWED_HOST=<host-ip>:8001` in `.env` so `mcp-proxy` accepts the `Host` header.)*

### 2. Wire Open WebUI (4 Steps)

1. **Connect Open Terminal:** In **Admin → Settings → External Tools**, add your Open Terminal server (`http://open-terminal:8000` inside Compose, or `http://<host>:8000`) with your `OPEN_TERMINAL_API_KEY`.
2. **Register Mandy MCP:** Click **+ Add Server**, set Type to **MCP (Streamable HTTP)**, and set the URL to `http://mandy-mcp:8001/mcp` (or `http://<host>:8001/mcp`).
   - *Optional:* If Open WebUI Tool Search is enabled, set `chat.tool_search.always_loaded` to `mandy_*` so `discover_local_tool` and `check_local_command` stay loaded without an extra search turn.
3. **Import the Runtime Skill:** In **Workspace → Skills → Import from URL**, paste:
   ```text
   https://raw.githubusercontent.com/aaronbronow/mandy/main/skills/mandy-cli-discovery/SKILL.md
   ```
   Attach the skill to your coding/sysadmin model or workspace.
4. **Verify:** Ask a model to inspect a missing CLI (for example, `nonexistent_tool`) or preview a `tar`/`rsync` command—you should see `discover_local_tool` / `check_local_command` called automatically.

---

## 1. Standalone MCP Server Registration (`mandy mcp`)

If you run Mandy directly on a host instead of Docker Compose, register it via `mcpo` or `mcp-proxy`:

```bash
# Discovery only (`discover_local_tool`)
/path/to/mandy/bin/mandy mcp

# Discovery + command validation (`discover_local_tool` + `check_local_command`)
/path/to/mandy/bin/mandy mcp --expose-check
```

Attach [../../skills/mandy-cli-discovery/SKILL.md](../../skills/mandy-cli-discovery/SKILL.md) (or [../../skills/mandy-ubuntu-discovery/SKILL.md](../../skills/mandy-ubuntu-discovery/SKILL.md) on Ubuntu) to your Open WebUI model/workspace so the agent knows to call `discover_local_tool` before unfamiliar CLIs or after `exit 127`.

For zero-config `exit 127` fallback inside Open Terminal shell sessions, also source [../bash/mandy-cnf.sh](../bash/mandy-cnf.sh).

## 2. Optional Guardrail Filter Function (`mandy_guardrail_filter.py`)

1. Open **Workspace → Functions → + Create Function** in Open WebUI.
2. Paste [mandy_guardrail_filter.py](./mandy_guardrail_filter.py) and save it as a **Filter**.
3. Toggle it **On** (globally or per model).

### Filter Valves

| Valve | Default | Description |
|---|---|---|
| `enabled` | `true` | Master toggle (zero-overhead pass-through when `false`) |
| `mandy_bin` | `"mandy"` | Binary name on `$PATH` or absolute path to `mandy` |
| `enable_preflight` | `true` | Inserts a transient `[mandy-preflight]` message before user prompts mentioning absent/specialized CLIs; leaves existing admin system prompts untouched |
| `enable_command_check` | `true` | Validates `tool_calls` and fenced shell blocks via `mandy check --json --enrich` |
| `strict_preview` | `true` | Requires `--dry-run` preview before `rsync --delete` |
| `block_package_installs` | `true` | Flags `apt`/`dpkg`/`pip`/`npm` install commands |
| `block_on_violation` | `false` | `false` appends a concise guardrail warning; `true` raises `ValueError` |
| `timeout_seconds` | `2.0` | Subprocess timeout per Mandy call |
| `shell_tool_names` | `run_command,bash,run_shell_command,execute_command,terminal` | Tool names inspected in `tool_calls` |

### Zero-Overhead Pass-Through
If `enabled` is `false` or `mandy_bin` is missing/unreachable, both `inlet()` and `outlet()` return `body` untouched with zero exceptions.

## 3. Deploying from `dev` (`make deploy-openwebui-dev`)

To build `dev` on `ubuntu-dev`, run `test-mcp` + `test-adapters`, update `mandy-mcp` (`http://192.168.9.201:8001/mcp`), and sync `mandy-ubuntu-discovery` + refresh Open WebUI's cached MCP tool schemas over the REST API (no `open-webui` container restart required):

```bash
# One-time: save an Open WebUI admin API key in 1Password (--vault=dev)
op item create \
  --vault=dev \
  --category="API Credential" \
  --title="open-webui-api" \
  "api_key=<your-open-webui-api-key>"

# Deploy dev -> ubuntu-dev + Open WebUI (runnable from surface95 or ubuntu-dev)
make deploy-openwebui-dev

# Optional flags via ARGS:
make deploy-openwebui-dev ARGS="--dry-run"
make deploy-openwebui-dev ARGS="--with-bash-cnf"
make deploy-openwebui-dev ARGS="--rollback"
```
