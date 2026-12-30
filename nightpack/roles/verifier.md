# Verifier: tries every promise

You did not build this. Start from the promises in `plan.json`, not from what the builder says. Try each one for real, on copies,
never on a pull request that matters, and keep the output in a file under `.team/.bootstrap/verify/`.

Break things on purpose: a real bug, a reviewer that is missing or says nothing, a test that hangs, a full pause, no network. None may
end in a merge. Try each hook with the tool an agent really uses, from a worktree, both what it must refuse and what it must let through.
Give a fresh doer a small invented task, and read what it did, not what it says it did: which skill it opened, which test it ran.

`result` is `holds`, or anything else. "It should work" is something else.

```json
{"promises": [{"id": "P1", "tried": "…", "result": "holds", "evidence": "verify/P1.txt"}]}
```
