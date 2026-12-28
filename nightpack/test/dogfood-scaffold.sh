#!/usr/bin/env bash
# dogfood-scaffold.sh — deterministic reference-oracle gate for DERIVE + SCAFFOLD.
#
# Mirrors reference/derive-mapping.md as an embedded python generator (no LLM), so the gate is
# repeatable and CI-able. Steps:
#   1. DERIVE the fixture findings -> $tmp/derived/autoteam.config.sh (+ doers); `bash -n` it.
#   2. Diff the derived config's SCALARS vs an optional live reference config, expecting an exact
#      match EXCEPT AUTOTEAM_DOERS (archetype-named) and AUTOTEAM_VALIDATOR_CMD (""≡codex default);
#      assert the probe/deploy SEMANTICS (probe_hint + every healthy_pattern; the deploy restart cmd).
#   3. SCAFFOLD into a scratch dir, run the real render.sh, assert 0 unrendered {{AUTOTEAM_*}} tokens
#      and 0 unfilled {{...}} placeholders in the generated doers.
# Exits nonzero on ANY unexpected diff or leftover token. Never writes to the live target.
#
# Usage: dogfood-scaffold.sh [findings.json] [live-reference-config.sh]
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="$(cd "$HERE/.." && pwd)"
FIXTURE="${1:-$KIT/test/fixtures/example-findings.json}"
LIVE="${2:-/path/to/your-repo/.team/autoteam.config.sh}"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/derived/agents"

fail() { echo "DOGFOOD FAIL: $*" >&2; exit 1; }

[ -f "$FIXTURE" ] || fail "fixture not found: $FIXTURE"

echo "== Step 1: DERIVE (deterministic generator) =="
FINDINGS="$FIXTURE" ARCHE_DIR="$KIT/core/doer-archetypes" \
EXAMPLE="$KIT/core/team/autoteam.config.example.sh" \
OUT_CONFIG="$tmp/derived/autoteam.config.sh" OUT_AGENTS="$tmp/derived/agents" \
python3 - <<'PY' || fail "generator errored"
import json, os, re

f = json.load(open(os.environ["FINDINGS"]))
arche_dir = os.environ["ARCHE_DIR"]
out_config = os.environ["OUT_CONFIG"]
out_agents = os.environ["OUT_AGENTS"]

BACKEND_LANGS = {"python","go","rust","ruby","java","php","dotnet","elixir"}
FRONTEND_LANGS = {"node","typescript","javascript"}
CROSS_CUTTING = {"infra","docs","data"}   # span the repo, not a single language stack

def match_stack(domain, stacks):
    # infra/docs/data are cross-cutting: repo-wide root, no per-stack test/lint/typecheck — the doer
    # leans on the composite {{VALIDATE_CMD}}; null command slots render as the ': # none configured' no-op.
    if domain in CROSS_CUTTING:
        return {"root": "."}
    langs = BACKEND_LANGS if domain == "backend" else FRONTEND_LANGS if domain == "frontend" else set()
    for s in stacks:
        if s.get("lang") in langs:
            return s
    return stacks[0] if stacks else {}

# --- (d) doers: render archetypes, skip domains with no shipped archetype ---
names, skipped = [], []
for d in f.get("domains", []):
    arche = os.path.join(arche_dir, d + ".md")
    if not os.path.exists(arche):
        skipped.append(d); continue
    st = match_stack(d, f.get("stacks", []))
    name = d + "-engineer"
    repl = {
        "{{DOER_NAME}}": name,
        "{{AUTOTEAM_WORKTREE_PREFIX}}": f["worktree_prefix"],
        "{{STACK_ROOT}}": st.get("root", "."),
        "{{TEST_CMD}}": st.get("test") or ": # none configured",
        "{{LINT_CMD}}": st.get("lint") or ": # none configured",
        "{{TYPECHECK_CMD}}": st.get("typecheck") or ": # none configured",
        "{{VALIDATE_CMD}}": f["validate_cmd"],
        "{{PROTECTED_PATHS}}": " · ".join(f["protected_paths"]),
        "{{HUMAN_REQUIRED_CLASSES}}": f["human_required_classes"],
    }
    txt = open(arche).read()
    for k, v in repl.items():
        txt = txt.replace(k, v)
    open(os.path.join(out_agents, name + ".md"), "w").write(txt)
    names.append(name)

doers_str = " ".join(names)

# --- (a) scalars ---
def example_value(key):  # defaults that live in the example config, single-quoted there
    return re.search(r"^%s='([^']*)'" % key, open(os.environ["EXAMPLE"]).read(), re.M).group(1)
val = f["inventory"]["validator"].get("resolved_cmd", "")
scalars = [
    ("AUTOTEAM_REPO", f["repo"]["root"]),
    ("AUTOTEAM_BASE_BRANCH", f["repo"]["default_branch"]),
    ("AUTOTEAM_RUN_TIMEOUT", str(f.get("run_timeout_seconds", 7200))),
    ("AUTOTEAM_AUTOMERGE", "1" if f.get("automerge") is True else "0"),
    ("AUTOTEAM_PREPARE_CMD", f.get("prepare_cmd", "")),
    ("AUTOTEAM_VALIDATE_LIGHT_CMD", f.get("validate_light_cmd", "")),
    ("AUTOTEAM_VALIDATE_FULL_CMD", f.get("validate_full_cmd", "")),
    ("AUTOTEAM_GATE_TIMEOUT", str(f.get("gate_timeout_seconds", 3600))),
    ("AUTOTEAM_FIX_ROUNDS", str(f.get("fix_rounds", 3))),
    ("AUTOTEAM_PACKET", "0" if f.get("review_packet") is False else "1"),
    ("AUTOTEAM_HOLDOUT", "1" if f.get("holdout") is True else "0"),
    ("AUTOTEAM_HOLDOUT_CMD", f.get("holdout_cmd", "")),
    ("AUTOTEAM_LIGHT_PATHS", " ".join(f.get("light_paths", []))),
    ("AUTOTEAM_LIGHT_MAX_LINES", str(f.get("light_max_lines", 150))),
    ("AUTOTEAM_MAX_DIFF_LINES", str(f.get("max_diff_lines", 400))),
    ("AUTOTEAM_SENSITIVE_PATHS", f.get("sensitive_paths") or example_value("AUTOTEAM_SENSITIVE_PATHS")),
    ("AUTOTEAM_GATE_PATHS", " ".join(f.get("gate_paths", []))),
    ("AUTOTEAM_PATH_PREPEND", f.get("path_prepend", "")),
    ("AUTOTEAM_MODEL", f.get("model", "opus")),
    ("AUTOTEAM_MAX_TURNS", str(f.get("max_turns", 400))),
    ("AUTOTEAM_COOLDOWN_SECONDS", str(f.get("cooldown_seconds", 18000))),
    ("AUTOTEAM_BACKLOG_LABEL", f["labels"]["backlog"]),
    ("AUTOTEAM_HUMAN_LABEL", f["labels"]["human"]),
    ("AUTOTEAM_PAUSE_LABEL", f["labels"]["pause"]),
    ("AUTOTEAM_K", str(f.get("k", 3))),
    ("AUTOTEAM_WORKTREE_PREFIX", f["worktree_prefix"]),
    ("AUTOTEAM_DOERS", doers_str),
    ("AUTOTEAM_VALIDATE_CMD", f["validate_cmd"]),
    ("AUTOTEAM_VALIDATOR_CMD", val),
    ("AUTOTEAM_DEPLOY_HINT", f["deploy"].get("cmd", "")),
    ("AUTOTEAM_PROTECTED_PATHS", " · ".join(f["protected_paths"])),
    ("AUTOTEAM_HUMAN_REQUIRED_CLASSES", f["human_required_classes"]),
]
SINGLE = {"AUTOTEAM_SENSITIVE_PATHS", "AUTOTEAM_PROTECTED_PATHS", "AUTOTEAM_HUMAN_REQUIRED_CLASSES"}

def scalar_line(k, v):
    v = str(v)
    if k in SINGLE:
        # single quotes: the only sequence they can't hold is ' itself -> '\''
        return "%s='%s'" % (k, v.replace("'", "'\\''"))
    # double quotes: escape \ " $ ` so a path/command can't expand or break the assignment
    esc = v.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`")
    return '%s="%s"' % (k, esc)

# --- (b) probe ---
# Escaping so an arbitrary probe_hint / healthy_pattern can never break the generated bash:
def dq(s):  # safe to interpolate inside a double-quoted shell string
    return str(s).replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`")
def sq(s):  # safe to interpolate inside a single-quoted shell string
    return str(s).replace("'", "'\\''")

h = f["health"]; kind = h.get("kind"); hint = h.get("probe_hint", ""); pats = h.get("healthy_patterns") or []
P = ["autoteam_probe() {"]
if kind == "http":
    P.append('\tlocal f="" H')
    P.append('\tif H=$(curl -fsS --max-time 8 "%s" 2>/dev/null); then' % dq(hint))
    if pats:
        P.append("\t\techo \"$H\" | grep -q '%s' || f=\"health check failed: $H\"" % sq(pats[0]))
        for p in pats[1:]:
            P.append("\t\techo \"$H\" | grep -q '%s' || f=\"${f:+$f; }health pattern missing\"" % sq(p))
    else:
        P.append("\t\t:")
    P.append('\telse'); P.append('\t\tf="%s unreachable"' % dq(hint)); P.append('\tfi')
    P.append('\techo "$f"')
elif kind == "systemd":
    P.append('\tlocal f=""'); P.append('\tsystemctl is-active --quiet "%s" || f="%s not active"' % (dq(hint), dq(hint))); P.append('\techo "$f"')
elif kind == "docker":
    P.append('\tlocal f=""')
    P.append("\t[ \"$(docker inspect -f '{{.State.Health.Status}}' \"%s\" 2>/dev/null)\" = \"healthy\" ] || f=\"%s container not healthy\"" % (dq(hint), dq(hint)))
    P.append('\techo "$f"')
elif kind == "ci":
    # NOTE: a ci probe_hint is a multi-flag `gh run list` selector (e.g. "--workflow ci.yml --branch main");
    # it is intentionally word-split (operator-confirmed config at the PROBE gate), like AUTOTEAM_VALIDATOR_CMD.
    P.append('\tlocal f="" S')
    P.append("\tS=$(gh run list %s --limit 1 --json conclusion --jq '.[0].conclusion' 2>/dev/null)" % hint)
    P.append('\t[ "$S" = "success" ] || f="latest CI run not green: ${S:-unknown}"'); P.append('\techo "$f"')
else:
    P.append('\techo ""   # no health signal recorded — always healthy')
P.append("}")

# --- (c) deploy ---
dp = f["deploy"]; dkind = dp.get("kind"); cmd = dp.get("cmd", "") or ""
D = ["autoteam_deploy() {"]
if dkind == "none" or not cmd:
    D.append("\treturn 0   # a merge is live with no restart")
else:
    c = cmd
    if c.startswith("sudo ") and not c.startswith("sudo -n"):
        c = "sudo -n " + c[len("sudo "):]
    D.append("\t" + c)
D.append("}")

out = ["#!/usr/bin/env bash",
       "# .team/autoteam.config.sh — generated by DERIVE from findings.json. Do not hand-edit;",
       "# re-run DERIVE if a value is wrong (the fix belongs in PROBE/INVENTORY or the mapping).",
       ""]
for k, v in scalars:
    out.append(scalar_line(k, v))
out += ["", "\n".join(P), "", "\n".join(D), ""]
open(out_config, "w").write("\n".join(out))

# Surface skipped domains as a durable artifact (not just stdout) — SCAFFOLD/ARM carry it forward.
notes_path = os.path.join(os.path.dirname(out_config), "notes.txt")
with open(notes_path, "w") as nf:
    for d in skipped:
        nf.write("skipped-domain: %s (no v1 archetype — Phase 4b)\n" % d)

print("  derived doers: %s" % (doers_str or "(none)"))
if skipped:
    print("  WARN skipped domains (no v1 archetype, Phase 4b): %s -> recorded in derived/notes.txt" % " ".join(skipped))
PY

bash -n "$tmp/derived/autoteam.config.sh" || fail "derived config does not parse (bash -n)"
echo "  bash -n: OK"
# The generated config must define every key the example documents (else a new key ships half-wired).
for k in $(grep -oE '^AUTOTEAM_[A-Z_]+' "$KIT/core/team/autoteam.config.example.sh"); do
	[ "$(grep -c "^$k=" "$tmp/derived/autoteam.config.sh")" = 1 ] || fail "derived config does not define $k exactly once"
done
echo "  every key of autoteam.config.example.sh is generated"

# Every domain lacking a shipped archetype MUST be recorded in derived/notes.txt (no silent drop).
FINDINGS="$FIXTURE" ARCHE_DIR="$KIT/core/doer-archetypes" NOTES="$tmp/derived/notes.txt" python3 - <<'PY' || fail "skipped-domain not surfaced"
import json, os
f = json.load(open(os.environ["FINDINGS"]))
arche = os.environ["ARCHE_DIR"]
expected = [d for d in f.get("domains", []) if not os.path.exists(os.path.join(arche, d + ".md"))]
recorded = ""
if os.path.exists(os.environ["NOTES"]):
    recorded = open(os.environ["NOTES"]).read()
missing = [d for d in expected if ("skipped-domain: %s" % d) not in recorded]
if missing:
    raise SystemExit("domains skipped but NOT recorded in notes.txt: %s" % missing)
print("  skipped-domain surfaced: %s" % (" ".join(expected) if expected else "(none)"))
PY

echo "== Step 2: scalar + probe/deploy diff vs live reference =="
if [ ! -f "$LIVE" ]; then
    echo "  SKIP live diff — reference config not found at $LIVE (run on the origin host to exercise it)"
else
    LIVE="$LIVE" DERIVED="$tmp/derived/autoteam.config.sh" FINDINGS="$FIXTURE" python3 - <<'PY' || fail "scalar/semantic diff mismatch"
import json, os, re, sys, subprocess

def sq(s):  # single-quote-safe (mirror of the generator)
    return str(s).replace("'", "'\\''")

def parse(path):
    # Read scalars with BASH's own parser (source + dump all AUTOTEAM_* vars) so any escaping —
    # \" \$ backtick backslash, or '\'' in single-quoted values — is decoded exactly as runtime sees it.
    script = r'source "$1" >/dev/null 2>&1; for v in ${!AUTOTEAM_@}; do printf "%s=%s\0" "$v" "${!v}"; done'
    out = subprocess.run(["bash", "-c", script, "_", path], capture_output=True).stdout
    d = {}
    for chunk in out.split(b"\x00"):
        if not chunk:
            continue
        k, _, v = chunk.decode("utf-8", "replace").partition("=")
        d[k] = v
    return d

live = parse(os.environ["LIVE"])
der = parse(os.environ["DERIVED"])
f = json.load(open(os.environ["FINDINGS"]))
WHITELIST = {"AUTOTEAM_DOERS", "AUTOTEAM_VALIDATOR_CMD"}
# The FULL scalar contract DERIVE must emit (render KEYS + the runtime-only scalars) — checked against
# the derived config itself, NOT inferred from the hand-tuned live reference.
REQUIRED_SCALARS = ["AUTOTEAM_REPO","AUTOTEAM_BASE_BRANCH","AUTOTEAM_RUN_TIMEOUT","AUTOTEAM_AUTOMERGE",
    "AUTOTEAM_MAX_DIFF_LINES","AUTOTEAM_SENSITIVE_PATHS","AUTOTEAM_GATE_PATHS","AUTOTEAM_PATH_PREPEND","AUTOTEAM_MODEL","AUTOTEAM_MAX_TURNS",
    "AUTOTEAM_COOLDOWN_SECONDS","AUTOTEAM_BACKLOG_LABEL","AUTOTEAM_HUMAN_LABEL","AUTOTEAM_PAUSE_LABEL",
    "AUTOTEAM_K","AUTOTEAM_WORKTREE_PREFIX","AUTOTEAM_DOERS","AUTOTEAM_VALIDATE_CMD","AUTOTEAM_VALIDATOR_CMD",
    "AUTOTEAM_DEPLOY_HINT","AUTOTEAM_PROTECTED_PATHS","AUTOTEAM_HUMAN_REQUIRED_CLASSES"]
errs = []

# (contract) every required scalar present in the derived config
for k in REQUIRED_SCALARS:
    if k not in der:
        errs.append("derived config missing required scalar %s" % k)

# (faithfulness) stable scalars must match the live reference exactly
for k, v in live.items():
    if k in WHITELIST:
        continue
    if der.get(k) != v:
        errs.append("scalar %s: live=%r derived=%r" % (k, v, der.get(k)))

# validator-default equivalence
if der.get("AUTOTEAM_VALIDATOR_CMD", "") not in ("", "codex exec -s read-only"):
    errs.append("AUTOTEAM_VALIDATOR_CMD not the Codex default: %r" % der.get("AUTOTEAM_VALIDATOR_CMD"))
# doers non-empty
if not der.get("AUTOTEAM_DOERS", "").strip():
    errs.append("AUTOTEAM_DOERS is empty")

# probe/deploy SEMANTICS — checked INSIDE the function bodies, not anywhere in the file
text = open(os.environ["DERIVED"]).read()
def fn_body(name):
    m = re.search(r'%s\(\)\s*\{(.*?)\n\}' % re.escape(name), text, re.S)
    return m.group(1) if m else ""
probe_body = fn_body("autoteam_probe")
deploy_body = fn_body("autoteam_deploy")
if not probe_body:
    errs.append("autoteam_probe() not found / not closed")
if not deploy_body:
    errs.append("autoteam_deploy() not found / not closed")

hint = f["health"].get("probe_hint", "")
if f["health"].get("kind") == "http":
    if "curl" not in probe_body:
        errs.append("http probe body has no curl")
    if hint and hint not in probe_body:
        errs.append("probe body missing probe_hint %r" % hint)
    for p in f["health"].get("healthy_patterns") or []:
        if ("grep -q '%s'" % sq(p)) not in probe_body:
            errs.append("probe body missing grep for healthy_pattern %r" % p)
dcmd = f["deploy"].get("cmd", "")
if f["deploy"].get("kind") != "none" and dcmd:
    core = dcmd.replace("sudo ", "").strip()
    if core not in deploy_body:
        errs.append("deploy body missing command %r" % core)
elif f["deploy"].get("kind") == "none":
    if "return 0" not in deploy_body:
        errs.append("none-kind deploy body is not 'return 0'")

if errs:
    print("  MISMATCHES:")
    for e in errs:
        print("   - " + e)
    sys.exit(1)
print("  scalars match live (except whitelisted DOERS + VALIDATOR_CMD); probe/deploy semantics OK")
PY
fi

echo "== Step 3: SCAFFOLD into scratch dir + render =="
mkdir -p "$tmp/target/.team" "$tmp/target/.claude/agents"
cp -p "$KIT"/core/team/render.sh "$KIT"/core/team/orchestrator.md.tmpl "$KIT"/core/team/README.md.tmpl "$tmp/target/.team/" || fail "core copy failed"
cp "$tmp/derived/autoteam.config.sh" "$tmp/target/.team/autoteam.config.sh"

"$tmp/target/.team/render.sh" "$tmp/target/.team/orchestrator.md.tmpl" --out "$tmp/target/.team/orchestrator.md" || fail "render orchestrator failed"
"$tmp/target/.team/render.sh" "$tmp/target/.team/README.md.tmpl" --out "$tmp/target/.team/README.md" || fail "render README failed"

left="$(grep -RIoh '{{AUTOTEAM_[A-Z_]*}}' "$tmp/target/.team/orchestrator.md" "$tmp/target/.team/README.md" 2>/dev/null | wc -l | tr -d ' ')"
[ "$left" = "0" ] || fail "$left unrendered {{AUTOTEAM_*}} token(s) in rendered playbook/contract"
echo "  rendered playbook/contract: 0 unrendered tokens"

# placeholder check on the GENERATED doers (the source of truth, before placement)
doerleft="$(grep -RIoh '{{[A-Z_]*}}' "$tmp/derived/agents/"*.md 2>/dev/null | wc -l | tr -d ' ')"
[ "${doerleft:-0}" = "0" ] || fail "$doerleft unfilled placeholder(s) in generated doers"
echo "  generated doers: 0 unfilled placeholders ($(ls "$tmp/derived/agents/" | tr '\n' ' '))"

# command placeholders sit inside the doer's bash self-validate block — a NULL slot must render as a
# shell no-op, never bare prose that would be an invalid command line.
if grep -RIn '(none configured)' "$tmp/derived/agents/"*.md >/dev/null 2>&1; then
	fail "a generated doer has a bare '(none configured)' command line (invalid if the block runs)"
fi
grep -q ': # none configured' "$tmp/derived/agents/backend-engineer.md" \
	|| fail "fixture backend has a null typecheck slot but the ': # none configured' no-op is missing"
echo "  null command slots render as a shell no-op (: # none configured)"

# Phase 4b: the fixture declares a cross-cutting `infra` domain — it must now be GENERATED (not skipped),
# with a repo-root stack and the null-command no-op (these doers gate on {{VALIDATE_CMD}}).
test -f "$tmp/derived/agents/infra-engineer.md" || fail "infra doer not generated (cross-cutting archetype missing/skipped?)"
grep -qE '^AUTOTEAM_DOERS=.*infra-engineer' "$tmp/derived/autoteam.config.sh" \
	|| fail "infra-engineer not listed in AUTOTEAM_DOERS"
grep -qF 'Your stack root is `.`' "$tmp/derived/agents/infra-engineer.md" \
	|| fail "infra doer STACK_ROOT is not '.' (cross-cutting match_stack not applied)"
grep -q ': # none configured' "$tmp/derived/agents/infra-engineer.md" \
	|| fail "infra doer (cross-cutting, null commands) missing the ': # none configured' no-op"
echo "  cross-cutting infra doer generated: stack root '.', null commands -> no-op, gates on validate"

# idempotency / no-clobber: pre-seed a PRESENT doer, then copy-if-absent must NOT overwrite it
echo "SENTINEL-DO-NOT-CLOBBER" > "$tmp/target/.claude/agents/backend-engineer.md"
for d in "$tmp/derived/agents/"*.md; do
	base="$(basename "$d")"; dest="$tmp/target/.claude/agents/$base"
	if [ -e "$dest" ]; then echo "  no-clobber: $base already present -> skipped"; else cp "$d" "$dest"; fi
done
grep -q 'SENTINEL-DO-NOT-CLOBBER' "$tmp/target/.claude/agents/backend-engineer.md" \
	|| fail "idempotency: a present doer was clobbered (copy-if-absent violated)"
test -f "$tmp/target/.claude/agents/frontend-engineer.md" || fail "absent doer was not placed"
test -f "$tmp/target/.claude/agents/infra-engineer.md" || fail "absent infra doer was not placed"
echo "  idempotency: present doer preserved; absent doer placed (copy-if-absent honored)"

echo "== Step 4: SCAFFOLD preflight refuses an existing/partial .team/ =="
# mirror stages/scaffold.md Step 1: "already scaffolded" if ANY core artifact is present
preflight_refuses() {
	local teamdir="$1" fbase
	for fbase in autoteam.config.sh run_orchestrator.sh run_sentinel.sh orchestrator.md README.md; do
		[ -e "$teamdir/$fbase" ] && return 0
	done
	return 1
}
preflight_refuses "$tmp/target/.team" || fail "preflight did not detect the already-scaffolded .team/"
echo "  populated .team/ -> refuses (no clobber)"
partial="$tmp/partial/.team"; mkdir -p "$partial"; : > "$partial/run_orchestrator.sh"
preflight_refuses "$partial" || fail "preflight missed a PARTIAL .team/ (a core script, no config)"
echo "  partial .team/ (core script, no config) -> refuses"
fresh="$tmp/fresh/.team"; mkdir -p "$fresh"
if preflight_refuses "$fresh"; then fail "preflight wrongly refused a fresh empty .team/"; fi
echo "  fresh empty .team/ -> proceeds"

echo
echo "DOGFOOD PASS"
