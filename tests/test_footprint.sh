#!/bin/sh
# test_footprint.sh — E99-F196: umbrella children marked `footprint: none` hold no harness,
# and deterministic guards keep it that way.
#
# Env overrides (mutation testing): FOOTPRINT_TOOL replaces tools/footprint.py in the direct
# calls; the cascade always installs the real tree's copy.
set -u
R="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FP="${FOOTPRINT_TOOL:-$R/tools/footprint.py}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM
export HOME="$T/home"; mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.email t@example.com
git config --global user.name t
git config --global init.defaultBranch main
unset HARNESS_DEFAULT_FOOTPRINT HARNESS_DIR
fails=0; n=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "not ok $n - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mkchild() { git init -q "$1" && git -C "$1" commit -q --allow-empty -m init; }
cascade() { sh "$R/harness-install.sh" --umbrella "$@" </dev/null >"$T/cascade.log" 2>&1; }
fp() { python3 "$FP" --harness "$U/.harness" "$@"; }
hook() { printf '%s' "$1" | python3 "$FP" --harness "$U/.harness" claude-hook 2>"$T/hook.err"; }

# ── fresh cascade: new children default to none ──────────────────────────────────────
U="$T/umb"; mkdir -p "$U"
mkchild "$U/api"; mkchild "$U/web"
# web already holds an install: it must stay installed.
mkdir -p "$U/web/.harness"; echo 0.1.0 > "$U/web/.harness/.harness-version"
cascade "$U"; rc=$?
check "cascade exits 3 for the unlanded installed child only" '[ "$rc" = 3 ] && grep -q "NOT COMMITTED in 1 of 2" "$T/cascade.log"'
check "manifest marks the new child none" 'grep -A2 "^  api:" "$U/umbrella.manifest.yaml" | grep -q "footprint: none"'
check "a child that already holds an install stays installed" 'grep -A2 "^  web:" "$U/umbrella.manifest.yaml" | grep -q "footprint: installed"'
check "nothing is written into a none child" '[ -z "$(ls -A "$U/api" | grep -v "^\.git$")" ]'
check "the none child's git status is clean" '[ -z "$(git -C "$U/api" status --porcelain --ignored)" ]'
check "the installed child gets the full install" '[ -f "$U/web/.harness/AGENTS.md" ]'
check "guard hooks installed in the none child" '[ -x "$U/api/.git/hooks/commit-msg" ] && [ -x "$U/api/.git/hooks/pre-push" ] && grep -q "harness:footprint-guard" "$U/api/.git/hooks/pre-push"'
check "the installed child gets no guard hooks" '[ ! -e "$U/web/.git/hooks/pre-push" ]'
check "the Claude Code hook is added to the umbrella" 'grep -q "footprint.py\\\\\" claude-hook" "$U/.claude/settings.json"'
check "a none child is not in the landing audit" '! grep -q "landed.*api\|unlanded.*api" "$T/cascade.log"'
check "list prints footprints" '[ "$(fp list | cut -f1,2 | tr "\t\n" ":,")" = "api:none,web:installed," ]'

# a second cascade keeps entries and footprints as they are
cascade "$U"
check "re-cascade is idempotent for footprints" '[ "$(grep -c "footprint: none" "$U/umbrella.manifest.yaml")" = 1 ]'

# --footprint=installed and the env default
U2="$T/umb2"; mkdir -p "$U2"; mkchild "$U2/svc"
cascade "$U2" --footprint=installed
check "--footprint=installed installs a new child" '[ -f "$U2/svc/.harness/AGENTS.md" ] && grep -q "footprint: installed" "$U2/umbrella.manifest.yaml"'
U3="$T/umb3"; mkdir -p "$U3"; mkchild "$U3/svc"
HARNESS_DEFAULT_FOOTPRINT=installed cascade "$U3"
check "HARNESS_DEFAULT_FOOTPRINT=installed installs a new child" '[ -f "$U3/svc/.harness/AGENTS.md" ]'
sh "$R/harness-install.sh" --umbrella "$U3" --footprint=bogus </dev/null >/dev/null 2>&1; rc=$?
check "an invalid --footprint is refused" '[ "$rc" != 0 ]'
mkdir -p "$T/single"; git init -q "$T/single"
sh "$R/harness-install.sh" --footprint=none "$T/single" </dev/null >/dev/null 2>&1; rc=$?
check "--footprint is refused without --umbrella" '[ "$rc" != 0 ] && [ ! -d "$T/single/.harness" ]'

# --shared-repo ignores none children too
U4="$T/umb4"; mkdir -p "$U4"; mkchild "$U4/svc"
cascade "$U4" --shared-repo
check "--shared-repo ignores a none child" 'grep -qx "/svc/" "$U4/.gitignore"'

# dry run reports the footprint
U5="$T/umb5"; mkdir -p "$U5"; mkchild "$U5/svc"
sh "$R/harness-install.sh" --umbrella "$U5" --dry-run </dev/null >"$T/dry.log" 2>&1
check "dry run says a new child gets hooks only" 'grep -q "guard hooks only (footprint: none, nothing installed) + add manifest entry:  svc" "$T/dry.log"'

# ── git hooks in the none child ──────────────────────────────────────────────────────
A="$U/api"
cm() { git -C "$A" commit -q "$@" >/dev/null 2>&1; }
echo a > "$A/a.txt"; git -C "$A" add a.txt
cm -m "feat(E03-F01): add a"; rc=$?
check "commit-msg refuses a feature id" '[ "$rc" != 0 ]'
cm -m "Run /sdd-next for a"; rc=$?
check "commit-msg refuses a slash command" '[ "$rc" != 0 ]'
cm -m "Update the harness gate"; rc=$?
check "commit-msg refuses harness wording" '[ "$rc" != 0 ]'
cm -m "Add a file"; rc=$?
check "commit-msg passes a plain message" '[ "$rc" = 0 ]'
printf 'Add a file\n\n# E03-F01 template comment\n' > "$T/cmsg.txt"
(cd "$A" && python3 "$FP" --harness "$U/.harness" commit-msg "$T/cmsg.txt" >/dev/null 2>&1); rc=$?
check "commit-msg ignores a marker in a # template comment line" '[ "$rc" = 0 ]'
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -m "Add x"; rc=$?
check "commit-msg refuses a staged harness path" '[ "$rc" != 0 ]'
git -C "$A" reset -q; rm -rf "$A/.harness"
printf 'see <!-- harness:begin --> here\n' > "$A/doc.md"; git -C "$A" add doc.md
cm -m "Add doc"; rc=$?
check "commit-msg refuses a harness marker in added lines" '[ "$rc" != 0 ]'
git -C "$A" reset -q; rm -f "$A/doc.md"
git -C "$A" switch -q -c fix/E03-F01-thing
echo b > "$A/b.txt"; git -C "$A" add b.txt
cm -m "Add b"; rc=$?
check "commit-msg refuses a harness-style branch" '[ "$rc" != 0 ]'
git -C "$A" reset -q; rm -f "$A/b.txt"; git -C "$A" switch -q main; git -C "$A" branch -q -D fix/E03-F01-thing

git init -q --bare "$T/remote.git"; git -C "$A" remote add origin "$T/remote.git"
push() { git -C "$A" push -q origin "$@" >/dev/null 2>&1; }
push HEAD:refs/heads/add-a; rc=$?
check "pre-push passes plain commits" '[ "$rc" = 0 ]'
push HEAD:refs/heads/sdd/add-a; rc=$?
check "pre-push refuses a harness-style branch name" '[ "$rc" != 0 ]'
cm --allow-empty -n -m "E04-F02 wip"
push HEAD:refs/heads/add-a; rc=$?
check "pre-push refuses a commit that skipped commit-msg" '[ "$rc" != 0 ]'
git -C "$A" reset -q --hard HEAD~1
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -n -m "Add x"
git -C "$A" rm -q -r .harness; cm -m "Remove x"
push HEAD:refs/heads/add-a; rc=$?
check "pre-push refuses history that added a harness file, even if removed later" '[ "$rc" != 0 ]'
git -C "$A" reset -q --hard HEAD~2

# a merge that adds a harness file during the merge itself (diff-tree shows merges as empty)
_base="$(git -C "$A" rev-parse HEAD)"; _br="$(git -C "$A" symbolic-ref --short HEAD)"
git -C "$A" checkout -q -b side; echo s > "$A/side.txt"; git -C "$A" add side.txt; cm -m "Side"
git -C "$A" checkout -q "$_br"; echo m > "$A/main.txt"; git -C "$A" add main.txt; cm -m "Main"
git -C "$A" merge -q --no-ff --no-commit side >/dev/null 2>&1
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -n -m "Merge side"
push HEAD:refs/heads/add-a; rc=$?
check "pre-push refuses a merge that itself adds a harness file" '[ "$rc" != 0 ]'
git -C "$A" reset -q --hard "$_base"; git -C "$A" branch -q -D side

# an ordinary merge whose resolution keeps a parent's line is not the merge's own text
printf 'one\n' > "$A/f.txt"; git -C "$A" add f.txt; cm -m "Add f"
_base="$(git -C "$A" rev-parse HEAD)"
git -C "$A" checkout -q -b side; printf 'one\nERR E12-F034 upstream code\n' > "$A/f.txt"; git -C "$A" commit -q -n -am "Upstream"
git -C "$A" checkout -q "$_br"; printf 'one\nlocal line\n' > "$A/f.txt"; cm -am "Local"
git -C "$A" merge -q --no-ff side >/dev/null 2>&1
printf 'one\nERR E12-F034 upstream code\nlocal line\n' > "$A/f.txt"; git -C "$A" add f.txt; cm -n -m "Merge side"
git -C "$A" update-ref refs/remotes/origin/up side
_out="$(cd "$A" && python3 "$U/.harness/tools/footprint.py" --harness "$U/.harness" pre-push origin x 2>&1 <<EOF2
refs/heads/x $(git -C "$A" rev-parse HEAD) refs/heads/x 0000000000000000000000000000000000000000
EOF2
)"
check "pre-push does not blame a merge for a line kept from a parent" '! printf "%s" "$_out" | grep -q "$(git -C "$A" rev-parse --short=9 HEAD).*E12-F034"'
git -C "$A" reset -q --hard "$_base"; git -C "$A" branch -q -D side; git -C "$A" update-ref -d refs/remotes/origin/up

echo 'k: v' > "$A/sdd-tool.yaml"; git -C "$A" add sdd-tool.yaml
cm -m "Add tool config"; rc=$?
check "commit-msg passes a repo file that is merely named sdd-*" '[ "$rc" = 0 ]'
git -C "$A" reset -q --hard HEAD~1

# deletions pass: an old committed install can be removed
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -n -m "Add x"; push HEAD:refs/heads/old --no-verify
git -C "$A" rm -q -r .harness; cm -m "Remove local config"; rc=$?
check "commit-msg passes a deletion of harness files" '[ "$rc" = 0 ]'
push HEAD:refs/heads/old; rc=$?
check "pre-push passes a deletion of harness files" '[ "$rc" = 0 ]'
git -C "$A" reset -q --hard HEAD~2

# the hook does nothing once the umbrella is gone
mv "$U/.harness/tools/footprint.py" "$T/fp.bak"
cm --allow-empty -m "E05-F01"; rc=$?
check "hooks do nothing when the umbrella's guard is gone" '[ "$rc" = 0 ]'
git -C "$A" reset -q --hard HEAD~1; mv "$T/fp.bak" "$U/.harness/tools/footprint.py"

# a child that stops being invisible is no longer guarded by its leftover hooks
cp "$U/umbrella.manifest.yaml" "$T/manifest.bak"
sed '/^  api:/,/^  [a-z]*:/ s/footprint: none/footprint: installed/' "$T/manifest.bak" > "$U/umbrella.manifest.yaml"
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -m "Add x"; rc=$?
check "stale hooks pass a harness file once the manifest says installed" '[ "$rc" = 0 ] && ! grep -q "footprint: none" "$U/umbrella.manifest.yaml"'
git -C "$A" reset -q --hard HEAD~1; rm -rf "$A/.harness"
python3 - "$T/manifest.bak" "$U/umbrella.manifest.yaml" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
open(sys.argv[2], "w").write(re.sub(r"(?m)^  api:\n(?:    .*\n)*", "", t))
PY
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -m "Add x"; rc=$?
check "stale hooks pass a harness file once the manifest entry is removed" '[ "$rc" = 0 ] && ! grep -q "^  api:" "$U/umbrella.manifest.yaml"'
git -C "$A" reset -q --hard HEAD~1; rm -rf "$A/.harness"; cp "$T/manifest.bak" "$U/umbrella.manifest.yaml"
# ...and a clone moved out of the umbrella is still guarded: the hook names its child
M="$U/movable"; mkchild "$M"
printf '  movable:\n    path: ./movable\n    footprint: none\n' >> "$U/umbrella.manifest.yaml"
fp setup movable >/dev/null
mv "$M" "$T/moved"
mkdir -p "$T/moved/.harness"; echo x > "$T/moved/.harness/x"; git -C "$T/moved" add -f .harness/x
git -C "$T/moved" commit -q -m "Add x" >/dev/null 2>&1; rc=$?
check "hooks keep guarding a clone moved out of the umbrella" '[ "$rc" != 0 ]'
rm -rf "$T/moved"
python3 - "$U/umbrella.manifest.yaml" <<'PY'
import re, sys
p = sys.argv[1]; t = open(p).read()
open(p, "w").write(re.sub(r"(?m)^  movable:\n(?:    .*\n)*", "", t))
PY
# ...but a manifest that is missing or empty proves nothing: the guard stays on
mv "$U/umbrella.manifest.yaml" "$T/manifest.moved"
mkdir -p "$A/.harness"; echo x > "$A/.harness/x"; git -C "$A" add -f .harness/x
cm -m "Add x" 2>/dev/null; rc=$?
check "hooks keep guarding when the manifest is missing" '[ "$rc" != 0 ]'
: > "$U/umbrella.manifest.yaml"
cm -m "Add x" 2>/dev/null; rc=$?
check "hooks keep guarding when the manifest is empty" '[ "$rc" != 0 ]'
git -C "$A" reset -q; rm -rf "$A/.harness"; mv "$T/manifest.moved" "$U/umbrella.manifest.yaml"

# ── claude-hook ──────────────────────────────────────────────────────────────────────
ev() { printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":%s}}' "$1" "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$2")"; }
hook "$(ev "$U" 'cd api && gh pr create --title "Add a" --body "Implements E03-F01"')"; rc=$?
check "claude-hook blocks gh PR text with a feature id (cd into the child)" '[ "$rc" = 2 ] && grep -q "E03-F01" "$T/hook.err"'
hook "$(ev "$U" 'cd api && gh pr create --title "Add a" --body "Adds a."')"; rc=$?
check "claude-hook allows plain PR text" '[ "$rc" = 0 ]'
hook "$(ev "$U" 'cd api && gh pr create --title "Add a" --body "# E03-F01: harness implementation"')"; rc=$?
check "claude-hook blocks a Markdown heading marker in PR text" '[ "$rc" = 2 ]'
printf 'Ran the harness gate.\n' > "$T/body.md"
hook "$(ev "$A" "gh pr create --title x --body-file $T/body.md")"; rc=$?
check "claude-hook reads --body-file" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'git commit --no-verify -m x')"; rc=$?
check "claude-hook blocks --no-verify in a none child" '[ "$rc" = 2 ]'
hook "$(ev "$U" "git -C $A commit -n -m x")"; rc=$?
check "claude-hook blocks git -C <child> commit -n" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'git -c core.hooksPath=/dev/null push')"; rc=$?
check "claude-hook blocks a core.hooksPath override" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh label create needs-human')"; rc=$?
check "claude-hook blocks gh label" '[ "$rc" = 2 ]'
hook "$(ev "$U" 'git commit --no-verify -m x')"; rc=$?
check "claude-hook ignores the umbrella itself" '[ "$rc" = 0 ]'
hook "$(ev "$U/web" 'git commit --no-verify -m E03-F01')"; rc=$?
check "claude-hook ignores an installed child" '[ "$rc" = 0 ]'
git -C "$A" remote set-url origin https://github.com/acme/api.git
hook "$(ev "$T" 'gh pr create -R acme/api --title "E03-F01 a" --body x')"; rc=$?
check "claude-hook maps gh -R to a none child by its origin" '[ "$rc" = 2 ]'
hook "$(ev "$T" 'gh -R acme/api pr create --title "E03-F01 a" --body plain')"; rc=$?
check "claude-hook checks gh text when -R comes before the subcommand" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh pr create --title plain --body plain --label needs-human')"; rc=$?
check "claude-hook blocks labels on gh pr create" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh issue edit 3 --add-label=needs-human')"; rc=$?
check "claude-hook blocks --add-label on gh issue edit" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh pr create --title "Add a" --body "Adds a."')"; rc=$?
check "claude-hook passes a plain gh pr create" '[ "$rc" = 0 ]'
printf '{"body":"Implements E03-F01"}' > "$A/body.json"
hook "$(ev "$A" 'gh api repos/acme/api/issues/1/comments --input body.json')"; rc=$?
check "claude-hook scans a gh api --input file" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh api repos/acme/api/issues/1/comments -F body=@body.json')"; rc=$?
check "claude-hook scans a gh api -F key=@file value" '[ "$rc" = 2 ]'
rm -f "$A/body.json"
git -C "$A" remote set-url origin "$T/remote.git"
git -C "$A" worktree add -q "$T/api-wt" -b feature-x
hook "$(ev "$T/api-wt" 'git push --no-verify')"; rc=$?
check "claude-hook covers a worktree of the child outside it" '[ "$rc" = 2 ]'
check "which finds a worktree of the child" '[ "$(fp which "$T/api-wt")" = api ]'
hook "$(ev "$A" 'gh pr create --title "Fix login" --body "Done; see E03-F01 && more"')"; rc=$?
check "claude-hook reads a quoted body that holds ; and &&" '[ "$rc" = 2 ]'
hook "$(ev "$A" "gh pr create --title x --body-file - <<'EOF'
Implements the slice
via the harness
EOF")"; rc=$?
check "claude-hook scans a here-doc body on stdin" '[ "$rc" = 2 ]'
hook "$(ev "$A" 'gh api repos/acme/api/issues/1/comments -f body="Round 2 of the pr-loop"')"; rc=$?
check "claude-hook scans gh api fields" '[ "$rc" = 2 ]'
hook '{"tool_name":"Read","cwd":"'"$A"'","tool_input":{}}'; rc=$?
check "claude-hook ignores other tools" '[ "$rc" = 0 ]'

# check-text
printf 'Fixes the login timeout.\n' | python3 "$FP" check-text; rc=$?
check "check-text passes plain text" '[ "$rc" = 0 ]'
printf 'Slice E03-F01@api\n' | python3 "$FP" check-text 2>/dev/null; rc=$?
check "check-text flags a slice id" '[ "$rc" = 1 ]'
printf '# E03-F01: harness implementation\n' | python3 "$FP" check-text 2>/dev/null; rc=$?
check "check-text flags a marker in a Markdown heading" '[ "$rc" = 1 ]'

# ── audit (init.sh) ──────────────────────────────────────────────────────────────────
rm -f "$A/.git/hooks/pre-push"
( cd "$U/.harness" && bash init.sh ) >"$T/init.log" 2>&1
check "init re-installs a missing guard hook" 'grep -q "invisible child api: guard hooks re-installed (pre-push)" "$T/init.log" && [ -x "$A/.git/hooks/pre-push" ]'
( cd "$U/.harness" && bash init.sh ) >"$T/init.log" 2>&1
check "init reports a clean none child" 'grep -q "invisible child api: no harness files, guard hooks ok" "$T/init.log"'
sed -i "s|^G=.*|G=/nowhere/footprint.py|" "$A/.git/hooks/commit-msg"
fp audit >"$T/audit.log"
check "audit rewrites a stale guard hook" 'grep -q "re-installed (commit-msg)" "$T/audit.log" && ! grep -q nowhere "$A/.git/hooks/commit-msg"'
printf '#!/bin/sh\nexit 0\n' > "$A/.git/hooks/pre-push"
fp audit >"$T/audit.log"
check "audit never replaces a foreign hook and says so" 'grep -q "pre-push hook of its own" "$T/audit.log" && ! grep -q footprint-guard "$A/.git/hooks/pre-push"'
rm -f "$A/.git/hooks/pre-push"
git -C "$A" config core.hooksPath .husky
fp audit >"$T/audit.log"
check "audit reports core.hooksPath and installs nothing there" 'grep -q "core.hooksPath is set" "$T/audit.log" && [ ! -e "$A/.husky" ]'
git -C "$A" config --unset core.hooksPath; fp setup api >/dev/null
python3 - "$U/.claude/settings.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["hooks"]["PreToolUse"] = []; d["model"] = "x"
json.dump(d, open(p, "w"))
PY
fp audit >"$T/audit.log"
check "audit re-adds the Claude hook and keeps other settings" 'grep -q "claude code footprint hook added" "$T/audit.log" && grep -q "\"model\": \"x\"" "$U/.claude/settings.json"'

# ── leftovers and old installs ───────────────────────────────────────────────────────
L="$U/left"; mkchild "$L"
mkdir -p "$L/.harness/agents" "$L/.harness/state" "$L/.claude/agents" "$L/.claude/commands"
echo 0.1.0 > "$L/.harness/.harness-version"; echo body > "$L/.harness/agents/builder.md"
echo '{}' > "$L/.harness/state/tasks.json"
echo 'secret-token' > "$L/.harness/jira.pat"; echo 'my notes' > "$L/.harness/notes-of-mine.txt"
echo 'Read `.harness/agents/builder.md`.' > "$L/.claude/agents/builder.md"
echo 'Run `.harness/init.sh` first.' > "$L/.claude/commands/sdd-next.md"
echo mine > "$L/.claude/commands/deploy.md"
mkdir -p "$L/.pi/prompts" "$L/.pi/agents"
echo 'Read `.harness/skills/sdd-next/SKILL.md`.' > "$L/.pi/prompts/sdd-next.md"
echo 'Read `.harness/agents/builder.md`.' > "$L/.pi/agents/builder.md"
echo 'my own pi agent' > "$L/.pi/agents/mine.md"
mkdir -p "$L/.agents/agents"; echo 'Read `.harness/agents/builder.md`.' > "$L/.agents/agents/builder.md"
echo '{"provider":{"mine":{}},"instructions":[".harness/AGENTS.md"]}' > "$L/opencode.json"
printf '<!-- harness:begin -->\nx\n<!-- harness:end -->\n' > "$L/AGENTS.md"
printf '  left:\n    path: ./left\n    footprint: none\n' >> "$U/umbrella.manifest.yaml"
fp setup left >"$T/setup.log"
check "setup removes legacy .agents/agents role files" '[ ! -e "$L/.agents/agents/builder.md" ]'
check "setup removes untracked harness body and glue" '[ ! -e "$L/.harness/agents/builder.md" ] && [ ! -e "$L/.claude/agents/builder.md" ] && [ ! -e "$L/.claude/commands/sdd-next.md" ]'
check "setup removes untracked pi prompts and agents but keeps a look-alike" '[ ! -e "$L/.pi/prompts/sdd-next.md" ] && [ ! -e "$L/.pi/agents/builder.md" ] && [ -f "$L/.pi/agents/mine.md" ]'
check "setup removes an untracked AGENTS.md that held only the block" '[ ! -e "$L/AGENTS.md" ]'
check "setup keeps the operator's own board and says so" '[ -f "$L/.harness/state/tasks.json" ] && grep -q "kept 3 file(s) of your own work" "$T/setup.log"'
check "setup keeps a credential and any file the harness does not ship" '[ -f "$L/.harness/jira.pat" ] && [ -f "$L/.harness/notes-of-mine.txt" ]'
check "setup keeps an opencode.json that holds operator settings" 'grep -q mine "$L/opencode.json" && grep -q "kept opencode.json" "$T/setup.log"'
check "setup keeps a file it does not own" '[ -f "$L/.claude/commands/deploy.md" ]'

P="$U/pristine"; mkchild "$P"
mkdir -p "$P/.harness/agents"; echo 0.1.0 > "$P/.harness/.harness-version"
echo '{"instructions":[".harness/AGENTS.md"]}' > "$P/opencode.json"
cp "$P/opencode.json" "$P/.harness/.opencode.stamp"
printf '  pristine:\n    path: ./pristine\n    footprint: none\n' >> "$U/umbrella.manifest.yaml"
fp setup pristine >"$T/setup2.log"
check "setup removes an opencode.json identical to the installer's stamp" '[ ! -e "$P/opencode.json" ] && ! grep -q "kept opencode.json" "$T/setup2.log"'

O="$U/old"; mkchild "$O"
mkdir -p "$O/.harness/agents" "$O/.claude/agents" "$O/.claude/commands"
echo body > "$O/.harness/agents/builder.md"
echo 'Read `.harness/agents/builder.md`.' > "$O/.claude/agents/builder.md"
mkdir -p "$O/.agents/agents"; echo 'Read `.harness/agents/builder.md`.' > "$O/.agents/agents/builder.md"
echo 'Our deploy steps.' > "$O/.claude/commands/deploy.md"; echo 'x: 1' > "$O/sdd-tool.yaml"
echo '{"provider":{"mine":{}},"instructions":[".harness/AGENTS.md"]}' > "$O/opencode.json"
mkdir -p "$O/.harness/state"; echo '{"mine":1}' > "$O/.harness/state/tasks.json"
printf '# Old\n\nOur notes.\n\n<!-- harness:begin -->\nx\n<!-- harness:end -->\n' > "$O/AGENTS.md"
printf 'node_modules/\n.harness/telemetry.jsonl\n' > "$O/.gitignore"
git -C "$O" add -A && git -C "$O" commit -q -m "Add tooling"
printf '  old:\n    path: ./old\n    footprint: none\n' >> "$U/umbrella.manifest.yaml"
fp setup old >"$T/setup.log"
check "setup never touches a committed old install, and reports it" '[ -f "$O/.harness/agents/builder.md" ] && grep -q "committed harness file(s) from an old install" "$T/setup.log"'
fp audit >"$T/audit.log"
check "audit reports the committed old install (body, shim, board, AGENTS.md block)" 'grep -q "invisible child old: 6 committed harness file(s)" "$T/audit.log"'
echo dirty >> "$O/AGENTS.md"
fp detach old >/dev/null 2>&1; rc=$?
check "detach refuses a dirty tree" '[ "$rc" = 1 ] && [ "$(git -C "$O" branch --show-current)" = main ]'
git -C "$O" checkout -q -- AGENTS.md
fp detach old >"$T/detach.log" 2>&1; rc=$?
check "detach exits 0" '[ "$rc" = 0 ]'
check "detach works on a new local branch" '[ "$(git -C "$O" branch --show-current)" = remove-local-agent-config ]'
check "detach removes the committed harness files" '[ -z "$(git -C "$O" ls-files .harness .claude/agents .agents/agents)" ]'
check "detach keeps the repo's own files that only look similar" '[ "$(git -C "$O" ls-files .claude/commands/deploy.md sdd-tool.yaml | wc -l)" = 2 ]'
check "detach saves a copy of opencode.json before removing it" 'grep -q mine "$U/.harness/detached/old/opencode.json"'
check "detach copies the operator's own board to the umbrella first" 'grep -q mine "$U/.harness/detached/old/state/tasks.json"'
check "detach keeps the project's own AGENTS.md text, minus the block" 'grep -q "Our notes." "$O/AGENTS.md" && ! grep -q "harness:" "$O/AGENTS.md"'
check "detach drops .gitignore lines that name .harness" '[ "$(cat "$O/.gitignore")" = "node_modules/" ]'
check "detach commits with a plain message" '[ "$(git -C "$O" log -1 --format=%s)" = "Remove local agent configuration" ]'
check "detach never pushes" '! git -C "$O" remote | grep -q . ; grep -q "Nothing was pushed" "$T/detach.log"'
check "detach leaves the guard hooks installed" 'grep -q footprint-guard "$O/.git/hooks/pre-push"'
I="$U/inst"; mkchild "$I"
mkdir -p "$I/.harness"; echo v > "$I/.harness/x.md"; git -C "$I" add -A; git -C "$I" commit -q -m "Add tooling"
printf '  inst:\n    path: ./inst\n    footprint: installed\n' >> "$U/umbrella.manifest.yaml"
fp detach inst >/dev/null 2>&1
check "detach flips an installed entry to none" '[ "$(fp list | grep "^inst" | cut -f2)" = none ] && [ "$(grep -c "footprint:" "$U/umbrella.manifest.yaml")" = "$(grep -c "^  [a-z]*:$" "$U/umbrella.manifest.yaml")" ]'

# ── open children (E99-F201): nothing installed, no guards ────────────────────────────
OP="$T/umbopen"; mkdir -p "$OP"; mkchild "$OP/svc"
sh "$R/harness-install.sh" --umbrella "$OP" --footprint=open --dry-run </dev/null >"$T/odry.log" 2>&1
check "dry run says an open child gets nothing" 'grep -q "would install nothing (footprint: open) + add manifest entry:  svc" "$T/odry.log"'
cascade "$OP" --footprint=open
check "--footprint=open marks a new child open" 'grep -A2 "^  svc:" "$OP/umbrella.manifest.yaml" | grep -q "footprint: open"'
check "the cascade writes nothing into an open child" '[ -z "$(ls -A "$OP/svc" | grep -v "^\.git$")" ] && [ ! -e "$OP/svc/.git/hooks/pre-push" ] && [ ! -e "$OP/svc/.git/hooks/commit-msg" ]'
check "an umbrella with only open children gets no Claude Code hook" '! grep -q claude-hook "$OP/.claude/settings.json" 2>/dev/null'
ofp() { python3 "$FP" --harness "$OP/.harness" "$@"; }
check "audit reports an open child clean, and adds no hook" 'ofp audit | grep -q "open child svc: no harness files, no guards" && [ ! -e "$OP/svc/.git/hooks/pre-push" ] && ! grep -q claude-hook "$OP/.claude/settings.json" 2>/dev/null'
check "which does not name an open child, so the PR loop preflight lets it through" '! ofp which "$OP/svc" >/dev/null'
printf '{"tool_name":"Bash","cwd":"%s","tool_input":{"command":"gh pr create --title \\"E01-F02 x\\" --label needs-human"}}' "$OP/svc" >"$T/open.json"
check "the Claude Code hook allows feature ids and labels in an open child" 'ofp claude-hook <"$T/open.json"'
python3 - "$OP/umbrella.manifest.yaml" none <<'PY'
import re, sys
p, v = sys.argv[1:]; s = open(p).read()
open(p, "w").write(re.sub(r"footprint: \w+", "footprint: " + v, s))
PY
check "control: the same command is refused once the child is none" '! ofp claude-hook <"$T/open.json" 2>/dev/null'
ofp setup svc >/dev/null
check "control: the guard refuses a feature id while the child is none" '! git -C "$OP/svc" commit -q --allow-empty -m "E01-F02: x" 2>/dev/null'
python3 - "$OP/umbrella.manifest.yaml" open <<'PY'
import re, sys
p, v = sys.argv[1:]; s = open(p).read()
open(p, "w").write(re.sub(r"footprint: \w+", "footprint: " + v, s))
PY
check "a leftover guard stands down once the child is open" 'git -C "$OP/svc" commit -q --allow-empty -m "E01-F02: x"'
mkchild "$OP/left"
mkdir -p "$OP/left/.harness/agents" "$OP/left/.harness/state" "$OP/left/.agents/skills/sdd-next/agents" "$OP/left/.agents/skills/mine/agents"
echo 0.1.0 > "$OP/left/.harness/.harness-version"; echo body > "$OP/left/.harness/agents/builder.md"
echo '{}' > "$OP/left/.harness/state/tasks.json"
printf 'policy:\n  allow_implicit_invocation: false\n' > "$OP/left/.agents/skills/sdd-next/agents/openai.yaml"
cp "$OP/left/.agents/skills/sdd-next/agents/openai.yaml" "$OP/left/.agents/skills/mine/agents/openai.yaml"
echo 'Read `.harness/AGENTS.md`.' > "$OP/left/.agents/skills/sdd-next/SKILL.md"
# the repo's own skill under our name pattern, and a harness skill with a customised policy
mkdir -p "$OP/left/.agents/skills/sdd-custom/agents" "$OP/left/.agents/skills/sdd-new/agents"
echo 'Our own release steps.' > "$OP/left/.agents/skills/sdd-custom/SKILL.md"
cp "$OP/left/.agents/skills/sdd-next/agents/openai.yaml" "$OP/left/.agents/skills/sdd-custom/agents/openai.yaml"
echo 'Read `.harness/AGENTS.md`.' > "$OP/left/.agents/skills/sdd-new/SKILL.md"
printf 'policy:\n  allow_implicit_invocation: true\n' > "$OP/left/.agents/skills/sdd-new/agents/openai.yaml"
printf '  left:\n    path: ./left\n    footprint: open\n' >> "$OP/umbrella.manifest.yaml"
ofp setup left >/dev/null
check "setup cleans an untracked install out of an open child and keeps its board" '[ ! -e "$OP/left/.harness/agents/builder.md" ] && [ -f "$OP/left/.harness/state/tasks.json" ]'
check "cleanup takes a harness skill's openai.yaml and keeps the repo's own" '[ ! -e "$OP/left/.agents/skills/sdd-next" ] && [ -f "$OP/left/.agents/skills/mine/agents/openai.yaml" ]'
mkchild "$OP/inst"
mkdir -p "$OP/inst/.harness/state"; echo v > "$OP/inst/.harness/x.md"; echo '{"mine":1}' > "$OP/inst/.harness/state/tasks.json"
git -C "$OP/inst" add -A; git -C "$OP/inst" commit -q -m "Add tooling"
printf '  inst:\n    path: ./inst\n    footprint: installed\n' >> "$OP/umbrella.manifest.yaml"
ofp detach --footprint=bogus inst >/dev/null 2>&1; rc=$?
check "detach refuses an unknown footprint" '[ "$rc" = 2 ] && [ -f "$OP/inst/.harness/x.md" ]'
ofp detach --footprint=open inst >"$T/odet.log" 2>&1; rc=$?
check "detach --footprint=open removes the install and marks the child open" '[ "$rc" = 0 ] && [ -z "$(git -C "$OP/inst" ls-files .harness)" ] && [ "$(ofp list | grep "^inst" | cut -f2)" = open ] && [ ! -e "$OP/inst/.git/hooks/pre-push" ]'
check "detach --footprint=open still copies the board to the umbrella" 'grep -q mine "$OP/.harness/detached/inst/state/tasks.json"'
check "detach --footprint=open says the PR-loop settings change hands" 'grep -q "PR-loop settings" "$T/odet.log"'
# a real install, detached: nothing the harness wrote stays behind
mkchild "$OP/full"; sh "$R/harness-install.sh" --agents=all "$OP/full" </dev/null >/dev/null 2>&1
git -C "$OP/full" add -A; git -C "$OP/full" commit -q -m "Add tooling"
printf '  full:\n    path: ./full\n    footprint: open\n' >> "$OP/umbrella.manifest.yaml"
check "control: the real install tracks a skill openai.yaml" 'git -C "$OP/full" ls-files | grep -q "openai.yaml"'
ofp detach full >/dev/null 2>&1
check "detach leaves only .gitignore of a real install" '[ "$(git -C "$OP/full" ls-files)" = .gitignore ]'
check "cleanup keeps the policy of the repo's own sdd-* skill" '[ -f "$OP/left/.agents/skills/sdd-custom/agents/openai.yaml" ] && [ -f "$OP/left/.agents/skills/sdd-custom/SKILL.md" ]'
check "cleanup keeps a customised policy" '[ -f "$OP/left/.agents/skills/sdd-new/agents/openai.yaml" ] && [ ! -e "$OP/left/.agents/skills/sdd-new/SKILL.md" ]'
for f in "$R/.claude/commands/sdd-pr-loop.md" "$R/.agents/skills/sdd-pr-loop/SKILL.md" "$R/.opencode/command/sdd-pr-loop.md"; do
  check "the PR-loop runbook covers open children (${f#"$R"/})" 'grep -q "footprint: open" "$f" && grep -q "give each one (and the" "$f" && grep -q "\`checkout\`, the absolute path" "$f"'
done
check "pr-fixer accepts a checkout and names it in every command" 'grep -q "^- \`checkout\` — optional" "$R/agents/pr-fixer.md" && grep -q "start \*\*every\*\* command with" "$R/agents/pr-fixer.md" && grep -q "git -C \"<checkout>\" add" "$R/agents/pr-fixer.md"'
check "the role prompts name open children" 'grep -q "Open children (\`footprint: open\`)" "$R/agents/orchestrator.md" && grep -q "footprint: open" "$R/agents/builder.md" && grep -q "footprint: open" "$R/agents/reviewer.md"'
mkchild "$OP/old2"; mkdir -p "$OP/old2/.harness"; echo v > "$OP/old2/.harness/x.md"
git -C "$OP/old2" add -A; git -C "$OP/old2" commit -q -m "Add tooling"
printf '  old2:\n    path: ./old2\n    footprint: open\n' >> "$OP/umbrella.manifest.yaml"
check "audit reports a committed old install in an open child" 'ofp audit | grep -q "open child old2: 1 committed harness file"'
ofp detach old2 >/dev/null 2>&1
check "plain detach keeps an open entry open" '[ "$(ofp list | grep "^old2" | cut -f2)" = open ]'

# ── test-gate --child ────────────────────────────────────────────────────────────────
python3 - "$U/umbrella.manifest.yaml" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r'(  api:\n(?:    .*\n)*?)    test_command: ""[^\n]*\n',
           r'\1    test_command: "pwd > gate-ran.txt"\n', s, count=1)
open(p, "w").write(s)
PY
( cd "$U" && HARNESS_TEST_WAIT=5 python3 .harness/tools/test-gate.py --child api --fresh ) >"$T/gate.log" 2>&1; rc=$?
check "test-gate --child runs the manifest command in the child" '[ "$rc" = 0 ] && [ "$(cat "$A/gate-ran.txt")" = "$(cd "$A" && pwd -P)" ]'
rm -f "$A/gate-ran.txt"
( cd "$T/api-wt" && HARNESS_TEST_WAIT=5 python3 "$U/.harness/tools/test-gate.py" --child api --fresh ) >"$T/gate.log" 2>&1; rc=$?
check "test-gate --child tests the worktree it runs in" '[ "$rc" = 0 ] && [ -f "$T/api-wt/gate-ran.txt" ] && [ ! -e "$A/gate-ran.txt" ]'
# A focused child run narrows to the files changed since the child's own last full green:
# both runs must name the gate by the CHILD's full command, not the umbrella's.
python3 - "$U/umbrella.manifest.yaml" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
s = s.replace('    test_command: "pwd > gate-ran.txt"\n',
              '    test_command: "true"\n    focused_test_command: "true"\n', 1)
open(p, "w").write(s)
PY
( cd "$A" && git status --porcelain | grep -q . && { git add -A; git commit -q -m wip; }; true )
( cd "$U" && HARNESS_TEST_WAIT=5 python3 .harness/tools/test-gate.py --child api ) >"$T/gate.log" 2>&1
( cd "$U" && HARNESS_TEST_WAIT=5 python3 .harness/tools/test-gate.py --child api --focused ) >"$T/gate.log" 2>&1; rc=$?
check "test-gate --child --focused finds the child's last green" '[ "$rc" = 0 ] && grep -q "since the last full green" "$T/gate.log"'
( cd "$U" && python3 .harness/tools/test-gate.py --child left ) >"$T/gate.log" 2>&1; rc=$?
check "test-gate --child refuses an empty test_command" '[ "$rc" = 2 ] && grep -q "test_command for left is empty" "$T/gate.log"'
( cd "$U" && python3 .harness/tools/test-gate.py --child nope ) >"$T/gate.log" 2>&1; rc=$?
check "test-gate --child refuses an unknown child" '[ "$rc" = 2 ]'

# ── PR loop preflight ────────────────────────────────────────────────────────────────
( cd "$A" && sh "$U/.harness/tools/wait-for-codex.sh" preflight 1 ) >"$T/pf.log" 2>&1; rc=$?
check "the PR loop refuses to start in a none child (exit 13)" '[ "$rc" = 13 ] && grep -q "footprint: none" "$T/pf.log"'

echo "# $n checks, $fails failed"
[ "$fails" = 0 ]
