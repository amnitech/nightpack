#!/usr/bin/env bash
# known_red.py: only the failures that the owner accepted go through. No network, no model.
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
KIT="$(cd .. && pwd)"; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT; fails=0
ok() { if [ "$2" = "$3" ]; then printf 'ok    %s\n' "$1"; else printf 'FAIL  %s: got %s, expected %s\n' "$1" "$2" "$3"; sed 's/^/      | /' "$tmp/out"; fails=1; fi; }
mkdir -p "$tmp/r/.team"; cd "$tmp/r" || exit 1; git init -q; cp "$KIT/core/team/known_red.py" .team/
# suite <exit code> <name>=<ok|bad|crash|skip>...: a test runner that writes a report
cat > suite <<'P'
#!/usr/bin/env python3
import sys
body = {"ok": "", "bad": "<failure>x</failure>", "crash": "<error/>", "skip": "<skipped/>"}
cases = "".join('<testcase classname="m" name="%s">%s</testcase>' % (a.split("=")[0], body[a.split("=")[1]]) for a in sys.argv[2:])
open("r.xml", "w").write("<testsuites><testsuite>%s</testsuite></testsuites>" % cases); sys.exit(int(sys.argv[1]))
P
chmod +x suite
red() { python3 .team/known_red.py r.xml -- "$@" > "$tmp/out" 2>&1; echo "$?"; }
said() { grep -c -- "$1" "$tmp/out"; }

ok "all pass"                                  "$(red ./suite 0 a=ok)" 0
ok "no list: a failure is a failure"           "$(red ./suite 1 a=bad b=ok)" 1
echo '{"r.xml": {"ran": 4, "failed": {"m :: a": 1, "m :: b": 1}}}' > .team/known-red.json
ok "known failures only"                       "$(red ./suite 1 a=bad b=crash c=ok d=ok) $(said 'nothing new')" "0 1"
ok "a new one next to them"                    "$(red ./suite 1 a=bad b=bad c=bad d=ok) $(said '^- m :: c')" "1 1"
ok "the same name fails once more"             "$(red ./suite 1 a=bad a=bad b=ok c=ok)" 1
ok "one is repaired: it says so"               "$(red ./suite 1 a=bad b=ok c=ok d=ok) $(said '^- m :: b')" "0 1"
ok "most tests did not run"                    "$(red ./suite 1 a=bad b=bad) $(said 'only 2 tests ran')" "1 1"
ok "skipped is not run"                        "$(red ./suite 1 a=bad b=bad c=skip d=skip)" 1
ok "it fails, and no test does"                "$(red ./suite 1 a=ok b=ok c=ok d=ok)" 1
ok "no report"                                 "$(red false) $(said 'no report')" "1 1"
echo '<testsuites/>' > r.xml
ok "the report of an earlier run"              "$(red false)" 1
ok "a report cut short"                        "$(red bash -c 'echo "<testsuites><testcase" > r.xml; exit 1')" 1
ok "stopped by a signal"                       "$(red bash -c './suite 1 a=bad b=bad c=ok d=ok; kill -9 $$')" 137
ok "out of time"                               "$(red bash -c './suite 1 a=bad b=bad c=ok d=ok; exit 124')" 124
ok "a command that is not there"               "$(red ./nothing-here)" 127
ok "another report has another list"           "$(python3 .team/known_red.py s.xml -- bash -c './suite 1 a=bad; mv r.xml s.xml; exit 1' > "$tmp/out" 2>&1; echo $?)" 1
git add suite; ok "a file of the repo is not a report" "$(python3 .team/known_red.py suite -- true > "$tmp/out" 2>&1; echo $?) $(ls suite)" "2 suite"
export NIGHTPACK_KNOWN_RED_RECORD="$tmp/record"
ok "recording: the failures are written down"  "$(red ./suite 1 a=bad b=ok) $(red ./suite 0 a=ok b=ok) $(wc -l < "$tmp/record" | tr -d ' ')" "0 0 2"
ok "recording: a broken run is still broken"   "$(red false)" 1
ok "what failed in one of the runs is in the list" "$(PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$KIT/core/team" python3 -c 'import known_red, json, sys; print(json.dumps(known_red.join(map(json.loads, open(sys.argv[1])))))' "$tmp/record")" '{"r.xml": {"ran": 2, "failed": {"m :: a": 1}}}'
exit "$fails"
