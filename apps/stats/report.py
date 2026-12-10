#!/usr/bin/env python3
"""The stats db as static, local HTML pages: what the PR queue is doing and how effective it is.

  report.py [--db PATH] [--out PATH] [--kb-dir PATH] [--open [--windows-user NAME]]

--db defaults to stats.py's db ($CLAUDERAPTOR_STATS_DIR/stats.db, else
${XDG_STATE_HOME:-~/.local/state}/clauderaptor-stats/stats.db), --out to report.html next to it. PAGES lists the
pages: the first, Queue now, goes to --out; every other one to its file next to --out (Queue stats:
queue-stats.html, Tasks: tasks.html, Done: done.html, KB: kb.html; an --out of such a name is refused, exit 2). The Knowledge / KB page lists the articles
of kb.py's folder (--kb-dir, else $CLAUDERAPTOR_KB_DIR, else the main checkout's kb/) with a reading pane; with no
usable folder it shows one line, never an error. Each page is self-contained (inline CSS and SVG, the
logo and icon inlined as data: PNGs, no script, no fonts; the only links go to the pages and their sections), so
opening it makes no network requests. Every page has the same top bar (a breadcrumb "PR queue / <page>", and on the
right Last ingested, the Theme picker and Refresh) and, on the left, the same sidebar (248px: the logo and the name
"clauderaptor stats", then PAGES' categories, their pages with an icon, and each page's sections, each a
<details open>). Each section is a card and can be collapsed (a <details>, open at first). From a 1420px window (the
248px sidebar leaves 1172px) a page shows two columns; SVG charts never render larger than in the one-column page
(722px). Default (light or dark, by the system) and Iris (from skydeck; dark only) colour themes; the served page's
script keeps the theme (in a cookie, across raptor-stats runs) and remembers collapsed sections and folded sidebar
entries across Refresh.
The Tasks board (p_tasks) shows the in-progress top-level stories of the task store as cards under Now, tinted by
their theme's colour with a bar of their parts done, and the ideas as lines under Next, over an Overview section
with the theme legend and the repo filter (the served page's script filters its `main [data-repo]` elements).
The Done page (p_done) lists the done and dropped top-level stories of the task store, newest status change first,
each with its description, its parts and its files; the served page's script filters it by status and by repo (the
repo choice is kept in sessionStorage, like the collapsed sections), and acts on any `main [data-repo]` element.
Like the db the pages stay on this machine: report.py refuses (exit 2) to write them into a git work tree, and
writes each 0600, atomically.
The files have a Refresh button that stays hidden: serve.py serves a page with a script (served_page: a CSP
nonce, and the page links pointed at the server with its token) that shows it and asks serve.py, on 127.0.0.1
only, to ingest and rebuild all pages. raptor-stats goes through serve.py; report.py --open opens the plain
--out file, without Refresh.
--open then opens it in an Edge app window with its own profile (under WSL: msedge.exe through interop, the
Windows user's %LOCALAPPDATA%\\clauderaptor-stats\\stats-profile). The Windows user is the only one under
/mnt/c/Users with an Edge folder; with several, name yours (--windows-user or $CLAUDERAPTOR_WINDOWS_USER).
Outside WSL it prints the report's path instead. $STATS_EDGE overrides msedge.exe's path and
$STATS_WINDOWS_USERS_DIR /mnt/c/Users (for tests).
"Before and after" (s_milestones) shows the periods between the milestones (stats.py's milestones table, from
apps/stats/milestones.json) as columns: Start, then one per milestone with a time, sorted by time, each running to
the next milestone (or now); milestones with the same time share one column. Each column has six rows, each with
its n in small text: mutation findings per test review; mutants the tests missed, of those the test reviews
tried (over the test reviews that report counts, mut_tried not NULL; n is those reviews, and with none tried "no
mutants tried"); the share of the judge's rulings it confirms for test-review and for code-review findings
(findings.source); first-pass yield; and the mutation share of the test reviews' finding kinds (categorised
findings). Below MIN_N a cell shows a dash, with "not enough data (n=...)" as its tooltip. From the second column
on, a cell gets an arrow, green (better) or red (worse than the previous period), when it and the previous
column's cell are both numbers and differ as shown; the last row never gets one. First-pass yield counts each cycle
whose round-1 job has finished (merged, ready, failed or escalated; one still queued or running isn't counted) and
passes it when that job merged or ended ready, so a failed round 1 is not first-pass even when a later round
merges. The All repos table comes first, then a folded table per repo with a counted row in any period (a job's
repo is jobs.repo, a review's or ruling's reviews.repo, else its job's; All repos sums them, with the reviews and
rulings that have no repo). A branch counts by its cycle's start (its jobs since its last merge: the round-1 job's
started, else queued, else ended), and so do its reviews; a review without a job counts by its finished time. A
start at or after a milestone's time is in the period it opens. Under the tables: the definitions, and the list of
milestones, each with its note (milestones.note, from "note" in milestones.json) folded; a milestone not on main
yet has no column and is listed as such. A db without the milestones table shows "no data yet"; one whose
milestones table has no note column yet (schema 6, not ingested since) lists the milestones without notes.
The cost-and-tokens section reads stats.py's transcript views (v_tokens_by_role, v_cache_hit_rate,
v_subagent_share, v_cost_per_merged_branch) and says "no data yet" while a db doesn't have them.
The queue's numbers count only the queue's own reviews, reviews.run_by = 'queue' (all of them in a db without
run_by yet: schema 7, not ingested since): the headline's review runs and cost, Review value's findings by
severity, mutation kill rate and cost per review kind and level (and its costly-ready hint), the finding kinds of
the category hint, Before and after's test-review rows, the Timeline's review cost per day and per week, and By
repo's review cost. An agent's own reviews before it queued the branch (run_by agent) have their own table in
Review value, "Agents' reviews before queueing": per kind, how many, their cost, the share that said ready, the
mutants caught of those tried, and how many the queue reused (cached > 0: "already reviewed as ready"). Their cost
still counts toward their branch's in Cost and tokens (v_cost_per_merged_branch).
The Queue now page's section isn't from the db: at render time it reads the queue's own files in $PR_QUEUE_DIR
(default ${XDG_STATE_HOME:-~/.local/state}/pr-queue), so every Refresh shows the queue as it is. Per repo
(repos/<repo>/): the running jobs (running/*.job) with their step, from the job's last event in events.jsonl (or
$STATS_EVENTS_FILE) that names one (STEPS, REVIEW_STEPS), and how long ago that event was; the queued ones
(queue/*.job, in name order) and how long each has waited (the ns time at the start of the job's name); and
"needs attention": the last 5 FAILED lines of results.log, for branches whose last line there is FAILED and that
have no newer job (none queued or running, and none in done/ queued after the line's time). Done jobs aren't listed. Every
value from those files is escaped (branch names are untrusted); paths are shown as text, never as links.
"""
import argparse
import base64
import datetime
import html
import importlib.util
import json
import os
import re
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse

sys.dont_write_bytecode = True  # importing stats.py leaves no __pycache__ in the checkout
_spec = importlib.util.spec_from_file_location("clauderaptor_stats", os.path.join(os.path.dirname(
    os.path.realpath(__file__)), "stats.py"))
stats = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(stats)
_kb_spec = importlib.util.spec_from_file_location("clauderaptor_kb", os.path.join(os.path.dirname(
    os.path.realpath(__file__)), "kb.py"))
kb = importlib.util.module_from_spec(_kb_spec)
_kb_spec.loader.exec_module(kb)
_tasks_spec = importlib.util.spec_from_file_location("clauderaptor_tasks", os.path.join(os.path.dirname(
    os.path.realpath(__file__)), "tasks.py"))
tasks = importlib.util.module_from_spec(_tasks_spec)
_tasks_spec.loader.exec_module(tasks)

MIN_N = 5  # below this many, a share is "not enough data"
WEEKS_FOR_TRENDS = 4

EDGE = "/mnt/c/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"
EDGE_FOLDER = ("AppData", "Local", "Microsoft", "Edge")
# Edge names an app window's taskbar ID after the URL's host and path (not its port) and this folder's name, so
# the name differs from skydeck's edge-profile: with the same name both windows share one taskbar button.
PROFILE_FOLDER = ("AppData", "Local", "clauderaptor-stats", "stats-profile")
HERE = os.path.dirname(os.path.realpath(__file__))


def png_data(name):
    """A PNG next to this script as a data: URI, so the page stays self-contained."""
    with open(os.path.join(HERE, name), "rb") as f:
        return "data:image/png;base64," + base64.b64encode(f.read()).decode("ascii")


def die(msg, code=2):
    print("report: " + msg, file=sys.stderr)
    sys.exit(code)


def e(v):
    """Every string that goes into the page, escaped (db values are untrusted)."""
    return html.escape("" if v is None else str(v), quote=True)


# --- db -------------------------------------------------------------------------------------------------------

class Db:
    def __init__(self, path):
        self.c = sqlite3.connect(urllib.parse.urljoin("file:", urllib.parse.quote(os.path.abspath(path)))
                                 + "?mode=ro", uri=True)
        self.names = {r[0] for r in self.c.execute("SELECT name FROM sqlite_master WHERE type IN ('table', 'view')")}
        self.run_by = any(r[1] == "run_by" for r in self.c.execute("PRAGMA table_info(reviews)"))

    def has(self, name):
        return name in self.names

    def q(self, sql, args=()):
        """The rows, or none when a table or view isn't there (an older or empty db)."""
        try:
            return self.c.execute(sql, args).fetchall()
        except sqlite3.OperationalError as ex:
            if "no such" in str(ex):
                return []
            raise

    def one(self, sql, args=()):
        rows = self.q(sql, args)
        return rows[0] if rows else None


# --- formatting -----------------------------------------------------------------------------------------------

def money(v):
    if v is None:
        return "–"
    return "$%s" % format(v, ",.2f")


def compact(v):
    if v is None:
        return "–"
    if isinstance(v, float) and not v.is_integer():
        return format(v, ",.2f")
    v = int(v)
    for div, suf in ((1e9, "B"), (1e6, "M"), (1e3, "K")):
        # in full under 10,000; 999,950 is 1M, not 1000K
        if abs(v) >= max(div, 1e4) or (div > 1e3 and abs(v) >= div * 0.99995):
            return ("%.1f" % (v / div)).rstrip("0").rstrip(".") + suf
    return format(v, ",")


def share(num, den):
    """'38% (n=148)', or 'not enough data (n=3)' below MIN_N."""
    if not den or den < MIN_N:
        return "not enough data (n=%d)" % (den or 0)
    return "%.0f%% (n=%d)" % (100.0 * num / den, den)


def ratio(num, den):
    return None if not den or den < MIN_N else num / den


# --- charts (inline SVG; each mark's <title> is its hover tooltip) ----------------------------------------------

def bar_path(x, y, w, h, r=4, horizontal=True):
    """A bar with a 4px rounded data end, square at the baseline."""
    r = min(r, w if horizontal else h, (h if horizontal else w) / 2)
    if horizontal:
        return ("M%.1f %.1fH%.1fA%.1f %.1f 0 0 1 %.1f %.1fV%.1fA%.1f %.1f 0 0 1 %.1f %.1fH%.1fZ"
                % (x, y, x + w - r, r, r, x + w, y + r, y + h - r, r, r, x + w - r, y + h, x))
    return ("M%.1f %.1fV%.1fA%.1f %.1f 0 0 1 %.1f %.1fH%.1fA%.1f %.1f 0 0 1 %.1f %.1fV%.1fZ"
            % (x, y + h, y + r, r, r, x + r, y, x + w - r, r, r, x + w, y + r, y + h))


def hbars(rows, fmt=compact, label_w=180, aria="", W=640):
    """Ranked horizontal bars, one hue: rows of (label, value, tooltip)."""
    if not rows:
        return '<p class="empty">no data yet</p>'
    top = max(v for _, v, _ in rows) or 1
    bw, row_h = W - label_w - 120, 28
    out = ['<svg class="chart" viewBox="0 0 %d %d" role="img" aria-label="%s">' % (W, row_h * len(rows) + 4, e(aria))]
    for i, (label, v, tip) in enumerate(rows):
        y = i * row_h + 4
        w = max(bw * v / top, 0)
        out.append('<text class="lbl" x="%d" y="%d" text-anchor="end">%s</text>' % (label_w - 10, y + 13, e(label)))
        out.append('<g class="mark"><title>%s</title><rect class="hit" x="%d" y="%d" width="%d" height="%d"/>'
                   % (e(tip), label_w, y - 4, bw + 100, row_h))
        if w > 0:
            out.append('<path class="s1" d="%s"/>' % bar_path(label_w, y, w, 16))
        out.append('<text class="val" x="%.1f" y="%d">%s</text></g>' % (label_w + w + 6, y + 13, e(fmt(v))))
    out.append('<line class="axis" x1="%d" x2="%d" y1="0" y2="%d"/></svg>' % (label_w, label_w, row_h * len(rows) + 4))
    return "".join(out)


def nice_ticks(top, whole=False):
    """Clean axis ticks from 0 to at least top; whole numbers only for counts."""
    if top <= 0:
        return [0, 1]
    raw = max(top / 4, 1) if whole else top / 4
    mag = 10 ** len(str(int(raw))) / 10 if raw >= 1 else 1
    step = next(s * mag for s in (1, 2, 5, 10) if s * mag >= raw) if raw >= 1 else (0.25 if top <= 1 else 0.5)
    ticks, t = [], 0
    while t < top + step:
        ticks.append(t)
        t += step
    return ticks


def columns(rows, fmt=compact, aria="", whole=True, marks=None, keys=None):
    """Columns on one baseline with one y axis: rows of (x label, value, tooltip). marks: {key: tooltip}, a
    dashed line over each column whose key (keys[i], default its label) is one (e.g. a rule change that day)."""
    if not rows:
        return '<p class="empty">no data yet</p>'
    W, H, left, bottom, top_pad = 640, 200, 48, 28, 10
    ticks = nice_ticks(max(v for _, v, _ in rows), whole)
    ymax = ticks[-1] or 1
    plot_h = H - bottom - top_pad
    slot = (W - left - 8) / len(rows)
    bw = min(24, slot - 2)
    every = max(1, int(len(rows) / 10 + 0.999))
    out = ['<svg class="chart" viewBox="0 0 %d %d" role="img" aria-label="%s">' % (W, H, e(aria))]
    for t in ticks:
        y = top_pad + plot_h * (1 - t / ymax)
        out.append('<line class="grid" x1="%d" x2="%d" y1="%.1f" y2="%.1f"/>' % (left, W - 8, y, y))
        out.append('<text class="tick" x="%d" y="%.1f" text-anchor="end">%s</text>' % (left - 6, y + 4, e(fmt(t))))
    for i, (label, v, tip) in enumerate(rows):
        x = left + i * slot + (slot - bw) / 2
        h = plot_h * v / ymax
        out.append('<g class="mark"><title>%s</title><rect class="hit" x="%.1f" y="%d" width="%.1f" height="%d"/>'
                   % (e(tip), left + i * slot, top_pad, slot, plot_h))
        if h > 0:
            out.append('<path class="s1" d="%s"/>' % bar_path(x, top_pad + plot_h - h, bw, h, horizontal=False))
        out.append('</g>')
        key = keys[i] if keys else label
        if marks and key in marks:
            cx = x + bw / 2
            out.append('<g class="mark rule"><title>%s</title><line class="rule-mark" x1="%.1f" x2="%.1f" y1="%d" '
                       'y2="%d"/><rect class="hit" x="%.1f" y="%d" width="8" height="%d"/></g>'
                       % (e(marks[key]), cx, cx, top_pad, top_pad + plot_h, cx - 4, top_pad, plot_h))
        if i % every == 0:
            out.append('<text class="tick" x="%.1f" y="%d" text-anchor="middle">%s</text>'
                       % (x + bw / 2, H - 10, e(label)))
    out.append('<line class="axis" x1="%d" x2="%d" y1="%.1f" y2="%.1f"/></svg>'
               % (left, W - 8, top_pad + plot_h, top_pad + plot_h))
    return "".join(out)


def segbar(parts, aria=""):
    """A tall segmented bar of one whole (<= 3 parts, categorical slots 1-3), share printed where it fits."""
    total = sum(v for _, v in parts)
    if not total:
        return '<p class="empty">no data yet</p>'
    W, H = 640, 28
    out = ['<svg class="chart seg" viewBox="0 0 %d %d" role="img" aria-label="%s">' % (W, H, e(aria))]
    x = 0.0
    shown = [(n, v) for n, v in parts if v]
    for i, (name, v) in enumerate(shown):
        w = W * v / total
        gap = 2 if i < len(shown) - 1 else 0
        pct = "%.0f%%" % (100.0 * v / total)
        out.append('<g class="mark"><title>%s: %d of %d (%s)</title><rect class="s%d" x="%.1f" y="0" width="%.1f" '
                   'height="%d" rx="4"/>' % (e(name), v, total, pct, i + 1, x, max(w - gap, 0.5), H))
        if w > 44:
            out.append('<text class="inside" x="%.1f" y="18">%s</text>' % (x + 8, pct))
        out.append('</g>')
        x += w
    out.append('</svg><p class="legend">%s</p>' % " ".join(
        '<span><i class="sw s%d"></i>%s %d</span>' % (i + 1, e(n), v) for i, (n, v) in enumerate(shown)))
    return "".join(out)


def meter(value, label):
    if value is None:
        return '<p class="empty">%s</p>' % e(label)
    w = max(0.0, min(1.0, value)) * 640
    return ('<svg class="chart meter" viewBox="0 0 640 12" role="img" aria-label="%s"><title>%s</title>'
            '<rect class="track" x="0" y="0" width="640" height="12" rx="6"/>'
            '<rect class="s1" x="0" y="0" width="%.1f" height="12" rx="6"/></svg><p class="sub">%s</p>'
            % (e(label), e(label), w, e(label)))


def table(head, rows, num_cols=()):
    out = ['<table><thead><tr>%s</tr></thead><tbody>' % "".join("<th>%s</th>" % (h if isinstance(h, Html) else e(h)) for h in head)]
    for r in rows:
        out.append("<tr>%s</tr>" % "".join(
            '<td%s>%s</td>' % (' class="num"' if i in num_cols else "", c if isinstance(c, Html) else e(c))
            for i, c in enumerate(r)))
    out.append("</tbody></table>")
    return "".join(out) if rows else '<p class="empty">no data yet</p>'


def details(inner, summary="Table"):
    return "<details><summary>%s</summary>%s</details>" % (e(summary), inner)


def tile(label, value, sub):
    return ('<div class="tile"><div class="tl">%s</div><div class="tv">%s</div><div class="ts">%s</div></div>'
            % (e(label), e(value), e(sub)))


# --- the numbers ----------------------------------------------------------------------------------------------

QUEUE_KINDS = "('code', 'tests', 'judge')"


def queue_only(db, t=""):
    """The SQL condition for the queue's own reviews, not an agent's before queueing (reviews.run_by; t: the
    reviews table's alias and its dot). A db without run_by yet (schema 7, not ingested since) has only the queue's."""
    return "%srun_by = 'queue'" % t if db.run_by else "1"


def metrics(db):
    m = {}
    merged = db.q("SELECT repo, branch, rounds, merged_at FROM v_rounds_per_branch ORDER BY merged_at")
    m["merged"] = merged
    rounds = [r[2] for r in merged if r[2] is not None]
    m["n_merged"] = len(merged)
    m["first_pass"] = sum(1 for r in rounds if r == 1)
    m["median_rounds"] = statistics.median(rounds) if rounds else None
    cost = db.one("SELECT SUM(cost_usd), COUNT(*) FROM reviews WHERE kind IN %s AND %s"
                  % (QUEUE_KINDS, queue_only(db))) or (None, 0)
    m["review_cost"], m["n_reviews"] = cost[0] or 0.0, cost[1]
    rul = dict((r[0], r[1]) for r in db.q("SELECT ruling, findings FROM v_judge_rulings"))
    m["rulings"] = rul
    m["n_ruled"] = sum(rul.values())
    m["confirmed"] = rul.get("confirmed", 0)
    m["failures"] = db.q("SELECT fail_reason, SUM(failures) FROM v_failures_by_reason GROUP BY fail_reason "
                         "ORDER BY 2 DESC, 1")
    m["n_failed"] = sum(r[1] for r in m["failures"])
    m["levels"] = db.q("SELECT kind, level, COUNT(*), SUM(cost_usd), AVG(cost_usd), SUM(verdict = 'ready') "
                       "FROM reviews WHERE %s GROUP BY kind, level ORDER BY kind, level" % queue_only(db))
    return m


# --- sections -------------------------------------------------------------------------------------------------

# Sections that span both columns of the two-column layout (from a 1420px window: 1200px plus the sidebar); the
# others sit in the two columns.
WIDE = ("queue-now", "headline", "milestones", "tokens", "timeline", "repos", "kb")


class Section(str):
    """A section's HTML, with its title and id, so the sidebar lists a page's sections from the sections themselves."""


def section(title, body, sid, wide=False, closed=False, head=""):
    """A card. wide: spans both columns (also every id in WIDE); closed: starts folded; head: HTML after the title."""
    s = Section('<section id="%s"%s><details%s><summary><h2>%s</h2>%s</summary>%s</details></section>'
                % (e(sid), ' class="wide"' if wide or sid in WIDE else "", "" if closed else " open", e(title), head,
                   body))
    s.title, s.sid = title, sid
    return s


def s_headline(m):
    n = m["n_merged"]
    per = m["review_cost"] / n if n else None
    tiles = [
        tile("Merged branches", compact(n), "from %d review runs" % m["n_reviews"]),
        tile("First-pass yield", share(m["first_pass"], n).split(" (")[0], "merged in 1 round, n=%d" % n),
        tile("Median rounds to merge", "–" if m["median_rounds"] is None else "%g" % m["median_rounds"],
             "n=%d" % n),
        tile("Review cost", money(m["review_cost"]), "%s per merged branch" % money(per)),
        tile("Reviewer precision", share(m["confirmed"], m["n_ruled"]).split(" (")[0],
             "judge-confirmed blocking findings, n=%d" % m["n_ruled"]),
    ]
    return section("Headline", '<div class="tiles">%s</div>' % "".join(tiles), "headline")


def s_rework(db, m):
    dist = {}
    for r in m["merged"]:
        if r[2] is not None:
            dist[r[2]] = dist.get(r[2], 0) + 1
    n = m["n_merged"]
    rows = [(str(k), dist.get(k, 0), "%d round%s: %d branches" % (k, "" if k == 1 else "s", dist.get(k, 0)))
            for k in range(1, max(dist) + 1)] if dist else []
    body = ['<h3>Rounds to merge <span class="n">n=%d</span></h3>' % n,
            '<p class="sub">How many queue rounds each merged branch took.</p>' if n >= MIN_N else
            '<p class="sub">not enough data (n=%d)</p>' % n,
            columns(rows, aria="rounds to merge"),
            details(table(["Rounds", "Branches", "Share"], [(k, v, share(v, n)) for k, v, _ in rows], (0, 1)))]
    nf = m["n_failed"]
    frows = [(r or "unknown", c, "%s: %d (%s)" % (r or "unknown", c, share(c, nf))) for r, c in m["failures"]]
    body += ['<h3>Why rounds failed <span class="n">n=%d</span></h3>' % nf, hbars(frows, aria="failure reasons"),
             details(table(["Reason", "Failed rounds", "Share"], [(r, c, share(c, nf)) for r, c, _ in frows], (1,)))]
    flaky = db.q("SELECT repo, branch, failed_at, passed_at FROM v_flaky_checks ORDER BY failed_at DESC")
    n_flaky = sum(1 for r in flaky if r[3])
    body += ['<h3>Flaky CI <span class="n">n=%d</span></h3>' % len(flaky),
             '<p data-metric="flaky">Flaky rate: %s</p><p class="sub">A failed CI check run is flaky when the '
             'checks passed later with no new commits: on the same commit, or with the branch queued again at the '
             'same commit.</p>' % e(share(n_flaky, len(flaky))),
             details(table(["Repo", "Branch", "Failed", "Passed"], [(a or "–", b, (c or "")[:16].replace("T", " "),
                                                                    (d or "")[:16].replace("T", " "))
                                                                   for a, b, c, d in flaky if d]),
                     "Flaky runs (%d)" % n_flaky)]
    return section("Rework", "".join(body), "rework")


SEVERITIES = ("blocker", "major", "minor", "other")


def s_review_value(db, m):
    body = ['<div class="pair">']
    sev = {(k, s): c for k, s, c in db.q("SELECT kind, sev_norm, findings FROM v_findings_by_severity")}
    for kind in ("code", "tests"):
        n = sum(c for (k, _), c in sev.items() if k == kind)
        rows = [(s, sev.get((kind, s), 0), "%s %s findings: %d (%s)" % (kind, s, sev.get((kind, s), 0),
                                                                       share(sev.get((kind, s), 0), n)))
                for s in SEVERITIES] if n else []
        body.append('<div><h3>%s review findings <span class="n">n=%d</span></h3>%s</div>'
                    % ("Code" if kind == "code" else "Test", n, hbars(rows, label_w=70, aria=kind + " findings", W=340)))
    body.append("</div>")
    body.append(details(table(["Kind", "Severity", "Findings"], [(k, s, c) for (k, s), c in sorted(sev.items())], (2,))))
    nr = m["n_ruled"]
    parts = [(r, m["rulings"].get(r, 0)) for r in ("confirmed", "downgraded", "rejected")]
    body += ['<h3>Judge rulings on blocking findings <span class="n">n=%d</span></h3>' % nr,
             segbar(parts, aria="judge rulings") if nr >= MIN_N else '<p class="empty">not enough data (n=%d)</p>' % nr,
             details(table(["Ruling", "Findings", "Share"], [(r, c, share(c, nr)) for r, c in parts], (1,)))]
    mut = db.one("SELECT SUM(mut_tried), SUM(mut_caught), COUNT(mut_tried) FROM reviews WHERE kind = 'tests' AND %s"
                 % queue_only(db)) or (0, 0, 0)
    tried, caught = mut[0] or 0, mut[1] or 0
    body += ['<h3>Mutation kill rate <span class="n">n=%d mutants in %d test reviews</span></h3>' % (tried, mut[2] or 0),
             meter(ratio(caught, tried), "%d of %d mutants caught: %s" % (caught, tried, share(caught, tried)))]
    lrows, bars = [], []
    for kind, level, n, total, avg, ready in m["levels"]:
        lrows.append((kind or "–", level or "–", n, money(total), money(avg), share(ready or 0, n),
                      money(total / ready) if ready and total is not None else "–"))
        if total is not None:
            name = " ".join(x for x in (kind, level) if x)
            bars.append((name, total, "%s: %s in %d reviews" % (name, money(total), n)))
    body += ['<h3>Cost per review kind and level</h3>',
             '<p class="sub">Cost per ready verdict: the kind/level\'s whole cost over the reviews that said ready.</p>',
             hbars(sorted(bars, key=lambda b: -b[1]), fmt=money, label_w=120, aria="cost by kind and level"),
             table(["Kind", "Level", "Reviews", "Cost", "Avg", "Said ready", "Cost per ready"], lrows, (2, 3, 4, 6))]
    agents = db.q("SELECT kind, COUNT(*), SUM(cost_usd), SUM(verdict = 'ready'), SUM(mut_tried), SUM(mut_caught), "
                  "SUM(cached > 0) FROM reviews WHERE run_by = 'agent' GROUP BY kind ORDER BY kind")
    arows = [(kind or "–", n, money(total), share(ready or 0, n),
              "%d of %d" % (caught or 0, tried) if tried is not None else "–", reused or 0)
             for kind, n, total, ready, tried, caught, reused in agents]
    body += ['<h3>Agents\' reviews before queueing</h3>',
             '<p class="sub">An agent\'s own review.sh runs (their sidecar says "by": "agent"), left out of the '
             'queue\'s numbers; their cost still counts toward their branch\'s. Reused by the queue: those it found '
             'already reviewed as ready.</p>',
             table(["Kind", "Reviews", "Cost", "Said ready", "Mutants caught", "Reused by the queue"], arows, (1, 2, 5))
             if arows else '<p class="empty">none yet</p>']
    return section("Review value", "".join(body), "review-value")


# --- before and after: the milestones -------------------------------------------------------------------------

def cycle_starts(db):
    """job_id -> the start of its branch's cycle: the jobs since the branch's last merge, as stats.py's
    rebuild_jobs numbers their rounds. The start is the cycle's round-1 job's started, else its queued, else its
    ended."""
    jobs = db.q("SELECT job_id, repo, branch, round, queued, started, ended FROM jobs WHERE round IS NOT NULL")
    out, current = {}, {}
    for jid, repo, branch, rnd, queued, started, ended in sorted(
            jobs, key=lambda j: (j[4] or j[5] or j[6] or "", j[0])):
        key = (repo, branch)
        if rnd == 1 or key not in current:
            current[key] = started or queued or ended
        out[jid] = current[key]
    return out


# A cycle's round-1 job has finished its first round with one of these outcomes (none yet: queued or running), and
# passed it with the first two (ready: the PR is left open).
FINISHED = ("merged", "ready", "failed", "escalated")
FIRST_PASS = ("merged", "ready")


def milestone_numbers(db):
    """The rows each period counts, each starting (start time, repo): per cycle with a finished round-1 job, test
    review, and judge ruling on a test- or code-review finding. A job's repo is jobs.repo; a review's (and its
    rulings') is reviews.repo, else its job's; None: no repo, counted only in all repos."""
    starts = cycle_starts(db)
    firsts = [(starts.get(jid), repo, outcome in FIRST_PASS) for jid, repo, outcome in
              db.q("SELECT job_id, repo, outcome FROM jobs WHERE round = 1") if outcome in FINISHED]
    job_repo = dict(db.q("SELECT job_id, repo FROM jobs"))
    when, where = {}, {}
    for rid, jid, repo, finished in db.q("SELECT id, job_id, repo, finished FROM reviews"):
        when[rid], where[rid] = starts.get(jid) or finished, repo or job_repo.get(jid)
    tests = {}  # test review -> [categorised findings, mutation findings, mutants tried, mutants survived]
    for rid, tried, survived in db.q("SELECT id, mut_tried, mut_survived FROM reviews WHERE kind = 'tests' AND %s"
                                     % queue_only(db)):
        tests[rid] = [0, 0, tried, survived]
    for rid, cat in db.q("SELECT f.review_id, f.category FROM findings f JOIN reviews r ON r.id = f.review_id "
                         "WHERE r.kind = 'tests' AND %s AND f.category IS NOT NULL" % queue_only(db, "r.")):
        tests[rid][0] += 1
        tests[rid][1] += cat == "mutation"
    rulings = [(when[rid], where[rid], source, ruling == "confirmed") for rid, source, ruling in
               db.q("SELECT f.review_id, f.source, f.ruling FROM findings f JOIN reviews r ON r.id = f.review_id "
                    "WHERE r.kind = 'judge' AND f.ruling IS NOT NULL AND f.source IN ('tests', 'code')")]
    return firsts, [(when[rid], where[rid], *t) for rid, t in tests.items()], rulings


def in_period(t, lo, hi):
    """lo <= t < hi (None: open-ended)."""
    return t is not None and (lo is None or t >= lo) and (hi is None or t < hi)


DASH = "–"


def cell_share(num, den):
    """A share's (value, text, n_text): value is the shown percentage (None below MIN_N), so equal shown values
    compare equal."""
    if not den or den < MIN_N:
        return None, DASH, "n=%d" % (den or 0)
    return float("%.0f" % (100.0 * num / den)), "%.0f%%" % (100.0 * num / den), "n=%d" % den


def period_cells(nums, lo, hi, repo=None):
    """One (value, text, n_text) per MILESTONE_ROWS row for the period lo <= start < hi, of one repo (None: all
    repos). value is the number as shown (a float; None: below MIN_N, or no mutants tried: no mark possible);
    text is the value as text, or DASH below MIN_N, or "no mutants tried"; n_text is "n=<n>"."""
    firsts, tests, rulings = nums
    inside = lambda t, r: in_period(t, lo, hi) and (repo is None or r == repo)  # noqa: E731
    tr = [x[2:] for x in tests if inside(*x[:2])]
    cat, mut = sum(x[0] for x in tr), sum(x[1] for x in tr)
    if len(tr) < MIN_N:
        per = (None, DASH, "n=%d" % len(tr))
    else:
        per = (float("%.1f" % (mut / len(tr))), "%.1f" % (mut / len(tr)), "n=%d" % len(tr))
    counts = [(tried, survived) for _, _, tried, survived in tr if tried is not None]
    tried, survived = sum(x[0] for x in counts), sum(x[1] for x in counts)
    n_text = "n=%d" % len(counts)
    if len(counts) < MIN_N:
        surv = (None, DASH, n_text)
    elif not tried:
        surv = (None, "no mutants tried", n_text)
    else:
        surv = (float("%.0f" % (100.0 * survived / tried)), "%.0f%% (%d of %d mutants)" % (
            100.0 * survived / tried, survived, tried), n_text)
    cells = [per, surv]
    for src in ("tests", "code"):
        rs = [ok for t, r, s, ok in rulings if s == src and inside(t, r)]
        cells.append(cell_share(sum(rs), len(rs)))
    fp = [ok for t, r, ok in firsts if inside(t, r)]
    return cells + [cell_share(sum(fp), len(fp)), cell_share(mut, cat)]


# (name, better): "lower" or "higher" is better; None: no better or worse (a share of kinds, 17f)
MILESTONE_ROWS = (
    ("Weak tests found per test review (mutation findings)", "lower"),
    ("Mutants the tests missed", "lower"),
    ("Test-review findings the judge kept", "higher"),
    ("Code-review findings the judge kept", "higher"),
    ("Branches through on the first try", "higher"),
    ("Share of test-review findings that are mutations", None))

MILESTONE_DEFS = (
    "Mutation findings per test review, over the test reviews counted in the period.",
    "Of the mutants the test reviews tried, the share that survived (over the test reviews that report counts; "
    "\"no mutants tried\" when they tried none).",
    "Of the judge's rulings on test-review findings, the share it confirmed.",
    "Of the judge's rulings on code-review findings, the share it confirmed.",
    "Of the branches whose first round has finished, the share whose first round merged (or ended ready): a failed "
    "first round is not first-pass even when a later round merges.",
    "Of the test reviews' findings with a category, the share of kind mutation.")


class Html(str):
    """A cell or heading that is already escaped HTML: table() leaves it as it is."""


def milestone_periods(ms):
    """[(lo, hi, names)] for the periods between the timed milestones (rows of name, repo, sha, ts, note; ts not
    NULL), by time: the first, lo None, is the start (no names); milestones with the same time share a boundary."""
    times = sorted({m[3] for m in ms if m[3]})
    names = {t: sorted(m[0] for m in ms if m[3] == t) for t in times}
    los = [None] + times
    return [(lo, hi, tuple(names.get(lo, ()))) for lo, hi in zip(los, times + [None])]


def mark(prev, cur, better):
    """The change mark (an arrow, better or worse than the previous period) as HTML, or "": nothing when either
    value is missing, they are equal as shown, or the row has no better or worse."""
    if better is None or prev is None or cur is None or prev == cur:
        return ""
    good = (cur < prev) == (better == "lower")
    return '<span class="chg %s" title="%s than the previous period">%s</span>' % (
        "better" if good else "worse", "better" if good else "worse", "↑" if cur > prev else "↓")


def period_table(cols, periods, corner=""):
    """One scope's table: a column per period (cols: period_cells of each), the rows MILESTONE_ROWS."""
    head = [Html(e(corner))]
    for lo, hi, names in periods:
        head.append(Html("%s<span class=\"n\">%s</span>" % (e(", ".join(names)), e(lo[:16].replace("T", " ")))
                         if lo else "Start"))
    rows = []
    for i, (label, better) in enumerate(MILESTONE_ROWS):
        row = [label]
        for j, col in enumerate(cols):
            value, text, n_text = col[i]
            if text == DASH or text == "no mutants tried":
                why = "not enough data" if text == DASH else text
                inner = '<span title="%s (%s)">%s</span>' % (e(why), e(n_text), DASH)
            else:
                inner = e(text) + (mark(cols[j - 1][i][0], value, better) if j else "")
            row.append(Html('%s<span class="n">%s</span>' % (inner, e(n_text))))
        rows.append(row)
    return table(head, rows, range(1, len(periods) + 1))


def s_milestones(db):
    """Before and after: the periods between milestones (stats.py's milestones, from apps/stats/milestones.json)."""
    if not db.has("milestones"):
        return section("Before and after", '<p class="empty">no data yet</p>', "milestones")
    # A schema 6 db has no note column until its next ingest: its milestones, without notes.
    note_col = "note" if any(c[1] == "note" for c in db.q("PRAGMA table_info(milestones)")) else "NULL"
    ms = db.q("SELECT name, repo, sha, ts, %s FROM milestones ORDER BY ts IS NULL, ts, name" % note_col)
    if not ms:
        return section("Before and after", '<p class="empty">No milestones yet: add one to '
                       'apps/stats/milestones.json.</p>', "milestones")
    nums = milestone_numbers(db)
    periods = milestone_periods(ms)
    repos = sorted({x[1] for rows in nums for x in rows if x[1] and any(in_period(x[0], lo, hi) for lo, hi, _ in periods)})
    body = [period_table([period_cells(nums, lo, hi) for lo, hi, _ in periods], periods, "All repos")]
    for rp in repos:
        body.append(details(period_table([period_cells(nums, lo, hi, rp) for lo, hi, _ in periods], periods), rp))
    body.append('<p class="sub">Each column is a period between two milestones (a commit on a repo\'s main, from '
                'apps/stats/milestones.json): it runs from the milestone in its heading to the next one, or to '
                'now. A branch counts in the period its first round started in, a review in its branch\'s, or '
                'by its own time without a branch; a start at a milestone\'s time is in the period it opens.</p>')
    body.append('<ul class="sub">%s</ul>' % "".join(
        "<li><b>%s:</b> %s</li>" % (e(label), e(d)) for (label, _), d in zip(MILESTONE_ROWS, MILESTONE_DEFS)))
    items = []
    for name, repo, sha, ts, note in ms:
        when = e(ts[:16].replace("T", " ")) if ts else "not on main yet"
        items.append('<li>%s <span class="n">%s %s%s</span>%s%s</li>' % (
            e(name), e(repo), e(sha[:7]), ", " + when if ts else "", "" if ts else " not on main yet",
            "<details><summary>Note</summary><p class=\"sub\">%s</p></details>" % e(note) if note else ""))
    body.append("<h3>Milestones</h3><ul>%s</ul>" % "".join(items))
    return section("Before and after", "".join(body), "milestones")


def pct(v):
    return "%.0f%%" % (100.0 * v)


def s_tokens(db):
    """stats.py's transcript views: est. $ by role, cache hit rate, subagent share, cost per merged branch."""
    body = ['<p class="sub">From the session transcripts (numbers only). Agent $ is an estimate: tokens at list '
            'prices, not a bill. Roles: main, agent, review, judge, other; subagents count toward their parent.</p>']
    roles = db.q("SELECT role, repo, sessions, subagent_sessions, msgs, tokens_in, tokens_out, tokens_cache_w, "
                 "tokens_cache_r, cost_usd_est, subagent_cost_usd_est, unpriced_msgs FROM v_tokens_by_role "
                 "ORDER BY role, repo")
    body.append("<h3>Estimated $ by role (estimate)</h3>")
    if roles:
        by = {}
        for r in roles:
            b = by.setdefault(r[0], [0.0, 0, 0])
            b[0] += r[9] or 0
            b[1] += r[2] or 0
            b[2] += sum(x or 0 for x in r[5:9])
        body.append(hbars([(k, v[0], "%s: %s estimate, %d sessions, %s tokens" % (k, money(v[0]), v[1], compact(v[2])))
                           for k, v in sorted(by.items(), key=lambda kv: -kv[1][0])],
                          fmt=lambda v: money(v) + " est.", aria="estimated cost by role"))
        unpriced = sum(r[11] or 0 for r in roles)
        if unpriced:
            body.append('<p class="sub">%d messages had no known price and are not in the estimate.</p>' % unpriced)
        body.append(details(table(
            ["Role", "Repo", "Sessions", "Subagent sessions", "Messages", "Tokens in", "Tokens out", "Cache writes",
             "Cache reads", "Est. $ (estimate)", "Subagent est. $ (estimate)", "Unpriced messages"],
            [(r[0], r[1] or "–", r[2], r[3], compact(r[4]), compact(r[5]), compact(r[6]), compact(r[7]),
              compact(r[8]), money(r[9]), money(r[10]), r[11]) for r in roles], set(range(2, 12)))))
    else:
        body.append('<p class="empty">no data yet</p>')
    cache = db.q("SELECT role, tokens_cache_r, tokens_input, cache_hit_rate FROM v_cache_hit_rate ORDER BY role")
    body.append("<h3>Cache hit rate by role</h3>")
    if cache:
        body.append('<p class="sub">Cache reads over all input tokens (fresh, cache writes and cache reads).</p>')
        body.append(hbars([(r[0], 100.0 * (r[3] or 0), "%s: %s of %s input tokens" % (
            r[0], pct(r[3] or 0), compact(r[2]))) for r in cache], fmt=lambda v: "%.0f%%" % v, aria="cache hit rate"))
        body.append(details(table(["Role", "Cache reads", "Input tokens", "Hit rate"],
                                  [(r[0], compact(r[1]), compact(r[2]), "–" if r[3] is None else pct(r[3]))
                                   for r in cache], (1, 2, 3))))
    else:
        body.append('<p class="empty">no data yet</p>')
    sub = db.q("SELECT role, sessions, subagent_sessions, tokens, subagent_token_share, cost_usd_est, "
               "subagent_cost_usd_est, subagent_cost_share FROM v_subagent_share ORDER BY role")
    body.append("<h3>Subagent share</h3>")
    if sub:
        body.append(table(["Role", "Sessions", "Subagent sessions", "Share of tokens", "Share of est. $ (estimate)"],
                          [(r[0], r[1], r[2], "–" if r[4] is None else "%s of %s" % (pct(r[4]), compact(r[3])),
                            "–" if r[7] is None else "%s of %s" % (pct(r[7]), money(r[5]))) for r in sub], (1, 2, 3, 4)))
    else:
        body.append('<p class="empty">no data yet</p>')
    per = db.q("SELECT repo, branch, merged_at, agent_sessions, agent_cost_usd_est, review_cost_usd, judge_cost_usd "
               "FROM v_cost_per_merged_branch ORDER BY merged_at DESC")
    body.append("<h3>Cost per merged branch</h3>")
    if per:
        with_agent = sum(1 for r in per if r[3])
        body.append('<p class="sub">Agent cost found for %d of %d merged branches. A session is linked to a branch by '
                    'its transcript\'s worktree and branch, by a job file\'s worktree, or by the job queued within 10 '
                    'minutes after it ended; the rest can\'t be linked.</p>' % (with_agent, len(per)))
        body.append(details(table(["Repo", "Branch", "Merged", "Agent sessions", "Agent est. $ (estimate)",
                                   "Review $", "Judge $", "Total"],
                          [(r[0], r[1], (r[2] or "")[:10], r[3] or 0,
                            money(r[4]), money(r[5]), money(r[6]),
                            "–" if all(x is None for x in r[4:7]) else money(sum(x or 0 for x in r[4:7])))
                           for r in per], (3, 4, 5, 6, 7)), "Per branch (%d)" % len(per)))
    else:
        body.append('<p class="empty">no data yet</p>')
    return section("Cost and tokens", "".join(body), "tokens")


def s_timeline(db):
    rounds = db.q("SELECT substr(ended, 1, 10), COUNT(*), SUM(outcome = 'merged') FROM jobs WHERE round IS NOT NULL "
                  "AND ended IS NOT NULL GROUP BY 1 ORDER BY 1")
    cost = db.q("SELECT substr(finished, 1, 10), SUM(cost_usd), COUNT(*) FROM reviews WHERE finished IS NOT NULL "
                "AND kind IN %s AND %s GROUP BY 1 ORDER BY 1" % (QUEUE_KINDS, queue_only(db)))
    rules = db.q("SELECT substr(ts, 1, 10), repo, sha, subject FROM rule_changes WHERE ts IS NOT NULL ORDER BY ts, repo, sha")
    marks = {}
    for d, repo, sha, subject in rules:
        marks[d] = (marks[d] + "; " if d in marks else "rule change %s: " % d) + "%s %s %s" % (repo, sha, subject)
    body = ['<h3>Rounds per day <span class="n">n=%d</span></h3>' % sum(r[1] for r in rounds),
            '<p class="sub">A dashed line marks a day the rules changed (claude/rules, CLAUDE.md, review.sh, '
            'claude/agents): compare first-pass yield and precision before and after.</p>' if rules else "",
            columns([(d[5:], c, "%s: %d rounds, %d merged" % (d, c, mg or 0)) for d, c, mg in rounds], aria="rounds per day",
                    marks=marks, keys=[d for d, _, _ in rounds]),
            '<h3>Queue review cost per day <span class="n">n=%d reviews (code, tests, judge)</span></h3>' % sum(r[2] for r in cost),
            columns([(d[5:], c or 0, "%s: %s in %d reviews" % (d, money(c), n)) for d, c, n in cost], fmt=money,
                    aria="review cost per day", whole=False),
            details(table(["Day", "Rounds", "Merged"], [(d, c, mg or 0) for d, c, mg in rounds], (1, 2)), "Rounds table"),
            details(table(["Day", "Review cost", "Reviews"], [(d, money(c), n) for d, c, n in cost], (1, 2)), "Cost table"),
            '<h3>Rule changes <span class="n">n=%d</span></h3>' % len(rules),
            details(table(["Day", "Repo", "Commit", "Subject"], rules), "Rule changes (%d)" % len(rules))]
    # A week is the date of its Monday: one row even when it runs into the new year.
    weeks = db.q("SELECT date(ended, 'weekday 0', '-6 days'), COUNT(*), SUM(outcome = 'merged'), "
                 "SUM(outcome = 'merged' AND round = 1) FROM jobs WHERE round IS NOT NULL AND ended IS NOT NULL "
                 "GROUP BY 1 ORDER BY 1")
    wcost = dict(db.q("SELECT date(finished, 'weekday 0', '-6 days'), SUM(cost_usd) FROM reviews WHERE finished IS NOT NULL "
                      "AND kind IN %s AND %s GROUP BY 1" % (QUEUE_KINDS, queue_only(db))))
    wrules = dict(db.q("SELECT date(ts, 'weekday 0', '-6 days'), COUNT(*) FROM rule_changes WHERE ts IS NOT NULL "
                       "GROUP BY 1"))
    body.append("<h3>Weekly trend</h3>")
    if len(weeks) >= WEEKS_FOR_TRENDS:
        body.append(table(["Week of", "Rounds", "Merged", "First-pass yield", "Review cost", "Rule changes"],
                          [(w, c, mg or 0, share(fp or 0, mg or 0), money(wcost.get(w)), wrules.get(w, 0))
                           for w, c, mg, fp in weeks], (1, 2, 4, 5)))
    else:
        body.append('<p class="empty">not enough data: weekly trends need %d weeks, there %s %d</p>'
                    % (WEEKS_FOR_TRENDS, "is" if len(weeks) == 1 else "are", len(weeks)))
    return section("Timeline", "".join(body), "timeline")


def s_repos(db):
    rows = db.q("SELECT ifnull(repo, '(unknown)'), COUNT(*), SUM(outcome = 'merged'), "
                "SUM(outcome = 'merged' AND round = 1), SUM(outcome IN ('failed', 'escalated')) "
                "FROM jobs WHERE round IS NOT NULL AND ended IS NOT NULL GROUP BY 1 ORDER BY 1")  # finished rounds
    cost = dict(db.q("SELECT ifnull(repo, '(unknown)'), SUM(cost_usd) FROM reviews WHERE kind IN %s AND %s GROUP BY 1"
                     % (QUEUE_KINDS, queue_only(db))))
    med = {}
    for repo, r in db.q("SELECT ifnull(repo, '(unknown)'), rounds FROM v_rounds_per_branch"):
        med.setdefault(repo, []).append(r)
    out = [(repo, n, mg or 0, share(fp or 0, mg or 0), "%g" % statistics.median(med[repo]) if med.get(repo) else "–",
            f or 0, money(cost.get(repo))) for repo, n, mg, fp, f in rows]
    return section("By repo", table(["Repo", "Rounds", "Merged", "First-pass yield", "Median rounds", "Failed rounds",
                                     "Review cost"], out, (1, 2, 4, 5, 6)), "repos")


def last_ingested(db, path):
    """meta's last_ingest as local time, else the db file's time (said so)."""
    last = db.one("SELECT value FROM meta WHERE key = 'last_ingest'")
    ts = stats.norm_ts(last[0]) if last and isinstance(last[0], str) else None
    if ts:
        return datetime.datetime.fromtimestamp(stats.epoch(ts)).strftime("%Y-%m-%d %H:%M")
    try:
        return datetime.datetime.fromtimestamp(os.stat(path).st_mtime).strftime("%Y-%m-%d %H:%M") + \
            " (the db file's time)"
    except OSError:
        return "unknown"


def s_data(db, path):
    when = last_ingested(db, path)
    counts = []
    for t in ("jobs", "reviews", "findings", "events_raw", "sessions", "usage_daily", "checks", "main_commits",
              "rule_changes"):
        r = db.one("SELECT COUNT(*) FROM %s" % t) if db.has(t) else None
        counts.append((t, r[0] if r else "no table yet"))
    body = ('<p>Last ingested: %s. Generated %s.</p>%s<p class="sub">The data stays on this '
            'machine: the db and this page live outside any git checkout, and this page loads nothing from the '
            'network. Opened by raptor-stats, it talks only to its own local server (serve.py, on 127.0.0.1), '
            'for Refresh.</p>' % (e(when), e(datetime.datetime.now().strftime("%Y-%m-%d %H:%M")),
                              table(["Table", "Rows"], counts, (1,))))
    return section("Data", body, "data")


# --- the queue now: read from the queue's files at render time, not from the db -------------------------------

NEEDS_ATTENTION = 5  # FAILED lines shown per repo
# A running job's step, from its last event that names one (other events, like review_finished, leave it as it is).
STEPS = {"job_queued": "merging main", "job_started": "merging main", "main_merged": "reviewing",
         "e2e_waiting": "waiting for the e2e lock", "e2e_started": "e2e", "pr_opened": "waiting for CI",
         "checks_finished": "merging"}
REVIEW_STEPS = {"code": "code review", "tests": "test review", "judge": "judge"}
RESULT_LINE = re.compile(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) ([A-Z]+) ([^\s:]+): (.*)")  # FAILED, MERGED, READY


def queue_state_dir():
    return os.environ.get("PR_QUEUE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state"), "pr-queue")


def ago(seconds):
    s = max(0, int(seconds))
    if s < 60:
        return "%d s" % s
    if s < 3600:
        return "%d min" % (s // 60)
    if s < 86400:
        return "%d h %02d min" % (s // 3600, s % 3600 // 60)
    return "%d d %d h" % (s // 86400, s % 86400 // 3600)


def job_files(folder):
    """(job_id, path) of a folder's job files, oldest first (a job_id starts with its queue time in ns)."""
    try:
        names = sorted(n for n in os.listdir(folder) if n.endswith(".job"))
    except OSError:
        return []
    return [(n[:-4], os.path.join(folder, n)) for n in names]


def job_fields(path):
    out = {}
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                k, eq, v = line.rstrip("\n").partition("=")
                if eq and k not in out:
                    out[k] = v
    except OSError:
        pass
    return out


def job_time(job_id):
    """The queue time (epoch seconds) at the start of a job_id, or None."""
    m = re.match(r"(\d{10,})-", job_id)
    return int(m.group(1)) / 1e9 if m else None


def job_steps(events_file, job_ids):
    """job_id -> (step, epoch of its event) of the running jobs, from their last event that names a step."""
    out = {}
    try:
        fh = open(events_file, encoding="utf-8", errors="replace")
    except OSError:
        return out
    with fh:
        for line in fh:
            if not any(j in line for j in job_ids):
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if not isinstance(d, dict) or d.get("job_id") not in job_ids:
                continue
            ev = d.get("event")
            step = REVIEW_STEPS.get(d.get("kind")) if ev == "review_started" else STEPS.get(ev)
            ts = stats.norm_ts(d["ts"]) if isinstance(d.get("ts"), str) else None
            if step and ts:
                out[d["job_id"]] = (step, stats.epoch(ts))
    return out


def needs_attention(rq, busy, done):
    """The last NEEDS_ATTENTION FAILED lines of a repo's results.log, newest first, as (time, branch, reason): only
    a branch whose last line there is FAILED (not a later MERGED or READY), and only if the branch has no newer
    job: none queued or running (busy), and none in done/ queued after the line (done: branch -> the queue times
    of its done jobs)."""
    last = {}
    try:
        with open(os.path.join(rq, "results.log"), encoding="utf-8", errors="replace") as fh:
            for n, line in enumerate(fh):
                m = RESULT_LINE.match(line.rstrip("\n"))
                if m:
                    last[m.group(3)] = (n, m.group(1), m.group(4)) if m.group(2) == "FAILED" else None
    except OSError:
        return []
    out = []
    for branch, line in last.items():
        if line is None:
            continue
        n, when, reason = line
        ts = stats.local_ts(when)
        at = stats.epoch(ts) if ts else None
        if branch in busy or any(at is None or t > at for t in done.get(branch, ())):
            continue
        out.append((n, when, branch, reason))
    return [(w, b, r) for _, w, b, r in sorted(out, reverse=True)[:NEEDS_ATTENTION]]


def queue_repo(rq, events_file, now):
    """One repo's card: the header with its name and the non-zero counts, then the row lists."""
    name = e(os.path.basename(rq))
    running = job_files(os.path.join(rq, "running"))
    queued = job_files(os.path.join(rq, "queue"))
    busy = {job_fields(p).get("branch") for _, p in running + queued}
    done = {}
    for jid, p in job_files(os.path.join(rq, "done")):
        t = job_time(jid)
        done.setdefault(job_fields(p).get("branch"), []).append(t if t is not None else float("inf"))
    failed = needs_attention(rq, busy, done)
    steps = job_steps(events_file, {jid for jid, _ in running}) if running else {}
    decide = sum("needs your decision" in reason for _, _, reason in failed)
    badges = "".join(b for n, b in (
        (len(running), '<span class="badge run"><i class="dot"></i>%d running</span>' % len(running)),
        (len(queued), '<span class="badge">%d queued</span>' % len(queued)),
        (decide, '<span class="badge warn">%d needs your decision</span>' % decide)) if n)
    head = '<div class="repo"><div class="repo-head"><h3>%s</h3>%s</div>' % (name, badges)
    if not (running or queued or failed):
        return head + '<p class="empty">Nothing running or queued.</p></div>'
    body = []
    if running:
        rows = []
        for jid, p in running:
            step, at = steps.get(jid, ("running", None))
            rows.append('<li><span class="qb">%s</span><span class="badge">%s</span>%s</li>' % (
                e(job_fields(p).get("branch") or jid), e(step),
                "" if at is None else '<span class="when">%s</span>' % e("for " + ago(now - at))))
        body.append('<h4>Running</h4><ul class="q">%s</ul>' % "".join(rows))
    if queued:
        rows = []
        for jid, p in queued:
            t = job_time(jid)
            rows.append('<li><span class="qb">%s</span>%s</li>' % (
                e(job_fields(p).get("branch") or jid),
                "" if t is None else '<span class="when">%s</span>' % e("waiting " + ago(now - t))))
        body.append('<h4>Queued</h4><ol class="q">%s</ol>' % "".join(rows))
    if failed:
        rows = []
        for when, branch, reason in failed:
            mark = '<strong class="decide">needs your decision</strong>' if "needs your decision" in reason else ""
            rows.append('<li>%s<span class="qb">%s</span><span class="when">%s</span><span class="why">%s</span></li>' % (
                mark, e(branch), e(when), e(reason)))
        body.append('<h4>Needs attention</h4><ul class="q">%s</ul>' % "".join(rows))
    return head + "".join(body) + "</div>"


def s_queue_now(now=None):
    """The queue as it is now, per repo: running (with the step), queued and failed branches that need attention."""
    now = time.time() if now is None else now
    state = queue_state_dir()
    asof = '<p class="sub">As of %s.</p>' % e(datetime.datetime.fromtimestamp(now).strftime("%H:%M:%S"))
    if not os.path.isdir(state):
        return section("Queue now", asof + '<p class="empty">no queue state at %s</p>' % e(state), "queue-now")
    events_file = os.environ.get("STATS_EVENTS_FILE") or os.path.join(state, "events.jsonl")
    rdir = os.path.join(state, "repos")
    try:
        repos = sorted(n for n in os.listdir(rdir) if os.path.isdir(os.path.join(rdir, n)))
    except OSError:
        repos = []
    if not repos:
        return section("Queue now", asof + '<p class="empty">No repos in the queue yet.</p>', "queue-now")
    body = '<div class="repos">%s</div>' % "".join(queue_repo(os.path.join(rdir, r), events_file, now) for r in repos)
    return section("Queue now", asof + body, "queue-now")


# Inline SVG icons (Lucide-style strokes; no xmlns, the pages are HTML and the no-network test forbids "//").
def svg(size, paths, cls=""):
    return ('<svg%s width="%d" height="%d" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" '
            'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">%s</svg>'
            % (' class="%s"' % cls if cls else "", size, size, paths))


CHEV = svg(14, '<path d="m6 9 6 6 6-6"/>', "chev")
SLASH = svg(14, '<path d="m9 18 6-12"/>')
ICON_REFRESH = svg(15, '<path d="M21 12a9 9 0 1 1-2.64-6.36L21 8"/><path d="M21 3v5h-5"/>')
ICON_NOW = svg(16, '<path d="M22 12h-4l-3 9L9 3l-3 9H2"/>', "ico")
ICON_STATS = svg(16, '<path d="M3 3v18h18"/><path d="M8 17v-5"/><path d="M13 17V8"/><path d="M18 17v-9"/>', "ico")
ICON_PAGE = svg(16, '<path d="M14 3H6a1 1 0 0 0-1 1v16a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1V8z"/><path d="M14 3v5h5"/>', "ico")
ICON_TASKS = svg(16, '<path d="m9 11 3 3L22 4"/><path d="M21 12v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11"/>',
                 "ico")
PAGE_ICONS = {"queue-now": ICON_NOW, "queue-stats": ICON_STATS, "tasks": ICON_TASKS}  # by Page.id; any other page gets ICON_PAGE


CSS = """
.viz-root{color-scheme:light;--surface-1:#fcfcfb;--page:#f9f9f7;--text-primary:#0b0b0b;--text-secondary:#52514e;
--muted:#898781;--grid:#e1e0d9;--axis:#c3c2b7;--border:rgba(11,11,11,.10);--series-1:#2a78d6;--series-2:#eb6834;
--series-3:#1baf7a;--track:#cde2fb}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{color-scheme:dark;
--surface-1:#1a1a19;--page:#0d0d0d;--text-primary:#f0efec;--text-secondary:#c3c2b7;--grid:#2c2c2a;--axis:#383835;
--border:rgba(255,255,255,.10);--series-1:#3987e5;--series-2:#d95926;--series-3:#199e70;--track:#184f95}}
:root[data-theme="dark"] .viz-root{color-scheme:dark;--surface-1:#1a1a19;--page:#0d0d0d;--text-primary:#f0efec;
--text-secondary:#c3c2b7;--grid:#2c2c2a;--axis:#383835;--border:rgba(255,255,255,.10);--series-1:#3987e5;
--series-2:#d95926;--series-3:#199e70;--track:#184f95}
/* The theme labels' colours (the task store's theme_colours names): text on a 14% tint of itself over the card. */
.viz-root{--theme-blue:#1f5fb8;--theme-teal:#0b7066;--theme-green:#246a29;--theme-amber:#865600;--theme-orange:#9c3e0b;
--theme-red:#bd2830;--theme-pink:#b0306a;--theme-violet:#6a48c0}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{--theme-blue:#7ab3f5;
--theme-teal:#4fd1c5;--theme-green:#7bd88f;--theme-amber:#f0b94a;--theme-orange:#f59a5b;--theme-red:#f47a7a;
--theme-pink:#f08cc0;--theme-violet:#b9a0ff}}
:root[data-theme="dark"] .viz-root{--theme-blue:#7ab3f5;--theme-teal:#4fd1c5;--theme-green:#7bd88f;--theme-amber:#f0b94a;
--theme-orange:#f59a5b;--theme-red:#f47a7a;--theme-pink:#f08cc0;--theme-violet:#b9a0ff}
/* Tokens the look adds: a faint shadow in Default light (none in dark), and tints mixed from the theme's own colours. */
.viz-root{--shadow:0 1px 2px rgba(11,11,11,.05);--hover:color-mix(in srgb,var(--text-primary) 5%,transparent);
--active:color-mix(in srgb,var(--text-primary) 8%,transparent);--tint:color-mix(in srgb,var(--text-primary) 3%,transparent);
--warn:color-mix(in srgb,var(--series-2) 72%,var(--text-primary))}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{--shadow:none}}
:root[data-theme="dark"] .viz-root{--shadow:none}
/* Iris: the dark neutral colours of skydeck's Iris palette (skydeck, web/style.css, MIT licence). Iris is dark only,
   whatever the system setting, so it also sets Default dark's series colours and track. Set by
   <html data-palette="iris">; no attribute is Default (above). */
:root[data-palette="iris"] .viz-root{color-scheme:dark;--page:#16131f;--surface-1:#241f32;--text-primary:#ece6f2;
--text-secondary:#aaa1b9;--muted:#7a7090;--grid:#332c45;--axis:#41395a;--border:#4b4364;--accent:#9d7df2;
--series-1:#3987e5;--series-2:#d95926;--series-3:#199e70;--track:#184f95;--shadow:none;
--hover:color-mix(in srgb,var(--text-primary) 5%,transparent);--active:color-mix(in srgb,var(--text-primary) 8%,transparent);
--tint:color-mix(in srgb,var(--text-primary) 3%,transparent);--warn:color-mix(in srgb,var(--series-2) 72%,var(--text-primary));
--theme-blue:#7ab3f5;--theme-teal:#4fd1c5;--theme-green:#7bd88f;--theme-amber:#f0b94a;--theme-orange:#f59a5b;
--theme-red:#f47a7a;--theme-pink:#f08cc0;--theme-violet:#b9a0ff}
body{margin:0;background:var(--page);color:var(--text-primary);font:14px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif}
button,select{font:inherit;color:inherit}
.shell{display:flex;align-items:flex-start}
.col{flex:1;min-width:0;margin-left:-1px;border-left:1px solid var(--border)}
header{display:flex;flex-wrap:wrap;align-items:center;gap:8px 12px;box-sizing:border-box;min-height:56px;padding:10px 24px;
border-bottom:1px solid var(--border)}
.crumb{display:flex;align-items:center;gap:6px;color:var(--text-secondary)}.crumb b{color:var(--text-primary);font-weight:500}
.crumb svg{color:var(--muted)}
.tools{margin-left:auto;display:flex;flex-wrap:wrap;align-items:center;gap:8px}.tools .sub{font-size:12px}
.palette{display:flex;align-items:center;gap:8px;color:var(--text-secondary)}.palette[hidden]{display:none}
.select{position:relative;display:inline-flex}
.select select{appearance:none;box-sizing:border-box;height:32px;padding:0 30px 0 10px;border:1px solid var(--border);
border-radius:8px;background:var(--surface-1);box-shadow:var(--shadow);cursor:pointer}
.select svg{position:absolute;right:9px;top:9px;pointer-events:none;color:var(--text-secondary)}
.tools button{display:inline-flex;align-items:center;gap:6px;box-sizing:border-box;height:32px;padding:0 12px;border:1px solid var(--border);
border-radius:8px;background:var(--surface-1);box-shadow:var(--shadow);font-weight:500;cursor:pointer}
#refresh[hidden]{display:none}.tools button:disabled{opacity:.6;cursor:default}
.tools button:hover:enabled,.select select:hover{background:color-mix(in srgb,var(--surface-1) 90%,var(--text-primary))}
nav{flex:none;box-sizing:border-box;width:248px;position:sticky;top:0;display:flex;flex-wrap:wrap;align-content:flex-start;
align-items:center;gap:4px;padding:12px 10px;border-right:1px solid var(--border)}
nav>details{flex:1 0 100%}
.logo{width:96px;height:96px;flex:none;margin:2px 0 14px 4px}
.brand{flex:1;min-width:0;margin:0 0 12px 6px;font-size:17px;font-weight:600;line-height:1.2}
.brand span{display:block;font-size:12px;font-weight:400;color:var(--text-secondary);line-height:1.3}
nav ul{list-style:none;margin:0;padding:0}nav li{margin:2px 0}nav details{margin:0}
nav summary{position:relative;display:flex;align-items:center;list-style:none;cursor:pointer}
nav summary::-webkit-details-marker{display:none}
nav>details>summary{justify-content:space-between;height:30px;padding:0 8px;border-radius:6px;color:var(--text-secondary);
font-size:12px;font-weight:500}
nav>details>summary:hover{background:var(--hover);color:var(--text-primary)}
nav details details>summary{height:34px;font-size:14px;font-weight:400}
nav .ico{position:absolute;left:8px;top:9px;pointer-events:none;color:var(--text-secondary)}
nav details details>summary .chev{position:absolute;right:8px;top:10px;color:var(--text-secondary)}
nav details:not([open])>summary>.chev{transform:rotate(-90deg)}
nav a{color:var(--text-primary);text-decoration:none}
nav details details>summary a{display:block;flex:1;box-sizing:border-box;height:34px;padding:0 28px 0 32px;border-radius:7px;line-height:34px}
nav a:hover{background:var(--hover)}
nav a[aria-current="page"]{background:var(--active);color:var(--accent,var(--text-primary));font-weight:500}
nav details details>ul{margin:2px 0 8px 16px;padding-left:10px;border-left:1px solid var(--border)}
nav details details>ul a{display:block;padding:4px 8px;border-radius:6px;color:var(--text-secondary)}
nav details details>ul a:hover{color:var(--text-primary)}
main{box-sizing:border-box;max-width:1536px;margin:0 auto;padding:24px 24px 48px}
h1{font-size:22px;font-weight:600;letter-spacing:-.01em;margin:0 0 4px}h1+.sub{margin:0}
h2{font-size:17px;font-weight:600;letter-spacing:-.01em;margin:0 0 12px}
h3{font-size:14px;font-weight:600;margin:20px 0 8px}details>h3:first-of-type,details>.sub+h3{margin-top:4px}
section{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;box-shadow:var(--shadow);margin:16px 0}
section>details{margin:0;padding:0 20px 20px}section>details:not([open]){padding-bottom:0}
section>details>summary{display:flex;align-items:center;justify-content:space-between;gap:12px;box-sizing:border-box;
margin:0 -20px;padding:16px 20px;border-radius:12px;list-style:none;color:var(--text-primary);font-size:17px}
section>details>summary::-webkit-details-marker{display:none}
section>details>summary:hover{background:var(--tint)}
section>details>summary::after{content:"";flex:none;width:7px;height:7px;margin-right:4px;
border-right:1.5px solid var(--text-secondary);border-bottom:1.5px solid var(--text-secondary);
transform:translateY(-2px) rotate(45deg)}
section>details:not([open])>summary::after{transform:rotate(-45deg)}
section>details>summary h2{margin:0}
#headline{background:none;border:0;box-shadow:none}
#headline>details{padding:0}#headline>details>summary{margin:0;padding:0 0 12px}#headline>details>summary:hover{background:none}
.kb-layout{display:grid;grid-template-columns:minmax(0,1fr);gap:16px;align-items:start}
@media (min-width:1420px){.sections{display:grid;grid-template-columns:1fr 1fr;column-gap:16px;row-gap:16px;
align-items:start;margin:16px 0}.sections>section{margin:0;min-width:0}.wide{grid-column:1/-1}.kb-layout{grid-template-columns:minmax(260px,1fr) minmax(0,2fr)}}
.sub,.empty,.legend{color:var(--text-secondary)}.empty{font-style:italic}
.n{display:inline-flex;align-items:center;height:20px;padding:0 8px;margin-left:8px;border:1px solid var(--border);
border-radius:999px;background:var(--tint);color:var(--text-secondary);font-size:12px;font-weight:500;vertical-align:1px}
td .n,th .n{display:block;height:auto;padding:0;margin:0;border:0;background:none;font-size:12px;font-weight:400}
.chg{margin-left:4px;font-weight:600}.chg.better{color:var(--series-3)}.chg.worse{color:var(--warn)}
.tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:16px}
.tile{background:var(--surface-1);border:1px solid var(--border);border-radius:12px;box-shadow:var(--shadow);padding:16px 18px}
.tl{color:var(--text-secondary);font-size:12px;font-weight:500}
.tv{font-size:24px;font-weight:600;margin:6px 0 2px;font-variant-numeric:tabular-nums;letter-spacing:-.01em}
.ts{color:var(--muted);font-size:12px}
.chart{width:100%;max-width:722px;height:auto;display:block}.chart text{font:12px system-ui,-apple-system,"Segoe UI",sans-serif}
.lbl,.val{fill:var(--text-primary)}.tick{fill:var(--muted);font-variant-numeric:tabular-nums}
.grid{stroke:var(--grid);stroke-width:1;stroke-dasharray:3 3}.axis{stroke:var(--axis);stroke-width:1}
.s1{fill:var(--series-1)}.s2{fill:var(--series-2)}.s3{fill:var(--series-3)}.track{fill:var(--track)}
.inside{fill:#fff;font-weight:600}.hit{fill:transparent}.mark:hover path,.mark:hover rect:not(.hit){opacity:.8}
.legend span{margin-right:14px;white-space:nowrap}
.rule-mark{stroke:var(--series-2);stroke-width:2;stroke-dasharray:4 3}
.sw{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:6px;vertical-align:-1px}
i.s1{background:var(--series-1)}i.s2{background:var(--series-2)}i.s3{background:var(--series-3)}
.pair{display:grid;grid-template-columns:1fr 1fr;gap:16px;max-width:722px}@media (max-width:640px){.pair{grid-template-columns:1fr}}
table{border-collapse:separate;border-spacing:0;width:100%;margin:8px 0;font-size:13px;border:1px solid var(--border);
border-radius:10px;overflow:hidden}
th,td{text-align:left;padding:8px 12px;border-bottom:1px solid var(--grid);overflow-wrap:anywhere}
th{background:var(--tint);color:var(--text-secondary);font-weight:500;border-bottom-color:var(--border)}
tbody tr:last-child td{border-bottom:0}tbody tr:hover td{background:var(--tint)}
td.num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap;overflow-wrap:normal}
details{margin:6px 0}summary{cursor:pointer}section>details details{margin:10px 0}
section>details details>summary{display:inline-flex;align-items:center;gap:6px;box-sizing:border-box;height:28px;padding:0 10px;
border:1px solid var(--border);border-radius:8px;background:var(--surface-1);color:var(--text-secondary);font-size:12px;
font-weight:500;list-style:none}
section>details details>summary::-webkit-details-marker{display:none}
section>details details>summary::before{content:"";width:5px;height:5px;border-right:1.5px solid currentColor;
border-bottom:1.5px solid currentColor;transform:rotate(-45deg)}
section>details details[open]>summary::before{transform:translateY(-2px) rotate(45deg)}
section>details details>summary:hover{background:var(--hover);color:var(--text-primary)}
h4{font-size:13px;margin:10px 0 4px;color:var(--text-secondary)}
.repos{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,440px),1fr));gap:16px;margin-top:12px}
.repo{border:1px solid var(--border);border-radius:10px;padding:14px 16px 16px;background:var(--tint)}
.repo-head{display:flex;flex-wrap:wrap;align-items:center;gap:8px}.repo-head h3{margin:0 auto 0 0}
ul.q,ol.q{list-style:none;margin:0;padding:0;border:1px solid var(--border);border-radius:8px;background:var(--surface-1);counter-reset:q}
.q li{display:flex;align-items:center;flex-wrap:wrap;gap:4px 10px;padding:9px 12px;border-bottom:1px solid var(--grid);overflow-wrap:anywhere}
.q li:last-child{border-bottom:0}
.qb{font-weight:600}
.when{margin-left:auto;font-size:12px;color:var(--text-secondary);white-space:nowrap;font-variant-numeric:tabular-nums}
ol.q li::before{counter-increment:q;content:counter(q);display:inline-grid;place-items:center;width:20px;height:20px;border-radius:50%;
background:var(--tint);border:1px solid var(--border);font-size:12px;font-weight:600;color:var(--text-secondary)}
.why{flex-basis:100%;color:var(--text-secondary);font-size:13px}
.badge{display:inline-flex;align-items:center;gap:6px;height:22px;padding:0 9px;border-radius:999px;border:1px solid var(--border);
background:var(--surface-1);font-size:12px;font-weight:500;color:var(--text-secondary);white-space:nowrap}
.badge.run{color:var(--text-primary)}
.badge.warn{border-color:color-mix(in srgb,var(--series-2) 40%,transparent);background:color-mix(in srgb,var(--series-2) 12%,var(--surface-1));
color:var(--warn)}
.dot{width:7px;height:7px;border-radius:50%;background:var(--series-3);animation:pulse 2s ease-out infinite}
@keyframes pulse{0%{box-shadow:0 0 0 0 color-mix(in srgb,var(--series-3) 55%,transparent)}100%{box-shadow:0 0 0 6px transparent}}
@media (prefers-reduced-motion:reduce){.dot{animation:none}}
.decide{display:inline-block;padding:0 9px;border:1px solid color-mix(in srgb,var(--series-2) 40%,transparent);border-radius:999px;
background:color-mix(in srgb,var(--series-2) 12%,var(--surface-1));color:var(--warn);font-size:12px;font-weight:500;line-height:20px}
.tasks{list-style:none;margin:0;padding:0}.tasks .tasks{margin:6px 0 0 18px}
.task{padding:8px 0;border-bottom:1px solid var(--grid);overflow-wrap:anywhere}.task:last-child{border-bottom:0}
.task-row{display:flex;flex-wrap:wrap;align-items:center;gap:4px 8px}
.task-num{font-size:12px;font-variant-numeric:tabular-nums;color:var(--text-secondary)}
.task-title{font-weight:600;color:var(--text-primary)}
.task-kids{font-size:12px;color:var(--text-secondary)}
.theme-label{display:inline-flex;align-items:center;height:20px;padding:0 8px;border-radius:999px;font-size:12px;
font-weight:500;white-space:nowrap;color:var(--text-secondary);background:var(--tint)}
.tc-blue{color:var(--theme-blue);background:color-mix(in srgb,var(--theme-blue) 14%,var(--surface-1))}
.tc-teal{color:var(--theme-teal);background:color-mix(in srgb,var(--theme-teal) 14%,var(--surface-1))}
.tc-green{color:var(--theme-green);background:color-mix(in srgb,var(--theme-green) 14%,var(--surface-1))}
.tc-amber{color:var(--theme-amber);background:color-mix(in srgb,var(--theme-amber) 14%,var(--surface-1))}
.tc-orange{color:var(--theme-orange);background:color-mix(in srgb,var(--theme-orange) 14%,var(--surface-1))}
.tc-red{color:var(--theme-red);background:color-mix(in srgb,var(--theme-red) 14%,var(--surface-1))}
.tc-pink{color:var(--theme-pink);background:color-mix(in srgb,var(--theme-pink) 14%,var(--surface-1))}
.tc-violet{color:var(--theme-violet);background:color-mix(in srgb,var(--theme-violet) 14%,var(--surface-1))}
.board-now,.board-next{list-style:none;margin:0;padding:0}
.board-now{display:grid;grid-template-columns:repeat(auto-fill,minmax(min(100%,280px),1fr));gap:12px}
.now-card{display:flex;flex-direction:column;gap:8px;padding:12px 14px;border:1px solid var(--border);border-radius:10px;
background:var(--surface-1);box-shadow:var(--shadow);overflow-wrap:anywhere}
.nc-blue{background:color-mix(in srgb,var(--theme-blue) 14%,var(--surface-1))}
.nc-teal{background:color-mix(in srgb,var(--theme-teal) 14%,var(--surface-1))}
.nc-green{background:color-mix(in srgb,var(--theme-green) 14%,var(--surface-1))}
.nc-amber{background:color-mix(in srgb,var(--theme-amber) 14%,var(--surface-1))}
.nc-orange{background:color-mix(in srgb,var(--theme-orange) 14%,var(--surface-1))}
.nc-red{background:color-mix(in srgb,var(--theme-red) 14%,var(--surface-1))}
.nc-pink{background:color-mix(in srgb,var(--theme-pink) 14%,var(--surface-1))}
.nc-violet{background:color-mix(in srgb,var(--theme-violet) 14%,var(--surface-1))}
.now-card[hidden],.next-item[hidden],.legend-item[hidden]{display:none}
.nc-progress{display:flex;flex-direction:column;gap:4px}
.nc-progress progress{width:100%;height:6px;accent-color:var(--text-secondary)}
.nc-parts{font-size:12px;color:var(--text-secondary)}
.board-next{border:1px solid var(--border);border-radius:8px;background:var(--surface-1)}
.next-item{padding:8px 12px;border-bottom:1px solid var(--grid);overflow-wrap:anywhere}.next-item:last-child{border-bottom:0}
.card-epic{font-size:12px;color:var(--text-secondary)}
.theme-legend{display:flex;flex-wrap:wrap;gap:6px 16px;list-style:none;margin:0 0 12px;padding:0}
.legend-item{display:inline-flex;align-items:center;gap:6px;font-size:12px;color:var(--text-secondary)}
.legend-dot{width:10px;height:10px;border-radius:50%;background:var(--muted)}
.done-filters{display:flex;flex-wrap:wrap;align-items:center;gap:8px 16px;margin:0 0 12px}
#status-filter{display:inline-flex;gap:4px}#status-filter[hidden]{display:none}
#status-filter button{box-sizing:border-box;height:32px;padding:0 12px;border:1px solid var(--border);border-radius:8px;
background:var(--surface-1);box-shadow:var(--shadow);font-weight:500;cursor:pointer}
#status-filter button[aria-pressed="true"]{background:var(--active)}
.repo-filter{display:inline-flex;align-items:center;gap:8px;color:var(--text-secondary)}.repo-filter[hidden]{display:none}
#filter-none{margin:0 0 12px;color:var(--text-secondary);font-style:italic}#filter-none[hidden]{display:none}
.done-entry[hidden]{display:none}
.task-row time{margin-left:auto;font-size:12px;color:var(--text-secondary);font-variant-numeric:tabular-nums;white-space:nowrap}
.done-desc{margin:4px 0 0;font-size:13px;color:var(--text-secondary);overflow-wrap:anywhere}
.done-dropped{color:var(--text-secondary)}
.done-dropped>.task-row .task-title{text-decoration:line-through;color:var(--text-secondary)}
.done-file{font-size:12px;color:var(--text-secondary)}
#kb-count{margin:0 0 12px;color:var(--text-secondary)}
#kb-list{list-style:none;margin:0;padding:0;border:1px solid var(--border);border-radius:8px;background:var(--surface-1)}
.kb-item{display:flex;flex-wrap:wrap;align-items:center;gap:4px 8px;padding:9px 12px;border-bottom:1px solid var(--grid);overflow-wrap:anywhere}
.kb-item:last-child{border-bottom:0}
.kb-item>a{font-weight:600;color:var(--text-primary);flex-basis:100%}
.kb-item.kb-problem{border-left:3px solid color-mix(in srgb,var(--series-2) 60%,transparent)}
.kb-date,.kb-path{font-size:12px;color:var(--text-secondary);font-variant-numeric:tabular-nums}
.kb-q{flex-basis:100%;font-size:13px;color:var(--text-secondary)}
.kb-tag{display:inline-flex;align-items:center;height:20px;padding:0 8px;border:1px solid var(--border);border-radius:999px;
background:var(--tint);color:var(--text-secondary);font-size:12px}
.kb-problems{flex-basis:100%;margin:2px 0 0;padding-left:18px;font-size:12px;color:var(--warn)}
#kb-pane{min-width:0;border:1px solid var(--border);border-radius:8px;background:var(--surface-1);padding:14px 18px}
.kb-article{display:none;overflow-wrap:anywhere}
.kb-article:target{display:block}
#kb-pane:not(:has(.kb-article:target)) .kb-article:first-child{display:block}
.kb-title{margin:4px 0 8px}
.kb-meta{display:flex;flex-wrap:wrap;align-items:center;gap:6px 8px;margin-bottom:8px}
.kb-question{margin:8px 0 12px;padding:8px 12px;border:1px solid var(--border);border-left:3px solid var(--accent,var(--series-1));
border-radius:6px;background:var(--tint)}
.kb-article pre{overflow-x:auto;padding:8px 12px;border-radius:6px;background:var(--tint)}
.kb-article table{width:auto}
.kb-figure{margin:12px 0}.kb-figure svg{display:block;max-width:100%;height:auto}
.kb-figure figcaption{margin-top:4px;font-size:12px;color:var(--text-secondary)}
@media (forced-colors:active){.s1,.s2,.s3{fill:CanvasText}nav a{color:LinkText}}
"""


# The file's CSP: nothing but inline styles and data: images. served_page adds a nonce'd script and the page's
# own server (connect-src 'self').
CSP = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'"
CSP_META = '<meta http-equiv="Content-Security-Policy" content="%s">' % CSP
FILE_NOTE = "Opened as a file: run raptor-stats to refresh."
SAFE = re.compile(r"[A-Za-z0-9_-]{16,}")  # what secrets.token_urlsafe makes


class Page:
    """A page of the app: its id and title, its sidebar category, its file next to --out (None for the first
    page, which is --out itself), render(db, dbpath), which returns its Sections in order, and an optional intro
    (HTML above its sections)."""

    def __init__(self, id, title, category, file, render, intro=""):
        self.id, self.title, self.category, self.file, self.render, self.intro = id, title, category, file, render, intro


def p_queue_now(db, dbpath):
    return [s_queue_now()]


def p_queue_stats(db, dbpath):
    m = metrics(db)
    return [s_headline(m), s_rework(db, m), s_review_value(db, m), s_milestones(db), s_tokens(db), s_timeline(db),
            s_repos(db), s_data(db, dbpath)]


def kb_meta(a):
    """An article's date and tag chips (its fields are already escaped)."""
    bits = ['<span class="kb-date">%s</span>' % a.date_shown] if a.date_shown else []
    bits += ['<span class="kb-tag">%s</span>' % t for t in a.tags]
    return bits


def kb_problems(a):
    if not a.problems:
        return "", ""
    n = len(a.problems)
    return ('<span class="badge warn">%d problem%s</span>' % (n, "" if n == 1 else "s"),
            '<ul class="kb-problems">%s</ul>' % "".join("<li>%s</li>" % pr for pr in a.problems))


def kb_item(a):
    badge, plist = kb_problems(a)
    q = '<span class="kb-q">Q: %s</span>' % a.question if a.question else ""
    return ('<li class="kb-item%s" data-kb-title="%s" data-kb-question="%s" data-kb-tags="%s"><a href="#%s">%s</a>%s%s%s%s</li>'
            % (" kb-problem" if a.problems else "", a.title, a.question, ", ".join(a.tags), kb.article_id(a.slug),
               a.title, "".join(kb_meta(a)), badge, q, plist))


def kb_article(a):
    _, plist = kb_problems(a)
    q = '<div class="kb-question">%s</div>' % a.question if a.question else ""
    return ('<article class="kb-article" id="%s"><span class="kb-path">%s</span><h2 class="kb-title">%s</h2>'
            '<div class="kb-meta">%s</div>%s%s%s</article>'
            % (kb.article_id(a.slug), a.path, a.title, "".join(kb_meta(a)), plist, q, a.html))


def p_kb(db, dbpath, kb_dir=None):
    folder = kb.find_kb_dir(kb_dir)
    articles = None
    if folder is None:
        msg = "Can't find the KB folder: give --kb-dir or set CLAUDERAPTOR_KB_DIR."
    elif not os.path.isdir(folder):
        msg = "No KB folder at %s: give --kb-dir or set CLAUDERAPTOR_KB_DIR." % e(folder)
    else:
        try:
            articles = kb.load_articles(folder)
        except OSError as err:
            msg = "Can't read the KB folder %s: %s." % (e(folder), e(err.strerror or err))
        else:
            msg = "No articles in %s yet." % e(folder)
    if not articles:
        return [section("Articles", '<p class="empty">%s</p>' % msg, "kb")]
    n = len(articles)
    return [section("Articles",
                    '<p id="kb-count">%d article%s, newest first</p><div class="kb-layout"><ol id="kb-list">%s</ol>'
                    '<div id="kb-pane">%s</div></div>'
                    % (n, "" if n == 1 else "s", "".join(kb_item(a) for a in articles),
                       "".join(kb_article(a) for a in articles)), "kb")]


def part_progress(story):
    """(a, b, next_part) of a story's direct parts that are not dropped: b of them, a with status done, and the first
    that isn't done (stored order), None when all are done or there are none."""
    parts = [p for p in story.get("stories") or [] if p["status"] != "dropped"]
    nxt = next((p for p in parts if p["status"] != "done"), None)
    return sum(p["status"] == "done" for p in parts), len(parts), nxt


NO_REPO = "(no repo)"  # data-repo and the repo filter's value for an epic with no repo; REPO_RE never allows it


def board_head(st, repo, colours, epic):
    """The label, number and title of a board story, then the epic's name when `epic` is set (several epics)."""
    return "".join((theme_label(repo, st.get("theme"), colours),
                    '<span class="task-num">%s</span>' % e(st["number"]) if st.get("number") else "",
                    '<span class="task-title">%s</span>' % e(st["title"]),
                    '<span class="card-epic">%s</span>' % e(epic) if epic is not None else ""))


def now_card(st, repo, colours, epic=None):
    """The card of an in-progress top-level story of an epic with that repo: tinted by its theme's colour, with the
    progress of its parts when it has any."""
    c = colours.get((repo, st.get("theme"))) if st.get("theme") is not None else None
    a, b, nxt = part_progress(st)
    prog = ""
    if b:
        prog = ('<div class="nc-progress"><progress value="%d" max="%d"></progress><span class="nc-parts">%s</span></div>'
                % (a, b, "%d/%d parts · all done" % (a, b) if nxt is None else
                   "%d/%d parts · next: %s" % (a, b, " ".join(x for x in (e(nxt.get("number") or ""), e(nxt["title"])) if x))))
    return ('<li class="now-card%s" data-repo="%s"><div class="task-row">%s</div>%s</li>'
            % (" nc-" + c if c in tasks.THEME_COLOURS else "", e(NO_REPO if repo is None else repo),
               board_head(st, repo, colours, epic), prog))


def next_item(st, repo, colours, epic=None):
    """The line of an idea (top-level story) of an epic with that repo, with a/b parts when it has parts."""
    a, b, _ = part_progress(st)
    return ('<li class="next-item" data-repo="%s"><div class="task-row">%s%s</div></li>'
            % (e(NO_REPO if repo is None else repo), board_head(st, repo, colours, epic),
               '<span class="task-kids">%d/%d parts</span>' % (a, b) if b else ""))


def theme_legend(board, colours):
    """The legend of the (repo, theme) pairs of the board stories ([(repo, story)]): sorted by theme, then repo, the "no
    theme" ones last. "repo · theme" when the themes come from two or more repo groups, else the theme alone."""
    themed = sorted({(repo, st["theme"]) for repo, st in board if st.get("theme") is not None},
                    key=lambda p: (p[1], p[0] is not None, p[0] or ""))
    bare = sorted({repo for repo, st in board if st.get("theme") is None}, key=lambda r: (r is not None, r or ""))
    prefixed = len({r for r, _ in themed}) >= 2
    if not prefixed:
        bare = bare[:1]  # the items would read alike: one "no theme" item (with the first repo's data-repo)
    items = []
    for repo, theme in themed + [(r, None) for r in bare]:
        c = colours.get((repo, theme)) if theme is not None else None
        text = ("no theme" if theme is None else e(theme))
        if prefixed:
            text = "%s · %s" % ("no repo" if repo is None else e(repo), text)
        items.append('<li class="legend-item" data-repo="%s"><span class="legend-dot"%s></span>%s</li>'
                     % (e(NO_REPO if repo is None else repo),
                        ' style="background:var(--theme-%s)"' % c if c in tasks.THEME_COLOURS else "", text))
    return '<ul class="theme-legend">%s</ul>' % "".join(items)


def p_tasks(db, dbpath):
    """The Tasks board: the in-progress top-level stories as cards (Now) and the ideas as lines (Next), by theme.
    Never fails: a missing or unreadable store, or one with no epics, gives only the Task store note."""
    notes, epics, colours = [], [], {}
    store = tasks.default_db()
    if not os.path.exists(store):
        notes.append("no task store yet at %s: start one with tasks.py add-epic &lt;name&gt;, or restore tasks.json "
                     "with tasks.py import" % e(store))
    else:
        try:
            epics, colours = tasks.load(store), tasks.load_theme_colours(store)
        except sqlite3.Error as err:
            notes.append("can't read the task store %s: %s" % (e(store), e(err)))
        else:
            if not epics:
                notes.append("no epics yet: add one with tasks.py add-epic &lt;name&gt;")
    if notes:
        return [section("Task store", "".join('<p class="empty">%s</p>' % n for n in notes), "task-store")]
    now = [(ep, st) for ep in epics for st in ep["stories"] if st["status"] == "in progress"]
    nxt = [(ep, st) for ep in epics for st in ep["stories"] if st["status"] == "idea"]
    secs = []
    several = sum(bool(ep["stories"]) for ep in epics) >= 2
    name = lambda ep: ep["name"] if several else None
    if now or nxt:
        legend = theme_legend([(ep.get("repo"), st) for ep, st in now + nxt], colours)
        secs.append(section("Overview", legend + repo_filter(epics) + '<p id="filter-none" hidden>Nothing matches these filters.</p>',
                            "overview", wide=True))
    secs.append(section("Now", '<ul class="board-now">%s</ul>' % "".join(now_card(st, ep.get("repo"), colours, name(ep)) for ep, st in now)
                        if now else '<p class="empty">Nothing in progress.</p>', "now", wide=True))
    secs.append(section("Next", '<ul class="board-next">%s</ul>' % "".join(next_item(st, ep.get("repo"), colours, name(ep)) for ep, st in nxt)
                        if nxt else '<p class="empty">No ideas yet.</p>', "next", wide=True))
    return secs


def theme_label(repo, theme, colours):
    """The "repo · theme" label of a story: coloured by colours ({(repo, theme): name}, tasks.load_theme_colours()),
    grey with no theme, no entry or a name that isn't a palette colour. No repo reads "no repo", no theme "no theme"."""
    c = colours.get((repo, theme)) if theme is not None else None
    return '<span class="theme-label%s">%s · %s</span>' % (
        " tc-" + c if c in tasks.THEME_COLOURS else "", "no repo" if repo is None else e(repo),
        "no theme" if theme is None else e(theme))


def repo_filter(epics):
    """The repo filter, hidden in the file (the served script shows it): All repos, the repo of every epic sorted by
    name, then "no repo" when an epic has none. It filters the `main [data-repo]` elements."""
    repos = sorted({ep.get("repo") for ep in epics if ep.get("repo") is not None})
    opts = ['<option value="">All repos</option>'] + ['<option value="%s">%s</option>' % (e(r), e(r)) for r in repos]
    if any(ep.get("repo") is None for ep in epics):
        opts.append('<option value="%s">no repo</option>' % e(NO_REPO))
    return ('<label class="repo-filter" id="repo-filter-label" hidden>Repo <span class="select">'
            '<select id="repo-filter">%s</select>%s</span></label>' % ("".join(opts), CHEV))


def local_day(raw):
    """The local date (YYYY-MM-DD) of a UTC timestamp, or None when it doesn't match tasks.DATE_RE, doesn't exist on the
    calendar (2026-02-30), or can't be shown in the local time zone (year 0001, or 9999-12-31 east of UTC)."""
    if not isinstance(raw, str) or not tasks.DATE_RE.fullmatch(raw):
        return None
    try:
        return datetime.datetime.fromtimestamp(stats.epoch(raw)).strftime("%Y-%m-%d")
    except (ValueError, OverflowError, OSError):
        return None


def real_date(raw):
    """True for a timestamp with a local date to show; the sort and the display both go by this."""
    return local_day(raw) is not None


def shown_date(raw):
    """<time> with the local date of a UTC timestamp; "" when it has none (see local_day)."""
    day = local_day(raw)
    return "" if day is None else '<time datetime="%s">%s</time>' % (e(raw), day)


def done_part(st):
    """A part of a done story, at any depth: number, title and status badge, then its own parts."""
    kids = st.get("stories") or []
    row = ('<span class="task-num">%s</span>' % e(st["number"]) if st.get("number") else "",
           '<span class="task-title">%s</span>' % e(st["title"]),
           '<span class="badge%s">%s</span>' % (" run" if st["status"] == "in progress" else "", e(st["status"])))
    return ('<li class="task%s"><div class="task-row">%s</div>%s</li>'
            % (" done-dropped" if st["status"] == "dropped" else "", "".join(row),
               '<ul class="tasks">%s</ul>' % "".join(done_part(k) for k in kids) if kids else ""))


def done_entry(st, repo, colours):
    """A done or dropped top-level story of an epic with that repo: its row, description, parts and (folded) files."""
    parts, files = st.get("stories") or [], st.get("files") or []
    row = ('<span class="task-num">%s</span>' % e(st["number"]) if st.get("number") else "",
           '<span class="task-title">%s</span>' % e(st["title"]), theme_label(repo, st.get("theme"), colours),
           shown_date(st.get("status_changed")))
    return ('<li class="task done-entry%s" data-status="%s" data-repo="%s"><div class="task-row">%s</div>%s%s%s</li>'
            % (" done-dropped" if st["status"] == "dropped" else "", e(st["status"]), e(NO_REPO if repo is None else repo),
               "".join(row), '<p class="done-desc">%s</p>' % e(st["description"]) if st.get("description") else "",
               '<ul class="tasks">%s</ul>' % "".join(done_part(k) for k in parts) if parts else "",
               '<details><summary>Files (%d)</summary><ul class="tasks">%s</ul></details>'
               % (len(files), "".join('<li class="done-file">%s</li>' % e(f) for f in files)) if files else ""))


def p_done(db, dbpath):
    """The done and dropped top-level stories of every epic, newest status change first, then the undated ones in stored
    order. Never fails: no store or nothing done shows one line, an unreadable store says why."""
    store, epics, colours = tasks.default_db(), [], {}
    if os.path.exists(store):
        try:
            epics, colours = tasks.load(store), tasks.load_theme_colours(store)
        except sqlite3.Error as err:
            return [section("Done and dropped", '<p class="empty">can\'t read the task store %s: %s</p>' % (e(store), e(err)),
                            "done", wide=True)]
    found = [(ep.get("repo"), st) for ep in epics for st in ep["stories"] if st["status"] in ("done", "dropped")]
    if not found:
        return [section("Done and dropped", '<p class="empty">Nothing done or dropped yet.</p>', "done", wide=True)]

    def dated(item):
        d = item[1].get("status_changed")
        return real_date(d)
    newest = sorted((x for x in found if dated(x)), key=lambda x: x[1]["status_changed"], reverse=True)  # stable
    body = ('<div class="done-filters"><div id="status-filter" role="group" aria-label="Status" hidden>'
            '<button type="button" data-show="" aria-pressed="true">All</button>'
            '<button type="button" data-show="done" aria-pressed="false">Done</button>'
            '<button type="button" data-show="dropped" aria-pressed="false">Dropped</button></div>%s</div>'
            '<p id="filter-none" hidden>Nothing matches these filters.</p><ul class="tasks">%s</ul>'
            % (repo_filter(epics), "".join(done_entry(st, repo, colours) for repo, st in newest + [x for x in found if not dated(x)])))
    return [section("Done and dropped", body, "done", wide=True)]


STATS_INTRO = ('<h1>clauderaptor: how the PR queue is doing</h1><p class="sub">A round is one run of a branch through '
               'the queue. Shares show their n; below %d they say "not enough data".</p>' % MIN_N)
# The pages, in sidebar order. The first is written to --out and served at /; every other one is written to its
# file next to --out and served at /<file>.
PAGES = (
    Page("queue-now", "Queue now", "PR queue", None, p_queue_now),
    Page("queue-stats", "Queue stats", "PR queue", "queue-stats.html", p_queue_stats, STATS_INTRO),
    Page("tasks", "Tasks", "Work", "tasks.html", p_tasks),
    Page("done", "Done", "Work", "done.html", p_done),
    Page("kb", "KB", "Knowledge", "kb.html", p_kb),
)
APP = "clauderaptor stats"


def slug(v):
    return re.sub(r"[^a-z0-9]+", "-", v.lower()).strip("-")


def sidebar(built, current, first_file):
    """The sidebar: one <nav>, starting with the logo and the app's name; then each category and page a <details open>
    (data-nav is the key the served script remembers it by). A page's <summary> holds its icon, its link and, when
    it lists sections, a fold chevron, the icon and the chevron outside the link. A page's link, and a link to another page's section, carry data-page (served_page points
    them at the server); links to the current page's own sections are #<id>. A page with one section lists none."""
    def file_of(p):
        return first_file if p is PAGES[0] else p.file

    cats = []
    for p, secs in built:
        if not cats or cats[-1][0] != p.category:
            cats.append((p.category, []))
        cats[-1][1].append((p, secs))
    out = ['<nav aria-label="Pages"><img class="logo" src="%s" alt=""><div class="brand">clauderaptor<span>stats</span></div>'
           % png_data("logo.png")]
    for cat, pages in cats:
        out.append('<details open data-nav="cat-%s"><summary>%s%s</summary><ul>' % (e(slug(cat)), e(cat), CHEV))
        for p, secs in pages:
            cur = ' aria-current="page"' if p is current else ""
            out.append('<li><details open data-nav="page-%s"><summary>%s<a href="%s" data-page="%s"%s>%s</a>%s</summary>'
                       % (e(p.id), PAGE_ICONS.get(p.id, ICON_PAGE), e(file_of(p)), e(p.id), cur, e(p.title),
                          CHEV if len(secs) > 1 else ""))
            if len(secs) > 1:
                links = []
                for sec in secs:
                    if p is current:
                        links.append('<li><a href="#%s">%s</a></li>' % (e(sec.sid), e(sec.title)))
                    else:
                        links.append('<li><a href="%s#%s" data-page="%s">%s</a></li>'
                                     % (e(file_of(p)), e(sec.sid), e(p.id), e(sec.title)))
                out.append("<ul>%s</ul>" % "".join(links))
            out.append("</details></li>")
        out.append("</ul></details>")
    out.append("</nav>")
    return "".join(out)


def render_pages(dbpath, out, kb_dir=None):
    """{path: html} of every page in PAGES: the first at out, the others next to it."""
    db = Db(dbpath)
    built = [(p, p.render(db, dbpath, kb_dir) if p.id == "kb" else p.render(db, dbpath)) for p in PAGES]
    first_file = urllib.parse.quote(os.path.basename(out))
    # Refresh and the theme picker stay hidden in the file (no script there); the served page's script shows them.
    tools = ('<div class="tools"><span class="sub">Last ingested: %s.</span><span class="sub" id="refresh-note">%s</span>'
             '<label class="palette" id="palette-picker" hidden>Theme <span class="select"><select id="palette">'
             '<option value="">Default</option><option value="iris">Iris</option></select>%s</span></label>'
             '<button id="refresh" type="button" hidden>%sRefresh</button></div>'
             % (e(last_ingested(db, dbpath)), e(FILE_NOTE), CHEV, ICON_REFRESH))
    pages = {}
    for p, secs in built:
        path = out if p is PAGES[0] else os.path.join(os.path.dirname(out), p.file)
        pages[path] = (
            '<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">%s'
            '<link rel="icon" type="image/png" href="%s">'
            '<title>%s · %s</title><style>%s</style></head><body class="viz-root"><div class="shell">%s<div class="col">'
            '<header><div class="crumb"><span>%s</span>%s<b>%s</b></div>%s</header>'
            '<main>%s<div class="sections">%s</div></main></div></div></body></html>\n'
            % (CSP_META, png_data("icon.png"), e(p.title), e(APP), CSS, sidebar(built, p, first_file),
               e(p.category), SLASH, e(p.title), tools, p.intro, "".join(secs)))
    return pages


def csp_served(nonce):
    return CSP + "; script-src 'nonce-%s'; connect-src 'self'" % nonce


# The served page's script: shows the button, POSTs /refresh (then reloads, or says why not) and a heartbeat
# every 60 s, so serve.py stays up while the window is open. Messages go in as text, never as HTML.
# Before that (so it works without the button): it keeps the collapsed sections' ids in sessionStorage across
# Refresh and pages (a page's save replaces only its own sections' ids and keeps the other pages'), the folded
# sidebar <details> (by their data-nav keys) in sessionStorage across pages and Refresh, and
# the theme (Default or Iris) in a cookie: serve.py takes a new port each run, and localStorage is per port, a
# cookie on 127.0.0.1 isn't, so the theme survives a new raptor-stats run. A stored string is only compared with
# the page's own ids and keys and with "iris"; it never goes into HTML or a selector. Storage errors leave the page
# working, unsaved. It also filters the Done page: the status buttons and the repo select (shown here, hidden in the
# file) set `hidden` on every `main [data-repo]` element that doesn't match (data-status is compared only when the
# element has one) and show "Nothing matches" when none is left; the repo choice is kept in sessionStorage and
# restored only when it equals one of the select's option values.
SCRIPT = """(function () {
  var T = %s, b = document.getElementById("refresh"), n = document.getElementById("refresh-note");
  var CK = "clauderaptor-stats-collapsed", PK = "clauderaptor-stats-palette", root = document.documentElement;
  var ds = document.querySelectorAll("section > details"), i, shut = [];
  try {
    shut = JSON.parse(sessionStorage.getItem(CK) || "[]");
    if (!Array.isArray(shut)) shut = [];
  } catch (x) { shut = []; }
  function save() {
    var c = [], here = [];
    for (var j = 0; j < ds.length; j++) {
      here.push(ds[j].parentNode.id);
      if (!ds[j].open) c.push(ds[j].parentNode.id);
    }
    for (j = 0; j < shut.length; j++) if (typeof shut[j] === "string" && here.indexOf(shut[j]) < 0) c.push(shut[j]);
    try { sessionStorage.setItem(CK, JSON.stringify(c)); } catch (x) {}
  }
  for (i = 0; i < ds.length; i++) {
    if (shut.indexOf(ds[i].parentNode.id) >= 0) ds[i].open = false;
    ds[i].addEventListener("toggle", save);
  }
  var SK = "clauderaptor-stats-sidebar", nd = document.querySelectorAll("nav details[data-nav]"), fold = [];
  try {
    fold = JSON.parse(sessionStorage.getItem(SK) || "[]");
    if (!Array.isArray(fold)) fold = [];
  } catch (x) { fold = []; }
  function saveNav() {
    var c = [];
    for (var j = 0; j < nd.length; j++) if (!nd[j].open) c.push(nd[j].getAttribute("data-nav"));
    try { sessionStorage.setItem(SK, JSON.stringify(c)); } catch (x) {}
  }
  for (i = 0; i < nd.length; i++) {
    if (fold.indexOf(nd[i].getAttribute("data-nav")) >= 0) nd[i].open = false;
    nd[i].addEventListener("toggle", saveNav);
  }
  function palette(v) {
    if (v === "iris") root.setAttribute("data-palette", "iris"); else root.removeAttribute("data-palette");
  }
  var pv = "", ps = document.getElementById("palette"), pw = document.getElementById("palette-picker");
  try {
    var cs = document.cookie.split(";");
    for (i = 0; i < cs.length; i++) if (cs[i].trim() === PK + "=iris") pv = "iris";
  } catch (x) { pv = ""; }
  palette(pv);
  if (ps && pw) {
    ps.value = pv;
    pw.hidden = false;
    ps.addEventListener("change", function () {
      var v = ps.value === "iris" ? "iris" : "";
      palette(v);
      try { document.cookie = PK + "=" + (v ? "iris; max-age=31536000" : "; max-age=0") + "; path=/; SameSite=Strict"; } catch (x) {}
    });
  }
  var RK = "clauderaptor-stats-repo", rs = document.getElementById("repo-filter"), sf = document.getElementById("status-filter");
  if (rs) {
    var rl = document.getElementById("repo-filter-label"), nn = document.getElementById("filter-none"), sv = "", want = "", found = false;
    var sb = sf ? sf.getElementsByTagName("button") : [];
    var filter = function () {
      var els = document.querySelectorAll("main [data-repo]"), shown = 0, k, hide, st;
      for (k = 0; k < els.length; k++) {
        st = els[k].getAttribute("data-status");
        hide = (rs.value !== "" && els[k].getAttribute("data-repo") !== rs.value) || (st !== null && sv !== "" && st !== sv);
        els[k].hidden = hide;
        if (!hide) shown++;
      }
      if (nn) nn.hidden = shown > 0;
    };
    try { want = sessionStorage.getItem(RK) || ""; } catch (x) { want = ""; }
    for (i = 0; i < rs.options.length; i++) if (rs.options[i].value === want) found = true;
    rs.value = found ? want : "";
    rs.addEventListener("change", function () {
      try { sessionStorage.setItem(RK, rs.value); } catch (x) {}
      filter();
    });
    for (i = 0; i < sb.length; i++) sb[i].addEventListener("click", function () {
      sv = this.getAttribute("data-show");
      for (var j = 0; j < sb.length; j++) sb[j].setAttribute("aria-pressed", sb[j] === this ? "true" : "false");
      filter();
    });
    if (sf) sf.hidden = false;
    if (rl) rl.hidden = false;
    filter();
  }
  if (!b || !n) return;
  if (/[?&]k=/.test(location.search)) history.replaceState(null, "", "/?t=" + T);
  function post(p) { return fetch(p, {method: "POST", headers: {"X-Raptor-Token": T}, cache: "no-store"}); }
  function say(s) { n.textContent = s; }
  b.hidden = false;
  say("");
  b.addEventListener("click", function () {
    b.disabled = true;
    say("Refreshing\u2026");
    post("/refresh").then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (j) {
        if (r.ok && j.ok) { location.reload(); return; }
        say("Refresh failed: " + (j.error || "HTTP " + r.status));
        b.disabled = false;
      });
    }, function () {
      say("The local server has stopped: run raptor-stats again.");
      b.disabled = false;
    });
  });
  setInterval(function () { post("/heartbeat").catch(function () {}); }, 60000);
})();"""


# A link to a page (and to another page's section) in the sidebar: served_page points it at the server.
PAGE_LINK = re.compile(r'<a href="[^"#]*(#[a-z0-9-]+)?" data-page="([a-z-]+)"')


def served_link(m, token):
    p = next((p for p in PAGES if p.id == m.group(2)), None)
    if p is None:
        return m.group(0)
    return '<a href="/%s?t=%s%s" data-page="%s"' % ("" if p is PAGES[0] else p.file, token, m.group(1) or "", p.id)


def served_page(page, nonce, token):
    """A report page's file as serve.py serves it: the CSP with the nonce and connect-src 'self', the script,
    with that nonce and the token, and the links to the pages pointed at the server: /?t=<token> for the first
    page, /<file>?t=<token> for the others, #<id> kept (links that are only #<id> stay). ValueError if the page
    isn't a report page."""
    if not SAFE.fullmatch(nonce) or not SAFE.fullmatch(token):
        raise ValueError("a nonce and a token are token_urlsafe strings")
    if page.count(CSP_META) != 1 or "</body>" not in page:
        raise ValueError("not a report page")
    page = PAGE_LINK.sub(lambda m: served_link(m, token), page)  # token is SAFE: nothing to escape
    head, _, tail = page.rpartition("</body>")
    meta = '<meta http-equiv="Content-Security-Policy" content="%s">' % csp_served(nonce)  # no " in it: a nonce is SAFE
    return (head.replace(CSP_META, meta) + '<script nonce="%s">%s</script></body>' % (nonce, SCRIPT % ('"%s"' % token))
            + tail)


def refuse_work_tree(path):
    tree = stats.work_tree_of(path)
    if tree:
        die("refusing to write %s: it is inside the git work tree %s, and the stats never go into a repo. "
            "Use a path outside any checkout (--out or CLAUDERAPTOR_STATS_DIR)." % (path, tree))


def write_atomic(path, text):
    d = os.path.dirname(os.path.abspath(path))
    if not os.path.isdir(d):
        os.makedirs(d, mode=0o700)
        os.chmod(d, 0o700)
    fd, tmp = tempfile.mkstemp(dir=d, prefix=".report-", suffix=".tmp")  # 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


# --- --open: an Edge app window -------------------------------------------------------------------------------

def file_url(win):
    r"""A Windows path as a file URL: \\wsl.localhost\Ubuntu\home\a b.html -> file://wsl.localhost/Ubuntu/home/a%20b.html,
    C:\x\y.html -> file:///C:/x/y.html."""
    q = lambda p: urllib.parse.quote(p, safe="")  # noqa: E731
    if win.startswith("\\\\"):
        host, *rest = win[2:].split("\\")
        return "file://%s/%s" % (urllib.parse.quote(host, safe="$"), "/".join(q(p) for p in rest))
    m = re.match(r"^([A-Za-z]):\\(.*)$", win)
    if m:
        return "file:///%s:/%s" % (m.group(1), "/".join(q(p) for p in m.group(2).split("\\")))
    die("cannot make a file URL of the Windows path %r" % win)


def wslpath_w(wslpath, path):
    try:
        out = subprocess.run([wslpath, "-w", path], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as ex:
        die("wslpath -w %s failed: %s" % (path, ex))
    if not out:
        die("wslpath -w %s printed nothing" % path)
    return out


def windows_home(users_root, user):
    if user:
        home = os.path.join(users_root, user)
        if not os.path.isdir(os.path.join(home, *EDGE_FOLDER)):
            die("no Edge folder at %s" % os.path.join(home, *EDGE_FOLDER))
        return home
    try:
        names = sorted(os.listdir(users_root))
    except OSError:
        names = []
    found = [n for n in names if os.path.isdir(os.path.join(users_root, n, *EDGE_FOLDER))]
    if not found:
        die("cannot find your Windows user: no %s/<user>/%s; name it with --windows-user NAME"
            % (users_root, "/".join(EDGE_FOLDER)))
    if len(found) > 1:
        die("several Windows users have an Edge folder (%s); name yours with --windows-user NAME or "
            "CLAUDERAPTOR_WINDOWS_USER=NAME" % ", ".join(found))
    return os.path.join(users_root, found[0])


def find_edge():
    """(msedge.exe, wslpath, None) under WSL, else (None, None, what is missing)."""
    edge = os.environ.get("STATS_EDGE") or EDGE
    wslpath = shutil.which("wslpath")
    if not os.path.isfile(edge) or not wslpath:
        return None, None, "wslpath" if not wslpath else edge
    return edge, wslpath, None


def edge_profile(wslpath, user):
    """The app's Edge profile folder (made if missing), as a Windows path."""
    home = windows_home(os.environ.get("STATS_WINDOWS_USERS_DIR") or "/mnt/c/Users", user)
    prof = os.path.join(home, *PROFILE_FOLDER)
    os.makedirs(prof, exist_ok=True)
    return wslpath_w(wslpath, prof)


def launch_edge(edge, app_url, profile):
    """Edge with the URL as an app, in the background: this returns at once."""
    args = [edge, "--app=" + app_url, "--user-data-dir=" + profile, "--no-first-run", "--no-default-browser-check"]
    subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True, close_fds=True)


def open_in_edge(report, user):
    edge, wslpath, missing = find_edge()
    if missing:
        print("report: %s\nreport: open it in a browser (--open starts an Edge app window only under WSL: %s not "
              "found)" % (report, missing))
        return
    prof = edge_profile(wslpath, user)
    launch_edge(edge, file_url(wslpath_w(wslpath, os.path.abspath(report))), prof)
    print("report: %s, opening it in an Edge app window" % report)


def main(argv):
    ap = argparse.ArgumentParser(prog="report.py", description="The stats db as a local, static HTML report.")
    ap.add_argument("--db", default=None, help="the stats db (default: %s)" % stats.default_db())
    ap.add_argument("--out", default=None, help="the first page's HTML file (default: report.html next to the "
                    "default db); the other pages go next to it")
    ap.add_argument("--kb-dir", default=None, help="the KB articles' folder (default: $CLAUDERAPTOR_KB_DIR, else the "
                    "main checkout's kb/)")
    ap.add_argument("--open", action="store_true", help="then open it in an Edge app window (WSL)")
    ap.add_argument("--windows-user", default=os.environ.get("CLAUDERAPTOR_WINDOWS_USER") or None,
                    help="the Windows user whose Edge profile folder to use, when several have one")
    a = ap.parse_args(argv)
    os.umask(0o077)
    dbpath = a.db or stats.default_db()
    out = a.out or os.path.join(os.path.dirname(stats.default_db()), "report.html")
    for p in PAGES[1:]:
        if os.path.basename(out) == p.file:
            die("--out can't be named %s: that is the %s page's file, written next to --out" % (p.file, p.title))
    if not os.path.isfile(dbpath):
        die("no stats db at %s: run apps/stats/stats.py ingest first" % dbpath)
    refuse_work_tree(out)
    for path, text in render_pages(dbpath, out, a.kb_dir).items():
        write_atomic(path, text)
    if a.open:
        open_in_edge(out, a.windows_user)
    else:
        print("report: %s" % out)


if __name__ == "__main__":
    main(sys.argv[1:])
