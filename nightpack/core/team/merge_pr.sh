#!/usr/bin/env bash
# .team/merge_pr.sh — the only sanctioned way for the loop to merge a pull request.
#
# Whatever a model concluded, a PR merges only if every fact below checks out, and it merges
# exactly the commit that was tested and approved.
#
# Usage: merge_pr.sh <pr-number>     gate_runner.sh calls the copy that lives on the BASE branch.
# Exit:  0 = merged · 2 = usage · 3 = could not check, nothing merged · 4 = CI is red ·
#        5 = a person must merge (the PR gets the human label and a comment) · 6 = paused ·
#        7 = CI is still running, ask again later · 8 = never tested against the current base ·
#        9 = merged, but the base moved in the last second: what is there now was never tested ·
#        10 = the last night run failed, and this commit has not passed the night's tests
#
# GitHub can refuse a merge if the pull request moved, not if the base did. So the merge is checked
# afterwards. While .team/journal/unproven exists nothing is deployed, and gate_runner.sh tests the
# base itself. The mark is written before the merge: a crash in between leaves it there.
# With a GitHub merge queue, the merge comes later and GitHub tests the result itself: no mark.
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

INFO="$(gh pr view "$PR" --json headRefOid,baseRefName,state,headRefName,labels --jq '[.headRefOid, .baseRefName, .state, .headRefName, "," + ([.labels[].name] | join(",")) + ","] | join(" ")')" || cannot "gh pr view failed"
read -r SHA PR_BASE STATE HEAD_NAME LABELS <<< "$INFO"
low() { tr "[:upper:]" "[:lower:]" <<< "$1"; }; LABELS="$(low "$LABELS")"; HOLD="$(low "${AUTOTEAM_PAUSE_LABEL:-paused}")"   # GitHub label names ignore case
[ "$STATE" = OPEN ] || cannot "PR #$PR is ${STATE:-unknown}"
[ "$PR_BASE" = "$BRANCH" ] || cannot "PR #$PR targets $PR_BASE, not $BRANCH"
case "$LABELS" in *",$HOLD,"*) stop 6 "PR #$PR carries the ${AUTOTEAM_PAUSE_LABEL:-paused} label" ;; esac
git fetch -q origin "$BRANCH" "pull/$PR/head" || cannot "git fetch failed"

[ -e "$TEAM/journal/approvals/$SHA" ] || cannot "commit $SHA has no recorded approval (a push after the review needs a new review)"
# Before "was it tested on this base": while CI runs, a new test here would have to be done again.
CI="$(gh pr view "$PR" --json statusCheckRollup --jq '
	[.statusCheckRollup[]? | {n: (.name // .context), s: (if (.conclusion // "") != "" then .conclusion else (.state // .status // "") end)}
	 | select(.s | IN("SUCCESS","NEUTRAL","SKIPPED") | not)
	 | (if (.s | IN("","PENDING","EXPECTED","QUEUED","IN_PROGRESS","WAITING","REQUESTED")) then "running: " else "red: " end) + .n]
	| if length == 0 then "none pending" else join("\n") end')" || cannot "CI status unreadable"
[ -n "$CI" ] || cannot "CI status unreadable"
grep -q '^red: ' <<< "$CI" && stop 4 "CI is red: $(sed -n 's/^red: //p' <<< "$CI" | paste -sd',' -)"
grep -q '^running: ' <<< "$CI" && stop 7 "CI is running: $(sed -n 's/^running: //p' <<< "$CI" | paste -sd',' -)"
[ "$CI" = "none pending" ] || cannot "CI status unreadable"
# Nothing red is not the same as green: a skipped check, or one that never started, says nothing. These must have passed.
if [ -n "${AUTOTEAM_REQUIRED_CHECKS:-}" ]; then
	PASSED="$(gh pr view "$PR" --json statusCheckRollup --jq '"read", (.statusCheckRollup[]? | select((if (.conclusion // "") != "" then .conclusion else (.state // "") end) == "SUCCESS") | .name // .context)')" && [ -n "$PASSED" ] || cannot "CI status unreadable"
	while IFS= read -r c; do
		c="$(sed 's/^[[:space:]]*//; s/[[:space:]]*$//' <<< "$c")"
		[ -z "$c" ] || tail -n +2 <<< "$PASSED" | grep -qxF -- "$c" || stop 7 "the required check $c has not passed: it was skipped, or has not run"
	done < <(tr ',' '\n' <<< "$AUTOTEAM_REQUIRED_CHECKS")
fi

TESTED="$TEAM/journal/tested/$SHA"
ON="$(cat "$TESTED" 2>/dev/null)"
[ -n "$ON" ] && [ "$ON" = "$(git rev-parse "$BASE")" ] || stop 8 "commit $SHA was not tested on top of the current $BRANCH"

# The lane is computed again here, not taken from whoever called, and on what was tested: the merged result.
RESULT="$(git rev-parse -q --verify "$(cat "$TESTED.merged" 2>/dev/null)^{commit}")" || cannot "the result that was tested is not known any more"
LANE_OUT="$("$HERE/lane.sh" "$BASE" "$RESULT")" || cannot "lane.sh failed: $(sed -n 's/^WHY=//p' <<< "$LANE_OUT")"
LANE="$(sed -n 's/^LANE=//p' <<< "$LANE_OUT")"
if [ "$LANE" != 0 ] && grep -qx 'light lane' "$TEAM/journal/approvals/$SHA"; then
	cannot "commit $SHA was approved as light, and it is not"
fi
[ ! -e "$TEAM/journal/night-red" ] || [ "$(cat "$TESTED.night" 2>/dev/null)" = "$ON" ] || stop 10 "the last night run failed or is not finished, only what repairs it merges"

why=()
[[ "${AUTOTEAM_AUTOMERGE:-0}" =~ ^(1|all)$ ]] || why+=("automatic merging is off (AUTOTEAM_AUTOMERGE)")
case "$LABELS" in *",$(low "$HUMAN"),"*) why+=("it carries the $HUMAN label") ;; esac
if [ "$LANE" != 0 ] && [ "$LANE" != 1 ] && ! grep -qx ALONE=1 <<< "$LANE_OUT"; then
	while IFS= read -r w; do why+=("$w"); done < <(sed -n 's/^WHY=//p' <<< "$LANE_OUT")
	[ "${#why[@]}" -gt 0 ] || why+=("risk lane")
fi

if [ "${#why[@]}" -gt 0 ]; then
	printf 'A PERSON MUST MERGE PR #%s:\n' "$PR" >&2; printf '  - %s\n' "${why[@]}" >&2
	# The label is what stops the next pass from asking again. Without it, no comment either.
	gh pr edit "$PR" --add-label "$HUMAN" >/dev/null || { gh label create "$HUMAN" >/dev/null; gh pr edit "$PR" --add-label "$HUMAN" >/dev/null; } \
		|| cannot "PR #$PR needs a person, and cannot be labelled $HUMAN"
	gh pr comment "$PR" --body "The gate approved \`${SHA:0:12}\`, but a person must merge this:
$(printf -- '- %s\n' "${why[@]}")" >/dev/null || echo "WARNING: could not comment on PR #$PR" >&2
	exit 5
fi

gh pr ready "$PR" >/dev/null 2>&1 || true   # fails when it is not a draft
MARK="$TEAM/journal/unproven"; mine=0
exec 6>"$TEAM/.deploy.lock"   # until this script ends: nobody deploys between the merge and the check
flock -w "${AUTOTEAM_LOCK_WAIT:-60}" 6 || cannot "a deploy is running"
[ -e "$MARK" ] || { echo "$PR" > "$MARK" && mine=1; } || cannot "$MARK is not writable"
gh pr merge "$PR" --squash --match-head-commit "$SHA"; rc=$?
# Ask GitHub, not the exit code: with a merge queue, gh succeeds and nothing is merged yet.
after() { gh pr view "$PR" --json state,mergeCommit --jq '.state + " " + (.mergeCommit.oid // "")'; }
AFTER="$(after)"
# A request that timed out here may still be carried out there: ask once more before believing it was not.
[ "$rc" = 0 ] || [ "${AFTER%% *}" != OPEN ] || { sleep "${AUTOTEAM_RECHECK_WAIT:-10}"; AFTER="$(after)"; }
[ "${AFTER%% *}" != OPEN ] || [ "$mine" = 0 ] || rm -f "$MARK"   # no answer: it may be merged, the mark stays
[ "${AFTER%% *}" = MERGED ] || cannot "$([ "$rc" = 0 ] && echo "GitHub accepted the merge but has not done it (a merge queue?)" || echo "gh pr merge failed")"
# Not gh's --delete-branch: it also deletes the branch, and moves the checkout, on this machine.
git push -q --force-with-lease="refs/heads/$HEAD_NAME:$SHA" origin ":refs/heads/$HEAD_NAME" 2>/dev/null 6>&- 8>&- || true   # your hooks run here: they must not keep our locks
git fetch -q origin "$BRANCH" 6>&- 8>&-; UNDER="$(git rev-parse -q --verify "${AFTER#* }^1" 2>/dev/null)"
# The same base is not enough: somebody may have pushed, then merged by hand, while GitHub refused ours.
if [ "$UNDER" != "$ON" ] || [ "$(git rev-parse -q --verify "${AFTER#* }^{tree}")" != "$(git rev-parse "$RESULT^{tree}")" ]; then
	echo "$PR" > "$MARK"
	# Tests can prove the code again. They cannot stand in for the person who should have seen this one.
	if git -c core.quotePath=false diff --name-only --no-renames "${AFTER#* }^1" "${AFTER#* }" 2>/dev/null | grep -qiE '^"|^\.team/' && [ "$LANE_OUT" = "${LANE_OUT/.team\//}" ]; then
		echo "#$PR changed .team/ because $BRANCH moved during its merge. Read that change, then delete this file" > "$TEAM/PAUSE"
	fi
	echo "MERGED PR #$PR at $SHA, but the result is not the one that was tested (on ${UNDER:-an unknown commit}, tested on $ON)"; exit 9
fi
[ "$mine" = 0 ] || rm -f "$MARK"
# The proof of this very merge, for the morning page: what is on the base now is what was tested.
mkdir -p "$TEAM/journal/changes" && echo "$PR" > "$TEAM/journal/changes/${AFTER#* }.gate" || echo "WARNING: could not record the merge" >&2
echo "MERGED PR #$PR at $SHA"
