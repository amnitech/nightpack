#!/usr/bin/env bash
# .team/autoteam.config.sh — every setting of the night loop. This file is yours.
#
# nightpack wrote it from what it read in the repo, and never rewrites it: an update only appends new
# settings. Edit it, run nightpack's install.py again (the playbook quotes some of these values), and
# commit both. The gate reads the version that is on the base branch.

# ── The repo ──
AUTOTEAM_REPO="/abs/path/to/repo"
AUTOTEAM_BASE_BRANCH="main"                       # agents branch from it, and pull requests target it
AUTOTEAM_WORKTREE_PREFIX="<repo>-team"            # worktrees are created next to the repo: ../<prefix>-<issue>-<slug>
AUTOTEAM_PATH_PREPEND="$HOME/.local/bin"          # where claude, gh and the reviewer are, if cron would not find them

# ── What the loop works on ──
AUTOTEAM_BACKLOG_LABEL="team-auto"                # an issue with this label may be picked
AUTOTEAM_HUMAN_LABEL="human-required"             # a person decides: no fix, no merge
AUTOTEAM_PAUSE_LABEL="paused"                     # leave this issue or pull request alone
AUTOTEAM_K="3"                                    # pull requests in progress at the same time: being written, or still being checked. Nothing new starts above that
AUTOTEAM_DOERS="<backend-doer> <frontend-doer>"   # agents that write code: .claude/agents/<name>.md

# ── What it may spend ──
AUTOTEAM_MODEL="opus"
AUTOTEAM_MAX_TURNS="400"                          # for one run of the orchestrator or of the fixer
AUTOTEAM_RUN_TIMEOUT="7200"                       # seconds; a run that lasts longer is stopped
AUTOTEAM_HOURS=""                                 # new work starts only then, e.g. "22-7", in this machine's time. "" = day and night.
                                                  # What has begun finishes, and the gate goes on with what is ready
AUTOTEAM_COOLDOWN_SECONDS="18000"                 # how long to sleep once your plan's usage limit is reached, when the message does not say until when

# ── The checks. Shell commands, run in a fresh worktree of the pull request merged with the base branch. ──
AUTOTEAM_PREPARE_CMD=""                           # what a fresh worktree lacks, e.g. npm ci. "" if nothing
AUTOTEAM_VALIDATE_CMD="<validate cmd>"            # lint, types, tests, build: whatever must pass before a merge
AUTOTEAM_VALIDATE_LIGHT_CMD=""                    # for light changes; "" = the same
AUTOTEAM_VALIDATE_FULL_CMD=""                     # for risky changes, e.g. with integration tests; "" = the same
AUTOTEAM_REQUIRED_CHECKS=""                       # GitHub checks that must have passed, as "workflow / check", separated by commas, e.g. "CI / build, CI / test (20)".
                                                  # Any red check stops a merge. Only these stop it when they were skipped or never ran
AUTOTEAM_NIGHTLY_CMD=""                           # once a night, on what is merged: the tests too slow for every change. "" = no night run.
                                                  # If it fails, only its repair is merged and nothing is deployed until it passes
AUTOTEAM_NIGHT_AT="02:00"                         # when, in this machine's time
AUTOTEAM_NIGHT_TIMEOUT="14400"                    # seconds; the gate waits while it runs
AUTOTEAM_GATE_TIMEOUT="3600"                      # seconds; slower checks are stopped, which is not a failure
AUTOTEAM_VALIDATOR_CMD=""                         # the external reviewer: diff on stdin, prompt as last argument, read-only.
                                                  # "" = codex exec -s read-only
AUTOTEAM_REVIEW_TIMEOUT="1800"                    # seconds, for one review
AUTOTEAM_FIX_ROUNDS="3"                           # automatic fixes of a refused pull request, then a person. 0 = never

# ── What goes to a person, and what skips the external reviewer ──
AUTOTEAM_AUTOMERGE="0"                            # 0: everything waits for you. 1: what passes every check merges, risky changes wait.
                                                  # all: risky ones merge too, and you review the next morning. Needs the night
                                                  # run and the morning page (AUTOTEAM_NIGHTLY_CMD, AUTOTEAM_MORNING). .team/ still waits
AUTOTEAM_MERGE_PATHS=""                           # with 1 or all: only changes to these files merge alone, e.g. "src/cart/* src/price/*".
                                                  # A thorough setup writes here the parts where it saw the checks catch a break
AUTOTEAM_MAX_DIFF_LINES="400"                     # a larger diff goes to a person
# Changed paths that go to a person: extended regex, case-insensitive.
AUTOTEAM_SENSITIVE_PATHS='(^|[/_.-])(auth|oauth|login|session|permission|payment|billing|invoice|credit|wallet|secret|credential|crypto|migration)s?([/_.-]|$)|(^|/)\.env|\.sql$'
AUTOTEAM_LIGHT_PATHS=""                           # small changes to these files only skip the external reviewer, e.g. "docs/*"
AUTOTEAM_LIGHT_MAX_LINES="150"                    # above this, a change is never light
# Files that are part of the gate, besides .team/, .claude/, CI, CLAUDE.md, AGENT.md, AGENTS.md and what the checks run.
AUTOTEAM_GATE_PATHS=""                            # shell patterns, e.g. "vitest.config.ts tests/conftest.py"
AUTOTEAM_PACKET="1"                               # 1: an agent writes a one-screen page for the person who decides on a risky change
AUTOTEAM_MORNING="0"                              # 1: an agent describes each merged change in plain words, for the morning page of
                                                  # .team/dashboard.py. One model call per change

# ── Hidden acceptance tests: scenarios written from the issue before the work, judged without the diff ──
AUTOTEAM_HOLDOUT="0"                              # 1 = on. Two more model calls per issue
AUTOTEAM_HOLDOUT_CMD=""                           # who judges; "" = the external reviewer

# ── Told to the agents, in words ──
AUTOTEAM_PROTECTED_PATHS='.env* · secrets · system crontab'
AUTOTEAM_HUMAN_REQUIRED_CLASSES='auth · payments · destructive SQL · secrets · public API contract · file deletions · large diffs'
AUTOTEAM_DEPLOY_HINT="<deploy cmd>"

# ── Is the service healthy? Print what is wrong, print nothing if all is well. Asked every 15 minutes. ──
autoteam_probe() {
	:
}

# ── Make a merge live. Fails if it could not. ──
autoteam_deploy() {
	return 0
}
