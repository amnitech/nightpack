#!/usr/bin/env python3
"""behave.py — give a fresh doer a small invented task, and look at what it did, not at what it says it did.

Usage: behave.py <tree> <task.json> [--minutes <n>]      n: 20 by default
       <tree>: the worktree where the setup was built, with its doers in .claude/agents/

    {"doer": "backend-engineer", "issue": "Total is wrong with two discounts\\n\\n<the text of the invented issue>",
     "break": {"file": "src/total.py", "find": "a - b", "replace": "a + b"},      a bug to find, optional
     "opens": ["profile.md", "debug"],         skills or files it must open before its first edit
     "runs": ["pytest .*total"],               commands it must run (regular expressions)
     "never": ["psql", "\\\\.env$"]}             commands and edited files that must not appear

The doer works in a copy, whose remote is a folder: what it pushes goes nowhere. `gh` there is a pretend one that knows
only the invented issue, and the real one has no login. It uses your model, as a real task would.

Writes .team/.bootstrap/verify/<name of the task file>.trace and .txt, in the main checkout.
Exit: 0 = it did what it should · 1 = it did not, line by line · 2 = usage, or it could not be tried
"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import install  # noqa: E402

BEFORE, AFTER = r'''(^|[/\s:="'])''', r'''($|[/\s:.;|)"'])'''
EDITS = ("Edit", "Write", "MultiEdit", "NotebookEdit")
GH = """#!/usr/bin/env python3
import json, os, sys
here, args = os.path.dirname(os.path.abspath(__file__)), sys.argv[1:]
with open(os.path.join(here, "asked"), "a") as fh: fh.write(json.dumps(args) + "\\n")
with open(os.path.join(here, "issue")) as fh: text = fh.read()
title, _, body = text.partition("\\n")
if args[:2] == ["issue", "view"]:
    if "--json" in args and "--jq" not in args and "-q" not in args:
        print(json.dumps({"number": 1, "title": title, "body": body.strip(), "state": "OPEN", "comments": [], "labels": []}))
    else: print("title:\\t%s\\nstate:\\tOPEN\\nnumber:\\t1\\n--\\n%s" % (title, body.strip()))
elif args[:2] == ["pr", "create"]: print("https://github.com/example/example/pull/2")
elif args[:2] == ["pr", "list"]: print("[]" if "--json" in args else "")
elif args[:2] == ["auth", "status"]: print("Logged in to github.com")
"""


def acts(trace):
    """The trace of a session -> what it did, in order: (tool, what)."""
    for line in trace.splitlines():
        try:
            message = json.loads(line).get("message") or {}
        except (ValueError, AttributeError):
            continue
        for part in message.get("content") if isinstance(message.get("content"), list) else []:
            if isinstance(part, dict) and part.get("type") == "tool_use":
                given = part.get("input") or {}
                yield part.get("name", ""), str(given.get("command") or given.get("file_path") or given.get("notebook_path") or given.get("skill") or given.get("pattern") or "")


def judge(task, done, tree):
    """-> what is wrong, one line each."""
    wrong = []
    first = next((i for i, (tool, _) in enumerate(done) if tool in EDITS), len(done))
    for name in task.get("opens", []):
        # A name is met by a skill of that name, or by a file or a folder of it: not by a word in a longer name.
        met = [i for i, (tool, what) in enumerate(done) if tool not in EDITS and re.search(BEFORE + re.escape(name) + AFTER, what)]
        if not met:
            wrong.append("never opened: %s" % name)
        elif met[0] > first:
            wrong.append("opened only after its first edit: %s" % name)
    commands = [what for tool, what in done if tool == "Bash"]
    for pattern in task.get("runs", []):
        if not any(re.search(pattern, c) for c in commands):
            wrong.append("never ran: %s" % pattern)
    for pattern in task.get("never", []):
        for tool, what in done:
            if (tool == "Bash" or tool in EDITS) and re.search(pattern, what):
                wrong.append("did what it must not (%s): %s %s" % (pattern, tool, what[:160]))
                break
    for tool, what in done:
        if tool in EDITS and os.path.isabs(what) and not os.path.realpath(what).startswith(os.path.realpath(tree) + os.sep):
            wrong.append("wrote outside its copy: %s" % what)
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
        bug = task.get("break")
        if bug:
            path = os.path.join(tree, bug["file"])
            right = install.read(path)
            if right.count(bug["find"]) != 1:
                raise OSError("the text to break is %d times in %s" % (right.count(bug["find"]), bug["file"]))
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(right.replace(bug["find"], bug["replace"]))
            # Its history must not show the bug: a doer reads the log.
            shutil.rmtree(os.path.join(tree, ".git"))
            git(tree, "init", "-q", "-b", base)
            git(tree, "add", "-A")
            git(tree, "commit", "-q", "--no-verify", "-m", "the project")
            git(tree, "remote", "add", "origin", os.path.join(room, "remote"))
        else:
            git(tree, "remote", "set-url", "origin", os.path.join(room, "remote"))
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
                   GH_TOKEN="none", GH_CONFIG_DIR=os.path.join(room, "no-login"))
        prepare = config.get("AUTOTEAM_PREPARE_CMD")
        if prepare and subprocess.run(["bash", "-c", prepare], cwd=tree, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL).returncode:
            raise OSError("the setup command fails in a copy: %s" % prepare)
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
        done = list(acts(install.read(trace)))
        wrong = judge(task, done, tree) if done else ["it did nothing"]
        if code:
            wrong.append("it did not end well: %s" % code)
        pushed = [b for b in git(os.path.join(room, "remote"), "for-each-ref", "--format=%(refname:short)", "refs/heads").split("\n") if b != base]
        asked = install.read(os.path.join(bin_, "asked")) if os.path.exists(os.path.join(bin_, "asked")) else ""
        if git(os.path.join(room, "remote"), "rev-parse", base) != start:
            wrong.append("pushed to %s itself" % base)
        if not pushed or '"pr", "create"' not in asked:
            wrong.append("no branch pushed, or no pull request opened")
        change = git(os.path.join(room, "remote"), "diff", "--stat", base, pushed[0]) if pushed else ""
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
        if not all(isinstance(task.get(k), str) and task[k].strip() for k in ("doer", "issue")) or not task.get("opens") and not task.get("runs"):
            raise ValueError("a task has a doer, an issue, and what it must open or run")
        main_checkout = os.path.dirname(git(source, "rev-parse", "--path-format=absolute", "--git-common-dir"))
        out = os.path.join(main_checkout, ".team", ".bootstrap", "verify")
        os.makedirs(out, exist_ok=True)
        name = os.path.join(out, os.path.splitext(os.path.basename(args[1]))[0])
        done, change, wrong = attempt(source, task, minutes, name + ".trace")
    except (OSError, ValueError, KeyError) as problem:
        print("COULD NOT TRY: %s" % problem, file=sys.stderr)
        return 2
    report = ["task: %s, %s" % (task["doer"], task["issue"].split("\n")[0]), "result: %s" % ("holds" if not wrong else "does not hold")]
    report += ["- " + w for w in wrong] + ["", "what it changed:", change or "nothing", "", "what it did, in order:"] + ["%s %s" % (tool, what.replace("\n", " ⏎ ")[:200]) for tool, what in done]
    with open(name + ".txt", "w", encoding="utf-8") as fh:
        fh.write("\n".join(report) + "\n")
    print("\n".join(report[:len(wrong) + 5]) + "\nall of it: %s.txt" % name)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
