# Types, priorities, efforts: the one list

Used by `/issue-grooming` and by `triage-agent`. `.team/intake.py` accepts these words and no others.

| Type (one) | |
|---|---|
| `bug` | It does not do what it should, or fails without saying so |
| `feature` | Something new. Many repos call it `enhancement`: use the label that exists |
| `security` · `performance` | A weakness somebody could use · too slow or too heavy, with a number |
| `breaking` | It changes what others rely on |
| `docs` · `chore` | Words only · upkeep nobody outside sees |
| `question` | Nobody knows yet what is asked |

| Priority (one) | |
|---|---|
| `P0` | Production down, money wrong, data lost or exposed |
| `P1` | A production bug users meet, or wrong numbers on screen, or every PR blocked |
| `P2` | An improvement, a bug with an easy way around, a defect that only the team sees |
| `P3` | Polish |

| Effort (one) | |
|---|---|
| `low` | One file or function |
| `medium` | A few files of one part |
| `high` | Several parts, or something to design first |

**Areas**: the area labels the repo already has, as many as it touches.

**A priority is not a go.** It says how much it matters, not that it is ready: that takes criteria, and nothing left to decide.

## Changing labels

- Read what is there (`gh label list`, `gh issue view <N> --json labels`) and add only what is missing. Never create a label.
- Never remove or replace one. Two priorities, or two types: leave both and ask the person which.
- Afterwards read the issue again and check what it carries now. If the command failed halfway, add what is missing, no more.
