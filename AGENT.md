# Working on Nightpack

Nightpack installs a GitHub automation loop into other repositories. Edit source files under
`nightpack/core/`. The installer copies or renders them into the target repository. Use a
scratch Git repository for installation tests. Keep real credentials and cron jobs out of tests.

- Keep Claude Code as the default orchestrator. Preserve the separation between authors,
  independent reviewers and the scripts that decide whether a change may merge.
- Keep automatic merging opt-in. Preserve pause, cooldown and human-review decisions.
  An unavailable check must never count as approval.
- Keep the knowledge tools usable offline with Python's standard library. Use synthetic
  examples and relative paths. Review notes, metadata and generated indexes for private
  details before committing. Never paste raw transcripts, customer data or credentials.
- Add a regression to the relevant script under `nightpack/test/`. Run it from the kit root,
  for example `bash nightpack/test/knowledge.sh`. The CI matrix is in
  `.github/workflows/self-tests.yml`. Run the full matrix for changes across components.
- Keep setup and update instructions in `docs/setup.md` consistent with the installer.
