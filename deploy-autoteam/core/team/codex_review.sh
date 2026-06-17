#!/usr/bin/env bash
# .team/codex_review.sh — external read-only validator for the autoteam merge gate.
#
# Runs an independent, read-only validator as a critic of the current worktree
# branch's changes against origin/main. The validator NEVER writes code: it only
# reviews the diff. Its findings are handed back to the doer to fix.
#
# The validator is PLUGGABLE but REQUIRED. Codex CLI is the built-in default
# (`codex exec -s read-only`); override it by setting AUTOTEAM_VALIDATOR_CMD in
# .team/autoteam.config.sh. If no validator resolves on PATH the gate FAILS CLOSED
# (exit 127) — it must never silently pass when it cannot review.
#
# Validator contract — any AUTOTEAM_VALIDATOR_CMD must:
#   - read the unified diff on stdin,
#   - take the review prompt as its last argument,
#   - emit a review ending in exactly one line: 'VERDICT: PASS' or
#     'VERDICT: CHANGES_REQUIRED'.
#
# Usage:
#   .team/codex_review.sh [--base <branch>] [--out <file>]
#
# Output: the full review is written to <file> (default
#   .team/journal/codex-review-<branch>-<n>.md) AND echoed to stdout.
# Exit: 0 = PASS · 1 = CHANGES_REQUIRED/indeterminate · 2 = usage ·
#       3 = empty diff · 127 = no validator resolvable (fail-closed).

set -uo pipefail

BASE="origin/main"
OUT=""

while [ $# -gt 0 ]; do
	case "$1" in
		--base) BASE="$2"; shift 2 ;;
		--out)  OUT="$2";  shift 2 ;;
		*) echo "unknown arg: $1" >&2; exit 2 ;;
	esac
done

# Resolve the validator: configured command if set, else the built-in Codex
# default. Defensively source the config SoT if present; its absence (e.g. Phase 1
# not merged in this worktree) is fine — we fall back to the in-script default.
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
[ -f "$HERE/autoteam.config.sh" ] && source "$HERE/autoteam.config.sh" 2>/dev/null || true
VALIDATOR_CMD="${AUTOTEAM_VALIDATOR_CMD:-codex exec -s read-only}"   # built-in default = Codex
VALIDATOR_BIN="${VALIDATOR_CMD%% *}"                                 # first word = the binary to pre-flight

if ! command -v "$VALIDATOR_BIN" >/dev/null 2>&1; then
	echo "ERROR: external validator '$VALIDATOR_BIN' not found on PATH." >&2
	echo "       Set AUTOTEAM_VALIDATOR_CMD in .team/autoteam.config.sh to an available" >&2
	echo "       read-only reviewer (diff on stdin, prompt as arg, ends with a VERDICT: line)," >&2
	echo "       or install Codex CLI (the default). The merge gate REQUIRES a validator." >&2
	exit 127
fi

BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"
mkdir -p .team/journal
if [ -z "$OUT" ]; then
	N=1
	while [ -e ".team/journal/codex-review-${BRANCH//\//-}-${N}.md" ]; do N=$((N+1)); done
	OUT=".team/journal/codex-review-${BRANCH//\//-}-${N}.md"
fi

# Make sure the base ref is current so the diff is accurate.
git fetch origin --quiet 2>/dev/null || true

PROMPT="You are an EXTERNAL, INDEPENDENT, read-only validator. Review ONLY the unified diff provided on stdin — do NOT run any shell commands, do NOT explore the repo. Be adversarial and concrete. For each finding give: file:line, severity (blocking | major | minor | nit), and the precise reason. Focus on: correctness bugs the author likely missed, swallowed/silent failures, broken invariants, concurrency/async/IO misuse, security (no plaintext secrets), and whether the change actually fixes its stated root cause rather than masking a symptom. End with exactly one line: 'VERDICT: PASS' if nothing blocking/major remains, otherwise 'VERDICT: CHANGES_REQUIRED'."

DIFF="$(git diff "${BASE}...HEAD")"
if [ -z "$DIFF" ]; then
	echo "ERROR: empty diff vs ${BASE} — nothing to review" >&2
	exit 3
fi

{
	echo "# External validator review (${VALIDATOR_BIN}) — branch ${BRANCH} vs ${BASE}"
	echo ""
} > "$OUT"

# Run the resolved validator: diff piped on stdin, prompt as the last arg.
# $VALIDATOR_CMD is intentionally unquoted so a multi-word command string (e.g.
# the Codex default `codex exec -s read-only`) word-splits into argv — it is
# operator-trusted config, not user input. The prompt stays a single quoted arg.
#
# NOTE on the Codex default: `codex review --base` can't take a custom prompt, and
# its bwrap sandbox fails in nested/headless environments ("Failed RTM_NEWADDR").
# `codex exec -s read-only` with the diff piped on stdin and a no-shell instruction
# is the portable adapter — Codex judges the provided diff without invoking bwrap.
# Any other validator just needs to satisfy the contract documented in the header.
# shellcheck disable=SC2086
printf '%s\n' "$DIFF" | $VALIDATOR_CMD "$PROMPT" 2>&1 | tee -a "$OUT"
rc=${PIPESTATUS[1]}

echo "" >> "$OUT"
# Verdict is derived from the VERDICT line, not the validator's raw exit (which can
# be nonzero on sandbox warnings). Exit 0 = PASS, 1 = CHANGES_REQUIRED/indeterminate.
if grep -qiE 'VERDICT:[[:space:]]*PASS' "$OUT"; then
	echo "_verdict: PASS (validator exit ${rc})_" >> "$OUT"
	echo "Validator review: PASS — saved to $OUT" >&2
	exit 0
fi
echo "_verdict: CHANGES_REQUIRED/indeterminate (validator exit ${rc})_" >> "$OUT"
echo "Validator review: CHANGES_REQUIRED / indeterminate — saved to $OUT" >&2
exit 1
