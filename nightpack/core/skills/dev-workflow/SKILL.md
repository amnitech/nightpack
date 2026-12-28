---
name: dev-workflow
description: |
  The structured development workflow for THIS repo — the same disciplined research → plan →
  build → review → ship loop the autonomous autoteam runs, available for human/Claude dev work.
  Routes to specialized cookbooks based on what you are trying to do:

  RESEARCH    — "how does X dispatch its work?", "where is the retry logic?",
                "trace the request flow", "find where Y is configured"
  INVESTIGATE — "X vs Y for our use case?", "best way to stream job progress?",
                "can we drop the legacy client?", "how do others handle this?"
  SPIKE       — "can this even work?", "prove it with a prototype", "spike the socket idea"
  PRD         — "write a PRD for the export feature", "spec the new onboarding flow"
  PLAN        — "plan the migration", "design the refund flow",
                "create an implementation plan for #337"
  IMPLEMENT   — "implement the plan", "execute the plan file",
                "build the feature from the plan", "code this up"
  REVIEW      — "review PR #123", "review my changes", "code review the diff"
  DEBUG       — "why does X fail?", "root cause this stack trace", "debug #123"
  COMMIT      — "commit these changes", "commit the work in module X"
  PR          — "create a PR", "open a pull request for this branch"
  ISSUE       — "report this to gh", "file a bug for this", "create a feature request"

  Triggers on ANY development task in this repo: researching, investigating, speccing, planning,
  building, reviewing, debugging, committing, shipping, or filing issues. Reads its per-repo project
  map (stacks + test/lint/build commands) from the rendered block below — the same ground truth the
  autonomous loop uses.
argument-hint: "[cookbook] [task description or issue number]"
---

# dev-workflow

Development workflow for this repo — research, plan, build, review, ship. The structured,
artifact-producing counterpart to the autonomous autoteam loop, on the same stack.

## Current State

- **Branch**: !`git branch --show-current 2>/dev/null || echo "not in git repo"`
- **Artifacts**: !`ls .dev-workflow/ 2>/dev/null || echo "none yet"`
- **Active plans**: !`ls .dev-workflow/plans/*.plan.md 2>/dev/null | head -5 || echo "none"`

---

## Routing

**Read `$ARGUMENTS` and determine which cookbook to load.**

If the user explicitly names a cookbook (e.g., "plan", "implement"), use that.
Otherwise, match intent from keywords:

| Intent | Keywords | Cookbook |
|--------|----------|---------|
| Codebase questions, document what exists | "research", "how does", "what is", "where is", "trace", "find" | [cookbooks/research.md](cookbooks/research.md) |
| Evaluate options / feasibility / prior art | "investigate", "X vs Y", "best way to", "can we", "should we use" | [cookbooks/investigate.md](cookbooks/investigate.md) |
| Settle a question by building a throwaway | "spike", "prototype", "prove", "can this even work" | [cookbooks/spike.md](cookbooks/spike.md) |
| Write product requirements | "prd", "requirements", "spec", "product spec" | [cookbooks/prd.md](cookbooks/prd.md) |
| Create implementation plan | "plan", "design", "architect", "write a plan" | [cookbooks/plan.md](cookbooks/plan.md) |
| Execute an existing plan | "implement", "execute", "build", "code this", path to `.plan.md` | [cookbooks/implement.md](cookbooks/implement.md) |
| Review code or PR | "review", "review PR", "code review", "review changes" | [cookbooks/review.md](cookbooks/review.md) |
| Root-cause a failure | "debug", "why does", "root cause", "stack trace", issue number | [cookbooks/debug.md](cookbooks/debug.md) |
| Commit changes | "commit", "save changes", "stage" | [cookbooks/commit.md](cookbooks/commit.md) |
| Create pull request | "pr", "pull request", "create pr", "open pr" | [cookbooks/pr.md](cookbooks/pr.md) |
| File a GitHub issue | "issue", "report this", "file a bug", "feature request", "log in github" | [cookbooks/issue.md](cookbooks/issue.md) |

**If ambiguous**: Ask the user which cookbook to use.

**After routing**: Read the matched cookbook file and follow its instructions exactly.

---

## Workflow Chains

Cookbooks feed into each other. After completing one, suggest the next:

```
research ────┐
investigate ─┼─► prd ──► plan ──► implement ──► commit ──► pr
debug ───────┤                       │
spike ───────┘              review ◄──┘

issue  ──► (file a bug/feature) ──► debug (bugs) / prd (features)
```

---

## Artifact Directory

All artifacts go to `.dev-workflow/`. Create subdirectories as needed on first use.

```
.dev-workflow/
├── prds/              # Product requirements
├── plans/             # Implementation plans
│   └── completed/     # Archived after implementation
├── reports/           # Implementation reports
├── reviews/           # PR review reports
├── research/          # Research & investigation findings
├── spikes/            # Questions settled by a throwaway build
├── debug/             # Root-cause analyses
└── issues/            # Write-ups for issues filed / RCAs from gh issues
```

> `.dev-workflow/` holds *this skill's* working artifacts. If the repo has its own incident /
> investigation convention (check `CLAUDE.md` or the repo's equivalent), a significant write-up may be
> promoted there — a cookbook will say so explicitly.

---

{{PROJECT_MAP}}

---

## Core Principles

Repo-agnostic engineering discipline. Cookbooks enforce these at specific gates; honor them everywhere.

1. **Upstream-first, always.** When something fails or is wrong, the reflex is *"what step before
   this produced the bad state?"* — not *"how do I gate / patch / detect it here?"*. Walk the chain
   back to the origin and fix it there. Downstream gates are sticking plasters; a value that passes
   one stage but breaks a later one is the earlier stage's failure.

2. **Measure before coding.** Before writing a fix guided by a metric or report number, confirm the
   metric measures what you think — read the code that computes it. Instrumenting what you actually
   want to know beats hours of mis-targeted fixes. No "report says N, code the most likely fix."

3. **Evidence-based.** Every claim about the codebase references `file:line`. If uncertain,
   investigate first — no speculation.

4. **Fail fast, no silent failures.** Surface errors immediately; never swallow them. Bare
   `except:` / empty `catch`, inappropriate fallbacks, and mock/fake implementations in real paths
   are tracked anti-patterns.

---

## Rules

1. **Evidence-based**: Every claim about the codebase must reference `file:line`.
2. **No speculation**: If uncertain, investigate first.
3. **Fail fast**: Surface errors immediately, never swallow them.
4. **Respect the repo's conventions**: `CLAUDE.md` (or the repo's equivalent) overrides cookbook defaults.
5. **Parallel work goes in a git worktree**, never the shared checkout. Follow the repo's push policy
   for protected branches.
