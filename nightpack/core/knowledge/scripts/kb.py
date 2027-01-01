#!/usr/bin/env python3
"""kb.py — query CLI over this repo's knowledge bundle (``knowledge/``).

Standard library only. Self-locating: the repo root is derived from this file's
own path, so the tool works from any cwd and from an editor hook.

Subcommands
-----------
  route     which concepts document a given code path
  touched   which paragraphs cite something that a change touches
  search    keyword search over the bundle
  show      print one concept in full
  drift     which concepts are older than the code they describe
  reindex   regenerate area index.md link lists + knowledge/ROUTING.md
  validate  is the bundle well-formed, and does every path and link in it resolve
  privacy   flag likely personal data in Markdown before sharing
  stats     coverage / staleness / link topology

The files follow the Open Knowledge Format conventions (one concept per markdown
file, YAML frontmatter with a ``type``), so other OKF tools can read them.

Exit codes: 0 = ok/found, 1 = findings or not-found, 2 = usage or internal error.
"""

from __future__ import annotations

import argparse
import datetime as _dt
import json
import os
import re
import subprocess
import sys

# --------------------------------------------------------------------------
# Locations
# --------------------------------------------------------------------------

SCRIPT = os.path.realpath(__file__)
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(SCRIPT)))
BUNDLE_DIRNAME = "knowledge"
BUNDLE = os.path.join(REPO_ROOT, BUNDLE_DIRNAME)
ROUTING_NAME = "ROUTING.md"
RESERVED = {"index.md", "log.md"}
GENERATED = {ROUTING_NAME}
LOG_DIRNAME = "log.d"
LOG_HEADER_RE = re.compile(r"^## \d{4}-\d{2}-\d{2} — \S")

LINK_RE = re.compile(r"\[([^\]]*)\]\(([^)]+)\)")
BULLET_RE = re.compile(
    r"^(\s*)([*-])\s+\[(?P<title>[^\]]*)\]\((?P<target>[^)]+)\)"
    r"(?:\s*[-—]\s*(?P<desc>.*))?$")


class KBError(Exception):
    """Any condition we want to report cleanly instead of traceback-ing."""


# --------------------------------------------------------------------------
# Minimal YAML-frontmatter parser
# --------------------------------------------------------------------------

def _unquote(value: str) -> str:
    v = value.strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
        return v[1:-1]
    return v


def parse_frontmatter(text: str):
    """Return ``(fields, body)``.

    ``fields`` is ``{}`` when the document has no parseable leading frontmatter
    block. Scalars come back as ``str``; ``- `` lists and inline ``[a, b]``
    lists come back as ``list[str]``; block scalars (``|`` / ``>``) come back as
    a single joined ``str``. Nested mappings are ignored (nothing in this bundle
    uses them).
    """
    if text.startswith("﻿"):
        text = text[1:]
    lines = text.splitlines()
    if not lines or lines[0].strip() != "---":
        return {}, text
    close = None
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            close = i
            break
    if close is None:            # opened but never closed
        return {}, text
    fm_lines = lines[1:close]
    body = "\n".join(lines[close + 1:])

    fields = {}
    key = None
    block_indent = None
    for raw in fm_lines:
        if not raw.strip():
            if block_indent is not None and key is not None:
                fields[key] = fields[key] + "\n"
            continue
        stripped = raw.strip()
        indented = raw[:1] in (" ", "\t")

        # continuation of a block scalar
        if block_indent is not None:
            if indented:
                fields[key] = (fields[key] + " " + stripped).strip()
                continue
            block_indent = None

        if stripped.startswith("#") and not indented:
            continue

        if stripped.startswith("- "):
            if key is None:
                continue
            item = _unquote(stripped[2:])
            cur = fields.get(key)
            if isinstance(cur, list):
                cur.append(item)
            elif cur in (None, ""):
                fields[key] = [item]
            else:
                fields[key] = [cur, item]
            continue
        if stripped == "-":
            continue

        if indented:             # nested mapping — not used here, skip
            continue

        m = re.match(r"^([A-Za-z0-9_.-]+)\s*:\s*(.*)$", raw)
        if not m:
            continue
        key = m.group(1)
        value = m.group(2).strip()
        if value in ("|", "|-", ">", ">-"):
            fields[key] = ""
            block_indent = True
            continue
        if value.startswith("[") and value.endswith("]"):
            inner = value[1:-1].strip()
            fields[key] = [_unquote(x) for x in inner.split(",") if x.strip()]
            continue
        if value == "":
            fields[key] = []     # provisionally a list; scalars never do this
            continue
        fields[key] = _unquote(value)

    # a `key:` with nothing following stays an empty list -> normalise to ""
    for k, v in list(fields.items()):
        if v == []:
            fields[k] = ""
    return fields, body


# --------------------------------------------------------------------------
# Concept model
# --------------------------------------------------------------------------

class Concept:
    __slots__ = ("path", "rel", "bundle_rel", "area", "slug", "fields",
                 "body", "raw")

    def __init__(self, path, rel, bundle_rel, area, slug, fields, body, raw):
        self.path = path
        self.rel = rel                  # knowledge/api/chat.md
        self.bundle_rel = bundle_rel    # api/chat.md
        self.area = area                # api
        self.slug = slug                # chat
        self.fields = fields
        self.body = body
        self.raw = raw

    # -- convenience accessors -------------------------------------------
    def _str(self, key):
        v = self.fields.get(key, "")
        if isinstance(v, list):
            return " ".join(v)
        return v or ""

    @property
    def title(self):
        return self._str("title") or self.slug

    @property
    def description(self):
        return self._str("description")

    @property
    def type(self):
        return self._str("type")

    @property
    def timestamp(self):
        return self._str("timestamp")

    @property
    def tags(self):
        v = self.fields.get("tags", [])
        return v if isinstance(v, list) else ([v] if v else [])

    @property
    def code_paths(self):
        v = self.fields.get("code_paths", [])
        if isinstance(v, list):
            return [p for p in (x.strip() for x in v) if p]
        return [v.strip()] if v.strip() else []


def load_concepts(bundle=None):
    """Walk the bundle and return the concept list (index/log/ROUTING excluded).

    ``bundle`` is resolved at call time (not bound as a default) so the module
    constant can be overridden — the tests rely on that.
    """
    bundle = bundle or BUNDLE
    if not os.path.isdir(bundle):
        raise KBError("knowledge bundle not found: %s" % bundle)
    out = []
    for dirpath, dirnames, filenames in os.walk(bundle):
        # log.d/ holds log entries without frontmatter, not concepts.
        dirnames[:] = [d for d in dirnames if not d.startswith(".") and d != LOG_DIRNAME]
        for name in sorted(filenames):
            if not name.lower().endswith(".md"):
                continue
            if name.lower() in RESERVED or name in GENERATED:
                continue
            path = os.path.join(dirpath, name)
            try:
                with open(path, "r", encoding="utf-8") as fh:
                    raw = fh.read()
            except (OSError, UnicodeDecodeError) as exc:
                warn("unreadable concept %s (%s)" % (path, exc))
                continue
            fields, body = parse_frontmatter(raw)
            bundle_rel = os.path.relpath(path, bundle).replace(os.sep, "/")
            area = bundle_rel.split("/")[0] if "/" in bundle_rel else ""
            out.append(Concept(
                path=path,
                rel=os.path.relpath(path, REPO_ROOT).replace(os.sep, "/"),
                bundle_rel=bundle_rel,
                area=area,
                slug=name[:-3],
                fields=fields,
                body=body,
                raw=raw,
            ))
    out.sort(key=lambda c: c.bundle_rel)
    return out


def warn(msg):
    sys.stderr.write("kb: %s\n" % msg)


# --------------------------------------------------------------------------
# Path handling
# --------------------------------------------------------------------------

def normalize_repo_path(arg, cwd=None):
    """Best-effort map an argument onto a repo-relative POSIX path.

    Returns ``None`` when the path is clearly outside the repository.
    """
    cwd = cwd or os.getcwd()
    p = os.path.expanduser(arg.strip())
    trailing = p.endswith("/") or p.endswith(os.sep)
    if os.path.isabs(p):
        cand = os.path.normpath(p)
        real_root = os.path.realpath(REPO_ROOT)
        for base in (REPO_ROOT, real_root):
            try:
                rel = os.path.relpath(os.path.realpath(cand), base)
            except ValueError:
                continue
            if not rel.startswith(".."):
                return _fmt(rel, trailing or os.path.isdir(cand))
        return None
    cand = os.path.normpath(p)
    if cand.startswith(".."):
        joined = os.path.normpath(os.path.join(cwd, cand))
        rel = os.path.relpath(joined, REPO_ROOT)
        if rel.startswith(".."):
            return None
        return _fmt(rel, trailing or os.path.isdir(joined))
    # relative: prefer repo-relative, fall back to cwd-relative
    if os.path.exists(os.path.join(REPO_ROOT, cand)):
        return _fmt(cand, trailing or os.path.isdir(os.path.join(REPO_ROOT, cand)))
    from_cwd = os.path.normpath(os.path.join(cwd, cand))
    if os.path.exists(from_cwd):
        rel = os.path.relpath(from_cwd, REPO_ROOT)
        if not rel.startswith(".."):
            return _fmt(rel, trailing or os.path.isdir(from_cwd))
    return _fmt(cand, trailing)      # may be a deleted path — still routable


def _fmt(rel, is_dir):
    rel = rel.replace(os.sep, "/")
    if rel.startswith("./"):
        rel = rel[2:]
    rel = rel.rstrip("/")
    return rel + "/" if is_dir else rel


def match_code_path(spec, rel):
    """Return ``"exact"``, ``"dir:<spec>"`` or ``None``."""
    r = rel.rstrip("/")
    if spec.endswith("/"):
        d = spec.rstrip("/")
        if r == d or r.startswith(d + "/"):
            return "dir:" + spec
        return None
    return "exact" if spec == r else None


def _rank(why):
    # exact first; then directory prefixes, shortest first (per CLI contract).
    if why == "exact":
        return (0, 0)
    return (1, len(why[len("dir:"):]))


# --------------------------------------------------------------------------
# git helpers
# --------------------------------------------------------------------------

def git_available():
    try:
        r = subprocess.run(["git", "rev-parse", "--show-toplevel"],
                           cwd=REPO_ROOT, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, text=True, timeout=15)
        return r.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def newest_commit_per_spec(specs):
    """Map each code_paths spec -> (iso_date, subject) of its newest commit.

    Runs the scan twice — once over the full history and once with
    ``--first-parent`` — and keeps the LATER date per spec.

    Why both: the plain scan reports when a commit was written, which can be long
    before its branch was merged. ``--first-parent`` reports when it landed.
    Taking the later of the two means staleness is never *under*-reported,
    whichever way a given branch was merged.
    """
    plain = _newest_commit_scan(specs, first_parent=False)
    mainline = _newest_commit_scan(specs, first_parent=True)
    merged = dict(plain)
    for spec, info in mainline.items():
        cur = merged.get(spec)
        if cur is None:
            merged[spec] = info
            continue
        cur_dt, new_dt = parse_iso(cur[0]), parse_iso(info[0])
        if cur_dt is None or (new_dt is not None and new_dt > cur_dt):
            merged[spec] = info
    return merged


def _newest_commit_scan(specs, first_parent=False):
    """One streaming ``git log`` pass; stops early once every spec is resolved.

    Specs with no commits (untracked / never committed / gitignored) are absent
    from the result — callers must treat "absent" as UNMEASURED, never as clean.
    """
    specs = list(dict.fromkeys(specs))
    if not specs:
        return {}
    exact = {}
    dirs = []
    for s in specs:
        if s.endswith("/"):
            dirs.append((s, s.rstrip("/")))
        else:
            exact.setdefault(s, []).append(s)
    resolved = {}
    cmd = ["git", "log"]
    if first_parent:
        cmd.append("--first-parent")
    cmd += ["--format=%x01%cI%x02%s", "--name-only", "--no-renames", "--"] + specs
    try:
        proc = subprocess.Popen(cmd, cwd=REPO_ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, text=True,
                                errors="replace")
    except (OSError, subprocess.SubprocessError) as exc:
        warn("git log failed: %s" % exc)
        return {}
    remaining = set(specs)
    cur = None
    try:
        for line in proc.stdout:
            line = line.rstrip("\n")
            if not line:
                continue
            if line.startswith("\x01"):
                iso, _, subject = line[1:].partition("\x02")
                cur = (iso.strip(), subject.strip())
                continue
            if cur is None or not remaining:
                continue
            f = line.strip()
            for s in exact.get(f, ()):
                if s in remaining:
                    resolved[s] = cur
                    remaining.discard(s)
            for spec, d in dirs:
                if spec in remaining and (f == d or f.startswith(d + "/")):
                    resolved[spec] = cur
                    remaining.discard(spec)
            if not remaining:
                break
    except (OSError, ValueError) as exc:
        warn("git log read error: %s" % exc)
    finally:
        try:
            if proc.stdout:
                proc.stdout.close()
        except OSError:
            pass
        try:
            proc.terminate()
            proc.wait(timeout=10)
        except (OSError, subprocess.SubprocessError):
            pass
    return resolved


# --------------------------------------------------------------------------
# Dates
# --------------------------------------------------------------------------

def parse_iso(value):
    """Parse an ISO-8601 timestamp into an aware datetime, or ``None``."""
    if not value:
        return None
    v = value.strip().strip("'\"")
    if not v:
        return None
    if v.endswith("Z") or v.endswith("z"):
        v = v[:-1] + "+00:00"
    try:
        dt = _dt.datetime.fromisoformat(v)
    except ValueError:
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d", "%Y/%m/%d"):
            try:
                dt = _dt.datetime.strptime(v, fmt)
                break
            except ValueError:
                continue
        else:
            return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=_dt.timezone.utc)
    return dt


def days_between(later, earlier):
    return int((later - earlier).total_seconds() // 86400)


# --------------------------------------------------------------------------
# route
# --------------------------------------------------------------------------

def cmd_route(args):
    concepts = load_concepts()
    best = {}          # concept.rel -> (rank, why, concept)
    for raw_path in args.paths:
        rel = normalize_repo_path(raw_path)
        if rel is None:
            warn("outside the repository, ignored: %s" % raw_path)
            continue
        for c in concepts:
            for spec in c.code_paths:
                why = match_code_path(spec, rel)
                if why is None:
                    continue
                rank = _rank(why)
                prev = best.get(c.rel)
                if prev is None or rank < prev[0]:
                    best[c.rel] = (rank, why, c)

    hits = sorted(best.values(), key=lambda t: (t[0], t[2].rel))
    if args.limit:
        hits = hits[:args.limit]

    if args.json:
        print(json.dumps([{
            "concept": c.rel,
            "title": c.title,
            "description": c.description,
            "why": why,
        } for _, why, c in hits], indent=2, ensure_ascii=False))
    else:
        for _, _, c in hits:
            print("%s — %s" % (c.rel, c.description))
        if not hits:
            print("no concept documents these paths", file=sys.stderr)
    return 0 if hits else 1


# --------------------------------------------------------------------------
# touched
# --------------------------------------------------------------------------

# A page does not become false by growing old: a change makes one sentence of it false, often on a page that does not list the
# file. So: the names and files a change touches, and every paragraph of the bundle that cites one of them.
NAME_RE = re.compile(r"[A-Za-z_][\w]*(?:[./-][\w]+)*")
NOT_READ = ("*.lock", "*-lock.*", "*.min.*", "*.map", "*.snap", "*.svg")
LINES_READ = 3000      # of one file: what changes more than that was generated


def cited_names(text, files=()):
    """What a reader would search for: some_name, someName, SomeName, and the files given."""
    out = set()
    for word in NAME_RE.findall(text):
        for part in {word, word.rsplit("/", 1)[-1]} | set(re.split(r"[./-]", word)):
            if part in files or len(part) >= 6 and "/" not in part and "." not in part and "-" not in part and (
                    "_" in part.strip("_") or re.search(r"[a-z0-9][A-Z]", part)):
                out.add(part)
    return out


def paragraphs(body):
    """Blocks of text, one per list item and per table row, each with its heading."""
    heading = ""
    for block in re.split(r"\n\s*\n|\n(?=\s*(?:[-*]|\d+\.) )|\n(?=\|)|\n(?=#)", body):
        if block.lstrip().startswith("#"):
            first, _, block = block.strip().partition("\n")
            heading = first.strip("# ")
        if block.strip():
            yield heading, block.strip("\n")


def git_text(*args):
    done = subprocess.run(["git", "-C", REPO_ROOT, "-c", "core.quotePath=false"] + list(args), capture_output=True)
    if done.returncode:
        raise KBError("git %s: %s" % (args[0], done.stderr.decode("utf-8", "replace").strip()[:300]))
    return done.stdout.decode("utf-8", "replace")


def concepts_at(commit):
    """The bundle as it is in a commit, whatever is checked out."""
    out = []
    for rel in git_text("ls-tree", "-r", "-z", "--name-only", commit, "--", BUNDLE_DIRNAME + "/").split("\0"):
        parts = rel.split("/")
        if not rel.lower().endswith(".md") or parts[-1].lower() in RESERVED or parts[-1] in GENERATED or any(p == LOG_DIRNAME or p.startswith(".") for p in parts):
            continue
        raw = git_text("show", "%s:%s" % (commit, rel))
        fields, body = parse_frontmatter(raw)
        out.append(Concept(path=None, rel=rel, bundle_rel="/".join(parts[1:]), area=parts[1] if len(parts) > 2 else "", slug=parts[-1][:-3], fields=fields, body=body, raw=raw))
    return out


def touched(change, concepts, most, added=()):
    """[(concept, heading, paragraph)], the likeliest first, and how many were left out. ``change``: what follows ``git diff``.
    ``added``: files that git does not know yet."""
    here = ["--", "."] + [":!" + BUNDLE_DIRNAME] + [":!" + p for p in NOT_READ]
    changed = [p for p in git_text("diff", "--name-only", "-z", "--no-renames", *change, *here).split("\0") if p] + list(added)
    files = {p.rsplit("/", 1)[-1] for p in changed} | set(changed)
    gone, new, count, inside = set(), set(), 0, False
    for line in git_text("diff", "-U0", "--no-color", "--no-ext-diff", "--no-renames", *change, *here).split("\n"):
        if line.startswith("diff --git "):
            count, inside = 0, False
        elif line.startswith("@@"):
            inside = True
        elif inside and line[:1] in ("-", "+") and count < LINES_READ:
            count += 1
            (gone if line[0] == "-" else new).update(cited_names(line[1:]))
    for path in added:
        try:
            with open(os.path.join(REPO_ROOT, path), encoding="utf-8") as fh:
                new.update(cited_names("".join(line for _, line in zip(range(LINES_READ), fh))))
        except (OSError, UnicodeDecodeError):
            pass           # not text: its name is enough
    words = gone | new | files
    if not words:
        return [], 0
    found, pages = [], {}
    for c in concepts:
        seen = set()
        for heading, block in paragraphs(c.body):
            names = set().union(*(cited_names(code, files) for code in re.findall(r"`([^`\n]+)`", block)))
            seen |= names
            if names & words:
                found.append((c, heading, block, names & words))
        for name in seen:
            pages[name] = pages.get(name, 0) + 1
    listed = {c.rel for c in concepts if any(match_code_path(spec, path) == "exact" for spec in c.code_paths for path in changed)}

    def weight(one):   # a name that one page cites says more than one that they all do; so does one that is gone
        return (2 if one[0].rel in listed else 1) * sum((2 if name in gone else 1) / pages[name] for name in one[3])
    found.sort(key=lambda one: (-weight(one), one[0].rel))
    kept, size = [], 0
    for one in found:
        if size + len(one[2]) <= most:
            kept.append(one[:3])
            size += len(one[2])
    return kept, len(found) - len(kept)


def cmd_touched(args):
    added = []
    if args.at:   # a finished change, and the bundle as it was left
        if ".." not in args.change:
            raise KBError("--at goes with a range: a..b")
        change, concepts = [args.change], concepts_at(args.at)
    else:         # yours, committed or not
        if ".." in args.change:
            raise KBError("for a range, say also which commit to read the pages in: --at <commit>")
        change, concepts = [git_text("merge-base", args.change, "HEAD").strip()], load_concepts()
        added = [p for p in git_text("ls-files", "-z", "--others", "--exclude-standard", "--", ".", ":!" + BUNDLE_DIRNAME).split("\0") if p]
    kept, left = touched(change, concepts, args.max, added)
    if args.json:
        print(json.dumps({"left_out": left, "paragraphs": [{"page": c.rel, "heading": h, "text": t} for c, h, t in kept]}, indent=2, ensure_ascii=False))
        return 0 if kept or left else 1
    pages = {}
    for c, heading, text in kept:
        pages.setdefault(c.rel, []).append((heading, text))
    for rel, blocks in pages.items():
        print("## %s" % rel)
        for heading, text in blocks:
            print("%s%s\n" % ("[%s]\n" % heading if heading else "", text))
    if left:
        print("%d more paragraph(s) cite something of this change, less directly. --max shows more." % left)
    if not kept and not left:
        print("no paragraph cites what this change touches", file=sys.stderr)
    return 0 if kept or left else 1


# --------------------------------------------------------------------------
# search
# --------------------------------------------------------------------------

W_TITLE, W_DESC, W_TAG, W_BODY_CAP = 10, 6, 6, 5


def cmd_search(args):
    terms = [t.lower() for t in args.terms if t.strip()]
    if not terms:
        warn("no search terms given")
        return 2
    results = []
    for c in load_concepts():
        title = c.title.lower()
        desc = c.description.lower()
        tags = " ".join(c.tags).lower() + " " + c.slug.lower()
        body = c.body.lower()
        score = 0
        matched = []
        for t in terms:
            hit = False
            if t in title:
                score += W_TITLE
                hit = True
            if t in desc:
                score += W_DESC
                hit = True
            if t in tags:
                score += W_TAG
                hit = True
            n = body.count(t)
            if n:
                score += min(n, W_BODY_CAP)
                hit = True
            if hit:
                matched.append(t)
        if matched:
            results.append((len(matched), score, c, matched))
    results.sort(key=lambda r: (-r[0], -r[1], r[2].rel))
    if args.limit:
        results = results[:args.limit]

    if args.json:
        print(json.dumps([{
            "concept": c.rel,
            "title": c.title,
            "description": c.description,
            "score": score,
            "matched": matched,
        } for _, score, c, matched in results], indent=2, ensure_ascii=False))
    else:
        for _, score, c, _m in results:
            print("%s — %s" % (c.rel, c.description))
        if not results:
            print("no match", file=sys.stderr)
    return 0 if results else 1


# --------------------------------------------------------------------------
# show
# --------------------------------------------------------------------------

def resolve_concept(arg, concepts):
    """Return the list of concepts matching a slug / bundle path / repo path."""
    s = arg.strip().replace(os.sep, "/")
    if os.path.isabs(s):
        norm = normalize_repo_path(s)
        if norm:
            s = norm
    if s.startswith("./"):
        s = s[2:]
    if s.startswith(BUNDLE_DIRNAME + "/"):
        s = s[len(BUNDLE_DIRNAME) + 1:]
    if s.endswith(".md"):
        s = s[:-3]
    s_low = s.lower()
    if "/" in s:
        return [c for c in concepts
                if c.bundle_rel[:-3].lower() == s_low]
    exact = [c for c in concepts if c.slug.lower() == s_low]
    if exact:
        return exact
    return [c for c in concepts
            if c.slug.lower().startswith(s_low) or s_low in c.title.lower()]


def cmd_show(args):
    concepts = load_concepts()
    found = resolve_concept(args.concept, concepts)
    if not found:
        print("kb: no concept matches %r" % args.concept, file=sys.stderr)
        return 1
    if len(found) > 1:
        print("kb: ambiguous %r — candidates:" % args.concept, file=sys.stderr)
        for c in found:
            print("  %s — %s" % (c.rel, c.title))
        return 1
    sys.stdout.write(found[0].raw)
    if not found[0].raw.endswith("\n"):
        sys.stdout.write("\n")
    return 0


# --------------------------------------------------------------------------
# drift
# --------------------------------------------------------------------------

def _utc_day(dt):
    """The UTC calendar day a timestamp falls on."""
    return dt.astimezone(_dt.timezone.utc).date()


def is_stale(commit_dt, concept_dt):
    """Day-granularity staleness: stale only on a LATER UTC calendar day.

    Concepts carry a midnight timestamp, so a strict ``commit > concept``
    comparison flags every concept whose code was touched later the SAME day it
    was written — the bundle would ship already showing stale entries. A drift
    list that is non-empty from birth trains readers to skim past it, which
    destroys the signal. Same-day churn is not drift; a later day is.
    """
    return _utc_day(commit_dt) > _utc_day(concept_dt)


def compute_drift(concepts=None):
    """Return ``(rows, skipped, measured, total, partial)``.

    ``rows``     stale concepts, newest-drift first (``None`` when git is unusable)
    ``skipped``  human-readable reason strings for every UNMEASURED concept
    ``measured`` concepts actually compared against git history
    ``total``    concepts considered
    ``partial``  concepts measured from only SOME of their code_paths

    ``measured`` exists so a caller can distinguish "0 stale of 80 measured" from
    "0 stale because nothing was measurable". The second is not a clean result.
    ``partial`` is the same honesty applied one level down: those concepts were
    judged on a subset of their paths, so a clean verdict is weaker than it looks.
    """
    concepts = concepts if concepts is not None else load_concepts()
    total = len(concepts)
    skipped = []
    partial = []
    if not git_available():
        return None, ["git unavailable or not a repository"], 0, total, []
    specs = []
    for c in concepts:
        specs.extend(c.code_paths)
    newest = newest_commit_per_spec(specs)

    rows = []
    measured = 0
    for c in concepts:
        paths = c.code_paths
        if not paths:
            skipped.append("%s: no code_paths" % c.rel)
            continue
        ts = parse_iso(c.timestamp)
        if ts is None:
            skipped.append("%s: unparseable timestamp %r" % (c.rel, c.timestamp))
            continue
        cand = []
        unresolved = []
        for p in paths:
            info = newest.get(p)
            if not info:
                unresolved.append(p)
                continue
            dt = parse_iso(info[0])
            if dt is None:
                unresolved.append(p)
                continue
            cand.append((dt, p, info[1]))
        if not cand:
            # Gitignored, untracked or never-committed paths. NOT clean — unknown.
            skipped.append("%s: no git history for any code_path (%s)"
                           % (c.rel, ", ".join(unresolved) or "none"))
            continue
        measured += 1
        if unresolved:
            partial.append("%s: judged on %d of %d code_paths (no git history: %s)"
                           % (c.rel, len(cand), len(paths),
                              ", ".join(unresolved)))
        cand.sort(key=lambda t: t[0], reverse=True)
        dt, path, subject = cand[0]
        if is_stale(dt, ts):
            rows.append({
                "concept": c.rel,
                "title": c.title,
                "days_stale": days_between(dt, ts),
                "newest_path": path,
                "newest_commit_iso": dt.isoformat(),
                "newest_commit_subject": subject,
                "concept_timestamp": ts.isoformat(),
            })
    rows.sort(key=lambda r: (-r["days_stale"], r["concept"]))
    return rows, skipped, measured, total, partial


def cmd_drift(args):
    rows, skipped, measured, total, partial = compute_drift()

    # git unusable: nothing was measured. Never report this as clean.
    if rows is None:
        if args.json:
            print(json.dumps({"stale": [], "skipped": skipped,
                              "measured": 0, "total": total, "partial": []},
                             indent=2, ensure_ascii=False))
        else:
            print("drift: NOT MEASURED — 0 of %d concepts could be checked (%s)."
                  % (total, "; ".join(skipped)))
            print("drift: this is NOT a clean result — no staleness was verified.")
        return 1 if args.fail_on_drift else 0

    if args.json:
        print(json.dumps({"stale": rows, "skipped": skipped,
                          "measured": measured, "total": total,
                          "partial": partial}, indent=2,
                         ensure_ascii=False))
    else:
        if measured == 0:
            print("drift: NOT MEASURED — 0 of %d concepts had resolvable git "
                  "history." % total)
            print("drift: this is NOT a clean result — no staleness was verified.")
        elif not rows:
            print("no drift: every measured concept is at least as new as its code")
        else:
            print("%d stale concept(s) — code moved after the concept was updated\n"
                  % len(rows))
            for r in rows:
                print("%5dd  %s" % (r["days_stale"], r["concept"]))
                print("        %s @ %s" % (r["newest_path"],
                                           r["newest_commit_iso"]))
                print("        %s" % r["newest_commit_subject"])
        # ALWAYS on stdout, always printed: the denominator of the result above.
        print("\nmeasured %d of %d concept(s)." % (measured, total))
        if skipped:
            print("unmeasured %d concept(s) — no git history, staleness UNKNOWN:"
                  % len(skipped))
            for s in skipped:
                print("  %s" % s)
        if partial:
            print("partially measured %d concept(s) — judged on a SUBSET of "
                  "their code_paths:" % len(partial))
            for s in partial:
                print("  %s" % s)

    if measured == 0:
        return 1 if args.fail_on_drift else 0
    if rows and args.fail_on_drift:
        return 1
    return 0


# --------------------------------------------------------------------------
# reindex
# --------------------------------------------------------------------------

def bullet_line(concept, target=None):
    target = target or (concept.slug + ".md")
    desc = concept.description.strip()
    if desc:
        return "* [%s](%s) - %s" % (concept.title, target, desc)
    return "* [%s](%s)" % (concept.title, target)


def render_area_index(area_dir, concepts, existing_text):
    """Rewrite the bullet list of an area index, preserving headings/grouping."""
    by_file = {c.slug + ".md": c for c in concepts}
    out = []
    seen = set()
    last_bullet = -1
    for line in existing_text.splitlines():
        m = BULLET_RE.match(line)
        if m:
            key = m.group("target").strip().split("#", 1)[0]
            c = by_file.get(key)
            if c is not None:                    # refresh from frontmatter
                if key in seen:
                    continue                     # listed twice -> keep the first
                out.append(bullet_line(c, key))
                seen.add(key)
                last_bullet = len(out) - 1
                continue
            if (key.endswith(".md") and "/" not in key
                    and not key.startswith(("http", "."))):
                continue                         # concept gone -> drop the link
            out.append(line)                     # some other link bullet: keep
            last_bullet = len(out) - 1
            continue
        out.append(line)

    missing = [by_file[k] for k in sorted(by_file) if k not in seen]
    if missing:
        add = [bullet_line(c) for c in missing]
        if last_bullet >= 0:
            out[last_bullet + 1:last_bullet + 1] = add
        else:
            if out and out[-1].strip():
                out.append("")
            out.extend(add)
    text = "\n".join(out)
    if not text.endswith("\n"):
        text += "\n"
    return text


def render_routing(concepts):
    """Build knowledge/ROUTING.md — code path -> concepts, sorted by path."""
    table = {}
    for c in concepts:
        for spec in c.code_paths:
            table.setdefault(spec, []).append(c)
    stamps = [parse_iso(c.timestamp) for c in concepts]
    stamps = [s for s in stamps if s]
    stamp = max(stamps).isoformat() if stamps else \
        _dt.datetime.now(_dt.timezone.utc).replace(microsecond=0).isoformat()

    head = [
        "---",
        "type: Reference",
        "title: Code Path Routing Table",
        "description: Generated map from repository code paths to the knowledge "
        "concepts that document them — the routing table behind `kb.py route`.",
        "tags:",
        "- generated",
        "- routing",
        "timestamp: '%s'" % stamp,
        "---",
        "",
        "# Code path → concepts",
        "",
        "Generated by `python3 scripts/knowledge/kb.py reindex`. **Do not edit by hand.**",
        "Paths ending in `/` are directory prefixes: any file beneath them routes to the",
        "listed concepts.",
        "",
        "| Code path | Concepts |",
        "|---|---|",
    ]
    for spec in sorted(table):
        links = ", ".join(
            "[%s](/%s)" % (c.title.replace("|", "\\|"), c.bundle_rel)
            for c in sorted(table[spec], key=lambda x: x.bundle_rel))
        head.append("| `%s` | %s |" % (spec, links))
    head.append("")
    # No "N code paths · M concepts" footer: that one line would conflict on every
    # pair of pull requests merged at the same time.
    return "\n".join(head)


def cmd_reindex(args):
    concepts = load_concepts()
    by_area = {}
    for c in concepts:
        by_area.setdefault(c.area, []).append(c)

    changes = []
    for area in sorted(by_area):
        if not area:
            continue
        index_path = os.path.join(BUNDLE, area, "index.md")
        if os.path.exists(index_path):
            try:
                with open(index_path, "r", encoding="utf-8") as fh:
                    existing = fh.read()
            except OSError as exc:
                warn("cannot read %s (%s)" % (index_path, exc))
                continue
        else:
            existing = "# %s\n" % area.replace("-", " ").title()
        new = render_area_index(area, by_area[area], existing)
        if new != existing:
            changes.append((index_path, existing, new))

    routing_path = os.path.join(BUNDLE, ROUTING_NAME)
    try:
        with open(routing_path, "r", encoding="utf-8") as fh:
            routing_existing = fh.read()
    except OSError:
        routing_existing = ""
    routing_new = render_routing(concepts)
    if routing_new != routing_existing:
        changes.append((routing_path, routing_existing, routing_new))

    if not changes:
        print("reindex: up to date (%d concepts, %d areas)"
              % (len(concepts), len([a for a in by_area if a])))
        return 0

    for path, old, new in changes:
        rel = os.path.relpath(path, REPO_ROOT)
        if args.check:
            print("would update %s" % rel)
            for note in _diff_summary(old, new):
                print("    %s" % note)
        else:
            try:
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write(new)
            except OSError as exc:
                warn("cannot write %s (%s)" % (path, exc))
                return 2
            print("updated %s" % rel)
    return 1 if args.check else 0


def _diff_summary(old, new, limit=12):
    import difflib
    notes = []
    for line in difflib.unified_diff(old.splitlines(), new.splitlines(),
                                     lineterm="", n=0):
        if line.startswith(("---", "+++", "@@")):
            continue
        if line[1:].strip():
            notes.append(line[0] + " " + line[1:].strip())
    if len(notes) > limit:
        extra = len(notes) - limit
        notes = notes[:limit] + ["... and %d more line(s)" % extra]
    return notes


# --------------------------------------------------------------------------
# validate
# --------------------------------------------------------------------------

def gitignored_code_paths(paths, repo_root=None):
    """The subset of ``paths`` that git ignores in ``repo_root``.

    A code_paths entry must name something a clean checkout has. Existence on
    disk is not enough: a gitignored file (a local secret, a build output)
    exists in the author's checkout and nowhere else. Returns an empty set when
    git is unavailable, so the on-disk check still stands on its own.
    """
    root = repo_root or REPO_ROOT
    uniq = sorted({p for p in paths if p})
    if not uniq:
        return set()
    try:
        proc = subprocess.run(
            ["git", "-C", root, "check-ignore", "--stdin"],
            input="\n".join(p.rstrip("/") for p in uniq) + "\n",
            capture_output=True, text=True, timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return set()
    if proc.returncode not in (0, 1):  # 1 = nothing ignored
        return set()
    hit = {line.strip() for line in proc.stdout.splitlines() if line.strip()}
    return {p for p in uniq if p.rstrip("/") in hit}


FENCE_RE = re.compile(r"^(```|~~~).*?^\1", re.M | re.S)
CODE_RE = re.compile(r"`[^`\n]*`")


def structure_findings():
    """Reserved files, log entries and links -> (errors, warnings)."""
    errors, warnings = [], []
    if not os.path.isfile(os.path.join(BUNDLE, "index.md")):
        errors.append("knowledge/index.md is missing")
    for path in sorted(_bundle_md_files()):
        rel = os.path.relpath(path, REPO_ROOT).replace(os.sep, "/")
        here = os.path.dirname(path)
        name = os.path.basename(path)
        try:
            with open(path, "r", encoding="utf-8") as fh:
                text = fh.read()
        except (OSError, UnicodeDecodeError) as exc:
            errors.append("%s: unreadable (%s)" % (rel, exc))
            continue
        in_log = os.path.basename(here) == LOG_DIRNAME
        if in_log and name.lower() != "readme.md":
            if not LOG_HEADER_RE.match(text):
                errors.append("%s: first line must be '## YYYY-MM-DD — title'"
                              % rel)
        elif name.lower() in RESERVED:
            fields, _ = parse_frontmatter(text)
            allowed = {"okf_version"} if here == BUNDLE else set()
            if set(fields) - allowed:
                errors.append("%s: an index or a log carries no frontmatter"
                              % rel)
        elif not in_log and not parse_frontmatter(text)[0]:
            errors.append("%s: no frontmatter" % rel)
        prose = CODE_RE.sub("", FENCE_RE.sub("", text))
        for _label, target in LINK_RE.findall(prose):
            t = target.strip().split("#", 1)[0].split("?", 1)[0]
            if not t or re.match(r"^[a-z][a-z0-9+.-]*:", t, re.I):
                continue
            base = BUNDLE if t.startswith("/") else here
            if not os.path.exists(os.path.join(base, t.lstrip("/"))):
                errors.append("%s: broken link: %s" % (rel, target))
    for area in sorted(os.listdir(BUNDLE)):
        d = os.path.join(BUNDLE, area)
        if (os.path.isdir(d) and not area.startswith(".")
                and area != LOG_DIRNAME
                and not os.path.isfile(os.path.join(d, "index.md"))):
            errors.append("knowledge/%s/: no index.md (run reindex)" % area)
    return errors, warnings


def cmd_validate(args):
    errors, warnings = structure_findings()
    concepts = load_concepts()
    ignored = gitignored_code_paths(
        [p for c in concepts for p in c.code_paths])
    for c in concepts:
        for field in ("type", "title", "description", "timestamp"):
            if not c._str(field).strip():
                errors.append("%s: missing `%s`" % (c.rel, field))
        if c._str("timestamp").strip() and parse_iso(c.timestamp) is None:
            errors.append("%s: timestamp is not ISO 8601: %r"
                          % (c.rel, c.timestamp))
        paths = c.code_paths
        for p in paths:
            target = os.path.join(REPO_ROOT, p)
            if p.endswith("/"):
                ok = os.path.isdir(target)
            else:
                ok = os.path.exists(target)
            if not ok:
                errors.append("%s: code_paths entry does not resolve: %s"
                              % (c.rel, p))
            elif p in ignored:
                # Exists here only as a local untracked file: every clean
                # checkout (CI, a worktree) fails to resolve it.
                errors.append("%s: code_paths entry is gitignored (resolves "
                              "only in checkouts that hold a local copy): %s"
                              % (c.rel, p))
        if not paths and c.area not in ("decisions", "incidents"):
            warnings.append("%s: no code_paths (area %r)" % (c.rel, c.area or "-"))

    print("bundle checks: %s" % BUNDLE)
    print("  concepts: %d" % len(concepts))
    print("  errors:   %d" % len(errors))
    print("  warnings: %d" % len(warnings))
    for e in errors:
        print("  ERROR   %s" % e)
    for w in warnings:
        print("  warning %s" % w)

    if errors:
        return 1
    if warnings and args.strict:
        return 1
    return 0


# Scan the raw Markdown before parsing, including log entries and generated indexes.
PRIVACY_RULES = (
    # git@host:owner/repo is a clone address, not a person.
    ("email address", re.compile(r"(?<![\w.+%-])(?!git@[\w.-]+[:/][\w~])[\w.+%-]+@[\w.-]+\.[^\W\d_]{2,}")),
    # Absolute paths only: src/home/index.ts and /users/{id} are code. Windows paths may be escaped, as in JSON.
    ("home directory", re.compile(r"(?<![\w.~-])/(?:home|Users)/[^/\\\s]+|(?i:\b[A-Z]:[\\/]{1,2}Users[\\/]{1,2}[^/\\\s]+)")),
)


def cmd_privacy(args):
    """Report locations and categories without copying matches into logs."""
    def incomplete(_error):
        raise KBError("privacy scan incomplete: cannot read the bundle or terms file")

    terms = set()
    findings = 0

    def check(text, terms):
        for label, pattern in PRIVACY_RULES:
            if pattern.search(text):
                yield label
        if terms:
            folded = text.casefold()
            if any(term in folded for term in terms):
                yield "private term"

    try:
        if args.terms:
            with open(args.terms, encoding="utf-8-sig") as fh:
                terms = {line.strip().casefold() for line in fh if line.strip()}
        if os.path.islink(BUNDLE):
            raise KBError("privacy scan incomplete: linked bundle")
        for root, dirs, names in os.walk(BUNDLE, onerror=incomplete):
            if any(os.path.islink(os.path.join(root, d)) for d in dirs):
                raise KBError("privacy scan incomplete: linked directory")
            for name in sorted(names):
                if not name.lower().endswith(".md"):
                    continue
                path = os.path.join(root, name)
                if os.path.islink(path) or not os.path.isfile(path):
                    raise KBError("privacy scan incomplete: linked or nonregular Markdown file")
                rel = os.path.relpath(path, BUNDLE)
                if list(check(rel, terms)):
                    findings += 1
                    rel = "[redacted path]"
                    warn("possible personal data in a Markdown path")
                with open(path, encoding="utf-8") as fh:
                    text = fh.read()
                folded = text.casefold()
                present = {term for term in terms if term in folded}   # a long list is read once per file, not per line
                for number, line in enumerate(text.split("\n"), 1):
                    for label in check(line, present):
                        findings += 1
                        warn("%s:%d: possible %s" % (rel, number, label))
    except (OSError, UnicodeError) as exc:
        incomplete(exc)
    print("privacy: %d possible matches. Review personal details manually." % findings)
    return int(bool(findings))


# --------------------------------------------------------------------------
# stats
# --------------------------------------------------------------------------

def _bundle_md_files():
    """Every hand-written markdown file in the bundle.

    ``ROUTING.md`` is excluded: it is generated and links to *every* concept, so
    counting it would make the orphan metric meaningless.
    """
    for dirpath, dirnames, filenames in os.walk(BUNDLE):
        dirnames[:] = [d for d in dirnames if not d.startswith(".")]
        for name in filenames:
            if name.lower().endswith(".md") and name not in GENERATED:
                yield os.path.join(dirpath, name)


def inbound_link_counts(concepts):
    """Count how many *other* bundle documents link to each concept."""
    by_rel = {c.bundle_rel: c for c in concepts}
    counts = {c.bundle_rel: 0 for c in concepts}
    for path in _bundle_md_files():
        try:
            with open(path, "r", encoding="utf-8") as fh:
                text = fh.read()
        except (OSError, UnicodeDecodeError):
            continue
        here = os.path.relpath(path, BUNDLE).replace(os.sep, "/")
        base = os.path.dirname(here)
        for _label, target in LINK_RE.findall(text):
            t = target.strip().split("#", 1)[0].split("?", 1)[0]
            if not t or t.startswith(("http://", "https://", "mailto:")):
                continue
            if t.startswith("/"):
                key = t.lstrip("/")
            else:
                key = os.path.normpath(os.path.join(base, t)).replace(os.sep, "/")
            if key == here:
                continue
            if key in by_rel:
                counts[key] += 1
    return counts


def cmd_stats(args):
    concepts = load_concepts()
    areas = {}
    for c in concepts:
        areas.setdefault(c.area or "(root)", []).append(c)
    with_paths = [c for c in concepts if c.code_paths]
    coverage = (100.0 * len(with_paths) / len(concepts)) if concepts else 0.0
    total_specs = sum(len(c.code_paths) for c in concepts)

    rows, skipped, measured, total, partial = compute_drift(concepts)
    stale_count = None if rows is None else len(rows)

    counts = inbound_link_counts(concepts)
    orphans = sorted(k for k, v in counts.items() if v == 0)
    top = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))[:10]

    data = {
        "concepts": len(concepts),
        "areas": {a: len(v) for a, v in sorted(areas.items())},
        "code_paths_coverage_pct": round(coverage, 1),
        "concepts_with_code_paths": len(with_paths),
        "code_path_entries": total_specs,
        "unique_code_paths": len({p for c in concepts for p in c.code_paths}),
        "stale_concepts": stale_count,
        "drift_measured": measured,
        "drift_total": total,
        "drift_unmeasured": len(skipped),
        "orphan_concepts": orphans,
        "top_referenced": [{"concept": k, "inbound_links": v} for k, v in top],
    }
    if args.json:
        print(json.dumps(data, indent=2, ensure_ascii=False))
        return 0

    print("knowledge bundle — %s" % BUNDLE)
    print("  concepts: %d across %d areas" % (len(concepts), len(areas)))
    print("")
    for a, v in sorted(areas.items()):
        print("    %-18s %3d" % (a, len(v)))
    print("")
    print("  code_paths coverage: %.1f%% (%d/%d concepts, %d entries, %d unique)"
          % (coverage, len(with_paths), len(concepts), total_specs,
             data["unique_code_paths"]))
    if stale_count is None:
        print("  stale concepts:      NOT MEASURED (%s)" % "; ".join(skipped))
    else:
        print("  stale concepts:      %d (of %d measured; %d unmeasured of %d)"
              % (stale_count, measured, len(skipped), total))
    print("  orphan concepts:     %d (nothing in the bundle links to them)"
          % len(orphans))
    for o in orphans:
        print("      %s" % o)
    print("")
    print("  most-referenced:")
    for k, v in top:
        print("    %3d  %s" % (v, k))
    return 0


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------

def build_parser():
    p = argparse.ArgumentParser(
        prog="kb.py",
        description="Query the knowledge bundle (knowledge/).",
        epilog="Exit codes: 0 ok/found · 1 findings or not-found · 2 usage error.")
    sub = p.add_subparsers(dest="command")

    r = sub.add_parser("route", help="concepts documenting given code paths",
                       description="Print the concepts whose code_paths match "
                                   "the given files. Exact matches rank first, "
                                   "then directory prefixes shortest-first.")
    r.add_argument("paths", nargs="+", help="repo-relative or absolute paths")
    r.add_argument("--json", action="store_true", help="machine-readable output")
    r.add_argument("--limit", type=int, default=0, help="max concepts to print")
    r.set_defaults(func=cmd_route)

    t = sub.add_parser("touched", help="paragraphs that cite something a change touches",
                       description="Print the paragraphs of the bundle that cite a name or a file "
                                   "of a change: read them, and correct those it makes false.")
    t.add_argument("change", help="what your change starts from, e.g. origin/main; or a range a..b, with --at")
    t.add_argument("--at", metavar="COMMIT", help="read the pages as they are in this commit")
    t.add_argument("--max", type=int, default=16000, help="characters to print at most (default 16000)")
    t.add_argument("--json", action="store_true")
    t.set_defaults(func=cmd_touched)

    s = sub.add_parser("search", help="keyword search over the bundle",
                       description="Case-insensitive search over title, "
                                   "description, tags and body.")
    s.add_argument("terms", nargs="+")
    s.add_argument("--json", action="store_true")
    s.add_argument("--limit", type=int, default=0)
    s.set_defaults(func=cmd_search)

    sh = sub.add_parser("show", help="print one concept in full",
                        description="Accepts a slug (chat), a bundle path "
                                    "(api/chat.md) or a repo path "
                                    "(knowledge/api/chat.md).")
    sh.add_argument("concept")
    sh.set_defaults(func=cmd_show)

    d = sub.add_parser(
        "drift", help="concepts older than the code they describe",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        description="""\
Compare each concept's frontmatter timestamp against the newest commit touching
its code_paths.

STALENESS IS COMPARED AT DAY GRANULARITY (UTC). A concept is stale only when the
newest relevant commit falls on a LATER CALENDAR DAY than the concept timestamp.
This is deliberate, not a rounding bug: concepts carry a midnight timestamp, so a
strict instant comparison would flag every concept whose code was touched later
the same day it was written -- the bundle would ship already showing stale
entries, and a drift list that is non-empty from birth gets skimmed past.
`days_stale` is still reported.

THE MAINLINE DATE IS max(plain, --first-parent). Default history simplification
reports a commit's original date rather than when it landed on the mainline;
where history is mostly merge commits that under-reports staleness by hours.

UNMEASURED IS NOT CLEAN. Concepts whose code_paths have no git history (untracked
or gitignored) are reported as unmeasured, and the measured/total counts are
always printed. If nothing could be measured, that is reported as NOT MEASURED
and --fail-on-drift exits non-zero.""")
    d.add_argument("--json", action="store_true",
                   help="emit {stale, skipped, measured, total}")
    d.add_argument("--fail-on-drift", action="store_true",
                   help="exit 1 when any concept is stale, or when nothing "
                        "could be measured")
    d.set_defaults(func=cmd_drift)

    ri = sub.add_parser("reindex", help="regenerate area indexes + ROUTING.md",
                        description="Rewrite each area index.md link list from "
                                    "frontmatter (headings and grouping are "
                                    "preserved) and regenerate knowledge/ROUTING.md.")
    ri.add_argument("--check", action="store_true",
                    help="report what would change, write nothing, exit 1 if stale")
    ri.set_defaults(func=cmd_reindex)

    v = sub.add_parser("validate", help="well-formedness, paths and links",
                       description="Check required frontmatter, ISO timestamps, "
                                   "log entries, and that every code_paths "
                                   "entry and link resolves.")
    v.add_argument("--strict", action="store_true",
                   help="treat warnings as findings")
    v.set_defaults(func=cmd_validate)

    privacy = sub.add_parser("privacy", help="check Markdown for emails and home paths")
    privacy.add_argument("--terms", metavar="FILE",
                         help="also match private terms from a local file, one per line")
    privacy.set_defaults(func=cmd_privacy)

    st = sub.add_parser("stats", help="coverage, staleness, link topology")
    st.add_argument("--json", action="store_true")
    st.set_defaults(func=cmd_stats)
    return p


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    parser = build_parser()
    args = parser.parse_args(argv)
    if not getattr(args, "func", None):
        parser.print_help()
        return 2
    try:
        return args.func(args)
    except KBError as exc:
        warn(str(exc))
        return 2
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except OSError:
            pass
        return 0
    except KeyboardInterrupt:
        warn("interrupted")
        return 130
    except Exception as exc:                      # never crash with a traceback
        warn("%s: %s" % (type(exc).__name__, exc))
        return 2


if __name__ == "__main__":
    sys.exit(main())
