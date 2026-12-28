#!/usr/bin/env bash
# .team/merge_pr.sh — the only sanctioned way for the loop to merge a pull request.
#
# Whatever a model concluded, a PR merges only if every fact below checks out, and it merges
# exactly the commit that was tested and approved.
#
# Usage: merge_pr.sh <pr-number>     gate_runner.sh calls the copy that lives on the BASE branch.
# Exit:  0 = merged · 2 = usage · 3 = could not check, nothing merged · 4 = CI is red ·
#        5 = a person must merge (the PR gets the human label and a comment) · 6 = paused ·
#        7 = CI is still running, ask again later · 8 = never tested against the current base
#
# What it cannot do: stop an agent that holds your gh credentials from calling `gh pr merge` by
# itself. Turn on branch protection for that.
set -uo pipefail
PR="${1:-}"
[[ "$PR" =~ ^[0-9]+$ ]] || { echo "usage: merge_pr.sh <pr-number>" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/autoteam.config.sh" || { echo "ERROR: no readable config next to $0" >&2; exit 3; }
BRANCH="${AUTOTEAM_BASE_BRANCH:-main}"; BASE="origin/$BRANCH"; HUMAN="${AUTOTEAM_HUMAN_LABEL:-human-required}"
stop() { echo "NOT MERGED: $2" >&2; exit "$1"; }
cannot() { stop 3 "could not check: $*"; }

GITDIR="$(git rev-parse --path-format=absolute --git-common-dir)" || cannot "not a git repository"
TEAM="$(dirname "$GITDIR")/.team"
[ -e "$TEAM/PAUSE" ] && stop 6 "paused ($(head -1 "$TEAM/PAUSE"))"

INFO="$(gh pr view "$PR" --json headRefOid,baseRefName,state,labels --jq '[.headRefOid, .baseRefName, .state, "," + ([.labels[].name] | join(",")) + ","] | join(" ")')" || cannot "gh pr view failed"
read -r SHA PR_BASE STATE LABELS <<< "$INFO"
[ "$STATE" = OPEN ] || cannot "PR #$PR is ${STATE:-unknown}"
[ "$PR_BASE" = "$BRANCH" ] || cannot "PR #$PR targets $PR_BASE, not $BRANCH"
case "$LABELS" in *",${AUTOTEAM_PAUSE_LABEL:-paused},"*) stop 6 "PR #$PR carries the ${AUTOTEAM_PAUSE_LABEL:-paused} label" ;; esac
git fetch -q origin "$BRANCH" "pull/$PR/head" || cannot "git fetch failed"

# The lane is computed again here, not taken from whoever called.
LANE_OUT="$("$HERE/lane.sh" "$BASE" "$SHA")" || cannot "lane.sh failed: $(sed -n 's/^WHY=//p' <<< "$LANE_OUT")"
LANE="$(sed -n 's/^LANE=//p' <<< "$LANE_OUT")"

[ -e "$TEAM/journal/approvals/$SHA" ] || cannot "commit $SHA has no recorded approval (a push after the review needs a new review)"
if [ "$LANE" != 0 ] && grep -qx 'light lane' "$TEAM/journal/approvals/$SHA"; then
	cannot "commit $SHA was approved as light, and it is not"
fi
TESTED="$TEAM/journal/tested/$SHA"
[ -e "$TESTED" ] && [ "$(cat "$TESTED")" = "$(git rev-parse "$BASE")" ] || stop 8 "commit $SHA was not tested on top of the current $BRANCH"

CHECKS="$(gh pr view "$PR" --json statusCheckRollup --jq '
	[.statusCheckRollup[]? | {n: (.name // .context), s: (if (.conclusion // "") != "" then .conclusion else (.state // .status // "") end)}
	 | select(.s | IN("SUCCESS","NEUTRAL","SKIPPED") | not)
	 | (if (.s | IN("","PENDING","EXPECTED","QUEUED","IN_PROGRESS","WAITING","REQUESTED")) then "running: " else "red: " end) + .n]
	| if length == 0 then "none pending" else join("\n") end')" || cannot "CI status unreadable"
[ -n "$CHECKS" ] || cannot "CI status unreadable"
grep -q '^red: ' <<< "$CHECKS" && stop 4 "CI is red: $(sed -n 's/^red: //p' <<< "$CHECKS" | paste -sd',')"
grep -q '^running: ' <<< "$CHECKS" && stop 7 "CI is running: $(sed -n 's/^running: //p' <<< "$CHECKS" | paste -sd',')"
[ "$CHECKS" = "none pending" ] || cannot "CI status unreadable"

why=()
[ "${AUTOTEAM_AUTOMERGE:-0}" = 1 ] || why+=("automatic merging is off (AUTOTEAM_AUTOMERGE)")
case "$LABELS" in *",$HUMAN,"*) why+=("it carries the $HUMAN label") ;; esac
if [ "$LANE" != 0 ] && [ "$LANE" != 1 ]; then
	while IFS= read -r w; do why+=("$w"); done < <(sed -n 's/^WHY=//p' <<< "$LANE_OUT")
	[ "${#why[@]}" -gt 0 ] || why+=("risk lane")
fi

if [ "${#why[@]}" -gt 0 ]; then
	printf 'A PERSON MUST MERGE PR #%s:\n' "$PR" >&2; printf '  - %s\n' "${why[@]}" >&2
	gh pr edit "$PR" --add-label "$HUMAN" >/dev/null || echo "WARNING: could not label PR #$PR" >&2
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
