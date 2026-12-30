#!/usr/bin/env bash
#
# hook_post_edit.sh — Claude Code PostToolUse hook (Edit|Write|MultiEdit|NotebookEdit).
#
# Reads the hook JSON payload on stdin, finds the edited file path(s), asks
# scripts/knowledge/kb.py which knowledge concepts claim that path, and emits the
# resulting "[knowledge] ..." block back to Claude Code.
#
# WHY JSON AND NOT PLAIN TEXT:
#   For PostToolUse, exit code 0 + plain stdout is shown in TRANSCRIPT MODE ONLY
#   (ctrl+o). It never reaches the model's context — and the loop
#   runs headless (`claude -p`), where there is no transcript at all. The only way
#   to feed the model is the structured form:
#     {"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"..."}}
#   Printing the block as plain text makes this hook pure CPU cost with zero effect.
#
# WHICH REPOSITORY IS ASKED:
#   The one that owns the EDITED FILE, not CLAUDE_PROJECT_DIR. An agent working in a
#   worktree edits files outside the main checkout; they must be routed against the
#   bundle of the branch it is on.
#
# ONE INJECTION PER FILE PER SESSION:
#   Agents edit the same file many times. A marker per (session, file) under TMPDIR
#   keeps the first injection and skips the rest.
#
# CONTRACT: fail-open, silent, fast.
#   - never exits non-zero (a non-zero PostToolUse hook can disrupt the tool call)
#   - prints NOTHING (not even empty JSON) on error, on malformed input, on a tool
#     we do not handle, or when no concept matches — an empty additionalContext
#     would inject noise on every single edit
#   - self-guards on tool_name, so widening the settings.json matcher is safe
#   - every external call is wrapped in a timeout so a hung process cannot stall
#     the editor
#   - writes NOTHING outside the per-session cache directory under TMPDIR
#
# Manual test (from a worktree — this is the case that used to print nothing):
#   printf '{"tool_name":"Edit","tool_input":{"file_path":"%s/src/app.py"}}' "$PWD" \
#     | bash scripts/knowledge/hook_post_edit.sh ; echo "exit=$?"

# No `set -e`: we want to survive every failure, not abort on it.
set -u

# --- always succeed, whatever happens below -----------------------------------
trap 'exit 0' EXIT

# --- locate ourselves (works from any cwd, including a hook) ------------------
_src="${BASH_SOURCE[0]:-$0}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$_src")" 2>/dev/null && pwd -P) || exit 0
[ -n "${SCRIPT_DIR:-}" ] || exit 0
REPO_ROOT=$(dirname -- "$(dirname -- "$SCRIPT_DIR")")
KB="$SCRIPT_DIR/kb.py"

# --- hard preconditions: bail silently if anything is missing -----------------
[ -f "$KB" ] || exit 0
command -v python3 >/dev/null 2>&1 || exit 0

# Guard every subprocess. If `timeout` is unavailable we simply run unguarded.
TIMEOUT=""
if command -v timeout >/dev/null 2>&1; then
	TIMEOUT="timeout 5"
fi

# --- read the payload ---------------------------------------------------------
PAYLOAD=$(cat 2>/dev/null) || exit 0
[ -n "${PAYLOAD:-}" ] || exit 0

# --- extract tool name + file paths, defensively ------------------------------
# SELF-GUARD: this hook only acts for the file-mutating tools. settings.json
# already scopes the matcher, but a future widening must not make us run against
# Bash/Read/WebFetch payloads.
#
# The payload shape varies by tool (Edit / Write / MultiEdit / NotebookEdit) and
# by Claude Code version, so we walk the whole JSON tree and collect any
# file_path / notebook_path value we find, at any depth, in any casing style.
#
# It also emits the SESSION ID on its FIRST line (possibly empty): the per-file
# cache below is scoped to the session, and reading it here costs no extra
# process.
EXTRACT_PY='
import hashlib, json, sys
ALLOWED = {"edit", "write", "multiedit", "notebookedit"}
KEYS = {"file_path", "filePath", "notebook_path", "notebookPath"}
found = []
def walk(node, depth=0):
    if depth > 12:
        return
    if isinstance(node, dict):
        for k, v in node.items():
            if k in KEYS and isinstance(v, str) and v.strip():
                found.append(v.strip())
            else:
                walk(v, depth + 1)
    elif isinstance(node, list):
        for v in node:
            walk(v, depth + 1)
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)
tool = data.get("tool_name") or data.get("toolName") or ""
if not isinstance(tool, str):
    sys.exit(0)
# Unknown / absent tool name => do nothing. Silence is the safe default.
if tool.strip().lower() not in ALLOWED:
    sys.exit(0)
try:
    walk(data)
except Exception:
    sys.exit(0)
session = data.get("session_id") or data.get("sessionId") or ""
if not isinstance(session, str):
    session = ""
if session:
    session = hashlib.sha256(session.encode("utf-8")).hexdigest()
sys.stdout.write(session + "\n")
seen = set()
for p in found:
    if p not in seen:
        seen.add(p)
        sys.stdout.write(p + "\n")
'

EXTRACTED=$(printf '%s' "$PAYLOAD" | $TIMEOUT python3 -c "$EXTRACT_PY" 2>/dev/null) || EXTRACTED=""
[ -n "${EXTRACTED:-}" ] || exit 0
SESSION=$(printf '%s\n' "$EXTRACTED" | head -1)
PATHS=$(printf '%s\n' "$EXTRACTED" | tail -n +2)
[ -n "${PATHS:-}" ] || exit 0

# --- per-(session, file) marker: inject on the FIRST edit of a file only -------
# A doer re-edits half the files it touches; the second block is noise the model
# has already read. The directory is per session so two concurrent doers never
# silence each other, and it lives under TMPDIR so nothing in the repo moves.
CACHE_DIR="${TMPDIR:-/tmp}/kb_route.${SESSION:-$PPID}"
# TMPDIR may be shared: use only a real directory of ours, closed to others.
mkdir -m 700 -p "$CACHE_DIR" 2>/dev/null && [ ! -L "$CACHE_DIR" ] && [ -O "$CACHE_DIR" ] \
	&& chmod 700 "$CACHE_DIR" 2>/dev/null || CACHE_DIR=""

# seen_before <path> — exit 0 if this file was already routed in this session,
# and RECORD it otherwise. Fail-open: no cache dir ⇒ never suppress.
seen_before() {
	[ -n "$CACHE_DIR" ] || return 1
	local key
	key=$(printf '%s' "$1" | sha1sum 2>/dev/null | cut -d' ' -f1)
	[ -n "$key" ] || key=$(printf '%s' "$1" | cksum 2>/dev/null | tr -d ' ')
	[ -n "$key" ] || return 1
	if [ -e "$CACHE_DIR/$key" ]; then
		return 0
	fi
	: > "$CACHE_DIR/$key" 2>/dev/null || true
	return 1
}

# --- render kb.py route --json into the short block ---------------------------
FORMAT_PY='
import json, os, sys
try:
    target = sys.argv[1]
    root = sys.argv[2]
    raw = sys.stdin.read()
    rows = json.loads(raw) if raw.strip() else []
    if not isinstance(rows, list) or not rows:
        sys.exit(0)
    disp = target
    if root and target.startswith(root.rstrip("/") + "/"):
        disp = target[len(root.rstrip("/")) + 1:]
    lines = []
    slug = None
    for row in rows[:3]:
        if not isinstance(row, dict):
            continue
        concept = str(row.get("concept") or "").strip()
        if not concept:
            continue
        desc = str(row.get("description") or row.get("title") or "").strip()
        desc = " ".join(desc.split())
        if len(desc) > 110:
            desc = desc[:107] + "..."
        lines.append("  - " + concept + (" — " + desc if desc else ""))
        if slug is None:
            slug = os.path.splitext(os.path.basename(concept))[0] or None
    if not lines:
        sys.exit(0)
    out = ["[knowledge] " + disp + " is covered by:"]
    out.extend(lines)
    if slug:
        out.append("  Read before changing behaviour: python3 scripts/knowledge/kb.py show " + slug)
    sys.stdout.write("\n".join(out) + "\n")
except Exception:
    sys.exit(0)
'

# Piped (not heredoc) so a path containing `$` or a backtick cannot be mangled.
# The loop body therefore runs in a subshell — fine, it only writes to stdout,
# and the whole pipeline is captured into BLOCK.
BLOCK=$(printf '%s\n' "$PATHS" | {
	count=0
	while IFS= read -r f; do
		[ -n "$f" ] || continue
		count=$((count + 1))
		# Cap the number of files so the block stays ~12 lines even for MultiEdit.
		[ "$count" -le 3 ] || break
		seen_before "$f" && continue

		# The repository that OWNS the edited file decides which bundle answers,
		# and which kb.py runs. Without this the hook is silent in every worktree.
		fdir=$(dirname -- "$f")
		[ -d "$fdir" ] || fdir="$SCRIPT_DIR"
		froot=$(git -C "$fdir" rev-parse --show-toplevel 2>/dev/null) || froot=""
		fkb="$KB"; fbase="$REPO_ROOT"
		if [ -n "$froot" ] && [ -f "$froot/scripts/knowledge/kb.py" ]; then
			fkb="$froot/scripts/knowledge/kb.py"; fbase="$froot"
		fi
		# kb.py routes on the path RELATIVE to the bundle's own root.
		rel="$f"
		case "$f" in
			"$fbase"/*) rel="${f#"$fbase"/}" ;;
		esac

		# </dev/null: never let kb.py eat the loop's own input stream.
		ROUTED=$(cd "$fbase" 2>/dev/null && $TIMEOUT python3 "$fkb" route "$rel" --json --limit 3 \
			</dev/null 2>/dev/null) || ROUTED=""
		[ -n "${ROUTED:-}" ] || continue
		printf '%s' "$ROUTED" \
			| $TIMEOUT python3 -c "$FORMAT_PY" "$rel" "$fbase" 2>/dev/null || true
	done
}) || BLOCK=""

# Nothing matched => print absolutely nothing (no JSON, no empty context).
[ -n "${BLOCK:-}" ] || exit 0
case "$BLOCK" in
	*[![:space:]]*) : ;;
	*) exit 0 ;;
esac

# --- emit the structured PostToolUse output -----------------------------------
# json.dumps does the escaping: concept descriptions contain quotes, apostrophes,
# backslashes, em-dashes and other non-ASCII. Never hand-roll this.
EMIT_PY='
import json, sys
try:
    text = sys.stdin.read()
except Exception:
    sys.exit(0)
if not text.strip():
    sys.exit(0)
try:
    sys.stdout.write(json.dumps({
        "hookSpecificOutput": {
            "hookEventName": "PostToolUse",
            "additionalContext": text.rstrip("\n"),
        }
    }, ensure_ascii=False) + "\n")
except Exception:
    sys.exit(0)
'

printf '%s\n' "$BLOCK" | $TIMEOUT python3 -c "$EMIT_PY" 2>/dev/null || true

exit 0
