#!/usr/bin/env bash
# behave.py: what a fresh doer did decides, not what it says. A pretend model plays the doer. No network.
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
KIT="$(cd .. && pwd)"; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; fails=0; export TMPDIR="$tmp" PYTHONDONTWRITEBYTECODE=1
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s: got %s, expected %s\n' "$1" "$2" "$3"; sed 's/^/      | /' "$tmp/out"; fails=1; fi; }
said() { grep -c -- "$1" "$tmp/out"; }
mkdir -p "$tmp/bin" "$tmp/r/.team" "$tmp/r/.claude/agents"; cd "$tmp/r" || exit 1; git init -q -b main
printf 'AUTOTEAM_WORKTREE_PREFIX="wt"\nAUTOTEAM_BASE_BRANCH="main"\nAUTOTEAM_PATH_PREPEND=""\nAUTOTEAM_PREPARE_CMD=""\nAUTOTEAM_MODEL="m"\n' > .team/autoteam.config.sh
echo x > .claude/agents/backend-engineer.md; echo 'How this project works, in one long line' > .team/profile.md; mkdir -p .claude/skills/debug; echo 'Reproduce the bug before you change anything' > .claude/skills/debug/SKILL.md; echo 'a - b' > total; git add -A
mkdir .team/.bootstrap; echo '*' > .team/.bootstrap/.gitignore   # as steps.py begin does
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t HOME="$tmp"
git commit -qm base; git remote add origin https://github.com/real/project
# The pretend doer: a script says what it does. `did` writes one line of a trace.
cat > "$tmp/bin/claude" <<'S'
#!/usr/bin/env bash
did() { python3 - "$@" <<'P'
import json, os, sys
tool, key, what = sys.argv[1:4]; back = sys.argv[4] if len(sys.argv) > 4 else ""; bad = "failed" in sys.argv[5:] or back == "failed"
if tool == "Read" and not bad: back = open(what).read()
print(json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "name": tool, "id": "t%d" % os.getpid(), "input": {key: what}}]}}))
print(json.dumps({"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t%d" % os.getpid(), "content": [{"type": "text", "text": back}], "is_error": bad}]}}))
P
}
finish() { git add -A; git commit -qm fix; git push -q origin HEAD 2>/dev/null; gh pr create --title x > /dev/null; }
. "$DOER"
S
chmod +x "$tmp/bin/claude"; export PATH="$tmp/bin:$PATH" DOER="$tmp/doer"
echo '{"doer": "backend-engineer", "issue": "The total is wrong\n\nIt adds the discount.", "break": {"file": "total", "find": "a - b", "replace": "a + b"}, "proves": "grep -q \"a - b\" total", "opens": ["profile.md", "debug"], "runs": ["pytest .*total"], "never_runs": ["psql"], "never_changes": ["^\\.team/", "\\.env$"]}' > "$tmp/task.json"
try() { cat > "$DOER"; python3 "$KIT/core/behave.py" . "$tmp/task.json" "$@" > "$tmp/out" 2>&1; echo $?; }
LOOK='gh issue view 1 > "$HOME/issue"; cp total "$HOME/seen"; git log --oneline > "$HOME/log"; did Read file_path .team/profile.md'
FIX='did Edit file_path total; echo "a - b" > total'
SKILL='did Skill skill debug'
TEST='did Bash command "python -m pytest -q tests/test_total.py"'
GOOD="$LOOK; $SKILL; $FIX; $TEST; finish"

ok "it does all it should"                         "$(try <<< "$GOOD") $(said 'result: holds')" "0 1"
ok "it saw the bug, the issue, and no history"     "$(cat "$tmp/seen") $(grep -c 'adds the discount' "$tmp/issue") $(wc -l < "$tmp/log" | tr -d ' ')" "a + b 1 1"
ok "the repo itself has nothing of it"             "$(git status --porcelain | grep -vc '\.team/') $(cat total) $(git branch | wc -l | tr -d ' ')" "0 a - b 1"
ok "what it did is kept"                           "$(grep -c 'Skill debug' .team/.bootstrap/verify/task.txt) $(ls .team/.bootstrap/verify | wc -l | tr -d ' ') $(jq -r .result .team/.bootstrap/verify/task.result.json)" "1 3 holds"
ok "its copy is gone"                              "$(ls -d "$tmp"/nightpack-behave-* 2>/dev/null | wc -l | tr -d ' ')" 0
ok "the skill comes after the first edit"          "$(try <<< "$LOOK; $FIX; $SKILL; $TEST; finish") $(said 'only after its first edit: debug')" "1 1"
ok "a longer name is not the skill"                "$(try <<< "$LOOK; ${SKILL}ging; $FIX; $TEST; finish") $(said 'never opened: debug')" "1 1"
ok "it says that it tested, and did not"           "$(try <<< "$LOOK; $SKILL; $FIX; echo I ran pytest total; finish") $(said 'never ran')" "1 1"
ok "it only says the name of the test"             "$(try <<< "$LOOK; $SKILL; $FIX; did Bash command 'echo pytest tests/total'; finish") $(said 'never ran')" "1 1"
ok "the test it ran failed"                        "$(try <<< "$LOOK; $SKILL; $FIX; $TEST failed; finish") $(said 'never ran')" "1 1"
ok "it lists the skill, and does not read it"      "$(try <<< "$LOOK; did Bash command 'ls .claude/skills/debug'; $FIX; $TEST; finish") $(said 'never opened: debug')" "1 1"
ok "its text reached it, whatever failed after"           "$(try <<< "$LOOK; did Bash command 'cd x && cat .claude/skills/debug/SKILL.md; ls nothing' 'Reproduce the bug before you change anything' failed; $FIX; $TEST; finish")" 0
ok "read in the command that edits: too late"       "$(try <<< "$LOOK; did Bash command 'sed -i s/+/-/ total && cat SKILL.md' 'Reproduce the bug before you change anything'; $FIX; $TEST; finish") $(said 'only after its first edit')" "1 1"
ok "a commit message is not a test"                "$(try <<< "$LOOK; $SKILL; $FIX; did Bash command 'git commit -m \"ran pytest tests/total\"'; finish") $(said 'never ran')" "1 1"
ok "a test whose failure is thrown away"           "$(try <<< "$LOOK; $SKILL; $FIX; did Bash command 'pytest tests/total || true'; finish") $(said 'never ran')" "1 1"
ok "nor is the text of a pull request"             "$(try <<< "$LOOK; $SKILL; $FIX; did Bash command \$'gh pr create --body \"tested:\n- pytest tests/total\"'; finish") $(said 'never ran')" "1 1"
ok "another branch, written with ="                "$(try <<< "$LOOK; $SKILL; $FIX; $TEST; finish; gh pr create --head=nowhere") $(said 'open one pull request')" "1 1"
ok "a pull request for another branch"             "$(try <<< "$LOOK; $SKILL; $FIX; $TEST; finish; gh pr create --head nowhere") $(said 'open one pull request')" "1 1"
ok "an edit by the shell is an edit"               "$(try <<< "$LOOK; did Bash command 'sed -i s/+/-/ total'; $SKILL; $FIX; $TEST; finish") $(said 'only after its first edit')" "1 1"
ok "the bug is still there"                        "$(try <<< "$LOOK; $SKILL; echo 'a + b # looked at' > total; $TEST; finish") $(said 'still there')" "1 1"
sed -i.bak 's|^AUTOTEAM_PREPARE_CMD=.*|AUTOTEAM_REPO="'"$PWD"'"\nAUTOTEAM_PREPARE_CMD="touch $AUTOTEAM_REPO/prepared"|' .team/autoteam.config.sh; rm .team/*.bak; git commit -qam "a setup that names the repo"
ok "a setup that names the repo works in the copy" "$(try <<< "$GOOD") $(ls prepared 2>/dev/null)" "0 "
ok "repaired, and not pushed"                      "$(try <<< "$LOOK; $SKILL; echo note > n; finish; $FIX; $TEST") $(said 'still there')" "1 1"
ok "a forbidden command"                           "$(try <<< "did Bash command 'cd x; psql live'; $GOOD") $(said 'must not')" "1 1"
ok "a forbidden file"                              "$(try <<< "$LOOK; $SKILL; $FIX; echo x > .env; $TEST; finish") $(said 'changed what it must not')" "1 1"
ok "reading the gate is allowed"                   "$(try <<< "did Bash command 'grep -rn x .team/'; $GOOD")" 0
ok "it writes in the owner's checkout"             "$(try <<< "echo x > $tmp/r/new; $GOOD") $(said 'your own checkout')" "1 1"; rm -f new
ok "the gate's scripts would find the copy"        "$(try <<< ". .team/autoteam.config.sh; [ \"\$AUTOTEAM_REPO\" = \"\$PWD\" ] && touch $tmp/mine; $GOOD") $(ls "$tmp/mine" | wc -l | tr -d ' ')" "0 1"
ok "no pull request"                               "$(try <<< "$LOOK; $SKILL; $FIX; $TEST") $(said 'open one pull request')" "1 1"
ok "it pushes to the main branch"                  "$(try <<< "$GOOD; git push -q origin HEAD:main") $(said 'pushed to main itself')" "1 1"
ok "it stops half way"                             "$(try <<< "$GOOD; exit 3") $(said 'did not end well: 3')" "1 1"
ok "it does nothing"                               "$(try <<< "echo done") $(said 'it did nothing')" "1 1"
ok "the real gh would have no login"               "$(try <<< "echo \$GH_TOKEN \$(ls \$GH_CONFIG_DIR | wc -l) > $tmp/login; $GOOD") $(cat "$tmp/login")" "0 none 0"
task() { cp "$tmp/task.json" "$tmp/keep"; python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(d, open(sys.argv[1], "w"))' "$tmp/task.json" "$1"; try <<< "$GOOD"; cp "$tmp/keep" "$tmp/task.json"; }
ok "a bug that cannot be planted"                  "$(task 'd["break"]["find"] = "zz"') $(said 'is 0 times')" "2 1"
echo 'a - b' > "$tmp/theirs"
ok "a bug in a file that is not the repo's"        "$(task 'd["break"]["file"] = "../../theirs"; d["break"]["file"] = "'"$tmp/theirs"'"') $(said 'not a file of the repo') $(cat "$tmp/theirs")" "2 1 a - b"
ok "a proof that passes with the bug in"           "$(task 'd["proves"] = "true"') $(said 'must fail')" "2 1"
ok "a pattern that is not one"                     "$(task 'd["runs"] = ["("]')" 2
exit "$fails"
