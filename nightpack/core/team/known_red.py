#!/usr/bin/env python3
"""Tests that already failed when Nightpack came, and that the owner accepted. Any other failure is a failure.

    python3 .team/known_red.py <name> -- <test command, with {report} where its JUnit file goes>

It goes inside the checks, around the tests only, once for each suite, each with its own name:
AUTOTEAM_VALIDATE_CMD="npm run lint && python3 .team/known_red.py web -- npx vitest run --reporter=junit
--outputFile={report} && npm run build". What comes after still runs. A runner that takes the path from its own
configuration finds it in the variable KNOWN_RED_REPORT. The path is new each time: no older report can be there.

The accepted failures are in known-red.json, next to this script: a file of the gate, so no pull request changes it
alone. It only ever gets shorter.

It passes when no test fails, or when every failure is in the list. It fails when:
- a test fails that is not in the list, even if the command itself says all is well;
- there is no report, or it cannot be read;
- the command fails and no test did: something else went wrong;
- much fewer tests ran than when the list was made (less than 9 in 10): a suite that did not start hides its failures.

What it cannot see: a runner that also fails for another reason (a coverage limit, an error outside any test) while a
known test fails, and a known test that now fails for a new reason. The shorter the list, the smaller both are.
"""
import collections
import json
import os
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
RECORD = "NIGHTPACK_KNOWN_RED_RECORD"   # set by the setup's proof only: note what fails, judge nothing


def read(path):
    """-> how many tests ran, how often each name failed, and the failed names that another test has too."""
    there, ran, failed = collections.Counter(), 0, collections.Counter()

    def walk(node, suites):
        nonlocal ran
        for child in node:
            if child.tag != "testcase":
                walk(child, suites + [child.get("name") or ""] if child.tag == "testsuite" else suites)
            else:
                parts = suites + [child.get("file") or "", child.get("classname") or "", child.get("name") or ""]
                name = " > ".join(p for p in parts if p).replace(os.getcwd() + os.sep, "")
                there[name] += 1
                ran += child.find("skipped") is None
                failed[name] += child.find("failure") is not None or child.find("error") is not None

    walk([ET.parse(path).getroot()], [])
    failed = +failed
    return ran, failed, sorted(n for n in failed if failed[n] < there[n])


def join(records):
    """Several runs of the same commit -> the list. A test that failed in one of them is in it."""
    known = {}
    for record in records:
        for suite, seen in record.items():
            mine = known.setdefault(suite, {"ran": 0, "failed": {}})
            mine["ran"] = max(mine["ran"], seen["ran"])
            for name, times in seen["failed"].items():
                mine["failed"][name] = max(times, mine["failed"].get(name, 0))
    return known


def main(args):
    if len(args) < 3 or args[1] != "--" or not args[0].strip():
        print(__doc__, file=sys.stderr)
        return 2
    with tempfile.TemporaryDirectory(prefix="known-red-") as room:
        report = os.path.join(room, "report.xml")
        try:
            code = subprocess.run([a.replace("{report}", report) for a in args[2:]], env=dict(os.environ, KNOWN_RED_REPORT=report)).returncode
        except OSError as problem:
            print("known-red: %s" % problem, file=sys.stderr)
            return 127
        if code < 0 or code >= 124:   # stopped, crashed, or not there
            return 128 - code if code < 0 else code
        try:
            ran, failed, twice = read(report)
        except (OSError, ET.ParseError) as problem:
            print("known-red: the command ended with %d and left no report to read: %s" % (code, problem), file=sys.stderr)
            return code or 1
    return judge(args[0], args[2:], code, ran, failed, twice)


def judge(suite, command, code, ran, failed, twice):
    def no(why):
        print("known-red: " + why, file=sys.stderr)
        return code or 1
    if not ran:
        return no("no test ran")
    if code and not failed:
        return no("the command failed, and no test did")
    if os.environ.get(RECORD):
        if twice:
            return no("a test that fails has the same name as another one, so a list could not tell them apart: %s" % "; ".join(twice[:5]))
        with open(os.environ[RECORD], "a", encoding="utf-8") as fh:
            fh.write(json.dumps({suite: {"ran": ran, "failed": failed, "command": [os.path.relpath(os.getcwd(), os.path.dirname(HERE))] + command}}) + "\n")
        return 0
    try:
        with open(os.path.join(HERE, "known-red.json"), encoding="utf-8") as fh:
            known = json.load(fh).get(suite, {"ran": 1, "failed": {}})
    except FileNotFoundError:
        known = {"ran": 1, "failed": {}}
    new = [name for name, times in failed.items() if times > known["failed"].get(name, 0) or name in twice]
    if new:
        return no("%d new failure(s), not accepted:\n- %s" % (len(new), "\n- ".join(sorted(new)[:50])))
    if ran < known["ran"] * 0.9:
        return no("only %d tests ran, %d when the list was made" % (ran, known["ran"]))
    gone = sorted(set(known["failed"]) - set(failed))
    print("known-red: %d known failure(s), nothing new%s" % (sum(failed.values()), "" if not gone else ". No longer failing, take them out of the list:\n- " + "\n- ".join(gone[:20])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
