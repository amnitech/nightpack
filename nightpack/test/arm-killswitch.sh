#!/usr/bin/env bash
# arm-killswitch.sh — the safe, hermetic gate for Phase 5 ARM.
#
# Two deterministic checks against scratch state ONLY — it NEVER touches the real crontab or a live
# repo (mirror reference/arm-recipe.md §(b) cron + §(c) kill-switch):
#   (a) PAUSE halt — a temp AUTOTEAM_REPO with a minimal .team/autoteam.config.sh + .team/PAUSE; run
#       the REAL core/team/run_orchestrator.sh; assert it exits 0, logs PAUSED, and NEVER invokes
#       `claude` (the PAUSE check precedes the `claude -p` dispatch — run_orchestrator.sh:28-30 vs :72).
#       A stub `claude` on PATH would create a sentinel file if reached; the test asserts it never does.
#   (b) cron append-if-absent idempotency — run the recipe against a fake crontab STRING twice; assert
#       the two lines are added once, the second run is a no-op, and unrelated lines are preserved.
# Exits nonzero on ANY failure. Hermetic: a temp dir + a string, no real crontab/claude/gh/repo.
#
# Usage: bash test/arm-killswitch.sh ; echo $?   # -> 0
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
KIT="$(cd "$HERE/.." && pwd)"
ORCH_SRC="$KIT/core/team/run_orchestrator.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() { echo "ARM-KILLSWITCH FAIL: $*" >&2; exit 1; }

[ -f "$ORCH_SRC" ] || fail "core run_orchestrator.sh not found at $ORCH_SRC"

# ───────────────────────────────────────────────────────────────────────────
echo "== Check (a): .team/PAUSE halts a wake (real run_orchestrator.sh) =="
# ───────────────────────────────────────────────────────────────────────────
REPO="$tmp/repo"
mkdir -p "$REPO/.team/journal" "$tmp/bin"

# Stub `claude` on the PATH the runner prepends (AUTOTEAM_PATH_PREPEND). If the PAUSE check fails and
# the script falls through to dispatch, this stub fires and drops a sentinel — the test then fails.
cat > "$tmp/bin/claude" <<EOF
#!/usr/bin/env bash
touch "$tmp/claude-was-invoked"
exit 0
EOF
chmod +x "$tmp/bin/claude"

# Minimal config: every AUTOTEAM_* the runner references + no-op probe/deploy. AUTOTEAM_REPO points at
# the scratch repo; AUTOTEAM_PATH_PREPEND puts the stub `claude` first. (unquoted heredoc -> $tmp expands)
cat > "$REPO/.team/autoteam.config.sh" <<EOF
#!/usr/bin/env bash
AUTOTEAM_REPO="$REPO"
AUTOTEAM_PATH_PREPEND="$tmp/bin"
AUTOTEAM_MODEL="opus"
AUTOTEAM_MAX_TURNS="1"
AUTOTEAM_COOLDOWN_SECONDS="0"
AUTOTEAM_BACKLOG_LABEL="team-auto"
AUTOTEAM_HUMAN_LABEL="human-required"
AUTOTEAM_PAUSE_LABEL="paused"
AUTOTEAM_K="1"
AUTOTEAM_WORKTREE_PREFIX="scratch-team"
AUTOTEAM_DOERS="backend-engineer"
AUTOTEAM_VALIDATE_CMD="true"
AUTOTEAM_VALIDATOR_CMD=""
AUTOTEAM_DEPLOY_HINT=""
AUTOTEAM_PROTECTED_PATHS='.env*'
AUTOTEAM_HUMAN_REQUIRED_CLASSES='auth'
autoteam_probe() { echo ""; }
autoteam_deploy() { return 0; }
EOF
bash -n "$REPO/.team/autoteam.config.sh" || fail "scratch config does not parse"

# Use the REAL runner, sourced next to the scratch config (mirrors a live .team/ layout).
cp "$ORCH_SRC" "$REPO/.team/run_orchestrator.sh"
chmod +x "$REPO/.team/run_orchestrator.sh"

# Arm the kill-switch, then run one wake.
touch "$REPO/.team/PAUSE"
bash "$REPO/.team/run_orchestrator.sh"; rc=$?

LOG="$REPO/.team/journal/cron-orchestrator.log"
[ "$rc" = 0 ] || fail "paused wake exited $rc (expected 0)"
echo "  exit 0 on a paused wake"
[ -f "$LOG" ] && grep -q 'PAUSED' "$LOG" || fail "no PAUSED line logged to $LOG"
echo "  PAUSED logged to journal"
[ -e "$tmp/claude-was-invoked" ] && fail "claude WAS invoked despite .team/PAUSE — kill-switch did not halt dispatch"
echo "  claude never invoked (dispatch halted before the claude -p call)"

# Sanity: with PAUSE removed the gate would proceed — assert the PAUSE was the cause, not a broken run.
# (We do NOT actually run an unpaused wake here — that would invoke the stub/real tooling; the absence
# of the sentinel above already proves the PAUSE branch short-circuited.)
rm -f "$REPO/.team/PAUSE"
echo "  PASS (a): kill-switch halts a wake deterministically"

# ───────────────────────────────────────────────────────────────────────────
echo "== Check (b): cron append-if-absent idempotency (fake crontab string) =="
# ───────────────────────────────────────────────────────────────────────────
# Mirror reference/arm-recipe.md §(b) — operate on a STRING, never the real crontab.
FAKE_REPO="/srv/example-repo"
ORCH_LINE="0 * * * * $FAKE_REPO/.team/run_orchestrator.sh >> $FAKE_REPO/.team/journal/cron-orchestrator.log 2>&1"
SENT_LINE="*/15 * * * * $FAKE_REPO/.team/run_sentinel.sh >> $FAKE_REPO/.team/journal/cron-sentinel.log 2>&1"

cron_append_if_absent() {   # $1 = current crontab text; echoes the new crontab text
  local cur="$1" add=""
  # Key on the repo-specific path, mirroring arm-recipe §(b) — NOT the bare basename (which would
  # false-match another repo's autoteam loop already in cron — see Check (c)).
  grep -qF "$FAKE_REPO/.team/run_orchestrator.sh" <<<"$cur" || add+="$ORCH_LINE"$'\n'
  grep -qF "$FAKE_REPO/.team/run_sentinel.sh"     <<<"$cur" || add+="$SENT_LINE"$'\n'
  if [ -z "$add" ]; then printf '%s' "$cur"; else printf '%s\n%s' "$cur" "$add"; fi
}

UNRELATED='0 2 * * * /usr/bin/backup.sh --nightly'
FAKE=$'# m h  dom mon dow   command\n'"$UNRELATED"

out1="$(cron_append_if_absent "$FAKE")"
[ "$(grep -cF 'run_orchestrator.sh' <<<"$out1")" = 1 ] || fail "first install: orchestrator line not added exactly once"
[ "$(grep -cF 'run_sentinel.sh'     <<<"$out1")" = 1 ] || fail "first install: sentinel line not added exactly once"
grep -qF "$UNRELATED" <<<"$out1" || fail "first install: unrelated crontab line was lost"
echo "  first install: both lines added once; unrelated line preserved"

out2="$(cron_append_if_absent "$out1")"
[ "$out2" = "$out1" ] || fail "second install was NOT a no-op (crontab changed)"
[ "$(grep -cF 'run_orchestrator.sh' <<<"$out2")" = 1 ] || fail "second install: orchestrator line duplicated"
[ "$(grep -cF 'run_sentinel.sh'     <<<"$out2")" = 1 ] || fail "second install: sentinel line duplicated"
echo "  second install: no-op (idempotent), no duplicate lines"
echo "  PASS (b): cron install is append-if-absent + idempotent"

# ───────────────────────────────────────────────────────────────────────────
echo "== Check (c): a 2nd repo installs alongside an existing autoteam loop =="
# ───────────────────────────────────────────────────────────────────────────
# Regression for the basename-collision defect (surfaced in Phase 6 second-repo validation): a host
# already running ANOTHER repo's autoteam loop must NOT cause this repo's lines to be skipped. The
# guard keys on the repo-specific path, so the example-repo lines are added even though
# `run_orchestrator.sh`/`run_sentinel.sh` already appear (for a different $REPO).
OTHER='/path/to/your-repo'
OTHER_CRON=$'# other-repo autoteam loop\n'"0 * * * * $OTHER/.team/run_orchestrator.sh >> $OTHER/.team/journal/cron-orchestrator.log 2>&1"$'\n'"*/15 * * * * $OTHER/.team/run_sentinel.sh >> $OTHER/.team/journal/cron-sentinel.log 2>&1"

out3="$(cron_append_if_absent "$OTHER_CRON")"
grep -qF "$FAKE_REPO/.team/run_orchestrator.sh" <<<"$out3" || fail "second-repo: this repo's orchestrator line was NOT added despite another repo's loop present (basename-collision defect)"
grep -qF "$FAKE_REPO/.team/run_sentinel.sh"     <<<"$out3" || fail "second-repo: this repo's sentinel line was NOT added"
grep -qF "$OTHER/.team/run_orchestrator.sh"     <<<"$out3" || fail "second-repo: the other repo's loop was lost"
[ "$(grep -cF '.team/run_orchestrator.sh' <<<"$out3")" = 2 ] || fail "second-repo: expected exactly 2 orchestrator lines (other repo + this repo)"
echo "  second repo's lines added; other repo's loop preserved"
out4="$(cron_append_if_absent "$out3")"   # re-arming the second repo is still a no-op
[ "$out4" = "$out3" ] || fail "second-repo re-arm was not a no-op"
echo "  PASS (c): per-repo idempotency — coexists with other autoteam loops"

echo
echo "ARM-KILLSWITCH PASS"
