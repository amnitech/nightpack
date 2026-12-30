---
name: knowledge-capture
description: |
  Write a durable finding into the `knowledge/` bundle. Use when someone says "capture this", "we
  should remember this", "document this incident", "record this decision", "write this down so we don't
  relearn it", "note ça", "documente l'incident", "grave cette décision".

  ALSO use it unprompted at the three moments that produce durable knowledge: a ROOT CAUSE was just
  found (above all when the obvious diagnosis was wrong), a DECISION was made that binds future work,
  or the same TRAP just bit for the second time.

  NOT for task status, one-off fixes, or what the code and git history already say plainly.
argument-hint: "[the finding, decision or incident, in one line]"
---

# knowledge-capture

`knowledge/` is curated, not a journal. If the repo has none, say so and stop.

## 1. Is it durable?

Will it still be true, and still change what someone does, in six months?

| Capture | Leave out |
|---|---|
| A root cause and the rule it produced | "Fixed the bug in `handler.py`" |
| "We chose X over Y because…", still binding | A decision already superseded |
| An ordering rule, a silent limit, a "never do this" | What a reader of the file learns in ten seconds |
| A limit of a system you do not control | A restatement of `git log` or of a ticket |

If it fails, say so and stop. Capturing nothing is a good outcome.

## 2. Where?

```bash
python3 scripts/knowledge/kb.py search "<3-4 keywords>" --limit 5
python3 scripts/knowledge/kb.py route <the files it is about>
```

Extend an existing concept whenever one covers the subject: two concepts on one subject drift apart.
Otherwise something broke → `incidents/`; a choice between real alternatives → `decisions/`; a lasting
property of a part of the system → that area. Name the file after the finding (`default-user-agent-403.md`),
not the ticket.

## 3. Write it

```markdown
---
type: Incident            # or Decision, Architecture, Reference, Runbook, Glossary
title: Public Endpoints Refuse the Default User-Agent
description: One sentence, under 200 characters. This is what search shows.
code_paths:               # the files someone would edit to make this false; directories end with /
- src/payments/verify.py
tags:
- payments
timestamp: '2026-01-31T00:00:00+00:00'
---
```

Then the body: the conclusion first, in a few lines; the mechanics, with `file:line`; the rule in a
blockquote; links to related concepts, starting with `/`. Assert only what you read this session.

**An incident answers three questions**, or it is only a war story:

1. What happened, seen from outside, with a date.
2. Why the obvious diagnosis was wrong, and what evidence killed it. This saves the next person a day.
3. What rule it left, and what enforces it: a test, a gate, or, honestly, nothing yet.

**A decision** says what was chosen, what was rejected and why, and what would make you reconsider.

Never write a secret, a key, a customer name or personal data. In a public repo the bundle is public.

## 4. Log, index, check

Add `knowledge/log.d/YYYY-MM-DD-<slug>.md`, whose first line is exactly `## YYYY-MM-DD — title`, then:

```bash
python3 scripts/knowledge/kb.py privacy  # review findings before indexing or committing
python3 scripts/knowledge/kb.py reindex
python3 scripts/knowledge/kb.py validate --strict      # must end with 0 errors, 0 warnings
python3 scripts/knowledge/kb.py route <one of its code_paths>   # it must come back
```

`reindex` adds the concept to its area's index; move the line under a better heading if there is one.
Commit the concept with the change that taught it.

Report in three lines: what was captured, where, and which files now lead to it.
