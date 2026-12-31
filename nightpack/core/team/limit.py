#!/usr/bin/env python3
"""limit.py <default seconds> <output file>... — did the usage limit of the plan stop this run, and until when?

Prints the time it resets, in seconds since 1970: what the message says, or now plus the default. Call it only for a run that
failed: a report may well talk about limits. Exit: 0 = yes · 1 = no
"""
import datetime
import re
import sys
import time
try:
    import zoneinfo
except ImportError:   # Python 3.8: a time in a named zone cannot be read, so the default is waited
    zoneinfo = None

# "You've hit your 5-hour limit · resets 6:30pm (Europe/Paris)", "... weekly limit · resets Dec 7, 4am (Europe/Paris)", older ones, and codex:
# "You've hit your usage limit. ... or try again at Dec 3rd, 2026 12:00 AM."
# At the very start of its line (in a diff every line begins with a sign or a space), and among the last ones: the output of a reviewer also holds what it read, which may be about limits.
LIMIT = re.compile(r"(?:(?:api )?error:?\s*)?(?:(?:you.?ve|you have) hit your (?:[\w-]+ ){0,3}limit\b|(?:claude )?(?:ai )?usage limit (?:reached|hit|exceeded)|(?:api )?rate limit (?:exceeded|reached)|quota exceeded)", re.I)
STAMP = re.compile(r"limit reached\|(\d{10})\b")
RESET = re.compile(r"\b(?:resets?(?: at)?|try again at) (?:([A-Z][a-z]{2}) (\d{1,2})(?:st|nd|rd|th)?(?:, (?:\d{4} )?| at ))?(\d{1,2})(?::(\d{2}))? ?([ap]m)\b(?: \(([\w/+-]+)\))?", re.I)
MONTHS = "jan feb mar apr may jun jul aug sep oct nov dec".split()


def until(line, now, default):
    """What this line says, a minute later to be sure. Never further than a week, which is the longest limit there is."""
    found = STAMP.search(line)
    said = int(found.group(1)) if found else None
    found = RESET.search(line)
    if said is None and found:
        month, day, hour, minute, half, zone = found.groups()
        try:
            if zone and not zoneinfo:
                raise ValueError(zone)
            here = datetime.datetime.fromtimestamp(now, zoneinfo.ZoneInfo(zone) if zone else None)
            at = here.replace(hour=int(hour) % 12 + (12 if half.lower() == "pm" else 0), minute=int(minute or 0), second=0, microsecond=0)
            if month:
                at = at.replace(month=MONTHS.index(month.lower()) + 1, day=int(day))
                at = at if at.timestamp() > now - 86400 else at.replace(year=at.year + 1)
            elif at.timestamp() <= now - 600:   # it was due minutes ago: now. Hours ago: tomorrow
                at += datetime.timedelta(days=1)
            said = int(at.timestamp())
        except (ValueError, KeyError, OSError):
            said = None
    if said is None or said > now + 8 * 86400:
        return int(now + default)
    return int(max(said, now) + 60)


def find(lines):
    """The line that says so, or None."""
    return ([line for line in lines[-40:] if LIMIT.match(line)] or [None])[-1]


def main(args):
    now, last = time.time(), None
    for path in args[1:]:
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                last = find(fh.readlines()) or last
        except OSError:
            pass
    if last is None:
        return 1
    print(until(last, now, int(args[0])))
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1:]))
