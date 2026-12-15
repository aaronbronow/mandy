# Gemini CLI Adapter

Opt-in `BeforeTool` guardrail manifest for Gemini CLI.

## Installation

Merge `hooks` from [settings.json](./settings.json) into `.gemini/settings.json` or `~/.gemini/settings.json`.

If `mandy` is not on your `$PATH`, replace `"mandy check --hook-stdin"` with the full path (e.g. `"/home/aaron/dev/mandy/bin/mandy check --hook-stdin"`).

### Optional MCP Server Block
If you also want on-demand `discover_local_tool` in Gemini CLI, add:
```json
{
  "mcpServers": {
    "mandy": {
      "command": "mandy",
      "args": ["mcp"]
    }
  }
}
```
*(Note: Benchmarks in `MODEL_COMPATIBILITY.md` show hook-only mode outperforms exposing manual MCP on `gemini-3.8-flash`.)*

## Recommended Skill
Pair this adapter with [../../skills/mandy-ubuntu-hooks/SKILL.md](../../skills/mandy-ubuntu-hooks/SKILL.md).
