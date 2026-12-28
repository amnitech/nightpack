# Reference — the going-live recipe (ARM + DRY-RUN)

The deterministic lookup the Phase-5 stages (`stages/dry-run.md`, `stages/arm.md`) and the test
(`test/arm-killswitch.sh`) cite verbatim. Three sections: **(a)** the label seed set, **(b)** the
crontab lines + the append-if-absent install, **(c)** the kill-switch verify + the pre-flight blocks.

Everything here is **idempotent, reversible, and print-first** — re-running ARM is a no-op, and no
destructive op runs without a `--print` dry mode first. No new *core* runtime is introduced: ARM
installs the already-vendored `run_orchestrator.sh` / `run_sentinel.sh` on cron (see
`core/MANIFEST.md`).

---

## (a) Label seed set

Read the resolved labels from `findings.labels` — they are already namespaced upstream when
`labels.collision` is true (INVENTORY sets `labels.namespace` and the resolved
`labels.{backlog,human,pause}`), so ARM consumes them **verbatim** (never re-derives the collision
decision — that is upstream in INVENTORY).

| Label | Source | Default (no collision) | Role |
|-------|--------|------------------------|------|
| backlog | `findings.labels.backlog` | `team-auto` | the orchestrator's work queue (`gh issue list --label …`) |
| human   | `findings.labels.human`   | `human-required` | never auto-merged; waits for a human |
| pause   | `findings.labels.pause`   | `paused` | issue-level skip (distinct from the `.team/PAUSE` kill-switch) |
| `P0`    | fixed priority | `P0` | priority ordering (`P0`→`P3`) the playbook picks by |
| `P1`    | fixed priority | `P1` | |
| `P2`    | fixed priority | `P2` | |
| `P3`    | fixed priority | `P3` | |

These are exactly the labels the contract + playbook reference (`README.md.tmpl` backlog/human/pause +
`P0`→`P3`; `orchestrator.md.tmpl` PICK by `P0`→`P3`). The seed set must cover all seven.

**Collision rule.** When `labels.collision` is true the three scheme labels arrive **already
namespaced** in `findings.labels.{backlog,human,pause}` (e.g. `autoteam:team-auto`) — seed those
resolved strings, never the bare defaults, so a repo that already uses `team-auto`/`paused` for
something else is left untouched. The `P0`–`P3` priorities are conventional and seeded as-is; if a
repo already uses `P0`–`P3` with a different meaning that is a `notes[]` warning surfaced at INVENTORY,
not an ARM-time re-derivation.

**Seed (collision-aware, skip-if-exists).** `gh label create … || true` makes each create a no-op when
the label already exists — so re-running ARM never errors and never clobbers an existing label's
color/description:

```bash
# BACKLOG/HUMAN/PAUSE come from findings.labels.{backlog,human,pause} (namespaced if collision)
for spec in \
  "$BACKLOG|0E8A16|autoteam backlog — orchestrator work queue" \
  "$HUMAN|D93F0B|autoteam — never auto-merge; human review required" \
  "$PAUSE|FBCA04|autoteam — orchestrator skips this issue" \
  "P0|B60205|priority 0 — highest" \
  "P1|D93F0B|priority 1" \
  "P2|FBCA04|priority 2" \
  "P3|0E8A16|priority 3 — lowest"; do
  name="${spec%%|*}"; rest="${spec#*|}"; color="${rest%%|*}"; desc="${rest#*|}"
  gh label create "$name" --color "$color" --description "$desc" 2>/dev/null || true
done
```

> `gh label create … || true` is the skip-if-exists idiom (a second create on an existing label exits
> nonzero with "already exists"; `|| true` swallows only that benign case). Colors/descriptions are
> conventional, not load-bearing — an existing label keeps its own.

---

## (b) Crontab lines + append-if-absent install

**The exact lines** (mirror these verbatim — `<REPO>` is the *only* variable; it is
`findings.repo.root` / `$AUTOTEAM_REPO`):

```cron
0 * * * * <REPO>/.team/run_orchestrator.sh >> <REPO>/.team/journal/cron-orchestrator.log 2>&1
*/15 * * * * <REPO>/.team/run_sentinel.sh   >> <REPO>/.team/journal/cron-sentinel.log 2>&1
```

- orchestrator: **hourly** (`0 * * * *`) — one batch iteration per wake.
- sentinel: **every 15 min** (`*/15 * * * *`) — the cheap health watchdog.
- Both redirect `>> …/.team/journal/<name>.log 2>&1`.
- The scripts self-fix cron's PATH (`export PATH="$AUTOTEAM_PATH_PREPEND:$PATH"`,
  `run_orchestrator.sh:20`, `run_sentinel.sh:16`) so the crontab line itself needs no PATH preamble;
  the LLM key still must be present in the cron environment (see (c)).

**Append-if-absent install** (idempotent; never clobbers other crontab entries; `--print` dry mode):

```bash
ORCH_LINE="0 * * * * $REPO/.team/run_orchestrator.sh >> $REPO/.team/journal/cron-orchestrator.log 2>&1"
SENT_LINE="*/15 * * * * $REPO/.team/run_sentinel.sh >> $REPO/.team/journal/cron-sentinel.log 2>&1"

cur="$(crontab -l 2>/dev/null || true)"      # current crontab ('' if none — not an error)
add=""
# Guard on the REPO-SPECIFIC path, not the bare basename: a host already running another repo's
# autoteam loop (a second deploy / a fleet host) has `run_orchestrator.sh` in cron for a DIFFERENT
# $REPO — keying on the basename would false-match it and silently skip installing THIS repo's lines.
grep -qF "$REPO/.team/run_orchestrator.sh" <<<"$cur" || add+="$ORCH_LINE"$'\n'
grep -qF "$REPO/.team/run_sentinel.sh"     <<<"$cur" || add+="$SENT_LINE"$'\n'

if [ -z "$add" ]; then
  echo "cron already installed — no-op"
elif [ "${1:-}" = "--print" ]; then
  printf 'WOULD INSTALL (--print, nothing written):\n%s' "$add"   # dry mode: show, don't install
else
  printf '%s\n%s' "$cur" "$add" | crontab -                       # append; existing lines preserved
fi
```

- The `grep -qF` guards key on the **repo-specific path** (`$REPO/.team/run_orchestrator.sh` /
  `…/run_sentinel.sh`), so a line is added at most once **per repo** regardless of the redirect — the
  second ARM run on the *same* repo adds nothing, while a *second repo's* deploy on a host that already
  runs another autoteam loop still installs its own lines (keying on the bare basename would
  false-match the other repo and silently skip this one).
- `crontab -l` returning nonzero (no crontab yet) is handled by `|| true`; never `crontab -r`.
- **Always show `--print` first.** Present the exact lines, then install on operator confirm.

---

## (c) Kill-switch verify + pre-flight blocks

**Kill-switch verify** (the one deterministic safety ARM proves *before* declaring live):

```bash
touch "$REPO/.team/PAUSE"
"$REPO/.team/run_orchestrator.sh"; rc=$?          # must exit 0, log PAUSED, dispatch nothing
if [ "$rc" = 0 ] && grep -q 'PAUSED' "$REPO/.team/journal/cron-orchestrator.log"; then
  echo "KILL-SWITCH OK: a wake with .team/PAUSE halts (exit 0, PAUSED, no dispatch)"
else
  echo "KILL-SWITCH FAILED — do NOT arm"; rm -f "$REPO/.team/PAUSE"; exit 1
fi
rm -f "$REPO/.team/PAUSE"                          # clear it so the first real wake runs
```

This exercises the real `run_orchestrator.sh:28-30` PAUSE branch: the check precedes the `claude -p`
dispatch (`:72`), so a paused wake exits 0 having invoked nothing. **If this fails, ARM must STOP
loudly and must NOT leave cron installed** — a loop whose kill-switch doesn't halt is more dangerous
than no loop. (`test/arm-killswitch.sh` proves this same property hermetically off the live host.)

**Pre-flight blocks** (fail closed — ARM/DRY-RUN refuse, never compensate downstream):

| Condition | Check | Action |
|-----------|-------|--------|
| validator unresolvable | `inventory.validator.available == false`, or `command -v "$AUTOTEAM_VALIDATOR_BIN"` fails | **BLOCK**: required-lane rule (Phase 2). Remediation: install/auth the validator (default `codex`) on the host, or set `AUTOTEAM_VALIDATOR_CMD` to a resolvable read-only reviewer; then re-run. `codex_review.sh` fails closed (exit 127) without one. |
| hollow `validate_cmd` | `validate_cmd` is the PROBE placeholder, or `notes[]` carries the "hollow validate gate" warning | **BLOCK**: a green dry-run on a no-op gate is not a calibration. Fix upstream — set a real composite command in PROBE/findings, re-run DERIVE. |
| `gh` not authenticated | `gh auth status` nonzero | **BLOCK**: `gh auth login`, then re-run (labels + PRs go through `gh`). |
| LLM key absent in cron env | the key the headless `claude -p` needs is not exported where cron runs | **DETECT + INSTRUCT, never write**: tell the operator to put the key in the cron environment (e.g. a `~/.config` the script sources, or a crontab-level export) — secrets are never written into the repo (protected-path rule). |
| `health.kind == none` | `findings.health.kind` | **WARN, not block**: the sentinel still installs but its `autoteam_probe` is a no-op — documented reduced guarantee (no health-trip; rely on the CI-watch / revert-PR fallback). |

> DRY-RUN shares the first two blocks (validator unresolvable, hollow gate). ARM additionally requires
> a **green DRY-RUN** (or an explicit, logged operator override).
