#!/usr/bin/env python3
"""insights-digest.py: the two files a review of how the user works with AI reads, from the stats app's db and the
Claude Code transcripts.

  insights-digest.py --db PATH --since TIME --out DIR [--until TIME] [--projects DIR]

It writes DIR/digest.md (branches, costs, confirmed findings, the main sessions) and DIR/user-messages.md (the
messages the user typed, also while Claude was working) and prints both paths. Times are UTC, YYYY-MM-DDTHH:MM:SSZ. The period includes --since
and excludes --until (default: now). --projects defaults to `projects` in $CLAUDE_CONFIG_DIR, else in ~/.claude.
The output holds private text: both files get mode 0600, and a DIR inside a git work tree is refused.

The db is opened read-only. Each section reads only the columns listed here and stands alone, so that a table or
column the stats app no longer has costs that section, not the digest:

  last ingest:        meta(key, value)
  branches:           jobs(job_id, repo, branch, queued, ended, outcome, fail_reason), merged_lines(job_id, lines),
                      reviews(repo, branch, cost_usd, finished)
  review cost:        reviews(kind, run_by, cost_usd, finished)
  session cost:       usage_daily(session_id, model, day, msgs, cost_usd_est), sessions(session_id, role_eff)
  confirmed findings: findings(review_id, path, ruling), reviews(id, repo, finished)

Exit codes: 0 written, 1 the db or the transcripts can't be read, 2 bad arguments or a refused folder. An error is
one `insights-digest: <reason>` line on stderr. Only the standard library is used, and nothing here touches the
network.
"""
import argparse
import json
import os
import re
import sqlite3
import sys
import tempfile
import uuid
from collections import Counter
from datetime import datetime, timezone
from urllib.parse import quote

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
from tasks import work_tree_of  # noqa: E402

TIME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
# An opening tag, other than the one around a pasted block: how older records mark what Claude Code wrote itself.
TAG = re.compile(r"<(?!pasted_content[\s>])[A-Za-z]")
MESSAGE_CUT = 600
FIRST_CUT = 160
BUSY_SECONDS = 30
NAMES = ("digest.md", "user-messages.md")


class Die(Exception):
    def __init__(self, reason, code=1):
        super().__init__(reason)
        self.code = code


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Die(message, 2)


def time_arg(text):
    if TIME.fullmatch(text):
        try:
            return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        except ValueError:
            pass
    raise argparse.ArgumentTypeError("not a UTC time as YYYY-MM-DDTHH:MM:SSZ: %s" % text)


def when(value):
    """A stored time, with or without milliseconds, as a datetime; None when it isn't one."""
    try:
        t = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except (AttributeError, ValueError):
        return None
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


def stamp(t):
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def one_line(value, cut=None):
    text = "-" if value is None else " ".join(str(value).splitlines())
    if cut and len(text) > cut:
        text = text[:cut] + "…"
    return text


def row(*cells):
    return " | ".join(one_line(c) for c in cells)


def money(values):
    """The sum of the known costs; "-" when none is known, so that no price doesn't read as zero."""
    known = [v for v in values if v is not None]
    return "%.2f" % sum(known) if known else "-"


# --- the db sections: each returns its lines ---

def last_ingest(db, since, until):
    found = db.execute("select value from meta where key='last_ingest'").fetchone()
    return ["last ingest: %s" % one_line(found[0] if found else "never")]


def branches(db, since, until):
    jobs = []
    for job_id, repo, branch, queued, ended, outcome, reason in db.execute(
            "select job_id, repo, branch, queued, ended, outcome, fail_reason from jobs"):
        t = when(ended or queued)
        if t and since <= t < until:
            jobs.append((t, job_id, repo, branch, outcome, reason))
    if not jobs:
        return []
    lines = dict(db.execute("select job_id, lines from merged_lines"))
    costs = {}
    for repo, branch, cost, finished in db.execute("select repo, branch, cost_usd, finished from reviews"):
        t = when(finished)
        if t and since <= t < until:
            costs.setdefault((repo, branch), []).append(cost)
    groups = {}
    for job in sorted(jobs, key=lambda j: j[:2]):
        groups.setdefault((job[2], job[3]), []).append(job)
    out = ["repo | branch | rounds | failed rounds and reasons | last outcome | changed lines | review USD"]
    for key, all_jobs in sorted(groups.items(), key=lambda g: (str(g[0][0]), str(g[0][1]))):
        ran = [j for j in all_jobs if j[4] != "replaced"]  # a replaced job never ran
        failed = Counter(one_line(j[5] or "no reason") for j in ran if j[4] in ("failed", "escalated"))
        reasons = "; ".join("%s (%d)" % r for r in failed.most_common())
        changed = [lines[j[1]] for j in ran if lines.get(j[1]) is not None]
        outcome = (ran or all_jobs)[-1][4] or "unfinished"
        out.append(row(key[0], key[1], len(ran), "%d: %s" % (sum(failed.values()), reasons) if failed else 0,
                       outcome, changed[-1] if changed else "-", money(costs.get(key, [0]))))
    return out


def review_cost(db, since, until):
    groups = {}
    for kind, run_by, cost, finished in db.execute("select kind, run_by, cost_usd, finished from reviews"):
        t = when(finished)
        if t and since <= t < until:
            groups.setdefault((one_line(kind), one_line(run_by)), []).append(cost)
    if not groups:
        return []
    order = sorted(groups.items(), key=lambda g: (-sum(c or 0 for c in g[1]), g[0]))
    return ["kind | run by | reviews | USD"] + [row(k[0], k[1], len(c), money(c)) for k, c in order]


def session_cost(db, since, until):
    first, last = since.strftime("%Y-%m-%d"), until.strftime("%Y-%m-%d")
    groups = {}
    for role, model, session, msgs, cost in db.execute(
            "select s.role_eff, u.model, u.session_id, u.msgs, u.cost_usd_est from usage_daily u "
            "left join sessions s on s.session_id = u.session_id where u.day >= ? and u.day <= ?", (first, last)):
        groups.setdefault((one_line(role), one_line(model)), []).append((session, msgs or 0, cost))
    if not groups:
        return []
    out = ["whole days, %s to %s" % (first, last),
           "role | model | sessions | messages | estimated USD | messages without a price"]
    for key, rows in sorted(groups.items(), key=lambda g: (-sum(r[2] or 0 for r in g[1]), g[0])):
        out.append(row(key[0], key[1], len({r[0] for r in rows}), sum(r[1] for r in rows),
                       money(r[2] for r in rows), sum(r[1] for r in rows if r[2] is None)))
    return out


def findings(db, since, until):
    counts = Counter()
    for repo, path, finished in db.execute(
            "select r.repo, f.path, r.finished from findings f join reviews r on r.id = f.review_id "
            "where f.ruling = 'confirmed'"):
        t = when(finished)
        if t and since <= t < until:
            counts[(one_line(repo), one_line(path or "(no file)"))] += 1
    if not counts:
        return []
    order = sorted(counts.items(), key=lambda c: (-c[1], c[0]))
    return ["repo | file | confirmed findings"] + [row(k[0], k[1], n) for k, n in order]


SECTIONS = (("Branches", branches), ("Review cost by kind and who ran it", review_cost),
            ("Estimated cost by session role and model", session_cost), ("Confirmed findings by file", findings))


def read_db(path, since, until):
    """(the lines of last ingest, [(title, lines)], the warnings)."""
    if not os.path.isfile(path):
        raise Die("no db %s" % path)
    warnings = []

    def section(name, read):
        try:
            return read(db, since, until), True
        except sqlite3.OperationalError as e:
            if not str(e).startswith(("no such table", "no such column")):
                raise
            warnings.append("%s not available: %s" % (name, e))
            return ["not available: %s" % e], False

    try:
        db = sqlite3.connect("file:%s?mode=ro" % quote(os.path.abspath(path)), uri=True, timeout=BUSY_SECONDS)
        try:
            ingest, ok = section("last ingest", last_ingest)
            if not ok:
                ingest = ["last ingest: " + ingest[0]]
            done = [(title, section(title, read)) for title, read in SECTIONS]
        finally:
            db.close()
    except (sqlite3.Error, TypeError, ValueError) as e:
        raise Die("cannot read db %s: %s" % (path, e))
    if not any(ok for _, (_, ok) in done):
        raise Die("cannot read db %s: %s" % (path, "; ".join(dict.fromkeys(w.split(": ", 1)[1] for w in warnings))))
    return ingest, [(title, lines) for title, (lines, _) in done], warnings


# --- the transcripts ---

def typed_text(record):
    """The text of a user record the user typed, else None."""
    if record.get("isMeta") or record.get("isSidechain") or record.get("isCompactSummary") or "toolUseResult" in record:
        return None
    message = record.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    if isinstance(content, list):
        blocks = [b for b in content if isinstance(b, dict)]
        if any(b.get("type") == "tool_result" for b in blocks):
            return None
        content = " ".join(str(b.get("text", "")) for b in blocks if b.get("type") == "text")
    if not isinstance(content, str) or not content.strip():
        return None
    origin = record.get("origin")
    if origin is not None:
        return content if isinstance(origin, dict) and origin.get("kind") == "human" else None
    start = content.lstrip()
    if TAG.match(start) or start.startswith("[Request interrupted"):
        return None
    return content


def read_session(path, since, until):
    """(headless, active in the period, [(time, text, accepted suggestion)]).

    A message typed while Claude was working is a queued_command attachment, not a user record. It is left out when
    a user record holds it too: one with its source_uuid as uuid, or with the same time and text."""
    headless = active = False
    messages, queued, ids = [], [], set()
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if '"user"' not in line and '"queued_command"' not in line:
                continue
            try:
                record = json.loads(line)
            except (ValueError, RecursionError):
                continue
            if not isinstance(record, dict):
                continue
            attachment = record.get("attachment") if record.get("type") == "attachment" else None
            if not isinstance(attachment, dict) or attachment.get("type") != "queued_command":
                attachment = None
                if record.get("type") != "user":
                    continue
            headless = headless or str(record.get("entrypoint") or "").startswith("sdk")
            t = when(record.get("timestamp"))
            if not t or not since <= t < until:
                continue
            active = True
            if attachment is not None:  # judged like a user record with its prompt and origin
                text = typed_text(dict(record, message={"content": attachment.get("prompt")},
                                       origin=attachment.get("origin") or {}))
                if text is not None:
                    queued.append((t, text, str(attachment.get("source_uuid") or "")))
                continue
            text = typed_text(record)
            if text is not None:
                messages.append((t, text, record.get("promptSource") == "suggestion_accepted"))
                if record.get("uuid"):
                    ids.add(str(record["uuid"]))
    in_user_records = {(t, text) for t, text, _ in messages}
    messages += [(t, text, False) for t, text, source in queued
                 if source not in ids and (t, text) not in in_user_records]
    return headless, active, messages


def read_transcripts(projects, since, until):
    """(sessions with typed messages [(path, size, messages)], headless left out, unreadable)."""
    if not os.path.isdir(projects):
        raise Die("no transcripts folder %s" % projects)
    try:
        folders = sorted(e.path for e in os.scandir(projects) if e.is_dir())
    except OSError as e:
        raise Die("cannot read transcripts folder %s: %s" % (projects, e.strerror))
    sessions, headless, unreadable = [], 0, 0
    for folder in folders:
        try:
            paths = sorted(e.path for e in os.scandir(folder) if e.name.endswith(".jsonl"))
        except OSError:
            unreadable += 1
            continue
        for path in paths:  # only */*.jsonl: subagents' files are one level further down
            try:
                info = os.stat(path)
                if info.st_mtime < since.timestamp():  # not written since: nothing of the period in it
                    continue
                sdk, active, messages = read_session(path, since, until)
            except OSError:
                unreadable += 1
                continue
            if sdk:
                headless += active
            elif messages:
                sessions.append((path, info.st_size, sorted(messages, key=lambda m: m[0])))
    sessions.sort(key=lambda s: (s[2][0][0], s[0]))
    return sessions, headless, unreadable


# --- the output ---

def render(since, until, ingest, db_sections, sessions, headless, unreadable):
    parts = [("Period", ["%s (included) to %s (excluded), UTC" % (stamp(since), stamp(until))] + ingest)]
    parts += db_sections
    main = ["path | first message | last message | typed messages | MB | first message text"] if sessions else []
    for path, size, messages in sessions:
        main.append(row(path, stamp(messages[0][0]), stamp(messages[-1][0]), len(messages), "%.1f" % (size / 1e6),
                        one_line(messages[0][1], FIRST_CUT)))
    left = []
    if headless:
        left.append("headless sessions left out: %d" % headless)
    if unreadable:
        left.append("transcripts that could not be read, skipped: %d" % unreadable)
    parts += [("Main sessions", main), ("What was left out", left)]
    digest = "# Insights digest\n" + "".join(
        "\n## %s\n%s\n" % (title, "\n".join(lines or ["none"])) for title, lines in parts)
    typed = []
    for path, _, messages in sessions:
        typed.append("## %s (%s)\n" % (one_line(path), stamp(messages[0][0])))
        for _, text, accepted in messages:
            typed.append("- %s%s\n" % ("(accepted suggestion) " if accepted else "", one_line(text, MESSAGE_CUT)))
        typed.append("\n")
    return digest, "".join(typed)


def write_files(out, texts):
    """Both files, mode 0600. Each is written next to its place and renamed into it, so a link there is not
    followed and an older file's mode is not kept."""
    temps = []
    try:
        if not os.path.isdir(out):
            os.makedirs(out, mode=0o700)
            os.chmod(out, 0o700)
        for text in texts:
            fd, temp = tempfile.mkstemp(dir=out, prefix=".insights-")
            temps.append(temp)
            with os.fdopen(fd, "w", encoding="utf-8", errors="replace") as f:
                os.fchmod(f.fileno(), 0o600)
                f.write(text)
        paths = [os.path.join(out, name) for name in NAMES]
        for temp, path in zip(temps, paths):
            os.replace(temp, path)
        return paths
    except OSError as e:
        raise Die("cannot write to %s: %s" % (out, e.strerror), 2)
    finally:
        for temp in temps:
            if os.path.exists(temp):
                os.unlink(temp)


def run(argv):
    parser = Parser(prog="insights-digest.py", description=__doc__.split("\n\n")[0], allow_abbrev=False)
    parser.add_argument("--db", required=True, help="the stats app's db")
    parser.add_argument("--since", required=True, type=time_arg)
    parser.add_argument("--until", type=time_arg, help="default: now")
    parser.add_argument("--out", required=True, help="the folder for the two files, outside any git work tree")
    parser.add_argument("--projects", help="the transcripts folder")
    args = parser.parse_args(argv)
    until = args.until or datetime.now(timezone.utc)
    if args.since >= until:
        raise Die("--since is not before --until", 2)
    if not args.out:
        raise Die("--out is empty", 2)
    out = os.path.abspath(args.out)
    # the folder itself: work_tree_of() follows a link in the last part, so it is given a name that can't be one
    tree = work_tree_of(os.path.join(out, uuid.uuid4().hex))
    if tree:
        raise Die("--out is inside the git work tree %s: the output holds private text" % tree, 2)
    if os.path.exists(out) and not os.path.isdir(out):
        raise Die("--out is not a folder: %s" % out, 2)
    projects = args.projects or os.path.join(
        os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude"), "projects")
    if not os.path.isdir(projects):
        raise Die("no transcripts folder %s" % projects)
    ingest, db_sections, warnings = read_db(args.db, args.since, until)
    texts = render(args.since, until, ingest, db_sections, *read_transcripts(projects, args.since, until))
    for path in write_files(out, texts):
        print(path)
    for warning in warnings:
        print("insights-digest: warning: %s" % warning, file=sys.stderr)


def main(argv=None):
    try:
        run(argv)
    except Die as e:
        print("insights-digest: %s" % one_line(e), file=sys.stderr)
        return e.code
    return 0


if __name__ == "__main__":
    sys.exit(main())
