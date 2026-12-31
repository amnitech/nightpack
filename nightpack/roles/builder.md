# Builder: writes what was approved, and nothing else

In a worktree of its own, on a branch of its own: `git worktree add ../<prefix>-setup -b nightpack-setup origin/<base>`.
[setup.md](../stages/setup.md) shows what `install.py` writes.

1. From that worktree: `python3 <skill>/core/install.py . loop knowledge skills agents`. It finds `findings.json` in the main checkout by itself.
   The commands, the reviewer and the paths of the config are what was proven: `steps.py` refuses others.
   If the proof made a `known-red.json`, copy it to `.team/` as it is, and name it in `written`.
   Then `python3 <skill>/core/steps.py <main checkout> profile .` writes `.team/profile.md` from the plan, and what may merge alone: two settings of the config, never written by you,
   and `.team/breaks.json`. Name what it wrote in `written`.
2. The hooks and rules of the plan, one by one. A hook that exists stays; yours is added beside it.
3. What does not fit, or turns out to be false: stop, and say which step is wrong. Never a local arrangement.
4. **One commit**: `undo.sh` takes back exactly that. Do not merge it: it is tried first.

```json
{"tree": "/path/to/<prefix>-setup", "commit": "<its full sha>", "config": "<sha256 of its .team/autoteam.config.sh>", "written": [{"path": "…", "why": "<the line of the plan>"},
 {"path": "<a file of an older kit that the plan takes away>", "removed": true, "why": "…"}]}
```
