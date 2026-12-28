#!/usr/bin/env bash
# install.sh — make the /nightpack skill available to Claude Code by symlinking it into a
# skills directory. The symlink keeps THIS repo the single source of truth (edits here, used there).
#
# Usage:
#   ./install.sh                 # global: ~/.claude/skills/nightpack
#   ./install.sh <target-repo>   # project: <target-repo>/.claude/skills/nightpack
#   ./install.sh --tools <repo>  # no loop: copies the skills, the agents and the knowledge bundle
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/nightpack"
[ -d "$SRC" ] || { echo "ERROR: $SRC not found — run from the nightpack repo root." >&2; exit 1; }

if [ "${1:-}" = --tools ]; then
	shift; exec python3 "$SRC/core/install.py" "${1:?usage: ./install.sh --tools <repo>}" knowledge skills agents
fi

if [ $# -ge 1 ]; then
	DEST_DIR="$1/.claude/skills"
else
	DEST_DIR="$HOME/.claude/skills"
fi
DEST="$DEST_DIR/nightpack"

mkdir -p "$DEST_DIR"
if [ -e "$DEST" ] && [ ! -L "$DEST" ]; then
	echo "ERROR: $DEST exists and is not a symlink — refusing to overwrite a real directory." >&2
	echo "       Move it aside, then re-run." >&2
	exit 1
fi
ln -sfn "$SRC" "$DEST"
# The link only means something on this machine: keep it out of the repo's commits, without touching .gitignore.
if [ $# -ge 1 ] && EXCLUDE="$(git -C "$1" rev-parse --path-format=absolute --git-path info/exclude 2>/dev/null)"; then
	mkdir -p "$(dirname "$EXCLUDE")"; grep -qxF '/.claude/skills/nightpack' "$EXCLUDE" 2>/dev/null || echo '/.claude/skills/nightpack' >> "$EXCLUDE"
fi
echo "Linked: $DEST -> $SRC"
echo "Invoke it inside a target repo with: /nightpack"
