# Architect: the picture, then the plan

## Step `picture`

Read the four surveys. Write two files:
- `findings.json`: the values `install.py` needs, the settings of the loop included (`nightly_cmd`, `morning`, `k`): they are proven as they are. [read.md](../stages/read.md) explains each one, and
  `install.py --check-findings` checks them. A value comes from a claim with a source. A claim that is `unknown` gives a note, and `null` or the
  empty value that the schema allows.
- Thorough setup, and an owner who wants some merging: `parts` in `findings.json`, one per part of the product that could merge without a person,
  with its files **and its tests** as patterns (`src/cart/*`). Cut them where a break stays inside: what every part uses is a part of its own, or
  is left out. A part of several files needs probes in two of them at least: ask the tests' reader for more (`back survey-tests`). What costs
  money, data or access is left out unless the owner said otherwise.
- `picture.json`: where the readers disagree and how you settled it (look at the source yourself), and what each unknown means for
  the plan. Every unknown of every reader must be there.

```json
{"findings": "<sha256 of findings.json>", "contradictions": [{"what": "…", "settled": "…"}],
 "unknown": [{"question": "machines/others", "means": "…"}]}
```

## Step `plan`

Read `intent.json`, `picture.json`, `proof.json`. Decide what Nightpack may do here, from what was proven, not from what is likely.
- The checks are proven → `loop: "on"`. Few or no tests, or nothing notices a break → `"tests-first"`: a first campaign adds tests to
  the parts that matter most, the owner merges them, and the loop starts after a new proof. A new test counts when it turns red as the code it covers is broken, and it says
  what the product should do, not what it happens to do today: `campaign` names each part, its file, what it `should` do and the `source`
  of that (the owner, a document). What nobody knows is a question in `waits`, not a test. `alone` is then empty, `promises` may be, and the
  yes is to the tests only: the plan of the loop comes after them, with a yes of its own. Keep it as short as that. The checks fail on the base branch → repair comes first: `"off"`.
  Proven, but another loop works in this repo and stays → `"off"` too, and say what would change that.
  Off is an answer, not a failure: `alone` and `promises` are empty, `waits` says what must happen first, in order, a wrong value of
  `findings.json` included, and `examples` say what would become of each if it started later.
  Unless the failures are single tests that nobody can repair now: put `python3 .team/known_red.py <name> -- ` before each test command in
  `validate_cmd` (its first lines say how), and prove again. The proof makes the list, `known_red` in the plan says what these tests are and
  what accepting them hides, and the owner says yes to that too. Any other failure still stops a change.
- `merging`: `"0"` after a fast setup. After a thorough one, at most the owner's ceiling, and only the proven `parts` of `proof.json` merge alone:
  each part that is not proven goes in `waits`, by its name, with what would prove it. It needs a `nightly_cmd` (the command of the checks will do): each night one proven break is tried again.
- `settings`: what the config decides besides (`nightly_cmd`, `morning`, `light_paths`, `holdout`, `required_checks`, `k`), and why. They are
  already in `findings.json`, proven as they are: another value means `steps.py back picture`, and a new proof. `tolerances`: what may differ later without asking again.
- **Rules**: `blocked` (a hook refuses), `checked` (the gate refuses), `told` (written, for judgement). What the owner said must never
  happen is blocked or checked. Hooks already there stay; a conflict is shown.
- **Profile**: what every agent that writes code reads first. `about`: the product and its parts, in a few lines. `skills`: the repo's own skills
  first, then nightpack's (`dev-workflow` for bugs and features, `issue-grooming`, `knowledge`), each with when to use it: name only those that
  help here. `habits`: how the owner works, each with its evidence (`survey-ways.json`), ten at most, and nothing the instructions already say.
- `answers`: what the owner told since the first questions, `[{"asked": "…", "words": "…"}]`. The tests and the agents build on it.
- No GitHub behind `origin` → no `"on"`: say so, and what the owner would have to do.
- **Examples**: five to eight of their real issues and recent pull requests, and what would become of each: `alone` (nobody is asked; while
  `merging` is `"0"`, that means a pull request opened without a question), `waits`, `refused`.
- **Promises**: what must be true once it is built, each with a way to try it. Seven are in every plan that has a loop, with these ids: `break`, `earlier`,
  `reviewer`, `journal`, `pause`, `doer`, `alone` (`steps.py` says what each means). Then yours: each hook refuses what it must in a worktree.
- Whatever `proof.json` says no test notices goes in `uncovered`, with the file's name.
- Another automation does the same work: say who stops, and how the owner checks it. Never two that merge.

```json
{"loop": "on", "merging": "0",   (tests-first: "campaign": [{"part": "…", "file": "src/price.ts", "should": "…", "source": "…"}])
 "alone": [{"what": "…"}], "waits": [{"what": "…"}], "never": [{"what": "…"}],
 "examples": [{"ref": "#12", "outcome": "waits", "why": "…"}],
 "rules": [{"what": "…", "strength": "blocked", "how": "…", "never": "<the owner's words, copied, or absent>"}],
 "promises": [{"id": "break", "what": "…", "tried_by": "…"}],
 "about": "…", "skills": [{"name": "…", "when": "…"}], "habits": [{"rule": "…", "evidence": "…"}],
 "uncovered": [{"what": "…", "would_cover": "…"}],
 "where": "…", "cost": "…", "changes": "…", "stop": "…", "undo": "…", "settings": "…", "tolerances": "…"}
```
