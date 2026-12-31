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

## 2. The settings

The plan settled them, and what was proven is what runs. Changing one now means proving it again: `steps.py . back picture "<why>"`.
After a first week, the config is theirs: `.team/autoteam.config.sh` explains each setting. The three people ask about:

- `AUTOTEAM_AUTOMERGE`: `"1"` merges what passes, risky changes still wait. `"all"` merges those too, and they review the next morning: a
  sensitive change can then be live for a night before a person reads it. It needs a night run and the morning page. Advise a week of
  `"1"` first, without catching something the gate had missed: the plan says so when they chose it at once.
- `AUTOTEAM_LIGHT_PATHS`: files so harmless that the second model skips them. None to start with.
- `AUTOTEAM_HOLDOUT`: hidden acceptance scenarios, written from the issue before the work. Two more model calls per issue.

Recommend branch protection on the base branch either way: it is the only thing that physically stops an
agent holding their `gh` credentials.

## 3. Start

```bash
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)" --print   # checks everything, changes nothing
<skill>/core/arm.sh "$(git rev-parse --show-toplevel)"           # after their yes
```

`--print` lists every reason to refuse as `BLOCKED:` lines. Fix each at its source (a missing tool: install
it; a wrong value: `steps.py . back` to the step it comes from); never edit around the check. "Moved since the proof": `prove.py . --again`, a few
minutes, and the owner's yes stays. The second command creates the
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
