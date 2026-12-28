#!/usr/bin/env bash
# .team/run_orchestrator.sh — one autoteam loop iteration (cron-driven, h24).
# Engine: headless `claude -p` executing the .team/orchestrator.md playbook
# (Agent dispatch in worktrees + gate + external validator + multi-round fix loop).
#
# Controls: .team/PAUSE (kill-switch) · flock single-flight · adaptive cooldown
# on Claude 5h-quota / out-of-credits. Logs to .team/journal/cron-orchestrator.log.
# Optional forced issue number as $1.
set -uo pipefail

# Single source of truth for every repo-specific value (identity, model, deploy, …).
source "$(dirname "$0")/autoteam.config.sh"

REPO="$AUTOTEAM_REPO"
BASE_BRANCH="${AUTOTEAM_BASE_BRANCH:-main}"
cd "$REPO" || exit 1
# cron's PATH lacks ~/.local/bin (where codex lives; claude is in /usr/bin). Add it
# so the gate's codex_review.sh and any local tool resolve under cron.
export PATH="$AUTOTEAM_PATH_PREPEND:$PATH"
LOG="$REPO/.team/journal/cron-orchestrator.log"
COOLDOWN="$REPO/.team/.cooldown"
mkdir -p "$REPO/.team/journal"
ts() { date -u +%FT%TZ; }
FORCE_ISSUE="${1:-}"

# Kill-switch
if [ -e "$REPO/.team/PAUSE" ]; then
	echo "$(ts) PAUSED: $(cat "$REPO/.team/PAUSE" 2>/dev/null)" >> "$LOG"; exit 0
fi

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

# NOTE: no worktree-count cap here — flock above already guarantees single-flight
# (one batch at a time; the next hourly fire skips while this one holds the lock).
# Counting `agent-*` worktrees was unreliable: prior-session worktrees inflate it.
# The K=3 batch limit is enforced inside the playbook.

git fetch origin --quiet 2>/dev/null || true
echo "$(ts) START engine=claude-p force_issue=${FORCE_ISSUE:-none}" >> "$LOG"

# Build the one-iteration prompt from the playbook.
PROMPT_FILE=$(mktemp)
{
	cat "$REPO/.team/orchestrator.md"
	echo ""
	echo "## EXECUTE NOW"
	echo "Run ONE batch iteration of the loop above, then stop. You are the orchestrator."
	echo "PICK up to K=$AUTOTEAM_K highest-priority, non-conflicting (disjoint file sets) $AUTOTEAM_BACKLOG_LABEL issues."
	echo "DISPATCH them as PARALLEL subagents via the Agent tool with isolation: worktree (agent"
	echo "definitions load from .claude/agents/). Then gate each item INDEPENDENTLY — don't block"
	echo "the batch on the slowest. Full gate incl. Codex (.team/codex_review.sh): CRITICAL/HIGH"
	echo "need Codex confirmation, fix MEDIUM/LOW directly. Merge ONLY through merge_pr.sh, run from"
	echo "the base branch as section 4 says, and never with 'gh pr merge' yourself."
	if [ -n "$FORCE_ISSUE" ]; then echo "FORCED: include GitHub issue #$FORCE_ISSUE in this batch."; fi
	echo "Finish when every picked item is at a terminal state (merged / human-required / no-converge)."
} > "$PROMPT_FILE"

RUNOUT=$(mktemp)
# Unattended: bypass permissions (no human to approve), bounded turns and bounded time. Without a
# time limit a hung run would hold the lock, and every later wake would skip in silence.
RUN_TIMEOUT="${AUTOTEAM_RUN_TIMEOUT:-7200}"
timeout -k 60 "$RUN_TIMEOUT" env -u CLAUDECODE claude -p "$(cat "$PROMPT_FILE")" \
	--permission-mode bypassPermissions \
	--model "$AUTOTEAM_MODEL" \
	--max-turns "$AUTOTEAM_MAX_TURNS" \
	--output-format text > "$RUNOUT" 2>&1
rc=$?
tail -c 4000 "$RUNOUT" >> "$LOG"
echo "" >> "$LOG"; echo "$(ts) CLAUDE END rc=$rc" >> "$LOG"
case "$rc" in 124|137) echo "$(ts) TIMEOUT: the run was stopped after ${RUN_TIMEOUT}s; its open PRs and worktrees are left as they are" >> "$LOG" ;; esac

# Adaptive cooldown — ONLY on a genuine BLOCK (the 5h plan window is exhausted).
# NOTE: the benign rate-limit event carries "overageStatus":"rejected" /
# "out_of_credits" even when "status":"allowed" (overage = paid spillover beyond
# the plan, which is simply off) — those strings must NOT trip a cooldown. We key
# strictly on real block signals.
if grep -qiE 'usage limit reached|usage limit (hit|exceeded)|Claude usage limit|"status":[[:space:]]*"rejected"|rate.?limit.*(exceeded|reached)|quota exceeded' "$RUNOUT"; then
	echo $(( $(date +%s) + AUTOTEAM_COOLDOWN_SECONDS )) > "$COOLDOWN"
	echo "$(ts) COOLDOWN set (+5h): genuine usage-limit BLOCK detected in run output" >> "$LOG"
fi
rm -f "$PROMPT_FILE" "$RUNOUT"

# ── Best-effort DEPLOY: if the base branch advanced and ff is clean, sync + restart ──
git fetch origin --quiet 2>/dev/null || true
if ! git merge-base --is-ancestor "origin/$BASE_BRANCH" "$BASE_BRANCH" 2>/dev/null; then
	if git merge-base --is-ancestor "$BASE_BRANCH" "origin/$BASE_BRANCH" 2>/dev/null; then
		if [ "$(git branch --show-current)" != "$BASE_BRANCH" ]; then
			echo "$(ts) DEPLOY SKIPPED: the checkout is not on $BASE_BRANCH" >> "$LOG"
		elif git merge --ff-only "origin/$BASE_BRANCH" >> "$LOG" 2>&1; then
			if autoteam_deploy >> "$LOG" 2>&1; then
				echo "$(ts) DEPLOYED: ff-sync + autoteam_deploy" >> "$LOG"
			else
				echo "$(ts) DEPLOY: code synced (ff) but restart needs manual deploy ('$AUTOTEAM_DEPLOY_HINT'; autoteam_deploy returned nonzero — e.g. no passwordless sudo)" >> "$LOG"
			fi
		else
			echo "$(ts) DEPLOY SKIPPED: ff-merge failed (dirty collision?) — manual sync needed" >> "$LOG"
		fi
	else
		echo "$(ts) DEPLOY SKIPPED: local $BASE_BRANCH not ff-able to origin/$BASE_BRANCH — manual reconcile" >> "$LOG"
	fi
fi
exit 0
