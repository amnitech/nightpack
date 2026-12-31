#!/usr/bin/env python3
"""campaign_preview.py — check a campaign plan, and say what each batch is still waiting for.

A campaign is a list of waves, a wave a list of batches, a batch the issues of one pull request.
This reads one plan and prints the result. It never uses the network, runs a command or writes a
file. "Eligible" means the plan holds nothing back. It is not a permission to start.

Usage: python3 campaign_preview.py FILE [--format json|text]
Exit:  0 = valid plan, even if everything is held · 1 = cannot read the file · 2 = bad usage or plan
"""
import argparse
import json
import re
import sys

READINESS = ("ready", "needs-evidence", "blocked", "human-required")
PROGRESSION = ("manual", "supervised", "automatic")


class PlanError(Exception):
    """The plan breaks a rule. The message starts with where."""


def unique_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise PlanError(f"duplicate JSON key {key!r}")
        out[key] = value
    return out


def bad_number(text):
    raise PlanError(f"{text} is not valid JSON")


# ── Small checks. Each returns the value, or raises with its path ────────────────────────────────
def text(value, path):
    if not isinstance(value, str) or not value.strip():
        raise PlanError(f"{path}: must be a non-blank string")
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        raise PlanError(f"{path}: is not valid Unicode") from None
    return value


def flag(value, path):
    if not isinstance(value, bool):
        raise PlanError(f"{path}: must be true or false")
    return value


def number(value, path):
    if type(value) is not int or value < 1:   # type(), because True is an int
        raise PlanError(f"{path}: must be a positive integer")
    return value


def choice(allowed):
    def check(value, path):
        if not isinstance(value, str) or value not in allowed:
            raise PlanError(f"{path}: must be one of {', '.join(allowed)}")
        return value
    return check


def pattern(regex, what):
    def check(value, path):
        if not isinstance(value, str) or not re.fullmatch(regex, value):
            raise PlanError(f"{path}: must be {what}")
        return value
    return check


def items(value, path, check, empty=False):
    if not isinstance(value, list):
        raise PlanError(f"{path}: must be a list")
    if not value and not empty:
        raise PlanError(f"{path}: must not be empty")
    return [check(item, f"{path}[{i}]") for i, item in enumerate(value)]


def references(check, empty=False):
    def run(value, path):
        found = items(value, path, check, empty)
        for i, item in enumerate(found):
            if item in found[:i]:
                raise PlanError(f"{path}[{i}]: {item} is listed twice")
        return found
    return run


def record(fields):
    def check(value, path):
        where = path or "plan"
        if not isinstance(value, dict):
            raise PlanError(f"{where}: must be an object")
        for problem, names in (("missing", fields.keys() - value.keys()), ("unknown", value.keys() - fields.keys())):
            if names:
                raise PlanError(f"{where}: {problem} field {', '.join(repr(n) for n in sorted(names))}")
        return {name: rule(value[name], f"{path}.{name}" if path else name) for name, rule in fields.items()}
    return check


def listed(check, empty=False):
    return lambda value, path: items(value, path, check, empty)


def version(value, path):
    if type(value) is not int or value != 1:
        raise PlanError(f"{path}: this tool reads version 1 only")
    return value


CRITERION = record({"id": text, "criterion": text})
ISSUE = record({"id": number, "title": text, "revision": number, "readiness": choice(READINESS),
                "acceptance": listed(CRITERION, empty=True)})
BATCH = record({"id": text, "issues": references(number), "depends_on": references(text, empty=True),
                "test_profile": text, "reason": text})
WAVE = record({"id": text, "batches": listed(BATCH)})
PLAN_FIELDS = {
    "schema_version": version, "synthetic": flag,   # true = invented. A real plan stays out of a public repo
    "repository": pattern(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", "owner/name"),
    "base": pattern(r"[0-9a-f]{40}", "a full commit, 40 lowercase hexadecimal digits"),
    "complete": flag, "campaign": text, "progression": choice(PROGRESSION), "auto_merge": flag,
    "issues": listed(ISSUE, empty=True), "waves": listed(WAVE), "deferred": references(number, empty=True),
}
PLAN = record(PLAN_FIELDS)


# ── Rules between the parts ─────────────────────────────────────────────────────────────────────
def unique(pairs, what):
    seen = {}
    for name, path in pairs:
        if name in seen:
            raise PlanError(f"{path}: {what} {name} already exists at {seen[name]}")
        seen[name] = path


def find_cycle(depends):
    """The first cycle, as a list that ends where it starts, or None. No recursion: plans can be long."""
    done = set()
    for start in sorted(depends):
        if start in done:
            continue
        path, stack = [start], [iter(sorted(depends[start]))]
        while stack:
            for name in stack[-1]:
                if name in path:
                    return path[path.index(name):] + [name]
                if name not in done:
                    path.append(name)
                    stack.append(iter(sorted(depends[name])))
                    break
            else:
                done.add(path.pop())
                stack.pop()
    return None


def check_links(plan):
    issues, waves = plan["issues"], plan["waves"]
    batches = [(w, b, batch, f"waves[{w}].batches[{b}]")
               for w, wave in enumerate(waves) for b, batch in enumerate(wave["batches"])]
    unique(((x["id"], f"issues[{i}].id") for i, x in enumerate(issues)), "issue")
    unique(((c["id"], f"issues[{i}].acceptance[{n}].id") for i, x in enumerate(issues)
            for n, c in enumerate(x["acceptance"])), "criterion")
    for i, issue in enumerate(issues):
        if issue["readiness"] == "ready" and not issue["acceptance"]:
            raise PlanError(f"issues[{i}].acceptance: issue {issue['id']} is ready, so it must say how it will be accepted")
    unique(((x["id"], f"waves[{i}].id") for i, x in enumerate(waves)), "wave")
    unique(((batch["id"], f"{path}.id") for _, _, batch, path in batches), "batch")

    known, wave_of = {x["id"] for x in issues}, {batch["id"]: w for w, _, batch, _ in batches}
    assigned = {}
    for _, _, batch, path in batches:
        for i, issue in enumerate(batch["issues"]):
            if issue not in known:
                raise PlanError(f"{path}.issues[{i}]: no issue {issue} in this plan")
            assigned.setdefault(issue, batch["id"])
        for i, name in enumerate(batch["depends_on"]):
            if name not in wave_of:
                raise PlanError(f"{path}.depends_on[{i}]: no batch {name} in this plan")
    for i, issue in enumerate(plan["deferred"]):
        if issue not in known:
            raise PlanError(f"deferred[{i}]: no issue {issue} in this plan")
        if issue in assigned:
            raise PlanError(f"deferred[{i}]: issue {issue} is also in batch {assigned[issue]}")
    for i, issue in enumerate(issues):
        if issue["id"] not in assigned and issue["id"] not in plan["deferred"]:
            raise PlanError(f"issues[{i}]: issue {issue['id']} is in no batch and is not deferred")

    cycle = find_cycle({batch["id"]: batch["depends_on"] for _, _, batch, _ in batches})
    if cycle:
        raise PlanError(f"waves: batches wait for each other: {' -> '.join(cycle)}")
    for w, _, batch, path in batches:
        for i, name in enumerate(batch["depends_on"]):
            if wave_of[name] > w:
                raise PlanError(f"{path}.depends_on[{i}]: batch {name} is in a later wave")


def preview(plan):
    readiness = {x["id"]: x["readiness"] for x in plan["issues"]}
    batches = []
    for w, wave in enumerate(plan["waves"]):
        for batch in sorted(wave["batches"], key=lambda x: x["id"]):
            holds = [f"dependency:{name}" for name in batch["depends_on"]]
            holds += [f"readiness:{i}:{readiness[i]}" for i in batch["issues"] if readiness[i] != "ready"]
            if w:
                holds.append(f"wave:{plan['waves'][w - 1]['id']}")
            if not plan["complete"]:
                holds.append("incomplete")
            batches.append({"id": batch["id"], "wave": wave["id"], "issues": sorted(batch["issues"]), "holds": sorted(holds)})
    return {
        **{k: plan[k] for k in ("schema_version", "synthetic", "repository", "base", "campaign", "complete", "progression", "auto_merge")},
        "eligible": sorted(b["id"] for b in batches if not b["holds"]),
        "batches": batches,
        "issues": [{"id": x["id"], "revision": x["revision"], "readiness": x["readiness"],
                    "criteria": sorted(c["id"] for c in x["acceptance"])}
                   for x in sorted(plan["issues"], key=lambda x: x["id"])],
        "deferred": sorted(plan["deferred"]),
    }


def as_text(result):
    show = json.dumps   # an id may hold a line break: quoted, it cannot fake a line of this report
    lines = [f"campaign {show(result['campaign'])} on {result['repository']} at {result['base'][:12]}",
             "eligible: " + (", ".join(map(show, result["eligible"])) or "none")]
    for batch in result["batches"]:
        state = "held by " + ", ".join(map(show, batch["holds"])) if batch["holds"] else "eligible"
        lines.append(f"{show(batch['wave'])} {show(batch['id'])} issues {', '.join(map(str, batch['issues']))}: {state}")
    lines.append("deferred: " + (", ".join(map(str, result["deferred"])) or "none"))
    lines.append("Eligible means that the plan holds nothing back. It is not a permission to start.")
    return "\n".join(lines)


def check(plan):
    plan = PLAN(plan, "")
    check_links(plan)
    return plan


def load(path, shape):
    """What this file holds, in that shape. OSError: cannot read it. PlanError: it breaks a rule."""
    try:
        with open(path, "rb") as handle:
            raw = handle.read()
    except ValueError as error:   # a path with a NUL in it
        raise OSError(str(error)) from None
    try:
        return shape(json.loads(raw.decode("utf-8"), object_pairs_hook=unique_keys, parse_constant=bad_number), "")
    except (ValueError, RecursionError) as error:   # not UTF-8, or not JSON
        raise PlanError(str(error)) from None


def read(path):
    """The plan in this file, checked."""
    plan = load(path, PLAN)
    check_links(plan)
    return plan


def main():
    parser = argparse.ArgumentParser(description="Check a campaign plan and say what each batch waits for.")
    parser.add_argument("file")
    parser.add_argument("--format", choices=("json", "text"), default="json")
    args = parser.parse_args()
    try:
        result = preview(read(args.file))
    except OSError as error:
        print(f"cannot read the plan: {error}", file=sys.stderr)
        return 1
    except PlanError as error:
        print(f"invalid plan: {error}", file=sys.stderr)
        return 2
    print(as_text(result) if args.format == "text" else json.dumps(result, sort_keys=True, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
