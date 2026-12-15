#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CNF_SCRIPT="$REPO_ROOT/adapters/bash/mandy-cnf.sh"

export MANDY_BIN="${MANDY_BIN:-$REPO_ROOT/bin/mandy}"
export MANDY_CNF_TIMEOUT="${MANDY_CNF_TIMEOUT:-10}"

bash -n "$CNF_SCRIPT" || exit 1
sh -c ". \"$CNF_SCRIPT\"" || exit 1

bash -c '
set -u
source "'"$CNF_SCRIPT"'"

out=$(mktemp)
err=$(mktemp)
trap "rm -f $out $err" EXIT

# 1. Missing command -> exit 127, empty stdout, Lean YAML on stderr
nonexistent_mandy_cmd_42 >"$out" 2>"$err"
rc=$?
[ "$rc" -eq 127 ] || { echo "Expected 127, got $rc"; exit 1; }
[ ! -s "$out" ] || { echo "Expected empty stdout"; exit 1; }
grep -q "bash: nonexistent_mandy_cmd_42: command not found" "$err" || { echo "Missing bash cnf header"; exit 1; }
grep -q "NOT_INSTALLED:" "$err" || { echo "Missing Mandy Lean YAML on stderr"; exit 1; }

# 2. Local path typo -> exit 127 without running Mandy
: >"$out"; : >"$err"
./nonexistent_local_script_42 >"$out" 2>"$err"
rc=$?
[ "$rc" -eq 127 ] || { echo "Expected 127 for path typo, got $rc"; exit 1; }
! grep -q "mandy:" "$err" || { echo "Should not invoke Mandy for path typo"; exit 1; }

# 3. Explicit missing MANDY_BIN -> exit 127 gracefully without fallback
: >"$out"; : >"$err"
(
  export MANDY_BIN=/nonexistent/mandy
  export PATH=/usr/bin:/bin
  nonexistent_mandy_cmd_42 >"$out" 2>"$err"
)
rc=$?
[ "$rc" -eq 127 ] || { echo "Expected 127 when MANDY_BIN missing, got $rc"; exit 1; }
! grep -q "mandy:" "$err" || { echo "Should not emit mandy output when explicit MANDY_BIN missing"; exit 1; }

# 4. Unset MANDY_BIN with empty fallback and stripped PATH -> exit 127 gracefully
: >"$out"; : >"$err"
(
  unset MANDY_BIN
  _MANDY_CNF_DEFAULT_BIN=""
  export PATH=/usr/bin:/bin
  nonexistent_mandy_cmd_42 >"$out" 2>"$err"
)
rc=$?
[ "$rc" -eq 127 ] || { echo "Expected 127 when unset and not on PATH, got $rc"; exit 1; }
! grep -q "mandy:" "$err" || { echo "Should not emit mandy output when binary absent"; exit 1; }

# 5. MANDY_CNF_DISABLE=1 -> exit 127 without Mandy output
: >"$out"; : >"$err"
MANDY_CNF_DISABLE=1 nonexistent_mandy_cmd_42 >"$out" 2>"$err"
rc=$?
[ "$rc" -eq 127 ] || { echo "Expected 127 when disabled, got $rc"; exit 1; }
! grep -q "mandy:" "$err" || { echo "Should not emit mandy output when disabled"; exit 1; }

echo "Bash command_not_found_handle tests PASSED"
'
