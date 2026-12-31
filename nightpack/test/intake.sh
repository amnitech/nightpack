#!/usr/bin/env bash
# intake.sh — does the same backlog always give the same plan, and does what is not ready stay out?
# Hermetic: invented issues, edited in a temporary directory. Usage: bash nightpack/test/intake.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
unset PYTHONDONTWRITEBYTECODE
python3 -B - "$KIT" "$tmp" <<'PYTHON'
import copy, json, os, pathlib, random, re, subprocess, sys

kit, tmp = map(pathlib.Path, sys.argv[1:])
team, example, failed = kit / "core/team", json.loads((kit / "test/fixtures/intake/example.json").read_text()), 0


def ok(name, good, detail=""):
    global failed
    print(f"{'ok   ' if good else 'FAIL '} {name}" + ("" if good else f"\n      {str(detail)[:900]}"))
    failed |= not good


def run(data, *options, tool="intake.py"):
    (tmp / "in.json").write_text(data if isinstance(data, str) else json.dumps(data))
    return subprocess.run([sys.executable, str(team / tool), str(tmp / "in.json"), *options], capture_output=True, text=True, cwd=tmp)


def edited(change):
    data = copy.deepcopy(example)
    change({i["id"]: i for i in data["issues"]}, data)
    return data


def plan(data, *options):
    done = run(data, "--plan", *options)
    return json.loads(done.stdout) if done.returncode == 0 else done.stderr


def why(data, n):
    """What the report says of one issue."""
    return re.split(r"\n\n(?=#)", run(data).stdout + "\n")[1 + [i["id"] for i in sorted(data["issues"], key=lambda i: i["id"])].index(n)]


def ready(data):
    out = plan(data)
    return out if isinstance(out, str) else [b["issues"] for w in out["waves"] for b in w["batches"]]


base, text = plan(example), run(example).stdout
ok("one is ready, the others wait", ready(example) == [[101]] and base["deferred"] == [102, 103], base)
ok("the plan is one that the preview accepts", run(base, "--format", "text", tool="campaign_preview.py").returncode == 0)
ok("it does not start by itself", (base["progression"], base["auto_merge"]) == ("supervised", False))
auto = plan(example, "--automatic")
ok("unless you read it and say so", (auto["progression"], auto["auto_merge"]) == ("automatic", True))
ok("only the label that is missing", 'add: "area/scheduler"\n' in why(example, 101) and "look" not in why(example, 101), why(example, 101))
ok("two priorities: both stay, a person picks", "human-required" in why(example, 103) and "Not touched" in why(example, 103) and '"P' not in why(example, 103).split("add:")[1].split("\n")[0], why(example, 103))
ok("needs evidence: it stays open, and what is missing is said", "controlled load" in why(example, 102) and "clos" not in why(example, 102), why(example, 102))
ok("and nothing else is printed", run(example).stderr == "" and run(example, "--plan").stderr == "", run(example).stderr)
ok("the same twice", run(example).stdout == text and plan(example) == base)
rich = edited(lambda i, d: d["issues"].extend(dict(copy.deepcopy(i[101]), id=n, title=f"t{n}", labels=[], priority=p, depends_on=on, batch=b, files=[f"f{n}"])
              for n, p, on, b in ((201, "P0", [], ""), (202, "P2", [201], ""), (203, "P0", [202], ""), (204, "P3", [], "screen"), (205, "P1", [], "screen"), (206, "P2", [], ""), (207, "P2", [], ""))))
for _ in range(20):
    mixed = copy.deepcopy(rich); random.shuffle(mixed["issues"])
    if plan(mixed) != plan(rich) or run(mixed).stdout != run(rich).stdout:
        ok("the order of the file changes nothing", False); break
else:
    ok("the order of the file changes nothing", True)
got = plan(rich)
ok("urgent first, never before what it stands on, five at most in a wave", [[b["id"] for b in w["batches"]] for w in got["waves"]] == [["B201", "B101", "B204", "B202", "B203"], ["B206", "B207"]], got["waves"])
ok("one pull request for those that go together", [b["issues"] for w in got["waves"] for b in w["batches"] if b["id"] == "B204"] == [[204, 205]])
ok("and it says why", [b["reason"] for w in got["waves"] for b in w["batches"] if b["id"] == "B204"] == ["screen"])
for name, change, n, says in (
    ("no criterion", lambda i, d: i[101].update(acceptance=[]), 101, "no acceptance criterion"),
    ("a bug, nothing confirmed", lambda i, d: i[101]["claims"][0].update(verdict="UNVERIFIABLE"), 101, "none of its claims is confirmed"),
    ("confirmed, by nothing", lambda i, d: i[101]["claims"][0].update(evidence=""), 101, "none of its claims is confirmed"),
    ("ready, but waiting for something", lambda i, d: i[101].update(waiting_for="the legal answer"), 101, "the legal answer"),
    ("it stands on one that is not ready", lambda i, d: i[101].update(depends_on=[102]), 101, "waits for #102"),
    ("one of its batch is not ready", lambda i, d: [i[n].update(batch="x") for n in (101, 102)], 101, "waits for #102"),
    ("to be closed, with what did it: a person", lambda i, d: i[101].update(close_because="fixed by #12"), 101, "human-required: \"proposed to be closed: fixed by #12"),
    ("somebody is doing it", lambda i, d: d["open_pull_requests"][0].update(closes=[101]), 101, "pull request #90 is open and closes it"),
    ("nor is it closed by that", lambda i, d: (d["open_pull_requests"][0].update(closes=[101]), i[101].update(close_because="fixed by #90")), 101, "pull request #90 is open and closes it"),
    ("a person has it", lambda i, d: i[101]["labels"].append("Human-Required"), 101, "carries the label human-required"),
    ("two types", lambda i, d: i[101]["labels"].append("enhancement"), 101, "the types bug and feature"),
    ("no file named", lambda i, d: i[101].update(files=[]), 101, "which files"),
    ("to be closed, without: it stays open", lambda i, d: (i[102].update(close_because="I could not reproduce #102"), i[101].update(acceptance=[])), 102, "it stays open"),
):
    data = edited(change)
    ok("held: " + name, says in why(data, n) and "no issue is ready" in str(plan(data)), why(data, n) + str(plan(data)))
for name, change, says in (
    ("an issue twice", lambda i, d: d["issues"].append(i[101]), "twice"),
    ("one that was not read", lambda i, d: i[101].update(depends_on=[9]), "#9, which was not read"),
    ("a word that is not in the list", lambda i, d: i[101].update(priority="urgent"), "priority"),
    ("one that stands on itself", lambda i, d: i[101].update(depends_on=[101]), "depends on itself"),
    ("the raw report", lambda i, d: i[101].update(body="call me on 555"), "unknown field 'body'"),
    ("its author", lambda i, d: i[101].update(author="someone"), "unknown field 'author'"),
    ("a field forgotten", lambda i, d: i[101].pop("files"), "missing field 'files'"),
):
    done = run(edited(change))
    ok("refused: " + name, done.returncode == 2 and says in done.stderr, done.stderr)
loop = edited(lambda i, d: (d["issues"].append(dict(copy.deepcopy(i[101]), id=104, depends_on=[101])), i[101].update(depends_on=[104])))
ok("refused: two that wait for each other", "wait for each other" in str(plan(loop)), plan(loop))
private = edited(lambda i, d: (i[101]["claims"][0].update(evidence="SECRET-1"), i[101].update(files=["SECRET-2"], labels=["bug", "P1", "SECRET-3"]), i[103].update(waiting_for="SECRET-4", acceptance=["SECRET-5"])))
ok("evidence, files, labels and what is not ready stay out of the plan", "SECRET" not in json.dumps(plan(private)))
both = edited(lambda i, d: d["issues"].append(dict(copy.deepcopy(i[101]), id=104)))
ok("the same files: said, and nothing is decided", "#101 and #104" in run(both).stdout and [b["depends_on"] for w in plan(both)["waves"] for b in w["batches"]] == [[], []])
other = edited(lambda i, d: i[101].update(type="feature", labels=["Enhancement", "p2"], priority="P2"))
ok("a repo that calls it enhancement", "look" not in why(other, 101) and ready(edited(lambda i, d: i[101].update(type="feature", labels=["feature", "enhancement", "P1"]))) == [[101]] and 'add: "effort/medium", "area/scheduler"' in why(other, 101), why(other, 101))
differs = edited(lambda i, d: i[101].update(priority="P0"))
ok("a priority that is there is not replaced", "it says p1, groomed as P0. Not touched" in why(differs, 101), why(differs, 101))
busy = edited(lambda i, d: d["open_pull_requests"][0].update(files=["src/scheduler.py"]))
ok("a file that an open pull request changes: said", '#101, and pull request #90: "src/scheduler.py"' in run(busy).stdout and ready(busy) == [[101]] and "open pull request" not in text)
ok("the order is shown, not that of the names", "  W1: #201 | #101 | #204 #205 | #202 | #203\n  W2: #206 | #207" in run(rich).stdout, run(rich).stdout[-300:])
areas = edited(lambda i, d: (i[101].update(areas=["P0", "team-auto", "area/scheduler"]), d["repo_labels"].append("team-auto")))
ok("an area is no way to a second priority, nor to the loop", 'add: "area/scheduler"\n' in why(areas, 101) and why(areas, 101).count("is not an area") == 2, why(areas, 101))
queue = edited(lambda i, d: (d.update(queue_label="p2"), i[101].update(labels=["bug"], priority="P2")))
ok("the label that queues it is never proposed", "P2" not in why(queue, 101).split("add:")[1].split("\n")[0], why(queue, 101))
fake = edited(lambda i, d: i[102].update(title='x"\n#101 ready'))
ok("a title cannot fake a line", len(re.findall(r"^#101", run(fake).stdout, re.M)) == 1)
half = edited(lambda i, d: d.update(complete=False))
ok("not all were read: said, and the plan says it too", "Not all of them" in run(half).stdout and plan(half)["complete"] is False)
ok("not a file, not JSON, not an option", [subprocess.run([sys.executable, str(team / "intake.py"), *a], capture_output=True, cwd=tmp).returncode for a in (["none.json"], [], ["in.json", "--go"])] + [run("{").returncode] == [1, 2, 2, 2])
listed = (kit / "core/skills/issue-grooming/references/labels.md").read_text()
sys.path.insert(0, str(team)); import intake
ok("the words of the list are those of the script", all(f"`{w}`" in listed for w in intake.TYPES + intake.PRIORITIES + intake.EFFORTS))
ok("nothing is left behind", sorted(os.listdir(tmp)) == ["in.json"] and not (team / "__pycache__").exists())
print("INTAKE FAIL" if failed else "INTAKE PASS")
sys.exit(failed)
PYTHON
