# Mandy zero-config bash command_not_found_handle adapter.
# Source from ~/.bashrc or /etc/bash.bashrc for deterministic exit-127 discovery.

if [ -z "${BASH_VERSION:-}" ]; then
  return 0 2>/dev/null || exit 0
fi

_MANDY_CNF_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
if [ -n "$_MANDY_CNF_SCRIPT_DIR" ]; then
  if [ -x "$_MANDY_CNF_SCRIPT_DIR/../../mandy" ]; then
    _MANDY_CNF_DEFAULT_BIN="$_MANDY_CNF_SCRIPT_DIR/../../mandy"
  elif [ -x "$_MANDY_CNF_SCRIPT_DIR/../../bin/mandy" ]; then
    _MANDY_CNF_DEFAULT_BIN="$_MANDY_CNF_SCRIPT_DIR/../../bin/mandy"
  else
    _MANDY_CNF_DEFAULT_BIN=""
  fi
fi

command_not_found_handle() {
  local cmd="${1:-}"
  printf 'bash: %s: command not found\n' "$cmd" >&2

  if [ "${MANDY_CNF_DISABLE:-0}" = "1" ] || [ "${_MANDY_CNF_ACTIVE:-0}" = "1" ]; then
    return 127
  fi

  case "$cmd" in
    ""|-*|*/*)
      return 127
      ;;
  esac

  local mandy_bin=""
  if [ -n "${MANDY_BIN:-}" ]; then
    if [ -x "${MANDY_BIN}" ]; then
      mandy_bin="${MANDY_BIN}"
    fi
  else
    mandy_bin="$(type -P mandy 2>/dev/null || true)"
    if [ -z "$mandy_bin" ] && [ -n "${_MANDY_CNF_DEFAULT_BIN:-}" ] && [ -x "${_MANDY_CNF_DEFAULT_BIN}" ]; then
      mandy_bin="${_MANDY_CNF_DEFAULT_BIN}"
    fi
  fi

  if [ -z "$mandy_bin" ]; then
    return 127
  fi

  local limit="${MANDY_CNF_LIMIT:-3}"
  local timeout_sec="${MANDY_CNF_TIMEOUT:-2}"
  local timeout_bin=""
  timeout_bin="$(type -P timeout 2>/dev/null || true)"

  local hint=""
  if [ -n "$timeout_bin" ]; then
    hint="$(_MANDY_CNF_ACTIVE=1 "$timeout_bin" "${timeout_sec}s" "$mandy_bin" discover --keyword "$cmd" --limit "$limit" </dev/null 2>/dev/null || true)"
  else
    hint="$(_MANDY_CNF_ACTIVE=1 "$mandy_bin" discover --keyword "$cmd" --limit "$limit" </dev/null 2>/dev/null || true)"
  fi

  if [ -n "$hint" ]; then
    printf '# mandy: local alternatives for '\''%s'\'':\n%s\n' "$cmd" "$hint" >&2
  fi

  return 127
}
