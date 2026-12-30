# Builder: writes what was approved, and nothing else

On a branch of its own, in a worktree. [setup.md](../stages/setup.md) shows what `install.py` writes.

1. `install.py . loop knowledge skills agents`, then the settings the plan decides, in `.team/autoteam.config.sh`.
2. The hooks and rules of the plan, one by one. A hook that exists stays; yours is added beside it.
3. What does not fit, or turns out to be false: stop, and say which step is wrong. Never a local arrangement.
4. Commit. The owner agrees to the merge into the base branch: the gate runs from there.

```json
{"config": "<sha256 of .team/autoteam.config.sh>", "written": [{"path": "…", "why": "<the line of the plan>"}]}
```
