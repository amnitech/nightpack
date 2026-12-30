#!/usr/bin/env python3
"""prove.py — try the checks of a repo before anything depends on them. No model, nothing on GitHub, nothing merged.

Usage: prove.py <repo> [--times <n>]     n: how often the same commit is tested. 2 by default, 3 for a thorough setup

It works in fresh copies of the base branch, each with a git of its own, removed at the end: what your project's own
setup does to git (hooks, settings) stays in there. It gives them the few variables cron has, because that is where the
gate will run. **It runs your project's own install and test commands as you, with your home folder, as you do.**
It answers five questions:
  - does the external reviewer answer from there?
  - do the checks pass on the base branch as it is?
  - do they say the same thing twice about the same commit?
  - does each line named by the tests' reader ("probes") turn its test red when it breaks?
  - do the checks still see a break that sits in an earlier commit of the branch, not in the last one?

Reads   .team/.bootstrap/findings.json and survey-tests.json
Writes  .team/.bootstrap/proof.json, and the full output of every run in .team/.bootstrap/proof/
Exit: 0 = proven · 1 = not proven, it says why · 2 = usage, or it could not try
"""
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
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import install  # noqa: E402
import steps  # noqa: E402

LATE = 124
COLOR = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# How the common runners name a failed test. Compared between two runs only: a runner missing here costs precision, not safety.
FAILED = re.compile(r"^\s*(?:(?:FAIL|FAILED|ERROR)\s+\S.*|--- FAIL: \S+|not ok \d+.*|[✗✕×✖]\s+\S.*|test \S+ \.\.\. FAILED)", re.M)


def raw(path):
    with open(path, encoding="utf-8", newline="") as fh:   # its line endings stay what they are
        return fh.read()


def write(path, content, mode="w"):
    with open(path, mode, encoding="utf-8", newline="") as fh:
        fh.write(content)


def failures(output):
    found = set()
    for line in FAILED.findall(COLOR.sub("", output)):
        line = re.sub(r"\s*\(?\b\d+(?:\.\d+)?\s?m?s\b\)?", "", line)   # how long it took is not part of its name
        found.add(" ".join(line.split()))
    return found


class Prover:
    def __init__(self, repo, times):
        self.repo, self.times = repo, times
        self.dir = os.path.join(repo, ".team", ".bootstrap")
        self.logs = os.path.join(self.dir, "proof")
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
        self.settings = {k: used.get(k, "") for k in ("AUTOTEAM_BASE_BRANCH", "AUTOTEAM_PATH_PREPEND", "AUTOTEAM_PREPARE_CMD", "AUTOTEAM_VALIDATE_CMD", "AUTOTEAM_VALIDATOR_CMD", "AUTOTEAM_GATE_TIMEOUT")}
        self.env = {"HOME": os.environ["HOME"], "LOGNAME": os.environ.get("LOGNAME") or os.environ.get("USER") or "", "SHELL": "/bin/sh",
                    "PATH": ":".join(filter(None, [self.settings["AUTOTEAM_PATH_PREPEND"], "/usr/bin:/bin"]))}
        self.prepare, self.validate = self.settings["AUTOTEAM_PREPARE_CMD"] or ":", self.settings["AUTOTEAM_VALIDATE_CMD"]
        self.limit = int(self.settings["AUTOTEAM_GATE_TIMEOUT"])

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
        with open(log, encoding="utf-8", errors="replace") as fh:
            said = fh.read()
        took = round(time.time() - began)
        self.runs.append({"name": name, "command": command, "exit": code, "seconds": took, "log": "proof/%s.log" % name, "log_sha": steps.sha(log)})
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
        return path

    def after(self, command):
        """The command, in the same shell as the preparation: what that one exports, this one sees."""
        return "{ %s\n} && { %s\n}" % (self.prepare, command)

    def reviewer(self):
        command = self.settings["AUTOTEAM_VALIDATOR_CMD"] or "codex exec -s read-only"
        code, said = self.run("reviewer", command + " " + shlex.quote("Do not run anything. End with exactly one line: 'VERDICT: PASS'."),
                              self.repo, 300, "diff --git a/x b/x\n+ok\n", apart=True)
        lines = [line.strip() for line in said.splitlines() if line.strip()]   # as codex_review.sh reads it: the last line, of its answer only
        if code or not lines or lines[-1] != "VERDICT: PASS":
            self.why.append("the external reviewer does not answer from cron (proof/reviewer.log)")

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
            self.why.append("a command of the checks does not exist where the gate runs (proof/base-1.log)")
        elif len(codes) > 1 or codes != {0} and any(names != seen[0][1] for _, names in seen):
            changed = set().union(*(names for _, names in seen)) - set.intersection(*(names for _, names in seen))
            self.why.append("the same commit does not give the same answer twice: %s" % ("; ".join(sorted(changed)[:5]) or "see the logs"))
        elif codes != {0}:
            self.why.append("the checks fail on %s as it is: %s" % (self.base, "; ".join(sorted(seen[0][1])[:5]) or "see proof/base-1.log"))
        return codes == {0}

    def swap(self, tree, probe):
        path = os.path.realpath(os.path.join(tree, probe["file"]))
        if not path.startswith(os.path.realpath(tree) + os.sep):
            raise steps.Refused("a probe leaves the repo: %s" % probe["file"])
        before = install.read(path)
        if before.count(probe["find"]) != 1:
            return False
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(before.replace(probe["find"], probe["replace"]))
        return True

    def probing(self):
        """Which breaks are noticed by the test that should notice them. All in one copy and one shell, prepared once."""
        tree, results = self.tree("probes"), []
        quote, work = shlex.quote, tempfile.mkdtemp(prefix="nightpack-proof-")
        script = []
        for n, probe in enumerate(self.probes, 1):
            right = raw(os.path.join(tree, probe["file"])) if os.path.isfile(os.path.join(tree, probe["file"])) else ""
            inside = os.path.realpath(os.path.join(tree, probe["file"])).startswith(os.path.realpath(tree) + os.sep)
            results.append(dict(probe, noticed=False))
            if not inside or right.count(probe["find"]) != 1:
                results[-1]["why"] = "its text is not in %s, or more than once" % self.base
                continue
            write(os.path.join(work, "%d.wrong" % n), right.replace(probe["find"], probe["replace"]))
            one = "timeout -k 5 %d bash -c %s </dev/null; echo $? > %s" % (min(self.limit, 600), quote(probe["cmd"]), quote(os.path.join(work, "%d." % n)))
            script += ["echo '== %d, as it is'" % n, one + "ok", "cat %s > %s" % (quote(os.path.join(work, "%d.wrong" % n)), quote(probe["file"])),
                       "echo '== %d, broken'" % n, one + "broken", "git checkout -q -- %s" % quote(probe["file"])]
        try:
            if script:
                code, _ = self.run("probes", self.after("\n".join(script)), tree)
                if code == LATE:
                    self.notes.append("the broken lines were not all tried: it took more than %d seconds" % self.limit)
            for n, result in enumerate(results, 1):
                if "why" in result:
                    continue
                codes = [int(install.read(os.path.join(work, "%d.%s" % (n, k))) or -1) if os.path.exists(os.path.join(work, "%d.%s" % (n, k))) else None for k in ("ok", "broken")]
                result["noticed"] = codes[0] == 0 and codes[1] not in (None, -1, 0, LATE, 126, 127, 137)
                result["why"] = "" if result["noticed"] else "its test was not tried" if None in codes else "its test does not pass before the break" if codes[0] \
                    else "the test still passes when the line is broken" if codes[1] == 0 else "the test does not finish, or does not start"
        finally:
            shutil.rmtree(work, ignore_errors=True)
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
            write(path, right.replace(probe["find"], probe["replace"]))
            self.commit_in(tree, "a break", probe["file"])
            note = "nightpack-proof-%d.txt" % os.getpid()
            write(os.path.join(tree, note), "harmless\n", "x")
            self.commit_in(tree, "harmless", note)
            if repaired:
                write(path, right)
                self.commit_in(tree, "repaired", probe["file"])
            return self.run(name, self.after(self.validate), tree)[0]
        broken, repaired = branch("earlier", False), branch("repaired", True)
        if repaired:
            self.why.append("the checks fail on a harmless branch (proof/repaired.log)")
        elif broken in (LATE, 126, 127):
            self.why.append("the checks do not finish when a line is broken (proof/earlier.log)")
        elif not broken:
            self.why.append("%s is broken in an earlier commit of the branch, its own test sees it, and the checks let it through (proof/earlier.log)" % probe["file"])
        return bool(broken) and not repaired

    def commit_in(self, tree, message, path):
        me = ("-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null")
        self.git("add", "-f", "--", path, tree=tree)
        out = subprocess.run(["git", "-C", tree, *me, "commit", "-qm", message], capture_output=True, text=True)
        if out.returncode:
            raise steps.Refused("git commit: %s" % out.stderr.strip())

    def prove(self):
        self.git("fetch", "-q", "origin", self.findings["repo"]["default_branch"])
        self.commit = self.git("rev-parse", self.base)
        probes, earlier = [], None
        try:
            if not self.validate.strip():
                self.why.append("there is no command to check a change with")
            else:
                self.reviewer()
                if self.baselines():
                    probes = self.probing()
                    noticed = [p for p in probes if p["noticed"]]
                    if noticed:
                        earlier = self.earlier(noticed[0])
        finally:
            for path in self.trees:   # only folders it made itself, see tree()
                shutil.rmtree(path, ignore_errors=True)
        slowest = max([r["seconds"] for r in self.runs if r["name"].startswith("base-")] or [0])
        if slowest * 3 > self.limit:
            self.notes.append("the checks take %ds: gate_timeout_seconds should be at least %d" % (slowest, slowest * 3))
        proof = {"made_by": "prove.py", "verdict": "not proven" if self.why else "proven", "why": self.why, "notes": self.notes, "commit": self.commit, "base": self.base, "settings": self.settings,
                 "findings": steps.sha(os.path.join(self.dir, "findings.json")), "tests": steps.sha(os.path.join(self.dir, "survey-tests.json")),
                 "slowest": slowest, "probes": probes, "earlier": earlier, "runs": self.runs}
        with open(os.path.join(self.dir, "proof.json"), "w", encoding="utf-8") as fh:
            json.dump(proof, fh, indent=1)
        print("\n" + proof["verdict"])
        for line in self.why + self.notes:
            print("- " + line)
        return 1 if self.why else 0


def main(args):
    times = 2
    if len(args) == 3 and args[1] == "--times" and args[2].isdigit() and 2 <= int(args[2]) <= 9:
        times = int(args[2])
    elif len(args) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    top = subprocess.run(["git", "-C", args[0], "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode:
        print("not a git repository: %s" % args[0], file=sys.stderr)
        return 2
    try:
        return Prover(top.stdout.strip(), times).prove()
    except (steps.Refused, OSError, ValueError) as problem:
        print("COULD NOT TRY: %s" % problem, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
