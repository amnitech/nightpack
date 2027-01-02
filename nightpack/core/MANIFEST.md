# What gets installed

`install.py` copies these into a repo and remembers them in `.nightpack.json`. Everything specific to a repo
is in one file, `.team/autoteam.config.sh`.

## `team/` → `.team/`

| File | Role | Called by |
|---|---|---|
| `run_orchestrator.sh` | Wakes the orchestrator if an issue is waiting. One at a time, bounded in time | cron, hourly |
| `gate_runner.sh` | Plays the gate: tests, review, then fix, merge or a person. No model decides | cron, every 5 minutes |
| `run_sentinel.sh` | Asks whether the service is healthy; if not, pauses the loop and opens an issue | cron, every 15 minutes |
| `lane.sh` | How risky a diff is, and which files are the gate itself. The only place that says so | the three below |
| `codex_review.sh` | Shows the diff to the external reviewer and accepts only a real verdict | `gate_runner.sh` |
| `merge_pr.sh` | Checks every fact again, then merges that exact commit, or calls a person | `gate_runner.sh` |
| `deploy.sh` | Brings the main checkout up to date and runs your deploy command | after a merge |
| `holdout.sh` | Hidden acceptance tests: writes them before the work, judges them after | orchestrator, gate |
| `pr_overlap.sh` | Is an open pull request already changing these files? | orchestrator, `/dev-workflow pr` |
| `wave.py` | Works through a campaign: hands out its batches, checks each finished wave as a whole, starts the next | you, `run_orchestrator.sh` |
| `intake.py` | From groomed issues to a campaign plan: what is ready, what the others wait for, which labels are missing. Changes nothing | `/issue-grooming` |
| `usage.py` | What the agents used, and what a finished issue takes. Reads the files they leave, decides nothing | `gate_runner.sh`, you (`gate_runner.sh --costs`) |
| `campaign_preview.py` | Checks a campaign plan, and says what each batch waits for. Changes nothing | you, `wave.py` |
| `closes.jq` | Which issues a pull request says it closes | the scripts that need it |
| `dashboard.py`, `morning.html`, `dashboard.html` | The morning page and the gate monitor, on this machine only | you |
| `fix_prompt.md`, `packet_prompt.md`, `change_prompt.md` | Fixed instructions of the fixer, and of the authors of the decision page and the morning page | `gate_runner.sh` |
| `orchestrator.md.tmpl` | The playbook of the agent that hands out the work | filled in from the config |
| `README.md.tmpl` | The rules everybody follows, people included | filled in from the config |
| `autoteam.config.example.sh` | The settings and their defaults | becomes `autoteam.config.sh`, once |

## `agents/` and `doer-archetypes/` → `.claude/agents/`

- **Before the gate**, on each pull request: `code-reviewer`, `silent-failure-hunter`, `pr-test-analyzer`.
- **For research and plans**: `codebase-explorer`, `codebase-analyst`, `web-researcher`.
- **On request**: `code-simplifier`, `comment-analyzer`, `docs-impact`, `type-design-analyzer`, `triage-agent`.
- **For the bundle**: `knowledge-curator`. **With the loop**: `health-sentinel`.
- **They write the code**: one per kind of work found in the repo (`backend`, `frontend`, `infra`, `docs`,
  `data`), made from `doer-archetypes/` with the repo's folders and commands.

## `skills/` → `.claude/skills/`

`dev-workflow` (11 cookbooks, filled in with the repo's commands), `issue-grooming`, `source-discipline`,
`knowledge`, `knowledge-capture`.

## `knowledge/` → `knowledge/` and `scripts/knowledge/`

`kb.py` (find, check, list what is outdated; standard library only), `kb_gate.sh` (the check the gate runs),
`hook_post_edit.sh` (shows an agent what is written about the file it just edited), and an empty bundle.

## Not installed

`install.py` and `arm.sh` stay here: they work on a repo from the outside.
