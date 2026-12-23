#!/bin/sh
# test_focused_rounds.sh — E99-F195: focused review rounds and one full run to approve.
#
# Drives the real tools/test-gate.py --focused and tools/focused-tests.sh against
# throwaway repos with a sandboxed cache and slot dir. Nothing touches ~/.cache or the
# live board.

set -eu
LC_ALL=C; export LC_ALL

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
GATE="$ROOT/tools/test-gate.py"
FOCUSED="${FOCUSED_TESTS_TOOL:-$ROOT/tools/focused-tests.sh}"   # override: mutation checks
GATE="${TEST_GATE_TOOL:-$GATE}"
T="$(mktemp -d 2>/dev/null || mktemp -d -t focused)"
trap 'rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "ok - $1"; }

command -v git >/dev/null 2>&1 || { echo "skip - git unavailable"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "skip - python3 unavailable"; exit 0; }

# ── gate --focused ──────────────────────────────────────────────────────────────────────
R="$T/repo"
mkdir -p "$R/.harness"
git -C "$R" init -q
git -C "$R" config user.email t@example.com
git -C "$R" config user.name T
git -C "$R" checkout -q -b main
cat >"$R/.harness/harness.config.yaml" <<'EOF'
verification:
  test_command: "sh full.sh"
  focused_test_command: "sh focused.sh"
EOF
printf 'echo full >> "%s/log"\nexit "${FULL_RC:-0}"\n' "$T" >"$R/full.sh"
printf 'echo focused >> "%s/log"\nexit "${FOCUSED_RC:-0}"\n' "$T" >"$R/focused.sh"
git -C "$R" add -A && git -C "$R" commit -q -m seed

export HARNESS_CACHE_DIR="$T/cache" HARNESS_TEST_SLOT_DIR="$T/slots"
export HARNESS_TEST_WAIT=0
gate() { python3 "$GATE" --root "$R" "$@"; }
count() { grep -c "^$1\$" "$T/log" 2>/dev/null || true; }

gate --focused >/dev/null 2>&1 || fail "focused run failed"
[ "$(count focused)" = 1 ] && [ "$(count full)" = 0 ] || fail "--focused did not run focused_test_command alone"
pass "--focused runs verification.focused_test_command"

gate >/dev/null 2>&1
[ "$(count full)" = 1 ] || fail "a focused green stood in for the full gate"
pass "a focused green is never a full-gate receipt"

gate --focused >/dev/null 2>&1
[ "$(count focused)" = 2 ] || fail "a full-gate receipt skipped a focused run"
gate >"$T/o" 2>/dev/null
grep -q 'green, reused' "$T/o" || fail "the full green was not reused on the same tree"
pass "a full-gate receipt never skips a focused run, and survives one"

_rc=0; FOCUSED_RC=1 gate --focused >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "a red focused run did not fail"
gate >"$T/o" 2>/dev/null
grep -q 'green, reused' "$T/o" || fail "a red focused run deleted the full gate's receipt"
pass "a red focused run returns its code and leaves the full receipt alone"

# E99-F197: after a full green, a focused run lists only what changed since that tree.
printf 'cat "$HARNESS_CHANGED_FILES" > "%s/changed"; echo "$HARNESS_CHANGED_FROM" > "%s/from"; echo focused >> "%s/log"\n' "$T" "$T" "$T" >"$R/focused.sh"
_seed="$(git -C "$R" rev-parse HEAD)"
printf 'one\n' >"$R/early.txt"
git -C "$R" add -A && git -C "$R" commit -q -m early
gate --base "$_seed" >/dev/null 2>&1 || fail "full gate failed"
_green_tree="$(git -C "$R" rev-parse 'HEAD^{tree}')"
printf 'two\n' >"$R/late.txt"
gate --focused --base "$_seed" >/dev/null 2>"$T/e" || fail "focused run after a green failed"
[ "$(cat "$T/changed")" = "late.txt" ] \
  || fail "a focused run after a full green listed more than the change since it: $(tr '\n' ' ' <"$T/changed")"
[ "$(cat "$T/from")" = "$_green_tree" ] || fail "HARNESS_CHANGED_FROM is not the last green tree"
grep -q 'since the last full green' "$T/e" || fail "the narrowed list was not announced"
gate --focused --fresh --base "$_seed" >/dev/null 2>&1
grep -qx early.txt "$T/changed" || fail "--fresh did not list against the base again"
rm -rf "$T/cache/last-green"
gate --focused --base "$_seed" >/dev/null 2>&1
grep -qx early.txt "$T/changed" || fail "with no last green, the list was not taken against the base"
pass "after a full green, a focused run lists only the change since it (E99-F197)"
rm -f "$R/late.txt"
printf 'cat "$HARNESS_CHANGED_FILES" > "%s/changed" 2>/dev/null; echo focused >> "%s/log"\nexit "${FOCUSED_RC:-0}"\n' "$T" "$T" >"$R/focused.sh"
git -C "$R" add -A && git -C "$R" commit -q -m restore

# A full run that fails on the same tree disproves its last green (Codex #372 round 2).
gate --base "$_seed" >/dev/null 2>&1 || fail "full gate failed"
_rc=0; FULL_RC=1 gate --fresh --base "$_seed" >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "the failing full retry did not fail"
printf 'three\n' >"$R/late2.txt"
gate --focused --base "$_seed" >/dev/null 2>"$T/e" || fail "focused run after a failed retry failed"
! grep -q 'since the last full green' "$T/e" || fail "a focused run narrowed to a green that a later full run refuted"
grep -qx early.txt "$T/changed" || fail "after a refuted green, the list was not taken against the base"
rm -f "$R/late2.txt"
pass "a failed full retry on the same tree refutes its last green"

sed -i.bak '/focused_test_command/d' "$R/.harness/harness.config.yaml"
_f=$(count full)
gate --focused --fresh >/dev/null 2>"$T/e" || fail "fallback run failed"
[ "$(count full)" = $((_f + 1)) ] || fail "--focused with no focused_test_command did not run the full gate"
grep -q 'running the full gate instead' "$T/e" || fail "the fallback was not announced"
pass "with no focused_test_command, --focused runs the full gate and says so"

# ── tools/focused-tests.sh ──────────────────────────────────────────────────────────────
F="$T/fx"
mkdir -p "$F/tools" "$F/tests/lib"
cp "$FOCUSED" "$F/tools/focused-tests.sh"
cp "${TEST_SELECT_TOOL:-$ROOT/tools/test-select.py}" "$F/tools/test-select.py"
printf 'echo "RUN:$*"\n' >"$F/tools/run-tests.sh"      # stub: print the suites it was given
printf 'sh "$ROOT/tools/alpha.py"\n' >"$F/tests/test_a.sh"
printf 'grep -q x agents/beta.md\n' >"$F/tests/test_b.sh"
printf 'true\n' >"$F/tests/test_c.sh"
ft() { printf '%s\n' "$@" >"$T/changed"; HARNESS_CHANGED_FILES="$T/changed" sh "$F/tools/focused-tests.sh" 2>"$T/e"; }

[ "$(ft tools/alpha.py)" = "RUN:tests/test_a.sh" ] || fail "alpha.py did not pick exactly test_a"
[ "$(ft agents/beta.md tools/alpha.py)" = "RUN:tests/test_a.sh tests/test_b.sh" ] \
  || fail "two changed files did not pick both naming suites: $(ft agents/beta.md tools/alpha.py)"
[ "$(ft tests/test_c.sh)" = "RUN:tests/test_c.sh" ] || fail "a changed suite did not run itself"
pass "picks the suites that name a changed file, and changed suites themselves"

[ "$(ft tests/lib/helpers.sh)" = "RUN:" ] || fail "shared test plumbing did not run every suite"
[ "$(ft tools/run-tests.sh)" = "RUN:" ] || fail "a runner change did not run every suite"
[ "$(HARNESS_CHANGED_FILES= sh "$F/tools/focused-tests.sh" 2>/dev/null)" = "RUN:" ] \
  || fail "no change list did not run every suite"
pass "shared plumbing, the runner, or no change list run every suite"

_o="$(ft docs/unnamed.txt)"; _rc=$?
[ -z "$_o" ] && [ "$_rc" = 0 ] || fail "an untraced-only change ran something: $_o"
grep -q 'UNTRACED.*docs/unnamed.txt' "$T/e" || fail "the untraced file was not named: $(cat "$T/e")"
_o="$(ft docs/unnamed.txt tools/alpha.py)"
[ "$_o" = "RUN:tests/test_a.sh" ] && grep -q 'UNTRACED.*docs/unnamed.txt' "$T/e" \
  || fail "a mix did not run the traced suite and name the untraced file"
pass "files no suite names are listed as UNTRACED, never hidden"

# ── a fresh install seeds focused_test_command empty ───────────────────────────────────
grep -q '^  focused_test_command: "sh tools/focused-tests.sh"' "$ROOT/harness.config.yaml" \
  || fail "this repo's focused_test_command is not tools/focused-tests.sh"
I="$T/install"; mkdir -p "$I" "$T/home" "$T/codex"
git -C "$I" init -q
HOME="$T/home" CODEX_HOME="$T/codex" HARNESS_AGENTS=claude sh "$ROOT/harness-install.sh" "$I" >"$T/install.log" 2>&1 \
  || { tail -20 "$T/install.log" >&2; fail "sandboxed install failed"; }
grep -q '^  focused_test_command: ""' "$I/.harness/harness.config.yaml" \
  || fail "a fresh install inherited this repo's focused_test_command"
[ -x "$I/.harness/tools/test-gate.py" ] || fail "test-gate.py was not installed executable"
pass "a fresh install seeds focused_test_command empty and installs the gate"
