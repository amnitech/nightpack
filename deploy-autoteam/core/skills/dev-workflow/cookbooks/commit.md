# Commit Cookbook

Analyze changes and create well-structured commits. Supports natural language file targeting. Acts on git directly — no artifact file.

**Input**: `$ARGUMENTS` — optional target description and/or commit message hint, or omit for auto-analysis.

> Commit only when the user asks (you're here because they did). If you're on the default branch, create a feature branch first — direct work on the protected branch is for the repo owner's explicit pushes only.

---

## Phase 1: ANALYZE — Understand What Changed

Run in parallel:
1. `git status` — see all modified and untracked files
2. `git diff` — see unstaged changes
3. `git diff --staged` — see already-staged changes
4. `git log --oneline -5` — see recent commit style

**CHECKPOINT**: Changes understood before proceeding.

---

## Phase 2: TARGET — Determine What to Stage

If `$ARGUMENTS` contains a target description, interpret it:

| Input | Action |
|-------|--------|
| (blank) | Stage all relevant changes (but respect safety checks) |
| `staged` | Use current staging as-is |
| `*.py` / `python files` | `git add "*.py"` |
| `{module/dir}` | `git add {path/to/module}/` |
| `except tests` | Add all, then `git reset '*test*' '*spec*'` |
| `only new files` | Add only untracked files |
| `the X changes` | Interpret from diff context |

**Safety checks** (automatic, no user prompt needed):
- `.env*`, credential files, cookies, login/token scripts, anything with secrets → NEVER stage, skip silently (should be gitignored — but never force-add)
- API/response dumps (`*_response.json` and similar) → skip
- Large binaries → skip and note in output
- Generated files → include only if they're part of the build

---

## Phase 3: CLASSIFY — Determine Commit Type

Based on the changes, classify (match the repo's conventional-commit history):

| Type | When |
|------|------|
| `feat` | New functionality |
| `fix` | Bug fix |
| `refactor` | Code restructuring, no behavior change |
| `test` | Adding or modifying tests |
| `docs` | Documentation only |
| `chore` | Build, config, dependencies |
| `style` | Formatting, whitespace |
| `perf` | Performance improvement |

Use a scope that names the affected subsystem — match the scopes already seen in `git log`.

---

## Phase 4: GROUP — Split if Needed

If changes span multiple unrelated concerns, split into multiple commits.

For each logical group:
- Which files belong together
- What type of change it is
- Commit message for that group

---

## Phase 5: DRAFT — Write Commit Message

Follow conventional commit format. Aim for **substantive** messages: a precise subject, then a body that explains the WHY, the root cause (for fixes), and the test outcome.

```
{type}({scope}): {concise description}

{Body explaining WHY, not WHAT — the diff shows what. For fixes, name the
root cause and where it lived (upstream/downstream). Note the test result.}

Refs #{issue} | Fixes #{issue}   (if applicable)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>
```

**Attribution:**
- End the message with the `Co-Authored-By: Claude …` trailer (the harness requirement; matches the autoteam loop's own commits).
- Use the model name from the current session if different.
- Keep the subject line under ~72 characters; the body can be detailed.
- Write it as the engineer's own reasoning — the attribution trailer is the only AI marker.

If `$ARGUMENTS` contains a message hint, use it as the basis.

---

## Phase 6: EXECUTE — Stage and Commit

1. If on the default branch, branch first: `git checkout -b {type}/{slug}`.
2. Stage specific files (NEVER `git add -A` / `git add .` unless targeting all changes).
3. Create the commit using a HEREDOC for the message:

```bash
git add {file1} {file2} {file3}
git commit -m "$(cat <<'EOF'
{type}({scope}): {subject}

{body}

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>
EOF
)"
```

4. Verify with `git status` after commit

If committing multiple groups, repeat for each group in logical order.

> **Pushing** (only if the user asks): follow the repo's push policy. Feature branches push normally
> (`git push -u origin {branch}`); a protected branch may require the owner's direct push.

---

## Done

Report:
- Commit hash(es) created
- Files committed
- Suggest next step: `/dev-workflow pr` to create a pull request

### Examples

```
/dev-workflow commit                          # All changes
/dev-workflow commit python files             # *.py only
/dev-workflow commit {module}                 # one module/dir only
/dev-workflow commit except requirements.lock # Exclude specific
/dev-workflow commit only the new files       # Untracked only
/dev-workflow commit staged                   # Already-staged only
/dev-workflow commit the parser changes       # Context-based targeting
```
