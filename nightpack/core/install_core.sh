#!/usr/bin/env bash
# install_core.sh — put the parts that do not need the night loop into a repo.
#
# Usage: install_core.sh <repo> [knowledge] [skills] [agents]      (default: all three)
#
#   knowledge  knowledge/ (an empty bundle), scripts/knowledge/ (its tools), and the hook that
#              shows an agent what is written about the file it just edited
#   skills     .claude/skills/   dev-workflow needs findings.json; without it, it is left out
#   agents     .claude/agents/   review and research agents
#
# Copies only what is absent: a file you already have is kept and reported, never overwritten.
# Running it twice changes nothing. Creates no label, cron entry or commit.
# Exit: 0 = done · 1 = something could not be installed (the rest was) · 2 = usage
set -uo pipefail
CORE="$(cd "$(dirname "$0")" && pwd)"
REPO="${1:-}"; [ $# -gt 0 ] && shift
[ -n "$REPO" ] && REPO="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" || { echo "usage: install_core.sh <git-repo> [knowledge] [skills] [agents]" >&2; exit 2; }
[ $# -gt 0 ] || set -- knowledge skills agents
for p in "$@"; do case "$p" in knowledge|skills|agents) ;; *) echo "unknown part: $p" >&2; exit 2 ;; esac; done
command -v python3 >/dev/null || { echo "ERROR: python3 is required" >&2; exit 2; }
rc=0; added=0; kept=0
problem() { echo "PROBLEM: $*" >&2; rc=1; }

put() {  # source file, destination relative to the repo
	local dest="$REPO/$2"
	if [ -e "$dest" ] || [ -L "$dest" ]; then
		cmp -s "$1" "$dest" || echo "  kept yours: $2"
		kept=$((kept+1)); return 0
	fi
	if mkdir -p "$(dirname "$dest")" && cp -p "$1" "$dest"; then echo "  + $2"; added=$((added+1))
	else problem "cannot write $2"; fi
}
put_tree() {  # source directory, destination relative to the repo
	local f
	while IFS= read -r f; do put "$1/$f" "$2/$f"; done < <(cd "$1" && find . -type f ! -name '*.pyc' | sed 's|^\./||' | sort)
}

install_knowledge() {
	echo "knowledge"
	if [ -e "$REPO/knowledge" ] && ! grep -qs '^okf_version:' "$REPO/knowledge/index.md"; then
		problem "this repo already has a knowledge/ that is something else; nothing was added to it"; return
	fi
	local fresh=0; [ -e "$REPO/knowledge" ] || fresh=1
	put_tree "$CORE/knowledge/scripts" scripts/knowledge
	if [ "$fresh" = 1 ]; then
		put_tree "$CORE/knowledge/bundle" knowledge
		python3 - "$REPO/knowledge/CONTRIBUTING.md" <<-'PY'
			import datetime, sys
			p = sys.argv[1]; t = open(p, encoding="utf-8").read()
			open(p, "w", encoding="utf-8").write(t.replace("{{TODAY}}", datetime.datetime.now(datetime.timezone.utc).date().isoformat()))
		PY
		python3 "$REPO/scripts/knowledge/kb.py" reindex >/dev/null || problem "kb.py reindex failed"
		python3 "$REPO/scripts/knowledge/kb.py" validate --strict >/dev/null || problem "the new bundle does not validate; run kb.py validate"
	else
		echo "  kept yours: knowledge/"
	fi
	python3 - "$REPO/.claude/settings.json" <<-'PY' || problem ".claude/settings.json was left as it is; add the hook by hand (scripts/knowledge/hook_post_edit.sh, PostToolUse, Edit|Write|MultiEdit|NotebookEdit)"
		import json, os, sys
		p = sys.argv[1]
		try:
		    data = json.load(open(p, encoding="utf-8")) if os.path.exists(p) else {}
		    if "hook_post_edit.sh" in json.dumps(data):
		        sys.exit(0)
		    data.setdefault("hooks", {}).setdefault("PostToolUse", []).append({
		        "matcher": "Edit|Write|MultiEdit|NotebookEdit",
		        "hooks": [{"type": "command", "timeout": 15,
		                   "command": 'bash "$CLAUDE_PROJECT_DIR/scripts/knowledge/hook_post_edit.sh"'}]})
		except (ValueError, AttributeError, OSError) as exc:
		    sys.exit("  %s: %s" % (p, exc))
		os.makedirs(os.path.dirname(p), exist_ok=True)
		with open(p, "w", encoding="utf-8") as fh:
		    fh.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
		print("  + the hook, in .claude/settings.json")
	PY
}

install_skills() {
	echo "skills"
	local s name findings="$REPO/.team/.bootstrap/findings.json"
	for s in "$CORE"/skills/*/; do
		name="$(basename "$s")"
		if [ -e "$REPO/.claude/skills/$name" ]; then echo "  kept yours: .claude/skills/$name"; kept=$((kept+1)); continue; fi
		if [ "$name" = dev-workflow ]; then
			[ -f "$findings" ] || { echo "  left out: dev-workflow (it needs your test and lint commands; run /nightpack tools)"; continue; }
			put_tree "$s" ".claude/skills/$name"
			bash "$CORE/skills/dev-workflow/render-project-map.sh" "$findings" "$REPO/.claude/skills/$name" >/dev/null || problem "dev-workflow could not be filled in"
		else
			put_tree "$s" ".claude/skills/$name"
		fi
	done
}

install_agents() {
	echo "agents"
	local a
	for a in "$CORE"/agents/*.md; do
		# health-sentinel has blanks that only the loop's setup can fill.
		grep -q '{{' "$a" && { [ -e "$REPO/.claude/agents/$(basename "$a")" ] || echo "  left out: $(basename "$a" .md) (part of the night loop)"; continue; }
		put "$a" ".claude/agents/$(basename "$a")"
	done
}

for p in "$@"; do "install_$p"; done
git -C "$REPO" check-ignore -q .claude/skills && echo "NOTE: .claude/ is gitignored here: worktrees and teammates will not have these skills and agents."
echo "$added added, $kept already there. Nothing was committed."
exit "$rc"
