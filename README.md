# autoteam-kit

**Drop a 24/7 autonomous engineering team into any brownfield GitHub repo — behind a merge gate strong enough to trust on `main` unattended.**

`autoteam-kit` is a self-deploying meta-skill for [Claude Code](https://claude.com/claude-code). Run it inside a repo and it probes the codebase, adapts itself to your stack, dry-runs the gate, and arms a cron loop that turns labelled issues into reviewed, gated, auto-merged pull requests — while you sleep.

The hard part of autonomous engineering isn't generating code. It's the **guardrail system that makes unattended auto-merge safe**. That's what this kit packages.

---

## Why not just spawn a few agents?

You can already point Claude Code at a backlog and let subagents open PRs. That gets you code. It doesn't get you something you can *leave running* over your main branch. Here's the difference:

| | A hand-wired agent team | **autoteam-kit** |
|---|---|---|
| **Setup per repo** | Write the agent definitions, the validate command, and the health check yourself, by reading the codebase | A 6-stage bootstrap **probes** the repo and **derives** the adapters — typically minutes, with **zero edits to the core** (everything repo-specific lives in one generated config) |
| **Run model** | Interactive, session-bound — you drive it | `cron → headless claude -p` playbook; **24/7 unattended**; single-flight lock; automatic back-off on usage limits |
| **Merge safety** | Opens PRs → stops at CI, or auto-merges naively | A multi-lane review gate **plus an independent external validator** + a bounded fix→re-gate loop |
| **Trust model** | The same model that wrote the code grades it | A **different, read-only validator** (Codex by default) reviews the diff, refute-by-default; non-convergence **escalates** instead of forcing a merge |
| **Dangerous changes** | No carve-out — can merge auth / payments / migrations | **human-required classes** (auth, money, destructive SQL, secrets, deletions, large diffs…) are **never auto-merged** — they're opened as a PR for a human |
| **Failure handling** | Keeps going on a bad deploy | A deterministic **health sentinel** trips a kill-switch (`.team/PAUSE`) the moment health regresses |
| **Portability** | Bespoke, per repo | One reproducible kit for any brownfield GitHub repo — plus a generic `/dev-workflow` skill for day-to-day human+AI work |

The moat is the gate, not the code-gen. Most "AI fixes your issues" tools stop at "it opened a PR." This kit's value is everything that lets you walk away from it.

---

## How it works

`/deploy-autoteam` runs a six-stage bootstrap inside the target repo:

```
PROBE ──► INVENTORY ──► DERIVE ──► SCAFFOLD ──► DRY-RUN ──► ARM
  │           │           │           │            │          │
 detect     reuse vs    generate    write the    one shadow  seed labels +
 stacks,    generate    the config  .team/ from  iteration:  install cron +
 test/lint, (agents,    + per-repo  the core     full gate,  verify the
 health,    validator,  doer        templates    NO merge    kill-switch
 deploy     labels)     adapters
```

Once armed, the loop runs on a schedule:

```
GUARD (kill-switch?) ──► PICK (≤K non-conflicting labelled issues)
   ──► DISPATCH (parallel doers, each in its own git worktree)
   ──► GATE (lint/typecheck/test  +  reviewer agents  +  external validator)
        └─► fix → re-gate (bounded rounds) ─┐
   ──► MERGE (only on green gate + validator PASS + no human-required class)
        └─► else: open a human-required PR
   ──► RECORD (journal) ──► DEPLOY (best-effort) ──► WATCH (health sentinel)
```

The engine is the `claude -p` playbook (not an acyclic DAG) precisely because the gate→fix→re-gate loop is cyclic.

---

## What you get in a deployed repo

- **The autonomous loop** — `.team/` (orchestrator playbook, runner, health sentinel, external-validator lane) driven by one generated `autoteam.config.sh`.
- **11 generic advisory agents** — `code-reviewer`, `silent-failure-hunter`, `pr-test-analyzer`, `triage-agent`, `codebase-explorer`, `codebase-analyst`, `code-simplifier`, `comment-analyzer`, `docs-impact`, `type-design-analyzer`, `web-researcher` (installed only if missing — never clobbered).
- **A `/dev-workflow` skill** — the same disciplined loop for *human* + Claude work: 10 cookbooks (`research`, `investigate`, `prd`, `plan`, `implement`, `review`, `debug`, `commit`, `pr`, `issue`), adapted to your stack from the probe.

Everything repo-specific is confined to the generated `autoteam.config.sh` + the per-repo doer adapters. The portable core ships byte-identical to every deployment — which is how the "0 core edits" guarantee is enforced.

---

## Validation

This kit was validated end-to-end against a **real, foreign brownfield Python repository** (outside its origin):

- **Deployed in ~9 minutes**, PROBE → armed, with **0 edits to the core** (all deltas in the generated config + adapters).
- Then ran **unattended**: it **autonomously merged** gate-passing PRs under a `lint + typecheck + ~99 unit tests + independent-validator` gate.
- It **correctly escalated every human-required-class change** to a human PR — **0 false auto-merges**.
- **0 false health-trips** from the sentinel.
- A real defect found mid-validation (a multi-repo-host cron collision) was fixed **upstream in the kit** and re-gated — never patched in the target.

The bootstrap was proven; so was the autonomy, under the full gate.

---

## Quickstart

**Prerequisites** (on the host where the loop will run):
- [Claude Code](https://claude.com/claude-code) authenticated.
- `gh` authenticated to the target repo.
- An external read-only validator on `PATH` (the [Codex CLI](https://github.com/openai/codex) by default; any read-only reviewer behind `AUTOTEAM_VALIDATOR_CMD` works).
- A backlog of a few small, well-scoped issues to label.

```bash
git clone https://github.com/<you>/autoteam-kit.git
cd autoteam-kit
./install.sh /abs/path/to/your-repo      # symlinks the skill into <repo>/.claude/skills/

# then, inside the target repo:
cd /abs/path/to/your-repo
claude
> /deploy-autoteam        # runs PROBE → INVENTORY → DERIVE → SCAFFOLD → DRY-RUN → ARM
```

Confirm at every gate. Watch the first day closely; loosen as confidence grows.

```bash
touch  <repo>/.team/PAUSE   # kill-switch — halts at the next wake, reversible
```

---

## What this is *not*

- **Not a forge abstraction.** GitHub + `gh` only (v1). The dependency is recorded so an abstraction stays additive.
- **Not a hosted control plane.** Each repo gets its own self-contained `.team/` and its own cron. No dashboard, no fleet service.
- **Not a CI system.** If your repo has CI, the kit reads its status; it does not scaffold pipelines.
- **Not for greenfield/throwaway repos** with no backlog and no gate to protect.

---

## Repository layout

```
deploy-autoteam/
├── SKILL.md              # the /deploy-autoteam meta-skill
├── stages/               # PROBE · INVENTORY · DERIVE · SCAFFOLD · DRY-RUN · ARM
├── reference/            # probe heuristics, derive mapping, arm recipe
├── schema/               # findings.schema.json (the bootstrap's data contract)
├── core/                 # the portable, repo-agnostic payload:
│   ├── team/             #   loop runner, sentinel, validator lane, playbook templates
│   ├── agents/           #   the 11 generic advisory agents
│   ├── doer-archetypes/  #   backend / frontend / infra / docs / data
│   └── skills/dev-workflow/  # the generic /dev-workflow skill (10 cookbooks)
└── test/                 # dogfood-scaffold + arm-killswitch self-tests (runnable)
install.sh                # symlink the skill into a target repo
```

---

## License

[MIT](LICENSE) — use it, fork it, ship it.

## Contributing

Issues and PRs welcome — if this is useful to you, improvements are a gift to the next engineer who deploys it.

---

<p align="center"><em>Made with ❤️ for all AI engineers.</em></p>
