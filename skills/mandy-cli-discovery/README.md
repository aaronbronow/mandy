# Mandy CLI Discovery — Open WebUI + Open Terminal Bundle

This bundle pairs **Open Terminal** with **Mandy** (`ghcr.io/aaronbronow/mandy-open-terminal`) so your Open WebUI models can discover installed Linux CLI tools, verify flags, and run pre-execution safety checks via MCP instead of guessing or probing with `which`/`man`/`--help`.

## 1. Start the Containers

```bash
cp .env.example .env
# Edit .env and set a strong OPEN_TERMINAL_API_KEY
docker compose up -d
```

- Uses the pre-built multi-arch image `ghcr.io/aaronbronow/mandy-open-terminal:latest` (no local build required).
- To also spin up a local Open WebUI instance on port `3000` on the same Docker network:
  ```bash
  docker compose --profile demo up -d
  ```
- To customize and build locally instead, uncomment `build: .` in `docker-compose.yml` and run `docker compose up -d --build`.

Verify both services are healthy:
```bash
docker compose ps
```

## 2. Connect Mandy MCP & Open Terminal in Open WebUI

### Option A: Open WebUI Admin UI
1. **Add Mandy MCP Server**:
   - Go to **Admin Settings → External Tools → Add Connection** (`+`).
   - **Type**: `MCP (Streamable HTTP)`
   - **URL**:
     - Same Docker Compose network (`demo` profile): `http://mandy-mcp:8001/mcp`
     - Same host (outside Compose): `http://localhost:8001/mcp`
     - Remote LAN/Tailnet host: `http://<host-ip>:8001/mcp` *(set `BIND_ADDR=0.0.0.0`, `MANDY_MCP_ALLOWED_HOST=<host-ip>:8001`, and `MCP_PROXY_AUTH_TOKEN` in `.env`)*
   - **ID / Name**: `mandy`
   - **Auth**: `None` (localhost/internal Docker network) or `Bearer` with your `MCP_PROXY_AUTH_TOKEN`.
2. **Add Open Terminal**:
   - Go to **Admin Settings → Open Terminal** (or **Integrations → Terminals**).
   - **URL**: `http://open-terminal:8000` (same Compose network) or `http://<host>:8000`
   - **API Key**: your `OPEN_TERMINAL_API_KEY` from `.env`.

### Option B: CLI Helper
```bash
OPENWEBUI_URL="http://localhost:3000" \
OPENWEBUI_API_KEY="<your-openwebui-api-key>" \
  python3 scripts/register-openwebui.py --mcp-url http://mandy-mcp:8001/mcp
```

## 3. Attach Both Tool & Skill to a Model

In Open WebUI:
1. Go to **Workspace → Models** and edit your model (or create a custom model).
2. Enable **Terminal** (pointing at your Open Terminal machine).
3. Under **Tools**, enable **`mandy`** (`server:mcp:mandy`).
4. Under **Skills**, enable **`mandy-cli-discovery`**.
5. Save and test with a prompt like: *"Check what archive tools are installed and compress a test folder."* The model will call `discover_local_tool` and `check_local_command` before executing bash commands.
