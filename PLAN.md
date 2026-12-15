# PLAN.md: Mandy Universal POSIX & Release Roadmap

## Completed Foundations (Beta 0.1 → v0.4.0)
- [x] **Beta 0.1**: Bun/TypeScript TUI (`terminal-kit`), GraalVM native Clojure parser, local `man -l` / `pandoc` `.md` bridge, `-k`/`-K` deep search, automated `MANDY_TEST_KEYS` TUI suite.
- [x] **v0.4.0**: Live `$PATH` + `man`/`--help` discovery with L1/L2 `mtime` caches (`mandy discover`), zero-turn `mandy preflight`, deterministic `mandy check` command guardrail, stdio JSON-RPC 2.0 MCP server (`mandy mcp`), opt-in adapters (`bash`, `claude-code`, `gemini-cli`, `open-webui`), unified `VERSION` (`0.4.0`), and `make deploy-openwebui-dev`.

---

## Release Strategy: Universal Binaries Over Distro Packages
Mandy ships **one universal native binary per `(OS, Arch)`** with runtime OS and package-manager detection—rather than separate `.deb`, `.rpm`, `.apk`, or AUR builds—because ~95% of Mandy (`$PATH` verification, `man`/`--help` flag extraction, shell tokenizer, guardrails, `preflight`, and MCP) is POSIX-generic.

---

## Phase 1 — Universal Linux (`v0.5.0`)
**Goal:** Run one static Linux binary across Ubuntu, Debian, Alpine (`musl`), Fedora/RHEL, Arch, Unraid, WSL2, and `scratch`/distroless containers.
- [x] **Runtime Package-Manager Provenance (`src/clj/mandy/pkg.clj`)**: Auto-detect `dpkg`, `apk` (`/lib/apk/db/installed`), `pacman` (`/var/lib/pacman/local`), `rpm`, or `path` fallback at runtime with zero overhead in default Lean mode.
- [x] **POSIX Strategy & Guardrails**: Rename/generalize `plugins/posix_discovery.ys` (with `ubuntu_discovery.ys` fallback) and expand `blocked_package_managers` (`apt`, `apk`, `dnf`, `yum`, `pacman`, `zypper`, `brew`, `pip`, `npm`, `cargo`).
- [x] **Distro-Agnostic Runtime Skill**: Add `skills/mandy-cli-discovery/SKILL.md` while keeping `mandy-ubuntu-discovery` compatible.
- [x] **Static `musl` Linux Builds**: Build `linux-x64` and `linux-arm64` static binaries (`scripts/build-linux-static.sh` + `.github/workflows/release.yml`).
- [x] **Minimal OCI Image (`Dockerfile`)**: `FROM scratch` image for `ghcr.io/aaronbronow/mandy` so containers can do `COPY --from=ghcr.io/aaronbronow/mandy:latest /mandy /usr/local/bin/mandy`.

---

## Phase 2 — macOS & Zero-Drift Shims (`v0.6.0`)
**Goal:** First-class `darwin-arm64` support with BSD-aware guardrails, Homebrew distribution, and zero-drift embedded shims.
- [ ] **Embedded Bash Init (`mandy init bash`)**: Embed `adapters/bash/mandy-cnf.sh` as a GraalVM resource so users add `eval "$(mandy init bash)"` to `~/.bashrc` with zero copied-file drift.
- [ ] **Embedded Skill (`mandy skill` / `mandy://skill`)**: Print or serve via MCP `resources/read` the current embedded `SKILL.md` directly from the binary.
- [ ] **Self-Updater (`mandy upgrade`)**: Optional one-command updater from GitHub Releases for non-Homebrew Linux hosts.
- [ ] **Homebrew Provenance Provider**: Resolve `brew` Cellar symlinks for `--verbose` metadata on macOS / Linuxbrew.
- [ ] **GNU vs. BSD Gating (`check.clj`)**: Gate GNU-specific `tar` / `sed` / `man -l` rules by detected OS/tool flavor (BSD `tar`, `sed -i ''`).
- [ ] **Homebrew Tap**: Publish `aaronbronow/homebrew-tap` formula wrapping the GitHub Release tarballs.

---

## Phase 3 — Native Windows (Explicitly Deferred)
- Mandy's core value (`man`, POSIX `--help` parsing, bash tokenizer, `command_not_found_handle`) does not map cleanly to PowerShell (`Verb-Noun` / `Get-Help`).
- Windows agent environments almost universally run Linux tooling inside **WSL2** or **Docker containers**, which Phase 1 (`linux-x64` / `linux-arm64`) covers natively.
