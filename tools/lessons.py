#!/usr/bin/env python3
"""lessons.py — print the earned lessons that matter for one task. (E99-F202)

`progress/lessons.md` is append-only and every role was told to read all of it. On a busy
board it passes 100,000 words, which costs more than most tasks. This prints the entries that
share the rarest words with the task, best first, inside a word budget.

Usage:
  lessons.py [E##-F##] [--text WORDS]... [--file PATH]... [--words N]
      E##-F##   match on the feature's board title and its inbox brief
      --text    extra words to match on
      --file    a path the task touches (its name parts are matched)
      --words   budget for the whole answer (default 800)

An entry is a top-level `- ` bullet or a `## ` section. Entries tagged `[core]` always come
first. A long entry is cut, with the line to open for the rest. Files the branch changes are
added to the match when git can list them.

Exit codes: 0 printed, or nothing to print (said on stderr); 4 usage error.
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys

ENTRY_WORDS = 90   # one entry never takes more than this, so one essay cannot eat the budget
WORD = re.compile(r"[a-z][a-z0-9]{2,}")
STOP = set("the and for with that this from not are was were has have had but its into only when "
           "then than one two any all can may must will never every each which who what how why "
           "does did done been being also out per via use used uses own same new old feature "
           "test tests file files line lines builder reviewer orchestrator lesson fix".split())


def harness_dir():
    return os.environ.get("HARNESS_DIR") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def words(text):
    text = re.sub(r"([a-z0-9])([A-Z])", r"\1 \2", text)
    return {w for w in WORD.findall(text.lower()) if w not in STOP}


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError:
        return ""


def entries(text):
    """[(line number, text)] — the preamble before the first entry is not an entry."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith(("- ", "## ")):
            # Bullets inside a `## ` section belong to it, unless they are dated entries.
            if line.startswith("- ") and out and out[-1][1][0].startswith("## ") \
                    and not re.match(r"- \[?\d{4}-", line):
                out[-1][1].append(line)
            else:
                out.append((n, [line]))
        elif out:
            out[-1][1].append(line)
    return [(n, "\n".join(ls).rstrip()) for n, ls in out]


def feature_text(hdir, fid):
    text = read(os.path.join(hdir, "progress", "inbox", fid + ".md"))
    try:
        board = json.loads(read(os.path.join(hdir, "state", "tasks.json")))
        for epic in board.get("epics", []):
            for feat in epic.get("features", []):
                if feat.get("id") == fid:
                    text += "\n" + str(feat.get("title", ""))
    except (ValueError, AttributeError):
        pass
    return text


def changed_files():
    for base in ("origin/HEAD", "origin/main", "main", "origin/master", "master"):
        try:
            r = subprocess.run(["git", "diff", "--name-only", base + "..."],
                               capture_output=True, text=True, timeout=20)
        except (OSError, subprocess.SubprocessError):
            return []
        if r.returncode == 0:
            return [f for f in r.stdout.splitlines() if "/progress/" not in "/" + f]
    return []


def main():
    ap = argparse.ArgumentParser(prog="lessons.py")
    ap.add_argument("feature", nargs="?")
    ap.add_argument("--text", action="append", default=[])
    ap.add_argument("--file", action="append", default=[])
    ap.add_argument("--words", type=int, default=800)
    try:
        a = ap.parse_args()
    except SystemExit as e:
        return 4 if e.code else 0
    if a.words < 1 or (a.feature and not re.fullmatch(r"E\d+-F\d+", a.feature)):
        print("lessons.py: expected E##-F## and a positive --words", file=sys.stderr)
        return 4

    hdir = harness_dir()
    ledger = os.path.join(hdir, "progress", "lessons.md")
    found = entries(read(ledger))
    if not found:
        print("lessons.py: no lessons recorded", file=sys.stderr)
        return 0

    query = words(" ".join(a.text + a.file + changed_files())
                  + "\n" + (feature_text(hdir, a.feature) if a.feature else ""))
    bags = [words(t) for _, t in found]
    seen = {}
    for bag in bags:
        for w in bag:
            seen[w] = seen.get(w, 0) + 1

    ranked = []
    for i, (bag, (n, text)) in enumerate(zip(bags, found)):
        core = "[core]" in text.splitlines()[0]
        # Rare shared words count most; the length term stops an essay winning on bulk.
        # 1 + N: a word that every entry has still counts as a match.
        score = sum(math.log((1 + len(found)) / seen[w]) for w in bag & query) / math.sqrt(20 + len(bag))
        if core or score > 0:
            ranked.append((not core, -score, -i, n, text))
    ranked.sort()

    left, shown = a.words, []
    for _, _, _, n, text in ranked:
        ws = text.split()
        cut = len(ws) > ENTRY_WORDS
        body = " ".join(ws[:ENTRY_WORDS]) + (" … (%s:%d)" % (os.path.relpath(ledger), n) if cut else "")
        cost = min(len(ws), ENTRY_WORDS)
        if cost > left:
            break
        left -= cost
        shown.append(body)
    print("\n".join(shown) if shown else "no recorded lesson matches this task")
    print("lessons.py: %d of %d lessons" % (len(shown), len(found)), file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
