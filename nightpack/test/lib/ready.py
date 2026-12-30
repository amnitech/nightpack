"""ready.py <repo> [step] — the files of an installation that went well, up to this step (all by default). For the tests.
A real run of steps.py closes each; only the proof is taken as it is if there is one."""
import hashlib, json, os, subprocess, sys
KIT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
repo, last = os.path.abspath(sys.argv[1]), sys.argv[2] if len(sys.argv) > 2 else "verify"
B = os.path.join(repo, ".team", ".bootstrap"); os.makedirs(os.path.join(B, "verify"), exist_ok=True)
sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
at = lambda n: os.path.join(B, n + ".json")
def write(n, data): json.dump(data, open(at(n), "w"))
def run(*args):
    out = subprocess.run([sys.executable, os.path.join(KIT, "core/steps.py"), repo, *args], capture_output=True, text=True, env=dict(os.environ, PYTHONDONTWRITEBYTECODE="1"))
    if out.returncode: sys.exit("ready.py %s: %s" % (" ".join(args), out.stderr))
def say(*questions): return [{"question": q, "says": "x", "status": "told", "source": "the owner"} for q in questions]
def proof():
    log = os.path.join(B, "proof.log"); open(log, "w").write("ok")
    return {"made_by": "prove.py", "verdict": "proven", "why": [], "notes": [], "probes": [], "findings": sha(at("findings")), "tests": sha(at("survey-tests")), "runs": [{"name": "base-1", "log": "proof.log", "log_sha": sha(log)}]}
def picture():
    if not os.path.exists(at("findings")):
        f = json.load(open(os.path.join(KIT, "test/fixtures/example-findings.json"))); f["repo"]["root"] = repo; write("findings", f)
    return {"findings": sha(at("findings")), "contradictions": [], "unknown": []}
def verify():
    open(os.path.join(B, "verify/P1.txt"), "w").write("seen"); return {"promises": [{"id": "P1", "tried": "x", "result": "holds", "evidence": "verify/P1.txt"}]}
steps = [("intent", lambda: {"goal": "g", "never": [], "mode": "fast", "ceiling": "0", "private": {"allowed": False, "folders": [], "answer": "no"}}),
    ("survey-code", lambda: {"claims": say("parts", "depends", "danger", "start")}), ("survey-tests", lambda: {"claims": say("suites", "needs", "length", "red", "evals", "probes"), "probes": []}),
    ("survey-machines", lambda: {"claims": say("ci", "live", "others", "here")}), ("survey-ways", lambda: {"claims": say("rules", "habits", "skills", "private")}),
    ("picture", picture), ("proof", proof),
    ("plan", lambda: {"loop": "on", "merging": "0", "alone": [], "waits": [{"what": "x"}], "never": [{"what": "x"}], "examples": [], "few_examples": "a test", "rules": [], "uncovered": [],
        "promises": [{"id": "P1", "what": "x", "tried_by": "x"}], "where": "x", "cost": "x", "changes": "x", "stop": "x", "undo": "x"}),
    ("attack", lambda: {"by": "m", "read": "x", "plan": sha(at("plan")), "holes": []}), ("approval", None),
    ("build", lambda: {"config": sha(os.path.join(repo, ".team/autoteam.config.sh")), "written": [{"path": ".team/autoteam.config.sh", "why": "x"}]}), ("verify", verify)]
run("begin")
for name, make in steps:
    if make: write(name, make()); run("done", name)
    else: run("approve", "yes, do it")
    if name == last: break
