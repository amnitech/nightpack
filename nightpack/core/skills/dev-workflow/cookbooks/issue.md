# Issue Cookbook

Create well-structured GitHub issues from conversation context. Classifies bug vs feature, finds the right template, validates with a subagent, and submits via `gh`.

**Input**: `$ARGUMENTS` — description of the bug or feature, or omit to use recent conversation context.

---

## Phase 1: CLASSIFY — Bug or Feature?

### 1.1 Determine Issue Type

Analyze `$ARGUMENTS` and recent conversation context:

| Signal | Type |
|--------|------|
| Error, crash, unexpected behavior, regression, broken, error storm | **bug** |
| New capability, improvement, enhancement, "would be nice" | **feature** |
| Unclear | ASK the user: "Is this a bug report or a feature request?" |

### 1.2 Extract Key Details

From the conversation context, gather:

**For bugs:**
- What broke (symptom)
- Steps that triggered it (repro)
- Expected vs actual behavior
- Error messages, stack traces, or error codes
- Which component/workflow was involved (which stack, which entry point, which mode)

**For features:**
- The problem being solved
- Who it affects (which user role)
- Proposed solution (if discussed)

**CHECKPOINT**: Issue type determined. Key details extracted from conversation.

---

## Phase 2: DISCOVER — Find Template and Context

### 2.1 Find Issue Template

```bash
ls .github/ISSUE_TEMPLATE/ 2>/dev/null
```

| Type | Template |
|------|----------|
| bug | `.github/ISSUE_TEMPLATE/bug_report.md` |
| feature | `.github/ISSUE_TEMPLATE/feature_request.md` |

Read the matching template. If no template found, scan `.github/` subfolders, then fall back to the sensible default sections in Phase 3.

### 2.2 Gather Codebase Context

Launch a subagent (`codebase-explorer`, or `triage-agent` if you also want labels suggested) to gather evidence relevant to the issue:

**For bugs** — Validate and locate:
- Search for the error message / symptom / error code in the codebase
- Identify the file(s) and function(s) involved (the relevant stack — see the project map)
- For bugs touching an external contract or a vendored/reference source, check it — is the bad state created upstream?
- Check recent git history for related changes: `git log --oneline -20 --all -- {relevant paths}`
- Determine the subsystem scope
- Note any related open issues: `gh issue list --search "{keywords}" --limit 5`

**For features** — Find integration points:
- Identify which stack(s) would be affected
- Find the interfaces or modules the feature would touch (endpoints, handlers, hooks, builders)
- Check for existing partial implementations or TODOs
- Note any related open issues: `gh issue list --search "{keywords}" --limit 5`

**CHECKPOINT**: Template loaded (or default). Codebase context gathered. No duplicate issues found.

---

## Phase 3: DRAFT — Fill the Template

Fill every section using the extracted details and subagent findings.

### Bug Report Sections

| Section | Source |
|---------|--------|
| Summary | Conversation context — what broke, severity |
| Steps to Reproduce | User's repro steps or inferred from context |
| Expected vs Actual | From conversation |
| User Flow | ASCII diagram showing where it breaks (mark with `[X]`) |
| Environment | which env, version/flag, platform, browser if UI |
| Logs | Any error output / error code / event frame from the conversation |
| Impact | Affected workflows, repro rate, workaround if known |
| Scope | Subsystem + stack(s) from subagent findings |
| Suspected Layer | upstream (origin) vs downstream (symptom), if known |

### Feature Request Sections

| Section | Source |
|---------|--------|
| Problem | From conversation — what, who, how often |
| Proposed Solution | From conversation or subagent findings |
| User Flow (before/after) | ASCII diagrams showing current pain and proposed improvement |
| Alternatives Considered | From conversation or subagent research |
| Scope | Stacks affected, breaking changes, data/schema changes |
| Security Considerations | Assess from the nature of the feature (auth, access control, webhooks, anything security-sensitive) |
| Definition of Done | Draft acceptance criteria based on the proposed solution |

### Draft Rules

- Write clearly and concisely — an engineer who wasn't in this conversation should understand it
- Include `file:line` references from subagent findings where relevant
- Don't speculate about root cause in bug reports — state symptoms and evidence (root-causing is `/dev-workflow debug`'s job)
- For features, be specific about what "done" looks like
- Keep user-facing examples in plain language (no raw internal data structures)

**CHECKPOINT**: All template sections filled. Issue is self-contained and actionable.

---

## Phase 4: REVIEW — Validate the Draft

Present the full draft to the user before submitting:

```markdown
## Issue Preview ({bug|feature})

**Title**: {title}

{full issue body}

---

Ready to submit? (Y/n)
```

If the user requests changes, revise and re-present.

---

## Phase 5: SUBMIT — Create the Issue

### 5.1 Determine Labels

Based on classification and scope (confirm labels exist with `gh label list` first; create the issue without a missing label rather than failing):

```bash
# Bug
gh issue create --label "bug" --label "{scope}" ...

# Feature
gh issue create --label "enhancement" --label "{scope}" ...
```

### 5.2 Create the Issue

```bash
gh issue create \
  --title "{title}" \
  --label "{labels}" \
  --body "$(cat <<'EOF'
{filled template body}
EOF
)"
```

### 5.3 Verify

```bash
gh issue view --json number,url,title,labels
```

---

## Phase 6: REPORT — Summary

```markdown
## Issue Created

**Issue**: #{number}
**URL**: {url}
**Title**: {title}
**Type**: {bug|feature}
**Labels**: {labels}

### Context Gathered

- Subsystem: {scope}
- Stack(s): {which stacks}
- Related issues: {links or "None"}

### Next Steps

- {For bugs}: `/dev-workflow debug #{number}` to investigate
- {For features}: `/dev-workflow prd` to write requirements, or `/dev-workflow plan` to design
```

---

## Examples

```
/dev-workflow issue                            # Use recent conversation context
/dev-workflow report this to gh                 # Same — infer from context
/dev-workflow log this bug in github            # Bug from context
/dev-workflow create a feature request for X    # Feature with description
/dev-workflow gh issue: uploads fail silently when the file is over 10MB  # Bug with description
```
