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

doors() {
fresh r; no "nothing has begun" 'no installation has begun' next
s begin; ok "it begins, and git sees nothing"        "$? $(git status --porcelain | wc -l | tr -d ' ')" "0 0"
s next; ok "first the person, alone"                 "$(grep -c '^[a-z]' "$tmp/out") $(said '^intent')" "1 1"
no "no step on an empty file" 'intent.json' done intent
no "nor before its turn" 'comes after survey-code' done picture
to intent; s next; ok "then four readers at once, with their questions" "$(said '^survey-') $(said 'at the same time') $(said '  asked ')" "4 4 18"
to survey-ways; python3 - "$B" <<'P'
import json, sys
json.dump({"claims": [{"question": q, "says": "x", "status": "read", "source": "/etc/hostname"} for q in ("rules", "habits", "skills", "private")]}, open(sys.argv[1] + "/survey-ways.json", "w"))
P
no "outside the repo, when the owner said no" 'did not say it may be read' done survey-ways
edit survey-ways 'd["claims"] = d["claims"][:1]; d["claims"][0].update(source="nowhere.md:3")'; no "a source that does not exist" 'does not exist' done survey-ways
edit survey-ways 'd["claims"][0].update(source="app.py:1")'; no "a question nobody answered" 'no answer to: habits, skills, private' done survey-ways
edit survey-ways 'd["claims"][0].update(status="told", source="")'; no "a claim from nowhere" 'where does it come from' done survey-ways
edit survey-tests 'd["probes"] = [{"file": "app.py", "find": "zz", "replace": "y", "cmd": "true"}]'; no "a line to break that is not there" 'is 0 times in app.py' done survey-tests
to survey-ways; edit survey-code 'd["claims"][0].update(status="unknown")'; s done survey-code
sha() { sha256sum "$B/$1.json" | cut -d' ' -f1; }; cp "$KIT/test/fixtures/example-findings.json" "$B/findings.json"; echo "{\"findings\": \"$(sha findings)\", \"contradictions\": [], \"unknown\": []}" > "$B/picture.json"
no "what a reader does not know is not lost on the way" 'code/parts' done picture
to picture; s back proof x; echo '{"made_by": "me"}' > "$B/proof.json"; no "a proof written by hand" 'prove.py writes this file' done proof
to proof; echo changed > "$B/proof.log"; no "or whose output changed" 'gone or changed' done proof
to plan; for c in "a fast setup that merges|d[\"merging\"] = \"1\"|further than what the owner" "no promise|d[\"promises\"] = []|promises: at least 1" "no example and no reason|del d[\"few_examples\"]|five real issues"; do
	IFS='|' read -r name how why <<< "$c"; to plan; edit plan "$how"; no "a plan with $name" "$why" done plan; done
to proof; edit intent 'd["never"] = [{"what": "touch the live database"}]'; s done intent; s next; ok "the owner adds something: all of it is done again" "$(said '^survey-')" 4
to plan; cp "$B/plan.json" "$tmp/p"; edit proof 'd["verdict"] = "not proven"; d["why"] = ["red"]'; s done proof; no "checks that prove nothing: no loop" 'loop must be tests-first' done plan
edit plan 'd["loop"] = "tests-first"'; s done plan; ok "but a campaign that adds tests" "$?" 0
edit proof 'd["verdict"] = "proven"; d["probes"] = [{"noticed": False, "file": "pay.py", "why": "still passes"}]'; s done proof; no "a hole the proof found is in the plan" 'pay.py is missing' done plan
to intent; edit intent 'd["never"] = [{"what": "live db"}]; d["mode"] = "thorough"; d["ceiling"] = "1"'; s done intent
for f in survey-code survey-tests survey-machines survey-ways picture proof; do s done $f; done
edit plan 'd["loop"] = "on"; d["rules"] = [{"what": "x", "strength": "told", "how": "x", "never": "live db"}]; d["uncovered"] = [{"what": "pay.py", "would_cover": "x"}]'; no "what must never happen, only written down" 'telling an agent is not enough' done plan
edit plan 'd["rules"][0]["strength"] = "blocked"; d["merging"] = "1"'; s done plan; ok "blocked by a hook: fine" "$?" 0
to plan; echo '{"by": "m", "read": "x", "plan": "old", "holes": []}' > "$B/attack.json"; no "an attack on another plan" 'another version' done attack
echo "{\"by\": \"m\", \"read\": \"x\", \"plan\": \"$(sha plan)\", \"holes\": [{\"what\": \"a hole\", \"answer\": \"\", \"open\": true}]}" > "$B/attack.json"; no "a hole without an answer" 'answer missing' done attack
edit attack 'd["holes"][0]["answer"] = "later"'; no "a hole left open" 'still open' done attack
to attack; no "no agent approves" 'only the owner' done approval; to approval; edit plan 'd["cost"] = "more"'; s status; ok "the plan moves after the yes: no yes any more" "$(grep -c 'to do again' "$tmp/out") $(said 'approval .*to do again')" "3 1"
mkdir -p .team; printf 'AUTOTEAM_AUTOMERGE="0"\n' > .team/autoteam.config.sh; to build; echo 'AUTOTEAM_AUTOMERGE="1"' > .team/autoteam.config.sh; edit build "d['config'] = '$(sha256sum .team/autoteam.config.sh | cut -d' ' -f1)'"; no "the config merges more than the plan" 'the plan says 0' done build
printf 'AUTOTEAM_AUTOMERGE="0"\n' > .team/autoteam.config.sh; to verify; edit verify 'd["promises"][0]["result"] = "it should"'; no "a promise that should hold" 'does not hold' done verify
edit verify 'd["promises"] = []'; no "a promise nobody tried" 'promises: at least 1' done verify; no "not finished: not ready" 'verify' ready
to verify; s ready; ok "all of it: ready, and how far" "$? $(cat "$tmp/out")" "0 ready: merging=0 loop=on mode=fast"
echo '# mine' >> .team/autoteam.config.sh; no "the config was edited since" 'as it is now' ready
to verify; for _ in 1 2 3 4; do s back verify "they disagree"; to verify; done; s back verify "still"; s next; ok "sent back for ever: a person" "$? $(said 'ask the owner')" "3 1"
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
ok "every run left its output"                       "$(ls $B/proof | paste -sd' ' -)" "base-1.log base-2.log earlier.log probe-1-broken.log probe-1-ok.log probe-2-broken.log probe-2-ok.log reviewer.log"
prove --times 3; ok "three times when asked"         "$(p '[r["name"] for r in d["runs"]].count("base-3")')" 1
make noisy "n=\$(cat $tmp/count 2>/dev/null || echo 0); echo \$((n+1)) > $tmp/count; [ \$n != 1 ] || { echo 'FAIL sometimes 12ms'; exit 1; }"; prove; ok "not the same answer twice" "$? $(said 'same answer twice: FAIL sometimes')" "1 1"
make red 'bash t.sh; echo "FAIL old one"; exit 1'; prove; ok "red as it is: not proven" "$? $(said 'fail on origin/main as it is: FAIL old one')" "1 1"
make last 'git diff --name-only HEAD~1 | grep -q sh$ || exit 0; bash t.sh'; prove; ok "checks that only read the last commit" "$? $(p 'd["earlier"]') $(said 'an earlier commit of the branch goes through')" "1 False 1"
make blind true; probes '[{"file": "half.sh", "find": "$1 / 2", "replace": "$1 / 3", "cmd": "bash t.sh"}]'; prove; ok "no test notices anything" "$? $(said 'no test was shown to notice')" "1 1"
make lacks 'no-such-tool'; prove; ok "a tool cron does not find" "$? $(said 'does not exist where the gate runs')" "1 1"
make slow 'sleep 30'; edit findings 'd["gate_timeout_seconds"] = 1'; prove; ok "checks that never end" "$? $(said 'do not finish in 1 seconds')" "1 1"
make mute 'bash t.sh'; edit findings 'd["inventory"]["validator"]["resolved_cmd"] = "false"'; prove; ok "a reviewer that does not answer" "$? $(said 'reviewer does not answer')" "1 1"
make taken 'bash t.sh'; mkdir ../wt-proof-1; echo mine > ../wt-proof-1/x; prove; ok "a folder in the way is not ours to delete" "$? $(cat ../wt-proof-1/x)" "2 mine"
}
case "$1" in doors|proof) "$1" ;; *) echo "unknown group: $1" >&2; exit 2 ;; esac
exit "$failed"
