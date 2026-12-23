#!/usr/bin/env python3
"""test-select.py — pick the harness suites a change can affect. (E99-F197)

tools/focused-tests.sh used to pick every suite whose text names a changed file. In this
repository that picks almost everything: 61 of 100 suites run harness-install.sh, 56 run
init.sh, 53 read VERSION. A focused round was a full run under another name.

The file is the wrong unit for a file every suite uses. The unit that varies is WHAT the
diff changed. So, per changed file:

  cold file   (named by fewer than HOT_SHARE of the suites): the suites that name it, as
              before. Comment lines do not count as naming it.
  hot file    the terms the diff adds or removes in it: --flags, ENV_VARS, snake_case
              names, config keys, file paths and backticked phrases. A suite is picked when
              its code names one of them. Terms that half the suites name say nothing and
              are dropped; terms no suite names are dropped. Plus SMOKE suites for that file.
              No usable term at all ⇒ every suite that names the file.
  test file   itself.
  plumbing    tests/lib, tests/fixtures, the dash allowlist, run-tests.sh ⇒ every suite.

Picking too much is safe; picking too little delays a failure to the full gate, which
still runs on the tree a Reviewer approves (this repository has no CI test run, so that
gate is the only full run). So every fallback picks more.

Usage:
  test-select.py [--base REF] [--explain] [FILE...]   suites, one per line (stdout)
      FILEs default to the lines of $HARNESS_CHANGED_FILES; REF (what the diff terms are
      read against) to $HARNESS_CHANGED_FROM, else $HARNESS_TEST_BASE, else origin/main. Prints ALL when every suite is needed.
  --root DIR  select for the checkout at DIR (default: the one this copy lives in)
  test-select.py --replay N [--base REF] [--explain]  replay the last N PRs merged into REF
      For each, select from its non-test changes and report how many suites were picked
      and whether the suites the PR itself edited were among them (recall proxy).

Exit codes: 0; 2 usage.
"""

import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOT_SHARE = 0.30
HOT_MIN = 10          # below this many naming suites, a file is never "hot"
NOISE_SHARE = 0.50
PLUMBING = re.compile(r"^(tests/lib/|tests/fixtures/|tests/dash-allowlist\.txt$|tools/run-tests\.sh$)")
# Suites that exercise each hot file's main paths end to end. Any change to the file runs them.
SMOKE = {
    "harness-install.sh": ["test_install.sh", "test_cascade.sh", "test_self_mode.sh"],
    "init.sh": ["test_init_drift_guard.sh", "test_install.sh"],
}
TERM_PATTERNS = [
    re.compile(r"--[a-z][a-z0-9-]{2,}"),                       # flags
    re.compile(r"\b[A-Z][A-Z0-9]*_[A-Z0-9_]{2,}\b"),            # ENV_VARS
    re.compile(r"\b[a-z][a-z0-9]*_[a-z0-9_]{2,}\b"),            # snake_case names, keys
    re.compile(r"\b[\w.-]+/[\w./-]+\.(?:md|sh|py|mjs|yaml|json)\b"),  # paths
    re.compile(r"\b[\w-]+\.(?:md|sh|py|mjs|yaml|json)\b"),      # file names
    re.compile(r"`([^`\n]{4,60})`"),                            # backticked phrases
]
STOP = {"--help", "--name-only", "--porcelain", "--quiet", "--short", "--verify",
        "--show-current", "--is-inside-work-tree", "--abbrev-ref"}


def git(*args, cwd=ROOT):
    r = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True,
                       errors="replace")
    return r.stdout if r.returncode == 0 else None


def suites(root=ROOT):
    d = os.path.join(root, "tests")
    return sorted(f for f in os.listdir(d) if f.startswith("test_") and f.endswith(".sh"))


def code_of(path):
    """A suite's text without its comment lines."""
    try:
        with open(path, errors="replace") as fh:
            return "\n".join(l for l in fh.read().splitlines() if not l.lstrip().startswith("#"))
    except OSError:
        return ""


def strip_comments(raw):
    return "\n".join(l for l in raw.splitlines() if not l.lstrip().startswith("#"))


class Corpus:
    """Each suite's code, plus the code of the tests/lib helpers it names: a suite that
    runs the installer through a helper depends on what the helper names."""

    def __init__(self, root=ROOT, rev=None):
        self.root = root
        self.names = suites(root) if rev is None else [
            p.split("/")[-1] for p in (git("ls-tree", "--name-only", rev, "tests/", cwd=root)
                                       or "").split()
            if re.match(r"tests/test_.*\.sh$", p)]
        def read(rel):
            if rev is None:
                return code_of(os.path.join(root, rel))
            return strip_comments(git("show", "%s:%s" % (rev, rel), cwd=root) or "")
        if rev is None:
            libs = [os.path.relpath(os.path.join(d, f), root)
                    for d, _s, fs in os.walk(os.path.join(root, "tests", "lib")) for f in fs
                    if f.endswith(".sh")]
        else:
            libs = [p for p in (git("ls-tree", "-r", "--name-only", rev, "tests/lib/", cwd=root)
                                or "").split() if p.endswith(".sh")]
        lib_text = {p: read(p) for p in libs}
        self.text = {}
        for n in self.names:
            own = read("tests/" + n)
            extra = [t for p, t in sorted(lib_text.items())
                     if "/".join(p.split("/")[-2:]) in own or "lib/" + p.split("/")[-1] in own]
            self.text[n] = "\n".join([own] + extra)

    def naming(self, needle):
        return [n for n in self.names if needle in self.text[n]]


def diff_terms(path, base, head=None, root=ROOT):
    args = ["diff", "-U0", "--no-color", base] + ([head] if head else []) + ["--", path]
    out = git(*args, cwd=root)
    if out is None:
        return None
    terms = set()
    for line in out.splitlines():
        if not line or line[0] not in "+-" or line.startswith(("+++", "---")):
            continue
        for pat in TERM_PATTERNS:
            for m in pat.finditer(line[1:]):
                t = m.group(1) if pat.groups else m.group(0)
                if len(t) >= 4 and t not in STOP:
                    terms.add(t)
    return terms


def select(files, base, corpus, head=None, explain=None):
    total = len(corpus.names)
    picked = set()
    why = explain if explain is not None else []
    for path in files:
        if not path:
            continue
        if PLUMBING.match(path):
            why.append("%s: shared test plumbing -> ALL" % path)
            return None
        if re.match(r"^tests/test_.*\.sh$", path):
            name = path.split("/")[-1]
            if name in corpus.text:
                picked.add(name)
            continue
        base_name = path.split("/")[-1]
        named = corpus.naming(base_name)
        if not named:
            why.append("UNTRACED (no suite names it): %s" % path)
            continue
        if len(named) < max(HOT_SHARE * total, HOT_MIN):
            picked.update(named)
            why.append("%s: %d suite(s) name it" % (path, len(named)))
            continue
        terms = diff_terms(path, base, head, corpus.root)
        useful = {}
        for t in sorted(terms or ()):
            hits = [n for n in named if t in corpus.text[n]]
            if hits and len(hits) < NOISE_SHARE * total:
                useful[t] = hits
        smoke = [s for s in SMOKE.get(base_name, []) if s in corpus.text]
        if not useful:
            picked.update(named)
            why.append("%s: hot (%d suites) and no telling term in the diff -> all %d"
                       % (path, len(named), len(named)))
            continue
        chosen = set(smoke)
        for hits in useful.values():
            chosen.update(hits)
        picked.update(chosen)
        why.append("%s: hot (%d suites); %d by terms %s + smoke %s"
                   % (path, len(named), len(chosen), ", ".join(sorted(useful)[:12])
                      + (" ..." if len(useful) > 12 else ""), ",".join(smoke) or "-"))
    return sorted(picked)


def merged_prs(n, ref):
    log = git("log", "--first-parent", "--merges", "--format=%H %s", "-n", str(n * 3), ref) or ""
    out = []
    for line in log.splitlines():
        sha, _, subj = line.partition(" ")
        if "Merge pull request" in subj:
            out.append((sha, subj))
        if len(out) == n:
            break
    return out


def replay(n, explain, ref):
    rows = []
    prs = merged_prs(n, ref)
    if not prs:
        # A shallow clone, or no origin/main: nothing to replay is a fact, not a failure.
        print("no merged pull requests in the first-parent history of %s; nothing to replay"
              % ref)
        return 0
    for sha, subj in prs:
        base, head = sha + "^1", sha + "^2"
        changed = (git("diff", "--name-only", base, head) or "").split()
        tests_edited = sorted(p.split("/")[-1] for p in changed
                              if re.match(r"^tests/test_.*\.sh$", p))
        sources = [p for p in changed if not re.match(r"^tests/test_.*\.sh$", p)]
        corpus = Corpus(rev=head)
        why = []
        sel = select(sources, base, corpus, head=head, explain=why)
        total = len(corpus.names)
        picked = total if sel is None else len(sel)
        caught = [t for t in tests_edited if sel is None or t in sel]
        # Later rounds see only the change since the last full green; each commit after the
        # first stands in for one such round.
        commits = (git("rev-list", "--reverse", "--no-merges", "--first-parent",
                       base + ".." + head) or "").split()
        later = []
        for c in commits[1:]:
            ch = (git("diff", "--name-only", c + "^", c) or "").split()
            s2 = select(ch, c + "^", corpus, head=c)
            later.append(total if s2 is None else len(s2))
        rows.append((subj.split()[3] if len(subj.split()) > 3 else sha[:9], picked, total,
                     len(caught), len(tests_edited),
                     [t for t in tests_edited if t not in caught],
                     (sum(later) / len(later)) if later else None))
        if explain:
            print("%s" % subj, file=sys.stderr)
            for w in why:
                print("   " + w, file=sys.stderr)
    print("%-8s %10s %11s %7s %s" % ("PR", "1st round", "later mean", "recall",
                                      "missed (suites the PR edited)"))
    tot_p = tot_t = tot_c = tot_e = 0
    later_share = []
    for pr, picked, total, caught, edited, missed, later in rows:
        tot_p += picked; tot_t += total; tot_c += caught; tot_e += edited
        if later is not None:
            later_share.append(later / total)
        print("%-8s %5d/%-4d %11s %7s %s" % (
            pr, picked, total, "%.0f/%d" % (later, total) if later is not None else "-",
            "%d/%d" % (caught, edited) if edited else "-", " ".join(missed)))
    if rows:
        print("first round (against the base) picks %.0f%% of suites; later rounds (since the "
              "last full green) %s; recall %d/%d edited suites"
              % (100.0 * tot_p / tot_t,
                 "%.0f%%" % (100.0 * sum(later_share) / len(later_share)) if later_share else "-",
                 tot_c, tot_e))
    return 0


def main(argv):
    base = (os.environ.get("HARNESS_CHANGED_FROM") or os.environ.get("HARNESS_TEST_BASE")
            or "origin/main")
    explain = False
    files, n, root = [], None, ROOT
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--base" and args:
            base = args.pop(0)
        elif a == "--root" and args:
            root = os.path.abspath(args.pop(0))
        elif a == "--explain":
            explain = True
        elif a == "--replay" and args:
            n = int(args.pop(0))
        elif a in ("-h", "--help"):
            print(__doc__)
            return 0
        elif a.startswith("-"):
            print("test-select: unknown argument %r" % a, file=sys.stderr)
            return 2
        else:
            files.append(a)
    if n:
        return replay(n, explain, base)
    if not files:
        lst = os.environ.get("HARNESS_CHANGED_FILES")
        if not lst or not os.path.isfile(lst):
            print("ALL")
            return 0
        with open(lst) as fh:
            files = [l.strip() for l in fh if l.strip()]
    why = []
    sel = select(files, base, Corpus(root), explain=why)
    if explain:
        for w in why:
            print("test-select: " + w, file=sys.stderr)
    if sel is None:
        print("ALL")
    else:
        for s in sel:
            print("tests/" + s)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
