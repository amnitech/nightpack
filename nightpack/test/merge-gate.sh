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
seq 50 > app.py; echo x > old.py; git add .; git commit -qm base; git push -q origin trunk
mkdir -p "$tmp/base" "$tmp/bin" .team/journal/approvals; cp "$KIT/core/team/merge_pr.sh" "$tmp/base/"
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$LOG"
case "$*" in
	*statusCheckRollup*) [ "$CHECKS" != unreadable ] && echo "$CHECKS" ;;
	*headRefOid*) echo "$SHA $TARGET OPEN" ;;
	"pr view"*"--json state"*) echo "$STATE_AFTER" ;;
	"pr merge"*) exit "$MERGE_RC" ;;
esac
GH
chmod +x "$tmp/bin/gh"; export PATH="$tmp/bin:$PATH"
failed=0
setup() {  # a new branch, every fact green
	git checkout -q trunk; git checkout -q -B work
	AUTO=1 APPROVED=1; export CHECKS="" TARGET=trunk STATE_AFTER=OPEN MERGE_RC=0
}
check() {  # name, expected exit code
	git add -A . ':!.team'; git commit -qm work; SHA="$(git rev-parse HEAD)"; export SHA
	git push -q -f origin HEAD:refs/pull/7/head; : > "$LOG"
	[ "$APPROVED" = 0 ] || : > ".team/journal/approvals/$SHA"
	{ grep -E '^AUTOTEAM_(SENSITIVE_PATHS|MAX_DIFF_LINES)=' "$KIT/core/team/autoteam.config.example.sh"
	  echo "AUTOTEAM_BASE_BRANCH=trunk; AUTOTEAM_HUMAN_LABEL=human; AUTOTEAM_AUTOMERGE=$AUTO"; } > "$tmp/base/autoteam.config.sh"
	bash "$tmp/base/merge_pr.sh" 7 >"$tmp/out" 2>&1; local rc=$? ok=ok tried=0
	grep -q '^pr merge' "$LOG" && tried=1
	[ "$rc" = "$2" ] || ok=FAIL
	# Whatever the exit code says: a merge is attempted if and only if it was allowed.
	if [ "$2" = 0 ] || [ "$MERGE_RC" != 0 ]; then
		[ "$tried" = 1 ] && grep -q -- "--match-head-commit $SHA" "$LOG" || ok=FAIL
	else [ "$tried" = 0 ] || ok=FAIL; fi
	[ "$2" != 5 ] || { grep -q -- '--add-label human' "$LOG" && grep -q '^pr comment' "$LOG"; } || ok=FAIL
	printf '%-5s exit %-3s %s\n' "$ok" "$rc" "$1"
	[ "$ok" = ok ] || { failed=1; sed 's/^/      /' "$tmp/out"; }
}
setup; echo a >> app.py;                             check "a small approved change merges" 0
setup; echo b >> app.py; AUTO=0;                     check "automatic merging off: a person merges" 5
setup; echo c >> app.py; APPROVED=0;                 check "a commit nobody approved does not merge" 3
setup; echo d >> app.py; CHECKS=tests;               check "red or running CI does not merge" 3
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
setup; echo g >> app.py; MERGE_RC=1;                 check "a failed merge is not reported as merged" 3
setup; echo h >> app.py; MERGE_RC=1 STATE_AFTER=MERGED; check "merged, but the cleanup failed: merged" 0
setup; echo i >> app.py; echo stop > .team/PAUSE;    check "a paused loop does not merge" 6
[ "$failed" = 0 ] || { echo "MERGE-GATE FAIL"; exit 1; }
echo "MERGE-GATE PASS"
