#!/bin/sh
# test_docs_for_humans.sh — E39-F01: the human-doc style lint, the docs/agents/ machine layer,
# the brand assets and the two doc tools (tools/doc-cite-check.py, tools/docs-move-check.sh).
#
# Prose rows slice a doc by heading through the fence-aware slicer (tests/lib/fence.awk) and
# anchor whole phrases inside the slice. Rows that mutate a doc copy it under $T first and
# never touch $ROOT. The R8 rows build a throwaway two-commit git repo under $T, so the suite
# never diffs this repository against main. Co-occurrence is not polarity: read the diff.
#
# Suite-wide constraints (permanent-suite anti-pattern): never assert the exact VERSION
# literal; never git-diff a DO-NOT-TOUCH file against main. Exit codes are asserted as
# `rc -eq N`, never a shell-dependent code.
#
# E39-F02 registers docs/INSTALL.md and adds the F02_R* rows (anchor lint, scan-set plants).
# E39-F03 registers docs/WORKFLOW.md and adds the F03_R* rows (WORKFLOW split).
# E39-F04 registers docs/UMBRELLA.md and docs/CONFIG-LAYERING.md and adds the F04_R* rows (UMBRELLA + CONFIG-LAYERING split).
#
# Registry: HUMAN_DOCS lists <path>:<line-budget>:<diagram yes|no>. A later slice appends an
# entry; an override above the default 300 carries a `# why:` comment on the line above it.

set -eu
LC_ALL=C; export LC_ALL

ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
FX="$ROOT/tests/fixtures/doc-cite"
CITE="$ROOT/tools/doc-cite-check.py"
MOVE="$ROOT/tools/docs-move-check.sh"
FENCE_AWK="$(cat "$ROOT/tests/lib/fence.awk")"
T="$(mktemp -d 2>/dev/null || mktemp -d -t docsforhumans)"
trap 'rm -rf "$T"' EXIT
trap 'exit 1' HUP INT TERM  # a killed suite still runs its EXIT cleanup (2026-10-25)
GIT_CEILING_DIRECTORIES="$T"; export GIT_CEILING_DIRECTORIES

HUMAN_DOCS="README.md:150:yes docs/README.md:60:no docs/CONCEPTS.md:220:yes docs/BRAND.md:90:no docs/INSTALL.md:300:yes docs/WORKFLOW.md:300:yes docs/UMBRELLA.md:250:yes docs/CONFIG-LAYERING.md:100:yes docs/SPEC-FORMAT.md:120:yes docs/HARNESS.md:20:no docs/ABLATION.md:100:yes"

fail() { echo "FAIL: $1" >&2; exit 1; }
pass() { echo "ok - $1"; echo "$1" >> "$T/passed"; }
# row <name> — run one row and require that it passed under its own name.
row() { "$1"; grep -qE "^$1( |\$)" "$T/passed" || fail "$1: the row returned without passing"; }

command -v python3 >/dev/null 2>&1 || fail "python3 is a hard harness dependency and is absent"

# slice <file> <heading line> — the fence-aware body under one heading (heading excluded),
# up to the next heading of any level. Fence delimiters inside the slice are kept.
slice() {
  awk -v h="$2" "$FENCE_AWK"'
    fence_delim($0) { if (keep) print; next }
    !fence && /^#+ / { keep = ($0 == h); next }
    keep' "$1"
}
# folded — collapse a stream to one line with single spaces (anchors span folded newlines).
folded() { tr '\n' ' ' | tr -s ' '; }
# unfenced <file> — every line outside a fenced block (delimiters dropped).
unfenced() {
  awk "$FENCE_AWK"'
    fence_delim($0) { next }
    !fence' "$1"
}
# mermaid_blocks — read a markdown stream; print "@@MERMAID" then the content of each
# mermaid fenced block.
mermaid_blocks() {
  awk "$FENCE_AWK"'
    fence_delim($0) {
      if (fence) { m = ($0 ~ /^ {0,3}(```|~~~)[ \t]*mermaid[ \t]*$/); if (m) print "@@MERMAID" }
      else m = 0
      next
    }
    fence && m { print }'
}
nlines() { wc -l < "$1" | tr -d ' '; }
has_heading() { unfenced "$1" | grep -qxF "$2"; }

# ---------------------------------------------------------------- R1 — the scaffold
AGENTS_README="$ROOT/docs/agents/README.md"
HUMAN_INDEX="$ROOT/docs/README.md"

R1_announcement() {
  [ -f "$AGENTS_README" ] || fail "R1: docs/agents/README.md does not exist"
  [ "$(sed -n '1p' "$AGENTS_README")" = "# harness-loop docs for agents" ] ||
    fail "R1: line 1 of docs/agents/README.md is not the H1 '# harness-loop docs for agents'"
  _first="$(sed -n '2,$p' "$AGENTS_README" | grep -v '^[[:space:]]*$' | sed -n '1p')"
  [ "$_first" = "> For agents — exact contracts; humans start at docs/." ] ||
    fail "R1: the first non-empty line after the H1 is not the announcement (got: $_first)"
  pass "R1_announcement"
}
# index_rows <file> — "<human> <machine>" per index row, backticks stripped.
index_rows() {
  slice "$1" "## Index" | awk -F'|' '{
    a=$2; b=$3; gsub(/[ `]/, "", a); gsub(/[ `]/, "", b)
    if (a ~ /\.md$/) print a " " b }'
}
R1_index_table() {
  slice "$AGENTS_README" "## Index" | grep -qxF '| Human doc | Machine counterpart | What moved |' ||
    fail "R1: ## Index lacks the pinned header row"
  for _f in "$ROOT"/docs/agents/*.md; do
    _b="docs/agents/$(basename "$_f")"
    index_rows "$AGENTS_README" | awk -v b="$_b" '$2 == b { f = 1 } END { exit !f }' ||
      fail "R1: ## Index has no row whose machine counterpart is $_b"
  done
  pass "R1_index_table"
}
R1_conventions_named() {
  _s="$(slice "$AGENTS_README" "## Conventions")"
  [ -n "$_s" ] || fail "R1: no ## Conventions section"
  for _c in "C1 Layout" "C2 Move verbatim" "C3 Path-only re-point" "C4 Prove it before the PR" \
            "C5 Human style" "C6 Navigation" "C7 Shipping" "C8 Brand"; do
    printf '%s\n' "$_s" | grep -qF -- "- **$_c** " || fail "R1: ## Conventions lacks the list item '**$_c**'"
  done
  pass "R1_conventions_named"
}
R1_human_index() {
  [ -f "$HUMAN_INDEX" ] || fail "R1: docs/README.md does not exist"
  [ "$(nlines "$HUMAN_INDEX")" -le 60 ] || fail "R1: docs/README.md exceeds 60 lines"
  sed -n '1,15p' "$HUMAN_INDEX" | grep -qF '](agents/README.md)' ||
    fail "R1: docs/README.md does not link agents/README.md within its first 15 lines"
  for _f in "$ROOT"/docs/*.md; do
    _b="$(basename "$_f")"
    [ "$_b" = "README.md" ] && continue
    grep -qF "]($_b" "$HUMAN_INDEX" || fail "R1: docs/README.md does not link $_b"
  done
  pass "R1_human_index"
}

# ---------------------------------------------------------------- R4 — moved, not lost
R4_moved_headings_in_order() {
  _h="$(unfenced "$AGENTS_README" | grep -n '^#')"
  _expect='## Conventions
## Moved from the README (0.109)
## How it works
## Quick start in this source checkout (Claude Code)
## Supported CLIs
## Configuring the knowledge base / state
## Delegating implementation (execution backend)
## Observability (telemetry)
## Project board mirror
## Source checkout layout
### Codex PR review loop
### Parallel maintenance fixes
### Harness defect reporting
### Source-only feedback triage
### Scratch-dir cleanup
## Installing into an existing project
## Adapting to a real project
### Running the tests'
  _got="$(printf '%s\n' "$_h" | sed 's/^[0-9]*://' | awk '
    /^## Conventions$/ { on = 1 }
    on { print }')"
  [ "$_got" = "$_expect" ] ||
    fail "R4: the headings after ## Conventions are not the moved README sections in base order"
  # the baseline paragraph sits directly under ## Moved from the README (0.109)
  slice "$AGENTS_README" "## Moved from the README (0.109)" | folded |
    grep -qF 'preserves the historical five-front-end inventory and its validation limits' ||
    fail "R4: the baseline paragraph is not under ## Moved from the README (0.109)"
  pass "R4_moved_headings_in_order"
}
R4_pinned_sentences_present() {
  _all="$(folded < "$AGENTS_README")"
  while IFS= read -r _s; do
    [ -n "$_s" ] || continue
    printf '%s' "$_all" | grep -qF -- "$_s" || fail "R4: pinned sentence missing from docs/agents/README.md: $_s"
  done <<'SENTENCES'
each exits 0/1/2 and the Reviewer rejects on exit 1.
the Doc-critic also paraphrases it back from the four files alone
On demand — suggested once per release — `tools/drift-report.py` compares the living documents
Claude Code sessions still escalate on their own `claude=raise` line
Review `progress/triage/<run>/proposal.md`, then explicitly approve the whole plan or
`tools/pi-dispatch.sh <role> <task-file>`, which starts the role as a separate `pi -p` process.
finish with a `no actionable work` summary.
uncertain legacy global prompt ownership is preserved.
preserves the historical five-front-end inventory and its validation limits
SENTENCES
  pass "R4_pinned_sentences_present"
}

# ---------------------------------------------------------------- R3 — the human README
README="$ROOT/README.md"
KEPT_TOKENS='/sdd-plan
/sdd-new
/sdd-drill
/sdd-next
/sdd-fix
/sdd-fix-parallel
/sdd-pr-loop
/sdd-report
$sdd-report
.agents/skills
Antigravity
pi
--agents=host
ADR
Codex GitHub App
opt-in
[why the harness exists](docs/RATIONALE.md)
[RATIONALE.md](docs/RATIONALE.md)
docs/INSTALL.md#bootstrap-first-run'

# budget_ok <file> <n> — the file has at most n lines.
budget_ok() { [ "$(nlines "$1")" -le "$2" ]; }

R3_h1_brand_token() {
  _l1="$(sed -n '1p' "$README")"
  printf '%s\n' "$_l1" | grep -qE '^<h1 align="center">.*</h1>$' || fail "R3: README line 1 is not the centered HTML <h1> (got: $_l1)"
  printf '%s\n' "$_l1" | grep -qF 'src="assets/logo-wordmark.svg"' || fail "R3: the README <h1> does not embed assets/logo-wordmark.svg"
  _alt="$(printf '%s\n' "$_l1" | sed -n 's/.*<img [^>]*alt="\([^"]*\)".*/\1/p')"
  [ "$_alt" = "harness-loop" ] || fail "R3: the README <h1> image alt is not exactly 'harness-loop' (got: $_alt)"
  [ "$(grep -c '<h1' "$README")" -eq 1 ] || fail "R3: README must hold exactly one <h1>"
  grep -q '^# ' "$README" && fail "R3: README also carries a Markdown H1; the wordmark is the heading"
  pass "R3_h1_brand_token"
}
R3_logo_and_tagline() {
  sed -n '1,12p' "$README" | grep -qF 'assets/logo' || fail "R3: README does not reference assets/logo* within its first 12 lines"
  sed -n '1,15p' "$README" | grep -qF 'docs/agents/README.md' || fail "R3: README does not link docs/agents/README.md within its first 15 lines"
  [ -f "$ROOT/docs/BRAND.md" ] || fail "R3: docs/BRAND.md does not exist (the tagline source)"
  _tag="$(sed -n 's/^\*\*Tagline\.\*\* //p' "$ROOT/docs/BRAND.md")"
  [ -n "$_tag" ] || fail "R3: docs/BRAND.md has no '**Tagline.** ' line"
  sed -n '2,8p' "$README" | grep -qxF "<p align=\"center\">$_tag</p>" || fail "R3: no centered README line within lines 2-8 wraps the BRAND.md tagline byte for byte"
  pass "R3_logo_and_tagline"
}
R3_how_it_works_diagram() {
  _s="$(slice "$README" "## How it works")"
  [ -n "$_s" ] || fail "R3: README has no ## How it works section"
  _n="$(printf '%s\n' "$_s" | grep -cE '^ {0,3}(```|~~~)[ 	]*mermaid[ 	]*$' || true)"
  [ "$_n" -eq 1 ] || fail "R3: ## How it works holds $_n mermaid blocks, expected exactly 1"
  _d="$(printf '%s\n' "$_s" | mermaid_blocks)"
  for _w in spec-ready in-progress in-review done approve Reviewer; do
    printf '%s\n' "$_d" | grep -qF -- "$_w" || fail "R3: the How it works diagram does not name '$_w'"
  done
  for _e in '-->|spec-ready|' '-->|in-progress|' '-->|in-review|' '-->|done|'; do
    printf '%s\n' "$_d" | grep -qF -- "$_e" || fail "R3: the diagram does not label a solid edge '$_e'"
  done
  printf '%s\n' "$_d" | grep -qF -- '-.' && fail "R3: the diagram still has dotted edges"
  _hero="$(printf '%s\n' "$_s" | grep -n 'assets/hero.svg' | head -n 1 | cut -d: -f1)"
  _fence="$(printf '%s\n' "$_s" | grep -n 'mermaid' | head -n 1 | cut -d: -f1)"
  [ -n "$_hero" ] && [ "$_hero" -lt "$_fence" ] || fail "R3: assets/hero.svg is not embedded in ## How it works above the diagram"
  _hl="$(printf '%s\n' "$_s" | sed -n "${_hero}p")"
  printf '%s\n' "$_hl" | grep -qE '<picture><source media="\(prefers-color-scheme: dark\)" srcset="assets/hero-dark\.svg"><img src="assets/hero\.svg"' ||
    fail "R3: the hero is not a <picture> with a dark source assets/hero-dark.svg and the assets/hero.svg fallback"
  [ -f "$ROOT/assets/hero-dark.svg" ] || fail "R3: assets/hero-dark.svg does not exist"
  pass "R3_how_it_works_diagram"
}
R3_gate_exceptions() {
  _s="$(slice "$README" "## How it works" | folded)"
  printf '%s' "$_s" | grep -qE 'independent Reviewer before it merges' || fail "R3: How it works does not say the Reviewer gate covers every change"
  printf '%s' "$_s" | grep -qE 'skip your approval: a task marked autonomous' || fail "R3: How it works does not state the autonomous exception to the human gate"
  printf '%s' "$_s" | grep -qE '`/sdd-fix` fix[^.]{0,80}instead of a spec[^.]{0,40}Builder' || fail "R3: How it works does not state that a /sdd-fix fix has no spec"
  printf '%s' "$_s" | grep -qE 'Every change follows one loop with two gates' && fail "R3: How it works still claims every change has both gates"
  _c="$(slice "$README" "## Supported CLIs" | folded)"
  printf '%s' "$_c" | grep -qF '`$sdd-report` in Codex' || fail "R3: the CLI section does not say Codex reports with \$sdd-report"
  pass "R3_gate_exceptions"
}
R3_quick_start_three_steps() {
  _s="$(slice "$README" "## Quick start")"
  [ -n "$_s" ] || fail "R3: README has no ## Quick start section"
  _n="$(printf '%s\n' "$_s" | grep -cE '^[0-9]+\. ' || true)"
  [ "$_n" -ge 1 ] && [ "$_n" -le 3 ] || fail "R3: ## Quick start has $_n numbered steps, expected 1 to 3"
  pass "R3_quick_start_three_steps"
}
R3_sections_and_links() {
  has_heading "$README" "## Supported CLIs" || fail "R3: README has no ## Supported CLIs"
  has_heading "$README" "## Documentation" || fail "R3: README has no ## Documentation"
  _s="$(slice "$README" "## Documentation")"
  for _l in docs/README.md docs/CONCEPTS.md docs/INSTALL.md docs/WORKFLOW.md docs/BRAND.md docs/agents/README.md; do
    printf '%s\n' "$_s" | grep -qF "]($_l)" || fail "R3: ## Documentation does not link $_l"
  done
  pass "R3_sections_and_links"
}
R3_kept_tokens() {
  while IFS= read -r _t; do
    grep -qF -- "$_t" "$README" || fail "R3: README lost the kept token '$_t'"
  done <<EOT
$KEPT_TOKENS
EOT
  pass "R3_kept_tokens"
}
R3_budget_150() {
  budget_ok "$README" 150 || fail "R3: README exceeds 150 lines"
  pass "R3_budget_150"
}

# ---------------------------------------------------------------- R5 — CONCEPTS
CONCEPTS="$ROOT/docs/CONCEPTS.md"
R5_concepts_sections() {
  [ -f "$CONCEPTS" ] || fail "R5: docs/CONCEPTS.md does not exist"
  for _h in "## The loop" "## Specs" "## Gates" "## Code over prose" \
            "## Review: the elephant and the goldfish" "## Further reading"; do
    has_heading "$CONCEPTS" "$_h" || fail "R5: CONCEPTS has no '$_h' section"
  done
  pass "R5_concepts_sections"
}
R5_concepts_state_diagram() {
  _s="$(slice "$CONCEPTS" "## The loop")"
  _n="$(printf '%s\n' "$_s" | grep -cE '^ {0,3}(```|~~~)[ 	]*mermaid[ 	]*$' || true)"
  [ "$_n" -eq 1 ] || fail "R5: ## The loop holds $_n mermaid blocks, expected exactly 1"
  _d="$(printf '%s\n' "$_s" | mermaid_blocks)"
  [ "$(printf '%s\n' "$_d" | sed -n '2p' | sed 's/^[[:space:]]*//')" = "stateDiagram-v2" ] ||
    fail "R5: the ## The loop diagram is not a stateDiagram-v2"
  for _w in pending spec-ready in-progress in-review done; do
    printf '%s\n' "$_d" | grep -qF -- "$_w" || fail "R5: the state diagram does not name '$_w'"
  done
  pass "R5_concepts_state_diagram"
}
R5_concepts_review_names_both_mechanisms() {
  _s="$(slice "$CONCEPTS" "## Review: the elephant and the goldfish" | folded)"
  printf '%s' "$_s" | grep -qiE 'paraphrase-back.{0,12}Doc-critic' ||
    fail "R5: the review section does not name the Doc-critic's paraphrase-back"
  printf '%s' "$_s" | grep -qiE 'drift report.{0,12}drift-report\.py|drift-report\.py.{0,200}drift report|Drift report' ||
    fail "R5: the review section does not name the drift report"
  pass "R5_concepts_review_names_both_mechanisms"
}
R5_concepts_gates_exceptions() {
  _g="$(slice "$CONCEPTS" "## Gates" | folded)"
  printf '%s' "$_g" | grep -qE 'approves the spec before anything is built, unless the task is marked `autonomous`' || fail "R5: Gate 1 does not carry the autonomous exception"
  printf '%s' "$_g" | grep -qE '`/sdd-fix`[^.]{0,60}no spec[^.]{0,80}Builder' || fail "R5: the Gates section does not say /sdd-fix has no spec"
  printf '%s' "$_g" | grep -qE 'must approve every change before its PR merges' || fail "R5: Gate 2 does not cover every change"
  printf '%s' "$_g" | grep -qF 'Nothing is built until a human approves' && fail "R5: the absolute gate-1 claim is back"
  printf '%s' "$_g" | grep -qF 'The Reviewer never approves on a check that did not run.' || fail "R5: the narrowed fail-closed sentence is missing"
  printf '%s' "$_g" | grep -qF 'fails closed' && fail "R5: the broad 'fails closed' claim is back"
  pass "R5_concepts_gates_exceptions"
}
R5_concepts_links() {
  for _l in RATIONALE.md ABLATION.md SPEC-FORMAT.md WORKFLOW.md agents/README.md; do
    grep -qF "]($_l)" "$CONCEPTS" || fail "R5: CONCEPTS does not link $_l"
  done
  sed -n '1,15p' "$CONCEPTS" | grep -qF '](agents/README.md)' || fail "R5: CONCEPTS does not link agents/README.md within its first 15 lines"
  pass "R5_concepts_links"
}
R5_budget_220() {
  budget_ok "$CONCEPTS" 220 || fail "R5: CONCEPTS exceeds 220 lines"
  pass "R5_budget_220"
}

# ---------------------------------------------------------------- R11 — brand
BRAND="$ROOT/docs/BRAND.md"
R11_brand_doc_shape() {
  [ -f "$BRAND" ] || fail "R11: docs/BRAND.md does not exist"
  grep -qxF '**Name.** harness-loop' "$BRAND" || fail "R11: BRAND.md lacks the line '**Name.** harness-loop'"
  grep -q '^\*\*Tagline\.\*\* ' "$BRAND" || fail "R11: BRAND.md lacks a '**Tagline.** ' line"
  for _h in "## Positioning" "## Voice" "## Palette" "## Logo" "## Where the name appears"; do
    has_heading "$BRAND" "$_h" || fail "R11: BRAND.md has no '$_h' section"
  done
  for _a in assets/logo.svg assets/logo-wordmark.svg assets/social-preview.png; do
    grep -qF "\`$_a\`" "$BRAND" || fail "R11: BRAND.md does not name \`$_a\` in a code span"
  done
  pass "R11_brand_doc_shape"
}
R11_brand_embeds_art() {
  _u='https://raw.githubusercontent.com/araozmd/harness-loop/main/assets/'
  sed -n '1,6p' "$BRAND" | grep -qF "](${_u}logo-wordmark.svg)" || fail "R11: BRAND.md does not embed the light wordmark within its first 6 lines"
  slice "$BRAND" "## Logo" | sed -n '1,3p' | grep -qF "](${_u}brand-sheet.png)" || fail "R11: BRAND.md does not embed brand-sheet.png at the top of ## Logo"
  pass "R11_brand_embeds_art"
}
R11_brand_installed_names_sentence() {
  grep -qxF 'Installed names do not change: `.harness/`, `harness-install.sh`, `harness.config.yaml` and the `/sdd-*` commands keep their names.' "$BRAND" ||
    fail "R11: BRAND.md lacks the installed-names sentence, byte for byte"
  pass "R11_brand_installed_names_sentence"
}
R11_palette_tokens() {
  _p="$(slice "$BRAND" "## Palette")"
  printf '%s\n' "$_p" | grep -qF '#1D0658' || fail "R11: the palette lacks #1D0658"
  printf '%s\n' "$_p" | grep -qF '#FE5F4B' || fail "R11: the palette lacks #FE5F4B"
  pass "R11_palette_tokens"
}
# svg_names_brand <file> — parses as XML and carries "harness-loop" as element text, a <title>
# or an aria-label.
svg_names_brand() {
  python3 -I - "$1" <<'PY'
import sys, xml.etree.ElementTree as ET
t = ET.parse(sys.argv[1]).getroot()
hits = []
for e in t.iter():
    tag = e.tag.rsplit('}', 1)[-1]
    if tag == 'title': hits.append(''.join(e.itertext()))
    if e.get('aria-label'): hits.append(e.get('aria-label'))
    if tag == 'text': hits.append(''.join(e.itertext()))
sys.exit(0 if any(h.strip() == 'harness-loop' for h in hits) else 3)
PY
}
svg_parses() { python3 -I -c 'import sys, xml.etree.ElementTree as E; E.parse(sys.argv[1])' "$1" 2>/dev/null; }
# png_size <file> — "<w> <h>" from the IHDR chunk.
png_size() {
  python3 -I -c '
import struct, sys
d = open(sys.argv[1], "rb").read()
assert d[:8] == b"\x89PNG\r\n\x1a\n" and d[12:16] == b"IHDR"
print(*struct.unpack(">II", d[16:24]))' "$1"
}
R11_svgs_parse_and_wordmark_names_brand() {
  [ -f "$ROOT/assets/logo.svg" ] || fail "R11: assets/logo.svg does not exist"
  [ -f "$ROOT/assets/logo-wordmark.svg" ] || fail "R11: assets/logo-wordmark.svg does not exist"
  svg_parses "$ROOT/assets/logo.svg" || fail "R11: assets/logo.svg is not well-formed XML"
  svg_parses "$ROOT/assets/logo-wordmark.svg" || fail "R11: assets/logo-wordmark.svg is not well-formed XML"
  svg_names_brand "$ROOT/assets/logo-wordmark.svg" || fail "R11: assets/logo-wordmark.svg does not carry 'harness-loop' as text, <title> or aria-label"
  # control: a wordmark stripped of its name is caught
  sed -e 's/aria-label="[^"]*"//' -e 's#<text[^>]*>.*</text>##' "$ROOT/assets/logo-wordmark.svg" > "$T/wm-stripped.svg"
  if svg_names_brand "$T/wm-stripped.svg" 2>/dev/null; then fail "R11: the name check passes on a wordmark with its name removed"; fi
  pass "R11_svgs_parse_and_wordmark_names_brand"
}
R11_social_preview_1280x640() {
  [ -f "$ROOT/assets/social-preview.png" ] || fail "R11: assets/social-preview.png does not exist"
  [ "$(png_size "$ROOT/assets/social-preview.png")" = "1280 640" ] || fail "R11: assets/social-preview.png is not 1280x640"
  pass "R11_social_preview_1280x640"
}
R11_budget_90() {
  budget_ok "$BRAND" 90 || fail "R11: BRAND.md exceeds 90 lines"
  pass "R11_budget_90"
}

# ---------------------------------------------------------------- R6 — the style lint
# Each check takes one file (and a budget / diagram flag) and returns 0 when clean, so a row
# can run it on the committed doc and on a mutated copy.
FILLER='it is important to note
it'"'"'s important to note
it is worth noting
it'"'"'s worth noting
note that
please note
this is important because
as mentioned above
as noted above
in other words
basically
simply put
needless to say
keep in mind'
lint_budget() { budget_ok "$1" "$2"; }
lint_filler() {
  unfenced "$1" > "$T/lint.txt"
  while IFS= read -r _p; do
    if grep -qiF -- "$_p" "$T/lint.txt"; then LINT_HIT="$_p"; return 1; fi
  done <<EOT
$FILLER
EOT
  return 0
}
lint_archaeology() {
  unfenced "$1" > "$T/lint.txt"
  if grep -qE 'E[0-9]{2}-F[0-9]{2,3}|#[0-9]{9,}|[Rr]ound [0-9]+|Codex (r[0-9]|round|#|P[0-3])' "$T/lint.txt"; then
    LINT_HIT="$(grep -oE 'E[0-9]{2}-F[0-9]{2,3}|#[0-9]{9,}|[Rr]ound [0-9]+|Codex (r[0-9]|round|#|P[0-3])' "$T/lint.txt" | head -n 1)"
    return 1
  fi
  return 0
}
lint_diagram() {
  _first="$(mermaid_blocks < "$1" | awk '/^@@MERMAID$/ { want = 1; next } want { print; want = 0 }' | sed 's/^[[:space:]]*//')"
  [ -n "$_first" ] || return 1
  printf '%s\n' "$_first" | grep -qE '^(flowchart|graph|stateDiagram-v2|sequenceDiagram|classDiagram|erDiagram)' || return 1
  return 0
}
# registry_each <fn> — call <fn> path budget diagram for every registry entry.
registry_each() {
  for _e in $HUMAN_DOCS; do
    _path="${_e%%:*}"; _rest="${_e#*:}"; _bud="${_rest%%:*}"; _dia="${_rest#*:}"
    "$1" "$_path" "$_bud" "$_dia"
  done
}
R6_budget() {
  _each() { [ -f "$ROOT/$1" ] || fail "R6: registry doc $1 does not exist"
            lint_budget "$ROOT/$1" "$2" || fail "R6: $1 exceeds its budget of $2 lines"; }
  registry_each _each
  # mutant: a copy one line over its budget is caught
  cp "$README" "$T/m-budget.md"; _n="$(nlines "$T/m-budget.md")"
  lint_budget "$T/m-budget.md" "$((_n - 1))" && fail "R6: the budget check passes a file over its budget"
  lint_budget "$T/m-budget.md" "$_n" || fail "R6: the budget check fails a file exactly at its budget"
  pass "R6_budget"
}
R6_filler_phrases() {
  _each() { lint_filler "$ROOT/$1" || fail "R6: $1 contains the filler phrase '$LINT_HIT'"; }
  registry_each _each
  cp "$CONCEPTS" "$T/m-filler.md"; printf '\nNote that this is fine.\n' >> "$T/m-filler.md"
  lint_filler "$T/m-filler.md" && fail "R6: the filler check misses an appended 'Note that'"
  cp "$CONCEPTS" "$T/m-filler2.md"; printf '\nIT IS WORTH NOTING the case does not matter.\n' >> "$T/m-filler2.md"
  lint_filler "$T/m-filler2.md" && fail "R6: the filler check is case-sensitive"
  cp "$CONCEPTS" "$T/m-filler3.md"; printf '\n```text\nNote that this is inside a fence.\n```\n' >> "$T/m-filler3.md"
  lint_filler "$T/m-filler3.md" || fail "R6: the filler check flags a phrase inside a fenced block"
  pass "R6_filler_phrases"
}
R6_archaeology() {
  _each() { lint_archaeology "$ROOT/$1" || fail "R6: $1 contains the archaeology pattern '$LINT_HIT'"; }
  registry_each _each
  for _m in '(E12-F34)' 'see #3802057859' 'Codex round 3' 'Codex r3' 'Codex #12' 'Codex P1' 'in Round 4'; do
    cp "$CONCEPTS" "$T/m-arch.md"; printf '\n%s\n' "$_m" >> "$T/m-arch.md"
    lint_archaeology "$T/m-arch.md" && fail "R6: the archaeology check misses '$_m'"
  done
  cp "$CONCEPTS" "$T/m-arch2.md"; printf '\nThe Codex GitHub App and the Codex CLI are fine.\n' >> "$T/m-arch2.md"
  lint_archaeology "$T/m-arch2.md" || fail "R6: the archaeology check flags the bare CLI name"
  pass "R6_archaeology"
}
R6_diagram_present_and_typed() {
  _each() { [ "$3" = "yes" ] || return 0
            lint_diagram "$ROOT/$1" || fail "R6: $1 has no typed mermaid block"; }
  registry_each _each
  sed 's/^stateDiagram-v2$/mindmap/' "$CONCEPTS" > "$T/m-dia.md"
  grep -qx 'mindmap' "$T/m-dia.md" || fail "R6: setup: the mindmap mutant did not apply"
  # CONCEPTS holds two diagrams; the mutant leaves the flowchart, so also test a one-diagram doc
  printf '# t\n\n```mermaid\nmindmap\n  root\n```\n' > "$T/m-dia1.md"
  lint_diagram "$T/m-dia1.md" && fail "R6: the diagram check accepts a mindmap block"
  printf '# t\n\n```text\nflowchart LR\n```\n' > "$T/m-dia2.md"
  lint_diagram "$T/m-dia2.md" && fail "R6: the diagram check accepts a non-mermaid fence"
  printf '# t\n\nno diagram\n' > "$T/m-dia3.md"
  lint_diagram "$T/m-dia3.md" && fail "R6: the diagram check accepts a doc with no diagram"
  printf '# t\n\n```mermaid\nflowchart LR\n  a --> b\n```\n' > "$T/m-dia4.md"
  lint_diagram "$T/m-dia4.md" || fail "R6: the diagram check rejects a typed flowchart"
  pass "R6_diagram_present_and_typed"
}

# ---------------------------------------------------------------- R2, R9 — shipping and navigation
# link_targets <file> — every Markdown link or image target on its own line (anchors kept).
link_targets() {
  unfenced "$1" | awk '{
    line = $0
    while (match(line, /\]\([^)]*\)/)) { print substr(line, RSTART + 2, RLENGTH - 3); line = substr(line, RSTART + RLENGTH) }
    # reference definitions: [label]: target  (a leading <...> is stripped)
    if (match($0, /^ {0,3}\[[^]]+\]:[ \t]*[^ \t]+/)) {
      d = substr($0, RSTART, RLENGTH); sub(/^ {0,3}\[[^]]+\]:[ \t]*/, "", d); gsub(/^<|>$/, "", d); print d
    }
  }'
}
# links_into_assets <root> — print each docs/ link target that reaches assets/: a relative
# target that resolves under <root>/assets/, or an absolute one that names /assets/ unless it
# sits in docs/BRAND.md and starts with a canonical prefix.
links_into_assets() {
  find "$1/docs" -name '*.md' | sort | while IFS= read -r _f; do
    link_targets "$_f" | while IFS= read -r _t; do
      case "$_t" in ""|\#*|mailto:*) continue ;; esac
      printf '%s\t%s\n' "$_f" "${_t%%#*}"
    done
  done | python3 -I -c '
import os, sys
root = sys.argv[1]
assets = os.path.join(root, "assets")
ok = ("https://raw.githubusercontent.com/araozmd/harness-loop/main/assets/",
      "https://github.com/araozmd/harness-loop/blob/main/assets/")
for line in sys.stdin:
    f, t = line.rstrip("\n").split("\t")
    rel = os.path.relpath(f, root)
    if t.startswith(("http://", "https://")):
        if "/assets/" in t and not (rel == os.path.join("docs", "BRAND.md") and t.startswith(ok)):
            print(rel + " -> " + t)
        continue
    p = os.path.normpath(os.path.join(os.path.dirname(f), t))
    if p == assets or p.startswith(assets + os.sep):
        print(rel + " -> " + t)' "$1"
  # HTML attributes are not Markdown links; no doc may point one at a relative assets/ path
  grep -rEn '(src|href)="(\.\./|\./)*assets/' "$1/docs" 2>/dev/null || true
}
R2_no_assets_links_under_docs() {
  _bad="$(links_into_assets "$ROOT")"
  [ -z "$_bad" ] || fail "R2: a doc under docs/ links into assets/: $_bad"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![logo](../assets/logo.svg)\n' >> "$T/r2/docs/BRAND.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: the assets-link check misses an image embed"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n[sheet](agents/../../assets/brand-sheet.png)\n' >> "$T/r2/docs/README.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: the assets-link check misses a link that reaches assets/ through a .. segment"
  # one defect per scan-set member: a top-level doc and a nested docs/agents doc
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![logo](../assets/logo.svg)\n' >> "$T/r2/docs/README.md"
  printf '\n![logo](../../assets/logo.svg)\n' >> "$T/r2/docs/agents/README.md"
  _got="$(links_into_assets "$T/r2")"
  printf '%s\n' "$_got" | grep -qF 'docs/README.md -> ' || fail "R2: the assets-link check does not scan the docs/ top level"
  printf '%s\n' "$_got" | grep -qF 'docs/agents/README.md -> ' || fail "R2: the assets-link check does not recurse into docs/agents/"
  _canon='https://raw.githubusercontent.com/araozmd/harness-loop/main/assets/logo.svg'
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![x](%s)\n' "$_canon" >> "$T/r2/docs/BRAND.md"
  [ -z "$(links_into_assets "$T/r2")" ] || fail "R2: a canonical absolute URL in docs/BRAND.md was flagged"
  printf '\n![x](%s)\n' "$_canon" >> "$T/r2/docs/README.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: a canonical absolute assets URL outside docs/BRAND.md was not flagged"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![x](https://example.com/assets/logo.svg)\n' >> "$T/r2/docs/BRAND.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: a non-canonical absolute assets URL in docs/BRAND.md was not flagged"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n<img src="../assets/logo.svg">\n' >> "$T/r2/docs/BRAND.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: a relative HTML img into assets/ was not flagged"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![logo][l]\n\n[l]: ../assets/logo.svg\n' >> "$T/r2/docs/CONCEPTS.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: a reference-style definition into assets/ was not flagged"
  rm -rf "$T/r2"; mkdir -p "$T/r2"; cp -R "$ROOT/docs" "$T/r2/docs"
  printf '\n![logo][l]\n\n[l]: <../assets/logo.svg> "t"\n' >> "$T/r2/docs/CONCEPTS.md"
  [ -n "$(links_into_assets "$T/r2")" ] || fail "R2: an angle-bracket reference definition into assets/ was not flagged"
  pass "R2_no_assets_links_under_docs"
}

# broken_links <root> — print every relative link target under README.md and docs/**/*.md
# that does not resolve.
broken_links() {
  { echo "$1/README.md"; find "$1/docs" -name '*.md' | sort; } | while IFS= read -r _f; do
    [ -f "$_f" ] || continue
    link_targets "$_f" | while IFS= read -r _t; do
      case "$_t" in ""|\#*|http://*|https://*|mailto:*) continue ;; esac
      _t="${_t%%#*}"
      [ -e "$(dirname "$_f")/$_t" ] || echo "${_f#"$1/"} -> $_t"
    done
  done
}
# mirror <dir> — a private copy of README.md and docs/ under $T/<dir>.
mirror() { rm -rf "$T/$1"; mkdir -p "$T/$1"; cp "$ROOT/README.md" "$T/$1/"; cp -R "$ROOT/docs" "$T/$1/docs"; }

R9_relative_links_resolve() {
  _bad="$(broken_links "$ROOT")"
  [ -z "$_bad" ] || fail "R9: unresolved relative links: $_bad"
  mirror m9
  printf '\n[x](../nowhere.md)\n' >> "$T/m9/docs/README.md"
  broken_links "$T/m9" | grep -F "docs/README.md -> ../nowhere.md" >/dev/null || fail "R9: the link check misses a broken link"
  # one defect per scan-set member: the root README, a top-level doc, a nested docs/agents doc
  mirror m9s
  printf '\n[x](nowhere-root.md)\n' >> "$T/m9s/README.md"
  printf '\n[x](nowhere-top.md)\n' >> "$T/m9s/docs/README.md"
  printf '\n[x](nowhere-nested.md)\n' >> "$T/m9s/docs/agents/README.md"
  _got="$(broken_links "$T/m9s")"
  printf '%s\n' "$_got" | grep -qxF 'README.md -> nowhere-root.md' || fail "R9: the link check does not scan the root README.md"
  printf '%s\n' "$_got" | grep -qxF 'docs/README.md -> nowhere-top.md' || fail "R9: the link check does not scan the docs/ top level"
  printf '%s\n' "$_got" | grep -qxF 'docs/agents/README.md -> nowhere-nested.md' || fail "R9: the link check does not recurse into docs/agents/"
  mirror m9r
  printf '\n[x][r]\n\n[r]: ../nowhere.md\n' >> "$T/m9r/docs/README.md"
  broken_links "$T/m9r" | grep -F "docs/README.md -> ../nowhere.md" >/dev/null || fail "R9: the link check misses a broken reference-style definition"
  pass "R9_relative_links_resolve"
}
# counterpart_problems <root> — human docs with a counterpart that do not link it early.
counterpart_problems() {
  for _a in "$1"/docs/agents/*.md; do
    _n="$(basename "$_a")"
    if [ "$_n" = "README.md" ]; then
      sed -n '1,15p' "$1/README.md" | grep -qF 'docs/agents/README.md' || echo "README.md"
      sed -n '1,15p' "$1/docs/README.md" | grep -qF 'agents/README.md' || echo "docs/README.md"
    else
      [ -f "$1/docs/$_n" ] && { sed -n '1,15p' "$1/docs/$_n" | grep -qF "agents/$_n" || echo "docs/$_n"; }
    fi
  done
}
R9_counterpart_links() {
  _bad="$(counterpart_problems "$ROOT")"
  [ -z "$_bad" ] || fail "R9: a human doc does not link its counterpart in the first 15 lines: $_bad"
  mirror m9b
  sed "s#docs/agents/README.md#docs/AGENTS-MOVED.md#g" "$T/m9b/README.md" > "$T/m9b/r.new" && mv "$T/m9b/r.new" "$T/m9b/README.md"
  [ -n "$(counterpart_problems "$T/m9b")" ] || fail "R9: the counterpart check misses a README without the link"
  pass "R9_counterpart_links"
}
# index_problems <root> — orphan counterparts, missing rows, rows naming absent paths.
index_problems() {
  for _a in "$1"/docs/agents/*.md; do
    _n="$(basename "$_a")"
    index_rows "$1/docs/agents/README.md" | awk -v b="docs/agents/$_n" '$2 == b { f = 1 } END { exit !f }' || echo "no index row for docs/agents/$_n"
    [ "$_n" = "README.md" ] || [ -f "$1/docs/$_n" ] || echo "no human counterpart docs/$_n"
  done
  index_rows "$1/docs/agents/README.md" | while read -r _h _m; do
    [ -f "$1/$_h" ] || echo "index row names a missing path $_h"
    [ -f "$1/$_m" ] || echo "index row names a missing path $_m"
  done
}
R9_index_complete() {
  _bad="$(index_problems "$ROOT")"
  [ -z "$_bad" ] || fail "R9: $_bad"
  mirror m9c; : > "$T/m9c/docs/agents/ORPHAN.md"
  index_problems "$T/m9c" | grep 'ORPHAN' >/dev/null || fail "R9: the index check misses an orphan machine file"
  pass "R9_index_complete"
}
R9_index_rows_exist() {
  mirror m9d
  printf '| `README.md` | `docs/agents/GONE.md` | nothing |\n' > "$T/row.txt"
  awk -v r="$(cat "$T/row.txt")" '{ print } /^\|---\|---\|---\|$/ { print r }' "$T/m9d/docs/agents/README.md" > "$T/m9d/new.md"
  mv "$T/m9d/new.md" "$T/m9d/docs/agents/README.md"
  index_problems "$T/m9d" | grep 'GONE.md' >/dev/null || fail "R9: the index check misses a row naming an absent path"
  _bad="$(index_problems "$ROOT")"
  [ -z "$_bad" ] || fail "R9: the committed index names absent paths: $_bad"
  pass "R9_index_rows_exist"
}

# ---------------------------------------------------------------- R10 — the entrypoint map
R10_agents_md_rows() {
  grep -qF '| `docs/CONCEPTS.md` |' "$ROOT/AGENTS.md" || fail "R10: AGENTS.md lacks the docs/CONCEPTS.md row"
  grep -qF '| `docs/agents/README.md` |' "$ROOT/AGENTS.md" || fail "R10: AGENTS.md lacks the docs/agents/README.md row"
  pass "R10_agents_md_rows"
}

R10_repo_citations_resolve() {
  run_cite --root "$ROOT"
  [ "$rc" -eq 0 ] || fail "R10: doc-cite-check found unresolved citations: $(tr '\n' '|' < "$T/cout")"
  tail -n 1 "$T/cout" | grep -qE '^doc-cite-check: 0 findings, [0-9]+ files scanned$' || fail "R10: the summary is not '0 findings'"
  # control: with a cited doc missing from a mirror the same tool exits 1 and names the citing file
  rm -rf "$T/m10"; mkdir -p "$T/m10"; cp -R "$ROOT/agents" "$ROOT/docs" "$T/m10/"
  rm "$T/m10/docs/agents/SPEC-FORMAT.md"
  run_cite --root "$T/m10" agents/architect.md
  [ "$rc" -eq 1 ] || fail "R10: a mirror without docs/agents/SPEC-FORMAT.md exited $rc, expected 1"
  grep -q '^CITE agents/architect.md:[0-9]* docs/agents/SPEC-FORMAT.md ' "$T/cout" || fail "R10: the missing doc is not reported against agents/architect.md"
  pass "R10_repo_citations_resolve"
}

# ---------------------------------------------------------------- R12 — release
R12_version_minor_and_changelog() {
  _cur="$(cat "$ROOT/VERSION")"
  grep -qF "## [$_cur]" "$ROOT/CHANGELOG.md" || fail "R12: CHANGELOG has no '## [$_cur]' section for the runtime VERSION"
  # _chk <changelog> — the FIRST section that names all five tokens must sit exactly one MINOR
  # (patch 0) above the section directly below it. Returns 1 with a reason on stderr.
  _chk() {
    _v="$(awk '
      function flush() {
        if (sec != "" && f == "" && body ~ /E39-F01/ && body ~ /docs\/agents\// && body ~ /harness-loop/ \
            && body ~ /tools\/doc-cite-check\.py/ && body ~ /tools\/docs-move-check\.sh/) f = sec
        else if (f != "" && o == "" && sec != "") o = sec
      }
      /^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { flush(); v = $2; gsub(/[][]/, "", v); sec = v; body = ""; next }
      { body = body "\n" $0 }
      END { flush(); print f; print o }' "$1")"
    _f="$(printf '%s\n' "$_v" | sed -n '1p')"; _o="$(printf '%s\n' "$_v" | sed -n '2p')"
    [ -n "$_f" ] || { echo "no section names E39-F01, docs/agents/, harness-loop and both tools" >&2; return 1; }
    [ -n "$_o" ] || { echo "the section $_f has no older section below it" >&2; return 1; }
    IFS=. read -r _fa _fb _fc <<EOV
$_f
EOV
    IFS=. read -r _oa _ob _oc <<EOV
$_o
EOV
    [ "$_fa" -eq "$_oa" ] && [ "$_fb" -eq $((_ob + 1)) ] && [ "$_fc" -eq 0 ] ||
      { echo "$_f is not one MINOR above $_o with patch 0" >&2; return 1; }
    return 0
  }
  _chk "$ROOT/CHANGELOG.md" 2>"$T/err" || fail "R12: $(cat "$T/err")"
  sed 's#tools/docs-move-check\.sh#tools/removed#g' "$ROOT/CHANGELOG.md" > "$T/cl-1.md"
  _chk "$T/cl-1.md" 2>/dev/null && fail "R12: the changelog check misses a section without docs-move-check.sh"
  _fv="$(awk '/^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { v = $2; gsub(/[][]/, "", v); sec = v } /E39-F01/ { print sec; exit }' "$ROOT/CHANGELOG.md")"
  [ -n "$_fv" ] || fail "R12: no CHANGELOG section names E39-F01"
  sed "s/^## \[$_fv\]/## [${_fv%.*}.1]/" "$ROOT/CHANGELOG.md" > "$T/cl-3.md"
  grep -qF "## [${_fv%.*}.1]" "$T/cl-3.md" || fail "R12: setup: the PATCH mutant did not apply"
  _chk "$T/cl-3.md" 2>/dev/null && fail "R12: the changelog check misses a PATCH-step E39-F01 section"
  pass "R12_version_minor_and_changelog"
}

# ---------------------------------------------------------------- R7 — doc-cite-check
# run_cite <args...> — stdout to $T/cout, stderr to $T/cerr, exit code to $rc.
run_cite() { set +e; python3 "${CITE_TOOL:-$CITE}" "$@" >"$T/cout" 2>"$T/cerr"; rc=$?; set -e; }
D14="$(printf '\342\200\224')"   # U+2014, the dash in a CITE line
fresh_fx() { rm -rf "$T/$1"; mkdir -p "$T/$1"; cp -R "$FX/repo" "$T/$1/repo"; }

R7_cite_fixture_findings() {
  [ -f "$CITE" ] || fail "R7: tools/doc-cite-check.py does not exist"
  run_cite --root "$FX/repo"
  [ "$rc" -eq 1 ] || fail "R7: expected exit 1 on the fixture, got $rc"
  _want="CITE agents/role.md:12 docs/MISSING.md $D14 no such file
CITE agents/role.md:13 docs/GOOD.md#no-such-slug $D14 no heading matches #no-such-slug
CITE agents/role.md:14 docs/GOOD.md $D14 no heading matches \"Retired section\"
doc-cite-check: 3 findings, 3 files scanned"
  [ "$(cat "$T/cout")" = "$_want" ] || fail "R7: the fixture output is not exactly the three planted findings and the summary: $(tr '\n' '|' < "$T/cout")"
  pass "R7_cite_fixture_findings"
}
R7_cite_ignores_external_and_fenced() {
  run_cite --root "$FX/repo"
  grep -qE 'security|NOPE' "$T/cout" && fail "R7: a lowercase external doc or a fenced citation produced a finding"
  fresh_fx c7; sed 's/^```text$//; s/^```$//' "$T/c7/repo/agents/role.md" > "$T/c7/role.new"
  grep -qF 'docs/NOPE.md' "$T/c7/role.new" || fail "R7: setup: the un-fence mutant lost the NOPE line"
  mv "$T/c7/role.new" "$T/c7/repo/agents/role.md"
  run_cite --root "$T/c7/repo"
  grep -qF 'docs/NOPE.md' "$T/cout" || fail "R7: an un-fenced docs/NOPE.md citation is not reported (the skip is not the fence)"
  fresh_fx c7b; sed 's#docs/security.md#docs/SECURITY.md#' "$T/c7b/repo/agents/role.md" > "$T/c7b/role.new"; mv "$T/c7b/role.new" "$T/c7b/repo/agents/role.md"
  run_cite --root "$T/c7b/repo"
  grep -qF 'docs/SECURITY.md#project-trust' "$T/cout" || fail "R7: an upper-case docs/SECURITY.md is not treated as a harness doc"
  pass "R7_cite_ignores_external_and_fenced"
}
R7_cite_slug_and_prefix_match() {
  run_cite --root "$FX/repo"
  grep -qE 'role.md:(3|4|5) ' "$T/cout" && fail "R7: the em-dash slug, the § prefix or the .harness/ title citation was flagged"
  fresh_fx c8; sed 's/^## Per-role model routing.*/## Model routing per role/' "$T/c8/repo/docs/GOOD.md" > "$T/c8/g.new"; mv "$T/c8/g.new" "$T/c8/repo/docs/GOOD.md"
  run_cite --root "$T/c8/repo"
  grep -qE 'role.md:4 ' "$T/cout" || fail "R7: a renamed heading did not turn the § citation into a finding"
  fresh_fx c8b; sed 's/^## Staying current.*/## Staying current/' "$T/c8b/repo/docs/GOOD.md" > "$T/c8b/g.new"; mv "$T/c8b/g.new" "$T/c8b/repo/docs/GOOD.md"
  run_cite --root "$T/c8b/repo"
  grep -qE 'role.md:3 ' "$T/cout" || fail "R7: a changed heading did not turn the slug citation into a finding"
  grep -qE 'role.md:5 ' "$T/cout" && fail "R7: a title that is a heading prefix was flagged"
  pass "R7_cite_slug_and_prefix_match"
}
R7_cite_exit2_usage() {
  run_cite --root "$T/no-such-dir"
  [ "$rc" -eq 2 ] || fail "R7: --root not a directory exited $rc, expected 2"
  grep -qF 'doc-cite-check: error:' "$T/cerr" || fail "R7: no 'doc-cite-check: error:' on stderr for a bad --root"
  run_cite --bogus; [ "$rc" -eq 2 ] || fail "R7: an unknown flag exited $rc, expected 2"
  run_cite --root "$FX/repo" agents/absent.md; [ "$rc" -eq 2 ] || fail "R7: a missing named file exited $rc, expected 2"
  run_cite --root; [ "$rc" -eq 2 ] || fail "R7: --root without a value exited $rc, expected 2"
  [ ! -s "$T/cout" ] || fail "R7: stdout is not empty on a usage error"
  pass "R7_cite_exit2_usage"
}
R7_cite_help() {
  run_cite -h
  [ "$rc" -eq 0 ] || fail "R7: -h exited $rc, expected 0"
  grep -q '^usage: doc-cite-check.py' "$T/cout" || fail "R7: -h did not print usage on stdout"
  [ ! -s "$T/cerr" ] || fail "R7: -h wrote to stderr"
  pass "R7_cite_help"
}

# ---------------------------------------------------------------- R8 — docs-move-check
# mkrepo <name> — a fresh git repo at $T/<name> with one commit on `main` holding the base docs.
mkrepo() {
  R="$T/$1"; rm -rf "$R"; mkdir -p "$R/docs/agents"; cd "$R"
  git init -q -b main . 2>/dev/null || { git init -q .; git checkout -q -b main 2>/dev/null || true; }
  git config user.name t; git config user.email t@example.invalid
  cat > docs/WORKFLOW.md <<'EOD'
# Workflow

Run `--flag-one` before `init.sh`.
See [the guide](../store/x.md) for `exit-code-7` details.
A sentence about `kept-token` that will be reworded.
Plain prose line.
EOD
  git add -A; git commit -q -m base
  cd "$ROOT"
}
run_move() { # run_move <repo> <args...>
  _r="$1"; shift
  set +e; ( cd "$_r" && sh "$MOVE" "$@" ) >"$T/mout" 2>"$T/merr"; rc=$?; set -e
}
R8_move_clean_exit0() {
  [ -f "$MOVE" ] || fail "R8: tools/docs-move-check.sh does not exist"
  mkrepo r8a; cd "$R"
  cat > docs/WORKFLOW.md <<'EOD'
# Workflow

Plain prose line.
EOD
  cat > docs/agents/WORKFLOW.md <<'EOD'
# Workflow, machine layer

Run   `--flag-one`  before `init.sh`.
See [the guide](../../store/x.md) for `exit-code-7` details.
A sentence about `kept-token` that will be reworded.
EOD
  cd "$ROOT"
  run_move "$R" main
  [ "$rc" -eq 0 ] || fail "R8: a clean move exited $rc: $(tr '\n' '|' < "$T/mout")"
  grep -q ' 0 vanished tokens, 0 dropped lines, 3 moved lines, 1 human docs examined (base ' "$T/mout" ||
    fail "R8: a clean move did not report 0 vanished, 0 dropped, 3 moved: $(tr '\n' '|' < "$T/mout")"
  pass "R8_move_clean_exit0"
}
R8_move_vanished_token_exit1() {
  mkrepo r8b; cd "$R"
  printf '# Workflow\n\nRun `init.sh` first.\nSee `exit-code-7` details.\nA sentence about `kept-token` stays.\n' > docs/WORKFLOW.md
  cd "$ROOT"
  run_move "$R" main
  [ "$rc" -eq 1 ] || fail "R8: a vanished token exited $rc, expected 1"
  [ "$(grep -c '^VANISHED-TOKEN' "$T/mout")" -eq 1 ] || fail "R8: expected exactly one VANISHED-TOKEN line: $(tr '\n' '|' < "$T/mout")"
  grep -qxF 'VANISHED-TOKEN | docs/WORKFLOW.md | --flag-one' "$T/mout" || fail "R8: the VANISHED-TOKEN line is not for --flag-one"
  # control: a token kept in a human doc is not vanished, one kept only under docs/agents/ is not either
  cd "$R"; printf '# Workflow\n\nRun `init.sh` first.\nA sentence about `kept-token` stays.\n' > docs/WORKFLOW.md
  printf '# W\n\n`--flag-one` and `exit-code-7`\n' > docs/agents/WORKFLOW.md; cd "$ROOT"
  run_move "$R" main
  [ "$rc" -eq 0 ] || fail "R8: a token kept under docs/agents/ was reported vanished: $(tr '\n' '|' < "$T/mout")"
  cd "$R"; printf '# Workflow\n\nRun `init.sh` first.\n`--flag-one` `exit-code-7` `kept-token`\n' > docs/WORKFLOW.md; rm docs/agents/WORKFLOW.md; cd "$ROOT"
  run_move "$R" main
  [ "$rc" -eq 0 ] || fail "R8: a token kept in the human doc itself was reported vanished: $(tr '\n' '|' < "$T/mout")"
  pass "R8_move_vanished_token_exit1"
}
R8_move_dropped_line_informational() {
  mkrepo r8c; cd "$R"
  printf '# Workflow\n\nRun `--flag-one` before `init.sh`.\nSee [the guide](../store/x.md) for `exit-code-7` details.\nThe `kept-token` was reworded for people.\n' > docs/WORKFLOW.md
  cd "$ROOT"
  run_move "$R" main
  [ "$rc" -eq 0 ] || fail "R8: dropped lines made the exit nonzero ($rc)"
  grep -q '^DROPPED-LINE | docs/WORKFLOW.md:5 | A sentence about `kept-token` that will be reworded.$' "$T/mout" ||
    fail "R8: the reworded line is not reported as DROPPED-LINE at base line 5: $(tr '\n' '|' < "$T/mout")"
  grep -q ' 0 vanished tokens, 1 dropped lines, 0 moved lines' "$T/mout" || fail "R8: wrong counts: $(tr '\n' '|' < "$T/mout")"
  pass "R8_move_dropped_line_informational"
}
R8_move_link_retarget_counts_as_moved() {
  mkrepo r8d; cd "$R"
  printf '# Workflow\n\nPlain.\n' > docs/WORKFLOW.md
  printf '# W\n\nRun `--flag-one` before `init.sh`.\nSee [the guide](../../elsewhere/y.md) for `exit-code-7` details.\nA sentence about `kept-token` that will be reworded.\n' > docs/agents/WORKFLOW.md
  cd "$ROOT"
  run_move "$R" main
  grep -q ' 0 dropped lines, 3 moved lines' "$T/mout" || fail "R8: a retargeted link line was not counted as moved: $(tr '\n' '|' < "$T/mout")"
  pass "R8_move_link_retarget_counts_as_moved"
}
R8_move_exit2_usage() {
  mkrepo r8e
  run_move "$R"; [ "$rc" -eq 2 ] || fail "R8: a missing base-ref exited $rc, expected 2"
  run_move "$R" --bogus main; [ "$rc" -eq 2 ] || fail "R8: an unknown flag exited $rc, expected 2"
  run_move "$R" main HEAD extra; [ "$rc" -eq 2 ] || fail "R8: a third argument exited $rc, expected 2"
  pass "R8_move_exit2_usage"
}
R8_move_exit3_not_a_repo() {
  rm -rf "$T/norepo"; mkdir -p "$T/norepo"
  run_move "$T/norepo" main
  [ "$rc" -eq 3 ] || fail "R8: outside a git repo exited $rc, expected 3"
  [ -s "$T/merr" ] || fail "R8: no reason on stderr outside a git repo"
  mkrepo r8f
  run_move "$R" no-such-ref
  [ "$rc" -eq 3 ] || fail "R8: an unresolvable ref exited $rc, expected 3"
  [ -s "$T/merr" ] || fail "R8: no reason on stderr for an unresolvable ref"
  pass "R8_move_exit3_not_a_repo"
}
R8_move_deleted_last_path() {
  mkrepo r8h; cd "$R"
  printf 'x\n' > README.md; printf 'z\n' > zzz.txt; git add -A; git commit -q -m more
  rm zzz.txt; cd "$ROOT"
  run_move "$R" HEAD
  [ "$rc" -eq 0 ] || fail "R8: a deleted last-sorted tracked path exited $rc, expected 0"
  pass "R8_move_deleted_last_path"
}
R8_summary_last_line() {
  mkrepo r8g; cd "$R"
  printf '# Workflow\n\nPlain.\n' > docs/WORKFLOW.md; cd "$ROOT"
  run_move "$R" main
  [ "$(grep -c '^docs-move-check: ' "$T/mout")" -eq 1 ] || fail "R8: expected exactly one summary line"
  tail -n 1 "$T/mout" | grep -qE '^docs-move-check: [0-9]+ vanished tokens, [0-9]+ dropped lines, [0-9]+ moved lines, [0-9]+ human docs examined \(base [0-9a-f]+\)$' ||
    fail "R8: the last stdout line is not the summary in the pinned grammar: $(tail -n 1 "$T/mout")"
  pass "R8_summary_last_line"
}


# ---------------------------------------------------------------- E39-F02 — INSTALL split
# Rows named F02_R<n>_<slug>; <n> is the E39-F02 spec's R-id. Rows that read a doc take a root
# so a mutant copy under $T can be scanned; none reads VERSION as a literal or diffs main.
INSTALL_H="docs/INSTALL.md"
INSTALL_A="docs/agents/INSTALL.md"

F02_R1_counterpart_announcement() {
  [ -f "$ROOT/$INSTALL_A" ] || fail "F02 R1: docs/agents/INSTALL.md does not exist"
  [ "$(sed -n '1p' "$ROOT/$INSTALL_A")" = "# Installing the harness into a project" ] ||
    fail "F02 R1: line 1 of docs/agents/INSTALL.md is not the base H1"
  _first="$(sed -n '2,$p' "$ROOT/$INSTALL_A" | grep -v '^[[:space:]]*$' | sed -n '1p')"
  [ "$_first" = '> For agents — exact contracts; the human guide is [docs/INSTALL.md](../INSTALL.md).' ] ||
    fail "F02 R1: the first non-empty line after the H1 is not the announcement (got: $_first)"
  pass "F02_R1_counterpart_announcement"
}
F02_R1_counterpart_headings_in_order() {
  _got="$(unfenced "$ROOT/$INSTALL_A" | grep '^#')"
  _expect='# Installing the harness into a project
## Prerequisites
## Install
### Shared skill units and legacy prompt migration
### pi
### Retiring Gemini
## Starting from nothing (new product)
## Bootstrap (first run)
### `/sdd-pr-loop` (opt-in, gated on `pr_loop.enabled`)
## Host detection — `--agents=host` (opt-in)
### Which markers are trusted
### Declaring the host yourself — `HARNESS_HOST_AGENT`
### What happens when the host is undetected
### The fresh-install default
### Seeing what it would do — `--print-agents`
### Changing the selection later
## OpenCode parallel-fix support (`/sdd-fix-parallel`)
## Harness feedback (`feedback:`) — on by default
## Worker roster (`workers.roster`) — opt-in, local-only
## The second question — `execution.builder.backend`
### Scripted installs — `--builder-backend=` / `HARNESS_BUILDER_BACKEND`
### Choosing `delegate` before wiring `delegate_cmd`
## The third question — `pr_loop.enabled`
### Scripted installs — `--pr-loop=`
### `HARNESS_PR_LOOP_ENABLED` is per-run, and is never persisted
### No install-time preflight
### Changing either answer later
## Upgrade
### Commit the upgrade — `init.sh` now checks that you did
### Staying current — the update check (E38-F01)
## Umbrella mode (cascade install)
### Promoting a single install to a coordinator
### Shared spec repository (`--shared-repo`)
### Body layout — `--thin` and `--standalone`
## Per-role model routing (`models:`) — opt-in
### `builder-heavy` — the escalation tier
### What each tier stamps
### pi model and thinking (E35-F03)
### Codex reasoning effort — `model_reasoning_effort` (E99-F161)
### Pinning an exact model — `models.pin.<front-end>.<tier>`
### Where the values land
### Supported OpenCode versions
### OpenCode model helper
## Self mode — `--self` (harness developers only)
### Optional Codex Builder/heavy model choices
## Config migration on upgrade (non-destructive)
## Layout & ownership
## Fallback: AI-driven adoption'
  [ "$_got" = "$_expect" ] || fail "F02 R1: the headings of docs/agents/INSTALL.md are not the 48 base headings in base order"
  pass "F02_R1_counterpart_headings_in_order"
}
F02_R1_counterpart_retargets() {
  _t="$(link_targets "$ROOT/$INSTALL_A")"
  printf '%s\n' "$_t" | grep -qE '^\./|^\.\./specs/|^\.\./README\.md' && fail "F02 R1: a relative link target was not retargeted from docs/agents/"
  printf '%s\n' "$_t" | grep -qxF 'README.md#observability-telemetry' || fail "F02 R1: the telemetry pointer does not target README.md#observability-telemetry"
  unfenced "$ROOT/$INSTALL_A" | folded | grep -qF 'see [`../README.md`](README.md#observability-telemetry) → Observability and `agents/orchestrator.md` → "## Telemetry".' ||
    fail "F02 R1: the telemetry sentence is not the pinned text"
  _bad="$(for _x in $(printf '%s\n' "$_t" | grep -vE '^(#|https?:|mailto:)' | sed 's/#.*//' | sort -u); do
            [ -e "$ROOT/docs/agents/$_x" ] || echo "$_x"; done)"
  [ -z "$_bad" ] || fail "F02 R1: counterpart link targets do not resolve from docs/agents/: $_bad"
  pass "F02_R1_counterpart_retargets"
}

# F02_R6 — each suite of the coupling table reads the counterpart. <root> lets a mutant mirror be scanned.
INSTALL_SUITES="agents_host escalation feedback_config feedback_report greenfield install installer_toggles opencode_compat pi_agents pi_front pi_integrity pi_preflight pr_loop promote reporting_rule sdd_fix_parallel init_drift_guard planner_topology"
suites_missing_counterpart() {
  for _s in $INSTALL_SUITES; do
    grep -qF 'docs/agents/INSTALL.md' "$1/tests/test_$_s.sh" || echo "tests/test_$_s.sh"
  done
}
F02_R6_suites_cite_counterpart() {
  _bad="$(suites_missing_counterpart "$ROOT")"
  [ -z "$_bad" ] || fail "F02 R6: these suites do not cite docs/agents/INSTALL.md: $_bad"
  rm -rf "$T/f6"; mkdir -p "$T/f6/tests"; cp "$ROOT"/tests/test_*.sh "$T/f6/tests/"
  sed 's#docs/agents/INSTALL\.md#docs/INSTALL.md#g' "$T/f6/tests/test_promote.sh" > "$T/f6/p.new" && mv "$T/f6/p.new" "$T/f6/tests/test_promote.sh"
  suites_missing_counterpart "$T/f6" | grep -qF 'tests/test_promote.sh' || fail "F02 R6: the check misses a suite still citing docs/INSTALL.md"
  pass "F02_R6_suites_cite_counterpart"
}

# F02_R10 — the registry entry, the budget it carries and the index row pairing the two paths.
F02_R10_registry_and_index() {
  printf '%s\n' "$HUMAN_DOCS" | tr ' ' '\n' | grep -qxF 'docs/INSTALL.md:300:yes' ||
    fail "F02 R10: HUMAN_DOCS lacks the entry docs/INSTALL.md:300:yes"
  index_rows "$AGENTS_README" | awk '$1 == "docs/INSTALL.md" && $2 == "docs/agents/INSTALL.md" { f = 1 } END { exit !f }' ||
    fail "F02 R10: ## Index has no row pairing docs/INSTALL.md with docs/agents/INSTALL.md"
  pass "F02_R10_registry_and_index"
}

# F02_R2 — the human INSTALL's shape. <file> lets a mutant copy under $T be checked.
HUMAN_INSTALL_HEADS='## Prerequisites
## Install
## Choose your front-ends
## Bootstrap (first run)
## Upgrade
## Umbrella (many repositories)
## Ownership
## Further reading'
HUMAN_INSTALL_ANCHORS='agents/INSTALL.md#pi
agents/INSTALL.md#retiring-gemini
agents/INSTALL.md#host-detection----agentshost-opt-in
agents/INSTALL.md#sdd-pr-loop-opt-in-gated-on-pr_loopenabled
agents/INSTALL.md#harness-feedback-feedback--on-by-default
agents/INSTALL.md#worker-roster-workersroster--opt-in-local-only
agents/INSTALL.md#per-role-model-routing-models--opt-in
agents/INSTALL.md#self-mode----self-harness-developers-only
agents/INSTALL.md#config-migration-on-upgrade-non-destructive
agents/INSTALL.md#layout--ownership'
# shape_problems <file> <## headings, one per line> <further-reading anchors, one per line> <counterpart basename>
shape_problems() {
  _f="$1"
  [ "$(nlines "$_f")" -le 300 ] || echo "exceeds 300 lines"
  sed -n '1p' "$_f" | grep -qE '^# ' || echo "line 1 is not a Markdown H1"
  sed -n '1,15p' "$_f" | grep -qF "](agents/$4)" || echo "no counterpart link within the first 15 lines"
  _h="$(unfenced "$_f" | grep '^## ')"
  _want="$2"
  [ "$_h" = "$_want" ] || echo "the ## headings are not the pinned ones in order"
  _fr="$(slice "$_f" "## Further reading")"
  while IFS= read -r _a; do
    printf '%s\n' "$_fr" | grep -qF "]($_a)" || echo "## Further reading does not link $_a"
  done <<EOA
$3
EOA
  link_targets "$_f" | while IFS= read -r _t; do
    case "$_t" in ""|\#*|http://*|https://*|mailto:*) continue ;; esac
    _p="${_t%%#*}"
    _r="$(cd "$(dirname "$_f")" && python3 -I -c 'import os, sys; print(os.path.relpath(os.path.normpath(os.path.join(os.getcwd(), sys.argv[1])), sys.argv[2]))' "$_p" "$DOCS_DIR" 2>/dev/null)"
    case "$_r" in ..|../*) echo "link $_t leaves docs/" ;; esac
    [ -e "$(dirname "$_f")/$_p" ] || echo "link $_t does not resolve"
  done
}
DOCS_DIR="$ROOT/docs"
F02_R2_human_shape() {
  [ -f "$ROOT/$INSTALL_H" ] || fail "F02 R2: docs/INSTALL.md does not exist"
  _bad="$(shape_problems "$ROOT/$INSTALL_H" "$HUMAN_INSTALL_HEADS" "$HUMAN_INSTALL_ANCHORS" INSTALL.md)"
  [ -z "$_bad" ] || fail "F02 R2: docs/INSTALL.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  # mutants on private copies: each must be reported
  rm -rf "$T/f2"; mkdir -p "$T/f2/docs"; DOCS_DIR="$T/f2/docs"
  sed 's/^## Ownership$/## What is yours/' "$ROOT/$INSTALL_H" > "$T/f2/docs/a.md"
  [ -n "$(shape_problems "$T/f2/docs/a.md" "$HUMAN_INSTALL_HEADS" "$HUMAN_INSTALL_ANCHORS" INSTALL.md)" ] || fail "F02 R2: the shape check misses a renamed ## heading"
  grep -vF '#worker-roster-workersroster--opt-in-local-only' "$ROOT/$INSTALL_H" > "$T/f2/docs/b.md"
  [ -n "$(shape_problems "$T/f2/docs/b.md" "$HUMAN_INSTALL_HEADS" "$HUMAN_INSTALL_ANCHORS" INSTALL.md)" ] || fail "F02 R2: the shape check misses a dropped further-reading anchor"
  { cat "$ROOT/$INSTALL_H"; printf '\n[x](../AGENTS.md)\n'; } > "$T/f2/docs/c.md"
  cp "$ROOT/AGENTS.md" "$T/f2/AGENTS.md"
  shape_problems "$T/f2/docs/c.md" "$HUMAN_INSTALL_HEADS" "$HUMAN_INSTALL_ANCHORS" INSTALL.md | grep -qF 'leaves docs/' || fail "F02 R2: the shape check misses a link that leaves docs/"
  { printf '# Installing\n'; for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do echo; done; sed -n '2,$p' "$ROOT/$INSTALL_H" | grep -vF '](agents/INSTALL.md)'; printf '\n[agents](agents/INSTALL.md)\n'; } > "$T/f2/docs/d.md"
  shape_problems "$T/f2/docs/d.md" "$HUMAN_INSTALL_HEADS" "$HUMAN_INSTALL_ANCHORS" INSTALL.md | grep -qF 'first 15 lines' || fail "F02 R2: the shape check misses a counterpart link past line 15"
  DOCS_DIR="$ROOT/docs"
  pass "F02_R2_human_shape"
}
# section_diagram <doc> <heading> — the mermaid text of one section, behind a @@COUNT line.
section_diagram() {
  _s="$(slice "$1" "$2")"
  _n="$(printf '%s\n' "$_s" | grep -cE '^ {0,3}(```|~~~)[ 	]*mermaid[ 	]*$' || true)"
  echo "@@COUNT $_n"
  printf '%s\n' "$_s" | mermaid_blocks
}
# diagram_problems <doc> <heading> <tokens, one per line> <prose tokens, one per line> [<type>, default flowchart]
diagram_problems() {
  _d="$(section_diagram "$1" "$2")"
  [ "$(printf '%s\n' "$_d" | sed -n '1p')" = "@@COUNT 1" ] || echo "$2 does not hold exactly one mermaid block"
  _ty="${5:-flowchart}"
  printf '%s\n' "$_d" | sed -n '3p' | sed 's/^[[:space:]]*//' | grep -qE "^$_ty( |\$)" || echo "the $2 diagram is not a $_ty"
  while IFS= read -r _w; do
    [ -n "$_w" ] || continue
    printf '%s\n' "$_d" | grep -qF -- "$_w" || echo "the $2 diagram does not name '$_w'"
  done <<EOT
$3
EOT
  _p="$(slice "$1" "$2" | awk "$FENCE_AWK"'fence_delim($0) { next } !fence' | folded)"
  while IFS= read -r _w; do
    [ -n "$_w" ] || continue
    printf '%s' "$_p" | grep -qF -- "$_w" || echo "the $2 prose does not carry '$_w'"
  done <<EOT
$4
EOT
}
INSTALL_DIAGRAM_TOKENS='harness-install.sh
.harness/
AGENTS.md
--umbrella
umbrella.manifest.yaml
--thin
coordinator
child'
F02_R3_install_diagram() {
  _bad="$(diagram_problems "$ROOT/$INSTALL_H" "## Install" "$INSTALL_DIAGRAM_TOKENS" '--agents=
--builder-backend=
--pr-loop=')"
  [ -z "$_bad" ] || fail "F02 R3: $(printf '%s' "$_bad" | tr '\n' ';')"
  [ "$(section_diagram "$ROOT/$INSTALL_H" "## Install" | grep -c 'subgraph ')" -eq 2 ] || fail "F02 R3: the Install diagram does not hold exactly two subgraphs"
  # mutants on private copies
  _m() { rm -rf "$T/f3"; mkdir -p "$T/f3"; sed "$1" "$ROOT/$INSTALL_H" > "$T/f3/m.md"
         cmp -s "$ROOT/$INSTALL_H" "$T/f3/m.md" && fail "F02 R3: setup: the mutant '$1' did not apply"
         _bm="$(diagram_problems "$T/f3/m.md" "## Install" "$INSTALL_DIAGRAM_TOKENS" '--agents=
--builder-backend=
--pr-loop=')"
         [ -n "$_bm" ] || [ "$(section_diagram "$T/f3/m.md" "## Install" | grep -c 'subgraph ')" -ne 2 ] || fail "F02 R3: the diagram check misses the mutant '$1'"; }
  _m '/--thin, only when you pass it/d'
  _m 's/^flowchart TB$/graph TB/;t'
  _m 's/`--pr-loop=`/the third flag/'
  _m '/subgraph many/d'
  pass "F02_R3_install_diagram"
}
UPGRADE_DIAGRAM_TOKENS='init.sh
Install now? [y/N]
Proceed with the upgrade? [y/N]
upgrade-backup
harness-install.sh
preserved
commit
exit 2
exit 3
exit 4'
UPGRADE_PROSE_TOKENS='git pull
./harness-install.sh
update.check: false
HARNESS_SKIP_UPDATE_CHECK=1
update.remote'
F02_R4_upgrade_diagram() {
  _bad="$(diagram_problems "$ROOT/$INSTALL_H" "## Upgrade" "$UPGRADE_DIAGRAM_TOKENS" "$UPGRADE_PROSE_TOKENS")"
  [ -z "$_bad" ] || fail "F02 R4: $(printf '%s' "$_bad" | tr '\n' ';')"
  _m() { rm -rf "$T/f4"; mkdir -p "$T/f4"; sed "$1" "$ROOT/$INSTALL_H" > "$T/f4/m.md"
         cmp -s "$ROOT/$INSTALL_H" "$T/f4/m.md" && fail "F02 R4: setup: the mutant '$1' did not apply"
         [ -n "$(diagram_problems "$T/f4/m.md" "## Upgrade" "$UPGRADE_DIAGRAM_TOKENS" "$UPGRADE_PROSE_TOKENS")" ] || fail "F02 R4: the diagram check misses the mutant '$1'"; }
  _m '/exit 4/d'
  _m 's/Proceed with the upgrade? \[y\/N\]/Proceed? [y\/N]/'
  _m 's/update\.remote/update.fork/g'
  # a second mermaid block in the section
  rm -rf "$T/f4"; mkdir -p "$T/f4"
  awk '/^## Upgrade$/ { print; print ""; print "```mermaid"; print "flowchart LR"; print "  a --> b"; print "```"; next } { print }' "$ROOT/$INSTALL_H" > "$T/f4/m.md"
  [ -n "$(diagram_problems "$T/f4/m.md" "## Upgrade" "$UPGRADE_DIAGRAM_TOKENS" "$UPGRADE_PROSE_TOKENS")" ] || fail "F02 R4: the diagram check misses a second mermaid block"
  pass "F02_R4_upgrade_diagram"
}

# F02_R5 — the human sentences are true (two-token pins on the doc folded outside fences) and the
# known over-claims are absent. accuracy_problems/over_claims take a file so mutants are checked.
accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin S1 'never runs .git init. for you'
  _pin S2 'prints that one line and changes nothing'
  _pin S3 'until you answer .y. twice'
  _pin S4 'product\.md. you never edited, which is refreshed'
  _pin S5a 'fails until the upgrade is committed'
  _pin S5b 'warns and goes on'
  _pin S6a 'immediate subdirectories that are git repositories'
  _pin S6b 'only when you pass it'
  _pin S7 'keep the current value when you press Enter'
}
over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'uninstall' 'upgrades itself' 'upgrades automatically' 'automatically upgrade' \
            'everything is preserved' 'nothing is overwritten' 'the installer runs git init' 'E00-F01' 'cannot prove it wrote'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F02_R5_accuracy_sentences() {
  _bad="$(accuracy_problems "$ROOT/$INSTALL_H")"
  [ -z "$_bad" ] || fail "F02 R5: docs/INSTALL.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f5"; mkdir -p "$T/f5"
  _m() { sed "$2" "$ROOT/$INSTALL_H" > "$T/f5/m.md"
         cmp -s "$ROOT/$INSTALL_H" "$T/f5/m.md" && fail "F02 R5: setup: the mutant for $1 did not apply"
         accuracy_problems "$T/f5/m.md" | grep -qF "$1 missing" || fail "F02 R5: the pin $1 survives its mutant"; }
  _m S1 's/never runs `git init` for you/runs `git init` for you/'
  _m S2 's/prints that one line and changes nothing/prints that one line/'
  _m S3 's/until you answer `y` twice/until you answer `y`/'
  _m S4 's/, which is refreshed to$/ is refreshed to/;s/^the new stub\.$/the new stub./'
  _m S5b 's/warns and goes on/warns/'
  _m S6b 's/only when you pass it/when asked/'
  _m S7 's/keep the current value when you press Enter/keep the default/'
  pass "F02_R5_accuracy_sentences"
}
F02_R5_no_over_claims() {
  _bad="$(over_claims "$ROOT/$INSTALL_H")"
  [ -z "$_bad" ] || fail "F02 R5: docs/INSTALL.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  names_uninstall() { grep -qiF 'uninstall' "$1"; }
  ! names_uninstall "$ROOT/docs/README.md" || fail "F02 R5: docs/README.md still claims an uninstall"
  rm -rf "$T/f5b"; mkdir -p "$T/f5b"
  for _m in 'The harness upgrades itself.' 'UNINSTALL' 'It upgrades automatically.' 'Then automatically upgrade.' \
            'everything is preserved' 'nothing is overwritten' 'the installer runs git init' '(E00-F01)' 'the installer cannot prove it wrote are kept'; do
    { cat "$ROOT/$INSTALL_H"; printf '\n%s\n' "$_m"; } > "$T/f5b/m.md"
    [ -n "$(over_claims "$T/f5b/m.md")" ] || fail "F02 R5: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$INSTALL_H"; printf '\n```text\nThe harness upgrades itself. uninstall E00-F01\n```\n'; } > "$T/f5b/m.md"
  [ -z "$(over_claims "$T/f5b/m.md")" ] || fail "F02 R5: the over-claim check flags text inside a fence"
  sed 's/^\(.*Install the harness into a project, choose front-ends, upgrade\)\.\(.*\)$/\1, uninstall.\2/' "$ROOT/docs/README.md" > "$T/f5b/readme.md"
  names_uninstall "$T/f5b/readme.md" || fail "F02 R5: the docs/README.md uninstall check misses a restored 'uninstall'"
  pass "F02_R5_no_over_claims"
}

# F02_R7 — the installer, init.sh and the seed config cite the counterpart; the title pointer in
# WORKFLOW.md names it. <root> lets a mutant mirror be scanned.
stale_citations() {
  for _f in harness-install.sh init.sh harness.config.yaml; do
    grep -qF 'docs/INSTALL.md' "$1/$_f" && echo "$_f still cites docs/INSTALL.md"
  done
  grep -F 'Per-role model routing' "$1/harness-install.sh" | grep -qF 'docs/agents/INSTALL.md' ||
    echo "harness-install.sh: the § Per-role model routing pointer does not name docs/agents/INSTALL.md"
  grep -qF 'docs/agents/INSTALL.md' "$1/docs/agents/WORKFLOW.md" || echo "docs/agents/WORKFLOW.md does not name docs/agents/INSTALL.md"
  return 0
}
F02_R7_no_stale_citations() {
  _bad="$(stale_citations "$ROOT")"
  [ -z "$_bad" ] || fail "F02 R7: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f7"; mkdir -p "$T/f7/docs/agents"; cp "$ROOT/harness-install.sh" "$ROOT/init.sh" "$ROOT/harness.config.yaml" "$T/f7/"; cp "$ROOT/docs/agents/WORKFLOW.md" "$T/f7/docs/agents/"
  sed 's#docs/agents/INSTALL\.md#docs/INSTALL.md#g' "$T/f7/init.sh" > "$T/f7/i.new" && mv "$T/f7/i.new" "$T/f7/init.sh"
  stale_citations "$T/f7" | grep -qF 'init.sh still cites' || fail "F02 R7: the check misses a reverted init.sh citation"
  sed 's#docs/agents/INSTALL\.md#docs/INSTALL.md#g' "$T/f7/docs/agents/WORKFLOW.md" > "$T/f7/w.new" && mv "$T/f7/w.new" "$T/f7/docs/agents/WORKFLOW.md"
  stale_citations "$T/f7" | grep -qF 'WORKFLOW.md does not name' || fail "F02 R7: the check misses a reverted WORKFLOW.md title pointer"
  pass "F02_R7_no_stale_citations"
}

# F02_R8 — anchors resolve. anchor_problems <root> prints "<file> -> <target>" for every relative
# <path>.md#<fragment> / #<fragment> link (inline or reference definition, outside fences) under
# README.md and docs/**/*.md whose fragment is not the GitHub slug of a heading of the target.
anchor_problems() {
  { echo "$1/README.md"; find "$1/docs" -name '*.md' | sort; } > "$T/anchor.files"
  : > "$T/anchor.links"; : > "$T/anchor.heads"
  while IFS= read -r _f; do
    [ -f "$_f" ] || continue
    link_targets "$_f" | while IFS= read -r _t; do
      case "$_t" in *"#"*) ;; *) continue ;; esac
      case "$_t" in http://*|https://*|mailto:*) continue ;; esac
      printf '%s\t%s\n' "$_f" "$_t"
    done >> "$T/anchor.links"
    unfenced "$_f" | grep -E '^#{1,6} ' | while IFS= read -r _h; do printf '%s\t%s\n' "$_f" "$_h"; done >> "$T/anchor.heads" || true
  done < "$T/anchor.files"
  # a target outside the scan set (an agents/*.md role prompt) still needs its headings indexed
  python3 -I -c '
import os, sys
seen = set()
for line in open(sys.argv[1], encoding="utf-8"):
    f, t = line.rstrip("\n").split("\t", 1)
    path = t.split("#", 1)[0]
    if path:
        seen.add(os.path.normpath(os.path.join(os.path.dirname(f), path)))
for p in sorted(seen):
    if os.path.isfile(p): print(p)' "$T/anchor.links" | while IFS= read -r _g; do
    grep -qxF "$_g" "$T/anchor.files" && continue
    unfenced "$_g" | grep -E '^#{1,6} ' | while IFS= read -r _h; do printf '%s\t%s\n' "$_g" "$_h"; done >> "$T/anchor.heads" || true
  done
  python3 -I - "$1" "$T/anchor.links" "$T/anchor.heads" <<'PY'
import os, re, sys
root, links, heads = sys.argv[1:4]
def slug(h):
    h = re.sub(r'^#+\s*', '', h).strip().lower()
    return re.sub(r'[^a-z0-9 _-]', '', h).replace(' ', '-')
slugs = {}
for line in open(heads, encoding='utf-8'):
    f, h = line.rstrip('\n').split('\t', 1)
    slugs.setdefault(os.path.normpath(f), set()).add(slug(h))
for line in open(links, encoding='utf-8'):
    f, t = line.rstrip('\n').split('\t', 1)
    path, frag = t.split('#', 1)
    tgt = os.path.normpath(os.path.join(os.path.dirname(f), path)) if path else os.path.normpath(f)
    if not os.path.isfile(tgt):
        continue
    if frag not in slugs.get(tgt, set()):
        print(os.path.relpath(f, root) + ' -> ' + t)
PY
}
F02_R8_anchors_resolve() {
  _bad="$(anchor_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F02 R8: unresolved anchors: $(printf '%s' "$_bad" | tr '\n' ';')"
  mirror m8; printf '\n[x](docs/INSTALL.md#no-such)\n' >> "$T/m8/README.md"
  anchor_problems "$T/m8" | grep -qxF 'README.md -> docs/INSTALL.md#no-such' || fail "F02 R8: the anchor check misses a stale fragment in README.md"
  mirror m8; printf '\n[x](INSTALL.md#nope)\n' >> "$T/m8/docs/README.md"
  anchor_problems "$T/m8" | grep -qxF 'docs/README.md -> INSTALL.md#nope' || fail "F02 R8: the anchor check misses a stale fragment in docs/README.md"
  mirror m8; printf '\n[x](#nowhere)\n' >> "$T/m8/docs/agents/README.md"
  anchor_problems "$T/m8" | grep -qxF 'docs/agents/README.md -> #nowhere' || fail "F02 R8: the anchor check misses a stale fragment in docs/agents/README.md"
  mirror m8; printf '\n[x][r]\n\n[r]: INSTALL.md#nope-ref\n' >> "$T/m8/docs/README.md"
  anchor_problems "$T/m8" | grep -qxF 'docs/README.md -> INSTALL.md#nope-ref' || fail "F02 R8: the anchor check misses a stale reference-style definition"
  mirror m8; printf '\n[x](INSTALL.md#bootstrap-first-run) [y](agents/INSTALL.md#layout--ownership)\n\n```md\n[z](INSTALL.md#fenced-nope)\n```\n' >> "$T/m8/docs/README.md"
  [ -z "$(anchor_problems "$T/m8")" ] || fail "F02 R8: the anchor check flags a valid link, the & slug rule or a fenced link: $(anchor_problems "$T/m8")"
  pass "F02_R8_anchors_resolve"
}

# F02_R11 — release: a CHANGELOG heading equals the runtime VERSION, and the section naming E39-F02,
# docs/agents/INSTALL.md and docs/INSTALL.md sits one MINOR (patch 0) above the section below it.
# changelog_problem <file> <feature-id> <paths...> — the newest section naming the feature id and every path is one MINOR (patch 0)
# above the section directly below it. Serves the slice 2, 3 and 4 release rows.
changelog_problem() {
  _cf="$1"; _cid="$2"; shift 2; _cpaths="$*"
  _v="$(awk -v id="$_cid" -v paths="$_cpaths" '
    function flush(   n, a, i, ok) {
      ok = (sec != "" && index(body, id) > 0)
      n = split(paths, a, " ")
      for (i = 1; ok && i <= n; i++) if (index(body, a[i]) == 0) ok = 0
      if (ok && f == "") f = sec
      else if (f != "" && o == "" && sec != "") o = sec
    }
    /^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { flush(); v = $2; gsub(/[][]/, "", v); sec = v; body = ""; next }
    { body = body "\n" $0 }
    END { flush(); print f; print o }' "$_cf")"
  _f="$(printf '%s\n' "$_v" | sed -n '1p')"; _o="$(printf '%s\n' "$_v" | sed -n '2p')"
  [ -n "$_f" ] || { echo "no section names $_cid and: $_cpaths"; return 0; }
  [ -n "$_o" ] || { echo "the section $_f has no older section below it"; return 0; }
  IFS=. read -r _fa _fb _fc <<EOV
$_f
EOV
  IFS=. read -r _oa _ob _oc <<EOV
$_o
EOV
  [ "$_fa" -eq "$_oa" ] && [ "$_fb" -eq $((_ob + 1)) ] && [ "$_fc" -eq 0 ] || echo "$_f is not one MINOR above $_o with patch 0"
  return 0
}
F02_R11_version_and_changelog() {
  _cur="$(cat "$ROOT/VERSION")"
  grep -qF "## [$_cur]" "$ROOT/CHANGELOG.md" || fail "F02 R11: CHANGELOG has no '## [$_cur]' section for the runtime VERSION"
  _p="$(changelog_problem "$ROOT/CHANGELOG.md" E39-F02 docs/agents/INSTALL.md docs/INSTALL.md)"
  [ -z "$_p" ] || fail "F02 R11: $_p"
  sed 's#docs/agents/INSTALL\.md#docs/agents/GONE.md#g' "$ROOT/CHANGELOG.md" > "$T/f11a.md"
  [ -n "$(changelog_problem "$T/f11a.md" E39-F02 docs/agents/INSTALL.md docs/INSTALL.md)" ] || fail "F02 R11: the changelog check misses a section without docs/agents/INSTALL.md"
  _fv="$(awk '/^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { v = $2; gsub(/[][]/, "", v); sec = v } /E39-F02/ { print sec; exit }' "$ROOT/CHANGELOG.md")"
  [ -n "$_fv" ] || fail "F02 R11: no CHANGELOG section names E39-F02"
  sed "s/^## \[$_fv\]/## [${_fv%.*}.1]/" "$ROOT/CHANGELOG.md" > "$T/f11b.md"
  cmp -s "$ROOT/CHANGELOG.md" "$T/f11b.md" && fail "F02 R11: setup: the PATCH mutant did not apply"
  [ -n "$(changelog_problem "$T/f11b.md" E39-F02 docs/agents/INSTALL.md docs/INSTALL.md)" ] || fail "F02 R11: the changelog check misses a PATCH-step E39-F02 section"
  pass "F02_R11_version_and_changelog"
}


# ---------------------------------------------------------------- E39-F03 — WORKFLOW split
# Rows named F03_R<n>_<slug>; <n> is the E39-F03 spec's R-id. Rows that read a doc take a root or a
# file so a mutant copy under $T can be scanned; none reads VERSION as a literal or diffs main.
WF_H="docs/WORKFLOW.md"
WF_A="docs/agents/WORKFLOW.md"

F03_R1_counterpart_announcement() {
  [ -f "$ROOT/$WF_A" ] || fail "F03 R1: docs/agents/WORKFLOW.md does not exist"
  [ "$(sed -n '1p' "$ROOT/$WF_A")" = "# The Workflow" ] ||
    fail "F03 R1: line 1 of docs/agents/WORKFLOW.md is not the base H1"
  _first="$(sed -n '2,$p' "$ROOT/$WF_A" | grep -v '^[[:space:]]*$' | sed -n '1p')"
  [ "$_first" = '> For agents — exact contracts; the human guide is [docs/WORKFLOW.md](../WORKFLOW.md).' ] ||
    fail "F03 R1: the first non-empty line after the H1 is not the announcement (got: $_first)"
  pass "F03_R1_counterpart_announcement"
}
F03_R1_counterpart_headings_in_order() {
  _got="$(unfenced "$ROOT/$WF_A" | grep '^#')"
  _expect='# The Workflow
## Host invocation and clean role contexts
## Intake — the step before `pending` (`/sdd-new`)
### Deterministic selection with a portable fallback
## Whole-project inception (`/sdd-plan`)
## Per-epic drill-down (`/sdd-drill`)
## Change-size discipline (`change_size:`)
### The pre-PR check (`tools/change-size.sh`)
### The test-drift check (`tools/test-drift-check.sh`)
## Observable slices and the walking skeleton (ADR-0008)
## Architecture-aligned specs (the Architect cites ADRs)
## Stage and NFRs (ADR-0009)
## Doc-critic checkpoints
## Drift check on epic rollup
## Living-doc drift report (E37-F03)
## Epic lifecycle
## State machine
## Ownership & scoped selection (`owner` + `/sdd-next --mine`)
## Running in waves and across machines
### Fanning out a wave (`/sdd-next --wave`)
## Test load on one machine (`tools/test-gate.py`)
## Diagnosing blocked selection
## Parking a feature (`parked`)
### Blocked on the owner (`parked.gate: "owner"`)
### `done` needs a landing record (`landed`)
## The human-in-the-loop gate
## Selective SDD (the `sdd` flag)
### Lightweight fix lane (`/sdd-fix`)
### Bounded parallel fix lane (`/sdd-fix-parallel`)
## The PR review loop (`/sdd-pr-loop`)
## Between approval and merge — `awaiting-merge` (E99-F130)
## Stacked-PR lane — DEPRECATED (E21-F07)
## Reporting harness defects (`/sdd-report`)
### Filing discipline
## Source-only feedback triage
## Context hygiene
## One run, end to end (example)
### Which Builder runs — deterministic escalation'
  [ "$_got" = "$_expect" ] || fail "F03 R1: the headings of docs/agents/WORKFLOW.md are not the 38 base headings in base order"
  pass "F03_R1_counterpart_headings_in_order"
}
F03_R1_counterpart_retargets() {
  _t="$(link_targets "$ROOT/$WF_A")"
  printf '%s\n' "$_t" | grep -qE '^\.\./agents/|^\.\./store/|^\.\./specs/|^agents/' && fail "F03 R1: a relative link target was not retargeted from docs/agents/"
  printf '%s\n' "$_t" | grep -qxF '../INSTALL.md' || fail "F03 R1: the INSTALL.md target is not ../INSTALL.md"
  printf '%s\n' "$_t" | grep -qxF 'INSTALL.md#sdd-pr-loop-opt-in-gated-on-pr_loopenabled' || fail "F03 R1: the pr-loop opt-in target is not INSTALL.md#sdd-pr-loop-opt-in-gated-on-pr_loopenabled"
  _bad="$(for _x in $(printf '%s\n' "$_t" | grep -vE '^(#|https?:|mailto:)' | sed 's/#.*//' | sort -u); do
            [ -e "$ROOT/docs/agents/$_x" ] || echo "$_x"; done)"
  [ -z "$_bad" ] || fail "F03 R1: counterpart link targets do not resolve from docs/agents/: $_bad"
  pass "F03_R1_counterpart_retargets"
}

# F03_R6 — each of the 31 suites of the coupling table reads the counterpart; the three marker suites
# and tests/lib/umbrella/thin.sh keep the human path. <root> lets a mutant mirror be scanned.
WF_SUITES="adr_citation antigravity_front architect_adr change_size dependency_diagnostics doc_critic drift_check drift_report epic_lifecycle escalation feedback_triage inception install landed_evidence observable_slices ownership pi_agents pi_front plan_cite pr_loop readiness_check reviewer sdd_drill sdd_fix sdd_fix_parallel sdd_next_wave sdd_plan stage_nfrs tasks_pairs test_drift_check waves"
WF_MARKERS="tests/test_umbrella_05_conversion.sh tests/test_umbrella_07_symlink_compare.sh tests/test_umbrella_11_rollback.sh tests/lib/umbrella/thin.sh"
wf_suite_problems() {
  for _s in $WF_SUITES; do
    _f="$1/tests/test_$_s.sh"
    grep -qF 'docs/agents/WORKFLOW.md' "$_f" || echo "tests/test_$_s.sh does not cite docs/agents/WORKFLOW.md"
    if [ "$_s" = install ]; then
      # the one line that names the human doc is the installed-contract loop (R9)
      _l="$(grep -F 'docs/WORKFLOW.md' "$_f" | grep -v 'for _f in' | grep -vF 'docs/agents/WORKFLOW.md' | grep -c . || true)"
      [ "$_l" -eq 0 ] || echo "tests/test_install.sh still cites docs/WORKFLOW.md outside the for _f in loop"
    else
      sed 's#docs/agents/WORKFLOW\.md##g' "$_f" | grep -qF 'docs/WORKFLOW.md' && echo "tests/test_$_s.sh still cites docs/WORKFLOW.md"
    fi
  done
  for _m in $WF_MARKERS; do
    grep -qF 'docs/WORKFLOW.md' "$1/$_m" || echo "$_m lost its docs/WORKFLOW.md marker"
  done
  return 0
}
F03_R6_suites_cite_counterpart() {
  _bad="$(wf_suite_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F03 R6: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f36"; mkdir -p "$T/f36/tests/lib/umbrella"; cp "$ROOT"/tests/test_*.sh "$T/f36/tests/"; cp "$ROOT/tests/lib/umbrella/thin.sh" "$T/f36/tests/lib/umbrella/"; }
  _w; sed 's#docs/agents/WORKFLOW\.md#docs/WORKFLOW.md#g' "$T/f36/tests/test_waves.sh" > "$T/f36/n" && mv "$T/f36/n" "$T/f36/tests/test_waves.sh"
  wf_suite_problems "$T/f36" | grep -qF 'tests/test_waves.sh' || fail "F03 R6: the check misses a suite reverted to docs/WORKFLOW.md"
  _w; sed 's#docs/WORKFLOW\.md#docs/agents/WORKFLOW.md#g' "$T/f36/tests/test_umbrella_11_rollback.sh" > "$T/f36/n" && mv "$T/f36/n" "$T/f36/tests/test_umbrella_11_rollback.sh"
  wf_suite_problems "$T/f36" | grep -qF 'test_umbrella_11_rollback.sh lost' || fail "F03 R6: the marker control misses a re-pointed marker suite"
  _w; sed 's#docs/WORKFLOW\.md#docs/agents/WORKFLOW.md#g' "$T/f36/tests/lib/umbrella/thin.sh" > "$T/f36/n" && mv "$T/f36/n" "$T/f36/tests/lib/umbrella/thin.sh"
  wf_suite_problems "$T/f36" | grep -qF 'thin.sh lost' || fail "F03 R6: the marker control misses a re-pointed thin.sh"
  _w; printf '# see docs/WORKFLOW.md\n' >> "$T/f36/tests/test_install.sh"
  wf_suite_problems "$T/f36" | grep -qF 'test_install.sh still cites' || fail "F03 R6: the check misses a stray docs/WORKFLOW.md in test_install.sh"
  pass "F03_R6_suites_cite_counterpart"
}

# F03_R9 — the registry entry, the budget it carries and the index row pairing the two paths.
F03_R9_registry_and_index() {
  printf '%s\n' "$HUMAN_DOCS" | tr ' ' '\n' | grep -qxF 'docs/WORKFLOW.md:300:yes' ||
    fail "F03 R9: HUMAN_DOCS lacks the entry docs/WORKFLOW.md:300:yes docs/UMBRELLA.md:250:yes docs/CONFIG-LAYERING.md:100:yes"
  index_rows "$AGENTS_README" | awk '$1 == "docs/WORKFLOW.md" && $2 == "docs/agents/WORKFLOW.md" { f = 1 } END { exit !f }' ||
    fail "F03 R9: ## Index has no row pairing docs/WORKFLOW.md with docs/agents/WORKFLOW.md"
  pass "F03_R9_registry_and_index"
}

# F03_R2 — the human WORKFLOW's shape (the generalised shape_problems). <file> lets a mutant copy be checked.
HUMAN_WF_HEADS='## From idea to task
## The feature state machine
## The human gate
## Build and review
## The PR review loop
## When work stops
## Further reading'
HUMAN_WF_ANCHORS='agents/WORKFLOW.md#intake--the-step-before-pending-sdd-new
agents/WORKFLOW.md#epic-lifecycle
agents/WORKFLOW.md#state-machine
agents/WORKFLOW.md#the-human-in-the-loop-gate
agents/WORKFLOW.md#selective-sdd-the-sdd-flag
agents/WORKFLOW.md#which-builder-runs--deterministic-escalation
agents/WORKFLOW.md#the-pr-review-loop-sdd-pr-loop
agents/WORKFLOW.md#parking-a-feature-parked
agents/WORKFLOW.md#diagnosing-blocked-selection
agents/WORKFLOW.md#running-in-waves-and-across-machines'
F03_R2_human_shape() {
  [ -f "$ROOT/$WF_H" ] || fail "F03 R2: docs/WORKFLOW.md does not exist"
  _bad="$(shape_problems "$ROOT/$WF_H" "$HUMAN_WF_HEADS" "$HUMAN_WF_ANCHORS" WORKFLOW.md)"
  [ -z "$_bad" ] || fail "F03 R2: docs/WORKFLOW.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f32"; mkdir -p "$T/f32/docs"; DOCS_DIR="$T/f32/docs"
  _sp() { shape_problems "$1" "$HUMAN_WF_HEADS" "$HUMAN_WF_ANCHORS" WORKFLOW.md; }
  sed 's/^## When work stops$/## Blocked/' "$ROOT/$WF_H" > "$T/f32/docs/a.md"
  cmp -s "$ROOT/$WF_H" "$T/f32/docs/a.md" && fail "F03 R2: setup: the renamed-heading mutant did not apply"
  [ -n "$(_sp "$T/f32/docs/a.md")" ] || fail "F03 R2: the shape check misses a renamed ## heading"
  grep -vF '#parking-a-feature-parked' "$ROOT/$WF_H" > "$T/f32/docs/b.md"
  [ -n "$(_sp "$T/f32/docs/b.md")" ] || fail "F03 R2: the shape check misses a dropped further-reading anchor"
  { cat "$ROOT/$WF_H"; printf '\n[x](../AGENTS.md)\n'; } > "$T/f32/docs/c.md"
  cp "$ROOT/AGENTS.md" "$T/f32/AGENTS.md"
  _sp "$T/f32/docs/c.md" | grep -qF 'leaves docs/' || fail "F03 R2: the shape check misses a link that leaves docs/"
  { sed -n '1p' "$ROOT/$WF_H"; for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do echo; done; sed -n '2,$p' "$ROOT/$WF_H" | grep -vF '](agents/WORKFLOW.md)'; printf '\n[agents](agents/WORKFLOW.md)\n'; } > "$T/f32/docs/d.md"
  _sp "$T/f32/docs/d.md" | grep -qF 'first 15 lines' || fail "F03 R2: the shape check misses a counterpart link past line 15"
  DOCS_DIR="$ROOT/docs"
  pass "F03_R2_human_shape"
}

# F03_R3 — the feature state machine diagram. wf_state_problems <doc> adds the done-edge rules.
WF_STATE_TOKENS='pending
spec-ready
in-progress
in-review
done
autonomous
rejects
builder-heavy
approves
merges'
WF_STATE_PROSE='sdd: true
sdd: false
--gated'
wf_state_problems() {
  diagram_problems "$1" "## The feature state machine" "$WF_STATE_TOKENS" "$WF_STATE_PROSE" stateDiagram-v2
  _d="$(section_diagram "$1" "## The feature state machine")"
  [ "$(printf '%s\n' "$_d" | grep -c -- '--> done')" -eq 1 ] || echo "the state diagram does not hold exactly one '--> done' line"
  printf '%s\n' "$_d" | grep -- '--> done' | grep -qF 'merge' || echo "the '--> done' line does not name the merge"
  printf '%s\n' "$_d" | grep -qF 'done: Reviewer approves' && echo "the state diagram says done: Reviewer approves"
  return 0
}
F03_R3_state_diagram() {
  _bad="$(wf_state_problems "$ROOT/$WF_H")"
  [ -z "$_bad" ] || fail "F03 R3: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f33"; mkdir -p "$T/f33"
  _m() { sed "$2" "$ROOT/$WF_H" > "$T/f33/m.md"
         cmp -s "$ROOT/$WF_H" "$T/f33/m.md" && fail "F03 R3: setup: the mutant $1 did not apply"
         [ -n "$(wf_state_problems "$T/f33/m.md")" ] || fail "F03 R3: the state-diagram check misses the mutant $1"; }
  _m done-edge 's/in_review --> done: the PR merges — set-status done with the merge commit as evidence/in_review --> done: the Reviewer approves/'
  _m type 's/^stateDiagram-v2$/flowchart TB/'
  _m heavy 's/, builder-heavy after after_rejections rejections//'
  _m gated 's/--gated/the gated flag/g'
  _m sddfalse 's/`sdd: false`/the no-spec flag/g'
  # a second line targeting done, and the pinned old label
  awk '/^    done --> \[\*\]$/ { print "    in_progress --> done: skip"; } { print }' "$ROOT/$WF_H" > "$T/f33/m.md"
  [ -n "$(wf_state_problems "$T/f33/m.md")" ] || fail "F03 R3: the state-diagram check misses a second '--> done' line"
  awk '/^    done --> \[\*\]$/ { print "    note right of done: done: Reviewer approves and merges"; } { print }' "$ROOT/$WF_H" > "$T/f33/m.md"
  wf_state_problems "$T/f33/m.md" | grep -qF 'done: Reviewer approves' || fail "F03 R3: the state-diagram check misses the old 'done: Reviewer approves' label"
  pass "F03_R3_state_diagram"
}

# F03_R4 — the PR review loop diagram.
WF_LOOP_TOKENS='@codex review
wait-for-codex.sh
P0
nit
blocking_severities
pr-fixer
max_rounds
needs-human
non-Codex
required CI
auto_merge
merge_strategy'
WF_LOOP_PROSE='/sdd-pr-loop
pr_loop.enabled
max_rounds
needs-human'
F03_R4_pr_loop_diagram() {
  _bad="$(diagram_problems "$ROOT/$WF_H" "## The PR review loop" "$WF_LOOP_TOKENS" "$WF_LOOP_PROSE")"
  [ -z "$_bad" ] || fail "F03 R4: $(printf '%s' "$_bad" | tr '\n' ';')"
  # the preflight checks authed gh, jq and an open PR — not the Codex App (tools/wait-for-codex.sh wfc_preflight)
  _pf() { section_diagram "$1" "## The PR review loop" | grep -qF 'preflight: authed gh, jq, open PR — posts nothing'; }
  _pf "$ROOT/$WF_H" || fail "F03 R4: the preflight node is not 'authed gh, jq, open PR'"
  rm -rf "$T/f34"; mkdir -p "$T/f34"
  sed 's/preflight: authed gh, jq, open PR/preflight: Codex GitHub App, authed gh, jq/' "$ROOT/$WF_H" > "$T/f34/pf.md"
  cmp -s "$ROOT/$WF_H" "$T/f34/pf.md" && fail "F03 R4: setup: the preflight mutant did not apply"
  _pf "$T/f34/pf.md" && fail "F03 R4: the preflight check misses a diagram that claims the Codex App is checked"
  rm -rf "$T/f34"; mkdir -p "$T/f34"
  _m() { sed "$2" "$ROOT/$WF_H" > "$T/f34/m.md"
         cmp -s "$ROOT/$WF_H" "$T/f34/m.md" && fail "F03 R4: setup: the mutant $1 did not apply"
         [ -n "$(diagram_problems "$T/f34/m.md" "## The PR review loop" "$WF_LOOP_TOKENS" "$WF_LOOP_PROSE")" ] || fail "F03 R4: the diagram check misses the mutant $1"; }
  _m needs-human-node 's/needs-human — the loop labels the PR and stops/the loop labels the PR and stops/'
  _m graph 's/^flowchart TB$/graph TB/'
  _m prose-enabled 's/`pr_loop\.enabled`/the enabled flag/g'
  _m prose-maxrounds 's/`max_rounds`/the round cap/g;s/before max_rounds/before the cap/'
  # a second mermaid block in the section
  awk '/^## The PR review loop$/ { print; print ""; print "```mermaid"; print "flowchart LR"; print "  a --> b"; print "```"; next } { print }' "$ROOT/$WF_H" > "$T/f34/m.md"
  [ -n "$(diagram_problems "$T/f34/m.md" "## The PR review loop" "$WF_LOOP_TOKENS" "$WF_LOOP_PROSE")" ] || fail "F03 R4: the diagram check misses a second mermaid block"
  pass "F03_R4_pr_loop_diagram"
}

# F03_R5 — the human sentences are true (one- or two-token pins on the doc folded outside fences)
# and the known over-claims are absent. wf_accuracy_problems / wf_over_claims take a file so mutants are checked.
wf_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin S1a 'pauses at .spec-ready.'
  _pin S1b 'only for low-risk work'
  _pin S2 'skips the approval gate, not the planning gate'
  _pin S3 'never on the approval'
  _pin S4 'repeats until green'
  _pin S5 'the same instructions at a heavier model tier'
  _pin S6a 'second yes'
  _pin S6b 'off entirely'
  _pin S7 'parks it at the human gate'
  _pin S8a 'non-Codex participant'
  _pin S8b 'needs-human'
  _pin S9a 'installed only while'
  _pin S9b 'seeds .false.'
  _pin S10 'stops after the green summary'
}
wf_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'nothing is built until' 'always pauses' 'never skips' 'fails closed' 'done: Reviewer approves' \
            'Reviewer approves → done' 'merges automatically' 'E99-F130' 'checks all three'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F03_R5_accuracy_sentences() {
  _bad="$(wf_accuracy_problems "$ROOT/$WF_H")"
  [ -z "$_bad" ] || fail "F03 R5: docs/WORKFLOW.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f35"; mkdir -p "$T/f35"
  _m() { sed "$2" "$ROOT/$WF_H" > "$T/f35/m.md"
         cmp -s "$ROOT/$WF_H" "$T/f35/m.md" && fail "F03 R5: setup: the mutant for $1 did not apply"
         wf_accuracy_problems "$T/f35/m.md" | grep -qF "$1 missing" || fail "F03 R5: the pin $1 survives its mutant"; }
  _m S1b 's/ — use it only for low-risk work//'
  _m S2 's/skips the approval gate, not the planning gate/skips the approval gate and the planning gate/'
  _m S3 's/ — never on the approval;/;/'
  _m S4 's/repeats until green/repeats/'
  _m S5 's/is the same instructions at a heavier model tier/runs on a stronger model/'
  _m S6b 's/ turns escalation off entirely,/ turns escalation down,/'
  _m S6a 's/Both routes need a second yes from/Both routes need a nod from/'
  _m S7 's/parks it at the human gate/pauses it/'
  _m S8a 's/a non-Codex participant/another participant/'
  _m S9b 's/seeds `false`/seeds `true`/'
  _m S9a 's/is installed only while/is installed while/'
  _m S10 's/the loop stops after the green summary/the loop continues/'
  _m S1a 's/the Orchestrator pauses at `spec-ready`/the Orchestrator waits/'
  pass "F03_R5_accuracy_sentences"
}
F03_R5_no_over_claims() {
  _bad="$(wf_over_claims "$ROOT/$WF_H")"
  [ -z "$_bad" ] || fail "F03 R5: docs/WORKFLOW.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f35b"; mkdir -p "$T/f35b"
  for _m in 'Nothing is built until a human approves.' 'The loop MERGES AUTOMATICALLY.' 'The gate always pauses.' 'It never skips the gate.' \
            'The gate fails closed.' 'in_review --> done: Reviewer approves' 'Reviewer approves → done' '(E99-F130)' 'The preflight checks all three.'; do
    { cat "$ROOT/$WF_H"; printf '\n%s\n' "$_m"; } > "$T/f35b/m.md"
    [ -n "$(wf_over_claims "$T/f35b/m.md")" ] || fail "F03 R5: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$WF_H"; printf '\n```text\nNothing is built until x. always pauses never skips fails closed done: Reviewer approves merges automatically E99-F130\n```\n'; } > "$T/f35b/m.md"
  [ -z "$(wf_over_claims "$T/f35b/m.md")" ] || fail "F03 R5: the over-claim check flags text inside a fence"
  pass "F03_R5_no_over_claims"
}

# F03_R7 — agent-facing citations name the counterpart. wf_agent_problems <root> lets a mirror be scanned.
WF_ROW_A='| `docs/WORKFLOW.md` | State transitions and human gates |'
WF_ROW_B='| `docs/agents/WORKFLOW.md` | The exact workflow contract: the routing table, the gates, parking and landing evidence, the PR loop, Builder escalation |'
WF_EMITTER='3. Find the next actionable feature and route it by status per `.harness/docs/agents/WORKFLOW.md`:'
wf_agent_problems() {
  for _f in agents/orchestrator.md agents/fixer.md; do
    grep -qF 'docs/WORKFLOW.md' "$1/$_f" && echo "$_f still cites docs/WORKFLOW.md"
  done
  [ "$(grep -cF 'docs/WORKFLOW.md' "$1/AGENTS.md")" -eq 1 ] || echo "AGENTS.md does not hold exactly one docs/WORKFLOW.md line"
  [ "$(grep -F 'docs/WORKFLOW.md' "$1/AGENTS.md")" = "$WF_ROW_A" ] || echo "AGENTS.md: the one docs/WORKFLOW.md line is not the reference row"
  [ "$(grep -A1 -F -x -- "$WF_ROW_A" "$1/AGENTS.md" | sed -n '2p')" = "$WF_ROW_B" ] || echo "AGENTS.md: the reference row is not followed by the docs/agents/WORKFLOW.md row"
  grep -qF '[the workflow](docs/agents/WORKFLOW.md)' "$1/AGENTS.md" || echo "AGENTS.md step 4 does not link docs/agents/WORKFLOW.md"
  grep -qF '[human gates](docs/agents/WORKFLOW.md)' "$1/AGENTS.md" || echo "AGENTS.md gate sentence does not link docs/agents/WORKFLOW.md"
  grep -qxF -- "$WF_EMITTER" "$1/harness-install.sh" || echo "harness-install.sh: the sdd-next emitter line is not the counterpart citation"
  for _f in .claude/commands/sdd-next.md .opencode/command/sdd-next.md .agents/skills/sdd-next/SKILL.md; do
    grep -qF 'docs/agents/WORKFLOW.md' "$1/$_f" || echo "$_f does not cite docs/agents/WORKFLOW.md"
  done
  return 0
}
F03_R7_agent_citations() {
  _bad="$(wf_agent_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F03 R7: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f37"; mkdir -p "$T/f37/agents" "$T/f37/.claude/commands" "$T/f37/.opencode/command" "$T/f37/.agents/skills/sdd-next"
         cp "$ROOT/AGENTS.md" "$ROOT/harness-install.sh" "$T/f37/"; cp "$ROOT/agents/orchestrator.md" "$ROOT/agents/fixer.md" "$T/f37/agents/"
         cp "$ROOT/.claude/commands/sdd-next.md" "$T/f37/.claude/commands/"; cp "$ROOT/.opencode/command/sdd-next.md" "$T/f37/.opencode/command/"
         cp "$ROOT/.agents/skills/sdd-next/SKILL.md" "$T/f37/.agents/skills/sdd-next/"; }
  _w; sed 's#docs/agents/WORKFLOW\.md#docs/WORKFLOW.md#g' "$T/f37/agents/fixer.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/agents/fixer.md"
  wf_agent_problems "$T/f37" | grep -qF 'agents/fixer.md still cites' || fail "F03 R7: the check misses a reverted agents/fixer.md citation"
  _w; sed 's#docs/agents/WORKFLOW\.md#docs/WORKFLOW.md#g' "$T/f37/agents/orchestrator.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/agents/orchestrator.md"
  wf_agent_problems "$T/f37" | grep -qF 'agents/orchestrator.md still cites' || fail "F03 R7: the check misses a reverted agents/orchestrator.md citation"
  _w; grep -vF -x -- "$WF_ROW_B" "$T/f37/AGENTS.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/AGENTS.md"
  wf_agent_problems "$T/f37" | grep -qF 'is not followed by' || fail "F03 R7: the check misses a deleted AGENTS.md reference row"
  _w; sed 's#\[the workflow\](docs/agents/WORKFLOW\.md)#[the workflow](docs/WORKFLOW.md)#' "$T/f37/AGENTS.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/AGENTS.md"
  wf_agent_problems "$T/f37" | grep -qF 'AGENTS.md' || fail "F03 R7: the check misses a reverted AGENTS.md step 4 link"
  _w; sed 's#\[human gates\](docs/agents/WORKFLOW\.md)#[human gates](docs/WORKFLOW.md)#' "$T/f37/AGENTS.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/AGENTS.md"
  wf_agent_problems "$T/f37" | grep -qF 'AGENTS.md' || fail "F03 R7: the check misses a reverted AGENTS.md gate-sentence link"
  _w; sed 's#`.harness/docs/agents/WORKFLOW\.md`#`.harness/docs/WORKFLOW.md`#' "$T/f37/harness-install.sh" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/harness-install.sh"
  wf_agent_problems "$T/f37" | grep -qF 'harness-install.sh' || fail "F03 R7: the check misses a reverted emitter line"
  _w; sed 's#docs/agents/WORKFLOW\.md#docs/WORKFLOW.md#' "$T/f37/.opencode/command/sdd-next.md" > "$T/f37/n" && mv "$T/f37/n" "$T/f37/.opencode/command/sdd-next.md"
  wf_agent_problems "$T/f37" | grep -qF '.opencode/command/sdd-next.md' || fail "F03 R7: the check misses a stale generated body"
  pass "F03_R7_agent_citations"
}

# F03_R8 — sibling-doc citations re-point. wf_sibling_problems <root> lets a mirror be scanned.
wf_sibling_problems() {
  for _f in docs/RATIONALE.md docs/agents/UMBRELLA.md; do
    grep -qF 'docs/WORKFLOW.md' "$1/$_f" && echo "$_f still cites docs/WORKFLOW.md"
  done
  [ "$(grep -cF '[`docs/agents/WORKFLOW.md`](agents/WORKFLOW.md)' "$1/docs/RATIONALE.md")" -eq 4 ] || echo "docs/RATIONALE.md: the four ledger rows do not carry the counterpart link"
  grep -F 'cadence note' "$1/docs/RATIONALE.md" | grep -qF 'the `docs/agents/WORKFLOW.md` cadence note' || echo "docs/RATIONALE.md: the cadence-note token is not the counterpart path"
  grep -qF 'see `docs/agents/WORKFLOW.md` for the' "$1/docs/agents/UMBRELLA.md" || echo "docs/agents/UMBRELLA.md: the landing-record pointer does not name docs/agents/WORKFLOW.md"
  [ "$(grep -cF 'docs/WORKFLOW.md' "$1/docs/agents/SPEC-FORMAT.md")" -eq 1 ] || echo "docs/agents/SPEC-FORMAT.md does not hold exactly one docs/WORKFLOW.md line"
  grep -qF 'into the ADR and plan templates, `agents/architect.md` and `docs/agents/WORKFLOW.md`. Four forms:' "$1/docs/agents/SPEC-FORMAT.md" || echo "docs/agents/SPEC-FORMAT.md: the grammar sentence does not name docs/agents/WORKFLOW.md"
  grep -qF 'See `docs/agents/WORKFLOW.md` → "Which Builder runs".' "$1/docs/agents/INSTALL.md" || echo "docs/agents/INSTALL.md: the arming-verdict pointer does not name docs/agents/WORKFLOW.md"
  grep -qF '(WORKFLOW.md#diagnosing-blocked-selection)' "$1/docs/agents/README.md" || echo "docs/agents/README.md: the blocked-selection link does not target WORKFLOW.md#diagnosing-blocked-selection"
  grep -qF '(../WORKFLOW.md#' "$1/docs/agents/README.md" && echo "docs/agents/README.md: a stale ../WORKFLOW.md# anchor remains"
  for _f in README.md docs/CONCEPTS.md docs/HARNESS.md docs/INSTALL.md docs/README.md; do
    grep -qF 'WORKFLOW.md](' "$1/$_f" || echo "$_f lost its plain WORKFLOW.md link"
    grep -qF 'agents/WORKFLOW.md' "$1/$_f" && echo "$_f was re-pointed at the counterpart"
  done
  return 0
}
F03_R8_sibling_citations() {
  _bad="$(wf_sibling_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F03 R8: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f38"; mkdir -p "$T/f38"; cp "$ROOT/README.md" "$T/f38/"; cp -R "$ROOT/docs" "$T/f38/docs"; }
  _w; sed 's#see `docs/agents/WORKFLOW\.md` for the#see `docs/WORKFLOW.md` for the#' "$T/f38/docs/agents/UMBRELLA.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/agents/UMBRELLA.md"
  wf_sibling_problems "$T/f38" | grep -qF 'landing-record pointer does not name docs/agents/WORKFLOW.md' || fail "F03 R8: the check misses a reverted docs/agents/UMBRELLA.md sentence"
  _w; sed 's#See `docs/agents/WORKFLOW\.md` → "Which#See `docs/WORKFLOW.md` → "Which#' "$T/f38/docs/agents/INSTALL.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/agents/INSTALL.md"
  wf_sibling_problems "$T/f38" | grep -qF 'docs/agents/INSTALL.md' || fail "F03 R8: the check misses a reverted docs/agents/INSTALL.md pointer"
  _w; sed 's#(WORKFLOW\.md\#diagnosing-blocked-selection)#(../WORKFLOW.md\#diagnosing-blocked-selection)#' "$T/f38/docs/agents/README.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/agents/README.md"
  wf_sibling_problems "$T/f38" | grep -qF 'docs/agents/README.md' || fail "F03 R8: the check misses a reverted docs/agents/README.md anchor"
  _w; sed 's#\[`docs/agents/WORKFLOW\.md`\](agents/WORKFLOW\.md)#[`docs/WORKFLOW.md`](WORKFLOW.md)#' "$T/f38/docs/RATIONALE.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/RATIONALE.md"
  wf_sibling_problems "$T/f38" | grep -qF 'docs/RATIONALE.md' || fail "F03 R8: the check misses a reverted docs/RATIONALE.md ledger row"
  _w; sed 's#the `docs/agents/WORKFLOW\.md` cadence note#the `docs/WORKFLOW.md` cadence note#' "$T/f38/docs/RATIONALE.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/RATIONALE.md"
  wf_sibling_problems "$T/f38" | grep -qF 'cadence-note' || fail "F03 R8: the check misses a reverted cadence-note token"
  _w; sed 's#`agents/architect.md` and `docs/agents/WORKFLOW.md`#`agents/architect.md` and `docs/WORKFLOW.md`#' "$T/f38/docs/agents/SPEC-FORMAT.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/agents/SPEC-FORMAT.md"
  wf_sibling_problems "$T/f38" | grep -qF 'docs/agents/SPEC-FORMAT.md' || fail "F03 R8: the check misses a reverted docs/agents/SPEC-FORMAT.md grammar sentence"
  _w; sed 's#(WORKFLOW\.md)#(agents/WORKFLOW.md)#' "$T/f38/docs/CONCEPTS.md" > "$T/f38/n" && mv "$T/f38/n" "$T/f38/docs/CONCEPTS.md"
  wf_sibling_problems "$T/f38" | grep -qF 'docs/CONCEPTS.md' || fail "F03 R8: the check misses a re-pointed docs/CONCEPTS.md link"
  pass "F03_R8_sibling_citations"
}

# F03_R10 — release: a CHANGELOG heading equals the runtime VERSION, and the section naming E39-F03,
# docs/agents/WORKFLOW.md and docs/WORKFLOW.md sits one MINOR (patch 0) above the section below it.
F03_R10_version_and_changelog() {
  _cur="$(cat "$ROOT/VERSION")"
  grep -qF "## [$_cur]" "$ROOT/CHANGELOG.md" || fail "F03 R10: CHANGELOG has no '## [$_cur]' section for the runtime VERSION"
  _p="$(changelog_problem "$ROOT/CHANGELOG.md" E39-F03 docs/agents/WORKFLOW.md docs/WORKFLOW.md)"
  [ -z "$_p" ] || fail "F03 R10: $_p"
  sed 's#docs/agents/WORKFLOW\.md#docs/agents/GONE.md#g' "$ROOT/CHANGELOG.md" > "$T/f310a.md"
  [ -n "$(changelog_problem "$T/f310a.md" E39-F03 docs/agents/WORKFLOW.md docs/WORKFLOW.md)" ] || fail "F03 R10: the changelog check misses a section without docs/agents/WORKFLOW.md"
  _fv="$(awk '/^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { v = $2; gsub(/[][]/, "", v); sec = v } /E39-F03/ { print sec; exit }' "$ROOT/CHANGELOG.md")"
  [ -n "$_fv" ] || fail "F03 R10: no CHANGELOG section names E39-F03"
  sed "s/^## \[$_fv\]/## [${_fv%.*}.1]/" "$ROOT/CHANGELOG.md" > "$T/f310b.md"
  grep -qF "## [${_fv%.*}.1]" "$T/f310b.md" || fail "F03 R10: setup: the PATCH mutant did not apply"
  [ -n "$(changelog_problem "$T/f310b.md" E39-F03 docs/agents/WORKFLOW.md docs/WORKFLOW.md)" ] || fail "F03 R10: the changelog check misses a PATCH-step E39-F03 section"
  pass "F03_R10_version_and_changelog"
}

# ---------------------------------------------------------------- E39-F04 — UMBRELLA + CONFIG-LAYERING split
# Rows named F04_R<n>_<slug>; <n> is the E39-F04 spec's R-id. Rows that read a doc take a root or a
# file so a mutant copy under $T can be scanned; none reads VERSION as a literal or diffs main.
UM_H="docs/UMBRELLA.md"
UM_A="docs/agents/UMBRELLA.md"
CL_H="docs/CONFIG-LAYERING.md"
CL_A="docs/agents/CONFIG-LAYERING.md"

# um_announce_problem <file> <H1> <announcement> — line 1 is the base H1, the first non-empty line after it the blockquote.
um_announce_problem() {
  [ -f "$1" ] || { echo "$1 does not exist"; return 0; }
  [ "$(sed -n '1p' "$1")" = "$2" ] || echo "line 1 is not the base H1"
  _first="$(sed -n '2,$p' "$1" | grep -v '^[[:space:]]*$' | sed -n '1p')"
  [ "$_first" = "$3" ] || echo "the first non-empty line after the H1 is not the announcement (got: $_first)"
  return 0
}
UM_ANNOUNCE='> For agents — exact contracts; the human guide is [docs/UMBRELLA.md](../UMBRELLA.md).'
CL_ANNOUNCE='> For agents — exact contracts; the human guide is [docs/CONFIG-LAYERING.md](../CONFIG-LAYERING.md).'
F04_R1_counterpart_announcement() {
  _bad="$(um_announce_problem "$ROOT/$UM_A" '# Umbrella coordinator (cross-repo features)' "$UM_ANNOUNCE")"
  [ -z "$_bad" ] || fail "F04 R1: docs/agents/UMBRELLA.md: $_bad"
  rm -rf "$T/f41"; mkdir -p "$T/f41"
  sed 's/the human guide is/the human guide:/' "$ROOT/$UM_A" > "$T/f41/m.md"
  cmp -s "$ROOT/$UM_A" "$T/f41/m.md" && fail "F04 R1: setup: the mutant did not apply"
  [ -n "$(um_announce_problem "$T/f41/m.md" '# Umbrella coordinator (cross-repo features)' "$UM_ANNOUNCE")" ] || fail "F04 R1: the check misses a reworded announcement"
  pass "F04_R1_counterpart_announcement"
}
UM_HEADS='# Umbrella coordinator (cross-repo features)
## Opt-in switch (single-repo stays inert)
## Installing the umbrella (cascade)
### The landing audit — "complete" means committed
## Invisible children (`footprint: none`, v0.118.0+)
## Open children (`footprint: open`, v0.123.0+)
## The thin child (v0.54.0+)
### Standalone entry still works — that is the acceptance bar
### What this does and does not change
## Migrating an existing child (`--thin`)
### Pristine-only, and all-or-nothing
### An unreachable umbrella converts nothing, and is never fatal
## `--standalone` — the way back
## Shared spec repository (opt-in)
## Concepts
## Spec home = umbrella; slices = child repos
## Contract artifact (one contract, no drift)
## The coordinator loop (dispatch + gating)
## Integration verification (rollup)
## Promoting a single install to a coordinator
## Manifest reference'
um_heads_problem() { [ "$(unfenced "$1" | grep '^#')" = "$UM_HEADS" ] || echo "the headings are not the 21 base headings in base order"; return 0; }
F04_R1_counterpart_headings_in_order() {
  _bad="$(um_heads_problem "$ROOT/$UM_A")"
  [ -z "$_bad" ] || fail "F04 R1: docs/agents/UMBRELLA.md: $_bad"
  [ "$(printf '%s\n' "$UM_HEADS" | wc -l | tr -d ' ')" -eq 21 ] || fail "F04 R1: setup: the expected list is not 21 headings"
  rm -rf "$T/f42"; mkdir -p "$T/f42"
  awk '/^## Concepts$/ { print "## Manifest reference"; next } /^## Manifest reference$/ { print "## Concepts"; next } { print }' "$ROOT/$UM_A" > "$T/f42/a.md"
  cmp -s "$ROOT/$UM_A" "$T/f42/a.md" && fail "F04 R1: setup: the swap mutant did not apply"
  [ -n "$(um_heads_problem "$T/f42/a.md")" ] || fail "F04 R1: the check misses two swapped headings"
  sed 's/^## Manifest reference$/## Manifest keys/' "$ROOT/$UM_A" > "$T/f42/b.md"
  cmp -s "$ROOT/$UM_A" "$T/f42/b.md" && fail "F04 R1: setup: the rename mutant did not apply"
  [ -n "$(um_heads_problem "$T/f42/b.md")" ] || fail "F04 R1: the check misses a renamed heading"
  pass "F04_R1_counterpart_headings_in_order"
}
# um_retarget_problems <file> <dir-of-file-root> — targets are retargeted for docs/agents/ and resolve from there.
# <ban>: space-separated prefixes no target may start with; <need>: targets that must be present.
um_retarget_problems() {
  _t="$(link_targets "$1")"
  for _b in $3; do
    printf '%s\n' "$_t" | awk -v b="$_b" 'index($0, b) == 1 { f = 1 } END { exit !f }' && echo "a target still starts $_b"
  done
  for _n in $4; do
    printf '%s\n' "$_t" | grep -qxF -- "$_n" || echo "target $_n is absent"
  done
  for _x in $(printf '%s\n' "$_t" | grep -vE '^(#|https?:|mailto:)' | sed 's/#.*//' | sort -u); do
    [ -e "$(dirname "$1")/$_x" ] || echo "target $_x does not resolve from docs/agents/"
  done
  return 0
}
F04_R1_counterpart_retargets() {
  _ban='../agents/ ../specs/ ../umbrella. ./'
  _need='../../agents/reviewer.md#what-you-check INSTALL.md#umbrella-mode-cascade-install ../CONFIG-LAYERING.md'
  _bad="$(um_retarget_problems "$ROOT/$UM_A" x "$_ban" "$_need")"
  [ -z "$_bad" ] || fail "F04 R1: docs/agents/UMBRELLA.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f43"; mkdir -p "$T/f43"
  sed 's#(\.\./\.\./agents/reviewer\.md#(../agents/reviewer.md#' "$ROOT/$UM_A" > "$T/f43/a.md"
  cmp -s "$ROOT/$UM_A" "$T/f43/a.md" && fail "F04 R1: setup: the reviewer-link mutant did not apply"
  [ -n "$(um_retarget_problems "$T/f43/a.md" x "$_ban" "$_need")" ] || fail "F04 R1: the check misses a restored ../agents/reviewer.md target"
  sed 's#(\.\./CONFIG-LAYERING\.md)#(./CONFIG-LAYERING.md)#' "$ROOT/$UM_A" > "$T/f43/b.md"
  cmp -s "$ROOT/$UM_A" "$T/f43/b.md" && fail "F04 R1: setup: the CONFIG-LAYERING-link mutant did not apply"
  [ -n "$(um_retarget_problems "$T/f43/b.md" x "$_ban" "$_need")" ] || fail "F04 R1: the check misses a restored ./CONFIG-LAYERING.md target"
  pass "F04_R1_counterpart_retargets"
}

CL_HEADS='# Config layering — shared vs personal
## The three layers
## What the installer does
## Personal prompt files
## Practical guidance'
cl_heads_problem() { [ "$(unfenced "$1" | grep '^#')" = "$CL_HEADS" ] || echo "the headings are not the 5 base headings in base order"; return 0; }
F04_R2_cl_counterpart_announcement() {
  _bad="$(um_announce_problem "$ROOT/$CL_A" '# Config layering — shared vs personal' "$CL_ANNOUNCE")"
  [ -z "$_bad" ] || fail "F04 R2: docs/agents/CONFIG-LAYERING.md: $_bad"
  rm -rf "$T/f44"; mkdir -p "$T/f44"
  sed 's/the human guide is/the human guide:/' "$ROOT/$CL_A" > "$T/f44/m.md"
  cmp -s "$ROOT/$CL_A" "$T/f44/m.md" && fail "F04 R2: setup: the mutant did not apply"
  [ -n "$(um_announce_problem "$T/f44/m.md" '# Config layering — shared vs personal' "$CL_ANNOUNCE")" ] || fail "F04 R2: the check misses a reworded announcement"
  pass "F04_R2_cl_counterpart_announcement"
}
F04_R2_cl_counterpart_headings_in_order() {
  _bad="$(cl_heads_problem "$ROOT/$CL_A")"
  [ -z "$_bad" ] || fail "F04 R2: docs/agents/CONFIG-LAYERING.md: $_bad"
  rm -rf "$T/f45"; mkdir -p "$T/f45"
  awk '/^## What the installer does$/ { print "## Personal prompt files"; next } /^## Personal prompt files$/ { print "## What the installer does"; next } { print }' "$ROOT/$CL_A" > "$T/f45/a.md"
  cmp -s "$ROOT/$CL_A" "$T/f45/a.md" && fail "F04 R2: setup: the swap mutant did not apply"
  [ -n "$(cl_heads_problem "$T/f45/a.md")" ] || fail "F04 R2: the check misses two swapped headings"
  # unfence the gitignore block: its # lines then read as headings (the fenced ones are not counted today)
  grep -qE '^```gitignore$' "$ROOT/$CL_A" || fail "F04 R2: setup: the counterpart has no gitignore fence"
  sed 's/^```gitignore$/```text/;' "$ROOT/$CL_A" | awk '/^```text$/ { skip = 1; next } skip && /^```$/ { skip = 0; next } { print }' > "$T/f45/b.md"
  cmp -s "$ROOT/$CL_A" "$T/f45/b.md" && fail "F04 R2: setup: the unfence mutant did not apply"
  [ -n "$(cl_heads_problem "$T/f45/b.md")" ] || fail "F04 R2: the check misses the # lines of an unfenced gitignore block"
  pass "F04_R2_cl_counterpart_headings_in_order"
}
F04_R2_cl_counterpart_retargets() {
  _ban='./'
  _need='../UMBRELLA.md UMBRELLA.md ../INSTALL.md INSTALL.md#worker-roster-workersroster--opt-in-local-only'
  _bad="$(um_retarget_problems "$ROOT/$CL_A" x "$_ban" "$_need")"
  [ -z "$_bad" ] || fail "F04 R2: docs/agents/CONFIG-LAYERING.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f46"; mkdir -p "$T/f46"
  sed 's#(UMBRELLA\.md)#(./UMBRELLA.md)#' "$ROOT/$CL_A" > "$T/f46/a.md"
  cmp -s "$ROOT/$CL_A" "$T/f46/a.md" && fail "F04 R2: setup: the thin-child mutant did not apply"
  [ -n "$(um_retarget_problems "$T/f46/a.md" x "$_ban" "$_need")" ] || fail "F04 R2: the check misses a restored ./UMBRELLA.md on the thin-child line"
  sed 's#(INSTALL\.md\#worker-roster#(../agents/INSTALL.md\#worker-roster#' "$ROOT/$CL_A" > "$T/f46/b.md"
  cmp -s "$ROOT/$CL_A" "$T/f46/b.md" && fail "F04 R2: setup: the worker-roster mutant did not apply"
  [ -n "$(um_retarget_problems "$T/f46/b.md" x "$_ban" "$_need")" ] || fail "F04 R2: the check misses a ../agents/INSTALL.md worker-roster target"
  pass "F04_R2_cl_counterpart_retargets"
}

# F04_R8 — each of the six suites of the coupling table cites the counterpart; tests/test_install.sh keeps
# the human path on exactly the installed-contract loop (UMBRELLA) and the loop plus the one installed-file
# existence check (CONFIG-LAYERING); the other five hold neither human path. <root> lets a mirror be scanned.
UM_SUITES="install planner_topology promote umbrella_01_coordinator umbrella_13_standalone"
CL_SUITES="install feedback_config"
um_suite_problems() {
  for _s in $UM_SUITES; do
    grep -qF 'docs/agents/UMBRELLA.md' "$1/tests/test_$_s.sh" || echo "tests/test_$_s.sh does not cite docs/agents/UMBRELLA.md"
  done
  for _s in $CL_SUITES; do
    grep -qF 'docs/agents/CONFIG-LAYERING.md' "$1/tests/test_$_s.sh" || echo "tests/test_$_s.sh does not cite docs/agents/CONFIG-LAYERING.md"
  done
  for _s in planner_topology promote umbrella_01_coordinator umbrella_13_standalone feedback_config; do
    grep -qF 'docs/UMBRELLA.md' "$1/tests/test_$_s.sh" && echo "tests/test_$_s.sh still cites docs/UMBRELLA.md"
    grep -qF 'docs/CONFIG-LAYERING.md' "$1/tests/test_$_s.sh" && echo "tests/test_$_s.sh still cites docs/CONFIG-LAYERING.md"
  done
  [ "$(grep -cF 'docs/UMBRELLA.md' "$1/tests/test_install.sh")" -eq 1 ] || echo "tests/test_install.sh does not hold docs/UMBRELLA.md on exactly one line"
  [ "$(grep -cF 'docs/CONFIG-LAYERING.md' "$1/tests/test_install.sh")" -eq 2 ] || echo "tests/test_install.sh does not hold docs/CONFIG-LAYERING.md on exactly two lines"
  return 0
}
F04_R8_suites_cite_counterparts() {
  _bad="$(um_suite_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F04 R8: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f48"; mkdir -p "$T/f48/tests"; cp "$ROOT"/tests/test_*.sh "$T/f48/tests/"; }
  _w; sed 's#docs/agents/UMBRELLA\.md#docs/UMBRELLA.md#g' "$T/f48/tests/test_umbrella_01_coordinator.sh" > "$T/f48/n" && mv "$T/f48/n" "$T/f48/tests/test_umbrella_01_coordinator.sh"
  um_suite_problems "$T/f48" | grep -qF 'test_umbrella_01_coordinator.sh' || fail "F04 R8: the check misses a suite reverted to docs/UMBRELLA.md"
  _w; sed 's#\[ -f "\$T/\.harness/docs/CONFIG-LAYERING\.md" \]#[ -f "$T/.harness/docs/agents/CONFIG-LAYERING.md" ]#' "$T/f48/tests/test_install.sh" > "$T/f48/n" && mv "$T/f48/n" "$T/f48/tests/test_install.sh"
  cmp -s "$ROOT/tests/test_install.sh" "$T/f48/tests/test_install.sh" && fail "F04 R8: setup: the existence-check mutant did not apply"
  um_suite_problems "$T/f48" | grep -qF 'exactly two lines' || fail "F04 R8: the check misses a re-pointed installed-file existence check"
  _w; printf '# see docs/CONFIG-LAYERING.md\n' >> "$T/f48/tests/test_feedback_config.sh"
  um_suite_problems "$T/f48" | grep -qF 'test_feedback_config.sh still cites' || fail "F04 R8: the check misses a stray docs/CONFIG-LAYERING.md in test_feedback_config.sh"
  _w; printf '# see docs/UMBRELLA.md\n' >> "$T/f48/tests/test_install.sh"
  um_suite_problems "$T/f48" | grep -qF 'exactly one line' || fail "F04 R8: the check misses a second docs/UMBRELLA.md line in test_install.sh"
  pass "F04_R8_suites_cite_counterparts"
}

# F04_R11 — the registry entries, the budgets they carry and the two index rows pairing the paths.
F04_R11_registry_and_index() {
  _reg() { printf '%s\n' "$HUMAN_DOCS" | tr ' ' '\n' | grep -qxF "$1"; }
  _reg 'docs/UMBRELLA.md:250:yes' || fail "F04 R11: HUMAN_DOCS lacks the entry docs/UMBRELLA.md:250:yes"
  _reg 'docs/CONFIG-LAYERING.md:100:yes' || fail "F04 R11: HUMAN_DOCS lacks the entry docs/CONFIG-LAYERING.md:100:yes"
  index_rows "$AGENTS_README" | awk '$1 == "docs/UMBRELLA.md" && $2 == "docs/agents/UMBRELLA.md" { f = 1 } END { exit !f }' ||
    fail "F04 R11: ## Index has no row pairing docs/UMBRELLA.md with docs/agents/UMBRELLA.md"
  index_rows "$AGENTS_README" | awk '$1 == "docs/CONFIG-LAYERING.md" && $2 == "docs/agents/CONFIG-LAYERING.md" { f = 1 } END { exit !f }' ||
    fail "F04 R11: ## Index has no row pairing docs/CONFIG-LAYERING.md with docs/agents/CONFIG-LAYERING.md"
  pass "F04_R11_registry_and_index"
}

# F04_R3 — the human UMBRELLA's shape. shape_problems is the slice-2 helper, called with this slice's lists.
HUMAN_UM_HEADS='## What the umbrella is
## Set it up
## Repos other people own
## Your own repos, without a copy in each
## Thin children and full copies
## A shared spec repository
## How a cross-repo feature runs
## From one repo to a coordinator
## Further reading'
HUMAN_UM_ANCHORS='agents/UMBRELLA.md#opt-in-switch-single-repo-stays-inert
agents/UMBRELLA.md#installing-the-umbrella-cascade
agents/UMBRELLA.md#invisible-children-footprint-none-v01180
agents/UMBRELLA.md#the-thin-child-v0540
agents/UMBRELLA.md#migrating-an-existing-child---thin
agents/UMBRELLA.md#--standalone--the-way-back
agents/UMBRELLA.md#shared-spec-repository-opt-in
agents/UMBRELLA.md#concepts
agents/UMBRELLA.md#spec-home--umbrella-slices--child-repos
agents/UMBRELLA.md#contract-artifact-one-contract-no-drift
agents/UMBRELLA.md#the-coordinator-loop-dispatch--gating
agents/UMBRELLA.md#integration-verification-rollup
agents/UMBRELLA.md#promoting-a-single-install-to-a-coordinator
agents/UMBRELLA.md#manifest-reference'
F04_R3_umbrella_shape() {
  [ -f "$ROOT/$UM_H" ] || fail "F04 R3: docs/UMBRELLA.md does not exist"
  _bad="$(shape_problems "$ROOT/$UM_H" "$HUMAN_UM_HEADS" "$HUMAN_UM_ANCHORS" UMBRELLA.md)"
  [ -z "$_bad" ] || fail "F04 R3: docs/UMBRELLA.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  [ "$(printf '%s\n' "$HUMAN_UM_ANCHORS" | wc -l | tr -d ' ')" -eq 14 ] || fail "F04 R3: setup: the anchor list is not 14 entries"
  # mutants on private copies: each must be reported
  rm -rf "$T/f43b"; mkdir -p "$T/f43b/docs"; DOCS_DIR="$T/f43b/docs"
  sed 's/^## Set it up$/## Install/' "$ROOT/$UM_H" > "$T/f43b/docs/a.md"
  cmp -s "$ROOT/$UM_H" "$T/f43b/docs/a.md" && fail "F04 R3: setup: the rename mutant did not apply"
  [ -n "$(shape_problems "$T/f43b/docs/a.md" "$HUMAN_UM_HEADS" "$HUMAN_UM_ANCHORS" UMBRELLA.md)" ] || fail "F04 R3: the shape check misses a renamed ## heading"
  grep -vF '#manifest-reference' "$ROOT/$UM_H" > "$T/f43b/docs/b.md"
  cmp -s "$ROOT/$UM_H" "$T/f43b/docs/b.md" && fail "F04 R3: setup: the anchor mutant did not apply"
  [ -n "$(shape_problems "$T/f43b/docs/b.md" "$HUMAN_UM_HEADS" "$HUMAN_UM_ANCHORS" UMBRELLA.md)" ] || fail "F04 R3: the shape check misses a dropped further-reading anchor"
  { cat "$ROOT/$UM_H"; printf '\n[x](../AGENTS.md)\n'; } > "$T/f43b/docs/c.md"
  cp "$ROOT/AGENTS.md" "$T/f43b/AGENTS.md"
  shape_problems "$T/f43b/docs/c.md" "$HUMAN_UM_HEADS" "$HUMAN_UM_ANCHORS" UMBRELLA.md | grep -qF 'leaves docs/' || fail "F04 R3: the shape check misses a link that leaves docs/"
  { printf '# One feature\n'; for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do echo; done; sed -n '2,$p' "$ROOT/$UM_H" | grep -vF '](agents/UMBRELLA.md)'; printf '\n[agents](agents/UMBRELLA.md)\n'; } > "$T/f43b/docs/d.md"
  shape_problems "$T/f43b/docs/d.md" "$HUMAN_UM_HEADS" "$HUMAN_UM_ANCHORS" UMBRELLA.md | grep -qF 'first 15 lines' || fail "F04 R3: the shape check misses a counterpart link past line 15"
  DOCS_DIR="$ROOT/docs"
  # budget 250 (the registry entry's number) through the slice-1 helper
  { cat "$ROOT/$UM_H"; yes x | head -n 251; } > "$T/f43b/e.md"
  lint_budget "$T/f43b/e.md" 250 && fail "F04 R3: lint_budget accepts a doc over 250 lines"
  pass "F04_R3_umbrella_shape"
}

# F04_R4 — the two UMBRELLA diagrams. um_diagram_problems <file> checks both sections and the done-edge rule.
UM_SETUP_TOKENS='--umbrella
.harness/
umbrella.manifest.yaml
coordinator
child
umbrella.root
--thin
--shared-repo
landing audit'
UM_LOOP_TOKENS='select
dispatch
depends_on
merged
failed
gh pr view
integration_command
done'
um_diagram_problems() {
  diagram_problems "$1" "## Set it up" "$UM_SETUP_TOKENS" 'exit 3
--dry-run
git'
  diagram_problems "$1" "## How a cross-repo feature runs" "$UM_LOOP_TOKENS" 'slices
contract
in-session
delegate'
  # exactly one line of the loop diagram carries an edge whose target is the done node, and it names integration_command
  _de="$(slice "$1" "## How a cross-repo feature runs" | mermaid_blocks | grep -E -- '--> *(\|[^|]*\| *)?done([^A-Za-z0-9_-]|$)' || true)"
  [ "$(printf '%s\n' "$_de" | grep -c .)" -eq 1 ] || echo "the loop diagram does not hold exactly one edge into the done node"
  printf '%s\n' "$_de" | grep -qF 'integration_command' || echo "the done edge does not leave the integration_command node"
  return 0
}
F04_R4_umbrella_diagrams() {
  _bad="$(um_diagram_problems "$ROOT/$UM_H")"
  [ -z "$_bad" ] || fail "F04 R4: docs/UMBRELLA.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f44d"; mkdir -p "$T/f44d"
  _m() { sed "$2" "$ROOT/$UM_H" > "$T/f44d/m.md"
         cmp -s "$ROOT/$UM_H" "$T/f44d/m.md" && fail "F04 R4: setup: the $1 mutant did not apply"
         um_diagram_problems "$T/f44d/m.md" | grep -qF -- "$3" || fail "F04 R4: the check misses the $1 mutant"; }
  _m 'landing-audit node' 's/^    root --> audit\[.*$//' "landing audit"
  _m 'graph' 's/^flowchart TB$/graph TB/' 'is not a flowchart'
  _m 'dry-run prose' 's/`--dry-run`/`--nothing`/g' '--dry-run'
  _m 'failed node' 's/^    dispatch -->|"Builder or Reviewer.*$//' "'failed'"
  _m 'delegate prose' 's/delegate/handoff/g' "'delegate'"
  # a second done edge, and a done edge that no longer leaves the integration node
  { cat "$ROOT/$UM_H"; } | awk '/^    observe -->\|"merged: true"\| select$/ { print "    observe -->|\"merged: true\"| done"; next } { print }' > "$T/f44d/n.md"
  cmp -s "$ROOT/$UM_H" "$T/f44d/n.md" && fail "F04 R4: setup: the second-done-edge mutant did not apply"
  um_diagram_problems "$T/f44d/n.md" | grep -qF 'exactly one edge' || fail "F04 R4: the check misses a second done edge"
  sed 's/^    integ\[\(.*\)\] -->|"exit 0"| done/    check[\1] -->|"exit 0"| done/; s/run verification.integration_command/run the check/' "$ROOT/$UM_H" > "$T/f44d/o.md"
  cmp -s "$ROOT/$UM_H" "$T/f44d/o.md" && fail "F04 R4: setup: the renamed-integration-node mutant did not apply"
  um_diagram_problems "$T/f44d/o.md" | grep -qF 'does not leave the integration_command node' || fail "F04 R4: the check misses a done edge that does not leave the integration node"
  # a second mermaid block in the section
  awk '/^## Set it up$/ { print; print ""; print "```mermaid"; print "flowchart LR"; print "    x --> y"; print "```"; next } { print }' "$ROOT/$UM_H" > "$T/f44d/p.md"
  um_diagram_problems "$T/f44d/p.md" | grep -qF 'exactly one mermaid block' || fail "F04 R4: the check misses a second mermaid block"
  pass "F04_R4_umbrella_diagrams"
}

# F04_R5 — the human UMBRELLA sentences are true (one- or two-token pins on the doc folded outside
# fences) and the known over-claims are absent. um_accuracy_problems / um_over_claims take a file so mutants are checked.
um_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin U1a 'engaged only when'
  _pin U1b 'coordinator is inert'
  _pin U2a 'never writes source code'
  _pin U2b "child repo.s own"
  _pin U3a 'every slice is .done. and .merged.'
  _pin U3b 'no integration gate'
  _pin U4a 'never commits'
  _pin U4b '--dry-run. skips'
  _pin U5a 'pointer stubs'
  _pin U5b 'real,? local file in every layout'
  _pin U6a 'on its own'
  _pin U6b 'says so and exits zero'
  _pin U7a 'whole or not at all'
  _pin U7b 'never fatal'
  _pin U8a 'clears .umbrella\.root.'
  _pin U8b 'not a permanent opt-out'
  _pin U9a 'only when it has no .\.git. yet'
  _pin U9b 'never a gitlink'
  _pin U10a 'equal[^.]{0,40}basename'
  _pin U10b 'adds no remote'
}
um_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'monorepo' 'commits for you' 'merges for you' 'always converts' 'converts every child' \
            'done as soon as' 'boolean flag' 'v0.52.0' 'v0.54.0' 'E99-F102' 'left alone by every run'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F04_R5_umbrella_sentences() {
  _bad="$(um_accuracy_problems "$ROOT/$UM_H")"
  [ -z "$_bad" ] || fail "F04 R5: docs/UMBRELLA.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f45u"; mkdir -p "$T/f45u"
  _m() { sed "$2" "$ROOT/$UM_H" > "$T/f45u/m.md"
         cmp -s "$ROOT/$UM_H" "$T/f45u/m.md" && fail "F04 R5: setup: the mutant for $1 did not apply"
         um_accuracy_problems "$T/f45u/m.md" | grep -qF "$1 missing" || fail "F04 R5: the pin $1 survives its mutant"; }
  _m U1a 's/is engaged only when/is engaged when/'
  _m U1b 's/the coordinator is inert and/the coordinator idles and/'
  _m U2a 's/never writes source code/does not write much code/'
  _m U2b "s/by the child repo's own SDD loop/by an SDD loop/"
  _m U3a 's/is `done` only when every slice is `done` and `merged` and/is `done` when most slices are in and/'
  _m U3b 's/means there is no integration gate/means the gate is skipped/'
  _m U4a 's/it never commits, and/it commits nothing extra, and/'
  _m U4b 's/and `--dry-run` skips it/and a preview run skips it/'
  _m U5a 's/keeps pointer stubs for/keeps small files for/'
  _m U5b 's/a real, local file in every layout/a local file in most layouts/'
  _m U6a 's/A child entered on its own still runs/A child still runs/'
  _m U6b 's/and exits zero\./and carries on./'
  _m U7a 's/the child converts whole or not at all, and/the child converts file by file, and/'
  _m U7b 's/converts nothing and is never fatal/converts nothing/'
  _m U8a 's/and clears `umbrella.root`;/and edits `umbrella.root`;/'
  _m U8b 's/it is not a permanent opt-out —/it is a permanent opt-out —/'
  _m U9a 's/only when it has no `.git` yet/at the umbrella root/'
  _m U9b 's/each child stays its own repository, never a gitlink\./each child stays its own repository./'
  _m U10a "s/each entry key must equal its child directory's basename, and/each entry key names a child, and/"
  _m U10b 's/and adds no remote\./and adds a remote./'
  pass "F04_R5_umbrella_sentences"
}
F04_R5_umbrella_no_over_claims() {
  _bad="$(um_over_claims "$ROOT/$UM_H")"
  [ -z "$_bad" ] || fail "F04 R5: docs/UMBRELLA.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f45v"; mkdir -p "$T/f45v"
  for _m in 'The umbrella is a MONOREPO.' 'The audit commits for you.' 'The loop merges for you.' 'A thin run always converts.' 'It converts every child.' \
            'A feature is done as soon as slices land.' 'It is a boolean flag.' '(v0.52.0)' '(v0.54.0+)' '(E99-F102)' 'A full-copy child is left alone by every run.'; do
    { cat "$ROOT/$UM_H"; printf '\n%s\n' "$_m"; } > "$T/f45v/m.md"
    [ -n "$(um_over_claims "$T/f45v/m.md")" ] || fail "F04 R5: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$UM_H"; printf '\n```text\nmonorepo commits for you merges for you always converts converts every child done as soon as boolean flag v0.52.0 v0.54.0 E99-F102 left alone by every run\n```\n'; } > "$T/f45v/m.md"
  [ -z "$(um_over_claims "$T/f45v/m.md")" ] || fail "F04 R5: the over-claim check flags text inside a fence"
  pass "F04_R5_umbrella_no_over_claims"
}

# F04_R6 — the human CONFIG-LAYERING's shape and layers diagram.
HUMAN_CL_HEADS='## Where each setting lives
## What the installer ignores for you
## Your own prompt notes
## In an umbrella
## Further reading'
HUMAN_CL_ANCHORS='agents/CONFIG-LAYERING.md#the-three-layers
agents/CONFIG-LAYERING.md#what-the-installer-does
agents/CONFIG-LAYERING.md#personal-prompt-files
agents/CONFIG-LAYERING.md#practical-guidance'
CL_DIAGRAM_TOKENS='~/.claude/CLAUDE.md
CLAUDE.md
AGENTS.md
.harness/
.claude/settings.local.json
AGENTS.local.md
CLAUDE.local.md
AGENTS.override.md
committed
gitignored'
cl_shape_diagram_problems() {
  shape_problems "$1" "$HUMAN_CL_HEADS" "$HUMAN_CL_ANCHORS" CONFIG-LAYERING.md
  diagram_problems "$1" "## Where each setting lives" "$CL_DIAGRAM_TOKENS" 'project
personal
user-global'
}
F04_R6_cl_shape_and_diagram() {
  [ -f "$ROOT/$CL_H" ] || fail "F04 R6: docs/CONFIG-LAYERING.md does not exist"
  _bad="$(cl_shape_diagram_problems "$ROOT/$CL_H")"
  [ -z "$_bad" ] || fail "F04 R6: docs/CONFIG-LAYERING.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f46c"; mkdir -p "$T/f46c/docs"; DOCS_DIR="$T/f46c/docs"
  _m() { sed "$2" "$ROOT/$CL_H" > "$T/f46c/docs/m.md"
         cmp -s "$ROOT/$CL_H" "$T/f46c/docs/m.md" && fail "F04 R6: setup: the $1 mutant did not apply"
         cl_shape_diagram_problems "$T/f46c/docs/m.md" | grep -qF -- "$3" || fail "F04 R6: the check misses the $1 mutant"; }
  _m 'renamed heading' 's/^## In an umbrella$/## Umbrella/' 'headings are not the pinned'
  _m 'dropped anchor' '/#practical-guidance/d' 'does not link'
  _m 'dropped diagram token' 's/, AGENTS.override.md, \.claude\/scheduled/, \.claude\/scheduled/' "does not name 'AGENTS.override.md'"
  _m 'graph' 's/^flowchart LR$/graph LR/' 'is not a flowchart'
  _m 'user-global prose' 's/user-global/global-user/g' "'user-global'"
  { cat "$ROOT/$CL_H"; printf '\n[x](../AGENTS.md)\n'; } > "$T/f46c/docs/c.md"
  cp "$ROOT/AGENTS.md" "$T/f46c/AGENTS.md"
  cl_shape_diagram_problems "$T/f46c/docs/c.md" | grep -qF 'leaves docs/' || fail "F04 R6: the check misses a link that leaves docs/"
  { printf '# Shared\n'; for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do echo; done; sed -n '2,$p' "$ROOT/$CL_H" | grep -vF '](agents/CONFIG-LAYERING.md)'; printf '\n[agents](agents/CONFIG-LAYERING.md)\n'; } > "$T/f46c/docs/d.md"
  cl_shape_diagram_problems "$T/f46c/docs/d.md" | grep -qF 'first 15 lines' || fail "F04 R6: the check misses a counterpart link past line 15"
  DOCS_DIR="$ROOT/docs"
  { cat "$ROOT/$CL_H"; yes x | head -n 101; } > "$T/f46c/e.md"
  lint_budget "$T/f46c/e.md" 100 && fail "F04 R6: lint_budget accepts a doc over 100 lines"
  pass "F04_R6_cl_shape_and_diagram"
}

# F04_R7 — the human CONFIG-LAYERING sentences are true and the known over-claims are absent.
cl_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin L1a 'shared and committed'
  _pin L1b 'local and gitignored'
  _pin L2 'one shared, checked-in'
  _pin L3a 'are additive:'
  _pin L3b 'remain authoritative'
  _pin L4a 'append-only'
  _pin L4b 'specific files'
  _pin L5a 'not inherited'
  _pin L5b "child.s own .feedback:. block governs"
  _pin L6a 'links only'
  _pin L6b 'never linked'
  _pin L7a 'workers\.roster'
  _pin L7b 'every install, gate or no gate'
  _pin L8a 'still project layer'
  _pin L8b 'never a stub'
}
cl_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'one CLAUDE.md per developer' 'overrides the project' 'local file wins' 'every ignored file' \
            'ignores the whole' 'inherits feedback' 'E30-F01' 'E32-F01' 'Two ignores'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F04_R7_cl_sentences() {
  _bad="$(cl_accuracy_problems "$ROOT/$CL_H")"
  [ -z "$_bad" ] || fail "F04 R7: docs/CONFIG-LAYERING.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f47c"; mkdir -p "$T/f47c"
  _m() { sed "$2" "$ROOT/$CL_H" > "$T/f47c/m.md"
         cmp -s "$ROOT/$CL_H" "$T/f47c/m.md" && fail "F04 R7: setup: the mutant for $1 did not apply"
         cl_accuracy_problems "$T/f47c/m.md" | grep -qF "$1 missing" || fail "F04 R7: the pin $1 survives its mutant"; }
  _m L1a 's/Project facts are shared and committed;/Project facts are shared;/'
  _m L1b 's/per-developer state is local and gitignored/per-developer state is local/'
  _m L2 's/Keep one shared, checked-in `CLAUDE.md`/Keep a shared `CLAUDE.md`/'
  _m L3a 's/are additive: when/apply: when/'
  _m L3b 's/the committed instructions remain authoritative/the committed instructions usually win/'
  _m L4a 's/seeds or extends the project-root `.gitignore` append-only and/seeds the project-root `.gitignore` and/'
  _m L4b 's/ignores specific files under/ignores files under/'
  _m L5a 's/is not inherited:/is inherited:/'
  _m L5b "s/each child's own \`feedback:\` block governs/the coordinator's block governs/"
  _m L6a 's/links only an existing/links an existing/'
  _m L6b 's/is never linked, and/is linked too, and/'
  _m L7a 's/is written only while `workers.roster` is on/is written when the roster is on/'
  _m L7b 's/on every install, gate or no gate/on most installs/'
  _m L8a 's/ — still project layer, just short —/ —/'
  _m L8b 's/is never a stub/is a stub/'
  pass "F04_R7_cl_sentences"
}
F04_R7_cl_no_over_claims() {
  _bad="$(cl_over_claims "$ROOT/$CL_H")"
  [ -z "$_bad" ] || fail "F04 R7: docs/CONFIG-LAYERING.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f47d"; mkdir -p "$T/f47d"
  for _m in 'Each developer keeps ONE CLAUDE.MD PER DEVELOPER.' 'A personal file overrides the project.' 'A local file wins.' 'It ignores every ignored file.' \
            'The installer ignores the whole .claude/.' 'A child inherits feedback.' '(E30-F01)' '(E32-F01)' 'Two ignores sit outside the list.'; do
    { cat "$ROOT/$CL_H"; printf '\n%s\n' "$_m"; } > "$T/f47d/m.md"
    [ -n "$(cl_over_claims "$T/f47d/m.md")" ] || fail "F04 R7: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$CL_H"; printf '\n```text\none CLAUDE.md per developer overrides the project local file wins every ignored file ignores the whole inherits feedback E30-F01 E32-F01 Two ignores\n```\n'; } > "$T/f47d/m.md"
  [ -z "$(cl_over_claims "$T/f47d/m.md")" ] || fail "F04 R7: the over-claim check flags text inside a fence"
  pass "F04_R7_cl_no_over_claims"
}

# F04_R9 — agent, store, seed and installer citations name the counterpart. um_code_problems <root> lets a mirror be scanned.
um_code_problems() {
  for _f in agents/architect.md agents/orchestrator.md store/local.md harness.config.yaml umbrella.manifest.example.yaml; do
    grep -qF 'docs/UMBRELLA.md' "$1/$_f" && echo "$_f still cites docs/UMBRELLA.md"
    grep -qF 'docs/agents/UMBRELLA.md' "$1/$_f" || echo "$_f does not cite docs/agents/UMBRELLA.md"
  done
  _i="$1/harness-install.sh"
  [ "$(grep -cF 'docs/UMBRELLA.md' "$_i")" -eq 2 ] || echo "harness-install.sh does not hold docs/UMBRELLA.md on exactly two lines"
  grep -F 'docs/UMBRELLA.md' "$_i" | grep -qF 'see .harness/docs/UMBRELLA.md, then run /sdd-next' || echo "harness-install.sh: the printed coordinator hint no longer names docs/UMBRELLA.md"
  grep -F 'docs/UMBRELLA.md' "$_i" | grep -qF 'See docs/UMBRELLA.md\n' || echo "harness-install.sh: the telemetry comment printf no longer ends See docs/UMBRELLA.md"
  [ "$(grep -cF 'docs/CONFIG-LAYERING.md' "$_i")" -eq 1 ] || echo "harness-install.sh does not hold docs/CONFIG-LAYERING.md on exactly one line"
  grep -F 'docs/CONFIG-LAYERING.md' "$_i" | grep -qF '(see .harness/docs/CONFIG-LAYERING.md)' || echo "harness-install.sh: the printed .gitignore header no longer names docs/CONFIG-LAYERING.md"
  grep -qF 'See docs/agents/UMBRELLA.md -> "Migrating an existing child".' "$_i" || echo "harness-install.sh: the usage line does not name docs/agents/UMBRELLA.md"
  grep -qxF '  # .harness/docs/agents/CONFIG-LAYERING.md.' "$_i" || echo "harness-install.sh: the Full model comment does not name .harness/docs/agents/CONFIG-LAYERING.md"
  [ "$(grep -cF 'docs/agents/UMBRELLA.md' "$_i")" -eq 8 ] || echo "harness-install.sh does not hold docs/agents/UMBRELLA.md on exactly eight lines"
  return 0
}
F04_R9_code_citations() {
  _bad="$(um_code_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F04 R9: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f49"; mkdir -p "$T/f49/agents" "$T/f49/store"
         cp "$ROOT/harness-install.sh" "$ROOT/harness.config.yaml" "$ROOT/umbrella.manifest.example.yaml" "$T/f49/"
         cp "$ROOT/agents/architect.md" "$ROOT/agents/orchestrator.md" "$T/f49/agents/"; cp "$ROOT/store/local.md" "$T/f49/store/"; }
  _x() { sed "$2" "$T/f49/$3" > "$T/f49/n" && mv "$T/f49/n" "$T/f49/$3"; }
  _w; _x r 's#docs/agents/UMBRELLA\.md#docs/UMBRELLA.md#' agents/architect.md
  um_code_problems "$T/f49" | grep -qF 'agents/architect.md still cites' || fail "F04 R9: the check misses a reverted agents/architect.md citation"
  _w; _x r 's#docs/agents/UMBRELLA\.md → Manifest reference#docs/UMBRELLA.md → Manifest reference#' harness.config.yaml
  um_code_problems "$T/f49" | grep -qF 'harness.config.yaml still cites' || fail "F04 R9: the check misses a reverted harness.config.yaml line"
  _w; _x r 's#See docs/agents/UMBRELLA\.md -> "Migrating#See docs/UMBRELLA.md -> "Migrating#' harness-install.sh
  um_code_problems "$T/f49" | grep -qF 'exactly two lines' || fail "F04 R9: the check misses a reverted installer usage line"
  _w; _x r 's#see \.harness/docs/UMBRELLA\.md, then#see .harness/docs/agents/UMBRELLA.md, then#' harness-install.sh
  um_code_problems "$T/f49" | grep -qF 'printed coordinator hint' || fail "F04 R9: the check misses a re-pointed printed coordinator hint"
  _w; _x r 's#^  \# \.harness/docs/agents/CONFIG-LAYERING\.md\.$#  \# .harness/docs/CONFIG-LAYERING.md.#' harness-install.sh
  um_code_problems "$T/f49" | grep -qF 'exactly one line' || fail "F04 R9: the check misses a reverted Full model comment"
  pass "F04_R9_code_citations"
}

# F04_R10 — sibling-doc citations re-point. um_sibling_problems <root> lets a mirror be scanned.
um_sibling_problems() {
  for _f in docs/RATIONALE.md; do
    grep -qF 'docs/UMBRELLA.md' "$1/$_f" && echo "$_f still cites docs/UMBRELLA.md"
    grep -qF 'docs/CONFIG-LAYERING.md' "$1/$_f" && echo "$_f still cites docs/CONFIG-LAYERING.md"
  done
  grep -qF '[`docs/agents/UMBRELLA.md`](agents/UMBRELLA.md)' "$1/docs/RATIONALE.md" || echo "docs/RATIONALE.md: the D11 ledger row does not carry the UMBRELLA counterpart link"
  grep -qF '[`docs/agents/CONFIG-LAYERING.md`](agents/CONFIG-LAYERING.md)' "$1/docs/RATIONALE.md" || echo "docs/RATIONALE.md: the D13 ledger row does not carry the CONFIG-LAYERING counterpart link"
  for _s in promoting-a-single-install-to-a-coordinator shared-spec-repository-opt-in migrating-an-existing-child---thin; do
    grep -qF "(UMBRELLA.md#$_s)" "$1/docs/agents/INSTALL.md" || echo "docs/agents/INSTALL.md does not link UMBRELLA.md#$_s"
  done
  grep -qF '(../UMBRELLA.md#' "$1/docs/agents/INSTALL.md" && echo "docs/agents/INSTALL.md: a stale ../UMBRELLA.md# anchor remains"
  grep -qF '(../UMBRELLA.md)' "$1/docs/agents/INSTALL.md" || echo "docs/agents/INSTALL.md lost its plain (../UMBRELLA.md) link"
  grep -qF '(../CONFIG-LAYERING.md)' "$1/docs/agents/INSTALL.md" || echo "docs/agents/INSTALL.md lost its plain (../CONFIG-LAYERING.md) link"
  grep -qF 'See `docs/UMBRELLA.md`.' "$1/docs/agents/README.md" || echo "docs/agents/README.md lost its plain UMBRELLA pointer"
  grep -qF 'See `docs/CONFIG-LAYERING.md`.' "$1/docs/agents/README.md" || echo "docs/agents/README.md lost its plain CONFIG-LAYERING pointer"
  for _f in docs/INSTALL.md docs/README.md; do
    grep -qF 'UMBRELLA.md](' "$1/$_f" || echo "$_f lost its plain UMBRELLA.md link"
    grep -qF 'CONFIG-LAYERING.md](' "$1/$_f" || echo "$_f lost its plain CONFIG-LAYERING.md link"
  done
  for _f in README.md docs/INSTALL.md docs/README.md; do
    grep -qF 'agents/UMBRELLA.md' "$1/$_f" && echo "$_f was re-pointed at the UMBRELLA counterpart"
    grep -qF 'agents/CONFIG-LAYERING.md' "$1/$_f" && echo "$_f was re-pointed at the CONFIG-LAYERING counterpart"
  done
  return 0
}
F04_R10_sibling_citations() {
  _bad="$(um_sibling_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F04 R10: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f410"; mkdir -p "$T/f410"; cp "$ROOT/README.md" "$T/f410/"; cp -R "$ROOT/docs" "$T/f410/docs"; }
  _x() { sed "$1" "$T/f410/$2" > "$T/f410/n" && mv "$T/f410/n" "$T/f410/$2"; }
  _w; _x 's#\[`docs/agents/UMBRELLA\.md`\](agents/UMBRELLA\.md)#[`docs/UMBRELLA.md`](UMBRELLA.md)#' docs/RATIONALE.md
  um_sibling_problems "$T/f410" | grep -qF 'docs/RATIONALE.md' || fail "F04 R10: the check misses a reverted D11 ledger row"
  _w; _x 's#\[`docs/agents/CONFIG-LAYERING\.md`\](agents/CONFIG-LAYERING\.md)#[`docs/CONFIG-LAYERING.md`](CONFIG-LAYERING.md)#' docs/RATIONALE.md
  um_sibling_problems "$T/f410" | grep -qF 'D13 ledger row' || fail "F04 R10: the check misses a reverted D13 ledger row"
  _w; _x 's#(UMBRELLA\.md\#shared-spec-repository-opt-in)#(../UMBRELLA.md\#shared-spec-repository-opt-in)#' docs/agents/INSTALL.md
  um_sibling_problems "$T/f410" | grep -qF 'docs/agents/INSTALL.md' || fail "F04 R10: the check misses a reverted docs/agents/INSTALL.md anchor"
  _w; _x 's#(\.\./UMBRELLA\.md)#(UMBRELLA.md)#' docs/agents/INSTALL.md
  um_sibling_problems "$T/f410" | grep -qF 'lost its plain (../UMBRELLA.md)' || fail "F04 R10: the check misses a re-pointed plain INSTALL link"
  _w; _x 's#UMBRELLA\.md\](UMBRELLA\.md)#UMBRELLA.md](agents/UMBRELLA.md)#' docs/README.md
  um_sibling_problems "$T/f410" | grep -qF 'docs/README.md' || fail "F04 R10: the check misses a re-pointed docs/README.md link"
  _w; _x 's#See `docs/UMBRELLA\.md`\.#See `docs/agents/UMBRELLA.md`.#' docs/agents/README.md
  um_sibling_problems "$T/f410" | grep -qF 'docs/agents/README.md' || fail "F04 R10: the check misses a re-pointed docs/agents/README.md pointer"
  pass "F04_R10_sibling_citations"
}

# F04_R12 — release: a CHANGELOG heading equals the runtime VERSION, and the section naming E39-F04 and the four
# doc paths sits one MINOR (patch 0) above the section below it (the shared changelog_problem helper).
F04_R12_version_and_changelog() {
  _cur="$(cat "$ROOT/VERSION")"
  grep -qF "## [$_cur]" "$ROOT/CHANGELOG.md" || fail "F04 R12: CHANGELOG has no '## [$_cur]' section for the runtime VERSION"
  _p="$(changelog_problem "$ROOT/CHANGELOG.md" E39-F04 docs/agents/UMBRELLA.md docs/UMBRELLA.md docs/agents/CONFIG-LAYERING.md docs/CONFIG-LAYERING.md)"
  [ -z "$_p" ] || fail "F04 R12: $_p"
  sed 's#docs/agents/CONFIG-LAYERING\.md#docs/agents/GONE.md#g' "$ROOT/CHANGELOG.md" > "$T/f412a.md"
  cmp -s "$ROOT/CHANGELOG.md" "$T/f412a.md" && fail "F04 R12: setup: the path mutant did not apply"
  [ -n "$(changelog_problem "$T/f412a.md" E39-F04 docs/agents/UMBRELLA.md docs/UMBRELLA.md docs/agents/CONFIG-LAYERING.md docs/CONFIG-LAYERING.md)" ] || fail "F04 R12: the changelog check misses a section without docs/agents/CONFIG-LAYERING.md"
  _fv="$(awk '/^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { v = $2; gsub(/[][]/, "", v); sec = v } /E39-F04/ { print sec; exit }' "$ROOT/CHANGELOG.md")"
  [ -n "$_fv" ] || fail "F04 R12: no CHANGELOG section names E39-F04"
  sed "s/^## \[$_fv\]/## [${_fv%.*}.1]/" "$ROOT/CHANGELOG.md" > "$T/f412b.md"
  grep -qF "## [${_fv%.*}.1]" "$T/f412b.md" || fail "F04 R12: setup: the PATCH mutant did not apply"
  [ -n "$(changelog_problem "$T/f412b.md" E39-F04 docs/agents/UMBRELLA.md docs/UMBRELLA.md docs/agents/CONFIG-LAYERING.md docs/CONFIG-LAYERING.md)" ] || fail "F04 R12: the changelog check misses a PATCH-step E39-F04 section"
  pass "F04_R12_version_and_changelog"
}

# ---------------------------------------------------------------- E39-F05 — SPEC-FORMAT split, HARNESS fold, ABLATION trim, BASELINE archive
# Rows named F05_R<n>_<slug>; <n> is the E39-F05 spec's R-id. Rows that read a doc take a root or a
# file so a mutant copy under $T can be scanned; none reads VERSION as a literal or diffs main.
SF_H="docs/SPEC-FORMAT.md"
SF_A="docs/agents/SPEC-FORMAT.md"
HA_H="docs/HARNESS.md"
HA_A="docs/agents/HARNESS.md"
BL_A="docs/history/BASELINE-0.78.1.md"
SF_ANNOUNCE='> For agents — exact contracts; the human guide is [docs/SPEC-FORMAT.md](../SPEC-FORMAT.md).'
HA_ANNOUNCE='> For agents — exact contracts; the human guide is [docs/HARNESS.md](../HARNESS.md).'

# F05_R1 — the SPEC-FORMAT counterpart: announcement after the base H1, the base headings in base order.
F05_R1_counterpart_announcement() {
  _bad="$(um_announce_problem "$ROOT/$SF_A" '# The Spec Format' "$SF_ANNOUNCE")"
  [ -z "$_bad" ] || fail "F05 R1: docs/agents/SPEC-FORMAT.md: $_bad"
  rm -rf "$T/f51"; mkdir -p "$T/f51"
  sed 's/the human guide is/the human guide:/' "$ROOT/$SF_A" > "$T/f51/m.md"
  cmp -s "$ROOT/$SF_A" "$T/f51/m.md" && fail "F05 R1: setup: the mutant did not apply"
  [ -n "$(um_announce_problem "$T/f51/m.md" '# The Spec Format' "$SF_ANNOUNCE")" ] || fail "F05 R1: the check misses a reworded announcement"
  pass "F05_R1_counterpart_announcement"
}
SF_HEADS='# The Spec Format
## The hierarchy: Product → Epic → Feature
### IDs and traceability
## The four files
## EARS — the requirement syntax
### Writing good EARS
## Tasks — red/green pairs per requirement
## Plan rows cite an R-id or an ADR
## Architecture alignment — cite the ADRs you touch
## Implementation readiness — every named path resolves
## Frontmatter (machine-readable state)'
sf_heads_problem() { [ "$(unfenced "$1" | grep '^#')" = "$SF_HEADS" ] || echo "the headings are not the 11 base headings in base order"; return 0; }
F05_R1_counterpart_headings_in_order() {
  _bad="$(sf_heads_problem "$ROOT/$SF_A")"
  [ -z "$_bad" ] || fail "F05 R1: docs/agents/SPEC-FORMAT.md: $_bad"
  [ "$(printf '%s\n' "$SF_HEADS" | wc -l | tr -d ' ')" -eq 11 ] || fail "F05 R1: setup: the expected list is not 11 headings"
  rm -rf "$T/f52"; mkdir -p "$T/f52"
  awk '/^## The four files$/ { print "## EARS — the requirement syntax"; next } /^## EARS — the requirement syntax$/ { print "## The four files"; next } { print }' "$ROOT/$SF_A" > "$T/f52/a.md"
  cmp -s "$ROOT/$SF_A" "$T/f52/a.md" && fail "F05 R1: setup: the swap mutant did not apply"
  [ -n "$(sf_heads_problem "$T/f52/a.md")" ] || fail "F05 R1: the check misses two swapped headings"
  # unfence one markdown example: its `## Deferred` line then reads as a heading (fenced ones are not counted today)
  grep -qE '^```markdown$' "$ROOT/$SF_A" || fail "F05 R1: setup: the counterpart has no markdown fence"
  awk '/^```markdown$/ { d++ } d == 2 && /^```(markdown)?$/ { if ($0 == "```") d = 3; next } { print }' "$ROOT/$SF_A" > "$T/f52/b.md"
  cmp -s "$ROOT/$SF_A" "$T/f52/b.md" && fail "F05 R1: setup: the unfence mutant did not apply"
  [ -n "$(sf_heads_problem "$T/f52/b.md")" ] || fail "F05 R1: the check misses the ## lines of an unfenced markdown example"
  pass "F05_R1_counterpart_headings_in_order"
}

# F05_R2 — the HARNESS counterpart: announcement, the 5 base headings, eight retargeted link targets.
F05_R2_harness_counterpart_announcement() {
  _bad="$(um_announce_problem "$ROOT/$HA_A" '# What a harness is (and why this one is built this way)' "$HA_ANNOUNCE")"
  [ -z "$_bad" ] || fail "F05 R2: docs/agents/HARNESS.md: $_bad"
  rm -rf "$T/f53"; mkdir -p "$T/f53"
  sed 's/the human guide is/the human guide:/' "$ROOT/$HA_A" > "$T/f53/m.md"
  cmp -s "$ROOT/$HA_A" "$T/f53/m.md" && fail "F05 R2: setup: the mutant did not apply"
  [ -n "$(um_announce_problem "$T/f53/m.md" '# What a harness is (and why this one is built this way)' "$HA_ANNOUNCE")" ] || fail "F05 R2: the check misses a reworded announcement"
  pass "F05_R2_harness_counterpart_announcement"
}
HA_HEADS='# What a harness is (and why this one is built this way)
## The four components
## The five principles this harness enforces
## The commands this harness ships
## Where the ideas come from'
ha_heads_problem() { [ "$(unfenced "$1" | grep '^#')" = "$HA_HEADS" ] || echo "the headings are not the 5 base headings in base order"; return 0; }
F05_R2_harness_counterpart_headings_in_order() {
  _bad="$(ha_heads_problem "$ROOT/$HA_A")"
  [ -z "$_bad" ] || fail "F05 R2: docs/agents/HARNESS.md: $_bad"
  rm -rf "$T/f54"; mkdir -p "$T/f54"
  awk '/^## The four components$/ { print "## The five principles this harness enforces"; next } /^## The five principles this harness enforces$/ { print "## The four components"; next } { print }' "$ROOT/$HA_A" > "$T/f54/a.md"
  cmp -s "$ROOT/$HA_A" "$T/f54/a.md" && fail "F05 R2: setup: the swap mutant did not apply"
  [ -n "$(ha_heads_problem "$T/f54/a.md")" ] || fail "F05 R2: the check misses two swapped headings"
  sed 's/^## Where the ideas come from$/## Sources/' "$ROOT/$HA_A" > "$T/f54/b.md"
  cmp -s "$ROOT/$HA_A" "$T/f54/b.md" && fail "F05 R2: setup: the rename mutant did not apply"
  [ -n "$(ha_heads_problem "$T/f54/b.md")" ] || fail "F05 R2: the check misses a renamed heading"
  pass "F05_R2_harness_counterpart_headings_in_order"
}
# ha_retarget_problems <file> — the eight retargets hold, nothing is restored, every target resolves from
# docs/agents/, and the phrases the re-pointed suites read are still in the file.
ha_retarget_problems() {
  _ban='agents/ ../specs/ RATIONALE.md WORKFLOW.md INSTALL.md'
  _need='../RATIONALE.md ../WORKFLOW.md ../INSTALL.md INSTALL.md#retiring-gemini ../../specs/product.md'
  _t="$(link_targets "$1")"
  for _b in $_ban; do
    case "$_b" in
      agents/|../specs/) printf '%s\n' "$_t" | awk -v b="$_b" 'index($0, b) == 1 { f = 1 } END { exit !f }' && echo "a target still starts $_b" ;;
      *) printf '%s\n' "$_t" | grep -qxF -- "$_b" && echo "a target still equals $_b" ;;
    esac
  done
  for _n in $_need; do
    printf '%s\n' "$_t" | grep -qxF -- "$_n" || echo "target $_n is absent"
  done
  for _x in $(printf '%s\n' "$_t" | grep -vE '^(#|https?:|mailto:)' | sed 's/#.*//' | sort -u); do
    [ -e "$(dirname "$1")/$_x" ] || echo "target $_x does not resolve from docs/agents/"
  done
  for _p in '/sdd-pr-loop' 'Codex GitHub App' 'opt-in' '.pi/agents' 'pi-dispatch.sh' '/trust' '$sdd-' '.agents/skills' 'legacy' 'explicit' 'ownership'; do
    grep -qF -- "$_p" "$1" || echo "the phrase '$_p' is absent"
  done
  return 0
}
F05_R2_harness_counterpart_retargets() {
  _bad="$(ha_retarget_problems "$ROOT/$HA_A")"
  [ -z "$_bad" ] || fail "F05 R2: docs/agents/HARNESS.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f55"; mkdir -p "$T/f55"
  _m() { sed "$2" "$ROOT/$HA_A" > "$T/f55/m.md"
         cmp -s "$ROOT/$HA_A" "$T/f55/m.md" && fail "F05 R2: setup: the $1 mutant did not apply"
         _o="$(ha_retarget_problems "$T/f55/m.md")"; printf '%s\n' "$_o" | grep -qF -- "$3" || fail "F05 R2: the check misses the $1 mutant"; }
  _m 'RATIONALE' 's#(\.\./RATIONALE\.md)#(RATIONALE.md)#' 'RATIONALE.md'
  _m 'agents/INSTALL' 's#(INSTALL\.md\#retiring-gemini)#(agents/INSTALL.md\#retiring-gemini)#' 'starts agents/'
  _m 'Codex GitHub App' 's/Codex GitHub App/Codex review app/g' 'Codex GitHub App'
  pass "F05_R2_harness_counterpart_retargets"
}

# F05_R3 — the archive. history_problems <root> [<registry>] reads <root>/docs/history/*.md: the archive's
# shape and links, that docs/README.md links every file there, and that the registry carries no entry under it.
BL_ANNOUNCE='> History — a dated record kept verbatim; it is not updated. Current layout and support are in [docs/INSTALL.md](../INSTALL.md).'
BL_HEADS='# Implemented baseline — 0.78.1
## Current implementation and validation
## Source checkout and installed projects
## Future direction — separate implementation work'
history_problems() {
  _hr="$1"; _reg="${2:-$HUMAN_DOCS}"; _a="$_hr/$BL_A"
  [ -f "$_a" ] || { echo "docs/history/BASELINE-0.78.1.md does not exist"; return 0; }
  [ ! -e "$_hr/docs/BASELINE-0.78.1.md" ] || echo "docs/BASELINE-0.78.1.md still exists"
  um_announce_problem "$_a" '# Implemented baseline — 0.78.1' "$BL_ANNOUNCE"
  [ "$(unfenced "$_a" | grep '^#')" = "$BL_HEADS" ] || echo "the archive headings are not the 4 base headings in base order"
  _t="$(link_targets "$_a")"
  for _n in ../INSTALL.md ../agents/INSTALL.md#layout--ownership ../../store/README.md ../../store/board-mirror.md; do
    printf '%s\n' "$_t" | grep -qxF -- "$_n" || echo "archive target $_n is absent"
  done
  printf '%s\n' "$_t" | awk 'index($0, "INSTALL.md") == 1 || index($0, "agents/") == 1 || index($0, "../store/") == 1 { f = 1 } END { exit !f }' && echo "an archive target is still the pre-move relative form"
  for _x in $(printf '%s\n' "$_t" | grep -vE '^(#|https?:|mailto:)' | sed 's/#.*//' | sort -u); do
    [ -e "$(dirname "$_a")/$_x" ] || echo "archive target $_x does not resolve from docs/history/"
  done
  for _h in "$_hr"/docs/history/*.md; do
    [ -f "$_h" ] || continue
    grep -qF "](history/$(basename "$_h"))" "$_hr/docs/README.md" || echo "docs/README.md does not link history/$(basename "$_h")"
  done
  for _e in $_reg; do
    case "$_e" in docs/history/*) echo "the registry carries the history entry $_e" ;; esac
  done
  return 0
}
F05_R3_history_archive() {
  _bad="$(history_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F05 R3: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f56"; mkdir -p "$T/f56"; cp -R "$ROOT/docs" "$T/f56/docs"; }
  _w; : > "$T/f56/docs/history/EXTRA.md"
  _o="$(history_problems "$T/f56")"; printf '%s\n' "$_o" | grep -qF 'history/EXTRA.md' || fail "F05 R3: the check misses an unlinked docs/history file"
  _w; _o="$(history_problems "$T/f56" "$HUMAN_DOCS docs/history/X.md:50:no")"
  printf '%s\n' "$_o" | grep -qF 'docs/history/X.md:50:no' || fail "F05 R3: the check misses a registry entry under docs/history/"
  _w; sed 's#(\.\./INSTALL\.md)#(INSTALL.md)#' "$T/f56/$BL_A" > "$T/f56/n" && mv "$T/f56/n" "$T/f56/$BL_A"
  _o="$(history_problems "$T/f56")"; printf '%s\n' "$_o" | grep -qF 'INSTALL.md' || fail "F05 R3: the check misses a restored INSTALL.md target"
  _w; sed 's/it is not updated/it is updated/' "$T/f56/$BL_A" > "$T/f56/n" && mv "$T/f56/n" "$T/f56/$BL_A"
  cmp -s "$ROOT/$BL_A" "$T/f56/$BL_A" && fail "F05 R3: setup: the blockquote mutant did not apply"
  _o="$(history_problems "$T/f56")"; printf '%s\n' "$_o" | grep -qF 'announcement' || fail "F05 R3: the check misses a reworded history blockquote"
  _w; mv "$T/f56/$BL_A" "$T/f56/docs/BASELINE-0.78.1.md"
  _o="$(history_problems "$T/f56")"; printf '%s\n' "$_o" | grep -qF 'does not exist' || fail "F05 R3: the check misses an archive left at docs/BASELINE-0.78.1.md"
  pass "F05_R3_history_archive"
}

# F05_R9 — each of the eleven suites of the coupling table cites its counterpart; tests/test_install.sh keeps
# the human path on exactly the installed-contract loop (SPEC-FORMAT) and that loop plus the installed pointer
# page's rationale-link check (HARNESS); the six SPEC-FORMAT suites hold no docs/SPEC-FORMAT.md and the three
# HARNESS suites hold no docs/HARNESS.md. <root> lets a mirror be scanned.
SF_SUITES="install adr_citation architect_adr plan_cite readiness_check stage_nfrs tasks_pairs"
HA_SUITES="install pi_agents pi_front pr_loop"
sf_suite_problems() {
  for _s in $SF_SUITES; do
    grep -qF 'docs/agents/SPEC-FORMAT.md' "$1/tests/test_$_s.sh" || echo "tests/test_$_s.sh does not cite docs/agents/SPEC-FORMAT.md"
  done
  for _s in $HA_SUITES; do
    grep -qF 'docs/agents/HARNESS.md' "$1/tests/test_$_s.sh" || echo "tests/test_$_s.sh does not cite docs/agents/HARNESS.md"
  done
  for _s in adr_citation architect_adr plan_cite readiness_check stage_nfrs tasks_pairs; do
    grep -qF 'docs/SPEC-FORMAT.md' "$1/tests/test_$_s.sh" && echo "tests/test_$_s.sh still cites docs/SPEC-FORMAT.md"
  done
  for _s in pi_agents pi_front pr_loop; do
    grep -qF 'docs/HARNESS.md' "$1/tests/test_$_s.sh" && echo "tests/test_$_s.sh still cites docs/HARNESS.md"
  done
  [ "$(grep -cF 'docs/SPEC-FORMAT.md' "$1/tests/test_install.sh")" -eq 1 ] || echo "tests/test_install.sh does not hold docs/SPEC-FORMAT.md on exactly one line"
  [ "$(grep -cF 'docs/HARNESS.md' "$1/tests/test_install.sh")" -eq 2 ] || echo "tests/test_install.sh does not hold docs/HARNESS.md on exactly two lines"
  return 0
}
F05_R9_suites_cite_counterparts() {
  _bad="$(sf_suite_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F05 R9: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f59"; mkdir -p "$T/f59/tests"; cp "$ROOT"/tests/test_*.sh "$T/f59/tests/"; }
  _w; sed 's#docs/agents/SPEC-FORMAT\.md#docs/SPEC-FORMAT.md#g' "$T/f59/tests/test_adr_citation.sh" > "$T/f59/n" && mv "$T/f59/n" "$T/f59/tests/test_adr_citation.sh"
  cmp -s "$ROOT/tests/test_adr_citation.sh" "$T/f59/tests/test_adr_citation.sh" && fail "F05 R9: setup: the SPF= mutant did not apply"
  _o="$(sf_suite_problems "$T/f59")"; printf '%s\n' "$_o" | grep -qF 'test_adr_citation.sh' || fail "F05 R9: the check misses a suite reverted to docs/SPEC-FORMAT.md"
  _w; sed 's#\(\[ -f "\$T/\.harness/\)docs/HARNESS\.md"#\1docs/agents/HARNESS.md"#; s#"\$T/\.harness/docs/HARNESS\.md"#"$T/.harness/docs/agents/HARNESS.md"#' "$T/f59/tests/test_install.sh" > "$T/f59/n" && mv "$T/f59/n" "$T/f59/tests/test_install.sh"
  cmp -s "$ROOT/tests/test_install.sh" "$T/f59/tests/test_install.sh" && fail "F05 R9: setup: the line-807 mutant did not apply"
  _o="$(sf_suite_problems "$T/f59")"; printf '%s\n' "$_o" | grep -qF 'exactly two lines' || fail "F05 R9: the check misses a re-pointed pointer-page check in test_install.sh"
  _w; printf '# see docs/HARNESS.md\n' >> "$T/f59/tests/test_pr_loop.sh"
  _o="$(sf_suite_problems "$T/f59")"; printf '%s\n' "$_o" | grep -qF 'test_pr_loop.sh still cites' || fail "F05 R9: the check misses a stray docs/HARNESS.md in test_pr_loop.sh"
  _w; printf '# see docs/SPEC-FORMAT.md\n' >> "$T/f59/tests/test_install.sh"
  _o="$(sf_suite_problems "$T/f59")"; printf '%s\n' "$_o" | grep -qF 'exactly one line' || fail "F05 R9: the check misses a second docs/SPEC-FORMAT.md line in test_install.sh"
  pass "F05_R9_suites_cite_counterparts"
}

# F05_R4 — the human SPEC-FORMAT's shape (the slice-2 shape_problems helper with this slice's lists), and the
# budget of 120 through the slice-1 lint_budget.
HUMAN_SF_HEADS='## Product, epic, feature
## The four files
## Writing a requirement
## Tasks come in pairs
## What the lints check
## Frontmatter
## Further reading'
HUMAN_SF_ANCHORS='agents/SPEC-FORMAT.md#the-hierarchy-product--epic--feature
agents/SPEC-FORMAT.md#the-four-files
agents/SPEC-FORMAT.md#ears--the-requirement-syntax
agents/SPEC-FORMAT.md#tasks--redgreen-pairs-per-requirement
agents/SPEC-FORMAT.md#plan-rows-cite-an-r-id-or-an-adr
agents/SPEC-FORMAT.md#architecture-alignment--cite-the-adrs-you-touch
agents/SPEC-FORMAT.md#implementation-readiness--every-named-path-resolves
agents/SPEC-FORMAT.md#frontmatter-machine-readable-state'
F05_R4_specformat_shape() {
  [ -f "$ROOT/$SF_H" ] || fail "F05 R4: docs/SPEC-FORMAT.md does not exist"
  _bad="$(shape_problems "$ROOT/$SF_H" "$HUMAN_SF_HEADS" "$HUMAN_SF_ANCHORS" SPEC-FORMAT.md)"
  [ -z "$_bad" ] || fail "F05 R4: docs/SPEC-FORMAT.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  [ "$(printf '%s\n' "$HUMAN_SF_ANCHORS" | wc -l | tr -d ' ')" -eq 8 ] || fail "F05 R4: setup: the anchor list is not 8 entries"
  # mutants on private copies: each must be reported
  rm -rf "$T/f54s"; mkdir -p "$T/f54s/docs"; DOCS_DIR="$T/f54s/docs"
  sed 's/^## Tasks come in pairs$/## Tasks/' "$ROOT/$SF_H" > "$T/f54s/docs/a.md"
  cmp -s "$ROOT/$SF_H" "$T/f54s/docs/a.md" && fail "F05 R4: setup: the rename mutant did not apply"
  [ -n "$(shape_problems "$T/f54s/docs/a.md" "$HUMAN_SF_HEADS" "$HUMAN_SF_ANCHORS" SPEC-FORMAT.md)" ] || fail "F05 R4: the shape check misses a renamed ## heading"
  grep -vF '#frontmatter-machine-readable-state' "$ROOT/$SF_H" > "$T/f54s/docs/b.md"
  cmp -s "$ROOT/$SF_H" "$T/f54s/docs/b.md" && fail "F05 R4: setup: the anchor mutant did not apply"
  [ -n "$(shape_problems "$T/f54s/docs/b.md" "$HUMAN_SF_HEADS" "$HUMAN_SF_ANCHORS" SPEC-FORMAT.md)" ] || fail "F05 R4: the shape check misses a dropped further-reading anchor"
  { cat "$ROOT/$SF_H"; printf '\n[x](../AGENTS.md)\n'; } > "$T/f54s/docs/c.md"
  cp "$ROOT/AGENTS.md" "$T/f54s/AGENTS.md"
  _o="$(shape_problems "$T/f54s/docs/c.md" "$HUMAN_SF_HEADS" "$HUMAN_SF_ANCHORS" SPEC-FORMAT.md)"
  printf '%s\n' "$_o" | grep -qF 'leaves docs/' || fail "F05 R4: the shape check misses a link that leaves docs/"
  { printf '# One feature\n'; for _i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do echo; done; sed -n '2,$p' "$ROOT/$SF_H" | grep -vF '](agents/SPEC-FORMAT.md)'; printf '\n[agents](agents/SPEC-FORMAT.md)\n'; } > "$T/f54s/docs/d.md"
  _o="$(shape_problems "$T/f54s/docs/d.md" "$HUMAN_SF_HEADS" "$HUMAN_SF_ANCHORS" SPEC-FORMAT.md)"
  printf '%s\n' "$_o" | grep -qF 'first 15 lines' || fail "F05 R4: the shape check misses a counterpart link past line 15"
  DOCS_DIR="$ROOT/docs"
  # budget 120 (the registry entry's number) through the slice-1 helper
  [ "$(nlines "$ROOT/$SF_H")" -le 120 ] || fail "F05 R4: docs/SPEC-FORMAT.md exceeds 120 lines"
  { cat "$ROOT/$SF_H"; yes x | head -n 121; } > "$T/f54s/e.md"
  lint_budget "$T/f54s/e.md" 120 && fail "F05 R4: lint_budget accepts a doc over 120 lines"
  pass "F05_R4_specformat_shape"
}

# F05_R11 — the registry entries, the two index rows pairing the paths and the history paragraph.
F05_R11_registry_and_index() {
  _reg() { printf '%s\n' "$HUMAN_DOCS" | tr ' ' '\n' | grep -qxF "$1"; }
  _reg 'docs/SPEC-FORMAT.md:120:yes' || fail "F05 R11: HUMAN_DOCS lacks the entry docs/SPEC-FORMAT.md:120:yes"
  _reg 'docs/HARNESS.md:20:no' || fail "F05 R11: HUMAN_DOCS lacks the entry docs/HARNESS.md:20:no"
  _reg 'docs/ABLATION.md:100:yes' || fail "F05 R11: HUMAN_DOCS lacks the entry docs/ABLATION.md:100:yes"
  index_rows "$AGENTS_README" | awk '$1 == "docs/SPEC-FORMAT.md" && $2 == "docs/agents/SPEC-FORMAT.md" { f = 1 } END { exit !f }' ||
    fail "F05 R11: ## Index has no row pairing docs/SPEC-FORMAT.md with docs/agents/SPEC-FORMAT.md"
  index_rows "$AGENTS_README" | awk '$1 == "docs/HARNESS.md" && $2 == "docs/agents/HARNESS.md" { f = 1 } END { exit !f }' ||
    fail "F05 R11: ## Index has no row pairing docs/HARNESS.md with docs/agents/HARNESS.md"
  slice "$AGENTS_README" "## Index" | folded | grep -qF 'Archived records live in `docs/history/`' ||
    fail "F05 R11: ## Index lacks the history paragraph naming docs/history/"
  slice "$AGENTS_README" "## Index" | grep -qF '[BASELINE-0.78.1.md](../history/BASELINE-0.78.1.md)' ||
    fail "F05 R11: the history paragraph does not link ../history/BASELINE-0.78.1.md"
  pass "F05_R11_registry_and_index"
}

# F05_R11 — sibling-doc citations re-point (D2). sf_sibling_problems <root> lets a mirror be scanned.
sf_sibling_problems() {
  grep -qF 'docs/SPEC-FORMAT.md' "$1/docs/RATIONALE.md" && echo "docs/RATIONALE.md still cites docs/SPEC-FORMAT.md"
  grep -qF '[`docs/agents/SPEC-FORMAT.md`](agents/SPEC-FORMAT.md)' "$1/docs/RATIONALE.md" || echo "docs/RATIONALE.md: the D1 ledger row does not carry the SPEC-FORMAT counterpart link"
  grep -qF 'docs/ABLATION.md' "$1/docs/RATIONALE.md" || echo "docs/RATIONALE.md lost its docs/ABLATION.md token"
  grep -qF 'docs/SPEC-FORMAT.md' "$1/docs/agents/WORKFLOW.md" && echo "docs/agents/WORKFLOW.md still cites docs/SPEC-FORMAT.md"
  grep -qF 'grammar is `docs/agents/SPEC-FORMAT.md` → *Plan rows cite an R-id or an ADR*.' "$1/docs/agents/WORKFLOW.md" || echo "docs/agents/WORKFLOW.md: the title pointer does not name docs/agents/SPEC-FORMAT.md"
  for _f in docs/agents/README.md docs/agents/INSTALL.md; do
    grep -qF '(../history/BASELINE-0.78.1.md)' "$1/$_f" || echo "$_f does not link ../history/BASELINE-0.78.1.md"
    grep -qF '(../BASELINE-0.78.1.md)' "$1/$_f" && echo "$_f still links ../BASELINE-0.78.1.md"
  done
  grep -qF 'See `docs/SPEC-FORMAT.md`.' "$1/docs/agents/README.md" || echo "docs/agents/README.md lost its plain SPEC-FORMAT pointer"
  for _n in '](SPEC-FORMAT.md)' '](HARNESS.md)' '](ABLATION.md)' '](history/BASELINE-0.78.1.md)'; do
    grep -qF "$_n" "$1/docs/README.md" || echo "docs/README.md lacks the link $_n"
  done
  grep -qF '](BASELINE-0.78.1.md)' "$1/docs/README.md" && echo "docs/README.md still links ](BASELINE-0.78.1.md)"
  grep -qF '[SPEC-FORMAT.md](SPEC-FORMAT.md)' "$1/docs/CONCEPTS.md" || echo "docs/CONCEPTS.md lost its plain SPEC-FORMAT.md link"
  grep -qF '(SPEC-FORMAT.md)' "$1/docs/WORKFLOW.md" || echo "docs/WORKFLOW.md lost its plain SPEC-FORMAT.md link"
  return 0
}
F05_R11_sibling_citations() {
  _bad="$(sf_sibling_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F05 R11: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f511"; mkdir -p "$T/f511"; cp "$ROOT/README.md" "$T/f511/"; cp -R "$ROOT/docs" "$T/f511/docs"; }
  _x() { sed "$1" "$T/f511/$2" > "$T/f511/n" && mv "$T/f511/n" "$T/f511/$2"; cmp -s "$ROOT/$2" "$T/f511/$2" && fail "F05 R11: setup: the mutant on $2 did not apply"; return 0; }
  _w; _x 's#\[`docs/agents/SPEC-FORMAT\.md`\](agents/SPEC-FORMAT\.md)#[`docs/SPEC-FORMAT.md`](SPEC-FORMAT.md)#' docs/RATIONALE.md
  _o="$(sf_sibling_problems "$T/f511")"; printf '%s\n' "$_o" | grep -qF 'docs/RATIONALE.md' || fail "F05 R11: the check misses a reverted D1 ledger row"
  _w; _x 's#(\.\./history/BASELINE-0\.78\.1\.md)#(../BASELINE-0.78.1.md)#' docs/agents/INSTALL.md
  _o="$(sf_sibling_problems "$T/f511")"; printf '%s\n' "$_o" | grep -qF 'docs/agents/INSTALL.md' || fail "F05 R11: the check misses a reverted docs/agents/INSTALL.md link"
  _w; _x 's#\[SPEC-FORMAT\.md\](SPEC-FORMAT\.md)#[SPEC-FORMAT.md](agents/SPEC-FORMAT.md)#' docs/README.md
  _o="$(sf_sibling_problems "$T/f511")"; printf '%s\n' "$_o" | grep -qF 'docs/README.md' || fail "F05 R11: the check misses a re-pointed docs/README.md SPEC-FORMAT link"
  _w; _x 's#See `docs/SPEC-FORMAT\.md`\.#See `docs/agents/SPEC-FORMAT.md`.#' docs/agents/README.md
  _o="$(sf_sibling_problems "$T/f511")"; printf '%s\n' "$_o" | grep -qF 'plain SPEC-FORMAT pointer' || fail "F05 R11: the check misses a re-pointed docs/agents/README.md pointer"
  _w; _x 's#grammar is `docs/agents/SPEC-FORMAT\.md`#grammar is `docs/SPEC-FORMAT.md`#' docs/agents/WORKFLOW.md
  _o="$(sf_sibling_problems "$T/f511")"; printf '%s\n' "$_o" | grep -qF 'docs/agents/WORKFLOW.md' || fail "F05 R11: the check misses a reverted docs/agents/WORKFLOW.md title pointer"
  pass "F05_R11_sibling_citations"
}

# F05_R6 — the HARNESS pointer page. hp_accuracy_problems <file> pins sentences P1-P2 on the doc folded outside fences.
hp_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin P1 'context it reads[^.]{0,30}tools it may call[^.]{0,40}memory it keeps[^.]{0,60}verification'
  _pin P2 'model is the engine; the harness is the chassis'
}
hp_shape_problems() {
  [ "$(nlines "$1")" -le 20 ] || echo "exceeds 20 lines"
  [ "$(sed -n '1p' "$1")" = "# What a harness is" ] || echo "line 1 is not '# What a harness is'"
  sed -n '1,15p' "$1" | grep -qF '](agents/HARNESS.md)' || echo "no counterpart link within the first 15 lines"
  unfenced "$1" | grep -q '^## ' && echo "the page holds a ## heading"
  grep -q '^| D' "$1" && echo "the page holds a ledger row"
  for _l in '[CONCEPTS.md](CONCEPTS.md)' '[WORKFLOW.md](WORKFLOW.md)' '[rationale and deletion ledger](RATIONALE.md)'; do
    grep -qF -- "$_l" "$1" || echo "the page lacks the link $_l"
  done
  grep -qF '](agents/WORKFLOW.md)' "$1" && echo "the page links agents/WORKFLOW.md"
  hp_accuracy_problems "$1"
  return 0
}
F05_R6_harness_pointer_page() {
  [ -f "$ROOT/$HA_H" ] || fail "F05 R6: docs/HARNESS.md does not exist"
  _bad="$(hp_shape_problems "$ROOT/$HA_H")"
  [ -z "$_bad" ] || fail "F05 R6: docs/HARNESS.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f56h"; mkdir -p "$T/f56h"
  _m() { sed "$2" "$ROOT/$HA_H" > "$T/f56h/m.md"
         cmp -s "$ROOT/$HA_H" "$T/f56h/m.md" && fail "F05 R6: setup: the $1 mutant did not apply"
         _o="$(hp_shape_problems "$T/f56h/m.md")"; printf '%s\n' "$_o" | grep -qF -- "$3" || fail "F05 R6: the check misses the $1 mutant"; }
  _m 'rationale link' 's#(RATIONALE\.md)#(agents/RATIONALE.md)#' 'rationale and deletion ledger'
  _m 'P2' 's/the harness is$/the harness is not/; s/^the chassis\.$/the rest./' 'P2 missing'
  _m 'WORKFLOW link' 's#\[WORKFLOW\.md\](WORKFLOW\.md)#[WORKFLOW.md](agents/WORKFLOW.md)#' 'WORKFLOW.md'
  { cat "$ROOT/$HA_H"; printf '\n## Components\n'; } > "$T/f56h/n.md"
  _o="$(hp_shape_problems "$T/f56h/n.md")"; printf '%s\n' "$_o" | grep -qF 'a ## heading' || fail "F05 R6: the check misses an added ## heading"
  { cat "$ROOT/$HA_H"; printf '| D1 | x |\n'; } > "$T/f56h/o.md"
  _o="$(hp_shape_problems "$T/f56h/o.md")"; printf '%s\n' "$_o" | grep -qF 'ledger row' || fail "F05 R6: the check misses an added ledger row"
  { cat "$ROOT/$HA_H"; yes x | head -n 21; } > "$T/f56h/p.md"
  lint_budget "$T/f56h/p.md" 20 && fail "F05 R6: lint_budget accepts a page over 20 lines"
  pass "F05_R6_harness_pointer_page"
}

# F05_R5 — the human SPEC-FORMAT's hierarchy diagram, its sentences and the absent over-claims.
SF_DIAGRAM_TOKENS='specs/product.md
epic.md
.spec.md
.plan.md
.tasks.md
.tests.md
R1'
F05_R5_specformat_diagram() {
  _bad="$(diagram_problems "$ROOT/$SF_H" "## Product, epic, feature" "$SF_DIAGRAM_TOKENS" 'E01
F01
glossary.md')"
  [ -z "$_bad" ] || fail "F05 R5: docs/SPEC-FORMAT.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f55d"; mkdir -p "$T/f55d"
  _m() { sed "$2" "$ROOT/$SF_H" > "$T/f55d/m.md"
         cmp -s "$ROOT/$SF_H" "$T/f55d/m.md" && fail "F05 R5: setup: the $1 mutant did not apply"
         _o="$(diagram_problems "$T/f55d/m.md" "## Product, epic, feature" "$SF_DIAGRAM_TOKENS" 'E01
F01
glossary.md')"; printf '%s\n' "$_o" | grep -qF -- "$3" || fail "F05 R5: the check misses the $1 mutant"; }
  _m '.tests.md node' '/^    feature --> tests\[/d; s/ and the four spec files//' ".tests.md"
  _m 'graph' 's/^flowchart TD$/graph TD/' 'is not a flowchart'
  _m 'glossary prose' 's/`specs\/glossary\.md`/the vocabulary file/' 'glossary.md'
  awk '/^## Product, epic, feature$/ { print; print ""; print "```mermaid"; print "flowchart LR"; print "    x --> y"; print "```"; next } { print }' "$ROOT/$SF_H" > "$T/f55d/n.md"
  _o="$(diagram_problems "$T/f55d/n.md" "## Product, epic, feature" "$SF_DIAGRAM_TOKENS" 'E01
F01
glossary.md')"; printf '%s\n' "$_o" | grep -qF 'exactly one mermaid block' || fail "F05 R5: the check misses a second mermaid block"
  pass "F05_R5_specformat_diagram"
}
# sf_accuracy_problems <file> — pins S1-S9 on the doc folded outside fences (one- to three-token regexes; wording
# outside the regex is free, a dropped exception reds).
sf_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin S1 'A product holds epics, an epic holds features, and a feature owns the four files'
  _pin S2 '[Nn]ever renumber a shipped requirement[^.]{0,40}append'
  _pin S3 'one observable, testable behavior'
  _pin S3 'use .shall.'
  _pin S4 'four tables[^.]{0,160}cites a requirement or an ADR'
  _pin S4 'setup or verify task, which may cite none'
  _pin S4 'a plan row may cite an ADR instead, and a setup or verify task may cite none'
  _pin S5 'writes the failing test[^.]{0,80}RED'
  _pin S5 'minimal code[^.]{0,40}GREEN'
  _pin S5 'commits after each GREEN'
  _pin S6 '1 on a violation and 2 on a usage error'
  _pin S6 'Reviewer rejects on exit 1'
  _pin S6a 'rejects on a violation \(a file written before the lint existed is flagged instead\)'
  _pin S6b 'rejects on exit 1 \(a file written before the lint existed is flagged instead\)'
  _pin S7 'ignored, never flagged'
  _pin S7 'unless the files row creates, adds or deletes'
  _pin S8 '.ADRs touched: none.'
  _pin S8 'no architecture[^.]{0,80}not required[^.]{0,60}nothing is fabricated'
  _pin S9 'pending → spec-ready → in-progress → in-review → done'
  _pin S9 '.autonomous: true. may bypass the human approval gate'
}
F05_R5_specformat_sentences() {
  _bad="$(sf_accuracy_problems "$ROOT/$SF_H")"
  [ -z "$_bad" ] || fail "F05 R5: docs/SPEC-FORMAT.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f55s"; mkdir -p "$T/f55s"
  _m() { sed "$2" "$ROOT/$SF_H" > "$T/f55s/m.md"
         cmp -s "$ROOT/$SF_H" "$T/f55s/m.md" && fail "F05 R5: setup: the mutant for $1 did not apply"
         _o="$(sf_accuracy_problems "$T/f55s/m.md")"; printf '%s\n' "$_o" | grep -qF "$1 missing" || fail "F05 R5: the pin $1 survives its mutant"; }
  _m S1 's/owns the four files/owns four files/'
  _m S2 's/ — append a new one//'
  _m S3 's/use `shall` for/use `should` for/'
  _m S4 's/which may cite none/which is exempt/'
  _m S4 's/and a setup or verify task may cite none/and a setup task may cite none/'
  _m S5 's/commits after each GREEN/commits at the end/'
  _m S6 's/the Reviewer rejects on exit 1/the Reviewer may reject/'
  _m S6a 's/rejects on a violation (a file written before the lint existed is flagged instead)/rejects on a violation/'
  _m S6b 's/rejects on exit 1 (a file written before the lint existed is flagged instead)/rejects on exit 1/'
  _m S7 's/ignored, never flagged/rarely flagged/'
  _m S7 's/ unless the files row creates, adds or deletes//'
  _m S8 's/ and nothing is fabricated//'
  _m S9 's/`autonomous: true` may bypass the human approval gate/`autonomous: true` bypasses the human approval gate/'
  pass "F05_R5_specformat_sentences"
}
sf_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'one test per requirement' 'exactly one test' 'maps 1:1' 'the lint rejects' 'every spec carries' \
            'every task cites' 'every backticked repository path and symbol' 'decision 2' 'E36-F0' 'E37-F0'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F05_R5_specformat_no_over_claims() {
  _bad="$(sf_over_claims "$ROOT/$SF_H")"
  [ -z "$_bad" ] || fail "F05 R5: docs/SPEC-FORMAT.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f55v"; mkdir -p "$T/f55v"
  for _m in 'Each requirement has EXACTLY ONE TEST.' 'It keeps one test per requirement.' 'Each clause maps 1:1 to a test.' 'The lint rejects the spec.' \
            'Every spec carries the section.' 'Every task cites a requirement.' 'Every backticked repository path and symbol exists.' 'See decision 2.' '(E36-F04)' '(E37-F01)'; do
    { cat "$ROOT/$SF_H"; printf '\n%s\n' "$_m"; } > "$T/f55v/m.md"
    [ -n "$(sf_over_claims "$T/f55v/m.md")" ] || fail "F05 R5: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$SF_H"; printf '\n```text\none test per requirement exactly one test maps 1:1 the lint rejects every spec carries every task cites decision 2 E36-F0 E37-F0\n```\n'; } > "$T/f55v/m.md"
  [ -z "$(sf_over_claims "$T/f55v/m.md")" ] || fail "F05 R5: the over-claim check flags text inside a fence"
  pass "F05_R5_specformat_no_over_claims"
}

# F05_R7 — CONCEPTS gains ## What a harness is: placement, components diagram, sentence pins C1-C6, absent over-claims.
CO_H="docs/CONCEPTS.md"
CO_TOKENS='Context
Tools
Memory
Verification
model
init.sh'
co_section_problems() {
  [ "$(unfenced "$1" | grep '^## ' | sed -n '1p')" = "## What a harness is" ] || echo "## What a harness is is not the first ## heading"
  _hn="$(unfenced "$1" | grep -n '^## What a harness is$' | sed -n '1s/:.*//p')"; _ln="$(unfenced "$1" | grep -n '^## The loop$' | sed -n '1s/:.*//p')"
  { [ -n "$_hn" ] && [ -n "$_ln" ] && [ "$_hn" -lt "$_ln" ]; } || echo "## What a harness is does not precede ## The loop"
  diagram_problems "$1" "## What a harness is" "$CO_TOKENS" 'engine
chassis
Bash'
  _t="$(unfenced "$1" | folded)"
  printf '%s' "$_t" | grep -qF 'explains the format' || echo "the reworded sentence 'explains the format' is absent"
  printf '%s' "$_t" | grep -qF 'has the full format' && echo "'has the full format' is still present"
  return 0
}
F05_R7_concepts_harness_section() {
  _bad="$(co_section_problems "$ROOT/$CO_H")"
  [ -z "$_bad" ] || fail "F05 R7: docs/CONCEPTS.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f57"; mkdir -p "$T/f57"
  _m() { sed "$2" "$ROOT/$CO_H" > "$T/f57/m.md"
         cmp -s "$ROOT/$CO_H" "$T/f57/m.md" && fail "F05 R7: setup: the $1 mutant did not apply"
         _o="$(co_section_problems "$T/f57/m.md")"; printf '%s\n' "$_o" | grep -qF -- "$3" || fail "F05 R7: the check misses the $1 mutant"; }
  _m 'Memory node' '/^    memory\[/d' "'Memory'"
  _m 'graph' 's/^flowchart LR$/graph LR/' 'is not a flowchart'
  _m 'full format' 's/explains the format\./has the full format./' 'explains the format'
  # the section moved below ## The loop: cut it out and re-insert it before ## Gates
  awk '/^## What a harness is$/ { skip = 1 } /^## The loop$/ { skip = 0 } skip { held = held $0 "\n"; next } /^## Gates$/ { printf "%s", held } { print }' "$ROOT/$CO_H" > "$T/f57/n.md"
  cmp -s "$ROOT/$CO_H" "$T/f57/n.md" && fail "F05 R7: setup: the move mutant did not apply"
  _o="$(co_section_problems "$T/f57/n.md")"; printf '%s\n' "$_o" | grep -qF 'first ## heading' || fail "F05 R7: the check misses the section moved below ## The loop"
  pass "F05_R7_concepts_harness_section"
}
co_accuracy_problems() {
  _t="$(unfenced "$1" | folded)"
  _pin() { printf '%s' "$_t" | grep -qE -- "$2" || echo "$1 missing"; }
  _pin C1 'context it reads[^.]{0,30}tools it may call[^.]{0,40}memory it keeps[^.]{0,60}verification'
  _pin C2 'files that reference each other'
  _pin C2 'such as the board mirrors and the PR review loop'
  _pin C2 'the Orchestrator opens pull requests'
  _pin CR 'a setup or verify task may cite none'
  _pin C3 'Bash and the filesystem'
  _pin C3 'only when a task and its verification'
  _pin C4 '.state/., .specs/. and .progress/.'
  _pin C4 'resumes from files'
  _pin C5 'bounded responsibility'
  _pin C5 'separate evidence'
  _pin C6 'not taken on trust'
  _pin C6 'may change the harness so a failure cannot recur'
}
F05_R7_concepts_sentences() {
  _bad="$(co_accuracy_problems "$ROOT/$CO_H")"
  [ -z "$_bad" ] || fail "F05 R7: docs/CONCEPTS.md lacks pinned sentence(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f57s"; mkdir -p "$T/f57s"
  _m() { sed "$2" "$ROOT/$CO_H" > "$T/f57s/m.md"
         cmp -s "$ROOT/$CO_H" "$T/f57s/m.md" && fail "F05 R7: setup: the mutant for $1 did not apply"
         _o="$(co_accuracy_problems "$T/f57s/m.md")"; printf '%s\n' "$_o" | grep -qF "$1 missing" || fail "F05 R7: the pin $1 survives its mutant"; }
  _m C1 's/the memory it keeps between sessions and the verification that proves its work\. The model is the engine/the verification that proves its work. The model is the engine/'
  _m C2 's/ such as the board mirrors and the PR review loop//'
  _m C2 's/ the Orchestrator opens pull requests,//'
  _m CR 's/a setup or verify task may cite none/a setup task may cite none/'
  _m C3 's/only when a task and its verification show the need/when needed/'
  _m C4 's/a role resumes from files, not from a chat/a role resumes from the chat/'
  _m C5 's/independent review leave separate evidence/independent review leave evidence/'
  _m C6 's/the Reviewer may change the harness so a failure cannot recur/the Reviewer fixes the harness/'
  pass "F05_R7_concepts_sentences"
}
co_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'any coding CLI' 'any model' 'guarantee' 'never fails' 'fully autonomous' 'no human' 'no external service' \
            'no magic' 'the only parts' 'optional parts such as' 'every plan row, task and test cites' 'has the full format' 'E16-F02'; do
    printf '%s' "$_t" | grep -qiF -- "$_o" && echo "$_o"
  done
  return 0
}
F05_R7_concepts_no_over_claims() {
  _bad="$(co_over_claims "$ROOT/$CO_H")"
  [ -z "$_bad" ] || fail "F05 R7: docs/CONCEPTS.md contains the over-claim(s): $(printf '%s' "$_bad" | tr '\n' ' ')"
  rm -rf "$T/f57v"; mkdir -p "$T/f57v"
  for _m in 'It works with ANY MODEL.' 'It drives any coding CLI.' 'It is a guarantee.' 'It never fails.' 'It is fully autonomous.' 'There is no human step.' \
            'There is no external service.' 'It is no magic.' 'These are the only parts that leave the repo.' 'Optional parts such as the board mirrors reach outside.' 'Every plan row, task and test cites a requirement.' 'It has the full format.' '(E16-F02)'; do
    { cat "$ROOT/$CO_H"; printf '\n%s\n' "$_m"; } > "$T/f57v/m.md"
    [ -n "$(co_over_claims "$T/f57v/m.md")" ] || fail "F05 R7: the over-claim check misses '$_m'"
  done
  { cat "$ROOT/$CO_H"; printf '\n```text\nany coding CLI any model guarantee never fails fully autonomous no human no external service no magic the only parts has the full format E16-F02\n```\n'; } > "$T/f57v/m.md"
  [ -z "$(co_over_claims "$T/f57v/m.md")" ] || fail "F05 R7: the over-claim check flags text inside a fence"
  pass "F05_R7_concepts_no_over_claims"
}

# F05_R8 — the trimmed ABLATION: size, headings, doctrine line, method sentence, protocol diagram, constraints, and
# none of the dated premise or the stale word counts. Byte-identity of the kept sections is the Reviewer's diff.
AB_H="docs/ABLATION.md"
AB_HEADS='# Ablation protocol — do the role prompts still earn their tokens?
## Protocol
## Skeleton prompts
### orchestrator
### builder
### reviewer
## Measurement sheet
## Constraints'
AB_TOKENS='baseline
skeleton
diff
restore
delete'
ab_over_claims() {
  _t="$(unfenced "$1" | folded)"
  for _o in 'Premise' '~23k' 'replaces ~' 'v0.6x' '0% compliance' 'hobbling'; do
    printf '%s' "$_t" | grep -qF -- "$_o" && echo "$_o"
  done
  return 0
}
ab_problems() {
  [ "$(nlines "$1")" -le 100 ] || echo "exceeds 100 lines"
  [ "$(unfenced "$1" | grep '^#')" = "$AB_HEADS" ] || echo "the headings are not the base H1 and the 4 ## and 3 ### headings in order"
  grep -qxF 'The doctrine is in [RATIONALE.md](RATIONALE.md#design-principles--the-ablation-doctrine-2026-09); this page is the protocol.' "$1" || echo "the doctrine line is absent"
  unfenced "$1" | folded | grep -qF '**Method — ablation, not rewrite.** Delete, run, measure, and only bring back the lines whose absence caused a *repeated, observed* failure.' || echo "the method sentence is absent"
  diagram_problems "$1" "## Protocol" "$AB_TOKENS" 'telemetry.jsonl
git stash
one role at a time'
  ab_over_claims "$1"
  _c="$(slice "$1" "## Constraints")"
  for _b in 'Evals outlive prompts' 'One variable at a time' 'twice is a line to restore'; do
    printf '%s\n' "$_c" | grep -qF -- "$_b" || echo "the constraints bullet '$_b' is absent"
  done
  return 0
}
F05_R8_ablation_trimmed() {
  _bad="$(ab_problems "$ROOT/$AB_H")"
  [ -z "$_bad" ] || fail "F05 R8: docs/ABLATION.md: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f58"; mkdir -p "$T/f58"
  _m() { sed "$2" "$ROOT/$AB_H" > "$T/f58/m.md"
         cmp -s "$ROOT/$AB_H" "$T/f58/m.md" && fail "F05 R8: setup: the $1 mutant did not apply"
         _o="$(ab_problems "$T/f58/m.md")"; printf '%s\n' "$_o" | grep -qF -- "$3" || fail "F05 R8: the check misses the $1 mutant"; }
  _m 'suffixed heading' 's/^### orchestrator$/### orchestrator (replaces ~6.9k words)/' 'headings'
  _m 'restore node' '/restore\[/d' "'restore'"
  _m 'doctrine anchor' 's/RATIONALE\.md#design-principles--the-ablation-doctrine-2026-09/RATIONALE.md#principles/' 'doctrine line'
  _m 'constraints bullet' '/^- One variable at a time/d' "'One variable at a time'"
  { cat "$ROOT/$AB_H"; printf '\n**Premise.** The prompts total ~23k words.\n'; } > "$T/f58/n.md"
  _o="$(ab_problems "$T/f58/n.md")"; printf '%s\n' "$_o" | grep -qF 'Premise' || fail "F05 R8: the check misses an appended premise"
  { cat "$ROOT/$AB_H"; yes x | head -n 14; } > "$T/f58/o.md"
  lint_budget "$T/f58/o.md" 100 && fail "F05 R8: lint_budget accepts a doc over 100 lines"
  pass "F05_R8_ablation_trimmed"
}

# F05_R10 — agent, template, tool, AGENTS.md and installer-shim citations name the counterpart.
# sf_code_problems <root> lets a mirror be scanned.
sf_code_problems() {
  for _f in agents/architect.md specs/_templates/feature.spec.md tools/plan-cite-check.py tools/tasks-pair-check.py tools/readiness-check.py tools/drift-report.py; do
    grep -qF 'docs/SPEC-FORMAT.md' "$1/$_f" && echo "$_f still cites docs/SPEC-FORMAT.md"
    grep -qF 'docs/agents/SPEC-FORMAT.md' "$1/$_f" || echo "$_f does not cite docs/agents/SPEC-FORMAT.md"
  done
  _a="$(folded < "$1/agents/architect.md")"
  printf '%s' "$_a" | grep -qF '`docs/agents/SPEC-FORMAT.md` → "Tasks —' || echo "agents/architect.md lost its Tasks title pointer"
  printf '%s' "$_a" | grep -qF '`docs/agents/SPEC-FORMAT.md` → *Plan rows cite an R-id or an ADR*' || echo "agents/architect.md lost its Plan rows title pointer"
  printf '%s' "$_a" | grep -qF '`docs/agents/SPEC-FORMAT.md` → *Implementation readiness' || echo "agents/architect.md lost its Implementation readiness title pointer"
  grep -qxF 'Use [the spec standard](docs/agents/SPEC-FORMAT.md). Session output and earned lessons' "$1/AGENTS.md" || echo "AGENTS.md: the spec-standard sentence does not link docs/agents/SPEC-FORMAT.md"
  grep -qxF '| `docs/SPEC-FORMAT.md` | EARS, four-file specs, and traceability |' "$1/AGENTS.md" || echo "AGENTS.md lost its docs/SPEC-FORMAT.md row"
  grep -qxF '| `docs/agents/SPEC-FORMAT.md` | The exact spec contract: the EARS patterns, the task-pair grammar, the plan-row citation grammar, architecture alignment and the namespace rule, the readiness grammar, frontmatter |' "$1/AGENTS.md" || echo "AGENTS.md lacks the docs/agents/SPEC-FORMAT.md row"
  _i="$1/harness-install.sh"
  [ "$(grep -cF 'SPEC-FORMAT.md' "$_i")" -eq 1 ] || echo "harness-install.sh does not hold SPEC-FORMAT.md on exactly one line"
  grep -qxF '`.harness/docs/agents/SPEC-FORMAT.md`), and make every requirement testable. Before' "$_i" || echo "harness-install.sh: the Architect shim line does not name .harness/docs/agents/SPEC-FORMAT.md"
  _c="$1/.claude/agents/architect.md"
  grep -qF 'docs/agents/SPEC-FORMAT.md`), and make every requirement testable. Before' "$_c" || echo ".claude/agents/architect.md does not carry the counterpart path (harness-install.sh disagrees with the generated shim)"
  grep -qF 'docs/SPEC-FORMAT.md' "$_c" && echo ".claude/agents/architect.md still cites docs/SPEC-FORMAT.md"
  grep -qF "'architect.md'" "$1/tests/test_codex_native.sh" || echo "tests/test_codex_native.sh does not list 'architect.md' in _regenerated"
  return 0
}
F05_R10_code_citations() {
  _bad="$(sf_code_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F05 R10: $(printf '%s' "$_bad" | tr '\n' ';')"
  _w() { rm -rf "$T/f510"; mkdir -p "$T/f510/agents" "$T/f510/specs/_templates" "$T/f510/tools" "$T/f510/.claude/agents" "$T/f510/tests"
         cp "$ROOT/harness-install.sh" "$ROOT/AGENTS.md" "$T/f510/"; cp "$ROOT/agents/architect.md" "$T/f510/agents/"
         cp "$ROOT/specs/_templates/feature.spec.md" "$T/f510/specs/_templates/"
         cp "$ROOT/tools/plan-cite-check.py" "$ROOT/tools/tasks-pair-check.py" "$ROOT/tools/readiness-check.py" "$ROOT/tools/drift-report.py" "$T/f510/tools/"
         cp "$ROOT/.claude/agents/architect.md" "$T/f510/.claude/agents/"; cp "$ROOT/tests/test_codex_native.sh" "$T/f510/tests/"; }
  _x() { sed "$1" "$T/f510/$2" > "$T/f510/n" && mv "$T/f510/n" "$T/f510/$2"; }
  _w; _x 's#`docs/agents/SPEC-FORMAT\.md` → \*Plan rows#`docs/SPEC-FORMAT.md` → *Plan rows#' agents/architect.md
  _o="$(sf_code_problems "$T/f510")"; printf '%s\n' "$_o" | grep -qF 'agents/architect.md' || fail "F05 R10: the check misses a reverted agents/architect.md citation"
  _w; _x 's#→ \*Plan rows cite an R-id or an#→ *Plan rows or an#' agents/architect.md
  _o="$(sf_code_problems "$T/f510")"; printf '%s\n' "$_o" | grep -qF 'Plan rows title pointer' || fail "F05 R10: the check misses a dropped Plan rows title"
  _w; _x 's#`\.harness/docs/agents/SPEC-FORMAT\.md`#`.harness/docs/SPEC-FORMAT.md`#' harness-install.sh
  _o="$(sf_code_problems "$T/f510")"; printf '%s\n' "$_o" | grep -qF 'harness-install.sh' || fail "F05 R10: the check misses a reverted installer shim line"
  _w; grep -vF '| `docs/agents/SPEC-FORMAT.md` |' "$T/f510/AGENTS.md" > "$T/f510/n" && mv "$T/f510/n" "$T/f510/AGENTS.md"
  _o="$(sf_code_problems "$T/f510")"; printf '%s\n' "$_o" | grep -qF 'AGENTS.md lacks' || fail "F05 R10: the check misses a deleted AGENTS.md row"
  _w; _x "/'architect.md'/d" tests/test_codex_native.sh
  _o="$(sf_code_problems "$T/f510")"; printf '%s\n' "$_o" | grep -qF "'architect.md'" || fail "F05 R10: the check misses 'architect.md' removed from _regenerated"
  pass "F05_R10_code_citations"
}

# F05_R12 — release: a CHANGELOG heading equals the runtime VERSION, and the section naming E39-F05 and the seven
# doc paths sits one MINOR (patch 0) above the section below it (the shared changelog_problem helper).
F05_R12_PATHS="docs/SPEC-FORMAT.md docs/agents/SPEC-FORMAT.md docs/agents/HARNESS.md docs/HARNESS.md docs/CONCEPTS.md docs/ABLATION.md docs/history/BASELINE-0.78.1.md"
F05_R12_version_and_changelog() {
  _cur="$(cat "$ROOT/VERSION")"
  grep -qF "## [$_cur]" "$ROOT/CHANGELOG.md" || fail "F05 R12: CHANGELOG has no '## [$_cur]' section for the runtime VERSION"
  _p="$(changelog_problem "$ROOT/CHANGELOG.md" E39-F05 $F05_R12_PATHS)"
  [ -z "$_p" ] || fail "F05 R12: $_p"
  sed 's#docs/history/BASELINE-0\.78\.1\.md#docs/history/GONE.md#g' "$ROOT/CHANGELOG.md" > "$T/f512a.md"
  cmp -s "$ROOT/CHANGELOG.md" "$T/f512a.md" && fail "F05 R12: setup: the path mutant did not apply"
  [ -n "$(changelog_problem "$T/f512a.md" E39-F05 $F05_R12_PATHS)" ] || fail "F05 R12: the changelog check misses a section without docs/history/BASELINE-0.78.1.md"
  _fv="$(awk '/^## \[[0-9]+\.[0-9]+\.[0-9]+\]/ { v = $2; gsub(/[][]/, "", v); sec = v } /E39-F05/ { print sec; exit }' "$ROOT/CHANGELOG.md")"
  [ -n "$_fv" ] || fail "F05 R12: no CHANGELOG section names E39-F05"
  sed "s/^## \[$_fv\]/## [${_fv%.*}.1]/" "$ROOT/CHANGELOG.md" > "$T/f512b.md"
  cmp -s "$ROOT/CHANGELOG.md" "$T/f512b.md" && fail "F05 R12: setup: the PATCH mutant did not apply"
  [ -n "$(changelog_problem "$T/f512b.md" E39-F05 $F05_R12_PATHS)" ] || fail "F05 R12: the changelog check misses a PATCH-step E39-F05 section"
  pass "F05_R12_version_and_changelog"
}
# DISPATCH
# ---- E99-F185 — the preflight does not check the Codex App; the ownership row names the OpenCode command files
# tools/wait-for-codex.sh wfc_preflight checks gh on PATH, gh auth, jq, the repo slug and an open PR; a missing
# Codex App only shows as the watcher's exit 5 (wait mode, HARNESS_FIRST_RESPONSE probe). harness-install.sh
# copies every emitted .opencode/command/*.md over the target unconditionally (step 5b), so edits there are lost.
F185_FILES="harness-install.sh .claude/commands/sdd-pr-loop.md docs/agents/WORKFLOW.md docs/agents/INSTALL.md"
F185_ALL="$F185_FILES docs/agents/HARNESS.md docs/WORKFLOW.md docs/INSTALL.md"
f185_text() { unfenced "$1" | sed 's/^> //' | folded; }   # a command's blockquote prefix must not split a pinned span
f185_problems() {
  for _f in $F185_ALL; do
    _t="$(f185_text "$1/$_f")"
    for _b in 'verifies all of them' 'checks each one'; do
      printf '%s' "$_t" | grep -qiF -- "$_b" && echo "$_f still says '$_b'"
    done
    printf '%s' "$_t" | grep -qiE 'can only fail its( own)? preflight' && echo "$_f still says the loop can only fail its preflight"
  done
  for _f in $F185_FILES; do
    _t="$(f185_text "$1/$_f")"
    printf '%s' "$_t" | grep -qF -- "the watcher's exit \`5\` (no Codex activity within \`HARNESS_FIRST_RESPONSE\`" || echo "$_f: no exit 5 sentence (with its HARNESS_FIRST_RESPONSE span)"
    printf '%s' "$_t" | grep -qF -- "that probe is off and it shows up as the exit \`2\` timeout instead" || echo "$_f: the probe-off exit 2 case is not stated"
    printf '%s' "$_t" | grep -qE -- '`jq`( on `PATH`)?, the repo slug and that the PR is open' || echo "$_f: the preflight list is not 'the repo slug and that the PR is open'"
    printf '%s' "$_t" | grep -qiE 'Codex (GitHub )?App[^.]*(preflight[^.]*checks|checks[^.]*preflight)' && echo "$_f lists the Codex App among the preflight checks"
  done
  # the head of each preflight list: nothing (e.g. the App) may be inserted before `gh`
  for _h in 'harness-install.sh|\(`preflight`\) checks `gh`,' '.claude/commands/sdd-pr-loop.md|\(`preflight`\) checks `gh`,' \
            'docs/agents/WORKFLOW.md|which checks `gh` on `PATH`,' 'docs/agents/INSTALL.md|`preflight` mode checks `gh` on `PATH`,'; do
    _hf="${_h%%|*}"; _hp="${_h#*|}"
    f185_text "$1/$_hf" | grep -qE -- "$_hp" || echo "$_hf: the preflight list does not start with gh"
  done
  _t="$(f185_text "$1/docs/agents/HARNESS.md")"
  printf '%s' "$_t" | grep -qF -- "the watcher's exit \`5\`" || echo "docs/agents/HARNESS.md: no exit 5 sentence"
  _t="$(f185_text "$1/docs/WORKFLOW.md")"
  printf '%s' "$_t" | grep -qF -- 'checks `gh`, its login, `jq`, the repo slug and that the PR is open' || echo "docs/WORKFLOW.md: the human preflight list lost the repo slug"
  _t="$(grep -F 'Refreshed' "$1/docs/INSTALL.md" | folded)"
  printf '%s' "$_t" | grep -qF -- 'the OpenCode command files (`.opencode/command/*.md`' || echo "docs/INSTALL.md: ownership row does not name the OpenCode command files"
  printf '%s' "$_t" | grep -qF -- 'and the OpenCode `pr-fixer` agent' || echo "docs/INSTALL.md: ownership row does not name the OpenCode pr-fixer agent"
  printf '%s' "$_t" | grep -qF -- 'rewritten on each run with no warning, so edits there are lost' || echo "docs/INSTALL.md: ownership row lost 'rewritten on each run with no warning'"
  return 0
}
F185_R1_preflight_wording_and_ownership_row() {
  _bad="$(f185_problems "$ROOT")"
  [ -z "$_bad" ] || fail "F185: $(printf '%s' "$_bad" | tr '\n' ';')"
  rm -rf "$T/f185"; mkdir -p "$T/f185"
  _mut() { # <name> <file> <perl-expr>: a mutated copy of the tree's relevant files must be flagged
    rm -rf "$T/f185/r"; mkdir -p "$T/f185/r/docs/agents" "$T/f185/r/.claude/commands"
    for _x in $F185_ALL; do cp "$ROOT/$_x" "$T/f185/r/$_x"; done
    perl -0pe "$3" "$ROOT/$2" > "$T/f185/r/$2"
    cmp -s "$ROOT/$2" "$T/f185/r/$2" && fail "F185: setup: the mutant $1 did not apply"
    [ -n "$(f185_problems "$T/f185/r")" ] || fail "F185: the check misses the mutant $1"; }
  # perl -0 so a pinned span the doc wraps across a line (or a "> " prefix) is still mutated
  _mut old-verifies-all .claude/commands/sdd-pr-loop.md 's/Step 0 \(`preflight`\) checks/Step 0 verifies all of them and checks/'
  _mut old-checks-each docs/agents/WORKFLOW.md 's/which checks `gh`/which checks each one: `gh`/'
  _mut old-checks-each-install docs/agents/INSTALL.md 's/`preflight` mode checks `gh`/`preflight` mode checks each one: `gh`/'
  _mut old-only-fail-harness docs/agents/HARNESS.md 's/ends at the watcher/can only fail its own preflight; the watcher/'
  _mut old-only-fail-install docs/agents/INSTALL.md 's/ends at the watcher/can only fail its preflight; the watcher/'
  for _f in $F185_FILES; do
    _mut "drop-exit5-$_f" "$_f" 's/the watcher.s exit `5`\s+(?:>\s+)?\(no Codex activity within `HARNESS_FIRST_RESPONSE`/a later failure (`HARNESS_FIRST_RESPONSE`/'
    _mut "drop-probe-off-$_f" "$_f" 's/that probe is off and\s+(?:>\s+)?it\s+(?:>\s+)?shows up as the exit `2` timeout instead/that probe is on/'
    _mut "app-in-list-$_f" "$_f" 's/the repo slug and that/the Codex App, the repo slug and that/'
    _mut "app-at-head-$_f" "$_f" 's/checks `gh`/checks the Codex App, `gh`/'
  done
  _mut drop-exit5-harness docs/agents/HARNESS.md 's/the watcher.s exit `5`/a later failure/'
  _mut slug-human docs/WORKFLOW.md 's/`jq`, the repo slug and that/`jq` and that/'
  _mut row-opencode docs/INSTALL.md 's/the OpenCode command files \(`\.opencode/some files (`.opencode/'
  _mut row-prfixer docs/INSTALL.md 's/ and the OpenCode `pr-fixer` agent \(while `pr_loop\.enabled`\)//'
  _mut row-warning docs/INSTALL.md 's/rewritten on each run with no warning, so edits there are lost/kept with a warning/'
  pass "F185_R1_preflight_wording_and_ownership_row"
}
if [ -n "${ONLY:-}" ]; then for _r in $ONLY; do row "$_r"; done; exit 0; fi
row R1_announcement; row R1_index_table; row R1_conventions_named; row R1_human_index
row R4_moved_headings_in_order; row R4_pinned_sentences_present
row R3_h1_brand_token; row R3_logo_and_tagline; row R3_how_it_works_diagram
row R3_gate_exceptions; row R3_quick_start_three_steps; row R3_sections_and_links; row R3_kept_tokens; row R3_budget_150
row R5_concepts_sections; row R5_concepts_state_diagram; row R5_concepts_review_names_both_mechanisms
row R5_concepts_gates_exceptions; row R5_concepts_links; row R5_budget_220
row R11_brand_doc_shape; row R11_brand_embeds_art; row R11_brand_installed_names_sentence; row R11_palette_tokens
row R11_svgs_parse_and_wordmark_names_brand; row R11_social_preview_1280x640; row R11_budget_90
row R6_budget; row R6_filler_phrases; row R6_archaeology; row R6_diagram_present_and_typed
row R2_no_assets_links_under_docs
row R9_relative_links_resolve; row R9_counterpart_links; row R9_index_complete; row R9_index_rows_exist
row R7_cite_fixture_findings; row R7_cite_ignores_external_and_fenced; row R7_cite_slug_and_prefix_match
row R7_cite_exit2_usage; row R7_cite_help
row R8_move_clean_exit0; row R8_move_vanished_token_exit1; row R8_move_dropped_line_informational
row R8_move_link_retarget_counts_as_moved; row R8_move_exit2_usage; row R8_move_exit3_not_a_repo; row R8_move_deleted_last_path; row R8_summary_last_line
row R10_agents_md_rows; row R10_repo_citations_resolve
row R12_version_minor_and_changelog
row F02_R1_counterpart_announcement; row F02_R1_counterpart_headings_in_order; row F02_R1_counterpart_retargets
row F02_R6_suites_cite_counterpart
row F02_R10_registry_and_index
row F02_R2_human_shape; row F02_R3_install_diagram; row F02_R4_upgrade_diagram
row F02_R5_accuracy_sentences; row F02_R5_no_over_claims
row F02_R7_no_stale_citations
row F02_R8_anchors_resolve
row F02_R11_version_and_changelog
# ---- E39-F03
row F03_R1_counterpart_announcement; row F03_R1_counterpart_headings_in_order; row F03_R1_counterpart_retargets
row F03_R9_registry_and_index
row F03_R6_suites_cite_counterpart
row F03_R2_human_shape
row F03_R3_state_diagram
row F03_R4_pr_loop_diagram
row F03_R5_accuracy_sentences; row F03_R5_no_over_claims
row F03_R7_agent_citations
row F03_R8_sibling_citations
row F03_R10_version_and_changelog
# ---- E39-F04
row F04_R1_counterpart_announcement; row F04_R1_counterpart_headings_in_order; row F04_R1_counterpart_retargets
row F04_R2_cl_counterpart_announcement; row F04_R2_cl_counterpart_headings_in_order; row F04_R2_cl_counterpart_retargets
row F04_R8_suites_cite_counterparts
row F04_R11_registry_and_index
row F04_R3_umbrella_shape
row F04_R4_umbrella_diagrams
row F04_R5_umbrella_sentences; row F04_R5_umbrella_no_over_claims
row F04_R6_cl_shape_and_diagram
row F04_R7_cl_sentences; row F04_R7_cl_no_over_claims
row F04_R9_code_citations
row F04_R10_sibling_citations
row F04_R12_version_and_changelog
# ---- E39-F05
row F05_R1_counterpart_announcement; row F05_R1_counterpart_headings_in_order
row F05_R2_harness_counterpart_announcement; row F05_R2_harness_counterpart_headings_in_order; row F05_R2_harness_counterpart_retargets
row F05_R3_history_archive
row F05_R9_suites_cite_counterparts
row F05_R4_specformat_shape
row F05_R11_registry_and_index
row F05_R11_sibling_citations
row F05_R6_harness_pointer_page
row F05_R5_specformat_diagram
row F05_R5_specformat_sentences; row F05_R5_specformat_no_over_claims
row F05_R7_concepts_harness_section; row F05_R7_concepts_sentences; row F05_R7_concepts_no_over_claims
row F05_R8_ablation_trimmed
row F05_R10_code_citations
row F05_R12_version_and_changelog
# ---- E99-F185
row F185_R1_preflight_wording_and_ownership_row
# Dispatch completeness: sees a defined-but-undispatched R*() row.
for f in $(sed -n 's/^\(\(F[0-9]*_\)\{0,1\}R[0-9][0-9]*_[A-Za-z0-9_]*\)() *{.*/\1/p' "$ROOT/tests/test_docs_for_humans.sh"); do
  grep -qE "^$f( |\$)" "$T/passed" || fail "$f: defined but not dispatched from the row list"
done
echo "test_docs_for_humans.sh: all rows passed"
