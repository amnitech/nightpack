# Stage 1 — PROBE

**Goal:** read the target repo and produce the *ground-truth toolchain facts* every later stage
builds on. Output: the `repo` / `stacks` / `validate_cmd` / `health` / `deploy` / `protected_paths`
/ `worktree_prefix` + runtime-default sections of `.team/.bootstrap/findings.json`, then a
confirm-or-correct GATE.

**Reads:** `reference/probe-heuristics.md` (stack → command table; precedence rules), `schema/findings.schema.json` (output shape).
**Writes (target repo):** only `.team/.bootstrap/findings.json`.
**Hard rule:** read the repo's *actual* files / CI — never assume a stack or fabricate a command. A
missing slot is `null` + a loud `notes[]` entry, not a guess. This is the upstream of the whole
installer; a wrong guess here propagates into DERIVE.

---

## Step 1 — GUARD + repo identity

```bash
git rev-parse --show-toplevel        # -> repo.root ; fail => stop (see SKILL.md GUARD)
gh auth status                       # must be OK => repo.gh_auth=true ; fail => stop
git symbolic-ref refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@'   # -> default_branch
gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null   # -> repo.name (fallback: basename of root)
```

Set `repo.git_host` = `github` (the only wired host; if the remote is clearly gitlab/bitbucket,
record it but add a `notes[]` line that v1 supports GitHub only and the loop won't arm). If
`default_branch` can't be resolved, fall back to `main` and note it.

## Step 2 — Detect stacks (codebase-explorer)

Launch the `codebase-explorer` agent (mirror `dev-workflow/cookbooks/prd.md` agent-launch blocks):

```
Find, in THIS repo, the project's toolchain. Return file:line + exact command strings — do not guess.

LOCATE:
1. Every language-stack marker file and its directory: package.json, pyproject.toml / setup.cfg /
   tox.ini / pytest.ini, go.mod, Cargo.toml, Gemfile, pom.xml / build.gradle, composer.json,
   *.csproj/*.sln, mix.exs. Note the project root of each (monorepo => several).
2. For each: the actual test / lint / typecheck / build commands — read package.json "scripts",
   pyproject [tool.*] sections (ruff/mypy/pytest config), Makefile/Taskfile/justfile targets,
   and any repo task-runner or composite command (a Makefile `check`/`ci` target, or a script).
3. CI workflow files (.github/workflows/*.yml, .gitlab-ci.yml, circleci, azure-pipelines) and the
   exact `run:`/script lines of their test/lint/build jobs — this is the authoritative command source.
4. Health signal: any HTTP health route (grep for /health, /healthz, /readyz, /ping, actuator/health),
   systemd unit (*.service / documented systemctl), Docker HEALTHCHECK / compose healthcheck.
5. Deploy mechanism: systemd unit, docker-compose, Procfile/PaaS release hook, or none.
6. Sensitive/vendored paths: .env*, secrets/credential files, vendored or read-only reference dirs,
   the repo's own agent-instructions file (CLAUDE.md / AGENTS.md / .cursorrules).
7. Existing .claude/agents/ files and any repo skills/slash-commands.

Return: per finding, the file:line (or CI job) and the literal command/string. Flag anything absent.
```

If `codebase-explorer` is itself missing from the target (INVENTORY will confirm), fall back to
direct `Glob`/`Grep`/`Read` heuristic scans for the same markers — do not skip the detection.

## Step 3 — Map stacks → commands (heuristics + precedence)

For each detected stack, apply `reference/probe-heuristics.md`. **Confirm every command from the
file's real contents or CI** — the marker only names the ecosystem. Honour precedence:
`CI > Makefile/Taskfile target > package-manifest script > stack default`. Populate each
`stacks[]` entry's `test`/`lint`/`typecheck`/`build` (or `null`) and record where each came from in
`sources` (`file:line` / CI job / `stack-default`). A `null` slot => add a `notes[]` warning.

## Step 4 — Compose `validate_cmd`

- If the repo exposes a single composite command that runs the whole gate (a `make ci`/`check`
  target or a script; never a slash-command: a script runs the gate, not a model) → use it as `validate_cmd` and set
  `validate_cmd_source` to `composite` (still fill `stacks[]` slots for visibility).
- Else assemble the ordered chain `lint → typecheck → test → build` across all stacks, joined with
  `&&` (drop `null` slots), `validate_cmd_source` = `chain` (or `ci` if lifted from a workflow).
- **`validate_cmd` must never be empty.** If no real command exists at all, set it to a clearly
  marked placeholder, add a loud `notes[]` warning ("hollow validate gate — Phase 5 DRY-RUN will
  fail until a real command is set"), and surface it at the GATE. A hollow gate is a tracked risk,
  not a silent pass.

- **`prepare_cmd`**: the gate runs in a fresh worktree, without anything gitignored. Name what must happen
  there first: dependencies (`npm ci`, `uv sync`), a test config the tests read. `''` if nothing. DRY-RUN
  proves it.
- **`validate_full_cmd`**: if the repo has slower suites (integration, end-to-end) that `validate_cmd` leaves
  out, propose them for risky changes only.

## Step 5 — Health signal

Resolve `health.kind` in priority order (see probe-heuristics "Health & deploy hints"):
`http` → `systemd` → `docker` → `ci` → `none`. Record `probe_hint` (the URL / unit / CI query) and,
for `http`, the `healthy_patterns` (substrings proving health, e.g. `"status":"ok"` plus a
dependency check). `health.kind:none` is **valid** — record it with a `notes[]` line; never
fabricate a probe.

## Step 6 — Deploy mechanism

Resolve `deploy.kind` (`systemd` / `compose` / `procfile` / `none`) and the `cmd` string. `none`
means a merge is live with no restart (static site / library / CI-publish) — record it.

## Step 7 — Worktree prefix + runtime defaults

- `worktree_prefix` = `<repo-dir-name>-team` (e.g. `your-repo` → `your-repo-team`).
- Defaults (operator can override at the GATE): `model` = `opus`, `max_turns` = `400`,
  `cooldown_seconds` = `18000`, `k` = `3`, `path_prepend` = the dir holding local tools like `codex`
  (commonly `~/.local/bin`; resolve `$(dirname "$(command -v codex)")` if present, else `''`).

## Step 8 — Protected paths + human-required classes

- `protected_paths`: start from the generic set — `.env*`, secrets/credential files, vendored or
  read-only reference dirs, the repo's agent-instructions file (its `CLAUDE.md`-equivalent), system
  crontab — and add repo-specific signals codebase-explorer surfaced (a config/secrets dir, a
  `reference/` tree). 
- `human_required_classes`: generic default — *auth · money/payments · destructive SQL (DROP/ALTER/
  rename columns) · secrets/.env · upstream API contract · file deletions · diff > ~400 lines* —
  tuned by repo signals: a payments/billing dir → keep money explicit; a `migrations/` dir → keep
  destructive-SQL explicit; an external-API client → keep upstream-contract.

## Step 9 — Write findings + GATE

1. Create `.team/.bootstrap/` if absent (the **only** write outside this dir is nothing — stay
   read-only on the rest of the target). Write `.team/.bootstrap/findings.json` with the sections
   above, `schema_version:1`, `stage_completed:"probe"`, and a `generated_at` UTC stamp.
2. **Validate it against the schema** before presenting:
   ```bash
   python3 -c "import json; json.load(open('.team/.bootstrap/findings.json'))"   # well-formed
   # if jsonschema is available, also:
   python3 -c "import json,jsonschema,sys; s=json.load(open('.claude/skills/nightpack/schema/findings.schema.json')); d=json.load(open('.team/.bootstrap/findings.json')); jsonschema.validate(d,s); print('schema OK')" 2>/dev/null || true
   ```
3. Present a concise summary and the **GATE** — do NOT proceed to write any config (that's Phase 4):

   > **PROBE findings for `<repo.name>`:**
   > - **Stacks:** `<lang@root>` … (per-stack test/lint/typecheck/build, with `null`s called out)
   > - **Validate command:** `<validate_cmd>` (source: `<composite|chain|ci>`)
   > - **Setup in a fresh worktree:** `<prepare_cmd or none>` · **heavier checks for risky changes:** `<validate_full_cmd or none>`
   > - **Health:** `<kind>` — `<probe_hint>` `<healthy_patterns>`
   > - **Deploy:** `<kind>` — `<cmd>`
   > - **Protected paths:** `<list>`
   > - **Worktree prefix / model / K:** `<…>`
   > - **⚠ Warnings:** `<notes[]>` (null slots, health:none, host caveats — surfaced loudly)
   >
   > **Confirm or correct any line.** Next: INVENTORY (reuse-vs-generate). DERIVE+SCAFFOLD that
   > write the config are Phase 4.

   Wait for the operator's confirm/correction; apply corrections back into `findings.json` (re-stamp
   `generated_at`) before INVENTORY runs.

---

### PROBE acceptance

- `findings.json` exists and is schema-valid.
- Every resolved value traces to real evidence in the repo (a manifest, a CI workflow, a health
  route, a unit file) — not a guess. The bundled `test/fixtures/example-findings.json` shows the
  expected shape: a real `validate_cmd` (or a `hollow_validate` flag if none exists), a `health.kind`
  + `probe_hint` + `healthy_patterns` (or `health:none`), a `deploy.cmd` (or `deploy:none`),
  `protected_paths`, and `worktree_prefix`=`<repo-dir>-team`. If a value can't be grounded, fix the
  heuristic here — never with a downstream override.
- Every gap (null slot / health:none / non-github host) appears in both `notes[]` and the summary.
