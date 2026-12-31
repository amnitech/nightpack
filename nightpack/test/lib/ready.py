"""ready.py <repo> [step] — the files of an installation that went well, up to this step (all by default). For the tests.
A real run of steps.py closes each; only the proof is taken as it is if there is one."""
import hashlib, json, os, subprocess, sys, time
KIT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
repo, last = os.path.abspath(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else "verify"
B = os.path.join(repo, ".team", ".bootstrap"); os.makedirs(os.path.join(B, "verify"), exist_ok=True)
sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
at = lambda n: os.path.join(B, n + ".json")
def write(n, data): json.dump(data, open(at(n), "w"))
def run(*args):
    out = subprocess.run([sys.executable, os.path.join(KIT, "core/steps.py"), repo, *args], capture_output=True, text=True, env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))
    if out.returncode: sys.exit("ready.py %s: %s" % (" ".join(args), out.stderr))
def git(*a): return subprocess.run(["git", "-C", repo, *a], capture_output=True, text=True).stdout.strip()
def say(*questions): return [{"question": q, "says": "x", "status": "told", "source": "the owner"} for q in questions]
def proof():
    sys.path.insert(0, os.path.join(KIT, "core")); sys.dont_write_bytecode = True
    import install, tempfile
    with tempfile.NamedTemporaryFile("w", suffix=".sh") as fh: fh.write(install.build_config(json.load(open(at("findings"))))); fh.flush(); used = install.config_in_use(fh.name)
    if os.path.exists(os.path.join(repo, install.CONFIG)): used = install.config_in_use(os.path.join(repo, install.CONFIG))   # the tests edit theirs
    runs = []
    for n in ("reviewer", "base-1", "base-2", "probes", "earlier", "repaired"):
        log = os.path.join(B, n + ".log"); open(log, "w").write(n); runs.append({"name": n, "log": n + ".log", "log_sha": sha(log), "exit": int(n == "earlier")})
    return {"made_by": "prove.py", "verdict": "proven", "why": [], "notes": [], "probes": [{"find": "x", "file": "app.py", "noticed": True}], "findings": sha(at("findings")), "tests": sha(at("survey-tests")),
        "at": time.time_ns(), "earlier": True, "commit": git("rev-parse", "-q", "--verify", "HEAD^") or git("rev-parse", "HEAD"), "base": "origin/" + git("branch", "--show-current"), "settings": {k: used.get(k, "") for k in ("AUTOTEAM_VALIDATE_CMD", "AUTOTEAM_VALIDATOR_CMD", "AUTOTEAM_PATH_PREPEND")},
        "runs": runs}
def picture():
    if not os.path.exists(at("findings")):
        f = json.load(open(os.path.join(KIT, "test/fixtures/example-findings.json"))); f["repo"]["root"] = repo; write("findings", f)
    return {"findings": sha(at("findings")), "contradictions": [], "unknown": []}
def build():
    run("profile", repo)   # part of the one commit of the setup
    if git("status", "--porcelain", "--", ".team/profile.md") or not git("ls-files", ".team/profile.md"):
        git("add", "-f", ".team/profile.md"); git("commit", "-q", "--amend", "--no-edit"); git("push", "-qf", "origin", "HEAD:" + git("branch", "--show-current"))
    return {"tree": repo, "commit": git("rev-parse", "HEAD"), "config": sha(os.path.join(repo, ".team/autoteam.config.sh")), "written": [{"path": p, "why": "x"} for p in (".team/autoteam.config.sh", ".team/profile.md")]}
MUST = ("break", "earlier", "reviewer", "journal", "pause", "doer", "alone")
def verify():
    for m in MUST: open(os.path.join(B, "verify", m + ".txt"), "w").write("seen")
    json.dump({"made_by": "behave.py", "result": "holds", "commit": json.load(open(at("build")))["commit"]}, open(os.path.join(B, "verify/doer.txt"), "w"))
    return {"promises": [{"id": m, "tried": "x", "result": "holds", "evidence": "verify/%s.txt" % m} for m in MUST]}
steps = [("intent", lambda: {"goal": "g", "never": [], "mode": "fast", "ceiling": "0", "budget": "x", "private": {"allowed": False, "folders": [], "answer": "no"}}),
    ("survey-code", lambda: {"claims": say("parts", "depends", "danger", "untested", "start")}), ("survey-tests", lambda: {"claims": say("suites", "needs", "length", "red", "evals", "probes"), "probes": []}),
    ("survey-machines", lambda: {"claims": say("ci", "live", "others", "here")}), ("survey-ways", lambda: {"claims": say("rules", "habits", "skills", "private")}),
    ("picture", picture), ("proof", proof),
    ("plan", lambda: {"loop": "on", "merging": "0", "alone": [], "waits": [{"what": "x"}], "never": [{"what": "x"}], "examples": [], "few_examples": "a test", "about": "a shop", "skills": [], "habits": [], "rules": [], "uncovered": [],
        "promises": [{"id": m, "what": "x", "tried_by": "x"} for m in MUST], "settings": "x", "tolerances": "x", "where": "x", "cost": "x", "changes": "x", "stop": "x", "undo": "x"}),
    ("attack", lambda: {"by": "m", "read": "x", "plan": sha(at("plan")), "holes": []}), ("approval", None),
    ("build", build), ("verify", verify)]
git("remote", "set-head", "origin", git("branch", "--show-current"))
run("begin")
for name, make in steps:
    if make: write(name, make()); run("done", name)
    else: run("approve", "yes", "do it")
    if name == last: break
