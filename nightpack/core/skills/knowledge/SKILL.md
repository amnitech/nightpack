---
name: knowledge
description: |
  Read what this project already knows before you research, decide or change anything. Queries the
  `knowledge/` bundle (architecture, domain, operations, decisions, incidents) through `kb.py`.

  Triggers on questions: "what do we know about X", "have we hit this before", "why is it built this
  way", "is there prior art", "check the knowledge base", "qu'est-ce qu'on sait sur X", "on a déjà eu
  ce problème ?", "pourquoi c'est construit comme ça ?".

  Use it WITHOUT being asked before touching something load-bearing (money, auth, schema, a public or
  third-party API), before diagnosing a bug that makes no sense, before a deploy or a migration, and
  when a plan or a review needs the existing invariants. To WRITE to the bundle: /knowledge-capture.
argument-hint: "[question, file path, or topic]"
---

# knowledge — read what is already known

- **Bundle**: !`python3 scripts/knowledge/kb.py stats 2>/dev/null | sed -n 2p || true`

If that line is empty, this repo has no bundle: say so and work from the code.

```bash
python3 scripts/knowledge/kb.py route src/api/orders.py     # what is written about this file: start here
python3 scripts/knowledge/kb.py search refund idempotency   # have we met this before
python3 scripts/knowledge/kb.py show <slug>                 # read one concept
python3 scripts/knowledge/kb.py touched origin/main         # what is written about what you just changed: is it still true?
python3 scripts/knowledge/kb.py drift                       # which concepts are older than their code
```

`route` takes several paths. Exit codes: `0` found, `1` nothing found, `2` misuse.

## Reading order

Titles and descriptions are cheap, bodies are not. Let `route` or `search` pick one to three concepts,
then read those. For a vague question ("how does this fit together?") start from `knowledge/index.md`,
then one area's `index.md`. Never read the whole bundle. Links starting with `/` are relative to
`knowledge/`.

## Rules

1. **Look in `incidents/` before forming a hypothesis.** The costly failures rarely crash: the system
   returns something valid that is not what was asked, and nothing raises. Those shapes come back in
   new places. If one matches, you already have the root cause and the rule it left.
2. **Cite the concept you used**, with the `file:line` it points to, so the reader can check it:
   "the debit stays after the run, see `knowledge/domain/billing.md`".
3. **A concept is true as of its `timestamp`.** If `drift` lists it, check the claim in the source
   before acting on it. When the two disagree the code wins; say so, and fix the concept with
   /knowledge-capture.
4. **An invariant is a constraint on your change**, not background reading. To break one on purpose,
   say it, and update the concept in the same change.
5. **An empty answer is an answer.** Say "nothing is written about this", never fill the gap.
