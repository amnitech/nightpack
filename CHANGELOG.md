# Changelog

## Unreleased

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

**To upgrade a deployed repo:** pause it, copy `codex_review.sh`, `merge_pr.sh`, `run_orchestrator.sh`, `render.sh` and the two `.tmpl` files from `nightpack/core/team/` into `.team/`, add the new keys of `autoteam.config.example.sh` to your config, render the two templates again with `.team/render.sh`, commit to the base branch, unpause.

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
2. Copy `nightpack/core/team/codex_review.sh` over `.team/codex_review.sh`.
3. In `.team/orchestrator.md`, replace sections 3 and 4 with those of `nightpack/core/team/orchestrator.md.tmpl`, filling in your label and validate command.
4. Commit both to `main`, then `rm .team/PAUSE`.
5. Look again at the pull requests the loop merged on its own: compare each merge with its review in `.team/journal/`.

### Renamed

`autoteam-kit` is now `nightpack`, and `/deploy-autoteam` is now `/nightpack`. GitHub redirects the old address. Run `./install.sh` again, then remove the old `deploy-autoteam` link from your skills folder. Deployed repos keep working: `.team/` and the `AUTOTEAM_*` settings have not moved.
