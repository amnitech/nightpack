#!/usr/bin/env python3
"""control.py <breaks.json> <tree> <n> <blind> — put break number n (from 0, it turns round) in this copy, in a commit of its own.
If the file <blind> is there, the break that it holds: the one that went through is tried until it is stopped, whatever breaks.json says now.

A thorough setup gave parts of the product the right to merge alone, because the checks stopped a break there. Once a night
gate_runner.sh puts one of these breaks back and looks whether they still do. Prints: part, file, the break itself (a tab between).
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
    held = None
    if os.path.exists(args[3]):
        with open(args[3], encoding="utf-8") as fh:
            held = json.loads(fh.read().rstrip("\n").split("\t", 2)[2])
    if not breaks and not held:
        return 4
    tree = args[1]
    one = held or breaks[int(args[2]) % len(breaks)]
    print("\t".join([" ".join(one["part"].split()), " ".join(one["file"].split()), json.dumps(one)]))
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
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
