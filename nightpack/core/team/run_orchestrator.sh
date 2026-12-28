#!/usr/bin/env bash
# .team/run_orchestrator.sh — one autoteam loop iteration (cron-driven, h24).
# Engine: headless `claude -p` executing the .team/orchestrator.md playbook
# (dispatch in worktrees, internal review, hand-over to gate_runner.sh).
#
# Controls: .team/PAUSE (kill-switch) · flock single-flight · adaptive cooldown
# on Claude 5h-quota / out-of-credits. Logs to .team/journal/cron-orchestrator.log.
# Optional forced issue number as $1.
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

# Without its playbook the agent would only get "do one iteration", with every permission.
[ -s "$REPO/.team/orchestrator.md" ] || { echo "$(ts) ERROR: .team/orchestrator.md is missing, nothing started" >> "$LOG"; exit 1; }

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
	echo "definitions load from .claude/agents/). Then review and hand over each item INDEPENDENTLY:"
	echo "do not block the batch on the slowest. A pull request labelled gate:requested is handed over:"
	echo "never run the validation, the external reviewer, gate_runner.sh, merge_pr.sh or 'gh pr merge'"
	echo "yourself, and never wait for them."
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
	echo "$(ts) COOLDOWN set (+5h): genuine usage-limit BLOCK detected in run output" >> "$LOG"
fi
rm -f "$PROMPT_FILE" "$RUNOUT"

# ── Pick up whatever was merged since the last wake, by the gate runner or by a person.
"$REPO/.team/deploy.sh" 2>&1 | sed "s/^/$(ts) /" >> "$LOG"
exit 0
