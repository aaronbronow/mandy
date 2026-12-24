---
name: mandy-cli-discovery
description: Runtime MCP discovery and pre-execution safety rules for POSIX/Linux MCP-only harnesses (Open WebUI, OpenCode, Goose, Pi).
---

# Mandy MCP Tool Discovery & Safety

Use Mandy's MCP tools instead of guessing CLI flags or probing with `which`, `man`, or `--help` in bash.

## Rules
1. **Call `discover_local_tool(intent, keyword?)` BEFORE running** unfamiliar, specialized, `man`-less, or mutating CLI tools (e.g., `rsync`, `tar`, `sed`, `b2sum`, `ys`, `busybox`, `fd`, `yq`, `exiftool`, `7z`, `ffmpeg`, `jq`, `rg`, `pdftotext`, `pdfunite`, `zstd`, `sqlite3`).
2. **Call `discover_local_tool` IMMEDIATELY AFTER** any local `exit 127`, missing-binary, or unknown-flag shell error (local host only—skip for remote `ssh` targets).
3. **If `check_local_command` is available, call it BEFORE** executing archive, sync, recursive, destructive, or package-install commands (`tar`, `rsync`, `find -exec`, `rm`, `apt`, `apk`, `dnf`, `pacman`).
4. **Act on the Lean YAML response:**
   - Use verified `RESULTS` (`flags`, `order`, `side_effects`, `dry_run`) directly.
   - **Never** run or retry a binary listed under `NOT_INSTALLED`; switch to an installed alternative or report unavailable.
   - Pass `verbose: true` only when full package manager metadata is explicitly needed.
5. **Fallback if MCP tools are unavailable:** If `discover_local_tool` is not in your active tool list, fall back to `mandy discover` / `mandy check` in bash if installed, or remind the user to connect the `mandy-mcp` Streamable HTTP MCP server (see `README.md`).
