# The ideas, and how they hold together

nightpack is a dozen scripts, some agents and some skills. What makes them one thing is a single question,
asked at each point where an agent could be wrong: **who notices?**

- [The life of an issue](#the-life-of-an-issue)
- [1. Whoever writes the code does not judge it](#1-whoever-writes-the-code-does-not-judge-it)
- [2. A script decides, not a model](#2-a-script-decides-not-a-model)
- [3. How much checking depends on the risk](#3-how-much-checking-depends-on-the-risk)
- [4. "I could not check" is an answer](#4-i-could-not-check-is-an-answer)
- [5. A person decides what matters, with what they need to decide](#5-a-person-decides-what-matters-with-what-they-need-to-decide)
- [6. Correct is not the same as asked for](#6-correct-is-not-the-same-as-asked-for)
- [7. Nothing is learned twice](#7-nothing-is-learned-twice)
- [8. It must be easy to stop](#8-it-must-be-easy-to-stop)
- [Words used here](#words-used-here)

## The life of an issue

| | What happens | Who | If it goes wrong |
|---|---|---|---|
| 1 | A vague report becomes a checked spec: what is wrong, where, how to tell it is fixed | you, with `/issue-grooming` | the agent guesses, and guesses wrong |
| 2 | You add the label `team-auto` | you | nothing starts without it |
| 3 | Hidden scenarios are written from the issue (optional) | a model that will not write the code | |
| 4 | An agent reads what the repo knows about these files, then works in its own worktree | a doer | its worktree is thrown away, yours was never touched |
| 5 | Three reviewers read the pull request while its author can still answer | agents | what they miss is for the gate |
| 6 | `gate:requested`. The agents stop here | | |
| 7 | The change is merged with today's base branch, in a clean worktree, and tested | a script | red: a fresh agent fixes it, three times at most |
| 8 | Another model reads the diff and tries to refuse it | the external reviewer | the same |
| 9 | It merges, or a page explains to you what you are deciding | a script, or you | |
| 10 | It is deployed, and the service is asked how it feels | a script | the whole loop pauses, and an issue is opened |
| 11 | What the fix taught is written down, next to the code it is about | the doer, or you with `/knowledge-capture` | the next agent falls in the same hole |

Step 11 feeds step 4 of the next issue. That is the loop that matters most.

## 1. Whoever writes the code does not judge it

A model that has just written something finds it good. Asking the same one again costs money and changes
little. So the judgement moves away from the author, step by step: first other agents with other
instructions, then **another model**, from another vendor by default, which gets the diff and is asked
to find a reason to refuse it.

It also means the branch cannot touch its judge. The scripts of the gate are taken from the base
branch at each run. A pull request that edits them, CI, `CLAUDE.md`, or the script that runs
your tests is not reviewed by a machine at all: it could have rewritten its own exam. It goes to you.

*Where: `codex_review.sh`, `gate_runner.sh`, the list in `lane.sh`.*

## 2. A script decides, not a model

A model gives opinions: this diff looks wrong, this issue is clear. It never decides that something
merges. That is a script, which reads facts: this commit was approved, it was tested on top of this
exact base, CI is green, no sensitive file changed, nobody asked to stop. If one is missing, it does not merge.

The agent that did the work is not there to argue. It stopped at the pull request, for three reasons:
waiting for tests is expensive when the one who waits is a model; a session that is cut off would leave the
work half judged; and an agent that sees a red gate is tempted to talk its way through.

This is also why the verdict has a strict shape. The first version of this kit looked for `VERDICT: PASS`
anywhere in the reviewer's output, and the question it had asked contained those words. A refusal could
be read as an approval.

The merge itself is made before the tests, and it is that commit that lands. It is pushed without force: if somebody pushed
to the base meanwhile, git refuses it and the change is tested again. A branch with protection rules, or a repo that only
squashes, keeps its own way: GitHub makes the merge, and the gate checks afterwards that the result is what it tested.

### Several at once, and still one after the other

When many changes wait, testing them one at a time is the limit. Testing several against the same base is no way out: once
the first has merged, the others were tested on something that no longer exists. So the second is tested on top of the first, as
if that one had already landed, and the third on top of the second. They merge in that order. As what lands is the very commit
that was tested, the second needs no new test. If the first is refused, the work on the others is thrown away, nothing is held
against them, and they are judged again without it.

Three at most, and how many is not a setting: what a run of your checks has cost in processor and memory, against what is free at
that moment, with a quarter of the machine left alone. A change that waits for a person, that touches the gate or its own checks, or needs other checks than the usual ones, or
that repairs a red night is never in such a row with another behind it. And before the first time, then once a week or when the commands change, the gate runs as many copies of your
checks together on the base branch. Tests that share a port or a database fail each other: then it stays with one at a time, and the log says so.

*Where: `gate_runner.sh`, `merge_pr.sh`.*

## 3. How much checking depends on the risk

Reviewing a typo like a payment change is slow, and people start to skip the checks. So each change
gets a lane, from its diff, by rules:

| Lane | What | Checks | Who merges |
|---|---|---|---|
| Light | small, and only in folders you named as harmless | your tests | the script |
| Ordinary | the rest | your tests and the external reviewer | the script |
| Risk | auth, money, secrets, migrations, a deletion, a large diff, the gate itself | the same, or heavier tests | **you** |

Both must say yes to the same commit before it merges. The gate starts with the one that refuses more changes for each minute
it takes, as its own last 50 judgements show: a refusal then comes early, and the slower check is not spent on a change that
has to be corrected anyway. `gate_runner.sh --times` says which one goes first, and why.

Two things are deliberate. No folder is light until you say so. And "the script merges" only
applies once you have turned automatic merging on: until then, every lane ends with you.

*Where: `lane.sh`. You choose with `AUTOTEAM_LIGHT_PATHS`, `AUTOTEAM_SENSITIVE_PATHS`, `AUTOTEAM_MAX_DIFF_LINES`.*

## 4. "I could not check" is an answer

Most automation has two answers, and puts "the reviewer crashed" in one of them. Either way it is a lie: as
a green it lets things through, as a red it sends an agent to fix code that has nothing wrong.

Here it is a third answer, `gate:unavailable`. It says nothing about the change, it is tried again
later, and after a few times a person is told. The same idea applies when the base branch itself is broken:
the pull request waits for the repair, and is not blamed.

*Where: the exit codes of every script; each one is documented at the top of its file.*

## 5. What is merged is tested again, once a night

Some tests are too slow, or need too much around them, to run on every pull request. With
`AUTOTEAM_NIGHTLY_CMD`, they run once a night on the exact commit that is on the base branch.

If they fail, they run once more, because some tests fail one time in ten. Merges stop at the first failure.
After the second, the gate opens an issue that lists what was merged since the last good night, and the loop
picks it up like any other. From then on only a pull request that closes that issue is judged, and it must pass the
night's tests itself before it merges. No label opens that door. Once the merged result has passed too,
everything starts again.

A night that did not finish is neither. It is said, it is tried again, and it is never counted as passed.

*Where: `night_pass` in `gate_runner.sh`, `AUTOTEAM_NIGHTLY_CMD`, `AUTOTEAM_NIGHT_AT`.*

## 6. A person decides what matters, with what they need to decide

"A human in the loop" often means someone clicking *Approve* on something they do not have time to
read. When a risky change reaches you, an agent that did not write it and can only read leaves a page on the pull
request: the question in one sentence, what changes if you say yes, what if you say no, what a script
ran and what a model only read, and what could still go wrong. You should be able to answer without opening the
diff, and to open it when the page makes you want to.

*Where: `packet_prompt.md`. Turn it off with `AUTOTEAM_PACKET="0"`.*

Or decide afterwards. With `AUTOTEAM_AUTOMERGE="all"`, everything that passes merges, the slow tests run at night,
and the morning page tells you in plain words what is different, what is missing, and how to undo it. You trade
a wait before each merge for a night during which a mistake can be live. Three things stay yours: whatever carries the
`human-required` label, whatever the machine could not settle, and `.team/`, which holds its brakes.

*Where: `lane.sh`, `morning.html`.*

## 7. Correct is not the same as asked for

Tests, reviewers and the gate all start from the diff. They can tell that a change is well made. They are
poor at noticing that it answers another question, because the diff itself tells them what the question was.

So, if you turn it on, scenarios are written from the issue alone before anybody starts, in the product's
words, each with the near miss a careless reader would accept. They are kept outside the repo. When the work is
done, a model checks them on the product without seeing the diff. The author learns that
scenario 2 fails, never what it says, or it would build exactly that and nothing else.

*Where: `holdout.sh`, `AUTOTEAM_HOLDOUT="1"`. It is only as good as your issues: see `/issue-grooming`.*

### And together?

Ten changes can each be right and still not add up. A **campaign** is a plan: waves, each a few pull requests, each
closing a few issues. The loop works through it and does nothing else. When all of a wave is merged, the night's tests
run on the result, and the external reviewer checks every criterion of every issue again, on the finished product. What
is not met becomes one correction issue, twice at most. Then the next wave starts, and nobody was asked anything.

It stops when something needs a person, and says what. What the reviewer could not tell is not a pass: it stays on the
morning page, with the reason. More than half of it, and the campaign stops: that was not a review.

*Where: `intake.py`, `campaign_preview.py`, `wave.py`.*

## 8. Nothing is learned twice

An agent starts each session knowing nothing. Without help it finds again the trap the last one found, or
does not. The bundle in `knowledge/` holds what the code does not say by itself: why it is
built this way, what was tried and failed, what must never be done. Each page names the files it is
about, and that changes everything:

- **before**, an agent asks what is written about a file, and gets the two pages that matter;
- **after an edit**, a hook shows them anyway;
- **before handing over**, `kb.py touched` prints the paragraphs, from all pages, that cite a name or a file the change touches:
  its author corrects what it has just made false;
- **at the gate**, a page that points to a file that no longer exists is refused;
- **after the merge**, the external reviewer is shown those paragraphs and what was merged, and names the sentences that are false now;
- **over time**, each page is read against the code about once a month, a few a day.

What these last two find refuses no change. It counts only if a script finds the sentence in the page and its proof in the code.
Then another agent, which did not find it, checks it in the code:
- **it is a fact, and false:** it writes what stands there now, with the lines that prove it, and the external reviewer
  checks that text in the code. Refused twice, it is left to you. Once a day a script puts these in
  their pages and opens one pull request. The gate judges it like any other, and its reviewer is shown the code;
- **it is a rule or a promise, and the code does otherwise:** nothing is changed. You are asked in an issue, for the code may be what is wrong;
- **it is not false:** it leaves the list.

Close the pull request without merging, and none of it is proposed again. The morning page shows the list and what happens to each. It leaves the list when the page is corrected,
when the code is as it says again, or when you say `python3 .team/knowledge.py dismiss <id>`. Age proves nothing: `kb.py drift` lists the pages older than their code, and in a busy repo that is nearly all of them.

What does not belong there: anything the code or the git history already says. A bundle that repeats the
code goes stale and stops being read.

*Where: `.team/knowledge.py report`, `knowledge/CONTRIBUTING.md` in your repo, `/knowledge`, `/knowledge-capture`.*

### What a finished issue takes

Claude Code and Codex write down each of their sessions with its tokens. A few times a day a script reads those files,
ties each run to its pull request, and adds up. The morning page shows what a typical finished issue took, which ones took
most, and how much went to repairs and to pull requests that were closed without merging.

- Finished means: closed by a pull request that is merged, and not opened again. Work on attempts that failed counts for the issue too.
- A run without numbers is counted as unknown, never as zero. So is the review by another tool than Codex or Claude Code.
- Your own sessions are not counted, and nothing of what was said is kept.
- The shares compare the models by public list price, with the date they were read. No amount is shown: with a subscription, it would not be what you pay.

It decides nothing and stops nothing.

*Where: `.team/gate_runner.sh --costs`, `.team/journal/usage.tsv`.*

## 9. It must be easy to stop

`touch .team/PAUSE` stops everything: new work, checks, fixes, merges. It is a file and not a command
so that anything can do it, including the watchdog when your service stops answering. Before the
loop is installed, `arm.sh` proves that it works; if it does not, nothing is installed.

For one pull request, the label `paused` does the same. The label `human-required` takes it away from the
machine: nobody but you fixes or merges it.

## The same discipline, by hand

The skills are not a separate product. `/dev-workflow` follows the same order for the work you do yourself:
look at what is known, find the cause before the fix, write a plan someone else could follow, have
it reviewed by someone who did not write it. `/source-discipline` is idea 4 applied to reasoning: which source
can answer this question, and did I read that one? And your own pull requests can go through the same gate:
add the label `gate:requested`.

## Words used here

| | |
|---|---|
| **Loop** | Three cron lines: one hands out work, one judges it, one watches the service |
| **Orchestrator** | The agent woken every hour that picks issues and hands them out. It writes no code |
| **Doer** | An agent that writes code, on one issue, in one worktree |
| **Gate** | Everything between a pull request and its merge |
| **External reviewer** | The model that did not write the code. Codex by default |
| **Lane** | Light, ordinary or risk: how much a change is checked |
| **Bundle** | The `knowledge/` folder; each page is a **concept** |
| **Arm** | Install the cron lines. **Disarm**: remove them |

The `autoteam` in file and variable names is the project's former name. It stayed so that existing
installations keep working.
