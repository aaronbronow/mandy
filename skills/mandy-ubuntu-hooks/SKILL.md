---
name: mandy-ubuntu-hooks
description: Runtime rules for hook-enabled Linux harnesses (Claude Code, Gemini CLI) running Mandy preflight and PreToolUse/BeforeTool guardrails.
---

# Mandy Hook-Enabled Runtime Guidance

Your harness runs `mandy preflight --hook-stdin` and `mandy check --hook-stdin` automatically around shell execution.

## Rules
1. **Run routine commands directly**—hooks inject Turn-0 preflight hints for absent/`man`-less tools and validate shell commands before execution.
2. **Respect preflight `NOT_INSTALLED` entries immediately:** never execute or probe an unlisted binary with `which` or `find /`; switch to the suggested `RESULTS` alternative.
3. **When a pre-execution hook blocks** (`MISSING_BINARY`, `UNKNOWN_FLAG`, `FLAG_ORDER_ERROR`, `ARCHIVE_FORMAT_MISMATCH`, `INPLACE_REDIRECT_TRUNCATION`, `DESTRUCTIVE_CHAIN`, `UNPREVIEWED_MUTATION`):
   - Apply the attached Lean YAML fix directly.
   - For `UNPREVIEWED_MUTATION` (`rsync --delete`), run a `--dry-run` (`-n`) preview first, then re-run without `--dry-run`.
   - Never try to bypass a blocked command.
4. **Optional MCP fallback:** only call `discover_local_tool` (if attached) when a hook returns no alternative or you need flags for an unlisted CLI.
