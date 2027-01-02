#!/usr/bin/env bash
# Exercise the real loopback server without a model, GitHub or external dependencies.
set -eu
cd "$(dirname "$0")/.."
python3 - <<'PY'
from contextlib import closing
import json
import subprocess
import sys
import tempfile
import time
from http.client import HTTPConnection
from pathlib import Path

with tempfile.TemporaryDirectory() as repo:
    team = Path(repo) / ".team"
    gates = team / "journal/gates"
    gates.mkdir(parents=True)
    with subprocess.Popen([sys.executable, "core/team/dashboard.py", "--repo", repo, "--port", "0"],
                          stdout=subprocess.PIPE, text=True) as server:
        try:
            port = int(server.stdout.readline().strip().split(":")[-1].rstrip("/"))
            def get(path, status=200, **headers):
                with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as conn:
                    conn.request("GET", path, headers=headers)
                    response = conn.getresponse()
                    assert response.status == status, response.status
                    return response.read()

            assert b"Morning page" in get("/") and b"Gate monitor" in get("/gate")
            assert json.loads(get("/status"))["rows"] == []
            get("/status", 403, Host="example.org")
            get("/.team/autoteam.config.sh", 404)
            with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as conn:
                conn.putrequest("GET", "/status", skip_host=True)
                conn.putheader("Host", "127.0.0.1:%d" % port)
                conn.putheader("Host", "example.org")
                conn.endheaders()
                assert conn.getresponse().status == 403
            (team / "PAUSE").touch()
            (team / ".cooldown").write_text(str(int(time.time()) + 600))
            (gates / "7.tsv").write_text("1\tabc\thuman\treview\n3\tabc\tpacket\t\n4\tabc\tred\tpartial")
            (gates / "8.tsv").write_text("broken\n2\tdef\tmerged\t\n")
            (gates / "9.tsv").symlink_to("7.tsv")
            data = json.loads(get("/status"))
            assert data["paused"] and 0 < data["cooldown"] <= 600
            assert [r["pr"] for r in data["rows"]] == ["7", "8"]
            first = data["rows"][0]
            assert first["latest"]["result"] == "human"
            assert first["history"][0]["result"] == "packet"
            line = "5\tabc\tgreen\t%s\n" % ("n" * 51)          # 64 bytes: the 64 KiB cut falls between two records
            (gates / "10.tsv").write_text("1\told\tred\t\n" + "6\tabc\tred\tfirst".ljust(63) + "\n" + line * 1023)
            sys.path.insert(0, "core/team"); sys.dont_write_bytecode = True
            from dashboard import tail
            assert len(line) == 64 and tail(gates / "10.tsv").startswith("6\tabc"), "a whole record was dropped"
            (team / ".cooldown").write_text("bad")
            get("/status", 503)
            (team / ".cooldown").unlink()
            (team / "until").write_text(str(int(time.time()) + 600))
            (team / ".cooldown").symlink_to("until")
            get("/status", 503)
        finally:
            server.terminate()
def refused(*command):
    done = subprocess.run([sys.executable, *command, "--port", "0"], capture_output=True, text=True, timeout=10)
    assert done.returncode == 2, done

with tempfile.TemporaryDirectory() as root:
    root = Path(root)
    (root / "real/.team").mkdir(parents=True)
    (root / "linked").mkdir()
    for name in ("dashboard.py", "dashboard.html", "morning.html"):
        (root / "real/.team" / name).write_bytes(Path("core/team", name).read_bytes())
    (root / "linked/.team").symlink_to(root / "real/.team")
    refused(str(root / "linked/.team/dashboard.py"))
    (root / "secret").write_text("secret")
    (root / "real/.team/dashboard.html").unlink()
    (root / "real/.team/dashboard.html").symlink_to(root / "secret")
    refused(str(root / "real/.team/dashboard.py"))
# The morning page: what passed a night, what did not, and who may say "I have read this".
with tempfile.TemporaryDirectory() as root:
    repo = Path(root)
    team = repo / ".team"
    journal = team / "journal"
    (journal / "changes").mkdir(parents=True)
    def git(*args):
        return subprocess.run(["git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", *args],
                              check=True, capture_output=True, text=True).stdout.strip()
    git("init", "-q")
    def commit(subject):
        git("commit", "-q", "--allow-empty", "-m", subject)
        git("update-ref", "refs/remotes/origin/trunk", "HEAD")
        return git("rev-parse", "HEAD")
    effective = journal / "effective"
    start = commit("start")
    from dashboard import morning, review
    empty = {"state": "not-started", "campaign": None, "waiting": [], "knowledge": None, "costs": None, "blind": [""], "bare": ""}
    assert morning(team) == empty
    (journal / "reviewed").write_text(start + "\n")
    assert morning(team) == empty, "the gate has not said what it goes by"
    effective.write_text("base=trunk\nnights=on\n")
    decide = "### A decision is needed: price\n\n**The question.** Is 40.00 right?\n\n**What is wrong today.** x"
    (journal / "waiting").write_text("\n".join(json.dumps(dict(url="https://example.org/1", title="t", **one)) for one in (
        dict(kind="pr", number=9, said=["Look at `a`.", "### Gate: green\n\nCommit", "The gate approved `x`, but a person must merge this:\n- big", decide]),
        dict(kind="pr", number=10, said=["### Fix: not pushed\n\nNo commit was\nadded.\n\nmore", "### Fix: a person must take this\n\nThe fixer"]),
        dict(kind="issue", number=5, said=[]),
        dict(kind="pr", number=11, said=["**The question.** Old?", "The gate approved `x`, but a person must merge this:\n- automatic merging is off\n- too big"]),
        dict(kind="pr", number=12, said=["**The question.** Old?", "### Fix: not pushed\n\n**The question.** Broken?", "### Fix: a person must take this\n\nx"]))) + "\n")
    good = (journal / "waiting").read_text()
    for bad in ("{", "7", '{"kind": "pr", "number": 1, "title": "t", "url": "u", "said": 3}'):
        (journal / "waiting").write_text(good + bad)
        assert morning(team)["waiting"] is None and morning(team)["state"] == "ok", "the rest of the page stays"
    (journal / "waiting").write_text(good.replace('["Look at `a`."', '[null, "Look at `a`."'))
    assert [(w["number"], w["why"]) for w in morning(team)["waiting"]] == [(9, "Is 40.00 right?"), (10, "No commit was added."), (5, ""), (11, "The gate approved it, and does not merge it alone: automatic merging is off; too big"), (12, "Broken?")]
    (journal / "waiting").chmod(0); (journal / "blind").write_text("a\tb\tc"); (journal / "blind").chmod(0)
    if not __import__("os").access(journal / "waiting", 4):   # root reads everything
        assert morning(team)["waiting"] is None and morning(team)["blind"][0] == "its record", "the rest of the page stays"
    (journal / "waiting").chmod(0o600); (journal / "blind").chmod(0o600); (journal / "blind").unlink()
    __import__("os").utime(journal / "waiting", (1, 1)); assert morning(team)["waiting"] is None, "an old list is not a list"
    (journal / "waiting").unlink(); assert morning(team)["waiting"] is None, "nor is none"
    (journal / "waiting").write_text(""); assert morning(team)["waiting"] == []
    assert morning(team)["knowledge"] is None, "nothing is looked for here"
    lore = journal / "knowledge"; lore.mkdir(); (lore / "changes.json").write_text("{}"); assert morning(team)["knowledge"]["open"] == 0
    (lore / "morning.json").write_text(json.dumps(dict(open=1, corrected=2, list=[dict(id="ab12", page="knowledge/a.md", sentence="It is 30 days.", now="60.")])))
    assert [morning(team)["knowledge"][k] for k in ("open", "corrected")] == [1, 2] and morning(team)["knowledge"]["list"][0]["now"] == "60."
    (lore / "morning.json").write_text("{"); assert morning(team)["knowledge"]["unread"] and morning(team)["state"] == "ok", "the rest of the page stays"
    assert morning(team)["costs"] is None, "not measured yet"
    spent = dict(at=1, days=7, runs=9, measured=8, finished=3, read=6100000, written=73000, unknown=1, lost=.17, unpriced=[], parts=[dict(role="fix", name="repairs", share=.28)], top=[dict(issue=7, title="<b>t</b>", times=1.3, fixes=.2)])
    (journal / "costs.json").write_text(json.dumps(spent)); assert morning(team)["costs"]["top"][0]["times"] == 1.3 and morning(team)["costs"]["lost"] == .17
    (journal / "costs.json").write_text('{"at": 1}'); assert morning(team)["costs"] == dict(unread=True) and morning(team)["state"] == "ok"; (journal / "costs.json").unlink()
    one = commit("Lower the limit (#7)")
    git("checkout", "-q", "-b", "side"); git("commit", "-q", "--allow-empty", "-m", "a step"); git("checkout", "-q", "-")
    git("merge", "-q", "--no-ff", "-m", "Merge pull request #8 from o/side", "side"); two = git("rev-parse", "HEAD")
    three = commit("pushed <b>by hand</b>")
    def night(result, sha, stamp=[100]):
        stamp[0] += 1
        with (journal / "nights.tsv").open("a") as stream:
            stream.write("%d\t%s\t%s\t9\n" % (stamp[0], sha, result))
    assert [i["passed"] for i in morning(team)["items"]] == [False] * 3 and not review(team, two), "nothing passed yet"
    night("green", two)
    page = morning(team)
    assert [(i["sha"], i["pr"], i["passed"]) for i in page["items"]] == [(three, None, False), (two, None, True), (one, None, True)], "a subject is not a proof"
    assert page["items"][1]["undo"] == "git revert -m 1 " + two and page["items"][2]["undo"] == "git revert " + one
    (journal / "changes" / (one + ".lane")).write_text("LANE=2\nWHY=sensitive path: a\nPR=7\n")
    (journal / "changes" / (two + ".gate")).write_text("8\n")
    (journal / "changes" / (one + ".md")).write_text("### Smaller limit\n\n**What changed.** a **b** c\nmore\n\n**What is missing.** Nothing found\n")
    first = morning(team)["items"][2]
    assert first["title"] == "Smaller limit" and first["careful"] == ["sensitive path: a"]
    assert [(i["pr"], i["gated"]) for i in morning(team)["items"]] == [(None, False), ("8", True), ("7", False)]
    assert first["parts"] == {"What changed": "a **b** c\nmore", "What is missing": "Nothing found"}, first["parts"]
    night("running", three); night("red", three); (journal / "night-red").write_text(three)
    page = morning(team)
    assert page["night"]["result"] == "red" and page["held"] and page["through"] == two and not page["items"][0]["passed"]
    with subprocess.Popen([sys.executable, "core/team/dashboard.py", "--repo", root, "--port", "0"], stdout=subprocess.PIPE, text=True) as server:
        try:
            port = int(server.stdout.readline().strip().split(":")[-1].rstrip("/"))
            def post(sha, status, origin="http://127.0.0.1:%d" % port, path="/reviewed"):
                with closing(HTTPConnection("127.0.0.1", port, timeout=5)) as conn:
                    conn.request("POST", path, body=sha, headers={"Origin": origin} if origin else {})
                    assert conn.getresponse().status == status, (sha, origin)
                    assert (journal / "reviewed").read_text().strip() == (sha if status == 204 else start)
            post(two, 403, "http://example.org"); post(two, 403, None); post(two, 404, path="/PAUSE")
            post(three, 409); post(one, 409); post("--all", 409)
            post(two, 204)
        finally:
            server.terminate()
    assert [i["sha"] for i in morning(team)["items"]] == [three]
    effective.write_text("base=trunk\nnights=\n")
    page = morning(team)
    assert not page["nights"] and page["through"] == three and review(team, three) and morning(team)["items"] == []
    git("commit", "-q", "--allow-empty", "--allow-empty-message", "-m", ""); git("update-ref", "refs/remotes/origin/trunk", "HEAD")
    assert [i["subject"] for i in morning(team)["items"]] == [""], "a commit without a message"
    (journal / "reviewed").write_text("--all")
    assert morning(team)["state"] == "not-started" and "items" not in morning(team)
print("DASHBOARD PASS")
PY
