"""Loopback-only view of the local Nightpack journal: the morning page, and the gate monitor.

It reads, with one exception: "I have read this" writes .team/journal/reviewed, the commit up to which
the owner has read. Changes before it leave the page.
"""
import argparse
import json
import os
import re
import subprocess
import tempfile
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def tail(path, size=65536):
    if path.is_symlink() or not path.is_file():
        return ""
    with path.open("rb") as stream:
        if stream.seek(0, 2) > size:
            stream.seek(-size - 1, 2)   # one byte before: a record that starts at the cut is whole
            stream.readline(size + 1)
        else:
            stream.seek(0)
        return stream.read(size).decode("utf-8", "replace")


def snapshot(team):
    journal = team / "journal"
    gates = journal / "gates"
    if team.is_symlink() or journal.is_symlink() or gates.is_symlink():
        raise ValueError("Linked journal directory")
    now = int(time.time())
    cooldown = team / ".cooldown"
    if cooldown.is_symlink() or cooldown.exists() and not cooldown.is_file():
        raise ValueError("Unreadable cooldown")   # the loop would obey it: do not say there is none
    until = tail(cooldown, 128).strip()
    if until and not re.fullmatch(r"[0-9]{1,12}", until):
        raise ValueError("Invalid cooldown")
    rows = []
    for path in gates.glob("*.tsv"):
        if not re.fullmatch(r"[0-9]+", path.stem):
            continue
        events = []
        for line in tail(path).split("\n")[:-1]:
            fields = line.split("\t", 3)
            if len(fields) != 4 or not re.fullmatch(r"[0-9]{1,12}", fields[0]):
                continue
            stamp, sha, result, note = fields
            events.append(dict(time=int(stamp), sha=sha[:12], result=result, note=note[:500]))
        if events:
            # A decision page is an annotation, not a new verdict.
            latest = next((e for e in reversed(events) if e["result"] not in
                           ("packet", "packet-failed")), events[-1])
            rows.append(dict(pr=path.stem, latest=latest, history=events[-20:][::-1]))
    rows.sort(key=lambda row: row["history"][0]["time"], reverse=True)
    return dict(repo=team.parent.name, now=now, paused=(team / "PAUSE").exists(),
                cooldown=max(0, int(until or 0) - now), rows=rows)


def git(team, *args):
    done = subprocess.run(["git", "-C", str(team.parent), *args], capture_output=True, timeout=20)
    if done.returncode:
        raise ValueError("git " + args[0] + " failed")
    return done.stdout.decode("utf-8", "replace").rstrip("\n")


def campaign(team):
    """Where the campaign is, as wave.py left it. None if there is none."""
    folder = team / "journal/campaign"
    if folder.is_symlink():
        raise ValueError("Linked campaign directory")
    text = tail(folder / "state.json", 1 << 22)
    if not text:
        return None
    state, plan = json.loads(text), json.loads(tail(folder / "plan.json", 1 << 22))
    waves = [w["id"] for w in plan["waves"]]
    return dict(
        name=plan["campaign"], status=state["status"], why=state["why"][:50] + (["The last try did not get through: " + state["error"]] if state["error"] else []), at=state["at"], total=len(waves), number=min(state["wave"] + 1, len(waves)),
        wave=waves[min(state["wave"], len(waves) - 1)],
        done=[dict(id=w["id"], at=w["at"], accepted=w["accepted"], left=w.get("left") or [], corrections=len(w["corrections"]), criteria=len(w["answers"]),
                   met=sum(a["answer"] == "MET" for a in w["answers"]), open=[a for a in w["answers"] if a["answer"] != "MET"],
                   merged=sorted(pr for prs in w["merged"].values() for pr, _ in prs)) for n, w in enumerate(state["done"])
              # What nobody could tell stays, however old the wave.
              if n >= len(state["done"]) - 3 or any(a["answer"] != "MET" for a in w["answers"])][::-1])


def waiting(journal):
    """What only the owner can settle, each with one sentence that says why. None: the list cannot be read, and the rest of the page can."""
    out = []
    try:
        for line in tail(journal / "waiting", 1 << 22).split("\n"):
            if not line:
                continue
            one = json.loads(line)
            said = [text for text in one["said"] if text and text.strip() and not re.match(r"### (Gate:|Fix: a person must)|The gate approved ", text)]
            asked = [m.group(1) for text in said for m in [re.search(r"^\*\*The question\.\*\*\s*(.+)$", text, re.M)] if m]
            last = next((p for p in re.split(r"\n\s*\n", said[-1].strip()) if not re.match(r"(#+ |---|<)", p)), "") if said else ""
            why = asked[-1] if asked else " ".join(last.split())
            out.append(dict(kind=one["kind"], number=int(one["number"]), title=str(one["title"])[:300], url=str(one["url"]), why=why[:600] + ("…" if len(why) > 600 else "")))
    except (ValueError, KeyError, TypeError, AttributeError):
        return None
    return out


def morning(team):
    """What was merged since the owner last read, split at the last commit that passed a night."""
    journal = team / "journal"
    changes = journal / "changes"
    if team.is_symlink() or journal.is_symlink() or changes.is_symlink():
        raise ValueError("Linked journal directory")
    since = tail(journal / "reviewed", 128).strip()
    mine = dict(campaign=campaign(team), waiting=waiting(journal), blind=tail(journal / "blind", 65536).split("\t")[:2], bare=tail(journal / "bare", 4096).strip())
    gate = journal / "effective"   # what the gate goes by, written at each of its passes
    known = dict(line.split("=", 1) for line in tail(gate, 1024).split("\n") if "=" in line)
    if not re.fullmatch(r"[0-9a-f]{40,64}", since) or not known.get("base"):
        return dict(state="not-started", **mine)
    base = "refs/remotes/origin/" + known["base"]
    nights = []
    for line in tail(journal / "nights.tsv").split("\n")[:-1]:
        fields = line.split("\t")
        if len(fields) == 4 and re.fullmatch(r"[0-9]{1,12}", fields[0]) and re.fullmatch(r"[0-9a-f]{40,64}", fields[1]):
            nights.append(dict(time=int(fields[0]), sha=fields[1], result=fields[2]))
    # --first-parent: what a merge brought in is one change, not each of its commits.
    log = git(team, "log", "--first-parent", "--format=%H%x1f%P%x1f%ct%x1f%an%x1f%s", since + ".." + base, "--")
    rows = [line.split("\x1f", 4) for line in log.split("\n") if line]
    order = [row[0] for row in rows]
    good = next((n["sha"] for n in reversed(nights) if n["result"] == "green"), None)
    if good in order:
        cut = order.index(good)
    else:   # older than everything here, or a night that passed on a history since rewritten: nothing is proven
        cut = len(order)
    items = []
    for n, (sha, parents, stamp, author, subject) in enumerate(rows):
        lane = tail(changes / (sha + ".lane"), 8192)
        gate_says = tail(changes / (sha + ".gate"), 64).strip()   # written by merge_pr.sh, for a merge that is what was tested
        pr = re.search(r"^PR=([0-9]+)$", lane + "\nPR=" + gate_says, re.M)   # not from the subject: anybody can write "(#7)"
        text = tail(changes / (sha + ".md"), 16384)
        parts = dict((k.rstrip("."), v.strip()) for k, v in
                     re.findall(r"^\*\*([^*\n]+)\*\*[ \t]*(.*?)(?=^\*\*|\Z)", text, re.M | re.S))
        items.append(dict(
            sha=sha, pr=pr and pr.group(1), time=int(stamp), subject=subject[:300], author=author[:100],
            title=text.split("\n", 1)[0].lstrip("# ")[:300] if text else "", parts=parts,
            careful=re.findall(r"^WHY=(.*)$", lane, re.M)[:5] if re.search(r"^LANE=2$", lane, re.M) else [],
            gated=bool(gate_says), passed=n >= cut,
            undo="git revert %s%s" % ("-m 1 " if " " in parents else "", sha)))   # whole: a tag may be named like a short one
    nightly = known.get("nights") == "on"
    through = (good if good in order else None) if nightly else (order[0] if order else None)
    return dict(state="ok", **mine, through=through, nights=nightly, night=nights[-1] if nights else None,
                held=(journal / "night-red").exists(), gate=int(gate.stat().st_mtime), now=int(time.time()), items=items)


def review(team, sha):
    """The owner has read everything up to this commit. Only one that passed a night can be closed."""
    page = morning(team)
    if page["state"] != "ok" or sha != page["through"]:
        return False   # the page they read is not the current one any more
    fd, name = tempfile.mkstemp(dir=team / "journal")
    with os.fdopen(fd, "w") as stream:
        stream.write(sha + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(name, team / "journal/reviewed")
    return True


class Dashboard(BaseHTTPRequestHandler):
    def ours(self):
        port = self.server.server_port
        return self.headers.get_all("Host") in [["127.0.0.1:%d" % port]] + ([["127.0.0.1"]] if port == 80 else [])

    def do_POST(self):
        # Any page of the browser can send a form here. Only ours has this origin.
        if not self.ours() or self.headers.get_all("Origin") != ["http://" + self.headers["Host"]]:
            return self.send_error(403)
        size = self.headers.get("Content-Length", "")
        if self.path != "/reviewed" or not re.fullmatch(r"[0-9]{1,3}", size):
            return self.send_error(404)
        try:
            done = review(self.server.team, self.rfile.read(int(size)).decode("ascii", "replace"))
        except (OSError, ValueError, LookupError, TypeError, subprocess.SubprocessError):
            return self.send_error(503)
        self.send_response(204 if done else 409)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        if not self.ours():
            return self.send_error(403)
        if self.path in self.server.pages:
            data = self.server.pages[self.path]
            mime = "text/html"
        elif self.path == "/morning":
            try:
                data = json.dumps(morning(self.server.team)).encode()
            except (OSError, ValueError, LookupError, TypeError, subprocess.SubprocessError):
                return self.send_error(503)
            mime = "application/json"
        elif self.path == "/status":
            try:
                data = json.dumps(snapshot(self.server.team)).encode()
            except (OSError, ValueError):
                return self.send_error(503)
            mime = "application/json"
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; "
                         "style-src 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(data)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--repo", type=Path, help="repository with a .team directory")
    args = parser.parse_args()
    here = Path(os.path.abspath(__file__)).parent   # not resolved: a linked .team is refused below
    team = args.repo.resolve() / ".team" if args.repo else here
    if team.name != ".team" or not team.is_dir() or team.is_symlink():
        parser.error("Use --repo to select a repository with an installed .team directory")
    pages = {"/": here / "morning.html", "/gate": here / "dashboard.html"}
    for page in pages.values():
        if page.is_symlink() or not page.is_file():
            parser.error(page.name + " is missing, or is a link")
    with ThreadingHTTPServer(("127.0.0.1", args.port), Dashboard) as server:
        server.pages = {path: page.read_bytes() for path, page in pages.items()}
        server.team = team
        print("Nightpack  http://127.0.0.1:%d/" % server.server_port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
