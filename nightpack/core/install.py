#!/usr/bin/env python3
"""install.py — put nightpack into a repo, and keep it up to date. Running it again is how you update.

Usage: install.py <repo> [loop] [knowledge] [skills] [agents] [--print] [--theirs]
       install.py --check-findings <findings.json>

  loop       .team/ (scripts, playbook, config) and one agent per kind of work. Needs findings.json
  knowledge  knowledge/ (an empty bundle), scripts/knowledge/ (its tools), and the hook that shows an
             agent what is written about the file it just edited
  skills     .claude/skills/   dev-workflow needs findings.json; without it, it is left out
  agents     .claude/agents/   review and research agents
  (default)  what is already installed here; in a new repo, everything but the loop

  --print    show what would change, change nothing
  --theirs   for .team/ scripts you edited, take nightpack's version. They must be committed, so that
             git keeps yours

Every file it writes is remembered in .nightpack.json. A file you have not touched is updated; one you
wrote or edited is kept, and it says so. .team/autoteam.config.sh is written once, then it is yours:
an update only appends the settings that are new. It creates no label, no cron line and no commit.

Exit: 0 = done · 1 = something needs you, see PROBLEM (the rest was done) · 2 = usage, nothing done
"""
import datetime
import hashlib
import json
import os
import re
import shlex
import stat
import subprocess
import sys
import tempfile

CORE = os.path.dirname(os.path.abspath(__file__))
PARTS = ("loop", "knowledge", "skills", "agents")
FINDINGS = ".team/.bootstrap/findings.json"
CONFIG = ".team/autoteam.config.sh"
LOCK = ".nightpack.json"
NOT_COPIED = ("autoteam.config.example.sh", "orchestrator.md.tmpl", "README.md.tmpl")
IGNORED = (".cooldown", ".*.lock", "PAUSE", ".bootstrap/", "journal/")
CROSS_CUTTING = ("infra", "docs", "data")   # they span the repo, not one language
FRONTEND = ("node", "typescript", "javascript")


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def digest(data):
    return hashlib.sha256(data).hexdigest()


# ── findings.json: what the skill read in the repo ──────────────────────────────────────────────────

def schema_errors(value, schema, where="findings"):
    """The part of JSON Schema this kit uses, so that no package is needed."""
    kinds = {"object": dict, "array": list, "string": str, "boolean": bool, "integer": int, "null": type(None)}
    types = schema.get("type", [])
    types = [types] if isinstance(types, str) else types
    if types and not any(isinstance(value, kinds[t]) and not (t == "integer" and isinstance(value, bool)) for t in types):
        return ["%s must be %s" % (where, " or ".join(types))]
    errors = []
    if "const" in schema and value != schema["const"]:
        errors.append("%s must be %r" % (where, schema["const"]))
    if "enum" in schema and value not in schema["enum"]:
        errors.append("%s must be one of %s" % (where, ", ".join(map(str, schema["enum"]))))
    if isinstance(value, dict):
        errors += ["%s.%s is missing" % (where, k) for k in schema.get("required", []) if k not in value]
        for k, v in value.items():
            if k in schema.get("properties", {}):
                errors += schema_errors(v, schema["properties"][k], where + "." + k)
            elif schema.get("additionalProperties") is False:
                errors.append("%s.%s is not a known field" % (where, k))
    if isinstance(value, list):
        for i, v in enumerate(value):
            errors += schema_errors(v, schema.get("items", {}), "%s[%d]" % (where, i))
    if isinstance(value, str) and "\n" in value:
        errors.append("%s must be on one line" % where)
    return errors


def load_findings(path):
    try:
        found = json.loads(read(path))
    except (OSError, ValueError) as exc:
        return None, ["%s: %s" % (path, exc)]
    errors = schema_errors(found, json.loads(read(os.path.join(CORE, "..", "schema", "findings.schema.json"))))
    return found, errors


# ── The config: written once from the findings, then owned by the repo ──────────────────────────────

def config_values(f):
    """Every setting that comes from the repo. Whatever is absent keeps the default of the example."""
    labels = f.get("labels") or {}
    values = {
        "REPO": f["repo"]["root"], "BASE_BRANCH": f["repo"]["default_branch"],
        "WORKTREE_PREFIX": f["worktree_prefix"], "VALIDATE_CMD": f["validate_cmd"],
        "DOERS": " ".join(d + "-engineer" for d in doer_domains(f)),
        "DEPLOY_HINT": f["deploy"].get("cmd") or "nothing to run after a merge",
        "PROTECTED_PATHS": " · ".join(f["protected_paths"]),
        "HUMAN_REQUIRED_CLASSES": f["human_required_classes"],
        "VALIDATOR_CMD": f["inventory"]["validator"].get("resolved_cmd"),
        "BACKLOG_LABEL": labels.get("backlog"), "HUMAN_LABEL": labels.get("human"), "PAUSE_LABEL": labels.get("pause"),
    }
    for field, key in {"path_prepend": "PATH_PREPEND", "model": "MODEL", "max_turns": "MAX_TURNS", "k": "K",
                       "cooldown_seconds": "COOLDOWN_SECONDS", "run_timeout_seconds": "RUN_TIMEOUT",
                       "prepare_cmd": "PREPARE_CMD", "validate_light_cmd": "VALIDATE_LIGHT_CMD",
                       "validate_full_cmd": "VALIDATE_FULL_CMD", "gate_timeout_seconds": "GATE_TIMEOUT",
                       "fix_rounds": "FIX_ROUNDS", "light_paths": "LIGHT_PATHS", "light_max_lines": "LIGHT_MAX_LINES",
                       "gate_paths": "GATE_PATHS", "automerge": "AUTOMERGE", "max_diff_lines": "MAX_DIFF_LINES",
                       "sensitive_paths": "SENSITIVE_PATHS", "review_packet": "PACKET", "holdout": "HOLDOUT",
                       "holdout_cmd": "HOLDOUT_CMD", "nightly_cmd": "NIGHTLY_CMD", "required_checks": "REQUIRED_CHECKS", "night_at": "NIGHT_AT", "hours": "HOURS", "morning": "MORNING"}.items():
        values[key] = f.get(field)
    text = {}
    for key, v in values.items():
        if v is not None:
            text["AUTOTEAM_" + key] = str(int(v)) if isinstance(v, bool) else " ".join(v) if isinstance(v, list) else str(v)
    return text


def probe_body(health):
    """Prints why the service is unhealthy; nothing when it is fine."""
    kind, hint, q = health["kind"], health.get("probe_hint", ""), shlex.quote
    if kind == "http":
        lines = ["local answer", "answer=\"$(curl -fsS --max-time 8 %s 2>/dev/null)\" || { echo %s; return; }" % (q(hint), q(hint + " does not answer"))]
        for p in health.get("healthy_patterns") or []:
            lines.append("grep -qF -- %s <<< \"$answer\" || { echo \"not healthy: $answer\"; return; }" % q(p))
        return lines
    if kind == "systemd":
        return ["systemctl is-active --quiet %s || echo %s" % (q(hint), q(hint + " is not active"))]
    if kind == "docker":
        return ["[ \"$(docker inspect -f '{{.State.Health.Status}}' %s 2>/dev/null)\" = healthy ] || echo %s" % (q(hint), q(hint + " is not healthy"))]
    if kind == "ci":
        return ["local last", "last=\"$(gh run list %s --limit 1 --json conclusion --jq '.[0].conclusion' 2>/dev/null)\"" % " ".join(map(q, shlex.split(hint))),
                "case \"$last\" in success|\"\") ;; *) echo \"the last CI run ended with: $last\" ;; esac"]
    return [":   # no health signal was found: nothing will pull the brake after a bad deploy"]


def build_config(f):
    text, values = read(os.path.join(CORE, "team", "autoteam.config.example.sh")), config_values(f)

    def fill(m):
        return m.group(0) if m.group(1) not in values else "%s=%s%s" % (m.group(1), "'%s'" % values[m.group(1)].replace("'", "'\\''"), m.group(3))
    text = re.sub(r"^(AUTOTEAM_[A-Z_]+)=(\"[^\"\n]*\"|'[^'\n]*')(.*)$", fill, text, flags=re.M)
    cmd = f["deploy"].get("cmd") if f["deploy"]["kind"] != "none" else ""
    bodies = {"autoteam_probe": probe_body(f["health"]),
              "autoteam_deploy": [re.sub(r"\bsudo (?!-n)", "sudo -n ", cmd) if cmd else "return 0"]}   # cron cannot type a password
    for name, lines in bodies.items():
        block = "%s() {\n%s}" % (name, "".join("\t%s\n" % l for l in lines))
        text = re.sub(r"^%s\(\) \{\n.*?^\}" % name, lambda _: block, text, flags=re.M | re.S)
    return text


def config_in_use(path):
    """The values as bash reads them, whatever the quoting."""
    out = subprocess.run(["bash", "-c", 'source "$1" >/dev/null || exit 1; for v in "${!AUTOTEAM_@}"; do printf "%s=%s\\0" "$v" "${!v}"; done', "_", path],
                         capture_output=True)
    if out.returncode:
        return None
    return dict(item.decode("utf-8", "replace").split("=", 1) for item in out.stdout.split(b"\0") if item)


# ── What is written into the files ──────────────────────────────────────────────────────────────────

def doer_domains(f):
    return [d for d in f.get("domains", []) if os.path.exists(os.path.join(CORE, "doer-archetypes", d + ".md"))]


def doer(domain, f, cfg):
    stacks = f.get("stacks") or []
    if domain in CROSS_CUTTING:
        stack = {}
    else:
        fits = [s for s in stacks if (s.get("lang") in FRONTEND) == (domain == "frontend")]
        stack = (fits or stacks or [{}])[0]
    text = read(os.path.join(CORE, "doer-archetypes", domain + ".md"))
    for key, value in {
            "DOER_NAME": domain + "-engineer", "STACK_ROOT": stack.get("root") or ".",
            "TEST_CMD": stack.get("test") or ": # no test command", "LINT_CMD": stack.get("lint") or ": # no lint command",
            "TYPECHECK_CMD": stack.get("typecheck") or ": # no type check",
            "MODEL": cfg["AUTOTEAM_MODEL"], "BACKLOG_LABEL": cfg["AUTOTEAM_BACKLOG_LABEL"], "HUMAN_LABEL": cfg["AUTOTEAM_HUMAN_LABEL"],
            "AUTOTEAM_WORKTREE_PREFIX": cfg["AUTOTEAM_WORKTREE_PREFIX"], "VALIDATE_CMD": cfg["AUTOTEAM_VALIDATE_CMD"],
            "PROTECTED_PATHS": cfg["AUTOTEAM_PROTECTED_PATHS"], "HUMAN_REQUIRED_CLASSES": cfg["AUTOTEAM_HUMAN_REQUIRED_CLASSES"]}.items():
        text = text.replace("{{%s}}" % key, value)
    return text


def project_map(f):
    def cell(v):
        return "`%s`" % v.replace("|", "\\|") if v else "—"
    rows = ["| %s | `%s` | %s |" % (s["lang"], s["root"], " | ".join(cell(s.get(k)) for k in ("test", "lint", "typecheck", "build")))
            for s in f.get("stacks") or []]
    table = "\n".join(["| Stack | Folder | Test | Lint | Types | Build |", "|---|---|---|---|---|---|"] + rows) if rows else "_No language stack was found in this repo._"
    return """## Project Map

%s

**Validate (all of it, what the gate runs):** %s

> `CLAUDE.md`, or the repo's equivalent, overrides the defaults of a cookbook.""" % (table, "`%s`" % f["validate_cmd"] if f["validate_cmd"] else "_no command found: set one before relying on a gate_")


# ── Writing ─────────────────────────────────────────────────────────────────────────────────────────

EDIT_TOOLS = ("Edit", "Write", "MultiEdit", "NotebookEdit")
HOOK = 'bash "$CLAUDE_PROJECT_DIR/scripts/knowledge/hook_post_edit.sh"'


def has_edit_hook(groups):
    """Is our command already run after every kind of edit? Raises on settings that Claude Code would not accept."""
    def plain(command):
        return command.replace("${CLAUDE_PROJECT_DIR}", "$CLAUDE_PROJECT_DIR").replace('"', "")

    def covers(matcher):
        if matcher in ("", "*"):
            return True
        try:
            return all(re.fullmatch(matcher, tool) for tool in EDIT_TOOLS)
        except re.error:
            return False

    if not isinstance(groups, list):
        raise ValueError("PostToolUse is not a list")
    found = False
    for group in groups:
        if not isinstance(group, dict) or not isinstance(group.get("hooks"), list) \
                or not all(isinstance(hook, dict) for hook in group["hooks"]):
            raise ValueError("PostToolUse holds an entry without a list of hooks")
        found = found or covers(group.get("matcher", "")) and any(
            hook.get("type") == "command" and plain(hook.get("command", "")) == plain(HOOK) for hook in group["hooks"])
    return found


class Installer:
    def __init__(self, repo, dry, theirs):
        self.repo, self.dry, self.theirs, self.rc = repo, dry, theirs, 0
        self.count = {"+": 0, "~": 0, "kept": 0}
        try:
            self.lock = json.loads(read(self.at(LOCK)))
        except FileNotFoundError:
            self.lock = {}
        # In a linked worktree, what is installed is still for the main checkout: the loop runs there.
        common = self.git("rev-parse", "--path-format=absolute", "--git-common-dir").stdout.strip()
        self.home = os.path.dirname(os.path.realpath(common)) if os.path.basename(common) == ".git" else repo
        self.first = not self.lock
        self.lock.setdefault("parts", [])
        self.lock.setdefault("files", {})

    def at(self, rel):
        return os.path.join(self.repo, rel)

    def git(self, *args):
        return subprocess.run(("git", "-C", self.repo) + args, capture_output=True, text=True)

    def problem(self, text):
        print("PROBLEM: " + text, file=sys.stderr)
        self.rc = 1

    def did(self, mark, rel):
        print("  %s %s" % (mark, rel))
        self.count[mark] += 1

    def write(self, rel, data, mode=None):
        """A new file put in place in one move: a script that is running keeps the old one."""
        path = os.path.realpath(self.at(rel)) if os.path.islink(self.at(rel)) else self.at(rel)
        if mode is None:   # a file that was private stays private
            mode = stat.S_IMODE(os.stat(path).st_mode) if os.path.exists(path) else 0o644
        folder = os.path.dirname(path)
        there = folder
        while not os.path.lexists(there):
            there = os.path.dirname(there)
        real = os.path.realpath(there)
        if real != self.repo and not real.startswith(self.repo + os.sep):
            self.problem("%s leads outside this repo, nothing was written there" % rel)
            return False
        if not os.access(there, os.W_OK | os.X_OK):
            self.problem("cannot write %s: %s is read-only" % (rel, there))
            return False
        if self.dry:
            return True
        tmp = None
        try:
            os.makedirs(folder, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=folder)
            with os.fdopen(fd, "wb") as fh:
                fh.write(data)
            os.chmod(tmp, mode)
            os.replace(tmp, path)
            return True
        except OSError as exc:
            if tmp and os.path.exists(tmp):
                os.remove(tmp)
            self.problem("cannot write %s: %s" % (rel, exc.strerror))
            return False

    def put(self, rel, data, mode=0o644, loop=False):
        """Create, update if nobody edited it, or keep."""
        data = data.encode("utf-8") if isinstance(data, str) else data
        files, path = self.lock["files"], self.at(rel)
        before, new = files.get(rel), digest(data)
        if not os.path.lexists(path):
            if before and not loop:
                return   # you removed it; it stays removed
            if self.write(rel, data, mode):
                self.did("+", rel)
                files[rel] = new
            return
        if os.path.islink(path) or not os.path.isfile(path):
            self.did("kept", rel + " (a link or a folder)")
            return
        with open(path, "rb") as fh:
            current = digest(fh.read())
        if current == new:
            files[rel] = new
        elif current == before or (loop and self.theirs and self.committed(rel)):
            if self.write(rel, data, mode):
                self.did("~", rel)
                files[rel] = new
        elif before == new:
            self.did("kept", rel)      # yours, and there was nothing new to miss
        elif loop:
            self.problem("%s is not the version nightpack installed, and there is a newer one. Compare them, or run again with --theirs" % rel)
        else:
            self.did("kept", rel + (" (yours; there is a newer one)" if before else ""))

    def committed(self, rel):
        if self.git("ls-files", "--error-unmatch", rel).returncode == 0 and self.git("diff", "--quiet", "HEAD", "--", rel).returncode == 0:
            return True
        self.problem("%s has changes git does not have: commit it first, so that you can get it back" % rel)
        return False

    def put_tree(self, src, rel, fill=lambda text: text):
        for folder, dirs, names in sorted(os.walk(src)):
            dirs[:] = [d for d in dirs if d != "__pycache__"]
            for name in sorted(names):
                full = os.path.join(folder, name)
                dest = os.path.join(rel, os.path.relpath(full, src))
                self.put(dest, fill(read(full)), stat.S_IMODE(os.stat(full).st_mode) & 0o755)

    # ── The parts ──
    def loop(self, f):
        print("loop")
        path = self.at(CONFIG)
        if f is None and not os.path.exists(path):
            self.problem("the loop needs %s: run /nightpack in Claude Code, it writes it" % FINDINGS)
            return False
        if not os.path.exists(path) and not f["validate_cmd"].strip():
            self.problem("findings.validate_cmd is empty: without checks there is no gate, so there is no loop")
            return False
        if not os.path.exists(path):
            text = build_config(f)
            if not self.write(CONFIG, text.encode("utf-8")):
                return
            self.did("+", CONFIG + " (yours from now on)")
            if self.dry:
                with tempfile.NamedTemporaryFile("w", suffix=".sh", encoding="utf-8") as fh:
                    fh.write(text)
                    fh.flush()
                    cfg = config_in_use(fh.name)
            else:
                cfg = config_in_use(path)
        else:
            cfg = self.new_settings(path)
        if cfg is None:
            self.problem("%s does not load in bash; the loop's other files were left alone" % CONFIG)
            return
        if os.path.realpath(cfg.get("AUTOTEAM_REPO", "")) not in (self.repo, self.home):
            self.problem("%s is for %s, not for this folder" % (CONFIG, cfg.get("AUTOTEAM_REPO")))
        for name in sorted(os.listdir(os.path.join(CORE, "team"))):
            full = os.path.join(CORE, "team", name)
            if name not in NOT_COPIED and os.path.isfile(full):
                self.put(".team/" + name, read(full), stat.S_IMODE(os.stat(full).st_mode) & 0o755, loop=True)
        for name in ("orchestrator.md", "README.md"):
            text = read(os.path.join(CORE, "team", name + ".tmpl"))
            self.put(".team/" + name, re.sub(r"\{\{(AUTOTEAM_[A-Z_]+)\}\}", lambda m: cfg.get(m.group(1), m.group(0)), text), loop=True)
        self.lines(".team/.gitignore", IGNORED)
        if f is None:
            print("  left as they are: the agents that write code (no %s to make them from)" % FINDINGS)
            f = {}
        for d in doer_domains(f):
            self.put(".claude/agents/%s-engineer.md" % d, doer(d, f, cfg))
        for d in f.get("domains", []):
            if d not in doer_domains(f):
                self.problem("there is no template for a '%s' agent; that domain was left out" % d)
        for name in cfg.get("AUTOTEAM_DOERS", "").split():
            if not os.path.exists(self.at(".claude/agents/%s.md" % name)) and not self.dry:
                self.problem("AUTOTEAM_DOERS names %s, and .claude/agents/%s.md does not exist" % (name, name))
        self.put(".claude/agents/health-sentinel.md", read(os.path.join(CORE, "agents", "health-sentinel.md")))

    def new_settings(self, path):
        cfg = config_in_use(path)
        if cfg is None:
            return None
        example, add, comment = read(os.path.join(CORE, "team", "autoteam.config.example.sh")), [], []
        for line in example.split("\n"):
            m = re.match(r"(AUTOTEAM_[A-Z_]+)=(.*)", line)
            if line.startswith("#"):
                comment.append(line)
                continue
            if m and m.group(1) not in cfg:
                if m.group(1) == "AUTOTEAM_BASE_BRANCH":   # "main" would be a guess
                    head = self.git("symbolic-ref", "--short", "refs/remotes/origin/HEAD").stdout.strip()
                    line = 'AUTOTEAM_BASE_BRANCH="%s"' % (head.split("/", 1)[-1] or "main")
                    m = re.match(r"(AUTOTEAM_[A-Z_]+)=(.*)", line)
                if "<" in m.group(2):
                    self.problem("%s needs %s, which only you know" % (CONFIG, m.group(1)))
                else:
                    add += comment + [line]
                    cfg[m.group(1)] = "".join(shlex.split(m.group(2), comments=True))
            comment = []
        if add:
            text = read(path).rstrip("\n") + "\n\n# ── Added by an update of nightpack ──\n" + "\n".join(add) + "\n"
            if self.write(CONFIG, text.encode("utf-8")):
                self.did("~", CONFIG + ", new settings at their defaults: " + " ".join(re.match(r"\w+", l).group(0) for l in add if not l.startswith("#")))
        return cfg

    def lines(self, rel, wanted):
        have = read(self.at(rel)).split("\n") if os.path.exists(self.at(rel)) else []
        missing = [l for l in wanted if l not in have]
        if missing and self.write(rel, "\n".join([l for l in have if l] + missing + [""]).encode("utf-8")):
            self.did("~" if have else "+", rel)

    def knowledge(self, _):
        print("knowledge")
        index = self.at("knowledge/index.md")
        fresh = not os.path.lexists(self.at("knowledge"))
        if not fresh and not (os.path.isfile(index) and re.search(r"^okf_version:", read(index), re.M)):
            self.problem("this repo already has a knowledge/ that is something else; nothing was added to it")
            return False
        self.put_tree(os.path.join(CORE, "knowledge", "scripts"), "scripts/knowledge")
        if fresh and not self.lock.get("bundle"):   # removed since: it stays removed
            self.new_bundle()
        rel = ".claude/settings.json"
        try:
            data = json.loads(read(self.at(rel))) if os.path.exists(self.at(rel)) else {}
            groups = data.setdefault("hooks", {}).setdefault("PostToolUse", [])
            present = has_edit_hook(groups)
        except (ValueError, AttributeError, TypeError, OSError) as exc:
            if not self.lock.get("hook"):
                self.problem("%s was left as it is (%s). Add the hook by hand: scripts/knowledge/hook_post_edit.sh, PostToolUse, %s" % (rel, exc, "|".join(EDIT_TOOLS)))
            return
        if present:
            self.lock["hook"] = True
            return
        if self.lock.get("hook"):   # it is gone, so you removed it, or an older version never added it
            print('  left out: the hook that shows what is written about an edited file. To add it, delete "hook" from %s and run this again' % LOCK)
            return
        groups.append({"matcher": "|".join(EDIT_TOOLS), "hooks": [{"type": "command", "timeout": 15, "command": HOOK}]})
        if self.write(rel, (json.dumps(data, indent=2, ensure_ascii=False) + "\n").encode("utf-8")):
            self.did("~", rel + " (one hook)")
            self.lock["hook"] = True

    def new_bundle(self):
        """Written beside, then moved: an interruption never leaves half a bundle."""
        src, today = os.path.join(CORE, "knowledge", "bundle"), datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        if not os.access(self.repo, os.W_OK):
            self.problem("cannot write knowledge/: %s is read-only" % self.repo)
            return
        if not self.dry:
            with tempfile.TemporaryDirectory(dir=self.repo, prefix=".nightpack-") as tmp:
                for folder, _, names in os.walk(src):
                    to = os.path.join(tmp, "knowledge", os.path.relpath(folder, src))
                    os.makedirs(to, exist_ok=True)
                    for name in names:
                        with open(os.path.join(to, name), "w", encoding="utf-8") as fh:
                            fh.write(read(os.path.join(folder, name)).replace("{{TODAY}}", today))
                os.rename(os.path.join(tmp, "knowledge"), self.at("knowledge"))
            for args in (["reindex"], ["validate", "--strict"]):
                if subprocess.run([sys.executable, self.at("scripts/knowledge/kb.py")] + args, cwd=self.repo, capture_output=True).returncode:
                    self.problem("the new bundle does not pass: python3 scripts/knowledge/kb.py " + " ".join(args))
        self.lock["bundle"] = True
        self.did("+", "knowledge/ (an empty bundle, yours from now on)")

    def skills(self, f):
        print("skills")
        for name in sorted(os.listdir(os.path.join(CORE, "skills"))):
            rel = ".claude/skills/" + name
            if name == "dev-workflow" and f is None:
                print("  left out: dev-workflow (it needs your test and lint commands: run /nightpack tools)")
                continue
            def fill(text):
                return text if f is None else text.replace("{{PROJECT_MAP}}", project_map(f)).replace(
                    "{{VALIDATE_CMD}}", f["validate_cmd"] or ": # no validate command yet")
            src, mine = os.path.join(CORE, "skills", name), self.at(rel + "/SKILL.md")
            if os.path.lexists(self.at(rel)) and not any(k.startswith(rel + "/") for k in self.lock["files"]) \
                    and not (os.path.isfile(mine) and read(mine) == fill(read(os.path.join(src, "SKILL.md")))):
                self.did("kept", rel)     # a skill of yours that has the same name
                continue
            self.put_tree(src, rel, fill)

    def agents(self, _):
        print("agents")
        for name in sorted(os.listdir(os.path.join(CORE, "agents"))):
            if name != "health-sentinel.md":   # it comes with the loop
                self.put(".claude/agents/" + name, read(os.path.join(CORE, "agents", name)))


def main(argv):
    if argv[:1] == ["--check-findings"] and len(argv) == 2:
        found, errors = load_findings(argv[1])
        print("\n".join("PROBLEM: " + e for e in errors) or "findings: ok")
        if not errors and not found["validate_cmd"].strip():
            print("NOTE: validate_cmd is empty. The tools can be installed, the loop cannot: without checks there is no gate.")
        return 1 if errors else 0
    flags = {a for a in argv if a.startswith("--")}
    names = [a for a in argv if not a.startswith("--")]
    parts = names[1:]
    if not names or flags - {"--print", "--theirs"} or set(parts) - set(PARTS):
        print(__doc__, file=sys.stderr)
        return 2
    top = subprocess.run(["git", "-C", names[0], "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode:
        print("%s is not a git repo" % names[0], file=sys.stderr)
        return 2
    try:
        it = Installer(os.path.realpath(top.stdout.rstrip("\n")), "--print" in flags, "--theirs" in flags)
    except ValueError as exc:
        print("%s is damaged (%s). Restore it from git." % (LOCK, exc), file=sys.stderr)
        return 2
    parts = parts or it.lock["parts"] or ["knowledge", "skills", "agents"]

    # The facts about the repo: fresh from the skill, else those remembered from last time.
    facts = it.lock.get("facts")
    source = it.at(FINDINGS) if os.path.exists(it.at(FINDINGS)) else os.path.join(it.home, FINDINGS)
    if os.path.exists(source):
        found, errors = load_findings(source)
        if errors and os.path.exists(it.at(CONFIG)):
            print("NOTE: %s is not usable (%s). It is only needed the first time, so it was ignored." % (FINDINGS, errors[0]))
        elif errors:
            print("\n".join("PROBLEM: " + e for e in errors) + "\nNothing was done.", file=sys.stderr)
            return 1
        else:
            facts = found
            it.lock["facts"] = {k: facts[k] for k in ("stacks", "domains", "validate_cmd") if k in facts}
    if facts and "repo" not in facts and not os.path.exists(it.at(CONFIG)) and "loop" in parts:
        facts = None   # not enough to write a config from
    if facts and os.path.exists(it.at(CONFIG)):   # once it exists, the config has the last word
        facts = dict(facts, validate_cmd=(config_in_use(it.at(CONFIG)) or {}).get("AUTOTEAM_VALIDATE_CMD") or facts["validate_cmd"])
        if "facts" in it.lock:
            it.lock["facts"]["validate_cmd"] = facts["validate_cmd"]

    try:
        for part in [p for p in PARTS if p in parts]:
            try:
                refused = getattr(it, part)(facts) is False
            except (OSError, ValueError) as exc:   # ValueError: a file that is not UTF-8
                refused = False
                it.problem("%s was not finished: %s. Fix it and run this again" % (part, exc))
            if not refused and part not in it.lock["parts"]:
                it.lock["parts"].append(part)
    finally:   # whatever happened, remember what was written
        text = json.dumps(dict(it.lock, about="What nightpack installed here. Commit it: an update needs it to tell your edits from its own files."),
                          indent=1, sort_keys=True, ensure_ascii=False) + "\n"
        if (it.lock["parts"] or it.lock["files"]) and (not os.path.exists(it.at(LOCK)) or read(it.at(LOCK)) != text):
            it.write(LOCK, text.encode("utf-8"))
    if it.git("check-ignore", "-q", ".claude/skills").returncode == 0:
        print("NOTE: .claude/ is gitignored here: worktrees and teammates will not have these skills and agents.")
    print("%d added, %d updated, %d kept. %s" % (it.count["+"], it.count["~"], it.count["kept"],
                                                "Nothing was written." if it.dry else "Nothing was committed."))
    return it.rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
