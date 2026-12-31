#!/usr/bin/env bash
# install.sh — does setup write what it should, and does an update keep what is yours?
# Hermetic: scratch repos, no network, no model. Usage: bash nightpack/test/install.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t PYTHONDONTWRITEBYTECODE=1
failed=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s\n      got      %s\n      expected %s\n' "$1" "$2" "$3"; failed=1; sed 's/^/      | /' "$tmp/out" | tail -12; fi; }
cp -R "$KIT" "$tmp/kit"     # a copy, so that a newer nightpack can be played
install() { python3 "$tmp/kit/core/install.py" "$@" > "$tmp/out" 2>&1; }
said() { grep -c -- "$1" "$tmp/out"; }
state() { find . -path ./.git -prune -o -type f -exec cksum {} + | sort; }
repo() { git init -q -b main "$tmp/$1"; cd "$tmp/$1" || exit 1; echo x > app.py; git add .; git commit -qm base; }
findings() {  # python that edits f
	mkdir -p .team/.bootstrap
	python3 - "$KIT/test/fixtures/example-findings.json" "$PWD" "${1:-pass}" > .team/.bootstrap/findings.json <<-'PY'
		import json, sys
		f = json.load(open(sys.argv[1])); f["repo"]["root"] = sys.argv[2]; exec(sys.argv[3]); print(json.dumps(f))
	PY
}
cfg() { bash -c "source .team/autoteam.config.sh; $1"; }

echo "== a new repo"
repo "my repo"
install . loop; ok "the loop without findings: refused, and it says what to run" "$? $(said 'run /nightpack')" "1 1"
findings 'f["surprise"] = 1'; install . loop; ok "findings that break the schema: nothing is written" "$? $(ls -A .team | paste -sd' ' -)" "1 .bootstrap"
findings 'f["validate_cmd"] = ""'; install . loop; ok "nor without a validate command" "$? $(ls -A .team | paste -sd' ' -) $([ -e .nightpack.json ]; echo $?)" "1 .bootstrap 1"
findings; before="$(state)"; install . loop knowledge skills agents --print; ok "--print announces, and writes nothing" "$? $(said 'Nothing was written') $([ "$before" = "$(state)" ]; echo $?)" "0 1 0"
install . loop knowledge skills agents; ok "everything is installed" "$?" 0
ok "the local dashboard is installed" "$(test -f .team/dashboard.html && test -f .team/dashboard.py; echo $?)" 0
ok "no blank is left unfilled" "$(grep -rnE '\{\{|<[a-z]+ (cmd|doer)>' .team .claude knowledge scripts --include=* 2>/dev/null | grep -v '/kb.py:' | head -3)" ""
ok "the config loads and says what was found" "$(cfg 'echo "$AUTOTEAM_VALIDATE_CMD|$AUTOTEAM_REPO|$AUTOTEAM_DOERS|$AUTOTEAM_AUTOMERGE$AUTOTEAM_PACKET$AUTOTEAM_HOLDOUT"')" "make ci|$PWD|backend-engineer frontend-engineer infra-engineer|010"
ok "each kind of work has its agent, with its commands" "$(grep -c 'npx vitest run' .claude/agents/frontend-engineer.md) $(grep -c 'pytest' .claude/agents/backend-engineer.md) $(grep -c 'stack root is `.`' .claude/agents/infra-engineer.md)" "1 1 1"
ok "scripts can run" "$([ -x .team/gate_runner.sh ] && [ -x .team/lane.sh ]; echo $?)" 0
ok "/dev-workflow knows the commands" "$(grep -c '^| typescript | `web` | `npx vitest run`' .claude/skills/dev-workflow/SKILL.md)" 1
ok "what runs is ignored, what decides is not" "$(mkdir -p .team/journal/gates; touch .team/PAUSE .team/.gate.lock .team/journal/gates/x; git status --short --untracked-files=all | grep -cE 'PAUSE|lock|gates|findings') $(git status --short -uall | grep -c '.team/lane.sh')" "0 1"
rm .team/PAUSE; before="$(state)"; install .; ok "running it again changes nothing" "$? $([ "$before" = "$(state)" ]; echo $?)" "0 0"
git add -A; git commit -qm nightpack

echo "== an update"
echo "# newer" >> "$tmp/kit/core/team/lane.sh"; echo "newer" >> "$tmp/kit/core/agents/code-reviewer.md"; echo "newer" >> "$tmp/kit/core/agents/docs-impact.md"
echo "newer" >> "$tmp/kit/core/skills/knowledge/SKILL.md"
sed -i.bak 's/^AUTOTEAM_K=.*/&\n# What it is for.\nAUTOTEAM_NEW_THING="a b"   # said here/' "$tmp/kit/core/team/autoteam.config.example.sh"; rm "$tmp/kit/core/team/"*.bak
echo "mine" >> .claude/agents/code-reviewer.md; rm .claude/agents/web-researcher.md; rm -r .team/.bootstrap
sed -i.bak 's/^AUTOTEAM_VALIDATE_CMD=.*/AUTOTEAM_VALIDATE_CMD="make all"/' .team/autoteam.config.sh; rm .team/*.bak
install .; ok "it works without the findings" "$?" 0
ok "untouched files are updated" "$(tail -1 .team/lane.sh) $(tail -1 .claude/agents/docs-impact.md) $(tail -1 .claude/skills/knowledge/SKILL.md)" "# newer newer newer"
ok "an agent you edited is kept, and you are told" "$(tail -1 .claude/agents/code-reviewer.md) $(said 'code-reviewer.md (yours; there is a newer one)')" "mine 1"
ok "one you removed stays removed" "$([ -e .claude/agents/web-researcher.md ]; echo $?)" 1
ok "your settings are kept, new ones are added" "$(cfg 'echo "$AUTOTEAM_VALIDATE_CMD|$AUTOTEAM_NEW_THING"') $(grep -c 'What it is for' .team/autoteam.config.sh)" "make all|a b 1"
ok "what quotes your settings follows them" "$(grep -c 'make all' .team/orchestrator.md) $(grep -c 'make all' .claude/agents/backend-engineer.md) $(grep -c 'gate runs):\*\* `make all`' .claude/skills/dev-workflow/SKILL.md)" "$(grep -c 'VALIDATE_CMD}}' "$KIT/core/team/orchestrator.md.tmpl") 1 1"
before="$(state)"; install .; ok "and again: nothing to do" "$? $([ "$before" = "$(state)" ]; echo $?)" "0 0"
git add -A; git commit -qm update
echo "# mine" >> .team/merge_pr.sh; install .; ok "a script you edited, nothing newer: kept" "$? $(tail -1 .team/merge_pr.sh)" "0 # mine"
echo "# newest" >> "$tmp/kit/core/team/merge_pr.sh"; install .; ok "a newer one exists: it is a problem, not a silence" "$? $(tail -1 .team/merge_pr.sh)" "1 # mine"
install . --theirs; ok "--theirs refuses what git could not give back" "$? $(tail -1 .team/merge_pr.sh)" "1 # mine"
git commit -qam mine; install . --theirs; ok "and takes the new one once it is committed" "$? $(tail -1 .team/merge_pr.sh)" "0 # newest"
echo 'syntax (' >> .team/autoteam.config.sh; before="$(state)"; install .; ok "a config that does not load: the loop is left alone" "$? $([ "$before" = "$(state)" ]; echo $?)" "1 0"

echo "== a repo with a past"
repo old; mkdir -p .team .claude/agents .claude/skills/knowledge; echo mine | tee .claude/agents/code-reviewer.md .claude/agents/backend-engineer.md > .claude/skills/knowledge/SKILL.md
findings; echo '#!/bin/sh' > .team/merge_pr.sh; git add -f .team/merge_pr.sh; git commit -qm old; install . loop skills agents; ok "a .team/ from before the lock file: it asks" "$? $(said 'merge_pr.sh is not the version')" "1 1"
install . loop --theirs; ok "--theirs upgrades it" "$? $(grep -c lane .team/merge_pr.sh | grep -vc '^0$')" "0 1"
mkdir -p .team/.bootstrap; echo '{"stage_completed": "inventory"}' > .team/.bootstrap/findings.json; rm .nightpack.json; sed -i.bak '/^AUTOTEAM_LIGHT/d' .team/autoteam.config.sh
git add -A; git commit -qm old; install . loop --theirs; ok "even with findings of another age" "$? $(said 'NOTE:.*ignored') $(cfg 'echo "$AUTOTEAM_LIGHT_MAX_LINES"')" "0 1 150"
ok "your agents and skills are never replaced" "$(cat .claude/agents/code-reviewer.md .claude/agents/backend-engineer.md .claude/skills/knowledge/SKILL.md | paste -sd' ' -)" "mine mine mine"
repo linked; mkdir "$tmp/elsewhere" .claude; ln -s "$tmp/elsewhere" .claude/agents; install . agents; ok "it does not write through a link that leaves the repo" "$? $(ls "$tmp/elsewhere" | wc -l | tr -d ' ')" "1 0"

repo tools; findings 'f["validate_cmd"] = ""'; install . knowledge skills agents; ok "a repo without tests gets the tools" "$?" 0
rm -r knowledge; install .; ok "a bundle you removed stays removed" "$? $(said '^knowledge') $([ -e knowledge ]; echo $?)" "0 1 1"
rm .nightpack.json; echo old >> .claude/skills/knowledge/SKILL.md; install . skills
ok "after a lost lock file, its own skills are recognised" "$(grep -c 'issue-grooming/SKILL.md' .nightpack.json) $(tail -1 .claude/skills/knowledge/SKILL.md)" "1 old"
repo private; mkdir .claude; echo '{"env":{}}' > dot.json; chmod 600 dot.json; ln -s ../dot.json .claude/settings.json; install . knowledge
ok "a private, linked settings file stays both" "$? $([ -L .claude/settings.json ]; echo $?) $(ls -l dot.json | cut -c1-10) $(grep -c hook_post dot.json)" "0 0 -rw------- 1"
repo broken; mkdir .claude; echo '{ //' > .claude/settings.json; install . knowledge; a=$?; echo '{}' > .claude/settings.json; install .
ok "what failed is finished by the next run" "$a $? $(grep -c hook_post .claude/settings.json)" "1 0 1"
repo binary; mkdir knowledge; printf '\xff\xfe' > knowledge/index.md; install .; ok "an unreadable file is a problem, the rest is done and remembered" "$? $(said Traceback) $(grep -c code-reviewer .nightpack.json)" "1 0 1"
repo domain; findings 'f["domains"].append("mobile")'; install . loop; sed -i.bak "s/^AUTOTEAM_K=.*/AUTOTEAM_K='7'/" .team/autoteam.config.sh; install .
ok "the loop is not forgotten after a problem" "$(grep -c 'K=7' .team/orchestrator.md | grep -vc '^0$')" 1

echo "== odd values"
repo odd; findings 'f["validate_cmd"] = "echo \"it'"'"'s $HOME `x`\" && make"; f["protected_paths"] = ["don'"'"'t \\ touch"]; f["health"]["healthy_patterns"] = ["a.b", "it'"'"'s"]; f["deploy"]["cmd"] = "sudo true && sudo -n true"; f["holdout"] = True; f["light_paths"] = ["docs/*", "*.md"]'
install . loop; ok "quotes, dollars and backticks survive" "$? $(cfg 'printf "%s|%s|%s%s" "$AUTOTEAM_VALIDATE_CMD" "$AUTOTEAM_PROTECTED_PATHS" "$AUTOTEAM_HOLDOUT" "$AUTOTEAM_LIGHT_PATHS"')" "0 echo \"it's \$HOME \`x\`\" && make|don't \\ touch|1docs/* *.md"
curl() { printf %s "$ANSWER"; }; export -f curl
ok "healthy: the probe is silent" "$(ANSWER="a.b it's" cfg autoteam_probe)" ""
ok "a missing pattern is said" "$(ANSWER="axb it's" cfg autoteam_probe)" "not healthy: axb it's"
curl() { return 7; }; ok "so is no answer" "$(cfg autoteam_probe)" "http://localhost:8080/healthz does not answer"
ok "cron never waits for a password" "$(cfg 'declare -f autoteam_deploy' | grep -c 'sudo -n true && sudo -n true')" 1
for k in systemd docker ci none; do
	repo "k-$k"; findings "f['health'] = {'kind': '$k', 'probe_hint': '--workflow ci.yml', 'healthy_patterns': []}; f['deploy'] = {'kind': 'none', 'cmd': ''}"
	install . loop; ok "health by $k: the config loads" "$? $(cfg 'declare -F autoteam_probe autoteam_deploy' | wc -l | tr -d ' ')" "0 2"
done

echo "== then the loop can be armed"
cd "$tmp/my repo" || exit 1; git checkout -q . ; git init -q --bare "$tmp/o.git"; git remote add origin "$tmp/o.git"; git push -q origin main
mkdir "$tmp/bin"; for c in claude codex gh; do printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$c"; done; printf '#!/bin/sh\necho "no crontab for you" >&2; exit 1\n' > "$tmp/bin/crontab"; chmod +x "$tmp/bin/"*
sed -i.bak "s|^AUTOTEAM_PATH_PREPEND=.*|AUTOTEAM_PATH_PREPEND='$tmp/bin'|" .team/autoteam.config.sh; rm .team/*.bak
PATH="$tmp/bin:$PATH" bash "$tmp/kit/core/arm.sh" . --print > "$tmp/out" 2>&1; ok "a setting that was not pushed is noticed" "$? $(said 'autoteam.config.sh is not on main as it is here')" "1 1"
git add -A; git commit -qm path; git push -q origin main
python3 "$KIT/test/lib/ready.py" . > "$tmp/out" 2>&1 || ok "ready.py" 1 0
PATH="$tmp/bin:$PATH" bash "$tmp/kit/core/arm.sh" . --print > "$tmp/out" 2>&1; ok "arm.sh accepts what was installed" "$? $(said 'every check passes')" "0 1"

echo "== built in a worktree, then taken back"
git init -q --bare "$tmp/u.git"; repo undo; git remote add origin "$tmp/u.git"; git push -q origin main; printf '.team/\n' > .git/info/exclude; findings; git worktree add -q -b setup "$tmp/undo-setup"; rm .git/info/exclude; mkdir -p .team/.bootstrap; echo '*' > .team/.bootstrap/.gitignore
cd "$tmp/undo-setup" || exit 1; install . loop skills; ok "from a worktree, for the main checkout" "$? $(cfg 'echo "$AUTOTEAM_REPO"')" "0 $tmp/undo"
git add -A; git commit -qm nightpack; git push -q origin setup:main; cd "$tmp/undo" || exit 1; git pull -q origin main
undo() { PATH="$tmp/bin:$PATH" bash "$tmp/kit/core/undo.sh" . "$@" > "$tmp/out" 2>&1; }
undo --print; ok "undo --print changes nothing" "$? $(git branch --list nightpack-undo | wc -l | tr -d ' ')" "0 0"
undo; ok "undo puts everything back, on a branch" "$? $(git diff --name-only HEAD~1 nightpack-undo | wc -l | tr -d ' ') $(git status --porcelain | wc -l | tr -d ' ')" "0 0 0"
git worktree remove --force "$tmp/undo-nightpack-undo"; git branch -q -D nightpack-undo; echo '# ours' >> .team/lane.sh; git commit -qam edited; git push -q origin main
undo; ok "what was edited since is named, not thrown away" "$? $(said '^.team/lane.sh') $(grep -c '# ours' "$tmp/undo-nightpack-undo/.team/lane.sh")" "1 1 1"
[ "$failed" = 0 ] || { echo "INSTALL FAIL"; exit 1; }
echo "INSTALL PASS"
