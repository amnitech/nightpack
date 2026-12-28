# Stage 6 — ARM

**Goal:** turn the loop on. A script does it; your part is the two decisions only the operator can make.

**Reads:** `.team/autoteam.config.sh`, the DRY-RUN report (`.team/journal/dry-run-*.md`).
**Writes:** labels in the GitHub repo, three lines in the operator's own crontab. Nothing in the repo.

## Step 1 — Before the script

1. **DRY-RUN is green.** No report, or a red one → run `stages/dry-run.md` first. The operator may
   override; write the override and its reason into `.team/journal/`.
2. **`.team/` is committed and pushed** on the base branch. The gate runs from there, never from the
   branch it judges. Propose the commit and wait for a yes.
3. **Claude Code works under cron.** The loop runs `claude -p` as this user, with cron's bare environment.
   Signed in with a subscription: nothing to do. With an API key: it must reach cron (a line in the
   crontab, or a file the shell sources). Detect and explain; never write a key anywhere yourself.
4. **`health.kind` is `none`** → say it plainly: nothing will pull the brake after a bad deploy.

## Step 2 — Three questions for the operator

Ask them; never assume.

1. **May it merge without you?** Suggest no for the first week: it opens tested, reviewed pull requests
   and you merge. For yes: `automerge: true` in the findings, re-run DERIVE, commit the config.
2. **Is there anything so harmless that the second model can skip it?** Typically `docs/*`. Suggest none
   to start with. For yes: `light_paths` in the findings, then the same.
3. **Hidden acceptance tests?** Before the work, scenarios are written from the issue alone; afterwards a
   model checks them on the product without seeing the diff. It catches the change that is correct, tested,
   approved, and not what was asked. Two more model calls per item, and it only helps if issues say what
   they want. Suggest it once the first week looks good. For yes: `holdout: true`, then the same.

Recommend branch protection on the base branch either way: it is the only thing that physically stops an
agent holding `gh` credentials.

## Step 3 — Arm

```bash
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)" --print   # checks everything, changes nothing
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)"           # after the operator's yes
```

`--print` lists every reason to refuse as `BLOCKED:` lines. Fix each at its source (a missing tool: install
it; a wrong value: findings, then DERIVE); never edit around the check. The second command creates the
missing labels, proves that `.team/PAUSE` stops both the orchestrator and the gate, and only then
adds the cron lines. Running it again changes nothing.

| Job | When | What |
|---|---|---|
| `run_orchestrator.sh` | every hour | picks issues, opens pull requests |
| `gate_runner.sh` | every 5 minutes | judges, fixes, merges |
| `run_sentinel.sh` | every 15 minutes | checks the service's health, pulls the brake |

## Step 4 — Hand over

> **`<repo.name>` is armed.**
> - **Give it work:** label an issue `<backlog label>` (and `P0`–`P3`). `/issue-grooming` makes it a spec first.
> - **Watch it:** `.team/gate_runner.sh --status`
> - **Stop it now:** `touch .team/PAUSE` · **resume:** `rm .team/PAUSE`
> - **Use the gate for your own work:** label any pull request `gate:requested`
> - **Merging:** `<off: each pull request waits for you | on>`
> - **Remove it:** `<skill>/core/arm.sh <repo> --disarm`

### Acceptance

- `arm.sh` exited 0 and printed `ARMED`. Any `BLOCKED:` line means the loop is not armed; say so.
- `test/arm-killswitch.sh` proves what this page promises: refusals change nothing, a second run changes
  nothing, the rest of the crontab survives, and a brake that does not hold is never armed.
