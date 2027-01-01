#!/usr/bin/env bash
# .team/pr_overlap.sh — is an open pull request already changing the files you are about to change?
# Two branches on the same file usually mean one of them is thrown away. Ask before starting.
#
# Usage: pr_overlap.sh <file>...        the files you plan to change (a name ending in / is a folder)
#        pr_overlap.sh --head <branch>  what that branch changes; its own pull request is not counted
#        pr_overlap.sh                  the same, for the current branch
# Exit:  0 = nobody else is on them · 1 = overlap, printed · 2 = could not check, which is not a 0
set -uo pipefail
# shellcheck disable=SC1091
source "$(dirname "$0")/autoteam.config.sh" || exit 2
B="${AUTOTEAM_BASE_BRANCH:-main}"; HEAD_NAME=""; MINE=""
cannot() { echo "pr_overlap: could not check: $*" >&2; exit 2; }
if [ $# -gt 0 ] && [ "$1" != --head ]; then
	MINE="$(printf '%s\n' "$@" | sed 's|^\./||')"
else
	HEAD_NAME="${2:-$(git branch --show-current)}"; [ -n "$HEAD_NAME" ] || cannot "no branch here, name one with --head"
	git fetch -q origin "$B" || cannot "git fetch failed"
	# The local branch first: it is what will be pushed. Never fall back to whatever is checked out.
	for r in "refs/heads/$HEAD_NAME" "refs/remotes/origin/$HEAD_NAME" ""; do
		[ -n "$r" ] || cannot "there is no branch $HEAD_NAME"
		git rev-parse -q --verify "$r^{commit}" >/dev/null && break
	done
	MINE="$(git diff -z --name-only --no-renames "origin/$B...$r" | tr "\0" "\n")" || cannot "cannot diff $HEAD_NAME"
fi
[ -n "$MINE" ] || { echo "pr_overlap: no file to compare"; exit 0; }

PRS="$(gh pr list --state open --limit 1000000 --json number,headRefName,title,changedFiles,files \
	--jq '.[] | [.number, .headRefName, .changedFiles, (.files | length), .title, (.files | map(.path) | join("//"))] | @tsv')" || cannot "gh pr list failed"
found=0
while IFS=$'\t' read -r n head total listed title files; do
	[ -n "$n" ] && [ "$head" != "$HEAD_NAME" ] || continue
	if [ "$total" -gt "$listed" ]; then   # gh stops at 100 files; a cut list would look like "no overlap"
		git fetch -q origin "$B" "pull/$n/head:refs/nightpack/overlap-$$" --force || cannot "cannot read all $total files of #$n"
		theirs="$(git diff -z --name-only --no-renames "origin/$B...refs/nightpack/overlap-$$" | tr "\0" "\n")" || cannot "cannot read #$n"
		git update-ref -d "refs/nightpack/overlap-$$"
	else theirs="${files//\/\//$'\n'}"; theirs="${theirs//\\\\/\\}"; fi   # @tsv doubles a backslash
	common="$(awk 'NR == FNR { if (/\/$/) dir[$0]; else file[$0]; next } $0 in file { print; next } { for (d in dir) if (index($0, d) == 1) { print; next } }' \
		<(printf '%s\n' "$MINE") <(printf '%s\n' "$theirs"))"
	[ -z "$common" ] || { found=1; printf '#%s %s (%s)\n' "$n" "$title" "$head"; sed 's/^/    /' <<< "$common"; }
done <<< "$PRS"
[ "$found" = 0 ] && { echo "pr_overlap: no open pull request touches these files"; exit 0; }
echo "Wait for it, build on its branch, or say in your pull request that yours replaces it."
exit 1
