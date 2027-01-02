#!/usr/bin/env bash
# gate-runner.sh — does a pull request get the verdict it deserves, and only that one?
# Hermetic: a scratch repo, a fake `gh` with real state, stub reviewer and stub fixer. Needs jq.
# Usage: bash nightpack/test/gate-runner.sh [verdicts | limits | waits | config | packet | hidden | wake | times | race | night | morning | alone | queue | order | land | train | solo | broken | lore | mend | costs]   (default: all, in parallel)
set -uo pipefail
GROUPS_="verdicts limits waits config packet hidden wake times race night morning alone queue order land train solo broken lore mend costs"
if [ $# = 0 ]; then
	out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT; rc=0
	for g in $GROUPS_; do bash "$0" "$g" > "$out/$g" 2>&1 & eval "pid_$g=$!"; done
	for g in $GROUPS_; do eval "wait \$pid_$g" || rc=1; echo "-- $g"; cat "$out/$g"; done
	[ "$rc" = 0 ] && echo "GATE-RUNNER PASS" || echo "GATE-RUNNER FAIL"; exit "$rc"
fi
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GH_STATE="$tmp/gh.json" GH_LOG="$tmp/gh.log" ORIGIN="$tmp/o.git" T="$tmp"
export HOME="$tmp"
command -v jq >/dev/null || { echo "jq is required"; exit 1; }
failed=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s\n      got      %s\n      expected %s\n' "$1" "$2" "$3"; failed=1; sed 's/^/      | /' "$tmp/out" | tail -8; fi; }

# ── The repo: `make`-less on purpose. "The tests pass" means app.txt does not contain BUG.
git init -q --bare "$ORIGIN" 2>/dev/null; git init -q "$tmp/repo" 2>/dev/null; cd "$tmp/repo" || exit 1
git checkout -q -b trunk; git remote add origin "$ORIGIN"
mkdir -p .team bin src docs scripts; cp "$KIT"/core/team/*.sh "$KIT"/core/team/*.py "$KIT"/core/team/*_prompt.md "$KIT/core/team/closes.jq" .team/
printf 'one\ntwo\nthree\n' > app.txt; echo doc > docs/a.md
echo '! grep -rq BUG app.txt src 2>/dev/null' > scripts/check.sh
mkdir "$tmp/bin"; cp "$KIT/test/lib/fake_gh.py" "$tmp/bin/gh"; chmod +x "$tmp/bin/gh"
cat > "$tmp/bin/reviewer" <<'S'
#!/usr/bin/env bash
echo x >> "$T/reviews"; [ ! -e "$T/reviewer-down" ] || exit 1
grep -o "round to cents" <<< "$1" >> "$T/told"
case "$1" in *"EARLIER REPORT"*) echo x >> "$T/again"; case "$1" in *"I left the second one"*) echo x >> "$T/heard" ;; esac; echo "- LATER: tidy it up, @somebody" ;; esac
if grep -q '^+.*SMELL'; then echo "hello @somebody"; echo "VERDICT: CHANGES_REQUIRED"; else echo "VERDICT: PASS"; fi
S
cat > "$tmp/bin/claude" <<'S'
#!/usr/bin/env bash
case "$*" in *"hidden acceptance scenarios"*) echo x >> "$T/writes"; cat "$T/scenarios"; exit 0 ;; *--restricted*) cat > "$T/asked"; echo x >> "$T/pages"; cat "$T/page"; exit 0 ;; esac
echo x >> "$T/fixes"; printf '%s\n' "$2" > "$T/orders"; grep -E "refused so far|earlier: " <<< "$2" > "$T/fix-told"; cat "$T/fixer" > "$T/fixer.run"; bash "$T/fixer.run"
S
chmod +x "$tmp/bin/"*
config() {  # extra lines override the defaults
	{ grep -E '^AUTOTEAM_(SENSITIVE_PATHS|MAX_DIFF_LINES|LIGHT_MAX_LINES|FIX_ROUNDS|GATE_TIMEOUT|MODEL|MAX_TURNS|COOLDOWN_SECONDS|HUMAN_LABEL|PAUSE_LABEL|GATE_PATHS|K|BACKLOG_LABEL|RUN_TIMEOUT)=' "$KIT/core/team/autoteam.config.example.sh"
	  cat <<C
AUTOTEAM_REPO="$tmp/repo"; AUTOTEAM_BASE_BRANCH=trunk; AUTOTEAM_PATH_PREPEND="$tmp/bin"; AUTOTEAM_WORKTREE_PREFIX=wt
AUTOTEAM_VALIDATE_CMD="bash scripts/check.sh"; AUTOTEAM_VALIDATOR_CMD="$tmp/bin/reviewer"; AUTOTEAM_AUTOMERGE=1
AUTOTEAM_LIGHT_PATHS="docs/*"
autoteam_deploy() { echo deployed >> "$tmp/deploys"; }
$*
C
	} > .team/autoteam.config.sh
	git add -f .team scripts docs app.txt ':!.team/journal' ':!.team/*lock'; git commit -q --allow-empty -m config; git push -q origin trunk
}
printf '.team/journal/\n.team/.*lock\n.team/.cooldown\n.team/PAUSE\n' > .gitignore; git add .gitignore
export PATH="$tmp/bin:$PATH"
echo '{"prs":{}}' > "$GH_STATE"; config

# pr <number> <file> <content> [jq edit]: a branch with one change, and its pull request
pr() {
	git fetch -q; git checkout -q -B "b$1" origin/trunk; mkdir -p "$(dirname "$2")"; printf '%s\n' "$3" >> "$2"
	git add -f "$2"; git commit -qm "$1"; git push -q -f origin "b$1"; git -C "$ORIGIN" symbolic-ref "refs/pull/$1/head" "refs/heads/b$1"
	git checkout -q trunk
	jq --arg n "$1" '.prs[$n] = {state: "OPEN", isDraft: false, isCrossRepository: false, baseRefName: "trunk", headRefName: ("b"+$n), labels: ["gate:requested"], statusCheckRollup: []}' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
	[ -z "${4:-}" ] || edit "$1" "$4"
}
edit() { jq --arg n "$1" ".prs[\$n] |= ($2)" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
run() { rm -f "$tmp/reviews" "$tmp/fixes" "$tmp/pages"; set -- "${@:---step}"; bash .team/gate_runner.sh "$@" > "$tmp/out" 2>&1; }
drain() { rm -f "$tmp/reviews" "$tmp/fixes" "$tmp/pages"; timeout 90 bash .team/gate_runner.sh > "$tmp/out" 2>&1; }   # what cron starts
got() { jq -r --arg n "$1" '.prs[$n] | .state + " " + (.labels | sort | join(","))' "$GH_STATE"; }
said() { jq -r --arg n "$1" '.prs[$n].comments[]?' "$GH_STATE" | grep -c -- "$2"; }
lines() { [ -e "$1" ] && wc -l < "$1" | tr -d ' ' || echo 0; }
age() { sed -i -E "s/^[0-9]+/$(( $(date +%s) - $2 ))/" ".team/journal/gates/$1.tsv"; }
close() { edit "$1" '.state = "CLOSED"'; }

verdicts() {
pr 1 src/a.txt fine; run
ok "a good change is tested, reviewed, merged"        "$(got 1) $(lines "$tmp/reviews")" "MERGED gate:green 1"
ok "and deployed"                                     "$(lines "$tmp/deploys") $(git rev-parse HEAD)" "1 $(git -C "$ORIGIN" rev-parse trunk)"
ok "its branch is gone from GitHub, yours is kept"    "$(git ls-remote origin b1 | wc -l | tr -d ' ') $(git branch --list b1 | wc -l | tr -d ' ')" "0 1"
ok "and its worktree is gone"                         "$(git worktree list | wc -l | tr -d ' ')" 1

pr 2 docs/b.md text; run
ok "docs only: no second model, still tested"         "$(got 2) $(lines "$tmp/reviews")" "MERGED gate:green 0"
pr 3 src/x.txt BUG; echo true > "$tmp/fixer"; run
ok "failing tests: red, a fixer is sent, it pushes nothing: a person" "$(got 3) $(lines "$tmp/fixes")" "OPEN gate:changes-required,human-required 1"
ok "nothing known yet: the reviewer read it first"    "$(lines "$tmp/reviews")" 1
run; ok "and nobody touches it again"                 "$(got 3) $(lines "$tmp/fixes")" "OPEN gate:changes-required,human-required 0"
close 3

pr 4 src/y.txt BUG; echo 'sed -i s/BUG/ok/ src/y.txt; git commit -qam fix; git push -q origin HEAD:b4' > "$tmp/fixer"; run
ok "the fixer pushes: back in the queue"              "$(got 4)" "OPEN gate:requested"
run; ok "and the fix is judged like anything else"    "$(got 4) $(lines "$tmp/reviews")" "MERGED gate:green 1"

pr 5 src/z.txt SMELL; echo 'echo more >> src/z.txt; git commit -qam try; git push -q origin HEAD:b5' > "$tmp/fixer"
for _ in 1 2 3 4; do run; done
ok "the fixer is told what was refused before"         "$(grep -c "refused so far: 3 time" "$tmp/fix-told") $(grep -o "5-[0-9][.a-z]*$" "$tmp/fix-told" | paste -sd" " -)" "1 5-1.fix.log 5-1.review.md 5-2.fix.log 5-2.review.md"
ok "three failed fixes, then a person"                "$(got 5) $(said 5 'changes required (round 4)')" "OPEN gate:changes-required,human-required 1"
ok "a quoted name in a review notifies nobody"        "$(jq -r '.prs["5"].comments[]' "$GH_STATE" | grep -c '@somebody')" 0
close 5

rm -f "$tmp/again"; pr 50 src/later.txt SMELL; echo 'sed -i s/SMELL/ok/ src/later.txt; git commit -qam fix; git push -q origin HEAD:b50; echo "I left the second one"' > "$tmp/fixer"; run
ok "a first review stands alone"                      "$(lines "$tmp/again")" 0
run; ok "the next one settles what was refused, and it merges" "$(got 50) $(lines "$tmp/again") $(lines "$tmp/heard")" "MERGED gate:green 1 1"
rm -f "$tmp/again" "$tmp/heard"; pr 51 src/cut.txt SMELL; echo 'sed -i s/SMELL/ok/ src/cut.txt; git commit -qam fix; git push -q origin HEAD:b51; echo "I left the second one"' > "$tmp/fixer"; run; : > "$tmp/reviewer-down"; run; rm "$tmp/reviewer-down"; age 51 8000; run
ok "a review that broke off hides no refusal"         "$(got 51) $(lines "$tmp/again") $(lines "$tmp/heard")" "MERGED gate:green 1 1"
jq '.issues["70"] = {state: "OPEN", title: "a price", body: "It must round to cents, says @somebody", labels: []}' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
pr 53 src/asked.txt x '.body = "Closes #70, closes #71"'; run; ok "the reviewer gets the issues, and is told which does not exist" "$(got 53) $(grep -c 'round to cents' .team/journal/gates/53.asked.md) $(grep -c 'Issue 71: there is no such' .team/journal/gates/53.asked.md) $(tail -1 "$tmp/told")" "MERGED gate:green 1 1 round to cents"
state() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
state '.no_answer = ["70"]'; pr 54 src/asked2.txt x '.body = "Closes #70"'; run; ok "an issue GitHub does not give now: nothing is approved" "$(got 54)" "OPEN gate:unavailable"
state '.no_answer = [] | .issues["70"].body = ("x" * 65000)'; pr 55 src/asked3.txt x '.body = "Closes #70"'; run; ok "too long to read whole: said, not cut" "$(got 55) $(grep -c 'too long for the reviewer' .team/journal/gates/55.tsv)" "OPEN gate:unavailable 1"
state '.issues["70"].body = "It must round to cents"'; close 54; close 55
pr 56 src/asked4.txt x '.body = "Closes #70" | .statusCheckRollup = [{name: "ci", status: "IN_PROGRESS", conclusion: ""}]'; run; was="$(got 56)"
state '.issues["70"].body = "It must round to euros" | .prs["56"].statusCheckRollup = []'; run; ok "what was asked changes while it waits: read again" "$was / $(grep -c 'has changed since' "$tmp/out") $(lines "$tmp/reviews") $(grep -c 'round to euros' .team/journal/gates/56.asked.md)" "OPEN gate:green / 1 1 1"
rm -f "$tmp/again"; pr 58 src/twice.txt x '.statusCheckRollup = [{name: "ci", status: "IN_PROGRESS", conclusion: ""}]'; run; git checkout -q b58; echo y >> src/twice.txt; git commit -qam more; git push -q origin b58; git checkout -q trunk
state '.prs["58"].labels = ["gate:requested"]'; run; ok "a report that passed is shown to the next review too" "$(lines "$tmp/again")" 1; close 58
pr 57 src/asked5.txt x '.body = "Closes #70" | .statusCheckRollup = [{name: "ci", status: "IN_PROGRESS", conclusion: ""}]'; run; rm .team/journal/approvals/*.asked
state '.prs["57"].statusCheckRollup = []'; run; ok "approved before the criteria were kept: read again" "$(got 57) $(lines "$tmp/reviews")" "MERGED gate:green 1"
rm -f "$tmp/again" "$tmp/heard"; pr 52 src/own.txt SMELL; echo 'sed -i s/SMELL/ok/ src/own.txt; git commit -qam fix; git push -q origin HEAD:b52; echo "I left the second one"' > "$tmp/fixer"; run; git checkout -q b52; git pull -q --ff-only origin b52; echo mine >> src/own.txt; git commit -qam mine; git push -q origin b52; git checkout -q trunk
ok "a later commit by somebody else: the fixer does not speak for it" "$(run; lines "$tmp/again") $(lines "$tmp/heard")" "1 0"; close 52
ok "what it left is one issue, not for the loop, and names nobody" "$(jq -r '[.issues[]? | select(.title == "Left for later by #50")] | "\(length) \(.[0].labels | length) \(.[0].body | contains("tidy it up")) \(.[0].body | contains("@somebody"))"' "$GH_STATE")" "1 0 true false"

pr 6 src/h.txt SMELL; echo 'git commit -q --amend -m rewritten; git push -q -f origin HEAD:b6' > "$tmp/fixer"; run
ok "a fixer that rewrites history: a person"          "$(got 6)" "OPEN gate:changes-required,human-required"
close 6

}
limits() {
mkdir -p "$tmp/old"; echo 'raise ImportError("Python 3.8")' > "$tmp/old/zoneinfo.py"; soon="$(TZ=Asia/Tokyo date -d '+2 hours' '+%-I:%M%P' 2>/dev/null)"
waits() { echo "$2" > "$tmp/said"; local at; at="$(PYTHONPATH="$1" python3 -B .team/limit.py 18000 "$tmp/said")" || { echo no; return; }; echo $(( (at - $(date +%s) + 1200) / 3600 )); }
[ -z "$soon" ] || ok "limit: the time it says, in its zone"      "$(waits "" "You've hit your 5-hour limit · resets $soon (Asia/Tokyo)")" 2
ok "limit: no list of zones (Python 3.8): the default, not a crash" "$(waits "$tmp/old" "You've hit your 5-hour limit · resets 1:00am (Asia/Tokyo)") $(waits "$tmp/old" "all is well")" "5 no"
ok "limit: a zone nobody knows: the default"          "$(waits "" "You've hit your 5-hour limit · resets 1:00am (Nowhere/Land)")" 5
pr 7 src/auth/login.txt x; run
ok "a sensitive path is judged, then a person merges" "$(got 7) $(lines "$tmp/reviews") $(said 7 '^- sensitive path')" "OPEN gate:green,human-required 1 1"
ok "and the journal says who it waits for"             "$(cut -f3 .team/journal/gates/7.tsv | head -2 | paste -sd" " -)" "green human"
pr 8 scripts/check.sh true; run
ok "a branch that rewrites the checks: a person"      "$(got 8) $(said 8 'changes the gate itself: scripts')" "OPEN human-required 1"
pr 9 src/f.txt x '.isCrossRepository = true'; run
ok "a fork is never run"                              "$(got 9) $(ls .team/journal/gates | grep -c '^9-')" "OPEN human-required 0"
pr 10 src/g.txt x '.labels += ["paused"]'; run
ok "a paused pull request is left alone"              "$(got 10)" "OPEN gate:requested,paused"
pr 11 src/g.txt x '.isDraft = true'; run
ok "so is a draft"                                    "$(got 11)" "OPEN gate:requested"
for n in 7 8 9 10 11; do close $n; done

: > "$tmp/reviewer-down"; pr 12 src/i.txt x; run
ok "no reviewer: unavailable, never green"            "$(got 12)" "OPEN gate:unavailable"
run; ok "it does not retry at once"                   "$(got 12) $(lines "$tmp/reviews")" "OPEN gate:unavailable 0"
for _ in 1 2 3; do age 12 8000; run; done
ok "three retries, then a person"                     "$(got 12) $(said 12 'could not run')" "OPEN gate:unavailable,human-required 2"
rm "$tmp/reviewer-down"; close 12

pr 25 docs/x.md x; git checkout -q b25; mkdir -p .github/workflows; echo x > '.github/workflows/a"b.yml'; git add -f .github; git commit -qm sneaky; git push -q origin b25; git checkout -q trunk; run
ok "a file name git has to quote hides nothing"       "$(got 25)" "OPEN human-required"
jq '.no_label = ["human-required"]' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
pr 26 src/auth/n.txt x; run; run
ok "the human label was deleted: made again, said once" "$(got 26) $(said 26 'a person must merge this')" "OPEN gate:green,human-required 1"
close 25; close 26

}
waits() {
pr 13 src/j.txt x '.statusCheckRollup = [{name: "ci", status: "IN_PROGRESS", conclusion: ""}]'; run
ok "CI still running: green, waits"                   "$(got 13)" "OPEN gate:green"
edit 13 '.statusCheckRollup = [{name: "ci", status: "COMPLETED", conclusion: "FAILURE"}]'; echo true > "$tmp/fixer"; run
ok "CI red: changes required"                         "$(got 13) $(said 13 'CI is red: ci')" "OPEN gate:changes-required,human-required 1"
close 13

pr 14 src/k.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run
git commit -q --allow-empty -m elsewhere; git push -q origin trunk; edit 14 '.statusCheckRollup = []'; run
ok "the base moved: tested again, not reviewed again" "$(got 14) $(lines "$tmp/reviews")" "MERGED gate:green 0"

pr 15 src/l.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run
git checkout -q b15; echo BUG >> src/l.txt; git commit -qam later; git push -q origin b15; git checkout -q trunk; edit 15 '.statusCheckRollup = []'; run
ok "a push after a green verdict is judged again"     "$(got 15)" "OPEN gate:changes-required,human-required"
close 15

pr 16 app.txt mine; git fetch -q; echo theirs >> app.txt; git commit -qam theirs; git push -q origin trunk; echo true > "$tmp/fixer"; run
ok "a conflict is named"                              "$(got 16) $(said 16 'conflicts with .trunk. in: app.txt')" "OPEN gate:changes-required,human-required 1"
close 16

}
packet() {
cat > "$tmp/page" <<'P'
Here is the page.
### A decision is needed: logins
**The question.** Merge? cc @someone
**What is wrong today.** x
**If you merge.** x
**If you do not.** x
**What was checked.** x
**What could still go wrong.** x
P
pr 30 src/auth/a.txt x '.title = "Login change"'; run
ok "a risky change gets a page for the person"        "$(got 30) $(said 30 'A decision is needed') $(said 30 'Here is the page')" "OPEN gate:green,human-required 1 0"
ok "written from the facts"                           "$(grep -c -e '^Login change' -e 'sensitive path: src/auth/a.txt' -e 'bash scripts/check.sh — passed' "$tmp/asked")" 3
ok "which names nobody"                               "$(jq -r '.prs["30"].comments[]' "$GH_STATE" | grep -c '@someone')" 0
run; ok "once per commit"                             "$(lines "$tmp/pages")" 0
pr 36 src/auth/e.txt x; ( flock 7; run; ok "not while a fixer is at work"          "$(lines "$tmp/pages")" 0 ) 7> .team/.fix.lock
mv "$tmp/bin/claude" "$tmp/claude.up"; printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/bin/claude"; chmod +x "$tmp/bin/claude"; run; mv "$tmp/claude.up" "$tmp/bin/claude"; run
ok "its author failed once: asked again"              "$(said 36 'A decision is needed') $(lines "$tmp/pages")" "1 1"
sed -i '/If you do not/d' "$tmp/page"; pr 31 src/auth/b.txt x; run
ok "an incomplete page is not posted, three tries at most" "$(said 31 'A decision is needed') $(run; run; run; lines "$tmp/pages")" "0 0"
pr 32 scripts/check.sh true; run
ok "a change to the gate gets one too"                "$(got 32) $(lines "$tmp/pages")" "OPEN human-required 1"
for n in 30 31 32 36; do close $n; done
config 'AUTOTEAM_AUTOMERGE=0'; pr 33 src/u.txt x; run
ok "merging off, ordinary change: no page"            "$(got 33) $(lines "$tmp/pages")" "OPEN gate:green,human-required 0"
config 'AUTOTEAM_PACKET=0'; pr 34 src/auth/c.txt x; run
ok "the page can be turned off"                       "$(got 34) $(lines "$tmp/pages")" "OPEN gate:green,human-required 0"

over() { .team/pr_overlap.sh "$@" > "$tmp/out" 2>&1; echo $?; }
ok "overlap: a file someone is changing"              "$(over src/u.txt) $(grep -c '^#33' "$tmp/out")" "1 1"
ok "overlap: a folder"                                "$(over src/auth/) $(grep -c '^#34' "$tmp/out")" "1 1"
ok "overlap: files nobody is on"                      "$(over src/zzz.txt src/au)" 0
pr 37 'src/a\b.txt' x; ok "overlap: a backslash in the name" "$(over 'src/a\b.txt')" 1; close 37
ok "overlap: a branch is not its own overlap"         "$(over --head b33)" 0
ok "overlap: an unknown branch is not a yes"          "$(over --head nope)" 2
ok "overlap: GitHub down is not a yes"                "$(GH_DOWN=1 over src/u.txt)" 2
git fetch -q; git checkout -q -B b35 origin/trunk; mkdir -p many; for i in $(seq 120); do echo > "many/$(printf %03d "$i")"; done
git add -f many; git commit -qm many; git push -q origin b35; git checkout -q trunk
git -C "$ORIGIN" symbolic-ref refs/pull/35/head refs/heads/b35
jq '.prs["35"] = (.prs["34"] | .headRefName = "b35")' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
ok "overlap: seen beyond GitHub's first 100 files"    "$(over many/118)" 1
}
hidden() {
printf '#!/usr/bin/env bash\ncat > "$T/judged"; ls -a > "$T/product"; cat "$T/verdict"\n' > "$tmp/bin/judge"; chmod +x "$tmp/bin/judge"
config 'AUTOTEAM_HOLDOUT=1' "AUTOTEAM_HOLDOUT_CMD=$tmp/bin/judge" 'AUTOTEAM_FIX_ROUNDS=0'
export AUTOTEAM_HOLDOUT_DIR="$tmp/secret"
jq '.issues = {"100": {title: "Refund", body: "Refund twice must not pay twice"}, "101": {title: "Better", body: "Make it better"}}' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
hold() { .team/holdout.sh "$@" > "$tmp/out" 2>&1; echo $?; }
printf 'Sure:\n## S1 — once\n- given: a paid order\n- when: refunded twice\n- then: paid back once\n- fails if: an error is shown but money moves\n## S2 — told\n- given: a\n- when: b\n- then: c\n- fails if:\n' > "$tmp/scenarios"
jq '.prs["7"] = {state: "OPEN", labels: [], baseRefName: "trunk", headRefName: "trunk", elsewhere: "a/fork", body: "Closes #100"}' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"   # it means its own #100
ok "hidden: a half-written scenario is refused"       "$(hold write 100) $([ -e "$(.team/holdout.sh path 100)" ]; echo $?)" "2 1"
sed -i 's/^- fails if:$/- fails if: d/' "$tmp/scenarios"
mkdir -p .team/journal; echo "abc 100" > .team/journal/night-red; ok "hidden: none for the repair of a red night, its tests judge it" "$(hold write 100) $([ -e "$(.team/holdout.sh path 100)" ]; echo $?)" "3 1"; rm .team/journal/night-red
ok "hidden: scenarios are written from the issue"     "$(hold write 100) $(grep -c '^## S' "$(.team/holdout.sh path 100)")" "0 2"
ok "hidden: outside the repo, for you alone"          "$(git status --short | grep -c secret) $(stat -c %a "$(.team/holdout.sh path 100)")" "0 600"
rm "$tmp/writes"; ok "hidden: written once"           "$(hold write 100) $(lines "$tmp/writes")" "0 0"
echo 'NOT READY: better how?' > "$tmp/scenarios"
ok "hidden: a vague issue is said to be vague"        "$(hold write 101) $(grep -c 'better how' "$tmp/out")" "4 1"
L='.closingIssuesReferences = [{number: 100}]'
printf 'SCENARIO S1: PASS - x\nSCENARIO S2: PASS - y\n' > "$tmp/verdict"; pr 40 src/v.txt x "$L"; run
ok "hidden: every scenario holds, it merges"          "$(got 40) $(said 40 'does what #100 asks')" "MERGED gate:green 1"
ok "hidden: the judge saw no history"                 "$(grep -c '^\.git$' "$tmp/product") $(grep -c '^## S' "$tmp/judged")" "0 2"
printf 'SCENARIO S1: FAIL - pays twice\nSCENARIO S2: PASS - y\n' > "$tmp/verdict"; pr 41 src/w.txt x "$L"; run
ok "hidden: the wrong answer, approved by everyone else" "$(got 41) $(said 41 'hidden scenario S1 of 2 fails')" "OPEN gate:changes-required,human-required 1"
ok "hidden: the scenario itself is not given away"    "$(grep -rl 'pays twice' .team/journal | wc -l | tr -d ' ') $(said 41 'pays twice')" "0 0"
edit 41 '.url = "https://github.com/O/r/pull/41" | .closingIssuesReferences = [{number: 100, repository: {name: "shop", owner: {login: "other"}}}, {number: 101, repository: {name: "R", owner: {login: "o"}}}]'
ok "an issue of another repository is not read as one of ours" "$(.team/holdout.sh issues 41 | cut -s -d' ' -f2-)" 101
edit 41 '.closingIssuesReferences = [] | .labels = ["gate:requested"]'; run
ok "hidden: unlinking the issue does not help"        "$(got 41)" "OPEN gate:changes-required,human-required"
pr 46 src/b3.txt x '.body = "Refunds. Fixes #100"'; run
ok "hidden: a link GitHub ignores is read in the body" "$(got 46)" "OPEN gate:changes-required,human-required"
printf 'SCENARIO S1: PASS - x\nSCENARIO S2: INCONCLUSIVE - y\n' > "$tmp/verdict"; pr 42 src/x2.txt x "$L"; run
ok "hidden: the judge cannot tell: a person"          "$(got 42) $(said 42 'could not be settled')" "OPEN gate:green,human-required 1"
printf 'SCENARIO S1: PASS - x\n' > "$tmp/verdict"; pr 43 src/y2.txt x "$L"; run
ok "hidden: a missing answer is not a yes"            "$(got 43)" "OPEN gate:unavailable"
printf 'SCENARIO S1: FAIL - x\nSCENARIO S1: PASS - x\nSCENARIO S2: PASS - x\n' > "$tmp/verdict"; pr 44 src/z2.txt x "$L"; run
ok "hidden: nor are two contradictory ones"           "$(got 44)" "OPEN gate:unavailable"
pr 45 src/a3.txt x "$L | .createdAt = \"2020-01-01T00:00:00Z\""; run
ok "hidden: scenarios written after the work are ignored" "$(got 45)" "MERGED gate:green"
rm "$(.team/holdout.sh path 100)"
ok "hidden: and cannot be written once it started"    "$(hold write 100)" 3
}
wake() {
echo playbook > .team/orchestrator.md; echo true > "$tmp/fixer"
wakes() { rm -f "$tmp/fixes"; bash .team/run_orchestrator.sh "$@"; tail -4 .team/journal/cron-orchestrator.log > "$tmp/out"; lines "$tmp/fixes"; }
hour="$(date +%-H)"; echo "AUTOTEAM_HOURS=\"$(( (hour + 2) % 24 ))-$(( (hour + 3) % 24 ))\"" >> .team/autoteam.config.sh
ok "outside the hours of the owner, nobody is woken" "$(wakes) $(grep -c 'outside the hours' "$tmp/out")" "0 1"
sed -i.bak '/^AUTOTEAM_HOURS=/d' .team/autoteam.config.sh; echo 'AUTOTEAM_HOURS="nights"' >> .team/autoteam.config.sh
ok "hours that nobody can read: nothing starts"      "$(wakes) $(grep -c 'must look like' "$tmp/out")" "0 1"
sed -i.bak '/^AUTOTEAM_HOURS=/d' .team/autoteam.config.sh; rm .team/*.bak
issues() { jq ".issues = $1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
ok "wake: an empty backlog costs nothing"             "$(wakes) $(grep -c IDLE "$tmp/out")" "0 1"
issues '{"200": {labels: ["team-auto", "P1"]}, "201": {labels: ["team-auto", "paused"]}}'
ok "wake: an issue is waiting"                        "$(wakes) $(grep -c 'WAITING: 200$' "$tmp/out")" "1 1"
pr 50 src/w1.txt x '.body = "Closes #200" | .labels = []'
ok "wake: its pull request was never handed over"     "$(wakes)" 1
edit 50 '.labels = ["gate:green", "human-required"]'
ok "wake: handed over: nothing left to do"            "$(wakes)" 0
ok "wake: unless someone names an issue"              "$(wakes 200)" 1
issues '{"20": {labels: ["team-auto"]}}'
ok "wake: 20 is not 200"                              "$(wakes)" 1
issues '{"60": {labels: ["team-auto", "Human-Required"]}}'
ok "wake: label names ignore case"                    "$(wakes)" 0
issues '{"61": {labels: ["team-auto"]}, "62": {labels: ["team-auto"], stateReason: "REOPENED"}}'
edit 50 '.state = "MERGED" | .body = "Closes #61, closes #62"'; jq '.default = "main"' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
ok "wake: merged elsewhere than the default branch: closed, not redone" "$(wakes) $(grep -c 'WAITING: 62$' "$tmp/out") $(jq -r '.issues["61"].state' "$GH_STATE")" "1 1 CLOSED"
issues '{"63": {labels: ["team-auto"]}, "64": {labels: ["team-auto"]}}'; edit 50 '.state = "CLOSED"'
pr 71 src/w2.txt x '.labels = ["gate:requested"]'; pr 72 src/w3.txt x '.labels = ["gate:changes-required"]'
ok "wake: two are being checked: room for one"        "$(wakes) $(tail -4 .team/journal/cron-orchestrator.log | grep -c FULL)" "1 0"
pr 73 src/w4.txt x '.labels = ["gate:unavailable"]'
cp "$GH_STATE" "$tmp/few"; state() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
# A backlog longer than any list: the urgent one is the oldest. gh gives 30 when nobody says how many, the newest.
issues '([range(300; 1500) | {key: tostring, value: {labels: ["team-auto"]}}] | from_entries) + {"65": {labels: ["team-auto", "p0"]}, "66": {labels: ["team-auto", "P2"]}}'
edit 73 '.labels = []';
ok "wake: 1202 wait: all are seen, the urgent first, then the oldest" "$(wakes) $(grep -o 'WAITING: 65 66 300 301 ' "$tmp/out") $(grep -o 'WAITING: .*' "$tmp/out" | wc -w)" "1 WAITING: 65 66 300 301  1203"
ok "wake: and the agent is given them all"            "$(grep -c '^65 66 300 .* 1499$' "$tmp/orders") $(wc -l < .team/journal/waiting-issues | tr -d ' ')" "1 1202"
# On another branch than the default, what closes an issue may be long merged.
rm .team/journal/landed.json
issues '{"67": {labels: ["team-auto"]}, "68": {labels: ["team-auto"]}, "69": {labels: ["team-auto"]}}'
state '.prs += ([range(2000; 3200) | {key: tostring, value: {state: "MERGED", labels: [], baseRefName: "trunk", headRefName: "x", updatedAt: "2026-02-01T00:00:00Z"}}] | from_entries) | .prs["2000"].updatedAt = "2026-01-01T00:00:00Z" | .prs["2000"].body = "Closes #67"'
state '.throttled = true'; ok "wake: GitHub stops in the middle of the pages: nothing starts, nothing is kept" "$(wakes) $(ls .team/journal/landed.json 2>/dev/null | wc -l) $(jq -r '.issues["67"].state' "$GH_STATE")" "0 0 null"
state '.throttled = false'; ok "wake: merged 1200 pull requests ago: closed, not redone" "$(wakes) $(jq -r '.issues["67"].state' "$GH_STATE") $(grep -o 'WAITING: .*' "$tmp/out")" "1 CLOSED WAITING: 68 69"
: > "$GH_LOG"; state '.prs["2001"] += {updatedAt: "2026-02-02T00:00:00Z", body: "Closes #68"}'; ok "wake: and the next time, only what changed is asked" "$(wakes) $(jq -r '.issues["68"].state' "$GH_STATE") $(python3 .team/wave.py landed | paste -sd' ')" "1 CLOSED 67 68"
state '.prs["2001"] += {updatedAt: "2026-02-03T00:00:00Z", body: "Not #69, nor another"}'; ok "wake: a description that was corrected counts as corrected" "$(python3 .team/wave.py landed | paste -sd' ')" 67
cp "$tmp/few" "$GH_STATE"; rm .team/journal/landed.json
ok "wake: K are being checked: nobody is woken"       "$(wakes) $(grep -c 'FULL: 3 pull' "$tmp/out")" "0 1"
ok "wake: one named by hand starts all the same"      "$(wakes 63)" 1
echo "x 64" > .team/journal/night-red; ok "wake: so does the repair of a red night" "$(wakes)" 1; rm .team/journal/night-red
edit 73 '.labels = ["gate:green"]'; ok "wake: one that passed takes no place" "$(wakes)" 1
edit 73 '.labels = ["gate:requested", "Paused"]'; ok "wake: nor one that a person holds" "$(wakes)" 1
edit 73 '.labels = ["gate:requested"]'; mkdir -p .team/journal/gates; printf '1\tx\tbase-red\tat y\n' > .team/journal/gates/73.tsv; edit 73 '.labels = ["gate:unavailable"]'; ok "wake: one that waits for a broken base leaves room for its repair" "$(wakes)" 1; edit 73 '.labels = ["gate:running"]'; ok "wake: not while it is tried again" "$(wakes)" 0; edit 73 '.labels = ["gate:requested"]'; rm .team/journal/gates/73.tsv
for k in 01:1 0:3 2:2 -4:3; do echo "AUTOTEAM_K='${k%:*}'" >> .team/autoteam.config.sh; ok "wake: K=${k%:*} is ${k#*:}" "$(python3 .team/wave.py room | cut -d" " -f2)" "${k#*:}"; done; echo 'AUTOTEAM_K="many"' >> .team/autoteam.config.sh; ok "wake: a K nobody can read is 3, not no limit" "$(wakes)" 0
ok "wake: GitHub down is not an empty backlog"        "$(GH_DOWN=1 wakes) $(grep -c 'cannot read' "$tmp/out")" "0 1"
}
times() {
stages() { awk -F'\t' -v p="$1" '$2 == p {print $7 ":" $9}' .team/journal/stages.tsv | paste -sd' ' -; }
field() { awk -F'\t' -v p="$1" -v s="$2" -v f="$3" '$2 == p && $7 == s {print $f}' .team/journal/stages.tsv | tail -1; }
ok "times: nothing yet"                               "$(bash .team/gate_runner.sh --times)" "nothing measured yet"
base="$(git -C "$ORIGIN" rev-parse trunk)"; long="$(date -u -d '-100 minutes' +%FT%TZ)"; short="$(date -u -d '-10 minutes' +%FT%TZ)"
pr 70 src/t1.txt x ".statusCheckRollup = [{context: \"ci\", state: \"PENDING\"}] | .events = [[\"gate:requested\", \"$long\"], [\"gate:running\", \"$long\"], [\"Gate:requested\", \"$short\"], [\"other\", \"$long\"]]"; run
ok "times: every stage once, with how it ended"       "$(stages 70)" "wait:0 merge:0 review:0 tests:0 round:green"
w="$(field 70 wait 8)"; ok "times: waiting counts from the last request" "$([ "$w" -ge 599 ] && [ "$w" -lt 700 ]; echo $?)" 0
ok "times: which base, and which exact files were tested" "$(field 70 tests 5) $(field 70 tests 6)" "$base $(git -C "$ORIGIN" rev-parse "$(git -C "$ORIGIN" merge-tree --write-tree trunk b70)")"
git fetch -q; git merge -q --ff-only origin/trunk; git commit -q --allow-empty -m elsewhere; git push -q origin trunk; edit 70 '.statusCheckRollup = [] | .no_events = true'; run
ok "times: the base moved: a second test, no second review" "$(got 70) $(stages 70 | cut -d' ' -f6-)" "MERGED gate:green merge:0 tests:0 round:green"
ok "times: GitHub does not say when: no wait is invented" "$(stages 70 | grep -o wait | wc -l | tr -d ' ')" 1
awk -F'\t' -v OFS='\t' '$7 == "tests" {$8 = ++n * 10} 1' .team/journal/stages.tsv > "$tmp/s" && mv "$tmp/s" .team/journal/stages.tsv
bash .team/gate_runner.sh --times > "$tmp/out"
ok "times: the summary"                               "$(grep '^tests  ' "$tmp/out" | tr -s ' ') $(grep -c 'the base moved: 66%' "$tmp/out")" "tests 2 10s 20s 30s 1"
ok "times: a review read the change alone, not the merge" "$(field 70 review 6)" "$(git rev-parse "$(field 70 review 4)^{tree}")"
config 'AUTOTEAM_PREPARE_CMD="false | cat"' 'AUTOTEAM_VALIDATE_CMD="[ \${PIPESTATUS[0]} = 0 ] && [ ! -e src/t2.txt ]"'; pr 71 src/t2.txt x; run
ok "times: the checks still see how the setup ended"  "$(stages 71)" "merge:0 tests:1 base-tests:1 round:base-red"
ok "times: the base's own files are named"            "$(field 71 base-tests 6)" "$(git -C "$ORIGIN" rev-parse 'trunk^{tree}')"
close 71; config
pr 72 app.txt mine ".events = [[\"gate:requested\", \"$long\"], [\"-gate:requested\", \"$short\"]]"; git fetch -q; git merge -q --ff-only origin/trunk; echo theirs >> app.txt; git commit -qam theirs; git push -q origin trunk; echo true > "$tmp/fixer"; run --once 72
ok "times: an old request is not a wait, a conflict is timed" "$(stages 72)" "merge:1 round:red"
printf '1\t80\t1\ts\tA\tt\ttests\t10\t124\n1\t80\t1\ts\t-\t-\tround\t10\tunavailable\n1\t80\t2\ts\tB\tt\ttests\t10\t0\n1\t80\t2\ts\t-\t-\tround\t10\tgreen\n1\t81\t1\ts\tC\tt\ttests\t10\t0\n' > .team/journal/stages.tsv
ok "times: a retry after a timeout is not the base's fault" "$(bash .team/gate_runner.sh --times | grep -c 'moved: 0%')" 1
close 72; config; rm .team/journal/stages.tsv; mkdir .team/journal/stages.tsv; pr 73 src/t4.txt x; run
ok "times: a clock that cannot write changes no verdict" "$(got 73)" "MERGED gate:green"
}
past() {  # commits, refused by the tests, their seconds, refused by the reviewer, its seconds [, lane [, how a round refused by the tests ended]]
	awk -v n="$1" -v tr="$2" -v ts="$3" -v rr="$4" -v rs="$5" -v lane="${6:-1}" -v end="${7:-red}" 'BEGIN {OFS = "\t"
		for (i = 1; i <= n; i++) {t = i <= tr; r = i > n - rr
			print 1, 900 + 100 * lane + i, 1, "h" lane i, "A", "t", "tests", ts, t + 0, lane
			if (!t) print 1, 900 + 100 * lane + i, 1, "h" lane i, "A", "t", "review", rs, r + 0, lane
			print 1, 900 + 100 * lane + i, 1, "h" lane i, "-", "-", "round", 9, t ? end : r ? "red" : "green", lane}}'
}
order() {
T0='order:'; H=.team/journal/stages.tsv; mkdir -p .team/journal; echo true > "$tmp/fixer"
stages() { awk -F'\t' -v p="$1" '$2 == p {print $7 ":" $9}' $H | paste -sd' ' -; }
first() { bash .team/gate_runner.sh --times | sed -n 's/^goes first: the \([a-z]*\) .*/\1/p'; }
pr 201 src/o1.txt SMELL; run
ok "$T0 refused by the reviewer: no test was run"      "$(stages 201) $(said 201 'The checks did not run yet')" "merge:0 review:1 round:red 1"
close 201
pr 202 src/o2.txt BUG; run
ok "$T0 a yes of the reviewer does not merge a red test" "$(got 202) $(stages 202)" "OPEN gate:changes-required,human-required merge:0 review:0 tests:1 base-tests:0 round:red"
close 202

config 'AUTOTEAM_VALIDATE_CMD="sleep 9"' 'AUTOTEAM_GATE_TIMEOUT=1'; pr 203 src/o3.txt x; run
ok "$T0 approved, but the tests did not finish: not merged" "$(got 203) $(lines "$tmp/reviews")" "OPEN gate:unavailable 1"
config; pr 204 src/o4.txt x; echo "204 $(( $(date +%s) - 50 ))" > .team/journal/queue; edit 203 '.labels = ["gate:requested"]'; drain
ok "$T0 a yes that was never tested does not pass before the others" "$(git -C "$ORIGIN" log --reverse --format=%s trunk | sed -nE 's/^change (20[34]) .*/\1/p' | paste -sd' ' -)" "204 203"
ok "$T0 and the yes is not paid for twice"             "$(stages 203 | grep -o review | wc -l | tr -d ' ') $(got 203)" "1 MERGED gate:green"

config "AUTOTEAM_VALIDATE_CMD='[ ! -e $tmp/broken ]'"; pr 207 src/o7.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run; sha="$(git -C "$ORIGIN" rev-parse b207)"; was="$(got 207) $(ls .team/journal/tested/$sha)"
echo other > .team/journal/approvals/$sha.read; touch "$tmp/broken"; edit 207 '.labels = ["gate:requested"] | .statusCheckRollup = []'; run
ok "$T0 asked something else, then red: the old test result is gone" "$was / $(lines "$tmp/reviews") $(ls .team/journal/tested/$sha 2>/dev/null | wc -l | tr -d ' ') $(bash .team/merge_pr.sh 207 $sha 2>&1 | grep -c '^MERGED')" "OPEN gate:green .team/journal/tested/$sha / 1 0 0"
close 207; rm "$tmp/broken"; config AUTOTEAM_FIX_ROUNDS=0; pr 208 src/o8.txt SMELL; run
ok "$T0 its next refusal goes to a person: tested first" "$(got 208) $(stages 208)" "OPEN gate:changes-required,human-required merge:0 tests:0 review:1 round:red"
close 208; config
past 19 9 60 0 60 > $H;                              ok "$T0 too little is known: the review" "$(first)" review
past 40 10 60 2 60 > $H;                             ok "$T0 the tests refuse more: the tests" "$(first)" tests
past 40 10 600 2 60 > $H;                            ok "$T0 they refuse more, but take ten times longer: the review" "$(first)" review
{ past 40 2 60 10 60; past 40 30 60 0 60 0; } > $H; ok "$T0 light changes do not count"  "$(first)" review
{ past 40 2 60 10 60; past 40 30 60 0 60 2 base-red; } > $H; ok "$T0 a broken base does not count" "$(first)" review
{ past 40 2 60 10 60; past 40 30 60 0 60 2 | cut -f1-9; } > $H; ok "$T0 nor what was measured before lanes were noted" "$(first)" review
{ past 40 2 60 10 60; past 40 30 60 0 60 2 unavailable; } > $H; ok "$T0 tests with no verdict do not count" "$(first)" review
{ past 60 2 60 30 60; past 60 20 30 0 60 2; } > $H; ok "$T0 what it was long ago does not count" "$(first)" tests
{ past 40 2 60 10 60; for _ in 1 2 3 4 5 6 7 8 9; do past 2 2 60 0 60 2; done; } > $H; ok "$T0 one commit judged nine times counts once" "$(first)" review

past 40 10 60 2 60 > $H; pr 205 src/o5.txt BUG; run
ok "$T0 no reviewer is paid for a red test"            "$(stages 205) $(lines "$tmp/reviews")" "merge:0 tests:1 base-tests:0 round:red 0"
close 205
past 40 2 60 10 60 > $H; pr 206 .team/note.md x; run
ok "$T0 a change to the gate is tested before a person gets it" "$(got 206) $(stages 206)" "OPEN human-required merge:0 tests:0 review:5 round:gate-edit"
close 206
}
land() {
T0='land:'
now_() { git -C "$ORIGIN" rev-parse trunk; }
at_push() { jq --arg c "$1" '.at_push = $c' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
put() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
merges() { grep -c '^pr merge' "$GH_LOG"; }
export AUTOTEAM_RECHECK_WAIT=0
pr 301 src/l1.txt x '.title = "Add l1"'; was="$(now_)"; branch="$(git -C "$ORIGIN" rev-parse b301)"; run
ok "$T0 what was tested is what is there"              "$(got 301) $(cat .team/journal/tested/$branch.merged) $(merges)" "MERGED gate:green $(now_) 0"
ok "$T0 on the base it was tested on, one line in its history" "$(git -C "$ORIGIN" log -1 --format='%P %s' trunk)" "$was $branch Add l1 (#301)"
ok "$T0 written down for the morning, deployed, its branch gone" "$(cat .team/journal/changes/$(now_).gate) $(git rev-parse HEAD) $(git ls-remote origin b301 | wc -l | tr -d ' ')" "301 $(now_) 0"

git checkout -q -B other origin/trunk; echo y > src/theirs.txt; git add -f src/theirs.txt; git commit -qm theirs; git push -q origin other; git checkout -q trunk
pr 302 src/l2.txt x; at_push "git -C $ORIGIN update-ref refs/heads/trunk refs/heads/other"; run
ok "$T0 somebody pushed in the last second: refused, nothing unproven" "$(got 302) $(ls .team/journal/unproven 2>/dev/null) $(now_)" "OPEN gate:requested  $(git -C "$ORIGIN" rev-parse other)"
run; ok "$T0 and it is tested on what they pushed, not reviewed again" "$(got 302) $(lines "$tmp/reviews") $(git -C "$ORIGIN" rev-parse trunk^1)" "MERGED gate:green 0 $(git -C "$ORIGIN" rev-parse other)"

for how in 'protected = true' 'rules = 2' 'squash_only = true' 'no_rules = "Not Found"'; do
	n=$(( ${n:-310} + 1 )); : > "$GH_LOG"; put ".$how"; pr $n src/l$n.txt x; run
	ok "$T0 ${how%% =*}: GitHub makes the merge"          "$(got $n) $(merges) $(git -C "$ORIGIN" log -1 --format=%P trunk | wc -w | tr -d ' ')" "MERGED gate:green 1 1"; put "del(.${how%% =*})"
done
: > "$GH_LOG"; put '.no_rules = "Upgrade to GitHub Pro or make this repository public to enable this feature."'; pr 320 src/l20.txt x; run
ok "$T0 a plan without rules has none"                 "$(got 320) $(merges)" "MERGED gate:green 0"; put 'del(.no_rules)'

printf '#!/bin/sh\ngrep -q refs/heads/trunk && exit 1; exit 0\n' > "$ORIGIN/hooks/pre-receive"; chmod +x "$ORIGIN/hooks/pre-receive"; git fetch -q; : > "$GH_LOG"; pr 321 src/l21.txt x; run
ok "$T0 this login may not push there: GitHub makes the merge" "$(got 321) $(merges)" "MERGED gate:green 1"; rm "$ORIGIN/hooks/pre-receive"
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push; : > "$GH_LOG"; git fetch -q; git checkout -q -B b322 origin/trunk; git checkout -q trunk; mv .git/hooks/pre-push "$tmp/hook"; pr 322 src/l22.txt x; mv "$tmp/hook" .git/hooks/pre-push; run
ok "$T0 a hook for what people push does not stop it"   "$(got 322) $(merges)" "MERGED gate:green 0"; rm .git/hooks/pre-push

pr 323 src/l23.txt x; git checkout -q b323; echo more >> src/l23.txt; git commit -qam more; git push -q origin b323:later; git checkout -q trunk; was="$(git -C "$ORIGIN" rev-parse b323)"
at_push "git -C $ORIGIN update-ref refs/heads/b323 refs/heads/later"; was="$(now_)"; run
ok "$T0 a commit pushed in the last second: nothing lands" "$(now_) $(ls .team/journal/changes/$(cat .team/journal/tested/$(git -C "$ORIGIN" rev-parse b323^).merged).gate 2>/dev/null | wc -l | tr -d ' ')" "$was 0"
run; run; ok "$T0 and both are judged, then merged"     "$(got 323) $(git -C "$ORIGIN" show trunk:src/l23.txt | paste -sd' ' -)" "MERGED gate:green x more"
n=330; for now in '.labels += ["paused"]' '.labels += ["Human-required"]' '.isDraft = true' '.state = "CLOSED"' '.baseRefName = "other"' '.baseRefName = "Trunk"'; do
	n=$((n + 1)); pr $n src/l$n.txt x; was="$(now_)"; at_push "jq '.prs[\"$n\"] |= ($now)' $GH_STATE > $tmp/s2 && mv $tmp/s2 $GH_STATE"; run
	ok "$T0 in the last second, $now: nothing lands"       "$(now_) $(git ls-remote origin b$n | wc -l | tr -d ' ')" "$was 1"; close $n
done
pr 340 src/l40.txt x; was="$(now_)"; at_push "echo stop > $tmp/repo/.team/PAUSE"; run; ok "$T0 or the kill-switch" "$(now_)" "$was"; rm .team/PAUSE; close 340
pr 341 src/l41.txt x; git fetch -q; was="$(git rev-parse origin/trunk^1)"; at_push "git -C $ORIGIN update-ref refs/heads/trunk $was"; run
ok "$T0 the base was put back to an older commit: it stays there" "$(now_)" "$was"; close 341; git fetch -q; git reset -q --hard origin/trunk
pr 342 src/l42.txt x '.statusCheckRollup = [{name: "ci", status: "COMPLETED", conclusion: "SUCCESS"}]'; git -c user.name=me commit -q --allow-empty -m x; git reset -q --hard HEAD~1; ( unset GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL; run )
ok "$T0 nobody is named on this machine: the author is" "$(got 342) $(git -C "$ORIGIN" log -1 --format='%an %cn' trunk)" "MERGED gate:green t t"
pr 324 src/l24.txt x; put '.blind = true'; run
ok "$T0 GitHub is late to see it: said, its branch kept" "$(grep -c 'MERGED PR #324' "$tmp/out") $(git ls-remote origin b324 | wc -l | tr -d ' ') $(git -C "$ORIGIN" show trunk:src/l24.txt)" "1 1 x"
run; ok "$T0 meanwhile it waits, and is not judged again" "$(got 324) $(grep -c 'already in trunk' "$tmp/out")" "OPEN gate:green 1"
put 'del(.blind)'; run; ok "$T0 and nothing is done twice" "$(got 324) $(git -C "$ORIGIN" log --format=%s trunk | grep -c '#324')" "MERGED gate:green 1"
}
riding() {
T0='train:'; put() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
merged() { git -C "$ORIGIN" log --first-parent --reverse --format=%s trunk | sed -nE 's/^change ([0-9]+) .*/\1/p' | paste -sd' ' -; }
rounds() { cut -f3 ".team/journal/gates/$1.tsv" 2>/dev/null | paste -sd' ' -; }
on() { grep -c "is tested on top of" "$tmp/out"; }
export AUTOTEAM_RECHECK_WAIT=0; H=.team/journal/stages.tsv; mkdir -p .team/journal
printf '#!/bin/sh\necho 64\n' > "$tmp/bin/getconf"; printf '#!/bin/sh\necho "h\nx 1 1 1 40%% /"\n' > "$tmp/bin/df"; printf '#!/bin/sh\n[ "$2" = /proc/stat ] && echo "cpu 0 0 0 $(date +%%s%%N | cut -c6-17) 0 0 0 0" || exec %s "$@"\n' "$(command -v head)" > "$tmp/bin/head"   # a machine with nothing else to do
chmod +x "$tmp/bin/getconf" "$tmp/bin/df" "$tmp/bin/head"
known() { for _ in 1 2 3; do printf '1\t900\t1\th\tA\tt\ttests\t10\t0\t1\t10\t%s\n' "${1:-50}"; done > $H; echo "${2:-2}" > .team/journal/train; seen_together; }
seen_together() { git fetch -q; ( . .team/autoteam.config.sh; B=trunk; eval "$(sed -n '/^pair_key()/,/}$/p' .team/gate_runner.sh)"; echo "$(pair_key) $(date +%s) ${1:-3} 3" > .team/journal/pair ); }
echo true > "$tmp/fixer"
# A check that needs two to be running at once to pass quickly: each says it is there, and waits for the others.
meet() { config "AUTOTEAM_VALIDATE_CMD='bash scripts/check.sh && touch $tmp/here.\$\$; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ \$(ls $tmp/here.* | wc -l) -lt $1 ] || exit 0; sleep 0.5; done; exit 1'"; rm -f "$tmp"/here.*; }

}
train() {
riding
# Two copies that disturb each other: a port that only one can have.
config "AUTOTEAM_VALIDATE_CMD='mkdir $tmp/port || exit 1; sleep 4; rmdir $tmp/port; bash scripts/check.sh'"; known; rm .team/journal/pair; pr 401 src/a1.txt x; pr 402 src/a2.txt x; run; rmdir "$tmp/port" 2>/dev/null
ok "$T0 two copies disturb each other: one at a time, nobody is blamed" "$(on) $(got 401) $(got 402) $(rounds 402) $(cut -d' ' -f3 .team/journal/pair)" "0 MERGED gate:green OPEN gate:requested  1"
ok "$T0 and it says so"                                "$(bash .team/gate_runner.sh --times | grep -c 'did not pass together')" 1
pr 400 src/a0.txt x; run; ok "$T0 not asked again the same day" "$(grep -c 'copies of the checks' "$tmp/out")" 0; drain
config; known; sed -i 's/ [0-9]* 3 3$/ 1 3 3/' .team/journal/pair; pr 398 src/z8.txt x; pr 399 src/z9.txt x; run
ok "$T0 seen long ago: tried again, then together"     "$(grep -c '[23] can$' "$tmp/out") $(on) $(got 398) $(got 399)" "1 1 MERGED gate:green MERGED gate:green"
# A database that takes two.
config "AUTOTEAM_VALIDATE_CMD='touch $tmp/db.\$\$; sleep 4; n=\$(ls $tmp/db.* | wc -l); sleep 2; rm -f $tmp/db.\$\$; [ \$n -lt 3 ]'"; known; rm .team/journal/pair; for n in 394 395 396; do pr $n src/y$n.txt x; done; run
ok "$T0 two fit and three do not: two"                 "$(on) $(got 394) $(got 395) $(got 396) $(cut -d' ' -f3,4 .team/journal/pair)" "1 MERGED gate:green MERGED gate:green OPEN gate:requested 2 3"; drain; config
meet 3; known; for n in 403 404 405 406; do pr $n src/a$n.txt x; done; run
ok "$T0 three at once, merged in their order"          "$(on) $(merged) $(got 406)" "2 401 402 400 398 399 394 395 396 403 404 405 OPEN gate:requested"
ok "$T0 each on the one before, tested once, reviewed once" "$(git -C "$ORIGIN" log --first-parent -3 --format='%H %P' trunk | awk 'NR > 1 && $1 != under {bad = 1} {under = $2} END {print NR, bad + 0}') $(rounds 403) $(rounds 404) $(rounds 405) $(lines "$tmp/reviews")" "3 0 green merged green merged green merged 3"
ok "$T0 what was tested is what is there"              "$(git -C "$ORIGIN" rev-parse trunk)" "$(cat .team/journal/tested/$(git -C "$ORIGIN" rev-parse trunk^2).merged)"
ok "$T0 what a run costs is written down"              "$(awk -F'\t' '$2 == 403 && $7 == "tests" {print ($11 ~ /^[0-9]+$/)}' $H)" 1
config; run; known

pr 411 src/b1.txt SMELL; pr 412 src/b2.txt x; pr 413 src/b3.txt x; config 'AUTOTEAM_VALIDATE_CMD="bash scripts/check.sh && sleep 3"'; run
ok "$T0 the first is refused: the others are not held to it" "$(got 411) $(rounds 411) / $(got 412) $(rounds 412) / $(got 413) $(rounds 413)" "OPEN gate:changes-required,human-required red fix-start fix-failed / OPEN gate:requested  / OPEN gate:requested "
ok "$T0 nothing is left of them"                       "$(git worktree list | wc -l | tr -d ' ') $(ls .team/journal/riding | wc -l | tr -d ' ') $(ps -A -o args= | grep -c "^bash -c.*$tmp") $(ls .team/journal/tested/$(git -C "$ORIGIN" rev-parse b412)* 2>/dev/null | wc -l | tr -d ' ')" "1 0 0 0"
run; ok "$T0 and they are next, on the real base"       "$(got 412) $(got 413) $(git -C "$ORIGIN" show trunk:src/b1.txt 2>/dev/null)" "MERGED gate:green MERGED gate:green "
close 411; config; known

pr 415 src/c1.txt x; pr 416 src/c2.txt BUG; pr 417 src/c3.txt x; run
ok "$T0 the second fails its tests: refused, the base is not tried again" "$(got 415) $(got 416 | cut -d, -f1) $(rounds 416 | cut -d' ' -f1) $(awk -F'\t' '$2 == 416 {print $7}' $H | grep -c base)" "MERGED gate:green OPEN gate:changes-required red 0"
ok "$T0 the third was on top of it: again"             "$(got 417) $(rounds 417)" "OPEN gate:requested "; close 416; run
}
solo() {
riding; config
known; pr 421 src/d1.txt x '.labels += ["human-required"]'; pr 422 src/d2.txt x; run
ok "$T0 one that a person merges: nothing is tested on top of it" "$(on) $(got 421) $(got 422)" "0 OPEN gate:green,human-required OPEN gate:requested"; run
known; pr 423 src/auth/a.txt x; pr 424 src/d4.txt x; run; ok "$T0 a sensitive one: the same" "$(on)" 0; run
known; pr 425 .team/note.md x; pr 426 src/d6.txt x; run; ok "$T0 a change to the gate: the same" "$(on)" 0; run
known; pr 427 src/d7.txt x; pr 428 .team/note2.md x; run; ok "$T0 and it is not tested on top of another" "$(got 427) $(got 428) $(rounds 428)" "MERGED gate:green OPEN gate:requested "; run
known; pr 429 src/d9.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; pr 430 src/d10.txt x; run; ok "$T0 one whose CI runs: the same" "$(on)" 0; close 429; run
known; put '.squash_only = true'; pr 431 src/d11.txt x; pr 432 src/d12.txt x; run; ok "$T0 where GitHub makes the merge: one at a time" "$(on) $(got 431)" "0 MERGED gate:green"; put 'del(.squash_only)'; run
config 'AUTOTEAM_VALIDATE_LIGHT_CMD="true"'; known; pr 433 src/d13.txt x; pr 434 docs/d14.md x; run; ok "$T0 other checks than the usual ones: alone" "$(got 433) $(got 434) $(rounds 434)" "MERGED gate:green OPEN gate:requested "; run; config
}
broken() {
riding; config
known; pr 441 src/e1.txt x; pr 442 src/e2.txt x; git fetch -q; git checkout -q -B other origin/trunk; mkdir -p src; echo y > src/theirs.txt; git add -f src/theirs.txt; git commit -qm theirs; git push -q -f origin other; git checkout -q trunk
put ".at_push_after = 1 | .at_push2 = \"git -C $ORIGIN update-ref refs/heads/trunk refs/heads/other\""; run
ok "$T0 somebody pushes before the first lands: neither lands" "$(got 441) $(got 442) $(git -C "$ORIGIN" log -1 --format=%s trunk) $(rounds 442)" "OPEN gate:requested OPEN gate:requested theirs "
known; run; ok "$T0 both on what they pushed"             "$(got 441) $(got 442)" "MERGED gate:green MERGED gate:green"

known; echo '! grep -rq SLOW src || sleep 9' > "$tmp/during"; config 'AUTOTEAM_GATE_TIMEOUT=2' "AUTOTEAM_VALIDATE_CMD='. $tmp/during'"; pr 451 src/f1.txt x; pr 452 src/f2.txt SLOW; run
ok "$T0 the second did not finish: no failed try, and the next goes alone" "$(got 451) $(got 452) $(rounds 452) $(cat .team/journal/train)" "MERGED gate:green OPEN gate:requested  0"; close 452; config
pr 453 src/f3.txt x; pr 454 src/f4.txt x; known 50 0; run; ok "$T0 alone it is" "$(on) $(got 453) $(got 454)" "0 MERGED gate:green OPEN gate:requested"; run
run; ok "$T0 and two again after one that could"          "$(cat .team/journal/train)" 1
pr 457 src/f9.txt SMELL; drain; close 457; known 99999999; pr 455 src/f5.txt x; pr 456 src/f6.txt x; run; ok "$T0 no memory for two: one"  "$(on)" 0; run
rm $H; pr 459 src/f7.txt x; pr 458 src/f8.txt x; run; ok "$T0 nobody knows what a run costs: one" "$(on)" 0; run

known; pr 461 src/g1.txt x; pr 462 src/g2.txt STOP; echo "! grep -rq STOP src || echo stop > $tmp/repo/.team/PAUSE; sleep 3" > "$tmp/during"; config "AUTOTEAM_VALIDATE_CMD='. $tmp/during'"; run
ok "$T0 the kill-switch during the tests: nothing lands" "$(got 461 | cut -d' ' -f1) $(got 462)" "OPEN OPEN gate:requested"; rm -f .team/PAUSE
ok "$T0 the times say what was thrown away"            "$(bash .team/gate_runner.sh --times | grep -c -e '^judged on top of one that did not land: [0-9]' -e '^side by side: up to')" 2; config; known; edit 461 '.labels = ["gate:requested"]'; run; run
ok "$T0 and then they do"                              "$(got 461) $(got 462)" "MERGED gate:green MERGED gate:green"

# What a machine that stopped leaves behind: both are "running", and the second hung on the first.
known 99999999; for n in 471 472; do pr $n src/h$n.txt x '.labels = ["gate:running"]'; done; sha="$(git -C "$ORIGIN" rev-parse b472)"; R=.team/journal/riding/472
mkdir -p $R; printf '%s\n' $sha .team/journal/gates/472-1.log 1 1 > $R/took; echo earlier > $R/$sha; for f in $sha $sha.holdout; do echo "on the other" > .team/journal/tested/$f; done
echo stop > "$tmp/during"; put '.no_label = ["gate:requested"]'; run
ok "$T0 the machine stops: only the first has used a try" "$(rounds 471) / $(rounds 472)" "unavailable / "
ok "$T0 what the second had proved is there again, and no more" "$(cat .team/journal/tested/$sha) $(ls .team/journal/tested/$sha.holdout 2>/dev/null | wc -l | tr -d ' ') $(ls .team/journal/riding)" "earlier 0 472"
put '.no_label = []'; run; run; ok "$T0 and it goes on"    "$(got 472) $(ls .team/journal/riding | wc -l | tr -d ' ')" "MERGED gate:green 0"
}
race() {   # when GitHub makes the merge
T0='race:'; jq '.squash_only = true' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
moves() {  # file content: someone else's commit, ready to land during the next merge
	git fetch -q; git checkout -q -B other origin/trunk; mkdir -p src; echo "$2" > "$1"; git add -f "$1"; git commit -qm other; git push -q -f origin other; git checkout -q trunk
	jq '.race = "other"' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"
}
has_mark() { [ -e .team/journal/unproven ] && echo unproven || echo proven; }
pr 80 src/r1.txt x; moves src/o1.txt fine; run
ok "$T0 merged on a base that moved: not deployed"    "$(got 80) $(has_mark) $(lines "$tmp/deploys")" "MERGED gate:green unproven 0"
ok "$T0 no other path deploys it either"              "$(bash .team/deploy.sh > "$tmp/out" 2>&1; echo $?) $(grep -c 'DEPLOY HELD' "$tmp/out")" "1 1"
bash .team/gate_runner.sh --status > "$tmp/out"; ok "$T0 the status says so" "$(grep -c 'unproven since #80' "$tmp/out")" 1
run; ok "$T0 the base is tested, then deployed"       "$(has_mark) $(lines "$tmp/deploys") $(awk -F'\t' '$7 == "proof" {print $9}' .team/journal/stages.tsv)" "proven 1 0"
ok "$T0 exactly what was tested"                      "$(git rev-parse HEAD)" "$(git -C "$ORIGIN" rev-parse trunk)"

pr 81 src/r2.txt x; moves src/o2.txt BUG; run; run
ok "$T0 the result is broken: said on the pull request, not deployed" "$(has_mark) $(lines "$tmp/deploys") $(said 81 'fails its checks since')" "unproven 1 1"
run; ok "$T0 not again at once"                       "$(grep -c 'testing it' "$tmp/out")" 0
later() { sed -i -E "s/[0-9]+\$/1/" .team/journal/unproven.tried; }
later; run; ok "$T0 later, in case it was the setup, and said once" "$(grep -c 'testing it' "$tmp/out") $(said 81 'fails its checks since')" "1 1"
git fetch -q; git checkout -q -B b82 origin/trunk; git rm -q src/o2.txt; git commit -qm repair; git push -q origin b82; git checkout -q trunk; git -C "$ORIGIN" symbolic-ref refs/pull/82/head refs/heads/b82
git push -q origin b82:trunk; run
ok "$T0 repaired: tested again and deployed"          "$(has_mark) $(lines "$tmp/deploys")" "proven 2"

config "AUTOTEAM_VALIDATE_CMD='. $tmp/during'"; pr 83 src/r3.txt x; echo true > "$tmp/during"; moves src/o3.txt fine; run --once 83
ok "$T0 --once finishes the job"                      "$(got 83) $(has_mark) $(lines "$tmp/deploys")" "MERGED gate:green proven 3"
proven="$(git -C "$ORIGIN" rev-parse trunk)"; moves src/o4.txt untested; echo "git -C $ORIGIN update-ref refs/heads/trunk refs/heads/other" > "$tmp/during"; echo 83 > .team/journal/unproven; git reset -q --hard HEAD~1; run
ok "$T0 a push during the test is not deployed with it" "$(git rev-parse HEAD) $(has_mark)" "$proven proven"
echo "echo stop > $tmp/repo/.team/PAUSE" > "$tmp/during"; echo 83 > .team/journal/unproven; run
ok "$T0 paused during the test: not deployed"         "$(git rev-parse HEAD) $(has_mark)" "$proven unproven"
rm .team/PAUSE; echo false > "$tmp/during"; pr 84 src/r4.txt x '.labels = []'; echo 84 > .team/journal/unproven; run
ok "$T0 a pull request that never merged is not accused" "$(has_mark) $(said 84 'fails')" "unproven 0"
jq 'del(.race)' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; rm .team/journal/unproven*; git pull -q --ff-only origin trunk; close 84

config 'AUTOTEAM_GATE_TIMEOUT=1' 'AUTOTEAM_VALIDATE_CMD="sleep 5"'; echo 80 > .team/journal/unproven; run
ok "$T0 no answer in time is not a pass, and blames nobody" "$(has_mark) $(cut -d' ' -f2 .team/journal/unproven.tried) $(said 80 'fails its checks since')" "unproven unavailable 0"
run; ok "$T0 it does not try again at once"           "$(grep -c 'testing it' "$tmp/out")" 0
later; run; ok "$T0 but later it does" "$(grep -c 'testing it' "$tmp/out")" 1
ok "$T0 and its worktree is gone"                     "$(git worktree list | wc -l | tr -d ' ')" 1
}
night() {
T0='night:'
# The night's test is slow and stricter: no file may say LEAK. $tmp/night-says replaces its answer.
nc="AUTOTEAM_NIGHTLY_CMD='echo x >> $tmp/nights; [ ! -e $tmp/night-says ] || exit \$(cat $tmp/night-says); ! grep -rq LEAK src 2>/dev/null'"
today="AUTOTEAM_NIGHT_AT=00:00"; J=.team/journal
runs() { lines "$tmp/nights"; }; result() { tail -1 $J/nights.tsv | cut -f3; }; held() { [ -e $J/night-red ] && echo held || echo free; }
back() { awk -F'\t' -v s="$1" 'BEGIN {OFS = FS} {$1 -= s; print}' $J/nights.tsv > "$tmp/n" && cat "$tmp/n" > $J/nights.tsv; }
issue() { jq -r '.issues["900"].state // "none"' "$GH_STATE"; }
push() { git fetch -q; git checkout -q -B p origin/trunk; mkdir -p src; echo "$2" > "$1"; git add -f src; git commit -qm "$3"; git push -q origin p:trunk; git checkout -q trunk; }

config; run; ok "$T0 off unless a command is given"  "$(held) $(ls $J | grep -c nights)" "free 0"
config "$nc" "$today"; run
ok "$T0 the first one runs at once, and passes"      "$(result) $(runs) $(held)" "green 1 free"
ok "$T0 on the exact commit of the base, then cleans up" "$(tail -1 $J/nights.tsv | cut -f2) $(git worktree list | wc -l | tr -d ' ')" "$(git -C "$ORIGIN" rev-parse trunk) 1"
run; ok "$T0 once a night"                           "$(runs)" 1
back 90000; run; ok "$T0 and again the next one"     "$(result) $(runs)" "green 2"

echo '[{"part": "the app", "file": "app.txt", "find": "two", "replace": "BUG"}, {"part": "the app", "file": "app.txt", "find": "three", "replace": "3"}, {"part": "old", "file": "app.txt", "find": "four", "replace": "4"}]' > .team/breaks.json
back 90000; run; ok "$T0 nothing is broken on purpose where nothing merges alone by proof" "$(ls $J | grep -c controls)" 0
config "$nc" "$today" 'AUTOTEAM_MERGE_PATHS="app.txt src/*"'; ctl() { tail -1 $J/controls.tsv | cut -f3-5 | tr '\t' ' '; }
back 90000; run; ok "$T0 a break put on purpose is stopped" "$(ctl) $(ls $J | grep -c blind) $(git worktree list | wc -l | tr -d ' ')" "the app app.txt noticed 0 1"
back 90000; run; ok "$T0 the next one goes through"  "$(ctl) $(cut -f1,2 $J/blind)" "the app app.txt missed the app	app.txt"
pr 90 src/n0.txt x; run; ok "$T0 then a person merges" "$(got 90) $(grep -c 'went through the checks' "$tmp/out")" "OPEN gate:green,human-required 1"; close 90
bash .team/gate_runner.sh --status > "$tmp/out"; ok "$T0 and the status says it" "$(grep -c 'let a break through in the app app.txt' "$tmp/out")" 1
back 90000; run; ok "$T0 the same one is tried until it is stopped" "$(ctl) $(ls $J | grep -c blind)" "the app app.txt missed 1"
jq 'reverse' .team/breaks.json > "$tmp/b" && cat "$tmp/b" > .team/breaks.json; paths='AUTOTEAM_MERGE_PATHS="app.txt src/*"'
config "$nc" "$today" "$paths" 'AUTOTEAM_PREPARE_CMD="grep -q three app.txt"'; back 90000; run
ok "$T0 an install that fails says nothing of the tests" "$(ctl | cut -d' ' -f1-4) $(ls $J | grep -c blind)" "the app app.txt unknown 1"
config "$nc" "$today" "$paths" 'AUTOTEAM_VALIDATE_CMD="bash scripts/check.sh && grep -q three app.txt"'; back 90000; run
ok "$T0 the same one again, whatever the list says now, and stopped: merges go on" "$(ctl) $(ls $J | grep -c blind)" "the app app.txt noticed 0"
ok "$T0 a part whose breaks no longer fit is named, another one is tried" "$(cat $J/bare)" old
mkdir -p src; printf 'four was here\nx = a + b\nif two == three:\n' > src/old.txt; git add -f src/old.txt; git commit -qm old; git push -q origin trunk
jq '.[0].file = "src/old.txt" | .[0].find = "gone"' .team/breaks.json > "$tmp/b" && cat "$tmp/b" > .team/breaks.json
config "$nc" "$today" "$paths" 'AUTOTEAM_VALIDATE_CMD="bash scripts/check.sh && grep -q three app.txt && ! grep -q != src/old.txt"'; back 90000; run
ok "$T0 the code outgrew its breaks: a new one, which the checks stop" "$(cat $J/bare) $(jq -r '.part + ": " + .replace' $J/breaks-renewed)" " old: if two != three:"
printf "x\nx\n" > $J/controls.tsv; back 90000; run; ok "$T0 and it takes its turn" "$(cut -f3-5 $J/controls.tsv | tail -3 | grep -c 'old.src/old.txt.noticed') $(wc -l < $J/breaks-renewed | tr -d ' ')" "1 1"; rm $J/breaks-renewed
jq '[.[0]]' .team/breaks.json > "$tmp/b" && cat "$tmp/b" > .team/breaks.json; config "$nc" "$today" "$paths"
back 90000; run; ok "$T0 a line that is not there any more is said" "$(ctl) $(grep -c 'that line has changed' "$tmp/out")" "old src/old.txt gone 1"
rm .team/breaks.json $J/controls.tsv; git rm -q --cached .team/breaks.json; config "$nc" "$today"
push src/leak.txt LEAK "a leak for @someone"; back 90000; echo 1 > "$tmp/night-says"; run
ok "$T0 red once: merges stop, nobody is called yet" "$(result) $(held) $(issue)" "red held none"
rm "$tmp/night-says"; git -C "$ORIGIN" rev-parse trunk > "$tmp/bad"; git fetch -q; git checkout -q -B p origin/trunk; git revert --no-edit HEAD >/dev/null; git push -q origin p:trunk; git checkout -q trunk; run
ok "$T0 it passes the second time: free, no issue"   "$(result) $(held) $(issue)" "green free none"

push src/leak.txt LEAK "a leak for @someone"; push src/other.txt fine "another change"; back 90000; : > "$tmp/deploys"; run; run
ok "$T0 red twice: one issue, for the loop, urgent"  "$(result) $(held) $(issue) $(jq -r '.issues["900"].labels | join(",")' "$GH_STATE")" "red held OPEN team-auto,P0"
ok "$T0 it lists what was merged since the last good night, and names nobody" "$(jq -r '.issues["900"].body' "$GH_STATE" | grep -c -e '^- .* a leak for' -e '^- .* another change') $(jq -r '.issues["900"].body' "$GH_STATE" | grep -c '@someone')" "2 0"
ok "$T0 the log of every run before it is kept"      "$(ls $J/gates/night-*.log | wc -l | tr -d ' ')" "$(( $(runs) - 1 ))"
n="$(runs)"; run; ok "$T0 the same commit is not run a third time" "$(runs)" "$n"
pr 91 src/n1.txt x; run
ok "$T0 another change waits, untested"              "$(got 91) $(ls $J/gates | grep -c '^91-')" "OPEN gate:requested 0"
run --once 91; ok "$T0 even judged by hand and green, it does not merge" "$(got 91) $(grep -c 'last night run failed' "$tmp/out")" "OPEN gate:green 1"
ok "$T0 nothing is deployed"                         "$(bash .team/deploy.sh > "$tmp/out" 2>&1; echo $?) $(grep -c 'DEPLOY HELD' "$tmp/out") $(lines "$tmp/deploys")" "1 1 0"
bash .team/gate_runner.sh --status > "$tmp/out"; ok "$T0 the status says so" "$(grep -c 'issue #900' "$tmp/out")" 1

echo true > "$tmp/fixer"
pr 92 src/n2.txt "not a repair" '.closingIssuesReferences = [{number: 900}]'; run
ok "$T0 saying it repairs is not enough"             "$(got 92) $(said 92 'still fails with it') $(held)" "OPEN gate:changes-required,human-required 1 held"
close 92
pr 93 src/n3.txt x '.closingIssuesReferences = [{number: 900}]'; git checkout -q b93; echo clean > src/leak.txt; git commit -qam repair; git push -q origin b93; git checkout -q trunk; run
ok "$T0 the real repair is reviewed, tested, merged. Still held" "$(got 93) $(held) $(lines "$tmp/deploys")" "MERGED gate:green held 0"
run
ok "$T0 the merged result passes: free, deployed"    "$(result) $(held) $(lines "$tmp/deploys")" "green free 2"
ok "$T0 and the one that waited is merged"           "$(run; got 91)" "MERGED gate:green"

push src/leak.txt LEAK again; back 90000; run; run; jq '.issues["901"].state = "CLOSED"' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; run
ok "$T0 closed while it still fails: opened again"   "$(jq -r '.issues["901"].state' "$GH_STATE") $(held)" "OPEN held"
push src/leak.txt fine "repaired by hand"; run
ok "$T0 repaired by a person: free, the issue is closed" "$(held) $(jq -r '.issues["901"].state' "$GH_STATE")" "free CLOSED"

back 90000; echo 137 > "$tmp/night-says"; run
ok "$T0 stopped halfway: not a pass, not a failure"  "$(result) $(held)" "unavailable free"
n="$(runs)"; run; ok "$T0 not again at once"         "$(runs)" "$n"
rm "$tmp/night-says"; back 8000; run; ok "$T0 two hours later it is" "$(result) $(runs)" "green $((n + 1))"
printf '%s\tabc\trunning\t0\n' "$(( $(date +%s) - 8000 ))" >> $J/nights.tsv; run
ok "$T0 the machine stopped during a night: it is run again" "$(result) $(runs)" "green $((n + 2))"
config "$nc" "$today" 'AUTOTEAM_NIGHT_TIMEOUT=1' 'AUTOTEAM_NIGHTLY_CMD="sleep 5"'; back 90000; run
ok "$T0 no answer in time is not a pass"             "$(result) $(held)" "unavailable free"
config "$nc" "$today"; back 90000; run; back 90000; echo 1 > "$tmp/night-says"; run; rm "$tmp/night-says"; run; back 90000; echo 1 > "$tmp/night-says"; run
ok "$T0 yesterday's failure is not counted today"    "$(result) $(grep -c 'night run of.*red' "$tmp/out") $(jq -r '.next' "$GH_STATE")" "red 1 902"
rm "$tmp/night-says"; run
config "AUTOTEAM_NIGHTLY_CMD='sleep 20'" "$today"; back 90000
setsid bash .team/gate_runner.sh > "$tmp/out" 2>&1 & w=$!
for _ in $(seq 50); do [ "$(result)" = running ] && break; sleep .1; done; pkill -9 -s "$w"; wait "$w" 2>/dev/null   # everything it started, itself first
config "$nc" "$today"; pr 94 src/n4.txt x; run
ok "$T0 killed in the middle: nothing merges on its silence" "$(result) $(held) $(got 94)" "running held OPEN gate:requested"
back 8000; run; ok "$T0 it runs again, then merges"  "$(result) $(held) $(got 94)" "green free MERGED gate:green"
git fetch -q; git checkout -q -B late origin/trunk; echo LEAK > src/late.txt; git add -f src/late.txt; git commit -qm late; git push -q -f origin late; git checkout -q trunk
config "AUTOTEAM_NIGHTLY_CMD='git -C $ORIGIN update-ref refs/heads/trunk refs/heads/late'" "$today"; git fetch -q; git checkout -q -B late origin/trunk; echo LEAK > src/late.txt; git add -f src/late.txt; git commit -qm late; git push -q -f origin late; git checkout -q trunk
back 90000; : > "$tmp/deploys"; run
ok "$T0 the base moved while it ran: still held, not deployed" "$(result) $(held) $(lines "$tmp/deploys")" "green held 0"
git pull -q --ff-only origin trunk; git rm -qf src/late.txt; config "$nc" "$today"; run
config "$nc" "$today"; push src/leak.txt LEAK again; back 90000; jq '.no_issues = true' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; run; run
ok "$T0 GitHub refuses the issue: still held"        "$(held)" held
jq 'del(.no_issues)' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; run
ok "$T0 and the issue is opened at the next pass"    "$(jq -r '.issues["902"].state' "$GH_STATE")" OPEN
cut -d' ' -f1 $J/night-red > "$tmp/n"; cat "$tmp/n" > $J/night-red; run
ok "$T0 opened, but its number was lost: found again, not opened twice" "$(cut -d' ' -f2 $J/night-red) $(jq -r .next "$GH_STATE")" "902 903"
git pull -q --ff-only origin trunk; config; run; ok "$T0 turned off: the hold goes with it" "$(held)" free
}
lore_kit() {
T0='knowledge:'; K=.team/journal/knowledge
cat > "$tmp/bin/teller" <<'S'
#!/usr/bin/env bash
echo x >> "$T/tells"; cat > "$T/told-it"; echo "$1" > "$T/asked-it"; pwd > "$T/where"; ls > "$T/there"
case "$1" in *"Changes have just been merged"*) cat "$T/say" ;; *) cat "$T/say-page" ;; esac; exit "$(cat "$T/tell-rc" 2>/dev/null || echo 0)"
S
chmod +x "$tmp/bin/teller"; echo DONE > "$tmp/say"; echo DONE > "$tmp/say-page"
told() { lines "$tmp/tells"; rm -f "$tmp/tells"; }
found() { jq -r '[.[] | .state] | group_by(.) | map("\(.[0]) \(length)") | join(", ")' $K/found.json 2>/dev/null; }
lands() {  # file, text, message: on the base, by anybody
	git fetch -q; git checkout -q -B l origin/trunk; mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; git add -f "$1"; git commit -qm "$3"; git push -q origin l:trunk; git checkout -q trunk; git merge -q --ff-only l; }
page() { lands "knowledge/$1.md" "$(printf -- '---\ntype: Reference\ntitle: %s\ndescription: d\n---\n\n%s' "$1" "$2")" "page $1"; }
know() { : > "$tmp/all"; for _ in 1 2 3; do bash .team/gate_runner.sh > "$tmp/out" 2>&1; cat "$tmp/out" >> "$tmp/all"; grep -q 'read' "$tmp/out" || break; done; cp "$tmp/all" "$tmp/out"; }
}
lore() {
lore_kit
config "AUTOTEAM_VALIDATOR_CMD=\"$tmp/bin/teller\""
lands src/pay.py 'LIMIT_DAYS = 30' pay; know; ok "$T0 a repo without it asks nothing" "$(told) $(ls -d $K 2>/dev/null)" "0 "
page days 'You can refund for 30 days (`LIMIT_DAYS`).

Nothing else.'; page other 'See `other_name`.'; lands scripts/knowledge/kb.py "$(cat "$KIT/core/knowledge/scripts/kb.py")" tool
echo '{"page": "knowledge/other.md", "sentence": "See `other_name`.", "gone": "other_name", "now": "It is gone."}
DONE' > "$tmp/say-page"; know
ok "$T0 the first day starts from here, and the pages are read" "$(told) $(jq .merges $K/changes.json) $(jq '.pages | length' $K/pages.json) $(found)" "2 null 2 open 1"
ok "$T0 in a copy of the product, not in the repo"    "$(grep -c "$tmp/repo" "$tmp/where") $(grep -c '^src$' "$tmp/there")" "0 1"
know; ok "$T0 nothing new: nothing is asked"          "$(told)" 0
yes='{"page": "knowledge/days.md", "sentence": "You can refund for 30 days (`LIMIT_DAYS`).", "line": "LIMIT_DAYS = 60", "now": "60 days."}'
{ echo "$yes"; echo DONE; } > "$tmp/say"; lands src/pay.py 'LIMIT_DAYS = 60' sixty; lands src/x.py 'a = 1' x; know
ok "$T0 two merges, one question"                     "$(told) $(jq -c '[.merges, .asked]' $K/changes.json) $(found)" "1 [2,1] open 2"
ok "$T0 with the paragraph and the change, not the page" "$(grep -c 'refund for 30' "$tmp/told-it") $(grep -c 'LIMIT_DAYS = 60' "$tmp/told-it") $(grep -c 'Nothing else' "$tmp/told-it")" "1 1 0"
python3 .team/knowledge.py report > "$tmp/out"; id="$(jq -r '.[] | select(.by == "change") | .id' $K/found.json)"
ok "$T0 to read"                                      "$(grep -c "^$id  knowledge/days.md" "$tmp/out") $(grep -c '^2 to correct, 0 corrected' "$tmp/out")" "1 1"
lands src/y.py 'a = 1' nothing; know; ok "$T0 a change that nobody writes about costs nothing" "$(told) $(jq .merges $K/changes.json)" "0 3"
limit() { jq ".count = $1" $K/pages.json > "$tmp/s" && cp "$tmp/s" $K/pages.json; }; limit 99   # no page today
bad() { echo "$2" > "$tmp/say"; lands src/pay.py "LIMIT_DAYS = 9$1  # $1" "$1"; know; ok "$T0 $3" "$(told) $(found)" "1 open 2"; }
bad 1 '{"page": "knowledge/days.md", "sentence": "You can refund for ever.", "line": "LIMIT_DAYS = 91  # 1", "now": "No."}
DONE' "a sentence that no page says does not count"
bad 2 '{"page": "knowledge/days.md", "sentence": "You can refund for 30 days (`LIMIT_DAYS`).", "line": "LIMIT_DAYS = 5", "now": "5."}
DONE' "nor a line that nobody changed"
bad 3 '{"page": "/etc/passwd", "sentence": "root", "line": "LIMIT_DAYS = 93  # 3", "now": "5."}
{"page": 7}
{not json
DONE' "nor what is not an answer"
bad 4 "$yes
DONE" "nor the same sentence again"
echo half > "$tmp/say"; lands src/pay.py 'LIMIT_DAYS = 70' seventy; before="$(jq -r .seen $K/changes.json)"; know
ok "$T0 no whole answer: asked again"                 "$(told) $([ "$before" = "$(jq -r .seen $K/changes.json)" ]; echo $?)" "1 0"
know; know; ok "$T0 three times, then left out, and counted" "$(told) $(jq .unread $K/changes.json)" "2 1"; know; ok "$T0 and it goes on" "$(told)" 0
echo "You've hit your usage limit. Try again in 3 hours." > "$tmp/say"; echo 1 > "$tmp/tell-rc"; lands src/pay.py 'LIMIT_DAYS = 71' limit; know; know
ok "$T0 its plan is used up: no failed try, and everybody waits" "$(told) $(jq -c .tries $K/changes.json) $([ "$(cat .team/journal/reviewer-until)" -gt "$(date +%s)" ]; echo $?)" "1 {} 0"
rm .team/journal/reviewer-until "$tmp/tell-rc"; echo DONE > "$tmp/say"; know; told > /dev/null
( flock 6; lands src/pay.py 'LIMIT_DAYS = 72' busy; pr 480 src/k1.txt x; config; know; ok "$T0 while it asks, the gate goes on" "$(told) $(got 480)" "0 MERGED gate:green"; exit "$failed" ) 6> .team/.knowledge.lock || failed=1
config "AUTOTEAM_VALIDATOR_CMD=\"$tmp/bin/teller\""; know; told > /dev/null
ok "$T0 its proof has changed since: still on the list" "$(found) $(jq -c '[.[] | .doubt // false]' $K/found.json)" "open 2 [false,true]"
echo DONE > "$tmp/say-page"; limit 0; lands src/pay.py 'LIMIT_DAYS = 30' back; know; told > /dev/null; ok "$T0 the change is undone: the page is read again, off the list" "$(found) $(grep -c 'refund for 30' "$tmp/told-it")" "open 1, withdrawn 1 1"; limit 99
{ echo "$yes"; echo DONE; } > "$tmp/say"; lands src/pay.py 'LIMIT_DAYS = 60' again; know; told > /dev/null; ok "$T0 and made again: back on it" "$(found)" "open 2"
page days 'You can refund for 72 days (`LIMIT_DAYS`).'; know; ok "$T0 the page is corrected: off the list" "$(found) $(jq -c '[.open, .corrected]' $K/morning.json)" "corrected 1, open 1 [1,1]"; echo DONE > "$tmp/say"; lands src/pay.py 'LIMIT_DAYS = 72' right; know; told > /dev/null
python3 .team/knowledge.py dismiss "$(jq -r '.[] | select(.state == "open") | .id' $K/found.json)"; ok "$T0 or you say that it is not wrong" "$(found) $(python3 .team/knowledge.py dismiss nope 2>/dev/null; echo $?)" "corrected 1, dismissed 1 2"
lands src/late.py 'old_name = 1' late; know; told > /dev/null
echo '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "line": "LIMIT_DAYS = 80", "now": "80."}
DONE' > "$tmp/say"; for n in 80 1 2 3 4 5 6 7 8 9 72; do lands src/pay.py "LIMIT_DAYS = $n" "$n"; done; bash .team/gate_runner.sh > "$tmp/out" 2>&1; told > /dev/null
ok "$T0 eleven merges: ten, then the last"            "$(git rev-list --count "$(jq -r .seen $K/changes.json)..origin/trunk")" 1; echo DONE > "$tmp/say"; limit 99; know; told > /dev/null
# A page that comes back: proof that does not hold.
again() { jq '.pages = {} | .count = 0' $K/pages.json > "$tmp/s"; cp "$tmp/s" $K/pages.json; echo "$1" > "$tmp/say-page"; know; told > /dev/null; ok "$T0 $2" "$(found)" "corrected 1, dismissed 1${3:-}"; }
again '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "gone": "LIMIT_DAYS", "now": "Gone."}
DONE' "said to be gone, and it is there: does not count"
again '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "file": "src/pay.py", "line": "LIMIT_DAYS = 1", "now": "1."}
DONE' "nor a line that the file does not hold"
again '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "file": "src/pay.py", "line": "LIMIT_DAYS = 7", "now": "7."}
DONE' "nor half of one"
again '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "file": "src/../knowledge/days.md", "line": "type: Reference", "now": "1."}
DONE' "nor a page as proof against itself"
again '{"page": "knowledge/days.md", "sentence": "You can refund for 72 days (`LIMIT_DAYS`).", "file": "src/pay.py", "line": "LIMIT_DAYS = 72", "now": "1."}
DONE' "one that holds does" ", open 1"
touch .team/PAUSE; lands src/pay.py 'LIMIT_DAYS = 73' paused; know; ok "$T0 paused: nothing is asked" "$(told)" 0; rm .team/PAUSE
git fetch -q; git checkout -q -B l origin/trunk~1; git commit -q --allow-empty -m rewritten; git push -q -f origin l:trunk; git checkout -q trunk; know; ok "$T0 a history that was rewritten: from here on" "$(jq -r .seen $K/changes.json)" "$(git -C "$ORIGIN" rev-parse trunk)"
ok "$T0 no file of ours is left behind"               "$(git status --porcelain | grep -c knowledge)" 0
}
mend() {  # a false sentence is checked again, then corrected
lore_kit; T0='corrections:'
state() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }
fate() { jq -r --arg p "knowledge/$1.md" '[.[] | select(.page == $p) | .state + (if .fate then " " + .fate else "" end) + (if .pr then " #\(.pr)" else "" end) + (if .issue then " #\(.issue)" else "" end)] | join(", ")' $K/found.json; }
tomorrow() { jq 'del(.day)' $K/corrections.json > "$tmp/s" && cp "$tmp/s" $K/corrections.json; }
body() { git fetch -q; git show "origin/trunk:knowledge/$1.md" | sed -n '/^---$/,/^---$/!p' | grep . | paste -sd'|' -; }
id() { printf 'knowledge/%s.md\n%s' "$1" "$2" | sha256sum | cut -c1-8; }
second() { { printf "%s\n" "$@"; echo DONE; } > "$tmp/page"; }   # what the second reader says
false_() { { printf "%s\n" "$@"; echo DONE; } > "$tmp/say-page"; }
step() { rm -f "$tmp/pages" "$tmp/reviews"; bash .team/gate_runner.sh --step > "$tmp/out" 2>&1; }
steps() { for _ in $(seq "$1"); do step; done; }
says() { printf '{"page": "knowledge/%s.md", "sentence": "%s", "file": "src/pay.py", "line": "%s", "now": "%s"}' "$1" "$2" "$3" "$4"; }
# One reviewer for both: it finds what is false, and it judges the pull requests.
cat > "$tmp/bin/both" <<'S'
#!/usr/bin/env bash
case "$1" in *"corrections of its written knowledge"*) cat > "$T/told-new"; echo x >> "$T/confirms"; [ -e "$T/no" ] && jq -c --rawfile w "$T/no" '{id, answer: "no", why: $w}' "$T/told-new" || jq -c '{id, answer: "yes"}' "$T/told-new"; echo DONE ;; *"Changes have just been merged"*|*"one page of its written knowledge"*) exec "$T/bin/teller" "$@" ;; *) printf '%s' "$1" > "$T/judged"; exec "$T/bin/reviewer" "$@" ;; esac
S
chmod +x "$tmp/bin/both"; both="AUTOTEAM_VALIDATOR_CMD=\"$tmp/bin/both\""; config "$both" 'AUTOTEAM_MERGE_PATHS="app.txt"'
for f in kb.py kb_gate.sh; do lands scripts/knowledge/$f "$(cat "$KIT/core/knowledge/scripts/$f")" "$f"; done
git fetch -q; git checkout -q -B i origin/trunk; mkdir -p knowledge; echo "# Index" > knowledge/index.md; git add -f knowledge; git commit -qm bundle; git push -q origin i:trunk; git checkout -q trunk; git merge -q --ff-only i
new() { lands "knowledge/$1.md" "$(printf -- '---\ntype: Reference\ntitle: %s\ndescription: d\ncode_paths:\n- src/pay.py\ntimestamp: "2026-01-01T00:00:00+00:00"\n---\n\n# %s\n\n%s' "$1" "$1" "$2")" "page $1"; git checkout -q -B i origin/trunk; python3 -B scripts/knowledge/kb.py reindex > /dev/null; git add -f knowledge; git commit -qm index; git push -q origin i:trunk; git checkout -q trunk; git merge -q --ff-only i; }
lands src/pay.py "$(printf 'LIMIT_DAYS = 60\nASK_FIRST = False\nhidden_name = 3')" pay
old='You can refund for 30 days (`LIMIT_DAYS`).'
new days "$old
Then it is over.

Nothing else."
false_ "$(says days "$old" 'LIMIT_DAYS = 60' '60 days.')"; echo half > "$tmp/page"; step
ok "$T0 found, and nothing is changed yet"            "$(fate days) $(body days | grep -c '30 days')" "open 1"
i="$(id days "$old")"
ok "$T0 the second reader gets the sentence, what is around it, and the code" "$(grep -c "\"$i\".*Then it is over.*LIMIT_DAYS = 60\|\"$i\".*LIMIT_DAYS = 60.*Then it is over" "$tmp/asked") $(lines "$tmp/pages")" "1 1"
ok "$T0 no whole answer: nothing is decided"          "$(fate days)" "open"
fix="{\"id\": \"$i\", \"answer\": \"correct\", \"new\": \"You can refund for 60 days (\`LIMIT_DAYS\`).\", \"proof\": [{\"file\": \"src/pay.py\", \"line\": \"LIMIT_DAYS = 60\"}]}"
second "$fix"; step; ok "$T0 it agrees, and writes the sentence" "$(fate days)" "open fact"
echo 'It is 60 only on Mondays.' > "$tmp/no"; step; ok "$T0 the reviewer finds it false: back, with the reason" "$(grep -c 'only on Mondays. -- your text was' "$tmp/asked") $(fate days)" "1 open fact"
step; ok "$T0 twice: a person"                        "$(fate days)" "open hand"; rm "$tmp/no"
jq 'map(del(.fate, .new, .proof, .refused))' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json; step; ok "$T0 it is shown the page around it" "$(rm -f "$tmp/told-new"; state '.no_prs = true'; step; grep -c 'Then it is over' "$tmp/told-new")" 1
ok "$T0 GitHub refuses: later" "$(fate days)" "open fact"; state '.no_prs = false'
step; ok "$T0 one pull request, for the gate"         "$(fate days) $(got 700)" "open fact #700 OPEN gate:requested"
ok "$T0 that changes this sentence and nothing else"  "$(git fetch -q; git diff origin/trunk "origin/$(jq -r '.prs["700"].headRefName' "$GH_STATE")" -- knowledge/days.md | grep -c '^[-+][^-+]')" 2
ok "$T0 and shows both, and the code"                 "$(jq -r '.prs["700"].body' "$GH_STATE" | grep -c '^\*\*Before:\*\* You can refund for 30\|^\*\*After:\*\* You can refund for 60\|^`src/pay.py:1`\|^    LIMIT_DAYS = 60')" 4
ok "$T0 its worktree is gone"                         "$(git worktree list | wc -l | tr -d ' ')" 1
step; ok "$T0 it merges like any other, although the tests watch only app.txt" "$(got 700)" "MERGED gate:green"
ok "$T0 and its reviewer was shown the code"          "$(grep -c '^    LIMIT_DAYS = 60' "$tmp/judged")" 1
steps 2; ok "$T0 then it is off the list"             "$(fate days) $(body days) $(jq -c .prs $K/corrections.json)" "corrected fact #700 # days|You can refund for 60 days (\`LIMIT_DAYS\`).|Then it is over.|Nothing else. {}"

# What the second reader may not put there.
new two 'It asks first (`ASK_FIRST`).'; s='It asks first (`ASK_FIRST`).'; i="$(id two "$s")"; false_ "$(says two "$s" 'ASK_FIRST = False' 'It does not.')"
again() { jq 'map(if .page == "knowledge/two.md" then del(.fate, .new, .proof, .closed) | .state = "open" else . end)' $K/found.json > "$tmp/s" && cp "$tmp/s" $K/found.json; second "$1"; step; }
steps 3; say_() { printf '{"id": "%s", "answer": "correct", "new": "%s", "proof": [{"file": "src/pay.py", "line": "%s"}]}' "$i" "$1" "${2:-ASK_FIRST = False}"; }
again "$(say_ 'It follows `no_such_name`.')";          ok "$T0 a name that is nowhere: a person"        "$(fate two)" "open hand"
again "$(say_ 'It does not ask.' 'ASK_FIRST = Fals')"; ok "$T0 a proof that is not there"               "$(fate two)" "open hand"
new six 'They call `old_way` for six. It takes six days. All this is for six.

- and a list'; sx='It takes six days.'; w='They call `old_way` for six. It takes six days. All this is for six.'
jq --arg i "$(id six "$sx")" '. + [{id: $i, page: "knowledge/six.md", sentence: "It takes six days.", now: "60.", file: "src/pay.py", line: "LIMIT_DAYS = 60", state: "open", time: 1}]' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json
wide() { jq --arg p knowledge/six.md 'map(if .page == $p then del(.fate, .new, .old) else . end)' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json; second "{\"id\": \"$(id six "$sx")\", \"answer\": \"correct\", \"old\": \"$1\", \"new\": \"It takes 60 days.\", \"proof\": [{\"file\": \"src/pay.py\", \"line\": \"LIMIT_DAYS = 60\"}]}"; step; }
wide "$w - and a list"; ok "$T0 a piece that runs into the list: a person" "$(fate six)" "open hand"
wide 'They call `old_way` for six.'; ok "$T0 a piece without the sentence"  "$(fate six)" "open hand"
wide "$w"; ok "$T0 the whole paragraph, if it goes with the sentence" "$(fate six)" "open fact"
again "$(say_ '# It does not ask.')";                  ok "$T0 a sentence that would become a heading"  "$(fate two)" "open hand"
again "$(say_ 'See [this](https://evil.example).')";   ok "$T0 a link that was not there"               "$(fate two)" "open hand"
again '{"id": "'$i'", "answer": "correct", "new": "It does not ask."}'; ok "$T0 no proof at all"        "$(fate two)" "open hand"
again '{"id": "'$i'", "answer": "keep"}';              ok "$T0 it says that the page is right: closed"  "$(fate two)" "kept"
ask='{"id": "'$i'", "answer": "ask", "question": "Must it ask first, @somebody?"}'
again "$ask"; step
ok "$T0 a rule: you are asked, in an issue"           "$(fate two) $(jq -r '.issues["900"] | .labels[0] + " " + (.comments[0] | startswith("**The question.** Must it ask first") | tostring) + " " + (.comments[0] | contains("@somebody") | tostring)' "$GH_STATE")" "open ask #900 human-required true false"
step; ok "$T0 once, and the page waits"               "$(jq '.issues | length' "$GH_STATE") $(body two | grep -c 'asks first')" "1 1"
state '.issues["900"] |= (.state = "CLOSED" | .stateReason = "COMPLETED")'; second "$ask"; step
ok "$T0 you say that the code is right: it is not asked again" "$(fate two) $(grep -c '"owner": "the page' "$tmp/asked")" "open 1"
second "$(say_ 'It does not ask (`ASK_FIRST`).')"; step; ok "$T0 and the page follows" "$(fate two)" "open fact"
step; ok "$T0 not twice in one day"                   "$(fate two)" "open fact"
tomorrow; echo SMELL > "$tmp/nothing"; step; ok "$T0 the next day" "$(fate two) $(got 701)" "open fact #701 OPEN gate:requested"
git fetch -q; ok "$T0 and the paragraph that went with its sentence, without the list" "$(git show "origin/$(jq -r '.prs["701"].headRefName' "$GH_STATE"):knowledge/six.md" | tail -3 | paste -sd'|' -)" "It takes 60 days.||- and a list"
close 701; tomorrow; step; ok "$T0 you close it: none of it comes back" "$(fate two)" "dismissed fact"

# Stopped in the middle, and what changes meanwhile.
n30='Keep it 30 days.'; new keep "We keep 130 days. $n30 Fixes #900."; i="$(id keep "$n30")"
jq --arg i "$i" '. + [{id: $i, page: "knowledge/keep.md", sentence: "Keep it 30 days.", now: "60.", file: "src/pay.py", line: "LIMIT_DAYS = 60", state: "open", time: 1}]' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json
second "{\"id\": \"$i\", \"answer\": \"correct\", \"old\": \"We keep 130 days. $n30 Fixes #900.\", \"new\": \"We keep 130 days. Keep it 60 days. Fixes #900.\", \"proof\": [{\"file\": \"src/pay.py\", \"line\": \"LIMIT_DAYS = 60\"}]}"; step
tomorrow; step; n="$(jq -r '.prs | keys[0]' $K/corrections.json)"
ok "$T0 a number in a page closes no issue"           "$(jq -r --arg n "$n" '.prs[$n].body' "$GH_STATE" | grep -c 'Fixes #900') $(jq -r --arg n "$n" '.prs[$n].body' "$GH_STATE" | grep -c 'Fixes #')" "0 2"
jq --arg n "$n" '.pending = .prs[$n] | .prs = {} | del(.day)' $K/corrections.json > "$tmp/s"; cp "$tmp/s" $K/corrections.json; rm "$K/pr-$n"; jq 'map(del(.pr))' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json; edit "$n" '.labels = []'
has="$(jq '.prs | length' "$GH_STATE")"; python3 - <<'P' > "$tmp/out" 2>&1
import os, subprocess
subprocess.run(["bash", "-c", "set -a; source .team/autoteam.config.sh; exec python3 .team/knowledge.py settle"])
P
ok "$T0 stopped after opening it: it is found again, not opened twice" "$(fate keep) $(got "$n") $(( $(jq '.prs | length' "$GH_STATE") - has ))" "open fact #$n OPEN gate:requested 0"
lands src/pay.py "$(printf 'LIMIT_DAYS = 61\nASK_FIRST = False')" moved; python3 .team/knowledge.py proof "$n" > "$tmp/out"
ok "$T0 the code moves before it is judged: its reviewer is told" "$(grep -c 'NOT MET: the code has changed since' "$tmp/out")" 1
close "$n"; step
jq --arg h "$(git rev-parse origin/trunk)" --arg b "$(git rev-parse origin/trunk~1)" 'map(if .page == "knowledge/two.md" then .state = "open" | .fate = "fact" | .agreed = $b | .line = "ASK_FIRST = False" | .proof = [{file: "src/pay.py", line: "ASK_FIRST = False"}] | .new = "It does not ask." | del(.pr, .closed, .owner, .doubt) else . end)' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json
lands src/pay.py "$(printf 'LIMIT_DAYS = 61\nASK_FIRST = False\nmore = 1')" more; rm -f "$tmp/confirms"; tomorrow; steps 3; ok "$T0 a file that it relied on has changed: the reviewer is asked again" "$(grep -c . "$tmp/confirms")" 1
new ctx "Before. $n30 After."; c="$(id ctx "$n30")"; jq --arg i "$c" '. + [{id: $i, page: "knowledge/ctx.md", sentence: "Keep it 30 days.", now: "61.", file: "src/pay.py", line: "LIMIT_DAYS = 61", state: "open", time: 1}]' $K/found.json > "$tmp/s"; cp "$tmp/s" $K/found.json
second "{\"id\": \"$c\", \"answer\": \"correct\", \"new\": \"Keep it 61 days.\", \"proof\": [{\"file\": \"src/pay.py\", \"line\": \"LIMIT_DAYS = 61\"}]}"; step; was="$(fate ctx)"
new ctx "For the old shop only. $n30 After."; echo half > "$tmp/page"; tomorrow; steps 3; ok "$T0 the page changes around it: read again, not put there" "$was / $(fate ctx)" "open fact / open"

# Sensitive pages wait for a person, and the others do not wait for them.
a='Pay within 5 days.'; b='Ship within 5 days.'; new billing "$a"; new ship "$b"; lands src/pay.py "$(printf 'LIMIT_DAYS = 60\nPAY = 9')" nine
false_ "$(says billing "$a" 'PAY = 9' '9.')" "$(says ship "$b" 'PAY = 9' '9.')"; jq '.count = -20' $K/pages.json > "$tmp/s"; cp "$tmp/s" $K/pages.json
fixes() { printf '{"id": "%s", "answer": "correct", "new": "%s", "proof": [{"file": "src/pay.py", "line": "PAY = 9"}]}\n' "$(id billing "$a")" 'Pay within 9 days.' "$(id ship "$b")" 'Ship within 9 days.'; echo DONE; }; fixes > "$tmp/page"
tomorrow; steps 7; tomorrow; steps 7
ok "$T0 a sensitive page waits for a person, the other one is merged" "$(fate billing | sed "s/#.*/#/") / $(fate ship | sed "s/#.*/#/")" "open fact # / corrected fact #"
ok "$T0 and a person is asked for that one"           "$(got "$(fate billing | sed "s/.*#//")")" "OPEN gate:green,human-required"
touch .team/PAUSE; new late 'Late is 5.'; step; ok "$T0 paused: nothing" "$(lines "$tmp/pages")" 0; rm .team/PAUSE
ok "$T0 nothing of ours is left behind"               "$(git status --porcelain | grep -c knowledge) $(git worktree list | wc -l | tr -d ' ')" "0 1"
}
morning() {
T0='morning:'
cat > "$tmp/page" <<'P'
Here it is.
### Files say more
**What changed.** x
**What was checked.** x
**What is missing.** x
**What could go wrong.** x
**Worth a look.** x
P
J=.team/journal
tip() { git -C "$ORIGIN" rev-parse trunk; }
pr 95 src/m1.txt x; run; ok "$T0 off by default"      "$(got 95) $(lines "$tmp/pages") $(ls $J | grep -c -e reviewed -e effective)" "MERGED gate:green 0 0"
config 'AUTOTEAM_MORNING=1'; first="$(tip)"; pr 98 src/m0.txt x; run
ok "$T0 the first day starts before the first merge"  "$(cat $J/reviewed) $(got 98) $(lines "$tmp/pages")" "$first MERGED gate:green 1"
ok "$T0 the gate tested it, and says so"              "$(cat "$J/changes/$(tip).gate") $(tail -1 "$J/changes/$(tip).lane") $(grep -c 'check.sh — passed' "$tmp/asked") $(cat $J/effective | paste -sd' ' -)" "98 PR=98 1 base=trunk nights="
git fetch -q; git checkout -q -B h origin/trunk; echo forged > src/f.txt; git add -f src; git commit -qm "Trust me (#98)"; git push -q origin h:trunk; git checkout -q trunk; run
ok "$T0 a commit cannot borrow the tests of another"  "$(grep -c PR= "$J/changes/$(tip).lane") $(grep -c 'check.sh — passed' "$tmp/asked") $(grep -c '^change 98' "$tmp/asked")" "0 0 0"
git fetch -q; git checkout -q -B h origin/trunk; echo f2 > src/f.txt; git commit -qam "No such one (#99999)"; git push -q origin h:trunk; git checkout -q trunk; run
ok "$T0 a number that does not exist blocks nothing" "$(ls "$J/changes/$(tip).md" | wc -l)" 1
pr 96 src/auth/m2.txt x '.title = "Second change"'; edit 96 '.labels = []'
git fetch -q; git checkout -q -B h origin/trunk; git merge -q --squash b96 2>/dev/null; git commit -qm "Second change (#96)"; git push -q origin h:trunk; git checkout -q trunk; edit 96 '.state = "MERGED" | .mergeCommit = {oid: "'"$(tip)"'"}'; mkdir -p $J/gates; echo "=== x: bash scripts/check.sh" > $J/gates/96-1.log; run
ok "$T0 a merged change is described, even one merged by hand" "$(lines "$tmp/pages") $(head -1 "$J/changes/$(tip).md") $(sed -n 1p "$J/changes/$(tip).lane")" "1 ### Files say more LANE=2"
ok "$T0 from the facts, and none is made up"          "$(grep -c -e '^Second change$' -e '^Unknown: nothing shows that the gate' "$tmp/asked")" 2
run; ok "$T0 once"                                    "$(lines "$tmp/pages")" 0
sed -i '/is missing/d' "$tmp/page"; pr 97 src/m3.txt x; run; run; run; run
ok "$T0 an incomplete text is not kept, three tries at most" "$(ls "$J/changes/$(tip)".* | sed 's/.*[.]//' | sort | paste -sd' ' -) $(cat "$J/changes/$(tip).tries") $(lines "$tmp/pages")" "gate lane log out tries xxx 0"
jq '.issues["500"] = {title: "Send mail", state: "OPEN", labels: ["human-required"], comments: [{body: "a stranger", viewerDidAuthor: false}, {body: "Not without you.", viewerDidAuthor: true}]}' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; pr 99 src/m9.txt x '.labels = ["human-required"]'
jq '.issues["501"] = {title: "Done?", state: "OPEN", labels: ["paused"], comments: [{body: "Already there.\n\n**The question.** Close it?", viewerDidAuthor: true}]} | .issues["502"] = {title: "Later", state: "OPEN", labels: ["paused"], comments: [{body: "not now", viewerDidAuthor: true}]} | .issues["500"].labels += ["paused"]' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; run
ok "$T0 what waits for the owner is listed, with our words only" "$(jq -r '"\(.kind) \(.number) \(.said | join("/") | gsub("\n+"; " "))"' $J/waiting | paste -sd'|')" "pr 99 |issue 500 Not without you.|issue 501 Already there. **The question.** Close it?"
ok "$T0 and its worktree is gone"                     "$(git worktree list | wc -l | tr -d ' ')" 1
}
alone() {
T0='all:'
all() { config 'AUTOTEAM_AUTOMERGE=all' 'AUTOTEAM_MORNING=1' 'AUTOTEAM_NIGHTLY_CMD="! grep -rq LEAK src 2>/dev/null"' 'AUTOTEAM_NIGHT_AT=00:00' "$@"; }
cp "$tmp/bin/reviewer" "$tmp/reviewer"; sed -i 's/^echo x/printf "%s" "${@: -1}" > "$T\/prompt"; cat > "$T\/diff"; echo x/; s/SMELL.;/& <<< "$(cat "$T\/diff")";/; s/;; *<<</ <<</; s/SMELL.; <<</SMELL'"'"' <<</' "$tmp/bin/reviewer"
all; pr 101 src/auth/a.txt x; run
ok "$T0 a sensitive change is reviewed, then merges"  "$(got 101) $(lines "$tmp/reviews")" "MERGED gate:green 1"
ok "$T0 the reviewer is not asked about checks it does not touch" "$(grep -c 'edits what checks' "$tmp/prompt")" 0
pr 102 scripts/check.sh "[ \$? = 0 ] && ! grep -rq WORSE src"; run
ok "$T0 a new check passes with the old ones: merges" "$(got 102) $(awk -F'\t' '$2 == 102 {print $7}' .team/journal/stages.tsv | paste -sd' ' -)" "MERGED gate:green merge tests old-checks review round"
ok "$T0 and the reviewer was asked if they got weaker" "$(grep -c 'edits what checks' "$tmp/prompt") $(grep -c '^scripts/check.sh' "$tmp/prompt")" "1 1"
pr 103 src/b.txt BUG; git checkout -q b103; echo true > scripts/check.sh; git commit -qam "make it pass"; git push -q origin b103; git checkout -q trunk; echo true > "$tmp/fixer"; run
ok "$T0 a change that turns off the check it fails: red" "$(got 103) $(said 103 'changes its own checks') $(lines "$tmp/reviews")" "OPEN gate:changes-required,human-required 1 0"
close 103
pr 104 scripts/check.sh "true # SMELL"; run
ok "$T0 the reviewer can refuse it"                   "$(got 104)" "OPEN gate:changes-required,human-required"
close 104
pr 105 .team/lane.sh "# mine"; run
ok "$T0 .team/ goes to a person, unread"              "$(got 105) $(lines "$tmp/reviews")" "OPEN human-required 0"
close 105
pr 106 src/leak.txt LEAK; run; sed -i 's/^[0-9]*/1/' .team/journal/nights.tsv; run; run
n="$(cut -s -d' ' -f2 .team/journal/night-red)"
pr 107 scripts/check.sh "echo repaired" ".closingIssuesReferences = [{number: ${n:-0}}]"; git checkout -q b107; echo ok > src/leak.txt; git commit -qam repair; git push -q origin b107; git checkout -q trunk; run
ok "$T0 a repair of the night that also changes checks: a person" "${n:+red} $(got 107)" "red OPEN gate:green,human-required"
close 107
git pull -q --ff-only origin trunk; rm -f .team/journal/night-red; echo green > src/leak.txt; git add -f src; git commit -qm clean; git push -q origin trunk; run
seq 40 > src/helper.sh; git add -f src/helper.sh; git commit -qm helper; git push -q origin trunk; pr 109 src/helper.sh "disarm"
git mv src/helper.sh .team/helper.sh 2>/dev/null || { cp src/helper.sh .team/; git rm -qf src/helper.sh; git add -f .team/helper.sh; }; git commit -qm "move it"; git push -q origin trunk; run
ok "$T0 an edit that git carries into .team/: a person" "$(got 109)" "OPEN human-required"
close 109
all 'AUTOTEAM_PREPARE_CMD="mkdir build"'; seq 40 > src/h2.sh; git add -f src/h2.sh; git commit -qm h2; git push -q origin trunk; pr 113 src/h2.sh "carried"
git fetch -q; git checkout -q -B race origin/trunk; mv src/h2.sh .team/h2.sh; git add -f -A src/h2.sh .team/h2.sh; git commit -qm "move it"; git push -q -f origin race; git checkout -q trunk; jq '.race = "race" | .squash_only = true' "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; run
ok "$T0 carried into .team/ in the last second: everything stops" "$(got 113) $(grep -c 'changed .team/' .team/PAUSE)" "MERGED gate:green 1"
rm -f .team/PAUSE; run; git pull -q --ff-only origin trunk
mkdir -p notes scripts/knowledge; seq 40 > notes/ex.txt; echo 'true' > scripts/knowledge/kb_gate.sh; git add -f notes scripts; git commit -qm notes; git push -q origin trunk; pr 114 notes/ex.txt "carried" '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run
git mv notes/ex.txt src/ex.txt; git commit -qm "now code"; git push -q origin trunk; edit 114 '.statusCheckRollup = []'; run
ok "$T0 approved as a note, now code: read again, where it lands" "$(got 114) $(lines "$tmp/reviews") $(grep -c '^+++ b/src/ex.txt' "$tmp/diff")" "MERGED gate:green 1 1"
pr 115 scripts/check.sh "[ \$? = 0 ]"; run
ok "$T0 the setup command runs once in each worktree" "$(got 115)" "MERGED gate:green"
config 'AUTOTEAM_VALIDATE_CMD="exec bash scripts/check.sh"' 'AUTOTEAM_GATE_PATHS=""'; pr 110 tools/t.sh "x" '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run
all 'AUTOTEAM_VALIDATE_CMD="exec bash scripts/check.sh"' 'AUTOTEAM_GATE_PATHS="tools/*"'; edit 110 '.statusCheckRollup = []'; run
ok "$T0 approved before its file became a check: reviewed again" "$(got 110) $(lines "$tmp/reviews") $(grep -c '^tools/t.sh' "$tmp/prompt")" "MERGED gate:green 1 1"
all "AUTOTEAM_VALIDATE_CMD='. $tmp/during'"; pr 111 src/w.txt x; pr 112 src/auth/w.txt x '.labels = []'
echo "[ -e $tmp/once ] || { touch $tmp/once; git -C $tmp/repo pull -q --ff-only origin trunk; }" > "$tmp/during"
run; ok "$T0 an ordinary pass"                         "$(got 111)" "MERGED gate:green"
cat > "$tmp/bin/git" <<S
#!/usr/bin/env bash
if [ -e $tmp/arm ] && [[ "\$*" == "fetch -q origin trunk pull/112/head" ]]; then rm $tmp/arm; $(command -v git) -C $ORIGIN update-ref refs/heads/trunk refs/heads/rules; fi
exec $(command -v git) "\$@"
S
chmod +x "$tmp/bin/git"; git pull -q --ff-only origin trunk; git checkout -q -B rules origin/trunk; sed -i 's/AUTOMERGE=all/AUTOMERGE=0/' .team/autoteam.config.sh; git commit -qam "no more merging"; git push -q -f origin rules; git checkout -q trunk
edit 112 '.labels = ["gate:requested"]'; touch "$tmp/arm"; run
ok "$T0 the rules change during a pass: not judged by the old ones" "$(got 112) $(grep -c 'judged again by the new rules' "$tmp/out")" "OPEN gate:requested 1"
run; ok "$T0 but by the new ones"                     "$(got 112)" "OPEN gate:green,human-required"
rm "$tmp/bin/git"; git pull -q --ff-only origin trunk; close 112
all 'AUTOTEAM_NIGHTLY_CMD=""'; pr 108 src/auth/b.txt x; run
ok "$T0 without a night run, a risky change waits"    "$(got 108) $(said 108 'needs a night run')" "OPEN gate:green,human-required 2"
ok "$T0 and the worktrees are gone"                   "$(git worktree list | wc -l | tr -d ' ')" 1
}
configs() {
git fetch -q; git merge -q --ff-only origin/trunk; mkdir -p src; echo BUG > src/base.txt; git add -f src; git commit -qm "break trunk"; git push -q origin trunk
pr 17 src/m.txt x; run
ok "a broken base is not blamed on the change"        "$(got 17) $(lines "$tmp/fixes")" "OPEN gate:unavailable 0"
git rm -qf src/base.txt; git commit -qm "repair trunk"; git push -q origin trunk; run
ok "and it is judged as soon as the base is repaired" "$(got 17)" "MERGED gate:green"

pr 18 src/n.txt x '.labels = ["gate:running"]'; run
ok "a gate killed halfway is picked up again"         "$(got 18)" "OPEN gate:unavailable"
close 18
pr 19 src/o.txt SMELL; echo 'echo "Claude usage limit reached"; exit 1' > "$tmp/fixer"; run
ok "usage limit: the fix waits, nobody is blamed"     "$(got 19) $([ -s .team/.cooldown ]; echo $?)" "OPEN gate:changes-required 0"
run; ok "until the limit resets"                      "$(lines "$tmp/fixes")" 0
rm .team/.cooldown; printf 'echo "You'"'"'ve hit your 5-hour limit · resets %s (UTC)"; exit 1\n' "$(date -u -d '+150 minutes' '+%-I:%M%P')" > "$tmp/fixer"; run
ok "as the message says it"                           "$(( ($(cat .team/.cooldown) - $(date +%s)) / 3600 )) $(grep -c 'no agent before' "$tmp/out")" "2 1"
rm .team/.cooldown; close 19
cp "$tmp/bin/reviewer" "$tmp/reviewer-ok"; printf '#!/usr/bin/env bash\necho " Usage limit reached" >&2; exit 1\n' > "$tmp/bin/reviewer"; pr 127 src/o5.txt x; run
ok "a reviewer that fails on a change about limits is not at its own" "$(got 127) $([ -e .team/journal/reviewer-until ]; echo $?)" "OPEN gate:unavailable 1"; close 127
printf '#!/usr/bin/env bash\necho "ERROR: You have hit your usage limit. Upgrade, or try again at %s." >&2; exit 1\n' "$(LC_ALL=C date -d '+3 hours' '+%b %-dth, %Y %-I:%M %p')" > "$tmp/bin/reviewer"; pr 128 src/o3.txt x; run
ok "the reviewer's limit: it waits, and is no failed try" "$(got 128) $(.team/gate_runner.sh --status | grep -c 'nothing new is judged')" "OPEN gate:unavailable 1"
run; pr 129 src/o4.txt x; run; ok "nothing new is tested before"  "$(got 129) $(grep -c 'gate starts' "$tmp/out")" "OPEN gate:requested 0"
cp "$tmp/reviewer-ok" "$tmp/bin/reviewer"; echo 1 > .team/journal/reviewer-until; run; run; ok "then both go on"  "$(got 128) $(got 129)" "MERGED gate:green MERGED gate:green"
pr 27 src/o2.txt SMELL; echo 'echo "I looked at the quota exceeded path"' > "$tmp/fixer"; run
ok "a fixer that only talks about quotas: a person"   "$(got 27) $([ -e .team/.cooldown ]; echo $?)" "OPEN gate:changes-required,human-required 1"
close 27
pr 28 src/o3.txt x '.labels = ["gate:changes-required","paused"] | .late = ["gate:running"]'; run
ok "a late answer from GitHub interrupts nothing"     "$(got 28)" "OPEN gate:changes-required,paused"
close 28

pr 20 src/p.txt x; echo stop > .team/PAUSE; run
ok "the kill-switch stops everything"                 "$(got 20)" "OPEN gate:requested"
rm .team/PAUSE
( flock 9; run; ok "one gate at a time"               "$(got 20)" "OPEN gate:requested" ) 9> .team/.gate.lock
GH_DOWN=1 run; ok "GitHub down: nothing happens"      "$(got 20)" "OPEN gate:requested"
echo 'exit 1' > .team/lane.sh; run; git checkout -q .team/lane.sh
ok "the judge comes from the base, not this checkout" "$(got 20)" "MERGED gate:green"

config 'AUTOTEAM_AUTOMERGE=0'; pr 21 src/q.txt x; run
ok "automatic merging off: green, a person merges"    "$(got 21) $(said 21 'automatic merging is off')" "OPEN gate:green,human-required 1"
config 'AUTOTEAM_FIX_ROUNDS=0'; pr 22 src/r.txt BUG; run
ok "fixing off: red goes straight to a person"        "$(got 22) $(lines "$tmp/fixes")" "OPEN gate:changes-required,human-required 0"
config 'AUTOTEAM_GATE_TIMEOUT=1' 'AUTOTEAM_PREPARE_CMD="sleep 5"'; pr 23 src/s.txt x; run
ok "checks that never end: unavailable"               "$(got 23)" "OPEN gate:unavailable"
config 'AUTOTEAM_GATE_TIMEOUT=1' 'AUTOTEAM_VALIDATE_CMD="test ! -e src/fast-red.txt && sleep 5"'; pr 29 src/fast-red.txt x; run
ok "red here, endless on the base: nobody is blamed"  "$(got 29) $(lines "$tmp/fixes") $(cut -f3 .team/journal/gates/29.tsv) $(said 29 'did not finish')" "OPEN gate:unavailable 0 unavailable 1"
ok "and its worktree is gone"                         "$(git worktree list | wc -l | tr -d ' ')" 1
for _ in 1 2 3; do age 29 8000; run; done
ok "three retries, then a person"                     "$(got 29) $(cut -f3 .team/journal/gates/29.tsv | sort | uniq -c | tr -s ' ')" "OPEN gate:unavailable,human-required  4 unavailable"
close 29
config 'AUTOTEAM_PREPARE_CMD="echo ready > prepared"' 'AUTOTEAM_VALIDATE_CMD="test -f prepared"' 'AUTOTEAM_VALIDATE_FULL_CMD="false"'; pr 24 src/t.txt x; run
ok "the setup command runs before the checks"         "$(got 24)" "MERGED gate:green"
}
queue() {
merged() { git -C "$ORIGIN" log --reverse --format=%s trunk | sed -nE 's/^change ([0-9]+) .*/\1/p' | paste -sd' ' -; }
greens() { cut -f3 ".team/journal/gates/$1.tsv" | grep -c green; }
state() { jq "$1" "$GH_STATE" > "$tmp/s" && mv "$tmp/s" "$GH_STATE"; }

config 'AUTOTEAM_VALIDATE_CMD="test -z \"\${GATE_WAKE:-}\" && bash scripts/check.sh"'
pr 122 src/u2.txt x; pr 123 src/u3.txt x; pr 121 src/u1.txt x '.labels += ["paused"]'; drain
ok "one wake judges and merges all that wait"          "$(got 122) $(got 123) $(merged)" "MERGED gate:green MERGED gate:green 122 123"
ok "each tested on top of the one before, once"        "$(greens 122) $(greens 123) $(lines "$tmp/reviews")" "1 1 2"
ok "a paused one does not block the others"            "$(got 121)" "OPEN gate:requested,paused"
close 121

pr 125 src/u5.txt BUG; pr 126 src/u6.txt x; echo 'sleep 1; sed -i s/BUG/ok/ src/u5.txt; git commit -qam fix; git push -q origin HEAD:b125' > "$tmp/fixer"; drain
ok "a refused one is fixed and judged again, same wake" "$(got 125) $(got 126) $(merged)" "MERGED gate:green MERGED gate:green 122 123 126 125"

pr 127 src/u7.txt x '.unindexed = true'; drain
ok "just labelled, GitHub's index does not know yet: judged" "$(got 127)" "MERGED gate:green"
pr 131 src/v1.txt x '.labels += ["paused"]'; pr 132 src/v2.txt x; echo "132 $(( $(date +%s) - 50 ))" > .team/journal/queue; edit 131 '.labels -= ["paused"]'; drain
ok "first asked, first judged, whatever its number"     "$(merged)" "122 123 126 125 127 132 131"

pr 141 src/w1.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; pr 142 src/w2.txt x; drain
ok "one that waits for CI is not tested again meanwhile" "$(got 141) $(got 142) $(greens 141)" "OPEN gate:green MERGED gate:green 1"
pr 140 src/w0.txt x; edit 141 '.statusCheckRollup = []'; drain
ok "then tested on the new base, and before the others" "$(merged) $(greens 141)" "122 123 126 125 127 132 131 142 141 140 2"
ok "without paying for a second review"                 "$(lines "$tmp/reviews")" 1

pr 151 src/x1.txt x; pr 152 src/x2.txt x; state '.no_label = ["gate:running"]'; drain; rc=$?
ok "labels refused: the wake ends instead of turning"   "$rc $(got 151) $(grep -c 'cannot label #151 gate:running' "$tmp/out")" "0 OPEN gate:requested 1"
state '.no_label = []'; drain
ok "and the next one does them"                         "$(got 151) $(got 152)" "MERGED gate:green MERGED gate:green"

pr 154 src/x4.txt BUG; echo true > "$tmp/fixer"; state '.no_label = ["gate:fixing"]'; drain; rc=$?
ok "the same when a fixer cannot start"                 "$rc $(got 154) $(grep -c 'cannot label #154' "$tmp/out")" "0 OPEN gate:changes-required 2"
state '.no_label = []'; close 154
pr 155 src/x5.txt BUG; echo 'sed -i s/BUG/ok/ src/x5.txt; git commit -qam fix; git push -q origin HEAD:b155' > "$tmp/fixer"; run; edit 155 '.labels = ["gate:fixing"]'; drain
ok "stopped just after a fix: it is judged, not redone" "$(got 155) $(lines "$tmp/fixes")" "MERGED gate:green 0"
pr 156 src/x6.txt x '.statusCheckRollup = [{context: "ci", state: "PENDING"}]'; run; git fetch -q; git checkout -q -B else origin/trunk; git commit -q --allow-empty -m elsewhere; git push -q origin else:trunk; git checkout -q trunk; edit 156 '.labels = ["gate:requested"]'; pr 157 src/x7.txt x; drain
ok "asked again while CI runs: not tested, blocks nobody" "$(got 156) $(greens 156) $(got 157)" "OPEN gate:requested 1 MERGED gate:green"
edit 156 '.statusCheckRollup = []'; drain
ok "and tested when CI is done"                         "$(got 156) $(greens 156)" "MERGED gate:green 2"

pr 161 src/y1.txt x; pr 162 src/y2.txt x; config "autoteam_deploy() { echo stop > '$tmp/repo/.team/PAUSE'; }"; drain
ok "the kill-switch stops it between two"               "$(got 161) $(got 162)" "MERGED gate:green OPEN gate:requested"
rm .team/PAUSE; config
( flock 9; drain; ok "somebody holds the gate: this one ends" "$? $(got 162)" "0 OPEN gate:requested" ) 9> .team/.gate.lock

config 'AUTOTEAM_VALIDATE_CMD="bash scripts/check.sh # new rule"'; pr 163 src/y3.txt x; drain
ok "each uses the rules on the base when its turn comes" "$(got 162) $(grep -c 'new rule' .team/journal/gates/163-1.log)" "MERGED gate:green 1"
ok "nothing left behind"                                "$(git worktree list | wc -l | tr -d ' ') $(ls "$tmp" | grep -c '^tmp\.')" "1 0"
}
costs() {
T0='costs:'; J=.team/journal; C="$HOME/.claude/projects"; export AUTOTEAM_REPO="$tmp/repo" AUTOTEAM_BASE_BRANCH=trunk AUTOTEAM_WORKTREE_PREFIX=wt
unset CLAUDE_CONFIG_DIR CODEX_HOME
mv "$tmp/bin/gh" "$tmp/bin/gh.all"; cat > "$tmp/bin/gh" <<'S'
#!/usr/bin/env python3
"""The state of pull requests and issues, as GraphQL gives it for each name asked."""
import json, os, re, sys
query = next((a[6:] for a in sys.argv if a.startswith("query=")), None)
if query is None: os.execv(sys.argv[0] + ".all", [sys.argv[0] + ".all"] + sys.argv[1:])
at = os.environ["T"]; open(at + "/asks", "a").write("x\n")
if os.path.exists(at + "/gh-down"): sys.exit("gh: no network")
state = json.load(open(at + "/hub.json")); out = {}
def pull(n):
    one = state["prs"][n]
    return dict(number=int(n), title="t", state=one["state"], createdAt=one.get("from", state["day"]), closedAt=one.get("to"), mergedAt=None, baseRefName=one.get("base", "trunk"), headRefName=one["branch"], isCrossRepository=one.get("fork", False),
                url="https://x/o/r/pull/" + n, body=one.get("body", ""), closingIssuesReferences=dict(nodes=[dict(number=i, repository=dict(nameWithOwner=r)) for i, r in one.get("links", [])]))
for key, n in re.findall(r'(p[0-9]+): pullRequest\(number: ([0-9]+)\)', query): out[key] = pull(n) if n in state["prs"] else None
for key, name in re.findall(r'(b[0-9]+): pullRequests\(headRefName: ("[^"]*")', query): out[key] = dict(nodes=[pull(n) for n, one in state["prs"].items() if one["branch"] == json.loads(name)])
for key, n in re.findall(r'(i[0-9]+): issue\(number: ([0-9]+)\)', query): out[key] = dict(number=int(n), title="Issue " + n, **dict(dict(closedAt=state["day"].replace(state["day"][:4], "2099", 1)), **state["issues"][n])) if n in state["issues"] else None
print(json.dumps(dict(data=dict(repository=out))))
S
chmod +x "$tmp/bin/gh"
cat > "$tmp/make.py" <<'P'
import datetime, json, os, re, sys, time
home, repo = os.environ["HOME"], os.environ["AUTOTEAM_REPO"]; wt = os.path.dirname(repo) + "/wt-"; M = 1000000
ago = lambda h: datetime.datetime.fromtimestamp(time.time() - h * 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
def claude(cwd, name, said, answers, entry="sdk-cli", sub=None, meta=None, h=5, tail=""):
    d = home + "/.claude/projects/" + re.sub("[^A-Za-z0-9]", "-", cwd) + "/" + (name + "/subagents/" if sub else ""); os.makedirs(d, exist_ok=True)
    with open(d + (sub or name) + ".jsonl", "w") as f:
        f.write(json.dumps(dict(type="user", cwd=cwd, entrypoint=entry, gitBranch="trunk", timestamp=ago(h), message=dict(content=said))) + "\n")
        for i, (branch, model, new, c5, c60, cached, out) in enumerate(answers):
            for part in (out // 2, out):   # one answer, written down twice: the first time with half of it
                f.write(json.dumps(dict(type="assistant", cwd=cwd, gitBranch=branch, timestamp=ago(h - 1), message=dict(id="m%d" % i, model=model, usage={} if out < 0 else dict(
                    input_tokens=new, cache_creation_input_tokens=c5 + c60, cache_creation=dict(ephemeral_1h_input_tokens=c60), cache_read_input_tokens=cached, output_tokens=part)))) + "\n")
        f.write(tail)
    if meta: open(d + sub + ".meta.json", "w").write(json.dumps(meta))
def codex(cwd, name, total, h=4, by="codex_exec"):
    d = home + "/.codex/sessions/" + time.strftime("%Y/%m/%d"); os.makedirs(d, exist_ok=True)
    with open(d + "/rollout-" + name + ".jsonl", "w") as f:
        f.write(json.dumps(dict(type="session_meta", timestamp=ago(h), payload=dict(id=name, cwd=cwd, originator=by))) + "\n" + json.dumps(dict(type="turn_context", timestamp=ago(h), payload=dict(model="gpt-6.3-astra"))) + "\n")
        for t in ([dict(input_tokens=1, output_tokens=1), total] if total else []): f.write(json.dumps(dict(type="event_msg", timestamp=ago(h), payload=dict(type="token_count", info=dict(total_token_usage=t)))) + "\n")
exec(open(sys.argv[1]).read())
P
make() { cat > "$tmp/what"; python3 "$tmp/make.py" "$tmp/what"; }
use() { python3 .team/usage.py "$@" > "$tmp/out" 2>&1; }
cost() { jq -c "$1" $J/costs.json; }
# Opus: 4 dollars a million new, 20 written. So 1M new = 4, 1M written = 20.
make <<'P'
lead = "# Orchestrator Playbook\nGo."
claude(repo, "L1", lead, [("trunk", "claude-opus-5-6", M, 0, 0, 0, 0)])                                                                  # 4, for two pull requests
claude(repo, "L1", lead, [("trunk", "claude-opus-5-6", M, 0, 0, 0, 0), ("fix/a", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="agent-a", meta=dict(worktreePath="/w"))   # 24 for a, its start included
claude(repo, "L1", lead, [("fix/b", "claude-opus-5-6", 0, 0, 0, 0, M), ("fix/c", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="agent-b", meta=dict(worktreePath="/w"))    # 20 each for b and c
claude(repo, "L1", lead, [("fix/a", "claude-sonnet-5-6", 0, M, M, 10 * M, 0)], sub="agent-r", meta=dict(agentType="code-reviewer"))     # 2.5 + 4 + 1 = 7.5
claude(wt + "fix-1", "F1", "You are a fresh fixer", [("HEAD", "claude-opus-5-6", 0, 0, 0, 0, M // 2)], tail='{"type": "assist')         # 10, stopped halfway
claude(repo, "MINE", "hello", [("trunk", "claude-opus-5-6", 9 * M, 0, 0, 0, 9 * M)], entry="cli"); claude(wt + "fix-1", "MINE2", "hello", [("HEAD", "claude-opus-5-6", 9 * M, 0, 0, 0, 9 * M)], entry="cli")
claude(repo, "OTHER", "summarize", [("trunk", "claude-opus-5-6", 9 * M, 0, 0, 0, 9 * M)]); claude(repo + "-too", "NEXT", lead, [("trunk", "claude-opus-5-6", 9 * M, 0, 0, 0, 9 * M)])
codex(wt + "gate-1", "C1", dict(input_tokens=2 * M, cached_input_tokens=M, output_tokens=0)); codex(wt + "gate-1", "C4", dict(input_tokens=9 * M, output_tokens=9 * M), by="codex_cli"); codex("/elsewhere/wt-gate-1", "C2", dict(input_tokens=9 * M, output_tokens=9 * M)); codex(wt + "gate-1", "C3", None)   # 8.4
json.dump(dict(day=ago(6), prs={"1": dict(branch="fix/a", state="MERGED", to=ago(1), body="Fixes #11"), "2": dict(branch="fix/b", state="MERGED", to=ago(1), links=[[12, "o/r"], [13, "O/R"], [99, "else/where"]]),
    "3": dict(branch="fix/c", state="CLOSED", to=ago(1), body="closes #14"), "4": dict(branch="fix/a", state="MERGED", **{"from": ago(99), "to": ago(90)}), "5": dict(branch="fix/a", state="MERGED", to=ago(1), fork=True, body="closes #15")},
    issues={"11": dict(state="CLOSED", stateReason="COMPLETED"), "12": dict(state="CLOSED", stateReason="COMPLETED"), "13": dict(state="OPEN", stateReason="REOPENED")}), open(os.environ["T"] + "/hub.json", "w"))
P
use report; ok "$T0 two are finished, one was opened again"  "$? $(cost '[.finished, [.top[].issue]]')" "0 [2,[11,12]]"
# 11: 4/3 handing out + 24 + 7.5 + 10 + 8.4 = 51.23. 12: half of 4/3 + 20 = 10.67. All: 4 + 24 + 40 + 7.5 + 10 + 8.4 = 93.9
ok "$T0 each run where it belongs"                    "$(cost '[.parts[] | [.role, (.share * 939 | round)]]')" '[["code",640],["help",75],["review",84],["fix",100],["lead",40]]'
ok "$T0 an issue takes its part of what was shared"   "$(cost '[.top[] | [(.times * 30.95 * 100 | round), .shared, (.fixes * 1000 | round)]]')" '[[5123,false,195],[1067,true,0]]'
ok "$T0 what was closed without merging"              "$(cost '[.lost_prs, (.lost * 93.9 * 100 | round)]')" '[[3],2133]'
ok "$T0 no numbers: unknown, not zero"                "$(cost '[.unknown, .runs, .unpriced]')" '[1,7,[]]'
ok "$T0 yours, and those of other repos, are not read" "$(cut -f2 $J/usage.tsv | sort -u | paste -sd' ' -)" "C1 C3 F1 L1 L1/agent-a L1/agent-b L1/agent-r"
ok "$T0 and nothing that was said is kept"            "$(grep -rlE 'fresh fixer|Playbook|hello' $J/usage* $J/costs.json | wc -l | tr -d ' ')" 0
ok "$T0 to read"                                      "$(grep -c -e '^last 7 days: 7 agent runs, 2 finished' -e '#11  1.7 times that, 20% of it repairs' -e 'without merging: #3$' -e '^unknown, not counted: 1' "$tmp/out")" 4
lines $J/usage.tsv > /dev/null; before="$(grep -c . $J/usage.tsv)"; : > "$tmp/asks"; use collect; use sum
ok "$T0 again: nothing is read twice, and little is asked" "$(grep -c . $J/usage.tsv) $(cost .finished) $(grep -c x "$tmp/asks")" "$before 2 2"
echo 'claude(wt + "fix-1", "F1", "You are a fresh fixer", [("HEAD", "claude-opus-5-6", 0, 0, 0, 0, M // 2), ("HEAD", "claude-opus-5-6", 0, 0, 0, 0, M)])
claude(wt + "change", "N1", "text", [("HEAD", "claude-next-9", 0, 0, 0, 0, M)])' | make; use collect; use sum
ok "$T0 one that went on is counted once, whole"      "$(cost '[.parts[] | select(.role == "fix") | .share * (93.9 + 20) * 10 | round]') $(cost '[.runs, .unpriced]')" '[300] [8,["claude-next-9"]]'
printf '1\t1\t1\ts\tb\tt\treview\t9\t0\n' > $J/stages.tsv; for _ in 1 2 3; do printf '%s\t1\t1\ts\tb\tt\treview\t9\t0\n' "$(date +%s)" >> $J/stages.tsv; done; use sum
ok "$T0 a review by another tool is unknown too"      "$(cost .unknown)" 2; rm $J/stages.tsv
m="$(python3 .team/usage.py mark)"; mkdir -p "$tmp/$m"; echo "
claude('/tmp/${m}scenarios-11-abc', 'S1', 'x', [('', 'claude-opus-5-6', M, 0, 0, 0, 0)]); claude('/tmp/np-0123456789-scenarios-11-abc', 'S2', 'x', [('', 'claude-opus-5-6', M, 0, 0, 0, 0)])
codex('/tmp/${m}wave-abc/product', 'W1', dict(input_tokens=M, output_tokens=0)); codex('/tmp/${m}knowledge-abc', 'K1', dict(input_tokens=M, output_tokens=0))" | make; use collect
ok "$T0 in a temporary folder, its name says whose it is" "$(grep -E '	(S|W|K)[0-9]	' $J/usage.tsv | cut -f5,8 | sort | paste -sd' ' - | tr '\t' :)" "knowledge:- scenarios:11 wave:-"
rm $J/usage* $J/costs.json; rm -r "$HOME/.claude" "$HOME/.codex"; cp "$tmp/hub.json" "$tmp/hub.kept"; make <<'P'
# The name fix/a had a pull request, closed 3 hours ago. Since then somebody uses it again.
claude(repo, "L1", "# Orchestrator Playbook", [("trunk", "claude-opus-5-6", 0, 0, 0, 0, M)], h=9)
claude(repo, "L1", "x", [("fix/a", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="old", meta=dict(worktreePath="/w"), h=8)
json.dump(dict(day=ago(9), prs={"1": dict(branch="fix/a", state="MERGED", to=ago(3), body="Fixes #11, closes #99999999999999999999999")}, issues={"11": dict(state="CLOSED", stateReason="COMPLETED")}), open(os.environ["T"] + "/hub.json", "w"))
P
use collect; use sum; ok "$T0 a number that no issue can have"  "$(cost '[.finished, .top[0].written]')" '[1,2000000]'
make <<'P'
hub = json.load(open(os.environ["T"] + "/hub.json")); hub["prs"]["7"] = dict(branch="fix/a", state="OPEN", body="closes #17"); json.dump(hub, open(os.environ["T"] + "/hub.json", "w"))
lead = "# Orchestrator Playbook"; claude(repo, "L2", lead, [("trunk", "claude-opus-5-6", 0, 0, 0, 0, M)], h=2)
claude(repo, "L2", "x", [("fix/a", "claude-opus-5-6", 0, 0, 0, 0, M), ("trunk", "claude-opus-5-6", 0, 0, 0, 0, M), ("fix/z", "claude-opus-5-6", 0, 0, 0, 0, M), ("trunk", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="new", meta=dict(worktreePath="/w"), h=2)
P
use collect; use sum; ok "$T0 a branch name used again is another pull request" "$(cost '[.finished, .top[0].written, .top[0].prs]')" '[1,2000000,[1]]'
ok "$T0 back on the base: for the next branch, or the last" "$(awk -F'\t' '$2 == "L2/new" {print $7, $15}' $J/usage.tsv | paste -sd' ' -)" "fix/a 1000000 fix/z 3000000"
make <<'P'
claude(wt + "fix-1", "E1", "x", [("HEAD", "claude-opus-5-6", 0, 0, 0, 0, M), ("HEAD", "claude-opus-5-6", 0, 0, 0, 0, -1)], h=8)
claude(wt + "fix-2", "E2", "x", []); open(home + "/.claude/projects/" + re.sub("[^A-Za-z0-9]", "-", wt + "fix-2") + "/E2.jsonl", "w").write('{"type": "summary"}\n{"ty')
codex(wt + "gate-1", "C9", dict(input_tokens=M, output_tokens=0)); d = home + "/.codex/sessions/" + time.strftime("%Y/%m/%d") + "/rollout-C9.jsonl"
open(d, "a").write(json.dumps(dict(type="turn_context", timestamp=ago(3), payload=dict(model="gpt-6.1-sol"))) + "\n" + json.dumps(dict(type="event_msg", timestamp=ago(3), payload=dict(type="token_count", info=dict(total_token_usage=dict(input_tokens=3 * M, output_tokens=M))))) + "\n")
P
use collect; ok "$T0 an answer without numbers: that part is unknown" "$(awk -F'\t' '$2 == "E1" {print $10, $15}' $J/usage.tsv | paste -sd' ' -)" "claude-opus-5-6 1000000 - -"
ok "$T0 two models in one session, each its own"      "$(awk -F'\t' '$2 == "C9" {print $10, $11, $15}' $J/usage.tsv | paste -sd' ' -)" "gpt-6.3-astra 1000000 0 gpt-6.1-sol 2000000 1000000"
echo 'claude(wt + "fix-2", "E2", "x", [("HEAD", "claude-opus-5-6", 0, 0, 0, 0, M)])' | make; use collect
ok "$T0 read too early: read again when it says whose it is" "$(grep -c '	E2	' $J/usage.tsv)" 1
make <<'P'
lead = "# Orchestrator Playbook"; claude(repo, "L5", lead, [("trunk", "claude-opus-5-6", 0, 0, 0, 0, M)], h=100)
claude(repo, "L5", "x", [("worktree-w", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="w", meta=dict(worktreePath="/w"), h=100); claude(repo, "L5", "x", [("trunk", "claude-opus-5-6", 0, 0, 0, 0, M)], sub="h", h=100)
json.dump(dict(day=ago(200), prs={"21": dict(branch="worktree-w", state="CLOSED", to=ago(50), body="closes #31, closes #32")}, issues={"11": dict(state="CLOSED", stateReason="COMPLETED"), "31": dict(state="CLOSED", stateReason="COMPLETED"), "32": dict(state="CLOSED", stateReason="COMPLETED", closedAt=ago(60))}), open(os.environ["T"] + "/hub.json", "w"))
P
use collect; use sum; a="$(cost '[.finished, .lost_prs]')"; jq '.prs["21"].state = "MERGED"' "$tmp/hub.json" > "$tmp/s" && mv "$tmp/s" "$tmp/hub.json"; use sum
ok "$T0 closed, then opened again and merged; its other issue was closed before" "$a $(cost '[.finished, .lost_prs, (.top[] | [.issue, .written])]')" '[1,[21]] [2,[],[11,4000000],[31,1500000]]'
for _ in 1 2 3 4; do python3 .team/usage.py report > /dev/null 2>&1 & done; wait; use sum; ok "$T0 several at once" "$? $(cut -f1,2,7,10 $J/usage.tsv | sort | uniq -d | wc -l | tr -d ' ') $(cost .finished)" "0 0 2"
cp "$tmp/hub.kept" "$tmp/hub.json"
cp $J/costs.json "$tmp/kept"; : > "$tmp/gh-down"; use sum; rc=$?
ok "$T0 GitHub is away: the last numbers stay, and it says so" "$rc $(cmp $J/costs.json "$tmp/kept" && echo same) $(grep -c 'no network' "$tmp/out")" "1 same 1"
run; ok "$T0 and the gate goes on"                    "$? $(grep -c 'what the agents used is not known: .*no network' "$tmp/out")" "0 1"
rm "$tmp/gh-down"; run; ok "$T0 not asked again at each wake" "$(grep -c 'not known' "$tmp/out") $(cmp $J/costs.json "$tmp/kept" && echo same)" "0 same"
touch -t 202001010000 $J/usage.last; run; ok "$T0 but a few times a day" "$(cmp -s $J/costs.json "$tmp/kept"; echo $?)" 1
rm $J/usage.tsv; echo '{' > $J/usage-seen.json; use report; ok "$T0 lost: read again from the start" "$? $(grep -c . $J/usage.tsv)" "0 13"
.team/gate_runner.sh --costs > "$tmp/out" 2>&1; ok "$T0 by hand"     "$? $(grep -c 'finished issue' "$tmp/out")" "0 2"
rm -rf "$HOME/.claude" "$HOME/.codex" $J/usage* $J/costs.json; use report; ok "$T0 nothing yet: it says so"   "$? $(head -1 "$tmp/out")" "0 last 7 days: 0 agent runs, 0 finished issue(s)"
}
case "$1" in verdicts|limits|waits|packet|hidden|wake|times|race|night|morning|alone|queue|order|land|train|solo|broken|lore|mend|costs) "$1" ;; config) configs ;; *) echo "unknown group: $1" >&2; exit 2 ;; esac
exit "$failed"
