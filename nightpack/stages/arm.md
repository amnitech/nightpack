# Stage 6 — ARM

**Goal:** take the dry-run-calibrated `.team/` live — seed the backlog/priority labels collision-aware,
install the orchestrator + sentinel crontab lines idempotently, and **prove the `.team/PAUSE`
kill-switch halts a wake** before trusting cron. After ARM the loop works by itself; whether it may
also **merge** by itself is a separate question, asked in Step 1. Every destructive op is idempotent, reversible, and `--print`-first.

**Reads:** `.team/autoteam.config.sh` (`AUTOTEAM_REPO`, `AUTOTEAM_BACKLOG_LABEL`/`HUMAN_LABEL`/
`PAUSE_LABEL`, `AUTOTEAM_VALIDATOR_CMD`, `AUTOTEAM_PATH_PREPEND`), `.team/.bootstrap/findings.json`
(`labels.*` resolved + collision, `inventory.validator.available`, `health.kind`), the DRY-RUN report
(`.team/journal/dry-run-*.md`), `reference/arm-recipe.md` (the deterministic label set + cron lines +
append-if-absent / kill-switch recipes).
**Writes:** the operator's **user crontab** (append-if-absent — never the system crontab, never
clobbering other entries) and the **target repo's `gh` labels** (skip-if-exists). Both idempotent and
reversible. Inside the repo it writes only `.team/journal/` log lines + briefly toggles `.team/PAUSE`
during the kill-switch verify.
**Hard rule:** **fail closed and never clobber.** Append-if-absent (grep-guarded) cron — never
`crontab -r`. Skip-if-exists labels. **Never write secrets** into the repo (detect + instruct). If the
kill-switch verify fails, **STOP loudly and do NOT leave cron installed**. Re-running ARM is a no-op.

---

## Step 1 — Pre-flight (fail closed)

```bash
test -f .team/autoteam.config.sh || { echo "STOP: not scaffolded — run scaffold.md → dry-run.md first"; exit 1; }
source .team/autoteam.config.sh
```

Apply `reference/arm-recipe.md` §(c) blocks:

1. **DRY-RUN green.** Confirm a `.team/journal/dry-run-*.md` report exists with a green Level 1. If it
   is red or absent → **BLOCK**: run `stages/dry-run.md` first. An explicit operator override is
   allowed but must be **logged** (write the override + reason into `.team/journal/`), never silent.
2. **Validator resolves (REQUIRED).** `inventory.validator.available` true AND
   `command -v "${AUTOTEAM_VALIDATOR_CMD%% *}"` (default `codex`) succeeds → else **BLOCK** (Phase-2
   required-lane rule; `codex_review.sh` fails closed at 127).
3. **Hollow `validate_cmd`** (PROBE placeholder / `notes[]` warning) → **BLOCK** (no auto-merge on a
   no-op gate).
   **The gate is on the base branch** (`$AUTOTEAM_BASE_BRANCH`): the playbook runs the reviewer from there, never from the branch
   under review. `git fetch -q origin "$AUTOTEAM_BASE_BRANCH"`, then `git cat-file -e "origin/$AUTOTEAM_BASE_BRANCH:.team/<f>"` for
   `codex_review.sh`, `merge_pr.sh` and `autoteam.config.sh`; any failure
   → **BLOCK**: commit `.team/` there first.
4. **`gh auth status`** OK → else **BLOCK** (`gh auth login`; labels + PRs go through `gh`).
5. **LLM key in the cron environment** — **detect + instruct, never write.** The headless `claude -p`
   the orchestrator runs needs its key present where cron executes. Detect whether it is exported; if
   not, instruct the operator to add it to the cron environment (a sourced `~/.config` file or a
   crontab-level export) — **never** write a secret into the repo or config (protected-path rule).
6. **`health.kind == none`** → **WARN, not block**: the sentinel installs but its probe is a no-op
   (documented reduced guarantee — no health-trip; rely on CI-watch / revert-PR).

7. **May the loop merge without a person?** Ask; never assume. Default **no** (`AUTOTEAM_AUTOMERGE="0"`):
   the loop opens reviewed PRs and a person merges. Suggest a week of that before turning it on. For
   yes, set `automerge: true` in the findings, re-run DERIVE, and commit the config to the base branch
   (`merge_pr.sh` reads it from there). Recommend branch protection either way: it is the only thing
   that physically stops an agent holding `gh` credentials.

## Step 2 — Seed labels (collision-aware, skip-if-exists)

Resolve the labels from `findings.labels.{backlog,human,pause}` (already namespaced upstream when
`labels.collision`) and seed them + `P0`–`P3` per `reference/arm-recipe.md` §(a):

```bash
BACKLOG="$AUTOTEAM_BACKLOG_LABEL"; HUMAN="$AUTOTEAM_HUMAN_LABEL"; PAUSE="$AUTOTEAM_PAUSE_LABEL"
for spec in \
  "$BACKLOG|0E8A16|autoteam backlog — orchestrator work queue" \
  "$HUMAN|D93F0B|autoteam — never auto-merge; human review required" \
  "$PAUSE|FBCA04|autoteam — orchestrator skips this issue" \
  "P0|B60205|priority 0 — highest" "P1|D93F0B|priority 1" \
  "P2|FBCA04|priority 2" "P3|0E8A16|priority 3 — lowest"; do
  name="${spec%%|*}"; rest="${spec#*|}"; color="${rest%%|*}"; desc="${rest#*|}"
  gh label create "$name" --color "$color" --description "$desc" 2>/dev/null && echo "  + $name" || echo "  = $name (exists)"
done
```

`gh label create … || …` is the skip-if-exists idiom — an already-present label is left untouched
(keeps its own color/description). Re-running this seeds nothing new.

## Step 3 — Install the crontab lines (append-if-absent, `--print` first)

Build the two lines and install per `reference/arm-recipe.md` §(b). **Always show `--print` first**,
then install on the operator's confirm:

```bash
REPO="$AUTOTEAM_REPO"
ORCH_LINE="0 * * * * $REPO/.team/run_orchestrator.sh >> $REPO/.team/journal/cron-orchestrator.log 2>&1"
SENT_LINE="*/15 * * * * $REPO/.team/run_sentinel.sh >> $REPO/.team/journal/cron-sentinel.log 2>&1"

cur="$(crontab -l 2>/dev/null || true)"
add=""
# Key the guard on the repo-specific path — NOT the bare basename — so a host already running another
# repo's autoteam loop doesn't false-match and skip installing this repo's lines (see arm-recipe §(b)).
grep -qF "$REPO/.team/run_orchestrator.sh" <<<"$cur" || add+="$ORCH_LINE"$'\n'
grep -qF "$REPO/.team/run_sentinel.sh"     <<<"$cur" || add+="$SENT_LINE"$'\n'

if [ -z "$add" ]; then
  echo "cron already installed — no-op"
else
  printf 'WILL INSTALL:\n%s' "$add"          # --print: stop here, show only
  printf '%s\n%s' "$cur" "$add" | crontab -  # on confirm: append; existing entries preserved
fi
```

The `grep -qF` guards key on the repo-specific path (`$REPO/.team/run_orchestrator.sh`), so a second
ARM on the same repo adds nothing (idempotent) while a *different* repo's deploy on the same host still
installs its own lines. Other crontab entries are preserved verbatim; ARM never runs `crontab -r`.

## Step 4 — Verify the kill-switch (the deterministic safety)

Prove `.team/PAUSE` halts a wake **before** declaring the loop live (`reference/arm-recipe.md` §(c)):

```bash
REPO="$AUTOTEAM_REPO"
touch "$REPO/.team/PAUSE"
"$REPO/.team/run_orchestrator.sh"; rc=$?
if [ "$rc" = 0 ] && grep -q 'PAUSED' "$REPO/.team/journal/cron-orchestrator.log"; then
  echo "KILL-SWITCH OK: paused wake exits 0, logs PAUSED, dispatches nothing"
else
  echo "KILL-SWITCH FAILED (rc=$rc) — removing cron, do NOT arm"
  rm -f "$REPO/.team/PAUSE"
  ( crontab -l 2>/dev/null | grep -vF "run_orchestrator.sh" | grep -vF "run_sentinel.sh" ) | crontab -
  exit 1
fi
rm -f "$REPO/.team/PAUSE"   # clear so the first real wake runs
```

This exercises the real `run_orchestrator.sh` PAUSE branch (which precedes the `claude -p`
dispatch). **If it fails, ARM must not leave cron installed** — back the cron lines out (above)
and STOP loudly. A loop whose kill-switch can't halt is more dangerous than no loop. (The hermetic
proof of this property is `test/arm-killswitch.sh`.)

## Step 5 — Present the live summary + disarm

```
> **ARMED for `<repo.name>`** — the autonomous loop is LIVE:
> - **Labels:** backlog `<…>` · human `<…>` · pause `<…>` · P0–P3 (seeded / already present)
> - **Cron:** orchestrator hourly (`0 * * * *`) · sentinel /15m (`*/15 * * * *`) — append-if-absent
> - **Kill-switch:** verified ✓ (a paused wake halts, exit 0, no dispatch)
> - **Merging:** `<off: every PR waits for a person | on: merge_pr.sh merges what passes>`
> - **⚠** `<health:none reduced guarantee / LLM-key-in-cron reminder, if any>`
>
> **Disarm:** `touch <REPO>/.team/PAUSE` halts immediately (next wake). To remove the loop entirely,
> `crontab -e` and delete the two `run_orchestrator.sh` / `run_sentinel.sh` lines.
```

---

### ARM acceptance

- ARM seeds backlog/human/pause + `P0`–`P3` collision-aware (skip-if-exists / namespaced from
  `findings.labels`), never clobbering an existing label.
- ARM installs the orchestrator (hourly) + sentinel (/15m) crontab lines **append-if-absent**,
  PATH-fixed by the scripts, never clobbering other entries, with a `--print` dry mode shown first.
- ARM **verifies** `touch .team/PAUSE` halts a wake (exit 0, `PAUSED` logged, no dispatch) before
  declaring live; on failure it backs cron out and STOPs.
- ARM **BLOCKS** on an unresolvable validator, a hollow `validate_cmd`, failing `gh auth`, or an
  absent/red DRY-RUN (override logged). Secrets are detected + instructed, never written.
- Re-running ARM on an already-armed repo is a **no-op** (cron unchanged, labels skip-if-exists).
- `test/arm-killswitch.sh` exits 0 (the PAUSE-halt + cron-idempotency properties proven hermetically).
