#!/usr/bin/env python3
"""What the agents of this repo used, and what a finished issue takes.

Claude Code and Codex write down each session with its tokens, also of one that was stopped halfway. This
reads those files: nothing changes in how an agent is started, no verdict depends on it, nothing waits for it.
Only sessions that the loop started here are counted, never yours, and only their numbers are kept.

Usage: usage.py collect            reads what is new into .team/journal/usage.tsv
       usage.py sum                the last 7 days into .team/journal/costs.json, for the morning page (asks GitHub)
       usage.py report             both, then prints them. gate_runner.sh --costs does this
       usage.py mark               how the temporary folders of this repo's agents begin: it says whose they are

What is not known stays unknown: a session without numbers is counted as such, never as zero. Models are
compared by their public list prices, for the shares only. That is not what you pay with a subscription.
"""
import collections
import concurrent.futures
import datetime
import fcntl
import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

DAYS = 7
# Dollars per million tokens: new input, cache written for 5 minutes, for an hour, cache read, output.
# Read on 2027-01-02 from platform.claude.com and developers.openai.com. A model that is not here is said to be missing.
PRICES = ((r"^claude-opus-5-[56]\b", (4, 5, 8, .2, 20)), (r"^claude-opus-5$", (5, 6.25, 10, .5, 25)),
          (r"^claude-sonnet-5-[56]\b", (2, 2.5, 4, .1, 10)), (r"^claude-sonnet-5$", (2, 2.5, 4, .2, 10)),
          (r"^claude-haiku-5-5\b", (.1, .125, .2, .01, .5)), (r"^claude-fable-5-2\b", (8, 10, 16, .2, 40)),
          (r"^claude-fable-5-1\b", (10, 12.5, 20, .25, 50)), (r"^claude-fable-5$", (10, 12.5, 20, 1, 50)),
          (r"^gpt-6\.[23]-astra$", (8, 8, 8, .4, 40)), (r"^gpt-6\.[12]-sol$", (2, 2, 2, .1, 10)), (r"^gpt-6\.1-terra$", (1, 1, 1, .05, 5)))
COLUMNS = ("read_at", "session", "start", "seconds", "role", "pr", "branch", "issue", "tool", "model", "new", "cache5", "cache60", "cached", "written")
KINDS = COLUMNS[-5:]
ROLES = collections.OrderedDict((
    ("code", "writing the change"), ("help", "helpers of its author, mostly reviews before it is handed over"), ("review", "the external review"),
    ("fix", "repairs after a refusal"), ("lead", "handing out the work"), ("scenarios", "hidden scenarios"), ("wave", "review of a whole wave"),
    ("packet", "pages for a decision"), ("change", "texts for the morning"), ("knowledge", "keeping knowledge/ true")))


def mark(repo):
    return "np-" + hashlib.sha256(os.path.normpath(str(repo)).encode()).hexdigest()[:10] + "-"


def records(path):
    with open(path, encoding="utf-8", errors="replace") as lines:
        for line in lines:
            try:
                one = json.loads(line)
            except ValueError:
                continue   # the last line of a session that is being written
            if isinstance(one, dict):
                yield one


def stamp(text):
    try:
        return int(datetime.datetime.strptime(str(text)[:19] + "+0000", "%Y-%m-%dT%H:%M:%S%z").timestamp())
    except ValueError:
        return 0


class Early(Exception):
    """A session that has just begun: it does not say yet whose it is."""


class Usage:
    def __init__(self):
        self.repo = os.path.normpath(os.environ["AUTOTEAM_REPO"])
        self.base = os.environ.get("AUTOTEAM_BASE_BRANCH") or "main"
        self.trees = os.path.join(os.path.dirname(self.repo), os.environ.get("AUTOTEAM_WORKTREE_PREFIX") or os.path.basename(self.repo) + "-team") + "-"
        self.journal = Path(self.repo) / ".team" / "journal"
        self.journal.mkdir(parents=True, exist_ok=True)
        self.table = self.journal / "usage.tsv"

    def load(self, name, default):
        try:
            return json.loads((self.journal / name).read_text())
        except (OSError, ValueError):
            return default   # all of it can be read again

    def save(self, name, value):
        new = self.journal / (name + ".new")
        new.write_text(json.dumps(value, ensure_ascii=False))
        os.replace(new, self.journal / name)

    # ── Whose session it is ─────────────────────────────────────────────────────────────────────
    def place(self, folder):
        """The folder an agent worked in -> its role, pull request and issue. None: not one of the loop's own folders."""
        folder = str(folder or "")
        if folder.startswith(self.trees):
            name = folder[len(self.trees):].split("/")[0]
            known = re.match(r"(gate|fix|packet)-([0-9]+)$", name)
            if known:
                return {"gate": "review"}.get(known.group(1), known.group(1)), known.group(2), "-"
            return (name, "-", "-") if name in ("change", "knowledge") else None
        known = re.search("/" + re.escape(mark(self.repo)) + r"(scenarios|wave|knowledge)-(?:([0-9]+)-)?", folder + "/")
        return (known.group(1), "-", known.group(2) or "-") if known else None

    # ── Reading ─────────────────────────────────────────────────────────────────────────────────
    def collect(self):
        seen = self.load("usage-seen.json", {})
        seen = seen if self.table.exists() else {}
        rows, now = [], time.time_ns()
        for path, read in self.files(seen):
            try:
                is_ = os.stat(path)
                if seen.get(path) in (0, [is_.st_mtime_ns, is_.st_size]):
                    continue
                mine = read(path)
            except Early:
                continue
            except (OSError, ValueError, TypeError, AttributeError, KeyError, IndexError) as problem:
                print("usage: %s could not be read (%s)" % (path, type(problem).__name__), file=sys.stderr)
                continue
            seen[path] = 0 if mine is None else [is_.st_mtime_ns, is_.st_size]
            rows += [[now] + row for row in mine or []]
        if self.table.exists() and self.table.stat().st_size > 1 << 26:   # what is older than a month is read by nobody
            keep, new = self.runs(), self.table.with_suffix(".new")
            new.write_text("".join("\t".join(str(one[k]) for k in COLUMNS) + "\n" for one in keep), encoding="utf-8")
            os.replace(new, self.table)
        if rows or not self.table.exists():
            whole = not self.table.exists() or self.table.stat().st_size == 0 or self.table.read_bytes()[-1:] == b"\n"
            with open(self.table, "a", encoding="utf-8") as table:
                table.write(("" if whole else "\n") + "".join("\t".join(re.sub(r"\s", " ", str(field)) or "-" for field in row) + "\n" for row in rows))
        self.save("usage-seen.json", {path: what for path, what in seen.items() if os.path.exists(path)})
        return 0

    def files(self, seen):
        slug = lambda text: re.sub(r"[^A-Za-z0-9]", "-", text)
        projects = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "projects"
        for folder in sorted(projects.iterdir()) if projects.is_dir() else []:
            if folder.name == slug(self.repo) or folder.name.startswith(slug(self.trees)) or mark(self.repo) in folder.name:
                for main in sorted(folder.glob("*.jsonl")):
                    yield str(main), self.claude
                    for sub in sorted((folder / main.stem / "subagents").rglob("*.jsonl")):
                        yield str(sub), self.claude
        sessions = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex") / "sessions"
        oldest = time.strftime("%Y/%m/%d", time.gmtime(time.time() - 35 * 86400))
        for path in sorted(sessions.glob("*/*/*/*.jsonl")) if sessions.is_dir() else []:
            if "/".join(path.parts[-4:-1]) >= oldest:
                yield str(path), self.codex

    def owner(self, path):
        """The session that the loop started -> role, pull request, issue. None: somebody else's."""
        first = next((one for one in records(path) if one.get("type") == "user"), None)
        if first is None:
            raise Early
        said = (first.get("message") or {}).get("content")
        if not isinstance(said, str):
            said = " ".join(str(part.get("text", "")) for part in said or [] if isinstance(part, dict))
        if first.get("entrypoint") != "sdk-cli":   # typed by a person, in a folder of the loop
            return None
        if first.get("cwd") == self.repo:
            return ("lead", "-", "-") if said.startswith("# Orchestrator Playbook") else None
        return self.place(first.get("cwd"))

    def claude(self, path):
        parts = Path(path).parts
        sub = "subagents" in parts
        main = Path(*parts[:parts.index("subagents")]).with_suffix(".jsonl") if sub else Path(path)
        owner = self.owner(main)
        if owner is None:
            return None
        role, pr, issue = owner
        if sub and role == "lead":
            try:
                role = "code" if json.loads(Path(path[:-6] + ".meta.json").read_text()).get("worktreePath") else "help"
            except (OSError, ValueError, AttributeError):
                role = "help"
        used, times, branch, blank, spare = collections.OrderedDict(), [], "", set(), ""
        for one in records(path):
            times.append(stamp(one.get("timestamp")))
            at = one.get("gitBranch")
            if at and at != "HEAD":   # back on the base: what follows is for the next branch
                branch = "" if at == self.base or at.startswith("worktree-") else at
                spare = at if at.startswith("worktree-") else spare   # the one it was given: its own only if it made no other
            said = one.get("message")
            if one.get("type") == "assistant" and isinstance(said, dict) and said.get("model") != "<synthetic>":
                count = said.get("usage")
                if not isinstance(count, dict) or not all(isinstance(count.get(k), int) for k in ("input_tokens", "output_tokens")):
                    blank.add(said.get("id"))
                    continue
                # one answer is written down in several lines, each with the numbers so far: the last one holds
                cache, hour = count.get("cache_creation_input_tokens") or 0, (count.get("cache_creation") or {}).get("ephemeral_1h_input_tokens") or 0
                before = used.get(said.get("id"))
                used[said.get("id")] = (before[0] if before else branch, said.get("model") or "-",
                                        (count.get("input_tokens") or 0, cache - hour, hour, count.get("cache_read_input_tokens") or 0, count.get("output_tokens") or 0))
        # What an agent does before it makes its branch is for that branch. After its last one, for the last.
        names, ahead = [], ""
        for at, _, _ in reversed(list(used.values())):
            ahead = at or ahead
            names.append(ahead)
        sums, past = collections.OrderedDict(), ""
        for name, (_, model, count) in zip(reversed(names), list(used.values())):
            past = name or past
            key = ("-" if pr != "-" or role == "lead" else past or spare or "-", model)
            sums[key] = [a + b for a, b in zip(sums.get(key, (0,) * 5), count)]
        if blank - set(used):
            sums[("-", "-")] = ["-"] * 5   # an answer without numbers: a part of it is unknown
        session = main.stem + ("/" + Path(path).stem if sub else "")
        return self.rows(session, times, role, pr, issue, "claude", sums)

    def codex(self, path):
        with open(path, encoding="utf-8", errors="replace") as lines:
            try:
                about = json.loads(lines.readline()).get("payload") or {}
            except ValueError:
                raise Early from None
        owner = self.place(about.get("cwd"))
        if owner is None or about.get("originator") != "codex_exec":
            return None
        times, model, last, sums, blank = [], "-", [0] * 5, collections.OrderedDict(), False
        for one in records(path):
            times.append(stamp(one.get("timestamp")))
            load = one.get("payload") if isinstance(one.get("payload"), dict) else {}
            if one.get("type") == "turn_context":
                model = load.get("model") or model
            if load.get("type") == "token_count" and (load.get("info") or {}).get("total_token_usage"):
                total = load["info"]["total_token_usage"]
                if not all(isinstance(total.get(k), int) for k in ("input_tokens", "output_tokens")):
                    blank = True
                    continue
                cached, kept = total.get("cached_input_tokens") or 0, total.get("cache_write_input_tokens") or 0
                now = [total["input_tokens"] - cached - kept, kept, 0, cached, total["output_tokens"]]
                # It gives the sum since the beginning. What was added is for the model that answers now.
                sums[("-", model)] = [a + b - c for a, b, c in zip(sums.get(("-", model), (0,) * 5), now, last)]
                last = now
        if blank:
            sums[("-", "-")] = ["-"] * 5
        return self.rows(about.get("id") or Path(path).stem, times, owner[0], owner[1], owner[2], "codex", sums)

    def rows(self, session, times, role, pr, issue, tool, sums):
        times = [t for t in times if t]
        start, seconds = (min(times), max(times) - min(times)) if times else (0, 0)
        out = []
        for (branch, model), count in (sums or {("-", "-"): ["-"] * 5}).items():
            out.append([session, start, seconds if not out else 0, role, pr, branch, issue, tool, model] + list(count))
        return out

    def runs(self):
        """The last reading of each session: one that was still going on is read again."""
        latest, oldest = {}, time.time() - 35 * 86400
        for line in self.table.read_text(encoding="utf-8").split("\n") if self.table.exists() else []:
            fields = line.split("\t")
            if len(fields) != len(COLUMNS) or not fields[0].isdigit() or not fields[2].isdigit():
                continue
            one = dict(zip(COLUMNS, fields))
            one["start"], one["at"] = int(one["start"]), int(one["read_at"])
            one["count"] = [int(one[k]) for k in KINDS] if all(re.fullmatch(r"-?[0-9]+", one[k]) for k in KINDS) else None
            if one["session"] not in latest or latest[one["session"]][0]["at"] != one["at"]:   # the table only grows: the later one
                latest[one["session"]] = []
            latest[one["session"]].append(one)
        return [one for rows in latest.values() for one in rows if one["start"] >= oldest]

    # ── What GitHub says became of it ───────────────────────────────────────────────────────────
    def ask(self, parts):
        """Many questions in one request. What GitHub does not know is left out; no answer at all stops here."""
        parts = list(parts)

        def one(n):
            query = "query($owner: String!, $name: String!) {repository(owner: $owner, name: $name) {%s}}" % " ".join(parts[n:n + 50])
            done = subprocess.run(["gh", "api", "graphql", "-F", "owner={owner}", "-F", "name={repo}", "-f", "query=" + query],
                                  capture_output=True, text=True, cwd=self.repo, timeout=120)
            try:
                said = json.loads(done.stdout)
                if any(error.get("type") != "NOT_FOUND" for error in said.get("errors") or []):
                    raise ValueError
                return dict(said["data"]["repository"])
            except (ValueError, KeyError, TypeError, AttributeError):
                raise OSError("GitHub did not answer: " + (done.stderr.strip().split("\n") or [""])[0][:200]) from None
        with concurrent.futures.ThreadPoolExecutor(4) as pool:
            return {key: value for some in pool.map(one, range(0, len(parts), 50)) for key, value in some.items() if value}

    def pulls(self, runs):
        fields = "number title state createdAt closedAt mergedAt baseRefName isCrossRepository url body closingIssuesReferences(first: 100) {nodes {number repository {nameWithOwner}}}"
        known = self.load("usage-pulls.json", {})
        last = {}
        for one in runs:
            last[one["pr"]] = max(last.get(one["pr"], 0), one["start"])
        # Merged is for good. One that was only closed can be opened again.
        final = {n for n, one in known.items() if one["state"] == "MERGED" or one["state"] == "CLOSED" and last.get(n, 0) <= one["closed"] < time.time() - 30 * 86400}
        numbers = sorted({one["pr"] for one in runs if one["pr"] != "-"} - final | {n for n in known if n not in final}, key=int)
        ends = {}
        for n in final:
            ends[known[n]["branch"]] = max(ends.get(known[n]["branch"], 0), known[n]["closed"])
        # Also a branch whose pull request was closed before this run: its name is used again. For a few days, then it never had one.
        branches = sorted({one["branch"] for one in runs if one["branch"] != "-" and one["start"] > ends.get(one["branch"], 0) and (one["branch"] not in ends or one["start"] > time.time() - 3 * 86400)})
        answers = self.ask(["p%s: pullRequest(number: %s) {headRefName %s}" % (n, n, fields) for n in numbers]
                           + ["b%d: pullRequests(headRefName: %s, last: 10) {nodes {headRefName %s}}" % (i, json.dumps(name), fields) for i, name in enumerate(branches)])
        for value in answers.values():
            for one in value.get("nodes", [value]):
                if one["isCrossRepository"]:
                    continue
                here = "/".join(one["url"].split("/")[3:5]).lower()
                # As closes.jq does: GitHub fills the links only for pull requests to the default branch.
                closes = {link["number"] for link in one["closingIssuesReferences"]["nodes"] if link["repository"]["nameWithOwner"].lower() == here}
                closes |= {int(n) for n in re.findall(r"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\s+#([0-9]{1,9})(?![0-9])", one["body"] or "")}
                known[str(one["number"])] = dict(title=one["title"][:200], state=one["state"], base=one["baseRefName"], branch=one["headRefName"], closes=sorted(closes),
                                                 created=stamp(one["createdAt"]), closed=stamp(one["closedAt"]))
        self.save("usage-pulls.json", known)
        return known

    # ── Adding up ───────────────────────────────────────────────────────────────────────────────
    def sum(self):
        runs, now = self.runs(), time.time()
        known, since = self.pulls(runs), now - DAYS * 86400
        named = collections.defaultdict(list)
        for n, one in known.items():
            named[one["branch"]].append((one["closed"] or now + 1, int(n)))
        for one in runs:
            if one["pr"] == "-":   # a branch name can be used again: the first that was not closed yet
                one["pr"] = str(next((n for closed, n in sorted(named.get(one["branch"], [])) if closed >= one["start"]), "-"))
            one["price"] = self.price(one)
        runs = self.share(runs)
        finished = [(n, pull) for n, pull in known.items() if pull["state"] == "MERGED" and pull["base"] == self.base and pull["closed"] >= since]
        issues = self.ask("i%d: issue(number: %d) {number title state stateReason closedAt}" % (n, n) for n in sorted({n for _, pull in finished for n in pull["closes"]}))
        merged = collections.defaultdict(list)
        for _, pull in finished:
            for n in pull["closes"]:
                merged[n].append(pull["closed"])
        work = collections.defaultdict(list)   # issue -> its runs, with the part of each that is for it
        for run in runs:
            closes = known.get(run["pr"], {}).get("closes") or ([int(run["issue"])] if run["issue"] != "-" else [])
            for n in closes if run["price"] is not None else []:
                work[n].append((run, run["part"] / len(closes), len(closes) > 1))
        per = []
        for one in issues.values():
            if one["state"] != "CLOSED" or one.get("stateReason") not in (None, "COMPLETED"):
                continue   # opened again: not finished
            if stamp(one["closedAt"]) < min(merged[one["number"]]) - 60:
                continue   # somebody had closed it before: no pull request finished it
            total, part, prs, shared = [0] * 5, dict(all=0, fix=0), set(), False
            for run, by, several in work[one["number"]]:
                if run["start"] <= stamp(one["closedAt"]):   # what came after it was finished is not for it
                    shared = shared or several
                    prs |= {int(run["pr"])} if run["pr"] != "-" else set()
                    total = [a + b * by for a, b in zip(total, run["count"])]
                    part["all"] += run["price"] * by
                    part["fix"] += run["price"] * by if run["role"] == "fix" else 0
            if part["all"]:
                per.append(dict(issue=one["number"], title=one["title"][:200], prs=sorted(prs), shared=shared, price=part["all"], fixes=part["fix"] / part["all"],
                                read=int(sum(total[:4])), written=int(total[4])))
        per.sort(key=lambda one: -one["price"])
        middle = lambda key: (lambda all_: (all_[(len(all_) - 1) // 2] + all_[len(all_) // 2]) / 2 if all_ else 0)(sorted(one[key] for one in per))
        typical = middle("price")
        week = [run for run in runs if run["start"] >= since]
        priced = [run for run in week if run["price"] is not None]
        whole = sum(run["price"] * run["part"] for run in priced) or 1
        by = lambda test: sum(run["price"] * run["part"] for run in priced if test(run)) / whole
        lost = lambda run: known.get(run["pr"], {}).get("state") == "CLOSED"
        self.save("costs.json", dict(
            measured=len({run["session"] for run in priced}), at=int(now), days=DAYS, runs=len({run["session"] for run in week}), finished=len(per),
            read=int(middle("read")), written=int(middle("written")),
            top=[dict({k: one[k] for k in ("issue", "title", "prs", "shared", "fixes", "read", "written")}, times=one["price"] / typical) for one in per[:3]],
            parts=[dict(role=role, name=name, share=by(lambda run: run["role"] == role)) for role, name in ROLES.items() if any(run["role"] == role for run in priced)],
            lost=by(lost), lost_prs=sorted({int(run["pr"]) for run in priced if lost(run)}),
            unknown=len({run["session"] for run in week if run["count"] is None}) + self.silent(week, since),
            unpriced=sorted({run["model"] for run in week if run["count"] and run["price"] is None})))
        return 0

    def price(self, run):
        rate = next((rate for model, rate in PRICES if re.search(model, run["model"])), None)
        return sum(a * b for a, b in zip(rate, run["count"])) if rate and run["count"] else None

    def share(self, runs):
        """The run that hands out the work, and a helper that does not say for what, are shared between the pull requests that came out of it."""
        made = collections.defaultdict(set)
        for run in runs:
            if "/" in run["session"] and (run["pr"], run["branch"]) != ("-", "-"):
                made[run["session"].split("/")[0]].add((run["pr"], run["pr"] == "-" and run["branch"]))   # one without a pull request yet has its part too
        out = []
        for run in runs:
            loose = run["role"] == "help" and (run["pr"], run["branch"]) == ("-", "-")   # it stayed on the base branch: nothing says for which one
            prs = sorted(made[run["session"].split("/")[0]], key=str) if run["role"] == "lead" or loose else []
            out += [dict(run, pr=pr, part=1 / len(prs)) for pr, _ in prs] or [dict(run, part=1)]
        return out

    def silent(self, week, since):
        """Reviews that the gate timed and that left no session here: another reviewer, or another machine."""
        asked, seen = collections.Counter(), collections.Counter(pr for pr, _ in {(run["pr"], run["session"]) for run in week if run["role"] == "review" and "/" not in run["session"]})
        try:
            for line in open(self.journal / "stages.tsv", encoding="utf-8", errors="replace"):
                fields = line.split("\t")
                if len(fields) > 7 and fields[6] == "review" and fields[0].isdigit() and int(fields[0]) >= since:
                    asked[fields[1]] += 1
        except OSError:
            pass
        return sum((asked - seen).values())

    def report(self):
        self.collect()
        self.sum()   # both under the lock
        now = self.load("costs.json", {})
        count = lambda n: "%.1fM" % (n / 1e6) if n >= 1e6 else "%dk" % round(n / 1e3)
        print("last %d days: %d agent runs, %d finished issue(s)" % (now["days"], now["runs"], now["finished"]))
        if now["finished"]:
            print("a finished issue, in the middle: %s tokens read, %s written" % (count(now["read"]), count(now["written"])))
            for one in now["top"]:
                print("  #%d  %.1f times that, %d%% of it repairs%s  %s" % (one["issue"], one["times"], round(100 * one["fixes"]), ", shared with the other issues of its pull request" if one["shared"] else "", one["title"]))
        if now["runs"] and not now["measured"]:
            print("nothing could be measured")
        for one in now["parts"]:
            print("%4d%%  %s" % (round(100 * one["share"]), one["name"]))
        if now["lost_prs"]:
            print("%d%% of all went to pull requests that were closed without merging: %s" % (round(100 * now["lost"]), " ".join("#%d" % n for n in now["lost_prs"])))
        if now["unknown"]:
            print("unknown, not counted: %d run(s) left no numbers" % now["unknown"])
        if now["unpriced"]:
            print("not counted, no list price known here: " + ", ".join(now["unpriced"]))
        print("The shares compare the models by list price. It is not what you pay with a subscription.")
        return 0


if __name__ == "__main__":
    what = sys.argv[1:2]
    if what == ["mark"]:
        print(mark(os.environ["AUTOTEAM_REPO"]))
    elif what and what[0] in ("collect", "sum", "report") and len(sys.argv) == 2:
        try:
            mine = Usage()
            with open(mine.journal.parent / ".usage.lock", "w") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)   # by hand and by the gate at the same time
                sys.exit(getattr(mine, what[0])())
        except (OSError, subprocess.TimeoutExpired) as problem:
            print("usage: %s" % str(problem)[:300], file=sys.stderr)
            sys.exit(1)
    else:
        sys.exit(__doc__.strip())
