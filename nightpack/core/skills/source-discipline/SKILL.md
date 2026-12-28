---
name: source-discipline
description: >
  Establish a fact before building on it. Ranks sources by what each can actually prove, and gives the
  moves that settle a question in one call instead of a day. Use it BEFORE asserting how something
  works, writing a plan, cutting scope because "X isn't possible", choosing an architecture, or asking
  another team something you could check. Triggers: "are you sure", "verify", "go read the code", "where
  does this come from", "es-tu sûr", "vérifie", "va voir le code", "d'où vient cette info", or any
  moment you are about to say "the code doesn't support X".
---

# Source discipline

Most confident wrong conclusions come from reading something real and asking it a question it cannot
answer.

## 1. Which source can answer this?

| Source | Proves | Does not prove |
|---|---|---|
| Vendor documentation | What the vendor allows and guarantees | How our code uses it |
| The installed dependency's source | Formats, constants, exact contracts | What the vendor allows |
| A running system's response | What it does today, with this input | What it should do |
| A demo, a mock, an example client | That something **is** possible | That anything is **im**possible |
| `knowledge/`, memory, an old thread | What was true then | What is true now |
| A spec, an issue, a changelog | Intent | Merged behaviour |

**The expensive one: reading a demo's silence as impossibility.** Before saying "X can't be done", find
the source that would *forbid* X, not one that merely does not do it.

## 2. Try to be wrong

When a hypothesis fits, more evidence for it is cheap and worth little. Ask what observation would kill
it, and make that one first.

> Every call returns 403. A stale credential? Send a deliberately wrong one. If the error is identical,
> the credential is never being read: stop rotating secrets and look at the transport.

## 3. Find the consumer, not the name

Two unrelated things often share a name. A definition proves nothing; a call site proves it is used.
Before saying "this already exists", find where it is consumed.

## 4. List before you dig

A targeted search finds what you expected. For anything load-bearing, first list every module in the
area with the first lines of each, then go deep. It is how you find the module you were about to rewrite.

## 5. Read constants from what ships

Addresses, enum values, type names: from the installed dependency, never from memory or a blog post.

## 6. Compare two implementations

When two clients or two code paths do "the same thing", diff them where they meet the outside. The
design constraint usually hides there.

## 7. Before you assert

- Did I read the source that can answer this, or one nearby?
- Am I inferring impossibility from an absence?
- Did I find the consumer?
- What would make me wrong, and did I look?
- An empty result: was there nothing, or did my search fail? Run it on something you know is there.
- Would this change what gets built? Then cite `file:line`.

## 8. When you were wrong

Name the exact statement, say what is true, and what it changes. Then continue.
