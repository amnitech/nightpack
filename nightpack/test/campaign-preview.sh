#!/usr/bin/env bash
# campaign-preview.sh — is a bad campaign plan refused, and a good one read the same way every time?
# Hermetic: one invented plan, edited in a temporary directory. Usage: bash nightpack/test/campaign-preview.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export PYTHONDONTWRITEBYTECODE=1
python3 - "$KIT" "$tmp" <<'PYTHON'
import copy, hashlib, json, pathlib, random, subprocess, sys

kit, tmp = map(pathlib.Path, sys.argv[1:])
tool, fixtures = kit / "core/team/campaign_preview.py", kit / "test/fixtures/campaign"
source = (fixtures / "example.json").read_bytes()
example, plan, failed = json.loads(source), tmp / "plan.json", 0


def ok(name, good, detail=""):
    global failed
    print(f"{'ok   ' if good else 'FAIL '} {name}" + ("" if good else f"\n      {detail}"))
    failed |= not good


def run(data, *options):
    plan.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    return subprocess.run([sys.executable, "-I", str(tool), str(plan), *options], capture_output=True, text=True, cwd=tmp)


def edited(change):
    data = copy.deepcopy(example)
    change(data)
    return data


def refused(name, data, *words):
    out = run(data)
    ok(name, out.returncode == 2 and not out.stdout and "Traceback" not in out.stderr and all(w in out.stderr for w in words),
       f"exit {out.returncode}, {out.stdout[:200]!r}, {out.stderr[-300:]!r}")


def held(name, data, eligible, holds):
    out = run(data)
    got = json.loads(out.stdout) if out.returncode == 0 else {}
    now = {b["id"]: b["holds"] for b in got.get("batches", [])}
    ok(name, got.get("eligible") == eligible and now == holds, f"exit {out.returncode}, {got.get('eligible')}, {now}, {out.stderr}")


def batch(data, wave, number=0):
    return data["waves"][wave]["batches"][number]


def new_batch(name, issues, depends=()):
    return {"id": name, "issues": list(issues), "depends_on": list(depends), "test_profile": "unit", "reason": "x"}


# ── What a valid plan says
golden = run(source)
ok("the example gives exactly the expected result", golden.stdout == (fixtures / "example.expected.json").read_text(), golden.stdout + golden.stderr)
ok("reading it again gives the same bytes", run(source).stdout == golden.stdout)
ok("the plan is not changed, and nothing is written beside it",
   plan.read_bytes() == source and [p.name for p in tmp.iterdir()] == ["plan.json"], list(tmp.iterdir()))


def shuffle(data):
    rng = random.Random(7)
    batch(data, 0)["issues"].append(103)
    data["waves"][0]["batches"] += [new_batch("B0", [102, 101]), new_batch("B9", [103], ["B0", "B1"])]
    before = copy.deepcopy(data)
    for part in [data["issues"], data["deferred"], *(w["batches"] for w in data["waves"]),
                 *(b[k] for w in data["waves"] for b in w["batches"] for k in ("issues", "depends_on"))]:
        rng.shuffle(part)
    return before


mixed = copy.deepcopy(example)
ordered = shuffle(mixed)
one, two = run(ordered), run(mixed)
ok("the order of everything but the waves is ignored", ordered != mixed and one.returncode == 0 and one.stdout == two.stdout, one.stderr + two.stderr)

text = run(source, "--format", "text")
ok("the text version says what is held, and why", text.returncode == 0 and all(w in text.stdout for w in ('eligible: "B1"', "dependency:B1", "deferred: 104", "not a permission")), text.stdout)
fake = run(edited(lambda d: batch(d, 0).update(id='B1\neligible: "B2"') or batch(d, 1).update(depends_on=[])), "--format", "text")
ok("a name with a line break cannot fake a line", fake.returncode == 0 and sum(x.startswith("eligible:") for x in fake.stdout.splitlines()) == 1, fake.stdout)

# ── What holds a batch
later = ["dependency:B1", "wave:W1"]
held("an incomplete list of issues holds everything", edited(lambda d: d.update(complete=False)), [], {"B1": ["incomplete"], "B2": ["dependency:B1", "incomplete", "wave:W1"]})
held("an issue that is not ready holds its batch", edited(lambda d: d["issues"][0].update(readiness="blocked")), [], {"B1": ["readiness:101:blocked"], "B2": later})
held("a ready issue may be left for later", edited(lambda d: d["issues"][3].update(readiness="ready")), ["B1"], {"B1": [], "B2": later})
held("an issue still to be examined needs no criteria yet", edited(lambda d: d["issues"][3].update(acceptance=[])), ["B1"], {"B1": [], "B2": later})
held("one issue may need two batches", edited(lambda d: d["waves"][0]["batches"].append(new_batch("B3", [101]))), ["B1", "B3"], {"B1": [], "B3": [], "B2": later})
held("a wave waits for the one before it, even without a dependency", edited(lambda d: batch(d, 1).update(depends_on=[])), ["B1"], {"B1": [], "B2": ["wave:W1"]})
held("automatic progression lifts no hold", edited(lambda d: d.update(progression="automatic", auto_merge=True)), ["B1"], {"B1": [], "B2": later})
real = run(edited(lambda d: d.update(synthetic=False)))
ok("a real plan is read, and says it is real", real.returncode == 0 and json.loads(real.stdout)["synthetic"] is False, real.stderr)

# ── What is refused
refused("an issue that does not exist", edited(lambda d: batch(d, 0)["issues"].append(999)), "waves[0].batches[0].issues[2]", "999")
refused("even in an incomplete list", edited(lambda d: d.update(complete=False) or d["deferred"].append(999)), "deferred[1]", "999")
refused("a dependency that does not exist", edited(lambda d: batch(d, 1)["depends_on"].append("B7")), "depends_on[1]", "B7")
refused("a dependency on a later wave", edited(lambda d: batch(d, 0).update(depends_on=["B2"]) or batch(d, 1).update(depends_on=[])), "depends_on[0]", "later wave")
refused("a batch that waits for itself", edited(lambda d: batch(d, 0).update(depends_on=["B1"])), "B1 -> B1")
refused("a circle inside a wave", edited(lambda d: batch(d, 0).update(depends_on=["B3"]) or d["waves"][0]["batches"].append(new_batch("B3", [101], ["B1"]))), "B1 -> B3 -> B1")
refused("a circle across waves", edited(lambda d: batch(d, 0).update(depends_on=["B2"])), "B1 -> B2 -> B1")
refused("an issue in a batch and left for later", edited(lambda d: d["deferred"].append(101)), "deferred[1]", "B1")
refused("an issue nobody placed", edited(lambda d: d.update(deferred=[])), "issues[3]", "104")
refused("the same issue twice", edited(lambda d: d["issues"].append(d["issues"][0])), "issues[4].id", "101")
refused("the same criterion on two issues", edited(lambda d: d["issues"][1]["acceptance"][0].update(id="A101")), "A101")
refused("the same wave twice", edited(lambda d: d["waves"][1].update(id="W1")), "waves[1].id")
refused("the same batch in two waves", edited(lambda d: batch(d, 1).update(id="B1", depends_on=[])), "waves[1].batches[0].id")
refused("an issue listed twice in a batch", edited(lambda d: batch(d, 0)["issues"].append(101)), "listed twice")
refused("a dependency listed twice", edited(lambda d: batch(d, 1)["depends_on"].append("B1")), "listed twice")
refused("a key written twice", source.replace(b'"campaign": "C1"', b'"campaign": "C0", "campaign": "C1"'), "duplicate", "campaign")
refused("an unknown field", edited(lambda d: batch(d, 0).update(approved=True)), "waves[0].batches[0]", "approved")
refused("a missing field", edited(lambda d: d["issues"][0].pop("revision")), "issues[0]", "revision")
for name, change in {
    "version 2": lambda d: d.update(schema_version=2), "version true": lambda d: d.update(schema_version=True),
    "synthetic as text": lambda d: d.update(synthetic="false"), "auto_merge as a number": lambda d: d.update(auto_merge=1),
    "issue true": lambda d: d["issues"][0].update(id=True), "issue 0": lambda d: d["issues"][0].update(id=0),
    "issue as text": lambda d: batch(d, 0).update(issues=["101"]), "revision 1.0": lambda d: d["issues"][0].update(revision=1.0),
    "a blank title": lambda d: d["issues"][0].update(title="  "), "a short commit": lambda d: d.update(base="aaaaaaa"),
    "a commit and a line break": lambda d: d.update(base="a" * 40 + "\n"), "a repository without its owner": lambda d: d.update(repository="runner"),
    "an unknown readiness": lambda d: d["issues"][0].update(readiness="done"), "a readiness that is a list": lambda d: d["issues"][0].update(readiness=[]),
    "an unknown progression": lambda d: d.update(progression="auto"), "no wave": lambda d: d.update(waves=[]),
    "a wave without batches": lambda d: d["waves"][0].update(batches=[]), "a batch without issues": lambda d: batch(d, 0).update(issues=[]),
    "a ready issue without criteria": lambda d: d["issues"][0].update(acceptance=[]), "half a character": lambda d: d.update(campaign="\ud800"),
}.items():
    refused(name, edited(change))
refused("a list instead of a plan", b"[]", "plan: must be an object")
refused("NaN", source.replace(b'"revision": 1', b'"revision": NaN', 1), "NaN")
refused("a file that is not JSON", b"{")
refused("a file that is not text", b"\xff\xfe")
refused("a file nested without end", b"[" * 200000)
many = edited(lambda d: d["waves"][0].update(batches=[new_batch(f"B{i}", [101, 102], [f"B{i-1}"] if i > 1 else []) for i in range(1, 3001)]) or batch(d, 1).update(id="Z"))
ok("three thousand batches in a row are fine", run(many).returncode == 0, run(many).stderr[-300:])

plan.unlink()
gone = subprocess.run([sys.executable, str(tool), str(plan)], capture_output=True, text=True)
ok("a missing file is not a bad plan", (gone.returncode, gone.stdout) == (1, ""), gone.stderr)
ok("nor is bad usage a good one", subprocess.run([sys.executable, str(tool)], capture_output=True).returncode == 2)
ok("only invented plans are kept in this public repo", all(json.loads(p.read_text())["synthetic"] is True for p in fixtures.glob("*.json")))
print("CAMPAIGN-PREVIEW FAIL" if failed else "CAMPAIGN-PREVIEW PASS")
sys.exit(failed)
PYTHON
