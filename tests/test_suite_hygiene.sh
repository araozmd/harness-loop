#!/bin/sh
# test_suite_hygiene.sh — the suite tree's own resource discipline (2026-10-25 incident).
#
# Two concurrent `tools/run-tests.sh` runs at --jobs 16 and 8 in sibling worktrees took a
# 10-core laptop to load 100, and the suites they killed left ~500 mktemp dirs (1 GB) under
# $TMPDIR, some a week old. Three properties keep that from recurring, and each is checked
# here structurally rather than asked for in prose:
#   R1 every suite (and tests/lib helper) that creates a temp dir traps EXIT *and* HUP/INT/TERM,
#      so a kill still runs the cleanup (an EXIT-only trap does not fire on signal death in dash)
#   R2 run-tests.sh defaults to --jobs 4 and clamps a higher request to HARNESS_TEST_JOBS_MAX
#      (default 4), with a warning naming the clamp
#   R3 run-tests.sh refuses to start while another run holds the per-machine lock (exit 5,
#      names the holder pid, does not wait), and reclaims a stale lock whose pid is gone
#
# Constraints (permanent-suite anti-pattern): no VERSION literal, no diff against main.
# The runner marks the suites it starts as NESTED (HARNESS_RUN_TESTS_NESTED=1) so a suite that
# calls the runner does not trip the machine lock; this suite tests that lock, so it unsets
# the marker on every runner call below.
# Zero deps: POSIX sh + grep + awk. Self-cleaning; never touches the real $TMPDIR lock.

set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
RUNNER="$ROOT/tools/run-tests.sh"
T="$(mktemp -d 2>/dev/null || mktemp -d -t harness-hyg)"
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "ok - $1"; }

# ── R1: temp-dir creators trap EXIT and HUP/INT/TERM ─────────────────────────────────────
_bad=""
for f in "$ROOT"/tests/*.sh "$ROOT"/tests/lib/*.sh; do
  [ -f "$f" ] || continue
  # a real mktemp CALL (not a comment that mentions mktemp)
  grep -q '^[^#]*mktemp' "$f" || continue
  grep -qE '^[[:space:]]*trap .*EXIT' "$f" || { _bad="$_bad ${f#$ROOT/}(no-EXIT-trap)"; continue; }
  grep -qE '^[[:space:]]*trap .*(INT|TERM)' "$f" || _bad="$_bad ${f#$ROOT/}(no-signal-trap)"
done
[ -z "$_bad" ] || fail "R1: mktemp users without full cleanup traps:$_bad"
pass "R1 every mktemp-using suite/helper traps EXIT and HUP/INT/TERM [trap_coverage]"

# ── R2: default jobs 4; higher request clamped to HARNESS_TEST_JOBS_MAX with a warning ────
grep -q '^jobs=4$' "$RUNNER" || fail "R2: run-tests.sh default is not jobs=4"
grep -q 'HARNESS_TEST_JOBS_MAX' "$RUNNER" || fail "R2: run-tests.sh does not read HARNESS_TEST_JOBS_MAX"
# Behavioural: a bogus suite path makes the runner stop at discovery (exit 4) — AFTER the
# clamp has printed, so the warning is observable without running any suite. The sandboxed
# TMPDIR keeps this run's machine lock away from the real one.
mkdir -p "$T/tmp"
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" HARNESS_TEST_JOBS_MAX=2 sh "$RUNNER" --jobs 9 "$T/no-such-suite.sh" >"$T/o2.txt" 2>"$T/e2.txt" || _rc=$?
grep -q 'exceeds HARNESS_TEST_JOBS_MAX=2' "$T/e2.txt" \
  || { cat "$T/e2.txt" >&2; fail "R2: --jobs 9 under HARNESS_TEST_JOBS_MAX=2 printed no clamp warning"; }
grep -q 'clamped to 2' "$T/e2.txt" || fail "R2: clamp warning does not name the clamped value"
[ "$_rc" -ne 0 ] || fail "R2: a bogus suite path exited zero"
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" sh "$RUNNER" --jobs 4 "$T/no-such-suite.sh" >/dev/null 2>"$T/e2b.txt" || _rc=$?
grep -q 'HARNESS_TEST_JOBS_MAX' "$T/e2b.txt" && fail "R2: --jobs 4 at the default cap was clamped (warning printed)"
pass "R2 default --jobs 4; a higher request is clamped to HARNESS_TEST_JOBS_MAX with a warning [jobs_cap]"

# ── R3: one run per machine — a live holder refuses (exit 5, names pid); a stale lock clears ─
_lock="$T/tmp/harness-run-tests.lock"
printf '%s\n' "$$" >"$_lock"      # this shell IS alive ⇒ live holder
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" sh "$RUNNER" --jobs 1 "$T/no-such-suite.sh" >"$T/o3.txt" 2>"$T/e3.txt" || _rc=$?
[ "$_rc" -eq 5 ] || { cat "$T/e3.txt" >&2; fail "R3: a held lock did not exit 5 (got $_rc)"; }
grep -q "pid $$" "$T/e3.txt" || fail "R3: refusal does not name the holder pid"
grep -qi 'not waiting' "$T/e3.txt" || fail "R3: refusal does not say it will not wait"
[ -f "$_lock" ] || fail "R3: the refused run removed the live holder's lock"
# stale: a pid that cannot be alive
printf '%s\n' 999999999 >"$_lock"
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" sh "$RUNNER" --jobs 1 "$T/no-such-suite.sh" >/dev/null 2>"$T/e3b.txt" || _rc=$?
[ "$_rc" -ne 5 ] || { cat "$T/e3b.txt" >&2; fail "R3: a stale lock (dead pid) was treated as held"; }
[ ! -e "$_lock" ] || fail "R3: the runner left its own lock behind after exiting ($_rc)"
pass "R3 live holder ⇒ exit 5 naming the pid, no wait; stale lock reclaimed and released [machine_lock]"

# E99-F198: under test-gate (HARNESS_TEST_SLOT set) the lock is per slot, so another slot runs
printf '%s\n' "$$" >"$_lock"
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" HARNESS_TEST_SLOT=2 sh "$RUNNER" --jobs 1 "$T/no-such-suite.sh" >/dev/null 2>"$T/e3c.txt" || _rc=$?
[ "$_rc" -ne 5 ] || { cat "$T/e3c.txt" >&2; fail "R3: a run in gate slot 2 was refused by the machine-wide lock"; }
printf '%s\n' "$$" >"$_lock.slot2"
_rc=0
env -u HARNESS_RUN_TESTS_NESTED TMPDIR="$T/tmp" HARNESS_TEST_SLOT=2 sh "$RUNNER" --jobs 1 "$T/no-such-suite.sh" >/dev/null 2>"$T/e3d.txt" || _rc=$?
[ "$_rc" -eq 5 ] || fail "R3: a second run in the same gate slot was not refused (got $_rc)"
rm -f "$_lock" "$_lock.slot2"
pass "R3 under test-gate the lock is per slot: another slot runs, the same slot refuses [slot_lock]"

# E99-F198: path_without resolves the real python3 when SOURCED, so a caller that narrows PATH
# for the call still works where python3 lives off it, or is a launcher (Homebrew, pyenv).
mkdir -p "$T/pw-bin" "$T/pw-hide"
# python3 here is a launcher like a pyenv shim: a bash script, which the narrowed PATH cannot run.
printf '#!/usr/bin/env bash\nexec %s "$@"\n' "$(python3 -c 'import sys; print(sys.executable)')" >"$T/pw-bin/python3"
chmod +x "$T/pw-bin/python3"; : >"$T/pw-hide/gh"; chmod +x "$T/pw-hide/gh"
_pw_out="$(PATH="$T/pw-bin:$PATH" sh -c '. "$1/tests/lib/path_without.sh"; PATH="$2/pw-hide" path_without "$2" gh' _ "$ROOT" "$T")" \
  || fail "R3: path_without failed when python3 is not on the narrowed PATH"
case "$_pw_out" in *pw-hide*) fail "R3: path_without kept the directory holding gh: $_pw_out" ;; esac
pass "path_without works with python3 off the narrowed PATH and hides the named command [path_without_python]"

# ── R4: a signal exits (into the EXIT cleanup) — cleanup is never bound to a signal alone ──
grep -qE "^[[:space:]]*trap 'exit 1' HUP INT TERM" "$RUNNER" || fail "R4: run-tests.sh has no trap 'exit 1' HUP INT TERM"
! grep -qE "^[[:space:]]*trap '[^']*release_run_lock[^']*' [A-Z ]*(HUP|INT|TERM)" "$RUNNER" \
  || fail "R4: run-tests.sh binds release_run_lock to a signal without exiting (the run would resume unlocked)"
pass "R4 signals exit non-zero into the EXIT cleanup; the lock is never released while the run continues [signal_exit]"


# E99-F199: each suite runs with a private TMPDIR that the runner removes when it ends, so a
# suite that forgets to clean a mktemp file or folder (even a read-only one) leaves nothing.
mkdir -p "$T/tmp4"
cat >"$T/leaky_suite.sh" <<'SUITE'
#!/bin/sh
printf '%s\n' "${TMPDIR:-}" >"$LEAK_REPORT"
mktemp >/dev/null
d="$(mktemp -d)"; mkdir "$d/ro"; : >"$d/ro/f"; chmod 500 "$d/ro"
SUITE
_rc=0
env -u HARNESS_RUN_TESTS_NESTED -u HARNESS_TEST_SLOT TMPDIR="$T/tmp4" LEAK_REPORT="$T/leak.txt" \
  sh "$RUNNER" --jobs 1 "$T/leaky_suite.sh" >/dev/null 2>"$T/e4.txt" || _rc=$?
[ "$_rc" -eq 0 ] || { cat "$T/e4.txt" >&2; fail "F199: the leaky fixture suite failed (rc $_rc)"; }
_seen="$(cat "$T/leak.txt")"
case "$_seen" in "$T/tmp4"/?*) : ;; *) fail "F199: the suite did not get a private TMPDIR under the runner's (got '$_seen')" ;; esac
[ ! -e "$_seen" ] || fail "F199: the suite's private TMPDIR survived the run: $_seen"
_left="$(ls -A "$T/tmp4")"
[ -z "$_left" ] || fail "F199: the run left files in TMPDIR: $_left"
pass "each suite gets a private TMPDIR the runner removes, leaks included [suite_tmpdir]"

# E99-F199: `env -i` drops TMPDIR, so a tool run under it writes to /tmp and the runner's
# private TMPDIR cannot collect what it leaves. Every `env -i` in a suite passes TMPDIR on.
_bad=""
for f in "$ROOT"/tests/*.sh "$ROOT"/tests/lib/*.sh; do
  [ -f "$f" ] || continue
  case "$f" in */test_suite_hygiene.sh) continue ;; esac
  _hits="$(grep -n '^[^#]*env -i ' "$f" | grep -v 'TMPDIR=' | grep -v "grep -[a-zA-Z]* '[^']*env -i" || :)"
  [ -z "$_hits" ] || _bad="$_bad ${f#$ROOT/}:$(printf '%s\n' "$_hits" | cut -d: -f1 | tr '\n' ',')"
done
[ -z "$_bad" ] || fail "F199: env -i without TMPDIR (pass TMPDIR=\"\${TMPDIR:-/tmp}\"):$_bad"
pass "every env -i in the suites passes TMPDIR on [env_i_tmpdir]"

echo "ALL PASSED (test_suite_hygiene.sh)"
