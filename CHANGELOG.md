# Changelog

## Unreleased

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
