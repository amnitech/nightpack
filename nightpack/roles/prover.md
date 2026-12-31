# Prover: a script, not an agent

```bash
python3 <skill>/core/prove.py <repo>              # fast
python3 <skill>/core/prove.py <repo> --times 3    # thorough
```

Thorough: after that, each probe of each of the `parts` goes once through the whole checks. Count that many runs more, and say so to the owner.

For the first tests of a repo that had none (step `verify`): `python3 <skill>/core/prove.py <repo> --tests`. Not proven there: `back build`.

It runs the project's own commands as you, in copies with a git of their own. It says how long it will take after the first run. It writes `proof.json` itself, and nobody edits that file. "Not proven" is a
result, not an accident: close the step, the plan deals with it. Only two things send you back:
- a command that lacks something in a fresh copy (`npm ci`, a test config): `back picture`, and correct `prepare_cmd`;
- a probe that does not work: `back survey-tests`.

The project's own tests fail, or change their answer: do not touch them. It goes to the plan as it is.
