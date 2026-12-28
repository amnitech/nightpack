<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/banner-dark.svg">
  <img alt="A pack of wolves drawn with a single line, which ends at a gate where a person decides" src=".github/assets/banner-light.svg">
</picture>

# nightpack

**A software factory for any GitHub repo: agents that work through your issues at night, a merge gate that knows how to say no, and a memory that keeps what each fix taught.**

[![self-tests](https://github.com/amnitech/nightpack/actions/workflows/self-tests.yml/badge.svg)](https://github.com/amnitech/nightpack/actions/workflows/self-tests.yml)
[![MIT](https://img.shields.io/badge/license-MIT-141414)](LICENSE)

nightpack is a skill for [Claude Code](https://claude.com/claude-code). Run it inside a repo: it reads the codebase, writes its own configuration, rehearses once without merging, then installs a scheduled loop that turns labelled issues into reviewed pull requests.

Getting agents to write code is the easy part. The work here went into deciding what they may merge without you.

## Quick start

You need Claude Code and `gh`, both signed in, a second model to act as reviewer ([Codex CLI](https://github.com/openai/codex) by default), and a few small, well-described issues.

```bash
git clone https://github.com/amnitech/nightpack.git && cd nightpack
./install.sh /path/to/your-repo

cd /path/to/your-repo && claude
> /nightpack
```

It stops and asks before each stage.

**Not ready for the night loop?** `/nightpack tools` installs only the skills, the agents and the knowledge bundle. So does `./install.sh --tools /path/to/your-repo`, without Claude, minus `/dev-workflow`, which has to learn your commands first.

To halt the loop at any time:

```bash
touch .team/PAUSE
```

## How a change reaches `main`

```mermaid
flowchart TD
  I[Labelled issue] --> D[An agent works<br/>in its own worktree]
  D --> T[Lint, types, tests]
  T --> R[Reviewer agents]
  R --> V{A different model<br/>reads the diff}
  V -- refuses, 3 rounds max --> D
  V -- approves --> S{Sensitive change?}
  S -- no --> M[Merge, if you allowed it]
  S -- yes --> H[A person decides]
  V -- no clear verdict --> H
  style H fill:#b93a0a,stroke:#b93a0a,color:#fff
```

- **The author never grades its own work.** The reviewer is another model, read-only, asked to refute the change.
- **It starts by asking you.** Out of the box every pull request waits for a person. You turn automatic merging on when you trust it.
- **Some changes always go to a person**: auth, money, migrations, secrets, deletions, large diffs. A script checks this, not the model. You choose the list.
- **Only a real approval passes.** A crash, a quoted verdict or silence all count as no.
- **Only the approved commit merges.** Push once more after the review and it needs a new review.
- **A branch cannot touch its own judge.** The reviewer runs from the base branch. A change to the gate, to CI, or to the script that runs your tests goes to a person.
- **A health check pulls the brake.** If your service goes down after a deploy, the loop pauses itself.

## It remembers

Agents start every session knowing nothing, so they rediscover the same traps. nightpack gives the repo a `knowledge/` folder: one short page per fact, each naming the code it is about.

```console
$ python3 scripts/knowledge/kb.py route src/payments/refund.py
knowledge/decisions/pay-once.md — A retry must not charge twice.
```

- **Before**: agents ask what is written about a file. After an edit, a hook shows them, so nobody has to remember to look.
- **After**: a root cause, a decision or a trap that bit twice is written down, in the same pull request.
- **Over time**: a script lists the pages older than the code they describe, and an agent checks which became false.

It starts empty. Nothing is written about your repo until something is learned.

## Try to fool the gate

The self-tests need no network and no model:

```console
$ bash nightpack/test/verdict-gate.sh     # can anything but a real approval pass the reviewer?
ok    exit 1   a refusal that quotes an approval still blocks
ok    exit 4   an approval followed by a doubt does not pass
ok    exit 4   a validator that crashes does not pass
ok    exit 5   rewriting the validate script: a human
ok    exit 0   an existing .gitattributes cannot hide a change
...
$ bash nightpack/test/knowledge.sh        # does the knowledge bundle catch dead paths, links and stale pages?
...
$ bash nightpack/test/merge-gate.sh       # can a pull request merge without every fact checking out?
ok    exit 3   a commit nobody approved does not merge
ok    exit 3   red or running CI does not merge
ok    exit 5   auth code goes to a person
ok    exit 5   so does a large diff
...
```

It exists because the first version failed. That gate searched the whole transcript for `VERDICT: PASS`, and the transcript included our own question, which contains those words. A refusal could come back as an approval. **If you deployed this kit under its former name, `autoteam-kit`, read the [upgrade note](CHANGELOG.md).**

If you find another way through, please open an issue.

## What it installs

| Where | What |
|---|---|
| `.team/` | The loop: playbook, runner, reviewer, health check, and one generated config file |
| `.claude/agents/` | Review and research agents, added only where you have none by that name |
| `/dev-workflow` | The same discipline for the work you do by hand: plan, implement, review, debug, commit |
| `/issue-grooming` | Turns a one-line report into a checked spec, before an agent gets it |
| `/knowledge`, `/knowledge-capture` | Read and write what the repo knows |
| `/source-discipline` | Settle a fact before building on it |
| `knowledge/`, `scripts/knowledge/` | The pages, and the standard-library Python tool that searches and checks them |

Setup runs in six stages, each described in [`nightpack/stages`](nightpack/stages): probe, inventory, derive, scaffold, dry run, arm. Everything specific to your repo lives in the config and the agents it generates. The files and variables inside keep the `autoteam` prefix.

## Limits

- The orchestrator is a model following a playbook. The gate gives it a clear answer, but nothing in this kit physically stops an agent that holds your `gh` credentials from merging. Turn on GitHub branch protection as well.
- The reviewer can read the repo, including text written by the branch under review. It is told to distrust it, which is not a guarantee.
- A review is an opinion. Weak tests and vague issues still produce weak changes.
- GitHub only. No dashboard. Not useful on a repo without tests.

## License

[MIT](LICENSE). Built by [Pierre Lanoy](https://amnitech.xyz). See also [thumbproof](https://github.com/amnitech/thumbproof), which gives the gate eyes on mobile.
