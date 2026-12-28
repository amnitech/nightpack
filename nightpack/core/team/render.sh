#!/usr/bin/env bash
# .team/render.sh — fill {{AUTOTEAM_*}} tokens in a template from autoteam.config.sh.
# Usage: .team/render.sh <template.tmpl> [--out <file>]   (default: stdout)
#
# Scalar keys only — the override functions (autoteam_probe/autoteam_deploy) are sourced
# at runtime by the scripts, never rendered into markdown. Rendered values MUST be single
# line (sed is line-oriented); the schema keeps them so.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
source "$HERE/autoteam.config.sh"
TMPL="$1"; OUT=""; [ "${2:-}" = "--out" ] && OUT="${3:-}"
KEYS=(AUTOTEAM_REPO AUTOTEAM_BASE_BRANCH AUTOTEAM_MODEL AUTOTEAM_MAX_TURNS AUTOTEAM_K AUTOTEAM_WORKTREE_PREFIX \
      AUTOTEAM_BACKLOG_LABEL AUTOTEAM_HUMAN_LABEL AUTOTEAM_PAUSE_LABEL AUTOTEAM_DOERS \
      AUTOTEAM_VALIDATE_CMD AUTOTEAM_DEPLOY_HINT AUTOTEAM_PROTECTED_PATHS AUTOTEAM_HUMAN_REQUIRED_CLASSES AUTOTEAM_HOLDOUT)
content="$(cat "$TMPL")"
for k in "${KEYS[@]}"; do
	v="${!k}"
	v_esc="$(printf '%s' "$v" | sed -e 's/[&|]/\\&/g')"   # escape sed delimiter + back-ref
	content="$(printf '%s' "$content" | sed "s|{{$k}}|$v_esc|g")"
done
if [ -n "$OUT" ]; then printf '%s\n' "$content" > "$OUT"; else printf '%s\n' "$content"; fi
