# Mandy Installation & Harness Integration

Install Mandy once, then pick the integration mode that matches your harness and model tier (see [MODEL_COMPATIBILITY.md](./MODEL_COMPATIBILITY.md) for benchmarked defaults).

## 1. Install the Binary

### Quick Install (Linux & macOS)
```bash
curl -sSL https://raw.githubusercontent.com/aaronbronow/mandy/main/scripts/install.sh | bash
```
To check for or apply future releases (verified against `SHA256SUMS.txt`):
```bash
mandy upgrade --check
mandy upgrade
```

### Container Images (GHCR Multi-Arch Static Binary)
```dockerfile
COPY --from=ghcr.io/aaronbronow/mandy:latest /mandy /usr/local/bin/mandy
COPY --from=ghcr.io/aaronbronow/mandy:latest /adapters/bash/mandy-cnf.sh /etc/profile.d/mandy-cnf.sh
```

### Build from Source
```bash
git clone https://github.com/aaronbronow/mandy.git
cd mandy
bun install
make build
```

## 2. Choose an Integration Mode

| Mode | Best For | Zero-Schema? | Config / Adapter |
|---|---|---|---|
| **Hook-enabled** (`preflight` + `check`) | Claude Code, Gemini CLI (4B local & fast/frontier cloud) | Yes | [adapters/claude-code/](./adapters/claude-code/), [adapters/gemini-cli/](./adapters/gemini-cli/) |
| **MCP-only** (`mandy mcp`) | Open WebUI, OpenCode, Goose, Pi, generic MCP clients | No | See MCP configs below + [adapters/open-webui/](./adapters/open-webui/) |
| **Bash `command_not_found_handle`** | Open Terminal, Docker/devcontainers, interactive Linux shells | Yes | [adapters/bash/mandy-cnf.sh](./adapters/bash/mandy-cnf.sh) |

## 3. MCP-Only Harnesses

Start Mandy's zero-JVM stdio JSON-RPC 2.0 server with:
```bash
/path/to/mandy/bin/mandy mcp
```
Pass `--expose-check` to also expose `check_local_command` alongside `discover_local_tool`.

### OpenCode (`opencode.json`)
```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "mandy": {
      "type": "local",
      "command": ["/home/aaron/dev/mandy/bin/mandy", "mcp"],
      "enabled": true
    }
  }
}
```

### Goose (`~/.config/goose/config.yaml`)
```yaml
extensions:
  mandy:
    type: stdio
    cmd: /home/aaron/dev/mandy/bin/mandy
    args: ["mcp"]
    enabled: true
```

### Pi / Generic MCP Client
```json
{
  "mcpServers": {
    "mandy": {
      "command": "/home/aaron/dev/mandy/bin/mandy",
      "args": ["mcp"]
    }
  }
}
```

### Open WebUI
See [adapters/open-webui/README.md](./adapters/open-webui/README.md) for MCP registration (`mandy mcp --expose-check` via stdio or `mcpo` / Open Terminal) and the optional [mandy_guardrail_filter.py](./adapters/open-webui/mandy_guardrail_filter.py) Filter Function.

## 4. Hook-Enabled Harnesses

### Claude Code (`.claude/settings.json`)
Ready-to-merge manifest: [adapters/claude-code/settings.json](./adapters/claude-code/settings.json)
```json
{
  "hooks": {
    "UserPromptSubmit": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "/home/aaron/dev/mandy/bin/mandy preflight --hook-stdin"
          }
        ]
      }
    ],
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "/home/aaron/dev/mandy/bin/mandy check --hook-stdin"
          }
        ]
      }
    ]
  }
}
```

### Gemini CLI (`.gemini/settings.json`)
Ready-to-merge manifest: [adapters/gemini-cli/settings.json](./adapters/gemini-cli/settings.json)
```json
{
  "hooks": {
    "BeforeTool": [
      {
        "matcher": "run_shell_command",
        "hooks": [
          {
            "type": "command",
            "command": "/home/aaron/dev/mandy/bin/mandy check --hook-stdin"
          }
        ]
      }
    ]
  }
}
```

## 5. Shell `command_not_found` Hook (Zero-Drift `eval` or File Source)

Add one line to `~/.bashrc` or `~/.zshrc` so shell hooks upgrade automatically with the `mandy` binary:
```bash
# Bash (~/.bashrc)
eval "$(mandy init bash)"

# Zsh (~/.zshrc)
eval "$(mandy init zsh)"
```
For container images without `eval`, you can still source [adapters/bash/mandy-cnf.sh](./adapters/bash/mandy-cnf.sh). See [adapters/bash/README.md](./adapters/bash/README.md).

## 6. Choosing & Printing Runtime Skills

Print the current embedded runtime skill directly from the binary (or read MCP resource `mandy://skill`):
```bash
mandy skill                # MCP-only runtime skill (mandy-cli-discovery)
mandy skill --mode hooks   # Hook-enabled runtime skill (mandy-ubuntu-hooks)
```
- **MCP-only clients** (Open WebUI, OpenCode, Goose, Pi): attach [skills/mandy-cli-discovery/SKILL.md](./skills/mandy-cli-discovery/SKILL.md) (universal POSIX/Linux) or [skills/mandy-ubuntu-discovery/SKILL.md](./skills/mandy-ubuntu-discovery/SKILL.md) (legacy alias).
- **Hook-enabled clients** (Claude Code, Gemini CLI with `preflight` + `check` hooks): attach [skills/mandy-ubuntu-hooks/SKILL.md](./skills/mandy-ubuntu-hooks/SKILL.md).
