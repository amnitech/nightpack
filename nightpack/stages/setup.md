# Step 2 — Write it into the repo

**Goal:** the files, in a commit the person agreed to. Nothing runs yet: no label, no cron line.

```bash
python3 <skill>/core/install.py . loop knowledge skills agents --print    # what it would do
python3 <skill>/core/install.py . loop knowledge skills agents
```

Leave out `knowledge` if they do not want it: the rest works without. It never overwrites a file it did not
write. Relay each line that starts with `PROBLEM:` or `NOTE:`, and each `kept`.

| Written | What it is |
|---|---|
| `.team/autoteam.config.sh` | Every setting, explained. **Theirs from now on.** |
| `.team/` | The scripts, the orchestrator's playbook, and `README.md`, the rules everybody follows |
| `.claude/agents/`, `.claude/skills/` | Reviewers, one agent per kind of work, and the skills |
| `knowledge/`, `scripts/knowledge/` | An empty bundle and its tools; one hook in `.claude/settings.json` |
| `.nightpack.json` | What was installed. An update needs it to tell their edits from its own files |

## Read the config with them

Open `.team/autoteam.config.sh` and go through it once, section by section: it is the file they will come
back to. Correct it there. If a value the agents are told about changes, run `install.py` again: it
updates the files that quote it.

## Commit

The gate runs from the base branch, so all of this must be there before step 4. If `.claude/` is gitignored,
say what it means (worktrees will not have the agents) and propose to un-ignore `.claude/agents` and
`.claude/skills`. Propose the commit, or a pull request if their branch is protected, and wait for a yes.

Then → [step 3](rehearse.md).
