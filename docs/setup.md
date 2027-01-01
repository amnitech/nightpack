# Install, update, remove

## What you need

| | For the tools | For the loop |
|---|---|---|
| Claude Code, `git`, `gh` signed in, Python 3.8 or later | yes | yes |
| A second model for the reviews: [Codex CLI](https://github.com/openai/codex), or any command that reads a diff on stdin | | yes |
| A machine that stays on, with `cron`, `flock` and `timeout` | | yes |
| **Tests that fail when the code is wrong**, or the wish to have some | | yes |

It is developed and tested on Linux. On macOS, install `flock` and `coreutils` with Homebrew, and add their
folder to `AUTOTEAM_PATH_PREPEND`; it has been written for it, but not run there every day.

The loop runs commands and agents **as your user**, without asking for permission. Give it a machine, or a user, where
that is acceptable: not one that holds your production keys.

## Install

```bash
git clone https://github.com/amnitech/nightpack.git && cd nightpack
./install.sh /path/to/your-repo      # or ./install.sh alone, for all your repos
cd /path/to/your-repo && claude
> /nightpack
```

It asks you at most five questions, works on its own for a while, shows you **one plan**, and changes nothing in your
repo before you say yes to it.

1. **You say what you want**: what must never happen without you, how much may merge alone, fast or thorough. It asks
   before it reads anything outside the repo, such as your past sessions with an agent.
2. **Four agents read your repo at once**: the code, the tests, the machines (CI, servers, what else merges here), and the way you
   work. Each fact has its source; what they do not know is said.
3. **A script tries your checks** where the loop will run them: a clean copy, cron's bare environment, the same commit twice. Then it
   breaks lines on purpose and looks whether a test notices.
4. **A plan**, attacked by another model before you see it: what the loop may do alone here, what waits for you, on your own
   issues; what nothing covers; what it costs; how to undo it.
5. **It is built and tried**: an agent that built nothing tries every promise of the plan.
6. **Arm.** The script that starts the loop refuses while one of these does not hold.

**Fast** runs your checks twice on the same commit. The loop then opens tested, reviewed pull requests and merges none.
**Thorough** runs them three times, then breaks each part of the product on purpose. Where your whole checks stop every break, that part may
merge without you, if you want it. The rest waits, and the plan says what would prove it. Each night one of those breaks is tried again.

It runs your project's own install and test commands on your machine, as you do, in copies next to the repo.

Few tests, or none? The loop does not start on your issues. It offers to add tests to what matters most first: you merge them,
it proves the repo again, and then starts.

Interrupted? `/nightpack` again continues where it stopped.

Only the skills, the agents and the knowledge bundle: `/nightpack tools`. Without Claude:
`./install.sh --tools /path/to/your-repo`, which leaves out `/dev-workflow`, because it has to learn your
commands first.

## The first week

1. Pick five small issues. Run `/issue-grooming` on them. Label them `team-auto`.
2. In the morning, `.team/gate_runner.sh --status`. Read the gate's comments and merge yourself.
3. Each time you disagree with it, change something: a sensitive path, a test, an issue that was too vague.
4. When a week goes by without you catching something it missed, let it merge what is proven: `/nightpack` again, thorough. Setting
   `AUTOTEAM_AUTOMERGE` by hand works too, but then nothing limits it to the parts your tests really watch: that is `AUTOTEAM_MERGE_PATHS`.

Not ready for agents on your issues? Label nothing `team-auto`, and use only the gate: put `gate:requested` on
your own pull requests.

## What it costs

Nothing calls a model unless there is something to do. The gate, the merge and the watchdog are scripts. These
call one:

| | When |
|---|---|
| Orchestrator, a doer and three reviewers per issue | each hour, if an issue is waiting |
| External reviewer | once per commit, again only if what it closes or what it changes reads otherwise by then; never for a light change |
| Fixer | after a refusal, `AUTOTEAM_FIX_ROUNDS` times at most |
| Decision page | once per risky commit; `AUTOTEAM_PACKET="0"` turns it off |
| Hidden scenarios | twice per issue; off by default |

When your plan's limit is reached, it sleeps and starts again later. To spend less: a smaller `AUTOTEAM_K`, or
fewer labelled issues.

## Settings

One file, `.team/autoteam.config.sh`, where each setting is explained. After a change, run
`python3 <nightpack>/nightpack/core/install.py .` again, because the agents' instructions quote some of them. Then
**commit and push to the base branch**: the gate reads that version, not the one on your disk.

## Update

```bash
cd nightpack && git pull
python3 nightpack/core/install.py /path/to/your-repo --print    # what would change
python3 nightpack/core/install.py /path/to/your-repo
```

Then commit, push to the base branch, and run `nightpack/core/arm.sh /path/to/your-repo`: it checks that everything is
in place and adds a cron line if a new one is needed.

Or `/nightpack update`. Files you never touched are updated. Files you edited are kept, and named. Your settings
are kept; new ones are added with their defaults. Read the top of the [changelog](../CHANGELOG.md) first.

**No reminder after an edit?** Older versions could skip the hook when a permission in `.claude/settings.json`
named its script, and still record it as installed. An update now says so. To add the hook, delete the
top-level `"hook"` entry from `.nightpack.json` and run `install.py` again. A hook you removed on purpose stays removed.

## Remove

```bash
nightpack/core/arm.sh /path/to/your-repo --disarm
```

The loop is gone; other cron lines are untouched. To delete the files too: first the hook
that names `hook_post_edit.sh` in `.claude/settings.json`, then the files listed in `.nightpack.json`, that file,
and `.team/`. Keep `knowledge/`: you wrote it.

## When nothing happens

| What you see | Why | What to do |
|---|---|---|
| No pull request in the morning | No open issue has the label, or `IDLE` in `.team/journal/cron-orchestrator.log` | Label one |
| `PAUSED` in the logs | Someone or the watchdog created `.team/PAUSE` | Read it, fix, delete it |
| `FULL` in the same log | `AUTOTEAM_K` pull requests are still being checked | Nothing: it starts again when one is through. To start one anyway: `.team/run_orchestrator.sh <issue>` |
| `SKIP: cooldown` | Your plan's limit was reached | Wait, or delete `.team/.cooldown` |
| `gate:unavailable` | The gate could not run | Read the comment on the pull request, then the log it names |
| "waiting for `main`" | Your base branch fails its own checks | Repair it; the rest follows |
| `DEPLOY HELD` | Someone pushed to your base branch in the seconds before a merge, so the result was never tested | Nothing: the gate tests it and deploys. If it fails, the pull request says so |
| Nothing in the logs at all | Cron does not run, or cannot find a command | `arm.sh <repo> --print` |

## Run a campaign

To have the loop work through a list you chose, instead of whatever carries the label:

1. Ask your agent: `/issue-grooming` on these issues, as a campaign. It checks each one and shows you which are ready, what the others
   wait for, and the plan: waves and batches, one batch per pull request, with the acceptance criteria of each issue. Nothing
   changes on GitHub before your yes. You can also write the plan yourself: it is checked by `python3 .team/campaign_preview.py plan.json --format text`, and there
   is an example in `nightpack/test/fixtures/campaign/`.
2. Read it. This is where you decide: afterwards it runs without asking.
3. `.team/wave.py start plan.json`. Add `--leave-open` if what waits for you should not hold the rest: a pull
   request that needs you goes to a last wave with what depends on it, a point that two corrections could not settle stays listed as not
   met, and the next wave starts. Never when the changes of a wave are not known to work together: that waits for you. It needs `AUTOTEAM_AUTOMERGE`, `AUTOTEAM_NIGHTLY_CMD` and `AUTOTEAM_MORNING`.

The morning page says where it is. `.team/wave.py status` too. If it stopped: `retry` once you have removed the obstacle,
`accept` to go on as it is, `stop` to end it. `.team/PAUSE` stops it like everything else.

The plan is copied when you start it: the criteria checked at the end of a wave are the ones in that copy. The agents,
and the hidden scenarios, still read the issues as they are on GitHub.

## Local dashboard

From a repository with the loop installed, run `python3 .team/dashboard.py` and open
[127.0.0.1:8765](http://127.0.0.1:8765/). Use `--port 0` for a free port and follow the printed URL.
Stop with Ctrl+C. To try it before updating, run
`python3 nightpack/core/team/dashboard.py --repo /path/to/your-repo` from the kit.

**The morning page** opens first. It says whether the night passed, then lists what was merged since you last
read: what passed that night, and what came after it. With `AUTOTEAM_MORNING="1"` each change has a plain
description, written by an agent that did not make it; without it, the page does not start.
The verdict, the split and the command that undoes a change come from the journal and from git, never from a model.
"I have read this" writes one file, `.team/journal/reviewed`, and clears what passed a night.

**The gate monitor**, at `/gate`, refreshes every 15 seconds. Filter by outcome, search by PR number, commit or
note, and expand a row for up to 20 recent events. It reads the last 64 KiB of each local gate
journal, the pause flag and the cooldown. A decision page does not replace a gate verdict.
Each row is the last recorded check of the commit it names, not the current state of the pull request.
The journal can include closed PRs and cannot tell you whether cron is running. Use
`.team/gate_runner.sh --status` for current GitHub labels.

The server listens only on IPv4 loopback. Other users on that machine can read the displayed
journal notes while it runs. Keep it on a trusted machine.
On a server, open it through `ssh -L 8765:127.0.0.1:8765 <server>`; never publish the port.
