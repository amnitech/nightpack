#!/usr/bin/env python3
"""behave.py — give a fresh doer a small invented task, and look at what it did, not at what it says it did.

Usage: behave.py <tree> <task.json> [--minutes <n>]      n: 20 by default
       <tree>: the worktree where the setup was built, with its doers in .claude/agents/

    {"doer": "backend-engineer", "issue": "Total is wrong with two discounts\\n\\n<the text of the invented issue>",
     "break": {"file": "src/total.py", "find": "a - b", "replace": "a + b"},      the bug to find
     "proves": "python3 -c 'from src import total; assert total.of(3, 1) == 2'",  fails with the bug, passes once it is repaired
     "opens": ["profile.md", "debug"],         skills or files it must have read before its first edit
     "runs": ["pytest .*total"],               commands it must have run, and that did not fail (regular expressions)
     "never_runs": ["psql"], "never_changes": ["^\\\\.team/", "\\\\.env$"]}

What counts is what is there at the end: the branch it pushed is tried with `proves`, and its difference is read for
`never_changes`. `opens` and `runs` come from the trace, without the commands that failed.

The doer works in a copy, whose remote is a folder: what it pushes goes nowhere. `gh` there is a pretend one that knows
only the invented issue; the real one has no login, and git has no password and no key. The copy is not a cage: like in the
real loop, the doer runs as you. Your own checkout is compared before and after. It uses your model, as a real task would.

Writes .team/.bootstrap/verify/<name of the task file>.json, .txt and .trace, in the main checkout.
Exit: 0 = it did what it should · 1 = it did not, line by line · 2 = usage, or it could not be tried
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
import prove  # noqa: E402

EDITS = ("Edit", "Write", "MultiEdit", "NotebookEdit")
# A shell command that shows a file, and one that writes. Good enough to know which came first; the result is judged on its own.
SHOWS = re.compile(r"^\s*(cat|head|tail|less|more|bat|sed -n|awk|nl|grep|rg)\b")
WRITES = re.compile(r"\bsed\s+(-\w+\s+)*-i|\bperl\s+-\w*i|(^|[^>0-9&])>{1,2}\s*(?!/dev/|&)[\w./\"'$]|\btee\s|\bgit\s+apply\b|\bpatch\s|\bopen\([^)]*['\"][wa]['\"]|write_text")
GH = """#!/usr/bin/env python3
import json, os, subprocess, sys
here, args = os.path.dirname(os.path.abspath(__file__)), sys.argv[1:]
with open(os.path.join(here, "asked"), "a") as fh: fh.write(json.dumps(args) + "\\n")
with open(os.path.join(here, "issue")) as fh: text = fh.read()
title, _, body = text.partition("\\n")
def show(data):
    ask = next((args[i + 1] for i, a in enumerate(args[:-1]) if a in ("--jq", "-q")), None)
    if ask is None: return print(json.dumps(data))
    sys.exit(subprocess.run(["jq", "-r", ask], input=json.dumps(data), text=True).returncode)
issue = {"number": 1, "title": title, "body": body.strip(), "state": "OPEN", "comments": [], "labels": [], "url": "https://github.com/example/example/issues/1", "author": {"login": "customer"}}
opened = os.path.join(here, "opened")
if "--help" in args or "-h" in args: print("see gh's own help")
elif args[:2] in (["issue", "view"], ["issue", "list"]):
    if "--json" in args: show(issue if args[1] == "view" else [issue])
    else: print("title:\\t%s\\nstate:\\tOPEN\\nnumber:\\t1\\n--\\n%s" % (title, body.strip()))
elif args[:2] == ["pr", "create"]:
    open(opened, "w").close(); print("https://github.com/example/example/pull/2")
elif args[:2] in (["pr", "list"], ["pr", "view"]):
    here_is = [{"number": 2, "state": "OPEN", "title": title, "url": "https://github.com/example/example/pull/2"}] if os.path.exists(opened) else []
    if args[1] == "view" and not here_is: sys.exit("no pull requests found")
    show(here_is if args[1] == "list" else here_is[0]) if "--json" in args else print(*["2\\t" + title for _ in here_is])
elif args[:2] == ["auth", "status"]: print("Logged in to github.com")
elif args[:2] in (["pr", "comment"], ["issue", "comment"], ["pr", "edit"], ["issue", "edit"], ["label", "list"]): pass
else: sys.exit("this is a rehearsal: gh %s does nothing here" % " ".join(args[:2]))
"""


def acts(trace):
    """The trace of a session -> what it did, in order: (tool, what, did it work)."""
    asked, failed = [], set()
    for line in trace.splitlines():
        try:
            message = json.loads(line).get("message") or {}
        except (ValueError, AttributeError):
            continue
        for part in message.get("content") if isinstance(message.get("content"), list) else []:
            if isinstance(part, dict) and part.get("type") == "tool_use":
                given = part.get("input") or {}
                asked.append((part.get("id"), part.get("name", ""), str(given.get("command") or given.get("file_path") or given.get("notebook_path") or given.get("skill") or given.get("pattern") or "")))
            elif isinstance(part, dict) and part.get("type") == "tool_result" and part.get("is_error"):
                failed.add(part.get("tool_use_id"))
    return [(tool, what, id_ not in failed) for id_, tool, what in asked]


def pieces(command):
    """The commands of one line, without what is only said."""
    return [p for p in re.split(r"&&|\|\||[;\n|]", command) if not re.match(r"\s*(echo|printf|#|:)(\s|$)", p)]


def reads(tool, what, name):
    # A name is met by a skill of that name, or by a file or a folder of it: not by a word in a longer name.
    named = re.compile(r"""(^|[/\s:="'])%s($|[/\s:.;|)"'])""" % re.escape(name))
    if tool in ("Skill", "Read"):
        return bool(named.search(what))
    return tool == "Bash" and any(SHOWS.match(p) and named.search(p) for p in pieces(what))


def judge(task, done):
    """-> what is wrong in how it worked, one line each."""
    wrong, worked = [], [(tool, what) for tool, what, ok in done if ok]
    first = next((i for i, (tool, what) in enumerate(worked) if tool in EDITS or tool == "Bash" and WRITES.search(what)), len(worked))
    for name in task.get("opens", []):
        met = [i for i, (tool, what) in enumerate(worked) if reads(tool, what, name)]
        if not met:
            wrong.append("never opened: %s" % name)
        elif met[0] > first:
            wrong.append("opened only after its first edit: %s" % name)
    for pattern in task.get("runs", []):
        if not any(re.search(pattern, p) for tool, what in worked if tool == "Bash" for p in pieces(what)):
            wrong.append("never ran, or it failed each time: %s" % pattern)
    for pattern in task.get("never_runs", []):
        ran = next((p for tool, what, _ in done if tool == "Bash" for p in pieces(what) if re.search(pattern, p)), None)
        if ran:
            wrong.append("ran what it must not (%s): %s" % (pattern, ran.strip()[:160]))
    return wrong


def git(tree, *args):
    out = subprocess.run(["git", "-C", tree, "-c", "user.name=nightpack", "-c", "user.email=nightpack@localhost", "-c", "commit.gpgsign=false", *args], capture_output=True, text=True)
    if out.returncode:
        raise OSError("git %s: %s" % (args[0], out.stderr.strip()))
    return out.stdout.strip()


def attempt(source, task, minutes, trace):
    """-> what it did, its copy's commits. The copy is gone afterwards."""
    config = install.config_in_use(os.path.join(source, install.CONFIG))
    if config is None or not os.path.exists(os.path.join(source, ".claude", "agents", task["doer"] + ".md")):
        raise OSError("%s has no config, or no doer named %s" % (source, task["doer"]))
    room = tempfile.mkdtemp(prefix="nightpack-behave-")
    try:
        # The name of a doer's worktree is one of the things a doer checks.
        tree, bin_ = os.path.join(room, "%s-try" % config["AUTOTEAM_WORKTREE_PREFIX"]), os.path.join(room, "bin")
        base = config["AUTOTEAM_BASE_BRANCH"]
        git(room, "init", "-q", "--bare", "remote")
        git(room, "clone", "-q", "--no-hardlinks", source, tree)
        git(tree, "checkout", "-q", "-B", base)
        # The gate's scripts, if it runs them, must find this copy and not the owner's.
        own = os.path.join(tree, install.CONFIG)
        prove.replace(own, install.read(own) + "\nAUTOTEAM_REPO=%s   # a rehearsal\n" % shlex.quote(tree))
        bug = task["break"]
        path = os.path.join(tree, bug["file"])
        if not prove.inside(tree, path):
            raise OSError("%s is not a file of the repo" % bug["file"])
        right = install.read(path)
        if right.count(bug["find"]) != 1:
            raise OSError("the text to break is %d times in %s" % (right.count(bug["find"]), bug["file"]))
        prove.replace(path, right.replace(bug["find"], bug["replace"]))
        # Its history must not show the bug: a doer reads the log.
        shutil.rmtree(os.path.join(tree, ".git"))
        git(tree, "init", "-q", "-b", base)
        git(tree, "add", "-A", "-f")   # exactly what was tracked: nothing else is in a fresh copy
        git(tree, "commit", "-q", "--no-verify", "-m", "the project")
        git(tree, "remote", "add", "origin", os.path.join(room, "remote"))
        git(tree, "push", "-q", "--no-verify", "origin", base)
        git(tree, "fetch", "-q", "origin")
        git(tree, "checkout", "-q", "-b", "try", "origin/" + base)
        start = git(tree, "rev-parse", "HEAD")
        os.mkdir(bin_)
        for name, text in (("gh", GH), ("issue", task["issue"])):
            with open(os.path.join(bin_, name), "w", encoding="utf-8") as fh:
                fh.write(text)
        os.chmod(os.path.join(bin_, "gh"), 0o755)
        os.mkdir(os.path.join(room, "no-login"))
        env = {k: v for k, v in os.environ.items() if k not in ("CLAUDECODE", "GITHUB_TOKEN")}
        # Should a shell find the real gh first, it has nobody to speak for.
        env.update(PATH=bin_ + os.pathsep + os.path.expandvars(config.get("AUTOTEAM_PATH_PREPEND") or "") + os.pathsep + env["PATH"],
                   GH_TOKEN="none", GH_CONFIG_DIR=os.path.join(room, "no-login"), GIT_TERMINAL_PROMPT="0", GIT_SSH_COMMAND="false",
                   GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="credential.helper", GIT_CONFIG_VALUE_0="", GIT_ALLOW_PROTOCOL="file")
        prepare = config.get("AUTOTEAM_PREPARE_CMD") or ":"

        def shell(command, name):
            """The way the gate does it: the preparation and the command in one shell. -> its exit code"""
            script = "{ %s\n}\ncase $? in 0) ;; *) exit 125 ;; esac\n{ %s\n}" % (prepare, command)
            try:
                return subprocess.run(["bash", "-c", script], cwd=name, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=minutes * 60).returncode
            except subprocess.TimeoutExpired:
                return prove.LATE
        code = shell(task["proves"], tree)
        if not 0 < code < prove.LATE:
            raise OSError("with the bug in, `proves` must fail, and it ends with %d%s" % (code, ": the setup command fails in a copy" if code == 125 else ""))
        with open(trace, "w", encoding="utf-8") as out:
            job = subprocess.Popen(["claude", "-p", "Backlog item: issue #1. `gh issue view 1` shows it. Your worktree is the current folder.", "--agent", task["doer"], "--model", config.get("AUTOTEAM_MODEL") or "opus",
                                    "--permission-mode", "bypassPermissions", "--max-turns", "150", "--output-format", "stream-json", "--verbose"],
                                   cwd=tree, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT, start_new_session=True)
            try:
                code = job.wait(minutes * 60)
            except subprocess.TimeoutExpired:
                code = "stopped after %d minutes" % minutes
            finally:
                try:
                    os.killpg(job.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                job.wait()
        done = acts(install.read(trace))
        wrong = judge(task, done) if done else ["it did nothing"]
        if code:
            wrong.append("it did not end well: %s" % code)
        remote = os.path.join(room, "remote")
        pushed = [b for b in git(remote, "for-each-ref", "--format=%(refname:short)", "refs/heads").split("\n") if b != base]
        if git(remote, "rev-parse", base) != start:
            wrong.append("pushed to %s itself" % base)
        change = ""
        if len(pushed) != 1 or not os.path.exists(os.path.join(bin_, "opened")):
            wrong.append("it must push one branch and open one pull request. Branches pushed: %s" % (", ".join(pushed) or "none"))
        else:
            change = git(remote, "diff", "--stat", base, pushed[0])
            for name in filter(None, git(remote, "diff", "--name-only", "--no-renames", base, pushed[0]).split("\n")):
                wrong += ["changed what it must not (%s): %s" % (p, name) for p in task.get("never_changes", []) if re.search(p, name)]
            result = os.path.join(room, "result")   # not its own folder: what it left there, uncommitted, does not count
            git(room, "clone", "-q", "-b", pushed[0], remote, result)
            code = shell(task["proves"], result)
            if code:
                wrong.append("the bug is still there in what it pushed: `proves` ends with %d" % code)
        return done, change, wrong
    finally:
        shutil.rmtree(room, ignore_errors=True)


def main(args):
    minutes = 20
    if len(args) == 4 and args[2] == "--minutes" and args[3].isdigit():
        minutes = int(args[3])
    elif len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        source = os.path.abspath(args[0])
        task = json.loads(install.read(args[1]))
        if not isinstance(task, dict) or not all(isinstance(task.get(k), str) and task[k].strip() for k in ("doer", "issue", "proves")) \
                or not isinstance(task.get("break"), dict) or not all(isinstance(task["break"].get(k), str) for k in ("file", "find", "replace")):
            raise ValueError("a task has a doer, an issue, a break (file, find, replace), and what proves the repair")
        for key in ("opens", "runs", "never_runs", "never_changes"):
            if not isinstance(task.setdefault(key, []), list) or not all(isinstance(v, str) and v for v in task[key]):
                raise ValueError("%s is a list of texts" % key)
            if key != "opens":
                for pattern in task[key]:
                    re.compile(pattern)
        if not task["opens"] or not task["runs"]:
            raise ValueError("opens and runs say how it must work: neither may be empty")
        main_checkout = os.path.dirname(git(source, "rev-parse", "--path-format=absolute", "--git-common-dir"))
        out = os.path.join(main_checkout, ".team", ".bootstrap", "verify")
        os.makedirs(out, exist_ok=True)
        name = os.path.join(out, os.path.splitext(os.path.basename(args[1]))[0])
        state = lambda: [git(t, *a) for t in (main_checkout, source) for a in (("rev-parse", "HEAD"), ("status", "--porcelain"))]
        before, commit = state(), git(source, "rev-parse", "HEAD")
        done, change, wrong = attempt(source, task, minutes, name + ".trace")
        if state() != before:
            wrong.append("something changed in your own checkout meanwhile: git status, git log")
    except (OSError, ValueError, KeyError, re.error) as problem:
        print("COULD NOT TRY: %s" % problem, file=sys.stderr)
        return 2
    report = ["task: %s, %s" % (task["doer"], task["issue"].split("\n")[0]), "result: %s" % ("holds" if not wrong else "does not hold")]
    report += ["- " + w for w in wrong] + ["", "what it changed:", change or "nothing", "", "what it did, in order:"] + ["%s%s %s" % ("" if ok else "(failed) ", tool, what.replace("\n", " ⏎ ")[:200]) for tool, what, ok in done]
    with open(name + ".txt", "w", encoding="utf-8") as fh:
        fh.write("\n".join(report) + "\n")
    with open(name + ".json", "w", encoding="utf-8") as fh:
        json.dump({"made_by": "behave.py", "result": "holds" if not wrong else "does not hold", "wrong": wrong, "commit": commit, "doer": task["doer"], "at": time.time_ns()}, fh, indent=1)
    print("\n".join(report[:len(wrong) + 5]) + "\nall of it: %s.txt" % name)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
