# Implement Cookbook

Execute a plan file step by step with validation gates. No auto-retry — failures are surfaced to the user.

**Input**: `$ARGUMENTS` — path to a `.plan.md` file, or omit to auto-detect the latest plan. Optional: `--base <branch>` to override base branch.

---

## Phase 0: DETECT — Project Environment

### 0.1 Identify the Stack You're Touching

From the plan's "Files to Change", determine which stack(s) from the project map you touch. Note
their test / lint / typecheck commands — you'll run the scoped ones incrementally and the composite
`{{VALIDATE_CMD}}` at the end.

### 0.2 Detect Base Branch

1. **Check arguments**: If `$ARGUMENTS` contains `--base <branch>`, extract that value
2. **Auto-detect from remote**:
   ```bash
   git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@'
   ```
3. **Fallback**:
   ```bash
   git remote show origin 2>/dev/null | grep 'HEAD branch' | awk '{print $NF}'
   ```
4. **Last resort**: `main`

**Store as `{base-branch}`** — use for ALL branch comparisons.

### 0.3 Identify Validation Commands

**Use the plan's "Validation Commands" section** — it specifies the exact commands for this change.
Confirm the referenced scripts/targets exist (per the project map and the relevant manifests).

**CHECKPOINT**: Stack(s) identified. Base branch determined. Validation commands confirmed.

---

## Phase 1: LOAD — Read the Plan

1. **If path provided**: Read the plan file at `$ARGUMENTS`
2. **If no path**: Look for the most recent `.plan.md` in `.dev-workflow/plans/` (excluding `completed/`)
3. **If no plans found**: Tell the user and suggest `/dev-workflow plan`

Parse the plan and extract:
- **Mandatory Reading** list
- **Upstream Check** (the origin the fix targets — don't regress it into a downstream patch)
- **Step-by-Step Tasks** list
- **Validation Commands**
- **Acceptance Criteria**

**CHECKPOINT**: Plan loaded and understood.

---

## Phase 2: PREFLIGHT — Verify Readiness

### 2.1 Read Mandatory Reading

Read every P0 and P1 file listed in the plan. Verify that "Patterns to Mirror" code snippets are
still accurate. For tasks touching an upstream contract or a vendored/reference source the repo
treats as ground truth, confirm against that source, not just docs.

If patterns have drifted from what the plan describes, note the discrepancy and adapt. Do NOT blindly follow stale patterns.

### 2.2 Check Git State

```bash
git branch --show-current
git status --porcelain
git worktree list
```

| Current State | Action |
|---------------|--------|
| In worktree | Use it (log: "Using worktree") |
| On {base-branch}, clean | Create branch: `git checkout -b feat/{plan-slug}` |
| On {base-branch}, dirty | STOP: "Stash or commit changes first" |
| On feature branch, clean | Use it (log: "Using existing branch") |
| On feature branch, dirty | STOP: "Commit or stash current changes first" |

> **Parallel sessions**: if another session/operator is active on this repo, do the work in a
> dedicated worktree (`git worktree add ../{repo}-{slug} -b feat/{slug} origin/{base-branch}`), never
> the shared checkout. Remember to copy any gitignored local config (e.g. `.env`) into the worktree.

### 2.3 Sync with Remote

```bash
git fetch origin
git pull --rebase origin {base-branch} 2>/dev/null || true
```

**CHECKPOINT**: All mandatory reading complete. Patterns verified. Branch is clean and synced.

---

## Phase 3: EXECUTE — Work Through Tasks

For each task in the plan, sequentially:

1. **Read the target file(s)** before making changes
2. **Read the MIRROR reference** from the task and actually mirror it
3. **Make the changes** described in the task
4. **Run incremental validation** — after a task, run the nearest scoped check for the stack you
   touched (the typecheck or the specific test module). Don't do a full service restart for this (see below).
5. **If validation fails**: Fix immediately before moving to the next task
6. **If stuck after 2 fix attempts**: Stop and present the issue to the user — do NOT guess

**Rules:**
- Follow the plan's task order (dependencies matter)
- If a task is unclear, re-read the plan context rather than improvising
- Track which tasks are complete as you go
- **Don't swallow errors.** Every error path must surface and be actionable — silent failures are a tracked anti-pattern. Never add a mock/fake fallback to make a test pass.
- **Stay upstream.** If implementation reveals the real fix is one step earlier than the plan assumed, prefer fixing it there and document the deviation — don't bolt on a downstream gate to keep the plan literal.

**Build / restart discipline:**
- If the repo runs a long-lived service (see the project map's deploy hint), **don't restart it per
  saved edit** — batch your changes. Per-edit autowatch/restart is the harmful pattern: it can pound
  shared infrastructure and drop in-flight work.
- **A build or restart at the end of implementation is normal and expected** — you need the new code
  live to run real validation + testing. After this implementation's changes are done, do that build/
  restart (per the project map's deploy hint), confirm health, then run the live/manual validation.

**Deviation Handling:** If you must deviate from the plan:
- Note WHAT changed
- Note WHY it changed (especially if it moved the fix upstream)
- Continue with the deviation documented

---

## Phase 4: VALIDATE — Full Validation Gate

After ALL tasks are complete, run the full validation suite from the plan. Run only the side(s) you touched:

1. **Composite gate**: `{{VALIDATE_CMD}}` — or the scoped subset from the project map for the stack(s) you changed
2. **Manual verification** per the plan (a scoped run, curl, or browser/CLI flow)

**If failures exist**: Fix them and re-run the failing check. Repeat until all pass.

**Do NOT auto-loop indefinitely.** If the same failure persists after 2 fix attempts, stop and ask the user.

---

### Does this change make a concept false?

If the repo has a knowledge bundle:

```bash
python3 scripts/knowledge/kb.py touched {base-branch}     # the paragraphs that cite something you changed
```

A concept that is still true needs nothing. One that is now false is corrected in this same change: read each sentence, a
page can be edited and keep the false one. If
the work taught something durable (a root cause, a binding decision, a trap), use `/knowledge-capture`.

---

## Phase 5: REPORT — Write Implementation Report

Save to `.dev-workflow/reports/{slug}-report.md` using the plan's slug.

Create the directory if it doesn't exist.

### Artifact Template

```markdown
# Implementation Report

**Plan**: `{path to plan file}`
**Branch**: {current branch}
**Date**: {YYYY-MM-DD}
**Status**: COMPLETE / PARTIAL

---

## Summary

{What was done — 2-3 sentences}

## Assessment vs Reality

| Metric | Predicted | Actual | Reasoning |
|--------|-----------|--------|-----------|
| Complexity | {from plan} | {actual} | {why it matched or differed} |
| Confidence | {from plan} | {actual} | {e.g., "root cause was correct" or "had to pivot"} |

**If implementation deviated from the plan:**
- {What changed and why — note any upstream move}

## Tasks Completed

| # | Task | Status |
|---|------|--------|
| 1 | {task description} | Done |
| 2 | {task description} | Done |
| 3 | {task description} | Skipped — {reason} |

## Validation Results

| Check | Result | Details |
|-------|--------|---------|
| {test cmd} | PASS/FAIL | {X passed, Y failed} |
| {lint cmd} | PASS/FAIL | {notes} |
| {typecheck cmd} | PASS/FAIL | {notes} |

## Build / Restart

{"Built/restarted once at completion — service healthy" / "No service changes" / "Not restarted — reason"}

## Files Changed

| File | Action | Lines Changed |
|------|--------|---------------|
| `{path}` | Created | +{N} |
| `{path}` | Modified | +{N}, -{M} |

## Tests Written

| Test File | Test Cases |
|-----------|-----------|
| `{path}` | {list of test functions} |

## Deviations from Plan

{List any deviations with rationale, or "None"}

## Issues Encountered

{List any problems and how they were resolved, or "None"}

## Open Items

{Anything left undone — "None" if fully complete}
```

---

## Phase 6: ARCHIVE — Move Plan to Completed

```bash
mkdir -p .dev-workflow/plans/completed
mv {plan-path} .dev-workflow/plans/completed/
```

### Update Source PRD (if applicable)

Check if the plan was generated from a PRD (look for "Source PRD:" in plan or matching filename):

1. Read the PRD file
2. Update the phase status from `in-progress` to `complete`
3. Save the PRD

---

## Phase 7: REPORT — Present and Suggest Next Step

Summarize the implementation:
- Tasks completed vs total
- Validation status (per stack)
- Whether a build/restart was needed
- Assessment vs reality (did complexity/confidence match?)
- Any deviations or issues

Link to the report artifact.

**If from PRD, show progress:**
```
### PRD Progress
**PRD**: `{prd-file-path}`
**Phase Completed**: #{number} - {phase name}
**Next Phase**: {next pending phase, or "All phases complete!"}
To continue: `/dev-workflow plan {prd-path}`
```

**Next steps**:
- To commit: `/dev-workflow commit`
- To create PR: `/dev-workflow pr`
- To review: `/dev-workflow review`
- To confirm it works in the running app: `/verify` (if available)
