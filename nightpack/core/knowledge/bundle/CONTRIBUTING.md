---
type: Playbook
title: How the Knowledge Loop Works
description: What belongs in the bundle, the shape of a concept, and what checks and surfaces it.
code_paths:
- scripts/knowledge/kb.py
- scripts/knowledge/kb_gate.sh
- scripts/knowledge/hook_post_edit.sh
tags:
- knowledge
timestamp: '{{TODAY}}T00:00:00+00:00'
---

# What belongs here

Would a stranger who cloned this repo need it, and will it still change what someone does in six
months? Then it belongs here. In practice, three moments produce such facts:

1. A **root cause** was found, above all when the obvious diagnosis was wrong. Goes in `incidents/`.
2. A **decision** was made that binds future work. Goes in `decisions/`, with the rejected options.
3. A **trap** bit for the second time. Goes in the area it belongs to.

Not here: task status, one-off fixes, anything the code or `git log` already says plainly, and
never a secret, a key or personal data.

# The shape of a concept

One concept per file. Frontmatter: `type`, `title`, `description` (one sentence, it is what search
shows), `timestamp` (ISO 8601 with offset), `tags`, and `code_paths`: the files someone would edit to
make this concept false. A directory ends with `/`. Every entry must exist in a clean checkout.
Only `decisions/` and `incidents/` may leave `code_paths` out.

Links inside the bundle start with `/`, which means `knowledge/`. Cite the code as `file:line`.

Then add a log entry in `log.d/` and run `kb.py reindex`, which updates the area indexes and
`ROUTING.md`. Never edit `ROUTING.md` by hand.

# What keeps it honest

- After an agent edits a file, a hook shows it the concepts that claim this file.
- `kb.py touched <base>` prints, from all pages, the paragraphs that cite something a change touches. Whoever makes the
  change reads them and corrects what it makes false. Write names in backticks: that is how a sentence is found again.
- `kb_gate.sh` refuses a malformed bundle, a dead path or link, and an outdated index.
- `kb.py drift` lists concepts older than the code they describe. Older is not wrong: the
  `knowledge-curator` agent reads the commits and tells the two apart.
- When a concept and the code disagree, the code wins, and the concept gets fixed.

## Before sharing

Run `python3 scripts/knowledge/kb.py privacy` before indexing or committing. This local check
flags common email addresses and absolute home directory paths in Markdown, including filenames, logs
and generated pages. For customer names or project identifiers, add `--terms /path/to/private-list`.
Keep that UTF-8 file outside the repository, with one literal phrase per line. Matching ignores case.
The command returns 1 for possible matches and 2 for an incomplete scan.

Review findings locally. Replace personal details with roles, relative paths and synthetic examples.
Rebuild the indexes after edits and scan again. A clean scan can still miss names, secrets and other
identifiers. The check does not inspect Git history or prevent a push. Text in a description can
reach the editing agent, and a diff containing a note can reach the external reviewer.
