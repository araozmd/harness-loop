#!/usr/bin/env python3
"""test-gate.py — run verification.test_command as a machine-aware gate. (E99-F194)

Why this exists. Agents in every installed project ran the full test command before
hand-off, then again in every review round, in several worktrees at once, on one machine.
Measured on one project (2026-12-21): 24-32 test databases at once, half of all task time
stalled on disk, 45-125 minute runs. Nothing in the harness knew the machine or counted
the runs. This tool does three things, all without weakening the gate:

  1. Machine profile. Reads CPUs, memory and /dev/shm once, caches them in
     ~/.cache/harness/machine.json, and refreshes the file when it is older than a week
     (init.sh calls `--profile`; run `--profile --refresh` after a hardware change).
  2. Machine-wide slots. At most HARNESS_TEST_SLOTS gate runs at once ON THIS MACHINE,
     across every project and worktree (default from the profile, 1-4). A run waits up to
     HARNESS_TEST_WAIT seconds (default 300) for a slot, then exits 5, the same "runner busy"
     code tools/run-tests.sh uses. Slots are fcntl locks, so a killed run frees its slot.
  3. Green receipt. A pass on a CLEAN tree records (worktree, tree hash, command). Running
     the gate again on the same clean tree, in the same worktree, within RECEIPT_HOURS,
     reports the earlier pass instead of repeating it. Any change, staged or not,
     tracked or untracked, means a real run. `--fresh` always runs.

The command gets these variables, which a project's test command may use or ignore:
  HARNESS_TEST_JOBS       suggested workers for this run (cpus split across the slots)
  HARNESS_FAST_TMP        a private dir in RAM (/dev/shm), only when memory allows
  HARNESS_CHANGED_FILES   file listing the changed paths, one per line
  HARNESS_TEST_BASE       the base branch
  HARNESS_CHANGED_FROM    what the list was taken against: the last green tree or the base

Changes since the last full green (E99-F197). A full-gate pass also records its tree as
this worktree's last green. A later `--focused` run then lists only the paths changed since
that tree (HARNESS_CHANGED_FROM names it), not everything changed against the base: the
tests passed on that tree, so only the change since can break them. No recent last green, or
`--fresh`, lists against the base as before.

Focused runs (E99-F195). `--focused` runs verification.focused_test_command instead: the
tests closest to the change, for a Builder hand-off and for a Reviewer round that ends in a
reject. It never reads, writes or deletes a green receipt, so it can never stand in for the
full gate, which still runs on the exact tree a Reviewer approves. With no
focused_test_command configured, `--focused` runs the full gate (and says so).

Usage:
  test-gate.py [--fresh] [--focused] [--command CMD] [--base REF]   run the gate
  test-gate.py --profile [--refresh]                    print (and cache) the machine profile
  test-gate.py --status                                 show who holds the slots
  --child NAME test umbrella child NAME with the commands in umbrella.manifest.yaml
               (run from the umbrella; inside a worktree of the child it tests that worktree)
  --root DIR   test the tree at DIR (default: the tree this copy of the tool lives in;
               $HARNESS_DIR is never used, since workers point it at the primary checkout)

Exit codes: the test command's own code; 2 usage or no test_command; 5 no slot in time.
"""

import fcntl
import hashlib
import json
import os
import re
import shlex
import signal
import stat
import subprocess
import sys
import tempfile
import time

GIB = 1024 ** 3
PROFILE_DAYS = 7
RECEIPT_HOURS = 12
SHM = "/dev/shm"
MEMINFO = "/proc/meminfo"
FAST_TMP_MEM = 8 * GIB      # MemAvailable needed before tests may use RAM for temp files
FAST_TMP_SHM = 4 * GIB      # free /dev/shm needed for the same
BUSY = 5


def cache_dir():
    base = os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache")
    return os.environ.get("HARNESS_CACHE_DIR") or os.path.join(base, "harness")


def say(msg):
    print("test-gate: " + msg, file=sys.stderr, flush=True)


# ── machine profile ──────────────────────────────────────────────────────────────────────

def meminfo():
    """(total, available) bytes, or (0, 0) when unknown."""
    try:
        vals = {}
        with open(MEMINFO) as fh:
            for line in fh:
                key, _, rest = line.partition(":")
                vals[key] = int(rest.split()[0]) * 1024
        return vals.get("MemTotal", 0), vals.get("MemAvailable", vals.get("MemFree", 0))
    except (OSError, ValueError, IndexError):
        pass
    try:  # macOS
        total = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True,
                                   text=True, timeout=5).stdout.strip())
        return total, total // 2
    except (OSError, ValueError, subprocess.SubprocessError):
        return 0, 0


def shm_free():
    try:
        st = os.statvfs(SHM)
        return st.f_bavail * st.f_frsize
    except OSError:
        return 0


def measure():
    total, _ = meminfo()
    try:
        st = os.statvfs(SHM)
        shm_total = st.f_blocks * st.f_frsize
    except OSError:
        shm_total = 0
    return {"cpus": os.cpu_count() or 1, "mem_bytes": total, "shm_bytes": shm_total,
            "measured_at": int(time.time())}


def recommend(p):
    cpus, mem_gib = p["cpus"], p["mem_bytes"] // GIB
    # A full gate run is heavy: ~8 CPUs and ~16 GiB each before the desktop suffers.
    slots = max(1, min(4, cpus // 8, mem_gib // 16 if mem_gib else 1))
    jobs = max(1, min(8, cpus // (2 * slots)))
    return slots, jobs


def profile(refresh=False):
    path = os.path.join(cache_dir(), "machine.json")
    if not refresh:
        try:
            with open(path) as fh:
                p = json.load(fh)
            if time.time() - p["measured_at"] < PROFILE_DAYS * 86400 and p.get("cpus"):
                return p, False
        except (OSError, ValueError, KeyError, TypeError):
            pass
    p = measure()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".%d" % os.getpid()
    with open(tmp, "w") as fh:
        json.dump(p, fh)
    os.replace(tmp, path)
    return p, True


def env_int(name, default):
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    if not raw.isdigit() or int(raw) < 1:
        say("ignoring %s=%r (want a whole number >= 1)" % (name, raw))
        return default
    return int(raw)


def limits(p):
    slots, jobs = recommend(p)
    slots = env_int("HARNESS_TEST_SLOTS", config_int("test_slots", slots))
    jobs = env_int("HARNESS_TEST_JOBS", max(1, min(8, p["cpus"] // (2 * slots))))
    return slots, jobs


# ── config ───────────────────────────────────────────────────────────────────────────────

# The tree under test is the one this copy of the tool lives in, or `--root`. Never
# $HARNESS_DIR: parallel-fix workers point it at the PRIMARY checkout for board writes, and
# testing that tree would hand a worker the primary's green (Codex #368).
HERE = os.path.dirname(os.path.abspath(__file__))
HARNESS_DIR = PROJECT_ROOT = None


def set_root(root):
    global HARNESS_DIR, PROJECT_ROOT
    root = os.path.abspath(root)
    if os.path.basename(root) == ".harness":
        HARNESS_DIR, PROJECT_ROOT = root, os.path.dirname(root)
    elif os.path.isfile(os.path.join(root, ".harness", "harness.config.yaml")):
        HARNESS_DIR, PROJECT_ROOT = os.path.join(root, ".harness"), root
    else:
        HARNESS_DIR = PROJECT_ROOT = root


set_root(os.path.dirname(HERE))


def verification_value(key):
    """A scalar under the top-level `verification:` block, or None."""
    try:
        with open(os.path.join(HARNESS_DIR, "harness.config.yaml")) as fh:
            lines = fh.read().splitlines()
    except OSError:
        return None
    inside = False
    for at, line in enumerate(lines):
        if line and not line[0].isspace() and not line.startswith("#"):
            inside = line.split("#")[0].strip() == "verification:"
            continue
        stripped = line.strip()
        if not inside or not stripped.startswith(key + ":"):
            continue
        if line[:len(line) - len(line.lstrip())] != "  ":
            continue  # only direct children of verification:
        raw = stripped[len(key) + 1:].strip()
        if raw[:1] in ('"', "'"):
            return yaml_quoted(raw, key)
        if raw[:1] in ("|", ">"):
            return yaml_block(raw.split(" #")[0].strip(), lines[at + 1:], key)
        return raw.split(" #")[0].strip()
    return None


def yaml_block(indicator, rest, key):
    """Decode a `|` or `>` block scalar (chomping `-`/`+` allowed), or raise ValueError."""
    style, chomp = indicator[0], indicator[1:]
    if chomp not in ("", "-", "+"):
        raise ValueError("verification.%s: block indicator %r is not supported" % (key, indicator))
    body, indent = [], None
    for line in rest:
        if not line.strip():
            body.append("")
            continue
        width = len(line) - len(line.lstrip(" "))
        if indent is None:
            if width <= 2:
                break
            indent = width
        if width < indent:
            break
        body.append(line[indent:])
    while body and body[-1] == "":
        body.pop()
    if not body:
        raise ValueError("verification.%s: empty block scalar" % key)
    if style == "|":
        text = "\n".join(body)
    else:
        text, para = "", []
        for b in body:
            if b == "" or b[:1] == " ":
                if para:
                    text += " ".join(para) + "\n"
                    para = []
                text += (b + "\n") if b else "\n"
            else:
                para.append(b)
        if para:
            text += " ".join(para) + "\n"
        text = text.rstrip("\n")
    return text if chomp == "-" else text + "\n"


def yaml_quoted(raw, key):
    """Decode a one-line YAML quoted scalar exactly, or raise ValueError.

    A command cut short at an escaped quote would run part of the tests and could pass
    (Codex #368), so anything this cannot decode is refused, never guessed at.
    """
    q, i, out = raw[0], 1, []
    while i < len(raw):
        c = raw[i]
        if q == "'" and c == "'":
            if raw[i + 1:i + 2] == "'":
                out.append("'"); i += 2; continue
            break
        if q == '"' and c == "\\":
            out.append(raw[i:i + 2]); i += 2; continue
        if q == '"' and c == '"':
            break
        out.append(c); i += 1
    else:
        raise ValueError("verification.%s: unterminated quoted value" % key)
    rest = raw[i + 1:].strip()
    if rest and not rest.startswith("#"):
        raise ValueError("verification.%s: text after the closing quote" % key)
    body = "".join(out)
    if q == "'":
        return body
    try:
        return json.loads('"' + body + '"')
    except ValueError:
        raise ValueError("verification.%s: an escape this tool cannot decode; "
                         "write the command without it or in single quotes" % key)


def config_int(key, default):
    raw = verification_value(key)
    return int(raw) if raw and raw.isdigit() and int(raw) > 0 else default


# ── slots ────────────────────────────────────────────────────────────────────────────────

def slot_dir():
    return os.environ.get("HARNESS_TEST_SLOT_DIR") or os.path.join(cache_dir(), "test-slots")


def take_slot(count, wait):
    """(fd, number) of a free slot, or None after `wait` seconds."""
    d = slot_dir()
    os.makedirs(d, mode=0o700, exist_ok=True)
    deadline = time.monotonic() + wait
    told = False
    while True:
        for n in range(1, count + 1):
            path = os.path.join(d, "slot-%d.lock" % n)
            fd = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                os.close(fd)
                continue
            # The file may have been replaced between open and lock: hold only the live one.
            try:
                same = os.path.samestat(os.fstat(fd), os.stat(path))
            except OSError:
                same = False
            if not same:
                os.close(fd)
                continue
            os.ftruncate(fd, 0)
            os.write(fd, ("%d %s\n" % (os.getpid(), PROJECT_ROOT)).encode())
            return fd, n
        if time.monotonic() >= deadline:
            return None
        if not told:
            say("all %d test slots on this machine are busy; waiting up to %ds" % (count, wait))
            told = True
        time.sleep(min(5, max(0.1, deadline - time.monotonic())))


def status():
    d = slot_dir()
    try:
        names = sorted(n for n in os.listdir(d) if n.endswith(".lock"))
    except OSError:
        names = []
    for name in names:
        path = os.path.join(d, name)
        fd = os.open(path, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            state = "free"
        except OSError:
            with open(path) as fh:
                state = "held by " + (fh.read().strip() or "?")
        finally:
            os.close(fd)
        print("%s: %s" % (name[:-5], state))
    return 0


# ── git ──────────────────────────────────────────────────────────────────────────────────

def git(*args):
    r = subprocess.run(["git", "-C", PROJECT_ROOT, *args], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def clean_tree():
    """HEAD's tree hash when nothing is changed or untracked, else None."""
    if git("status", "--porcelain", "--untracked-files=normal") != "":
        return None
    return git("rev-parse", "HEAD^{tree}")


def base_ref(given):
    if given:
        return given
    head = git("symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")
    for ref in (head, "origin/main", "origin/master", "main", "master"):
        if ref and git("rev-parse", "--verify", "--quiet", ref + "^{commit}"):
            return ref
    return None


def git_paths(*args):
    """Paths from a NUL-terminated git listing, exact (no quoting, no stripping).

    Raises ValueError when git fails: an unreadable diff is not an empty one (Codex #368),
    or a selector fed the list would skip every test and call it green.
    """
    r = subprocess.run(["git", "-C", PROJECT_ROOT, *args], capture_output=True)
    if r.returncode != 0:
        raise ValueError("`git %s` failed: %s" % (" ".join(args),
                         r.stderr.decode(errors="replace").strip() or "exit %d" % r.returncode))
    return [p.decode("utf-8", "surrogateescape") for p in r.stdout.split(b"\0") if p]


def changed_names(base, since=None):
    """Paths changed against `base` (base...HEAD plus the working tree), or, with `since`
    (a tree that passed the full gate), only the paths changed since that tree."""
    names = set()
    if since:
        names.update(git_paths("diff", "-z", "--name-only", since))
    else:
        if base:
            names.update(git_paths("diff", "-z", "--name-only", base + "...HEAD"))
        names.update(git_paths("diff", "-z", "--name-only", "HEAD"))
    names.update(git_paths("ls-files", "-z", "--others", "--exclude-standard"))
    if any("\n" in n for n in names):
        raise ValueError("a changed path contains a newline; the one-per-line list cannot hold it")
    return sorted(names)


def write_changed(names, where):
    path = os.path.join(where, "changed-files.txt")
    with open(path, "w", encoding="utf-8", errors="surrogateescape") as fh:
        fh.write("".join(n + "\n" for n in names))
    return path


# ── last green (E99-F197) ────────────────────────────────────────────────────────────────
# The full gate passed on tree X in this worktree. A later focused run then only needs the
# tests that the change X -> now can affect: the rest passed on X and nothing they read has
# changed. Against the base instead, every round of a PR re-selects for the whole PR (its
# version bump included), and a focused round becomes a full run under another name.

def last_green_path(ident):
    key = hashlib.sha256("\0".join((os.path.realpath(PROJECT_ROOT), ident)).encode()).hexdigest()[:32]
    return os.path.join(cache_dir(), "last-green", key + ".json")


def write_last_green(tree, ident):
    path = last_green_path(ident)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".%d" % os.getpid()
    with open(tmp, "w") as fh:
        json.dump({"tree": tree, "root": os.path.realpath(PROJECT_ROOT),
                   "passed_at": int(time.time())}, fh)
    os.replace(tmp, path)


def read_last_green(ident):
    """The tree of the last full green here, while recent, still in the object store and
    still backed by its receipt."""
    try:
        with open(last_green_path(ident)) as fh:
            r = json.load(fh)
    except (OSError, ValueError):
        return None
    tree = r.get("tree") or ""
    if (r.get("root") != os.path.realpath(PROJECT_ROOT)
            or time.time() - r.get("passed_at", 0) > RECEIPT_HOURS * 3600
            or not re.fullmatch(r"[0-9a-f]{40,64}", tree)
            or git("cat-file", "-t", tree) != "tree"):
        return None
    # The green stands only while its receipt does: a later full run of the same tree
    # deletes the receipt when it starts (claim_identity), so a retry that fails, or is
    # still running, disproves this baseline instead of letting focused runs skip everything.
    if read_receipt(tree, ident) is None:
        return None
    return tree


def gate_ident(command, base):
    """The same tree and command select different tests against a different base (projects
    that use HARNESS_CHANGED_FILES), so the resolved base commit is part of the identity."""
    return "%s\0base=%s" % (command, (git("rev-parse", base + "^{commit}") or base) if base else "")


# ── receipts ─────────────────────────────────────────────────────────────────────────────

def receipt_path(tree, command):
    key = hashlib.sha256("\0".join((os.path.realpath(PROJECT_ROOT), tree, command))
                         .encode()).hexdigest()[:32]
    return os.path.join(cache_dir(), "gate-receipts", key + ".json")


def read_receipt(tree, command):
    try:
        with open(receipt_path(tree, command)) as fh:
            r = json.load(fh)
    except (OSError, ValueError):
        return None
    if (r.get("tree") != tree or r.get("command") != command
            or r.get("root") != os.path.realpath(PROJECT_ROOT)
            or time.time() - r.get("passed_at", 0) > RECEIPT_HOURS * 3600):
        return None
    return r


def write_receipt(tree, command, seconds):
    path = receipt_path(tree, command)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".%d" % os.getpid()
    with open(tmp, "w") as fh:
        json.dump({"tree": tree, "command": command, "root": os.path.realpath(PROJECT_ROOT),
                   "passed_at": int(time.time()), "seconds": round(seconds)}, fh)
    os.replace(tmp, path)


def claim_identity(tree, command):
    """Start a real run for this receipt identity: delete its green and record our token.

    Only the LATEST run to start may publish a green (Codex #368): an earlier run that
    passes after a later one began would otherwise leave a green the later run may refute.
    Both steps happen under one lock, and so does the publish check, so they never interleave.
    """
    token = "%d-%d" % (os.getpid(), time.time_ns())
    with identity_lock(tree, command):
        try:
            os.remove(receipt_path(tree, command))
        except OSError:
            pass
        with open(receipt_path(tree, command) + ".run", "w") as fh:
            fh.write(token)
    return token


def publish_receipt(tree, command, seconds, token):
    with identity_lock(tree, command):
        try:
            with open(receipt_path(tree, command) + ".run") as fh:
                latest = fh.read()
        except OSError:
            latest = None
        if latest != token:
            say("a newer run of this tree started meanwhile; it decides, so no green is recorded")
            return
        write_receipt(tree, command, seconds)
        write_last_green(tree, command)


class identity_lock:
    def __init__(self, tree, command):
        self.path = receipt_path(tree, command) + ".lock"

    def __enter__(self):
        os.makedirs(os.path.dirname(self.path), exist_ok=True)
        self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        return self

    def __exit__(self, *exc):
        os.close(self.fd)


# ── run ──────────────────────────────────────────────────────────────────────────────────

def run_gate(command, fresh, base, focused=False, full_command=None):
    # A focused run decides nothing about the full gate: it reads, writes and deletes no
    # receipt (tree None turns all three off).
    tree = None if focused else clean_tree()
    since = None
    if focused and full_command and not fresh:
        since = read_last_green(gate_ident(full_command, base))
    try:
        changed = changed_names(base, since)
    except ValueError as err:
        say("cannot list the changed files: %s. Exit 2." % err)
        return 2
    if since:
        say("focused on the %d file(s) changed since the last full green here (tree %s); "
            "--fresh selects against the base instead" % (len(changed), since[:12]))
    ident = gate_ident(command, base)
    if tree and not fresh:
        r = read_receipt(tree, ident)
        if r:
            print("test-gate: green, reused: this exact tree (%s) passed `%s` here %s ago "
                  "in %ds. Pass --fresh to run it again."
                  % (tree[:12], command, ago(r["passed_at"]), r["seconds"]), flush=True)
            return 0

    token = None
    if tree:
        # A real run is about to decide this tree again: drop the old green first, so a red,
        # killed or refused run can never fall back to it, and claim the identity so only
        # the latest run may publish (Codex #368).
        token = claim_identity(tree, ident)
    p, _ = profile()
    slots, jobs = limits(p)
    raw = os.environ.get("HARNESS_TEST_WAIT", "")
    wait = int(raw) if raw.isdigit() else 300
    held = take_slot(slots, wait)
    if held is None:
        say("no free test slot after %ds (%d on this machine; see `--status`). "
            "Runner busy: exit %d." % (wait, slots, BUSY))
        return BUSY
    fd, number = held

    work = tempfile.mkdtemp(prefix="harness-gate-")
    env = dict(os.environ)
    env.update({"HARNESS_TEST_JOBS": str(jobs), "HARNESS_TEST_SLOT": str(number),
                "HARNESS_TEST_BASE": base or "",
                "HARNESS_CHANGED_FROM": since or base or "",
                "HARNESS_CHANGED_FILES": write_changed(changed, work)})
    fast = fast_tmp()
    if fast:
        env["HARNESS_FAST_TMP"] = fast
    say("%sslot %d of %d, %d jobs%s: %s" % ("focused, " if focused else "", number, slots, jobs,
                                         ", RAM temp " + fast if fast else "", command))

    started = time.monotonic()
    os.set_inheritable(fd, True)
    child = subprocess.Popen(["sh", "-c", command], cwd=PROJECT_ROOT, env=env,
                             pass_fds=(fd,), start_new_session=True)

    def stop(signum, _frame):
        try:
            os.killpg(child.pid, signal.SIGTERM)
        except OSError:
            pass
        raise SystemExit(128 + signum)

    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, stop)
    try:
        rc = child.wait()
    finally:
        subprocess.run(["rm", "-rf", work])
    seconds = time.monotonic() - started
    if rc == 0 and tree and clean_tree() == tree:
        publish_receipt(tree, ident, seconds, token)
    return rc


def fast_tmp():
    _, available = meminfo()
    if available < FAST_TMP_MEM or shm_free() < FAST_TMP_SHM:
        return None
    path = os.path.join(SHM, "harness-%d" % os.getuid())
    try:
        os.makedirs(path, mode=0o700, exist_ok=True)
        st = os.lstat(path)
    except OSError:
        return None
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        return None
    return path


def ago(ts):
    s = max(0, int(time.time() - ts))
    return "%dm" % (s // 60) if s < 3600 else "%dh%02dm" % (s // 3600, s % 3600 // 60)


def child_target(name, command, focused):
    """Point the gate at umbrella child NAME (E99-F196): its commands live in the umbrella
    manifest, since a `footprint: none` child holds no harness config. The tree tested is
    the current directory when it is a worktree of that child, else the child's checkout."""
    global PROJECT_ROOT
    sys.path.insert(0, HERE)
    import footprint
    _mf, repos = footprint.load(HARNESS_DIR)
    if name not in repos:
        raise ValueError("no umbrella manifest entry %r" % name)
    entry = repos[name]
    root = entry["abs"]
    here = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True,
                          text=True)
    if here.returncode == 0 and footprint.common_dir(os.getcwd()) == footprint.common_dir(root):
        root = here.stdout.strip()
    PROJECT_ROOT = root
    if not command:
        if focused:
            command = entry.get("focused_test_command", "")
            if not command:
                say("no focused_test_command for %s in the manifest; running the full gate"
                    % name)
                focused = False
        command = command or entry.get("test_command", "")
    if not command:
        raise ValueError("the manifest test_command for %s is empty; set it in "
                         "umbrella.manifest.yaml" % name)
    # The full command is the child's own too: a full child run records its last green
    # under that command, and the focused lookup must use the same identity.
    return command, focused, entry.get("test_command", "")


def main(argv):
    fresh = refresh = focused = False
    command = base = child = None
    mode = "run"
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--fresh":
            fresh = True
        elif a == "--refresh":
            refresh = True
        elif a == "--focused":
            focused = True
        elif a == "--profile":
            mode = "profile"
        elif a == "--status":
            mode = "status"
        elif a == "--root" and args:
            set_root(args.pop(0))
        elif a == "--child" and args:
            child = args.pop(0)
        elif a in ("--command", "--base") and args:
            if a == "--command":
                command = args.pop(0)
            else:
                base = args.pop(0)
        elif a in ("-h", "--help"):
            print(__doc__)
            return 0
        else:
            say("unknown argument %r (see --help)" % a)
            return 2

    if mode == "status":
        return status()
    if mode == "profile":
        p, fresh_measure = profile(refresh)
        slots, jobs = limits(p)
        print("machine: %d CPUs, %d GiB RAM, %d GiB /dev/shm -> %d test slot(s), %d jobs each%s"
              % (p["cpus"], p["mem_bytes"] // GIB, p["shm_bytes"] // GIB, slots, jobs,
                 " (measured now)" if fresh_measure else ""))
        return 0

    if child:
        try:
            command, focused, child_full = child_target(child, command, focused)
        except ValueError as err:
            say(str(err))
            return 2
    try:
        if child:
            full_command = child_full
        elif focused and not command:
            command = verification_value("focused_test_command")
            if not command:
                say("no verification.focused_test_command; running the full gate instead")
                focused = False
        if not child:
            full_command = verification_value("test_command")
        command = command or full_command
    except ValueError as err:
        say("cannot read %s; fix harness.config.yaml" % err)
        return 2
    if not command:
        say("verification.test_command is empty in harness.config.yaml; nothing to run")
        return 2
    return run_gate(command, fresh, base_ref(base), focused, full_command)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
