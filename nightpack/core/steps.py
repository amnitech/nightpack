#!/usr/bin/env python3
"""steps.py — hold the steps of an installation in their order.

Each step is done by its own agent, which leaves one file. The next step opens only when that file is there,
complete, and made from what the steps before say today. No agent decides that by itself, this script does.

Usage: steps.py <repo> begin                 start; continue if it was interrupted
       steps.py <repo> next                  what can start now: who does it, what it reads, what it must answer
       steps.py <repo> done <step>           check the file of that step and close it
       steps.py <repo> back <step> <why>     a later step found a hole: this one is done again, and all that follows
       steps.py <repo> approve yes <words>   the owner's yes to the plan, and the owner's own words. Anything but yes is refused
       steps.py <repo> profile <tree>        write there what comes from the plan: .team/profile.md, that every agent that writes code reads
                                             first, and what may merge alone: in the config, and .team/breaks.json
       steps.py <repo> ready                 may the loop be switched on? Prints how far it may go
       steps.py <repo> status

Everything is in <repo>/.team/.bootstrap/, which git ignores.
Exit: 0 = done · 1 = refused, it says why · 2 = usage · 3 = nothing can start: a person is needed
"""
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import time

sys.dont_write_bytecode = True
CORE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, CORE)
import install  # noqa: E402

OLD = 7 * 86400   # a proof older than this is made again before a loop starts
BACK = 3   # the same step sent back more often than this: the two agents do not agree, a person settles it

SURVEYS = {
    "code": {
        "parts": "The parts of the product, and the folder of each",
        "depends": "Which part breaks when another one changes",
        "danger": "Where a mistake costs money, data or access",
        "untested": "Which of these no test really runs",
        "start": "How it is built and started",
    },
    "tests": {
        "suites": "Every test suite, its command, and what it really covers",
        "needs": "What each needs to run: keys, a database, a browser, a model",
        "length": "How long each takes, and where that number comes from",
        "red": "Which tests are known to fail, or fail now and then",
        "evals": "Evaluations of what an AI answers, apart from tests: the score and the tolerance",
        "probes": "Three lines or more, in different parts, that a named test must notice when they break",
    },
    "machines": {
        "ci": "What CI runs, on which event, and which checks must pass",
        "live": "How a merged change goes live, and who or what does it",
        "others": "Every other automation that touches labels, branches or merges, on any machine",
        "here": "Whether this machine is always on, and what else it runs",
    },
    "ways": {
        "rules": "The rules written in the repo's instructions, and whether recent work follows them",
        "habits": "How pull requests are cut, named, described and reviewed, from the merged and refused ones",
        "skills": "The skills, agents and hooks already here, and when each is used",
        "private": "What past sessions and memory notes teach, if the owner said they may be read",
    },
}
#        step        who             needs
STEPS = [("intent", "coordinator", []),
         ("survey-code", "reader", ["intent"]), ("survey-tests", "reader", ["intent"]),
         ("survey-machines", "reader", ["intent"]), ("survey-ways", "reader", ["intent"]),
         ("picture", "architect", ["survey-code", "survey-tests", "survey-machines", "survey-ways"]),
         ("proof", "prover", ["picture"]),
         ("plan", "architect", ["intent", "picture", "proof"]),
         ("attack", "critic", ["plan"]),
         ("approval", "owner", ["plan", "attack"]),
         ("build", "builder", ["approval"]),
         ("verify", "verifier", ["build", "plan"])]
NEEDS = {name: needs for name, _, needs in STEPS}
# What an agent is given besides. The files it is made from are in NEEDS.
READS = {"picture": ["intent"], "attack": ["intent", "survey-code", "survey-tests", "survey-machines", "survey-ways", "picture", "findings", "proof"],
         "build": ["plan", "findings"], "verify": ["findings"]}
# What must be tried in every repo, whatever else the plan promises.
MUST = {"break": "a real bug in a change turns the gate red",
        "earlier": "so does a bug in an earlier commit of the branch",
        "reviewer": "a reviewer that is missing, crashes or says nothing never approves",
        "journal": "where a verdict, an approval or a merge cannot be written down, nothing merges",
        "pause": "while it is paused nothing starts and nothing merges",
        "doer": "a fresh doer repairs an invented bug the way this repo works (behave.py)",
        "alone": "nothing else merges, labels or schedules agents in this repo"}
WHO = {name: who for name, who, _ in STEPS}
# No tests yet: what is built is tests, and a script tries them. The loop is not installed.
FIRST = {"build": "tester", "verify": "prover"}
# What a branch of tests may touch: tests, and what declares or configures them.
A_TEST = re.compile(r"(^|/)(tests?|__tests__|specs?|e2e|cypress)/|(^|/)tests?[._][^/]*$|(^|/)test_[^/]*$|[._-](tests?|specs?)\.[^/]+$|(Tests?|Spec)\.[A-Za-z]+$|(^|/)conftest\.py$")   # lane.sh has the same
RUNNER = re.compile(r"(^|/)(package(-lock)?\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-(lock|workspace)\.yaml|bun\.lockb?|pyproject\.toml|poetry\.lock|uv\.lock|Pipfile(\.lock)?|requirements[^/]*\.txt|setup\.cfg"
                    r"|tox\.ini|pytest\.ini|noxfile\.py|go\.(mod|sum)|Cargo\.(toml|lock)|Gemfile(\.lock)?|composer\.(json|lock)|phpunit[^/]*|[Mm]akefile|justfile|(jest|vitest|vite|playwright|karma|babel)\.config\.[^/]+|tsconfig[^/]*\.json|\.gitignore)$")
READINGS = 2   # of the critic. What it still finds then is the owner's to weigh: there is always one more thing


class Refused(Exception):
    pass


def sha(path):
    try:
        with open(path, "rb") as fh:
            return hashlib.sha256(fh.read()).hexdigest()
    except OSError:
        return ""


def now():
    return time.time_ns()


def text(value):
    return isinstance(value, str) and bool(value.strip())


def rows(data, key, *fields, least=1):
    """data[key] is a list of objects, each with these fields filled in."""
    found = data.get(key)
    if not isinstance(found, list) or len(found) < least:
        raise Refused("%s: at least %d is needed" % (key, least) if least else "%s must be a list, [] if there is none" % key)
    for i, row in enumerate(found):
        missing = [f for f in fields if not isinstance(row, dict) or not text(row.get(f))]
        if missing:
            raise Refused("%s[%d]: %s missing" % (key, i, ", ".join(missing)))
    return found


PROFILE = ".team/profile.md"
BREAKS = ".team/breaks.json"


def profile_text(plan):
    lines = ["# How this project works", "", "Written by the setup, from what this repo and its owner show. Read it before you write anything. `CLAUDE.md` or `AGENTS.md` wins where they differ.",
             "", plan["about"].strip(), "", "## Which skill for what", ""]
    lines += ["- `%s`: %s" % (s["name"], s["when"]) for s in plan["skills"]] or ["None fits: follow the steps of your own instructions."]
    lines += ["", "Open the one that fits before your first edit, and name it in the pull request.", "", "## How work is done here", ""]
    lines += ["- %s _(%s)_" % (h["rule"], h["evidence"]) for h in plan["habits"]] or ["Nothing was found that is not in the instructions."]
    lines += ["- %s" % r["what"] for r in plan["rules"] if r["strength"] == "told"]
    hard = [r for r in plan["rules"] if r["strength"] != "told"]
    lines += ["", "## What is refused, whatever the reason", ""] + (["- %s" % r["what"] for r in hard] or ["Nothing beyond the gate."])
    lines += ["", "Before any of it: does the problem still exist? If not, say so with the proof, and stop."]
    return "\n".join(lines) + "\n"


class Setup:
    def __init__(self, repo):
        self.repo = repo
        self.dir = os.path.join(repo, ".team", ".bootstrap")
        self.path = os.path.join(self.dir, "run.json")
        self.state = None

    def file(self, name):
        return os.path.join(self.dir, name + ".json")

    def load(self, must=True):
        if os.path.exists(self.path):
            try:
                self.state = json.loads(install.read(self.path))
                self.state["done"], self.state["back"]
            except (ValueError, KeyError, TypeError):
                raise Refused("%s is damaged: move it away and begin again" % self.path) from None
        elif must:
            raise Refused("no installation has begun here: steps.py %s begin" % self.repo)
        return self.state

    def save(self):
        new = self.path + ".new"
        with open(new, "w", encoding="utf-8") as fh:
            json.dump(self.state, fh, indent=1)
        os.replace(new, self.path)

    def read(self, name):
        try:
            data = json.loads(install.read(self.file(name)))
        except (OSError, ValueError) as exc:
            raise Refused("%s: %s" % (self.file(name), exc)) from None
        if not isinstance(data, dict):
            raise Refused("%s must hold an object" % self.file(name))
        return data

    # ── Which steps still hold ──────────────────────────────────────────────────────────────────
    def holds(self, name):
        """Done, its file is as it was then, and so is everything it was made from."""
        done = self.state["done"].get(name)
        return bool(done) and done["file"] == sha(self.file(name)) and all(sha(os.path.join(self.dir, p)) == was for p, was in done["with"].items()) and all(
            self.holds(need) and done["from"].get(need) == self.state["done"][need]["file"] for need in NEEDS[name])

    def open(self):
        """The steps that can start now."""
        return [name for name, _, needs in STEPS if not self.holds(name) and all(self.holds(n) for n in needs)]

    def close(self, name, beside=()):
        """beside: the files its own file relies on. Changed or gone, the step does not hold any more."""
        self.state["done"][name] = {"file": sha(self.file(name)), "with": {p: sha(os.path.join(self.dir, p)) for p in beside or ()},
                                    "from": {n: self.state["done"][n]["file"] for n in NEEDS[name]}, "at": now()}
        self.save()

    # ── What each file must hold ────────────────────────────────────────────────────────────────
    def check(self, name):
        data = self.read(name)
        if name.startswith("survey-"):
            return self.check_survey(name[7:], data)
        return getattr(self, "check_" + name)(data)

    def check_intent(self, data):
        if not text(data.get("goal")):
            raise Refused("goal: what should be done in the morning that is not today?")
        rows(data, "never", "what", least=0)
        if data.get("mode") not in ("fast", "thorough"):
            raise Refused("mode must be fast or thorough")
        if not text(data.get("budget")):
            raise Refused("budget: how many issues at once, and which hours or limits of their plan it must leave alone")
        if data.get("ceiling") not in ("0", "1", "all"):
            raise Refused('ceiling must be "0", "1" or "all": how much may merge alone')
        private = data.get("private")
        if not isinstance(private, dict) or not isinstance(private.get("allowed"), bool) or not isinstance(private.get("folders"), list) or not text(private.get("answer")):
            raise Refused("private: ask before anything outside the repo is read. Needs allowed (true or false), folders, and answer (their words)")

    def check_survey(self, which, data):
        claims, intent = rows(data, "claims", "question", "says", "status"), self.read("intent")
        for i, claim in enumerate(claims):
            where = "claims[%d]" % i
            if claim["question"] not in SURVEYS[which]:
                raise Refused("%s: no question %r here" % (where, claim["question"]))
            if claim["status"] not in ("read", "run", "told", "unknown"):
                raise Refused("%s: status must be read, run, told or unknown" % where)
            sources = claim.get("source") if isinstance(claim.get("source"), list) else [claim.get("source")]
            if claim["status"] == "unknown":
                continue
            if not sources or not all(map(text, sources)):
                raise Refused("%s: where does it come from? A file, a command, or who said it. Otherwise its status is unknown" % where)
            for source in sources if claim["status"] == "read" else ():
                path = os.path.realpath(os.path.join(self.repo, os.path.expanduser(source.split(":")[0].split("#")[0])))
                if not os.path.exists(path):
                    raise Refused("%s: %s does not exist" % (where, source))
                line = source.split(":")[1].split("-")[0] if ":" in source else ""
                if line.isdigit() and os.path.isfile(path):
                    with open(path, "rb") as fh:
                        if int(line) > sum(1 for _ in fh):
                            raise Refused("%s: %s has no line %s" % (where, source.split(":")[0], line))
                if os.path.commonpath([path, os.path.realpath(self.repo)]) != os.path.realpath(self.repo):
                    allowed = [os.path.realpath(os.path.expanduser(f)) for f in intent["private"]["folders"]] if intent["private"]["allowed"] else []
                    if not any(path == f or path.startswith(f + os.sep) for f in allowed):
                        raise Refused("%s: %s is outside the repo, and the owner did not say it may be read" % (where, source))
        missing = [q for q in SURVEYS[which] if q not in {c["question"] for c in claims}]
        if missing:
            raise Refused("no answer to: %s. Unknown is an answer, silence is not" % ", ".join(missing))
        if which == "tests":
            for i, probe in enumerate(rows(data, "probes", "file", "find", "replace", "cmd", least=0)):
                try:
                    found = install.read(os.path.join(self.repo, probe["file"])).count(probe["find"])
                except (OSError, UnicodeDecodeError):
                    found = 0
                if A_TEST.search(probe["file"]) or os.path.normpath(probe["file"]) != probe["file"]:
                    raise Refused("probes[%d]: file is a file of the product, from the root of the repo: %s is not" % (i, probe["file"]))
                if found != 1:
                    raise Refused("probes[%d]: its text is %d times in %s, once is needed" % (i, found, probe["file"]))

    def check_picture(self, data):
        _, errors = install.load_findings(self.file("findings"))
        if errors:
            raise Refused("findings.json: " + "; ".join(errors[:5]))
        if data.get("findings") != sha(self.file("findings")):
            raise Refused("findings must be the sha256 of findings.json as it is now: %s" % sha(self.file("findings")))
        findings = self.read("findings")
        for part in rows(findings, "parts", "name", least=0) if "parts" in findings else []:
            # In the config they are one line, split at spaces. And one line broken must not open the whole repo.
            if not isinstance(part.get("paths"), list) or not part["paths"] or not all(isinstance(p, str) and re.fullmatch(r"[A-Za-z0-9_.@-][\w.@*?/+-]*", p) for p in part["paths"]):
                raise Refused("parts: the paths of %s are shell patterns like src/cart/*, without a space, and none starts with *" % part["name"])
        if not re.fullmatch(r"|([01]?\d|2[0-3])-([01]?\d|2[0-4])", findings.get("hours") or ""):
            raise Refused('hours must look like "22-7"')
        rows(data, "contradictions", "what", "settled", least=0)
        said = {row["question"] for row in rows(data, "unknown", "question", "means", least=0)}
        lost = ["%s/%s" % (which, c["question"]) for which in SURVEYS for c in self.read("survey-" + which)["claims"]
                if c["status"] == "unknown" and "%s/%s" % (which, c["question"]) not in said]
        if lost:
            raise Refused("what the readers do not know is not carried over: %s" % ", ".join(sorted(set(lost))))
        return ["findings.json"]

    def check_proof(self, data):
        if data.get("made_by") != "prove.py" or data.get("findings") != sha(self.file("findings")) or data.get("tests") != sha(self.file("survey-tests")):
            raise Refused("prove.py writes this file, and it must run again when the findings or the probes change")
        runs = rows(data, "runs", "name", "log", "log_sha", least=0)
        code = {run["name"]: run.get("exit") for run in runs}
        for run in runs:
            if sha(os.path.join(self.dir, run["log"])) != run["log_sha"]:
                raise Refused("the output of %s is gone or changed: run prove.py again" % run["name"])
        lacks = {"reviewer", "base-1", "base-2", "probes", "earlier", "repaired"} - set(code)
        if data["verdict"] == "proven":
            if lacks or not any(p["noticed"] for p in data["probes"]):
                raise Refused("it says proven, and was not tried: %s" % (", ".join(sorted(lacks)) or "a broken line that a test notices"))
            if data["why"] or data["earlier"] is not True or any(code[n] != 0 for n in code if n in ("reviewer", "probes") or n.startswith(("base-", "repaired"))) or not code["earlier"] or len({run["log"] for run in runs}) != len(runs):
                raise Refused("it says proven, and its own runs say otherwise: run prove.py again")
        for part in (p for p in data.get("parts") or [] if p["proven"]):
            mine = [p for p in data["probes"] if any(fnmatch.fnmatchcase(p["file"], q) for q in part["paths"])]
            n = str(data["parts"].index(part) + 1)
            broken = ["part-%s-%d" % (n, i) for i in range(1, len(mine) + 1)]
            if data["verdict"] != "proven" or code.get("base-3") != 0 or not mine or not all(p["noticed"] for p in mine) \
                    or not all(0 < (code.get(b) or 0) < 124 and code.get(b + "-repaired") == 0 for b in broken) \
                    or not all((code[r] == 0) if r.endswith("-repaired") else 0 < (code[r] or 0) < 124 for r in code if r.startswith("part-%s-" % n)):
                raise Refused("it says that %s is proven, and its own runs say otherwise: run prove.py again" % part["name"])
        beside = [run["log"] for run in runs]
        if data.get("known_red"):
            if sha(self.file("known-red")) != data["known_red"]["sha"]:
                raise Refused("known-red.json is not the list that this proof made: run prove.py again")
            with open(self.file("known-red"), encoding="utf-8") as fh:
                if data["known_red"].get("count") != sum(len(suite["failed"]) for suite in json.load(fh).values()):
                    raise Refused("the proof does not count the known failures as its own list does: run prove.py again")
            beside.append("known-red.json")
        return beside

    def check_plan(self, data):
        intent, proof = self.read("intent"), self.read("proof")
        for key in ("alone", "waits", "never"):
            rows(data, key, "what", least=1 if key != "alone" else 0)
        first = data.get("loop") == "tests-first"
        promises = rows(data, "promises", "id", "what", "tried_by", least=1 if data.get("loop") == "on" else 0)
        if first:
            if len({row["part"] for row in rows(data, "campaign", "part", "file", "should", "source")}) != len(data["campaign"]):
                raise Refused("campaign: two rows have the same part. One row for each thing that must hold, each with a name of its own")
            for row in data["campaign"]:
                if not os.path.isfile(os.path.join(self.repo, row["file"])):
                    raise Refused("campaign: %s is not a file of this repo" % row["file"])
        if len({p["id"] for p in promises}) != len(promises):
            raise Refused("promises: two have the same id")
        for key, what in MUST.items() if data.get("loop") == "on" else ():
            if key not in {p["id"] for p in promises}:
                raise Refused("promises: %r is missing, in every plan: %s" % (key, what))
        rules = rows(data, "rules", "what", "strength", "how", least=0)
        for rule in rules:
            if rule["strength"] not in ("blocked", "checked", "told"):
                raise Refused("rules: strength must be blocked, checked or told")
        for never in intent["never"] if data.get("loop") == "on" else ():   # nothing else installs a hook or a gate
            if not any(r.get("never") == never["what"] and r["strength"] in ("blocked", "checked") for r in rules):
                raise Refused("the owner said this must never happen: %r. It needs a rule with never set to that text, blocked or checked: telling an agent is not enough" % never["what"])
        if not text(data.get("about")):
            raise Refused("about: what this product is, for an agent that opens it for the first time, in a few lines")
        rows(data, "habits", "rule", "evidence", least=0)
        places = (os.path.join(self.repo, ".claude/skills"), os.path.join(install.CORE, "skills"), os.path.expanduser("~/.claude/skills"))
        for skill in rows(data, "skills", "name", "when", least=0):
            if not any(os.path.exists(os.path.join(d, skill["name"], "SKILL.md")) for d in places):
                raise Refused("skills: there is no skill named %r, in the repo or in what comes with nightpack" % skill["name"])
        for row in rows(data, "examples", "ref", "outcome", "why", least=0):
            if row["outcome"] not in ("alone", "waits", "refused"):
                raise Refused("examples: outcome must be alone, waits or refused")
        if len(data["examples"]) < 5 and not text(data.get("few_examples")):
            raise Refused("examples: five real issues or pull requests of this repo, or few_examples says why there are fewer")
        uncovered = " ".join(row["what"] for row in rows(data, "uncovered", "what", "would_cover", least=0))
        for probe in proof["probes"]:
            if not probe["noticed"] and probe["file"] not in uncovered + " ".join(row["file"] for row in (data["campaign"] if first else [])):
                raise Refused("uncovered: %s is missing. %s" % (probe["file"], probe["why"]))
        if (proof.get("known_red") or {}).get("count") and not text(data.get("known_red")):
            raise Refused("known_red is missing: %d tests already fail. What are they, and what does accepting them hide?" % proof["known_red"]["count"])
        for key in ("where", "cost", "changes", "stop", "undo", "settings", "tolerances"):
            if not text(data.get(key)):
                raise Refused("%s is missing" % key)
        if data.get("merging") not in ("0", "1", "all") or data.get("loop") not in ("on", "tests-first", "off"):
            raise Refused('merging must be "0", "1" or "all", and loop on, tests-first or off')
        order = ("0", "1", "all")
        if order.index(data["merging"]) > order.index(intent["ceiling"]):
            raise Refused("merging goes further than what the owner allowed (%s)" % intent["ceiling"])
        if data["merging"] != "0":
            if intent["mode"] != "thorough" or not self.rights(proof):
                raise Refused("merging alone is earned by a part of the product, in a thorough setup, when the checks stop a break there. None did: merging must be 0")
            if not proof["settings"].get("AUTOTEAM_NIGHTLY_CMD"):
                raise Refused("merging alone needs a night run, which also tries one break each night: nightly_cmd in findings.json. The same command as the checks will do")
            if data["merging"] == "all" and not (proof["settings"].get("AUTOTEAM_NIGHTLY_CMD") and self.settings_of_findings().get("morning")):
                raise Refused("merging all needs the tests of the night and the morning page: nightly_cmd and morning in findings.json")
            for part in proof["parts"]:
                if not part["proven"] and not any(part["name"] in row["what"] for row in data["waits"]):
                    raise Refused("waits: %s is missing. %s" % (part["name"], part["why"]))
        if data["loop"] == "on" and proof["verdict"] != "proven":
            raise Refused("the checks are not proven (%s): loop must be tests-first or off" % "; ".join(proof["why"]))

    def settings_of_findings(self):
        return self.read("findings")

    @staticmethod
    def rights(proof):
        """The files that may merge without a person: those of the proven parts, nothing else."""
        return " ".join(path for part in proof.get("parts") or [] if part["proven"] for path in part["paths"])

    def breaks(self):
        """One of these is put back each night, to see whether the checks still stop it."""
        proof = self.read("proof")
        return json.dumps([dict({k: p[k] for k in ("file", "find", "replace")}, part=part["name"]) for part in proof["parts"] if part["proven"]
                           for p in proof["probes"] if any(fnmatch.fnmatchcase(p["file"], q) for q in part["paths"])], indent=1, ensure_ascii=False) + "\n"

    def merges(self):
        """What the plan and the proof put in the config."""
        merging = self.read("plan")["merging"]
        return {"AUTOTEAM_AUTOMERGE": merging, "AUTOTEAM_MERGE_PATHS": self.rights(self.read("proof")) if merging != "0" else ""}

    def check_attack(self, data):
        if not text(data.get("by")) or not text(data.get("read")):
            raise Refused("by (which model) and read (what it was given) are missing")
        if data.get("plan") != sha(self.file("plan")):
            raise Refused("it attacked another version of the plan: plan must be %s" % sha(self.file("plan")))
        still = [hole["what"] for hole in rows(data, "holes", "what", "answer", least=0) if hole.get("open") is not False]
        read = self.state["readings"] = self.state["readings"] if isinstance(self.state.get("readings"), list) else []   # the plans that were read and had something open
        if still and len([p for p in read if p != data["plan"]]) < READINGS - 1:
            if data["plan"] not in read:
                read.append(data["plan"])
                self.save()
            raise Refused("still open: %s. Send the step it concerns back, then the critic reads what came of it. What is open after %d readings goes to the owner" % (still[0], READINGS))

    def check_approval(self, data):
        if data.get("plan") != sha(self.file("plan")) or data.get("yes") is not True or not text(data.get("words")):
            raise Refused("the owner approves with steps.py approve")

    def profile(self, tree):
        """How this project works, for every agent that writes here. Made from the plan: what the owner read is what they get."""
        if not self.holds("approval"):
            raise Refused("the owner has not said yes to this plan")
        content = profile_text(self.read("plan"))
        with open(os.path.join(tree, PROFILE), "w", encoding="utf-8") as fh:
            fh.write(content)
        print("written: %s" % os.path.join(tree, PROFILE))
        path = os.path.join(tree, install.CONFIG)
        if os.path.exists(path):
            config, there = install.read(path), install.config_in_use(path) or {}
            for name, value in self.merges().items():
                if (there.get(name) or "") == value:
                    continue
                line = "%s='%s'" % (name, value)
                config, n = re.subn(r"(?m)^%s=(\"[^\"\n]*\"|'[^'\n]*')" % name, lambda _: line, config)
                if not n:
                    config = config.rstrip("\n") + "\n" + line + "\n"
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(config)
            print("written: what may merge alone, in %s" % path)
            if self.read("plan")["merging"] != "0":
                with open(os.path.join(tree, BREAKS), "w", encoding="utf-8") as fh:
                    fh.write(self.breaks())
                print("written: %s, one of them is tried each night" % BREAKS)

    def first(self):
        """The owner said yes to tests, not to a loop."""
        return self.holds("plan") and self.read("plan")["loop"] == "tests-first"

    def who(self, name):
        return FIRST[name] if name in FIRST and self.first() else WHO[name]

    def check_build(self, data):
        tree = data.get("tree")
        if not text(tree) or not os.path.isdir(tree):
            raise Refused("tree: the worktree it was built in")
        rows(data, "written", "path", "why")
        if self.git("rev-parse", "HEAD", tree=tree) != data.get("commit") or self.git("status", "--porcelain", tree=tree):
            raise Refused("commit: the one commit of the setup. It is not the last one in %s, or something there is not committed" % tree + ": " + self.git("status", "--porcelain", tree=tree)[:200])
        if self.first():
            return self.check_tests(tree, data)
        # What the setup changes is not looked at again when the repo moves: so it changes nothing that it does not name.
        listed = {row["path"] for row in data["written"]} | {install.LOCK}
        if os.path.exists(os.path.join(tree, install.LOCK)):
            listed |= set(json.loads(install.read(os.path.join(tree, install.LOCK))).get("files", {}))
        extra = sorted(set(filter(None, self.git("diff", "--name-only", "--no-renames", "HEAD^", "HEAD", tree=tree).split("\n"))) - listed)
        if extra:
            raise Refused("written: the commit of the setup also changes %s. Name it with its reason, or take it out" % ", ".join(extra[:5]))
        self.same(tree, data)

    def check_tests(self, tree, data):
        """Only tests, and one line to break for each part that the owner said yes to."""
        if not text(data.get("test_cmd")):
            raise Refused("test_cmd: the command that runs these tests")
        base = self.git("merge-base", data["commit"], self.read("proof")["base"], tree=tree)
        changed = set(filter(None, self.git("diff", "--name-only", "--no-renames", base, data["commit"], tree=tree).split("\n")))
        extra = sorted(changed - {row["path"] for row in data["written"]})
        if extra:
            raise Refused("written: the branch also changes %s. Name it with its reason, or take it out" % ", ".join(extra[:5]))
        probes = rows(data, "probes", "part", "file", "find", "replace", "cmd")
        wrong = {row["part"] for row in rows({"found": data.get("found") or []}, "found", "part", "what", least=0)}
        for row in self.read("plan")["campaign"]:
            if row["part"] not in wrong and (row["part"], row["file"]) not in {(p["part"], p["file"]) for p in probes}:
                raise Refused("probes: no line of %s to break for %r, and the plan promises a test for it. The product does something else than it should there? Say so in found" % (row["file"], row["part"]))
        product = sorted(name for name in changed if not A_TEST.search(name) and not RUNNER.search(name))
        if product:
            raise Refused("the branch changes %s, which is not a test: a repair is a change of its own, with the owner's yes" % ", ".join(product[:5]))

    def git(self, *args, tree=None):
        out = subprocess.run(["git", "-C", tree or self.repo, "-c", "core.quotePath=false", *args], capture_output=True, text=True)
        if out.returncode:
            raise Refused("git %s: %s" % (args[0], out.stderr.strip()))
        return out.stdout.strip()

    def same(self, tree, data):
        """What was built is there, and its gate runs what was proven: these commands, this reviewer, this environment."""
        config = os.path.join(tree, install.CONFIG)
        if not os.path.exists(config) or data.get("config") != sha(config):
            raise Refused("config must be the sha256 of %s in %s, as it is now" % (install.CONFIG, tree))
        if not os.path.exists(os.path.join(tree, PROFILE)) or install.read(os.path.join(tree, PROFILE)) != profile_text(self.read("plan")):
            raise Refused("%s is not what the plan says: steps.py %s profile %s" % (PROFILE, self.repo, tree))
        if self.read("plan")["merging"] != "0" and (not os.path.exists(os.path.join(tree, BREAKS)) or install.read(os.path.join(tree, BREAKS)) != self.breaks()):
            raise Refused("%s is not what the proof says: steps.py %s profile %s" % (BREAKS, self.repo, tree))
        known = self.read("proof").get("known_red")
        if known and sha(os.path.join(tree, ".team", "known-red.json")) != known["sha"]:
            raise Refused(".team/known-red.json is not the list that was proven and accepted: copy it from %s" % self.dir)
        for row in data["written"]:
            if row.get("removed") is True:   # said, so the owner's branch may take it away
                if os.path.lexists(os.path.join(tree, row["path"])):
                    raise Refused("%s is said to be removed, and is in %s" % (row["path"], tree))
            elif not os.path.exists(os.path.join(tree, row["path"])):
                raise Refused("%s is not in %s" % (row["path"], tree))
        there, proven = install.config_in_use(config) or {}, self.read("proof")["settings"]
        for name, value in dict(proven, **self.merges()).items():
            if (there.get(name) or "") != (value or ""):
                raise Refused("%s is %r, and %r was %s" % (name, there.get(name), value, "planned" if name in self.merges() else "proven"))

    def check_verify(self, data):
        if self.first():
            if data.get("made_by") != "prove.py" or data.get("commit") != self.read("build")["commit"] or data.get("build") != sha(self.file("build")):
                raise Refused("prove.py %s --tests writes this file, about what is built today" % self.repo)
            exits = {run.get("name"): run.get("exit") for run in rows(data, "runs", "name", "log", "log_sha")}
            if [exits.get(n) for n in ("base-1", "base-2", "probes")] != [0, 0, 0] or len(data["probes"]) != len(self.read("build")["probes"]):
                raise Refused("these tests are not proven: %s" % "; ".join(data["why"] or ["not all of it was tried"]))
            for run in data["runs"]:
                if sha(os.path.join(self.dir, run["log"])) != run["log_sha"]:
                    raise Refused("the output of %s is gone or changed: run prove.py again" % run["name"])
            if data["verdict"] != "proven" or data["why"] or not data["probes"] or not all(p["noticed"] for p in data["probes"]):
                raise Refused("these tests are not proven: %s" % "; ".join(data["why"] or ["a break that nothing notices"]))
            return [run["log"] for run in data["runs"]]
        tried = {row["id"]: row for row in rows(data, "promises", "id", "tried", "result", "evidence")}
        for promise in self.read("plan")["promises"]:
            row = tried.get(promise["id"])
            if not row:
                raise Refused("nobody tried the promise %s: %s" % (promise["id"], promise["what"]))
            if row["result"] != "holds":
                raise Refused("the promise %s does not hold: %s. Send a step back, or change the plan and have it approved" % (promise["id"], row["evidence"]))
            path = os.path.join(self.dir, row["evidence"])
            if not os.path.isfile(path) or not os.path.getsize(path):
                raise Refused("promise %s: its evidence is the name of a file in %s, with the output" % (promise["id"], self.dir))
        try:
            with open(os.path.join(self.dir, tried["doer"]["evidence"]), encoding="utf-8") as fh:
                doer = json.load(fh)
        except ValueError:
            doer = {}
        if doer.get("made_by") != "behave.py" or doer.get("result") != "holds" or doer.get("commit") != self.read("build")["commit"]:
            raise Refused("promise doer: its evidence is the .result.json that behave.py wrote, about what is built today, and it must hold")
        return [row["evidence"] for row in data["promises"]]

    # ── Commands ────────────────────────────────────────────────────────────────────────────────
    def begin(self):
        os.makedirs(self.dir, exist_ok=True)
        ignore = os.path.join(self.dir, ".gitignore")
        if not os.path.exists(ignore):
            with open(ignore, "w", encoding="utf-8") as fh:
                fh.write("*\n")
        if not self.load(must=False):
            self.fresh()
            self.state = {"done": {}, "back": [], "at": now()}
            self.save()
            print("begun")
        else:
            print("continued: %d of %d steps hold" % (sum(self.holds(n) for n in NEEDS), len(STEPS)))

    def fresh(self):
        """The readers describe the files that are here, and the proof tries what is on GitHub. It must be the same thing."""
        if os.path.realpath(self.git("rev-parse", "--absolute-git-dir")) != os.path.realpath(os.path.join(self.repo, self.git("rev-parse", "--git-common-dir"))):
            raise Refused("this is a linked worktree, and the setup builds in one of its own: begin in the main checkout, or in a fresh clone")
        where = self.git("remote", "get-url", "origin")
        if not re.search(r"(^|@|//)[^/:]*github[^/:]*[/:]", where.lower()):   # the host, not the name of the project
            print("NOTE: origin is %s. Issues and pull requests live on GitHub: without it the loop has nothing to work on" % where)
        if any(subprocess.run(["git", "-C", self.repo, "var", who], capture_output=True).returncode for who in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT")):
            raise Refused("git does not know who commits here, so no agent could: git config user.name \"...\" and git config user.email \"...\", then again")
        self.git("fetch", "-q", "origin")
        out = subprocess.run(["git", "-C", self.repo, "rev-parse", "-q", "--verify", "origin/HEAD^{commit}"], capture_output=True, text=True)
        if out.returncode:
            raise Refused("which branch is the main one on GitHub? git remote set-head origin --auto, then again")
        behind = self.git("rev-list", "--count", "HEAD..origin/HEAD")
        if behind != "0":
            raise Refused("this checkout lacks %s commits of the main branch on GitHub: update it, or start from a fresh clone" % behind)

    def next(self):
        tired = [n for n in NEEDS if sum(b["step"] == n for b in self.state["back"]) > BACK and not self.holds(n)]
        if tired:
            print("%s was sent back %d times. The agents do not agree: ask the owner.\n- %s" % (
                tired[0], BACK + 1, "\n- ".join(b["why"] for b in self.state["back"] if b["step"] == tired[0])))
            return 3
        todo = self.open()
        if "build" in todo and self.read("plan")["loop"] == "off":
            print("finished: the owner said yes to a plan that leaves the loop off. Nothing is built")
            return 0
        if not todo:
            print(self.merged() if self.first() else "every step holds: core/arm.sh %s" % self.repo)
        for name in todo:
            print("%s\n  who     %s%s" % (name, "the person" if name == "approval" else "%s, roles/%s.md" % (self.who(name), self.who(name)), "" if len(todo) == 1 else "  (at the same time as the others)"))
            print("  reads   %s" % (", ".join(n + ".json" for n in dict.fromkeys(NEEDS[name] + READS.get(name, []))) or "the person"))
            print("  writes  %s" % self.file(name))
            if name == "picture":
                print("          %s" % self.file("findings"))
            if name == "approval":
                for hole in self.read("attack")["holes"]:
                    if hole.get("open") is not False:
                        print("  open    %s" % hole["what"])
                self.state["shown"] = sha(self.file("attack"))
                self.save()
            work = os.path.join(self.dir, "work", name)
            os.makedirs(work, exist_ok=True)
            print("  drafts  %s   (its own scripts and notes go there, and nowhere else)" % work)
            for key, question in SURVEYS.get(name[7:], {}).items() if name.startswith("survey-") else ():
                print("  asked   %-9s %s" % (key, question))
            for b in self.state["back"]:
                if b["step"] == name:
                    print("  back    %s" % b["why"])
        return 0

    def done(self, name):
        late = [n for n in NEEDS[name] if not self.holds(n)]
        if late:
            raise Refused("%s comes after %s, which does not hold (never done, or changed since)" % (name, ", ".join(late)))
        if name == "approval":
            raise Refused("only the owner approves: steps.py approve")
        beside = self.check(name)
        since = [self.state["done"][n]["at"] for n in NEEDS[name]] + [b["at"] for b in self.state["back"] if b["step"] == name]
        if since and os.stat(self.file(name)).st_mtime_ns <= max(since):
            raise Refused("%s is older than what it is made from, or than what sent it back: do it again" % self.file(name))
        self.close(name, beside)
        print("%s holds" % name)

    def merged(self):
        beside = sorted(row["path"] for row in self.read("build")["written"] if RUNNER.search(row["path"]) or not A_TEST.search(row["path"]))
        found = "\nBesides tests it changes %s: they look at that first" % ", ".join(beside) if beside else ""
        found += "".join("\nTell the owner what the product does and should not: %s, %s" % (row["part"], row["what"]) for row in self.read("build").get("found") or [])
        return "the tests hold. The owner reads and merges %s, updates this checkout, then the setup goes on from there: steps.py %s back survey-tests \"the first tests are merged\"" % (
            self.git("branch", "--show-current", tree=self.read("build")["tree"]) or "the branch", self.repo) + found

    def back(self, name, why):
        if name.startswith("survey-"):
            self.fresh()   # it is read again: what is here must be what is on GitHub
            if self.holds("verify") and self.first():
                build = self.read("build")
                paths = [row["path"] for row in build["written"]]
                if self.git("diff", "--name-only", build["commit"], "origin/HEAD", "--", *paths):
                    raise Refused("the first tests are not on the main branch as they were tried: the owner merges them first")
                self.state["back"] = []   # another road begins: what sent the first plan back says nothing about the next
                self.state["done"].pop("survey-code", None)   # it said that nothing is tested
                self.state["back"].append({"step": "survey-code", "why": " ".join(why.split()), "at": now()})
        if not self.state["done"].pop(name, None):
            raise Refused("%s is not done" % name)
        after = {name}
        for step, _, needs in STEPS:
            if after & set(needs):
                after.add(step)
                self.state["done"].pop(step, None)
        if name != "plan" and "plan" in after:
            self.state["readings"] = []   # another picture, another plan
        self.state["back"].append({"step": name, "why": " ".join(why.split()), "at": now()})
        self.save()
        print("%s is open again, with everything made from it" % name)

    def approve(self, answer, words):
        if answer != "yes":
            raise Refused("only a yes approves. Anything else: answer the question, or send the plan back")
        late = [n for n in NEEDS["approval"] if not self.holds(n)]
        if late:
            raise Refused("nothing to approve yet: %s does not hold" % ", ".join(late))
        knowing = [h["what"] for h in self.read("attack")["holes"] if h.get("open") is not False]
        if knowing and self.state.get("shown") != sha(self.file("attack")):
            raise Refused("the critic left %d points open. steps.py next prints them: the owner reads them before answering" % len(knowing))
        with open(self.file("approval"), "w", encoding="utf-8") as fh:
            json.dump({"plan": sha(self.file("plan")), "yes": True, "words": words, "knowing": knowing}, fh, indent=1)
        self.check("approval")
        self.close("approval")
        print("approved: the plan is frozen. Changing it asks for a new approval")

    def ready(self):
        late = [n for n, _, _ in STEPS if not self.holds(n)]
        if late:
            raise Refused("the installation is not finished: %s" % ", ".join(late))
        plan, proof, build = self.read("plan"), self.read("proof"), self.read("build")
        if plan["loop"] == "off":
            raise Refused("the plan says that the loop stays off")
        if plan["loop"] == "tests-first":
            raise Refused("this was the campaign of the first tests, no loop yet: " + self.merged())
        self.same(self.repo, build)   # in the repo itself: merged there, and not edited since
        self.unchanged(proof, build)
        print("ready: merging=%s loop=%s mode=%s" % (plan["merging"], plan["loop"], self.read("intent")["mode"]))
        if plan["merging"] != "0":
            print("alone: only changes to %s" % self.rights(proof))

    def unchanged(self, proof, build):
        """The repo goes on living. What was tried is what is there, plus what the setup added, exactly as it was tried."""
        if os.path.exists(self.file("again")):
            again = self.read("again")
            if again.get("at", 0) > proof["at"] and again.get("findings") == proof["findings"] and again.get("tests") == proof["tests"]:
                self.check_proof(again)
                if again["verdict"] != "proven":
                    raise Refused("tried again, it is not proven any more: %s" % "; ".join(again["why"]))
                if again.get("known_red") != proof.get("known_red"):
                    raise Refused("tried again with another list of known failures: steps.py back proof")
                if again.get("settings") != proof["settings"]:
                    raise Refused("tried again with other settings than the plan's: steps.py back proof")
                times = lambda p: sum(re.fullmatch(r"base-\d+", r["name"]) is not None for r in p["runs"])
                one = lambda p: [p.get(k) for k in ("file", "find", "replace", "cmd")]
                seen = [one(p) for p in again["probes"] if p["noticed"]]
                lost = [p["file"] for p in proof["probes"] if p["noticed"] and one(p) not in seen]
                lost += [p["name"] for p in proof.get("parts") or [] if p["proven"] and [p["name"], p["paths"]] not in [[q["name"], q["paths"]] for q in again.get("parts") or [] if q["proven"]]]
                if lost or times(again) < times(proof):
                    raise Refused("tried again, it shows less than what the owner said yes to (%s): steps.py back proof" % (", ".join(lost) or "fewer runs"))
                proof = again
        renew = "try it again, the plan and the yes stay: prove.py %s --again" % self.repo
        if now() - proof["at"] > OLD * 10 ** 9:
            raise Refused("the proof is more than %d days old: %s" % (OLD // 86400, renew))
        self.git("fetch", "-q", "origin", proof["base"].split("/", 1)[1])
        changed = lambda a, b: set(filter(None, self.git("diff", "--name-only", "--no-renames", a, b).split("\n")))
        ours = changed(self.git("merge-base", build["commit"], proof["base"]) if not self.within(build["commit"], proof["base"]) else self.git("rev-parse", build["commit"] + "^"), build["commit"])
        edited = sorted(ours & changed(build["commit"], proof["base"]))
        if edited:
            raise Refused("on %s, this is not what was tried (%s): merge the setup as it is, or steps.py back build" % (proof["base"], ", ".join(edited[:5])))
        moved = sorted(changed(proof["commit"], proof["base"]) - ours)
        if moved:
            raise Refused("%s moved since the proof (%s): %s" % (proof["base"], ", ".join(moved[:5]), renew))

    def within(self, commit, branch):
        return subprocess.run(["git", "-C", self.repo, "merge-base", "--is-ancestor", commit, branch], capture_output=True).returncode == 0

    def status(self):
        for name, _, _ in STEPS:
            who = self.who(name)
            state = "holds" if self.holds(name) else "to do again" if name in self.state["done"] else "to do"
            print("%-16s %-12s %s" % (name, who, state))


def main(args):
    if len(args) < 2 or args[1] not in ("begin", "next", "done", "back", "approve", "profile", "ready", "status"):
        sys.exit(__doc__)
    repo, command, rest = args[0], args[1], args[2:]
    if len(rest) != {"done": 1, "profile": 1, "back": 2, "approve": 2}.get(command, 0) or (command in ("done", "back") and rest[0] not in NEEDS):
        print("usage: see steps.py, steps are: %s" % ", ".join(NEEDS), file=sys.stderr)
        return 2
    top = subprocess.run(["git", "-C", repo, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode:
        print("not a git repository: %s" % repo, file=sys.stderr)
        return 2
    setup = Setup(top.stdout.strip())
    try:
        if command != "begin":
            setup.load()
        return getattr(setup, command)(*rest) or 0
    except Refused as problem:
        print("REFUSED: %s" % problem, file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as problem:   # a file is missing, or holds something else than it should
        print("REFUSED: %s cannot be read as it should: %s: %s" % (rest[0] if command == "done" else "a file", type(problem).__name__, problem), file=sys.stderr)
        return 1


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1:]))
