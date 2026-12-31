#!/usr/bin/env python3
"""prove.py — try the checks of a repo before anything depends on them. No model, nothing on GitHub, nothing merged.

Usage: prove.py <repo> [--times <n>]     n: how often the same commit is tested. 2 by default, 3 for a thorough setup
       prove.py <repo> --again           the repo moved, or the proof is old: tried again on what is there today. The
                                         plan and the owner's yes stay (writes again.json)

       prove.py <repo> --tests           the first tests of a repo that had none: they pass twice, and each line named in
                                         build.json turns one red when it breaks (writes verify.json)

It works in fresh copies of the base branch, each with a git of its own, removed at the end: what your project's own
setup does to git (hooks, settings) stays in there. It gives them the few variables cron has, because that is where the
gate will run. **It runs your project's own install and test commands as you, with your home folder, as you do.**
It answers these questions:
  - does the external reviewer answer from there?
  - do the checks pass on the base branch as it is?
  - do they say the same thing twice about the same commit?
  - does each line named by the tests' reader ("probes") turn its test red when it breaks?
  - which tests already fail, when the checks run them through known_red.py? The owner accepts that list, or not;
  - thorough only: do the whole checks catch a break in each part of the product ("parts" of findings.json)? Only the
    parts where they do may ever merge without a person;
  - do the checks still see a break that sits in an earlier commit of the branch, not in the last one?

Reads   .team/.bootstrap/findings.json and survey-tests.json
Writes  .team/.bootstrap/proof.json, and the full output of every run in .team/.bootstrap/proof/
Exit: 0 = proven · 1 = not proven, it says why · 2 = usage, or it could not try
"""
import fnmatch
import json
import os
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
sys.path[:0] = [os.path.dirname(os.path.abspath(__file__)), os.path.join(os.path.dirname(os.path.abspath(__file__)), "team")]
import install  # noqa: E402
import known_red  # noqa: E402
import steps  # noqa: E402

LATE = 124
# A break that does not compile stops every test, whatever they check. This knows the usual words for it, not every one: the agent who
# chose the break saw it, and the owner reads the tests.
DEAD = re.compile(r"SyntaxError|IndentationError|ImportError|ModuleNotFoundError|Cannot find module|does not provide an export|error TS\d+|Transform failed|error during collection|errors during collection|no tests ran"
                  r"|could not compile|\[build failed\]|cannot find symbol|COMPILATION ERROR|syntax error|Parse error", re.I)
COLOR = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# How the common runners name a failed test. Compared between two runs only: a runner missing here costs precision, not safety.
FAILED = re.compile(r"^\s*(?:(?:FAIL|FAILED|ERROR)\s+\S.*|--- FAIL: \S+|not ok \d+.*|[✗✕×✖]\s+\S.*|test \S+ \.\.\. FAILED)", re.M)


def raw(path):
    with open(path, encoding="utf-8", errors="surrogateescape", newline="") as fh:   # its line endings stay what they are
        return fh.read()


def write(path, content, mode="w"):
    with open(path, mode, encoding="utf-8", newline="") as fh:
        fh.write(content)


def replace(path, content):
    """A new file in the place of the old one. The old one may be shared with a file of the owner: a hard link, a package store."""
    fresh = path + ".nightpack-new"
    write(fresh, content, "x")
    shutil.copymode(path, fresh)
    # Always newer, by whole seconds: Python and others keep what they compiled when a file has the same second and the same size.
    at = max(time.time(), os.stat(path).st_mtime + 2)
    os.utime(fresh, (at, at))
    os.replace(fresh, path)


def inside(tree, path):
    """A real file of this copy, reached without leaving it."""
    return os.path.isfile(path) and not os.path.islink(path) and os.path.realpath(path).startswith(os.path.realpath(tree) + os.sep)


def failures(output):
    found = set()
    for line in FAILED.findall(COLOR.sub("", output)):
        line = re.sub(r"\s*\(?\b\d+(?:\.\d+)?\s?m?s\b\)?", "", line)   # how long it took is not part of its name
        found.add(" ".join(line.split()))
    return found


def overlap(a, b):
    """Could one file, there today or not, match both patterns? Only the ends are compared: when in doubt, yes."""
    (a, x), (b, y) = [(re.split(r"[*?\[]", p)[0], re.split(r"[*?\]]", p)[-1]) if re.search(r"[*?\[]", p) else (p, p) for p in (a, b)]
    return (a.startswith(b) or b.startswith(a)) and (x.endswith(y) or y.endswith(x))


class Prover:
    def __init__(self, repo, times, again, first=False):
        self.repo, self.times, self.again, self.first = repo, times, again, first
        self.dir = os.path.join(repo, ".team", ".bootstrap")
        self.logs = os.path.join(self.dir, "again" if again else "tests" if first else "proof")
        os.makedirs(self.logs, exist_ok=True)
        self.findings, errors = install.load_findings(os.path.join(self.dir, "findings.json"))
        if errors:
            raise steps.Refused("findings.json: " + "; ".join(errors[:5]))
        self.probes = json.loads(install.read(os.path.join(self.dir, "survey-tests.json"))).get("probes", [])
        self.base = "origin/" + self.findings["repo"]["default_branch"]
        self.trees, self.runs, self.why, self.notes = [], [], [], []
        # The values as the config will have them, defaults included: what is proven is what will run.
        with tempfile.NamedTemporaryFile("w", suffix=".sh", encoding="utf-8") as fh:
            fh.write(install.build_config(self.findings))
            fh.flush()
            used = install.config_in_use(fh.name)
        if used is None:
            raise steps.Refused("the config made from findings.json does not load")
        self.settings = {k: used.get(k, "") for k in ("AUTOTEAM_BASE_BRANCH", "AUTOTEAM_PATH_PREPEND", "AUTOTEAM_PREPARE_CMD", "AUTOTEAM_VALIDATE_CMD", "AUTOTEAM_VALIDATE_LIGHT_CMD",
                                                    "AUTOTEAM_VALIDATE_FULL_CMD", "AUTOTEAM_NIGHTLY_CMD", "AUTOTEAM_LIGHT_PATHS", "AUTOTEAM_VALIDATOR_CMD", "AUTOTEAM_GATE_TIMEOUT")}
        self.env = {"HOME": os.environ["HOME"], "LOGNAME": os.environ.get("LOGNAME") or os.environ.get("USER") or "", "SHELL": "/bin/sh",
                    "PATH": ":".join(filter(None, [self.settings["AUTOTEAM_PATH_PREPEND"], "/usr/bin:/bin"]))}
        self.prepare, self.validate = self.settings["AUTOTEAM_PREPARE_CMD"] or ":", self.settings["AUTOTEAM_VALIDATE_CMD"]
        self.known = os.path.join(self.dir, "known-red.json")
        self.limit = int(self.settings["AUTOTEAM_GATE_TIMEOUT"])
        if first:
            self.build = json.loads(install.read(os.path.join(self.dir, "build.json")))
            self.probes, self.validate, self.prepare = self.build["probes"], self.build["test_cmd"], self.build.get("prepare_cmd") or self.prepare
            self.settings = dict.fromkeys(self.settings, "")   # nothing of the loop is tried here

    def git(self, *args, tree=None):
        out = subprocess.run(["git", "-C", tree or self.repo, *args], capture_output=True, text=True)
        if out.returncode:
            raise steps.Refused("git %s: %s" % (args[0], out.stderr.strip()))
        return out.stdout.strip()

    def run(self, name, command, where, limit=None, stdin=None, apart=False):
        """-> exit code, what it printed (without its errors if apart). Everything it started ends with it."""
        log = os.path.join(self.logs, name + ".log")
        began = time.time()
        with open(log, "wb") as out, open(log + ".err" if apart else os.devnull, "wb") as err:
            job = subprocess.Popen(["bash", "-c", command], cwd=where, env=self.env, stdin=subprocess.PIPE if stdin else subprocess.DEVNULL,
                                   stdout=out, stderr=err if apart else subprocess.STDOUT, start_new_session=True)
            try:
                job.communicate(stdin.encode() if stdin else None, timeout=limit or self.limit)
                code = job.returncode
            except subprocess.TimeoutExpired:
                code = LATE
            finally:
                try:
                    os.killpg(job.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                job.wait()
        with open(log, encoding="utf-8", errors="replace", newline="") as fh:   # a carriage return is not the end of a line
            said = fh.read()
        took = round(time.time() - began)
        self.runs.append({"name": name, "command": command, "exit": code, "seconds": took, "log": "%s/%s.log" % (os.path.basename(self.logs), name), "log_sha": steps.sha(log)})
        print("%-12s exit %-3d %4ds  %s" % (name, code, took, command.split("\n")[0][:80]), flush=True)
        return code, said

    def tree(self, name):
        """A copy with a git of its own. It borrows the objects of the repo, and can change nothing there."""
        path = os.path.join(os.path.dirname(self.repo), "%s-proof-%s" % (self.findings["worktree_prefix"], name))
        if os.path.lexists(path):
            raise steps.Refused("%s is in the way: look at what it is, and move it" % path)
        os.mkdir(path)
        self.trees.append(path)
        self.git("clone", "-q", "--shared", "--no-checkout", self.repo, ".", tree=path)
        self.git("fetch", "-q", "origin", "+refs/remotes/origin/*:refs/remotes/origin/*", tree=path)
        self.git("remote", "set-url", "origin", self.git("remote", "get-url", "origin"), tree=path)
        self.git("remote", "set-url", "--push", "origin", "nowhere:a-proof-pushes-nothing", tree=path)
        self.git("checkout", "-q", "--detach", self.commit, tree=path)
        if any(map(self.wraps, self.settings.values())):   # the setup brings these two: here they are, before they are installed
            team = os.path.join(path, ".team")   # committed, as they will be: a setup that cleans the folder leaves them
            if os.path.islink(team):
                raise steps.Refused(".team is a link: nightpack needs a folder of the repo there")
            os.makedirs(team, exist_ok=True)
            names = [("known_red.py", known_red.__file__)] + ([("known-red.json", self.known)] if os.path.exists(self.known) else [])
            for name, source in names:
                target = os.path.join(team, name)
                if os.path.lexists(target):
                    os.remove(target)   # it may be a link, or shared
                write(target, raw(source), "x")
                self.git("add", "-f", "--", ".team/" + name, tree=path)
            if self.git("status", "--porcelain", "--untracked-files=no", tree=path):
                self.commit_in(path, "known failures", ".team/known_red.py")
        return path

    @staticmethod
    def wraps(command):
        return ".team/known_red.py" in command

    def record(self):
        """Which tests fail before any change? What failed in one of several runs is in the list."""
        records, given = [], {}
        for name, command in [("", self.validate)] + [("-" + name, command) for name, command in self.others()]:
            for n in range(1, self.times + 1 if self.wraps(command) else 1):
                run = "known%s-%d" % (name, n)
                note = self.env[known_red.RECORD] = os.path.join(self.work, run)
                code, _ = self.run(run, self.after(command), self.tree(run))
                seen = [json.loads(line) for line in raw(note).splitlines()] if os.path.exists(note) else []
                names = [suite for record in seen for suite in record]
                if code:
                    self.why.append("something else than a known test fails on %s as it is (%s.log)" % (self.base, run))
                elif len(names) != len(set(names)) or any(given.setdefault(suite, seen_["command"]) != seen_["command"] for record in seen for suite, seen_ in record.items()):
                    self.why.append("two test commands have the same name in known_red.py, so each would hide the other's failures: %s" % ", ".join(sorted(names)))
                if self.why:
                    break
                records += seen
        self.env.pop(known_red.RECORD, None)
        known = known_red.join(records)
        for report, seen in known.items():
            now_and_then = [n for n in seen["failed"] if any(report in r and n not in r[report]["failed"] for r in records)]
            if now_and_then:
                self.notes.append("fails now and then, and is accepted like the others: %s" % "; ".join(sorted(now_and_then)[:5]))
        write(self.known, json.dumps(known, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
        return not self.why

    def after(self, command):
        """The command, in the same shell as the preparation: what that one exports, this one sees. It says when that one is done."""
        self.ready = os.path.join(self.work, "ready")
        if os.path.exists(self.ready):
            os.remove(self.ready)
        # Not "&&": bash would then ignore a "set -e" of the preparation, and go on after an install that failed.
        return "{ %s\n}\nnp=$?; [ $np = 0 ] || exit $np; : > %s\n{ %s\n}" % (self.prepare, shlex.quote(self.ready), command)

    def failed(self, code):
        """The checks said no. A setup that failed, a crash, a missing tool or a timeout says nothing."""
        return 0 < code < 124 and os.path.exists(self.ready)

    def reviewer(self):
        command = self.settings["AUTOTEAM_VALIDATOR_CMD"] or "codex exec -s read-only"
        code, said = self.run("reviewer", command + " " + shlex.quote("Do not run anything. End with exactly one line: 'VERDICT: PASS'."),
                              self.repo, 300, "diff --git a/x b/x\n+ok\n", apart=True)
        lines = [line.strip(" \t\r\f\v") for line in said.split("\n") if line.strip(" \t")]   # as codex_review.sh reads it: the last line, of its answer only
        if code or not lines or lines[-1] != "VERDICT: PASS":
            self.why.append("the external reviewer does not answer from cron (reviewer.log)")

    def baselines(self):
        """The same commit, several times. -> True if the checks pass each time."""
        seen = []
        for n in range(1, self.times + 1):
            code, said = self.run("base-%d" % n, self.after(self.validate), self.tree("base%d" % n))
            seen.append((code, failures(said)))
            if n == 1:
                print("about %d minutes more" % max(1, round((self.runs[-1]["seconds"] * (self.times + 2) + 60) / 60)), flush=True)
            if code in (LATE, 126, 127):
                break
        codes = {code for code, _ in seen}
        if LATE in codes:
            self.why.append("the checks do not finish in %d seconds" % self.limit)
        elif codes & {126, 127}:
            self.why.append("a command of the checks does not exist where the gate runs (base-1.log)")
        elif len(codes) > 1 or codes != {0} and any(names != seen[0][1] for _, names in seen):
            changed = set().union(*(names for _, names in seen)) - set.intersection(*(names for _, names in seen))
            self.why.append("the same commit does not give the same answer twice: %s" % ("; ".join(sorted(changed)[:5]) or "see the logs"))
        elif codes != {0}:
            self.why.append("the checks fail on %s as it is: %s" % (self.base, "; ".join(sorted(seen[0][1])[:5]) or "see base-1.log"))
        for name, command in self.others() if codes == {0} else ():
            if command.strip() in ("true", ":", "exit 0") or re.fullmatch(r"echo [^;&|\n]*", command.strip()):
                self.why.append("the %s checks check nothing: %s" % (name, command))
            elif self.run("base-" + name, self.after(command), self.tree("base-" + name))[0]:
                self.why.append("the %s checks fail on %s as it is (base-%s.log)" % (name, self.base, name))
        if self.settings["AUTOTEAM_NIGHTLY_CMD"]:
            self.notes.append("the command of the night was not tried here: its first run says whether it passes")
        return codes == {0}

    def others(self):
        """What the gate runs instead for a risky or a light change, when it is something else."""
        for name in ("full", "light"):
            command = self.settings["AUTOTEAM_VALIDATE_%s_CMD" % name.upper()]
            if command and command != self.validate:
                yield name, command

    def probing(self):
        """Which breaks are noticed by the test that should notice them. All in one copy and one shell, prepared once."""
        tree, results = self.tree("probes"), []
        quote, work = shlex.quote, self.work
        # Written by this script, not by the shell: the setup or a test may have moved, or put a link where the file was.
        put = "%s %s --put" % (quote(sys.executable), quote(os.path.abspath(__file__)))
        script = ["set +eu; trap - ERR"]
        for n, probe in enumerate(self.probes, 1):
            path = os.path.join(tree, probe["file"])
            right = raw(path) if inside(tree, path) else ""
            results.append(dict(probe, noticed=False))
            if right.count(probe["find"]) != 1:
                results[-1]["why"] = "its text is not in %s, or more than once" % self.base
                continue
            write(os.path.join(work, "%d.right" % n), right)
            write(os.path.join(work, "%d.wrong" % n), right.replace(probe["find"], probe["replace"]))
            out = quote(os.path.join(work, "%d." % n))
            one = "( cd %s && exec timeout -k 5 %d bash -c %s ) </dev/null > %s%%s.out 2>&1; echo $? > %s%%s; cat %s%%s.out" % (quote(tree), min(self.limit, 600), quote(probe["cmd"]).replace("%", "%%"), out, out, out)
            swap = lambda which: "%s %s %s %s" % (put, quote(os.path.join(work, "%d.%s" % (n, which))), quote(tree), quote(probe["file"]))
            script += ["echo '== %d, as it is'" % n, one % (("ok",) * 3), "%s && {" % swap("wrong"), "echo '== %d, broken'" % n, one % (("broken",) * 3), "}", swap("right")]
        code = self.run("probes", self.after("\n".join(script)), tree)[0] if len(script) > 1 else 0
        if code == LATE:
            self.why.append("the broken lines were not all tried: it took more than %d seconds (probes.log)" % self.limit)
        elif code:
            self.why.append("the broken lines could not be tried: the setup fails, or the tests break the copy (probes.log)")
        for n, result in enumerate(results, 1):
            if "why" in result:
                continue
            codes = []
            for which in ("ok", "broken"):
                path = os.path.join(work, "%d.%s" % (n, which))
                codes.append(int(install.read(path).strip() or -1) if os.path.exists(path) else None)
            result["noticed"] = codes[0] == 0 and codes[1] is not None and 0 < codes[1] < 124
            said = lambda which: raw(os.path.join(work, "%d.%s.out" % (n, which))) if os.path.exists(os.path.join(work, "%d.%s.out" % (n, which))) else ""
            if result["noticed"] and set(DEAD.findall(said("broken"))) - set(DEAD.findall(said("ok"))):
                result.update(noticed=False, why="the broken line does not compile, so no test looked at what it does: choose another break")
                continue
            result["why"] = "" if result["noticed"] else "its test was not tried" if None in codes else "its test does not pass before the break" if codes[0] \
                else "the test still passes when the line is broken" if codes[1] == 0 else "the test crashes, does not finish or does not start"
        for result in results:
            if not result["noticed"]:
                self.notes.append("not covered: %s, %s" % (result["file"], result["why"]))
        if not any(r["noticed"] for r in results):
            self.why.append("no test was shown to notice a break" if results else "no line was named to break: nothing shows that the tests see anything")
        return results

    def earlier(self, probe):
        """The break is in the first commit, the last one is harmless: the checks must fail. A check that reads only the last
        commit passes. Then a third commit repairs it, and they must pass: so it was the break, not the copy or the setup."""
        def branch(name, repaired):
            tree = self.tree(name)
            path = os.path.join(tree, probe["file"])
            right = raw(path)
            replace(path, right.replace(probe["find"], probe["replace"]))
            self.commit_in(tree, "a break", probe["file"])
            note = "nightpack-proof-%d.txt" % os.getpid()
            write(os.path.join(tree, note), "harmless\n", "x")
            self.commit_in(tree, "harmless", note)
            if repaired:
                replace(path, right)
                self.commit_in(tree, "repaired", probe["file"])
            return tree
        tree, seen = branch("earlier", False), True
        for name, command in [("", self.validate)] + [("-full", c) for n, c in self.others() if n == "full"]:
            code, _ = self.run("earlier" + name, self.after(command), tree if not name else branch("earlier" + name, False))
            if not self.failed(code):
                seen = False
                self.why.append(("%s is broken in an earlier commit of the branch, its own test sees it, and the checks let it through (earlier%s.log)" if code == 0
                                 else "%s is broken in an earlier commit, and the checks could not say so: they crash, do not finish or are not set up (earlier%s.log)") % (probe["file"], name))
        for name, command in [("", self.validate)] + [("-full", c) for n, c in self.others() if n == "full"]:
            if self.run("repaired" + name, self.after(command), branch("repaired" + name, True))[0]:
                seen = False
                self.why.append("the checks fail on a harmless branch (repaired%s.log)" % name)
        return seen

    def parts(self, probes):
        """For each part: does its own test notice each break named there, and do the whole checks stop each one, and only for that?
        -> what may merge alone later."""
        known = [f for f in self.git("ls-tree", "-r", "--name-only", "-z", self.commit).split("\0") if f and not steps.A_TEST.search(f)]
        parts, found = self.findings.get("parts") or [], []
        mine = lambda part, name: any(fnmatch.fnmatchcase(name, p) for p in part["paths"])
        for n, part in enumerate(parts, 1):
            files = [f for f in known if mine(part, f)]
            here, why = [p for p in probes if p["file"] in files], ""
            blind = [p for p in here if not p["noticed"]]
            # A right given by one part must not cover what another one does not prove.
            shared = [q["name"] for q in parts if q is not part and any(overlap(a, b) for a in part["paths"] for b in q["paths"])]
            if shared:
                why = "it shares files with %s: a file belongs to one part" % ", ".join(shared)
            elif not here:
                why = "no line of it was broken"
            elif blind:
                why = "a break in %s is not noticed: %s" % (blind[0]["file"], blind[0]["why"])
            elif len(files) > 1 and len({p["file"] for p in here}) < 2:
                why = "%d files besides its tests, and a break was tried in one only" % len(files)
            for name, command in [("", self.validate)] + [("-full", c) for k, c in self.others() if k == "full"] if not why else ():
                for i, probe in enumerate(here, 1):
                    run = "part-%d-%d%s" % (n, i, name)
                    tree = self.tree(run)
                    path = os.path.join(tree, probe["file"])
                    right = raw(path)
                    replace(path, right.replace(probe["find"], probe["replace"]))
                    self.commit_in(tree, "a break", probe["file"])
                    code, _ = self.run(run, self.after(command), tree)
                    if not self.failed(code):
                        why = "%s is broken, its own test sees it, and the checks %s (%s.log)" % (probe["file"], "let it through" if code == 0 else "could not say so", run)
                    shutil.rmtree(tree)   # there may be many
                    if why:
                        break
                    # Red, but because of the break? Repaired, it must be green: a database that is down stops both.
                    tree = self.tree(run + "-repaired")
                    path = os.path.join(tree, probe["file"])
                    replace(path, right.replace(probe["find"], probe["replace"]))
                    self.commit_in(tree, "a break", probe["file"])
                    replace(path, right)
                    self.commit_in(tree, "repaired", probe["file"])
                    code, _ = self.run(run + "-repaired", self.after(command), tree)
                    shutil.rmtree(tree)
                    if code:
                        why = "the checks fail there with the break and without it (%s-repaired.log)" % run
                        break
                if why:
                    break
            found.append({"name": part["name"], "paths": part["paths"], "files": len(files), "proven": not why, "why": why})
            self.notes.append("%s, %d files: %s" % (part["name"], len(files), why or "proven, the checks stop a break there"))
        return found

    def commit_in(self, tree, message, path):
        me = ("-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null")
        self.git("add", "-f", "--", path, tree=tree)
        out = subprocess.run(["git", "-C", tree, *me, "commit", "-qm", message], capture_output=True, text=True)
        if out.returncode:
            raise steps.Refused("git commit: %s" % out.stderr.strip())

    def prove_tests(self):
        self.commit, self.base, probes = self.build["commit"], "the branch of the tests", []
        self.work = tempfile.mkdtemp(prefix="nightpack-proof-")
        try:
            if self.baselines():
                probes = self.probing()
                self.why += ["%s: %s" % (p["file"], p["why"]) for p in probes if not p["noticed"]]
        finally:
            for path in self.trees + [self.work]:
                shutil.rmtree(path, ignore_errors=True)
        proof = {"made_by": "prove.py", "at": time.time_ns(), "verdict": "not proven" if self.why else "proven", "why": self.why, "commit": self.commit,
                 "build": steps.sha(os.path.join(self.dir, "build.json")), "probes": probes, "runs": self.runs}
        with open(os.path.join(self.dir, "verify.json"), "w", encoding="utf-8") as fh:
            json.dump(proof, fh, indent=1)
        print("\n" + "\n- ".join([proof["verdict"]] + self.why))
        return 1 if self.why else 0

    def prove(self):
        self.git("fetch", "-q", "origin", self.findings["repo"]["default_branch"])
        self.commit = self.git("rev-parse", self.base)
        probes, earlier, parts = [], None, []
        self.work = tempfile.mkdtemp(prefix="nightpack-proof-")
        try:
            if not self.validate.strip():
                self.why.append("there is no command to check a change with")
            else:
                self.reviewer()
                wrapped = any(self.wraps(c) for c in [self.validate] + [c for _, c in self.others()])
                if not wrapped and os.path.exists(self.known):
                    os.remove(self.known)   # of an earlier try
                if (self.again or not wrapped or self.record()) and self.baselines():
                    probes = self.probing()
                    noticed = [p for p in probes if p["noticed"]]
                    if noticed:
                        for n, probe in enumerate(noticed, 1):   # a part that the checks do not test says nothing about the others
                            before, runs, trees = len(self.why), len(self.runs), len(self.trees)
                            earlier = self.earlier(probe)
                            if earlier or n == len(noticed):
                                break
                            self.notes += self.why[before:]
                            del self.why[before:]
                            for path in self.trees[trees:]:
                                shutil.rmtree(path)
                            for run in self.runs[runs:]:
                                log = os.path.join(self.dir, run["log"])
                                os.replace(log, log[:-4] + "-try%d.log" % n)
                                run.update(name="%s-try%d" % (run["name"], n), log=run["log"][:-4] + "-try%d.log" % n)
                        if self.times > 2 and not self.why:
                            parts = self.parts(probes)
        finally:
            for path in self.trees + [self.work]:   # only folders it made itself
                shutil.rmtree(path, ignore_errors=True)
        slowest = max([r["seconds"] for r in self.runs if r["name"].startswith("base-")] or [0])
        if slowest * 3 > self.limit:
            self.notes.append("the checks take %ds: gate_timeout_seconds should be at least %d" % (slowest, slowest * 3))
        if os.path.exists(self.known):
            known = json.loads(raw(self.known))
            count = sum(len(seen["failed"]) for seen in known.values())
            self.notes.append("%d tests already fail, and would be accepted: known-red.json" % count)
        proof = {"made_by": "prove.py", "at": time.time_ns(), "verdict": "not proven" if self.why else "proven", "why": self.why, "notes": self.notes, "commit": self.commit, "base": self.base, "settings": self.settings,
                 "findings": steps.sha(os.path.join(self.dir, "findings.json")), "tests": steps.sha(os.path.join(self.dir, "survey-tests.json")),
                 "known_red": {"sha": steps.sha(self.known), "count": count} if os.path.exists(self.known) else None, "slowest": slowest, "probes": probes, "earlier": earlier, "parts": parts, "runs": self.runs}
        with open(os.path.join(self.dir, "again.json" if self.again else "proof.json"), "w", encoding="utf-8") as fh:
            json.dump(proof, fh, indent=1)
        print("\n" + proof["verdict"])
        for line in self.why + self.notes:
            print("- " + line)
        return 1 if self.why else 0


def main(args):
    if len(args) == 4 and args[0] == "--put":
        path = os.path.join(args[2], args[3])
        if not inside(args[2], path):
            print("%s is not a file of this copy any more: left alone" % path)
            return 1
        replace(path, raw(args[1]))
        return 0
    times, again, tests = 2, args[1:] == ["--again"], args[1:] == ["--tests"]
    if len(args) == 3 and args[1] == "--times" and args[2].isdigit() and 2 <= int(args[2]) <= 9:
        times = int(args[2])
    elif len(args) != 1 and not again and not tests:
        print(__doc__, file=sys.stderr)
        return 2
    top = subprocess.run(["git", "-C", args[0], "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode:
        print("not a git repository: %s" % args[0], file=sys.stderr)
        return 2
    try:
        if again:   # as thorough as the first time
            first = json.loads(raw(os.path.join(steps.Setup(top.stdout.strip()).dir, "proof.json")))
            times = max(2, sum(re.fullmatch(r"base-\d+", r["name"]) is not None for r in first["runs"]))
        prover = Prover(top.stdout.strip(), times, again, tests)
        return prover.prove_tests() if tests else prover.prove()
    except (steps.Refused, OSError, ValueError, KeyError) as problem:
        print("COULD NOT TRY: %s" % problem, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
