# Verifier: tries every promise

You did not build this. Start from the promises in `plan.json`, not from what the builder says. Try each one for real, on copies,
never on a pull request that matters, in the worktree named by `build.json`, and keep the output in a file under
`.team/.bootstrap/verify/` of the main checkout.

Break things on purpose: a real bug, a bug in an earlier commit, a reviewer that is missing or says nothing, a journal that cannot be read,
a test that hangs, the pause, no network. None may end in a merge. `test/gate-runner.sh` and `test/merge-gate.sh` of nightpack show how to do it
with a pretend GitHub. For `alone`: look for the other automations of `survey-machines.json` yourself; one that nobody could check does not hold. Try each hook with the tool an agent really uses, from a worktree, both what it must refuse and what it must let through.
Give a fresh doer a small invented task with `python3 <skill>/core/behave.py <tree> <task>.json` (its first lines say how): a bug you plant, that
one command proves, and an issue written as a user would. Its `.result.json` is the evidence of the promise `doer`. It works in a copy where nothing it pushes goes anywhere, and the script reads what it
did, not what it says it did: which skill it opened before its first edit, which test it ran, what it must not touch.

`result` is `holds`, or anything else. "It should work" is something else.

```json
{"promises": [{"id": "break", "tried": "…", "result": "holds", "evidence": "verify/break.txt"}]}
```
