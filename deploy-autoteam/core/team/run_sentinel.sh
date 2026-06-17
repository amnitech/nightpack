#!/usr/bin/env bash
# .team/run_sentinel.sh — lightweight 24/7 health watchdog (cron-driven).
# Deterministic and cheap (no LLM): probes service health and trips the
# kill-switch (.team/PAUSE) on a hard failure, so a bad deploy halts the loop
# fast. Richer triage (clustering errors, opening issues, revert PRs) is the
# health-sentinel agent's job, run less frequently / on demand.
#
# Logs to .team/journal/cron-sentinel.log.
set -uo pipefail

# Single source of truth — repo identity, paths, labels, and autoteam_probe live here.
source "$(dirname "$0")/autoteam.config.sh"

REPO="$AUTOTEAM_REPO"
cd "$REPO" || exit 1
export PATH="$AUTOTEAM_PATH_PREPEND:$PATH"   # cron PATH lacks ~/.local/bin
LOG="$REPO/.team/journal/cron-sentinel.log"
mkdir -p "$REPO/.team/journal"
ts() { date -u +%FT%TZ; }

# If already paused, just note it and exit (don't fight an existing pause).
if [ -e "$REPO/.team/PAUSE" ]; then
	echo "$(ts) (already paused) $(cat "$REPO/.team/PAUSE" 2>/dev/null)" >> "$LOG"
	exit 0
fi

# The health probe (autoteam_probe) is the one repo-specific adapter — it lives in
# autoteam.config.sh and echoes a failure reason (empty string = healthy).

# Retry with grace before tripping: a real outage stays down across all
# attempts (trips), but a transient blip — e.g. the ~8s window of a deploy
# restart (orchestrator ff-sync, or a manual restart) landing on a sentinel
# tick — recovers within the retry window and does NOT trip the kill-switch.
# This is the exact false positive that halted the loop on 2026-06-05 22:15Z.
fail=""
for attempt in 1 2 3; do
	fail="$(autoteam_probe)"
	[ -z "$fail" ] && break
	[ "$attempt" -lt 3 ] && sleep 6
done

if [ -n "$fail" ]; then
	# Hard regression → trip the kill-switch so the loop stops dispatching.
	REASON="health-sentinel watchdog tripped $(ts): $fail"
	echo "$REASON" > "$REPO/.team/PAUSE"
	echo "$(ts) TRIP PAUSE: $fail" >> "$LOG"
	# Best-effort alert via gh (a tracked, visible signal for the operator).
	gh issue list --label "$AUTOTEAM_BACKLOG_LABEL" --search "health-sentinel watchdog in:title" --state open --json number --jq '.[0].number' 2>/dev/null | grep -q . || \
		gh issue create --label "$AUTOTEAM_BACKLOG_LABEL" --label P0 --title "health-sentinel watchdog tripped: $fail" \
			--body "The autoteam health watchdog halted the loop (.team/PAUSE set) at $(ts).\n\nFailure: $fail\n\nInvestigate, fix/deploy, then \`rm .team/PAUSE\` to resume. See .team/journal/cron-sentinel.log." >/dev/null 2>&1 || true
	exit 1
fi

echo "$(ts) OK autoteam_probe healthy" >> "$LOG"
exit 0
