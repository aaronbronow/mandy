# Claude Code Adapter

Opt-in `UserPromptSubmit` + `PreToolUse` hook manifest for Claude Code.

## Installation

Merge `hooks` from [settings.json](./settings.json) into your project's `.claude/settings.json` or user `~/.claude/settings.json`.

If `mandy` is not on your `$PATH`, replace `"mandy ..."` with the absolute binary path (e.g. `"/home/aaron/dev/mandy/bin/mandy preflight --hook-stdin"`).

## Recommended Skill
Pair this adapter with [../../skills/mandy-ubuntu-hooks/SKILL.md](../../skills/mandy-ubuntu-hooks/SKILL.md) (no MCP tool schema required).

## Behavior
- `UserPromptSubmit`: `mandy preflight --hook-stdin` emits compact Lean YAML hints only when the prompt references absent, specialized, or `man`-less CLI tools (`0` extra tokens on routine prompts).
- `PreToolUse` (`Bash`): `mandy check --hook-stdin` validates proposed commands before execution and blocks (`exit 2`) with Lean YAML alternatives on missing binaries, unknown flags, GNU `tar` option ordering, archive mismatches, overwrite redirects, destructive `find` chains, and unpreviewed `rsync --delete`.
