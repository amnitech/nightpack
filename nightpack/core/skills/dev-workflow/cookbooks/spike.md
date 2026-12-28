# Spike Cookbook

Settle a question by building the smallest thing that could prove the idea wrong. The product is an
answer with its evidence. The code is thrown away.

**Input**: `$ARGUMENTS` — an idea ("can we stream this through the existing socket?") or a choice between approaches.

Use it when reading cannot answer. If one careful read settles it, that is `research` or `investigate`.
If it is known to work, that is `plan`. If something is broken, that is `debug`.

---

## Phase 1: FRAME — decide what would count as "no"

Write `.dev-workflow/spikes/{slug}.md` **before any code**:

```markdown
# Spike: {slug}
**Claim**: {one sentence that can turn out false, with a number in it if it is about speed or volume}
**It is a no if**: {what we would have to observe; at least one is likely enough to happen}
**If yes, we** {next step}. **If no, we** {a different next step}.
**Answer**: pending
```

Once the build starts, these lines do not change: criteria written after the results always fit them.
If yes and no lead to the same next step, stop: the spike is not worth running.

**CHECKPOINT**: the file exists. If the user is there and the claim is ambiguous, confirm it now.

## Phase 2: ISOLATE

```bash
git fetch origin && git worktree add ../{repo}-spike-{slug} -b spike/{slug} origin/{base-branch}
```

Run your own instance on a free port. Never restart a shared service, and never touch real money or real
users' data: observe those read-only. What you create in an outside system, you delete.

## Phase 3: BUILD — go straight for the part that might fail

- Learn enough first to pick an approach a competent engineer would defend. A naive attempt that fails
  says nothing about the idea. `/source-discipline` if the answer depends on someone else's system.
- Fake everything that is not in doubt, and list each fake: each is a hole in the proof.
- Real inputs, at a realistic size. No tests, no polish.
- Then attack it: more volume, the odd case, the dependency down. One success is a demo.

## Phase 4: ANSWER

Re-read Phase 1 first. Then complete the same file:

| Answer | When |
|---|---|
| **YES** | It holds as things are today. |
| **NO** | It does not. Name what blocks it **in the source that decides** (the API's contract, the library's code), not in your own shortcut. |
| **YES, IF** | It holds if one named thing changes. Say what that costs. Often the honest answer. |

Add: what you ran and what came out, what was faked, what was not tried, and for each conclusion whether
you **saw** it or **deduced** it. One unexplained error is not a no: try again before believing it.

## Phase 5: CLOSE

Copy what the answer rests on next to the report, then `git worktree remove ../{repo}-spike-{slug}`.
**No pull request**, even if the code looks good: it was never built to be kept. Lead your report to the
user with the answer. A YES, IF is a decision to put to them, not a task to file.

**Next**: yes → `/dev-workflow plan`, with this file as input · no → say so on the issue that asked, after
asking the user · a trap worth keeping → `/knowledge-capture`.
