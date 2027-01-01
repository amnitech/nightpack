#!/usr/bin/env python3
r"""intake.py — from groomed issues to a campaign plan, by the same rules each time.

An agent read the issues and wrote down what it found, one record per issue. This says what follows: which are ready, what
holds the others, which labels are missing. With --plan it writes the plan that wave.py runs. It never uses the network and
changes nothing, here or on GitHub: every line it prints is a proposal.

Usage: python3 intake.py FILE                      what it would do, to read
       python3 intake.py FILE --plan [--automatic] the plan. --automatic: you read it, and it may run without asking
Exit:  0 = done · 1 = cannot read the file · 2 = bad usage or record

The file: {"schema_version": 1, "synthetic": false, "repository": "owner/name", "base": "<commit you checked them on>", "complete": true,
"campaign": "<name>", "repo_labels": [every label the repo has], "stop_labels": [AUTOTEAM_HUMAN_LABEL and AUTOTEAM_PAUSE_LABEL of
.team/autoteam.config.sh], "queue_label": AUTOTEAM_BACKLOG_LABEL, "open_pull_requests": <below>, "issues": [records]}
"complete": every issue you were asked for is in it. "open_pull_requests" is what this prints:
  gh pr list --state open --limit 1000000 --json number,files,changedFiles,closingIssuesReferences \
    --jq '[.[] | if .changedFiles > (.files | length) then error("#\(.number) changes more files than are listed") else . end
          | {number, files: [.files[].path], closes: [.closingIssuesReferences[]
          | select("\(.repository.owner.login)/\(.repository.name)" == "<owner/name>") | .number]}]'
If it stops at a large pull request: leave changedFiles out, and for that one write all that this prints:
  git fetch -q origin "pull/<number>/head" && git -c core.quotePath=false diff --name-only --no-renames "origin/<base branch>...FETCH_HEAD"
A record, every field present:
  id, title        of the issue. The title goes into the plan: correct it if it is wrong, and no name or address in it
  revision         when it was last changed, as a number: date -d <updatedAt> +%s. If it differs later, groom it again
  labels           those it has now
  type, priority, effort, areas     your judgement, in the words of labels.md of /issue-grooming. Areas are label names of the repo
  readiness        ready · needs-evidence: a fact is missing · blocked: something else must happen first · human-required: a person
                   must decide, or do a part of it, such as a step on production without which it does not work
  waiting_for      in one sentence, what evidence, event or decision is missing. "" if ready
  claims           [{"claim", "verdict": CONFIRMED, REFUTED or UNVERIFIABLE, "evidence"}], in your words, never the report's
  acceptance       ["Given ..., when ..., then ..."]
  close_because    to propose closing it: what makes it useless, naming the pull request or the commit that did it, or the
                   duplicate, e.g. "fixed by #12". Else ""
  files            what a fix should touch, one at least if it is ready. For a file to be made: its folder, with a / at the end
  depends_on       open issues whose change must be there first. The same file is no reason by itself
  batch            a name shared by the issues that one pull request should do together, "" if alone
  test_profile     what it takes to test it, e.g. unit, browser
"""
import json
import re
import sys

sys.dont_write_bytecode = True   # nothing of ours is left in .team/
import campaign_preview as plans  # noqa: E402

TYPES = ("bug", "feature", "docs", "chore", "question", "security", "performance", "breaking")
PRIORITIES = ("P0", "P1", "P2", "P3")
EFFORTS = ("low", "medium", "high")
VERDICTS = ("CONFIRMED", "REFUTED", "UNVERIFIABLE")
OTHER_NAMES = {"feature": ("enhancement", "feature-request"), "docs": ("documentation",)}   # what repos call the same type
WAVE = 5   # batches read together at the end of a wave: more, and nobody can tell what broke what


def words(value, path):
    if value == "":
        return value
    return plans.text(value, path)


RECORD = plans.record({
    "id": plans.number, "title": plans.text, "revision": plans.number, "labels": plans.references(plans.text, empty=True),
    "type": plans.choice(TYPES), "priority": plans.choice(PRIORITIES), "effort": plans.choice(EFFORTS), "areas": plans.references(plans.text, empty=True),
    "readiness": plans.choice(plans.READINESS), "waiting_for": words, "acceptance": plans.references(plans.text, empty=True),
    "claims": plans.listed(plans.record({"claim": plans.text, "verdict": plans.choice(VERDICTS), "evidence": words}), empty=True),
    "close_because": words, "files": plans.references(plans.text, empty=True), "depends_on": plans.references(plans.number, empty=True),
    "batch": words, "test_profile": plans.text,
})
INTAKE = plans.record({**{name: plans.PLAN_FIELDS[name] for name in ("schema_version", "synthetic", "repository", "base", "complete", "campaign")},
                       "repo_labels": plans.references(plans.text, empty=True), "stop_labels": plans.references(plans.text), "queue_label": plans.text,
                       "open_pull_requests": plans.listed(plans.record({"number": plans.number, "files": plans.references(plans.text, empty=True), "closes": plans.references(plans.number, empty=True)}), empty=True), "issues": plans.listed(RECORD, empty=True)})


def proven(issue):
    return any(c["verdict"] == "CONFIRMED" and c["evidence"] for c in issue["claims"])


def kinds(issue):
    """The types its labels say."""
    has = {name.lower() for name in issue["labels"]}
    return [t for t in TYPES if has & {t, *OTHER_NAMES.get(t, ())}]


def labels(issue, data):
    """The labels to add, and what a person has to look at. One that is there is never replaced or removed."""
    real = {name.lower(): name for name in data["repo_labels"]}
    others = {n for t in TYPES for n in (t,) + OTHER_NAMES.get(t, ())} | {p.lower() for p in PRIORITIES} | {"effort/" + e for e in EFFORTS}
    others |= {name.lower() for name in data["stop_labels"] + [data["queue_label"]]}
    has = {name.lower() for name in issue["labels"]}
    add, note = [], []

    def one(what, wanted, family):
        mine = sorted(has & family)
        if len(mine) > 1 and (what != "type" or len(kinds(issue)) > 1):   # bug and enhancement, not feature and enhancement
            note.append("%s: it has %s. Not touched, a person picks one" % (what, " and ".join(mine)))
        elif mine and mine[0] not in {name.lower() for name in wanted}:
            note.append("%s: it says %s, groomed as %s. Not touched" % (what, mine[0], wanted[0]))
        elif not mine:
            found = next((real[name.lower()] for name in wanted if name.lower() in real), None)
            add.append(found) if found and found.lower() != data["queue_label"].lower() else note.append("%s: this repo has no label %s that can be added" % (what, wanted[0]))

    one("type", (issue["type"],) + OTHER_NAMES.get(issue["type"], ()), {n for t in TYPES for n in (t,) + OTHER_NAMES.get(t, ())})
    one("priority", (issue["priority"],), {p.lower() for p in PRIORITIES})
    if any(name.startswith("effort/") for name in list(real) + list(has)):   # not every repo uses them
        one("effort", ("effort/" + issue["effort"],), {"effort/" + e for e in EFFORTS})
    for area in issue["areas"]:
        if area.lower() in others:
            note.append("area: %s is not an area" % area)
        elif area.lower() not in real:
            note.append("area: this repo has no label %s" % area)
        elif area.lower() not in has:
            add.append(real[area.lower()])
    return add, note


def judge(data):
    """id -> (readiness, why). What the record says, unless a rule is stricter."""
    out, issues = {}, data["issues"]
    for i in issues:
        state, why = i["readiness"], i["waiting_for"]
        has = {name.lower() for name in i["labels"]}
        several = [p for p in PRIORITIES if p.lower() in has]
        held = [name for name in data["stop_labels"] if name.lower() in has]
        doing = {pr["number"] for pr in data["open_pull_requests"] if i["id"] in pr["closes"]}
        if doing:   # wave.py start would refuse the whole plan
            state, why = "human-required", "pull request #%d is open and closes it" % min(doing)
        elif i["close_because"]:
            named = [n for n in re.findall(r"#([0-9]+)", i["close_because"]) if int(n) != i["id"]] or re.search(r"\b[0-9a-f]{7,40}\b", i["close_because"])
            state, why = ("human-required", "proposed to be closed: " + i["close_because"]) if named \
                else ("needs-evidence", "no pull request, commit or duplicate is named that would let it be closed: it stays open")
        elif held:
            state, why = "human-required", "it carries the label " + held[0]
        elif len(kinds(i)) > 1 and state == "ready":
            state, why = "human-required", "it has the types %s" % " and ".join(kinds(i))
        elif len(several) > 1 and state == "ready":
            state, why = "human-required", "it has the priorities %s" % " and ".join(several)
        elif state == "ready" and not i["acceptance"]:
            state, why = "needs-evidence", "no acceptance criterion: nobody could tell that it is done"
        elif state == "ready" and not i["files"]:
            state, why = "needs-evidence", "nobody said which files a fix touches"
        elif state == "ready" and i["type"] == "bug" and not proven(i):
            state, why = "needs-evidence", "a bug, and none of its claims is confirmed"
        elif state == "ready" and why:
            state, why = "human-required", "said to be ready, and still waiting for: " + why
        out[i["id"]] = state, why
    moved = True
    while moved:   # what stands on an issue that waits, waits too, and so does all of its batch
        moved = False
        for i in issues:
            if out[i["id"]][0] != "ready":
                continue
            held = [n for n in i["depends_on"] if n in out and out[n][0] != "ready"]
            mates = [x["id"] for x in issues if i["batch"] and x["batch"] == i["batch"] and out[x["id"]][0] != "ready"]
            if held or mates:
                out[i["id"]] = "blocked", "waits for #%d" % held[0] if held else "its batch %s waits for #%d" % (json.dumps(i["batch"]), mates[0])
                moved = True
    return out


def check(data):
    known = {}
    for n, i in enumerate(data["issues"]):
        if i["id"] in known:
            raise plans.PlanError("issues[%d]: issue %d is there twice" % (n, i["id"]))
        known[i["id"]] = i
    for i in data["issues"]:
        for n in i["depends_on"]:
            if n == i["id"]:
                raise plans.PlanError("issue %d depends on itself" % n)
            if n not in known:
                raise plans.PlanError("issue %d depends on #%d, which was not read. Leave it out if it is closed" % (i["id"], n))
    data["issues"].sort(key=lambda i: i["id"])   # the order of the file changes nothing


def plan(data, automatic=False):
    state = judge(data)
    ready = [i for i in data["issues"] if state[i["id"]][0] == "ready"]
    groups = {}
    for i in ready:
        groups.setdefault(("batch", i["batch"]) if i["batch"] else ("issue", i["id"]), []).append(i)
    name_of = {i["id"]: "B%d" % group[0]["id"] for group in groups.values() for i in group}
    batches = []
    for group in groups.values():
        mine = name_of[group[0]["id"]]
        batches.append((min(i["priority"] for i in group), group[0]["id"], dict(
            id=mine, issues=[i["id"] for i in group], depends_on=sorted({name_of[n] for i in group for n in i["depends_on"]} - {mine}),
            test_profile=" + ".join(sorted({i["test_profile"] for i in group})), reason=group[0]["batch"] or "On its own: nothing asks for it to be done with another")))
    cycle = plans.find_cycle({b["id"]: b["depends_on"] for _, _, b in batches})
    if cycle:
        raise plans.PlanError("these wait for each other: " + " -> ".join(cycle))
    batches.sort(key=lambda x: x[:2])
    order, done = [], set()
    while batches:   # the most urgent one that waits for nothing not yet in
        first = next(b for b in batches if set(b[2]["depends_on"]) <= done)
        batches.remove(first)
        order.append(first[2])
        done.add(first[2]["id"])
    out = {name: data[name] for name in ("schema_version", "synthetic", "repository", "base", "complete", "campaign")}
    out.update(
        progression="automatic" if automatic else "supervised", auto_merge=automatic,
        issues=[dict(id=i["id"], title=i["title"], revision=i["revision"], readiness=state[i["id"]][0],
                     acceptance=[dict(id="%d.%d" % (i["id"], n), criterion=text) for n, text in enumerate(i["acceptance"], 1) if state[i["id"]][0] == "ready"]) for i in data["issues"]],
        waves=[dict(id="W%d" % (n // WAVE + 1), batches=order[n:n + WAVE]) for n in range(0, len(order), WAVE)],
        deferred=[i["id"] for i in data["issues"] if state[i["id"]][0] != "ready"])
    if not order:
        raise plans.PlanError("no issue is ready: there is nothing to plan. Without --plan, this says what each one waits for")
    return plans.check(out)


def report(data):
    show, state, lines = json.dumps, judge(data), []   # quoted: a title cannot fake a line of this report
    ready = [i for i in data["issues"] if state[i["id"]][0] == "ready"]
    lines.append("%s: %d issues read, %d ready. Nothing was changed." % (data["repository"], len(data["issues"]), len(ready)))
    if not data["complete"]:
        lines.append("Not all of them were read: a plan made from this cannot start.")
    for i in data["issues"]:
        kind, why = state[i["id"]]
        lines += ["", "#%d %s" % (i["id"], show(i["title"], ensure_ascii=False)), "  %s%s" % (kind, ": " + show(why, ensure_ascii=False) if why else "")]
        add, note = labels(i, data)
        lines += ["  add: " + ", ".join(show(x, ensure_ascii=False) for x in add)] if add else []
        lines += ["  look: " + show(x, ensure_ascii=False) for x in note]
        lines += ["  %s: %s" % (c["verdict"].lower(), show(c["claim"] + (" (%s)" % c["evidence"] if c["evidence"] else ""), ensure_ascii=False)) for c in i["claims"]]
    shared = [(a["id"], b["id"], sorted(set(a["files"]) & set(b["files"]))) for n, a in enumerate(ready) for b in ready[n + 1:]
              if not (a["batch"] and a["batch"] == b["batch"]) and set(a["files"]) & set(b["files"])]
    if shared:
        lines += ["", "The same files, in different batches. Do them together, or say which goes first, only if you know why:"]
        lines += ["  #%d and #%d: %s" % (a, b, ", ".join(show(f, ensure_ascii=False) for f in files)) for a, b, files in shared]
    late = [(i["id"], pr["number"], sorted(set(i["files"]) & set(pr["files"]))) for i in ready for pr in data["open_pull_requests"] if set(i["files"]) & set(pr["files"])]
    if late:
        lines += ["", "Files that an open pull request changes too. Whichever is merged second has to be redone on top:"]
        lines += ["  #%d, and pull request #%d: %s" % (a, b, ", ".join(show(f, ensure_ascii=False) for f in files)) for a, b, files in late]
    if ready:
        lines += ["", "The plan, in this order:"]
        lines += ["  %s: %s" % (w["id"], " | ".join(" ".join("#%d" % n for n in b["issues"]) for b in w["batches"])) for w in plan(data)["waves"]]
    return "\n".join(lines)


def main(args):
    if not args or args[0].startswith("-") or args[1:] not in ([], ["--plan"], ["--plan", "--automatic"]):
        print(__doc__.split("\n\n")[2], file=sys.stderr)
        return 2
    try:
        data = plans.load(args[0], INTAKE)
        check(data)
        out = json.dumps(plan(data, "--automatic" in args), indent=1, ensure_ascii=False) if len(args) > 1 else report(data)
    except OSError as error:
        print("cannot read the file: %s" % error, file=sys.stderr)
        return 1
    except plans.PlanError as error:
        print("invalid record: %s" % error, file=sys.stderr)
        return 2
    print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
