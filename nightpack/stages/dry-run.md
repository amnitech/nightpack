# Stage 5 — DRY-RUN

**Goal:** prove the generated gate is real **before** the loop is armed — run the repo's
`validate_cmd` once in a fresh worktree (cheap, high-signal calibration), optionally take one
**real pull request** through the gate without merging it, and report green/red. This is the calibration that catches a hollow or wrong gate; it is **not** a
perpetual dry mode.

**Reads:** `.team/autoteam.config.sh` (`AUTOTEAM_VALIDATE_CMD`, `AUTOTEAM_VALIDATOR_CMD`,
`AUTOTEAM_REPO`), `.team/.bootstrap/findings.json` (`inventory.validator.available`, `validate_cmd`,
`notes[]` hollow-gate flag), `.team/codex_review.sh` (the required external reviewer).
**Writes (target repo):** only `.team/journal/dry-run-<ts>.md` (the report). Level 1 uses a
throwaway worktree it removes. Level 2 leaves one open pull request. Nothing is merged, no cron is touched.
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

Then two blocks:

1. **The external reviewer is installed.** `command -v "${VBIN%% *}"` with
   `VBIN="${AUTOTEAM_VALIDATOR_CMD:-codex exec -s read-only}"`. Missing → **BLOCK**: install and sign in, or
   set another one. Then prove that it answers, because "installed" is not "signed in":
   ```bash
   printf 'diff --git a/x b/x\n+ok\n' | $VBIN "End with exactly one line: 'VERDICT: PASS'."
   ```
2. **`validate_cmd` checks something.** The PROBE placeholder, or a "hollow validate gate" note → **BLOCK**.
   Fix upstream: set a real command in the findings, re-run DERIVE.

## Step 2 — Level 1 (always): the checks, exactly as the gate will run them

In a **fresh worktree**, because that is where the gate runs. This is what finds a missing `npm ci`, a venv
or a `.env` that only exists in the operator's checkout.

```bash
W="$(dirname "$AUTOTEAM_REPO")/$AUTOTEAM_WORKTREE_PREFIX-dryrun"
git fetch -q origin "$AUTOTEAM_BASE_BRANCH" && git worktree add -q --detach "$W" "origin/$AUTOTEAM_BASE_BRANCH"
( cd "$W" && time bash -c "{ ${AUTOTEAM_PREPARE_CMD:-:}
} && { $AUTOTEAM_VALIDATE_CMD
}" ); echo "level 1: exit $?"
git worktree remove --force "$W"
```

- **Green** → record it, with how long it took. `AUTOTEAM_GATE_TIMEOUT` must be at least three times that.
- **Red because the worktree lacks something** → set `prepare_cmd` in the findings (for example
  `npm ci`, or `cp "$AUTOTEAM_REPO/.env.test" .env`), re-run DERIVE, try again.
- **Red because the project's own tests fail** → do not arm. Every pull request would be told to wait for
  the base branch. Report the output verbatim.

## Step 3 — Level 2 (optional): one real pull request, judged but not merged

Offer it; it costs one agent run. It needs `.team/` pushed on the base branch and `AUTOTEAM_AUTOMERGE="0"`.
Dispatch one doer (`AUTOTEAM_DOERS`) on a small issue until its pull request exists, then:

```bash
.team/gate_runner.sh --once <pr>
```

Nothing can merge. Show the operator the comment it left on the pull request: that is what the loop will
produce every night.

## Step 4 — Write the report + GATE before ARM

Write `.team/journal/dry-run-<ts>.md` (`ts=$(date -u +%FT%TZ)`-style) capturing: the Level-1 command +
exit status (+ tail of output on failure), how long it took, and — if Level 2 ran — the pull
request and the gate's verdict. Then present the **GATE**:

> **DRY-RUN for `<repo.name>`** (calibration — nothing merged, no cron):
> - **Level 1** — `<AUTOTEAM_VALIDATE_CMD>` in a fresh worktree → **exit `<rc>`** in `<duration>`
> - **Level 2** — `<ran: PR #…, the gate says …>` / `skipped`
> - **Validator:** `<AUTOTEAM_VALIDATOR_CMD or codex default>` — answers ✓
> - **⚠ Warnings:** `<health:none reduced guarantee, …>`
> - **Report:** `.team/journal/dry-run-<ts>.md`
>
> **Level 1 green → proceed to ARM (`stages/arm.md`).** Level 1 red or the gate hollow → **fix
> upstream and re-run DRY-RUN**; do not arm a loop on a gate that does not run green.

Wait for the operator's confirm before ARM. A red Level 1 blocks ARM unless the operator gives an
explicit override (which ARM logs).

---

### DRY-RUN acceptance

- Level 1 **always** runs the setup and validate commands in a fresh worktree and reports exit status and
  duration; nothing is ever merged in this stage.
- DRY-RUN **BLOCKS** when the validator is unresolvable (`inventory.validator.available:false` or the
  binary is off PATH) or when `validate_cmd` is the PROBE hollow placeholder — fail closed, with the
  upstream remediation, never a silent pass.
- Level 2, if chosen, ends with one open pull request and the gate's comment on it.
- The report lands in `.team/journal/dry-run-<ts>.md`; the summary GATEs on a green Level 1 before ARM.
- A red Level 1 points the operator **upstream** (PROBE/DERIVE re-run), not at an ARM patch.
