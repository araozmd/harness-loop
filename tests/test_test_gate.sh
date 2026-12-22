#!/bin/sh
# test_test_gate.sh — E99-F194: tools/test-gate.py, the machine-aware test gate.
#
# Behavioral: every check drives the real tool against a throwaway git repo with its own
# .harness/harness.config.yaml, a sandboxed cache dir and slot dir. Nothing touches the
# developer's ~/.cache or the live board.

set -eu
LC_ALL=C; export LC_ALL

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
TOOL="${TEST_GATE_TOOL:-$ROOT/tools/test-gate.py}"   # override: mutation checks
T="$(mktemp -d 2>/dev/null || mktemp -d -t testgate)"
trap 'kill $holder 2>/dev/null || true; rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM
holder=""

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "ok - $1"; }

command -v git >/dev/null 2>&1 || { echo "skip - git unavailable"; exit 0; }
command -v python3 >/dev/null 2>&1 || { echo "skip - python3 unavailable"; exit 0; }

R="$T/repo"
mkdir -p "$R/.harness"
git -C "$R" init -q
git -C "$R" config user.email t@example.com
git -C "$R" config user.name T
git -C "$R" checkout -q -b main
cat >"$R/.harness/harness.config.yaml" <<'EOF'
project:
  test_command: "echo wrong block"
verification:
  init_script: ./init.sh
  test_command: "sh count.sh"   # a comment
  lint_command: ""
EOF
# count.sh appends one line per real run, so the number of lines is the number of runs.
printf 'echo run >> "%s/runs"\nexit "${GATE_RC:-0}"\n' "$T" >"$R/count.sh"
git -C "$R" add -A && git -C "$R" commit -q -m seed

export HARNESS_CACHE_DIR="$T/cache" HARNESS_TEST_SLOT_DIR="$T/slots"
export HARNESS_TEST_WAIT=0
unset HARNESS_TEST_SLOTS HARNESS_TEST_JOBS 2>/dev/null || true
gate() { python3 "$TOOL" --root "${GATE_ROOT:-$R}" "$@"; }
runs() { [ -f "$T/runs" ] && wc -l <"$T/runs" | tr -d ' ' || echo 0; }

# ── config: test_command comes from verification:, not another block; comment stripped ──
gate >/dev/null 2>"$T/e" || fail "first gate run failed: $(cat "$T/e")"
[ "$(runs)" = 1 ] || fail "test_command did not run once (runs=$(runs))"
grep -q 'sh count.sh$' "$T/e" || fail "gate did not name the verification.test_command: $(cat "$T/e")"
pass "reads verification.test_command (not a same-named key elsewhere) and runs it"

# ── receipt: same clean tree → reused, no second run ─────────────────────────────────────
gate >"$T/o" 2>"$T/e" || fail "reuse run failed"
[ "$(runs)" = 1 ] || fail "a clean, unchanged tree ran the suite again (runs=$(runs))"
grep -q 'green, reused' "$T/o" || fail "reuse not reported: $(cat "$T/o")"
pass "a pass on a clean tree is reused for the same tree and command"

gate --fresh >/dev/null 2>&1 || fail "--fresh run failed"
[ "$(runs)" = 2 ] || fail "--fresh did not run the suite (runs=$(runs))"
pass "--fresh always runs"

gate --command 'sh count.sh ' >/dev/null 2>&1
[ "$(runs)" = 3 ] || fail "a different command reused another command's receipt"
pass "a receipt covers one command only"

# ── dirty and untracked trees never reuse and never write a receipt ─────────────────────
echo x >"$R/new.txt"
gate >/dev/null 2>&1; gate >/dev/null 2>&1
[ "$(runs)" = 5 ] || fail "an untracked file allowed reuse (runs=$(runs))"
rm "$R/new.txt"
echo 'echo edited' >>"$R/count.sh"
gate >/dev/null 2>&1; gate >/dev/null 2>&1
[ "$(runs)" = 7 ] || fail "an uncommitted edit allowed reuse (runs=$(runs))"
pass "dirty or untracked trees always run"

# A new commit is a new tree: the old receipt does not apply.
git -C "$R" commit -qam edit
gate >/dev/null 2>&1
[ "$(runs)" = 8 ] || fail "a new commit reused the old tree's receipt (runs=$(runs))"
pass "a new tree runs"

# An old receipt (past 12 hours) is not trusted.
for _r in "$T"/cache/gate-receipts/*.json; do
  python3 - "$_r" <<'EOF2'
import json, sys
r = json.load(open(sys.argv[1])); r["passed_at"] -= 13 * 3600; json.dump(r, open(sys.argv[1], "w"))
EOF2
done
gate >/dev/null 2>&1
[ "$(runs)" = 9 ] || fail "a receipt older than 12 hours was reused (runs=$(runs))"
pass "a receipt expires after 12 hours"

# ── a failure is returned as-is and never receipted ─────────────────────────────────────
git -C "$R" commit -q --allow-empty -m again   # same tree as before? no: allow-empty keeps the tree
rm -rf "$T/cache/gate-receipts"
_rc=0; GATE_RC=3 gate >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 3 ] || fail "the command's exit code was not returned (got $_rc)"
gate >/dev/null 2>&1
[ "$(runs)" = 11 ] || fail "a failed run left a receipt (runs=$(runs))"
pass "the command's exit code is returned and a red run is never reused"

# ── receipts are per worktree ───────────────────────────────────────────────────────────
W="$T/wt"
git -C "$R" worktree add -q "$W" HEAD 2>/dev/null
GATE_ROOT="$W" gate >/dev/null 2>&1
[ "$(runs)" = 12 ] || fail "a receipt from one worktree was reused in another (runs=$(runs))"
pass "a receipt is valid only in the worktree that earned it"

# ── slots: full → exit 5 at once with wait 0; a killed holder frees its slot ────────────
HARNESS_TEST_SLOTS=1 python3 "$TOOL" --root "$R" --fresh --command 'sleep 30' >/dev/null 2>&1 &
holder=$!
_i=0
while [ "$_i" -lt 50 ]; do
  python3 "$TOOL" --status 2>/dev/null | grep -q 'slot-1: held' && break
  sleep 0.1; _i=$((_i + 1))
done
python3 "$TOOL" --status | grep -q 'slot-1: held' || fail "the holder never took slot 1"
_rc=0; HARNESS_TEST_SLOTS=1 gate --fresh >/dev/null 2>"$T/e" || _rc=$?
[ "$_rc" = 5 ] || fail "a full machine did not refuse with exit 5 (got $_rc)"
grep -q 'no free test slot' "$T/e" || fail "refusal message missing: $(cat "$T/e")"
_before=$(runs)
HARNESS_TEST_SLOTS=2 gate --fresh >/dev/null 2>&1 || fail "a second slot was not used"
[ "$(runs)" = $((_before + 1)) ] || fail "slot 2 run did not execute"
pass "slots are machine-wide: a full machine exits 5, a free slot runs"

kill -TERM "$holder"; wait "$holder" 2>/dev/null || true; holder=""
# The tool kills its test command's process group, so nothing keeps the slot.
_i=0
while [ "$_i" -lt 50 ]; do
  python3 "$TOOL" --status | grep -q 'slot-1: free' && break
  sleep 0.1; _i=$((_i + 1))
done
HARNESS_TEST_SLOTS=1 gate --fresh >/dev/null 2>&1 || fail "slot 1 was not freed after its holder was killed"
pass "a stopped run frees its slot (and stops its command)"

# Waiting: a short wait gives up with exit 5, and says it waited.
HARNESS_TEST_SLOTS=1 python3 "$TOOL" --root "$R" --fresh --command 'sleep 30' >/dev/null 2>&1 &
holder=$!
sleep 1
_rc=0; HARNESS_TEST_SLOTS=1 HARNESS_TEST_WAIT=1 gate --fresh >/dev/null 2>"$T/e" || _rc=$?
[ "$_rc" = 5 ] || fail "a timed-out wait did not exit 5 (got $_rc)"
grep -q 'waiting up to 1s' "$T/e" || fail "the wait was not announced: $(cat "$T/e")"
kill -TERM "$holder"; wait "$holder" 2>/dev/null || true; holder=""
pass "a bounded wait ends in exit 5"

# ── variables handed to the command ─────────────────────────────────────────────────────
git -C "$R" branch -q base HEAD
echo y >"$R/feature.txt"; git -C "$R" add feature.txt; git -C "$R" commit -qm feature
HARNESS_TEST_JOBS=3 gate --fresh --base base \
  --command 'echo "$HARNESS_TEST_JOBS $HARNESS_TEST_BASE $HARNESS_TEST_SLOT"; cat "$HARNESS_CHANGED_FILES"' \
  >"$T/o" 2>/dev/null || fail "env run failed"
grep -qx '3 base 1' "$T/o" || fail "jobs/base/slot not exported: $(cat "$T/o")"
grep -qx 'feature.txt' "$T/o" || fail "changed files list misses feature.txt: $(cat "$T/o")"
grep -qx 'count.sh' "$T/o" && fail "changed files list holds a file unchanged since base"
pass "exports HARNESS_TEST_JOBS, HARNESS_TEST_BASE, HARNESS_TEST_SLOT and the changed files"

# ── profile: recommendation, weekly cache, refresh ──────────────────────────────────────
python3 - "$TOOL" <<'EOF' || fail "recommend() bounds"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("g", sys.argv[1]); g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
G = 1024 ** 3
cases = [((4, 8 * G), 1), ((16, 32 * G), 2), ((32, 62 * G), 3), ((128, 512 * G), 4), ((64, 16 * G), 1)]
for (cpus, mem), want in cases:
    got = g.recommend({"cpus": cpus, "mem_bytes": mem})[0]
    assert got == want, (cpus, mem, got, want)
assert g.recommend({"cpus": 4, "mem_bytes": 8 * G})[1] == 2
assert g.recommend({"cpus": 2, "mem_bytes": 4 * G})[1] == 1
EOF
pass "slots follow CPUs and memory, bounded 1-4"

gate --profile | grep -q 'test slot' || fail "--profile printed no recommendation"
python3 - "$T/cache/machine.json" <<'EOF'
import json, sys
p = json.load(open(sys.argv[1])); p["cpus"] = 999; p["measured_at"] = 1
json.dump(p, open(sys.argv[1], "w"))
EOF
gate --profile | grep -q '999 CPUs' && fail "a profile older than a week was used"
python3 - "$T/cache/machine.json" <<'EOF'
import json, sys, time
p = json.load(open(sys.argv[1])); p["cpus"] = 999; p["measured_at"] = int(time.time())
json.dump(p, open(sys.argv[1], "w"))
EOF
gate --profile | grep -q '999 CPUs' || fail "a fresh cached profile was not used"
gate --profile --refresh | grep -q '999 CPUs' && fail "--refresh did not measure again"
pass "the profile is cached for a week and --refresh measures again"

# ── Codex #368: a red --fresh run voids the green it replaced ──────────────────────────
git -C "$R" checkout -q main 2>/dev/null || true
gate --fresh --command 'sh count.sh' >/dev/null 2>&1 || fail "seed green failed"
_rc=0; GATE_RC=1 gate --fresh --command 'sh count.sh' >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "the red fresh run did not fail"
_n=$(runs); gate --command 'sh count.sh' >"$T/o" 2>/dev/null || true
grep -q 'green, reused' "$T/o" && fail "a green was reused after a newer red run on the same tree"
[ "$(runs)" = $((_n + 1)) ] || fail "the run after a red did not execute"
pass "a red run on a tree voids that tree's earlier green"

# ── Codex #368: the resolved base is part of the receipt ────────────────────────────────
gate --base main --command 'sh count.sh' >/dev/null 2>&1   # a green against main (reused or new)
_n=$(runs); gate --base base --command 'sh count.sh' >/dev/null 2>&1
[ "$(runs)" = $((_n + 1)) ] || fail "a green against one base was reused against another"
gate --base base --command 'sh count.sh' >"$T/o" 2>/dev/null
grep -q 'green, reused' "$T/o" || fail "the same base did not reuse its own green"
pass "a receipt covers one resolved base only"

# ── Codex #368 r4: an earlier run that passes after a later one started records nothing ─
gate --fresh --command 'sh count.sh' >/dev/null 2>&1   # a green on this tree
HARNESS_TEST_SLOTS=2 gate --fresh --command 'sh count.sh && sleep 2' >/dev/null 2>&1 &   # slow pass
_slow=$!
sleep 0.7
_rc=0; GATE_RC=7 HARNESS_TEST_SLOTS=2 gate --fresh --command 'sh count.sh && sleep 2' >/dev/null 2>&1 || _rc=$?
wait "$_slow" || fail "the slow passing run failed"
[ "$_rc" = 7 ] || fail "the later run did not fail (rc $_rc)"
gate --command 'sh count.sh && sleep 2' >"$T/o" 2>/dev/null || true
grep -q 'green, reused' "$T/o" && fail "an earlier run's green survived a later red run of the same tree"
pass "only the latest run of a tree may record its green"

# ── Codex #368 r2: an unreadable diff fails closed; paths are exact ─────────────────────
_n=$(runs); _rc=0; gate --fresh --base no-such-base --command 'sh count.sh' >/dev/null 2>"$T/e" || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown --base did not exit 2 (got $_rc)"
[ "$(runs)" = "$_n" ] || fail "the command ran although the changed files could not be listed"
grep -q 'cannot list the changed files' "$T/e" || fail "no reason given: $(cat "$T/e")"
git -C "$R" checkout -q -b names
printf 'x\n' >"$R/café.py"; git -C "$R" add café.py; git -C "$R" commit -qm cafe
printf 'y\n' >"$R/two words.txt"
gate --fresh --base main --command 'cat "$HARNESS_CHANGED_FILES"' >"$T/o" 2>/dev/null || fail "names run failed"
grep -qx 'café.py' "$T/o" || fail "a non-ASCII path was not exported verbatim: $(cat "$T/o")"
grep -qx 'two words.txt' "$T/o" || fail "an untracked path with a space was not exported verbatim"
rm "$R/two words.txt"; git -C "$R" checkout -q main
pass "an unreadable diff exits 2 before running; changed paths are exported exactly"

# ── Codex #368: quoted commands are decoded exactly, never cut at an escaped quote ──────
cp "$R/.harness/harness.config.yaml" "$T/cfg.bak"
printf 'verification:\n  test_command: "true \\"quoted\\" && exit 7"\n' >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 7 ] || fail "an escaped quote truncated the command (rc $_rc, want 7)"
printf "verification:\n  test_command: 'x=''a''; [ \"\$x\" = a ] && exit 6'\n" >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 6 ] || fail "a doubled single quote truncated the command (rc $_rc, want 6)"
printf 'verification:\n  test_command: "true \\e && exit 7"\n' >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>"$T/e" || _rc=$?
[ "$_rc" = 2 ] || fail "an undecodable escape was not refused (rc $_rc)"
cp "$T/cfg.bak" "$R/.harness/harness.config.yaml"
pass "quoted test_command values decode exactly; undecodable ones exit 2"

# ── Codex #368 r3: the tree under test is the tool's own, never $HARNESS_DIR's ─────────
P="$T/primary"; mkdir -p "$P/.harness"
printf 'verification:\n  test_command: "exit 0"\n' >"$P/.harness/harness.config.yaml"
mkdir -p "$R/.harness/tools"; cp "$TOOL" "$R/.harness/tools/test-gate.py"
cp "$R/.harness/harness.config.yaml" "$T/cfg2.bak"
printf 'verification:\n  test_command: "exit 4"\n' >"$R/.harness/harness.config.yaml"
_rc=0; HARNESS_DIR="$P/.harness" python3 "$R/.harness/tools/test-gate.py" --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 4 ] || fail "the gate tested \$HARNESS_DIR's tree, not its own (rc $_rc, want 4)"
_rc=0; HARNESS_DIR="$P/.harness" python3 "$TOOL" --root "$R" --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 4 ] || fail "--root was not honoured over \$HARNESS_DIR (rc $_rc)"
rm -rf "$R/.harness/tools"
pass "a worker's gate tests its own tree even when HARNESS_DIR names the primary"

# ── Codex #368 r3: block-scalar test_command values ─────────────────────────────────────
printf 'verification:\n  test_command: |\n    x=1\n    [ "$x" = 1 ] && exit 9  # inline\n  lint_command: ""\n' >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 9 ] || fail "a literal block command did not run whole (rc $_rc, want 9)"
printf 'verification:\n  test_command: >-\n    test 1 =\n    1 && exit 8\n' >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 8 ] || fail "a folded block command did not run whole (rc $_rc, want 8)"
printf 'verification:\n  test_command: |2\n    exit 0\n' >"$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unsupported block indicator was not refused (rc $_rc)"
cp "$T/cfg2.bak" "$R/.harness/harness.config.yaml"
pass "literal and folded block commands run whole; unsupported indicators exit 2"

# ── usage ───────────────────────────────────────────────────────────────────────────────
sed -i.bak 's/test_command: "sh count.sh".*/test_command: ""/' "$R/.harness/harness.config.yaml"
_rc=0; gate --fresh >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an empty test_command did not exit 2 (got $_rc)"
_rc=0; gate --bogus >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown flag did not exit 2"
pass "empty test_command and unknown flags exit 2"
