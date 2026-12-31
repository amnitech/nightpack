#!/usr/bin/env python3
"""control.py <breaks.json> <tree> <n> — put break number n (from 0, it turns round) in this copy, in a commit of its own.

A thorough setup gave parts of the product the right to merge alone, because the checks stopped a break there. Once a night
gate_runner.sh puts one of these breaks back and looks whether they still do. Prints: part, file (a tab between).
Exit: 0 = it is there · 3 = its line is not in the file any more · 4 = there is no break to try · 1 = could not
"""
import json
import os
import subprocess
import sys


def main(args):
    try:
        with open(args[0], encoding="utf-8") as fh:
            breaks = json.load(fh)
    except FileNotFoundError:
        breaks = []
    if not breaks:
        return 4
    tree, one = args[1], breaks[int(args[2]) % len(breaks)]
    print("%s\t%s" % (one["part"], one["file"]))
    path = os.path.join(tree, one["file"])
    if os.path.islink(path) or not os.path.isfile(path) or not os.path.realpath(path).startswith(os.path.realpath(tree) + os.sep):
        return 3
    with open(path, encoding="utf-8", newline="") as fh:
        text = fh.read()
    if text.count(one["find"]) != 1:
        return 3
    with open(path, "w", encoding="utf-8", newline="") as fh:
        fh.write(text.replace(one["find"], one["replace"]))
    git = ["git", "-C", tree, "-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    return subprocess.run(git + ["commit", "-qm", "a break, to see whether the checks stop it", "--", one["file"]]).returncode and 1


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
