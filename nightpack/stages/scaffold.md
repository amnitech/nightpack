# Stage 4 — SCAFFOLD

**Goal:** write a complete, un-armed `.team/` into the target from the DERIVE staging area — copy the
portable core, place the generated config + doers, render the playbook/contract templates, install only
the *missing* generic agents — then STOP **before** ARM (no labels, no cron, no dispatch).

**Reads:** `.team/.bootstrap/derived/` (DERIVE output: `autoteam.config.sh` + `agents/*.md`),
`.team/.bootstrap/findings.json` (`inventory.agents_missing`/`agents_present`), `core/` (the vendored
machinery + `core/MANIFEST.md`).
**Writes (target repo):** `.team/` (core scripts, config, rendered playbook/contract, journal,
`.gitignore`), `.claude/agents/` (missing generic agents + generated doers), and — if `core/skills/`
is present — `.claude/skills/` (bundled skills, rendered per repo), `knowledge/` + `scripts/knowledge/`,
and one hook in `.claude/settings.json`.
**Hard rule:** **idempotent, never clobber.** An existing `.team/autoteam.config.sh` or an
already-present agent is never overwritten — refuse or back up, and never touch `agents_present`. A
write that can't proceed (e.g. a root-owned `.claude/agents/`) is surfaced loudly with the exact
remedy, never failed silently.

---

## Step 1 — Pre-flight (idempotency)

```bash
# "already scaffolded" if ANY core artifact is present — not just the config
for f in autoteam.config.sh run_orchestrator.sh run_sentinel.sh orchestrator.md README.md; do
  test -e ".team/$f" && echo "EXISTS: .team/$f"
done
```
If **any** of those exist → **STOP**: "already scaffolded; re-deploy is not in scope (Phase 5+). Back
up & re-run only if you intend to re-scaffold." (Or, on operator request, move the whole `.team/` to
`.team.bak-<ts>/` + note it — never partially overwrite a live `.team/`.) Confirm
`.team/.bootstrap/derived/` exists (DERIVE ran); if not, run `stages/derive.md` first.

Every copy in the steps below is **copy-if-absent**: if a destination file already exists it is left
untouched (or backed up to `<file>.bak` on operator request) and noted — never silently overwritten.

## Step 2 — Copy the portable core → `.team/`

Copy these `core/team/` files into the target `.team/` (**preserve exec bits**):
`run_orchestrator.sh`, `run_sentinel.sh`, `gate_runner.sh`, `lane.sh`, `codex_review.sh`, `merge_pr.sh`,
`deploy.sh`, `pr_overlap.sh`, `holdout.sh`, `render.sh`, `fix_prompt.md`, `packet_prompt.md`, `orchestrator.md.tmpl`, `README.md.tmpl`. Do NOT copy `autoteam.config.example.sh` (the example) into a live deploy.

## Step 3 — Place the generated config + doers

- Copy-if-absent (re-check at the write point, not just in Step 1's preflight):
  ```bash
  if [ -e .team/autoteam.config.sh ]; then
    echo "REFUSE: .team/autoteam.config.sh exists — not overwriting (see Step 1)"; exit 1
  fi
  cp .team/.bootstrap/derived/autoteam.config.sh .team/autoteam.config.sh && bash -n .team/autoteam.config.sh
  ```
- The generated doers go to `.claude/agents/` in Step 5 (also copy-if-absent).

## Step 4 — Render the templates → live files

Run the **just-copied** `.team/render.sh` (it sources the new `.team/autoteam.config.sh`):
```bash
.team/render.sh .team/orchestrator.md.tmpl --out .team/orchestrator.md
.team/render.sh .team/README.md.tmpl       --out .team/README.md
grep -RIn '{{AUTOTEAM_' .team/orchestrator.md .team/README.md   # → MUST be empty (0 unrendered tokens)
```
Any leftover `{{AUTOTEAM_*}}` token ⇒ a missing config KEY — fix DERIVE, do not hand-edit the output.

## Step 5 — Agents: install missing generic, place doers (never clobber)

- For each `findings.inventory.agents_missing` → copy `core/agents/<name>.md` →
  `.claude/agents/<name>.md` **only if absent**. **Never** touch `agents_present`
  (reuse-beats-regenerate).
- Place the generated doers **one file at a time, copy-if-absent**: for each
  `.team/.bootstrap/derived/agents/<name>.md`, if `.claude/agents/<name>.md` already exists, do NOT
  overwrite it — skip + note it (or back up on operator request). A bare
  `cp …/derived/agents/*.md .claude/agents/` is **forbidden** (it would clobber a present
  `backend-engineer.md`/`frontend-engineer.md`).
- **Ownership guard:** if `.claude/agents/` is not writable (it is `root:root` in some repos), do NOT
  fail silently — emit the exact remedy:
  > `.claude/agents/` is root-owned; re-run the agent copy with `sudo`, or `sudo chown -R $USER .claude/agents`.

## Step 6 — Journal + gitignore

```bash
mkdir -p .team/journal && touch .team/journal/.gitkeep
```
Write `.team/.gitignore` with:
```
.cooldown
.*.lock
PAUSE
.bootstrap/
journal/*.log
journal/approvals/
journal/tested/
journal/gates/
```

## Step 7 — Install the knowledge bundle and the skills

```bash
<skill>/core/install_core.sh . knowledge skills
```

It copies only what is absent, fills dev-workflow from `.team/.bootstrap/findings.json`, adds one hook
to `.claude/settings.json`, and reports what it kept. Relay every `PROBLEM:` and `NOTE:` line. If the
operator does not want a knowledge bundle, pass `skills` alone: everything else works without it.

## Step 8 — Present the tree + STOP (before ARM)

Show the written tree and a "what changed" summary, then **STOP**:

> **SCAFFOLD complete for `<repo.name>`** — `.team/` written, core copied, templates rendered
> (0 unresolved tokens), `<N>` agents installed (missing only), `<M>` doers placed`<, skills installed>`.
> **Next: DRY-RUN (`stages/dry-run.md`) → ARM (`stages/arm.md`)** — calibrate the gate (run
> `validate_cmd`, never merge), then seed labels, install cron, kill-switch confirm. **No labels, no
> cron, no dispatch were created.**

---

### SCAFFOLD acceptance (incl. the dogfood)

- A fresh scaffold writes `.team/{run_orchestrator.sh,run_sentinel.sh,gate_runner.sh,lane.sh,codex_review.sh,
  merge_pr.sh,deploy.sh,pr_overlap.sh,holdout.sh,render.sh,fix_prompt.md,packet_prompt.md,autoteam.config.sh,orchestrator.md,README.md}` + `.team/journal/.gitkeep` + `.team/.gitignore`;
  `orchestrator.md`/`README.md` have **0** unrendered `{{AUTOTEAM_*}}` tokens.
- Only `inventory.agents_missing` are installed; `agents_present` are byte-untouched; generated doers
  land in `.claude/agents/`.
- Re-running on a populated `.team/` **refuses/backs up** — no clobber.
- **Dogfood** (`test/dogfood-scaffold.sh`): scaffolds into a scratch dir (never the live `.team/`),
  renders, and asserts 0 unresolved tokens + the config checks from "DERIVE acceptance".
- STOP reached before any label/cron/dispatch side effect.
