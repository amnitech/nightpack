#!/usr/bin/env bash
# knowledge.sh — does the knowledge part install into any repo, and do its checks catch what they claim?
# Hermetic: scratch repos, no network, no model. Usage: bash nightpack/test/knowledge.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export TMPDIR="$tmp" PYTHONDONTWRITEBYTECODE=1
failed=0
is() {  # name, expected, actual
	if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1 (expected '$2', got '$3')"; failed=1; fi
}
has() { if grep -qF -- "$2" <<< "$3"; then echo "ok    $1"; else echo "FAIL  $1 (no '$2' in: ${3:0:300})"; failed=1; fi; }
newrepo() { git init -q -b trunk "$tmp/$1"; cd "$tmp/$1" || exit 1; mkdir -p "src/a b"; echo 'x = 1' > src/pay.py; echo y > "src/a b/z.py"; git add .; git commit -qm base; }
kb() { python3 scripts/knowledge/kb.py "$@"; }

echo "== install"
newrepo empty; out="$(python3 "$KIT/core/install.py" . 2>&1)"; is "installs into an empty repo" 0 $?
has "says dev-workflow was left out, and why" "left out: dev-workflow" "$out"
is "leaves no unfilled blank" "" "$(grep -rlE '\{\{[A-Z_]+\}\}' knowledge scripts .claude)"
before="$(find . -path ./.git -prune -o -type f -exec cksum {} + | sort)"
python3 "$KIT/core/install.py" . >/dev/null 2>&1; is "running it twice succeeds" 0 $?
is "and changes nothing" "$before" "$(find . -path ./.git -prune -o -type f -exec cksum {} + | sort)"
git add .; git commit -qm install; bash scripts/knowledge/kb_gate.sh trunk >/dev/null 2>&1; is "the fresh bundle passes its own gate" 0 $?

newrepo used; mkdir -p .claude/skills/knowledge .claude/agents
echo mine > .claude/skills/knowledge/SKILL.md; echo mine > .claude/agents/code-reviewer.md
echo '{"model":"x","hooks":{"PostToolUse":[{"matcher":"Bash","hooks":[]}]}}' > .claude/settings.json
python3 "$KIT/core/install.py" . >/dev/null 2>&1; is "installs into a repo that has its own setup" 0 $?
is "keeps its skill" mine "$(cat .claude/skills/knowledge/SKILL.md)"
is "keeps its agent" mine "$(cat .claude/agents/code-reviewer.md)"
is "keeps its settings and adds the hook" "x 2" "$(python3 -c 'import json; d=json.load(open(".claude/settings.json")); print(d["model"], len(d["hooks"]["PostToolUse"]))')"

newrepo mention; mkdir .claude
echo '{"permissions":{"allow":["Read(./scripts/knowledge/hook_post_edit.sh)"]}}' > .claude/settings.json
python3 "$KIT/core/install.py" . knowledge >/dev/null 2>&1; is "installs despite a permission naming the hook" 0 $?
python3 - "$tmp/empty/.claude/settings.json" <<'PYTHON'
import json, sys
expected = json.load(open(sys.argv[1]))
expected["permissions"] = {"allow": ["Read(./scripts/knowledge/hook_post_edit.sh)"]}
sys.exit(json.load(open(".claude/settings.json")) != expected)
PYTHON
is "the permission stays alongside the same hook as a clean install" 0 $?

newrepo hooked; mkdir .claude; cp "$tmp/empty/.claude/settings.json" .claude/
python3 "$KIT/core/install.py" . knowledge >/dev/null 2>&1; is "accepts a pre-existing edit hook" 0 $?
is "does not duplicate it on a fresh install" "$(cat "$tmp/empty/.claude/settings.json")" "$(cat .claude/settings.json)"

# name, matcher, command, hook groups expected afterwards
matcher() {
	newrepo "$1"; mkdir .claude
	M="$2" C="$3" python3 -c 'import json, os; print(json.dumps({"hooks": {"PostToolUse": [{"matcher": os.environ["M"], "hooks": [{"type": "command", "command": os.environ["C"]}]}]}}))' > .claude/settings.json
	python3 "$KIT/core/install.py" . knowledge >/dev/null 2>&1
	is "$1" "$4" "$(python3 -c 'import json; print(len(json.load(open(".claude/settings.json"))["hooks"]["PostToolUse"]))')"
}
ours='bash "$CLAUDE_PROJECT_DIR/scripts/knowledge/hook_post_edit.sh"'
matcher "the same command after Bash only does not count" Bash "$ours" 2
matcher "nor after some edits only" "Edit" "$ours" 2
matcher "after every tool, it does" "*" "$ours" 1
matcher "whatever the spelling of the variable" "Edit|Write|MultiEdit|NotebookEdit" "${ours/\$CLAUDE_PROJECT_DIR/\${CLAUDE_PROJECT_DIR\}}" 1

for bad in '{"hooks":{"PostToolUse":[{"matcher":"Bash"}]}}' '{"hooks":{"PostToolUse":[{"hooks":{}}]}}' '{"hooks":{"PostToolUse":{}}}' '{"hooks":null}'; do
	newrepo "bad$((n=${n:-0}+1))"; mkdir .claude; echo "$bad" > .claude/settings.json
	python3 "$KIT/core/install.py" . knowledge >/dev/null 2>&1; is "malformed hooks are reported" 1 $?
	is "and left alone" "$bad" "$(cat .claude/settings.json)"
done

cd "$tmp/empty" || exit 1; cp .claude/settings.json "$tmp/settings"; echo '{}' > .claude/settings.json
out="$(python3 "$KIT/core/install.py" . knowledge 2>&1)"; is "a removed hook is not an error" 0 $?
is "it stays removed" '{}' "$(cat .claude/settings.json)"
has "and the way back is said" 'delete "hook" from .nightpack.json' "$out"
cp "$tmp/settings" .claude/settings.json

newrepo other; mkdir knowledge .claude; echo hello > knowledge/notes.txt; echo '{ // comment' > .claude/settings.json
out="$(python3 "$KIT/core/install.py" . knowledge 2>&1)"; is "refuses a knowledge/ that is something else" 1 $?
is "and leaves it alone" "notes.txt" "$(ls knowledge)"
newrepo broken; mkdir .claude; echo '{ // comment' > .claude/settings.json
python3 "$KIT/core/install.py" . knowledge >/dev/null 2>&1; is "says so when settings.json cannot be read" 1 $?
is "and leaves it as it was" '{ // comment' "$(cat .claude/settings.json)"
newrepo full; mkdir -p .team/.bootstrap; cp "$KIT/test/fixtures/example-findings.json" .team/.bootstrap/findings.json
python3 "$KIT/core/install.py" . skills >/dev/null 2>&1; is "with findings, dev-workflow is installed" 0 $?
is "and filled in" "" "$(grep -rlE '\{\{(PROJECT_MAP|VALIDATE_CMD)\}\}' .claude/skills/dev-workflow --include=*.md)"

echo "== the loop: write, find, check"
cd "$tmp/empty" || exit 1
echo "== privacy"
kb privacy >/dev/null 2>&1; is "the starter bundle has no matches" 0 $?
echo 'Sample Client' > "$tmp/terms"
echo 'sample client' > knowledge/log.d/note.md
echo 'person@example.test' > knowledge/decisions/one.md
echo '/Users/example/src' > knowledge/ROUTING.md
echo 'sample client' > 'knowledge/Sample Client.md'
out="$(kb privacy --terms "$tmp/terms" 2>&1)"; is "flags likely personal data" 1 $?
has "checks log entries" "log.d/note.md:1: possible private term" "$out"
has "checks concepts" "one.md:1: possible email address" "$out"
has "checks generated indexes" "ROUTING.md:1: possible home directory" "$out"
has "masks sensitive filenames" "[redacted path]" "$out"
is "does not print matched values" "" "$(grep -Ei 'person@|/Users/|sample client' <<< "$out")"
kb privacy --terms "$tmp/missing" >/dev/null 2>&1; is "reports missing local terms" 2 $?
ln -s "$tmp/terms" knowledge/linked.md
kb privacy >/dev/null 2>&1; is "refuses linked Markdown" 2 $?
rm knowledge/linked.md; git restore knowledge/ROUTING.md; rm knowledge/decisions/one.md 'knowledge/Sample Client.md'
scan() { printf '%s\n' "$2" > knowledge/log.d/note.md; kb privacy --terms "$tmp/terms" >/dev/null 2>&1; is "$1: $2" "$3" $?; }
for text in 'src/home/index.ts' 'api/users/profile' 'GET /users/{id}' 'git@github.com:owner/project.git' 'ssh://git@example.org/owner/project'; do scan "not personal" "$text" 0; done
for text in '/home/someone/src' 'see (/Users/someone/src)' '{"dir":"C:\\Users\\dev\\src"}' 'digit@example.org' 'git@example.org' 'alice@例子.中国'; do scan "personal" "$text" 1; done
printf '\357\273\277Sample Client\n' > "$tmp/terms"; scan "terms saved with a byte order mark" "sample client" 1
rm knowledge/log.d/note.md

concept() {  # file, code_path, body
	printf -- "---\ntype: Decision\ntitle: Pay Once\ndescription: A retry must not charge twice.\ncode_paths:\n- %s\ntimestamp: '%s'\n---\n\n# Pay once\n\n%s\n" "$2" "${STAMP:-2020-01-01T00:00:00+00:00}" "$3" > "$1"
}
concept knowledge/decisions/pay-once.md src/pay.py "See [how](/CONTRIBUTING.md)."
kb validate --strict >/dev/null 2>&1; is "a good concept validates" 0 $?
kb reindex --check >/dev/null 2>&1;  is "a missing index entry is noticed" 1 $?
kb reindex >/dev/null 2>&1; has "reindex adds it" "(pay-once.md)" "$(cat knowledge/decisions/index.md)"
has "a file leads to its concept" "decisions/pay-once.md" "$(kb route src/pay.py 2>&1)"
has "so does a word" "decisions/pay-once.md" "$(kb search charge 2>&1)"
has "a concept older than its code is listed" "decisions/pay-once.md" "$(kb drift 2>&1)"
bad() {  # name, expected message
	out="$(kb validate 2>&1)"; is "refused: $1" 1 $?; has "  and named" "$2" "$out"
}
D=knowledge/decisions/pay-once.md
concept $D src/gone.py x;                       bad "a path that does not exist" "src/gone.py"
concept $D src/pay.py "[a](/domain/nope.md)";   bad "a broken link" "/domain/nope.md"
STAMP=yesterday concept $D src/pay.py x;        bad "a bad timestamp" "yesterday"
echo secret > local.env; echo local.env > .gitignore
concept $D local.env x;                         bad "a path only this machine has" "gitignored"
echo "no frontmatter" > $D;                     bad "a concept without frontmatter" "pay-once.md"
concept $D src/pay.py 'In code: `[a](nope.md)`.'; echo "- oops" > knowledge/log.d/2026-01-01-x.md; bad "a log entry without its title" "2026-01-01-x.md"
echo "## 2026-01-01 — Paid once" > knowledge/log.d/2026-01-01-x.md
kb validate --strict >/dev/null 2>&1; is "a link shown as code is not a link" 0 $?

echo "== the hook"
hook() { printf '{"session_id":"%s","tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" "$3" | bash scripts/knowledge/hook_post_edit.sh; }
has "editing a file shows its concept" "pay-once" "$(hook s1 Edit "$PWD/src/pay.py")"
is "session ID stays out of cache names" "0" "$(test ! -e "$tmp/kb_route.s1"; echo $?)"
has "another session receives its own reminder" "pay-once" "$(hook second Edit "$PWD/src/pay.py")"
shared="$tmp/kb_route.$(printf s9 | sha256sum | cut -d' ' -f1)"; mkdir "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$shared"
hook s9 Edit "$PWD/src/pay.py" >/dev/null; is "a linked cache is not used" "" "$(ls "$tmp/elsewhere")"
rm "$shared"; mkdir -m 777 "$shared"; hook s9 Edit "$PWD/src/pay.py" >/dev/null; is "an open one is closed" "drwx------" "$(ls -ld "$shared" | cut -c1-10)"
is "once per session"            "" "$(hook s1 Edit "$PWD/src/pay.py")"
is "silent when nothing matches" "" "$(hook s2 Edit "$PWD/src/a b/z.py")"
is "silent for other tools"      "" "$(hook s3 Bash "$PWD/src/pay.py")"
is "silent on bad input"         "0" "$(echo nonsense | bash scripts/knowledge/hook_post_edit.sh; echo $?)"
git add .; git commit -qm concept; git worktree add -q "$tmp/wt" -b wt
has "works from a worktree, with the main checkout's hook" "pay-once" "$(hook s4 Edit "$tmp/wt/src/pay.py")"

echo "== what a change touches"
touched() { kb touched "$@" 2>&1; }
git checkout -q -b names trunk; mkdir -p knowledge/domain
page() { printf -- "---\ntype: Reference\ntitle: %s\ndescription: d\ntimestamp: '2026-01-01T00:00:00+00:00'\n---\n\n%s\n" "$1" "$2" > "knowledge/domain/$1.md"; }
printf 'def refund_order():\n    return LIMIT_DAYS\n\n\ndef other_thing():\n    pass\n' > src/refund.py
page refunds "# Limits

\`refund_order\` stops after 30 days.

Nothing about code here.

- \`other_thing\` is never called.
- In \`src/refund.py\`, one file.
| \`LIMIT_DAYS\` | 30 |"
page prose 'The refund_order function, without backticks.'; page longer 'See `refund_orders` and `my_refund_order`.'
git add .; git commit -qm names; git checkout -q -b names2
is "nothing changed: nothing to read" "1" "$(touched names >/dev/null; echo $?)"
sed -i.bak 's/LIMIT_DAYS$/2 * LIMIT_DAYS/' src/refund.py; rm src/*.bak; out="$(touched names)"
has "not committed yet: the line that cites it" '| `LIMIT_DAYS` | 30 |' "$out"; has "and the file, with its heading" '[Limits]' "$out"
is "not the paragraphs about something else" 0 "$(grep -c 'never called\|Nothing about\|stops after' <<< "$out")"
sed -i.bak 's/refund_order()/give_back()/' src/refund.py; rm src/*.bak; git commit -qam renamed; out="$(touched names)"
echo 'def other_thing(): pass' > src/brand_new.py; has "a new file that git does not know yet" 'never called' "$(touched names)"; rm src/brand_new.py
has "a name that is gone" 'stops after 30 days' "$out"; is "only that name, in backticks" 0 "$(grep -c 'my_refund\|without backticks' <<< "$out")"
is "the one that is gone comes first" '`refund_order` stops after 30 days.' "$(kb touched names --json | python3 -c 'import json,sys; print(json.load(sys.stdin)["paragraphs"][0]["text"])')"
has "what does not fit is counted" "2 more paragraph(s)" "$(touched names --max 40)"
is "too long to print is not \"nothing\"" 0 "$(touched names --max 1 >/dev/null; echo $?)"
git rm -q knowledge/domain/refunds.md; git commit -qm gone; git mv src/refund.py "src/re fund.py"; git commit -qm moved
has "a finished change, with the pages of that day" 'stops after 30 days' "$(touched names..names2~2 --at names2~2)"
has "a file that moved is a file that is gone" '`src/refund.py`, one file' "$(touched names2~1..names2 --at names2~2)"
is "a day without a range too" 2 "$(touched names --at names >/dev/null; echo $?)"
is "a range without its day is refused" 2 "$(touched names..names2 >/dev/null; echo $?)"; is "an unknown base is not \"nothing\"" 2 "$(touched nowhere >/dev/null; echo $?)"
git checkout -q wt 2>/dev/null || git checkout -q trunk

echo "== the gate"
git checkout -q -b change; echo 'x = 2' > src/pay.py; echo z > "src/a b/new.py"; git add .; git commit -qm c
out="$(bash scripts/knowledge/kb_gate.sh trunk 2>&1)"; is "a sound branch passes" 0 $?
has "and names the concepts it touches" "decisions/pay-once.md" "$out"
has "an unknown base is said, not shown as clean" "NOT MEASURED" "$(bash scripts/knowledge/kb_gate.sh nowhere 2>&1)"
concept $D src/pay.py x; sed -i.bak 's/Pay Once/Pay Twice/' $D
bash scripts/knowledge/kb_gate.sh trunk >/dev/null 2>&1; is "an outdated index does not" 1 $?

[ "$failed" = 0 ] || { echo "KNOWLEDGE FAIL"; exit 1; }
echo "KNOWLEDGE PASS"
