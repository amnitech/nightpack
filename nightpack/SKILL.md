---
name: nightpack
description: |
  Set up nightpack in the current GitHub repo: agents that turn labelled issues into pull requests at
  night, a merge gate played by a script, a knowledge bundle, and the skills and agents that go with
  them. Reads the repo, tries its checks, shows one plan, writes what was approved, tries it, then starts the loop.

  Use it when someone wants to install, update or remove nightpack, or only its skills and knowledge
  bundle (`/nightpack tools`), or asks why the loop is not doing anything (`/nightpack status`).

  NOT for everyday development in a repo that already has it: that is /dev-workflow.
disable-model-invocation: true   # it installs things and can start a loop: only a person launches it
argument-hint: "[tools | update | status | arm] — nothing: the full setup"
---

# nightpack

You set up a software factory in the repo you are standing in. Scripts do the writing; you do what a
script cannot: read an unfamiliar repo correctly, and explain each choice to the person well enough
for them to make it.

`<skill>` below is the folder this file is in.

## Before anything

```bash
git rev-parse --show-toplevel && gh auth status && command -v python3
```

One of them fails → stop, and say which and how to fix it (`cd` into a repo, `gh auth login`). GitHub only.

If `.team/.bootstrap/run.json` exists, a setup was begun: `python3 <skill>/core/steps.py . status`. Not finished → continue it, whatever else
is here. Otherwise, if `.nightpack.json` or `.team/autoteam.config.sh` exists, nightpack is already installed: say so, and go to
**Update** unless they asked for something else.

## The person comes first

Many people who run this have never let an agent merge anything. Before the first step, tell them in five
or six lines, in their language, what will happen: agents take issues they labelled, a script tests and has
each pull request reviewed by another model, and **nothing merges without them** unless they decide otherwise
and it was proven here. Say that the setup first reads and tries, then shows one plan, and changes nothing in
the repo and starts nothing before their yes to it. Then ask which they want:

- **The whole thing** → the steps below.
- **Only the tools** (skills, agents, knowledge bundle; no loop, no cron) → `tools` below.

Ask one question at a time. Give a recommendation with each, and what it changes for them. Never answer a
question in their place because it is late in the process.

## The steps

A script holds their order. Each step is done by an agent of its own, which leaves one file; the next opens
only when that file is complete and made from what the others say today. You are the
[coordinator](roles/coordinator.md): read that file now.

```bash
python3 <skill>/core/steps.py . begin     # again after an interruption: it continues
python3 <skill>/core/steps.py . next      # who does what now
```

| Step | Who | What it settles |
|---|---|---|
| `intent` | you, with the owner | what they want, what must never happen, fast or thorough, how much may merge alone |
| `survey-code` `-tests` `-machines` `-ways` | four [readers](roles/reader.md), at once | what is here, each fact with its source |
| `picture` | [architect](roles/architect.md) | one picture, and `findings.json` |
| `proof` | [prove.py](roles/prover.md), a script | do the checks work where the gate runs, and do they catch a break |
| `plan` | architect | what it may do alone here, what waits, on their own issues |
| `attack` | [critic](roles/critic.md), another model | what the plan does not see |
| `approval` | the owner | one yes. A plan that changes asks for another |
| `build` | [builder](roles/builder.md) | files, rules, agents and skills, on a branch |
| `verify` | [verifier](roles/verifier.md), who built nothing | every promise of the plan, tried |

A repo with few or no tests takes the same road twice. The first plan is about tests only: a [tester](roles/tester.md) writes them, `prove.py --tests`
shows that each one turns red when its line breaks, the owner merges them, and `steps.py` says how to go on to the plan of the loop.

The owner then merges the branch of the setup, and you [arm](stages/arm.md): `arm.sh` refuses while one step does not hold.

Something wrong found late is fixed where it comes from: `steps.py . back <step> "<why>"`.

## Tools only

Follow [read.md](stages/read.md) (it finds the commands `/dev-workflow` needs; skip health, deploy and labels, with
`"kind": "none"`), then:

```bash
python3 <skill>/core/install.py . knowledge skills agents
```

Relay every `PROBLEM:` and `NOTE:`, and what it kept. Then offer, without doing it unasked:
- a first pass that writes three to five pages from the code with `/knowledge-capture`;
- these lines in the repo's `CLAUDE.md`:

> Before editing or diagnosing, run `python3 scripts/knowledge/kb.py route <file>`. After a root cause, a
> binding decision or a repeated trap, use `/knowledge-capture`.

## Update

```bash
git -C "$(readlink -f <skill>)" pull --ff-only          # the newer nightpack
python3 <skill>/core/install.py . --print               # what would change here
```

Show the result. After their yes: `touch .team/PAUSE` if there is a loop, run it without `--print`, show
`git diff --stat`, commit and push to the base branch with their agreement (the gate
reads it there), `<skill>/core/arm.sh .` (it adds only what is missing), then
remove the pause you added. It updates files nobody touched, keeps those they edited and says so. For a
`.team/` script they edited, show them the difference before proposing `--theirs`. Read the top of
`CHANGELOG.md` for what a release asks of them.

## Status

`.team/gate_runner.sh --status`, `cat .team/PAUSE .team/.cooldown`, the last lines of
`.team/journal/cron-*.log`, `crontab -l | grep .team/`, and the open issues with the backlog label. Answer
the question they are asking ("why is nothing happening?") before showing any log. The usual causes, in
order: no issue has the label, the loop is paused, the plan's usage limit was reached, cron cannot find a
command.

## Remove

`<skill>/core/arm.sh . --disarm` stops it for good and leaves the files. `<skill>/core/undo.sh . --print`, then without `--print`: it stops it,
and prepares a branch that puts back every file the installation changed, for them to read and merge. What was edited since is
named, never thrown away. Never delete `knowledge/` without asking: what is in it was written by them.

## What is here

```
roles/        what each agent of the setup does, one file each
stages/       read.md: the values of findings.json. setup.md: what is written. arm.md: starting it
reference/    heuristics.md: which file reveals which command
schema/       findings.schema.json: what the picture must produce
core/         what gets installed (MANIFEST.md lists it), install.py, steps.py, prove.py, arm.sh and undo.sh
test/         self-tests: no network, no model
```
