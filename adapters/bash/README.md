# Bash `command_not_found_handle` Adapter

Provides zero-config CLI discovery whenever bash hits an `exit 127` (`command not found`)—with **zero prompt edits**, **zero `AGENTS.md` changes**, and **zero overhead on happy paths**.

When an unknown command is invoked, `command_not_found_handle` prints the standard `bash: <cmd>: command not found` line plus Mandy's compact Lean YAML alternatives (`mandy discover --keyword <cmd>`) to **stderr**, and preserves exit code `127`.

## Drop-In Installation

### Zero-Drift Single-Line Init (Recommended)
```bash
# Bash (~/.bashrc)
eval "$(mandy init bash)"

# Zsh (~/.zshrc)
eval "$(mandy init zsh)"
```

### User Shell (`~/.bashrc`, file source)
```bash
# Add to ~/.bashrc
export MANDY_BIN="/path/to/mandy/bin/mandy" # optional if `mandy` is on $PATH
source "/path/to/mandy/adapters/bash/mandy-cnf.sh"
```

### System-Wide / Open Terminal / Container Images (`/etc/bash.bashrc`)
```bash
cat <<'EOF' >> /etc/bash.bashrc
if [ -r /opt/mandy/adapters/bash/mandy-cnf.sh ]; then
  source /opt/mandy/adapters/bash/mandy-cnf.sh
fi
EOF
```

In a `Dockerfile` / devcontainer:
```dockerfile
COPY --from=mandy /usr/local/bin/mandy /usr/local/bin/mandy
COPY adapters/bash/mandy-cnf.sh /etc/profile.d/mandy-cnf.sh
RUN echo '[ -r /etc/profile.d/mandy-cnf.sh ] && source /etc/profile.d/mandy-cnf.sh' >> /etc/bash.bashrc
```

## Configuration Environment Variables

| Variable | Default | Purpose |
|---|---|---|
| `MANDY_BIN` | `type -P mandy` (or repo `mandy` / `bin/mandy`) | Explicit path to the Mandy binary |
| `MANDY_CNF_LIMIT` | `3` | Maximum candidate tools returned |
| `MANDY_CNF_TIMEOUT` | `2` | Timeout in seconds for `mandy discover` |
| `MANDY_CNF_DISABLE` | `0` | Set to `1` to bypass Mandy lookup temporarily |

## Safety Guarantees
- Always writes to `stderr` only (`stdout` stays clean for pipelines).
- Always returns `127`.
- Skips lookups on empty commands, flag-like tokens (`-*`), and path-qualified names (`*/*`).
- Guards against recursive invocations (`_MANDY_CNF_ACTIVE=1`), non-bash shells (`BASH_VERSION`), and missing `mandy` binaries.
