#!/usr/bin/env python3
"""review-lane.py — who reviews this change: Codex alone, or the internal Reviewer? (E99-F202)

Every change used to get two reviewers: the internal one, then Codex on the PR. For a small,
low-risk fix the first adds rounds and rarely a defect. This decides from recorded state, so
no agent judges its own work "low risk".

Prints one word:
  codex     the PR loop's Codex review is the independent review
  internal  spawn the Reviewer, as before

`codex` needs ALL of these. Anything that cannot be established is `internal`:
  - the board row exists and is `sdd: false`, with no slices;
  - `pr_loop.enabled` is true (HARNESS_PR_LOOP_ENABLED wins), so Codex really will review;
  - git can list the change, and it is not empty;
  - no changed path, nor the row's title, contains a risk word (RISK below);
  - no changed path matches `review.risk_paths` in harness.config.yaml;
  - no changed path is a file that decides how changes are reviewed;
  - everything is committed, and at most MAX_LINES production lines are added or removed.

Usage: review-lane.py E##-F## [--repo DIR] [--base REF]
  --repo  the tree the branch lives in (default: the current directory)
  --base  what the branch is measured against (default: the default branch)

stdout: the word. stderr: why. Exit codes: 0 decided, 4 usage error.
"""
import argparse
import json
import os
import re
import subprocess
import sys

MAX_LINES = 400
# Matched on words, after splitting camelCase, acronyms and punctuation: `auth` must not match
# `author`. STEMS match any word that starts with them (authentication, encrypted, migrate).
RISK = set("""
auth authn authz login logout signin signup session sessions oauth oidc sso saml jwt cognito
token tokens key keys apikey apikeys acl rbac role roles iam policy policies middleware csrf cors
cookie cookies crypto kms webhook webhooks signature signatures
checkout stripe refund refunds legal terms consent gdpr pii erasure erase retention notice
schema schemas sql infra infrastructure terraform cdk cloudformation stack stacks
deploy deployment deployments workflows
""".split())
STEMS = ("authenticat", "authoriz", "authoris", "encrypt", "decrypt", "password", "credential", "secret",
         "permission", "payment", "billing", "invoice", "subscri", "privacy", "migrat")
# Files that decide how a change is reviewed: editing one never skips the Reviewer.
REVIEW_RULES = re.compile(r"(^|/)(harness\.config\.yaml|harness-install\.sh"
                          r"|tools/(review-lane\.py|pr-gate\.sh|test-gate\.py|wait-for-codex\.sh)"
                          r"|agents/(reviewer|orchestrator)\.(md|toml)|sdd-(pr-loop|next)(\.md|/SKILL\.md)|CODEOWNERS)$")
TEST = re.compile(r"(^|/)(tests?|__tests__|spec|e2e|fixtures?)/|[._-](test|spec)\.[^/]+$|(^|/)test_[^/]+$")

def harness_dir():
    return os.environ.get("HARNESS_DIR") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def split_words(text):
    text = re.sub(r"([a-z0-9])([A-Z])|([A-Z])(?=[A-Z][a-z])", r"\1\3 \2", text)
    return set(re.findall(r"[a-z]+", text.lower()))


def risky(text):
    return sorted(w for w in split_words(text) if w in RISK or w.startswith(STEMS))


def bookkeeping(hdir):
    """Matches the harness's own records: the board, progress notes, and the release files."""
    own = r"\.harness/" if os.path.basename(os.path.abspath(hdir)) == ".harness" else ""
    return re.compile(r"^%s(progress/|state/tasks\.json$)|^(CHANGELOG\.md|VERSION)$" % own)


def config_block(lines, name):
    """The indented lines under a top-level `name:`, comments and blanks dropped."""
    out, on = [], False
    for line in lines:
        if re.match(r"\S", line) and not line.startswith("#"):
            on = re.match(re.escape(name) + r":\s*(#.*)?$", line) is not None
        elif on and line.strip() and not line.strip().startswith("#"):
            out.append(line.rstrip("\n"))
    return out


def pr_loop_on(lines):
    env = os.environ.get("HARNESS_PR_LOOP_ENABLED")
    if env:
        return env == "true"
    for line in config_block(lines, "pr_loop"):
        m = re.match(r"\s+enabled:\s*([^#]*)", line)
        if m:
            return m.group(1).strip() == "true"
    return False


def scalar(raw):
    """One YAML list value. Raises ValueError on a form or an escape it cannot read."""
    if raw.startswith('"'):
        m = re.fullmatch(r'("(?:[^"\\]|\\.)*")(\s+#.*)?', raw)
        val = json.loads(m.group(1)) if m else ""      # the JSON escapes are YAML's too
    elif raw.startswith("'"):
        m = re.fullmatch(r"'((?:[^']|'')*)'(\s+#.*)?", raw)
        val = m.group(1).replace("''", "'") if m else ""
    else:
        val = "" if raw[:1] in "[{&*!|>#" else re.sub(r"\s+#.*$", "", raw)
        val = "" if re.search(r":(\s|$)", val) else val
    if not val:
        raise ValueError("review.risk_paths has an entry it cannot read: %s" % raw)
    return val


def risk_paths(lines):
    """`review.risk_paths` as a block list of regexes. Raises ValueError on any other shape."""
    out, on = [], False
    if any(re.match(r"review:\s*[^\s#]", line) for line in lines):
        raise ValueError("review must be a block")
    for line in config_block(lines, "review"):
        m = re.match(r"\s+risk_paths:\s*(.*)$", line)
        if m:
            rest = re.sub(r"(^|\s)#.*$", "", m.group(1)).strip()
            if rest not in ("", "[]"):
                raise ValueError("review.risk_paths must be a block list")
            on = rest == ""
            continue
        m = re.match(r"\s+-\s+(.*)$", line)
        if on and m:
            out.append(re.compile(scalar(m.group(1).strip())))
        elif on and not re.match(r"\s+[\w-]+:(\s|$)", line):
            raise ValueError("review.risk_paths has a line it cannot read: %s" % line.strip())
        else:
            on = False
    # Whatever names the key but was not read as it (quoted, misplaced, misspelled) is refused.
    named = sum(1 for l in lines if re.search(r"risk.?paths?\b", re.sub(r"(^|\s)#.*$", "", l)))
    if named != sum(1 for l in config_block(lines, "review") if re.match(r"\s+risk_paths:", l)):
        raise ValueError("risk_paths is set somewhere it cannot be read")
    return out


def git(repo, *args):
    r = subprocess.run(["git", "-C", repo, "-c", "core.quotePath=false"] + list(args),
                       capture_output=True, text=True, timeout=60)
    if r.returncode:
        raise OSError("git %s failed: %s" % (args[0], r.stderr.strip()[:200]))
    return r.stdout


def changes(repo, base):
    """[(path, lines added + removed)] of the committed branch against the merge base."""
    bases = [base] if base else ["origin/HEAD", "origin/main", "origin/master", "main", "master"]
    for b in bases:
        try:
            start = git(repo, "merge-base", b, "HEAD").strip()
            break
        except OSError:
            continue
    else:
        raise OSError("no base to measure against")
    # A submodule bump is one line here and any amount of code there.
    raw = git(repo, "diff", "--raw", "--no-renames", "--ignore-submodules=none", start, "HEAD")
    if re.search(r"^:(160000 |\d+ 160000 )", raw, re.M):
        raise OSError("a submodule pointer changed, so its size is unknown")
    out = []
    # --no-renames: a file moved OUT of a risky folder must still show its old path.
    for row in git(repo, "diff", "--numstat", "--no-renames", "-z", start, "HEAD").split("\0"):
        if row:
            add, gone, path = row.split("\t", 2)
            # "-" is a binary file: no line count, so treat it as too large.
            out.append((path, int(add) + int(gone) if add.isdigit() else MAX_LINES + 1))
    return out


def uncommitted(repo):
    """Paths that differ from HEAD. The PR carries HEAD, so the lane must be judged on it."""
    return [row[3:] for row in git(repo, "status", "--porcelain", "--no-renames", "-uall", "-z").split("\0") if row]


def decide(title, paths, patterns, own):
    """(lane, why) for a change that is already known to be eligible."""
    work = [(p, n) for p, n in paths if not own.search(p)]
    if not work:
        return "internal", "no change to review"
    hit = risky(title)
    if hit:
        return "internal", "title names: " + ", ".join(hit)
    for path, _ in work:
        if REVIEW_RULES.search(path):
            return "internal", "%s decides how changes are reviewed" % path
        hit = risky(path)
        if hit:
            return "internal", "%s touches: %s" % (path, ", ".join(hit))
        for pat in patterns:
            if pat.search(path):
                return "internal", "%s matches review.risk_paths %s" % (path, pat.pattern)
    size = sum(n for p, n in work if not TEST.search(p))
    if size > MAX_LINES:
        return "internal", "%d production lines changed (limit %d)" % (size, MAX_LINES)
    return "codex", "sdd:false, low risk, %d production lines" % size


def lane(fid, repo, base):
    hdir = harness_dir()
    with open(os.path.join(hdir, "state", "tasks.json"), encoding="utf-8") as fh:
        rows = [f for e in json.load(fh)["epics"] for f in e.get("features", []) if f.get("id") == fid]
    if len(rows) != 1:
        return "internal", "%s is not one row on the board" % fid
    if rows[0].get("sdd") is not False or rows[0].get("slices"):
        return "internal", "a specced or sliced feature"
    with open(os.path.join(hdir, "harness.config.yaml"), encoding="utf-8") as fh:
        lines = fh.readlines()
    if not pr_loop_on(lines):
        return "internal", "pr_loop is off, so no Codex review"
    own = bookkeeping(hdir)
    dirty = [p for p in uncommitted(repo) if not own.search(p)]
    if dirty:
        return "internal", "%s is not committed, so the PR would not carry it" % dirty[0]
    return decide(str(rows[0].get("title", "")), changes(repo, base), risk_paths(lines), own)


def main():
    ap = argparse.ArgumentParser(prog="review-lane.py")
    ap.add_argument("feature")
    ap.add_argument("--repo", default=".")
    ap.add_argument("--base", default="")
    try:
        a = ap.parse_args()
    except SystemExit as e:
        return 4 if e.code else 0
    if not re.fullmatch(r"E\d+-F\d+", a.feature):
        print("review-lane.py: expected E##-F##", file=sys.stderr)
        return 4
    try:
        word, why = lane(a.feature, a.repo, a.base)
    except Exception as e:  # fail closed: whatever broke, a Reviewer looks at the change
        word, why = "internal", "could not decide: %s" % e
    print(word)
    print("review-lane: %s (%s)" % (word, why), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
