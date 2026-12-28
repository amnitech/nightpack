# Stage 5 — DRY-RUN

**Goal:** prove the generated gate is real **before** the loop is armed — run the repo's
`validate_cmd` once on a clean checkout (cheap, high-signal calibration), optionally run one full
**shadow doer iteration** (worktree → implement → full gate incl. the external validator → STOP), and
report green/red. This is the calibration that catches a hollow or wrong gate; it is **not** a
perpetual dry mode (auto-merge is on from the first armed wake — `docs/PRD.md:234-236`).

**Reads:** `.team/autoteam.config.sh` (`AUTOTEAM_VALIDATE_CMD`, `AUTOTEAM_VALIDATOR_CMD`,
`AUTOTEAM_REPO`), `.team/.bootstrap/findings.json` (`inventory.validator.available`, `validate_cmd`,
`notes[]` hollow-gate flag), `reference/arm-recipe.md` §(c) pre-flight blocks, `.team/codex_review.sh`
(the required validator lane).
**Writes (target repo):** only `.team/journal/dry-run-<ts>.md` (the report). A Level-2 shadow run
creates a throwaway worktree it removes; nothing is merged, no label/cron is touched.
**Hard rule:** **never merge.** DRY-RUN runs the real pieces *once* and STOPs. If Level 1 is red the
fix is **upstream** (a wrong `validate_cmd` → re-run PROBE/DERIVE; a missing validator → install it on
the host) — never an ARM-time patch. A hollow gate that "passes" is a **failure**, not a pass.

---

## Step 1 — Pre-flight (fail closed)

Confirm SCAFFOLD ran and the gate is real before exercising it. Source the config and read findings:

```bash
test -f .team/autoteam.config.sh || { echo "STOP: not scaffolded — run stages/scaffold.md first"; exit 1; }
source .team/autoteam.config.sh
test -f .team/orchestrator.md && test -f .team/codex_review.sh || { echo "STOP: incomplete .team/ — re-run SCAFFOLD"; exit 1; }
```

Apply the `reference/arm-recipe.md` §(c) blocks — DRY-RUN owns the first two:

1. **Validator resolves (REQUIRED).** From `findings.inventory.validator.available` AND a live check
   of the resolved binary:
   ```bash
   VBIN="${AUTOTEAM_VALIDATOR_CMD:-codex exec -s read-only}"; VBIN="${VBIN%% *}"
   command -v "$VBIN" >/dev/null 2>&1 || { echo "BLOCK: validator '$VBIN' not on PATH"; exit 1; }
   ```
   If `inventory.validator.available` is `false` or the binary is unresolvable → **BLOCK** with the
   remediation (install/auth the validator, or set `AUTOTEAM_VALIDATOR_CMD`). The gate must never
   silently pass when it cannot review (`codex_review.sh` fails closed, exit 127).
2. **`validate_cmd` is not hollow.** If `findings.validate_cmd` is the PROBE placeholder, or
   `findings.notes[]` carries the "hollow validate gate" warning → **BLOCK**: a green dry-run on a
   no-op gate is not a calibration. Fix upstream (set a real composite command, re-run DERIVE).

Only when both pass does DRY-RUN proceed to execute the gate.

## Step 2 — Level 1 (always): run `validate_cmd` on a clean checkout

The cheap, high-signal calibration — run the composite gate on the current clean tree and capture the
exit status:

```bash
cd "$AUTOTEAM_REPO"
git status --porcelain   # note a dirty tree in the report; Level 1 measures the gate, not WIP
echo "+ $AUTOTEAM_VALIDATE_CMD"
bash -c "$AUTOTEAM_VALIDATE_CMD"; level1_rc=$?
echo "validate_cmd exit: $level1_rc"
```

- `level1_rc == 0` → the gate runs green on a clean checkout — the calibration the auto-merge loop
  depends on. Record it.
- `level1_rc != 0` → **red**. Do NOT arm. The fix is **upstream**: if the command itself is wrong, the
  fix is in PROBE/findings (re-run DERIVE); if the repo's own tests are red, that is a repo problem to
  fix before arming an auto-merger on top of it. Report the failing output verbatim — never massage it
  into a pass.

> A non-zero exit here is the single most valuable signal DRY-RUN produces: it is exactly the gate the
> orchestrator will trust on every wake. A green Level 1 on a *hollow* command (already blocked in
> Step 1) is not a pass.

## Step 3 — Level 2 (optional, operator-gated): one shadow doer iteration

Only if the operator opts in (it costs an LLM iteration). Pick a seeded/sample backlog issue (or a
synthetic one) and run **one** full doer iteration, ending in the gate — **never a merge**:

1. Create a throwaway worktree (`../$AUTOTEAM_WORKTREE_PREFIX-dryrun-<slug>`), dispatch the matching
   doer (`AUTOTEAM_DOERS`) to implement upstream + tests there.
2. Run the **full gate** in the worktree: `$AUTOTEAM_VALIDATE_CMD`, the advisory reviewers, then
   `.team/codex_review.sh --base origin/main` (exit 0 is the only pass).
3. **STOP — do not merge, do not `gh pr ready`/`gh pr merge`.** Capture the would-be PR (the diff
   summary + the validator VERDICT) for the report.
4. Remove the worktree:
   ```bash
   git worktree remove "../$AUTOTEAM_WORKTREE_PREFIX-dryrun-<slug>" --force 2>/dev/null || true
   ```

If `codex_review.sh` exits 127 (no validator) or 4 (no valid verdict) here, that is the same required-lane block as Step 1 —
surface it, do not treat an un-runnable validator as a pass.

## Step 4 — Write the report + GATE before ARM

Write `.team/journal/dry-run-<ts>.md` (`ts=$(date -u +%FT%TZ)`-style) capturing: the Level-1 command +
exit status (+ tail of output on failure), the dirty-tree note, and — if Level 2 ran — the would-be PR
diff summary + validator VERDICT. Then present the **GATE**:

> **DRY-RUN for `<repo.name>`** (calibration — nothing merged, no labels, no cron):
> - **Level 1** — `<AUTOTEAM_VALIDATE_CMD>` → **exit `<rc>`** (`green`/`red`)
> - **Level 2** — `<ran: would-be PR #… , validator VERDICT: PASS/CHANGES_REQUIRED>` / `skipped`
> - **Validator:** `<AUTOTEAM_VALIDATOR_CMD or codex default>` — resolved on PATH ✓
> - **⚠ Warnings:** `<health:none reduced guarantee, dirty tree, …>`
> - **Report:** `.team/journal/dry-run-<ts>.md`
>
> **Level 1 green → proceed to ARM (`stages/arm.md`).** Level 1 red or the gate hollow → **fix
> upstream and re-run DRY-RUN**; do not arm a loop on a gate that does not run green.

Wait for the operator's confirm before ARM. A red Level 1 blocks ARM unless the operator gives an
explicit override (which ARM logs).

---

### DRY-RUN acceptance

- Level 1 **always** runs `AUTOTEAM_VALIDATE_CMD` on a clean checkout and reports its exit status;
  nothing is ever merged (no `gh pr merge`, no label, no cron in this stage).
- DRY-RUN **BLOCKS** when the validator is unresolvable (`inventory.validator.available:false` or the
  binary is off PATH) or when `validate_cmd` is the PROBE hollow placeholder — fail closed, with the
  upstream remediation, never a silent pass.
- A Level-2 shadow run dispatches a doer, runs the full gate incl. `.team/codex_review.sh`, and STOPs
  at the would-be PR — the throwaway worktree is removed, no PR is merged.
- The report lands in `.team/journal/dry-run-<ts>.md`; the summary GATEs on a green Level 1 before ARM.
- A red Level 1 points the operator **upstream** (PROBE/DERIVE re-run), not at an ARM patch.
