#!/usr/bin/env bash
# .team/lane.sh — how much checking does this change deserve, and may it merge without a person?
#
# Decided from the diff alone, by rules, never by a model. Every other script asks this one, so
# there is a single definition of "sensitive" and of "part of the gate".
#
#   LANE=0  light     every file matches AUTOTEAM_LIGHT_PATHS and the diff is small.
#                     Quick validation, no second model.
#   LANE=1  ordinary  Full validation and the external reviewer.
#   LANE=2  risk      Sensitive path, deletion, large diff, or a change to the gate itself.
#                     Same checks as lane 1 (or AUTOTEAM_VALIDATE_FULL_CMD), then a person merges.
#                     With AUTOTEAM_AUTOMERGE=all it also prints ALONE=1: no person before the merge,
#                     the owner reads about it the next morning. Never when a test is deleted, nor for .team/ itself: what stops the
#                     machine, and what it may do, is not for the machine to change.
#
# AUTOTEAM_MERGE_PATHS: the parts of the product where the setup saw the checks catch a break. A change to
# any other file is LANE=2 and never ALONE, and its WHY says what is missing. Empty = the owner did not limit it.
# The pages of knowledge/ do not count there.
#
# Usage: lane.sh <base-ref> <commit>               prints LANE=<n>, then one WHY=<reason> per line
#        lane.sh --gate-files <base-ref> <commit>  prints the changed files that are part of the gate
# Exit:  0 = decided · 2 = usage · 3 = could not decide (it still prints LANE=2: doubt is risk)
#
# Run the copy that lives on the BASE branch: a branch must not be able to declare itself light.
set -uo pipefail
ONLY_GATE=0; [ "${1:-}" = --gate-files ] && { ONLY_GATE=1; shift; }
[ $# = 2 ] || { echo "usage: lane.sh [--gate-files] <base-ref> <commit>" >&2; exit 2; }
BASE="$1"; SHA="$2"; RANGE="$BASE...$SHA"
HERE="$(cd "$(dirname "$0")" && pwd)"
cannot() { [ "$ONLY_GATE" = 1 ] || printf 'LANE=2\nWHY=could not decide: %s\n' "$*"; echo "ERROR: $*" >&2; exit 3; }
# shellcheck disable=SC1091
[ ! -f "$HERE/autoteam.config.sh" ] || source "$HERE/autoteam.config.sh" || cannot "unreadable config next to $0"

CHANGED="$(git -c core.quotePath=false diff --name-only --no-renames "$RANGE")" || cannot "cannot diff against $BASE"
[ -n "$CHANGED" ] || cannot "empty diff"

# ── What is part of the gate: .team/, the knowledge checks, what instructs or configures an agent
# (the reviewer reads it too), CI, .gitattributes (it decides what a diff shows), and whatever the
# validate commands run. Git puts a name with a quote, a tab or a backslash between quotes, where no
# pattern below would match it: such a name counts as well. A branch that rewrites the entry point of
# its own tests can always turn them green.
GATE_FILES="$(grep -iE '^"|^(\.team|\.github|scripts/knowledge)/|(^|/)\.(claude|codex|agents|gemini|cursor)/|(^|/)(\.gitattributes|\.mcp\.json|\.cursorrules)$|(^|/)(CLAUDE|AGENTS?|GEMINI)(\.[a-z]+)?\.md$' <<< "$CHANGED" || true)"
add_gate_file() { grep -qxF -- "$1" <<< "$GATE_FILES" || GATE_FILES="${GATE_FILES:+$GATE_FILES$'\n'}$1"; }

set -f   # the lists below are shell patterns to match, not files to expand
# Extra gate paths chosen by the repo: space-separated shell patterns (`*` also crosses `/`).
for pat in ${AUTOTEAM_GATE_PATHS:-}; do
	while IFS= read -r f; do
		# shellcheck disable=SC2053
		[[ "$f" == $pat ]] && add_gate_file "$f"
	done <<< "$CHANGED"
done

# Files the commands name (`bash scripts/validate.sh`), or run through a task runner.
COMMANDS="${AUTOTEAM_VALIDATE_CMD:-} ; ${AUTOTEAM_VALIDATE_LIGHT_CMD:-} ; ${AUTOTEAM_VALIDATE_FULL_CMD:-} ; ${AUTOTEAM_PREPARE_CMD:-} ; ${AUTOTEAM_NIGHTLY_CMD:-}"
WORDS="$(tr -s '();&|<>"'"'"' \t' '\n' <<< "$COMMANDS" | sed 's|^\./||')"
for w in $WORDS; do
	case "$w" in
		make|gmake) pats='Makefile makefile GNUmakefile *.mk' ;;
		just)       pats='justfile Justfile .justfile' ;;
		task)       pats='Taskfile.yml Taskfile.yaml' ;;
		*[./]*)     pats="$w" ;;
		*) continue ;;
	esac
	for pat in $pats; do
		while IFS= read -r f; do
			# shellcheck disable=SC2053
			[[ "$f" == $pat || "$f" == */$pat ]] && add_gate_file "$f"
		done <<< "$CHANGED"
	done
done

# npm-like runners read their commands from package.json, which ordinary changes edit too: only
# a change to its "scripts" block counts. Unreadable means changed.
pkg_scripts() {
	git cat-file -e "$1" 2>/dev/null || { echo absent; return 0; }
	git show "$1" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("scripts"), sort_keys=True))' 2>/dev/null
}
if grep -qxE 'npm|npx|pnpm|yarn|bun' <<< "$WORDS"; then
	MB="$(git merge-base "$BASE" "$SHA")" || cannot "no common ancestor with $BASE"
	while IFS= read -r f; do
		case "$f" in package.json|*/package.json) ;; *) continue ;; esac
		before="$(pkg_scripts "$MB:$f")" && after="$(pkg_scripts "$SHA:$f")" && [ "$before" = "$after" ] || add_gate_file "$f"
	done <<< "$CHANGED"
fi
if [ "$ONLY_GATE" = 1 ]; then [ -z "$GATE_FILES" ] || printf '%s\n' "$GATE_FILES"; exit 0; fi

# ── The lane.
DELETED="$(git -c core.quotePath=false diff --name-only --no-renames --diff-filter=D "$RANGE")" || cannot "diff failed"
# One test less in a file that stays, or one that is skipped now, says as little. Counted over all test files, so moving one is fine.
# Known: the usual words of Python, JavaScript, Go, Rust, Java, C#, Ruby and PHP. In another language only the reviewer sees it, and
# only the reviewer sees that a test was replaced by one that checks less.
TESTS='(^|/)(tests?|__tests__|specs?|e2e|cypress)/|(^|/)tests?[._][^/]*$|(^|/)test_[^/]*$|[._-](tests?|specs?)\.[^/]+$|(Tests?|Spec)\.[A-Za-z]+$|(^|/)conftest\.py$'
FEWER="$(git -c core.quotePath=false diff -U0 --text --no-color --src-prefix=a/ --dst-prefix=b/ --no-renames --no-ext-diff --no-textconv --diff-filter=d "$RANGE" | tr -d '\r' | TESTS="$TESTS" python3 -c '
import collections, os, re, sys
name, page = re.compile(os.environ["TESTS"]), re.compile(r"(^|/)docs?/.*\.(md|txt|rst)$", re.I)
a_test = re.compile(r"""^\s*(async\s+)?def\s+test|^\s*(it|test|specify)(\.(?!before|after|describe|use|step|set)\w+)*\s*[(\["\x27`]|^\s*func\s+(\(.*\)\s*)?Test|^\s*@(Test|ParameterizedTest)\b|^\s*\[(Fact|Theory|Test|TestMethod|TestCase)\b|\bfunction\s+test""")
rust = re.compile(r"^\s*#\[(\w+::)*test\b")
off = re.compile(r"""^\s*@(pytest\.mark\.|unittest\.)?(skip|xfail)|\b(it|test|describe)\.(skip|todo|only|fixme)\b|^\s*[xf](it|test|describe)\b|\bt\.Skip|^\s*#\[ignore|^\s*@(Disabled|Ignore)\b|\bpytest\.skip\(|\bself\.skipTest\(|^\s*\[(Fact|Theory)\b.*\bSkip\s*=|^\s*skip\s*(["\x27(]|$)""")
tests, skips, inside, code, head = 0, collections.Counter(), False, False, False
for line in sys.stdin.buffer.read().decode("utf-8", "replace").split("\n"):
    if line.startswith("diff --git "): head, inside, code = True, False, False
    elif head and line.startswith(("--- a/", "+++ b/")):
        file = line[6:].rstrip("\t"); code = file.endswith(".rs"); inside = inside or bool(name.search(file)) and not page.search(file)
    elif line.startswith("@@"): head = False
    elif not head and (inside or code) and line[:1] in ("+", "-"):
        way, text = 1 if line[0] == "+" else -1, line[1:]
        tests += way * bool(rust.search(text) or inside and a_test.search(text))
        if off.search(text): skips[text.strip()] += way
new = sum(n for n in skips.values() if n > 0)
print("%d fewer in the files that stay" % -tests if tests < 0 else "%d skipped" % new if new else "")')" || cannot "cannot count the tests"
# Counted on the patch: --numstat reports no lines at all for a file marked -diff in .gitattributes.
N_LINES="$(git diff -U0 --text --no-renames --no-ext-diff --no-textconv "$RANGE" \
	| awk '/^diff --git /{h=1} /^@@/{h=0; next} !h && /^[+-]/{n++} END{print n+0}')" || cannot "diff failed"
MAX="${AUTOTEAM_MAX_DIFF_LINES:-400}"; LIGHT_MAX="${AUTOTEAM_LIGHT_MAX_LINES:-150}"
[[ "$MAX" =~ ^[0-9]+$ ]] || cannot "AUTOTEAM_MAX_DIFF_LINES is not a number"
[[ "$LIGHT_MAX" =~ ^[0-9]+$ ]] || cannot "AUTOTEAM_LIGHT_MAX_LINES is not a number"

why=()
[ -z "$GATE_FILES" ] || why+=("changes the gate itself: $(paste -sd' ' - <<< "$GATE_FILES")")
if [ -n "${AUTOTEAM_SENSITIVE_PATHS:-}" ]; then
	HIT="$(grep -iE -- "$AUTOTEAM_SENSITIVE_PATHS" <<< "$CHANGED")"; rc=$?
	[ "$rc" -le 1 ] || cannot "AUTOTEAM_SENSITIVE_PATHS is not a valid regex"
	[ -z "$HIT" ] || why+=("sensitive path: $(paste -sd' ' - <<< "$HIT")")
fi
# A test that is gone cannot turn red, so nothing green says whether this one may go. A person does, whatever AUTOMERGE says.
LOST="$(grep -E -- "$TESTS" <<< "$DELETED" | grep -viE '(^|/)docs?/.*\.(md|txt|rst)$' | paste -sd' ' -)"
[ -z "$FEWER" ] || { LOST="${LOST:+$LOST, }$FEWER"; why+=("tests are taken away: $FEWER"); }
[ -z "$DELETED" ] || why+=("deletes or renames: $(paste -sd' ' - <<< "$DELETED")")
[ "$N_LINES" -le "$MAX" ] || why+=("$N_LINES changed lines, more than $MAX")
unproven=""
if [ -n "${AUTOTEAM_MERGE_PATHS:-}" ] && [ "${AUTOTEAM_AUTOMERGE:-0}" != 0 ]; then
	while IFS= read -r f; do
		ok=0
		case "$f" in knowledge/*.md) ok=1 ;; esac   # a page: no test can break on it. The reviewer reads it, and its own check runs
		# shellcheck disable=SC2053
		for pat in $AUTOTEAM_MERGE_PATHS ${AUTOTEAM_LIGHT_PATHS:-}; do [[ "$f" == $pat ]] && ok=1; done
		[ "$ok" = 1 ] || unproven="${unproven:+$unproven }$f"
	done <<< "$CHANGED"
	[ -z "$unproven" ] || why+=("outside the parts proven for automatic merging: $unproven")
fi
if [ "${#why[@]}" -gt 0 ]; then
	echo LANE=2; printf 'WHY=%s\n' "${why[@]}"
	if [ "${AUTOTEAM_AUTOMERGE:-0}" = all ]; then
		# A name between quotes may hide any path: it counts as .team/ too.
		if grep -qiE '^"|^\.team/' <<< "$GATE_FILES"; then echo "WHY=.team/ is only changed by a person"
		elif [ -n "$LOST" ]; then echo "WHY=a test is taken away: $LOST"
		elif [ -n "$unproven" ]; then :   # said above
		elif [ -z "${AUTOTEAM_NIGHTLY_CMD:-}" ] || [ "${AUTOTEAM_MORNING:-0}" != 1 ]; then echo "WHY=merging risky changes alone needs a night run and the morning page (AUTOTEAM_NIGHTLY_CMD, AUTOTEAM_MORNING)"
		else echo ALONE=1; fi
	fi
	exit 0
fi

light=0
if [ -n "${AUTOTEAM_LIGHT_PATHS:-}" ] && [ "$N_LINES" -le "$LIGHT_MAX" ]; then
	light=1
	while IFS= read -r f; do
		ok=0
		# shellcheck disable=SC2053
		for pat in $AUTOTEAM_LIGHT_PATHS; do [[ "$f" == $pat ]] && ok=1; done
		[ "$ok" = 1 ] || light=0
	done <<< "$CHANGED"
	# A symlink or a submodule is not a document, whatever its name.
	git diff --raw --no-renames "$RANGE" | awk '$2 ~ /^1[26]0000$/ {f=1} END {exit f}' || light=0
fi
if [ "$light" = 1 ]; then printf 'LANE=0\nWHY=only light paths, %s changed lines\n' "$N_LINES"
else printf 'LANE=1\nWHY=ordinary change, %s changed lines\n' "$N_LINES"; fi
