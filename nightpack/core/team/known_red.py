#!/usr/bin/env python3
"""Tests that already failed when Nightpack came, and that the owner accepted. Any other failure is a failure.

    python3 .team/known_red.py <report> -- <test command>

It goes inside the checks, around the tests only: AUTOTEAM_VALIDATE_CMD="npm run lint && python3 .team/known_red.py
junit.xml -- npx vitest run --reporter=junit --outputFile=junit.xml && npm run build". What comes after still runs.

<report> is the JUnit file that the test command writes. The accepted failures are in known-red.json, next to this
script: a file of the gate, so no pull request changes it alone. It only ever gets shorter.

It passes when the tests pass, or when every failure is in the list. It fails when:
- a test fails that is not in the list;
- there is no report, it cannot be read, or it names no failed test: something else than a test went wrong;
- much fewer tests ran than when the list was made (less than 9 in 10): a suite that did not start hides its failures.

What it cannot see: a runner that also fails for another reason (a coverage limit, an error outside any test) while a
known test fails, and a known test that now fails for a new reason. The shorter the list, the smaller both are.
"""
import collections
import json
import os
import subprocess
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
RECORD = "NIGHTPACK_KNOWN_RED_RECORD"   # set by the setup's proof only: note what fails, judge nothing


def read(path):
    """-> how many tests ran, and how often each name failed."""
    ran, failed = 0, collections.Counter()
    for case in ET.parse(path).iter("testcase"):
        if case.find("skipped") is not None:
            continue
        ran += 1
        if case.find("failure") is not None or case.find("error") is not None:
            failed["%s :: %s" % (case.get("classname") or case.get("file") or "", case.get("name") or "")] += 1
    return ran, failed


def join(records):
    """Several runs of the same commit -> the list. A test that failed in one of them is in it."""
    known = {}
    for record in records:
        for report, seen in record.items():
            mine = known.setdefault(report, {"ran": seen["ran"], "failed": {}})
            mine["ran"] = min(mine["ran"], seen["ran"])
            for name, times in seen["failed"].items():
                mine["failed"][name] = max(times, mine["failed"].get(name, 0))
    return known


def main(args):
    if len(args) < 3 or args[1] != "--":
        print(__doc__, file=sys.stderr)
        return 2
    report, command = args[0], args[2:]
    if os.path.lexists(report):   # an older one would answer for this run
        if subprocess.run(["git", "ls-files", "--error-unmatch", "--", report], capture_output=True).returncode == 0:
            print("known-red: %s is a file of the repo, not a report" % report, file=sys.stderr)
            return 2
        os.remove(report)
    try:
        code = subprocess.run(command).returncode
    except OSError as problem:
        print("known-red: %s" % problem, file=sys.stderr)
        return 127
    if code < 0 or code >= 124:   # stopped, crashed, or not there
        return 128 - code if code < 0 else code
    record = os.environ.get(RECORD)
    if code == 0 and not record:
        return 0
    try:
        ran, failed = read(report)
    except (OSError, ET.ParseError) as problem:
        print("known-red: the tests ended with %d and left no report to read: %s" % (code, problem), file=sys.stderr)
        return code or 2
    if code and not failed:
        print("known-red: the command failed, and no test did", file=sys.stderr)
        return code
    if record:
        with open(record, "a", encoding="utf-8") as fh:
            fh.write(json.dumps({report: {"ran": ran, "failed": failed}}) + "\n")
        return 0
    try:
        with open(os.path.join(HERE, "known-red.json"), encoding="utf-8") as fh:
            known = json.load(fh).get(report, {"ran": 0, "failed": {}})
    except FileNotFoundError:
        known = {"ran": 0, "failed": {}}
    new = [name for name, times in failed.items() if times > known["failed"].get(name, 0)]
    if new:
        print("known-red: %d new failure(s), not accepted:\n- %s" % (len(new), "\n- ".join(sorted(new)[:50])), file=sys.stderr)
        return code
    if ran < known["ran"] * 0.9:
        print("known-red: only %d tests ran, %d when the list was made" % (ran, known["ran"]), file=sys.stderr)
        return code
    gone = sorted(set(known["failed"]) - set(failed))
    print("known-red: %d known failure(s), nothing new%s" % (sum(failed.values()), "" if not gone else ". No longer failing, take them out of the list:\n- " + "\n- ".join(gone[:20])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
