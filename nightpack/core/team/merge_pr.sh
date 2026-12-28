#!/usr/bin/env bash
# .team/merge_pr.sh — the only sanctioned way for the loop to merge a pull request.
#
# The playbook is read by a model; this file is not. Whatever the model concluded, a PR merges
# only if every fact below checks out, and it merges exactly the commit that was approved.
#
# Usage: merge_pr.sh <pr-number>     Run the copy that lives on the BASE branch, like codex_review.sh.
# Exit:  0 = merged · 2 = usage · 3 = could not check, nothing merged (retry, then escalate) ·
#        5 = a person must merge (the PR gets the human label and a comment) · 6 = paused
#
# What it cannot do: stop an agent that holds your gh credentials from calling `gh pr merge` by
# itself. Turn on branch protection for that.
set -uo pipefail
PR="${1:-}"
[[ "$PR" =~ ^[0-9]+$ ]] || { echo "usage: merge_pr.sh <pr-number>" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/autoteam.config.sh" || { echo "ERROR: no readable config next to $0" >&2; exit 3; }
BRANCH="${AUTOTEAM_BASE_BRANCH:-main}"; BASE="origin/$BRANCH"
cannot() { echo "NOT MERGED, could not check: $*" >&2; exit 3; }

GITDIR="$(git rev-parse --path-format=absolute --git-common-dir)" || cannot "not a git repository"
TEAM="$(dirname "$GITDIR")/.team"
[ -e "$TEAM/PAUSE" ] && { echo "NOT MERGED: paused ($(head -1 "$TEAM/PAUSE"))" >&2; exit 6; }

INFO="$(gh pr view "$PR" --json headRefOid,baseRefName,state --jq '[.headRefOid,.baseRefName,.state]|join(" ")')" || cannot "gh pr view failed"
read -r SHA PR_BASE STATE <<< "$INFO"
[ "$STATE" = OPEN ] || cannot "PR #$PR is ${STATE:-unknown}"
[ "$PR_BASE" = "$BRANCH" ] || cannot "PR #$PR targets $PR_BASE, not $BRANCH"
[ -e "$TEAM/journal/approvals/$SHA" ] || cannot "commit $SHA has no recorded approval (a push after the review needs a new review)"
CHECKS="$(gh pr view "$PR" --json statusCheckRollup --jq '[.statusCheckRollup[]? | select(((.conclusion // .state // "") | IN("SUCCESS","NEUTRAL","SKIPPED")) | not) | (.name // .context)] | join(", ")')" || cannot "CI status unreadable"
[ -z "$CHECKS" ] || cannot "checks not green: $CHECKS"

git fetch -q origin "$BRANCH" "pull/$PR/head" || cannot "git fetch failed"
RANGE="$BASE...$SHA"
CHANGED="$(git diff --name-only --no-renames "$RANGE")" || cannot "diff failed"
[ -n "$CHANGED" ] || cannot "empty diff"
DELETED="$(git diff --name-only --no-renames --diff-filter=D "$RANGE")" || cannot "diff failed"
# Counted on the patch: --numstat reports no lines at all for a file marked -diff in .gitattributes.
N_LINES="$(git diff -U0 --text --no-renames --no-ext-diff --no-textconv "$RANGE" \
	| awk '/^diff --git /{h=1} /^@@/{h=0; next} !h && /^[+-]/{n++} END{print n+0}')" || cannot "diff failed"
MAX="${AUTOTEAM_MAX_DIFF_LINES:-400}"; [[ "$MAX" =~ ^[0-9]+$ ]] || cannot "AUTOTEAM_MAX_DIFF_LINES is not a number"

why=()
[ "${AUTOTEAM_AUTOMERGE:-0}" = 1 ] || why+=("automatic merging is off (AUTOTEAM_AUTOMERGE)")
if [ -n "${AUTOTEAM_SENSITIVE_PATHS:-}" ]; then
	HIT="$(grep -iE -- "$AUTOTEAM_SENSITIVE_PATHS" <<< "$CHANGED")"; rc=$?
	[ "$rc" -le 1 ] || cannot "AUTOTEAM_SENSITIVE_PATHS is not a valid regex"
	[ -z "$HIT" ] || why+=("sensitive path: $(paste -sd' ' <<< "$HIT")")
fi
[ -z "$DELETED" ] || why+=("deletes or renames: $(paste -sd' ' <<< "$DELETED")")
[ "$N_LINES" -le "$MAX" ] || why+=("$N_LINES changed lines, more than $MAX")

if [ "${#why[@]}" -gt 0 ]; then
	printf 'A PERSON MUST MERGE PR #%s:\n' "$PR" >&2; printf '  - %s\n' "${why[@]}" >&2
	gh pr edit "$PR" --add-label "${AUTOTEAM_HUMAN_LABEL:-human-required}" >/dev/null || echo "WARNING: could not label PR #$PR" >&2
	gh pr comment "$PR" --body "The gate approved \`${SHA:0:12}\`, but a person must merge this:
$(printf -- '- %s\n' "${why[@]}")" >/dev/null || echo "WARNING: could not comment on PR #$PR" >&2
	exit 5
fi

gh pr ready "$PR" >/dev/null 2>&1 || true   # fails when it is not a draft
gh pr merge "$PR" --squash --delete-branch --match-head-commit "$SHA" || {
	# The merge can succeed and the local branch cleanup fail: ask GitHub, not the exit code.
	[ "$(gh pr view "$PR" --json state --jq .state)" = MERGED ] || cannot "gh pr merge failed"
}
echo "MERGED PR #$PR at $SHA"
