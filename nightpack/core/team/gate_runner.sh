#!/usr/bin/env bash
# .team/gate_runner.sh — plays the merge gate, outside any agent's turn. No model decides here.
#
# An agent that waits for a gate pays for the wait, can be cut off in the middle, and is the wrong
# judge of its own work. So a doer stops at its pull request and labels it gate:requested. This
# script does the rest. Cron starts it every five minutes; it then goes on until nothing is waiting:
#
#   gate:requested ──> gate:running ──> gate:green ────────────> merge_pr.sh merges, or a person does
#                                  ├──> gate:changes-required ─> gate:fixing ──> gate:requested
#                                  └──> gate:unavailable ──────> asked again later, on its own
#
#   green             merges cleanly, passes your checks on top of the current base, and is approved
#   changes-required  a real problem. A fresh agent gets AUTOTEAM_FIX_ROUNDS attempts, then a person
#   unavailable       the gate could not run: reviewer down, timeout. Never a green, and never blamed
#                     on the pull request. Three retries, then a person. When the base branch itself
#                     is broken, it waits for the base to move
#
# The human label takes a pull request away from the runner: no fix, no merge. The pause label also
# stops the gate. A push to a judged pull request sends it back to the queue. Forks are refused:
# gating one would run a stranger's code on this machine.
#
# Usage: gate_runner.sh              until nothing is waiting (cron)
#        gate_runner.sh --step       one step only: at most one gate, and one agent
#        gate_runner.sh --once <pr>  gate this pull request now, whatever its labels
#        gate_runner.sh --status     what every pull request is waiting for
#        knowledge.py report         the sentences of knowledge/ that the code has made false
#        gate_runner.sh --times      where the gate's time goes, stage by stage
#        gate_runner.sh --costs      what the agents used in the last 7 days, and what a finished issue takes
#
# Everything it did for PR 7 is in .team/journal/gates/7.tsv, with one log per round beside it.
# Night runs are in .team/journal/nights.tsv. How long each stage took, for all of them, is in .team/journal/stages.tsv.
set -uo pipefail
main() {
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
source "$HERE/autoteam.config.sh" || exit 1
REPO="$AUTOTEAM_REPO"; B="${AUTOTEAM_BASE_BRANCH:-main}"; TEAM="$REPO/.team"; J="$TEAM/journal"; NIGHT="$J/night-red"
HUMAN="${AUTOTEAM_HUMAN_LABEL:-human-required}"; HOLD="${AUTOTEAM_PAUSE_LABEL:-paused}"
FIX_ROUNDS="${AUTOTEAM_FIX_ROUNDS:-3}"; TREES="$(dirname "$REPO")/$AUTOTEAM_WORKTREE_PREFIX"
cd "$REPO" || exit 1
export PATH="${AUTOTEAM_PATH_PREPEND:+$AUTOTEAM_PATH_PREPEND:}$PATH"
mkdir -p "$J/gates" "$J/approvals" "$J/tested" || exit 1
[ "${1:-}" != --status ] || { status; exit 0; }
[ "${1:-}" != --times ] || { times; exit 0; }
[ "${1:-}" != --costs ] || { export AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH AUTOTEAM_WORKTREE_PREFIX; exec python3 "$HERE/usage.py" report; }
[ ! -e "$TEAM/PAUSE" ] || { say "PAUSED: $(head -1 "$TEAM/PAUSE")"; exit 0; }

# Run the copy that is on the base branch, whatever this checkout looks like right now.
if [ "${GATE_FROM_BASE:-}" != "$HERE" ]; then
	git fetch -q origin "$B" || { say "cannot fetch $B, nothing done"; exit 1; }
	G="$(mktemp -d)" || exit 1
	# One step at a time, each with the rules as they are by then. The steps are short on purpose: the
	# locks are free in between, so while one wake waits for an agent, the next one runs the gate.
	while :; do
		rm -rf "$G/.team" "$G/did"
		git archive "origin/$B" .team | tar -x -C "$G" && [ -f "$G/.team/gate_runner.sh" ] \
			|| { say "the gate is not committed on $B, nothing done"; rm -rf "$G"; exit 1; }
		GATE_WAKE="$G" GATE_TEAM="$(git rev-parse "origin/$B:.team")" GATE_FROM_BASE="$G/.team" bash "$G/.team/gate_runner.sh" "$@"; rc=$?
		[ ! -e "$G/did" ] || moved=1
		[ $# = 0 ] && [ "$rc" = 0 ] && [ -e "$G/did" ] || break
		git fetch -q origin "$B" || { say "cannot fetch $B, the rest waits for the next wake"; rc=1; break; }
	done
	rm -rf "$G"
	# A campaign may have been waiting for just that. No lock is held here: the next wakes run the gate meanwhile.
	# It may be busy: the mark stays until it has looked, and each wake asks again.
	[ "${moved:-0}" = 0 ] || [ ! -e "$J/campaign/state.json" ] || : > "$J/campaign/wake"
	[ $# != 0 ] || [ ! -e "$J/campaign/wake" ] || "$TEAM/run_orchestrator.sh" --campaign >/dev/null 2>&1
	exit "$rc"
fi
WAKE="${GATE_WAKE:-}"; unset GATE_FROM_BASE GATE_WAKE CAR BEHIND   # what the project's tests run must not see them

case "${1:-}" in
	""|--step) ensure_labels; morning_start || { say "cannot start the morning page, nothing done"; exit 1; }; ( gate_pass ); ( fix_pass ); ( packet_pass ); ( waiting_pass ); ( morning_pass ); [ -e "${WAKE:-/nonexistent}/did" ] || { ( knowledge_pass ); ( correct_pass ); ( usage_pass ); }; true ;;   # subshells: leaving one always frees its lock
	--once) [[ "${2:-}" =~ ^[0-9]+$ ]] || { echo "usage: gate_runner.sh --once <pr>" >&2; exit 2; }
	        ensure_labels; morning_start || { say "cannot start the morning page, nothing done"; exit 1; }
	        exec 8>"$TEAM/.gate.lock"; flock -n 8 || { say "a gate is already running, try again later"; exit 1; }
	        gate_one "$2"; rc=$?; prove_base; exit "$rc" ;;
	*)      echo "usage: gate_runner.sh [--step | --once <pr> | --status | --times | --costs]" >&2; exit 2 ;;
esac
}

# ── Small tools ─────────────────────────────────────────────────────────────────────────────────
reviewer_sleeps() { [ "$(cat "$J/reviewer-until" 2>/dev/null || echo 0)" -gt "$(date +%s)" ] 2>/dev/null; }
limited() {  # output files of a run that failed -> 0 if the plan's usage limit stopped it. The loop then sleeps until it resets
	local until_; until_="$(python3 "$HERE/limit.py" "${AUTOTEAM_COOLDOWN_SECONDS:-18000}" "$@")" || return 1
	echo "$until_" > "$TEAM/.cooldown"; say "usage limit reached, no agent before $(date -u -d "@$until_" '+%F %H:%M UTC')"
}
say() { echo "$(date -u +%FT%TZ) $*"; }
prs() {  # label -> "number<TAB>,labels,<TAB>head" of its open pull requests, oldest first
	gh pr list --state open --limit 1000000 --json number,isDraft,labels,headRefOid \
		--jq 'sort_by(.number)[] | select(.isDraft | not) | [.number, "," + ([.labels[].name] | join(",")) + ",", .headRefOid] | @tsv' \
		| awk -F'\t' -v l=",$1," 'index(tolower($2), tolower(l))'   # not --label: GitHub answers that from an index some seconds late, and one that goes back to the queue would wait for the next wake
}
low() { tr "[:upper:]" "[:lower:]" <<< "$1"; }   # GitHub label names ignore case
has() { case "$(low "$1")" in *",$(low "$2"),"*) return 0 ;; *) return 1 ;; esac; }   # ,labels, label
record() { printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$2" "$3" "$4" >> "$J/gates/$1.tsv"; }   # pr sha result note
now() { date +%s; }
did() { [ -z "$WAKE" ] || : > "$WAKE/did"; }   # something moved: look again at once, do not wait for cron
ci_runs() {  # pr. The same words as in merge_pr.sh. No answer: no
	[ "$(gh pr view "$1" --json statusCheckRollup --jq 'any(.statusCheckRollup[]?; (.conclusion // "") == "" and ((.state // .status // "") | IN("","PENDING","EXPECTED","QUEUED","IN_PROGRESS","WAITING","REQUESTED")))' 2>/dev/null </dev/null)" = true ]
}
queue() {  # the open requests, the next one to judge first: number<TAB>,labels,<TAB>head
	local list n labels head t first
	list="$(prs gate:requested)" || return 1
	: > "$J/queue.new" || return 1
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] || continue
		# Its place is when this script first saw it ask. Pushing again and again must not keep it in front.
		t="$(awk -v n="$n" '$1 == n {print $2}' "$J/queue" 2>/dev/null)"; [ -n "$t" ] || t="$(now)"
		echo "$n $t" >> "$J/queue.new"
		# Approved, and only its base moved: the tests alone, then it merges. Later it would only have to be tested again.
		# Not while CI runs, for a day at most: by the time it may merge, the base can have moved again.
		first=1; [ ! -e "$J/approvals/$head" ] || [ ! -e "$J/tested/$head" ] || first=0
		[ "$first" = 1 ] || [ $(( $(now) - t )) -ge 86400 ] || ! ci_runs "$n" || continue
		printf '%s\t%s\t%s\t%s\t%s\n' "$first" "$t" "$n" "$labels" "$head"
	done <<< "$list" | sort -t$'\t' -k1,1n -k2,2n -k3,3n | cut -f3-
	mv "$J/queue.new" "$J/queue"
}
timed() {  # stage, when it started, its exit code [, when it ended]. Reads the round from gate_one and judge. Never changes a verdict.
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$2" "$pr" "$round" "$sha" "${base_sha:--}" "${tree_sha:--}" "$1" $(( ${4:-$(now)} - $2 )) "$3" "${LANE:--}" "${CPU:--}" "${MB:--}" \
		>> "$J/stages.tsv" || say "WARNING: could not write $J/stages.tsv"
}
first_check() {  # -> "review" or "tests", then why. Both must pass. The one that refuses more changes per minute spent goes first, so a refusal costs less
	# What each said of the last 50 commits it judged. Not counted: no verdict, a broken base, a light change or one of an unknown lane, a commit judged before.
	local rows; rows="$(cat "$J/stages.tsv" 2>/dev/null)"
	awk -F'\t' '
		NR == FNR {if ($7 == "round") end[$2, $3] = $9; next}
		($7 == "tests" || $7 == "review") && $10 ~ /^[12]$/ && !(($7, $4) in seen) && ($9 == 0 || end[$2, $3] == "red") {
			seen[$7, $4] = 1; n[$7]++; no[$7, n[$7]] = $9 != 0; took[$7, n[$7]] = $8}
		function sum(k,  i) {r[k] = t[k] = 0; for (i = n[k] > 50 ? n[k] - 49 : 1; i <= n[k]; i++) {r[k] += no[k, i]; t[k] += took[k, i]}}
		END {
			if (n["tests"] < 20 || n["review"] < 20) {print "review until each has judged 20 commits"; exit}
			sum("tests"); sum("review")
			printf "%s refused by the tests: %d in %d min, by the review: %d in %d min\n", (r["tests"] * t["review"] > r["review"] * t["tests"]) ? "tests" : "review", r["tests"], t["tests"] / 60, r["review"], t["review"] / 60
		}' <(printf '%s\n' "$rows") <(printf '%s\n' "$rows")
}
asked_at() {  # pr -> since when it carries gate:requested, or nothing. Not updatedAt: any comment moves that one.
	local out
	out="$(gh api --paginate "repos/{owner}/{repo}/issues/$1/events?per_page=100" \
		--jq '.[] | select((.event == "labeled" or .event == "unlabeled") and (.label.name | ascii_downcase) == "gate:requested") | "\(.event) \(.created_at | fromdateiso8601)"' 2>/dev/null)" || return 0
	tail -1 <<< "$out" | sed -n 's/^labeled //p'
}
last() { tail -1 "$J/gates/$1.tsv" 2>/dev/null | cut -f"$2"; }     # pr, field: 1 time 2 sha 3 result 4 note
count() { cat "$J/gates/$1.tsv" 2>/dev/null | awk -F'\t' -v s="$2" -v r="$3" '(s == "" || $2 == s) && $3 == r {n++} END {print n+0}'; }  # pr sha-or-"" result
to_person() {
	gh pr edit "$1" --add-label "$HUMAN" >/dev/null || { gh label create "$HUMAN" >/dev/null; gh pr edit "$1" --add-label "$HUMAN" >/dev/null; } \
		|| { say "WARNING: could not label #$1 $HUMAN"; return 1; }
}
comment() {  # pr, text. A review may quote anything: no @ in it may notify anyone.
	printf '%s\n' "$2" | sed "s/@/@$(printf '\342\200\213')/g" | gh pr comment "$1" --body-file - >/dev/null || { say "WARNING: could not comment on #$1"; return 1; }
}
set_state() {  # pr, gate:<state> or "" -> exactly that one gate: label
	local now l
	now="$(gh pr view "$1" --json labels --jq '[.labels[].name] | join("\n")')" || { say "cannot read the labels of #$1"; return 1; }
	if [ -n "$2" ] && ! grep -qxF "$2" <<< "$now"; then
		gh pr edit "$1" --add-label "$2" >/dev/null || { say "cannot label #$1 $2"; return 1; }
	fi
	while IFS= read -r l; do
		case "$l" in "$2") ;; gate:*) gh pr edit "$1" --remove-label "$l" >/dev/null || say "WARNING: could not remove $l from #$1" ;; esac
	done <<< "$now"
}
last_review() {  # pr -> the latest report that reached a verdict. One that broke off says nothing, whatever it had written
	local f; while IFS= read -r f; do case "$(tail -1 "$f")" in "_verdict: PASS_"|"_verdict: CHANGES_REQUIRED_") echo "$f"; return ;; esac; done < <(ls -1 "$J/gates/$1"-*.review.md 2>/dev/null | sort -rV)
}
round_of() { local r=0; while [ -e "$J/gates/$1-$((r+1)).log" ]; do r=$((r+1)); done; echo "$r"; }   # pr -> its latest round
ensure_labels() {
	[ -e "$J/gates/.labels" ] && return 0
	local s ok=1
	for s in "requested|0E8A16|waiting for the gate" "running|1D76DB|the gate is running" "green|0E8A16|tested and approved" \
		"changes-required|D93F0B|the gate found a problem" "fixing|FBCA04|an agent is fixing it" "unavailable|CCCCCC|the gate could not run, it will retry"; do
		gh label create "gate:${s%%|*}" --color "$(cut -d'|' -f2 <<< "$s")" --description "${s##*|}" --force >/dev/null || ok=0
	done
	[ "$ok" = 1 ] && : > "$J/gates/.labels" || say "WARNING: could not create every gate: label"
}
drop_tree() { git worktree remove --force "$1" 2>/dev/null; git worktree prune; [ ! -e "$1" ]; }
new_tree() { drop_tree "$1" && git worktree add -q --detach "$1" "$2" 2>&1; }
status() {
	local n labels head seen=0
	while IFS=$'\t' read -r n labels head; do
		seen=1; printf '#%-5s %-42s %s\n' "$n" "$(tr ',' '\n' <<< "$labels" | grep -E "^gate:|^($HUMAN|$HOLD)\$" | paste -sd' ' -)" "$(last "$n" 3) $(last "$n" 4)"
	done < <(gh pr list --state open --limit 1000000 --json number,labels,headRefOid --jq 'sort_by(.number)[] | [.number, "," + ([.labels[].name] | join(",")) + ",", .headRefOid] | @tsv')
	[ "$seen" = 1 ] || echo "no open pull request"
	[ ! -s "$J/nights.tsv" ] || echo "last night run: $(night 3), at $(night 2 | cut -c1-12), $(date -u -d "@$(night 1)" '+%F %H:%M UTC' 2>/dev/null)"
	[ ! -e "$NIGHT" ] || if [ "$(night 3)" = running ]; then echo "a night run is going on, or was stopped halfway: nothing is merged or deployed until it answers"
	else echo "the night run failed: only its repair (issue #$(cut -s -d' ' -f2 "$NIGHT")) is merged, and nothing is deployed"; fi
	! reviewer_sleeps || echo "the reviewer's plan reached its usage limit: nothing new is judged before $(date -u -d "@$(cat "$J/reviewer-until")" '+%F %H:%M UTC')"
	[ ! -s "$J/blind" ] || echo "the checks let a break through in $(cut -f1,2 "$J/blind" | tr '\t' ' '): a person merges until they stop it again"
	[ ! -s "$J/controls.tsv" ] || echo "last break put there on purpose: $(tail -1 "$J/controls.tsv" | cut -f3-5 | tr '\t' ' ')"
	[ ! -e "$J/unproven" ] || echo "$B is unproven since #$(cat "$J/unproven") merged: nothing is deployed until it passes. Last try: $(cut -d' ' -f2 "$J/unproven.tried" 2>/dev/null || echo none yet)"
}
times() {
	[ -s "$J/stages.tsv" ] || { echo "nothing measured yet"; return; }
	printf '%-11s %6s %9s %9s %9s\n' stage runs median "90%" "total"
	set -- $(first_check); echo "goes first: the $1 (${*:2})"
	sort -t$'\t' -k7,7 -k8,8n "$J/stages.tsv" | awk -F'\t' '
		function show() { if (n) printf "%-11s %6d %8ds %8ds %8ds\n", stage, n, v[int((n + 1) / 2)], v[int(n * 0.9 + 0.999)], sum }
		$7 != stage {show(); stage = $7; n = sum = 0} {v[++n] = $8; sum += $8} END {show()}'
	# Only a green verdict that had to be earned again on another base. A retry after a timeout was needed anyway.
	awk -F'\t' '{k = $2 FS $4} $7 == "tests" {all += $8; if ((k in green) && green[k] != $5) again += $8; base[k] = $5}
		$7 == "round" && $9 == "green" {green[k] = base[k]}
		END {if (all) printf "tests repeated only because the base moved: %d%%\n", 100 * again / all}' "$J/stages.tsv"
	# What testing several at once has cost for nothing: the one before did not land.
	awk -F'\t' '$7 == "round" {all += $8} $7 == "round" && $9 == "dropped" {lost += $8; n++}
		END {if (n) printf "judged on top of one that did not land: %d times, %d%% of the time\n", n, all ? 100 * lost / all : 0}' "$J/stages.tsv"
	echo "side by side: $(git fetch -q origin "$B" 2>/dev/null; n="$(together)"; if [ "$n" -gt 1 ]; then room="$(at_once)"; echo "up to $(( room < n ? room : n )) now"; elif [ "$n" = 1 ]; then echo "one at a time: two copies of the checks did not pass together (.team/journal/gates/pair-1.log, pair-2.log)"; else echo "one at a time: not tried yet, two changes have to wait together first"; fi)"
}

# ── One pass of the gate: finish what is started, then take the oldest request ──────────────────
gate_pass() {
	exec 8>"$TEAM/.gate.lock"
	flock -n 8 || return 0          # a gate is running; its pass will take the next one
	local n labels head list due try ready=() most
	# We hold the lock, so nobody is running these: a previous pass was killed.
	list="$(prs gate:running)" || { say "cannot list pull requests"; return 1; }
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] || continue
		if [ -e "$J/riding/$n" ]; then gate_drop "$n" "the machine stopped"; else conclude "$n" "$head" unavailable "the machine stopped in the middle of the gate" ""; fi
	done <<< "$list"

	prove_base
	night_pass || return 1   # no brake, no merge

	# A verdict is about a commit. New commit, new verdict.
	for due in gate:green gate:changes-required gate:unavailable; do
		list="$(prs "$due")" || return 1
		while IFS=$'\t' read -r n labels head; do
			[ -n "$n" ] && [ "$(last "$n" 2)" != "$head" ] && ! has "$labels" "$HOLD" && set_state "$n" gate:requested && say "#$n moved, back in the queue"
		done <<< "$list"
	done

	list="$(prs gate:unavailable)" || return 1
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] && ! has "$labels" "$HUMAN" && ! has "$labels" "$HOLD" || continue
		try="$(count "$n" "$head" unavailable)"
		case "$try" in 0|1) due=900 ;; 2) due=2700 ;; *) due=7200 ;; esac
		if [ "$(last "$n" 3)" = base-red ]; then   # not its fault: no limit, and at once when the base moves
			due=7200; [ "$(last "$n" 4 | awk '{print $NF}')" = "$(git rev-parse "origin/$B")" ] || due=0
		fi
		[ "$(last "$n" 3)" != reviewer-limit ] || { due=0; ! reviewer_sleeps || continue; }
		[ $(( $(date +%s) - $(last "$n" 1) )) -lt "$due" ] || { set_state "$n" gate:requested && say "#$n goes back to the queue"; }
	done <<< "$list"

	list="$(prs gate:green)" || return 1
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] && ! has "$labels" "$HUMAN" && ! has "$labels" "$HOLD" && merge_one "$n" "$head"
	done <<< "$list"

	list="$(queue)" || { say "cannot list the requests"; return 1; }
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] && ! has "$labels" "$HOLD" || continue
		# The same commit on the same base, twice in one wake, would be a loop: that one waits for the next wake.
		try="$n $head $(git rev-parse "origin/$B")"
		[ -z "$WAKE" ] || ! grep -qxF "$try" "$WAKE/judged" 2>/dev/null || continue
		! reviewer_sleeps || { [ -e "$J/approvals/$head" ] && [ -e "$J/approvals/$head.read" ]; } || continue
		# Nothing merges after a red night except its repair, and the repair moves the base: test the others after it.
		[ ! -e "$NIGHT" ] || repairs_night "$n" || continue
		ready+=("$n"); [ "${#ready[@]}" -lt 3 ] || break
	done <<< "$list"
	[ "${#ready[@]}" -gt 0 ] || return 0
	n="${ready[0]}"
	if [ -n "$WAKE" ]; then awk -F'\t' -v n="$n" -v b="$(git rev-parse "origin/$B")" '$1 == n {print n, $3, b}' <<< "$list" >> "$WAKE/judged" || return 1; fi
	turn_used "$n"; did
	most=1; [ "${#ready[@]}" -lt 2 ] || most="$(at_once)"; [ "$most" = 1 ] || most="$(try_together "$most")"
	if [ "$most" -gt 1 ]; then train "${ready[@]:0:$most}"; return; fi
	gate_one "$n"; [ "$(cat "$J/train" 2>/dev/null)" != 0 ] || [ "$(last "$n" 3)" = unavailable ] || echo 1 > "$J/train"
}
turn_used() { grep -v "^$1 " "$J/queue" > "$J/queue.new"; mv "$J/queue.new" "$J/queue"; }   # if it asks again, it asks behind the others

# ── Several at once: each is tested on top of the one before, as if that one had landed ─────────
# What lands is the very commit that was tested. So when the first lands, the base IS what the second was tested on, and its
# verdict holds as it is. When the first does not, the second was tested on something that does not exist: its work is thrown
# away, nothing is held against it, and it is next. They publish and merge in their order, one at a time.
at_once() {  # -> how many checks this machine can run side by side now. Not a setting: what a run has cost, against what is free
	local last cores busy total free disk cg at most used
	[ ! -e "$NIGHT" ] && [[ "${AUTOTEAM_AUTOMERGE:-0}" =~ ^(1|all)$ ]] && [ ! -s "$J/blind" ] && "$HERE/merge_pr.sh" --as-tested || { echo 1; return; }
	last="$(cat "$J/train" 2>/dev/null)"; [[ "$last" =~ ^[0-3]$ ]] || last=1   # one more than what last went well
	cores="$(getconf _NPROCESSORS_ONLN 2>/dev/null)"
	# How many are busy this very second: nothing of ours runs now. The load average would still count the last tests.
	busy="$( { head -1 /proc/stat; sleep 1; head -1 /proc/stat; } 2>/dev/null | awk '{for (i = 2; i <= 9; i++) all[NR] += $i; idle[NR] = $5 + $6} END {d = all[2] - all[1]; if (d > 0) print 1 - (idle[2] - idle[1]) / d}')"
	read -r total free < <(awk '/^MemTotal/ {t = $2} /^MemAvailable/ {a = $2} END {print int(t / 1024), int(a / 1024)}' /proc/meminfo 2>/dev/null)
	# A container, or a service with limits, has less than the machine.
	cg="$(sed -n 's/^0:://p' /proc/self/cgroup 2>/dev/null)"
	while :; do
		at="/sys/fs/cgroup${cg%/}"
		cores="$(awk -v c="${cores:-1}" '$1 ~ /^[0-9]+$/ && $1 / $2 < c {c = $1 / $2} END {print c}' "$at/cpu.max" 2>/dev/null || echo "${cores:-1}")"
		if [[ "$(cat "$at/memory.max" 2>/dev/null)" =~ ^[0-9]+$ ]]; then
			most=$(( $(cat "$at/memory.max") / 1048576 )); used=$(( $(cat "$at/memory.current") / 1048576 ))
			[ "$most" -ge "${total:-0}" ] || total="$most"; [ $((most - used)) -ge "${free:-0}" ] || free=$((most - used))
		fi
		[ -n "${cg%/}" ] || break; cg="${cg%/*}"
	done
	disk="$(df -P "$(dirname "$TREES")" 2>/dev/null | awk 'NR == 2 {sub("%", "", $5); print 100 - $5}')"
	# A quarter of the machine is for the rest. The dearest of the last ten runs counts. Nothing measured, or nothing to read: one.
	awk -F'\t' '$7 == "tests" && $11 ~ /^[0-9]+$/ && $12 ~ /^[0-9]+$/' "$J/stages.tsv" 2>/dev/null | tail -10 | awk -F'\t' -v last="$last" \
		-v busy="${busy:-1}" -v cores="${cores:-1}" -v total="${total:-0}" -v free="${free:-0}" -v disk="${disk:-0}" '
		{c = $11 / ($8 > 0 ? $8 : 1); if (c > cpu) cpu = c; if ($12 > mb) mb = $12}
		END {
			n = last + 1; if (n > 3) n = 3
			if (!NR || disk < 10) n = 1
			if (cpu < 0.5) cpu = 0.5; mb *= 1.25; if (mb < 100) mb = 100
			a = int(cores * (0.75 - busy) / cpu); b = int((free - total / 4) / mb)
			if (a < n) n = a; if (b < n) n = b
			print n < 1 ? 1 : n}'
}
# Tests that share a port or a database fail each other, and a change would be blamed for it. So first, as many copies as would run
# are tried together, on the base as it is: before the first time, each week, and when the checks change.
# Kept in .team/journal/pair: what was run, when, how many passed together, how many were tried.
pair_key() {  # the commands, and the files of the repo that they name
	local w; { printf '%s\n' "${AUTOTEAM_PREPARE_CMD:-}" "$AUTOTEAM_VALIDATE_CMD"
		for w in $(tr -c '[:alnum:]._/-' ' ' <<< "${AUTOTEAM_PREPARE_CMD:-} $AUTOTEAM_VALIDATE_CMD") package.json; do git rev-parse -q --verify "origin/$B:${w#./}"; done; } | cksum | tr ' ' -; }
together() {  # -> how many copies have been seen to pass together
	local key at well tried; read -r key at well tried 2>/dev/null < "$J/pair"
	if [ -n "${tried:-}" ] && [ "$key" = "$(pair_key)" ] && [ $(( $(now) - at )) -lt 604800 ]; then echo "$well"; else echo 0; fi
}
try_together() {  # how many -> how many of them may run
	local key at well tried i n pr=pair round=0 sha base_sha tree_sha LANE="" pids rc=1; n="$(together)"
	read -r key at well tried 2>/dev/null < "$J/pair"
	if [ "$n" != 0 ] && { [ "$n" -ge "$1" ] || { [ "$tried" -ge "$1" ] && [ $(( $(now) - at )) -lt 86400 ]; }; }; then echo $(( n < $1 ? n : $1 )); return; fi
	sha="$(git rev-parse "origin/$B")"; base_sha="$sha"; tree_sha="$(git rev-parse "$sha^{tree}")"
	for ((n = $1; n > 1 && rc; n--)); do
		say "can $n copies of the checks run together? Trying on $B" >&2
		rc=0 pids=()
		for ((i = 1; i <= n; i++)); do new_tree "$TREES-gate-pair$i" "$sha" >/dev/null || rc=1; done
		for ((i = 1; i <= n; i++)); do ( LOG="$J/gates/pair-$i.log"; : > "$LOG"; checks "$TREES-gate-pair$i" "$AUTOTEAM_VALIDATE_CMD" pair ) >&2 & pids[i]=$!; done
		for ((i = 1; i <= n; i++)); do wait "${pids[i]}" || rc=1; drop_tree "$TREES-gate-pair$i"; done
		[ "$rc" = 1 ] || break
	done
	echo "$(pair_key) $(now) $n $1" > "$J/pair" || n=1
	say "$([ "$n" = 1 ] && echo "they disturb each other, so changes are judged one at a time: see .team/journal/gates/pair-1.log and pair-2.log. Often a port or a database they share" || echo "$n can")" >&2
	echo "$n"
}
kin() { ps -A -o pid=,ppid= | awk -v tops="$*" 'BEGIN {split(tops, l, " "); for (i in l) top[l[i]] = 1} {up[$1] = $2} END {for (p in up) {q = p; while (q in up && !(q in top) && q > 1) q = up[q]; if (q in top) print p}}'; }   # these processes, and all they started
stop_car() {  # pid. Asked to stop, so that git can put its locks away. What they start meanwhile is found too; what will not stop in ten seconds is killed
	local all="$1" _; for _ in $(seq 20); do
		all="$(kin $all)"; [ -n "$all" ] || break
		kill $all 2>/dev/null; sleep 0.5
	done
	[ -z "$all" ] || kill -9 $(kin $all) 2>/dev/null; wait "$1" 2>/dev/null; return 0
}
car() {  # pr, its files, those of the one before. Runs beside the others; the lock stays held as long as one of them lives
	CAR="$2" BEHIND="${3:-}"; gate_one "$1"
	if [ -s "$CAR.lands" ] && [ "$(git rev-parse "origin/$B")" = "$(cat "$CAR.lands")" ]; then echo landed > "$CAR.new"; else echo no > "$CAR.new"; fi
	mv "$CAR.new" "$CAR.end"
}
train() {  # prs
	local dir i=0 k n pids=() prs=() before="" well=1; dir="$(mktemp -d)" || return 1
	for n in "$@"; do
		# A change whose CI still runs cannot merge in its turn: it waits to be first.
		[ -z "$before" ] || ! ci_runs "$n" || continue
		i=$((i + 1)); prs[i]="$n"; [ "$i" = 1 ] || say "#$n is tested on top of #${prs[i-1]}"
		( car "$n" "$dir/$i" "$before" ) & pids[i]=$!; echo "$!" > "$dir/$i.pid"; before="$dir/$i"
		# The next one needs the commit that this one would land as, and to know that it would.
		until [ -e "$before.lands" ] || grep -qsx no "$dir"/*.end || ! kill -0 "${pids[i]}" 2>/dev/null; do sleep 0.2; done
		[ -s "$before.lands" ] && ! grep -qsx no "$dir"/*.end || break
	done
	for ((k = 1; k <= i; k++)); do
		wait "${pids[k]}"; [ ! -e "$dir/$k.unwell" ] || well=0
		[ "$(cat "$dir/$k.end" 2>/dev/null)" != landed ] || continue
		# One that broke off by itself is in the same case. The first is not: the next pass finds it, like any gate that was cut.
		for ((n = k; n <= i; n++)); do
			[ "$n" = "$k" ] || stop_car "${pids[n]}"
			[ -e "$dir/$n.end" ] || [ "$n" = 1 ] || gate_drop "${prs[n]}" "#${prs[k]} did not land"
		done
		break
	done
	# One that could not finish beside others: the next goes alone, and if that one can, two again.
	if [ "$well" = 0 ]; then echo 0 > "$J/train"; elif [ "$i" -gt 1 ]; then echo "$i" > "$J/train"; fi
	rm -rf "$dir"
}
# While its verdict hangs on another one, what a pull request had is kept in .team/journal/riding/<pr>: a crash must not charge it either.
ride() {  # pr sha log began round
	rm -rf "$J/riding/$1"; mkdir -p "$J/riding/$1" && printf '%s\n' "${@:2}" > "$J/riding/$1/took" || return 1
	cp -p "$J/tested/$2" "$J/tested/$2".* "$J/riding/$1/" 2>/dev/null; return 0
}
gate_drop() {  # pr, why. As if it had never been taken: its place, its attempts and what it had proved stay as they were. Its log and its review stay too, they are about the change alone
	local pr="$1" sha log began round
	say "#$pr judged again, nothing held against it: $2"
	drop_tree "$TREES-gate-$pr"
	if { read -r sha; read -r log; read -r began; read -r round; } 2>/dev/null < "$J/riding/$pr/took"; then
		timed round "$began" dropped; rm -f "$J/tested/$sha" "$J/tested/$sha".*
		cp -p "$J/riding/$pr/$sha" "$J/riding/$pr/$sha".* "$J/tested/" 2>/dev/null
	fi
	set_state "$pr" gate:requested && rm -rf "$J/riding/$pr"
}

# ── A pull request was merged on a base that had just moved: is the result any good? ────────────
prove_base() {
	local mark="$J/unproven" pr round=0 sha base_sha tree_sha cmd rc=unavailable was result when out said=0 LOG="$J/gates/base-proof.log"
	[ -e "$mark" ] || return 0
	pr="$(cat "$mark")"; git fetch -q origin "$B" && base_sha="$(git rev-parse "origin/$B")" || return 0
	read -r was result when < <(cat "$mark.tried" 2>/dev/null)
	# Red is asked again too: the setup command may have failed on a registry that was down.
	[ "${was:-}" != "$base_sha" ] || [ $(( $(now) - when )) -ge 7200 ] || return 0
	[ "${was:-} ${result:-}" != "$base_sha red" ] || said=1
	sha="$base_sha"; tree_sha="$(git rev-parse "$base_sha^{tree}")"; cmd="${AUTOTEAM_VALIDATE_FULL_CMD:-$AUTOTEAM_VALIDATE_CMD}"
	say "$B is unproven since #$pr merged, testing it at ${base_sha:0:12}"; : > "$LOG"
	if new_tree "$TREES-gate-base" "$base_sha" >>"$LOG"; then checks "$TREES-gate-base" "$cmd" proof; rc=$?; fi
	drop_tree "$TREES-gate-base"
	case "$rc" in 0) result=green ;; unavailable|124|137) result=unavailable ;; *) result=red ;; esac
	say "$B at ${base_sha:0:12}: $result"
	if [ "$result" = green ]; then
		# It lifts the hold itself, under its own lock. Still held: paused, or a deploy is running. Next pass.
		out="$("$HERE/deploy.sh" "$base_sha" 2>&1 8>&-)" || [ -e "$mark" ] || comment "$pr" "### Merged, but not deployed

$(tail -1 <<< "$out")"
		say "$(tail -1 <<< "$out")"; [ -e "$mark" ] || did; return
	fi
	echo "$base_sha $result $(now)" > "$mark.tried"
	[ "$result" = red ] && [ "$said" = 0 ] || return 0
	# The mark is older than the merge: after a crash, there may have been none to talk about.
	[ "$(gh pr view "$pr" --json state --jq .state)" = MERGED ] || return 0
	comment "$pr" "### \`$B\` fails its checks since this was merged

\`$B\` moved between the test and the merge, so this exact result had never been tested. It has been now, at \`${base_sha:0:12}\`, and \`$cmd\` fails. This change may not be the one at fault.
Next: a person repairs \`$B\`. Nothing is deployed until it passes.

Full log, on the gate's machine: \`.team/journal/gates/base-proof.log\`"
}

# ── Once a night, the slow tests, on what is merged ─────────────────────────────────────────────
# nights.tsv: when it ended (or started, while running), commit, result, seconds. night-red: the commit, then the issue asking for its repair.
night() { tail -1 "$J/nights.tsv" 2>/dev/null | cut -f"$1"; }   # field: 1 time 2 sha 3 result
night_pass() {
	if [ -z "${AUTOTEAM_NIGHTLY_CMD:-}" ]; then
		[ ! -e "$NIGHT" ] || { rm -f "$NIGHT"; say "the night run was turned off, and its hold with it"; }
		return 0
	fi
	! night_due || night_run || return 1
	[ ! -e "$NIGHT" ] || [ "$(night_reds)" -lt 2 ] || night_issue "$(night 2)"
	return 0
}
night_reds() { awk -F'\t' -v s="$(night 2)" '$3 == "green" {n = 0} $2 == s && $3 == "red" {n++} END {print n+0}' "$J/nights.tsv" 2>/dev/null; }   # in a row, on the last commit it ran on
night_due() {
	local t due at="${AUTOTEAM_NIGHT_AT:-02:00}"; t="$(night 1)"
	[ -n "$t" ] || return 0
	case "$(night 3)" in
		green) [ ! -e "$NIGHT" ] || return 0   # the base moved while it ran
		       # wave.py asks: a wave is over, does the whole pass? Not if it just did.
		       [ ! -e "$J/night-wanted" ] || [ "$(night 2)" = "$(git rev-parse "origin/$B")" ] || return 0 ;;
		red) git fetch -q origin "$B" && [ "$(night 2)" = "$(git rev-parse "origin/$B")" ] || return 0
		     [ "$(night_reds)" -ge 2 ] || return 0 ;;   # once more on the same commit: some tests fail one time in ten
		*)   [ $(( $(now) - t )) -ge 7200 ]; return ;;   # no answer, or the machine stopped halfway
	esac
	due="$(date -d "$at" +%s 2>/dev/null)" || { say "WARNING: AUTOTEAM_NIGHT_AT is not a time: $at"; return 1; }
	[ "$due" -le "$(now)" ] || due="$(date -d "yesterday $at" +%s)"
	[ "$t" -lt "$due" ]
}
repairs_night() {  # pr -> does it close the issue the red night opened? A label would be a way around the hold; this only gives the right to be tested.
	local issue; issue="$(cut -s -d' ' -f2 "$NIGHT" 2>/dev/null)"
	[ -n "$issue" ] && "$HERE/holdout.sh" issues "$1" | tr ' ' '\n' | sed 1d | grep -qx "$issue"
}
night_checks() { AUTOTEAM_GATE_TIMEOUT="${AUTOTEAM_NIGHT_TIMEOUT:-14400}" checks "$1" "$AUTOTEAM_NIGHTLY_CMD" night; }   # worktree
night_run() {
	local pr=night round=0 sha base_sha tree_sha t0 rc=unavailable result held=1 LOG="$J/gates/night.log"
	git fetch -q origin "$B" && base_sha="$(git rev-parse "origin/$B")" || return 0
	sha="$base_sha"; tree_sha="$(git rev-parse "$base_sha^{tree}")"; t0="$(now)"
	# The one before may be the only trace of a failure: it is kept, the last fourteen of them.
	[ ! -s "$LOG" ] || mv "$LOG" "$J/gates/night-$(date -r "$LOG" +%Y%m%d-%H%M%S).log"
	ls -1 "$J/gates"/night-*.log 2>/dev/null | sort -r | tail -n +15 | while IFS= read -r old; do rm -f "$old"; done
	say "night run of $B at ${base_sha:0:12}"; : > "$LOG"
	night_record() { printf '%s\t%s\t%s\t%s\n' "$(now)" "$base_sha" "$1" $(( $(now) - t0 )) >> "$J/nights.tsv"; }
	# The hold comes first and is lifted by an answer: killed at any point, nothing merges until it has run again.
	# Under the deploy's lock: one that has already looked for the hold must finish before the tests start.
	[ -e "$NIGHT" ] || { held=0; ( flock -w 600 6 && echo "$base_sha" > "$NIGHT" ) 6>"$TEAM/.deploy.lock"; } && night_record running || { say "cannot write to $J, nothing done"; return 1; }
	if new_tree "$TREES-gate-night" "$base_sha" >>"$LOG"; then night_checks "$TREES-gate-night"; rc=$?; fi
	drop_tree "$TREES-gate-night"; rm -f "$J/night-wanted"
	case "$rc" in 0) result=green ;; unavailable|124|137|143) result=unavailable ;; *) result=red ;; esac
	night_record "$result" || { say "cannot write to $J, nothing done"; return 1; }
	say "night run of $B at ${base_sha:0:12}: $result"; did
	[ "$result" != green ] || control "$base_sha"
	case "$result" in
		green) if git fetch -q origin "$B" && [ "$(git rev-parse "origin/$B")" = "$base_sha" ]; then night_over "$base_sha"
		       else say "$B moved during the night run, it is run again"; fi ;;
		unavailable) [ "$held" = 1 ] || night_over "$base_sha" ;;   # nothing says the code is bad: go on, and try again later
	esac
	return 0
}
# controls.tsv: when, commit, part, file, noticed|missed|gone|unknown. blind: the part and file of a break that went through. While it is there
# a person merges: what let one through would let the next one. It goes when that same break is stopped again, or by hand (rm).
control() {  # commit: do the checks still stop a break where changes merge alone?
	local tree="$TREES-gate-night" n what one rc bare left part k found
	[ "${AUTOTEAM_AUTOMERGE:-0}" != 0 ] && [ -n "${AUTOTEAM_MERGE_PATHS:-}" ] || return 0
	n="$(lines_of "$J/controls.tsv")"
	new_tree "$tree" "$1" >>"$LOG" || { drop_tree "$tree"; say "WARNING: no break was tried tonight"; return 0; }
	what="$(python3 "$HERE/control.py" "$HERE/breaks.json" "$tree" "$n" "$J/blind" "$J/breaks-renewed" 2>>"$LOG")"; rc=$?
	one="$what"; what="$(cut -f1,2 <<< "$one")"; bare="$(cut -f3 <<< "$one")"
	case "$rc" in 0) stopped "$tree"; rc="$REPLY" ;; 3) rc=gone ;; 4) drop_tree "$tree"; return 0 ;; *) rc=unknown ;; esac
	drop_tree "$tree"
	printf '%s\t%s\t%s\t%s\n' "$(now)" "$1" "$what" "$rc" >> "$J/controls.tsv"
	say "a break in ${what/$'\t'/, }, to see whether the checks stop it: $rc"
	case "$rc" in
		noticed) rm -f "$J/blind" ;;
		missed) printf '%s\n' "$one" > "$J/blind"; say "WARNING: the checks let it through. Nothing merges alone until they stop it again" ;;
		gone) say "WARNING: that line has changed, so it cannot be tried any more"
		      [ ! -s "$J/blind" ] || say "WARNING: and it is the one they let through. A person merges until you have looked and removed $J/blind" ;;
	esac
	# The code of these parts has outgrown their breaks. The checks must stop a new one there, or the page says that nothing shows it.
	left=""
	while IFS= read -r part; do
		[ -n "$part" ] || continue
		found=0
		for k in 0 1 2 3 4; do
			new_tree "$tree" "$1" >>"$LOG" && one="$(python3 "$HERE/control.py" renew "$HERE/breaks.json" "$tree" "$part" "$k" 2>>"$LOG")" || break
			stopped "$tree"; [ "$REPLY" != noticed ] || { echo "$one" >> "$J/breaks-renewed"; found=1; break; }
		done
		drop_tree "$tree"
		if [ "$found" = 1 ]; then say "a new break for $part, which the checks stop: $one"
		else left="${left:+$left, }$part"; say "WARNING: no break fits the code of $part any more, and the checks stopped none of the simple ones. /nightpack, thorough, proves it again"; fi
	done <<< "${bare//, /$'\n'}"
	echo "$left" > "$J/bare"
}
stopped() {  # tree with a break in it -> REPLY: noticed, missed or unknown
	local rc ready="$J/control-ready"; rm -f "$ready"
	# An install that fails says nothing about the tests: they leave a mark when they begin.
	checks "$1" "$(printf ': > %q\n%s' "$ready" "$AUTOTEAM_VALIDATE_CMD")" control; rc=$?
	[ -e "$ready" ] || rc=125
	rm -f "$ready"
	case "$rc" in 0) REPLY=missed ;; 124|125|126|127|137|143) REPLY=unknown ;; *) REPLY=noticed ;; esac
}
lines_of() { [ -e "$1" ] && wc -l < "$1" | tr -d ' ' || echo 0; }
night_over() {  # commit
	[ -e "$NIGHT" ] || return 0
	local issue out; issue="$(cut -s -d' ' -f2 "$NIGHT")"
	rm -f "$NIGHT"; out="$("$HERE/deploy.sh" 2>&1 8>&-)"; say "$(tail -1 <<< "$out")"
	[ -z "$issue" ] || [ "$(gh issue view "$issue" --json state --jq .state)" = CLOSED ] \
		|| gh issue close "$issue" --comment "The night run passes again, at \`${1:0:12}\`." >/dev/null || say "WARNING: could not close #$issue"
}
night_issue() {  # commit: one issue per red night, which the loop picks like any other
	local issue text list good title; issue="$(cut -s -d' ' -f2 "$NIGHT")"
	if [ -n "$issue" ]; then
		[ "$(gh issue view "$issue" --json state --jq .state)" = CLOSED ] || return 0
		gh issue reopen "$issue" --comment "Closed, but the night run still fails, at \`${1:0:12}\`." >/dev/null || say "WARNING: could not reopen #$issue"
		return
	fi
	good="$(awk -F'\t' '$3 == "green" {s = $2} END {print s}' "$J/nights.tsv")"
	list="$( [ -z "$good" ] || git log --first-parent --format='- %h %s' "$good..$1" 2>/dev/null | head -40)"
	text="The night run failed twice on \`$B\`, at \`$1\`.

- Command: \`$AUTOTEAM_NIGHTLY_CMD\`
- Full log, on the gate's machine: \`$J/gates/night.log\`
- The run before it: \`$(ls -1 "$J/gates"/night-*.log 2>/dev/null | sort | tail -1)\`

Until it passes, nothing else is merged and nothing is deployed. The pull request that repairs it must say that it closes this issue: the gate then runs the night's tests on it before merging.
Repair the cause. A test that is removed, skipped or loosened is not a repair.

Merged since the last night that passed:
${list:-unknown, no night has passed yet}"
	title="The night run fails on $B"   # already opened, and stopped before writing its number down?
	issue="$(gh issue list --state open --label "$AUTOTEAM_BACKLOG_LABEL" --limit 1000000 --json number,title --jq '.[] | "\(.number) \(.title)"')" || { say "cannot list issues"; return 0; }
	issue="$(T="$title" awk '{n = $1; sub(/^[0-9]+ /, ""); if ($0 == ENVIRON["T"]) {print n; exit}}' <<< "$issue")"
	[ -n "$issue" ] || issue="$(sed "s/@/@$(printf '\342\200\213')/g" <<< "$text" | gh issue create --title "$title" --body-file - --label "$AUTOTEAM_BACKLOG_LABEL" --label P0)"; issue="${issue##*/}"
	[[ "$issue" =~ ^[0-9]+$ ]] && echo "$1 $issue" > "$NIGHT" || say "WARNING: could not open an issue for the red night, trying again at the next pass"
}

# ── The gate ────────────────────────────────────────────────────────────────────────────────────
gate_one() {  # pr
	local pr="$1" info sha base fork state round result note review="" LANE="" LANE_WHY="" began asked
	info="$(gh pr view "$pr" --json headRefOid,baseRefName,isCrossRepository,state --jq '[.headRefOid, .baseRefName, (.isCrossRepository | tostring), .state] | @tsv')" \
		|| { say "cannot read #$pr"; return 1; }
	IFS=$'\t' read -r sha base fork state <<< "$info"
	[ "$state" = OPEN ] || { say "#$pr is $state"; return 1; }
	if [ "$fork" != false ]; then conclude "$pr" "$sha" human "it comes from a fork, and gating it would run its code on the gate's machine" ""; return; fi
	if [ "$base" != "$B" ]; then conclude "$pr" "$sha" human "it targets \`$base\`, and this gate only judges \`$B\`" ""; return; fi
	began="$(now)"; asked="$(asked_at "$pr")"
	round=$(( $(round_of "$pr") + 1 )); LOG="$J/gates/$pr-$round.log"
	if [ -n "${BEHIND:-}" ]; then ride "$pr" "$sha" "$LOG" "$began" "$round" || { say "WARNING: cannot write to $J"; return 1; }; fi   # before the label: a crash in between must not charge it
	set_state "$pr" gate:running || { [ -z "${BEHIND:-}" ] || rm -rf "$J/riding/$pr"; return 1; }
	[[ ! "$asked" =~ ^[0-9]+$ ]] || [ "$asked" -gt "$began" ] || timed wait "$asked" 0 "$began"
	: > "$LOG"; review="$J/gates/$pr-$round.review.md"
	say "#$pr gate starts at ${sha:0:12} (round $round)"
	judge "$pr" "$sha" "$review"
	[ -z "${CAR:-}" ] || [ "$result" != unavailable ] || : > "$CAR.unwell"
	if [ -n "${BEHIND:-}" ]; then   # its verdict is only worth something once the one before has landed
		until [ -e "$BEHIND.end" ] || ! kill -0 "$(cat "$BEHIND.pid")" 2>/dev/null; do sleep 0.5; done
		if [ "$(cat "$BEHIND.end" 2>/dev/null)" != landed ]; then result=dropped note="the one before did not land"
		elif [ "$result" = unavailable ]; then result=dropped note="it could not finish beside another ($note)"; fi
		if [ "$result" = dropped ]; then gate_drop "$pr" "$note"; return; fi
		if [ -e "$CAR.person" ] && ! to_person "$pr"; then gate_drop "$pr" "a person must decide, and it cannot be labelled $HUMAN"; return; fi
		rm -rf "$J/riding/$pr"; turn_used "$pr"; did
	fi
	drop_tree "$TREES-gate-$pr" || say "WARNING: could not remove $TREES-gate-$pr"
	timed round "$began" "$result"
	if [ "$result" = restart ]; then say "#$pr .team/ has just changed on $B: judged again by the new rules"; rm -f "$LOG"; set_state "$pr" gate:requested; return; fi
	conclude "$pr" "$sha" "$result" "$note" "$review"
}

judge() {  # pr sha review-file -> sets result and note, LANE and LANE_WHY
	local pr="$1" sha="$2" review="$3" out rc tree="$TREES-gate-$1" base_sha tree_sha t0 cmd merged own="" read f HOLDOUT="" earlier answer asked="$J/gates/$1.asked.md" gate_files order title who mail
	result=unavailable note=""; t0="$(now)"
	git fetch -q origin "$B" "pull/$pr/head" || { sleep 2; git fetch -q origin "$B" "pull/$pr/head"; } || { note="git fetch failed"; return; }   # twice: another may be fetching
	base_sha="$(git rev-parse "origin/$B")"; [ -z "${BEHIND:-}" ] || base_sha="$(cat "$BEHIND.lands")"
	# These scripts are a copy of .team/, made when this pass started. The owner may have changed the rules since.
	[ "$(git rev-parse "$base_sha:.team")" = "$GATE_TEAM" ] || { result=restart; return; }

	# Test what the base branch would become, not the branch on its own.
	out="$(new_tree "$tree" "$sha")" || { note="could not create a worktree: $(head -1 <<< "$out")"; return; }
	if ! git -C "$tree" -c user.name=gate -c user.email=gate@localhost -c merge.ff=true -c commit.gpgsign=false merge -q --no-edit "$base_sha" >>"$LOG" 2>&1; then
		out="$(git -C "$tree" -c core.quotePath=false diff --name-only --diff-filter=U | paste -sd' ' -)"
		timed merge "$t0" 1
		[ -n "$out" ] || { note="git merge failed"; return; }
		result=red note="it conflicts with \`$B\` in: $out"; return
	fi
	tree_sha="$(git -C "$tree" rev-parse "HEAD^{tree}")"
	# The commit that will land, if nothing moves: the base first, so that the history of the base reads one line per change.
	title="$(gh pr view "$pr" --json title --jq .title)" && [ -n "$title" ] || { note="cannot read its title"; return; }
	who="$(git log -1 --format=%an "$sha")"; mail="$(git log -1 --format=%ae "$sha")"
	# Made by whoever git says works here, or by the author where nobody is named.
	merged="$(git -c user.useConfigOnly=true var GIT_COMMITTER_IDENT >/dev/null 2>&1 || export GIT_COMMITTER_NAME="$who" GIT_COMMITTER_EMAIL="$mail"
		GIT_AUTHOR_NAME="$who" GIT_AUTHOR_EMAIL="$mail" git commit-tree "$tree_sha" -p "$base_sha" -p "$sha" -m "$title (#$pr)")" && git -C "$tree" checkout -q --detach "$merged" >>"$LOG" 2>&1 || { note="could not make the merge commit"; return; }
	timed merge "$t0" 0
	# The lane is that of the result, not of the branch: git can carry an edit into a file the base has renamed.
	out="$("$HERE/lane.sh" "$base_sha" "$merged" 2>>"$LOG")"; rc=$?
	LANE="$(sed -n 's/^LANE=//p' <<< "$out")"; LANE_WHY="$(sed -n 's/^WHY=//p' <<< "$out" | paste -sd';' -)"
	[ "$LANE" != 0 ] || [ ! -e "$J/knowledge/pr-$pr" ] || LANE=1   # written by a machine: read, even where such pages are light
	[ "$rc" = 0 ] || { note="$LANE_WHY"; return; }
	! grep -qx ALONE=1 <<< "$out" || own="$("$HERE/lane.sh" --gate-files "$base_sha" "$merged" 2>>"$LOG")" || { note="lane.sh failed"; return; }
	gate_files="$("$HERE/lane.sh" --gate-files "$base_sha" "$merged" 2>>"$LOG")" || { note="lane.sh failed"; return; }
	[ -z "${BEHIND:-}" ] || [ -z "$gate_files" ] || { result=dropped note="it changes what judges it, so it goes alone"; return; }
	cmd="$AUTOTEAM_VALIDATE_CMD"
	[ "$LANE" != 0 ] || cmd="${AUTOTEAM_VALIDATE_LIGHT_CMD:-$cmd}"
	[ "$LANE" != 2 ] || cmd="${AUTOTEAM_VALIDATE_FULL_CMD:-$cmd}"
	# Only the usual checks were seen to run beside each other.
	[ -z "${BEHIND:-}" ] || [ "$cmd" = "$AUTOTEAM_VALIDATE_CMD" ] || { result=dropped note="it has checks of its own, so it goes alone"; return; }
	lands
	# A change to the gate, or to its own checks, is tested first: a person, or the reviewer, gets it only once it passes.
	# So is one whose next refusal goes to a person: they should know that it passes the checks.
	order="$(first_check)"; [ "$LANE" != 0 ] && [ -z "$gate_files" ] && [ "$(count "$pr" "" red)" -lt "$FIX_ROUNDS" ] || order=tests
	echo "Goes first: $order" >> "$LOG"
	if [ "${order%% *}" = review ]; then
		judge_review || { note="$note. The checks did not run yet"; return; }
		new_tree "$tree" "$merged" >>"$LOG" || { note="could not create a worktree"; return; }   # the reviewer had the branch alone in it
		judge_tests || return
	else judge_tests && judge_review || return; fi
	if [ "${AUTOTEAM_HOLDOUT:-0}" = 1 ] && [ "$LANE" != 0 ]; then
		t0="$(now)"; [ ! -e "$J/tested/$sha.holdout" ] || t0=""   # judged before: nothing runs, nothing to time
		holdout "$pr" "$sha" "$merged"; rc=$?
		[ -z "$t0" ] || timed hidden "$t0" "$rc"; [ "$rc" = 0 ] || return
	fi
	if [ -e "$NIGHT" ] && repairs_night "$pr"; then
		new_tree "$tree" "$merged" >>"$LOG" || { note="could not create a worktree"; return; }
		night_checks "$tree"; rc=$?
		case "$rc" in
			0) echo "$base_sha" > "$J/tested/$sha.night"
			   # A night can also be made to pass by changing what it runs.
			   [ -z "$own" ] || to_person "$pr" || { note="a person must decide, and the pull request cannot be labelled $HUMAN"; return; } ;;
			124|137|143) note="the night's tests did not finish"; return ;;
			*) result=red note="it says it repairs the night run, which still fails with it: \`$AUTOTEAM_NIGHTLY_CMD\`"; return ;;
		esac
	fi
	echo "$merged" > "$J/tested/$sha.merged" && echo "$base_sha" > "$J/tested/$sha" || { note="cannot write to $J"; return; }
	result=green note="tested on top of \`$B\` at ${base_sha:0:12}$HOLDOUT"
}

lands() {  # reads judge's variables: may another be tested on top of this one? Only if a yes would make it land at once
	[ -n "${CAR:-}" ] || return 0
	if [ -z "$gate_files" ] && [ "$cmd" = "$AUTOTEAM_VALIDATE_CMD" ] && { [ "$LANE" = 0 ] || [ "$LANE" = 1 ] || grep -qx ALONE=1 <<< "$out"; } && ! ci_runs "$pr" \
		&& ! has "$(gh pr view "$pr" --json labels --jq '"," + ([.labels[].name] | join(",")) + ","')" "$HUMAN"; then echo "$merged" > "$CAR.l"; else : > "$CAR.l"; fi
	mv "$CAR.l" "$CAR.lands"
}
# The two halves of judge. They share its variables. Not 0: it has set result and note, and the round is over.
judge_tests() {
	checks "$tree" "$cmd" tests; rc=$?
	case "$rc" in
		0) ;;
		124|137) note="the checks did not finish in ${AUTOTEAM_GATE_TIMEOUT:-3600}s"; return 1 ;;
		*) # Is it this change, or was the base branch already broken? The one before says: if it lands, its own run was the same checks on that base.
			if [ -n "${BEHIND:-}" ]; then result=red note="the checks fail: \`$cmd\`"; return 1; fi
			if [ ! -e "$J/gates/.base-ok-$base_sha-$LANE" ]; then
				say "#$pr checks failed ($rc), trying $B alone"; echo "=== $B alone, for comparison" >> "$LOG"
				new_tree "$TREES-gate-base" "$base_sha" >>"$LOG" || { note="could not create a worktree for $B"; return 1; }
				tree_sha="$(git rev-parse "$base_sha^{tree}")" checks "$TREES-gate-base" "$cmd" base-tests; rc=$?
				drop_tree "$TREES-gate-base"
				case "$rc" in
					0) : > "$J/gates/.base-ok-$base_sha-$LANE"; rc=red ;;
					124|137) note="the checks fail, but on \`$B\` alone they did not finish in ${AUTOTEAM_GATE_TIMEOUT:-3600}s, so nothing says whose fault it is"; return 1 ;;
					*) rc=base ;;
				esac
			else rc=red; fi
			if [ "$rc" = red ]; then result=red note="the checks fail: \`$cmd\`"
			else result=base-red note="\`$B\` itself fails the same checks, at $base_sha"; fi
			return 1 ;;
	esac
	if [ -n "$own" ]; then   # it changes its own checks, and no person will look first: the checks of the base must pass too
		new_tree "$tree" "$merged" >>"$LOG" || { note="could not create a worktree"; return 1; }
		while IFS= read -r f; do
			if git cat-file -e "$base_sha:$f" 2>/dev/null; then git -C "$tree" checkout -q "$base_sha" -- "$f"; else rm -rf "${tree:?}/$f"; fi || { note="could not restore $f"; return 1; }
		done <<< "$own"
		checks "$tree" "$cmd" old-checks; rc=$?
		[ "$rc" != 0 ] || [ ! -f "$tree/scripts/knowledge/kb_gate.sh" ] || { kb_check "$tree" "$base_sha"; rc=$?; }
		new_tree "$tree" "$merged" >>"$LOG" || { note="could not create a worktree"; return 1; }
		case "$rc" in
			0) ;;
			124|137) note="the checks of \`$B\` did not finish on it"; return 1 ;;
			*) result=red note="it changes its own checks, and the ones on \`$B\` fail on it: \`$cmd\`"; return 1 ;;
		esac
	fi
	if [ -f "$tree/scripts/knowledge/kb_gate.sh" ]; then
		t0="$(now)"
		kb_check "$tree" "$base_sha"; rc=$?
		timed knowledge "$t0" "$rc"
		case "$rc" in
			0) ;;
			124|137) note="the knowledge check did not finish"; return 1 ;;
			*) result=red note="the knowledge bundle does not validate: \`bash scripts/knowledge/kb_gate.sh origin/$B\`"; return 1 ;;
		esac
	fi
}
judge_review() {
	if [ "$LANE" = 0 ]; then : > "$asked"; else
		asked "$pr" > "$asked" || { note="cannot read the issues it closes"; return 1; }
		# One argument of a command holds 128 KB, and an earlier report and an answer may take 52 of them. Cutting the text would hide a criterion, and merging would still close the issue.
		[ "$(wc -c < "$asked")" -le 60000 ] || { note="the issues it closes are too long for the reviewer to read whole: close fewer of them, or shorten them"; return 1; }
	fi
	# What the reviewer reads: the change as it lands on this base, wherever a rename there has carried it.
	read="$(git diff --no-ext-diff --no-textconv --text "$base_sha" "$merged" | git patch-id --stable | cut -d' ' -f1) $(paste -sd' ' - <<< "$own")$(sha256sum < "$asked" | cut -c1-16)"
	if [ "$LANE" = 0 ]; then
		echo "light lane" > "$J/approvals/$sha"
	elif [ -e "$J/approvals/$sha" ] && ! grep -qx "light lane" "$J/approvals/$sha" \
		&& [ "$read" = "$(cat "$J/approvals/$sha.read" 2>/dev/null)" ]; then   # the same change, and the same question asked about it
		echo "=== already approved at this commit, and it still reads the same" >> "$LOG"
	else
		! reviewer_sleeps || { result=reviewer-limit note="the reviewer's plan reached its usage limit, until $(date -u -d "@$(cat "$J/reviewer-until")" '+%F %H:%M UTC')"; return 1; }   # approved, but the change reads otherwise on the new base
		git -C "$tree" checkout -q -f --detach "$sha" >>"$LOG" 2>&1 || { note="git checkout failed"; return 1; }
		rm -f "$J/tested/$sha" "$J/tested/$sha.holdout"   # another question: what was tested with the last one proves nothing here, and it may have other hidden scenarios
		earlier="$(last_review "$pr")"   # one that passed too: what it called minor stays minor
		answer="${earlier%.review.md}.fix.log"   # what the fixer of that report said, if this commit is its work
		[ -n "$earlier" ] && [ -s "$answer" ] && [ "$(cut -d' ' -f2 "${answer%.fix.log}.fixed" 2>/dev/null)" = "$sha" ] || answer=""
		t0="$(now)"
		( cd "$tree" && timeout -k 60 "${AUTOTEAM_REVIEW_TIMEOUT:-1800}" "$HERE/codex_review.sh" --base "$base_sha" --result "$merged" --out "$review" --asked "$asked" ${earlier:+--earlier "$earlier"} ${answer:+--answer "$answer"} ) 2>>"$LOG" >/dev/null 8>&-; rc=$?   # its words have their own file: in this one they could pass for ours
		tree_sha="$(git rev-parse "$sha^{tree}")" timed review "$t0" "$rc"
		[ "$rc" != 0 ] || { cp "$asked" "$J/approvals/$sha.asked" && echo "$read" > "$J/approvals/$sha.read"; } || { note="cannot write to $J"; return 1; }
		case "$rc" in
			0) ;;
			1) result=red note="the external reviewer asks for changes"; return 1 ;;
			5) result=gate-edit note="its checks pass, but it changes the gate itself, and a gate cannot clear its own changes"; return 1 ;;
			124|137) note="the external reviewer did not answer in time"; return 1 ;;
			127) note="no external reviewer is installed"; return 1 ;;
			*) # Its plan has a limit too. Nothing is wrong with the change, so this is no failed try, and no tests are run again before it can answer.
			   if until_="$(python3 "$HERE/limit.py" "${AUTOTEAM_COOLDOWN_SECONDS:-18000}" "$review" "$review.log")"; then
				echo "$until_" > "$J/reviewer-until"; result=reviewer-limit note="the reviewer's plan reached its usage limit, until $(date -u -d "@$until_" '+%F %H:%M UTC')"; return 1
			   fi
			   note="the external reviewer gave no verdict (exit $rc)"; return 1 ;;
		esac
	fi
}

asked() {  # pr: the issues it says it closes, as their authors wrote them. Nothing is left out in silence
	local info when issues i out; info="$("$HERE/holdout.sh" issues "$1")" && [ -n "$info" ] || return 1
	read -r when issues <<< "$info"
	for i in $issues; do
		if out="$(gh issue view "$i" --json number,title,body --jq '"# Issue \(.number): \(.title)\n\n\(.body)\n"' 2>"$J/gates/$1.asked.err")"; then printf '%s\n\n' "$out"
		elif grep -qi "could not resolve to an issue" "$J/gates/$1.asked.err"; then printf '# Issue %s: there is no such issue\n\n' "$i"   # a typo must not block for ever
		else return 1; fi
	done
	[ ! -e "$J/knowledge/pr-$1" ] || ( export AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH; exec python3 "$HERE/knowledge.py" proof "$1" )   # a correction of knowledge/: the code that proves it
}

kb_check() {  # worktree, base
	( cd "$1" && env -u GH_TOKEN -u GITHUB_TOKEN timeout -k 10 300 bash scripts/knowledge/kb_gate.sh "$2" ) >>"$LOG" 2>&1 </dev/null 8>&-
}

holdout() {  # pr sha merged-commit -> 0 to go on; else sets result and note. Its report never reaches the log a fixer reads.
	local info issues i when out rc
	[ ! -e "$J/tested/$2.holdout" ] || { HOLDOUT="$(cat "$J/tested/$2.holdout")"; return 0; }
	info="$("$HERE/holdout.sh" issues "$1")" && [ -n "$info" ] || { note="cannot read the linked issues"; return 1; }
	read -r when issues <<< "$info"
	# Whoever writes the description could unlink an issue to escape its scenarios: once linked, always judged.
	tr ' ' '\n' <<< "$issues" | grep . >> "$J/gates/$1.issues"
	issues="$(sort -nu "$J/gates/$1.issues")"
	for i in $issues; do
		out="$("$HERE/holdout.sh" judge "$i" "$3" "$when" 2>>"$LOG" 8>&-)"; rc=$?
		case "$rc" in
			0) HOLDOUT="$HOLDOUT, and it does what #$i asks ($out hidden scenarios hold)" ;;
			1) result=red note="it does not do what #$i asks: hidden scenario $out fails. Read the issue again, not only the diff"; return 1 ;;
			3) ;;   # none for this issue
			4) HOLDOUT="$HOLDOUT, but the hidden scenario $out of #$i could not be settled, so a person decides"
			   if [ -n "${BEHIND:-}" ]; then : > "$CAR.person"; continue; fi   # said if the one before lands: this was judged on top of it
			   to_person "$1" || { note="a person must decide, and the pull request cannot be labelled $HUMAN"; return 1; } ;;
			*) note="the hidden scenarios of #$i could not be judged"; return 1 ;;
		esac
	done
	echo "$HOLDOUT" > "$J/tested/$2.holdout"
}

checks() {  # directory, command, stage name -> its exit code
	local rc t1 CPU="" MB="" cost; echo "=== $1: $2" >> "$LOG"; t1="$(now)"
	cost="$(mktemp -d)" || cost=/nonexistent; local owner="$BASHPID"   # a measure that cannot be taken changes no verdict
	# What it costs, to know how many this machine can hold. Memory shared between processes counts for each: too much, never too little.
	( while sleep 2 && kill -0 "$owner"; do ps -A -o pid=,ppid=,rss= | awk -v me="$(cat "$cost/pid" 2>/dev/null || echo none)" '{up[$1] = $2; kb[$1] = $3}
		END {for (p in up) {q = p; while (q in up && q != me && q > 1) q = up[q]; if (q == me) s += kb[p]} print int(s / 1024)}' >> "$cost/mb"; done ) >/dev/null 2>&1 8>&- & local watch=$!
	# The project's tests have no use for these tokens. (They still run as your user.)
	# Nothing of ours may run between the two commands, not even a clock: the second can see what the first left behind.
	# Not "&&": bash would then ignore a "set -e" of the first, and test after an install that failed. A "case" leaves PIPESTATUS as it is.
	( echo "$BASHPID" 2>/dev/null > "$cost/pid"; cd "$1" && env -u GH_TOKEN -u GITHUB_TOKEN -u ANTHROPIC_API_KEY -u OPENAI_API_KEY -u CLAUDECODE \
		timeout -k 60 "${AUTOTEAM_GATE_TIMEOUT:-3600}" bash -c "$(printf '{ %s\n}\ncase $? in 0) ;; *) exit $? ;; esac\n{ %s\n}' "${AUTOTEAM_PREPARE_CMD:-:}" "$2")"; rc=$?; times 2>/dev/null > "$cost/cpu"; exit "$rc" ) >>"$LOG" 2>&1 </dev/null 8>&-; rc=$?
	kill "$watch" 2>/dev/null; wait "$watch" 2>/dev/null
	CPU="$(sed -n 2p "$cost/cpu" 2>/dev/null | awk '{for (i = 1; i <= 2; i++) {split($i, t, /[ms]/); s += t[1] * 60 + t[2]}; printf "%d", s + 0.99}')"
	MB="$(sort -n "$cost/mb" 2>/dev/null | tail -1)"; rm -rf "$cost"
	timed "$3" "$t1" "$rc"
	return "$rc"
}

conclude() {  # pr sha result note review-file
	local pr="$1" sha="$2" result="$3" note="$4" review="$5" n next body lane="" head
	record "$pr" "$sha" "$result" "$note"; say "#$pr $result: $note"
	[ -z "${LANE:-}" ] || lane="
Lane $LANE: $LANE_WHY."
	case "$result" in
		green)
			head="Gate: green"; next="Next: \`merge_pr.sh\` merges it, or says why a person must."
			[ "$LANE" = 0 ] && next="No second model read this change, it only touches light paths. $next"
			set_state "$pr" gate:green
			if [ "$(count "$pr" "$sha" green)" -gt 1 ]; then merge_one "$pr" "$sha"; return; fi ;;   # same commit, only the base moved
		red)
			n="$(count "$pr" "" red)"; head="Gate: changes required (round $n)"
			set_state "$pr" gate:changes-required
			if [ "$n" -gt "$FIX_ROUNDS" ]; then to_person "$pr"; next="Next: a person. $FIX_ROUNDS automatic fix(es) allowed, none left."
			else next="Next: a fresh agent fixes it (attempt $n of $FIX_ROUNDS)."; fi ;;
		human|gate-edit)
			head="Gate: a person must take this"; next="Next: a person reviews and merges it."
			set_state "$pr" ""; to_person "$pr" ;;
		base-red)
			head="Gate: waiting for \`$B\`"; next="This says nothing about the change. Next: it is judged again when \`$B\` moves."
			set_state "$pr" gate:unavailable
			[ "$(count "$pr" "$sha" base-red)" -le 1 ] || return ;;
		reviewer-limit)
			head="Gate: waiting for the reviewer"; next="This says nothing about the change. Next: it is judged again then."
			set_state "$pr" gate:unavailable
			[ "$(count "$pr" "$sha" reviewer-limit)" -le 1 ] || return ;;
		*)
			n="$(count "$pr" "$sha" unavailable)"; head="Gate: could not run"
			set_state "$pr" gate:unavailable
			if [ "$n" -gt 3 ]; then to_person "$pr"; next="Next: a person. Three retries did not help. Fix the cause, remove \`$HUMAN\`, add \`gate:requested\`."
			elif [ "$n" -gt 1 ]; then return      # said once is enough
			else next="This says nothing about the change. Next: it is asked again automatically."; fi ;;
	esac
	body="### $head

Commit \`${sha:0:12}\`: $note.$lane
$next"
	[ "$result" != red ] || body="$body
Full log, on the gate's machine: \`.team/journal/gates/$pr-$(round_of "$pr").log\`"
	if [ -n "$review" ] && [ -s "$review" ]; then body="$body

<details><summary>What the external reviewer wrote</summary>

$(head -c 40000 "$review")

</details>"; fi
	comment "$pr" "$body"
	[ "$result" != green ] || merge_one "$pr" "$sha"
}

merge_one() {  # pr sha
	local pr="$1" sha="$2" out rc LANE="" LANE_WHY=""
	# Approved against these criteria. Edited since, one more issue closed, or approved before this was kept: read again.
	if [ -e "$J/approvals/$sha" ] && ! grep -qx "light lane" "$J/approvals/$sha"; then
		out="$(asked "$pr")" || { say "#$pr cannot read the issues it closes, not merged now"; return; }
		[ "$out" = "$(cat "$J/approvals/$sha.asked" 2>/dev/null || echo none)" ] || { say "#$pr what was asked has changed since the review"; rm -f "$J/approvals/$sha.read" "$J/tested/$sha.holdout"; set_state "$pr" gate:requested; return; }
	fi
	out="$("$HERE/merge_pr.sh" "$pr" "$sha" 2>&1)"; rc=$?
	say "#$pr merge_pr.sh ($rc): $(tail -1 <<< "$out")"
	case "$rc" in 0|9) did; left_for_later "$pr" "$sha" ;; esac
	case "$rc" in
		9) record "$pr" "$sha" merged "on a base that had just moved, tested again before any deploy" ;;
		0) record "$pr" "$sha" merged ""
		   if out="$("$HERE/deploy.sh" 2>&1 8>&-)"; then say "$(tail -1 <<< "$out")"
		   else say "$(tail -1 <<< "$out")"; comment "$pr" "### Merged, but not deployed

$(tail -1 <<< "$out")"; fi ;;
		5) record "$pr" "$sha" human "approved, and a person must merge it" ;;
		4) conclude "$pr" "$sha" red "$(sed 's/^NOT MERGED: //' <<< "$out" | tail -1)" "" ;;
		8) set_state "$pr" gate:requested ;;
		10) ! repairs_night "$pr" || set_state "$pr" gate:requested ;;   # judged before the night went red
		3|7) [ $(( $(date +%s) - $(last "$pr" 1) )) -lt 86400 ] || conclude "$pr" "$sha" human "green for a day and still not mergeable: $(tail -1 <<< "$out")" "" ;;
	esac
}

left_for_later() {  # pr, sha: what the reviewer noted without refusing. One issue, not for the loop: whether it is worth doing is for a person
	local f list url; f="$(head -1 "$J/approvals/$2" 2>/dev/null)"; [ -f "$f" ] || return 0   # the report that approved this commit. A light change has none
	list="$(sed -n 's/^[[:space:]]*[-*]*[[:space:]]*LATER: */- /p' "$f" | head -20 | cut -c1-600)"; [ -n "$list" ] || return 0
	url="$(printf '%s\n' "Noted by the external reviewer of #$1, which is merged. None of it was a reason to refuse it. Nobody has checked these, and the loop does not pick them up: close this, or label what is worth doing." "" "$list" \
		| sed "s/@/@$(printf '\342\200\213')/g" | gh issue create --title "Left for later by #$1" --body-file -)" && say "#$1 left for later: ${url##*/}" || say "WARNING: could not open an issue for what #$1 left"
}

# ── One pass of the fixer: a fresh agent, one attempt per red verdict ───────────────────────────
fix_pass() {
	[ ! -e "$TEAM/PAUSE" ] || return 0
	exec 7>"$TEAM/.fix.lock"
	flock -n 7 || return 0
	local n labels head list until_
	list="$(prs gate:fixing)" || return 1
	while IFS=$'\t' read -r n labels head; do   # its fixer was killed: we hold the lock
		[ -n "$n" ] || continue
		if [ "$(last "$n" 2) $(last "$n" 3)" = "$head fixed" ]; then set_state "$n" gate:requested && did; else set_state "$n" gate:changes-required; fi   # it had finished: judge its work
	done <<< "$list"
	[ "$FIX_ROUNDS" -gt 0 ] || return 0
	until_="$(cat "$TEAM/.cooldown" 2>/dev/null || echo 0)"
	[ "${until_:-0}" -le "$(date +%s)" ] 2>/dev/null || { say "no fix until the usage limit resets"; return 0; }
	list="$(prs gate:changes-required)" || return 1
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] && ! has "$labels" "$HUMAN" && ! has "$labels" "$HOLD" && [ "$(last "$n" 2)" = "$head" ] && [ "$(last "$n" 3)" != fix-failed ] && [ "$(count "$n" "" red)" -le "$FIX_ROUNDS" ] || continue
		fix_one "$n" "$head"; break
	done <<< "$list"
}

fix_one() {  # pr sha
	local pr="$1" sha="$2" branch tree="$TREES-fix-$1" note new out log review rc
	branch="$(gh pr view "$pr" --json headRefName --jq .headRefName)" || return 1
	give_up() { drop_tree "$tree"; record "$pr" "$sha" fix-failed "$1"; did; say "#$pr fix failed: $1"; to_person "$pr"; set_state "$pr" gate:changes-required
		comment "$pr" "### Fix: a person must take this

$1"; }
	# The name ends up in a command an agent types.
	[[ "$branch" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] && [ "$branch" != "$B" ] || { give_up "The branch name \`$branch\` is not one the fixer accepts."; return; }
	[ "$(count "$pr" "$sha" fix-start)" -lt 2 ] || { give_up "The fixer was interrupted twice on this commit."; return; }
	note="$(awk -F'\t' '$3 == "red" {l = $4} END {print l}' "$J/gates/$pr.tsv")"
	log="$J/gates/$pr-$(round_of "$pr").log"; review="${log%.log}.review.md"
	set_state "$pr" gate:fixing || return 1
	record "$pr" "$sha" fix-start "$note"; did; say "#$pr fix starts at ${sha:0:12}: $note"
	git fetch -q origin "$B" "$branch" && out="$(new_tree "$tree" "$sha")" || { give_up "Could not prepare a worktree: $(head -1 <<< "${out:-git fetch failed}")"; return; }
	out="${log%.log}.fix.log"
	( cd "$tree" && timeout -k 60 "${AUTOTEAM_RUN_TIMEOUT:-7200}" env -u CLAUDECODE claude -p "$(cat "$HERE/fix_prompt.md")

## This pull request
- number: $pr
- branch: $branch
- base branch: $B
- your worktree, already created: $tree
- the verdict: $note
- the gate's log: $log
- the external reviewer's report: $([ -s "$review" ] && echo "$review" || echo "none this round")
- refused so far: $(count "$pr" "" red) time(s)$(ls -1 "$J/gates/$pr"-*.review.md "$J/gates/$pr"-*.fix.log 2>/dev/null | grep -vxF -e "$review" -e "$out" | sort -V | awk '{printf "\n  earlier: %s", $0}')
- setup command: ${AUTOTEAM_PREPARE_CMD:-none}
- validate command: $AUTOTEAM_VALIDATE_CMD" \
		--permission-mode bypassPermissions --model "$AUTOTEAM_MODEL" --max-turns "$AUTOTEAM_MAX_TURNS" --output-format text ) > "$out" 2>&1 </dev/null 7>&-; rc=$?
	new="$(git ls-remote origin "refs/heads/$branch" | cut -f1)"
	# Only if claude failed: a fixer may well write "quota exceeded" about the code it is fixing.
	if [ "$rc" != 0 ] && [ "$new" = "$sha" ] && [ "$(count "$pr" "$sha" fix-quota)" -lt 8 ] && limited "$out"; then
		record "$pr" "$sha" fix-quota ""; awk -F'\t' '$3 != "fix-start"' "$J/gates/$pr.tsv" > "$J/gates/$pr.new" && mv "$J/gates/$pr.new" "$J/gates/$pr.tsv"
		say "#$pr its fix waits"; drop_tree "$tree"; set_state "$pr" gate:changes-required; return
	fi
	[ -n "$new" ] || { give_up "The branch \`$branch\` disappeared."; return; }
	[ "$new" != "$sha" ] || { give_up "The fixer pushed nothing. If it left a comment, its reason is there."; return; }
	git fetch -q origin "$branch" && git merge-base --is-ancestor "$sha" "$new" || { give_up "The fixer rewrote the history of \`$branch\`, which it must never do."; return; }
	echo "$sha $new" > "${log%.log}.fixed"; drop_tree "$tree"; record "$pr" "$new" fixed "$note"; say "#$pr fixed at ${new:0:12}, back to the gate"
	set_state "$pr" gate:requested
}

# ── The page a person reads before deciding on a risky change ───────────────────────────────────
waiting_pass() {  # what waits for the owner, for the morning page: every open issue and pull request that carries $HUMAN,
	# and those that carry $HOLD when the last word there is a question: the others are the owner's own choice
	[ "${AUTOTEAM_MORNING:-0}" = 1 ] || return 0
	local kind label keep out; out="$(mktemp "$J/.waiting.XXXXXX")" || return 0
	for kind in pr issue; do for label in "$HUMAN" "$HOLD"; do
		keep=.; [ "$label" = "$HUMAN" ] || keep='select((.said[-1] // "") | test("(^|\\n)\\*\\*The question\\.\\*\\*"))'
		# Words from outside never stand for ours: only comments of this account are kept. The page says when 100 are not all of them.
		gh "$kind" list --state open --label "$label" --limit 100 --json number,title,url,comments,labels \
			--jq ".[] | select(\"$label\" == \"$HUMAN\" or ([.labels[].name | ascii_downcase] | index(\"$(low "$HUMAN")\") | not)) | {kind: \"$kind\", number, title, url, said: [.comments[]? | select(.viewerDidAuthor == true) | .body // empty | .[:4000]][-8:]} | $keep | tojson" >> "$out" || { rm -f "$out"; say "WARNING: could not list what waits for a person"; return 0; }
	done; done
	mv "$out" "$J/waiting"
}
packet_pass() {
	[ "${AUTOTEAM_PACKET:-1}" = 1 ] && [ ! -e "$TEAM/PAUSE" ] || return 0
	exec 7>"$TEAM/.fix.lock"; flock -n 7 || return 0        # one agent at a time: a fixer, or this
	[ "$(cat "$TEAM/.cooldown" 2>/dev/null || echo 0)" -le "$(date +%s)" ] 2>/dev/null || return 0
	local n labels head list
	list="$(prs "$HUMAN")" || return 1
	while IFS=$'\t' read -r n labels head; do
		[ -n "$n" ] && ! has "$labels" "$HOLD" || continue
		[ "$(count "$n" "$head" packet)" = 0 ] && [ "$(count "$n" "$head" packet-failed)" -lt 3 ] || continue
		# Only what the gate cleared, and only if the change itself is why a person is asked. With
		# merging turned off every pull request waits for a person, and most need no page.
		[ "$(count "$n" "$head" green)$(count "$n" "$head" gate-edit)" != 00 ] || continue
		git fetch -q origin "$B" "pull/$n/head" || continue
		[ "$("$HERE/lane.sh" "origin/$B" "$head" 2>/dev/null | sed -n 's/^LANE=//p')" = 2 ] || [ "${AUTOTEAM_AUTOMERGE:-0}" != 0 ] || continue
		packet_one "$n" "$head"; break
	done <<< "$list"
}

cut_at() {  # bytes; says so when it cuts, or half a change would be described as the whole
	local text; text="$(cat)"
	head -c "$1" <<< "$text"
	[ "$(printf %s "$text" | wc -c)" -le "$1" ] || printf '\n[CUT HERE: only the first %s bytes are shown. Say in the page that you did not see the rest.]\n' "$1"
}

packet_one() {  # pr sha
	local pr="$1" sha="$2" tree="$TREES-packet-$1" out log issue page rc missing=""
	log="$J/gates/$pr-$(round_of "$pr").log"; out="${log%.log}.packet.md"
	failed() { record "$pr" "$sha" packet-failed "$1"; say "#$pr page not posted: $1 (see $out and $out.log)"; }
	say "#$pr writing the page for the person who decides"
	new_tree "$tree" "$sha" >/dev/null || { failed "no worktree"; return; }
	issue="$("$HERE/holdout.sh" issues "$pr" | cut -d' ' -f2)"
	{ cat "$HERE/packet_prompt.md"
	  printf '\n## Why a person is asked\n'; "$HERE/lane.sh" "origin/$B" "$sha" 2>/dev/null | sed -n 's/^WHY=/- /p' | cut_at 4000
	  material "$pr" "$issue" "$log" "origin/$B...$sha"
	} > "$out.prompt"
	reader "$tree" "$out"; rc=$?
	rm -f "$out.prompt"; drop_tree "$tree"
	[ "$rc" != 75 ] || return
	[ "$rc" = 0 ] || { failed "its author stopped with exit $rc"; return; }
	page="$(sed -n '/^### A decision is needed/,$p' "$out")"
	headings "$page" "The question." "What is wrong today." "If you merge." "If you do not." "What was checked." "What could still go wrong." || { failed "$missing"; return; }
	comment "$pr" "$page

<sub>Written by an agent from commit \`${sha:0:12}\`. It read the change, it did not run it.</sub>" || { failed "GitHub refused the comment"; return; }
	record "$pr" "$sha" packet ""; say "#$pr page posted"; did
}

material() {  # pr or "", issue or "", log, range -> what somebody who has to describe a change is given
	local pr="$1" issue="$2" log="$3"
	# The first such line only: after it, the log is what the project's own tests print.
	printf '\n## What the script ran\n'; grep -sm1 -F "=== $TREES-gate-$pr: " "$log" | sed 's/^=== [^:]*: //; s/$/ — passed, on the result of the merge/' | grep . || echo "Unknown: nothing shows that the gate tested this commit as it was merged."
	printf '\n## What the external reviewer wrote\n'
	if [ -s "${log%.log}.review.md" ]; then cut_at 20000 < "${log%.log}.review.md"; else echo "Nothing to show: it did not read this change, or it had approved this commit in an earlier round."; fi
	printf '\n## The pull request\n'; [ -z "$pr" ] || gh pr view "$pr" --json title,body --jq '.title + "\n\n" + (.body // "")' | cut_at 8000
	printf '\n## The issue\n'
	if [ -n "$issue" ]; then gh issue view "$issue" --json title,body --jq '.title + "\n\n" + (.body // "")' | cut_at 8000; else echo "none linked"; fi
	printf '\n## The diff\n'; git diff "$4" | cut_at 100000
}

headings() {  # text, headings... -> are they all there? Else says why in $missing
	local text="$1" h; shift
	for h; do grep -qF "**$h**" <<< "$text" || { missing="it has no \"$h\""; return 1; }; done
	[ "${#text}" -le 8000 ] || { missing="too long"; return 1; }
}

reader() {  # worktree, output file; the prompt is beside it. Exit 75: usage limit, ask later
	local tree="$1" out="$2" rc
	# It can read this worktree and nothing else, and takes no instructions from the CLAUDE.md in it.
	( cd "$tree" && timeout -k 60 900 env -u CLAUDECODE claude -p --restricted --safe-mode --strict-mcp-config --tools "Read,Grep,Glob" \
		--model "$AUTOTEAM_MODEL" --max-turns 40 --output-format text ) < "$out.prompt" > "$out" 2>"$out.log" 7>&-; rc=$?
	[ "$rc" = 0 ] || ! limited "$out" "$out.log" || return 75
	return "$rc"
}

# ── The text the owner reads the next morning, one for each change on the base branch ───────────
morning_start() {  # before anything merges, or the first changes would never be shown
	[ "${AUTOTEAM_MORNING:-0}" = 1 ] || return 0
	mkdir -p "$J/changes" || return 1
	# Up to this commit, the owner has read. The dashboard moves it. The first day starts here.
	[ -s "$J/reviewed" ] || { git fetch -q origin "$B" && git rev-parse "origin/$B" > "$J/reviewed"; } || return 1
	# What this gate goes by. The dashboard must not guess it from a checkout that may be older. Its date says when the gate last ran.
	printf 'base=%s\nnights=%s\n' "$B" "${AUTOTEAM_NIGHTLY_CMD:+on}" > "$J/effective.new" && mv "$J/effective.new" "$J/effective"
}
morning_pass() {
	[ "${AUTOTEAM_MORNING:-0}" = 1 ] && [ -s "$J/reviewed" ] && [ ! -e "$TEAM/PAUSE" ] || return 0
	exec 7>"$TEAM/.fix.lock"; flock -n 7 || return 0
	[ "$(cat "$TEAM/.cooldown" 2>/dev/null || echo 0)" -le "$(date +%s)" ] 2>/dev/null || return 0
	git fetch -q origin "$B" || return 1
	local c f
	for c in $(git rev-list --first-parent --reverse "$(cat "$J/reviewed")..origin/$B" ); do
		f="$J/changes/$c"
		[ ! -e "$f.md" ] && [ "$(cat "$f.tries" 2>/dev/null)" != xxx ] || continue
		change_one "$c" "$f"; break
	done
}
# ── What the code has made false in knowledge/ ──────────────────────────────────────────────────
knowledge_pass() {  # one question to the reviewer: about what was merged, what is to be corrected, or one page. Only when nothing else moved
	[ ! -e "$TEAM/PAUSE" ] && git cat-file -e "origin/$B:scripts/knowledge/kb.py" 2>/dev/null || return 0
	exec 6>"$TEAM/.knowledge.lock"; flock -n 6 || return 0
	! reviewer_sleeps || return 0
	export AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH AUTOTEAM_VALIDATOR_CMD AUTOTEAM_REVIEW_TIMEOUT AUTOTEAM_COOLDOWN_SECONDS
	local what rc out
	for what in changes confirm pages; do
		out="$(python3 "$HERE/knowledge.py" "$what" 2>&1 6>&-)"; rc=$?
		[ -z "$out" ] || say "$out"
		[ "$rc" = 3 ] || return   # one question at each wake: nothing waits for the next one
	done
}
usage_pass() {  # what the agents used, for the morning page. Their own files say it. It can fail without stopping anything
	[ -z "$(find "$J/usage.last" -mmin -360 2>/dev/null)" ] || return 0
	touch "$J/usage.last"   # before: what fails is not tried again at each wake
	export AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH AUTOTEAM_WORKTREE_PREFIX
	local what out
	for what in collect sum; do out="$(timeout -k 10 120 python3 "$HERE/usage.py" "$what" 2>&1)" || { say "what the agents used is not known: $(tail -1 <<< "$out")"; return 0; }; done
}
correct_pass() {  # each sentence goes to a second reader, which did not find it. What it writes goes back to the reviewer. Then one pull request a day
	[ ! -e "$TEAM/PAUSE" ] && [ -s "$J/knowledge/found.json" ] && git cat-file -e "origin/$B:scripts/knowledge/kb.py" 2>/dev/null || return 0
	exec 6>"$TEAM/.knowledge.lock"; flock -n 6 || return 0
	export AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH AUTOTEAM_HUMAN_LABEL AUTOTEAM_SENSITIVE_PATHS
	local ask="$J/knowledge/second" tree="$TREES-knowledge" rc
	knows() { local out rc; out="$(python3 "$HERE/knowledge.py" "$@" 2>&1 6>&- 7>&-)"; rc=$?; [ -z "$out" ] || say "$out"; return "$rc"; }
	knows settle || return
	drop_tree "$tree"; knows correct "$tree"; rc=$?
	[ "$rc" != 0 ] || { did; return; }
	[ "$rc" = 3 ] && knows second "$ask.prompt" || return
	exec 7>"$TEAM/.fix.lock"; flock -n 7 || return 0   # one agent at a time
	[ "$(cat "$TEAM/.cooldown" 2>/dev/null || echo 0)" -le "$(date +%s)" ] 2>/dev/null || return 0
	new_tree "$tree" "origin/$B" >/dev/null || { say "knowledge: no worktree for the second reader"; return; }
	reader "$tree" "$ask" 6>&-; rc=$?; drop_tree "$tree"; exec 7>&-
	[ "$rc" != 75 ] || return
	[ "$rc" = 0 ] || : > "$ask"
	knows answers "$ask"
}
change_one() {  # commit, file without its extension
	local c="$1" f="$2" tree="$TREES-change" pr issue="" page rc missing="" head log=/dev/null
	pr="$(git log -1 --format=%s "$c" | sed -nE 's/^Merge pull request #([0-9]+) .*/\1/p; s/.*\(#([0-9]+)\)$/\1/p')"
	if [ -s "$f.gate" ]; then pr="$(cat "$f.gate")"; log="$J/gates/$pr-$(round_of "$pr").log"   # merge_pr.sh wrote it
	elif [ -n "$pr" ]; then   # anybody can write "(#7)" in a commit: GitHub says which commit #7 became
		head="$(gh pr view "$pr" --json mergeCommit --jq '.mergeCommit.oid // "-"')" || gh repo view --json defaultBranchRef >/dev/null || return   # GitHub is down: later
		[ "$head" = "$c" ] || pr=""
	fi
	"$HERE/lane.sh" "$c^1" "$c" > "$f.lane" 2>/dev/null; [ -z "$pr" ] || echo "PR=$pr" >> "$f.lane"
	say "describing ${c:0:12}${pr:+ (#$pr)} for the morning"
	new_tree "$tree" "$c" >/dev/null || return
	[ -z "$pr" ] || issue="$("$HERE/holdout.sh" issues "$pr" | cut -s -d' ' -f2)"
	{ cat "$HERE/change_prompt.md"
	  printf '\n## The commit\n'; git log -1 --format=%B "$c" | cut_at 4000
	  material "$pr" "$issue" "$log" "$c^1...$c"
	} > "$f.out.prompt"
	reader "$tree" "$f.out"; rc=$?
	rm -f "$f.out.prompt"; drop_tree "$tree"
	[ "$rc" != 75 ] || return
	page="$(sed -n '/^### /,$p' "$f.out")"
	if [ "$rc" != 0 ]; then missing="its author stopped with exit $rc"
	elif headings "$page" "What changed." "What was checked." "What is missing." "What could go wrong." "Worth a look."; then
		printf '%s\n' "$page" > "$f.new" && mv "$f.new" "$f.md" && rm -f "$f.out" "$f.out.log" "$f.tries" && did; return
	fi
	printf x >> "$f.tries"; say "${c:0:12} not described: $missing (see $f.out)"
}

main "$@"; exit $?
