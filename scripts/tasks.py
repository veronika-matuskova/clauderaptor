#!/usr/bin/env python3
"""tasks.py: a small local task store (epics and stories that can nest) for the sessions of this machine.

The store is a SQLite db, `$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db` or else
`${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db`. Every change also writes a readable backup,
`tasks.json`, in the tasks folder: `--tasks-dir` (after any subcommand), else `$CLAUDERAPTOR_TASKS_DIR`, else the
`tasks/` folder of the main checkout of this repo. Nothing here touches the network.

A story is written `<epic>/<number>` or `@<id>`; `list` prints both. Statuses: idea, in progress (also
`in-progress`), done, dropped.

  tasks.py add-epic <name> [--repo R]
  tasks.py edit-epic <name> --repo R
  tasks.py add <epic> <title> [--number N] [--desc D] [--status S] [--parent REF] [--theme T] [--due D]
               [--file F]...
  tasks.py status <ref> <status>
  tasks.py list [<epic>]
  tasks.py move <ref> (--before REF | --after REF | --first | --last)
  tasks.py import [FILE] [--replace]
  tasks.py edit <ref> [--title T] [--desc D] [--number N] [--theme T] [--due D] [--add-file F]...
                [--remove-file F]...
  tasks.py themes [<repo>]

`move` reorders a story among its siblings (same epic and parent). `import` rebuilds the db from a tasks.json
backup (default: the tasks folder's), keeping the story ids; a db with epics needs --replace.

`add --file` and `edit --add-file` refuse a file that isn't in the epic's folder of the tasks folder; `import` and
`--remove-file` don't check.

An epic has a repo (or none). A story has a theme (or none; `edit --theme ""` clears it) and the UTC time its status
last changed. The first time a (repo, theme) pair is used it takes a colour name from THEME_COLOURS, and keeps it;
the themes of epics with no repo form one group of their own. `themes` lists them.

A story can have a due date, the day somebody has to act on it: `--due YYYY-MM-DD` on `add` and `edit`, a real calendar
day; `edit --due ""` clears it. `list` shows it last in the brackets, `[idea, due 2031-02-03]`. It starts nothing.

tasks.json is version 3; `import` also reads versions 1 and 2, which have no due dates. The first change brings an older
db up to version 3 in place; reading one doesn't change it.

Each change prints one line. An error prints `tasks: <reason>` on stderr and exits 2.
"""
import argparse
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.parse

sys.dont_write_bytecode = True  # importing this file (report.py does) leaves no __pycache__ in the checkout

STATUSES = ("idea", "in progress", "done", "dropped")
THEME_COLOURS = ("blue", "teal", "green", "amber", "orange", "red", "pink", "violet")
SCHEMA_VERSION = 3
SCHEMA = """
CREATE TABLE IF NOT EXISTS schema_version (version INTEGER PRIMARY KEY);
CREATE TABLE IF NOT EXISTS epics (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, pos INTEGER NOT NULL, repo TEXT);
CREATE TABLE IF NOT EXISTS stories (
  id INTEGER PRIMARY KEY,
  epic_id INTEGER NOT NULL REFERENCES epics(id),
  parent_id INTEGER REFERENCES stories(id),
  number TEXT,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL CHECK (status IN ('idea', 'in progress', 'done', 'dropped')),
  files TEXT NOT NULL DEFAULT '[]',
  pos INTEGER NOT NULL,
  theme TEXT,
  status_changed TEXT,
  due TEXT,
  UNIQUE (epic_id, number));
CREATE TABLE IF NOT EXISTS theme_colours (
  id INTEGER PRIMARY KEY, repo TEXT, theme TEXT NOT NULL, colour TEXT NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS theme_colours_key ON theme_colours (COALESCE(repo, ''), theme);
"""
# columns added to version 1's tables: by version 2, and (due) by version 3; open_db adds the missing ones
ADDED_COLUMNS = (("epics", "repo"), ("stories", "theme"), ("stories", "status_changed"), ("stories", "due"))
NUMBER_RE = re.compile(r"[A-Za-z0-9._-]+")
REPO_RE = re.compile(r"[A-Za-z0-9._-]+")
DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
DUE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")


class Die(Exception):
    pass


def die(msg):
    raise Die(msg)


def work_tree_of(path):
    """The git work tree the path is (or would be) in, or None: the nearest folder up with a .git."""
    p = os.path.dirname(os.path.realpath(path))
    while True:
        if os.path.exists(os.path.join(p, ".git")):
            return p
        up = os.path.dirname(p)
        if up == p:
            return None
        p = up


def default_db():
    d = os.environ.get("CLAUDERAPTOR_TASKS_STATE_DIR") or os.path.join(
        os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state"),
        "clauderaptor-tasks")
    return os.path.join(d, "tasks.db")


def find_tasks_dir(option=None):
    path = option or os.environ.get("CLAUDERAPTOR_TASKS_DIR")
    if not path:
        here = os.path.dirname(os.path.realpath(__file__))
        r = subprocess.run(["git", "-C", here, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                           capture_output=True, text=True)
        if r.returncode != 0 or not r.stdout.strip():
            die("can't find the tasks folder: give --tasks-dir or set CLAUDERAPTOR_TASKS_DIR")
        path = os.path.join(os.path.dirname(r.stdout.strip()), "tasks")
    if not os.path.isdir(path):
        die("no tasks folder at %s" % path)
    return path


def open_db(path):
    """The db for a change: made (folder 0700, file 0600) when missing, never inside a git work tree."""
    tree = work_tree_of(path)
    if tree:
        die("refusing to write %s: it is inside the git work tree %s, and the tasks never go into a repo. "
            "Use a path outside any checkout (CLAUDERAPTOR_TASKS_STATE_DIR)." % (path, tree))
    d = os.path.dirname(os.path.abspath(path))
    if not os.path.isdir(d):
        os.makedirs(d, mode=0o700)
        os.chmod(d, 0o700)
    os.close(os.open(path, os.O_CREAT | os.O_RDWR, 0o600))
    os.chmod(path, 0o600)
    conn = sqlite3.connect(path, timeout=30, isolation_level=None)
    try:
        # one transaction, so that two processes opening an older db at once don't both add the columns
        conn.execute("BEGIN IMMEDIATE")
        for stmt in SCHEMA.split(";"):
            if stmt.strip():
                conn.execute(stmt)
        for table, col in ADDED_COLUMNS:
            if col not in columns(conn, table):
                conn.execute("ALTER TABLE %s ADD COLUMN %s TEXT" % (table, col))
        conn.execute("INSERT OR IGNORE INTO schema_version (version) VALUES (?)", (SCHEMA_VERSION,))
        conn.execute("COMMIT")
    except BaseException:
        if conn.in_transaction:
            conn.execute("ROLLBACK")
        conn.close()
        raise
    return conn


def columns(conn, table):
    return {r[1] for r in conn.execute("PRAGMA table_info(%s)" % table)}


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def build_export(conn):
    """The epics list of tasks.json, in stored order. On an older db the fields it lacks are None."""
    sc, ec = columns(conn, "stories"), columns(conn, "epics")
    rows = conn.execute("SELECT id, epic_id, parent_id, number, title, description, status, files, %s, %s, %s "
                        "FROM stories ORDER BY pos, id"
                        % tuple(c if c in sc else "NULL" for c in ("theme", "status_changed", "due"))).fetchall()
    kids = {}
    for r in rows:
        kids.setdefault((r[1], r[2]), []).append(r)

    def nest(epic_id, parent_id):
        return [{"id": r[0], "number": r[3], "title": r[4], "description": r[5], "status": r[6], "theme": r[8],
                 "status_changed": r[9], "due": r[10], "files": json.loads(r[7]), "stories": nest(epic_id, r[0])}
                for r in kids.get((epic_id, parent_id), [])]
    return [{"name": n, "repo": repo, "stories": nest(i, None)}
            for i, n, repo in conn.execute("SELECT id, name, %s FROM epics ORDER BY pos, id"
                                           % ("repo" if "repo" in ec else "NULL"))]


def build_colours(conn):
    """The theme_colours list of tasks.json, in the order the colours were given; [] on a version-1 db."""
    if not conn.execute("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'theme_colours'").fetchone():
        return []
    return [{"repo": r, "theme": t, "colour": c}
            for r, t, c in conn.execute("SELECT repo, theme, colour FROM theme_colours ORDER BY id")]


def read_only(db):
    return sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True)


def load(db):
    """The epics of the db at that path, as tasks.json holds them; [] when it is missing. Read-only."""
    if not os.path.exists(db):
        return []
    conn = read_only(db)
    try:
        return build_export(conn)
    finally:
        conn.close()


def load_theme_colours(db):
    """{(repo, theme): colour} of the db at that path; {} when it is missing or version 1. Read-only."""
    if not os.path.exists(db):
        return {}
    conn = read_only(db)
    try:
        return {(c["repo"], c["theme"]): c["colour"] for c in build_colours(conn)}
    finally:
        conn.close()


def is_done(story):
    """A story with sub-stories is done only when all of them are; one without, when done or dropped."""
    subs = story.get("stories") or []
    if subs:
        return all(is_done(s) for s in subs)
    return story["status"] in ("done", "dropped")


def write_export(conn, tasks_dir, was_empty, db):
    """tasks.json, atomically, inside the open transaction; raises Die so the caller rolls back."""
    target = os.path.join(tasks_dir, "tasks.json")
    if was_empty and os.path.lexists(target) and not os.path.isdir(target):
        try:
            with open(target, encoding="utf-8") as f:
                ok = json.load(f).get("epics") == []
        except (OSError, ValueError, AttributeError):
            ok = False
        if not ok:
            die("%s holds a backup but the db %s has no epics: it would be overwritten. "
                "Restore it with tasks.py import, or move the file away to start a new store; nothing changed"
                % (target, db))
    data = {"version": 3, "epics": build_export(conn), "theme_colours": build_colours(conn)}
    tmp = None
    try:
        fd, tmp = tempfile.mkstemp(prefix=".tasks-", dir=tasks_dir)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.chmod(tmp, 0o600)
        os.replace(tmp, target)
    except OSError as e:
        if tmp and os.path.lexists(tmp):
            os.unlink(tmp)
        die("can't write %s: %s; nothing changed" % (target, e.strerror or e))


def epic_names(conn):
    return [r[0] for r in conn.execute("SELECT name FROM epics ORDER BY pos, id")]


def no_epic(conn, name):
    die("no epic %s; the epics are: %s" % (name, ", ".join(epic_names(conn)) or "(none)"))


def story_ref(conn, sid):
    n, e = conn.execute("SELECT s.number, e.name FROM stories s JOIN epics e ON e.id = s.epic_id WHERE s.id = ?",
                        (sid,)).fetchone()
    return "%s/%s" % (e, n) if n is not None else e


def resolve(conn, ref):
    """(id, epic_id, epic name, number) of the story a ref names: <epic>/<number> or @<id>."""
    q = ("SELECT s.id, s.epic_id, e.name, s.number FROM stories s JOIN epics e ON e.id = s.epic_id WHERE %s")
    if ref.startswith("@"):
        sid = int(ref[1:]) if re.fullmatch(r"[0-9]+", ref[1:]) else None
        row = conn.execute(q % "s.id = ?", (sid,)).fetchone() if sid is not None and sid <= 2**63 - 1 else None
    elif "/" in ref:
        epic, number = ref.split("/", 1)
        row = conn.execute(q % "e.name = ? AND s.number = ?", (epic, number)).fetchone()
    else:
        die("no such story %s: write <epic>/<number> or @<id> (tasks.py list shows them)" % ref)
    if not row:
        die("no story %s" % ref)
    return row


def check_one_line(what, text):
    if "\n" in text or "\r" in text:
        die("the %s must be one line" % what)


def check_file(f):
    path = f.split("#", 1)[0]
    check_one_line("file", f)
    if not path or path.startswith("/") or ".." in path.split("/"):
        die("bad file %s: use a relative path without .. and an optional #heading" % f)
    if not is_utf8(f):
        die("bad file %s: not valid UTF-8" % os.fsencode(f).decode("utf-8", "backslashreplace"))


def is_utf8(text):
    """False for a str that holds the surrogates of a non-UTF-8 argv or file name."""
    try:
        text.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


def stat_inside(root, path):
    """True when something is at the path, False when nothing is, None when it leads outside root (a real path): then
    nothing there is looked at. Raises OSError when it can't be looked at."""
    try:
        real = os.path.realpath(path)
        if os.path.commonpath([root, real]) != root:
            return None
        os.stat(real)
    except (FileNotFoundError, NotADirectoryError, ValueError):  # ValueError: a NUL byte in an epic's name
        return False
    return True


def same_name(root, home, name):
    """The files called name anywhere in the folder home that check_there accepts, as sorted paths relative to it."""
    found = []
    for d, _, files in os.walk(home):  # doesn't follow linked folders
        if name in files:
            rel = os.path.relpath(os.path.join(d, name), home)
            try:
                if is_utf8(rel) and stat_inside(root, os.path.join(home, rel)):
                    found.append(rel)
            except OSError:
                pass
    return sorted(found)


def check_there(tasks_dir, epic, f):
    """Dies unless the listed file f (with its optional #heading) is in the epic's folder. What passes here is never
    missing on the Tasks page. When nothing is there, names the files of that name elsewhere in the epic's folder."""
    path = f.split("#", 1)[0]
    root = os.path.realpath(tasks_dir)
    home = os.path.join(root, epic)
    try:
        state = stat_inside(root, os.path.join(home, path))
    except OSError as e:
        die("can't look at %s in %s: %s" % (f, epic, e.strerror or e))
    if state:
        return
    if state is None:
        die("file %s in %s leads outside the tasks folder" % (f, epic))
    msg = "no file %s in %s" % (f, epic)
    if not os.path.isdir(home):
        die("%s: %s has no folder in the tasks folder" % (msg, epic))
    found = same_name(root, home, os.path.basename(path))
    if found:
        shown = [m + f[len(path):] for m in found[:3]]
        names = " or ".join(x for x in (", ".join(shown[:-1]), shown[-1]) if x)
        more = " (and %d more)" % (len(found) - 3) if len(found) > 3 else ""
        msg += "; did you mean %s%s?" % (names, more)
    die(msg)


def check_title(title):
    check_one_line("title", title)
    if not title.strip():
        die("the title is empty")


def check_number(number):
    if not isinstance(number, str) or not NUMBER_RE.fullmatch(number):
        die("bad number %r: use letters, digits, . - and _" % number)


def check_repo(repo):
    if not isinstance(repo, str) or not REPO_RE.fullmatch(repo):
        die("bad repo %r: use letters, digits, . - and _" % repo)


def check_theme(theme):
    """The theme, stripped: one line, not blank."""
    check_one_line("theme", theme)
    if not theme.strip():
        die("the theme is empty")
    return theme.strip()


def check_date(d):
    try:
        ok = bool(DATE_RE.fullmatch(d)) and bool(time.strptime(d, "%Y-%m-%dT%H:%M:%SZ"))
    except ValueError:
        ok = False
    if not ok:
        die("bad date %s: use YYYY-MM-DDTHH:MM:SSZ (UTC)" % json.dumps(d, ensure_ascii=False))


def check_due(d):
    try:
        ok = bool(DUE_RE.fullmatch(d)) and bool(time.strptime(d, "%Y-%m-%d"))
    except ValueError:
        ok = False
    if not ok:
        die("bad due date %s: use YYYY-MM-DD, a real calendar day" % json.dumps(d, ensure_ascii=False))


def check_colour(c):
    if c not in THEME_COLOURS:
        die("bad colour %s: use %s" % (json.dumps(c, ensure_ascii=False), ", ".join(THEME_COLOURS)))


def theme_group(repo, theme):
    return "%s in %s" % (theme, repo) if repo is not None else "%s (no repo)" % theme


def give_colour(conn, repo, theme):
    """The line `new theme ...` when (repo, theme) gets its colour now; None when it has one. The first palette name
    the fewest of the repo's themes use (so an unused one while there is one), the first in palette order on a tie."""
    if conn.execute("SELECT 1 FROM theme_colours WHERE repo IS ? AND theme = ?", (repo, theme)).fetchone():
        return None
    used = dict(conn.execute("SELECT colour, COUNT(*) FROM theme_colours WHERE repo IS ? GROUP BY colour", (repo,)))
    colour = min(THEME_COLOURS, key=lambda c: used.get(c, 0))
    conn.execute("INSERT INTO theme_colours (repo, theme, colour) VALUES (?, ?, ?)", (repo, theme, colour))
    return "new theme %s: %s" % (theme_group(repo, theme), colour)


def epic_repo(conn, epic_id):
    return conn.execute("SELECT repo FROM epics WHERE id = ?", (epic_id,)).fetchone()[0]


def check_epic_name(name):
    if not name or "/" in name or name.startswith((".", "@")):
        die("bad epic name %r: one folder name, not empty, no /, not starting with . or @ (@ starts an @<id> ref)" % name)
    check_one_line("epic name", name)


def same_file(a, b):
    try:
        return os.path.samefile(a, b)
    except OSError:
        return False


def change(args, fn, restore=None):
    """Run fn(conn) in one BEGIN IMMEDIATE transaction that also writes tasks.json; returns fn's result.
    restore: the file an import reads; when it is tasks.json itself, the empty-db guard lets it through."""
    tasks_dir = find_tasks_dir(args.tasks_dir)
    db = default_db()
    conn = open_db(db)
    try:
        conn.execute("BEGIN IMMEDIATE")
        try:
            was_empty = conn.execute("SELECT COUNT(*) FROM epics").fetchone()[0] == 0
            if restore and same_file(restore, os.path.join(tasks_dir, "tasks.json")):
                was_empty = False
            result = fn(conn, tasks_dir)
            write_export(conn, tasks_dir, was_empty, db)
            conn.execute("COMMIT")
            return result
        except BaseException:
            conn.execute("ROLLBACK")
            raise
    finally:
        conn.close()


def cmd_add_epic(args):
    name = args.name
    check_epic_name(name)
    if args.repo is not None:
        check_repo(args.repo)

    def fn(conn, tasks_dir):
        if conn.execute("SELECT 1 FROM epics WHERE name = ?", (name,)).fetchone():
            die("epic %s exists" % name)
        pos = conn.execute("SELECT COALESCE(MAX(pos), 0) + 1 FROM epics").fetchone()[0]
        conn.execute("INSERT INTO epics (name, pos, repo) VALUES (?, ?, ?)", (name, pos, args.repo))
        return os.path.join(tasks_dir, name)
    folder = change(args, fn)
    what = name + (" in repo %s" % args.repo if args.repo is not None else "")
    if os.path.isdir(folder):
        print("added epic %s" % what)
    else:
        try:
            os.mkdir(folder)
            print("added epic %s (new folder %s)" % (what, folder))
        except OSError as e:
            print("added epic %s (could not create the folder %s: %s)" % (what, folder, e.strerror))


def cmd_edit_epic(args):
    check_repo(args.repo)

    def fn(conn, tasks_dir):
        row = conn.execute("SELECT id, repo FROM epics WHERE name = ?", (args.name,)).fetchone()
        if not row:
            no_epic(conn, args.name)
        epic_id, old = row
        conn.execute("UPDATE epics SET repo = ? WHERE id = ?", (args.repo, epic_id))
        lines = ["epic %s: repo %s -> %s" % (args.name, old if old is not None else "(none)", args.repo)]
        for (theme,) in conn.execute("SELECT theme FROM stories WHERE epic_id = ? AND theme IS NOT NULL "
                                     "GROUP BY theme ORDER BY MIN(id)", (epic_id,)).fetchall():
            lines.append(give_colour(conn, args.repo, theme))
        return lines
    print("\n".join(x for x in change(args, fn) if x))


def cmd_add(args):
    title = args.title
    check_title(title)
    check_one_line("description", args.desc)
    if args.number is not None:
        check_number(args.number)
    for f in args.file:
        check_file(f)
    theme = check_theme(args.theme) if args.theme is not None else None
    if args.due is not None:
        check_due(args.due)

    def fn(conn, tasks_dir):
        row = conn.execute("SELECT id, repo FROM epics WHERE name = ?", (args.epic,)).fetchone()
        if not row:
            no_epic(conn, args.epic)
        for f in args.file:
            check_there(tasks_dir, args.epic, f)
        epic_id, parent = row[0], None
        if args.parent:
            parent = resolve(conn, args.parent)
            if parent[1] != epic_id:
                die("the parent %s is in epic %s, not %s" % (args.parent, parent[2], args.epic))
            parent = parent[0]
        if args.number is not None:
            dup = conn.execute("SELECT id FROM stories WHERE epic_id = ? AND number = ?",
                               (epic_id, args.number)).fetchone()
            if dup:
                die("number %s is already used in epic %s by @%d" % (args.number, args.epic, dup[0]))
        pos = conn.execute("SELECT COALESCE(MAX(pos), 0) + 1 FROM stories WHERE epic_id = ? AND parent_id IS ?",
                           (epic_id, parent)).fetchone()[0]
        cur = conn.execute("INSERT INTO stories (epic_id, parent_id, number, title, description, status, files, pos, "
                           "theme, status_changed, due) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                           (epic_id, parent, args.number, title, args.desc, args.status,
                            json.dumps(args.file, ensure_ascii=False), pos, theme, now(), args.due))
        return cur.lastrowid, give_colour(conn, row[1], theme) if theme is not None else None
    sid, new = change(args, fn)
    num = "/" + args.number if args.number is not None else ""
    print("added @%d %s%s: %s (%s)" % (sid, args.epic, num, title, args.status))
    if new:
        print(new)


def cmd_status(args):
    def fn(conn, tasks_dir):
        sid = resolve(conn, args.ref)[0]
        old = conn.execute("SELECT status FROM stories WHERE id = ?", (sid,)).fetchone()[0]
        if old != args.status:
            conn.execute("UPDATE stories SET status = ?, status_changed = ? WHERE id = ?", (args.status, now(), sid))
        return sid, old
    sid, old = change(args, fn)
    ref = args.ref if not args.ref.startswith("@") else None
    if ref is None:
        conn = read_only(default_db())
        ref = story_ref(conn, sid)
        conn.close()
    print("@%d %s: %s -> %s" % (sid, ref, old, args.status))


def cmd_list(args):
    db = default_db()
    epics = load(db)
    if not epics:
        if args.epic:
            die("no epic %s; the epics are: (none)" % args.epic)
        print("no epics yet: add one with tasks.py add-epic <name>")
        return
    if args.epic and args.epic not in [e["name"] for e in epics]:
        die("no epic %s; the epics are: %s" % (args.epic, ", ".join(e["name"] for e in epics)))

    def show(stories, depth):
        for s in stories:
            subs = s["stories"]
            tag = s["status"] + (", %d/%d done" % (sum(is_done(x) for x in subs), len(subs)) if subs else "")
            tag += ", due " + s["due"] if s["due"] is not None else ""
            num = s["number"] + " " if s["number"] is not None else ""
            print("%s@%d %s%s [%s]" % ("  " * depth, s["id"], num, s["title"], tag))
            show(subs, depth + 1)
    for e in epics:
        if args.epic and e["name"] != args.epic:
            continue
        d = sum(is_done(s) for s in e["stories"])
        print("%s (%d open, %d done)" % (e["name"], len(e["stories"]) - d, d))
        show(e["stories"], 1)


def siblings(conn, sid):
    epic_id, parent = conn.execute("SELECT epic_id, parent_id FROM stories WHERE id = ?", (sid,)).fetchone()
    return [r[0] for r in conn.execute("SELECT id FROM stories WHERE epic_id = ? AND parent_id IS ? ORDER BY pos, id",
                                       (epic_id, parent))]


def cmd_move(args):
    def fn(conn, tasks_dir):
        sid = resolve(conn, args.ref)[0]
        group = siblings(conn, sid)
        old = group.index(sid) + 1
        target = args.before if args.before is not None else args.after
        if target is not None:
            tid = resolve(conn, target)[0]
            if tid == sid:
                die("can't move %s before or after itself" % args.ref)
            if tid not in group:
                die("%s is not a sibling of %s: move reorders a story only among the stories with the same epic "
                    "and parent" % (target, args.ref))
        group.remove(sid)
        if args.first:
            new = 0
        elif args.last:
            new = len(group)
        else:
            new = group.index(tid) + (1 if args.after else 0)
        group.insert(new, sid)
        for i, s in enumerate(group, 1):
            conn.execute("UPDATE stories SET pos = ? WHERE id = ?", (i, s))
        return "@%d %s: position %d -> %d of %d" % (sid, story_ref(conn, sid), old, new + 1, len(group))
    print(change(args, fn))


def kind(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "true/false"
    return {str: "a string", int: "a number", float: "a number", list: "a list", dict: "an object"}[type(v)]


# check_import refuses stories nested deeper: the export and its json.dump recurse once per level.
MAX_DEPTH = 100


def check_import(data):
    """Checks a tasks.json's data; dies with `<place>: <reason>`. Returns (epics, stories) counted."""
    def at(p, check, *a):
        try:
            return check(*a)
        except Die as e:
            die("%s: %s" % (p, e))

    def need(p, v, t, what):
        if not isinstance(v, t) or isinstance(v, bool):
            die("%s: %s, not %s" % (p, kind(v), what))
        if isinstance(v, str):
            try:
                v.encode("utf-8")
            except UnicodeEncodeError as e:
                die("%s: not valid UTF-8 (%s)" % (p, e.reason))

    def keys(p, d, want):
        need(p, d, dict, "an object")
        missing = [k for k in want if k not in d]
        extra = [k for k in d if k not in want]
        if missing:
            die("%s: missing key %s" % (p, ", ".join(missing)))
        if extra:
            die("%s: unknown key %s" % (p, ", ".join(extra)))
    if not isinstance(data, dict):
        die("top level: %s, not an object" % kind(data))
    v = data.get("version")
    if type(v) is not int or v not in (1, 2, 3):
        die("version %s, but this tasks.py reads version 1, 2 or 3" % json.dumps(v, ensure_ascii=False))
    v2, v3 = v >= 2, v >= 3
    if "epics" not in data:
        die("epics: missing")
    need("epics", data["epics"], list, "a list")
    ids, names, count = set(), set(), 0

    def stories(p, lst, epic, numbers, depth=1):
        nonlocal count
        need(p, lst, list, "a list")
        for i, s in enumerate(lst):
            q = "%s[%d]" % (p, i)
            if depth > MAX_DEPTH:
                die("%s: nested deeper than %d levels" % (q, MAX_DEPTH))
            keys(q, s, ("id", "number", "title", "description", "status") + (("theme", "status_changed") if v2 else ())
                 + (("due",) if v3 else ()) + ("files", "stories"))
            sid = s["id"]
            if type(sid) is not int or not 1 <= sid <= 2**63 - 1:
                die("%s.id: bad id %s: use an integer from 1 to %d" % (q, json.dumps(sid), 2**63 - 1))
            if sid in ids:
                die("%s.id: %d is used twice" % (q, sid))
            ids.add(sid)
            n = s["number"]
            if n is not None:
                at(q + ".number", check_number, n)
                if n in numbers:
                    die("%s.number: number %s is already used in epic %s by @%d" % (q, n, epic, numbers[n]))
                numbers[n] = sid
            need(q + ".title", s["title"], str, "a string")
            at(q + ".title", check_title, s["title"])
            need(q + ".description", s["description"], str, "a string")
            at(q + ".description", check_one_line, "description", s["description"])
            if s["status"] not in STATUSES:
                die("%s.status: bad status %s: use %s" % (q, json.dumps(s["status"], ensure_ascii=False),
                                                         ", ".join(STATUSES)))
            if v2 and s["theme"] is not None:
                need(q + ".theme", s["theme"], str, "a string")
                at(q + ".theme", check_theme, s["theme"])
            if v2 and s["status_changed"] is not None:
                need(q + ".status_changed", s["status_changed"], str, "a string")
                at(q + ".status_changed", check_date, s["status_changed"])
            if v3 and s["due"] is not None:
                need(q + ".due", s["due"], str, "a string")
                at(q + ".due", check_due, s["due"])
            need(q + ".files", s["files"], list, "a list")
            for j, f in enumerate(s["files"]):
                need("%s.files[%d]" % (q, j), f, str, "a string")
                at("%s.files[%d]" % (q, j), check_file, f)
            count += 1
            stories(q + ".stories", s["stories"], epic, numbers, depth + 1)
    for i, e in enumerate(data["epics"]):
        q = "epics[%d]" % i
        keys(q, e, ("name", "repo", "stories") if v2 else ("name", "stories"))
        need(q + ".name", e["name"], str, "a string")
        at(q + ".name", check_epic_name, e["name"])
        if e["name"] in names:
            die("%s.name: %s is used twice" % (q, e["name"]))
        names.add(e["name"])
        if v2 and e["repo"] is not None:
            need(q + ".repo", e["repo"], str, "a string")
            at(q + ".repo", check_repo, e["repo"])
        stories(q + ".stories", e["stories"], e["name"], {})
    if v2:
        if "theme_colours" not in data:
            die("theme_colours: missing")
        need("theme_colours", data["theme_colours"], list, "a list")
        pairs = set()
        for i, c in enumerate(data["theme_colours"]):
            q = "theme_colours[%d]" % i
            keys(q, c, ("repo", "theme", "colour"))
            if c["repo"] is not None:
                need(q + ".repo", c["repo"], str, "a string")
                at(q + ".repo", check_repo, c["repo"])
            need(q + ".theme", c["theme"], str, "a string")
            pair = (c["repo"], at(q + ".theme", check_theme, c["theme"]))
            need(q + ".colour", c["colour"], str, "a string")
            at(q + ".colour", check_colour, c["colour"])
            if pair in pairs:
                die("%s: theme %s is listed twice" % (q, theme_group(*pair)))
            pairs.add(pair)
    elif "theme_colours" in data:
        die("theme_colours: only from version 2 on")
    return len(data["epics"]), count


def cmd_import(args):
    path = args.file or os.path.join(find_tasks_dir(args.tasks_dir), "tasks.json")
    try:
        try:
            with open(path, "rb") as f:
                raw = f.read()
        except OSError as e:
            die(e.strerror or str(e))
        try:
            data = json.loads(raw.decode("utf-8"))
        except (ValueError, RecursionError) as e:
            die("not JSON (%s)" % e)
        ne, ns = check_import(data)
    except Die as e:
        die("can't import %s: %s; nothing changed" % (path, e))

    def fn(conn, tasks_dir):
        e0 = conn.execute("SELECT COUNT(*) FROM epics").fetchone()[0]
        s0 = conn.execute("SELECT COUNT(*) FROM stories").fetchone()[0]
        if e0 and not args.replace:
            die("the db %s is not empty (%d epics, %d stories): give --replace to replace them all; nothing changed"
                % (default_db(), e0, s0))
        conn.execute("DELETE FROM stories")
        conn.execute("DELETE FROM epics")
        conn.execute("DELETE FROM theme_colours")
        for c in data.get("theme_colours", []):
            conn.execute("INSERT INTO theme_colours (repo, theme, colour) VALUES (?, ?, ?)",
                         (c["repo"], c["theme"].strip(), c["colour"]))
        new = []

        def put(lst, epic_id, repo, parent):
            for i, s in enumerate(lst, 1):
                theme = s["theme"].strip() if s.get("theme") is not None else None
                conn.execute("INSERT INTO stories (id, epic_id, parent_id, number, title, description, status, files, "
                             "pos, theme, status_changed, due) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                             (s["id"], epic_id, parent, s["number"], s["title"], s["description"], s["status"],
                              json.dumps(s["files"], ensure_ascii=False), i, theme, s.get("status_changed"),
                              s.get("due")))
                if theme is not None:
                    new.append(give_colour(conn, repo, theme))
                put(s["stories"], epic_id, repo, s["id"])
        for i, e in enumerate(data["epics"], 1):
            repo = e.get("repo")
            put(e["stories"], conn.execute("INSERT INTO epics (name, pos, repo) VALUES (?, ?, ?)",
                                           (e["name"], i, repo)).lastrowid, repo, None)
        return e0, s0, [x for x in new if x]
    e0, s0, new = change(args, fn, restore=path)
    print("imported %d epics, %d stories from %s%s" % (ne, ns, path, " (replaced %d epics, %d stories)" % (e0, s0)
                                                         if e0 else ""))
    for line in new:
        print(line)


def cmd_edit(args):
    if args.title is None and args.desc is None and args.number is None and args.theme is None \
            and args.due is None and not args.add_file and not args.remove_file:
        die("nothing to edit: give --title, --desc, --number, --theme, --due, --add-file or --remove-file")
    theme = check_theme(args.theme) if args.theme else None
    if args.due:
        check_due(args.due)
    if args.title is not None:
        check_title(args.title)
    if args.desc is not None:
        check_one_line("description", args.desc)
    if args.number is not None:
        check_number(args.number)
    for f in args.add_file:
        check_file(f)

    def fn(conn, tasks_dir):
        sid, epic_id, epic = resolve(conn, args.ref)[:3]
        fields = []
        if args.title is not None:
            conn.execute("UPDATE stories SET title = ? WHERE id = ?", (args.title, sid))
            fields.append("title")
        if args.desc is not None:
            conn.execute("UPDATE stories SET description = ? WHERE id = ?", (args.desc, sid))
            fields.append("description")
        if args.number is not None:
            dup = conn.execute("SELECT id FROM stories WHERE epic_id = ? AND number = ? AND id != ?",
                               (epic_id, args.number, sid)).fetchone()
            if dup:
                die("number %s is already used in epic %s by @%d" % (args.number, epic, dup[0]))
            conn.execute("UPDATE stories SET number = ? WHERE id = ?", (args.number, sid))
            fields.append("number")
        new = None
        if args.theme is not None:
            conn.execute("UPDATE stories SET theme = ? WHERE id = ?", (theme, sid))
            fields.append("theme")
            if theme is not None:
                new = give_colour(conn, epic_repo(conn, epic_id), theme)
        if args.due is not None:
            conn.execute("UPDATE stories SET due = ? WHERE id = ?", (args.due or None, sid))
            fields.append("due")
        if args.add_file or args.remove_file:
            ref = story_ref(conn, sid)
            files = json.loads(conn.execute("SELECT files FROM stories WHERE id = ?", (sid,)).fetchone()[0])
            for f in args.remove_file:
                if f not in files:
                    die("@%d %s doesn't list %s; its files are: %s" % (sid, ref, f, ", ".join(files) or "(none)"))
                files.remove(f)
            for f in args.add_file:
                if f in files:
                    die("@%d %s already lists %s" % (sid, ref, f))
                check_there(tasks_dir, epic, f)
                files.append(f)
            conn.execute("UPDATE stories SET files = ? WHERE id = ?", (json.dumps(files, ensure_ascii=False), sid))
            fields.append("files")
        line = "@%d %s: edited %s" % (sid, story_ref(conn, sid), ", ".join(fields))
        return line + ("\n" + new if new else "")
    print(change(args, fn))


def cmd_themes(args):
    if args.repo is not None:
        check_repo(args.repo)
    db = default_db()
    if not os.path.exists(db):
        rows = []
    else:
        conn = read_only(db)
        try:
            colours = build_colours(conn)
            counts = {}
            if colours:
                for repo, theme, n in conn.execute(
                        "SELECT e.repo, s.theme, COUNT(*) FROM stories s JOIN epics e ON e.id = s.epic_id "
                        "WHERE s.theme IS NOT NULL GROUP BY e.repo, s.theme"):
                    counts[(repo, theme)] = n
        finally:
            conn.close()
        # by repo name, the no-repo group last; within a repo, in the order the colours were given (sort is stable)
        rows = sorted(colours, key=lambda c: (c["repo"] is None, c["repo"] or ""))
        if args.repo is not None:
            rows = [c for c in rows if c["repo"] == args.repo]
    if not rows:
        print("no themes yet: give one with tasks.py add --theme or edit --theme")
        return
    for c in rows:
        print("%s · %s: %s (%d stories)" % (c["repo"] if c["repo"] is not None else "(no repo)", c["theme"],
                                            c["colour"], counts.get((c["repo"], c["theme"]), 0)))


def status_arg(s):
    return s.replace("-", " ") if s == "in-progress" else s


def main(argv=None):
    p = argparse.ArgumentParser(prog="tasks.py", description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--tasks-dir", help="the folder for tasks.json (default $CLAUDERAPTOR_TASKS_DIR, "
                                            "else the main checkout's tasks/)")
    a = sub.add_parser("add-epic", parents=[common], help="add an epic")
    a.add_argument("name")
    a.add_argument("--repo", metavar="R")
    a.set_defaults(fn=cmd_add_epic)
    a = sub.add_parser("edit-epic", parents=[common], help="set an epic's repo")
    a.add_argument("name")
    a.add_argument("--repo", metavar="R", required=True)
    a.set_defaults(fn=cmd_edit_epic)
    a = sub.add_parser("add", parents=[common], help="add a story to an epic")
    a.add_argument("epic")
    a.add_argument("title")
    a.add_argument("--number")
    a.add_argument("--desc", default="")
    a.add_argument("--status", type=status_arg, choices=STATUSES, default="idea")
    a.add_argument("--parent", metavar="REF")
    a.add_argument("--theme", metavar="T")
    a.add_argument("--due", metavar="D", help="the day to act on it, YYYY-MM-DD")
    a.add_argument("--file", action="append", default=[], metavar="F")
    a.set_defaults(fn=cmd_add)
    a = sub.add_parser("status", parents=[common], help="set a story's status")
    a.add_argument("ref")
    a.add_argument("status", type=status_arg, choices=STATUSES)
    a.set_defaults(fn=cmd_status)
    a = sub.add_parser("list", parents=[common], help="list the epics and stories")
    a.add_argument("epic", nargs="?")
    a.set_defaults(fn=cmd_list)
    a = sub.add_parser("move", parents=[common], help="reorder a story among its siblings")
    a.add_argument("ref")
    g = a.add_mutually_exclusive_group(required=True)
    g.add_argument("--before", metavar="REF")
    g.add_argument("--after", metavar="REF")
    g.add_argument("--first", action="store_true")
    g.add_argument("--last", action="store_true")
    a.set_defaults(fn=cmd_move)
    a = sub.add_parser("import", parents=[common], help="rebuild the db from a tasks.json backup, keeping the ids")
    a.add_argument("file", nargs="?", metavar="FILE", help="default: tasks.json in the tasks folder")
    a.add_argument("--replace", action="store_true", help="replace all epics and stories of a db that has some")
    a.set_defaults(fn=cmd_import)
    a = sub.add_parser("edit", parents=[common],
                       help="change a story's title, description, number, theme, due date or files")
    a.add_argument("ref")
    a.add_argument("--title")
    a.add_argument("--desc")
    a.add_argument("--number")
    a.add_argument("--theme", metavar="T", help='"" clears it')
    a.add_argument("--due", metavar="D", help='the day to act on it, YYYY-MM-DD; "" clears it')
    a.add_argument("--add-file", action="append", default=[], metavar="F")
    a.add_argument("--remove-file", action="append", default=[], metavar="F")
    a.set_defaults(fn=cmd_edit)
    a = sub.add_parser("themes", parents=[common], help="list the themes and their colours (read-only)")
    a.add_argument("repo", nargs="?")
    a.set_defaults(fn=cmd_themes)
    args = p.parse_args(argv)
    try:
        args.fn(args)
    except Die as e:
        print("tasks: %s" % e, file=sys.stderr)
        return 2
    except OSError as e:
        print("tasks: %s" % ("%s: %s" % (e.filename, e.strerror) if e.filename and e.strerror else e), file=sys.stderr)
        return 2
    except sqlite3.Error as e:
        print("tasks: db error: %s; nothing changed" % e, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
