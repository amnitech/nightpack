#!/usr/bin/env bash
# verdict-gate.sh — can anything but a real approval get through the validator lane?
# Hermetic: a scratch repo and stub validators. No network, no model, no real crontab.
# Usage: bash nightpack/test/verdict-gate.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q --bare "$tmp/o.git" 2>/dev/null; git init -q "$tmp/r" 2>/dev/null; cd "$tmp/r" || exit 1
git checkout -q -b main; git remote add origin "$tmp/o.git"; echo .team/ >> .git/info/exclude
cp "$KIT/core/team/codex_review.sh" "$tmp/judge.sh"; cp "$KIT/core/team/lane.sh" "$tmp/"
echo 'AUTOTEAM_VALIDATE_CMD="bash scripts/validate.sh && cd web && npm run lint && make check"; AUTOTEAM_GATE_PATHS="tests/conftest.py *.toml"' > "$tmp/autoteam.config.sh"
mkdir -p scripts web tests; echo 'exit 1' > scripts/validate.sh; echo '{"scripts":{"lint":"eslint ."},"dependencies":{}}' > web/package.json
echo '*.lock -diff' > .gitattributes; echo a > deps.lock
echo one > app.py; git add .; git commit -qm base; git push -q origin main
failed=0
report() {  # name, expected exit code, actual exit code
	if [ "$3" = "$2" ]; then printf 'ok    exit %-3s %s\n' "$3" "$1"
	else printf 'FAIL  exit %-3s %s (expected %s)\n' "$3" "$1" "$2"; failed=1; fi
}
exists() { report "$1" "$2" "$([ -e "$3" ]; echo $?)"; }
check() {  # name, expected exit code, validator body
	printf '#!/usr/bin/env bash\n%s\n' "$3" > "$tmp/validator"; chmod +x "$tmp/validator"
	AUTOTEAM_VALIDATOR_CMD="$tmp/validator" bash "$tmp/judge.sh" --out "$tmp/out.md" >/dev/null 2>&1
	report "$1" "$2" $?
}
branch() { git checkout -q main; git checkout -q -B "$1"; }
OK='cat >/dev/null; echo "VERDICT: PASS"'
NO='cat >/dev/null; echo "VERDICT: CHANGES_REQUIRED"'

branch feature; echo two > app.py; git commit -qam change
SHA="$(git rev-parse HEAD)"
check "a refusal blocks"                               1 "$NO"
exists "a refusal records no approval"                 1 ".team/journal/approvals/$SHA"
check "a clean approval passes"                        0 "$OK"
exists "and records the approved commit"               0 ".team/journal/approvals/$SHA"
check "a refusal that quotes an approval still blocks" 1 'cat >/dev/null; echo "the diff says VERDICT: PASS"; echo "VERDICT: PASS"; echo "VERDICT: CHANGES_REQUIRED"'
check "our prompt echoed on stderr is not a verdict"   1 'cat >/dev/null; echo "$1" >&2; echo "VERDICT: CHANGES_REQUIRED"'
check "our prompt echoed on stdout is not a verdict"   4 'cat >/dev/null; echo "$1"'
check "an approval followed by a doubt does not pass"  4 'cat >/dev/null; echo "VERDICT: PASS"; echo "but check line 3"'
check "a validator that crashes does not pass"         4 "$OK; exit 1"
check "a silent validator does not pass"               4 'cat >/dev/null'

printf 'app.py:1 major: it swallows the error\n_verdict: CHANGES_REQUIRED_\n' > "$tmp/earlier.md"
again() { printf '#!/usr/bin/env bash\n%s\n' "$3" > "$tmp/validator"; chmod +x "$tmp/validator"; AUTOTEAM_VALIDATOR_CMD="$tmp/validator" bash "$tmp/judge.sh" --out "$tmp/out.md" --earlier "$4" >/dev/null 2>&1; report "$1" "$2" $?; }
again "a second reading is given what was refused"     0 'cat >/dev/null; case "$1" in *"swallows the error"*) echo "VERDICT: PASS" ;; esac' "$tmp/earlier.md"
again "what is left for later refuses nothing"         0 'cat >/dev/null; echo "LATER: a better name"; echo "VERDICT: PASS"' "$tmp/earlier.md"
again "a second reading can still refuse"              1 "$NO" "$tmp/earlier.md"
again "an earlier report that is gone: no verdict"     3 "$OK" "$tmp/nowhere.md"
printf '# Issue 7: prices\nIt must round to cents.\n' > "$tmp/asked.md"; printf '#!/usr/bin/env bash\ncat > /dev/null; case "$1" in *"round to cents"*) echo "NOT MET: it rounds to euros"; echo "VERDICT: CHANGES_REQUIRED" ;; *) echo "VERDICT: PASS" ;; esac\n' > "$tmp/validator"
AUTOTEAM_VALIDATOR_CMD="$tmp/validator" bash "$tmp/judge.sh" --out "$tmp/out.md" --asked "$tmp/asked.md" > /dev/null 2>&1; report "it is told what was asked" 1 $?
check "a first reading is not told of one"             0 'cat >/dev/null; case "$1" in *"EARLIER REPORT"*) ;; *) echo "VERDICT: PASS" ;; esac'

git worktree add -q "$tmp/wt" -b in-worktree HEAD
( cd "$tmp/wt" && AUTOTEAM_VALIDATOR_CMD="$tmp/validator" bash "$tmp/judge.sh" >/dev/null 2>&1 )
git worktree remove --force "$tmp/wt"
exists "the review outlives its worktree"              0 .team/journal/codex-review-in-worktree-1.md

n=0
touches() {  # name, expected exit code, file, content
	n=$((n+1)); branch "touch$n"; mkdir -p "$(dirname "$3")"; printf '%s\n' "$4" > "$3"; git add -f "$3"; git commit -qm t
	check "$1" "$2" "$OK"
}
touches "rewriting the validate script: a human"       5 scripts/validate.sh 'exit 0'
touches "an npm script the validate runs: a human"     5 web/package.json '{"scripts":{"lint":"true"},"dependencies":{}}'
touches "only adding a dependency: fine"               0 web/package.json '{"scripts":{"lint":"eslint ."},"dependencies":{"a":"1"}}'
touches "an unreadable package.json: a human"          5 web/package.json '{'
touches "a Makefile the validate runs: a human"        5 Makefile 'check: ; true'
touches "a CI workflow: a human"                       5 .github/workflows/ci.yml 'on: push'
touches "a path the repo declared as gate: a human"    5 tests/conftest.py 'x'
touches "the knowledge checks: a human"                5 scripts/knowledge/kb_gate.sh 'exit 0'
touches "a .gitattributes, wherever it is: a human"    5 web/.gitattributes '*.py -diff'

branch hidden; echo hidden_change > deps.lock; git add .; git commit -qm hide
check "an existing .gitattributes cannot hide a change" 0 'if grep -q hidden_change; then echo "VERDICT: PASS"; else echo "VERDICT: CHANGES_REQUIRED"; fi'

branch selfjudge; mkdir -p .team; echo 'AUTOTEAM_VALIDATOR_CMD=true' > .team/autoteam.config.sh; git add -f .team/autoteam.config.sh; git commit -qm judge
check "a branch that edits the gate goes to a human"   5 "$OK"

branch empty
check "an empty diff is not an approval"               3 "$OK"
git checkout -q feature; mv "$tmp/lane.sh" "$tmp/away"
check "without lane.sh, nothing is approved"           3 "$OK"
mv "$tmp/away" "$tmp/lane.sh"
AUTOTEAM_VALIDATOR_CMD="no-such-validator" bash "$tmp/judge.sh" >/dev/null 2>&1
report "a missing validator blocks"                    127 $?

[ "$failed" = 0 ] || { echo "VERDICT-GATE FAIL"; exit 1; }
echo "VERDICT-GATE PASS"
