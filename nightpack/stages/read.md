# findings.json, value by value

**Goal:** `.team/.bootstrap/findings.json`, true. Everything written later comes from it. In a full setup the owner sees
it through the plan; with the tools only, show it to them. It is the only file you write in this step, and git must not see it:

```bash
mkdir -p .team/.bootstrap && echo '*' > .team/.bootstrap/.gitignore
```

**The rule:** every value comes from a file you read. A command you could not find is `null` plus a line in
`notes`, never a plausible guess: a wrong command here becomes a gate that checks nothing.

## 1. Who and where

```bash
git rev-parse --show-toplevel                                         # repo.root
git symbolic-ref --short refs/remotes/origin/HEAD | sed 's|^origin/||' # repo.default_branch
gh repo view --json nameWithOwner --jq .nameWithOwner                  # repo.name
gh label list --limit 200 --json name --jq '.[].name'                  # labels.existing
```

If the team works on another branch than the default one (`develop`), ask which one pull requests target.
`worktree_prefix` is the folder's name followed by `-team`.

## 2. The commands

Look at every manifest, task runner and CI workflow (the `codebase-explorer` agent does it well on a large
repo) and apply [heuristics.md](../reference/heuristics.md). What CI runs wins over everything else: it is
what the team already trusts.

- `stacks[]`: one entry per language and folder, with test, lint, typecheck, build and where each came from.
- **`validate_cmd`**: what must pass before a merge. One command if the repo has one (`make ci`), else
  lint, types, tests and build of every stack joined with `&&`. A shell command, never a slash command: no
  model runs the gate.
  A command that plays only the tests linked to the change (`vitest related`, `jest --findRelatedTests`) misses the tests that
  read the repo as text: a rule checked over every file, a list compared with a folder. Nothing imports the change, so they turn red the
  night after. Find them (`readdirSync`, `glob`, `os.walk`, `git ls-files` in the tests), time them, and add them to the command.
- **`prepare_cmd`**: the gate works in a fresh worktree, without anything gitignored. What must happen there
  first? `npm ci`, `uv sync`, copying a test config. Empty if nothing.
- **`validate_full_cmd`**: slower suites that `validate_cmd` leaves out, for risky changes only.
- **`required_checks`**: the repo has CI → the checks that must have passed, as `workflow / check`. Take them from a recent
  pull request: `gh pr checks <n> --json name,workflow`. Without them, a workflow that is skipped or never starts stops nothing.
- **`nightly_cmd`**: suites too slow even for that, run once a night on the base branch.
- No test command at all → say it now, plainly: the loop would merge on lint alone, or on nothing
  (`validate_cmd` is then `""`). Recommend
  a first campaign that only adds tests (`"loop": "tests-first"` in the plan), or **tools only**.

## 3. The service, if there is one

- `health`: how a machine can tell it is up (`http`, `systemd`, `docker`, `ci`, or `none`). Try the signal
  once. `none` is a valid answer; it means nothing will stop the loop after a bad deploy.
- `deploy`: the command that makes a merge live, or `none`. **Do not run it.** If it needs `sudo`, it must
  work without a password, or the deploy will fail at night; note it.

## 4. What needs a person

- `sensitive_paths`: leave it out to keep the default (auth, payments, secrets, migrations, `.env`,
  `.sql`…). Look at the tree: does this repo have dangerous folders the default does not name (`pricing/`,
  `infra/terraform/`, a public API schema)? Then write the whole regex: the default, plus yours.
- `gate_paths`: files the checks read and a change could use to make them pass (`vitest.config.ts`,
  `conftest.py`, a coverage threshold).
- `protected_paths`: what no agent may touch: `.env*`, vendored folders, the repo's instructions file.
- `human_required_classes`: the same idea in words, for the agents, joined with ` · `.

## 5. The team

- `domains`: `backend`, `frontend`, `infra`, `docs`, `data`: those the repo really has. One agent is made per
  domain.
- `labels`: `backlog` `team-auto`, `human` `human-required`, `pause` `paused`. If the repo already uses one of
  these names for something else, set `collision` and prefix them with `autoteam:`.
- `inventory.validator`: the second model. `command -v codex` → `codex exec -s read-only`. Missing → keep that
  value with `available: false`, and tell the person: the loop cannot start without one. Any command that takes
  a diff on stdin and a prompt as its last argument will do.
- `path_prepend`: the folders of `claude`, `gh` and the reviewer, joined with `:`, if they are not in
  `/usr/bin` or `/bin`. Cron does not read their shell profile.
- `model`: `opus` unless they prefer another. `k`: how many issues at once; 3, or fewer on a small machine. `hours`: when
  new work may start (`"22-7"`), if they want it only then.

## 6. Check it, then show it

```bash
python3 <skill>/core/install.py --check-findings .team/.bootstrap/findings.json
```

`schema/findings.schema.json` explains each field, and `test/fixtures/example-findings.json` is a complete
example. Then show the person, in a table they can read in a minute: the commands and where each came from,
what goes to them, how health and deploy work, and **every note**. Ask what is wrong. Correct, check again,
and go on once they say yes.
