# PROBE heuristics — stack marker → command chain

Lookup table the PROBE stage applies after `codebase-explorer` reports what's in the repo. Maps a
**stack marker file** to candidate `test` / `lint` / `typecheck` / `build` commands. The output of
each row feeds `stacks[]` in `findings.json`; the ordered union feeds `validate_cmd`.

> **Read the file, don't assume.** A marker tells you the ecosystem; the *actual* command must be
> confirmed from that file's contents (scripts, configured tools) or — stronger — from CI. Record
> the source of every command (`manifest:line`, `Makefile:target`, `.github/workflows/x.yml:job`)
> in the stack entry so the confirm-or-correct GATE is auditable. If a slot has no real command,
> record `null` and add a `notes[]` warning — never invent one.

## Precedence (strongest signal wins)

```
CI workflow commands  >  explicit Makefile/Taskfile target  >  package-manifest script  >  stack default
```

**CI config is authoritative.** What the repo's CI actually runs on PRs is what the merge gate
should run — it's the contract the repo already trusts. Prefer it over inferred defaults whenever a
workflow file exists. Look in `.github/workflows/*.yml` (GitHub Actions), `.gitlab-ci.yml`,
`circleci/config.yml`, `azure-pipelines.yml`. Extract the real `run:` / script lines for the
test/lint/build jobs; those become the per-stack commands verbatim.

## Stack table

| Marker file(s) | test | lint | typecheck | build |
|---|---|---|---|---|
| `package.json` | `npm test` if `scripts.test` set; else the configured runner (`vitest run` / `jest`) | `npm run lint` if `scripts.lint`; else `eslint .` if eslint configured | `tsc --noEmit` **iff** `tsconfig.json` present | `npm run build` if `scripts.build` |
| `pyproject.toml` / `setup.cfg` / `tox.ini` / `pytest.ini` | `pytest` (honour markers/paths in config; e.g. `-m 'not live'`) | `ruff check .` if `[tool.ruff]`/`ruff` dep; else `flake8` if configured | `mypy .` or `pyright` **iff** configured (`[tool.mypy]`/`mypyrc`/`pyrightconfig.json`) | usually none; `python -m build` only if it's a packaged lib |
| `go.mod` | `go test ./...` | `golangci-lint run` if configured; else `go vet ./...` | (compiler is the type-checker) | `go build ./...` |
| `Cargo.toml` | `cargo test` | `cargo clippy` | (compiler) | `cargo build` |
| `Gemfile` | `bundle exec rspec` if `spec/`; else `bundle exec rake test` | `bundle exec rubocop` if configured | — | — |
| `pom.xml` / `build.gradle(.kts)` | `mvn test` / `./gradlew test` | `mvn checkstyle:check` / `./gradlew check` | (compiler) | `mvn package` / `./gradlew build` |
| `composer.json` (PHP) | `composer test` or `vendor/bin/phpunit` | `vendor/bin/phpcs` / `vendor/bin/php-cs-fixer` | `vendor/bin/phpstan` / `psalm` if configured | — |
| `*.csproj` / `*.sln` (.NET) | `dotnet test` | `dotnet format --verify-no-changes` | (compiler) | `dotnet build` |
| `mix.exs` (Elixir) | `mix test` | `mix credo` if configured | `mix dialyzer` if configured | `mix compile` |

### Override markers (take precedence over stack defaults above)

| Marker | Use |
|---|---|
| `Makefile` | If it has explicit `test` / `lint` / `build` / `check` targets, prefer `make test` etc. over the stack default — the maintainer codified the canonical command. |
| `Taskfile.yml` (go-task) / `justfile` | Same: prefer `task test` / `just test` when the target exists. |
| A repo task-runner skill/command (e.g. a `/validate`) | If the repo already bundles a single composite command that runs the whole gate, prefer it wholesale (see "Composite command" below). |

## Composing `validate_cmd`

After resolving each stack's slots, build `validate_cmd` as the **ordered chain** of:

```
lint  →  typecheck  →  unit-test (not-live / fast subset)  →  build
```

across all stacks (monorepo → chain every stack's commands; one entry per non-null slot). Join with
`&&` so the gate fails fast on the first red lane. Drop `null` slots (and note them).

**Composite-command shortcut.** If the repo already exposes a single command that runs the whole
chain — a Make target (`make ci` / `make check`), a script, or a project slash-command (a
`/validate`-style command that wraps lint + typecheck + test + build) — record **that** as
`validate_cmd` and still populate per-stack slots in `stacks[]` for visibility. The composite is what
the gate runs; the slots document what it covers.

### Example reference (the bundled dogfood fixture)

`test/fixtures/example-findings.json` captures a representative PROBE output for a fictional
`example-service` (Python API + TypeScript web app + infra). It resolves:
- `stacks[]`: a `python` entry (`api`, `pyproject.toml` → test `python -m pytest tests/ -q`, lint
  `ruff check .`, **no typecheck** — a null slot, on purpose) and a `typescript` entry (`web`,
  `package.json` → test `npx vitest run`, lint `npm run lint`, typecheck `npx tsc --noEmit`, build
  `npm run build`).
- `validate_cmd`: **`make ci`** (the repo's composite command — the shortcut above; it wraps the
  per-stack chain). Recording the expanded `ruff … && tsc --noEmit && pytest … && npm run build`
  chain is also acceptable.

## Health & deploy hints (PROBE steps 5–6, summarized here for one-stop reference)

**Health signal** (`health.kind`), in priority order:
1. `http` — an HTTP health route. Grep routers for `/health`, `/healthz`, `/readyz`, `/ping`,
   `actuator/health`. Record the URL/`probe_hint` and `healthy_patterns` (substrings that prove
   health, e.g. `"status":"ok"`, a dependency check like `"db":true`).
2. `systemd` — a unit file (`*.service`, or a documented `systemctl … <unit>`). Probe = `systemctl
   is-active --quiet <unit>`.
3. `docker` — a `HEALTHCHECK` in `Dockerfile` / `healthcheck:` in `docker-compose.yml`.
4. `ci` — no service health; fall back to "post-merge: is `main`'s latest CI run green?"
   (`gh run list`). Record `kind:ci`.
5. `none` — genuinely no signal. Record `kind:none` + a `notes[]` line. **Do not fabricate a probe.**
   (Example fixture = `http`: `:8080/healthz` with patterns `"status":"ok"` + `"db":true`.)

**Deploy mechanism** (`deploy.kind` + `cmd`):
- `systemd` → `sudo systemctl restart <unit>` (example: `sudo systemctl restart example-service`).
- `compose` → `docker compose up -d --build <svc>`.
- `procfile` / PaaS → the platform's release/restart hook.
- `none` → record `none`; a merge is "live" without a restart (static site / library / CI-publish).
