---
name: nightpack
description: |
  Deploy the 24/7 autonomous engineering team into the CURRENT GitHub repo — the same
  loop proven in production on a real brownfield repo (issue backlog → worktree → dispatch → gate + external validator →
  auto-merge → deploy → health watchdog), adapted to *this* repo's stack and conventions.

  Six stages: PROBE (read the repo: stacks, test/lint/build/typecheck, git host, health &
  deploy signals, protected paths) → INVENTORY (what to reuse vs generate: advisory agents,
  domain verifiers, external validator, skills, label scheme) → DERIVE+SCAFFOLD (write the
  config + adapters, copy the core) → DRY-RUN → ARM (seed labels, install cron).

  Use when the user wants to set up / install / bootstrap / deploy the autoteam loop in a repo
  ("deploy the autoteam here", "install the autonomous loop", "bootstrap autoteam in this repo").
  NOT for running an already-armed loop, and NOT for day-to-day feature work in an armed repo (use the bundled /dev-workflow skill).
disable-model-invocation: true   # heavyweight installer — operator-triggered only, never auto-fire
argument-hint: "[stage | tools] — omit to set up the night loop; `tools` installs only the skills, agents and knowledge bundle"
---

# nightpack

Bootstrap the portable autoteam kit into the repo you are standing in. This skill is the
**installer** for the machinery documented in `core/MANIFEST.md`: a repo-agnostic core
(runner, sentinel, validator lane, playbook, contract, generic advisory agents) parameterized
by a single generated `autoteam.config.sh`, plus per-repo adapters (doers, the validate command,
the health probe, protected paths) that this skill *discovers and generates* instead of you
hand-porting them.

> **Build status (Phase 5): all six stages are implemented.** A full run reads the repo, writes
> findings, generates `autoteam.config.sh` + doer adapters, scaffolds the `.team/`, calibrates the gate
> (DRY-RUN runs `validate_cmd` on a clean checkout — never merges), then ARMs the loop: seeds labels
> collision-aware, installs the orchestrator + sentinel crontab append-if-absent, and **verifies the
> `.team/PAUSE` kill-switch halts a wake** before declaring live. Every destructive op (labels, cron)
> is idempotent, reversible, and `--print`-first.

---

## GUARD (must pass before any stage)

Run these first. If either fails, **stop with an actionable message** — do not fabricate findings.

```bash
git rev-parse --show-toplevel   # must succeed → you are inside a git repo
gh auth status                  # must succeed → GitHub is reachable & authenticated
```

- **Not a git repo** → "nightpack must be run from a git repository root. `cd` into the
  target repo (the one with the issue backlog) and re-run."
- **`gh auth status` fails** → "GitHub CLI is not authenticated. Run `gh auth login` (the loop
  drives issues + PRs through `gh`), then re-run." This is GitHub-only by design (v1 scope);
  PROBE records `git_host` but builds no GitLab path.

PROBE, INVENTORY, and DERIVE are **non-destructive on the target repo** — they write only under
`.team/.bootstrap/` (findings + the DERIVE staging area). **SCAFFOLD** is the first stage to write
live: it materializes `.team/` and adds missing agents/doers under `.claude/`. It never seeds labels
or installs cron (that's **ARM**), and never clobbers a present agent or an existing `.team/`.
**DRY-RUN** then calibrates the gate (runs `validate_cmd`, never merges) and **ARM** goes live (labels
+ cron + kill-switch verify) — the two going-live stages; both touch the operator's crontab + the
repo's `gh` labels idempotently and reversibly, and never write secrets into the repo.

---

## The six stages

| # | Stage | Purpose | Status |
|---|-------|---------|--------|
| 1 | **PROBE** | Read the repo: identity & host, stacks, the composite validate command, health & deploy signals, protected-path candidates, worktree prefix, runtime defaults. | ✅ this build — `stages/probe.md` |
| 2 | **INVENTORY** | Decide reuse vs generate: which generic advisory agents are present vs missing, domain verifiers, the external validator (`codex`) availability, reusable skills, label-scheme collisions, candidate doer domains. | ✅ this build — `stages/inventory.md` |
| 3 | **DERIVE** | Turn findings into `autoteam.config.sh` values (scalars + `autoteam_probe`/`autoteam_deploy`) + per-domain doer adapters, staged under `.team/.bootstrap/derived/`. | ✅ this build — `stages/derive.md` |
| 4 | **SCAFFOLD** | Copy `core/team/` → target `.team/`, place the config + doers, render templates, install missing generic agents (+ bundled skills), write journal/gitignore. | ✅ this build — `stages/scaffold.md` |
| 5 | **DRY-RUN** | Calibrate: run `validate_cmd` on a clean checkout (+ optional one shadow doer iteration through the full gate); report green/red. Never merges. | ✅ this build — `stages/dry-run.md` |
| 6 | **ARM** | Go live: seed labels collision-aware, install the orchestrator + sentinel cron (append-if-absent), verify the `.team/PAUSE` kill-switch halts a wake. | ✅ this build — `stages/arm.md` |

PROBE and INVENTORY write/extend a single findings file in the target repo:
**`.team/.bootstrap/findings.json`** — the Phase 3→4 contract, validated against
`schema/findings.schema.json`. DERIVE, SCAFFOLD, DRY-RUN, and ARM consume it (DERIVE/SCAFFOLD generate
+ place; DRY-RUN/ARM calibrate + arm).

---

## Routing (all six stages)

1. Run the **GUARD** above.
2. Read **`stages/probe.md`** and execute it end-to-end. It launches `codebase-explorer`, applies
   the `reference/probe-heuristics.md` table, writes the `repo`/`stacks`/`validate_cmd`/`health`/
   `deploy`/`protected_paths`/runtime-defaults sections of `.team/.bootstrap/findings.json`, then
   presents a findings summary and a **confirm-or-correct GATE**.
3. After the operator confirms, read **`stages/inventory.md`** and execute it. It compares
   `.claude/agents/` + skills + `codex` + the label scheme against `core/MANIFEST.md`, extends the
   `labels`/`domains`/`inventory`/`human_required_classes` sections of the same findings file, and
   presents the **reuse-vs-generate manifest**, then STOPS (end of Phase 3 scope).
4. After the operator confirms the INVENTORY manifest, read **`stages/derive.md`** and execute it.
   It maps findings → `autoteam.config.sh` (scalars + `autoteam_probe`/`autoteam_deploy`) via
   `reference/derive-mapping.md`, generates one doer per `domains[]` entry from
   `core/doer-archetypes/`, stages them under `.team/.bootstrap/derived/`, and presents a
   confirm-or-correct GATE.
5. After that confirm, read **`stages/scaffold.md`** and execute it: copy the core into `.team/`,
   place the generated config + doers, render the playbook/contract templates (0 unresolved tokens),
   install only `inventory.agents_missing` (never touching present agents), create the journal +
   `.gitignore`, then **STOP before DRY-RUN** (no labels, no cron, no dispatch yet).
6. After the operator confirms SCAFFOLD, read **`stages/dry-run.md`** and execute it: run
   `AUTOTEAM_VALIDATE_CMD` on a clean checkout (Level 1) — blocking if the validator is unresolvable
   or `validate_cmd` is hollow — optionally one shadow doer iteration through the full gate (Level 2),
   write a report to `.team/journal/dry-run-<ts>.md`, and **GATE on a green Level 1**. It never merges.
7. After a green DRY-RUN (or an explicit logged override), read **`stages/arm.md`** and execute it:
   seed labels collision-aware (skip-if-exists), install the orchestrator + sentinel crontab lines
   append-if-absent (`--print` first), **verify `touch .team/PAUSE` halts a wake** (exit 0, PAUSED, no
   dispatch) — backing cron out and STOPping if it fails — then present the live summary + disarm. It
   consumes `findings.json` + `.team/autoteam.config.sh` verbatim (no re-derivation) and uses
   `reference/arm-recipe.md` for the label set + cron lines + recipes.
8. **`/nightpack tools`**: everything except the night loop. Run PROBE and INVENTORY (steps 2–3, they
   find the commands `dev-workflow` needs), then `core/install_core.sh <repo root>`, and STOP. No `.team/`
   loop, no label, no cron. Relay what it kept, every `PROBLEM:` and every `NOTE:`. Then offer, without
   doing it unasked: a first pass that writes three to five concepts from the code (`/knowledge-capture`),
   and these lines for the repo's `CLAUDE.md`:

   > Before editing or diagnosing, run `python3 scripts/knowledge/kb.py route <file>`. After a root
   > cause, a binding decision or a repeated trap, use `/knowledge-capture`.
9. If the user explicitly names a stage (`/nightpack probe|inventory|derive|scaffold|dry-run|arm`),
   run just that stage. Each assumes its predecessor's findings/staging/`.team/` exists; if missing, it
   says so and runs the predecessor first.

DRY-RUN and ARM are downstream of SCAFFOLD; both **fail closed** — an unresolvable validator or a
hollow `validate_cmd` blocks with the upstream remediation (re-run PROBE/DERIVE; install the validator),
never a downstream patch. ARM never seeds labels or installs cron until the DRY-RUN gate is green and
the kill-switch is proven.

---

## Where things live

```
.claude/skills/nightpack/
├── SKILL.md                     # this file — guard, stage overview, routing
├── stages/
│   ├── probe.md                 # Stage 1 — PROBE
│   ├── inventory.md             # Stage 2 — INVENTORY
│   ├── derive.md                # Stage 3 — DERIVE
│   ├── scaffold.md              # Stage 4 — SCAFFOLD
│   ├── dry-run.md               # Stage 5 — DRY-RUN (calibrate the gate; never merges)
│   └── arm.md                   # Stage 6 — ARM (labels + cron + kill-switch verify; go live)
├── schema/
│   └── findings.schema.json     # the Phase 3→4 contract (validate findings against this)
├── reference/
│   ├── probe-heuristics.md      # stack-marker → command lookup table (used by PROBE)
│   ├── derive-mapping.md        # findings → config field map + per-kind probe/deploy templates (DERIVE)
│   └── arm-recipe.md            # label set + crontab lines + append-if-absent / kill-switch recipes (DRY-RUN/ARM)
├── test/
│   ├── fixtures/example-findings.json   # captured PROBE+INVENTORY output → deterministic dogfood input
│   ├── dogfood-scaffold.sh             # reference-oracle gate (DERIVE+SCAFFOLD vs live config)
│   ├── verdict-gate.sh                 # only a real approval passes the reviewer
│   ├── knowledge.sh                    # the bundle installs anywhere and its checks catch what they claim
│   ├── merge-gate.sh                   # only a fully checked PR merges
│   └── arm-killswitch.sh               # hermetic gate: PAUSE halt + cron append-if-absent idempotency (ARM)
└── core/                        # the vendored portable kit (the thing that travels)
    ├── MANIFEST.md              # what's bundled + generic-vs-template; INVENTORY's baseline
    ├── team/                    # .team/ scripts + templates + blanked config example
    ├── install_core.sh          # installs knowledge, skills and agents without the loop (copy-if-absent)
    ├── knowledge/               # an empty bundle + kb.py, its gate and the post-edit hook
    ├── agents/                  # the 12 generic advisory agents + health-sentinel
    ├── doer-archetypes/         # per-domain doer templates DERIVE fills (backend, frontend, infra, docs, data)
    └── skills/                  # dev-workflow, knowledge, knowledge-capture, issue-grooming, source-discipline
```

PROBE/INVENTORY/DERIVE write only under `.team/.bootstrap/` in the **target** repo; SCAFFOLD then
writes the live `.team/` + the missing `.claude/agents/` (and `.claude/skills/` when `core/skills/`
is present).

## Principles (inherited from CLAUDE.md / dev-workflow)

- **Upstream-first.** PROBE reads the repo's *actual* config files / CI — it never guesses a stack.
  If a heuristic can't reproduce a value you know is right, fix the heuristic, not a downstream
  override. The dogfood gate (re-derive the bundled example repo's expected `autoteam.config.sh`) is this correctness check.
- **No silent failures.** A missing test command, absent health signal, unavailable validator, or
  failing `gh auth` are all surfaced **loudly** in `findings.notes[]` and the summary — never a
  silent `null` that reads as "fine".
- **Reuse beats regenerate.** An already-present generic agent (`code-reviewer.md`) is kept as-is;
  only `agents_missing` get installed in Phase 4.
- **Evidence-based.** Every detected command / signal records its source (`file:line`, the CI job,
  the package script) so the operator can verify the confirm-or-correct GATE against reality.
