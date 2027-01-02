#!/usr/bin/env bash
# arm.sh — turn the night loop on, or off, for a repo whose .team/ is ready.
#
# Usage: arm.sh <repo> --print    check everything, show what would be installed, change nothing
#        arm.sh <repo>            check, create the labels, prove the kill-switch, install the cron lines
#        arm.sh <repo> --disarm   remove this repo's cron lines, and only those
#
# Running it twice changes nothing. Other cron entries are kept as they are, including those of
# another repo that runs the same loop. Exit: 0 = done · 1 = blocked, nothing was armed · 2 = usage
set -uo pipefail
REPO="$(git -C "${1:-/nonexistent}" rev-parse --show-toplevel 2>/dev/null)" || { echo "usage: arm.sh <repo> [--print | --disarm]" >&2; exit 2; }
MODE="${2:-}"; case "$MODE" in ""|--print|--disarm) ;; *) echo "unknown option: $MODE" >&2; exit 2 ;; esac
TEAM="$REPO/.team"; blocked=0
block() { echo "BLOCKED: $*" >&2; blocked=1; }

command -v crontab >/dev/null || { echo "BLOCKED: no crontab command on this machine" >&2; exit 1; }
# An unreadable crontab is not an empty one: writing over it would lose it.
CUR="$(crontab -l 2>&1)" || { grep -qi 'no crontab' <<< "$CUR" || { echo "BLOCKED: cannot read the crontab: $CUR" >&2; exit 1; }; CUR=""; }
JOBS="run_orchestrator.sh gate_runner.sh run_sentinel.sh"
# The path may be written plain or escaped (it has spaces), and ends there.
# Ours is a line that runs it: not a comment, and not another command that only names it.
mine() {  # job [-v | -q], crontab on stdin
	J1="$TEAM/$1" J2="$(printf %q "$TEAM/$1")" HOW="${2:-}" awk '
		function starts(c, p, e) { if (substr(c, 1, length(p)) != p) return 0; e = substr(c, length(p) + 1, 1); return e == "" || index(" \t>;\"\047", e) }
		{ c = $0; m = 0
		  if (sub(/^[ \t]*(@[a-z]+|[^ \t#=@]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+)[ \t]+/, "", c)) {
			while (sub(/^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+/, "", c)) ; sub(/^((\/usr)?\/bin\/)?(ba)?sh[ \t]+/, "", c); sub(/^["\047]/, "", c)
			m = starts(c, ENVIRON["J1"]) || starts(c, ENVIRON["J2"]) }
		  if (m) found = 1; if (ENVIRON["HOW"] == "-v" ? !m : ENVIRON["HOW"] == "" && m) print }
		END { exit ENVIRON["HOW"] == "-v" ? 0 : !found }'
}
line() {  # job -> its cron line
	local when log; case "$1" in
		run_orchestrator.sh) when="0 * * * *"    log=cron-orchestrator.log ;;
		gate_runner.sh)      when="*/5 * * * *"  log=cron-gate.log ;;
		run_sentinel.sh)     when="*/15 * * * *" log=cron-sentinel.log ;;
	esac
	printf '%s %q >> %q 2>&1' "$when" "$TEAM/$1" "$TEAM/journal/$log"
}

if [ "$MODE" = --disarm ]; then
	NEW="$CUR"; for j in $JOBS; do NEW="$(mine "$j" -v <<< "$NEW")"; done
	[ "$NEW" = "$CUR" ] && { echo "already off: no cron line for $REPO"; exit 0; }
	printf '%s\n' "$NEW" | crontab - && echo "off: the cron lines of $REPO are gone. A run already started will finish; touch $TEAM/PAUSE to stop its merges."
	exit $?
fi

# ── Every reason not to start, all at once.
[ -f "$TEAM/autoteam.config.sh" ] || { block "$TEAM/autoteam.config.sh does not exist, set the repo up first"; exit 1; }
# shellcheck disable=SC1091
source "$TEAM/autoteam.config.sh" || { block "$TEAM/autoteam.config.sh does not load"; exit 1; }
[ "$AUTOTEAM_REPO" = "$REPO" ] || block "the config is for $AUTOTEAM_REPO, not for $REPO"
export PATH="${AUTOTEAM_PATH_PREPEND:+$AUTOTEAM_PATH_PREPEND:}$PATH"
case "${AUTOTEAM_VALIDATE_CMD:-}" in /*) [ -x "${AUTOTEAM_VALIDATE_CMD%% *}" ] || block "AUTOTEAM_VALIDATE_CMD must be a shell command, and '$AUTOTEAM_VALIDATE_CMD' is not one: no model runs the gate" ;; esac
B="${AUTOTEAM_BASE_BRANCH:-main}"; V="${AUTOTEAM_VALIDATOR_CMD:-codex exec -s read-only}"
case "${AUTOTEAM_VALIDATE_CMD:-}" in ""|true|:|*"<"*">"*|"echo "*) block "AUTOTEAM_VALIDATE_CMD checks nothing: '${AUTOTEAM_VALIDATE_CMD:-}'" ;; esac
# Asked as cron will ask: your terminal has a longer PATH, an ssh agent, tokens, an unlocked keyring.
as_cron() { env -i HOME="$HOME" LOGNAME="${LOGNAME:-$(id -un)}" SHELL=/bin/sh PATH="${AUTOTEAM_PATH_PREPEND:+$AUTOTEAM_PATH_PREPEND:}/usr/bin:/bin" "$@" </dev/null; }
for c in git gh claude flock timeout python3 "${V%% *}"; do
	as_cron sh -c 'command -v "$1"' _ "$c" >/dev/null || block "cron will not find '$c': install it, or add its folder to AUTOTEAM_PATH_PREPEND$(p="$(command -v "$c")" && echo " (here it is in $(dirname "$p"))")"
done
as_cron gh auth status >/dev/null 2>&1 || block "gh is not signed in from cron: run 'gh auth login' (with --insecure-storage if your keyring is locked when you are away)"
as_cron env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes" git -C "$REPO" fetch -q origin "$B" || block "cannot fetch $B from cron: use an https remote with 'gh auth setup-git', or an ssh key that needs no agent"
for f in autoteam.config.sh gate_runner.sh lane.sh codex_review.sh merge_pr.sh control.py limit.py usage.py knowledge.py deploy.sh holdout.sh closes.jq fix_prompt.md packet_prompt.md; do
	git -C "$REPO" show "origin/$B:.team/$f" 2>/dev/null | cmp -s - "$TEAM/$f" || block ".team/$f is not on $B as it is here: the gate runs from there, commit and push it first"
done
[ -z "${AUTOTEAM_NIGHTLY_CMD:-}" ] || date -d "${AUTOTEAM_NIGHT_AT:-02:00}" >/dev/null 2>&1 || block "AUTOTEAM_NIGHT_AT is not a time: '$AUTOTEAM_NIGHT_AT'"
[ "${AUTOTEAM_AUTOMERGE:-0}" != all ] || { [ -n "${AUTOTEAM_NIGHTLY_CMD:-}" ] && [ "${AUTOTEAM_MORNING:-0}" = 1 ]; } || block "AUTOTEAM_AUTOMERGE=all needs AUTOTEAM_NIGHTLY_CMD and AUTOTEAM_MORNING=1: nobody reviews before, so something has to test at night and you have to be told in the morning"
ADD=""; for j in $JOBS; do mine "$j" -q <<< "$CUR" || ADD+="$(line "$j")"$'\n'; done
# Nothing starts on a promise nobody tried. A loop that already runs is not stopped by it: an update adds what is missing.
if ! mine run_orchestrator.sh -q <<< "$CUR"; then
	READY="$(PYTHONDONTWRITEBYTECODE=1 python3 "$(dirname "$0")/steps.py" "$REPO" ready 2>&1)" || block "nothing shows that the loop works here: ${READY#REFUSED: }"
fi
[ "$blocked" = 0 ] || exit 1
case "${AUTOTEAM_AUTOMERGE:-0}" in
	1)   echo "merging: ON, for what passes every check. Risky changes wait for a person" ;;
	all) echo "merging: ON, for everything that passes every check, risky changes included. Only .team/ and the $AUTOTEAM_HUMAN_LABEL label wait for a person" ;;
	*)   echo "merging: off, every pull request waits for a person" ;;
esac
[ "${AUTOTEAM_AUTOMERGE:-0}" = 0 ] || [ -z "${AUTOTEAM_MERGE_PATHS:-}" ] || echo "         but only changes to $AUTOTEAM_MERGE_PATHS: the checks were seen to stop a break there"
echo "night run: $([ -n "${AUTOTEAM_NIGHTLY_CMD:-}" ] && echo "at ${AUTOTEAM_NIGHT_AT:-02:00}, and a first one now" || echo "off, only the checks of each pull request run (AUTOTEAM_NIGHTLY_CMD)")"
if [ "$MODE" = --print ]; then
	echo "every check passes"; [ -n "$ADD" ] && printf 'would add to your crontab:\n%s' "$ADD" || echo "the cron lines are already there"; exit 0
fi

echo "labels"
for s in "$AUTOTEAM_BACKLOG_LABEL|0E8A16|the loop may work on this" "$AUTOTEAM_HUMAN_LABEL|D93F0B|a person must decide" \
	"$AUTOTEAM_PAUSE_LABEL|FBCA04|the loop leaves this alone" "P0|B60205|priority 0, highest" "P1|D93F0B|priority 1" "P2|FBCA04|priority 2" "P3|0E8A16|priority 3, lowest"; do
	IFS='|' read -r name color desc <<< "$s"
	out="$(gh label create "$name" --color "$color" --description "$desc" 2>&1)" && echo "  + $name" || { grep -qi 'already exists' <<< "$out" && echo "  kept yours: $name" || { echo "BLOCKED: label $name: $out" >&2; exit 1; }; }
done

# ── A loop that cannot be stopped is worse than no loop: prove the brake before starting.
mkdir -p "$TEAM/journal"; had=1; [ -e "$TEAM/PAUSE" ] || { had=0; echo "arm.sh is testing the kill-switch" > "$TEAM/PAUSE"; }
# While it is tested, hold the loop's own locks: if the brake is broken, a wake stops at the lock
# instead of really starting. (If a wake is running right now, it holds them itself.)
exec 5>"$TEAM/.orchestrator.lock" 6>"$TEAM/.gate.lock" 7>"$TEAM/.fix.lock"; flock -n 5; flock -n 6; flock -n 7
OLOG="$TEAM/journal/cron-orchestrator.log"; was="$(grep -c PAUSED "$OLOG" 2>/dev/null)"
bash "$TEAM/run_orchestrator.sh" >/dev/null 2>&1 5>&- 6>&- 7>&- && [ "$(grep -c PAUSED "$OLOG" 2>/dev/null)" -gt "${was:-0}" ] \
	&& out="$(bash "$TEAM/gate_runner.sh" 2>&1 5>&- 6>&- 7>&-)" && [[ "$out" == *PAUSED* ]]; rc=$?
exec 5>&- 6>&- 7>&-; [ "$had" = 1 ] || rm -f "$TEAM/PAUSE"
[ "$rc" = 0 ] || { echo "BLOCKED: .team/PAUSE did not stop the loop, nothing was installed" >&2; exit 1; }
echo "kill-switch: works"

if [ -z "$ADD" ]; then echo "cron: already there"
else
	{ [ -z "$CUR" ] || printf '%s\n' "$CUR"; printf '%s' "$ADD"; } | crontab - || { echo "BLOCKED: could not write the crontab" >&2; exit 1; }
	printf 'cron:\n%s' "$ADD"
fi
[ "$had" = 0 ] || echo "NOTE: $TEAM/PAUSE was already there and still is: the loop stays asleep until you remove it."
echo "ARMED. Stop: touch $TEAM/PAUSE   Watch: $TEAM/gate_runner.sh --status   Remove: arm.sh $REPO --disarm"
