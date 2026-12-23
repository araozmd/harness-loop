#!/bin/sh
# test_test_select.sh — E99-F197: tools/test-select.py picks suites by what a diff changed.
#
# Env override (mutation testing): TEST_SELECT_TOOL replaces tools/test-select.py.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SEL="${TEST_SELECT_TOOL:-$ROOT/tools/test-select.py}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email t@example.com
git config --global user.name t
git config --global init.defaultBranch main
fails=0; n=0
check() { n=$((n + 1)); if eval "$2"; then echo "ok $n - $1"; else fails=$((fails + 1)); echo "not ok $n - $1"; fi; }

# A fixture repo: 20 suites. 12 run harness-install.sh (hot), each also naming its own flag.
F="$T/repo"; mkdir -p "$F/tools" "$F/tests/lib/umbrella" "$F/agents"
cp "$SEL" "$F/tools/test-select.py"
cat > "$F/harness-install.sh" <<'EOF'
#!/bin/sh
# installer
case "$1" in
  --flag-one) echo one ;;
  --flag-two) echo two ;;
esac
EOF
i=1
while [ "$i" -le 20 ]; do
  if [ "$i" -le 12 ]; then
    printf 'sh "$ROOT/harness-install.sh" --flag-n%s\n' "$i" > "$F/tests/test_s$i.sh"
  else
    printf 'true\n' > "$F/tests/test_s$i.sh"
  fi
  i=$((i + 1))
done
printf 'sh "$ROOT/harness-install.sh" --flag-one\n' > "$F/tests/test_install.sh"
printf 'sh "$ROOT/harness-install.sh" --flag-two\n' > "$F/tests/test_two.sh"
# a suite that reaches the installer only through a helper
printf 'sh "$SRC/harness-install.sh" --umbrella "$1" --flag-two\n' > "$F/tests/lib/umbrella/audit.sh"
printf '. "$ROOT/tests/lib/umbrella/audit.sh"\n' > "$F/tests/test_via_helper.sh"
# names the installer only in a comment
printf '# see harness-install.sh\ntrue\n' > "$F/tests/test_comment.sh"
echo "role" > "$F/agents/role.md"
printf 'grep -q role "$ROOT/agents/role.md"\n' > "$F/tests/test_role.sh"
git -C "$F" init -q && git -C "$F" add -A && git -C "$F" commit -q -m base
sel() { python3 "$F/tools/test-select.py" --base HEAD --explain "$@" 2>"$T/why"; }

# cold file: the suites that name it
echo "role two" > "$F/agents/role.md"
check "a cold file picks the suites that name it" '[ "$(sel agents/role.md)" = "tests/test_role.sh" ]'
git -C "$F" checkout -q -- agents/role.md

# hot file, a flag changed: only the suites naming that flag, plus the smoke set
sed -i 's/--flag-two) echo two/--flag-two) echo TWO/' "$F/harness-install.sh"
out="$(sel harness-install.sh)"
check "a hot file picks the suites that name a changed term" 'printf "%s\n" "$out" | grep -qx tests/test_two.sh'
check "a suite that reaches the file through a tests/lib helper counts" 'printf "%s\n" "$out" | grep -qx tests/test_via_helper.sh'
check "the smoke set rides along" 'printf "%s\n" "$out" | grep -qx tests/test_install.sh'
check "suites that name only other flags are left out" '! printf "%s\n" "$out" | grep -q "test_s[0-9]"'
check "a mention in a comment does not count" '! printf "%s\n" "$out" | grep -q test_comment'
check "the explanation names the term" 'grep -q "terms --flag-two" "$T/why"'
git -C "$F" checkout -q -- harness-install.sh

# hot file, a change with no telling term: every suite that names it
sed -i 's/^# installer/# the installer script/' "$F/harness-install.sh"
out="$(sel harness-install.sh)"
check "a hot change with no telling term picks every naming suite" '[ "$(printf "%s\n" "$out" | grep -c .)" = 15 ]'
check "...and says so" 'grep -q "no telling term" "$T/why"'
git -C "$F" checkout -q -- harness-install.sh

# a term that more than half the suites name says nothing and is dropped
i=13; while [ "$i" -le 20 ]; do printf 'echo --flag-common\n' > "$F/tests/test_s$i.sh"; i=$((i + 1)); done
i=1; while [ "$i" -le 12 ]; do printf 'sh "$ROOT/harness-install.sh" --flag-common --flag-n%s\n' "$i" > "$F/tests/test_s$i.sh"; i=$((i + 1)); done
printf 'sh "$ROOT/harness-install.sh" --flag-one --flag-common\n' > "$F/tests/test_install.sh"
git -C "$F" add -A && git -C "$F" commit -q -m common
printf '  --flag-common) echo c ;;\n  --flag-two) echo 2 ;;\n' >> "$F/harness-install.sh"
out="$(sel harness-install.sh)"
check "a noise term (named by most suites) is dropped" '! printf "%s\n" "$out" | grep -q "test_s[0-9]" && printf "%s\n" "$out" | grep -qx tests/test_two.sh'
git -C "$F" checkout -q -- harness-install.sh

# plumbing, changed suites, untraced files
check "shared test plumbing selects ALL" '[ "$(sel tests/lib/umbrella/audit.sh)" = ALL ]'
check "a changed suite selects itself" '[ "$(sel tests/test_s20.sh)" = tests/test_s20.sh ]'
check "an untraced file selects nothing and is named" '[ -z "$(sel docs/x.txt)" ] && grep -q "UNTRACED.*docs/x.txt" "$T/why"'
check "no change list selects ALL" '[ "$(HARNESS_CHANGED_FILES= python3 "$F/tools/test-select.py")" = ALL ]'

# HARNESS_CHANGED_FROM is what diff terms are read against
sed -i 's/--flag-two) echo two/--flag-two) echo zwei/' "$F/harness-install.sh"
git -C "$F" commit -q -am two
printf 'harness-install.sh\n' > "$T/list"
out="$(HARNESS_CHANGED_FILES="$T/list" HARNESS_CHANGED_FROM=HEAD~1 python3 "$F/tools/test-select.py" 2>/dev/null)"
check "terms come from HARNESS_CHANGED_FROM" 'printf "%s\n" "$out" | grep -qx tests/test_two.sh'
out="$(HARNESS_CHANGED_FILES="$T/list" HARNESS_CHANGED_FROM=HEAD python3 "$F/tools/test-select.py" 2>/dev/null)"
check "no diff against HARNESS_CHANGED_FROM means no telling term" '[ "$(printf "%s\n" "$out" | grep -c .)" = 15 ]'

# replay runs on the fixture's own merge history, never on this checkout's remote refs
git -C "$F" checkout -q -b pr-one
sed -i 's/--flag-two) echo zwei/--flag-two) echo drei/' "$F/harness-install.sh"
git -C "$F" commit -q -am "pr one"
git -C "$F" checkout -q -
git -C "$F" merge -q --no-ff -m "Merge pull request #1 from someone/pr-one" pr-one
python3 "$F/tools/test-select.py" --replay 3 --base HEAD >"$T/replay" 2>&1; rc=$?
check "--replay reports on merged PRs" '[ "$rc" = 0 ] && grep -q "later rounds (since the last full green)" "$T/replay"'
python3 "$F/tools/test-select.py" --replay 3 --base HEAD~1 >"$T/replay" 2>&1; rc=$?
check "--replay with no merged PRs says so and exits 0" '[ "$rc" = 0 ] && grep -q "nothing to replay" "$T/replay"'

echo "# $n checks, $fails failed"
[ "$fails" = 0 ]
