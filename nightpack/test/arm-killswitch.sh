#!/usr/bin/env bash
# arm-killswitch.sh — does arming refuse when it should, stop when asked, and leave the rest alone?
# Hermetic: the real arm.sh, run_orchestrator.sh and gate_runner.sh, with a fake crontab, gh and claude.
# Usage: bash nightpack/test/arm-killswitch.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t TEST_DIR="$tmp"
export HOME="$tmp"   # the config puts ~/.local/bin first: never find the real claude there
failed=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s: got %s, expected %s\n' "$1" "$2" "$3"; failed=1; sed 's/^/      | /' "$tmp/out"; fi; }
mkdir "$tmp/bin"
printf '#!/usr/bin/env bash\ntouch "$TEST_DIR/claude-ran"\n' > "$tmp/bin/claude"
printf '#!/usr/bin/env bash\ncat >/dev/null; echo "VERDICT: PASS"\n' > "$tmp/bin/reviewer"
cat > "$tmp/bin/gh" <<'S'
#!/usr/bin/env bash
case "$*" in "auth status") [ ! -e "$TEST_DIR/signed-out" ] ;; "label create P1 "*) echo "label already exists" >&2; exit 1 ;; "label create"*) echo "$3" >> "$TEST_DIR/labels" ;; esac
S
cat > "$tmp/bin/crontab" <<'S'
#!/usr/bin/env bash
if [ "$1" = -l ]; then
	[ ! -e "$TEST_DIR/cron-broken" ] || { echo "permission denied" >&2; exit 1; }
	[ -e "$TEST_DIR/cron" ] && cat "$TEST_DIR/cron" || { echo "no crontab for you" >&2; exit 1; }
else cat > "$TEST_DIR/cron"; fi
S
sed -i "s|\$TEST_DIR|$tmp|g" "$tmp/bin/"*   # cron hands down no variable, and neither does arm.sh
chmod +x "$tmp/bin/"*; export PATH="$tmp/bin:$PATH"
git init -q --bare "$tmp/o.git" 2>/dev/null; git init -q "$tmp/my repo" 2>/dev/null; cd "$tmp/my repo" || exit 1
git checkout -q -b main; git remote add origin "$tmp/o.git"; git commit -q --allow-empty -m base; git push -q origin main
mkdir -p .team; cp "$KIT"/core/team/*.sh "$KIT/core/team/control.py" "$KIT/core/team/limit.py" "$KIT/core/team/knowledge.py" "$KIT/core/team/usage.py" "$KIT"/core/team/*_prompt.md "$KIT/core/team/closes.jq" .team/
sed -e "s|^AUTOTEAM_REPO=.*|AUTOTEAM_REPO='$PWD'|" -e "s|^AUTOTEAM_PATH_PREPEND=.*|AUTOTEAM_PATH_PREPEND='$tmp/bin'|" -e "s|^AUTOTEAM_VALIDATOR_CMD=.*|AUTOTEAM_VALIDATOR_CMD=reviewer|" "$KIT/core/team/autoteam.config.example.sh" > .team/autoteam.config.sh
arm() { "$KIT/core/arm.sh" "$PWD" "$@" > "$tmp/out" 2>&1; }
n() { grep -c "$1" "$tmp/cron" 2>/dev/null || true; }

arm; ok "the example config is refused"                   "$?" 1
grep -q 'checks nothing' "$tmp/out"; ok "because its validation is a placeholder" "$?" 0
grep -q 'is not on main' "$tmp/out"; ok "and because the gate is not committed"   "$?" 0
sed -i 's|^AUTOTEAM_VALIDATE_CMD=.*|AUTOTEAM_VALIDATE_CMD="make ci"|' .team/autoteam.config.sh
( cd .team && ls | jq -R . | jq -s '{files: (map({(".team/" + .): ""}) | add)}' ) > .nightpack.json
git add .team .nightpack.json; git commit -qm team; git push -q origin main
touch "$tmp/signed-out"; arm; ok "signed out of GitHub: refused" "$?" 1; rm "$tmp/signed-out"
sed -i 's|=reviewer|=missing-reviewer|' .team/autoteam.config.sh; arm; ok "no reviewer installed: refused" "$?" 1; grep -q "cron will not find" "$tmp/out"; ok "and it says where cron looks" "$?" 0; git checkout -q .team
ok "nothing was touched by a refusal"                     "$(ls "$tmp/cron" "$tmp/labels" 2>/dev/null | wc -l | tr -d ' ')" 0

arm; ok "nobody tried it: refused"                        "$? $(grep -c 'nothing shows that the loop works here' "$tmp/out")" "1 1"
python3 "$KIT/test/lib/ready.py" . > "$tmp/out" 2>&1 || ok "ready.py" 1 0
printf '#0 * * * * %q\n#*/15 * * * * %q >> x\n' "$PWD/.team/run_orchestrator.sh" "$PWD/.team/run_sentinel.sh" > "$tmp/cron"; mv .team/.bootstrap "$tmp/kept"; arm; ok "a line commented out is not a loop that runs" "$? $(grep -c 'nothing shows' "$tmp/out")" "1 1"
printf '0 3 * * * /usr/bin/tar czf /b.tgz %q\n' "$PWD/.team/run_orchestrator.sh" > "$tmp/cron"; arm; ok "nor is a command that names it" "$?" 1; arm --disarm; ok "and it is not taken away" "$(n backup) $(n tar)" "0 1"
printf '@daily /usr/bin/tar -czf /b.tgz -- %q\n' "$PWD/.team/run_orchestrator.sh" > "$tmp/cron"; arm; ok "nor with its schedule in one word" "$?" 1; arm --disarm; ok "which stays too" "$(n tar)" 1
printf '0 * * * * bash "%s"\n' "$PWD/.team/run_orchestrator.sh" > "$tmp/cron"; arm --print; ok "one that ends at its name is" "$? $(grep -c 'gate_runner.sh >>' "$tmp/out")" "0 1"; rm "$tmp/cron"; mv "$tmp/kept" .team/.bootstrap
arm --print; ok "--print passes"                          "$?" 0
ok "and changes nothing"                                  "$(ls "$tmp/cron" "$tmp/labels" 2>/dev/null | wc -l | tr -d ' ')" 0
printf '# mine\n0 2 * * * /usr/bin/backup.sh\n0 * * * * /srv/other/.team/run_orchestrator.sh >> /x 2>&1\n' > "$tmp/cron"; cp "$tmp/cron" "$tmp/before"
arm; ok "arming works"                                    "$?" 0
ok "three lines, next to those of another repo"           "$(n my) $(n backup) $(n /srv/other/)" "3 1 1"
ok "a path with a space survives"                         "$(bash -c "$(grep gate_runner "$tmp/cron" | cut -d' ' -f6- | sed 's/>>.*//') --nonsense" >/dev/null 2>&1; echo $?)" 2
ok "an existing label is not an error"                    "$(wc -l < "$tmp/labels" | tr -d ' ')" 6
ok "the brake was tested, and nothing ran"                "$(grep -c 'kill-switch: works' "$tmp/out") $([ -e "$tmp/claude-ran" ]; echo $?) $([ -e .team/PAUSE ]; echo $?)" "1 1 1"
mv .team/.bootstrap "$tmp/kept"; cp "$tmp/cron" "$tmp/once"; arm; cmp -s "$tmp/cron" "$tmp/once"; ok "arming twice changes nothing, and asks for no proof of what runs" "$?" 0; mv "$tmp/kept" .team/.bootstrap

echo "on holiday" > .team/PAUSE; arm; ok "your own pause is kept" "$(cat .team/PAUSE)" "on holiday"
arm --disarm; cmp -s "$tmp/cron" "$tmp/before"; ok "disarming gives your crontab back, the other repo included" "$?" 0
arm --disarm; ok "disarming twice is fine"                "$?" 0
touch "$tmp/cron-broken"; arm; ok "an unreadable crontab is not an empty one" "$?" 1; rm "$tmp/cron-broken"
rm .team/PAUSE; sed -i 's|/PAUSE"|/NOPE"|' .team/run_orchestrator.sh; echo playbook > .team/orchestrator.md
arm; ok "a brake that does not hold: refused" "$?" 1
ok "without starting the agent it failed to stop"         "$([ -e "$tmp/claude-ran" ]; echo $?)" 1
cmp -s "$tmp/cron" "$tmp/before"; ok "and nothing was installed" "$?" 0
[ "$failed" = 0 ] || { echo "ARM-KILLSWITCH FAIL"; exit 1; }
echo "ARM-KILLSWITCH PASS"
