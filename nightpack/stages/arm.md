# Start the loop

**Goal:** a loop that runs, and a person who knows how to stop it. It writes labels in the GitHub repo and
three lines in their own crontab.

## 1. Before

1. **Every step holds**: `steps.py . ready` says so, and how far the plan lets it go.
2. **`.team/` is committed and pushed** on the base branch. The gate runs from there, never from the
   branch it judges. Propose the commit and wait for a yes.
3. **Claude Code works under cron.** The loop runs `claude -p` as this user, with cron's bare environment.
   Signed in with a subscription: nothing to do. With an API key: it must reach cron (a line in the
   crontab, or a file the shell sources). Detect and explain; never write a key anywhere yourself.
4. **`autoteam_probe` is empty** → say it plainly: nothing will pull the brake after a bad deploy.

## 2. What the plan did not settle

The plan answers most of these; show its answers. Ask the others one at a time; never assume. A yes is a value in `.team/autoteam.config.sh`,
committed and pushed to the base branch: the gate reads it there.

1. **May it merge without you?** Suggest no for the first week: it opens tested, reviewed pull requests
   and you merge. After a fast setup it is no: `steps.py` refuses more until a thorough one. For yes: `AUTOTEAM_AUTOMERGE="1"`; risky changes still wait.
   `"all"` merges those too, and they review the next morning instead: it needs decisions 4 and 5, and real tests
   on what matters most. Say what it means: a sensitive change can be live for a night before a person reads it.
2. **Is there anything so harmless that the second model can skip it?** Typically `docs/*`. Suggest none
   to start with. For yes: `AUTOTEAM_LIGHT_PATHS`.
3. **Hidden acceptance tests?** Before the work, scenarios are written from the issue alone; afterwards a
   model checks them on the product without seeing the diff. It catches the change that is correct, tested,
   approved, and not what was asked. Two more model calls per item, and it only helps if issues say what
   they want. Suggest it once the first week looks good. For yes:
   `AUTOTEAM_HOLDOUT="1"`, then `install.py` again (the playbook has to know).
4. **Slow tests, once a night?** `AUTOTEAM_NIGHTLY_CMD` runs on what is merged, at `AUTOTEAM_NIGHT_AT`. A failure stops
   merges and deploys until it is repaired. The gate waits while it runs. Suggest it whenever a suite exists that
   `AUTOTEAM_VALIDATE_CMD` leaves out, and before automatic merging is turned on.
5. **A page to read in the morning?** `AUTOTEAM_MORNING="1"`: every merged change is described in plain words, one model
   call each. `python3 .team/dashboard.py` shows the page. Suggest it whenever merging is automatic: it is where the owner reviews.

Recommend branch protection on the base branch either way: it is the only thing that physically stops an
agent holding their `gh` credentials.

## 3. Start

```bash
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)" --print   # checks everything, changes nothing
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)"           # after their yes
```

`--print` lists every reason to refuse as `BLOCKED:` lines. Fix each at its source (a missing tool: install
it; a wrong value: correct the config, commit and push); never edit around the check. The second command creates the
missing labels, proves that `.team/PAUSE` stops both the orchestrator and the gate, and only then
adds the cron lines. Running it again changes nothing.

| Job | When | What |
|---|---|---|
| `run_orchestrator.sh` | every hour | picks issues, opens pull requests |
| `gate_runner.sh` | every 5 minutes, then until nothing is waiting | judges, fixes, merges |
| `run_sentinel.sh` | every 15 minutes | checks the service's health, pulls the brake |

## 4. Hand over

> **`<repo.name>` is armed.**
> - **Give it work:** label an issue `<backlog label>` (and `P0`–`P3`). `/issue-grooming` makes it a spec first.
> - **Watch it:** `.team/gate_runner.sh --status`
> - **Stop it now:** `touch .team/PAUSE` · **resume:** `rm .team/PAUSE`
> - **Use the gate for your own work:** label any pull request `gate:requested`
> - **Merging:** `<off: each pull request waits for you | on>`
> - **Remove it:** `<skill>/core/arm.sh <repo> --disarm`

`arm.sh` exited 0 and printed `ARMED`, or the loop is not running: say which. Offer to stay for the first
wake (`.team/run_orchestrator.sh`, up to two hours), so that they see one before they go to bed.
