#!/bin/sh
# test_fast_lane.sh — E99-F202: tools/review-lane.py, tools/lessons.py and their wiring.
#
# The lane may only say `codex` when everything is established, so most rows here take one
# thing away from a change that IS `codex` and expect `internal`.
set -u
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_NOSYSTEM=1
unset HARNESS_PR_LOOP_ENABLED HARNESS_DIR 2>/dev/null || :
git config --global user.email t@example.com
git config --global user.name t
git config --global init.defaultBranch main
fails=0; n=0
check() { n=$((n + 1)); if eval "$2"; then printf 'ok %s - %s\n' "$n" "$1"; else fails=$((fails + 1)); printf 'not ok %s - %s\n' "$n" "$1"; fi; }

R="$T/repo"; mkdir -p "$R/tools" "$R/state" "$R/progress/inbox" "$R/src"
cp "$ROOT/tools/review-lane.py" "$ROOT/tools/lessons.py" "$R/tools/"
cat > "$R/state/tasks.json" <<'EOF'
{"epics": [{"id": "E99", "features": [
  {"id": "E99-F01", "title": "Calendar header wraps on small screens", "sdd": false},
  {"id": "E99-F02", "title": "Calendar header wraps on small screens", "sdd": true},
  {"id": "E99-F03", "title": "Rotate the privacy text", "sdd": false},
  {"id": "E99-F04", "title": "Calendar header", "sdd": false, "slices": [{"id": "web"}]}
]}]}
EOF
config() { printf 'pr_loop:\n  enabled: %s   # note\nreview:\n  risk_paths:\n%s\n' "$1" "${2:-}" > "$R/harness.config.yaml"; }
config true
echo base > "$R/src/author.ts"; echo old > "$R/src/login.ts"
cd "$R" && git init -q && git add -A && git commit -qm base && git switch -qc work
lane() { HARNESS_DIR="$R" python3 "$ROOT/tools/review-lane.py" "$@" 2>"$T/why"; }
# fresh: back to the base, then commit one file of N lines
fresh() {
  git reset -q --hard main; git clean -qfd
  [ $# -eq 0 ] && return
  mkdir -p "$(dirname "$1")"; seq "$2" > "$1"; git add -A; git commit -qm change
}

# ── review-lane ──────────────────────────────────────────────────────────────────────────
fresh src/author.ts 20
check "a small low-risk sdd:false change is codex (author is not auth)" '[ "$(lane E99-F01)" = codex ]'
check "a specced feature is internal" '[ "$(lane E99-F02)" = internal ]'
check "a risky title is internal" '[ "$(lane E99-F03)" = internal ]'
check "a sliced feature is internal" '[ "$(lane E99-F04)" = internal ]'
check "a row that is not on the board is internal" '[ "$(lane E99-F77)" = internal ]'
check "the env override turns Codex off" '[ "$(HARNESS_PR_LOOP_ENABLED=false lane E99-F01)" = internal ]'
check "a base that does not resolve is internal" '[ "$(lane E99-F01 --base nope)" = internal ]'
sub="$(git rev-parse HEAD)"
git update-index --add --cacheinfo "160000,$sub,vendor/lib"; git commit -qm "add a submodule"; mkdir -p vendor/lib
check "a submodule added is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "submodule pointer" "$T/why"'
git branch -qf main; git update-index --cacheinfo "160000,$(git rev-parse HEAD),vendor/lib"; git commit -qm bump
check "a submodule bump is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "submodule pointer" "$T/why"'
git branch -qf main "$sub~1"; fresh src/author.ts 20
check "a bad id is a usage error" 'lane nonsense >/dev/null; [ $? -eq 4 ]'

for f in .claude/commands/sdd-pr-loop.md .agents/skills/sdd-pr-loop/SKILL.md .opencode/command/sdd-next.md .codex/agents/reviewer.toml; do
  fresh "$f" 2
  check "$f decides how changes are reviewed" '[ "$(lane E99-F01)" = internal ] && grep -q "decides how changes are reviewed" "$T/why"'
done

# on_main: commit the config to the base, so it is not itself part of the change
on_main() { git add -A; git commit -qm config; git branch -qf main; fresh src/author.ts 20; }
fresh; config false; on_main
check "pr_loop off is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "pr_loop is off" "$T/why"'
fresh; printf 'other: 1\n' > harness.config.yaml; on_main
check "no pr_loop block is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "pr_loop is off" "$T/why"'
fresh; git rm -q harness.config.yaml; on_main
check "no config is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "could not decide" "$T/why"'
fresh; config true '    - "^src/author"'; on_main
check "review.risk_paths adds a project path" '[ "$(lane E99-F01)" = internal ] && grep -q "matches review.risk_paths" "$T/why"'
fresh; config true '    - "("'; on_main
check "a broken risk pattern is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "could not decide" "$T/why"'
while read -r want entry; do
  fresh; printf '    - %s\n' "$entry" > "$T/entry"
  printf 'pr_loop:\n  enabled: true\nreview:\n  risk_paths:\n' > harness.config.yaml; cat "$T/entry" >> harness.config.yaml; on_main
  check "risk_paths entry $entry: $want" '[ "$(lane E99-F01)" = internal ] && grep -q "$want" "$T/why"'
done <<'EOF'
matches "^src/author\\.ts$"
matches '^src/author\.ts$'   # note
matches ^src/author\.ts$   # note
cannot "^src/author" junk
cannot [src]
could "^src/author\.ts$"
EOF
# A risk_paths that cannot be read must never read as "no risk paths".
while IFS='|' read -r name shape; do
  fresh; printf "pr_loop:\n  enabled: true\n$shape\n" > harness.config.yaml; on_main
  check "risk_paths shape refused: $name" '[ "$(lane E99-F01)" = internal ] && grep -q "could not decide.*risk_paths" "$T/why"'
done <<'EOF'
a list over several lines|review:\n  risk_paths:\n    [\n      "^src",\n    ]
a quoted key|review:\n  "risk_paths":\n    - "^src"
a quoted block|"review":\n  risk_paths:\n    - "^src"
a space before the colon|review:\n  risk_paths :\n    - "^src"
an unreadable line inside the list|review:\n  risk_paths:\n    - "^x"\n    junk\n    - "^src"
a map entry|review:\n  risk_paths:\n    - path: "^src"
a misspelled key|review:\n  risk-path:\n    - "^src"
at the top level|risk_paths:\n  - "^src"
EOF
for shape in 'review:\n  risk_paths: []' 'review:\n  risk_paths:' 'review:\n  risk_paths:\n    - "^lib"\n  other: 1' '# risk_paths: none'; do
  fresh; printf "pr_loop:\n  enabled: true\n$shape\n" > harness.config.yaml; on_main
  check "readable and not matching stays codex: $shape" '[ "$(lane E99-F01)" = codex ]'
done
fresh; printf 'pr_loop:\n  enabled: true\nreview: {risk_paths: ["^src"]}\n' > harness.config.yaml; on_main
check "an inline review block is refused, not ignored" '[ "$(lane E99-F01)" = internal ] && grep -q "must be a block" "$T/why"'
fresh; printf 'pr_loop:\n  enabled: true\nreview:\n  risk_paths: ["^src"]\n' > harness.config.yaml; on_main
check "an inline risk_paths list is refused, not ignored" '[ "$(lane E99-F01)" = internal ] && grep -q "must be a block list" "$T/why"'
fresh; printf 'pr_loop:\n  enabled: true\n' > harness.config.yaml; on_main
check "no review block is fine" '[ "$(lane E99-F01)" = codex ]'
config true
check "an uncommitted config edit is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "not committed" "$T/why"'

for p in src/userLogin.ts lib/api-stack.ts src/billing/total.ts db/migrations/1.py \
         src/authentication/guard.ts src/authorization.py src/token.ts src/rbac.ts src/apiKeys.ts \
         db/migrate/001_x.rb src/encrypted.py src/JWTVerifier.ts src/IAMPolicy.ts \
         src/progress/login.ts tools/review-lane.py agents/reviewer.md; do
  fresh "$p" 5
  check "$p is internal" '[ "$(lane E99-F01)" = internal ] && grep -qE "touches|decides how" "$T/why"'
done
fresh; git mv src/login.ts src/plain.ts; git commit -qm move
check "moving a file out of a risky path is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "src/login.ts touches" "$T/why"'
fresh src/a.ts 400
check "400 production lines is codex" '[ "$(lane E99-F01)" = codex ]'
fresh src/progress/a.ts 401
check "a product folder named progress still counts" '[ "$(lane E99-F01)" = internal ]'
git reset -q --hard main; seq 401 > src/big.ts; git add -A; git commit -qm big; _big="$(git rev-parse HEAD)"
git rm -q src/big.ts; git commit -qm gone
check "removed lines count" '[ "$(lane E99-F01 --base "$_big")" = internal ]'
fresh src/login.ts 5; git show main:src/login.ts > src/login.ts
check "an uncommitted revert does not hide the committed edit" '[ "$(lane E99-F01)" = internal ]'
fresh src/a.ts 401
check "401 production lines is internal" '[ "$(lane E99-F01)" = internal ]'
fresh tests/a.test.ts 900
check "test lines do not count as size" '[ "$(lane E99-F01)" = codex ]'
fresh progress/note.md 5
check "a change with nothing to review is internal" '[ "$(lane E99-F01)" = internal ]'
fresh src/a.ts 5; echo x > src/extra.ts
check "an uncommitted new file is internal" '[ "$(lane E99-F01)" = internal ] && grep -q "not committed" "$T/why"'

# ── lessons ──────────────────────────────────────────────────────────────────────────────
fresh
mkdir -p progress/inbox
les() { python3 tools/lessons.py "$@" 2>"$T/why"; }
check "no ledger is not an error" 'les E99-F01 >"$T/o"; [ $? -eq 0 ] && [ ! -s "$T/o" ]'
{
  echo "# Earned lessons"; echo "> preamble zebra"; echo
  echo "- [2026-01-01 a] The zebra parser drops the last stripe"
  echo "  when the herd is empty."
  echo "- [2026-01-02 b] Calendar headers wrap under 360px."
  echo "- [2026-01-03 c] [core] Commit before you mutate."
  echo "## Giraffe section"; echo "Necks are long."; echo "- a plain bullet inside it"
  printf -- '- [2026-01-04 d] walrus'; i=0; while [ $i -lt 300 ]; do printf ' pad%s' $i; i=$((i + 1)); done; echo
} > progress/lessons.md
echo "the zebra page is slow" > progress/inbox/E99-F03.md
les E99-F01 > "$T/o"
check "matches on the board title, core first" 'sed -n 1p "$T/o" | grep -q "\[core\]" && grep -q 360px "$T/o"'
check "leaves out what does not match" '! grep -qE "zebra|walrus|Giraffe" "$T/o"'
check "matches on the inbox brief, whole entry" 'les E99-F03 | grep -q "stripe when the herd"'
check "a section keeps its own bullets" 'les --text giraffe | grep -q "Necks are long. - a plain bullet"'
check "a long entry is cut and says where the rest is" 'les --text walrus | grep "walrus" > "$T/o"; [ "$(wc -w < "$T/o")" -le 95 ] && grep -q "lessons.md:11)" "$T/o"'
cp progress/lessons.md "$T/ledger"; echo "- [2026-01-01 a] The zebra parser drops a stripe." > progress/lessons.md
check "a ledger with one lesson still matches" 'les --text zebra | grep -q stripe'
check "a ledger with one lesson still leaves out what does not match" '! les --text walrus | grep -q stripe'
cp "$T/ledger" progress/lessons.md
check "the budget holds" '[ "$(les --text "zebra calendar giraffe walrus" --words 20 | wc -w)" -le 20 ]'
check "a bad id is a usage error" 'les nonsense >/dev/null; [ $? -eq 4 ]'

# ── wiring: each role reaches the tool at the point of use ───────────────────────────────
section() { awk -v h="$2" '/^##+ /{k=(index($0,h)>0);next} k' "$1" | tr '\n' ' '; }
check "the orchestrator asks review-lane in its own section" 'section "$ROOT/agents/orchestrator.md" "Which reviewer" | grep -q "review-lane.py\" <id>"'
check "the codex lane runs the gate on the branch's own tree" 'section "$ROOT/agents/orchestrator.md" "Which reviewer" | grep -qE "test-gate.py\" +--root \"<the tree the branch lives in>\""'
check "the codex lane checks drift in the branch's own tree" 'section "$ROOT/agents/orchestrator.md" "Which reviewer" | grep -qE "cd \"<the tree the branch +lives in>\" && sh \"[^\"]*/test-drift-check.sh\""'
check "the codex lane runs init, lint and typecheck too" 'section "$ROOT/agents/orchestrator.md" "Which reviewer" | grep -qE "same tree also run +.\./init\.sh. and the configured .verification\.lint_command. and .typecheck_command."'
check "a silent Codex falls back to the Reviewer" 'section "$ROOT/agents/orchestrator.md" "Which reviewer" | grep -qE "Codex never answers[^.]*\*\*no\*\* review: +spawn the Reviewer"'
check "the PR loop asks for the lane again before both endings" 'section "$ROOT/.claude/commands/sdd-pr-loop.md" "Ready to merge" | grep -qE "A Codex-only PR checks its lane first.*Required CI gates BOTH"'
# lane_still_codex, run as shipped, with gh and the tool stubbed.
B="$T/bin"; mkdir -p "$B"
printf '#!/bin/sh\ncase "$*" in *headRefOid*) cat "%s/head" ;; *) cat "%s/body" ;; esac\n' "$T" "$T" > "$B/gh"; chmod +x "$B/gh"
awk '/^lane_still_codex\(\) \{/{k=1} k{print} k&&/^}/{exit}' "$ROOT/.claude/commands/sdd-pr-loop.md" > "$T/fn"
still() { ( PATH="$B:$PATH"; pr_number=1; HARNESS_DIR="$R"; export HARNESS_DIR; . "$T/fn"; lane_still_codex ) 2>/dev/null; }
fresh src/a.ts 5; git rev-parse HEAD > "$T/head"
echo "Review lane: codex (E99-F01)" > "$T/body"
check "the re-check passes a change that is still low risk" still
echo "Review lane: codex" > "$T/body"; check "a lane line with no id fails" '! still'
check "both chains call the re-check" '[ "$(grep -c "^elif ! lane_still_codex; then" "$ROOT/.claude/commands/sdd-pr-loop.md")" = 2 ]'
echo "mentions Review lane: codex in a sentence" > "$T/body"; check "a mention is not a lane line" still
echo "nothing" > "$T/body"; check "a PR with no lane line is not affected" still
echo "Review lane: codex (E99-F01)" > "$T/body"; echo other > "$T/head"
check "another head than the one checked out fails" '! still'
fresh src/login.ts 5; git rev-parse HEAD > "$T/head"
check "a fix that reached a risky path fails the re-check" '! still'
check "the reviewer has the blocking list and narrow rounds" 'section "$ROOT/agents/reviewer.md" "What blocks" | grep -qE "A note is not a rejection.*Round 2 and later are narrow"'
for f in builder reviewer pr-fixer; do
  check "$f reads lessons through the tool" 'grep -q "python3 tools/lessons.py" "$ROOT/agents/$f.md"'
done

check "an installed /sdd-next names the installed path" 'grep -q "run \`.harness/tools/review-lane.py" "$ROOT/harness-install.sh"'
echo "1..$n"
[ "$fails" -eq 0 ] || { echo "$fails of $n failed"; exit 1; }
