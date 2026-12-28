---
name: nightpack
description: |
  Set up nightpack in the current GitHub repo: agents that turn labelled issues into pull requests at
  night, a merge gate played by a script, a knowledge bundle, and the skills and agents that go with
  them. Reads the repo, writes its configuration, rehearses once without merging, then starts the loop.

  Use it when someone wants to install, update or remove nightpack, or only its skills and knowledge
  bundle (`/nightpack tools`), or asks why the loop is not doing anything (`/nightpack status`).

  NOT for everyday development in a repo that already has it: that is /dev-workflow.
disable-model-invocation: true   # it installs things and can start a loop: only a person launches it
argument-hint: "[tools | update | status | read | setup | rehearse | arm] — nothing: the full setup"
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

If `.nightpack.json` or `.team/autoteam.config.sh` exists here, nightpack is already installed: say so, and go to
**Update** unless they asked for something else.

## The person comes first

Many people who run this have never let an agent merge anything. Before the first step, tell them in five
or six lines, in their language, what will happen: agents take issues they labelled, a script tests and has
each pull request reviewed by another model, and by default **nothing merges without them**. Say that setup
stops for their answer between steps, writes only its notes until step 2 and starts nothing until step 4.
Then ask which they want:

- **The whole thing** → the four steps.
- **Only the tools** (skills, agents, knowledge bundle; no loop, no cron) → `tools` below. Suggest it when the
  repo has no tests or no CI: a gate without checks is decoration.

Ask one question at a time. Give a recommendation with each, and what it changes for them. Never answer a
question in their place because it is late in the process.

## The four steps

| | Step | What it does | It ends with |
|---|---|---|---|
| 1 | [read](stages/read.md) | Finds the stacks, the commands, the health signal, what is sensitive | `findings.json`, confirmed by the person |
| 2 | [setup](stages/setup.md) | `install.py` writes the config, scripts, agents, skills and knowledge bundle | a commit they agreed to |
| 3 | [rehearse](stages/rehearse.md) | Runs the checks exactly as the gate will, and asks the reviewer a question | a green run, or a reason to stop |
| 4 | [arm](stages/arm.md) | Three decisions, then `arm.sh` creates the labels, tests the brake and adds the cron lines | a loop that runs |

Read the file of a step when you get to it. Each step checks that the one before it was done; if not, go
back rather than improvise. Something wrong in a later step is fixed where it comes from: in the config,
not in the files made from it.

## Tools only

Do step 1 (it finds the commands `/dev-workflow` needs; skip health, deploy and labels, with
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

`<skill>/core/arm.sh . --disarm` stops it for good. The files stay until they are deleted: `.nightpack.json`
lists the ones an update manages. Also: `.nightpack.json` itself, `.team/`, and the hook that names
`hook_post_edit.sh` in `.claude/settings.json`, which must go before `scripts/knowledge/` does. Never delete `knowledge/` without asking: what is in it was written by them.

## What is here

```
stages/       the four steps
reference/    heuristics.md: which file reveals which command
schema/       findings.schema.json: what step 1 must produce
core/         what gets installed (MANIFEST.md lists it), install.py and arm.sh
test/         self-tests: no network, no model
```
