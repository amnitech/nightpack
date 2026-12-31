<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/banner-dark.svg">
  <img alt="A pack of wolves drawn with a single line, which ends at a gate where a person decides" src=".github/assets/banner-light.svg">
</picture>

# nightpack

**A software factory for any GitHub repo. Agents work through your issues at night, a gate decides what is good enough, and the repo remembers what each fix taught.**

[![self-tests](https://github.com/amnitech/nightpack/actions/workflows/self-tests.yml/badge.svg)](https://github.com/amnitech/nightpack/actions/workflows/self-tests.yml)
[![MIT](https://img.shields.io/badge/license-MIT-141414)](LICENSE)

You label an issue before going to bed. In the morning there is a pull request: tested on top of today's `main`, read by a second model that tried to refuse it, and either ready to merge or waiting with a one-page explanation of what you have to decide.

Getting agents to write code is the easy part. The work here went into deciding what they may merge without you.

## How it works

```mermaid
flowchart LR
  I[Issue you<br/>labelled] --> D[An agent works<br/>in its own worktree]
  D --> R[Other agents<br/>review it]
  R --> G{{Gate<br/>a script}}
  G -- tests fail, or the<br/>second model refuses --> F[A fresh agent<br/>fixes it, 3 times max]
  F --> G
  G -- ordinary change --> M[Merge]
  G -- risky change --> H[You decide,<br/>with a one-page brief]
  H --> M
  M --> K[(What it taught<br/>is written down)]
  K -. read before the next one .-> D
  style H fill:#b93a0a,stroke:#b93a0a,color:#fff
```

Until you turn automatic merging on, every pull request waits for you.

Five ideas hold it together. [The concepts page](docs/concepts.md) explains each one, and what goes wrong without it.

1. **Whoever writes the code does not judge it.** A different model reads the diff and looks for a reason to refuse. A branch cannot edit the scripts, the CI or the instructions that judge it.
2. **A script decides, not a model.** Models give opinions. The merge is a list of facts, checked by a program: this exact commit was approved, and it passed the tests on today's base.
3. **Checking follows risk.** Auth, money, secrets, migrations, deletions and large diffs always go to a person. You choose the list.
4. **"I could not check" is an answer.** A reviewer that crashes is not a yes, and not a no. It is tried again, and nobody's code is blamed.
5. **Nothing is learned twice.** A cause, a decision or a trap is written once, attached to the files it is about, and shown to the next agent that opens them.

## Quick start

You need Claude Code and `gh`, both signed in, a second model for the reviews ([Codex CLI](https://github.com/openai/codex) by default), a machine that stays on, and a repo with tests.

```bash
git clone https://github.com/amnitech/nightpack.git && cd nightpack
./install.sh /path/to/your-repo

cd /path/to/your-repo && claude
> /nightpack
```

It reads your repo, tries your checks, shows you one plan on your own issues, and changes nothing before you say yes. Then it builds, tries every promise, and only starts what was proven. [The setup guide](docs/setup.md) covers each step, what it costs, updates and removal.

To stop everything, at any time:

```bash
touch .team/PAUSE
```

## Go as far as you like

| | What you use | What changes |
|---|---|---|
| **1. The tools** | `/nightpack tools` | Skills, review agents and a knowledge bundle for the work you do with Claude Code. No cron, nothing runs alone |
| **2. The gate** | The full setup, with no issue labelled | Put `gate:requested` on your own pull requests: tested on the merged result, read by a second model |
| **3. The night loop** | Label issues `team-auto` | Agents open pull requests while you sleep. You merge |
| **4. Automatic merging** | `AUTOTEAM_AUTOMERGE="1"` | Ordinary changes that pass everything merge. Risky ones still wait for you |
| **5. Review the next morning** | `AUTOTEAM_AUTOMERGE="all"`, with a night run and the morning page | Everything that passes merges. A failed night stops it all until it is repaired. You read one page in the morning |
| **6. Hidden tests** | `AUTOTEAM_HOLDOUT="1"` | Scenarios written from the issue before the work check that it does what was *asked*, not only that it is well made |
| **7. Campaigns** | A plan, and `.team/wave.py start` | A backlog done wave after wave. Each wave is tested and read again as a whole before the next one starts |

## The skills

| | |
|---|---|
| `/issue-grooming` | Turns a one-line report into a checked spec. The best thing you can do for the night |
| `/dev-workflow` | Research, investigate, spike, plan, build, review, debug, ship: the same discipline for work done by hand |
| `/knowledge`, `/knowledge-capture` | Read what the repo knows, and add to it |
| `/source-discipline` | Settle a fact before building on it |

```console
$ python3 scripts/knowledge/kb.py route src/payments/refund.py
knowledge/decisions/pay-once.md — A retry must not charge twice.
```

The bundle starts empty. Nothing is written about your repo until something is learned.

## Try to fool the gate

The self-tests need no network and no model. Some of what they check:

```console
$ bash nightpack/test/verdict-gate.sh
ok    exit 1   a refusal that quotes an approval still blocks
ok    exit 4   a validator that crashes does not pass
$ bash nightpack/test/gate-runner.sh
ok    a broken base is not blamed on the change
ok    a push after a green verdict is judged again
ok    a fixer that rewrites history: a person
$ bash nightpack/test/merge-gate.sh
ok    exit 8   tested on an older base: not enough
ok    exit 5   even if .gitattributes hides its size
$ bash nightpack/test/install.sh
ok    your settings are kept, new ones are added
$ bash nightpack/test/arm-killswitch.sh
ok    a brake that does not hold: refused
```

They exist because the first version failed. It searched the reviewer's whole output for `VERDICT: PASS`, and the output included our own question, which contains those words. A refusal could come back as an approval. **If you deployed this kit under its former name, `autoteam-kit`, read the [upgrade note](CHANGELOG.md).**

If you find another way through, please open an issue.

## Limits

- The loop runs agents as your user, without asking for permission. Nothing here physically stops an agent that holds your `gh` credentials from merging by itself. Turn on GitHub branch protection, and do not run it where your production keys are.
- The reviewer reads text written by the branch it judges. It is told to distrust it, which is not a guarantee.
- A review is an opinion. Weak tests and vague issues still produce weak changes.
- GitHub only. A [local dashboard](docs/setup.md#local-dashboard) reads the gate journal. Developed on Linux.

## License

[MIT](LICENSE). Built by [Pierre Lanoy](https://amnitech.xyz). See also [thumbproof](https://github.com/amnitech/thumbproof), which gives the gate eyes on mobile.
