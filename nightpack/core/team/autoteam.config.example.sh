#!/usr/bin/env bash
# autoteam.config.example.sh — TEMPLATE / EXAMPLE (values blanked).
#
# This is the SINGLE SOURCE OF TRUTH a deployed repo fills in. Phase 4 (DERIVE+SCAFFOLD) generates
# the real `.team/autoteam.config.sh` from `.team/.bootstrap/findings.json` and drops it next to the
# core scripts. The core runner/sentinel/render.sh carry NO repo values — everything repo-specific
# lives HERE. This example documents every key with neutral placeholders; do NOT ship it filled with
# one repo's values (that's how the kit leaks).
#
# Sourced by run_orchestrator.sh + run_sentinel.sh; the scalar keys are rendered into the *.tmpl
# files by render.sh. The override functions (autoteam_probe/autoteam_deploy) are sourced at runtime,
# never rendered.

# ── Identity & runtime ──
AUTOTEAM_REPO="/abs/path/to/repo"                 # findings.repo.root
AUTOTEAM_BASE_BRANCH="main"                       # findings.repo.default_branch — what doers branch from and merge into
AUTOTEAM_PATH_PREPEND="$HOME/.local/bin"          # findings.path_prepend — dir of local tools (codex) for cron PATH; "" if none
AUTOTEAM_MODEL="opus"                             # findings.model
AUTOTEAM_MAX_TURNS="400"                          # findings.max_turns
AUTOTEAM_COOLDOWN_SECONDS="18000"                 # findings.cooldown_seconds — back-off after a genuine usage-limit BLOCK
AUTOTEAM_RUN_TIMEOUT="7200"                       # findings.run_timeout_seconds — one wake is stopped after this long

# ── Backlog / labels / batch ──
AUTOTEAM_BACKLOG_LABEL="team-auto"                # findings.labels.backlog  (namespaced if labels.collision)
AUTOTEAM_HUMAN_LABEL="human-required"             # findings.labels.human
AUTOTEAM_PAUSE_LABEL="paused"                     # findings.labels.pause
AUTOTEAM_K="3"                                    # findings.k — max non-conflicting items per iteration
AUTOTEAM_WORKTREE_PREFIX="<repo>-team"            # findings.worktree_prefix — ../<prefix>-<n>-<slug>

# ── Doers (playbook dispatch; names must match .claude/agents/<name>.md) ──
# Generated per-repo in Phase 4, one per findings.domains entry (archetype + stack facts).
AUTOTEAM_DOERS="<backend-doer> <frontend-doer> <infra-doer>"

# ── Gate ──
# gate_runner.sh runs these in a fresh worktree of the pull request, merged with the base branch.
AUTOTEAM_PREPARE_CMD=""                           # findings.prepare_cmd — installs what a fresh worktree lacks (e.g. npm ci); "" if nothing
AUTOTEAM_VALIDATE_CMD="<validate cmd>"            # findings.validate_cmd — composite gate, a shell command (make ci, or a && chain)
AUTOTEAM_VALIDATE_LIGHT_CMD=""                    # findings.validate_light_cmd — quicker checks for lane 0; "" = the same command
AUTOTEAM_VALIDATE_FULL_CMD=""                     # findings.validate_full_cmd — heavier checks for lane 2; "" = the same command
AUTOTEAM_GATE_TIMEOUT="3600"                      # findings.gate_timeout_seconds — checks slower than this are stopped, not failed
AUTOTEAM_FIX_ROUNDS="3"                           # findings.fix_rounds — automatic fixes before a person; 0 = never fix
AUTOTEAM_LIGHT_PATHS=""                           # findings.light_paths — lane 0: small changes that touch only these skip the
                                                  # external reviewer (e.g. "docs/* *.md"). "" = everything is reviewed
AUTOTEAM_LIGHT_MAX_LINES="150"                    # findings.light_max_lines — above this, never lane 0
AUTOTEAM_VALIDATOR_CMD=""                         # findings.inventory.validator.resolved_cmd — external read-only
                                                  # validator; empty = core default `codex exec -s read-only` (codex_review.sh)

AUTOTEAM_GATE_PATHS=""                            # findings.gate_paths — extra files that ARE the gate (shell patterns, space-separated).
                                                  # Already covered: .team/ .claude/ .github/ scripts/knowledge/ .gitattributes CLAUDE.md AGENTS.md
                                                  # and whatever the commands above name or run through make/just/task/npm

# ── Merge (merge_pr.sh). A match, a deletion or a large diff goes to a person. ──
AUTOTEAM_AUTOMERGE="0"                            # findings.automerge — 0: every PR waits for a person; 1: merge_pr.sh may merge
AUTOTEAM_MAX_DIFF_LINES="400"                     # findings.max_diff_lines — added + removed
AUTOTEAM_SENSITIVE_PATHS='(^|[/_.-])(auth|oauth|login|session|permission|payment|billing|invoice|credit|wallet|secret|credential|crypto|migration)s?([/_.-]|$)|(^|/)\.env|\.sql$'
                                                  # findings.sensitive_paths — extended regex on changed paths, case-insensitive

AUTOTEAM_PACKET="1"                               # findings.review_packet — 1: an agent writes a one-screen page for the person who
                                                  # decides on a risky change; 0: they only get the reasons

AUTOTEAM_HOLDOUT="0"                              # findings.holdout — 1: hidden scenarios are written from each issue before the
                                                  # work, and judged afterwards without the diff (two more model calls per item)
AUTOTEAM_HOLDOUT_CMD=""                           # findings.holdout_cmd — the judge; "" = the external reviewer's command

# ── Deploy hint (human-readable string rendered into the playbook; real deploy = autoteam_deploy) ──
AUTOTEAM_DEPLOY_HINT="<deploy cmd>"               # findings.deploy.cmd  (empty/none if a merge is live with no restart)

# ── Rendered into playbook/contract (human-readable lists, ' · '-joined) ──
AUTOTEAM_PROTECTED_PATHS='.env* · <agent-instructions-file> · <secrets/credentials> · <vendored/reference dirs> · system crontab'
AUTOTEAM_HUMAN_REQUIRED_CLASSES='auth · money/payments · destructive SQL (DROP/ALTER/rename) · secrets / .env · upstream API contract · file deletions · diff > ~400 lines'

# ── Health probe (sentinel). Echo a failure reason; empty string = healthy. ──
# Generated from findings.health. Examples by kind:
#   http:    curl + grep healthy_patterns   |   systemd: systemctl is-active --quiet <unit>
#   docker:  docker inspect health          |   ci: gh run list green   |   none: echo "" (always healthy)
autoteam_probe() {
	local f=""
	# <PHASE 4 fills this from findings.health — http/systemd/docker/ci/none>
	# Example (http): if ! curl -fsS --max-time 8 "<probe_hint>" | grep -q '<healthy_pattern>'; then f="health check failed"; fi
	echo "$f"
}

# ── Deploy (post-merge; nonzero = failed). Generated from findings.deploy. "none" => `return 0`. ──
autoteam_deploy() {
	# <PHASE 4 fills this from findings.deploy.cmd>
	# Example (systemd): sudo -n systemctl restart <unit>
	return 0
}
