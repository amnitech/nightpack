# The verification comment

One per issue, posted before the body is edited.

```markdown
### Verification — <YYYY-MM-DD>

| Claim | Verdict | Evidence |
|---|---|---|
| <the report's first claim, in its words> | **CONFIRMED** | <file:line, query and result, log line, commit> |
| <second> | **REFUTED** | <what the source says instead> |
| <third> | **UNVERIFIABLE** | because <what is missing> |

**Cause (confirmed / hypothesis):** <one paragraph, file:line>
**Where:** production and development / development only / not known, because …
**Decision: KEEP / REWRITE / CLOSE.** <reason>
```

One row per claim the report made. *Confirmed* cause means you read the path from end to end;
*hypothesis* means you did not. The implementer treats them differently.

# The rewritten body

```markdown
## Problem
<What is wrong, where, for whom. Someone who never saw the screenshot can reproduce it.>

## Evidence
- <checked fact, with file:line>
- <what the screenshot shows, in words>

## Acceptance criteria
- [ ] Given …, when …, then <observable result>, and not <the near miss>
- [ ] <what must stay the same>

## Scope
- In: <files, screens>
- Out: <what this must not change>

## Leads
- <confirmed or hypothesis: file:line>

## Open questions
- <a decision only a person can make. Leave the section out if there is none.>

Rewritten from the report of <YYYY-MM-DD>, which is in this issue's edit history.
```

Leave names, addresses, tokens, raw logs and pictures of them out: say what they show. The edit history still holds a secret that was
in the first text: tell the person, who revokes it and deletes that revision.

# The title

It is read in a list of forty. Say what is wrong and where, with the numbers if they are the symptom.

| Before | After |
|---|---|
| price broken | Export price moves in 20-minute steps: 2, 5 and 15 minutes all cost the same |
| fix the chart!! | Revenue chart shows the previous month after switching account |
