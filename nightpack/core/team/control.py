#!/usr/bin/env python3
"""control.py <breaks.json> <tree> <n> <blind> — put break number n (from 0, it turns round) in this copy, in a commit of its own.
If the file <blind> is there, the break that it holds: the one that went through is tried until it is stopped, whatever breaks.json says now.

A thorough setup gave parts of the product the right to merge alone, because the checks stopped a break there. Once a night
gate_runner.sh puts one of these breaks back and looks whether they still do. Prints: part, file, the parts whose breaks no longer fit, the break itself (a tab between).
Exit: 0 = it is there · 3 = its line is not in the file any more · 4 = there is no break to try · 1 = could not
"""
import json
import os
import subprocess
import sys


def there(tree, one):
    """The file as it is, when the line to break is in it once."""
    path = os.path.join(tree, one["file"])
    if os.path.islink(path) or not os.path.isfile(path) or not os.path.realpath(path).startswith(os.path.realpath(tree) + os.sep):
        return None
    try:
        with open(path, encoding="utf-8", newline="") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError):
        return None
    return text if text.count(one["find"]) == 1 else None


def main(args):
    try:
        with open(args[0], encoding="utf-8") as fh:
            breaks = json.load(fh)
    except FileNotFoundError:
        breaks = []
    held = None
    if os.path.exists(args[3]):
        with open(args[3], encoding="utf-8") as fh:
            held = json.loads(fh.read().rstrip("\n").rsplit("\t", 1)[1])
    if not breaks and not held:
        return 4
    tree, n = args[1], int(args[2])
    # The product changes, and a break may no longer fit. Another one is tried then, and a part with none left is named.
    fit = [b for b in breaks if there(tree, b) is not None]
    bare = sorted({b["part"] for b in breaks} - {b["part"] for b in fit})
    one = held or (fit[n % len(fit)] if fit else breaks[n % len(breaks)])
    print("\t".join(" ".join(x.split()) for x in (one["part"], one["file"], ", ".join(bare))) + "\t" + json.dumps(one))
    text = there(tree, one)
    if text is None:
        return 3
    with open(os.path.join(tree, one["file"]), "w", encoding="utf-8", newline="") as fh:
        fh.write(text.replace(one["find"], one["replace"]))
    git = ["git", "-C", tree, "-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    return subprocess.run(git + ["commit", "-qm", "a break, to see whether the checks stop it", "--", one["file"]]).returncode and 1


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
