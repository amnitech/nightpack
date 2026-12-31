#!/usr/bin/env python3
"""control.py <breaks.json> <tree> <n> <blind> [<renewed>] — put break number n (from 0, it turns round) in this copy, in a commit of its own.
If the file <blind> is there, the break that it holds: the one that went through is tried until it is stopped, whatever breaks.json says now.

A thorough setup gave parts of the product the right to merge alone, because the checks stopped a break there. Once a night
gate_runner.sh puts one of these breaks back and looks whether they still do. <renewed> holds more of them, one per line, found here since the setup.
Prints: part, file, the parts whose breaks no longer fit, the break itself (a tab between).
       control.py renew <breaks.json> <tree> <part> <k> — the code of this part has changed so much that none fits: put the k-th
simple one there instead (a comparison turned round, a plus for a minus) in the files its breaks were in, and print it alone.
Exit: 0 = it is there · 3 = its line is not in the file any more · 4 = there is no break to try · 1 = could not
"""
import json
import os
import re
import subprocess
import sys


def there(tree, one, any_number=False):
    """The file as it is, when the line to break is in it once."""
    path = os.path.join(tree, one["file"])
    if os.path.islink(path) or not os.path.isfile(path) or not os.path.realpath(path).startswith(os.path.realpath(tree) + os.sep):
        return None
    try:
        with open(path, encoding="utf-8", newline="") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError):
        return None
    return text if any_number or text.count(one["find"]) == 1 else None


A_LINE = re.compile(r"\s*(#|//|/\*|\*|<!--|--|import\b|from\b|use\b|\"\"\"|\'\'\')")   # a comment or an import: breaking it proves nothing
SWAPS = [(" < ", " >= "), (" > ", " <= "), (" <= ", " > "), (" >= ", " < "), (" === ", " !== "), (" !== ", " === "), (" == ", " != "), (" != ", " == "),
         (" + ", " - "), (" - ", " + "), (" * ", " + "), (" and ", " or "), (" or ", " and "), (" && ", " || "), (" || ", " && "),
         ("True", "False"), ("False", "True"), ("true", "false"), ("false", "true")]


def simple(tree, files):
    """Every line of these files that one swap breaks, spread over the files. The line is there once, so it can be found again."""
    each = []
    for name in files:
        text = there(tree, dict(file=name, find=""), any_number=True) or ""
        lines, found = text.split("\n"), []
        for line in lines:
            bare = line.rstrip("\r")
            swap = next(((a, b) for a, b in SWAPS if a in bare), None)
            if swap and not A_LINE.match(bare) and text.count(bare) == 1:
                found.append(dict(file=name, find=bare, replace=bare.replace(swap[0], swap[1], 1)))
        each.append(found)
    return [found[n] for n in range(max(map(len, each), default=0)) for found in each if n < len(found)]


def put(tree, one, text):
    with open(os.path.join(tree, one["file"]), "w", encoding="utf-8", newline="") as fh:
        fh.write(text.replace(one["find"], one["replace"]))
    git = ["git", "-C", tree, "-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
    return subprocess.run(git + ["commit", "-qm", "a break, to see whether the checks stop it", "--", one["file"]]).returncode and 1


def renew(breaks, tree, part, k):
    with open(breaks, encoding="utf-8") as fh:
        ours = [b for b in json.load(fh) if " ".join(b["part"].split()) == part]
    files, names = sorted({b["file"] for b in ours}), [b["part"] for b in ours]
    found = simple(tree, files)
    if int(k) >= len(found):
        return 4
    one = dict(found[int(k)], part=names[0])
    print(json.dumps(one))
    return put(tree, one, there(tree, one))


def main(args):
    if args[0] == "renew":
        return renew(*args[1:])
    try:
        with open(args[0], encoding="utf-8") as fh:
            breaks = json.load(fh)
    except FileNotFoundError:
        breaks = []
    if breaks and len(args) > 4 and os.path.exists(args[4]):
        with open(args[4], encoding="utf-8") as fh:
            ours = {(b["part"], b["file"]) for b in breaks}   # a later setup may have drawn the parts anew
            breaks += [b for b in map(json.loads, filter(str.strip, fh)) if (b["part"], b["file"]) in ours]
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
    return put(tree, one, text)


if __name__ == "__main__":
    if len(sys.argv) not in (5, 6):
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
