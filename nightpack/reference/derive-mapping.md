# DERIVE mapping — findings.json → autoteam.config.sh

The **deterministic** core of the DERIVE stage. Every value in a generated `.team/autoteam.config.sh`
comes from a `findings.json` field by the rules below — no improvisation. `stages/derive.md` follows
this; `test/dogfood-scaffold.sh` implements exactly these rules as the reference oracle (so the prose
and the gate can't silently drift — both cite this file).

> Source of the output shape: `core/team/autoteam.config.example.sh` (every key + the example
> `autoteam_probe`/`autoteam_deploy` bodies). Source of the scalar key list: `core/team/render.sh`
> `KEYS` array.

---

## (a) Scalar map — `findings` field → config KEY

Every `render.sh` KEY is covered (1:1, deterministic):

| config KEY | findings source | transform |
|------------|-----------------|-----------|
| `AUTOTEAM_REPO` | `repo.root` | verbatim |
| `AUTOTEAM_BASE_BRANCH` | `repo.default_branch` | verbatim |
| `AUTOTEAM_RUN_TIMEOUT` | `run_timeout_seconds` (default `7200`) | as string |
| `AUTOTEAM_AUTOMERGE` | `automerge` (default `false`) | `true` → `1`, else `0` |
| `AUTOTEAM_PREPARE_CMD` | `prepare_cmd` (default empty) | verbatim |
| `AUTOTEAM_VALIDATE_LIGHT_CMD` | `validate_light_cmd` (default empty) | verbatim |
| `AUTOTEAM_VALIDATE_FULL_CMD` | `validate_full_cmd` (default empty) | verbatim |
| `AUTOTEAM_GATE_TIMEOUT` | `gate_timeout_seconds` (default `3600`) | as string |
| `AUTOTEAM_FIX_ROUNDS` | `fix_rounds` (default `3`) | as string |
| `AUTOTEAM_PACKET` | `review_packet` (default `true`) | `false` → `0`, else `1` |
| `AUTOTEAM_HOLDOUT` | `holdout` (default `false`) | `true` → `1`, else `0` |
| `AUTOTEAM_HOLDOUT_CMD` | `holdout_cmd` (default empty) | verbatim |
| `AUTOTEAM_LIGHT_PATHS` | `light_paths[]` (default empty) | space-joined |
| `AUTOTEAM_LIGHT_MAX_LINES` | `light_max_lines` (default `150`) | as string |
| `AUTOTEAM_MAX_DIFF_LINES` | `max_diff_lines` (default `400`) | as string |
| `AUTOTEAM_SENSITIVE_PATHS` | `sensitive_paths` (default: the value in `autoteam.config.example.sh`) | verbatim, single-quoted |
| `AUTOTEAM_GATE_PATHS` | `gate_paths[]` (default empty) | space-joined |
| `AUTOTEAM_PATH_PREPEND` | `path_prepend` | verbatim (may be `""`) |
| `AUTOTEAM_MODEL` | `model` (default `opus`) | verbatim |
| `AUTOTEAM_MAX_TURNS` | `max_turns` (default `400`) | as string |
| `AUTOTEAM_COOLDOWN_SECONDS` | `cooldown_seconds` (default `18000`) | as string |
| `AUTOTEAM_BACKLOG_LABEL` | `labels.backlog` | verbatim (already namespaced by INVENTORY if collision) |
| `AUTOTEAM_HUMAN_LABEL` | `labels.human` | verbatim |
| `AUTOTEAM_PAUSE_LABEL` | `labels.pause` | verbatim |
| `AUTOTEAM_K` | `k` (default `3`) | as string |
| `AUTOTEAM_WORKTREE_PREFIX` | `worktree_prefix` | verbatim |
| `AUTOTEAM_DOERS` | `domains[]` | the generated doer names, space-joined (see (d)) |
| `AUTOTEAM_VALIDATE_CMD` | `validate_cmd` | verbatim (never empty — PROBE guarantees a value/placeholder) |
| `AUTOTEAM_VALIDATOR_CMD` | `inventory.validator.resolved_cmd` | verbatim; **empty string = core default** (`codex exec -s read-only` via `codex_review.sh`). `""` and `"codex exec -s read-only"` are semantically equal. |
| `AUTOTEAM_DEPLOY_HINT` | `deploy.cmd` | verbatim (empty when `deploy.kind:none`) |
| `AUTOTEAM_PROTECTED_PATHS` | `protected_paths[]` | join with ` · ` |
| `AUTOTEAM_HUMAN_REQUIRED_CLASSES` | `human_required_classes` | verbatim (already a ` · `-joined string in findings) |

Quoting: scalar values are emitted as `KEY="value"`, except `AUTOTEAM_SENSITIVE_PATHS`, `AUTOTEAM_PROTECTED_PATHS` and
`AUTOTEAM_HUMAN_REQUIRED_CLASSES` which use single quotes `KEY='…'` (they contain `·`, `/`, spaces and
no expansion is wanted) — matching `autoteam.config.example.sh`.

**Escaping (mandatory — the value can be arbitrary repo prose):** before emitting,
- double-quoted values: escape `\`, `"`, `` ` ``, and `$` (so a path/command with `$`, a backtick, or a
  quote can't expand or break the assignment);
- single-quoted values: replace every `'` with `'\''` (the only sequence single quotes can't contain) —
  so an apostrophe in a protected path or human-required class (e.g. `don't`) stays literal.

`bash -n` the generated config afterwards (the DERIVE validity gate) — a value that still breaks parsing
fails loudly here, never reaches SCAFFOLD.

---

## (b) `health.kind` → `autoteam_probe()` body

The probe echoes a **failure reason** (empty string = healthy). One template per enum value; fill from
`health.probe_hint` and `health.healthy_patterns[]`.

**Escaping (same rule as scalars):** interpolate `probe_hint` into double-quoted contexts with `\ " $ \``
escaped, and `systemd`/`docker` selectors quoted (`"<probe_hint>"`); interpolate each `healthy_pattern`
into the single-quoted `grep -q '…'` arg with `'` → `'\''`. **Exception:** a `ci` `probe_hint` is a
multi-flag `gh run list` selector and is intentionally left **unquoted/word-split** (operator-confirmed
config at the PROBE gate, like `AUTOTEAM_VALIDATOR_CMD`). The failure *message* never interpolates a raw
pattern (patterns routinely contain `"`).

**`http`** — `probe_hint` is the URL; one `grep` per `healthy_patterns[]` entry:
```bash
autoteam_probe() {
	local f="" H
	if H=$(curl -fsS --max-time 8 "<probe_hint>" 2>/dev/null); then
		echo "$H" | grep -q '<pattern_1>' || f="health check failed: $H"
		echo "$H" | grep -q '<pattern_2>' || f="${f:+$f; }health pattern missing"
	else
		f="<probe_hint> unreachable"
	fi
	echo "$f"
}
```
(If `healthy_patterns` is empty, drop the grep lines and treat a 2xx as healthy.) Each pattern is
single-quoted in the `grep -q` arg (patterns routinely contain `"` — e.g. `"status":"ok"`); the
failure *message* stays generic and never interpolates the pattern, so a pattern with quotes can't
break the generated bash. The generator in `test/dogfood-scaffold.sh` emits exactly this.

**`systemd`** — `probe_hint` is the unit name (quoted + escaped):
```bash
autoteam_probe() {
	local f=""
	systemctl is-active --quiet "<probe_hint>" || f="<probe_hint> not active"
	echo "$f"
}
```

**`docker`** — `probe_hint` is the container name (quoted + escaped):
```bash
autoteam_probe() {
	local f=""
	[ "$(docker inspect -f '{{.State.Health.Status}}' "<probe_hint>" 2>/dev/null)" = "healthy" ] \
		|| f="<probe_hint> container not healthy"
	echo "$f"
}
```

**`ci`** — `probe_hint` is the `gh run list` selector (e.g. `--workflow ci.yml --branch main`):
```bash
autoteam_probe() {
	local f="" S
	S=$(gh run list <probe_hint> --limit 1 --json conclusion --jq '.[0].conclusion' 2>/dev/null)
	[ "$S" = "success" ] || f="latest CI run not green: ${S:-unknown}"
	echo "$f"
}
```

**`none`** — always healthy:
```bash
autoteam_probe() {
	echo ""   # no health signal recorded — sentinel treats the service as always healthy
}
```

> The dogfood asserts the **semantics** of the http probe (it references `probe_hint` + every
> `healthy_pattern`), not a byte match against a hand-merged live probe (a real repo may hand-tune a
> richer probe — e.g. also checking a systemd unit — that the single-kind schema doesn't express).

---

## (c) `deploy.kind` → `autoteam_deploy()` body

Runs the post-merge deploy; nonzero = failed.

| kind | body |
|------|------|
| `systemd` / `compose` / `procfile` | the `deploy.cmd` string, made non-interactive: if it begins with `sudo ` (and not already `sudo -n`), insert `-n` → `sudo -n …` (so cron never blocks on a password) |
| `none` | `return 0`   (a merge is live with no restart) |

```bash
# systemd, deploy.cmd="sudo systemctl restart your-service"
autoteam_deploy() { sudo -n systemctl restart your-service; }

# none
autoteam_deploy() { return 0; }
```

---

## (d) Doers — `domains[]` → doer adapters

For each entry in `findings.domains` (`backend | frontend | infra | docs | data`):
1. Pick `core/doer-archetypes/<domain>.md`. **All five domain archetypes ship**
   (`backend`/`frontend`/`infra`/`docs`/`data`); a domain with no shipped archetype (only an
   out-of-enum/unknown domain) → **emit a loud `notes[]`/summary warning and SKIP it**. Never silently
   drop it; never invent a freehand doer.
2. Name it `<domain>-engineer` (or a repo-suitable name).
3. Fill the archetype `{{PLACEHOLDER}}`s from the matching `stacks[]` entry (the stack whose domain
   this is) + repo-wide facts:

   | placeholder | source |
   |-------------|--------|
   | `{{DOER_NAME}}` | the chosen doer name (`<domain>-engineer`) — also the `AUTOTEAM_DOERS` entry |
   | `{{AUTOTEAM_WORKTREE_PREFIX}}` | `worktree_prefix` |
   | `{{STACK_ROOT}}` | the matched `stacks[].root` |
   | `{{TEST_CMD}}` | the matched `stacks[].test` (→ `: # none configured` — a shell no-op — if null) |
   | `{{LINT_CMD}}` | the matched `stacks[].lint` |
   | `{{TYPECHECK_CMD}}` | the matched `stacks[].typecheck` |
   | `{{VALIDATE_CMD}}` | `validate_cmd` |
   | `{{PROTECTED_PATHS}}` | `protected_paths[]` joined ` · ` |
   | `{{HUMAN_REQUIRED_CLASSES}}` | `human_required_classes` |

4. `AUTOTEAM_DOERS` = the space-joined list of the names actually generated (skipped domains excluded).

Domain→stack matching: `backend`→a server/API stack (python/node/go/...), `frontend`→a web stack
(node/typescript with a UI build). If several stacks fit, use the one INVENTORY associated with the
domain; if ambiguous, the first matching stack + a `notes[]` line.

`infra`/`docs`/`data` are **cross-cutting** — they span the repo rather than mapping to a single
language stack. For these: `{{STACK_ROOT}}` = `.` (repo root) and the per-stack
`{{TEST_CMD}}`/`{{LINT_CMD}}`/`{{TYPECHECK_CMD}}` render as the `: # none configured` shell no-op; the
doer gates on the composite `{{VALIDATE_CMD}}` (its archetype prose names the domain-specific extra
checks — `terraform validate`/`docker build`, `mkdocs build`/link-check, migration up-then-down — as
suggestions, not templated commands). The reference-oracle generator
(`test/dogfood-scaffold.sh` `match_stack`) implements exactly this: `infra`/`docs`/`data` → `{root:"."}`.

---

## Validity gate (DERIVE, before staging)

- `bash -n` the generated `autoteam.config.sh` — a body that doesn't parse fails at DERIVE, never
  reaches SCAFFOLD.
- Assert every `render.sh` KEY is present exactly once.
- `AUTOTEAM_VALIDATE_CMD` non-empty (PROBE guarantees it).
- If `inventory.validator.available:false`, carry the `notes[]` warning forward (ARM blocks later).
