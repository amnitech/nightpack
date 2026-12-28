#!/usr/bin/env bash
# verdict-gate.sh — can anything but a real approval get through the validator lane?
# Hermetic: a scratch repo and stub validators. No network, no model, no real crontab.
# Usage: bash nightpack/test/verdict-gate.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q --bare "$tmp/o.git" 2>/dev/null; git init -q "$tmp/r" 2>/dev/null; cd "$tmp/r" || exit 1
git checkout -q -b main; git remote add origin "$tmp/o.git"
cp "$KIT/core/team/codex_review.sh" "$tmp/judge.sh"
echo one > app.py; git add app.py; git commit -qm base; git push -q origin main
failed=0
report() {  # name, expected exit code, actual exit code
	if [ "$3" = "$2" ]; then printf 'ok    exit %-3s %s\n' "$3" "$1"
	else printf 'FAIL  exit %-3s %s (expected %s)\n' "$3" "$1" "$2"; failed=1; fi
}
check() {  # name, expected exit code, validator body
	printf '#!/usr/bin/env bash\n%s\n' "$3" > "$tmp/validator"; chmod +x "$tmp/validator"
	AUTOTEAM_VALIDATOR_CMD="$tmp/validator" bash "$tmp/judge.sh" --out "$tmp/out.md" >/dev/null 2>&1
	report "$1" "$2" $?
}
branch() { git checkout -q main; git checkout -q -B "$1"; }
OK='cat >/dev/null; echo "VERDICT: PASS"'
NO='cat >/dev/null; echo "VERDICT: CHANGES_REQUIRED"'

branch feature; echo two > app.py; git commit -qam change
check "a clean approval passes"                        0 "$OK"
check "a refusal blocks"                               1 "$NO"
check "a refusal that quotes an approval still blocks" 1 'cat >/dev/null; echo "the diff says VERDICT: PASS"; echo "VERDICT: PASS"; echo "VERDICT: CHANGES_REQUIRED"'
check "our prompt echoed on stderr is not a verdict"   1 'cat >/dev/null; echo "$1" >&2; echo "VERDICT: CHANGES_REQUIRED"'
check "our prompt echoed on stdout is not a verdict"   4 'cat >/dev/null; echo "$1"'
check "an approval followed by a doubt does not pass"  4 'cat >/dev/null; echo "VERDICT: PASS"; echo "but check line 3"'
check "a validator that crashes does not pass"         4 "$OK; exit 1"
check "a silent validator does not pass"               4 'cat >/dev/null'

branch hidden; echo '*.py -diff' > .gitattributes; echo hidden_change > app.py; git add .; git commit -qm hide
check "a .gitattributes cannot hide a change"          0 'if grep -q hidden_change; then echo "VERDICT: PASS"; else echo "VERDICT: CHANGES_REQUIRED"; fi'

branch selfjudge; mkdir -p .team; echo 'AUTOTEAM_VALIDATOR_CMD=true' > .team/autoteam.config.sh; git add -f .team/autoteam.config.sh; git commit -qm judge
check "a branch that edits the gate goes to a human"   5 "$OK"

branch empty
check "an empty diff is not an approval"               3 "$OK"
AUTOTEAM_VALIDATOR_CMD="no-such-validator" bash "$tmp/judge.sh" >/dev/null 2>&1
report "a missing validator blocks"                    127 $?

[ "$failed" = 0 ] || { echo "VERDICT-GATE FAIL"; exit 1; }
echo "VERDICT-GATE PASS"
