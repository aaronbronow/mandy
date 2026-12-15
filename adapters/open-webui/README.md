# Open WebUI Adapter

Integrate Mandy with Open WebUI via **MCP** (tool discovery) and/or the optional **Guardrail Filter Function** (`mandy_guardrail_filter.py`), without modifying your admin-owned system prompt.

## 1. MCP Server Registration (`mandy mcp`)

Register Mandy as an MCP tool server (or bridge via `mcpo` / Open Terminal):

```bash
# Discovery only (`discover_local_tool`)
/path/to/mandy/bin/mandy mcp

# Discovery + command validation (`discover_local_tool` + `check_local_command`)
/path/to/mandy/bin/mandy mcp --expose-check
```

Attach [../../skills/mandy-ubuntu-discovery/SKILL.md](../../skills/mandy-ubuntu-discovery/SKILL.md) to your Open WebUI model/workspace so the agent knows to call `discover_local_tool` before unfamiliar CLIs or after `exit 127`.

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
