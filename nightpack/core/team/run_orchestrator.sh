#!/usr/bin/env bash
# .team/run_orchestrator.sh — one autoteam loop iteration (cron-driven, h24).
# Engine: headless `claude -p` executing the .team/orchestrator.md playbook
# (dispatch in worktrees, internal review, hand-over to gate_runner.sh).
#
# Controls: .team/PAUSE (kill-switch) · flock single-flight · adaptive cooldown
# on Claude 5h-quota / out-of-credits. Logs to .team/journal/cron-orchestrator.log.
# Optional forced issue number as $1, or --campaign: only if a campaign is active (gate_runner.sh, when something moved).
set -uo pipefail

# Single source of truth for every repo-specific value (identity, model, deploy, …).
source "$(dirname "$0")/autoteam.config.sh"

REPO="$AUTOTEAM_REPO"
cd "$REPO" || exit 1
# cron's PATH lacks ~/.local/bin (where codex lives; claude is in /usr/bin). Add it
# so any local tool resolves under cron.
export PATH="$AUTOTEAM_PATH_PREPEND:$PATH"
LOG="$REPO/.team/journal/cron-orchestrator.log"
COOLDOWN="$REPO/.team/.cooldown"
mkdir -p "$REPO/.team/journal"
ts() { date -u +%FT%TZ; }
FORCE_ISSUE="${1:-}"; ONLY=0; [ "$FORCE_ISSUE" != --campaign ] || { FORCE_ISSUE=""; ONLY=1; }

# Kill-switch
if [ -e "$REPO/.team/PAUSE" ]; then
	echo "$(ts) PAUSED: $(cat "$REPO/.team/PAUSE" 2>/dev/null)" >> "$LOG"; exit 0
fi

# Only at the hours the owner chose. An issue named by hand is started at any hour.
hours() {
	[ -n "${AUTOTEAM_HOURS:-}" ] && [ -z "$FORCE_ISSUE" ] || return 0
	[[ "$AUTOTEAM_HOURS" =~ ^([01]?[0-9]|2[0-3])-([01]?[0-9]|2[0-4])$ ]] || { echo "$(ts) ERROR: AUTOTEAM_HOURS must look like 22-7, nothing starts" >> "$LOG"; return 1; }
	local from=$((10#${BASH_REMATCH[1]})) to=$((10#${BASH_REMATCH[2]})) h=$((10#$(date +%H)))
	if [ "$from" -lt "$to" ]; then [ "$h" -ge "$from" ] && [ "$h" -lt "$to" ]; else [ "$h" -ge "$from" ] || [ "$h" -lt "$to" ]; fi \
		|| { echo "$(ts) SKIP: outside the hours $AUTOTEAM_HOURS" >> "$LOG"; return 1; }
}

# Adaptive cooldown — after a quota/credit hit we back off until the reset.
if [ -e "$COOLDOWN" ]; then
	until=$(cat "$COOLDOWN" 2>/dev/null || echo 0); now=$(date +%s)
	if [ "${until:-0}" -gt "$now" ] 2>/dev/null; then
		echo "$(ts) SKIP: cooldown active until $(date -u -d "@$until" +%FT%TZ 2>/dev/null || echo "$until")" >> "$LOG"; exit 0
	fi
	rm -f "$COOLDOWN"
fi

# Single-flight
exec 9>"$REPO/.team/.orchestrator.lock"
if ! flock -n 9; then echo "$(ts) SKIP: previous iteration still running" >> "$LOG"; exit 0; fi
rm -f "$REPO/.team/journal/campaign/wake"   # gate_runner.sh asks again until somebody has looked

# NOTE: no worktree-count cap here — flock above already guarantees single-flight
# (one batch at a time; the next hourly fire skips while this one holds the lock).
# Counting `agent-*` worktrees was unreliable: prior-session worktrees inflate it.
# The K limit is enforced inside the playbook.

# What was merged meanwhile goes live at any hour.
hours || { "$REPO/.team/deploy.sh" 2>&1 | sed "s/^/$(ts) /" >> "$LOG"; exit 0; }

# Without its playbook the agent would only get "do one iteration", with every permission.
[ -s "$REPO/.team/orchestrator.md" ] || { echo "$(ts) ERROR: .team/orchestrator.md is missing, nothing started" >> "$LOG"; exit 1; }

# A campaign says what to do, whatever the labels say. It is asked even when nothing seems to wait:
# this is also what closes a wave and starts the next one.
if [ -n "$FORCE_ISSUE" ]; then
	python3 "$REPO/.team/wave.py" active 2>>"$LOG"
	[ $? = 3 ] || { echo "$(ts) REFUSED #$FORCE_ISSUE: a campaign is active, .team/wave.py stop ends it" >> "$LOG"; echo "a campaign is active: .team/wave.py stop ends it" >&2; exit 1; }
fi
BATCHES="$(python3 "$REPO/.team/wave.py" next 2>>"$LOG")"
case $? in
	0) CAMPAIGN=1 ;;
	3) CAMPAIGN=0; [ "$ONLY" = 0 ] || exit 0 ;;
	*) echo "$(ts) SKIP: the campaign could not be read, see above" >> "$LOG"; exit 1 ;;
esac
if [ "$CAMPAIGN" = 1 ]; then
	python3 "$REPO/.team/wave.py" status 2>&1 | sed "s/^/$(ts) /" >> "$LOG"
	if [ -z "$BATCHES" ]; then "$REPO/.team/deploy.sh" 2>&1 | sed "s/^/$(ts) /" >> "$LOG"; exit 0; fi
	# A review may have taken half an hour, and an agent of the gate may have hit the usage limit meanwhile.
	if [ -e "$REPO/.team/PAUSE" ] || [ "$(cat "$COOLDOWN" 2>/dev/null || echo 0)" -gt "$(date +%s)" ] 2>/dev/null; then
		python3 "$REPO/.team/wave.py" refund 2>>"$LOG"; echo "$(ts) SKIP: paused, or out of quota, since this wake began" >> "$LOG"; exit 0
	fi
fi

# Waking a model to hear that there is nothing to do is not free. An issue is waiting if it carries the
# label, no person has taken it, and no pull request handed to the gate closes it.
if [ -z "$FORCE_ISSUE" ] && [ "$CAMPAIGN" = 0 ]; then
	export L_HUMAN="$AUTOTEAM_HUMAN_LABEL" L_PAUSE="$AUTOTEAM_PAUSE_LABEL"   # read by jq, whatever characters they hold
	GONE='any(.labels[].name | ascii_downcase; . == (env.L_HUMAN | ascii_downcase) or . == (env.L_PAUSE | ascii_downcase))'
	CLOSES="$(grep -v '^#' "$REPO/.team/closes.jq")"; B="${AUTOTEAM_BASE_BRANCH:-main}"
	WANTED="$(gh issue list --label "$AUTOTEAM_BACKLOG_LABEL" --state open --limit 200 --json number,labels,stateReason \
			--jq ".[] | select($GONE | not) | \"\\(.number) \\(.stateReason // \"\")\"")" \
		&& TAKEN="$(gh pr list --state open --limit 200 --json labels,url,body,closingIssuesReferences \
			--jq ".[] | select($GONE or any(.labels[].name; startswith(\"gate:\"))) | $CLOSES[]")" \
		&& DEFAULT="$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)" \
		|| { echo "$(ts) SKIP: cannot read the issues and pull requests from GitHub" >> "$LOG"; exit 1; }
	# GitHub closes an issue only when its pull request reaches the default branch. On another base it
	# would stay open and be done again, so close it here, unless someone reopened it.
	if [ -n "$WANTED" ] && [ "$DEFAULT" != "$B" ]; then
		DONE="$(gh pr list --state merged --base "$B" --limit 200 --json url,body,closingIssuesReferences --jq ".[] | $CLOSES[]")" || exit 1
		while read -r n why; do
			[ "$why" != REOPENED ] && grep -qx "$n" <<< "$DONE" || continue
			gh issue close "$n" --comment "Its pull request is merged into \`$B\`." >/dev/null && echo "$(ts) CLOSED #$n: merged into $B" >> "$LOG"
			TAKEN="$TAKEN"$'\n'"$n"
		done <<< "$WANTED"
	fi
	WANTED="$(cut -d' ' -f1 <<< "$WANTED")"
	WAITING="$(grep -vxF -f <(printf '%s\n' "${TAKEN:-none}") <<< "$WANTED" | grep . | paste -sd' ' -)"
	if [ -z "$WAITING" ]; then
		echo "$(ts) IDLE: no issue labelled $AUTOTEAM_BACKLOG_LABEL is waiting" >> "$LOG"
		"$REPO/.team/deploy.sh" 2>&1 | sed "s/^/$(ts) /" >> "$LOG"; exit 0
	fi
	echo "$(ts) WAITING: $WAITING" >> "$LOG"
fi

hours || { [ "$CAMPAIGN" = 0 ] || python3 "$REPO/.team/wave.py" refund 2>>"$LOG"; exit 0; }   # what came before may have taken an hour
git fetch origin --quiet 2>/dev/null || true
echo "$(ts) START engine=claude-p force_issue=${FORCE_ISSUE:-none}" >> "$LOG"

# Build the one-iteration prompt from the playbook.
PROMPT_FILE=$(mktemp)
{
	cat "$REPO/.team/orchestrator.md"
	echo ""
	echo "## EXECUTE NOW"
	echo "Run ONE batch iteration of the loop above, then stop. You are the orchestrator."
	if [ "$CAMPAIGN" = 1 ]; then
		echo "A CAMPAIGN IS ACTIVE. Do exactly the batches below and no other issue, whatever its labels or priority. Do not PICK."
		echo "One batch = one doer = ONE pull request, whose body has a line 'Closes #n' for EACH issue of the batch. Write the hidden"
		echo "scenarios, when they are on, for every issue of the batch first. Where a pull request is named, that work was cut"
		echo "off: finish it there. Batches that would edit the same files: one after the other, not in parallel."
		printf '%s\n' "$BATCHES"
	else
		echo "PICK up to K=$AUTOTEAM_K highest-priority, non-conflicting (disjoint file sets) $AUTOTEAM_BACKLOG_LABEL issues."
	fi
	echo "DISPATCH them as PARALLEL subagents via the Agent tool with isolation: worktree (agent"
	echo "definitions load from .claude/agents/). Then review and hand over each item INDEPENDENTLY:"
	echo "do not block the batch on the slowest. A pull request labelled gate:requested is handed over:"
	echo "never run the validation, the external reviewer, gate_runner.sh, merge_pr.sh or 'gh pr merge'"
	echo "yourself, and never wait for them."
	if [ "${AUTOTEAM_AUTOMERGE:-0}" = all ] && [ -n "${AUTOTEAM_NIGHTLY_CMD:-}" ] && [ "${AUTOTEAM_MORNING:-0}" = 1 ]; then
		echo "Here the owner lets risky changes merge when they pass, and reviews them the next morning (AUTOTEAM_AUTOMERGE=all). So do"
		echo "not add $AUTOTEAM_HUMAN_LABEL only because a change belongs to one of the classes: say it in the pull request's body. Add it"
		echo "when the issue did not ask for that part, or when it cannot be undone (data deleted or rewritten, money, secrets)."
		echo "Tell this to each doer."
	fi
	if [ -n "$FORCE_ISSUE" ]; then echo "FORCED: include GitHub issue #$FORCE_ISSUE in this batch."; fi
	echo "Finish when every picked item is at a terminal state (handed to the gate / human-required / dropped)."
} > "$PROMPT_FILE"

RUNOUT=$(mktemp)
# Unattended: bypass permissions (no human to approve), bounded turns and bounded time. Without a
# time limit a hung run would hold the lock, and every later wake would skip in silence.
RUN_TIMEOUT="${AUTOTEAM_RUN_TIMEOUT:-7200}"
timeout -k 60 "$RUN_TIMEOUT" env -u CLAUDECODE claude -p "$(cat "$PROMPT_FILE")" \
	--permission-mode bypassPermissions \
	--model "$AUTOTEAM_MODEL" \
	--max-turns "$AUTOTEAM_MAX_TURNS" \
	--output-format text > "$RUNOUT" 2>&1 9>&-
rc=$?
tail -c 4000 "$RUNOUT" >> "$LOG"
echo "" >> "$LOG"; echo "$(ts) CLAUDE END rc=$rc" >> "$LOG"
case "$rc" in 124|137) echo "$(ts) TIMEOUT: the run was stopped after ${RUN_TIMEOUT}s; its open PRs and worktrees are left as they are" >> "$LOG" ;; esac

# Adaptive cooldown — ONLY on a genuine BLOCK (the 5h plan window is exhausted).
# NOTE: the benign rate-limit event carries "overageStatus":"rejected" /
# "out_of_credits" even when "status":"allowed" (overage = paid spillover beyond
# the plan, which is simply off) — those strings must NOT trip a cooldown. We key
# strictly on real block signals, and only when claude failed: a report may well talk about quotas.
if [ "$rc" != 0 ] && grep -qiE 'usage limit reached|usage limit (hit|exceeded)|Claude usage limit|"status":[[:space:]]*"rejected"|rate.?limit.*(exceeded|reached)|quota exceeded' "$RUNOUT"; then
	echo $(( $(date +%s) + AUTOTEAM_COOLDOWN_SECONDS )) > "$COOLDOWN"
	[ "$CAMPAIGN" = 0 ] || python3 "$REPO/.team/wave.py" cut 2>>"$LOG"
	echo "$(ts) COOLDOWN set (+5h): genuine usage-limit BLOCK detected in run output" >> "$LOG"
fi
rm -f "$PROMPT_FILE" "$RUNOUT"

# ── Pick up whatever was merged since the last wake, by the gate runner or by a person.
"$REPO/.team/deploy.sh" 2>&1 | sed "s/^/$(ts) /" >> "$LOG"
exit 0
