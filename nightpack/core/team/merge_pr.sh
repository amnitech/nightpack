#!/usr/bin/env bash
# .team/merge_pr.sh — the only sanctioned way for the loop to merge a pull request.
#
# Whatever a model concluded, a PR merges only if every fact below checks out, and it merges
# exactly the commit that was tested and approved.
#
# Usage: merge_pr.sh <pr-number> [<sha>]   only if it is still at that commit. gate_runner.sh calls the copy that lives on the BASE branch.
#        merge_pr.sh --as-tested           merges nothing: 0 if what is tested can land as it is, without GitHub making another merge
# Exit:  0 = merged · 2 = usage · 3 = could not check, nothing merged · 4 = CI is red ·
#        5 = a person must merge (the PR gets the human label and a comment) · 6 = paused ·
#        7 = CI is still running, ask again later · 8 = never tested against the current base ·
#        9 = merged, but the base moved in the last second: what is there now was never tested ·
#        10 = the last night run failed, and this commit has not passed the night's tests
#
# What lands is the very commit that was tested: the gate has already made the merge, on top of the base. It
# is pushed without force, so git refuses it if the base moved meanwhile. GitHub then sees the pull request merged.
#
# A branch with protection rules, or a repo that does not allow merge commits, keeps its own way: GitHub makes the
# merge. It can refuse if the pull request moved, not if the base did. So that merge is checked afterwards. While .team/journal/unproven exists nothing is deployed, and gate_runner.sh tests the
# base itself. The mark is written before the merge: a crash in between leaves it there.
# With a GitHub merge queue, the merge comes later and GitHub tests the result itself: no mark.
#
# What it cannot do: stop an agent that holds your gh credentials from calling `gh pr merge` by
# itself. Turn on branch protection for that.
set -uo pipefail
PR="${1:-}"; [ "$PR" != --as-tested ] || PR=0
[[ "$PR" =~ ^[0-9]+$ ]] || { echo "usage: merge_pr.sh <pr-number>" >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/autoteam.config.sh" || { echo "ERROR: no readable config next to $0" >&2; exit 3; }
BRANCH="${AUTOTEAM_BASE_BRANCH:-main}"; BASE="origin/$BRANCH"; HUMAN="${AUTOTEAM_HUMAN_LABEL:-human-required}"
stop() { echo "NOT MERGED: $2" >&2; exit "$1"; }
cannot() { stop 3 "could not check: $*"; }

open_to_push() {  # does nothing stand on GitHub between a push and this branch? A rule there may ask for what only GitHub checks, and the owner's own login could push past it in silence
	local at="repos/{owner}/{repo}" b="${BRANCH//\//%2F}" rules
	[ "$(gh api "$at" --jq .allow_merge_commit 2>/dev/null)" = true ] && [ "$(gh api "$at/branches/$b" --jq .protected 2>/dev/null)" = false ] || return 1
	rules="$(gh api "$at/rules/branches/$b" --jq length 2>&1)"   # a plan without rules says so, and has none
	[ "$rules" = 0 ] || [[ "$rules" == *"Upgrade to GitHub"* ]]
}
[ "$PR" != 0 ] || { open_to_push; exit $?; }
fetch() { for _ in 1 2 3; do git fetch -q origin "$@" 6>&- 8>&- && return 0; sleep 1; done; return 1; }   # another change judged meanwhile may hold git's lock on the same name

GITDIR="$(git rev-parse --path-format=absolute --git-common-dir)" || cannot "not a git repository"
TEAM="$(dirname "$GITDIR")/.team"
[ -e "$TEAM/PAUSE" ] && stop 6 "paused ($(head -1 "$TEAM/PAUSE"))"

INFO="$(gh pr view "$PR" --json headRefOid,baseRefName,state,headRefName,labels --jq '[.headRefOid, .baseRefName, .state, .headRefName, "," + ([.labels[].name] | join(",")) + ","] | join(" ")')" || cannot "gh pr view failed"
read -r SHA PR_BASE STATE HEAD_NAME LABELS <<< "$INFO"
low() { tr "[:upper:]" "[:lower:]" <<< "$1"; }; LABELS="$(low "$LABELS")"; HOLD="$(low "${AUTOTEAM_PAUSE_LABEL:-paused}")"   # GitHub label names ignore case
[ -z "${2:-}" ] || [ "$2" = "$SHA" ] || stop 8 "PR #$PR has a new commit, $SHA: what was looked at is $2"
[ "$STATE" = OPEN ] || cannot "PR #$PR is ${STATE:-unknown}"
[ "$PR_BASE" = "$BRANCH" ] || cannot "PR #$PR targets $PR_BASE, not $BRANCH"
case "$LABELS" in *",$HOLD,"*) stop 6 "PR #$PR carries the ${AUTOTEAM_PAUSE_LABEL:-paused} label" ;; esac
fetch "$BRANCH" "pull/$PR/head" || cannot "git fetch failed"

was="$(cat "$TEAM/journal/tested/$SHA.merged" 2>/dev/null)"
[ -z "$was" ] || ! git merge-base --is-ancestor "$was" "$BASE" 2>/dev/null || cannot "it is already in $BRANCH, and GitHub does not show it as merged yet"
[ -e "$TEAM/journal/approvals/$SHA" ] || cannot "commit $SHA has no recorded approval (a push after the review needs a new review)"
# Before "was it tested on this base": while CI runs, a new test here would have to be done again.
# Read as data, never line by line: a branch chooses the names of its checks.
CI="$(gh pr view "$PR" --json statusCheckRollup,headRefOid --jq '{checks: .statusCheckRollup, head: .headRefOid} | tojson')" || cannot "CI status unreadable"
CI="$(AT="$SHA" REQUIRED="${AUTOTEAM_REQUIRED_CHECKS:-}" python3 -c '
import json, os, sys
red, running, passed, flows = [], [], {}, {}
said = json.loads(sys.argv[1])
if said.get("head") not in (None, os.environ["AT"]): print("8 it has a new commit, and these checks are about that one"); sys.exit()
for c in said["checks"] or []:
    name = " ".join((c.get("name") or c.get("context") or "?").split())
    said = c.get("conclusion") or c.get("state") or c.get("status") or ""
    if said in ("", "PENDING", "EXPECTED", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED"): running.append(name)
    elif said not in ("SUCCESS", "NEUTRAL", "SKIPPED"): red.append(name)
    # A check of a workflow is only known by both names. Its own could be anything, even "CI / build".
    flow = c.get("workflowName") or ""
    passed.setdefault("%s / %s" % (flow, name) if flow else name, []).append((flow, said == "SUCCESS"))
    if flow: flows.setdefault(name, set()).add(flow)
if red: print("4 CI is red: " + ", ".join(red)); sys.exit()
if running: print("7 CI is running: " + ", ".join(running)); sys.exit()
# Nothing red is not the same as green: a skipped check, or one that never started, says nothing.
for want in filter(None, (w.strip() for w in os.environ["REQUIRED"].split(","))):
    found = passed.get(want, [])
    if len({flow for flow, _ in found}) > 1: print("7 several workflows give the name %s" % want); sys.exit()
    if not found and want in flows: print("7 the check %s belongs to a workflow: AUTOTEAM_REQUIRED_CHECKS must say \"%s / %s\"" % (want, sorted(flows[want])[0], want)); sys.exit()
    if not found or not all(ok for _, ok in found): print("7 the required check %s has not passed: it was skipped, or has not run" % want); sys.exit()
print("0")' "$CI")" && [ -n "$CI" ] || cannot "CI status unreadable"
[ "$CI" = 0 ] || stop "${CI%% *}" "${CI#* }"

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
[ ! -s "$TEAM/journal/blind" ] || why+=("last night a break put on purpose went through the checks ($(cut -f1,2 "$TEAM/journal/blind" | tr '\t' ' ')), so their green says less")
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
# What merges is written down for the morning. Written before, renamed after: a full disk is found out while nothing is merged yet.
mkdir -p "$TEAM/journal/changes" && NOTE="$(mktemp "$TEAM/journal/changes/.merging.XXXXXX")" && echo "$PR" > "$NOTE" \
	|| { rm -f "${NOTE:-}"; cannot "$TEAM/journal/changes is not writable: nobody would read about this merge"; }
trap 'rm -f "$NOTE"' EXIT
drop_branch() {  # Not gh's --delete-branch: it also deletes the branch, and moves the checkout, on this machine.
	git push -q --force-with-lease="refs/heads/$HEAD_NAME:$SHA" origin ":refs/heads/$HEAD_NAME" 2>/dev/null 6>&- 8>&- || true   # your hooks run here: they must not keep our locks
}
push=0; [ "$(git rev-parse -q --verify "$RESULT^1") $(git rev-parse -q --verify "$RESULT^2")" != "$ON $SHA" ] || ! open_to_push || push=1
# The locks and the questions above may have taken a while: does all this still hold?
now="$(gh pr view "$PR" --json headRefOid,baseRefName,state,isDraft,labels --jq '[.headRefOid, .baseRefName, .state, (.isDraft | tostring), "," + ([.labels[].name] | join(",")) + ","] | join(" ")')" || cannot "gh pr view failed"
[ ! -e "$TEAM/PAUSE" ] || stop 6 "paused"
[[ "$now" == "$SHA $BRANCH OPEN false "* ]] || cannot "PR #$PR changed meanwhile, or is a draft"
case "$(low "$now")" in *",$HOLD,"*|*",$(low "$HUMAN"),"*) cannot "PR #$PR was labelled meanwhile" ;; esac
if [ "$push" = 1 ]; then
	# The proof, for the morning page. Under the name of a commit that is nowhere yet: it says nothing unless that one lands, and a crash cannot lose it.
	PROOF="$TEAM/journal/changes/$RESULT.gate"; mv "$NOTE" "$PROOF" || cannot "could not record the merge"
	# Only on the very base it was tested on. No hook of this machine: they guard what a person types, and GitHub's own merge never ran them either.
	git -c core.hooksPath=/dev/null push -q --force-with-lease="refs/heads/$BRANCH:$ON" origin "$RESULT:refs/heads/$BRANCH" 6>&- 8>&-; rc=$?
	# The answer may get lost, the push not: what the base holds decides.
	fetch "$BRANCH" || cannot "the push ended with $rc, and the base cannot be read"
	if git merge-base --is-ancestor "$RESULT" "$BASE"; then
		# GitHub needs a moment to see it. Without the branch it would call it closed, not merged.
		for pause in 1 2 3 5 10 20 0; do   # mostly two seconds
			now="$(gh pr view "$PR" --json state --jq .state)"; [ "$now" != MERGED ] || break
			sleep "$(( pause < ${AUTOTEAM_RECHECK_WAIT:-20} ? pause : ${AUTOTEAM_RECHECK_WAIT:-20} ))"
		done
		if [ "$now" = MERGED ]; then drop_branch; else echo "WARNING: PR #$PR is in $BRANCH, and GitHub does not show it as merged: a commit pushed meanwhile, or GitHub is late" >&2; fi
		echo "MERGED PR #$PR at $SHA"; exit 0
	fi
	mv "$PROOF" "$NOTE"
	[ "$(git rev-parse "$BASE")" = "$ON" ] || stop 8 "$BRANCH moved during the merge, which git refused"
	echo "this login cannot push to $BRANCH: GitHub merges it" >&2
fi
[ -e "$MARK" ] || { echo "$PR" > "$MARK" && mine=1; } || cannot "$MARK is not writable"
gh pr merge "$PR" --squash --match-head-commit "$SHA"; rc=$?
# Ask GitHub, not the exit code: with a merge queue, gh succeeds and nothing is merged yet.
after() { gh pr view "$PR" --json state,mergeCommit --jq '.state + " " + (.mergeCommit.oid // "")'; }
AFTER="$(after)"
# A request that timed out here may still be carried out there: ask once more before believing it was not.
[ "$rc" = 0 ] || [ "${AFTER%% *}" != OPEN ] || { sleep "${AUTOTEAM_RECHECK_WAIT:-10}"; AFTER="$(after)"; }
[ "${AFTER%% *}" != OPEN ] || [ "$mine" = 0 ] || rm -f "$MARK"   # no answer: it may be merged, the mark stays
[ "${AFTER%% *}" = MERGED ] || cannot "$([ "$rc" = 0 ] && echo "GitHub accepted the merge but has not done it (a merge queue?)" || echo "gh pr merge failed")"
drop_branch
fetch "$BRANCH"; UNDER="$(git rev-parse -q --verify "${AFTER#* }^1" 2>/dev/null)"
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
mv "$NOTE" "$TEAM/journal/changes/${AFTER#* }.gate" || echo "WARNING: could not record the merge" >&2
echo "MERGED PR #$PR at $SHA"
