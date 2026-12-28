# Stage 3 — DERIVE

**Goal:** turn the Phase-3 `findings.json` into the concrete artifacts a target `.team/` needs —
the `autoteam.config.sh` (every scalar + the `autoteam_probe`/`autoteam_deploy` bodies) and one doer
adapter per `findings.domains` entry — **staged** under `.team/.bootstrap/derived/` (not yet placed
live; SCAFFOLD places them). DERIVE is deterministic and non-destructive; it ends at a confirm GATE.

**Reads:** `.team/.bootstrap/findings.json` (must exist, `stage_completed` == `inventory` — DERIVE
consumes INVENTORY-only fields: `domains[]`, `inventory.validator`, `labels`, `human_required_classes`),
`reference/derive-mapping.md` (the field→config rules — the deterministic core),
`core/team/autoteam.config.example.sh` (the output shape), `core/doer-archetypes/<domain>.md`.
**Writes (target repo):** only under `.team/.bootstrap/derived/` (a re-runnable staging area).
**Hard rule:** consume findings **verbatim** — DERIVE never re-derives a fact. If a generated value is
wrong, the fix is upstream in PROBE/INVENTORY or the findings mapping, never a post-DERIVE patch. Every
generated artifact is `bash -n`-checked before it is staged — a body that doesn't parse fails loudly
here, never reaches SCAFFOLD.

---

## Step 1 — Load + validate findings

```bash
python3 -c "import json; d=json.load(open('.team/.bootstrap/findings.json')); assert d['stage_completed']=='inventory', 'need INVENTORY, got: '+str(d.get('stage_completed')); print('findings OK')"
```
If the file is missing or `stage_completed != "inventory"`, **STOP**: DERIVE needs the INVENTORY-only
fields (`domains`, `inventory`, `labels`). Point the operator at `stages/probe.md` then
`stages/inventory.md`, and re-run DERIVE after INVENTORY completes.

## Step 2 — Map scalars → config values

Using **table (a)** of `reference/derive-mapping.md`, fill every `core/team/render.sh` KEY from its
findings field, **plus** the runtime-only scalars `AUTOTEAM_RUN_TIMEOUT`, `AUTOTEAM_AUTOMERGE`,
`AUTOTEAM_MAX_DIFF_LINES`, `AUTOTEAM_SENSITIVE_PATHS`, `AUTOTEAM_GATE_PATHS`, `AUTOTEAM_PATH_PREPEND`,
`AUTOTEAM_COOLDOWN_SECONDS`, `AUTOTEAM_VALIDATOR_CMD` (sourced, not rendered — but still required in the
config). Emit `KEY="value"` (single-quote only `AUTOTEAM_SENSITIVE_PATHS`, `AUTOTEAM_PROTECTED_PATHS` and
`AUTOTEAM_HUMAN_REQUIRED_CLASSES`), applying the **escaping rule** from the mapping (escape `\ " $ \`` in
double-quoted values; `'` → `'\''` in single-quoted ones) so an arbitrary repo path/class can't break
the bash. Joins: `protected_paths[]` → ` · `; `human_required_classes` is already a ` · `-joined string.
`AUTOTEAM_VALIDATOR_CMD` = `inventory.validator.resolved_cmd` (empty = core Codex default).
`AUTOTEAM_VALIDATE_CMD` must be non-empty (PROBE guarantees it).

## Step 3 — Generate the probe + deploy functions

- `autoteam_probe()` from `findings.health` via **table (b)** (one template per `health.kind`:
  http/systemd/docker/ci/none), filling `probe_hint` + each `healthy_patterns[]` entry.
- `autoteam_deploy()` from `findings.deploy` via **table (c)** (`none` → `return 0`; else the
  `deploy.cmd`, made non-interactive — `sudo` → `sudo -n`).

## Step 4 — Generate doer adapters (one per domain)

For each `findings.domains` entry, follow **section (d)** of the mapping:
- Pick `core/doer-archetypes/<domain>.md`. **All five domain archetypes ship**
  (`backend`/`frontend`/`infra`/`docs`/`data`). A domain with no shipped archetype (only an
  out-of-enum/unknown domain) → **add a loud `notes`/summary warning and SKIP it**. Never silently drop
  it; never hand-write a freehand doer.
- Name it `<domain>-engineer`. Fill the `{{PLACEHOLDER}}`s from the matched `stacks[]` entry +
  repo-wide facts (the mapping table). `infra`/`docs`/`data` are **cross-cutting** — `{{STACK_ROOT}}` =
  `.` (repo root) and their per-stack command slots are null (they gate on the composite
  `{{VALIDATE_CMD}}`). The command placeholders (`{{TEST_CMD}}` etc.) are embedded in the doer's bash
  self-validate block, so a **null** slot renders as `: # none configured` (a shell no-op), never bare
  prose that would be an invalid command line.
- `AUTOTEAM_DOERS` = the space-joined names **actually generated** (skipped domains excluded).

## Step 5 — Stage + validate + GATE

1. Write `.team/.bootstrap/derived/autoteam.config.sh` and `.team/.bootstrap/derived/agents/<name>.md`
   for each generated doer. (Staging only — SCAFFOLD places them live.)
2. **Validate before presenting:**
   ```bash
   bash -n .team/.bootstrap/derived/autoteam.config.sh          # parses
   grep -c '{{' .team/.bootstrap/derived/agents/*.md            # → 0 (all placeholders filled)
   ```
   For a fast end-to-end self-check you can run `test/dogfood-scaffold.sh` against a fixture.
3. Present the summary + **GATE** (confirm/correct before SCAFFOLD):

   > **DERIVE for `<repo.name>`** (staged in `.team/.bootstrap/derived/`, nothing live yet):
   > - **Config scalars:** `<REPO / MODEL / K / WORKTREE_PREFIX / VALIDATE_CMD / VALIDATOR_CMD…>`
   > - **Probe:** `<health.kind>` → `autoteam_probe` (`<probe_hint>` `<patterns>`)
   > - **Deploy:** `<deploy.kind>` → `autoteam_deploy` (`<cmd>` / `return 0`)
   > - **Doers:** `<generated names>` (per domain) — `AUTOTEAM_DOERS="<…>"`
   > - **⚠ Warnings:** `<skipped domains (no v1 archetype), validator unavailable, hollow validate…>`
   >
   > **Confirm or correct any line.** Next: SCAFFOLD (copy core + place these + render templates).

   **Corrections go upstream, not into the staged output.** If the operator corrects a value, write
   the fix back into `.team/.bootstrap/findings.json` (re-stamp `generated_at`) — or into the PROBE
   heuristic / `reference/derive-mapping.md` if the mapping itself was wrong — then **re-run DERIVE
   Steps 2–5** to regenerate the staged config + doers deterministically. Never hand-edit
   `.bootstrap/derived/*`: that would drift the output from findings + the mapping (the very thing the
   dogfood guards). The staged files are always a pure function of findings.

---

### DERIVE acceptance (incl. the dogfood)

- `.team/.bootstrap/derived/autoteam.config.sh` parses (`bash -n`) and contains every `render.sh` KEY
  exactly once; staged doers have 0 unfilled `{{` placeholders.
- **Dogfood** (`test/dogfood-scaffold.sh`, from the checked-in `test/fixtures/example-findings.json`):
  the derived config's scalars are deterministic from the findings; the http probe body references the
  `probe_hint` + every `healthy_pattern`; the deploy body runs the restart command (or `return 0` for
  `deploy:none`). Pass an armed repo's live `autoteam.config.sh` as arg 2 to also assert a byte-for-byte
  scalar match **except** `AUTOTEAM_DOERS` (archetype-named) and `AUTOTEAM_VALIDATOR_CMD`
  (`""`≡`codex exec -s read-only`). Any other mismatch ⇒ the mapping is wrong — fix it here.
- DERIVE wrote only under `.team/.bootstrap/derived/`; the rest of the target is untouched.
