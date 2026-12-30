#!/usr/bin/env bash
# .team/deploy.sh — bring the main checkout up to date with the base branch, then deploy.
#
# Called after a merge by gate_runner.sh, and at the end of every wake by run_orchestrator.sh.
# Fast-forward only: local edits and untracked files survive, and nothing is ever forced.
# With a commit: that one was just proven good. Deploy it and nothing newer, and lift the hold.
# Usage: deploy.sh [commit]
# Prints what it did. Exit: 0 = up to date or deployed · 1 = a person has to look
set -uo pipefail
# shellcheck disable=SC1091
source "$(dirname "$0")/autoteam.config.sh"
cd "$AUTOTEAM_REPO" || exit 1
B="${AUTOTEAM_BASE_BRANCH:-main}"
exec 6>"$AUTOTEAM_REPO/.team/.deploy.lock"
flock -w 600 6 || { echo "DEPLOY SKIPPED: another deploy is still running"; exit 1; }
[ ! -e "$AUTOTEAM_REPO/.team/PAUSE" ] || { echo "DEPLOY HELD: paused"; exit 1; }
MARK="$AUTOTEAM_REPO/.team/journal/unproven"
[ -z "${1:-}" ] || rm -f "$MARK" "$MARK.tried"
[ ! -e "$MARK" ] || { echo "DEPLOY HELD: $B holds a merge that was never tested as it is now. The gate tests it, then deploys"; exit 1; }
[ ! -e "$AUTOTEAM_REPO/.team/journal/night-red" ] || { echo "DEPLOY HELD: the last night run failed, or is not finished. It is deployed once one passes"; exit 1; }
git fetch origin --quiet || { echo "DEPLOY SKIPPED: git fetch failed"; exit 1; }
NEW="$(git rev-parse --verify -q "${1:-origin/$B}^{commit}")" || { echo "DEPLOY SKIPPED: no commit ${1:-origin/$B}"; exit 1; }
git merge-base --is-ancestor "$NEW" "$B" 2>/dev/null && exit 0
git merge-base --is-ancestor "$B" "$NEW" 2>/dev/null || { echo "DEPLOY SKIPPED: local $B cannot fast-forward to origin/$B, reconcile it by hand"; exit 1; }
[ "$(git branch --show-current)" = "$B" ] || { echo "DEPLOY SKIPPED: the checkout is not on $B"; exit 1; }
git merge --ff-only "$NEW" || { echo "DEPLOY SKIPPED: a local edit collides with an incoming file"; exit 1; }
if autoteam_deploy 6>&-; then echo "DEPLOYED $(git rev-parse --short HEAD)"
else echo "DEPLOY FAILED: the code is in place, the restart is not. Run it by hand: ${AUTOTEAM_DEPLOY_HINT:-autoteam_deploy}"; exit 1; fi
