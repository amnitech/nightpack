"""Read-only, loopback-only view of the local Nightpack journal."""
import argparse
import json
import os
import re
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


class Dashboard(BaseHTTPRequestHandler):
    def do_GET(self):
        port = self.server.server_port
        hosts = [["127.0.0.1:%d" % port]] + ([["127.0.0.1"]] if port == 80 else [])
        if self.headers.get_all("Host") not in hosts:
            return self.send_error(403)
        if self.path == "/":
            data = self.server.page
            mime = "text/html"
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
    page = here / "dashboard.html"
    if page.is_symlink() or not page.is_file():
        parser.error("dashboard.html is missing, or is a link")
    with ThreadingHTTPServer(("127.0.0.1", args.port), Dashboard) as server:
        server.page = page.read_bytes()
        server.team = team
        print("Nightpack  http://127.0.0.1:%d/" % server.server_port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
