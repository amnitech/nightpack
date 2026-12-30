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

            assert b"Gate monitor" in get("/")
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
    for name in ("dashboard.py", "dashboard.html"):
        (root / "real/.team" / name).write_bytes(Path("core/team", name).read_bytes())
    (root / "linked/.team").symlink_to(root / "real/.team")
    refused(str(root / "linked/.team/dashboard.py"))
    (root / "secret").write_text("secret")
    (root / "real/.team/dashboard.html").unlink()
    (root / "real/.team/dashboard.html").symlink_to(root / "secret")
    refused(str(root / "real/.team/dashboard.py"))
print("DASHBOARD PASS")
PY
