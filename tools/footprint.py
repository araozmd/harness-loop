#!/usr/bin/env python3
"""footprint.py — keep the harness invisible in umbrella children marked `footprint: none`.
(E99-F196)

Why this exists. An umbrella drives child repos that other people own: an employer's
services, a client's monorepo. Installing the harness into those children put `.harness/`,
`.claude/` glue, pointer blocks, feature ids and board commits in front of everyone else
who works there. A child marked `footprint: none` in umbrella.manifest.yaml gets nothing
committed: its board, specs, prompts and commands stay in the umbrella, and agents work in
it from the umbrella. Prompts alone cannot hold that line, because an agent forgets an
instruction long before a hook forgets to run. So this tool is the deterministic part:

  setup     install the local guard hooks into each `none` child (.git/hooks, never
            committed), remove untracked harness leftovers, and add the Claude Code hook
            to the umbrella. Idempotent.
  audit     init.sh's check: re-installs missing or stale guard hooks, and reports a
            committed old install, leftovers, and hooks it may not install.
  commit-msg / pre-push
            the git hooks themselves. They refuse a commit or a push that adds harness
            paths or markers, names a feature id or harness wording in a message, or uses
            a harness-style branch name. Deletions always pass, so a cleanup can land.
  claude-hook
            Claude Code PreToolUse hook (Bash). In a `none` child it refuses
            `--no-verify`, `core.hooksPath` overrides, and gh PR/issue text that carries
            harness markers. Git hooks cannot see PR text; this can.
  check-text
            scan text (a PR title or body) for markers; exit 1 on a hit.
  detach    remove a committed old install from a child on a new local branch with a
            plain commit, and mark the child `footprint: none` (or `open`, with
            --footprint=open or when the entry already says so). Never pushes.
  list      print `name<TAB>footprint<TAB>path` for every manifest entry.
  which     print the `none` child a directory sits in (exit 0), or exit 1 if none.

A child marked `footprint: open` (E99-F201) is your own repo: nothing is installed there
either, but it has no guards, so feature ids, labels and the PR loop are allowed. setup and
audit still clean up and report an old install in it.

A manifest entry without `footprint:` is `installed`, so existing umbrellas keep working.

Usage:
  footprint.py [--harness DIR] setup [NAME...]
  footprint.py [--harness DIR] audit
  footprint.py [--harness DIR] detach [--footprint=none|open] NAME
  footprint.py [--harness DIR] list
  footprint.py [--harness DIR] which [DIR]
  footprint.py commit-msg MSGFILE          (run by the child's commit-msg hook)
  footprint.py pre-push REMOTE URL         (run by the child's pre-push hook; refs on stdin)
  footprint.py [--harness DIR] claude-hook (stdin: the PreToolUse JSON)
  footprint.py check-text [FILE...]        (stdin when no FILE)

  --harness DIR  the umbrella's harness dir (default: the dir this copy lives in, minus
                 tools/). The manifest comes from its umbrella.manifest setting.

Exit codes: 0 ok; 1 a guard refused (hooks, check-text); 2 usage or unreadable manifest;
claude-hook exits 2 to block the tool call, as Claude Code expects.
"""

import json
import os
import re
import shlex
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
HARNESS_DIR = os.path.dirname(HERE)
HOOK_MARK = "# harness:footprint-guard"
HOOK_NAMES = ("commit-msg", "pre-push")
FOOTPRINTS = ("none", "open", "installed")
ZERO = "0" * 40
DETACH_BRANCH = "remove-local-agent-config"
DETACH_MESSAGE = "Remove local agent configuration"

# Paths the harness writes into a repo. Matched against added, modified, copied or renamed
# paths; a deletion always passes so an old install can be removed.
PATH_MARKERS = [re.compile(p) for p in (
    r"(^|/)\.harness(/|$)",
    r"(^|/)harness\.config\.yaml$",
    r"(^|/)umbrella\.manifest[^/]*$",
    r"(^|/)\.(claude|opencode|agents|codex|pi)/(.*/)?sdd-[^/]*(/|$)",
    r"(^|/)progress/inbox/E\d{2}-F",
    r"(^|/)\.claude/(agents|commands)/(orchestrator|builder|builder-heavy|reviewer|architect|"
    r"scout|pr-fixer|doc-critic)\.md$",
    r"(^|/)\.opencode/agent/pr-fixer\.md$",
)]

# Markers in added code lines, commit messages and PR text.
CONTENT_MARKERS = [re.compile(p) for p in (
    r"<!--\s*harness:",
    r"\.harness/",
    r"harness-(sdd|loop|install)",
    r"\b(tasks-lock|test-gate|footprint)\.py\b",
    r"(^|[\s`'\"(])[/$]sdd-[a-z]",
    r"\bE\d{2}-F\d{2,3}\b",
)]

# Extra markers for prose a person reads: commit messages, PR text, branch names. Too
# broad for code lines, where a word like "harness" is ordinary.
TEXT_MARKERS = CONTENT_MARKERS + [re.compile(p, re.I) for p in (
    r"\bharness\b",
    r"\bsdd\b",
    r"needs-human",
    r"\bpr-loop\b",
)] + [re.compile("\U0001F516")]

BRANCH_MARKERS = [re.compile(p, re.I) for p in (r"\bE\d{2}-F\d+", r"(^|[/_-])sdd([/_-]|$)",
                                               r"harness")]


def say(msg):
    print("footprint: " + msg, file=sys.stderr)


def git(cwd, *args, check=False):
    r = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True,
                       errors="surrogateescape")
    if check and r.returncode != 0:
        raise RuntimeError("git %s failed: %s" % (" ".join(args), r.stderr.strip()))
    return r


def first_hit(text, markers):
    for m in markers:
        hit = m.search(text)
        if hit:
            return hit.group(0).strip()
    return None


# ── manifest ──────────────────────────────────────────────────────────────────────────

def unquote(v):
    v = v.strip()
    if len(v) >= 2 and v[0] == v[-1] == '"':
        try:
            return json.loads(v)
        except ValueError:
            return v[1:-1]
    if len(v) >= 2 and v[0] == v[-1] == "'":
        return v[1:-1].replace("''", "'")
    return v


def strip_comment(v):
    """Drop a trailing ` # comment` that is outside quotes."""
    quote = None
    for i, ch in enumerate(v):
        if quote:
            if ch == quote:
                quote = None
        elif ch in "\"'":
            quote = ch
        elif ch == "#" and (i == 0 or v[i - 1].isspace()):
            return v[:i]
    return v


def config_manifest(harness_dir):
    """The umbrella.manifest value, resolved against the harness dir, or None."""
    try:
        with open(os.path.join(harness_dir, "harness.config.yaml")) as fh:
            lines = fh.read().splitlines()
    except OSError:
        return None
    inside = False
    for line in lines:
        if line and not line[0].isspace() and not line.startswith("#"):
            inside = strip_comment(line).strip() == "umbrella:"
            continue
        m = re.match(r"^  manifest:(.*)$", line)
        if inside and m:
            value = unquote(strip_comment(m.group(1)))
            if not value:
                return None
            return os.path.normpath(os.path.join(harness_dir, value))
    return None


def read_manifest(path):
    """{name: {key: value, 'abs': child dir}} for every entry under top-level repos:."""
    with open(path) as fh:
        lines = fh.read().splitlines()
    base = os.path.dirname(os.path.abspath(path))
    repos, name, inside = {}, None, False
    for n, line in enumerate(lines, 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line[0].isspace():
            inside = strip_comment(line).strip() == "repos:"
            name = None
            continue
        if not inside:
            continue
        m = re.match(r"^  ([A-Za-z0-9_.-]+):\s*(#.*)?$", line)
        if m:
            name = m.group(1)
            repos[name] = {}
            continue
        m = re.match(r"^    ([A-Za-z_]+):(.*)$", line)
        if m and name:
            repos[name][m.group(1)] = unquote(strip_comment(m.group(2)))
    for name, entry in repos.items():
        fp = entry.get("footprint", "") or "installed"
        if fp not in FOOTPRINTS:
            raise ValueError("repo %s: footprint must be none, open or installed, not %r" % (name, fp))
        entry["footprint"] = fp
        p = entry.get("path", "") or "./" + name
        entry["abs"] = os.path.normpath(p if os.path.isabs(p) else os.path.join(base, p))
    return repos


def load(harness_dir):
    mf = config_manifest(harness_dir)
    if not mf or not os.path.isfile(mf):
        return None, {}
    return mf, read_manifest(mf)


def none_children(repos):
    return {k: v for k, v in repos.items() if v["footprint"] == "none"}


def bare_children(repos):
    """Children that hold no install: `none` (guarded) and `open` (your own repo, no guards)."""
    return {k: v for k, v in repos.items() if v["footprint"] in ("none", "open")}


def common_dir(path):
    r = git(path, "rev-parse", "--path-format=absolute", "--git-common-dir")
    return os.path.realpath(r.stdout.strip()) if r.returncode == 0 else None


def child_for(path, repos):
    """The `none` child that `path` sits in (its checkout or one of its worktrees)."""
    real = os.path.realpath(path)
    kids = none_children(repos)
    for name, e in kids.items():
        root = os.path.realpath(e["abs"])
        if real == root or real.startswith(root + os.sep):
            return name
    probe = real
    while probe and not os.path.isdir(probe):
        probe = os.path.dirname(probe)
    cd = common_dir(probe) if probe else None
    if cd:
        for name, e in kids.items():
            if os.path.isdir(e["abs"]) and common_dir(e["abs"]) == cd:
                return name
    return None


# ── what a commit or the index adds ───────────────────────────────────────────────────

def findings_for_changes(name_status, patch):
    out = []
    for line in name_status.splitlines():
        parts = line.split("\t")
        if len(parts) < 2 or parts[0].startswith("D"):
            continue
        path = parts[-1]
        hit = first_hit(path, PATH_MARKERS)
        if hit is not None:
            out.append("adds harness path: %s" % path)
    current = None
    for line in patch.splitlines():
        if line.startswith("+++ "):
            current = line[6:] if line.startswith("+++ b/") else line[4:]
            continue
        if line.startswith("+") and not line.startswith("+++"):
            hit = first_hit(line[1:], CONTENT_MARKERS)
            if hit:
                out.append("adds harness marker %r in %s" % (hit, current))
    return out


def message_findings(text, what="commit message", strip_comments=False):
    """Scan message text. `strip_comments` drops git's `#` template comment lines; set it
    only for a raw commit-msg file -- PR/issue bodies use `#` for Markdown headings."""
    body = "\n".join(l for l in text.splitlines()
                     if not (strip_comments and l.startswith("#")))
    hit = first_hit(body, TEXT_MARKERS)
    return ["%s carries %r" % (what, hit)] if hit else []


def branch_findings(branch):
    if not branch:
        return []
    hit = first_hit(branch, BRANCH_MARKERS)
    return ["branch name %r carries %r" % (branch, hit)] if hit else []


def refuse(findings, where):
    say("refused in %s: this repo is marked footprint: none in the umbrella manifest, so "
        "nothing may show the harness." % where)
    for f in findings:
        print("  - " + f, file=sys.stderr)
    print("  Reword or drop those changes and try again. Never bypass with --no-verify.",
          file=sys.stderr)
    return 1


def no_longer_none(harness_dir, repo, name=None):
    """True when the manifest no longer marks `repo` as a `none` child (switched to
    installed, or its entry removed): a stale guard hook must then stay silent."""
    try:
        mf, repos = load(harness_dir)
    except (OSError, ValueError):
        return False  # unreadable manifest: keep guarding
    if mf is None or not repos:
        # No manifest found, or one with no entries (moved, deleted, mid-rewrite): nothing
        # PROVES the child left `none`, so the guard stays on. Failing open here would let
        # traces through exactly when the umbrella's config is broken.
        return False
    name = name or os.environ.get("HARNESS_FOOTPRINT_CHILD") or None
    if name:
        # The hook names its child, so a moved clone is still found: stand down only when
        # that entry is gone or no longer `none`.
        entry = repos.get(name)
        return entry is None or entry["footprint"] != "none"
    # A hook from before the name was stamped: stand down only when the repo provably sits
    # in an entry that is not `none`. Not finding it (a moved clone) keeps the guard on.
    real = os.path.realpath(repo)
    for e in repos.values():
        root = os.path.realpath(e["abs"])
        if e["footprint"] != "none" and (real == root or real.startswith(root + os.sep)):
            return True
    return False


def hook_commit_msg(msgfile, harness_dir=HARNESS_DIR):
    repo = os.getcwd()
    if no_longer_none(harness_dir, repo):
        return 0
    with open(msgfile, errors="surrogateescape") as fh:
        findings = message_findings(fh.read(), strip_comments=True)
    ns = git(repo, "diff", "--cached", "--name-status", "-M").stdout
    patch = git(repo, "diff", "--cached", "-U0", "--no-color", "-M").stdout
    findings += findings_for_changes(ns, patch)
    findings += branch_findings(git(repo, "symbolic-ref", "-q", "--short", "HEAD").stdout.strip())
    return refuse(findings, "commit") if findings else 0


def commit_findings(repo, sha):
    out = []
    msg = git(repo, "log", "-1", "--format=%B", sha).stdout
    out += ["%s: %s" % (sha[:9], f) for f in message_findings(msg)]
    ns = git(repo, "diff-tree", "-r", "-M", "--no-commit-id", "--name-status", "--root", sha).stdout
    patch = git(repo, "diff-tree", "-r", "-M", "-U0", "-p", "--no-color", "--no-commit-id",
                "--root", sha).stdout
    out += ["%s: %s" % (sha[:9], f) for f in findings_for_changes(ns, patch)]
    parents = git(repo, "rev-list", "--parents", "-n", "1", sha).stdout.split()[1:]
    if len(parents) > 1:
        # A merge shows nothing above: diff-tree prints no changes for one unless asked.
        # --cc lists what the merge itself introduced (conflict resolutions, evil merges).
        n = len(parents)
        ns = git(repo, "diff-tree", "-r", "--cc", "--no-commit-id", "--name-status", sha).stdout
        raw = git(repo, "diff-tree", "-r", "--cc", "-U0", "--no-color", "--no-commit-id",
                  sha).stdout
        patch = []
        for line in raw.splitlines():
            if line.startswith(("+++ ", "--- ")):
                patch.append(line)
            elif len(line) > n and line[:n] == "+" * n:
                # written by the merge itself (in no parent); a line with " +" came from a
                # parent and is that parent's commit's business, scanned on its own
                patch.append("+" + line[n:])
        out += ["%s: %s" % (sha[:9], f) for f in findings_for_changes(ns, "\n".join(patch))]
    return out


def hook_pre_push(stdin_text, harness_dir=HARNESS_DIR):
    repo = os.getcwd()
    if no_longer_none(harness_dir, repo):
        return 0
    findings = []
    for line in stdin_text.splitlines():
        parts = line.split()
        if len(parts) != 4:
            continue
        local_ref, local_sha, remote_ref, remote_sha = parts
        if local_sha == ZERO:
            continue  # deleting a remote branch
        for ref in (local_ref, remote_ref):
            if ref.startswith("refs/heads/"):
                findings += branch_findings(ref[len("refs/heads/"):])
        r = None
        if remote_sha != ZERO:
            r = git(repo, "rev-list", "%s..%s" % (remote_sha, local_sha))
        if r is None or r.returncode != 0:
            r = git(repo, "rev-list", local_sha, "--not", "--remotes")
        if r.returncode != 0:
            findings.append("cannot list the commits being pushed: %s" % r.stderr.strip())
            continue
        for sha in r.stdout.split():
            findings += commit_findings(repo, sha)
    findings = list(dict.fromkeys(findings))
    return refuse(findings, "push") if findings else 0


# ── hooks and cleanup in a child ──────────────────────────────────────────────────────

def guard_path(harness_dir):
    """The umbrella's own copy: hooks must not follow whichever copy happened to run."""
    own = os.path.join(harness_dir, "tools", "footprint.py")
    return os.path.realpath(own if os.path.isfile(own) else os.path.abspath(__file__))


def hook_text(name, harness_dir, child_name=""):
    guard = guard_path(harness_dir)
    args = '"$1"' if name == "commit-msg" else '"$@"'
    return ("#!/bin/sh\n%s (local to this clone; never committed)\n"
            "# Installed by the umbrella that drives this repo. If that umbrella is gone the\n"
            "# hook does nothing, so it never blocks you after you leave.\n"
            "G=%s\n[ -f \"$G\" ] || exit 0\ncommand -v python3 >/dev/null 2>&1 || exit 0\n"
            "HARNESS_FOOTPRINT_CHILD=%s exec python3 \"$G\" %s %s\n"
            % (HOOK_MARK, shlex.quote(guard), shlex.quote(child_name), name, args))


def hooks_dir(child):
    """(dir, problem). problem is set when the guard must not be installed there."""
    hp = git(child, "config", "--get", "core.hooksPath").stdout.strip()
    if hp:
        return None, ("core.hooksPath is set (%s); the guard is not installed there, so only "
                      "the Claude Code hook and the agents' own checks protect this repo" % hp)
    r = git(child, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if r.returncode != 0:
        return None, "not a git repository"
    return os.path.join(r.stdout.strip(), "hooks"), None


def ensure_hooks(child, harness_dir, child_name=""):
    """Returns (changed, problems)."""
    d, problem = hooks_dir(child)
    if problem:
        return [], [problem]
    os.makedirs(d, exist_ok=True)
    changed, problems = [], []
    for name in HOOK_NAMES:
        path = os.path.join(d, name)
        want = hook_text(name, harness_dir, child_name)
        have = None
        if os.path.exists(path):
            with open(path, errors="replace") as fh:
                have = fh.read()
            if HOOK_MARK not in have:
                problems.append("a %s hook of its own already exists (%s); not replaced, so "
                                "add this line to it: python3 %s %s %s"
                                % (name, path, guard_path(harness_dir), name,
                                   '"$1"' if name == "commit-msg" else '"$@"'))
                continue
        if have != want:
            with open(path, "w") as fh:
                fh.write(want)
            changed.append(name)
        os.chmod(path, 0o755)
    return changed, problems


GLUE = re.compile(r"^(\.claude/(agents|commands)/[^/]+\.md|\.opencode/(command|agent)/[^/]+\.md|"
                  r"\.agents/(skills|rules|workflows|agents)/.+|\.codex/agents/.+|\.pi/(prompts|agents)/.+|"
                  r"opencode\.json)$")


# Generated files whose text carries no content marker. A skill policy is two ordinary Codex
# lines, so it is ours only when the SKILL.md beside it is; a pi prompt holds our own sentence.
SKILL_POLICY = re.compile(r"^\.agents/skills/sdd-[a-z-]+/agents/openai\.yaml$")
SKILL_POLICY_TEXT = "policy:\n  allow_implicit_invocation: false\n"
PI_PROMPT = re.compile(r"^\.pi/prompts/(sdd-[a-z-]+)\.md$")


def is_harness_file(child, path, rev=None):
    """True only for files the harness wrote: anything under .harness/, or generated glue
    whose own text points at the harness. A file is never judged by its name alone, so a
    repo's own `.claude/commands/deploy.md` or `sdd-tool.yaml` is never touched."""
    if path.startswith(".harness/"):
        return True
    if not GLUE.match(path):
        return False
    if rev:
        text = git(child, "show", "%s:%s" % (rev, path)).stdout
    else:
        try:
            with open(os.path.join(child, path), errors="replace") as fh:
                text = fh.read(65536)
        except OSError:
            return False
    if SKILL_POLICY.match(path) and text == SKILL_POLICY_TEXT:
        return is_harness_file(child, path[:-len("agents/openai.yaml")] + "SKILL.md", rev)
    pi = PI_PROMPT.match(path)
    if pi and "Run the harness `%s` workflow." % pi.group(1) in text:
        return True
    return first_hit(text, CONTENT_MARKERS) is not None


def tracked_footprint(child):
    """Committed files that show the harness (an old install)."""
    r = git(child, "ls-files", "-z")
    if r.returncode != 0:
        return []
    out = [p for p in r.stdout.split("\0") if p and is_harness_file(child, p, "HEAD")]
    for doc in ("AGENTS.md", "CLAUDE.md"):
        shown = git(child, "show", "HEAD:" + doc)
        if shown.returncode == 0 and "<!-- harness:begin -->" in shown.stdout:
            out.append(doc + " (harness block)")
    return out


# Inside .harness/ these are the operator's own work (see harness-owned-paths.sh): an old
# uncommitted install may hold real specs or a board, so cleanup keeps them and says so.
PROJECT_OWNED = tuple(".harness/" + p for p in (
    "harness.config.yaml", "init.project.sh", "specs/product.md", "specs/glossary.md",
    "specs/vision.md", "specs/architecture.md", "specs/adr/", "specs/epics/", "state/",
    "progress/", "umbrella.manifest.draft.yaml", "jira.pat"))

# Files under .harness/ that an install writes but the umbrella's own harness may not hold.
GENERATED = {".harness-version", ".opencode.stamp", ".escalation-arming", "telemetry.jsonl"}


def shipped(harness_dir, path):
    """True when `.harness/<rel>` is a file the harness itself ships (the umbrella's own
    copy has it) or one an install generates. Anything else under a child's .harness/ (a
    credential, an operator's note) is not provably ours, so cleanup keeps it."""
    rel = path[len(".harness/"):]
    return rel in GENERATED or os.path.isfile(os.path.join(harness_dir, rel))


# Settings glue (opencode.json) is shared with the operator's own keys, so a harness mention
# never proves the whole file is ours: cleanup keeps it, detach saves a copy before removing.
MIXED = ("opencode.json",)


def untracked_harness(child):
    r = git(child, "ls-files", "-z", "--others", "--", ".harness")
    return [p for p in r.stdout.split("\0") if p]


BLOCK = re.compile(r"\n?<!-- harness:begin -->.*?<!-- harness:end -->\n?", re.S)


STAMPS = {"opencode.json": ".harness/.opencode.stamp"}


def same_as_stamp(child, path):
    """True when `path` is byte-identical to the installer's stamped copy of it."""
    stamp = STAMPS.get(path)
    if not stamp:
        return False
    try:
        with open(os.path.join(child, path), "rb") as a, open(os.path.join(child, stamp), "rb") as b:
            return a.read() == b.read()
    except OSError:
        return False


def clean_leftovers(child, harness_dir=None):
    """Remove UNTRACKED harness files from a child with nothing committed. Returns removed."""
    if not os.path.isfile(os.path.join(child, ".harness", ".harness-version")):
        return []
    # --others without --exclude-standard lists ignored files too: the harness made them all.
    r = git(child, "ls-files", "-z", "--others", "--", ".harness", ".claude", ".opencode",
            ".agents", ".codex", ".pi/prompts", ".pi/agents", "opencode.json")
    paths = {p for p in r.stdout.split("\0") if p}
    removed = []
    # decide BEFORE anything is removed: the stamps live in .harness/ and go in the loop
    pristine = {p for p in MIXED if p in paths and same_as_stamp(child, p)}
    stamp = ".harness/.harness-version"
    # the stamp goes last: if a removal is interrupted, the next run still finds it and resumes.
    # Skill policies go first: each one is judged by the SKILL.md beside it.
    for p in sorted(paths, key=lambda q: (q == stamp, not SKILL_POLICY.match(q), q)):
        if p.startswith(PROJECT_OWNED):
            continue  # specs, board, config: the operator's work, never ours to delete
        if harness_dir and p.startswith(".harness/") and not shipped(harness_dir, p):
            continue  # not a file the harness ships: keep it (and report it below)
        if p in MIXED:
            # May hold the operator's own settings: remove it only when it was byte-identical
            # to the copy the installer stamped.
            if p not in pristine:
                continue
            os.remove(os.path.join(child, p))
            removed.append(p)
            continue
        if not is_harness_file(child, p):
            continue
        full = os.path.join(child, p)
        if os.path.islink(full) or os.path.isfile(full):
            os.remove(full)
            removed.append(p)
    for doc in ("AGENTS.md", "CLAUDE.md"):
        full = os.path.join(child, doc)
        if not os.path.isfile(full):
            continue
        with open(full) as fh:
            text = fh.read()
        if "<!-- harness:begin -->" not in text:
            continue
        stripped = BLOCK.sub("\n", text).strip("\n")
        stripped = stripped + "\n" if stripped else ""
        head = git(child, "show", "HEAD:" + doc)
        if head.returncode != 0 and not stripped.strip():
            os.remove(full)
            removed.append(doc)
        elif head.returncode == 0 and stripped.strip() == head.stdout.strip():
            with open(full, "w") as fh:
                fh.write(head.stdout)
            removed.append(doc + " (harness block)")
    # drop now-empty directories the harness made
    for top in (".harness", ".claude/agents", ".claude/commands", ".claude", ".opencode",
                ".agents/skills", ".agents/agents", ".agents", ".pi/prompts", ".pi/agents", ".pi"):
        full = os.path.join(child, top)
        for dirpath, _dirs, _files in os.walk(full, topdown=False):
            try:
                os.rmdir(dirpath)
            except OSError:
                pass
    return removed


# ── Claude Code hook in the umbrella ──────────────────────────────────────────────────

CLAUDE_CMD = 'python3 "$CLAUDE_PROJECT_DIR/.harness/tools/footprint.py" claude-hook'


def ensure_claude_hook(umbrella):
    """Add the PreToolUse hook to <umbrella>/.claude/settings.json. Returns a status word."""
    path = os.path.join(umbrella, ".claude", "settings.json")
    data = {}
    if os.path.exists(path):
        try:
            with open(path) as fh:
                data = json.load(fh)
        except (OSError, ValueError) as err:
            return "unreadable (%s); add the hook by hand: %s" % (err, CLAUDE_CMD)
        if not isinstance(data, dict):
            return "not a JSON object; add the hook by hand: %s" % CLAUDE_CMD
    pre = data.setdefault("hooks", {}).setdefault("PreToolUse", [])
    for group in pre:
        for h in (group or {}).get("hooks", []):
            if "footprint.py" in str(h.get("command", "")) and "claude-hook" in str(h.get("command", "")):
                return "present"
    pre.append({"matcher": "Bash", "hooks": [{"type": "command", "command": CLAUDE_CMD}]})
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        json.dump(data, fh, indent=2)
        fh.write("\n")
    return "added"


def split_segments(command):
    """Simple commands as word lists, split on ; & | ( ) and newlines OUTSIDE quotes, so
    a `;` inside a quoted PR body never cuts the body short."""
    lex = shlex.shlex(command, posix=True, punctuation_chars=";&|()\n")
    lex.whitespace = " \t\r"
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        toks = list(lex)
    except ValueError:
        return [command.split()]
    segs, cur = [], []
    for t in toks:
        if t and all(c in ";&|()\n" for c in t):
            if cur:
                segs.append(cur)
            cur = []
        else:
            cur.append(t)
    if cur:
        segs.append(cur)
    return segs


def segment_dirs(cwd, w):
    """Directories a command acts on: `cd X` changes cwd; `git -C X` names one."""
    dirs = []
    if w[:1] == ["cd"] and len(w) > 1:
        return os.path.normpath(os.path.join(cwd, os.path.expanduser(w[1]))), []
    for i, tok in enumerate(w):
        if tok == "-C" and i + 1 < len(w) and w[0] == "git":
            dirs.append(os.path.normpath(os.path.join(cwd, os.path.expanduser(w[i + 1]))))
    return cwd, dirs


def origin_slug(child):
    url = git(child, "remote", "get-url", "origin").stdout.strip()
    m = re.search(r"[:/]([^/:]+/[^/]+?)(\.git)?/?$", url)
    return m.group(1).lower() if m else None


GH_GLOBAL_WITH_VALUE = ("-R", "--repo", "--hostname")


def gh_words(w):
    """A gh command with the flags placed before its subcommand removed: `gh -R o/r pr
    create ...` -> `gh pr create ...`. gh accepts -R/--repo ahead of the subcommand."""
    if w[:1] != ["gh"]:
        return w
    i = 1
    while i < len(w) and w[i].startswith("-"):
        flag = w[i].partition("=")[0]
        i += 2 if flag in GH_GLOBAL_WITH_VALUE and "=" not in w[i] and flag == w[i] else 1
    return ["gh"] + w[i:]


LABEL_FLAGS = ("--label", "-l", "--add-label", "--remove-label")


def read_text(cwd, name, raw):
    """A file's text for scanning; `-` means stdin, so the whole command (a here-doc) is used."""
    if name == "-":
        return [raw]
    try:
        with open(os.path.join(cwd, os.path.expanduser(name)), errors="replace") as fh:
            return [fh.read()]
    except OSError:
        return []


def gh_text_values(w, cwd, raw):
    """Text values in a gh pr|issue|api call: titles, bodies, body files, api fields."""
    vals = []
    api = w[1:2] == ["api"]
    for i, tok in enumerate(w):
        nxt = w[i + 1] if i + 1 < len(w) else None
        flag, _, inline = tok.partition("=")
        if api and flag in ("-f", "-F", "--field", "--raw-field") and (inline or nxt):
            val = tok[len(flag) + 1:] if inline else nxt
            vals.append(val)
            key, _, ref = val.partition("=")
            if flag in ("-F", "--field") and ref.startswith("@"):
                vals += read_text(cwd, ref[1:], raw)  # -F key=@file reads the value from a file
            continue
        if api and flag == "--input" and (inline or nxt):
            vals += read_text(cwd, inline or nxt, raw)  # the whole request body
            continue
        if flag in ("--body-file", "-F") and (inline or nxt) == "-":
            vals.append(raw)  # body on stdin (a here-doc): scan the whole command
            continue
        if flag in ("--title", "-t", "--body", "-b", "--subject") and (inline or nxt):
            vals.append(inline or nxt)
        elif flag in ("--body-file", "-F") and (inline or nxt):
            f = inline or nxt
            if f != "-":
                try:
                    with open(os.path.join(cwd, os.path.expanduser(f)), errors="replace") as fh:
                        vals.append(fh.read())
                except OSError:
                    pass
    return vals


def claude_hook(harness_dir, stdin_text):
    try:
        event = json.loads(stdin_text or "{}")
    except ValueError:
        return 0
    if event.get("tool_name") != "Bash":
        return 0
    command = str((event.get("tool_input") or {}).get("command", ""))
    cwd = event.get("cwd") or os.getcwd()
    try:
        _mf, repos = load(harness_dir)
    except (OSError, ValueError):
        return 0
    if not none_children(repos) or not command.strip():
        return 0
    slugs = None
    problems = []
    for w in split_segments(command):
        cwd, extra = segment_dirs(cwd, w)
        targets = [cwd] + extra
        hit = next((c for c in (child_for(t, repos) for t in targets) if c), None)
        if not hit and w[:1] == ["gh"]:
            for i, tok in enumerate(w):
                flag, _, inline = tok.partition("=")
                if flag in ("-R", "--repo") and (inline or i + 1 < len(w)):
                    want = (inline or w[i + 1]).lower().rstrip("/")
                    want = "/".join(want.split("/")[-2:])
                    if slugs is None:
                        slugs = {origin_slug(e["abs"]): k for k, e in
                                 none_children(repos).items() if os.path.isdir(e["abs"])}
                    hit = slugs.get(want)
        if not hit:
            continue
        if w[:1] == ["git"] or "git" in w:
            if "--no-verify" in w:
                problems.append("%s: --no-verify skips the footprint guard" % hit)
            if any("core.hookspath" in t.lower() for t in w):
                problems.append("%s: overriding core.hooksPath skips the footprint guard" % hit)
            if "commit" in w:
                after = w[w.index("commit") + 1:]
                if any(re.match(r"^-[A-Za-z]*n[A-Za-z]*$", t) for t in after if not t.startswith("--")):
                    problems.append("%s: git commit -n skips the footprint guard" % hit)
        g = gh_words(w)
        if g[:1] == ["gh"] and len(g) > 2 and (g[1] == "api" or g[1] in ("pr", "issue") and
                                               g[2] in ("create", "edit", "comment", "review",
                                                        "close", "merge")):
            for text in gh_text_values(g, cwd, command):
                problems += ["%s: %s" % (hit, f) for f in message_findings(text, "gh text")]
            if g[1] in ("pr", "issue") and any(t.partition("=")[0] in LABEL_FLAGS for t in g[3:]):
                problems.append("%s: labels on a PR or issue show the tooling" % hit)
        if g[:1] == ["gh"] and len(g) > 2 and g[1] == "label":
            problems.append("%s: creating or editing labels shows the tooling" % hit)
    if problems:
        print("footprint guard blocked this command (the repo is marked footprint: none in "
              "the umbrella manifest):", file=sys.stderr)
        for p in dict.fromkeys(problems):
            print("  - " + p, file=sys.stderr)
        print("Reword it with no harness ids or wording, and never skip git hooks.",
              file=sys.stderr)
        return 2
    return 0


# ── commands run from the umbrella ────────────────────────────────────────────────────

def umbrella_root(harness_dir):
    return os.path.dirname(os.path.abspath(harness_dir))


def cmd_setup(harness_dir, names):
    mf, repos = load(harness_dir)
    if not mf:
        say("no umbrella manifest; nothing to set up")
        return 0
    kids = bare_children(repos)
    for n in names:
        if n not in repos:
            say("no manifest entry %r" % n)
            return 2
    targets = [n for n in (names or sorted(kids)) if n in kids]
    for n in targets:
        child = kids[n]["abs"]
        guarded = kids[n]["footprint"] == "none"
        kind = "invisible" if guarded else "open"
        if not os.path.isdir(child):
            print("  %s %-20s missing at %s" % (kind, n, child))
            continue
        tracked = tracked_footprint(child)
        removed = [] if tracked else clean_leftovers(child, harness_dir)
        changed, problems = ensure_hooks(child, harness_dir, n) if guarded else ([], [])
        state = "guard hooks %s" % ("installed" if changed else "ok") if guarded else "no guards"
        print("  %s %-20s %s" % (kind, n, state))
        for p in removed:
            print("     removed leftover: %s" % p)
        kept = [] if tracked else untracked_harness(child)  # whatever cleanup did not prove ours
        mixed = [p for p in MIXED if not tracked and p not in removed
                 and os.path.isfile(os.path.join(child, p))
                 and is_harness_file(child, p)]
        if mixed:
            print("     ⚠️  kept %s: it may hold your own settings; remove the harness lines by hand"
                  % ", ".join(mixed))
        if kept:
            print("     ⚠️  kept %d file(s) of your own work in .harness/ (e.g. %s); move them "
                  "to the umbrella, then delete the child's .harness/" % (len(kept), kept[0]))
        if tracked:
            print("     ⚠️  %d committed harness file(s) from an old install, e.g. %s — remove "
                  "them with: python3 .harness/tools/footprint.py detach %s"
                  % (len(tracked), tracked[0], n))
        for p in problems:
            print("     ⚠️  %s" % p)
    if none_children(repos):
        st = ensure_claude_hook(umbrella_root(harness_dir))
        print("  claude code hook: %s" % st)
    return 0


def cmd_audit(harness_dir):
    try:
        mf, repos = load(harness_dir)
    except (OSError, ValueError) as err:
        print("⚠️  umbrella manifest: %s" % err)
        return 0
    kids = bare_children(repos)
    if not kids:
        return 0
    for n in sorted(kids):
        child = kids[n]["abs"]
        guarded = kids[n]["footprint"] == "none"
        kind = "invisible" if guarded else "open"
        if not os.path.isdir(os.path.join(child, ".git")) and not os.path.isfile(
                os.path.join(child, ".git")):
            print("⚠️  %s child %s: not a git checkout at %s" % (kind, n, child))
            continue
        changed, problems = ensure_hooks(child, harness_dir, n) if guarded else ([], [])
        tracked = tracked_footprint(child)
        left = [] if tracked else untracked_harness(child)
        kept = [p for p in left if p.startswith(PROJECT_OWNED)]
        if changed:
            print("ℹ️  invisible child %s: guard hooks re-installed (%s)" % (n, ", ".join(changed)))
        if tracked:
            print("⚠️  %s child %s: %d committed harness file(s) from an old install, "
                  "e.g. %s.%s Remove with: python3 .harness/tools/footprint.py "
                  "detach %s" % (kind, n, len(tracked), tracked[0],
                                 " Others can see them." if guarded else "", n))
        if len(left) > len(kept):
            print("⚠️  %s child %s: %d untracked harness file(s); remove with: "
                  "python3 .harness/tools/footprint.py setup %s" % (kind, n, len(left) - len(kept), n))
        if kept:
            print("⚠️  %s child %s: %d file(s) of your own work in its .harness/ (e.g. %s); "
                  "move them to the umbrella, then delete the child's .harness/"
                  % (kind, n, len(kept), kept[0]))
        for p in problems:
            print("⚠️  invisible child %s: %s" % (n, p))
        if not (changed or tracked or left or problems):
            print("ℹ️  %s child %s: no harness files, %s"
                  % (kind, n, "guard hooks ok" if guarded else "no guards"))
    if not none_children(repos):
        return 0
    st = ensure_claude_hook(umbrella_root(harness_dir))
    if st == "added":
        print("ℹ️  claude code footprint hook added to .claude/settings.json")
    elif st != "present":
        print("⚠️  claude code footprint hook: %s" % st)
    return 0


def set_footprint(manifest, name, value):
    with open(manifest) as fh:
        lines = fh.read().split("\n")
    inside, at, end, fp_line = False, None, None, None
    for i, line in enumerate(lines):
        if line and not line[0].isspace() and not line.startswith("#"):
            if at is not None and end is None:
                end = i
            inside = strip_comment(line).strip() == "repos:"
            continue
        if not inside:
            continue
        if re.match(r"^  [A-Za-z0-9_.-]+:\s*(#.*)?$", line):
            if at is not None and end is None:
                end = i
            if re.match(r"^  %s:\s*(#.*)?$" % re.escape(name), line):
                at = i
            continue
        if at is not None and end is None and re.match(r"^    footprint:", line):
            fp_line = i
    if at is None:
        raise ValueError("no manifest entry %r" % name)
    if fp_line is not None:
        lines[fp_line] = "    footprint: %s" % value
    else:
        lines.insert(at + 1, "    footprint: %s" % value)
    target = os.path.realpath(manifest)  # a symlinked manifest keeps its link
    tmp = target + ".%d.tmp" % os.getpid()
    with open(tmp, "w") as fh:
        fh.write("\n".join(lines))
    try:
        os.chmod(tmp, os.stat(target).st_mode & 0o7777)
    except OSError:
        pass
    os.replace(tmp, target)  # atomic: a guard hook never reads a half-written manifest


def cmd_detach(harness_dir, name, value=None):
    """Remove a committed install. The entry becomes `value`, or stays `open`, or `none`."""
    mf, repos = load(harness_dir)
    if not mf or name not in repos:
        say("no manifest entry %r" % name)
        return 2
    value = value or ("open" if repos[name]["footprint"] == "open" else "none")
    child = repos[name]["abs"]
    if git(child, "status", "--porcelain", "--untracked-files=no").stdout.strip():
        say("%s has uncommitted changes; commit or stash them first" % child)
        return 1
    tracked = tracked_footprint(child)
    if not tracked:
        set_footprint(mf, name, value)
        print("%s: no committed harness files; marked footprint: %s" % (name, value))
        return cmd_setup(harness_dir, [name])
    if git(child, "rev-parse", "-q", "--verify", "refs/heads/" + DETACH_BRANCH).returncode == 0:
        say("branch %s already exists in %s; delete it or finish it first" % (DETACH_BRANCH, child))
        return 1
    # Your own specs, board or config committed there are copied to the umbrella first:
    # removing them from the child must never be the only copy you have.
    saved = os.path.join(harness_dir, "detached", name)
    mine = [p for p in tracked if p.startswith(PROJECT_OWNED) or p in MIXED]
    for p in mine:
        blob = subprocess.run(["git", "-C", child, "show", "HEAD:" + p], capture_output=True)
        dest = os.path.join(saved, p[len(".harness/"):] if p.startswith(".harness/") else p)
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        with open(dest, "wb") as fh:
            fh.write(blob.stdout)
    base = git(child, "symbolic-ref", "-q", "--short", "HEAD").stdout.strip() or "HEAD"
    git(child, "switch", "-q", "-c", DETACH_BRANCH, check=True)
    paths = [p for p in tracked if not p.endswith("(harness block)")]
    if paths:
        git(child, "rm", "-r", "-q", "--", *paths, check=True)
    for doc in ("AGENTS.md", "CLAUDE.md"):
        if doc + " (harness block)" not in tracked:
            continue
        full = os.path.join(child, doc)
        with open(full) as fh:
            text = BLOCK.sub("\n", fh.read()).strip("\n")
        if text.strip():
            with open(full, "w") as fh:
                fh.write(text + "\n")
            git(child, "add", "--", doc, check=True)
        else:
            git(child, "rm", "-q", "--", doc, check=True)
    gi = os.path.join(child, ".gitignore")
    if os.path.isfile(gi) and git(child, "ls-files", "--error-unmatch", ".gitignore").returncode == 0:
        with open(gi) as fh:
            kept = [l for l in fh.read().split("\n") if ".harness" not in l]
        with open(gi, "w") as fh:
            fh.write("\n".join(kept))
        git(child, "add", "--", ".gitignore", check=True)
    # Commit before installing the guard, so the cleanup itself is never blocked.
    r = git(child, "commit", "-q", "-m", DETACH_MESSAGE)
    if r.returncode != 0:
        say("commit failed: %s" % (r.stderr.strip() or r.stdout.strip()))
        return 1
    set_footprint(mf, name, value)
    print("%s: removed %d harness file(s) on branch %s (from %s) with a plain commit; marked "
          "footprint: %s." % (name, len(tracked), DETACH_BRANCH, base, value))
    if mine:
        print("   Copied %d file(s) of your own work (specs, board, config) to %s first."
              % (len(mine), saved))
    if value == "open":
        print("   PR-loop settings (enabled, auto_merge, blocking_severities) now come from the "
              "umbrella's harness.config.yaml; compare them with the child's saved copy.")
    print("   Nothing was pushed. When you are ready:")
    print("   git -C %s push -u origin %s && (cd %s && gh pr create --fill)"
          % (shlex.quote(child), DETACH_BRANCH, shlex.quote(child)))
    return cmd_setup(harness_dir, [name])


def cmd_list(harness_dir):
    _mf, repos = load(harness_dir)
    for n in sorted(repos):
        print("%s\t%s\t%s" % (n, repos[n]["footprint"], repos[n]["abs"]))
    return 0


def main(argv):
    harness_dir = HARNESS_DIR
    args = list(argv)
    if args[:1] == ["--harness"] and len(args) > 1:
        harness_dir = os.path.abspath(args[1])
        args = args[2:]
    if not args or args[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if args else 2
    cmd, rest = args[0], args[1:]
    try:
        if cmd == "commit-msg" and len(rest) == 1:
            return hook_commit_msg(rest[0], harness_dir)
        if cmd == "pre-push":
            return hook_pre_push(sys.stdin.read(), harness_dir)
        if cmd == "claude-hook":
            return claude_hook(harness_dir, sys.stdin.read())
        if cmd == "check-text":
            texts = []
            for f in rest or ["-"]:
                if f == "-":
                    texts.append(sys.stdin.read())
                else:
                    with open(f, errors="replace") as fh:
                        texts.append(fh.read())
            found = [x for t in texts for x in message_findings(t, "text")]
            for f in found:
                print("  - " + f, file=sys.stderr)
            return 1 if found else 0
        if cmd == "setup":
            return cmd_setup(harness_dir, rest)
        if cmd == "audit" and not rest:
            return cmd_audit(harness_dir)
        if cmd == "detach" and len(rest) == 2 and rest[0] in ("--footprint=none", "--footprint=open"):
            return cmd_detach(harness_dir, rest[1], rest[0].partition("=")[2])
        if cmd == "detach" and len(rest) == 1 and not rest[0].startswith("-"):
            return cmd_detach(harness_dir, rest[0])
        if cmd == "list" and not rest:
            return cmd_list(harness_dir)
        if cmd == "which" and len(rest) <= 1:
            _mf, repos = load(harness_dir)
            name = child_for(rest[0] if rest else os.getcwd(), repos)
            if name:
                print(name)
            return 0 if name else 1
    except (OSError, ValueError, RuntimeError) as err:
        say(str(err))
        return 2
    say("unknown command %r (see --help)" % " ".join(args))
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
