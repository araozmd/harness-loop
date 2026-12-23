#!/bin/sh
# tests/lib/path_without.sh — a PATH on which some commands do not resolve. (E99-F198)
#
# SOURCED, never run. path_without <shadow-root> <name>... prints the current PATH with every
# directory that holds one of <name> replaced by a SHADOW directory under <shadow-root>: a
# directory of symlinks to everything in the original except those names.
#
# Dropping such a directory instead (what the suites did before) works on a machine where
# `pi` or `codex` lives in ~/.local/bin, and breaks where it lives in /usr/bin: the whole of
# /usr/bin goes, awk and sed with it, and the suite fails its own sandbox setup on a box
# that did nothing wrong.
#
# Needs python3 (a hard prerequisite of the harness). It is resolved when this file is
# SOURCED, so a caller may narrow PATH for the call (PATH=/usr/bin:/bin path_without ...)
# on a host whose python3 lives elsewhere (Homebrew, pyenv).
# The real interpreter, not a launcher: a pyenv shim is a bash script that the narrowed
# PATH may not be able to run.
_PW_PY="$(python3 -c 'import sys; print(sys.executable)' 2>/dev/null)"
[ -n "$_PW_PY" ] || _PW_PY="$(command -v python3 2>/dev/null || echo python3)"

path_without() {
  _pw_root="$1"; shift
  "$_PW_PY" - "$_pw_root" "$PATH" "$@" <<'PY'
import os, sys
root, path, names = sys.argv[1], sys.argv[2], set(sys.argv[3:])
out = []
for i, d in enumerate(path.split(":")):
    if not d:
        continue
    if not any(os.access(os.path.join(d, n), os.X_OK) and not os.path.isdir(os.path.join(d, n))
               for n in names):
        out.append(d)
        continue
    shadow = os.path.join(root, "path-shadow-%d" % i)
    os.makedirs(shadow, exist_ok=True)
    try:
        entries = os.listdir(d)
    except OSError:
        continue
    for e in entries:
        if e in names:
            continue
        link = os.path.join(shadow, e)
        if not os.path.lexists(link):
            os.symlink(os.path.join(d, e), link)
    out.append(shadow)
print(":".join(out))
PY
}
