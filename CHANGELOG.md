# Changelog

## Unreleased

**To upgrade a repo set up earlier:** `touch .team/PAUSE`, commit what you have, then run `python3 nightpack/core/install.py <repo> loop --theirs`. Your config is kept and gets the new settings; the scripts are replaced (git has yours). Look at `git diff`, and check two settings: `AUTOTEAM_BASE_BRANCH` is new, and `AUTOTEAM_VALIDATE_CMD` must be a shell command, no longer a slash command like `/validate`. Commit and push to the base branch, run `nightpack/core/arm.sh <repo>` to add the new cron line, and remove the pause. You can delete `.team/render.sh` and the two `.tmpl` files. Later updates are the same command without `--theirs`.

### What a finished issue takes

- `gate_runner.sh --costs` and the morning page: what a typical finished issue took, the three that took most, and the part that went to repairs and to pull requests closed without merging. It reads the files that Claude Code and Codex leave of each session; how agents are started does not change. What is not known is said to be unknown.

### Setup is a program, and so is updating

- New `core/install.py`. Before, an agent followed a list of files to copy and rules to translate. Now it reads the repo and talks with you; the script writes. Running it again is how you update: files you never touched are updated, files you edited are kept and named, new settings are appended to your config.
- `.nightpack.json` remembers what was installed, so that an update can tell your edits from its own files.
- The setup has four steps instead of six: read, set up, rehearse, arm. The rehearsal runs your checks in a clean worktree, and makes sure they can fail.
- `/nightpack update` and `/nightpack status`.
- `autoteam.config.sh` keeps its explanations. It is yours: edit it directly.
- The loop no longer wakes a model when no issue is waiting.
- New [concepts](docs/concepts.md) and [setup](docs/setup.md) pages.

### A setup that proves what it promises

- `/nightpack` is now a chain of agents, one per step: four readers at once, an architect, a critic from another model, a builder, a verifier. A script, `core/steps.py`, holds their order: a step closes only on a complete file, made from what the others say today, and a plan that changes needs a new yes.
- `core/prove.py` tries your checks where the loop will run them, twice on the same commit, breaks lines on purpose to see whether a test notices, and hides a break in an earlier commit of a branch.
- You approve once, on a plan that shows what would become of your own issues. It asks before it reads anything outside the repo.
- After a fast setup the loop opens tested pull requests and merges none. A thorough setup can go further, if you want: it breaks each part of the product on purpose, and only where your whole checks stop the break may a change merge without you (`AUTOTEAM_MERGE_PATHS`). Everything else waits, and says which proof is missing. Once a night one of those breaks is put back in a copy: if the checks let it through, a person merges until they stop it again.
- The morning page starts with what waits for you: every open issue and pull request that needs a person, each with its question in one sentence.
- One test less in a file that stays, or one that is skipped now, counts as a test taken away: a person merges that, whatever `AUTOTEAM_AUTOMERGE` says.
- When the code of a proven part has outgrown the breaks planted there, the night finds a new one that the checks stop. If it finds none, the morning page says so.
- `wave.py start plan.json --leave-open`: what waits for you no longer holds the rest. A batch that needs a person goes to a last wave, with those that depend on it; what the corrections of a wave could not settle is listed as not met.
- Agents write commit and pull request titles the way the repo does, not always `fix(scope):`.
- When a plan's usage limit is reached, the loop sleeps until the time the message gives, not five hours each time, and it knows the messages in use today. When it is the reviewer's limit, pull requests wait for it instead of going to a person after three tries.
- Few or no tests: it offers to add some first, instead of starting a loop without a net. One plan for the tests, a yes, an agent writes them on a branch without touching the product, a script shows that each one turns red when its line breaks. You merge them, and the setup goes on to the plan of the loop.
- Backlogs of any size. Nothing is decided any more from a list that GitHub cut: the loop sees every waiting issue, the most urgent first and then the oldest (an agent used to see the 30 newest), every open pull request, and everything merged since the campaign began. If GitHub stops answering halfway, nothing is concluded.
- `kb.py touched <base>`: the paragraphs of the knowledge bundle that cite a name or a file your change touches, on whatever page. Authors and fixers of the loop read them before handing over, and correct what the change makes false.
- The loop keeps `knowledge/` true. After the merges, and for a few pages a day, the external reviewer names the sentences that the code has made false; another agent checks each one and writes what stands there now; a script puts these in place, in one pull request a day that goes through the gate. A rule that the code does not follow is a question to you, in an issue. Nothing to set; only where the knowledge part is installed (`.team/knowledge.py report`).
- `AUTOTEAM_MERGE_PATHS` no longer holds back a change because it also corrects a page of `knowledge/`: no test can watch a page. It is still reviewed, and a sensitive path still waits for you.
- `AUTOTEAM_K` now limits what is in progress, not what each wake starts. While that many pull requests are still being tested, reviewed or fixed, nothing new starts, in a campaign or not, and the log says so. One that passed and waits for you takes no place, nor does one that waits for a broken base branch (K more at most), and the repair of a red night always gets in. An issue named by hand (`run_orchestrator.sh <issue>`) starts alone, whatever is in progress.
- The gate no longer always tests first and asks the reviewer after. Both are still required, and the one that refuses more changes per minute goes first, learned from what the gate has measured. There is nothing to set. A change to the gate itself is still tested first. A yes of the reviewer is kept when the tests could not finish.
- What lands on the base branch is the very commit that was tested. The gate makes the merge before it tests, and pushes it without force afterwards, so git refuses it if somebody pushed meanwhile. Before, that was noticed once merged. Each change is now a merge commit: `git log --first-parent` still reads one line per change, `git revert -m 1` undoes one. Where the branch has protection rules, or the repo does not allow merge commits, GitHub makes the merge as before.
- Up to three changes are judged at once, each on top of the one before, and merge in order without being tested again. If one does not land, those behind it are judged again with nothing held against them. How many: what your checks cost, against what the machine has free. The gate first runs two copies of your checks together on the base branch, and stays with one at a time if they disturb each other. There is nothing to set. `gate_runner.sh --times` says how many, and what was thrown away.
- From a backlog to a campaign: `/issue-grooming` writes down what it found on each issue, and `.team/intake.py` makes the plan from it, by the same rules each time. It says which issues are ready, what the others wait for and which labels are missing, and changes nothing. An issue without criteria, a bug with nothing confirmed or an issue with two priorities stays out.
- Triage and grooming use one list of types and priorities. Grooming no longer copies the original report, which may hold private details, no longer calls a claim false because the git history shows nothing, and no longer closes what it could not reproduce. The triage agent no longer calls a model after each of its commands.
- `AUTOTEAM_K` now limits what is in progress, not what each wake starts. While that many pull requests are still being tested, reviewed or fixed, nothing new starts, in a campaign or not, and the log says so. One that passed and waits for you takes no place, and the repair of a red night always gets in.
- A wave is over only when its reading says yes to "do these changes work together?". Before, a "cannot tell" there weighed as little as one on a single criterion, and the next wave started. Now it waits for you, with the reviewer's reason: `wave.py retry` has it read again, `wave.py accept` goes on.
- With Python 3.8 the loop no longer fails when it has to read when a usage limit resets: it waits for `AUTOTEAM_COOLDOWN_SECONDS`.
- The critic reads a plan twice at most. What it still finds is shown to you before the question.
- `AUTOTEAM_HOURS`: new work starts only at the hours you choose, for example `22-7`.
- `.team/profile.md`: what every agent that writes code reads first. What the product is, which skill to open for what (yours first), how you work with the evidence for it, what is refused. It comes from the plan you approve.
- `core/behave.py`: a fresh agent gets a small invented task in a copy, and a script checks what it did, not what it says.
- `core/undo.sh`: the loop off, and a branch that puts back what the installation changed.
- `install.py` works from a worktree of the repo.
- A commented-out cron line no longer counts as a running loop.
- `arm.sh` does not start a loop here for the first time, or again after `--disarm`, unless every step holds. A loop that runs is not concerned.

### Learned from running it on a large private repo

- The reviewer no longer starts from nothing on each round. It settles what it refused last time, refuses again only for real damage, and lists the rest as `LATER:`. After the merge those lines become one issue, which the loop does not pick up.
- The fixer reads every earlier refusal. When a refusal is about what an earlier fix added, it starts again from the cause with a smaller change: four rounds of patches on a patch had made 100 lines of what one condition does.
- `known_red.py`: a repo whose tests already fail can start. The proof lists those tests, you accept the list in the plan, and any other failure stops a change.
- A setup command that ends early with `set -e` no longer lets the checks run.
- A new review is told of the one before even when that one passed: the same small point came back as a refusal after a hidden scenario had failed.
- The reviewer of each pull request reads the issues it closes, and answers criterion by criterion. A diff alone never showed what was missing. A change that makes a check less strict without being asked is refused.
- `AUTOTEAM_REQUIRED_CHECKS`: GitHub checks that must have passed. Before, a check that was skipped or never started stopped nothing.
- `wave.py drop <batch>` takes one batch out of a running campaign. Its issues and its pull request stay open.
- Every night run keeps its own log, the last fourteen. A second run used to erase the only trace of the first failure.
- An issue is checked against today's code before any work: done already, or built on something false, is said with the proof and paused.
- Agents no longer push with `--no-verify`: your hooks hold for them too.
- With `AUTOTEAM_AUTOMERGE=all`, agents no longer ask for a person only because of the kind of change. They still do for what the issue did not ask for, and for what cannot be undone.
- `wave.py status` says whether the night's tests are running, failed, or gave no answer.

### Did it do what was asked?

- Optional hidden acceptance test (`AUTOTEAM_HOLDOUT=1`, `.team/holdout.sh`). Scenarios are written from the issue before the work and kept outside the repo. A model checks them on the product, without the diff. It catches a change that is correct, tested, approved, and not what was asked.
- `/dev-workflow spike`: settle a question by building something you throw away. The conditions for "no" are written first.

### Campaigns: a backlog, wave after wave

- New `.team/wave.py`. You give it a plan: waves, each a few batches, each batch the issues of one pull request. The loop does those and nothing else, whatever the labels say.
- When a wave is merged, the gate runs the night's tests on it without waiting for the night, and the external reviewer checks every criterion of every issue on the finished product. Not met: a correction issue, twice at most, then a person. Met: the next wave starts by itself. What the reviewer could not tell stays on the morning page, and stops the campaign only when it is more than half of the criteria.
- It stops, and says why, when a pull request or an issue waits for a person, when an issue was closed without a merge, or when five tries brought no pull request.
- `campaign_preview.py` moved from `nightpack/tools/` to `.team/`: `wave.py` checks plans with it.
- The installer now ignores all of `.team/journal/`. Files you had already committed stay tracked.
- `gate_runner.sh` wakes the loop when something moved and a campaign is active: a wave does not wait for the hour.

### The queue does not wait for the clock

- `gate_runner.sh` goes on to the next pull request as soon as one is done, with the rules on the base branch at that moment. Cron only starts it. Before, it judged one pull request every five minutes at best.
- First asked, first judged. A pull request that is approved and only needs testing on a newer base goes first.
- A pull request that waits for CI is not tested again until CI has finished.
- `gate_runner.sh --step` does one step and stops, to watch it work.

### A night run, and a brake that repairs itself

- `AUTOTEAM_NIGHTLY_CMD` runs once a night on the base branch. A failure stops merges and deploys; after a second one, an issue is opened for the loop. Only a pull request that closes it and passes the night's tests may merge. A run that did not finish is tried again and never counts as passed. Off by default.

### Everything merges, and you review the next morning

- `AUTOTEAM_AUTOMERGE="all"`: risky changes that pass every check merge too. It needs a night run and the morning page, and `arm.sh` refuses it without them. A change to its own checks must pass the base's checks as well, and the reviewer is asked what it weakens. `.team/`, the human label and what could not be settled still go to a person. `0` and `1` are unchanged.

### The morning page

- `AUTOTEAM_MORNING="1"`: an agent that did not write a change describes it in plain words once it is merged: what is different, what is missing, the risk, what to look at. `.team/dashboard.py` now opens on that page. It says first whether the night passed, separates what went through it from what did not, and gives the command that undoes each change. "I have read this" clears what you have read. The gate monitor moved to `/gate`.

### Deciding, and not colliding

- When a risky change needs a person, an agent that can only read writes a one-screen page on the pull request: the question, what changes if you merge, what was checked and by whom, what could still go wrong. `AUTOTEAM_PACKET=0` turns it off.
- New `.team/pr_overlap.sh`: is an open pull request already changing these files? The loop asks before it starts, and `/dev-workflow pr` before it opens one.

### The gate is a script, and it no longer runs inside an agent's turn

- New `.team/gate_runner.sh`, on cron every five minutes. Agents stop at the pull request and label it `gate:requested`; the script tests it on top of the current base, asks the reviewer, and merges or escalates. Before, the orchestrating agent ran the gate itself: it paid for the wait, and a cut-off left pull requests without a verdict.
- A red pull request gets a fresh agent to fix it, three times at most (`AUTOTEAM_FIX_ROUNDS`), then a person. A fixer that rewrites history, or pushes nothing, goes to a person at once.
- "The gate could not run" is its own answer. It is retried, and never blamed on the change. So is a base branch that was already broken.
- Three lanes, decided from the diff (`.team/lane.sh`): light changes can skip the second model (off by default, `AUTOTEAM_LIGHT_PATHS`), risky ones can get heavier checks (`AUTOTEAM_VALIDATE_FULL_CMD`) and always end with a person.
- The checks run in a fresh worktree; `AUTOTEAM_PREPARE_CMD` says what it needs first.
- Your own pull requests can use the same gate: add the label.
- `core/arm.sh` replaces a page of commands the installing agent had to type. It lists every reason to refuse, proves the kill-switch, and undoes itself with `--disarm`, without touching another repo's cron lines (the old instructions removed those too).

### A memory, and more skills

- New `knowledge/` bundle with its tool (`kb.py`), a hook that shows agents what is written about the file they just edited, and a merge check.
- New skills: `/knowledge`, `/knowledge-capture`, `/issue-grooming`, `/source-discipline`. New agent: `knowledge-curator`.
- Agents, `/dev-workflow` and the doers use the bundle when the repo has one, and work the same without it.
- `/nightpack tools`, or `./install.sh --tools <repo>`, installs all this without the night loop.
- A repo that already has a different `knowledge/` folder is left alone.

### The merge no longer rests on the model's word

- **Automatic merging is now off by default.** Pull requests wait for a person until you set `AUTOTEAM_AUTOMERGE="1"`. Repos deployed earlier merged on their own from the first run; after upgrading they stop until you set it.
- New `.team/merge_pr.sh`, the only merge path the playbook allows. It merges only the exact commit the reviewer approved, with green CI, no sensitive path, no deletion or rename, and a diff under 400 lines. Before, the playbook asked the model to check this.
- A branch that edits CI, a `.gitattributes`, `CLAUDE.md`, `AGENTS.md`, or what the validate command runs (a script, a Makefile, npm scripts) now goes to a person. Before, a branch could rewrite its own tests and pass.
- Reviews are saved in the main checkout. Before, they were deleted with the worktree.
- A hung run is stopped after two hours. Before, it kept the lock and every later run skipped.
- The base branch comes from the config (`AUTOTEAM_BASE_BRANCH`). Before, only `main` worked.

**To upgrade a deployed repo:** see the top of this page.

### Security: the reviewer's refusal could be read as an approval

**Affected:** every deployment of this kit under its former name, `autoteam-kit`.

`.team/codex_review.sh` searched the whole transcript for `VERDICT: PASS`. The transcript also held the reviewer's logs, and Codex logs the question it was asked, which contains those words. The script could therefore exit 0 on a refusal. We reproduced it with Codex on a deliberately bad change.

The playbook also asked the orchestrating agent to read the review itself, so a refusal could still be noticed. The exit code could not be trusted.

What changed:

- The verdict must be the last line of the review, and the whole line. The reviewer's logs go to a separate file.
- A reviewer that crashes, or ends without a verdict, exits 4 and approves nothing.
- A branch that edits `.team/` or `.claude/` exits 5 and goes to a person.
- The playbook runs the reviewer from `main`, not from the branch under review.
- `.gitattributes` can no longer hide a file from the review.
- New self-test: `nightpack/test/verdict-gate.sh`.

**To upgrade a deployed repo:**

1. `touch .team/PAUSE`
2. Upgrade as described at the top of this page.
3. Look again at the pull requests the loop merged on its own: compare each merge with its review in `.team/journal/`.

### Renamed

`autoteam-kit` is now `nightpack`, and `/deploy-autoteam` is now `/nightpack`. GitHub redirects the old address. Run `./install.sh` again, then remove the old `deploy-autoteam` link from your skills folder. Deployed repos keep working: `.team/` and the `AUTOTEAM_*` settings have not moved.
