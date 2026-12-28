# Portable autoteam core — MANIFEST

The vendored, **repo-agnostic** snapshot of the autoteam kit. The skill carries this so it travels
self-contained and so INVENTORY has a fixed baseline to compare a target repo against.

- **Snapshot source:** a production `.team/` loop + its `.claude/agents/` (the repo this kit was first
  proven on), captured after the config-extraction + pluggable-validator phases.
- **Sync note (v1 limitation):** this is a *snapshot*, not a live mirror. When the skill runs inside the
  origin repo it was vendored from, prefer that repo's live `.team/` over this copy (it can drift).
  A sync mechanism is a tracked follow-up. Re-vendoring = re-copy the files below + bump this note.

## Classification legend

- **generic — always install**: repo-agnostic; Phase 4 installs verbatim *if missing* in the target
  (INVENTORY reuses an already-present copy as-is, never overwrites).
- **template — render/adapt per repo**: carries `{{AUTOTEAM_*}}` tokens (filled by `render.sh` from
  `autoteam.config.sh`) or `{{PLACEHOLDER}}`s adapted by Phase 4 from `findings.json`.
- **example — never shipped filled**: a documented blank the operator/Phase-4 fills; never ship one
  repo's values.

## Bundled files

### `team/` — the core machinery (→ target `.team/`)

| File | Role | Class |
|------|------|-------|
| `run_orchestrator.sh` | One loop iteration: kill-switch check, single-flight flock, quota cooldown, headless `claude -p` over the playbook, best-effort ff-deploy. Repo-agnostic — sources `autoteam.config.sh`. | generic — always install |
| `run_sentinel.sh` | Deterministic 24/7 health watchdog: retry-with-grace `autoteam_probe` → trip `.team/PAUSE` → open a P0 issue. Repo-agnostic — the probe is config-injected. | generic — always install |
| `codex_review.sh` | External read-only validator lane (diff-in / `VERDICT:` -out, bounded rounds). Pluggable behind `AUTOTEAM_VALIDATOR_CMD`; Codex (`codex exec -s read-only`) is the built-in default; fails closed (exit 127) if no validator resolves. | generic — always install |
| `gate_runner.sh` | Plays the gate on every pull request labelled `gate:requested`, on cron, without a model: lane, checks on the merged result, external reviewer, then fix, merge or escalate. | generic — always install |
| `lane.sh` | How much checking a diff deserves (0 light, 1 ordinary, 2 risk), and which files are the gate itself. The only place that defines either. | generic — always install |
| `merge_pr.sh` | The only sanctioned merge: re-checks lane, approval, tests on the current base, CI, labels and pause, then merges that exact commit or hands the PR to a person. | generic — always install |
| `deploy.sh` | Fast-forwards the main checkout and runs `autoteam_deploy`. | generic — always install |
| `pr_overlap.sh` | Is an open pull request already changing these files? Asked before starting. | generic — always install |
| `holdout.sh` | Optional hidden acceptance test: scenarios written from the issue before the work, kept outside the repo, judged on the product without the diff. | generic — always install |
| `packet_prompt.md` | The fixed prompt of the agent that writes the one-screen page for the person deciding on a risky change. It can read, nothing else. | generic — always install |
| `fix_prompt.md` | The fixed prompt of the agent sent to fix a red pull request. | generic — always install |
| `render.sh` | Fills `{{AUTOTEAM_*}}` tokens in a `.tmpl` from `autoteam.config.sh`. The `KEYS` array is the exact scalar config contract PROBE/DERIVE must produce. | generic — always install |
| `orchestrator.md.tmpl` | The playbook (GUARD→PICK→DISPATCH→REVIEW→HAND OVER→RECORD, K-conflict-aware). Tokens: `AUTOTEAM_REPO/HUMAN_LABEL/PAUSE_LABEL/K/BACKLOG_LABEL/VALIDATE_CMD/WORKTREE_PREFIX/DEPLOY_HINT`. | template — render per repo |
| `README.md.tmpl` | The contract (gate lanes, human-required classes, kill-switch, git discipline, journal). Tokens: `AUTOTEAM_HUMAN_LABEL/VALIDATE_CMD/BACKLOG_LABEL/PAUSE_LABEL`. | template — render per repo |
| `autoteam.config.example.sh` | The single-source-of-truth config, **blanked + documented**. Phase 4 generates the real `autoteam.config.sh` from `findings.json`. | example — never shipped filled |

> Not vendored: a filled `autoteam.config.sh` (carries repo paths/values — that's the per-deploy
> adapter), `journal/` (per-repo runtime), `orchestrator.md` / `README.md` (the *rendered* outputs).

> `core/arm.sh` stays in the kit: it creates the labels, proves the kill-switch and installs the cron lines.

### `agents/` — advisory agents (→ target `.claude/agents/`)

| Agent | Role | Class |
|-------|------|-------|
| `code-reviewer.md` | High-confidence bug review of the diff. | generic — always install |
| `silent-failure-hunter.md` | Hunts swallowed errors / inappropriate fallbacks introduced by the change. | generic — always install |
| `pr-test-analyzer.md` | Behavioral test-coverage analysis of the change. | generic — always install |
| `triage-agent.md` | Labels/triages GitHub issues (type/effort/priority/area). | generic — always install |
| `codebase-explorer.md` | Finds WHERE code lives + extracts patterns. Used by PROBE itself. | generic — always install |
| `codebase-analyst.md` | Explains HOW code works; traces data flow with file:line. | generic — always install |
| `code-simplifier.md` | Advisory: clarity/maintainability suggestions (no behavior change). | generic — always install |
| `comment-analyzer.md` | Advisory: comment accuracy / rot detection. | generic — always install |
| `docs-impact.md` | Advisory: stale/missing docs after a change (README, docs/, CONTRIBUTING, .env.example). | generic — always install |
| `type-design-analyzer.md` | Advisory: type design / invariant quality. | generic — always install |
| `web-researcher.md` | External docs/API research with citations (used by PRD/research workflows). | generic — always install |
| `knowledge-curator.md` | Corrects concepts that became false, from the commits. Writes only under `knowledge/`. | generic — always install |
| `health-sentinel.md` | The richer LLM watch (issues + revert PR + kill-switch) complementing `run_sentinel.sh`. Service/port/log/deploy specifics are config-driven `{{PLACEHOLDER}}`s. | template — adapt per repo |

> The 12 generic advisory agents are functionally repo-agnostic; their prose carries a few
> *illustrative* `src/backend/...`-style example paths from the origin repo (output-format examples,
> not coupling). They are vendored verbatim so a target's already-present copy can be diffed/reused.

### `knowledge/` — the knowledge bundle (→ target `knowledge/` + `scripts/knowledge/`)

| File | Role | Class |
|------|------|-------|
| `scripts/kb.py` | The CLI: which concepts document a file, search, show, what is older than its code, checks. Standard library only. | generic — always install |
| `scripts/hook_post_edit.sh` | Claude Code hook: after an edit, shows the agent the concepts that claim the file. Always exits 0. | generic — always install |
| `scripts/kb_gate.sh` | Merge check: the bundle is well-formed and its indexes are current. | generic — always install |
| `bundle/` | An empty bundle: areas, log entries, and the page that explains the loop. Installed only where there is no `knowledge/` yet. | generic — if absent |

`install_core.sh` installs this, the skills and the agents. SCAFFOLD calls it, and it works without the loop.

### `skills/` other than dev-workflow

| Skill | Role | Class |
|-------|------|-------|
| `knowledge` | Read the bundle before researching, deciding or changing. | generic — if absent |
| `knowledge-capture` | Write a root cause, a decision or a repeated trap into it. | generic — if absent |
| `issue-grooming` | Turn a raw issue into a checked spec with acceptance criteria. | generic — if absent |
| `source-discipline` | Establish a fact before building on it. | generic — if absent |

### `doer-archetypes/` — per-domain doer templates (→ filled into target `.claude/agents/`)

The **generalized successors of the origin repo's bespoke doers** (`integration-engineer` → backend,
`frontend-ux-engineer` → frontend): mechanically de-product-ified to the proven skeleton (worktree-first
guard, one-item-then-PR, fetch+rebase, implement+tests, self-validate, push, open PR, never merge) with
`{{PLACEHOLDER}}`s. DERIVE (Phase 4) renders one per `findings.domains` entry, filling the placeholders
from that domain's `stacks[]` facts + `validate_cmd`/`protected_paths`/`human_required_classes` (see
`reference/derive-mapping.md`). They are **never installed verbatim** — always rendered per domain.

| Archetype | Generalized from | Class |
|-----------|------------------|-------|
| `backend.md` | origin `integration-engineer` | template — render per domain |
| `frontend.md` | origin `frontend-ux-engineer` | template — render per domain |
| `infra.md` | origin `infra-engineer` | template — render per domain |
| `docs.md` | generalized skeleton (Phase 4b) | template — render per domain |
| `data.md` | generalized skeleton (Phase 4b) | template — render per domain |

> **All five domain archetypes ship** (`backend`/`frontend`/`infra`/`docs`/`data`). A `findings.domains`
> entry with no shipped archetype (an out-of-enum/unknown domain only) is **surfaced loudly and skipped**
> by DERIVE (never a silent gap). `infra`/`docs`/`data` are **cross-cutting** — rendered with
> `{{STACK_ROOT}}=.` and gating on the composite `{{VALIDATE_CMD}}` (their per-stack command slots are
> the `: # none configured` no-op); see `reference/derive-mapping.md` (d).

### `skills/dev-workflow/` — bundled dev-workflow skill (→ target `.claude/skills/dev-workflow/`)

A **generalized, de-product-ified dev-workflow skill**: a router (`SKILL.md`) over generalized
cookbooks, modelled on the origin repo's `dev-workflow` but stripped of all product specifics and
parameterized per repo. Installed alongside the loop so a deployed repo gets **both** the autonomous
loop *and* a structured human/Claude dev workflow on its own stack. The 12 generic advisory agents
above are its shared substrate (research/plan/review lean on them). The generalization ruleset +
per-cookbook audit trail lives in `reference/dev-workflow-generalization.md`.

| File | Role | Class |
|------|------|-------|
| `SKILL.md` | The router (frontmatter, routing table, workflow chain, artifact dir, principles). Carries the `{{PROJECT_MAP}}` block token + `{{VALIDATE_CMD}}` scalar. Model-invocable (NOT `disable-model-invocation`) — unlike `/nightpack`. | template — render per repo |
| `cookbooks/*.md` | The 11 cookbooks (phases/gates/artifact templates kept; product nouns stripped; commands → tokens or "see the project map"). | template — render per repo |
| `render-project-map.sh` | Block-insert renderer (python3 engine): fills `{{PROJECT_MAP}}` (multi-line stacks table) in `SKILL.md` + the `{{VALIDATE_CMD}}` scalar across `SKILL.md` + cookbooks, from `findings.json`. Dedicated because `.team/render.sh` is single-line/scalar only. | generic — always install |

> Long tail (`investigate`, `prd`, `debug`, `issue`) deferred to **Phase 7b** — identical mechanical
> recipe, no new unknowns; their generalization checklists are pre-computed in the ruleset reference.
> Artifacts go to a neutral `.dev-workflow/` (no repo name in the path).

**SCAFFOLD install hook** (Phase 4 owns `stages/scaffold.md`; this is the one shared line — a
forward-compatible no-op when `core/skills/` is absent):

```
If core/skills/ exists:
  for each <skill> in core/skills/*:
    cp -r core/skills/<skill>  <target>/.claude/skills/<skill>
  core/skills/dev-workflow/render-project-map.sh  <findings.json>  <target>/.claude/skills/dev-workflow
```

## NOT in the core (per-repo adapters — generated in Phase 4, never vendored)

- **Filled doer agents** — one per `findings.domains` entry, rendered by DERIVE from a
  `doer-archetypes/<domain>.md` template + that stack's facts. The *archetypes* are vendored (generic,
  above); the *filled* doers are per-repo outputs and carry repo paths/commands, so they are never
  vendored. (The origin repo's hand-written `integration`/`infra`/`frontend-ux` engineers are the
  product-coupled ancestors the archetypes generalize.)
- **Domain verifiers** — e.g. a framework-specific verifier. Reused if `inventory.verifiers_present`; never
  generated generically.
- **The filled `autoteam.config.sh`**, the rendered `orchestrator.md` / `README.md`, seeded labels,
  and the installed cron — all per-deploy outputs of Phase 4/5.

## How INVENTORY uses this manifest

The **generic — always install** agent set (the 11 advisory agents) is the comparison baseline:
target ∩ generic → `inventory.agents_present` (reuse as-is); generic ∖ target →
`inventory.agents_missing` (Phase 4 installs from `core/agents/`). `health-sentinel` is tracked
separately as a template agent. The `team/` scripts are what SCAFFOLD copies into the target `.team/`.
