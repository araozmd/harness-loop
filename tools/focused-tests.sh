#!/bin/sh
# focused-tests.sh — run only the harness suites a change can affect. (E99-F195, E99-F197)
#
# This repository's verification.focused_test_command. tools/test-gate.py --focused runs it
# with HARNESS_CHANGED_FILES listing the changed paths: those changed since the last full
# green in this worktree when there is one, else those changed against the base.
# tools/test-select.py picks the suites:
#   - a file few suites name: the suites that name it (outside comments);
#   - a file most suites use (harness-install.sh, init.sh, ...): the suites that name a term
#     the diff changed in it (a flag, an env var, a function or key, a path), plus a smoke set;
#   - shared test plumbing, or no change list: every suite;
#   - a changed file no suite names: listed as UNTRACED, never hidden.
# Picking too much is safe; picking too little only delays a failure to the full gate, which
# still runs (`sh tools/run-tests.sh`) on the tree a Reviewer approves. This repository has
# no CI test run, so that full gate is the only net: a miss here waits for it.
#
# Exit codes: run-tests.sh's own; 0 with "nothing to run" when no suite is picked.

set -eu
LC_ALL=C; export LC_ALL

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
RUNNER="$ROOT/tools/run-tests.sh"

picked="$(python3 "$ROOT/tools/test-select.py" --explain)" || {
  echo "focused-tests: test-select.py failed; running every suite" >&2
  exec sh "$RUNNER"
}
if [ "$picked" = ALL ]; then
  echo "focused-tests: running every suite" >&2
  exec sh "$RUNNER"
fi
if [ -z "$picked" ]; then
  echo "focused-tests: no suite is affected by the change; nothing to run" >&2
  exit 0
fi
set -- $picked
total=$(ls "$ROOT"/tests/test_*.sh | wc -l | tr -d ' ')
echo "focused-tests: $# of $total suites" >&2
cd "$ROOT"
exec sh "$RUNNER" "$@"
