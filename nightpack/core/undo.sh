#!/usr/bin/env bash
# undo.sh — take nightpack out of a repo: the loop off now, and a branch that puts back what the installation changed.
#
# Usage: undo.sh <repo> [--print]
#
# It removes this repo's cron lines, then reverts, on a branch of its own and in a worktree of its own, the commit that
# brought .nightpack.json into the base branch. You read that branch, open its pull request and merge it: nothing is
# changed on the base branch or in your checkout. What came later stays: a file of nightpack that somebody edited since is
# named as a conflict, never thrown away. Labels, issues and .team/journal/ stay too.
# Exit: 0 = done · 1 = refused or incomplete, it says why · 2 = usage
set -uo pipefail
REPO="$(git -C "${1:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null)" && [[ "${2:-}" =~ ^(--print)?$ ]] || { echo "usage: undo.sh <repo> [--print]" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"; g() { git -C "$REPO" "$@"; }
B="$(source "$REPO/.team/autoteam.config.sh" 2>/dev/null; echo "${AUTOTEAM_BASE_BRANCH:-}")"
[ -n "$B" ] || B="$(g symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||')"
g fetch -q origin "${B:-main}" || { echo "cannot fetch ${B:-main}" >&2; exit 1; }
SHA="$(g log --first-parent -m --diff-filter=A --format=%H "origin/${B:-main}" -- .nightpack.json | head -1)"
[ -n "$SHA" ] || { echo "no commit of ${B:-main} brought nightpack here: there is nothing to put back" >&2; exit 1; }
[ "$(g rev-parse --is-shallow-repository)" = false ] || { echo "this checkout has only a part of the history, so what was there before is not known: git fetch --unshallow, then again" >&2; exit 1; }
g rev-parse -q --verify "$SHA^" >/dev/null || { echo "$SHA has nothing before it: there is nothing to go back to" >&2; exit 1; }
echo "installed by: $(g log -1 --format='%h %s (%as)' "$SHA")"
echo "it changed:   $(g diff --name-only "$SHA^" "$SHA" | wc -l | tr -d ' ') files"
[ "${2:-}" != --print ] || { echo "would take the cron lines away, and revert it on the branch nightpack-undo"; exit 0; }
"$HERE/arm.sh" "$REPO" --disarm || exit 1
TREE="$(dirname "$REPO")/$(basename "$REPO")-nightpack-undo"
g worktree add -q -b nightpack-undo "$TREE" "origin/${B:-main}" || exit 1
main=(); [ "$(g rev-list --parents -n 1 "$SHA" | wc -w)" -le 2 ] || main=(-m 1)
if git -C "$TREE" revert --no-edit ${main[@]+"${main[@]}"} "$SHA" >/dev/null 2>&1; then
	echo "ready to read: $TREE, branch nightpack-undo. Push it and open its pull request"
else
	echo "edited since it was installed, yours to decide, in $TREE:"; git -C "$TREE" diff --name-only --diff-filter=U | sort -u
	echo "then: git -C $TREE revert --continue"; exit 1
fi
