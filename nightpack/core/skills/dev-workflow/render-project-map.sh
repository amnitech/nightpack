#!/usr/bin/env bash
# render-project-map.sh — fill the dev-workflow skill's per-repo tokens from findings.json.
#
# Usage: render-project-map.sh <findings.json> <installed-skill-dir>
#
# Renders, IN PLACE, the installed copy of the dev-workflow skill:
#   * SKILL.md          — the multi-line {{PROJECT_MAP}} block (stacks table + validate gate)
#                         AND the scalar {{VALIDATE_CMD}}.
#   * cookbooks/*.md    — the scalar {{VALIDATE_CMD}}.
#
# This is a DEDICATED renderer (not .team/render.sh, which is single-line / scalar only): the
# project map is a multi-line block. The engine is python3 (already a kit dependency — stages
# validate findings.json with python3 json-load), which handles multi-line replacement cleanly
# where a line-oriented sed cannot.
#
# Idempotent-ish: re-running after a render is a no-op for the project map (the marker is gone),
# but {{VALIDATE_CMD}} substitution only acts on remaining tokens, so a second run is safe.
set -uo pipefail

FINDINGS="${1:-}"
SKILL_DIR="${2:-}"

if [ -z "$FINDINGS" ] || [ -z "$SKILL_DIR" ]; then
	echo "usage: render-project-map.sh <findings.json> <installed-skill-dir>" >&2
	exit 2
fi
if [ ! -f "$FINDINGS" ]; then
	echo "render-project-map: findings file not found: $FINDINGS" >&2
	exit 2
fi
if [ ! -f "$SKILL_DIR/SKILL.md" ]; then
	echo "render-project-map: no SKILL.md under: $SKILL_DIR" >&2
	exit 2
fi

FINDINGS="$FINDINGS" SKILL_DIR="$SKILL_DIR" python3 - <<'PY'
import json, os, sys, glob

findings_path = os.environ["FINDINGS"]
skill_dir = os.environ["SKILL_DIR"]

with open(findings_path) as f:
    data = json.load(f)

stacks = data.get("stacks") or []
validate_cmd = (data.get("validate_cmd") or "").strip()

def cell(v):
    v = (v or None)
    if not v:
        return "—"
    return "`" + str(v).replace("|", "\\|") + "`"

# --- build the multi-line {{PROJECT_MAP}} block ----------------------------------
lines = []
lines.append("## Project Map")
lines.append("")
lines.append("Rendered from `findings.json` at install time — the same ground truth the autonomous "
             "loop uses. Run the side(s) you touch; the composite merge gate is the **Validate** row.")
lines.append("")
if stacks:
    lines.append("| Stack | Root | Test | Lint | Typecheck | Build |")
    lines.append("|-------|------|------|------|-----------|-------|")
    for s in stacks:
        lang = s.get("lang") or "?"
        root = s.get("root") or "."
        lines.append("| {lang} | `{root}` | {test} | {lint} | {tc} | {build} |".format(
            lang=lang, root=root,
            test=cell(s.get("test")), lint=cell(s.get("lint")),
            tc=cell(s.get("typecheck")), build=cell(s.get("build")),
        ))
    lines.append("")
else:
    lines.append("_No language stacks were detected for this repo._")
    lines.append("")

if validate_cmd:
    lines.append("**Validate (merge gate):** `{}`".format(validate_cmd))
else:
    lines.append("**Validate (merge gate):** _none recorded — set this before relying on the gate._")
lines.append("")
lines.append("> Read `CLAUDE.md` (or the repo's equivalent) for authoritative conventions; it "
             "overrides cookbook defaults.")
project_map = "\n".join(lines)

# {{VALIDATE_CMD}} scalar — fall back to a readable placeholder if empty
validate_scalar = validate_cmd if validate_cmd else "(no validate command configured)"

# --- SKILL.md: block + scalar ----------------------------------------------------
skill_md = os.path.join(skill_dir, "SKILL.md")
with open(skill_md) as f:
    content = f.read()
content = content.replace("{{PROJECT_MAP}}", project_map)
content = content.replace("{{VALIDATE_CMD}}", validate_scalar)
with open(skill_md, "w") as f:
    f.write(content)

# --- cookbooks/*.md: scalar only -------------------------------------------------
rendered_files = [skill_md]
for cb in sorted(glob.glob(os.path.join(skill_dir, "cookbooks", "*.md"))):
    with open(cb) as f:
        c = f.read()
    if "{{VALIDATE_CMD}}" in c:
        c = c.replace("{{VALIDATE_CMD}}", validate_scalar)
        with open(cb, "w") as f:
            f.write(c)
        rendered_files.append(cb)

# --- report + leftover-token guard ----------------------------------------------
leftover = 0
for path in [skill_md] + sorted(glob.glob(os.path.join(skill_dir, "cookbooks", "*.md"))):
    with open(path) as f:
        leftover += f.read().count("{{")

print("render-project-map: {} stack(s), validate_cmd={}".format(
    len(stacks), "set" if validate_cmd else "EMPTY"))
print("render-project-map: rendered {} file(s) under {}".format(len(rendered_files), skill_dir))
if leftover:
    print("render-project-map: WARNING — {} unresolved '{{{{' token(s) remain".format(leftover),
          file=sys.stderr)
    sys.exit(1)
print("render-project-map: 0 unresolved tokens remain")
PY
