#!/usr/bin/env python3
"""A `gh` that keeps its pull requests in a JSON file, for the self-tests. No network.

It pipes answers through the real jq, so the --jq filters of the scripts are tested too.
GH_STATE: the JSON file. GH_LOG: every call, one per line. ORIGIN: the bare repo behind it.
"""
import fcntl, json, os, subprocess, sys

STATE, LOG, ORIGIN = os.environ["GH_STATE"], os.environ["GH_LOG"], os.environ["ORIGIN"]
args = sys.argv[1:]
with open(LOG, "a") as fh:
    fh.write(" ".join(args).replace("\n", " ") + "\n")
lock = open(STATE + ".lock", "w"); fcntl.flock(lock, fcntl.LOCK_EX)   # several changes are judged at once
state = json.load(open(STATE))


def opt(name, default=None):
    return args[args.index(name) + 1] if name in args else default


def git(*a):
    return subprocess.run(["git", "-C", ORIGIN, *a], capture_output=True, text=True).stdout.strip()


def landed(n):
    """Like GitHub: a pull request whose head was pushed to the base, inside a merge, is merged."""
    pr = state["prs"][n]
    if pr["state"] != "OPEN" or state.get("blind"): return
    head, base = git("rev-parse", "-q", "--verify", "refs/heads/" + pr["headRefName"]), "refs/heads/" + pr["baseRefName"]
    for line in git("log", "--first-parent", "--format=%H %P", "-200", base).split("\n"):
        if head and line.split()[2:] == [head]:
            pr["headRefOid"], pr["mergeCommit"], pr["state"] = head, {"oid": line.split()[0]}, "MERGED"
            for i in pr.get("closingIssuesReferences", []): state["issues"][str(i["number"])]["state"] = "CLOSED"
            save()


def view(n):
    landed(n)
    pr = dict(state["prs"][n], number=int(n))
    if pr["state"] == "OPEN":
        pr["headRefOid"] = git("rev-parse", "refs/heads/" + pr["headRefName"])
        changed = git("diff", "-z", "--name-only", "refs/heads/%s...refs/heads/%s" % (pr["baseRefName"], pr["headRefName"])).strip("\0").split("\0")
        pr["files"] = [{"path": f} for f in changed[:100]]
        pr["changedFiles"] = len(changed)
    pr.setdefault("title", "change " + n); pr.setdefault("body", ""); pr.setdefault("closingIssuesReferences", [])
    pr.setdefault("isDraft", False); pr.setdefault("isCrossRepository", False); pr.setdefault("mergeCommit", None); pr.setdefault("createdAt", "2099-01-01T00:00:00Z")
    pr["labels"] = [{"name": l} for l in pr["labels"]]
    pr["comments"] = said(pr); pr.setdefault("url", "https://example.org/pull/" + n)
    return pr


def said(it):
    return [c if isinstance(c, dict) else {"body": c, "viewerDidAuthor": True} for c in it.get("comments", [])]


def answer(value):
    if opt("--jq") is None:
        print(json.dumps(value)); return
    r = subprocess.run(["jq", "-r", opt("--jq")], input=json.dumps(value), text=True, capture_output=True)
    sys.stdout.write(r.stdout); sys.stderr.write(r.stderr); sys.exit(r.returncode)


def save():
    json.dump(state, open(STATE, "w"))


def newest(found):
    """Like gh: the newest ones, 30 if nobody says how many."""
    return sorted(sorted(found, key=lambda it: it["number"])[-int(opt("--limit", 30)):], key=lambda it: list(all_of).index(str(it["number"])))


def graphql():
    """Pages of 100, and what changes meanwhile jumps to the front."""
    given = dict(a.split("=", 1) for a in args if "=" in a and a.split("=", 1)[0] in ("query", "after", "n", "base"))
    query, after = given["query"], given.get("after")
    nodes = lambda refs: {"nodes": [dict({"repository": {"name": "r", "owner": {"login": "o"}}}, **r) for r in refs]}
    def pull(n):
        pr = view(n); pr["closingIssuesReferences"] = nodes(pr["closingIssuesReferences"]); pr["repository"] = {"nameWithOwner": pr.get("elsewhere", "o/r")}; pr.setdefault("updatedAt", "2099-01-01T00:00:00Z"); return pr
    if "timelineItems" in query:
        said = [pull(n) for n, p in state["prs"].items() if "#" + given["n"] in p.get("body", "") or int(given["n"]) in [i["number"] for i in p.get("closingIssuesReferences", [])]]
        answer({"data": {"repository": {"nameWithOwner": "o/r", "issue": {"timelineItems": {"nodes": [{"source": {}}] + [{"source": pr} for pr in said]}}}}})
    if after and state.get("meanwhile"):   # [pull request, when]
        n, t = state.pop("meanwhile"); state["prs"][n]["updatedAt"] = t; save()
    if after and state.get("throttled"): sys.exit("gh: API rate limit exceeded")
    kind, when = ("pullRequests", "updatedAt") if "pullRequests(" in query else ("issues", "createdAt")
    if kind == "issues": found = [dict({"createdAt": "2099-01-01T00:00:00Z", "body": ""}, **i, number=int(n)) for n, i in state["issues"].items()]
    else: found = [pr for pr in map(pull, state["prs"]) if pr["state"] == "MERGED" and pr["baseRefName"] == given["base"]] if state.get("stale", 0) <= 0 else []
    found.sort(key=lambda it: (it[when], it["number"]), reverse=True)
    if after: found = [it for it in found if [it[when], it["number"]] < json.loads(after)]
    page = found[:100]
    answer({"data": {"repository": {kind: {"pageInfo": {"hasNextPage": len(found) > 100, "endCursor": page and json.dumps([page[-1][when], page[-1]["number"]])}, "nodes": page}}}})


cmd = args[:2]
all_of = state.get("prs" if cmd[0] == "pr" else "issues", {})
if os.environ.get("GH_DOWN"):
    sys.exit(1)
if cmd == ["pr", "list"]:
    label = opt("--label")
    # Like GitHub's index: "late" pull requests are still listed under a label they no longer have.
    # "stale": for so many lists still, what is merged is listed as open.
    stale = state.get("stale", 0); held = "OPEN" if stale > 0 else "MERGED"
    if stale > 0: state["stale"] = stale - 1; save()
    answer(newest([view(n) for n, p in state["prs"].items() if opt("--head", p["headRefName"]) == p["headRefName"] and opt("--state", "open").upper() in (p["state"] if p["state"] != "MERGED" else held, "ALL") and (label is None or label in p["labels"] and not p.get("unindexed") or label in p.get("late", []))]))
elif cmd == ["pr", "view"]:
    answer(view(args[2]))
elif cmd == ["pr", "edit"]:
    labels = state["prs"][args[2]]["labels"]
    add, rm = opt("--add-label"), opt("--remove-label")
    if add in state.get("no_label", []): sys.exit("label not found")
    if add and add not in labels: labels.append(add)
    if rm: labels.remove(rm)
    save()
elif cmd == ["pr", "comment"]:
    body = sys.stdin.read() if opt("--body-file") == "-" else opt("--body")
    state["prs"][args[2]].setdefault("comments", []).append(body); save()
elif cmd == ["pr", "merge"]:
    pr = state["prs"][args[2]]
    if opt("--match-head-commit") != view(args[2])["headRefOid"]: sys.exit(1)
    if state.get("race"): git("update-ref", "refs/heads/" + pr["baseRefName"], "refs/heads/" + state.pop("race"))   # someone pushes just before
    base, head = "refs/heads/" + pr["baseRefName"], "refs/heads/" + pr["headRefName"]
    tree = git("merge-tree", "--write-tree", base, head).split("\n")[0]
    git("update-ref", base, git("-c", "user.name=t", "-c", "user.email=t@t", "commit-tree", tree, "-p", base, "-m", "%s (#%s)" % (view(args[2])["title"], args[2])))
    pr["headRefOid"] = git("rev-parse", head); "--delete-branch" in args and git("update-ref", "-d", head)
    pr["mergeCommit"] = {"oid": git("rev-parse", base)}; pr["state"] = "MERGED"
    for i in view(args[2])["closingIssuesReferences"]: state["issues"][str(i["number"])]["state"] = "CLOSED"
    save()
elif cmd == ["issue", "list"]:
    answer(newest([{"number": int(n), "url": "https://example.org/issues/" + n, "comments": said(i), "title": i.get("title", ""), "body": i.get("body", ""), "labels": [{"name": l} for l in i.get("labels", [])], "stateReason": i.get("stateReason", "")} for n, i in state.get("issues", {}).items() if (opt("--label") is None or opt("--label") in i.get("labels", [])) and (opt("--state") == "all" or i.get("state") != "CLOSED")]))
elif cmd in (["issue", "close"], ["issue", "reopen"]):
    state["issues"][args[2]]["state"] = "CLOSED" if args[1] == "close" else "OPEN"; save()
elif cmd == ["issue", "comment"]:
    state["issues"][args[2]].setdefault("comments", []).append(sys.stdin.read()); save()
elif cmd == ["pr", "create"]:
    if state.get("no_prs"): sys.exit(1)
    n = str(state.get("next_pr", 700)); state["next_pr"] = int(n) + 1
    git("symbolic-ref", "refs/pull/%s/head" % n, "refs/heads/" + opt("--head"))
    state["prs"][n] = {"state": "OPEN", "title": opt("--title"), "body": sys.stdin.read(), "baseRefName": opt("--base"), "headRefName": opt("--head"), "labels": [], "statusCheckRollup": []}
    save(); print("https://github.com/o/r/pull/" + n)
elif cmd == ["issue", "edit"]:
    state["issues"][args[2]].setdefault("labels", []).append(opt("--add-label")); save()
elif cmd == ["issue", "create"]:
    if state.get("no_issues"): sys.exit(1)
    n = str(state.get("next", 900)); state["next"] = int(n) + 1
    state.setdefault("issues", {})[n] = {"state": "OPEN", "title": opt("--title"), "body": sys.stdin.read(), "labels": [args[i + 1] for i, a in enumerate(args) if a == "--label"]}
    save(); print("https://github.com/o/r/issues/" + n)
elif cmd == ["repo", "view"]:
    answer({"nameWithOwner": "o/r", "defaultBranchRef": {"name": state.get("default", "trunk")}})
elif cmd == ["issue", "view"]:
    if args[2] in state.get("no_answer", []): sys.exit("HTTP 502: Bad Gateway")
    if args[2] not in state["issues"]: sys.exit("GraphQL: Could not resolve to an issue or pull request with the number of %s." % args[2])
    issue = dict({"comments": [], "state": "OPEN", "stateReason": ""}, **state["issues"][args[2]])
    answer(dict(issue, labels=[{"name": l} for l in issue.get("labels", [])]))
elif cmd == ["api", "graphql"]:
    graphql()
elif cmd[0] == "api" and args[1].startswith("repos/{owner}/{repo}") and "/issues/" not in args[1]:
    if "/rules/" in args[1]:   # the last thing asked before a push: "at_push" is what somebody does just then
        if state.get("at_push2"):   # not at the first question, which only asks if it could be pushed
            if state["at_push_after"]: state["at_push_after"] -= 1; save()
            else: now = state.pop("at_push2"); save(); subprocess.run(now, shell=True, stdout=subprocess.DEVNULL)
        if state.get("at_push"): now = state.pop("at_push"); save(); subprocess.run(now, shell=True, stdout=subprocess.DEVNULL)
        if state.get("no_rules"): print('{"message":"%s"}' % state["no_rules"]); sys.exit("gh: " + state["no_rules"])
        answer([{}] * state.get("rules", 0))
    elif "/branches/" in args[1]: answer({"protected": state.get("protected", False)})
    else: answer({"allow_merge_commit": not state.get("squash_only", False)})
elif cmd[0] == "api":
    n = [a for a in args if a.startswith("repos/")][0].split("/issues/")[1].split("/")[0]
    if state["prs"][n].get("no_events"): sys.exit(1)
    answer([{"event": "unlabeled" if l[0] == "-" else "labeled", "label": {"name": l.lstrip("-")}, "created_at": t} for l, t in state["prs"][n].get("events", [])] + [{"event": "renamed"}])
elif cmd == ["label", "create"]:
    state["no_label"] = [l for l in state.get("no_label", []) if l != args[2]]; save()
elif cmd == ["pr", "ready"]:
    pass
else:
    sys.exit("fake gh: unknown call: " + " ".join(args))
