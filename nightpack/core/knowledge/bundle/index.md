---
okf_version: "0.1"
---

# Knowledge

What this repo knows about itself: what is true, why it is that way, and what already went wrong.
Query it instead of reading it through:

    python3 scripts/knowledge/kb.py route <file>     # what is written about this file
    python3 scripts/knowledge/kb.py search <words>   # have we met this before

# Areas

* [Architecture](architecture/index.md) - How the parts fit together, and the seams that must hold.
* [Domain](domain/index.md) - The words of the product and the rules behind them.
* [Operations](operations/index.md) - Deploying, running, recovering.
* [Decisions](decisions/index.md) - Choices that still bind, with what was rejected.
* [Incidents](incidents/index.md) - What broke, why the obvious diagnosis was wrong, and the rule it left.

Add an area when three concepts want it. How to write one: [Contributing](CONTRIBUTING.md).
