#!/usr/bin/env bash
# kb_gate.sh — is the knowledge bundle fit to merge?
# Usage: bash scripts/knowledge/kb_gate.sh [base-ref]     (default: origin/HEAD)
#
# Blocking: the bundle is well-formed, and its generated indexes are current.
# Advisory: which concepts document the files this branch changed. It is printed for the
# reviewer and never fails the gate; what could not be measured is said, not shown as clean.
# Exit: 0 = fit · 1 = not fit
set -uo pipefail
KB="$(cd "$(dirname "$0")" && pwd)/kb.py"
BASE="${1:-origin/HEAD}"
rc=0
python3 "$KB" validate --strict || rc=1
python3 "$KB" reindex --check || { echo "kb_gate: run 'python3 scripts/knowledge/kb.py reindex' and commit the result"; rc=1; }

echo "--- concepts documenting the changed files (vs $BASE)"
if ! changed="$(git diff --name-only "$BASE...HEAD" 2>/dev/null)"; then
	echo "NOT MEASURED: cannot diff against $BASE"
else
	code="$(grep -v '^knowledge/' <<< "$changed")"
	if [ -z "$code" ]; then echo "no code file changed"
	else printf '%s\n' "$code" | tr '\n' '\0' | xargs -0 python3 "$KB" route 2>&1; fi
fi
[ "$rc" = 0 ] && echo "kb_gate: OK" || echo "kb_gate: FAIL"
exit "$rc"
