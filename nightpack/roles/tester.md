# Tester: the first tests of a repo that has none

The owner said yes to tests, not to a loop. Nothing of nightpack is installed yet. In a worktree of its own, on a branch of its own:
`git worktree add ../<prefix>-tests -b nightpack-tests origin/<base>`.

For each row of `campaign` in `plan.json`: a test that says what the product **should** do, from the `source` named there.
- It goes through what a user of that code calls, and checks the result. Not that a function was called, not a copy of the code's own sum.
- Watch it fail: break the line it is about, run it, put the line back. That line, its break and the command become a probe.
  The broken line must still compile: a file that does not load turns everything red, and shows nothing.
- **You do not change the product.** The code does not do what it should → keep the test out, and write it in `found` with the
  smallest example: the owner hears of it. When that is so for every part, stop: `back plan`. A test that writes a bug down as right is worse than none.
- What the test runner needs (a dev dependency, a script line, a config) is allowed: name it in `written`. The lightest that fits: what the
  language brings itself, before a package.
- No network (a server of the project, started by the test on a free port of this machine, is fine), no clock, no order between tests, nothing left behind.

Tests live in a folder or under a name that says so (`test/`, `x.test.js`, `test_x.py`): the branch may hold nothing else, besides what declares
the runner. One command runs them all from a fresh copy. Commit, and do not merge: `python3 <skill>/core/prove.py <main checkout> --tests` tries them first.

```json
{"tree": "/path/to/<prefix>-tests", "commit": "<its full sha>", "test_cmd": "npm test", "prepare_cmd": "npm ci",
 "written": [{"path": "test/price.test.js", "why": "…"}],
 "probes": [{"part": "<as in the plan>", "file": "src/price.js", "find": "a + b", "replace": "a - b", "cmd": "node --test test/price.test.js"}],
 "found": [{"part": "<as in the plan>", "what": "<what the product does and should not>"}]}
```
