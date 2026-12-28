# Step 3 — Rehearse

**Goal:** know that the gate works before anything depends on it. Nothing merges here, whatever happens.

## 1. Does the reviewer answer?

Installed is not signed in. Ask it something trivial:

```bash
source .team/autoteam.config.sh; export PATH="${AUTOTEAM_PATH_PREPEND:+$AUTOTEAM_PATH_PREPEND:}$PATH"
V="${AUTOTEAM_VALIDATOR_CMD:-codex exec -s read-only}"
printf 'diff --git a/x b/x\n+ok\n' | $V "End with exactly one line: 'VERDICT: PASS'."
```

No answer → stop here. They sign in, or set another reviewer in the config.

## 2. Do the checks pass where the gate will run them?

In a **fresh worktree**. This is what finds a missing `npm ci`, a venv or a `.env` that only exists in their
checkout.

```bash
W="$(dirname "$AUTOTEAM_REPO")/$AUTOTEAM_WORKTREE_PREFIX-rehearsal"
git fetch -q origin "$AUTOTEAM_BASE_BRANCH" && git worktree add -q --detach "$W" "origin/$AUTOTEAM_BASE_BRANCH"
( cd "$W" && time bash -c "{ ${AUTOTEAM_PREPARE_CMD:-:}
} && { $AUTOTEAM_VALIDATE_CMD
}" ); echo "exit $?"
git worktree remove --force "$W"
```

- **Green**: note how long it took. `AUTOTEAM_GATE_TIMEOUT` must be at least three times that.
- **Red because the worktree lacks something**: set `AUTOTEAM_PREPARE_CMD` (for example `npm ci`, or
  `cp "$AUTOTEAM_REPO/.env.test" .env`), run `install.py` again, retry.
- **Red because the project's own tests fail**: do not go on. Every pull request would wait for the base
  branch to be repaired. Show the output as it is; the first issue to work on is this one.

## 3. Does it catch anything?

A gate that is always green is worse than none. In the same way, in a fresh worktree, break one tested
line, run the checks, and see them fail. If they pass, say so: the tests do not cover what they seem to.

## 4. One real pull request (optional, recommended)

It costs one agent run, and shows them what they will find every morning. It needs `.team/` on the base
branch, and `AUTOTEAM_AUTOMERGE="0"`. Give one small issue to one of the agents in `AUTOTEAM_DOERS`. When
its pull request exists:

```bash
.team/gate_runner.sh --once <pr>
```

Open the pull request with them and read the comment the gate left.

## Then

Write what was run, the exit codes and the durations in `.team/journal/rehearsal-<date>.md`. Green → propose
[step 4](arm.md). Red → the loop stays off, unless they decide otherwise; then write down that they did, and why.
