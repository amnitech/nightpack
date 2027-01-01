#!/usr/bin/env bash
# merge-gate.sh — can a pull request merge without every fact checking out?
# Hermetic: a scratch repo and a stub `gh`. Usage: bash nightpack/test/merge-gate.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export LOG="$tmp/gh.log"
git init -q --bare "$tmp/o.git" 2>/dev/null; git init -q "$tmp/r" 2>/dev/null; cd "$tmp/r" || exit 1
# Not called main on purpose: the base branch comes from the config.
git checkout -q -b trunk; git remote add origin "$tmp/o.git"
seq 50 > app.py; echo x > old.py; mkdir -p test; echo x > test/old_test.py; git add .; git commit -qm base; git push -q origin trunk
mkdir -p "$tmp/base" "$tmp/bin" .team/journal/approvals .team/journal/tested; cp "$KIT"/core/team/{merge_pr,lane}.sh "$tmp/base/"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$*" in
	*statusCheckRollup*) [ "$CHECKS" != unreadable ] && jq -r "${@: -1}" <<< "{\"statusCheckRollup\": [$CHECKS]}" ;;
	*isDraft*) echo "$SHA $TARGET OPEN false ,${LATER:-$LABELS}," ;;
	*headRefOid*) echo "$SHA $TARGET OPEN work ,$LABELS," ;;
	"pr view"*"--json state"*) [ "$(grep -c -- '--json state' "$LOG")" -lt 2 ] || STATE_AFTER="${STATE_LATER:-$STATE_AFTER}"; echo "$STATE_AFTER $MERGED_AS" ;;
	"pr merge"*) exit "$MERGE_RC" ;;
esac
GH
chmod +x "$tmp/bin/gh"; export PATH="$tmp/bin:$PATH"
export AUTOTEAM_LOCK_WAIT=1 AUTOTEAM_RECHECK_WAIT=0; failed=0 MARK=.team/journal/unproven
setup() {  # a new branch, every fact green
	git checkout -q trunk; git checkout -q -B work
	OTHER="" AUTO=1 NIGHTLY=slow MAY_TRY=0 APPROVED=1 TESTED="$(git rev-parse trunk)"; export LABELS=x CHECKS="" TARGET=trunk STATE_AFTER=MERGED MERGE_RC=0 STATE_LATER="" MERGED_ON="$TESTED" MARKED=0; rm -f "$MARK"
}
check() {  # name, expected exit code
	git add -A . ':!.team'; git commit -qm work; SHA="$(git rev-parse HEAD)"; export SHA
	MERGED_AS="$([ -z "$MERGED_ON" ] || git commit-tree -p "$MERGED_ON" -m squash "HEAD^{tree}")"; export MERGED_AS
	git push -q -f origin HEAD:refs/pull/7/head; : > "$LOG"
	[ "$APPROVED" = 0 ] || : > ".team/journal/approvals/$SHA"
	[ "$APPROVED" != light ] || echo "light lane" > ".team/journal/approvals/$SHA"
	echo "$TESTED" > ".team/journal/tested/$SHA"; git commit-tree -p trunk -m tested "HEAD^{tree}" > ".team/journal/tested/$SHA.merged"
	[ -z "$OTHER" ] || MERGED_AS="$(git commit-tree -p "$MERGED_ON" -m other "trunk^{tree}")"
	{ grep -E '^AUTOTEAM_(SENSITIVE_PATHS|MAX_DIFF_LINES)=' "$KIT/core/team/autoteam.config.example.sh"
	  echo "AUTOTEAM_BASE_BRANCH=trunk; AUTOTEAM_HUMAN_LABEL=human; AUTOTEAM_AUTOMERGE=$AUTO; AUTOTEAM_LIGHT_PATHS='docs/*'; AUTOTEAM_NIGHTLY_CMD=$NIGHTLY; AUTOTEAM_MORNING=1; AUTOTEAM_REQUIRED_CHECKS='${REQUIRED:-}'; AUTOTEAM_MERGE_PATHS='${ONLY:-}'"; } > "$tmp/base/autoteam.config.sh"
	bash "$tmp/base/merge_pr.sh" 7 >"$tmp/out" 2>&1; local rc=$? ok=ok tried=0 marked
	grep -q '^pr merge' "$LOG" && tried=1
	[ "$rc" = "$2" ] || ok=FAIL
	# Whatever the exit code says: a merge is attempted if and only if it was allowed.
	if [ "$2" = 0 ] || [ "$MERGE_RC$MAY_TRY" != 00 ]; then
		[ "$tried" = 1 ] && grep -q -- "--match-head-commit $SHA" "$LOG" || ok=FAIL
	else [ "$tried" = 0 ] || ok=FAIL; fi
	[ -e "$MARK" ] && marked=1 || marked=0; [ "$marked" = "$MARKED" ] || { ok=FAIL; echo "unproven mark: $marked" >> "$tmp/out"; }
	[ "$2" != 5 ] || { grep -q -- '--add-label human' "$LOG" && grep -q '^pr comment' "$LOG"; } || ok=FAIL
	printf '%-5s exit %-3s %s\n' "$ok" "$rc" "$1"
	[ "$ok" = ok ] || { failed=1; sed 's/^/      /' "$tmp/out"; }
}
setup; echo a >> app.py;                             check "a small approved change merges" 0
setup; echo b >> app.py; AUTO=0;                     check "automatic merging off: a person merges" 5
setup; echo c >> app.py; APPROVED=0;                 check "a commit nobody approved does not merge" 3
setup; echo d >> app.py; CHECKS='{"name":"ci","status":"COMPLETED","conclusion":"FAILURE"}'; check "red CI does not merge" 4
setup; echo d1 >> app.py; CHECKS='{"context":"ci","state":"ERROR"}'; check "whatever kind of check it is" 4
setup; echo d2 >> app.py; CHECKS='{"name":"ci","status":"IN_PROGRESS","conclusion":""}'; check "running CI does not merge yet" 7
setup; echo d3 >> app.py; CHECKS='{"name":"a","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"b","status":"COMPLETED","conclusion":"SKIPPED"}'; check "green and skipped checks do" 0
REQUIRED="build, test (20)"; B='{"name":"build","status":"COMPLETED","conclusion":"SUCCESS"}'
setup; echo r1 >> app.py; CHECKS="$B,{\"context\":\"test (20)\",\"state\":\"SUCCESS\"}"; check "every required check passed" 0
setup; echo r2 >> app.py; CHECKS="$B,{\"name\":\"test (20)\",\"status\":\"COMPLETED\",\"conclusion\":\"SKIPPED\"}"; check "a required check was skipped" 7
setup; echo r3 >> app.py; CHECKS="$B,{\"name\":\"test (200)\",\"status\":\"COMPLETED\",\"conclusion\":\"SUCCESS\"}"; check "a required check never ran, another looks like it" 7
setup; echo r5 >> app.py; CHECKS="$B,{\"context\":\"test (20)\",\"state\":\"SUCCESS\"},{\"name\":\"build\",\"status\":\"COMPLETED\",\"conclusion\":\"SKIPPED\"}"; check "two checks have the required name, one was skipped" 7
setup; echo r6 >> app.py; CHECKS="{\"context\":\"test (20)\",\"state\":\"SUCCESS\"},{\"name\":\"docs\\npassed: build\",\"status\":\"COMPLETED\",\"conclusion\":\"SKIPPED\"}"; check "a check named to look like another" 7
two='{"name":"build","workflowName":"CI","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"build","workflowName":"Docs","status":"COMPLETED","conclusion":"SUCCESS"}'
REQUIRED=build; setup; echo r7 >> app.py; CHECKS="$two"; check "two workflows have it: which one is required?" 7
REQUIRED="CI / build"; setup; echo r8 >> app.py; CHECKS="$two"; check "said which one" 0
REQUIRED=build; setup; echo s1 >> app.py; CHECKS='{"name":"build","workflowName":"Docs","status":"COMPLETED","conclusion":"SUCCESS"}'; check "required without its workflow: another one is not taken for it" 7
REQUIRED="CI / build"; setup; echo s2 >> app.py; CHECKS='{"name":"CI / build","workflowName":"Docs","status":"COMPLETED","conclusion":"SUCCESS"}'; check "a job of another workflow named like it" 7
REQUIRED="Release / build"; setup; echo r9 >> app.py; CHECKS="$two"; check "that one never ran" 7; REQUIRED="build, test (20)"
setup; echo r4 >> app.py;                            check "no check at all, and some are required" 7
REQUIRED=""
setup; echo d4 >> app.py; TESTED=0123;               check "tested on an older base: not enough" 8
setup; echo d5 >> app.py; APPROVED=light;            check "code cannot pass as a light change" 3
setup; mkdir -p docs; echo x > docs/a.md; APPROVED=light; check "a light change can" 0
setup; mkdir -p docs; ln -s /etc/hosts docs/b.md; APPROVED=light; check "a symlink is not a document" 3
setup; echo d6 >> app.py; LABELS=human;              check "the human label is obeyed" 5
setup; echo j1 >> app.py; git commit -q --allow-empty -m moved; MERGED_ON="$(git rev-parse HEAD)" MAY_TRY=1 MARKED=1; check "the base moved during the merge: said, and marked" 9
setup; echo j8 >> app.py; OTHER=1 MAY_TRY=1 MARKED=1; check "something else was merged under the same number: said, and marked" 9
setup; echo j2 >> app.py; MERGED_ON="" MAY_TRY=1 MARKED=1; check "GitHub does not say on what it merged: the same" 9
setup; echo j3 >> app.py; STATE_AFTER="" MAY_TRY=1 MARKED=1; check "GitHub does not say if it merged: marked" 3
setup; echo j4 >> app.py; echo 6 > "$MARK"; MARKED=1; check "an earlier mark survives a good merge" 0
setup; echo j6 >> app.py; MERGE_RC=1 STATE_AFTER=OPEN STATE_LATER=MERGED; check "a request that timed out, and was carried out: merged" 0
setup; echo j7 >> app.py; printf '#!/bin/sh\nsleep 4 &\n' > .git/hooks/pre-push; chmod +x .git/hooks/pre-push; check "a push hook that stays in the background" 0
flock -n .team/.deploy.lock true && echo "ok    it does not keep the lock" || { echo "FAIL  it keeps the lock"; failed=1; }; rm .git/hooks/pre-push
setup; echo j5 >> app.py; exec 5>.team/.deploy.lock; flock 5; check "not while a deploy is running" 3; exec 5>&-
setup; echo d9 >> app.py; export LATER=Human;       check "labelled while it waited for the lock: nothing merges" 3; unset LATER
setup; echo d8 >> app.py; LABELS=Human;             check "whatever its case" 5
setup; echo d7 >> app.py; LABELS=paused;             check "so is the pause label" 6
setup; mkdir -p .github; echo x > .github/ci.yml;    check "a change to the gate goes to a person" 5
setup; AUTO=all; echo k1 >> app.py;                  check "all: an ordinary change merges" 0
setup; AUTO=all; mkdir -p auth; echo x > auth/a.py;  check "all: a sensitive one too" 0
setup; AUTO=all; git rm -q old.py;                   check "all: so does a deletion" 0
for f in src/tests.py src/test.js src/CartTests.cs src/a.spec.ts conftest.py; do setup; git checkout -q trunk; mkdir -p src; echo x > "$f"; git add "$f"; git commit -qm t; git push -q origin trunk; setup; AUTO=all; git rm -q "$f"; check "all: nor $f" 5; done
setup; git checkout -q trunk; mkdir -p docs/specs; echo x > docs/specs/old.md; git add docs; git commit -qm t; git push -q origin trunk; setup; AUTO=all; git rm -q docs/specs/old.md; check "all: a page about specs is not a test" 0
base() { setup; git checkout -q trunk; mkdir -p "$(dirname "$1")"; printf "$2" > "$1"; git add "$1"; git commit -qm t; git push -q origin trunk; setup; AUTO=all; }
two='def test_a():\n    assert f(1)\n\ndef test_b():\n    assert f(2)\n'
base test/test_two.py "$two"; printf 'def test_a():\n    assert f(1)\n' > test/test_two.py; check "all: nor one test out of a file" 5
ok_says() { grep -q "$1" "$tmp/out" && echo "ok    and it says so" || { echo "FAIL  and it says so"; cat "$tmp/out"; failed=1; }; }; ok_says 'tests are taken away: 1 fewer'
base test/test_two.py "$two"; printf 'def test_a():\n    assert f(1)\n' > test/test_two.py; printf 'def test_b():\n    assert f(2)\n' > test/test_moved.py; check "all: moved to another file is fine" 0
base test/test_two.py "$two"; printf 'def test_a():\n    assert f(3)\n\ndef test_c():\n    assert f(2)\n' > test/test_two.py; check "all: so is a test renamed, or changed" 0
base test/test_two.py "$two"; sed -i 's/^def test_b/@pytest.mark.skip\n&/' test/test_two.py; check "all: nor one that is skipped now" 5
base src/a.test.ts 'it("adds", () => {})\nit("removes", () => {})\n'; sed -i 's/^it("rem/it.skip("rem/' src/a.test.ts; check "all: nor in JavaScript" 5
AUTO=1; base src/a.test.ts 'it("adds", () => {})\nit("removes", () => {})\n'; AUTO=1; echo 'it("adds", () => {})' > src/a.test.ts; check "nor when only ordinary changes merge" 5
base test/test_two.py "$two"; git config diff.noprefix true; git config color.diff always; printf 'def test_a():\n    assert f(1)\n' > test/test_two.py; check "all: whatever git is set to show" 5; git config --unset diff.noprefix; git config --unset color.diff
base src/lib.rs '#[test]\nfn a() {}\n#[test]\nfn b() {}\n'; printf '#[test]\nfn a() {}\n' > src/lib.rs; check "all: nor in Rust, next to the code" 5
base spec/a_spec.rb 'it "adds" do\nend\n'; printf 'it "adds" do\n  skip "later"\nend\n' > spec/a_spec.rb; check "all: nor in Ruby" 5
base src/a.test.ts 'it("adds", () => {})\n'; printf 'it.concurrent("adds", () => { expect(shouldSkip == false) })\n' > src/a.test.ts; check "all: another way to run it is fine" 0
base test/test_two.py '@pytest.mark.skip("a")\ndef test_a():\n    pass\n\ndef test_b():\n    pass\n'; printf 'def test_a():\n    pass\n\n@pytest.mark.skip("b")\ndef test_b():\n    pass\n' > test/test_two.py; check "all: one that runs again does not hide another" 5
setup; AUTO=all; echo 'def test_x(): pass' > notatest.py; git add notatest.py; check "all: a file that is no test is not counted" 0
setup; rm -rf .team/journal/changes; : > .team/journal/changes; echo z > z.txt; check "what cannot be written down does not merge" 3; rm .team/journal/changes
setup; AUTO=all; git rm -q test/old_test.py;         check "all: but nobody takes a test away alone" 5
setup; AUTO=all; mkdir -p .github; echo y > .github/ci.yml; check "all: so does a change to CI" 0
setup; AUTO=all; mkdir -p .team; echo x > .team/lane.sh; git add -f .team/lane.sh; check "all: never .team/, the brakes" 5
setup; AUTO=all; mkdir -p .team/journal/changes; echo 9 > .team/journal/changes/x.gate; git add -f .team/journal/changes/x.gate; check "all: nor its journal, where the proofs are" 5; git checkout -q trunk; mkdir -p .team/journal/changes
setup; AUTO=all; echo x > 'a"b';                     check "all: nor a name that hides a path" 5
setup; AUTO=all; mkdir -p auth; echo z > auth/a.py; LABELS=human; check "all: the human label is obeyed" 5
setup; AUTO=all; mkdir -p auth; echo w > auth/a.py; APPROVED=0; check "all: not without an approval" 3
setup; AUTO=all; mkdir -p auth; echo v > auth/a.py; NIGHTLY=; check "all: without a night run, risky changes wait" 5
ONLY="app.py src/cart/*"
setup; echo p1 >> app.py;                            check "a part that is proven merges" 0
setup; mkdir -p src/cart/x; echo p2 > src/cart/x/a;  check "with its folders" 0
setup; echo p3 >> app.py; echo p3 > other.py;        check "one file outside it: a person" 5
grep -q 'outside the parts proven for automatic merging: other.py' "$tmp/out" && echo "ok    it says which file" || { echo "FAIL  it says which file"; failed=1; }
setup; AUTO=all; echo p4 > other.py;                 check "all: still a person" 5
setup; AUTO=all; mkdir -p src/cart/auth; echo p5 > src/cart/auth/a.py; check "all: a sensitive file of a proven part merges" 0
setup; mkdir -p docs; echo p6 > docs/p6.md;          check "a light change needs no proof" 0
setup; AUTO=0; echo p7 >> app.py;                    check "merging off stays off" 5
ONLY=
setup; echo e >> app.py; CHECKS=unreadable;          check "unreadable CI does not merge" 3
setup; echo f >> app.py; TARGET=release;             check "a PR to another branch does not merge" 3
setup; mkdir -p src/auth; echo x > src/auth/a.py;    check "auth code goes to a person" 5
setup; echo x > user_Permissions.py;                 check "whatever the case and separators" 5
setup; mkdir -p db/migrations; echo x > db/migrations/1.py; check "a migration goes to a person" 5
setup; echo x > authors.md;                          check "authors.md is not auth" 0
setup; git rm -q old.py;                             check "a deletion goes to a person" 5
setup; git mv app.py renamed.py;                     check "so does a rename" 5
setup; seq 500 > big.py;                             check "so does a large diff" 5
setup; echo '*.py -diff' > .gitattributes; seq 500 > big.py; check "even if .gitattributes hides its size" 5
setup; echo g >> app.py; MERGE_RC=1 STATE_AFTER=OPEN; check "a failed merge is not reported as merged" 3
setup; echo h >> app.py; MERGE_RC=1; check "merged, whatever gh says: merged" 0
setup; echo h2 >> app.py; STATE_AFTER=OPEN; MAY_TRY=1; check "accepted by a merge queue: not merged yet" 3
for f in AGENT.md AGENTS.override.md docs/CLAUDE.local.md .codex/config.toml .mcp.json; do
setup; mkdir -p docs .codex; echo x > "$f";          check "what instructs an agent goes to a person: $f" 5
done
setup; echo i >> app.py; echo stop > .team/PAUSE;    check "a paused loop does not merge" 6
[ "$failed" = 0 ] || { echo "MERGE-GATE FAIL"; exit 1; }
echo "MERGE-GATE PASS"
