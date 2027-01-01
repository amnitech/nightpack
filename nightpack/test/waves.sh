#!/usr/bin/env bash
# waves.sh — does a campaign go on by itself, and does it stop when it should?
# Hermetic: a scratch repo, a fake `gh` with real state, a stub reviewer. Needs jq.
# Usage: bash nightpack/test/waves.sh [start | go | review | loop]   (default: all, in parallel)
set -uo pipefail
GROUPS_="start go review loop"
if [ $# = 0 ]; then
	out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT; rc=0
	for g in $GROUPS_; do bash "$0" "$g" > "$out/$g" 2>&1 & eval "pid_$g=$!"; done
	for g in $GROUPS_; do eval "wait \$pid_$g" || rc=1; echo "-- $g"; cat "$out/$g"; done
	[ "$rc" = 0 ] && echo "WAVES PASS" || echo "WAVES FAIL"; exit "$rc"
fi
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GH_STATE="$tmp/gh.json" GH_LOG="$tmp/gh.log" ORIGIN="$tmp/o.git" T="$tmp" HOME="$tmp"
command -v jq >/dev/null || { echo "jq is required"; exit 1; }
failed=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s\n      got      %s\n      expected %s\n' "$1" "$2" "$3"; failed=1; sed 's/^/      | /' "$tmp/out" | tail -8; fi; }

git init -q --bare "$ORIGIN" 2>/dev/null; git init -q "$tmp/repo" 2>/dev/null; cd "$tmp/repo" || exit 1
git checkout -q -b trunk; git remote add origin "$ORIGIN"; mkdir -p .team/journal "$tmp/bin"
cp "$KIT"/core/team/*.sh "$KIT"/core/team/*.py "$KIT"/core/team/*_prompt.md "$KIT/core/team/closes.jq" .team/; echo playbook > .team/orchestrator.md
cp "$KIT/test/lib/fake_gh.py" "$tmp/bin/gh"
printf '#!/usr/bin/env bash\necho x >> "$T/reads"; printf %%s "${@: -1}" > "$T/prompt"; cat > "$T/stdin"; pwd > "$T/where"; bash "$T/answer"\n' > "$tmp/bin/reviewer"
printf '#!/usr/bin/env bash\necho x >> "$T/claudes"; printf "%%s\\n" "$@" | tee "$T/given" >> "$T/orders"; [ ! -e "$T/limit" ] || { echo "usage limit reached"; exit 1; }\n' > "$tmp/bin/claude"
chmod +x "$tmp/bin/"*; export PATH="$tmp/bin:$PATH"
config() { { cat "$KIT/core/team/autoteam.config.example.sh"; cat <<C
AUTOTEAM_REPO="$tmp/repo"; AUTOTEAM_BASE_BRANCH=trunk; AUTOTEAM_PATH_PREPEND="$tmp/bin"; AUTOTEAM_WORKTREE_PREFIX=wt; AUTOTEAM_VALIDATE_CMD=true
AUTOTEAM_VALIDATOR_CMD="$tmp/bin/reviewer"; AUTOTEAM_AUTOMERGE=all; AUTOTEAM_NIGHTLY_CMD="echo x >> $tmp/nights"; AUTOTEAM_MORNING=1
autoteam_deploy() { :; }
$*
C
	} > .team/autoteam.config.sh; }
printf '.team/journal/\n.team/.*lock\n.team/.cooldown\n.team/PAUSE\n' > .gitignore
config; git add -A; git commit -qm base; git push -q origin trunk; B0="$(git rev-parse HEAD)"
echo '{"prs": {}, "issues": {}}' > "$GH_STATE"
state() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
for i in 1 2 3 4 5; do state ".issues[\"$i\"] = {state: \"OPEN\", title: \"issue $i\", labels: []}"; done
# W1: A does 1 and 2, B does 3 after A. W2: C does 4 after B. 5 is deferred.
plan() {
	jq -n --arg b "$B0" '{schema_version: 1, synthetic: false, repository: "o/r", base: $b, complete: true, campaign: "spring", progression: "automatic", auto_merge: true,
		issues: [range(1; 6) | {id: ., title: "issue \(.)", revision: 1, readiness: "ready", acceptance: [{id: "\(.).1", criterion: "thing \(.) works"}]}],
		waves: [{id: "W1", batches: [{id: "A", issues: [1, 2], depends_on: [], test_profile: "unit", reason: "r"}, {id: "B", issues: [3], depends_on: ["A"], test_profile: "unit", reason: "r"}]},
			{id: "W2", batches: [{id: "C", issues: [4], depends_on: ["B"], test_profile: "unit", reason: "r"}]}], deferred: [5]}' | jq "${1:-.}" > "$tmp/plan.json"
}
w() { python3 .team/wave.py "$@" > "$tmp/out" 2>&1; }
next() { w next; local rc=$?; [ "$rc" = 0 ] && paste -sd'|' "$tmp/out" || echo "rc $rc"; }
is() { jq -r '.status + " " + (.wave | tostring) + " " + (.corrections | length | tostring)' .team/journal/campaign/state.json; }
why() { jq -r '.why[]' .team/journal/campaign/state.json | grep -c -- "$1"; }
opened() {  # number, body, labels: a pull request
	git fetch -q; git checkout -q -B "b$1" origin/trunk; mkdir -p src; echo "$1" > "src/$1.txt"; git add src; git commit -qm "$1"; git push -q -f origin "b$1"; git checkout -q trunk
	state ".prs[\"$1\"] = {state: \"OPEN\", isDraft: false, isCrossRepository: false, baseRefName: \"trunk\", headRefName: \"b$1\", labels: $3, body: \"$2\", statusCheckRollup: []}"; links "$1" "$2"
}
links() { state ".prs[\"$1\"].closingIssuesReferences = [$(grep -oE '[0-9]+' <<< "$2" | sed "s/.*/{number: &, repository: {name: \"${3:-r}\", owner: {login: \"o\"}}}/" | paste -sd, -)]"; }
lands() {  # number, body: a pull request, merged. Its issues are closed as GitHub would
	opened "$1" "$2" '[]'; links "$1" "$2"; gh pr merge "$1" --match-head-commit "$(git rev-parse "b$1")"
	for i in $(grep -oE '[0-9]+' <<< "$2"); do state ".issues[\"$i\"].state = \"CLOSED\""; done
}
tip() { git -C "$ORIGIN" rev-parse trunk; }
night() { printf '1\t%s\t%s\t1\n' "$(tip)" "$1" >> .team/journal/nights.tsv; }
says() { local n i; n="$1"; shift; for i in $(seq "$n"); do echo "CRITERION C$i: MET - seen"; done; echo "TOGETHER: MET - fine"; for i; do echo "$i"; done; }
answers() { { echo "cat <<'A'"; cat; echo A; } > "$tmp/answer"; rm -f "$tmp/reads"; }
reads() { [ -e "$tmp/reads" ] && wc -l < "$tmp/reads" | tr -d ' ' || echo 0; }

start() {
refused() { plan "$2"; w start "$tmp/plan.json"; ok "refused: $1" "$? $(grep -c "$3" "$tmp/out") $([ -e .team/journal/campaign/state.json ]; echo $?)" "2 1 1"; }
refused "an invented plan"                 '.synthetic = true'                               synthetic
refused "an incomplete one"                '.complete = false'                               'not complete'
refused "one that wants to be asked"       '.progression = "supervised"'                     'without asking'
refused "one that forbids merging"         '.auto_merge = false'                             'without asking'
refused "another repository"               '.repository = "o/other"'                         'and this is o/r'
refused "a base that is not ours"          '.base = "1111111111111111111111111111111111111111"' 'is not in trunk'
refused "an issue in two batches"          '.waves[1].batches[0].issues = [4, 1]'            'in two batches'
refused "an issue that is not ready"       '.issues[2].readiness = "blocked"'                'issue 3 is not ready'
refused "a broken plan"                    '.waves[0].batches[0].issues = [77]'              'no issue 77'
state '.issues["3"].labels = ["Human-Required"]'; refused "an issue a person has" . 'labelled human-required'
state '.issues["3"] |= (.labels = [] | .state = "CLOSED")'; refused "an issue already closed" . '#3 is closed'
state '.issues["3"].state = "OPEN"'
refused "a name we use ourselves"          '.waves[0].batches[0].id = "correction-1" | .waves[0].batches[1].depends_on = []' 'that name is used'
opened 9 "Closes #4" '[]'; refused "an issue somebody is already doing" . '#9 is open'; state '.prs["9"].state = "CLOSED"'
( flock 9; refused "while an agent is at work" . 'loop is at work'; exit "$failed" ) 9> .team/.orchestrator.lock || failed=1
for s in AUTOTEAM_AUTOMERGE=0 AUTOTEAM_NIGHTLY_CMD= AUTOTEAM_MORNING=0; do config "$s"; refused "$s" . "${s%=*}"; done; config
ok "no campaign: the loop is told so"      "$(next)" "rc 3"
plan; w start "$tmp/plan.json"; ok "a good plan starts" "$? $(is)" "0 working 0 0"
w start "$tmp/plan.json"; ok "a second one is refused" "$? $(grep -c 'is active' "$tmp/out")" "2 1"
rm "$tmp/plan.json"; ok "the plan is a frozen copy" "$(next)" "batch 1: #1 #2"
( flock 9; w stop; ok "not while the loop is at it" "$? $(grep -c 'right now' "$tmp/out")" "1 1" ) 9> .team/.campaign.lock
w stop; ok "stopped: back to the labels, history kept" "$? $(next) $(ls -d .team/journal/campaign-* | wc -l | tr -d ' ')" "0 rc 3 1"
}

go() {
plan; w start "$tmp/plan.json"
ok "only what can start now"               "$(next)" "batch 1: #1 #2"
# What the list of merged pull requests says, at each length that a page or a limit could cut, whatever comes before the one that matters.
cp "$GH_STATE" "$tmp/few"; asked() { python3 -IB -c 'import sys; sys.path.insert(0, ".team"); import wave; c = wave.Campaign(); c.load(); f = c.pull_requests("merged"); print(len(f), len({p["number"] for p in f}), [p["number"] for p in f if 1 in p["closes"]])'; }
for n in 499 500 501 1200; do
	state ".prs = ([range(1000; 1000 + $n) | {key: tostring, value: {state: \"MERGED\", labels: [], baseRefName: \"trunk\", headRefName: \"x\", body: \"\", updatedAt: (4000000000 - . | todate)}}] | from_entries) | .prs[\"$((999 + n))\"].closingIssuesReferences = [{number: 1, repository: {name: \"r\", owner: {login: \"o\"}}}]"
	ok "merged, $n of them: all are read, once" "$(asked)" "$n $n [$((999 + n))]"
done
state '.meanwhile = ["2199", "2096-12-01T00:00:00Z"]'; ok "one jumps to the front while the pages are turned: not missed" "$(asked)" "1200 1200 [2199]"
state '.prs[].updatedAt = "2096-12-01T00:00:00Z"'; ok "all changed in the same second: it ends" "$(asked)" "1200 1200 [2199]"
state '.prs["2199"].updatedAt = "2001-01-01T00:00:00Z"'; ok "what is older than the campaign is not asked" "$(asked)" "1199 1199 []"
state '.throttled = true'; before="$(jq .offered .team/journal/campaign/state.json)"; ok "GitHub stops in the middle: no conclusion" "$(next) $(is) $([ "$before" = "$(jq .offered .team/journal/campaign/state.json)" ]; echo $?)" "rc 1 working 0 0 0"
cp "$tmp/few" "$GH_STATE"; next > /dev/null; state '.'
opened 11 "Closes #1, closes #2" '["gate:requested"]'; ok "in the gate: nothing to hand out" "$(next) $(is)" " working 0 0"
state '.prs["11"].isDraft = true'; ok "a draft in the gate: said" "$(next) $(is) $(why '#11 is a draft')" " blocked 0 0 1"
state '.prs["11"] |= (.isDraft = false | .labels = ["gate:other"])'; ok "not a label of the gate: not in the gate" "$(next)" "batch 1: #1 #2 (continue pull request #11)"
state '.prs["11"].labels = []'; ok "cut off before the gate: continued" "$(next)" "batch 1: #1 #2 (continue pull request #11)"
state '.prs["11"].isCrossRepository = true'; ok "a stranger's is not ours to continue" "$(next)" "batch 1: #1 #2"
state '.prs["11"].isCrossRepository = false'; w retry
state '.prs["11"].labels = ["gate:green", "human-required"]'; ok "it waits for a person: said" "$(next) $(is) $(why '#11 waits for you') $(why 'batch B waits for A')" " blocked 0 0 1 1"
state '.prs["11"].state = "CLOSED"'
lands 12 "Closes #1"; ok "half a batch is not a batch" "$(next) $(is)" "batch 1: #1 #2 working 0 0"
state '.prs["80"] = {state: "MERGED", isDraft: false, isCrossRepository: false, baseRefName: "trunk", headRefName: "b80", labels: [], body: "Closes #2", statusCheckRollup: []}'
ok "said to be merged, but not in the base: not done" "$(next)" "batch 1: #1 #2"
state '.prs["80"].mergeCommit = {oid: "'"$(tip)"'"} | .issues["2"].state = "CLOSED"'; ok "its words alone, and an issue closed by hand: not done" "$(next) $(is) $(why 'issue #2 was closed')" " blocked 0 0 1"
links 80 2 other; ok "nor for the issue 2 of another repository" "$(next) $(is)" " blocked 0 0"
state '.default = "main" | .issues["2"].state = "OPEN" | .prs["80"].body = "Do not close #2"'; ok "nor \"do not close\", on another branch" "$(next)" "batch 1: #1 #2"
state '.prs["80"].body = "Closes #5, do not close #2"'; ok "nor in the middle of a line" "$(next)" "batch 1: #1 #2"
state 'del(.default)'
state 'del(.prs["80"]) | .issues["2"].state = "OPEN"'
lands 13 "fixes #2"; state '.issues["2"].state = "OPEN"'
ok "it says so, GitHub does not: a person"  "$(next) $(is) $(why 'has not closed it')" " blocked 0 0 1"
state '.default = "main"'; ok "GitHub never does on another branch: closed here, the next one" "$(next) $(jq -r '.issues["2"].state' "$GH_STATE")" "batch 2: #3 CLOSED"
state 'del(.default)'; ok "all of it: the next one"  "$(next)" "batch 2: #3"
state '.issues["1"] |= (.state = "OPEN" | .stateReason = "REOPENED")'; ok "reopened after its merge: done again" "$(next)" "batch 1: #1 #2"
state '.issues["1"] |= (.state = "CLOSED" | .stateReason = "COMPLETED")'
state '.issues["3"].state = "CLOSED"'; ok "closed by hand is not done" "$(next) $(is) $(why 'issue #3 was closed')" " blocked 0 0 1"
state '.issues["3"].state = "OPEN"'; cp "$GH_STATE" "$tmp/before"; cp -r .team/journal/campaign "$tmp/kept"; next >/dev/null; lands 78 "Closes #3"; state '.stale = 99'
ok "GitHub's lists stay late: asked again later, nobody is called" "$(python3 -c 'import sys, time; time.sleep = lambda s: 0; sys.dont_write_bytecode = True; sys.path.insert(0, ".team"); import wave
try: wave.main(["next"])
except wave.Stop as e: print(e)') $(why 'was closed')" "#78 was merged while the campaign was being read 0"
state '.stale = 2'; ok "merged while it looked: read again, the wave is over" "$(next) $(is)" " testing 0 0"
cp "$tmp/before" "$GH_STATE"; rm -rf .team/journal/campaign; cp -r "$tmp/kept" .team/journal/campaign
state '.issues["3"] |= (.state = "OPEN" | .labels = ["paused"])'; ok "paused: said" "$(next) $(why 'carries the label paused')" " 1"
state '.issues["3"].labels = []'; w retry; for _ in 1 2 3 4 5; do next >/dev/null; done
ok "five tries, no pull request: a person"  "$(next) $(is) $(why 'tried 5 times')" " blocked 0 0 1"
w retry; ok "retry: tried again"            "$(next)" "batch 2: #3"
for _ in 1 2 3; do next > /dev/null; w refund; done; ok "a wake cut off by a limit does not count" "$(jq '.offered.B' .team/journal/campaign/state.json)" 1
for _ in 1 2 3 4 5 6 7 8 9 10; do next > /dev/null; w cut; done; ok "not for ever" "$(next) $(is)" " blocked 0 0"; w retry; next >/dev/null
kept() { jq 'del(.error, .at)' .team/journal/campaign/state.json; }
before="$(kept)"; ok "GitHub down: nothing changes, and it is said" "$(GH_DOWN=1 next) $([ "$(kept)" = "$before" ]; echo $?) $(jq -r .error .team/journal/campaign/state.json | grep -c 'pr list failed')" "rc 1 0 1"
echo "$(tip) 900" > .team/journal/night-red; state '.issues["900"] = {state: "OPEN", labels: ["team-auto"]}'
tip > .team/journal/night-red; night red; ok "a red night, no issue for it yet: nothing starts" "$(next) $(why 'has no issue yet')" " 1"
echo "$(tip) 900" > .team/journal/night-red
ok "a red night: its repair, and nothing else" "$(next)" "repair of the night run: #900"
opened 14 "Closes #900" '["gate:requested"]'; ok "once"  "$(next) $(is)" " working 0 0"
state '.prs["14"].labels = ["human-required"]'; ok "a person has it: said" "$(next) $(is) $(why '#14 waits for you')" " blocked 0 0 1"
state '.prs["14"].state = "CLOSED"'; for _ in 1 2 3 4; do next >/dev/null; done; ok "not repaired for ever" "$(next) $(is) $(why 'repair-900 was tried 5 times')" " blocked 0 0 1"
rm .team/journal/night-red
git clone -q "$ORIGIN" "$tmp/x" 2>/dev/null; git -C "$tmp/x" push -q -f origin "$B0:trunk"; before="$(tip)"
ok "the history was rewritten: a person"    "$(next) $(is) $(why 'history was rewritten')" " blocked 0 0 1"
git push -q -f origin "$(git rev-parse b14~1):trunk"; w stop; for i in 1 2 3 4; do state ".issues[\"$i\"].state = \"OPEN\""; done
plan '.waves[0].batches[0].id = "A\nbatch 9: #87" | .waves[0].batches[1].depends_on = [.waves[0].batches[0].id]'; w start "$tmp/plan.json"
lands 20 "Closes #1, closes #2"; plan '.waves[0].batches |= reverse'; w stop; for i in 1 2; do state ".issues[\"$i\"].state = \"OPEN\""; done; w start "$tmp/plan.json"; opened 21 "Closes #1, closes #2" '[]'
ok "the order of the plan does not matter"  "$(next)" "batch 2: #1 #2 (continue pull request #21)"; state '.prs["21"].state = "CLOSED"'; lands 22 "Closes #1, closes #2"; ok "it goes on at once" "$(next)" "batch 1: #3"
w stop; for i in 1 2 3; do state ".issues[\"$i\"].state = \"OPEN\""; done; plan '.waves[0].batches[1].depends_on = []'; w start "$tmp/plan.json"; opened 23 "Closes #2, closes #3" '[]'; ok "a pull request across two batches: a person" "$(next) $(why '#23 closes more')" " 2"
state '.prs["23"].state = "CLOSED"'; w stop
plan '.waves[0].batches[0].id = "A\nbatch 9: #87" | .waves[0].batches[1].depends_on = [.waves[0].batches[0].id]'; w start "$tmp/plan.json"; ok "a name in the plan gives no orders" "$? $(next)" "0 batch 1: #1 #2"
echo '{' > .team/journal/campaign/state.json; ok "a damaged state stops everything, and says so" "$(next) $(grep -c 'is damaged' "$tmp/out")" "rc 1 1"
rm -rf .team/journal/campaign; for i in 1 2 3 4; do state ".issues[\"$i\"] = {state: \"OPEN\", labels: []}"; done; plan; w start "$tmp/plan.json"; next >/dev/null
# K is what is in progress, not what one wake starts.
w stop; cp "$GH_STATE" "$tmp/before"; state '.prs = {}'; six='.issues += [6, 7, 8 | {id: ., title: "issue \(.)", revision: 1, readiness: "ready", acceptance: [{id: "\(.).1", criterion: "t"}]}] | .waves = [{id: "W1", batches: [1, 2, 3, 6, 7, 8 | {id: "b\(.)", issues: [.], depends_on: [], test_profile: "unit", reason: "r"}]}] | .deferred = [4, 5]'
for i in 6 7 8; do state ".issues[\"$i\"] = {state: \"OPEN\", labels: []}"; done; plan "$six"; w start "$tmp/plan.json"
count() { jq -c '[.offered[]] | add' .team/journal/campaign/state.json; }
ok "K: three at once"                       "$(next)" "batch 1: #1|batch 2: #2|batch 3: #3"
opened 41 "Closes #1" '["gate:requested"]'; ok "K: one is being checked: two more" "$(next)" "batch 2: #2|batch 3: #3"
opened 42 "Closes #2" '["gate:running"]'; opened 43 "Closes #3" '["gate:unavailable"]'; before="$(count)"
ok "K: three are: none, and it is said"     "$(next) $(is) $(why '3 pull requests are still being checked.*3 more') $(count)" " working 0 0 1 $before"
state '.prs["42"].labels = ["gate:green"]'; ok "K: one passed: one more" "$(next)" "batch 4: #6"
state '.prs["42"].labels = ["human-required", "gate:requested"]'; ok "K: a person has it: it takes no place" "$(next) $(is)" "batch 4: #6 working 0 0"
opened 44 "Closes #8" '[]'; ok "K: what was cut off comes first" "$(next)" "batch 6: #8 (continue pull request #44)"
state '.prs["44"].labels = ["gate:fixing"]'; opened 45 "nothing of ours" '["gate:changes-required"]'; config AUTOTEAM_K=2; ok "K: lowered below what is in progress: nothing is undone" "$(next) $(is)" " working 0 0"
for i in 41 43 44; do state ".prs[\"$i\"].state = \"CLOSED\""; done; config; ok "K: another one's in the gate counts too" "$(next)" "batch 1: #1|batch 3: #3"; config AUTOTEAM_K=1; ok "K: even when it is all there is" "$(next) $(is)" " working 0 0"
echo "$(tip) 900" > .team/journal/night-red; state '.issues["900"].state = "OPEN"'; ok "K: full, a red night: its repair gets in" "$(next)" "repair of the night run: #900"
rm .team/journal/night-red; mkdir -p .team/journal/gates; state '.prs["45"].labels = ["gate:unavailable"]'; printf '1\tx\tbase-red\tat y\n' > .team/journal/gates/45.tsv; ok "K: one that waits for a broken base takes no place" "$(next)" "batch 1: #1"
opened 46 "nor of ours" '["gate:unavailable"]'; cp .team/journal/gates/45.tsv .team/journal/gates/46.tsv; ok "K: twice K at most" "$(next) $(is)" " working 0 0"; rm -r .team/journal/gates
config; w stop; cp "$tmp/before" "$GH_STATE"; plan; w start "$tmp/plan.json"; next >/dev/null
drop() { w drop "$1"; echo "$? $(grep -c "$2" "$tmp/out")"; }
ok "drop: not one that others wait for"     "$(drop A 'batch B waits for it') $(drop B 'batch C waits for it') $(drop Z 'no batch Z')" "2 1 2 1 2 1"
ok "a later wave goes, this one stays"      "$(drop C .) $(jq -r '[.waves[].id, (.deferred | sort | join("+"))] | join(" ")' .team/journal/campaign/plan.json) $(next)" "0 2 W1 4+5 batch 1: #1 #2"
( flock 9; ok "not while an agent may be doing it" "$(drop B 'loop is at work')" "2 1"; exit "$failed" ) 9> .team/.orchestrator.lock || failed=1
opened 31 "Closes #3" '["gate:green"]'; ok "nor while its pull request could merge" "$(drop B '#31 is open')" "2 1"
lands 32 "Closes #1, closes #2"; state '.prs["31"] |= (.state = "OPEN" | .labels = ["human-required"])'; next >/dev/null; ok "it waits for a person" "$(is)" "blocked 0 0"
ok "dropped: the rest of the wave goes on"  "$(drop B .) $(next) $(is) $(jq -r '.prs["31"].state' "$GH_STATE")" "0 2  testing 0 0 OPEN"
ok "what is merged is not dropped"          "$(drop A 'already merged')" "2 1"
w stop; plan '.waves[0].batches |= .[:1] | .waves[1].batches[0].depends_on = [] | .deferred = [3, 5]'; for i in 1 2; do state ".issues[\"$i\"] = {state: \"OPEN\", labels: []}"; done; w start "$tmp/plan.json"; next >/dev/null
ok "the only batch of this wave: the next one starts" "$(drop A .) $(next) $(is)" "0 2 batch 1: #4 working 0 0"
lands 33 "Closes #4"; ok "merged, and nobody has looked yet: not dropped" "$(jq -c .merged .team/journal/campaign/state.json) $(drop C '#33 of batch C is already merged')" "{} 2 1"
w stop; state '.issues["4"].state = "OPEN"'; w start "$tmp/plan.json"; w drop A; ok "nothing would be left: stop it instead" "$(drop C 'wave.py stop')" "2 1"
}

review() {
plan; w start "$tmp/plan.json"; night green; lands 11 "Closes #1, closes #2"; lands 12 "Closes #3"
says 3 | answers
ok "all merged: the full tests first"       "$(next) $(is) $(reads) $(cat .team/journal/night-wanted)" " testing 0 0 0 $(tip)"
night red; echo "$(tip)" > .team/journal/night-red; ok "they fail: no review" "$(next) $(is) $(reads)" " working 0 0 0"
rm .team/journal/night-red; night green; : > .team/journal/unproven; ok "not on a base nobody tested either" "$(next) $(reads)" " 0"; rm .team/journal/unproven
echo 'exit 1' > "$tmp/answer"; next >/dev/null; next >/dev/null; next >/dev/null
ok "no usable answer, three times: a person" "$(next) $(is) $(reads) $(why 'no usable answer')" " blocked 0 0 3 1"
lands 70 "nothing"; night green; says 3 | answers; ok "a merge from elsewhere does not restart it" "$(next) $(is) $(reads)" " blocked 0 0 0"
bad() { says "$@" | answers; w retry; next >/dev/null; ok "not an answer: $what" "$(jq '.review.answers' .team/journal/campaign/state.json) $(reads)" "null 1"; }
what="one is missing" bad 2; what="one too many" bad 4; what="yes and no" bad 3 "CRITERION C2: NOT MET - no"
what="the same one twice" bad 3 "TOGETHER: MET - fine"; what="something after it" bad 3 "I could not read the product."
raw() { answers; w retry; next >/dev/null; ok "not an answer: $what" "$(jq '.review.answers' .team/journal/campaign/state.json) $(reads)" "null 1"; }
says 3 | sed 's/MET - .*/MET|NOT MET|CANNOT TELL - <reason>/' | what="the template" raw; says 3 | sed 's/C1: MET - seen/C1: MET -/' | what="no reason" raw
{ echo "CRITERION C2: NOT MET - no"; says 3; } | what="another opinion before it" raw
says 3 | answers; echo 'printf "1\t%s\tred\t1\n" "$(git -C "$ORIGIN" rev-parse trunk)" >> "$T/repo/.team/journal/nights.tsv"' >> "$tmp/answer"; w retry
ok "the night fails while it reads: not passed" "$(next) $(is)" " testing 0 0"; night green
says 3 | sed 's/C2: MET/C2: NOT MET/' | answers; state '.no_issues = true'; w retry; next >/dev/null
ok "GitHub refuses the correction: said"    "$(is) $(why 'could not be opened')" "working 0 0 1"; next >/dev/null; next >/dev/null; ok "three times: a person, one review" "$(next) $(is) $(reads)" " blocked 0 0 1"
says 3 | answers; echo 'jq ".issues[\"1\"] |= (.state = \"OPEN\" | .stateReason = \"REOPENED\")" "$GH_STATE" > "$T/z" && mv "$T/z" "$GH_STATE"' >> "$tmp/answer"; w retry
ok "an issue is reopened while it reads: done again" "$(next)" "batch 1: #1 #2"; state '.issues["1"] |= (.state = "CLOSED" | .stateReason = "COMPLETED")'
says 3 | sed 's/C2: MET/C2: NOT MET/; s/- seen/- see @boss/' | answers
state '.no_issues = false | .issues["800"] = {state: "OPEN", title: "spring, wave W1: correction 1", body: "mine", labels: ["team-auto"]}'
says 3 | sed 's/C2: MET/C2: NOT MET/; s/- seen/- see @boss/' | answers; w retry
ok "not met: one correction, handed out"    "$(next) $(is)" "batch 3: #900 working 0 1"
ok "the reviewer had the product, the criteria and the merges" "$(grep -c 'thing [123] works' "$tmp/stdin") $(grep -c '^- #1[12] change' "$tmp/stdin") $(grep -c '^+11' "$tmp/stdin") $(grep -c "$tmp/repo" "$tmp/where")" "3 2 1 0"
ok "it names what is not met, and nobody"   "$(jq -r '.issues["900"].body' "$GH_STATE" | grep -c 'thing 2 works') $(jq -r '.issues["900"].body' "$GH_STATE" | grep -c 'thing 1 works') $(jq -r '.issues["900"].body' "$GH_STATE" | grep -c '@boss') $(jq -r '.issues["900"].labels | join(",")' "$GH_STATE")" "1 0 0 team-auto,P1"
mark="$(jq -r '.issues["900"].body' "$GH_STATE" | sed -n 's/^<!-- nightpack \(.*\) -->$/\1/p')"
jq --arg m "$mark" '.corrections = [] | .merged = {} | .pending = $m' .team/journal/campaign/state.json > "$tmp/s"; jq --argjson m "$(jq .merged .team/journal/campaign/state.json)" '.merged = $m' "$tmp/s" > .team/journal/campaign/state.json
state '.issues += ([range(5000; 6200) | {key: tostring, value: {state: "CLOSED", body: "x"}}] | from_entries)'   # and much was opened since
ok "stopped before writing it down: not opened twice" "$(next) $(jq '.issues | has("901")' "$GH_STATE")" "batch 3: #900 false"
lands 13 "Closes #900"; night green; rm -f "$tmp/stdin"; ok "corrected: ALL is read again, on the new commit" "$(next) $(is) $(grep -c 'thing [123] works' "$tmp/stdin")" "batch 4: #901 working 0 2 3"
lands 14 "Closes #901"; night green; ok "two corrections were not enough: a person" "$(next) $(is) $(why 'thing 2 works')" " blocked 0 2 1"
lands 71 "nothing"; night green; says 3 | answers; ok "a merge from elsewhere does not buy a third" "$(next) $(is) $(reads) $(why 'were not enough')" " blocked 0 2 0 1"
says 3 | sed 's/C[23]: MET/C2: CANNOT TELL/' | answers
printf 'cat <<A\nCRITERION C1: MET - a\nCRITERION C2: CANNOT TELL - needs a week\nCRITERION C3: CANNOT TELL - b\nTOGETHER: CANNOT TELL - c\nA\n' > "$tmp/answer"; w retry
ok "mostly unknown is not a review"         "$(next) $(is) $(why '3 of 4')" " blocked 0 2 1"
cp -r .team/journal/campaign "$tmp/held"; lands 62 "nothing"; night green; w accept; w status; ok "accepted all the same: the doubts are kept" "$(grep -c 'could not tell' "$tmp/out")" 3
rm -rf .team/journal/campaign; mv "$tmp/held" .team/journal/campaign
unsure() { says "$1" | sed 's/^TOGETHER: MET - .*/TOGETHER: CANNOT TELL - no test runs both/' | answers; }
unsure 3; w retry; ok "each one met, the whole unknown: a person, with the reason" "$(next) $(is) $(why 'work together: no test runs both') $(jq '.done | length' .team/journal/campaign/state.json)" " blocked 0 2 1 0"
ok "it stays so, and is not read again"     "$(next) $(is) $(reads)" " blocked 0 2 1"
cp -r .team/journal/campaign "$tmp/held"; lands 72 "nothing"; night green; w accept; w status; ok "you accept it: what was not known is kept" "$(is) $(grep -c 'could not tell: The changes of this wave work together' "$tmp/out") $(grep -c 'accepted by you: 3 of 4' "$tmp/out")" "working 1 0 1 1"
rm -rf .team/journal/campaign; mv "$tmp/held" .team/journal/campaign
says 3 | sed 's/C[12]: MET - .*/C1: CANNOT TELL - x/; 2s/C1/C2/' | answers; w retry; cp -r .team/journal/campaign "$tmp/held"; ok "half unknown, and the whole is a yes: the next wave" "$(next) $(is)" "batch 1: #4 working 1 0"
rm -rf .team/journal/campaign; mv "$tmp/held" .team/journal/campaign
says 3 | sed 's/C2: MET - seen/C2: CANNOT TELL - needs a week/' | answers; w retry
ok "one unknown is noted, and the next wave starts" "$(next) $(is) $(jq -r '.done[0].answers[1].answer' .team/journal/campaign/state.json)" "batch 1: #4 working 1 0 CANNOT TELL"
w status; ok "status says what nobody could tell" "$(grep -c 'could not tell: thing 2 works' "$tmp/out") $(grep -c 'wave W2 (2 of 2)' "$tmp/out")" "1 1"
page="$(python3 -c 'import sys, json; sys.path.insert(0, ".team"); sys.dont_write_bytecode = True; import dashboard, pathlib; print(json.dumps(dashboard.campaign(pathlib.Path(".team").resolve())))')"
ok "and so does the morning page"           "$(jq -r '[.status, .wave, .done[0].met, .done[0].criteria, .done[0].open[0].reason, (.done[0].merged | length)] | join("|")' <<< "$page")" "working|W2|3|4|needs a week|4"
state '.issues["4"].state = "CLOSED"'; next >/dev/null; w accept; ok "you accept it as it is: finished" "$(is) $(next)" "finished 2 0 rc 3"
w accept; ok "nothing left to accept"       "$?" 2

# Left open: the owner said at the start that one unsettled point does not hold the other waves.
notmet() { says 3 | sed 's/C2: MET/C2: NOT MET/' | answers; }
free() { for i in 1 2 3 4; do state ".issues[\"$i\"].state = \"OPEN\""; done; w stop; state '.prs = {} | .no_issues = false'; plan "$1"; w start "$tmp/plan.json" --leave-open; }
again() { free "$1"; lands "$2" "Closes #1, closes #2"; lands "$3" "Closes #3"; night green; notmet; fix="$(next | grep -oE '#[0-9]+$' | tr -d '#')"; }
again '.waves[1].batches[0].depends_on = []' 81 82; opened 83 "Closes #$fix" '["human-required"]'
ok "a correction waits for a person: the next wave starts" "$(next) $(is)" "batch 1: #4 working 1 0"
ok "the loop does not take it back later"    "$(jq -r --arg n "$fix" '.issues[$n].labels | index("human-required") != null' "$GH_STATE")" true
w status; ok "it stays listed, not met"      "$(grep -c "waits for you: #83" "$tmp/out") $(grep -c 'not met: thing 2 works (.*seen' "$tmp/out") $(grep -c 'left open for you: 3 of 4' "$tmp/out")" "1 1 1"
again '.waves[1].batches[0].depends_on = []' 84 85; lands 86 "Closes #$fix"; night green; fix="$(next | grep -oE '#[0-9]+$' | tr -d '#')"; lands 87 "Closes #$fix"
ok "two corrections were not enough: tested first" "$(next) $(is)" " testing 0 2"; night green
ok "then left open too"                      "$(next) $(is) $(jq -r '.done[0].left[0]' .team/journal/campaign/state.json)" "batch 1: #4 working 1 0 2 corrections were not enough"
again '.waves[1].batches[0].depends_on = []' 73 74; opened 75 "Closes #$fix" '["human-required"]'; jq '.read[-1].answer = "CANNOT TELL"' .team/journal/campaign/state.json > "$tmp/s"; cp "$tmp/s" .team/journal/campaign/state.json
ok "left open, but not known to work together: it waits" "$(next) $(is) $(why 'could tell whether the changes')" " blocked 0 1 1"
again '.waves[1].batches[0].depends_on = []' 63 64; opened 65 "Closes #$fix" '["human-required"]'; lands 66 "nothing"; night green; unsure 3
ok "a yes about an older product is asked again" "$(next) $(is) $(reads) $(why 'could tell whether the changes')" " blocked 0 1 1 1"
ok "once"                                   "$(next) $(is) $(reads)" " blocked 0 1 1"
notmet; w retry; ok "retry: read again, a yes this time" "$(next) $(is) $(reads)" "batch 1: #4 working 1 0 1"
again '.waves[1].batches[0].depends_on = []' 67 68; opened 69 "Closes #$fix" '["human-required"]'; lands 79 "nothing"; night green; notmet
cp -r .team/journal/campaign "$tmp/held"
says 3 | sed 's/C[123]: MET/C1: CANNOT TELL/; 2s/C1/C2/; 3s/C1/C3/' | answers
ok "a yes on the whole, and all the rest unknown: no" "$(next) $(is) $(why '3 of 4')" " blocked 0 1 1"; rm -rf .team/journal/campaign; mv "$tmp/held" .team/journal/campaign; notmet
git clone -q -b trunk "$ORIGIN" "$tmp/late"; echo 'git -C "$T/late" commit -q --allow-empty -m late; git -C "$T/late" push -q origin trunk' >> "$tmp/answer"
ok "it moved while it was read: tested first" "$(next) $(is)" " testing 0 1"; night green; notmet
ok "still a yes: it goes on"                "$(next) $(is) $(reads)" "batch 1: #4 working 1 0 1"
free '.waves[1].batches[0].depends_on = []'; lands 76 "Closes #1, closes #2"; lands 77 "Closes #3"; night green; unsure 3; ok "nor without any correction" "$(next) $(is) $(why 'work together')" " blocked 0 0 1"
again . 88 89; opened 90 "Closes #$fix" '["human-required"]'; ok "not when a later batch stands on this wave" "$(next) $(is)" " blocked 0 1"
w accept; w status; ok "you accept it so: the last reading is told, not 0 of 0" "$(is) $(grep -c 'accepted by you: 3 of 4 criteria met' "$tmp/out") $(grep -c 'not met: thing 2 works' "$tmp/out")" "working 1 0 1 1"
free '.waves[1].batches[0].depends_on = []'; opened 91 "Closes #1, closes #2" '["human-required"]'; ok "a planned batch waits: it goes to the end, with what depends on it, and the rest goes on" "$(next) $(is) $(jq -c '[.waves[] | [.id, .batches[].id]]' .team/journal/campaign/plan.json)" 'batch 1: #4 working 0 0 [["W2","C"],["waiting","A","B"]]'
w status; ok "the status names it"          "$(grep -c 'moved to the end, waiting for you: A (#1 #2), B (#3)' "$tmp/out")" 1
lands 92 "Closes #4"; night green; says 1 | answers; ok "then nothing else is left: it needs you" "$(next) $(is)" " blocked 1 0"
gh pr merge 91 --match-head-commit "$(git rev-parse b91)"; for i in 1 2; do state ".issues[\"$i\"].state = \"CLOSED\""; done
ok "you merged it: what stood on it starts"  "$(next) $(is)" "batch 2: #3 working 1 0"
lands 93 "Closes #3"; night green; says 3 | answers; ok "and it is read like any other wave" "$(next; is) $(jq -r '.done[-1].answers | length' .team/journal/campaign/state.json)" "
finished 2 0 4"
free '.waves[0].batches[1].depends_on = [] | .waves[1].batches[0].depends_on = []'; opened 96 "Closes #1, closes #2" '["human-required"]'; lands 97 "Closes #3"; next >/dev/null
jq -r '.waves[-1].id' .team/journal/campaign/plan.json > "$tmp/x"; w drop A; night green; says 1 | answers; opened 98 "Closes #4" '["human-required"]'
ok "the last one that waited was dropped: it goes on, and ends" "$(cat "$tmp/x") $(timeout 60 python3 .team/wave.py next > "$tmp/out" 2>&1; echo $?) $(is)" "waiting 0 blocked 1 0"
free '.waves[1].batches[0].depends_on = []'; lands 99 "Closes #1, closes #2"; lands 100 "Closes #3"; night green; echo 'echo "ERROR: You'"'"'ve hit your usage limit. Try again later."; exit 1' > "$tmp/answer"; rm -f "$tmp/reads"
ok "the reviewer's limit is no try"          "$(next) $(next) $(is) $(jq .review.tries .team/journal/campaign/state.json) $(why 'usage limit, until')" "  reviewing 0 0 0 1"; rm .team/journal/reviewer-until
free '.waves[1].batches[0].depends_on = []'; lands 94 "Closes #1, closes #2"; opened 95 "Closes #3" '["human-required"]'; night green; says 2 | answers
ok "what is merged of its wave is tested and read now" "$(next) $(is) $(jq -c '.done[0].merged | keys' .team/journal/campaign/state.json)" 'batch 1: #4 working 1 0 ["A"]'
}

loop() {
wake() { rm -f "$tmp/claudes" "$tmp/given"; bash .team/run_orchestrator.sh "$@" > "$tmp/out" 2>&1; echo "$? $([ -e "$tmp/claudes" ] && wc -l < "$tmp/claudes" | tr -d ' ' || echo 0)"; }
plan; w start "$tmp/plan.json"
ok "no label is needed"                     "$(wake)" "0 1"
state '.issues["5"].labels = ["team-auto", "P0"]'
ok "the loop does the batches"              "$(wake) $(grep -c '^batch 1: #1 #2$' "$tmp/given") $(grep -c 'PICK up to' "$tmp/given")" "0 1 1 0"
ok "nothing else, even by hand"             "$(wake 5) $(grep -c 'campaign is active' "$tmp/out")" "1 0 1"
opened 11 "Closes #1, closes #2" '["gate:requested"]'; ok "all in the gate: no model is woken" "$(wake)" "0 0"
touch "$tmp/limit"; state '.prs["11"].labels = []'; wake >/dev/null; rm .team/.cooldown "$tmp/limit"; ok "a usage limit is not a try" "$(jq '.offered.A' .team/journal/campaign/state.json)" 2
state '.prs["11"].state = "CLOSED"'; gate() { bash .team/gate_runner.sh > "$tmp/out" 2>&1; [ -e "$tmp/nights" ] && wc -l < "$tmp/nights" | tr -d ' ' || echo 0; }
ok "the first night"                        "$(gate)" 1
c=.team/journal/campaign; touch "$c/wake"; ( flock 9; gate >/dev/null; ok "the loop is busy: it is asked again" "$([ -e "$c/wake" ]; echo $?)" 0; exit "$failed" ) 9> .team/.orchestrator.lock || failed=1
gate >/dev/null; ok "until it has looked"   "$([ -e "$c/wake" ]; echo $?)" 1
lands 12 "Closes #1, closes #2"; lands 13 "Closes #3"; ok "not again for each merge" "$(gate)" 1
says 3 | answers; wake > /dev/null; ok "the wave is over: the full tests run now, not tonight" "$(is) $(gate) $(gate)" "testing 0 0 2 2"
ok "and the next wave starts, without the clock" "$(grep -c '^batch 1: #4$' "$tmp/orders") $(is)" "1 working 1 0"
tip > .team/journal/night-wanted; ok "not twice on the same commit" "$(gate)" 2
lands 14 "Closes #4"; { says 1; } | answers; echo 'touch "$T/repo/.team/PAUSE"' >> "$tmp/answer"; wake >/dev/null; gate >/dev/null
ok "finished"                               "$(is)" "finished 2 0"; rm -f .team/PAUSE "$tmp/given"; bash .team/run_orchestrator.sh --campaign; ok "no campaign: what moved wakes nobody" "$([ -e "$tmp/given" ]; echo $?)" 1
ok "back to the labels"                     "$(wake) $(grep -c 'PICK up to' "$tmp/given")" "0 1 1"
ok "one named by hand: that one, alone"     "$(wake 5) $(grep -c '#5: PICK that one and no other' "$tmp/given") $(grep -c 'PICK up to' "$tmp/given")" "0 1 1 0"
echo '{' > .team/journal/campaign/state.json; ok "a damaged campaign wakes nobody" "$(wake)" "1 0"
ok "no file of ours is left behind"         "$(git status --porcelain | wc -l | tr -d ' ') $(ls -d .team/__pycache__ 2>/dev/null | wc -l | tr -d ' ')" "0 0"
}
case "$1" in start|go|review|loop) "$1" ;; *) echo "unknown group: $1" >&2; exit 2 ;; esac
exit "$failed"
