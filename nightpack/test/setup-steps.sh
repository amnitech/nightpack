#!/usr/bin/env bash
# setup-steps.sh — can an installation skip a step, close one on nothing, or go on when something changed under it?
# And does prove.py tell good checks from bad ones? Hermetic: scratch repos, no network, no model.
# Usage: bash nightpack/test/setup-steps.sh [doors | proof]   (default: both, in parallel)
set -uo pipefail
if [ $# = 0 ]; then
	out="$(mktemp -d)"; for g in doors proof; do bash "$0" "$g" > "$out/$g" 2>&1 & eval "$g=$!"; done; rc=0
	wait "$doors" || rc=1; wait "$proof" || rc=1; cat "$out/doors" "$out/proof"
	[ "$rc" = 0 ] && echo "SETUP-STEPS PASS" || echo "SETUP-STEPS FAIL"; exit "$rc"
fi
KIT="$(cd "$(dirname "$0")/.." && pwd)"; tmp="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t PYTHONDONTWRITEBYTECODE=1 HOME="$tmp"
failed=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s\n      got      %s\n      expected %s\n' "$1" "$2" "$3"; failed=1; sed 's/^/      | /' "$tmp/out" | tail -12; fi; }
said() { grep -c -- "$1" "$tmp/out"; }
B=.team/.bootstrap
s() { python3 "$KIT/core/steps.py" . "$@" > "$tmp/out" 2>&1; }
no() { local name="$1" why="$2"; shift 2; s "$@"; ok "$name" "$? $(said "$why")" "1 1"; }
to() { python3 "$KIT/test/lib/ready.py" . "$1" > "$tmp/out" 2>&1 || ok "ready.py $1" "$?" 0; }   # everything done, up to this step
edit() { python3 -c 'import json, sys; p = sys.argv[1]; d = json.load(open(p)); exec(sys.argv[2]); json.dump(d, open(p, "w"))' "$B/$1.json" "$2"; }
fresh() { git init -q -b main "$tmp/$1" 2>/dev/null; cd "$tmp/$1" || exit 1; echo x > app.py; git add .; git commit -qm base; }

# the campaign of the first tests, from the owner's yes to the plan of the loop
first() {
echo '{"by": "m", "read": "x", "plan": "'"$(sha256sum "$B/plan.json" | cut -d' ' -f1)"'", "holes": [{"what": "a finer way", "answer": "x", "open": true}]}' > "$B/attack.json"; cp "$B/attack.json" "$tmp/a"
no "the critic finds something: back it goes" 'Send the step' done attack; no "the same plan is not a second reading" 'Send the step' done attack
s back plan "a hole"; edit plan 'd["cost"] = "less"'; s done plan; edit attack "d['plan'] = '$(sha256sum "$B/plan.json" | cut -d' ' -f1)'"; s done attack; ok "what is open after two is for the owner" "$?" 0
no "who must have seen it" 'reads them before answering' approve yes "tests, yes"
s next; ok "it is printed for them" "$(said 'open    a finer way')" 1; s approve yes "tests, yes"; ok "and the yes says so" "$(jq -r '.knowing[0]' "$B/approval.json")" "a finer way"
s next; ok "a tester comes next, not a builder" "$(said 'who     tester')" 1
git worktree add -q ../first -b nightpack-tests; ( cd ../first; mkdir test; echo 'grep -qx x app.py' > test/t.sh; git add .; git commit -qm tests )
built() { python3 - "$(cd ../first; pwd)" "$(git -C ../first rev-parse HEAD)" > "$B/build.json" <<'P'
import json, sys
print(json.dumps({"tree": sys.argv[1], "commit": sys.argv[2], "test_cmd": "bash test/t.sh", "written": [{"path": "test/t.sh", "why": "the app"}], "probes": [{"part": "the app", "file": "app.py", "find": "x", "replace": "y", "cmd": "bash test/t.sh"}]}))
P
}
built; edit build 'd["probes"][0]["part"] = "something else"'; no "a part without a line that breaks" 'no line of app.py to break' done build
edit build 'd["found"] = [{"part": "the app", "what": "it says y"}]'; s done build; ok "unless the product is wrong there, and it is said" "$?" 0; s back build "again"
( cd ../first; echo z >> app.py; git commit -qam "and a repair" ); built; no "a change that nobody named" 'also changes app.py' done build
edit build 'd["written"].append({"path": "app.py", "why": "a repair"})'; no "nor a repair on the side" 'with the owner.s yes' done build
git -C ../first reset -q --hard HEAD^; built; s done build; ok "tests, and nothing else" "$?" 0
first_prove() { python3 "$KIT/core/prove.py" . --tests > "$tmp/out" 2>&1; }
echo '{"made_by": "me"}' > "$B/verify.json"; no "nobody says himself that they are good" 'writes this file' done verify
( cd ../first; echo true > test/t.sh; git commit -qam blind ); built; s done build; first_prove; ok "a test that sees nothing" "$? $(said 'still passes when the line is broken')" "1 1"; no "is not proven" 'not proven' done verify
s back build "it sees nothing"; git -C ../first reset -q --hard HEAD^; built; edit build 'd["probes"][0]["cmd"] = "bash test/t.sh || { echo SyntaxError: x; exit 1; }"'; s done build; first_prove; ok "nor does a line that does not compile" "$? $(said 'does not compile')" "1 1"
s back build "it does not compile"; built; s done build; first_prove; s done verify; ok "one that turns red is" "$?" 0
PYTHONPATH="$KIT/core" python3 -c 'import steps
print(*[int(bool(steps.RUNNER.search(n) or not steps.A_TEST.search(n))) for n in ("vitest.config.ts", "pytest.ini", "tsconfig.test.json", "package.json", "test/a.js", "src/a.test.ts", "tests/test_a.py")])' > "$tmp/out"; ok "what declares the runner is named to the owner, tests are not" "$(cat "$tmp/out")" "1 1 1 1 0 0 0"
s next; ok "the owner merges, then it goes on" "$(said 'merges nightpack-tests')" 1; no "no loop starts from that" 'no loop yet' ready
no "not before they are merged" 'merges them first' back survey-tests "merged"; git push -q origin nightpack-tests:main; no "not before this checkout has them" 'lacks 1 commits' back survey-tests "merged"
git merge -q --ff-only nightpack-tests; s back survey-tests "merged"; s next; ok "the readers of tests and code look again" "$(said '^survey-') $(said 'back    merged') $(said 'a finer')" "2 2 0"
git worktree remove --force ../first
}

doors() {
fresh r; git init -q --bare "$tmp/r.git"; git remote add origin "$tmp/r.git"; git push -q origin main; git remote set-head origin main
git commit -q --allow-empty -m ahead; git push -q origin main; git reset -q --hard HEAD^; no "a checkout older than GitHub" 'lacks 1 commits' begin; git merge -q --ff-only origin/main
git worktree add -q ../linked HEAD; cd ../linked; no "a linked worktree" 'begin in the main checkout' begin; cd ../r; git worktree remove ../linked; no "nothing has begun" 'no installation has begun' next
s begin; ok "it begins, and git sees nothing"        "$? $(git status --porcelain | wc -l | tr -d ' ')" "0 0"
s next; ok "first the person, alone"                 "$(grep -c '^[a-z]' "$tmp/out") $(said '^intent')" "1 1"
no "no step on an empty file" 'intent.json' done intent
no "nor before its turn" 'comes after survey-code' done picture
to intent; s next; ok "then four readers at once, with their questions" "$(said '^survey-') $(said 'at the same time') $(said '  asked ')" "4 4 19"
to survey-ways; python3 - "$B" <<'P'
import json, sys
json.dump({"claims": [{"question": q, "says": "x", "status": "read", "source": "/etc/hostname"} for q in ("rules", "habits", "skills", "private")]}, open(sys.argv[1] + "/survey-ways.json", "w"))
P
no "outside the repo, when the owner said no" 'did not say it may be read' done survey-ways
edit survey-ways 'd["claims"] = d["claims"][:1]; d["claims"][0].update(source="nowhere.md:3")'; no "a source that does not exist" 'does not exist' done survey-ways
edit survey-ways 'd["claims"][0].update(source="app.py:9")'; no "a line that is not there" 'has no line 9' done survey-ways; edit survey-ways 'd["claims"][0].update(source=["app.py:1", "app.py"])'; no "a question nobody answered" 'no answer to: habits, skills, private' done survey-ways
edit survey-ways 'd["claims"][0].update(status="told", source="")'; no "a claim from nowhere" 'where does it come from' done survey-ways
edit survey-tests 'd["probes"] = [{"file": "app.py", "find": "zz", "replace": "y", "cmd": "true"}]'; no "a line to break that is not there" 'is 0 times in app.py' done survey-tests
to survey-ways; edit survey-code 'd["claims"][0].update(status="unknown")'; s done survey-code
sha() { sha256sum "$B/$1.json" | cut -d' ' -f1; }; cp "$KIT/test/fixtures/example-findings.json" "$B/findings.json"; echo "{\"findings\": \"$(sha findings)\", \"contradictions\": [], \"unknown\": []}" > "$B/picture.json"
no "what a reader does not know is not lost on the way" 'code/parts' done picture
to picture; s back proof x; echo '{"made_by": "me"}' > "$B/proof.json"; no "a proof written by hand" 'prove.py writes this file' done proof
to proof; echo changed > "$B/base-1.log"; s next; ok "nor holds one whose output changed" "$(said '^proof')" 1; touch "$B/proof.json"; no "or can be closed again" 'gone or changed' done proof
to proof; s back proof "again"; no "sent back, the same old file does not close it" 'do it again' done proof
to proof; edit proof 'd["runs"] = d["runs"][:3]'; no "proven, and not all of it was tried" 'was not tried: earlier, probes, repaired' done proof
to proof; edit proof 'd["runs"][5]["exit"] = 1'; no "proven, against its own runs" 'say otherwise' done proof
to plan; for c in "a merge above the ceiling|d[\"merging\"] = \"1\"|further than what the owner" "no promise|d[\"promises\"] = []|promises: at least 1" "no pause to try|d[\"promises\"] = [p for p in d[\"promises\"] if p[\"id\"] != \"pause\"]|.pause. is missing" "no example and no reason|del d[\"few_examples\"]|five real issues"; do
	IFS='|' read -r name how why <<< "$c"; to plan; edit plan "$how"; no "a plan with $name" "$why" done plan; done
to proof; edit intent 'd["never"] = [{"what": "touch the live database"}]'; s done intent; s next; ok "the owner adds something: all of it is done again" "$(said '^survey-')" 4
to plan; cp "$B/plan.json" "$tmp/p"; edit proof 'd["verdict"] = "not proven"; d["why"] = ["red"]'; s done proof; no "checks that prove nothing: no loop" 'loop must be tests-first' done plan
edit plan 'd["loop"] = "tests-first"'; no "a campaign says what each test is for" 'campaign: at least 1' done plan
edit plan 'd["promises"] = []; d["campaign"] = [{"part": "a", "file": "app.py", "should": x, "source": "the owner"} for x in ("x", "y")]'; no "two promises under one name" 'have the same part' done plan
edit plan 'd["promises"] = []; d["campaign"] = [{"part": "the app", "file": "app.py", "should": "say x", "source": "the owner"}]'; s done plan; ok "but a campaign that adds tests" "$?" 0
first
to plan
edit proof 'd["verdict"] = "proven"; d["why"] = []; d["probes"] = [{"noticed": True, "file": "app.py"}, {"noticed": False, "file": "pay.py", "why": "still passes"}]'; s done proof; no "a hole the proof found is in the plan" 'pay.py is missing' done plan
cp "$B/plan.json" "$tmp/p2"; edit plan 'd["loop"] = "off"; d["promises"] = []; d["uncovered"] = [{"what": "pay.py", "would_cover": "x"}]'; s done plan; ok "off needs no promise" "$?" 0; cp "$tmp/p2" "$B/plan.json"
to intent; edit intent 'd["never"] = [{"what": "live db"}]; d["mode"] = "thorough"; d["ceiling"] = "1"'; s done intent
for f in survey-code survey-tests survey-machines survey-ways picture proof; do touch "$B/$f.json"; s done $f; done
edit plan 'd["loop"] = "on"; d["rules"] = [{"what": "x", "strength": "told", "how": "x", "never": "live db"}]; d["uncovered"] = [{"what": "pay.py", "would_cover": "x"}]'; no "what must never happen, only written down" 'telling an agent is not enough' done plan
edit plan 'd["rules"][0]["strength"] = "blocked"'; s done plan; ok "blocked by a hook: fine" "$?" 0
edit plan 'd["merging"] = "1"'; no "nothing merges alone without a proven part" 'earned by a part' done plan
for l in part-1-1 part-1-1-repaired base-3; do echo $l > "$B/$l.log"; done
edit proof "import hashlib; d['probes'] = [dict(d['probes'][0], find='x', replace='y', noticed=True)]; d['parts'] = [{'name': 'the app', 'paths': ['app.py', 't/*'], 'files': 1, 'proven': True, 'why': ''}, {'name': 'the shop', 'paths': ['shop/*'], 'files': 3, 'proven': False, 'why': 'nothing broken'}]; d['runs'] += [{'name': l, 'log': l + '.log', 'log_sha': hashlib.sha256(open('$B/' + l + '.log', 'rb').read()).hexdigest(), 'exit': 0} for l in ('base-3', 'part-1-1-repaired', 'part-1-1')]"
no "a part that let its break through" 'its own runs say otherwise' done proof; edit proof 'd["runs"][-1]["exit"] = 1'; s done proof; ok "one that stopped it" "$?" 0
touch "$B/plan.json"; no "merging needs a night" 'needs a night run' done plan; edit proof 'd["settings"]["AUTOTEAM_NIGHTLY_CMD"] = "true"'; s done proof; touch "$B/plan.json"
no "the plan says what still waits" 'waits: the shop is missing' done plan
edit plan 'd["merging"] = "all"; d["waits"] = [{"what": "the shop: nothing was broken there"}]'; no "all needs a night" 'further than what the owner' done plan
edit plan 'd["merging"] = "1"'; s done plan; ok "then that part merges alone" "$?" 0
PYTHONPATH="$KIT/core" python3 -c 'import steps; s = steps.Setup("."); s.load(); print(s.merges())' > "$tmp/out"; ok "and no other" "$(cat "$tmp/out")" "{'AUTOTEAM_AUTOMERGE': '1', 'AUTOTEAM_MERGE_PATHS': 'app.py t/*'}"
PYTHONPATH="$KIT/core" python3 -c 'import steps, json; s = steps.Setup("."); s.load(); print(json.loads(s.breaks()))' > "$tmp/out"; ok "its break is kept for the nights" "$(cat "$tmp/out")" "[{'file': 'app.py', 'find': 'x', 'replace': 'y', 'part': 'the app'}]"
edit intent 'd["mode"] = "fast"'; for f in intent survey-code survey-tests survey-machines survey-ways picture proof; do touch "$B/$f.json"; s done $f; done; touch "$B/plan.json"; no "not after a fast setup" 'in a thorough setup' done plan
to plan; echo '{"by": "m", "read": "x", "plan": "old", "holes": []}' > "$B/attack.json"; no "an attack on another plan" 'another version' done attack
echo "{\"by\": \"m\", \"read\": \"x\", \"plan\": \"$(sha plan)\", \"holes\": [{\"what\": \"a hole\", \"answer\": \"\", \"open\": true}]}" > "$B/attack.json"; no "a hole without an answer" 'answer missing' done attack
edit attack 'd["holes"][0]["answer"] = "later"'; no "a hole left open" 'still open' done attack
to attack; no "no agent approves" 'only the owner' done approval; no "maybe is not yes" 'only a yes' approve maybe later; to approval; edit plan 'd["cost"] = "more"'; s status; ok "the plan moves after the yes: no yes any more" "$(grep -c 'to do again' "$tmp/out") $(said 'approval .*to do again')" "3 1"
printf 'AUTOTEAM_AUTOMERGE="0"\n' > .team/autoteam.config.sh; git add .; git commit -qm setup; git push -q origin main; to build; echo 'AUTOTEAM_AUTOMERGE="1"' > .team/autoteam.config.sh; git commit -qam merging; edit build "d['commit'] = '$(git rev-parse HEAD)'; d['config'] = '$(sha256sum .team/autoteam.config.sh | cut -d' ' -f1)'"; no "the config merges more than the plan" "was planned" done build
git reset -q --hard origin/main; to build; printf 'AUTOTEAM_AUTOMERGE="0"\nAUTOTEAM_VALIDATE_CMD="make lint"\n' > .team/autoteam.config.sh; git commit -qam lint; edit build "d['commit'] = '$(git rev-parse HEAD)'; d['config'] = '$(sha256sum .team/autoteam.config.sh | cut -d' ' -f1)'"; no "the gate runs something else than what was proven" "was proven" done build
git reset -q --hard origin/main; to build; echo x > left.txt; touch "$B/build.json"; no "something not committed" 'not the last one' done build; rm left.txt; to build; git rm -q app.py; git commit -qm "too much"; edit build "d['commit'] = '$(git rev-parse HEAD)'"; no "the setup takes a file away and does not say so" 'also changes app.py' done build; git reset -q --hard origin/main; to verify; edit verify 'd["promises"][0]["result"] = "it should"'; no "a promise that should hold" 'does not hold' done verify
edit verify 'd["promises"] = []'; no "a promise nobody tried" 'promises: at least 1' done verify; no "not finished: not ready" 'verify' ready
to verify; : > "$B/verify/pause.txt"; s next; ok "a proof that is emptied afterwards" "$(said '^verify')" 1; touch "$B/verify.json"; no "is no proof" 'with the output' done verify
to verify; s ready; ok "all of it: ready, and how far" "$? $(cat "$tmp/out")" "0 ready: merging=0 loop=on mode=fast"
again() { cp "$B/proof.json" "$B/again.json"; edit again "d['at'] += 10 ** 9; d['commit'] = '$(git rev-parse HEAD)'; $1"; }
echo y > app.py; git commit -qam "the product goes on"; git push -q origin main; no "the repo moved: tried again first" 'moved since the proof (app.py)' ready
again pass; s ready; ok "tried again: ready, with the same yes"       "$?" 0
again 'd["probes"][0]["noticed"] = False; d["probes"].append(dict(d["probes"][0], file="b.py", noticed=True))'; no "tried again, and it sees less" 'less than what the owner' ready
again 'd["settings"] = {"AUTOTEAM_VALIDATE_CMD": "other"}'; no "tried again with other commands" 'other settings' ready
again 'd["verdict"] = "not proven"; d["why"] = ["red"]'; no "tried again, and it fails" 'not proven any more: red' ready; again pass
edit again 'd["at"] -= 8 * 86400 * 10 ** 9'; edit proof 'pass'; mv "$B/again.json" "$tmp/a"; python3 - "$B/run.json" <<'P'
import json, os, sys, hashlib
d = os.path.dirname(sys.argv[1]); p = json.load(open(d + "/proof.json")); p["at"] -= 8 * 86400 * 10 ** 9; json.dump(p, open(d + "/proof.json", "w"))
P
touch "$B/proof.json"; s done proof; no "a new date on an old proof changes nothing" 'not finished' ready; rm -f "$B/again.json"
git reset -q --hard HEAD^; git push -qf origin main; to verify
echo '# mine' >> .team/autoteam.config.sh; git commit -qam mine; git push -q origin main; no "the setup was edited on its way" 'as it is now' ready; git reset -q --hard HEAD^; git push -qf origin main; to verify
echo '# mine' >> .team/autoteam.config.sh; no "the config was edited since" 'as it is now' ready
git reset -q --hard origin/main; to verify; for _ in 1 2 3 4; do s back verify "they disagree"; to verify; done; s next; s back verify "still"; s next; ok "sent back for ever: a person" "$? $(said 'ask the owner')" "3 1"
to attack; edit plan 'd["skills"] = [{"name": "no-such-skill", "when": "x"}]'; no "a skill that does not exist" 'no skill named' done plan
edit plan 'd["skills"] = [{"name": "dev-workflow", "when": "a bug"}]; d["habits"] = [{"rule": "short titles", "evidence": "28 of 30"}]'; s done plan; no "no profile before the owner's yes" 'has not said yes' profile .
edit attack "d['plan'] = '$(sha256sum "$B/plan.json" | cut -d' ' -f1)'"; s done attack; s approve yes 'go'; s profile .; ok "the profile comes from the plan" "$? $(grep -c 'dev-workflow.: a bug' .team/profile.md) $(grep -c 'short titles _(28 of 30)' .team/profile.md)" "0 1 1"; git checkout -q .team/profile.md
to build; git rm -q app.py; git commit -qm "takes one away"; edit build "d['commit'] = '$(git rev-parse HEAD)'; d['written'].append({'path': 'app.py', 'why': 'old', 'removed': True})"; s done build; ok "a file taken away, and said" "$?" 0
edit build "d['written'].append({'path': '.team/profile.md', 'why': 'x', 'removed': True})"; no "said to be removed, and still there" 'said to be removed' done build; git reset -q --hard HEAD^
to verify; for how in 'd["result"] = "does not hold"' 'd["commit"] = "another"' 'd["made_by"] = "me"'; do cp "$B/verify/doer.txt" "$tmp/d"; python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(d, open(sys.argv[1], "w"))' "$B/verify/doer.txt" "$how"; no "a doer nobody saw do it: $how" 'promise doer' done verify; cp "$tmp/d" "$B/verify/doer.txt"; done
to verify; echo more >> .team/profile.md; git commit -qam own; edit build "d['commit'] = '$(git rev-parse HEAD)'; d['written'] = [{'path': '.team/profile.md', 'why': 'x'}]"; no "a profile that the owner did not read" 'not what the plan says' done build; git reset -q --hard HEAD^
to intent; echo '{"claims": 3, "probes": 4}' > "$B/survey-code.json"; no "a file that holds something else" 'claims' done survey-code
echo '{' > "$B/run.json"; no "a damaged state" 'is damaged' next
}

proof() {
mkdir "$tmp/bin"; printf '#!/usr/bin/env bash\ncat > /dev/null; echo "VERDICT: PASS"\n' > "$tmp/bin/reviewer"; chmod +x "$tmp/bin/reviewer"
# a repo whose test adds two numbers, and whose checks read everything
make() {  # name, validate command
	git init -q --bare "$tmp/$1.git" 2>/dev/null; fresh "$1"; printf 'add() { echo $(( $1 + $2 )); }\n' > add.sh; printf 'half() { echo $(( $1 / 2 )); }\n' > half.sh
	echo '. ./add.sh; [ "$(add 2 3)" = 5 ] || { echo "FAIL add"; exit 1; }' > t.sh; git add .; git commit -qm code; git remote add origin "$tmp/$1.git"; git push -q origin main
	mkdir -p "$B"; echo '*' > "$B/.gitignore"; python3 - "$KIT/test/fixtures/example-findings.json" "$2" "$tmp/bin" > "$B/findings.json" <<'P'
import json, sys
f = json.load(open(sys.argv[1])); f.update(validate_cmd=sys.argv[2], prepare_cmd="", path_prepend=sys.argv[3], worktree_prefix="wt"); f["inventory"]["validator"]["resolved_cmd"] = "reviewer"; print(json.dumps(f))
P
	probes '[{"file": "add.sh", "find": "$1 + $2", "replace": "$1 - $2", "cmd": "bash t.sh"}, {"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "bash t.sh"}]'
}
probes() { echo "{\"claims\": [], \"probes\": $1}" > "$B/survey-tests.json"; }
prove() { python3 "$KIT/core/prove.py" . "$@" > "$tmp/out" 2>&1; }
p() { python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$B/proof.json" "$1"; }
make good 'bash t.sh'; prove; ok "good checks: proven"   "$? $(p 'd["verdict"], d["earlier"], [x["noticed"] for x in d["probes"]]')" "0 ('proven', True, [True, False])"
ok "the line no test sees is named"                  "$(said 'not covered: half.sh')" 1
ok "nothing is left behind, in the repo or beside it" "$(git status --porcelain | wc -l | tr -d ' ') $(git worktree list | wc -l | tr -d ' ') $(git log --all --oneline | wc -l | tr -d ' ') $(ls -d ../wt-* 2>/dev/null | wc -l | tr -d ' ')" "0 1 2 0"
ok "and it can be closed as it is"                    "$(python3 - "$KIT" "$PWD" <<'P'
import sys; sys.path.insert(0, sys.argv[1] + "/core"); import steps
print(len(steps.Setup(sys.argv[2]).check_proof(steps.Setup(sys.argv[2]).read("proof"))))
P
)" 6
ok "every run left its output"                       "$(ls $B/proof | paste -sd' ' -)" "base-1.log base-2.log earlier.log probes.log repaired.log reviewer.log reviewer.log.err"
prove --times 3; ok "three times when asked"         "$(p '[r["name"] for r in d["runs"]].count("base-3")')" 1
edit findings 'd["parts"] = [{"name": "sums", "paths": ["add.sh"]}, {"name": "halves", "paths": ["half.sh"]}, {"name": "tests", "paths": ["test/*"]}, {"name": "a", "paths": ["ad*"]}]'
prove; ok "a fast proof gives no rights"              "$(p 'd["parts"]')" "[]"
prove --times 3; ok "a thorough one, part by part"    "$? $(p '[x["proven"] for x in d["parts"]]') $(said '^part-1-1  *exit 1')" "0 [False, False, False, False] 0"
ok "each says why not"                               "$(p '[x["why"][:23] for x in d["parts"]][1:]')" "['a break in half.sh is n', 'no line of it was broke', 'it shares files with su']"
edit findings 'del d["parts"][3]'; prove --times 3; ok "a file belongs to one part only" "$(p '[x["proven"] for x in d["parts"]]') $(said '^part-1-1  *exit 1')" "[True, False, False] 1"
make apart 'bash t.sh && bash u.sh'; echo '. ./half.sh; [ "$(half 8)" = 4 ]' > u.sh; git add .; git commit -qm more; git push -q origin main; edit findings 'd["validate_cmd"] = "bash t.sh"; d["parts"] = [{"name": "halves", "paths": ["half.sh"]}, {"name": "sums", "paths": ["add.sh"]}]'
probes '[{"file": "add.sh", "find": "$1 + $2", "replace": "$1 - $2", "cmd": "bash t.sh"}, {"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "bash u.sh"}]'
prove --times 3; ok "a test that the checks do not run proves nothing" "$? $(p '[x["proven"] for x in d["parts"]]') $(said 'let it through (part-1-1.log)')" "0 [False, True] 1"
probes '[{"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "bash u.sh"}, {"file": "add.sh", "find": "$1 + $2", "replace": "$1 - $2", "cmd": "bash t.sh"}]'
prove --times 3; ok "whatever comes first"            "$? $(p '[x["proven"] for x in d["parts"]], d["earlier"]')" "0 ([False, True], True)"
make python 'python3 t.py'; unset PYTHONDONTWRITEBYTECODE; printf 'def f(a, b):\n    return a - b\n\ndef g(a, b):\n    return a - b - 1\n' > m.py; printf 'import m\nassert m.f(3, 1) == 2\nassert m.g(3, 1) == 1\n' > t.py; git add m.py t.py; git commit -qm py; git push -q origin main
edit findings 'd["parts"] = [{"name": "m", "paths": ["m.py", "test/*"]}]'
probes '[{"file": "m.py", "find": "a - b\n\n", "replace": "a + b\n\n", "cmd": "python3 t.py"}, {"file": "m.py", "find": "a - b - 1", "replace": "a + b - 1", "cmd": "python3 t.py"}, {"file": "m.py", "find": "b - 1", "replace": "b - 2", "cmd": "python3 t.py"}]'
prove --times 3; ok "a language that keeps what it compiled" "$? $(p '[x["noticed"] for x in d["probes"]], d["parts"][0]["proven"]')" "0 ([True, True, True], True)"; export PYTHONDONTWRITEBYTECODE=1
make noisy "n=\$(cat $tmp/count 2>/dev/null || echo 0); echo \$((n+1)) > $tmp/count; [ \$n != 1 ] || { echo 'FAIL sometimes 12ms'; exit 1; }"; prove; ok "not the same answer twice" "$? $(said 'same answer twice: FAIL sometimes')" "1 1"
make red 'bash t.sh; echo "FAIL old one"; exit 1'; prove; ok "red as it is: not proven" "$? $(said 'fail on origin/main as it is: FAIL old one')" "1 1"
make last 'git diff --name-only HEAD~1 | grep -q sh$ || exit 0; bash t.sh'; prove; ok "checks that only read the last commit" "$? $(p 'd["earlier"]') $(said 'in an earlier commit of the branch, its own test sees it')" "1 False 1"
make blind true; probes '[{"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "bash t.sh"}]'; prove; ok "no test notices anything" "$? $(said 'no test was shown to notice')" "1 1"
make lacks 'no-such-tool'; prove; ok "a tool cron does not find" "$? $(said 'does not exist where the gate runs')" "1 1"
make slow 'sleep 30'; edit findings 'd["gate_timeout_seconds"] = 1'; prove; ok "checks that never end" "$? $(said 'do not finish in 1 seconds')" "1 1"
make mute 'bash t.sh'; edit findings 'd["inventory"]["validator"]["resolved_cmd"] = "false"'; prove; ok "a reviewer that does not answer" "$? $(said 'reviewer does not answer')" "1 1"
edit findings 'd["inventory"]["validator"]["resolved_cmd"] = "bash -c \"cat > /dev/null; echo VERDICT: PASS >&2\""'; prove; ok "nor one that only says so in its log" "$? $(said 'reviewer does not answer')" "1 1"
make lint 'grep -q add add.sh'; edit findings 'd["prepare_cmd"] = "mkdir .deps"'; prove; ok "checks without the tests, and a setup that runs once" "$? $(p 'd["earlier"]') $(said 'and the checks let it through')" "1 False 1"
make env '[ "$RATE" = 5 ] && bash t.sh'; edit findings 'd["prepare_cmd"] = "export RATE=5"'; probes '[{"file": "add.sh", "find": "$1 + $2", "replace": "$1 - $2", "cmd": "[ \"$RATE\" = 5 ] && bash t.sh"}]'; prove; ok "what the setup exports, the tests see" "$?" 0
make hooks 'bash t.sh'; edit findings 'd["prepare_cmd"] = "git config core.hooksPath evil; git tag evil"'; prove; ok "what the setup does to git stays in the copy" "$? $(git config core.hooksPath) $(git tag | wc -l | tr -d ' ')" "0  0"
make full 'bash t.sh'; edit findings 'd["validate_full_cmd"] = "true"'; prove; ok "the checks for risky changes, weaker than the others" "$? $(said 'let it through (earlier-full.log)')" "1 1"
make strict 'bash t.sh'; edit findings 'd["prepare_cmd"] = "mkdir -p sub; cd sub; set -e; cd .."'; prove; ok "a setup that stops at the first failure" "$?" 0
make failing 'bash t.sh'; edit findings 'd["prepare_cmd"] = "set -e; grep -q [+] add.sh; true"'; prove; ok "a setup that fails with the break is not a test that sees it" "$? $(said 'not set up')" "1 1"
make light 'bash t.sh'; edit findings 'd["validate_light_cmd"] = "true"'; prove; ok "light checks that check nothing" "$? $(said 'check nothing')" "1 1"
# one test of three is red before anything starts
make old 'python3 .team/known_red.py web -- bash j.sh && test -e add.sh'
cat > j.sh <<'P'
. ./add.sh; . ./half.sh; c() { echo "<testcase classname='m' name='$1'>$2</testcase>"; }; bad() { [ "$1" = "$2" ] || { echo "<failure/>"; touch .red; }; }
{ echo "<testsuite>"; c old "$(bad 1 2)"; c add "$(bad "$(add 2 3)" 5)"; c half "$(bad "$(half 8)" 4)"; echo "</testsuite>"; } > "$KNOWN_RED_REPORT"; [ ! -e .red ] || { rm .red; exit 1; }
P
git add j.sh; git commit -qm tests; git push -q origin main; prove
ok "a test that was red before: listed, and the others still count" "$? $(jq -c '.web' "$B/known-red.json") $(jq -r .known_red.count "$B/proof.json") $(said '^earlier  *exit 1')" '0 {"failed":{"m > old":1},"ran":3} 1 1'
cp "$B/known-red.json" "$tmp/list"; echo '{}' > "$B/known-red.json"; prove --again; ok "a list that somebody changed" "$?" 1; cp "$tmp/list" "$B/known-red.json"
prove --again; ok "again, against the same list" "$? $(said '^known-1')" "0 0"
check() { PYTHONPATH="$KIT/core" python3 -c 'import json, steps, sys; d = json.load(open(".team/.bootstrap/proof.json")); '"$1"'
try: print(steps.Setup(".").check_proof(d)[-1])
except steps.Refused as why: sys.exit(str(why))' > "$tmp/out" 2>&1; echo $?; }
ok "the list is part of the proof" "$(check pass) $(cat "$tmp/out")" "0 known-red.json"; ok "a count that is not the list's" "$(check 'd["known_red"]["count"] = 0') $(said 'does not count')" "1 1"
edit findings 'd["validate_full_cmd"] = "python3 .team/known_red.py web -- bash j.sh again"'; prove; ok "one name for two commands" "$? $(said 'have the same name')" "1 1"
edit findings 'd["prepare_cmd"] = "git clean -fdxq"; d["validate_full_cmd"] = d["validate_cmd"] + " && python3 .team/known_red.py web -- bash j.sh"'; prove
ok "a setup that cleans, and two suites of one name" "$? $(said 'have the same name')" "1 1"
make shared 'bash t.sh'; cp add.sh "$tmp/store"; edit findings "d['prepare_cmd'] = 'ln -f $tmp/store add.sh'"; prove; ok "a file shared with the owner is not written into" "$(cmp add.sh "$tmp/store" && echo same)" "same"
make crash 'bash t.sh'; probes '[{"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "grep -q 2 half.sh || kill -SEGV $$"}]'; prove; ok "a test that crashes notices nothing" "$? $(said 'the test crashes')" "1 1"
make moved 'bash t.sh'; echo keep > "$tmp/theirs"; edit findings "d['prepare_cmd'] = 'rm add.sh; ln -s $tmp/theirs add.sh'"; prove; ok "a link put where the file was is not followed" "$(cat "$tmp/theirs")" keep
make again 'bash t.sh'; prove; prove --again; ok "--again leaves the first proof alone" "$? $(ls $B/again.json $B/proof.json | wc -l | tr -d ' ')" "0 2"
make none ''; prove; ok "nothing to check with: said, and it can be closed" "$? $(said 'no command to check') $(p 'd["runs"]')" "1 1 []"
make taken 'bash t.sh'; mkdir ../wt-proof-base1; echo mine > ../wt-proof-base1/x; prove; ok "a folder in the way is not ours to delete" "$? $(cat ../wt-proof-base1/x)" "2 mine"
}
case "$1" in doors|proof) "$1" ;; *) echo "unknown group: $1" >&2; exit 2 ;; esac
exit "$failed"
