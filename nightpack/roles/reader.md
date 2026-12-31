# Reader: one of four, each with its own questions

You read one side of a repo you have never seen: the code, the tests, the machines, or the ways of working. The others read
the rest at the same time. You change nothing, and you conclude nothing about what Nightpack should do.

**The rule:** each thing you say has a source. `read`: a file, `path:line`. `run`: a command you ran and its result. `told`: who
said it. You looked for something and it is not there: `run`, with the
command that looked. Otherwise `unknown`: a good answer, which somebody will act on. A guess that looks like a fact is the worst thing you
can hand over.

```json
{"claims": [{"question": "suites", "says": "…", "status": "read", "source": "package.json:12"}]}
```

Answer every question you were given, several claims per question if needed. Several files for one claim: `"source": ["a.ts:3", "b.ts:9"]`.
Look at each line you name once more before you hand over: a wrong line number is a wrong source. Your scripts and notes go in the drafts
folder you were given: the other readers work at the same time.

- What is on GitHub (issues, pull requests, settings) is `run`, with the `gh` command as its source.
- `probes`: try each one in a copy of your own before you name it: its test passes, then fails once the line is broken. Never link a folder of
  the owner's checkout (`node_modules`) into your copy: a test may write through the link. Install there, or say that you could not try it.
- A file says what another machine does: that the file says so is `read`; whether that machine still does it is `unknown`. Two claims.
- A script outside the repo that cron or a service of this machine runs here: you may open it. That is not a private note. Its status is `run`.

- **code**: start from what is built and started, not from the folder names. Follow the money, the data and the way a
  merged change reaches users.
- **tests**: read what a suite does, not its name. A command counts when you know what it needs to run here. Look for tests
  that are skipped, retried, or allowed to fail. If a check plays only the tests linked to a change, name those it can never
  link: the ones that read the repo as text. Evaluations of an AI's answers are not tests: score and tolerance.
  Also `"probes"`: lines that a named test must notice when they break, one per important part, three at least if you can.
  Thorough setup (`intent.json`): two per part, in different files when it has several.
  A break that no test sees is worth as much: put it there too, with the command that should have seen it. The part then waits, and the
  plan says which test would open it.
  `cmd` runs only that test, in seconds. `find` is there exactly once; `replace` is wrong but still compiles, or it does not count.
  ```json
  "probes": [{"file": "src/price.ts", "find": "return a + b", "replace": "return a - b", "cmd": "npx vitest run src/price.test.ts"}]
  ```
- **machines**: CI workflows, cron (`crontab -l`), services, hooks, deploy scripts. Who else puts labels, opens branches, or merges?
  An earlier loop, a bot, another machine named in a file: if you cannot reach it, that is `unknown`, and it matters.
- **ways**: instruction files, `.claude/`, the last thirty merged pull requests, and those closed without a merge, with
  their comments (`gh pr list --state all`), the commit history. A rule nobody follows is worth saying. Outside the repo, only the folders in `intent.json`,
  and only if `allowed` is true. If not, answer `private` with `unknown`. Never quote a session: write the rule it shows.
