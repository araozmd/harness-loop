#!/bin/sh
# focused-tests.sh — run only the harness suites that name a changed file. (E99-F195)
#
# This repository's verification.focused_test_command. tools/test-gate.py --focused runs it
# with HARNESS_CHANGED_FILES pointing at the changed paths, one per line. A suite is picked
# when it IS a changed file or when its text names a changed file's basename (the suites
# address the files they check by path: "$ROOT/tools/test-gate.py", agents/reviewer.md).
# Picking too much is safe; picking too little is not, so:
#   - a change to shared test plumbing (tests/lib, tests/fixtures, the dash allowlist,
#     tools/run-tests.sh) runs every suite;
#   - no change list at all runs every suite;
#   - a changed file that no suite names is listed as UNTRACED, never hidden.
# This is not the gate. The full `sh tools/run-tests.sh` still runs on the tree a Reviewer
# approves.
#
# Exit codes: run-tests.sh's own; 0 with "nothing to run" when no suite names a change.

set -eu
LC_ALL=C; export LC_ALL

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
RUNNER="$ROOT/tools/run-tests.sh"
list="${HARNESS_CHANGED_FILES:-}"

if [ -z "$list" ] || [ ! -f "$list" ]; then
  echo "focused-tests: no change list; running every suite" >&2
  exec sh "$RUNNER"
fi

picked=""; untraced=""; n=0
add() { case " $picked " in *" $1 "*) ;; *) picked="$picked $1" ;; esac; }

while IFS= read -r path || [ -n "$path" ]; do
  [ -n "$path" ] || continue
  n=$((n + 1))
  case "$path" in
    tests/lib/*|tests/fixtures/*|tests/dash-allowlist.txt|tools/run-tests.sh)
      echo "focused-tests: $path is shared test plumbing; running every suite" >&2
      exec sh "$RUNNER" ;;
    tests/test_*.sh)
      [ -f "$ROOT/$path" ] && add "tests/${path##*/}"
      continue ;;
  esac
  base="${path##*/}"
  hits="$(cd "$ROOT" && grep -l -F -- "$base" tests/test_*.sh 2>/dev/null || true)"
  if [ -z "$hits" ]; then
    untraced="$untraced $path"
    continue
  fi
  for s in $hits; do add "$s"; done
done <"$list"

[ -z "$untraced" ] || echo "focused-tests: UNTRACED (no suite names them):$untraced" >&2
if [ -z "$picked" ]; then
  echo "focused-tests: no suite names any of the $n changed files; nothing to run" >&2
  exit 0
fi
set -- $picked
total=$(ls "$ROOT"/tests/test_*.sh | wc -l | tr -d ' ')
echo "focused-tests: $# of $total suites for $n changed files" >&2
cd "$ROOT"
exec sh "$RUNNER" "$@"
