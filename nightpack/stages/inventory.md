# Stage 2 — INVENTORY

**Goal:** decide what the kit **reuses** vs what Phase 4 must **generate**, by comparing the target
repo against the vendored portable core. Output: the `labels` / `domains` / `inventory` /
`human_required_classes` sections of `.team/.bootstrap/findings.json`, then the reuse-vs-generate
manifest — and STOP (end of Phase 3 scope).

**Reads:** `.team/.bootstrap/findings.json` (PROBE output — must exist), `core/MANIFEST.md`
(the comparison baseline), `schema/findings.schema.json`.
**Writes (target repo):** only `.team/.bootstrap/findings.json` (extends it).
**Hard rule:** **reuse beats regenerate.** An already-present generic agent is kept as-is, never
overwritten; only what's missing gets installed in Phase 4. Nothing absent is a silent gap — the
required validator lane in particular is surfaced loudly if unavailable.

---

## Step 0 — Precondition

Confirm `.team/.bootstrap/findings.json` exists with `stage_completed:"probe"`. If missing, tell the
operator INVENTORY needs PROBE first and run `stages/probe.md` (Step 1–9) before continuing.

## Step 1 — Generic advisory agents: present vs missing

Read `core/MANIFEST.md` for the **generic agent set** (always-install): `code-reviewer`,
`silent-failure-hunter`, `pr-test-analyzer`, `triage-agent`, `codebase-explorer`,
`codebase-analyst`, `knowledge-curator`, plus `health-sentinel`. List the target's agents:

```bash
ls .claude/agents/*.md 2>/dev/null | xargs -n1 basename 2>/dev/null | sed 's/\.md$//'
```

> Note: in some repos `.claude/` is **gitignored** — the agents exist on disk but
> aren't tracked. Detect by directory listing, not `git ls-files`.

- Present in target ∩ manifest-generic → `inventory.agents_present` (reused as-is, NOT overwritten).
- Manifest-generic ∖ present → `inventory.agents_missing` (Phase 4 copies these from `core/agents/`).

## Step 2 — Domain verifiers present

Scan the target's agents for domain/framework-specific **verifiers** (not in the generic set) worth
reusing conditionally — e.g. a framework-specific verifier, a rules-check agent, a linter agent.
Record names in `inventory.verifiers_present`. These are reused if their domain matches; never generated.

## Step 3 — External validator (the required lane)

```bash
command -v codex >/dev/null 2>&1 && echo available || echo MISSING
```

- Available → `inventory.validator` = `{binary:"codex", available:true, resolved_cmd:"codex exec -s read-only"}`.
- Missing → set `available:false` and add a **loud** `notes[]` entry: *"External validator `codex`
  not found on PATH. The merge gate's independent read-only validator lane is REQUIRED — Phase 5
  ARM will block until it resolves. Install/authenticate Codex CLI (local ChatGPT auth) or set
  `AUTOTEAM_VALIDATOR_CMD` to another diff-in/VERDICT-out command."* Never treat absence as a pass.

(`resolved_cmd` → `AUTOTEAM_VALIDATOR_CMD`; empty there means the core's built-in Codex default per
the Phase-2 `codex_review.sh` indirection.)

## Step 4 — Reusable skills + label scheme

**Skills/commands:** record existing repo skills/slash-commands worth reusing in
`inventory.reusable_skills` — especially a composite validate command (`/validate`) or a verify
command (`/verify`) PROBE already surfaced.

**Label scheme + collisions:**
```bash
gh label list --json name --jq '.[].name' 2>/dev/null
```
The kit's default labels are `team-auto` (backlog), `human-required`, `paused`, plus `P0`–`P3`
priorities. Set `labels.existing` to the relevant labels already present.
- If the repo **already uses** `P0`–`P3` / `team-auto` / `bug`/`enhancement` with a *different*
  meaning or color → `labels.collision:true`, propose `labels.namespace:"autoteam:"`, and set
  `labels.backlog/human/pause` to the namespaced forms (`autoteam:team-auto`, …). Add a `notes[]` line.
- Else `collision:false`, `namespace:null`, and `backlog/human/pause` = the defaults verbatim.

## Step 5 — Infer doer domains

From `stacks[]` (PROBE), infer candidate **doer domains** → `domains` (subset of
`backend | frontend | infra | docs | data`):
- a server/API stack (FastAPI, Express, Rails, Go service…) → `backend`
- a web UI stack (React/Vite, Vue, Svelte…) → `frontend`
- Docker/compose/systemd/IaC/CI signals → `infra`
- a substantial docs tree (`docs/`, mkdocs, docusaurus) → `docs`
- a data/migrations/ETL footprint → `data`

Phase 4 generates one doer adapter per domain from an archetype + that stack's test/lint facts.
(e.g. a Python + TypeScript service → at least `{backend, frontend, infra}`. The per-repo doers
DERIVE generates are repo adapters, *not* part of the generic set and not in `core/`.)

## Step 6 — Human-required classes (confirm/tune)

PROBE proposed `human_required_classes`. Reconfirm against INVENTORY signals (payments/auth/migrations
agents or dirs seen) and leave it set. (It renders to `AUTOTEAM_HUMAN_REQUIRED_CLASSES`.)

## Step 7 — Extend findings + present manifest + STOP

1. Update `.team/.bootstrap/findings.json`: set `stage_completed:"inventory"`, re-stamp
   `generated_at`, write the `labels` / `domains` / `inventory` / (confirmed) `human_required_classes`
   sections. Re-validate:
   ```bash
   python3 -c "import json; json.load(open('.team/.bootstrap/findings.json'))"
   ```
2. Present the **reuse-vs-generate manifest** to the operator:

   > **INVENTORY for `<repo.name>`:**
   > - **Reuse (present):** agents `<agents_present>`; verifiers `<verifiers_present>`; skills `<reusable_skills>`
   > - **Generate / install (missing):** agents `<agents_missing>`; doers for domains `<domains>`
   > - **External validator:** `codex` `<available ✓ | ✗ — see warning>`
   > - **Labels:** `<collision? namespaced : defaults>` — `<backlog/human/pause>`
   > - **⚠ Warnings:** `<new notes[]>` (validator missing, label collision…)
   >
   > **End of Phase 3.** Findings written to `.team/.bootstrap/findings.json`.
   > **Next: DERIVE + SCAFFOLD** — generate `autoteam.config.sh` + doer adapters and copy
   > the core into `.team/` + `.claude/agents/`.

3. **STOP.** Do not generate config, copy `core/`, seed labels, or install cron in this stage —
   that is the DERIVE+SCAFFOLD stage, run after the operator reviews this manifest.

---

### INVENTORY acceptance

- `agents_present`/`agents_missing` correctly partition the generic advisory agents + `health-sentinel`
  by what is already on disk; `verifiers_present` lists any framework-specific verifier found;
  `validator.available` reflects whether `codex` resolves (`resolved_cmd:"codex exec -s read-only"`);
  `domains` covers the repo's real stacks; `labels.collision` reflects whether `team-auto`/`P0` already
  exist. See `test/fixtures/example-findings.json` for the expected shape.
- `findings.json` stays schema-valid and is the only file written; the rest of the target is untouched.
- Per-repo doer adapters do **not** appear in `agents_present`/`agents_missing` — they're generated by
  DERIVE, not part of the generic manifest set.
