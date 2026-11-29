#!/usr/bin/env python3
"""tasks.py: a small local task store (epics and stories that can nest) for the sessions of this machine.

The store is a SQLite db, `$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db` or else
`${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db`. Every change also writes a readable backup,
`tasks.json`, in the tasks folder: `--tasks-dir` (after any subcommand), else `$CLAUDERAPTOR_TASKS_DIR`, else the
`tasks/` folder of the main checkout of this repo. Nothing here touches the network.

A story is written `<epic>/<number>` or `@<id>`; `list` prints both. Statuses: idea, in progress (also
`in-progress`), done, dropped.

  tasks.py add-epic <name>
  tasks.py add <epic> <title> [--number N] [--desc D] [--status S] [--parent REF] [--file F]...
  tasks.py status <ref> <status>
  tasks.py list [<epic>]

Each change prints one line. An error prints `tasks: <reason>` on stderr and exits 2.
"""
import argparse
import importlib.util
import json
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
import urllib.parse

sys.dont_write_bytecode = True  # importing stats.py leaves no __pycache__ in the checkout
_spec = importlib.util.spec_from_file_location("clauderaptor_stats", os.path.join(os.path.dirname(
    os.path.realpath(__file__)), "stats.py"))
stats = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(stats)

STATUSES = ("idea", "in progress", "done", "dropped")
SCHEMA_VERSION = 1
SCHEMA = """
CREATE TABLE IF NOT EXISTS schema_version (version INTEGER PRIMARY KEY);
CREATE TABLE IF NOT EXISTS epics (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, pos INTEGER NOT NULL);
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
  UNIQUE (epic_id, number));
"""
NUMBER_RE = re.compile(r"[A-Za-z0-9._-]+")


class Die(Exception):
    pass


def die(msg):
    raise Die(msg)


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
    tree = stats.work_tree_of(path)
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
    conn.executescript(SCHEMA)
    conn.execute("INSERT OR IGNORE INTO schema_version (version) VALUES (?)", (SCHEMA_VERSION,))
    return conn


def build_export(conn):
    """The epics list of tasks.json, in stored order."""
    rows = conn.execute("SELECT id, epic_id, parent_id, number, title, description, status, files FROM stories "
                        "ORDER BY pos, id").fetchall()
    kids = {}
    for r in rows:
        kids.setdefault((r[1], r[2]), []).append(r)

    def nest(epic_id, parent_id):
        return [{"id": r[0], "number": r[3], "title": r[4], "description": r[5], "status": r[6],
                 "files": json.loads(r[7]), "stories": nest(epic_id, r[0])} for r in kids.get((epic_id, parent_id), [])]
    return [{"name": n, "stories": nest(i, None)}
            for i, n in conn.execute("SELECT id, name FROM epics ORDER BY pos, id")]


def load(db):
    """The epics of the db at that path, as tasks.json holds them; [] when it is missing. Read-only."""
    if not os.path.exists(db):
        return []
    conn = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(db)), uri=True)
    try:
        return build_export(conn)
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
                "Move the file away to start a new store; nothing changed" % (target, db))
    data = {"version": 1, "epics": build_export(conn)}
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


def change(args, fn):
    """Run fn(conn) in one BEGIN IMMEDIATE transaction that also writes tasks.json; returns fn's result."""
    tasks_dir = find_tasks_dir(args.tasks_dir)
    db = default_db()
    conn = open_db(db)
    try:
        conn.execute("BEGIN IMMEDIATE")
        try:
            was_empty = conn.execute("SELECT COUNT(*) FROM epics").fetchone()[0] == 0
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
    if not name or "/" in name or name.startswith((".", "@")):
        die("bad epic name %r: one folder name, not empty, no /, not starting with . or @ (@ starts an @<id> ref)" % name)
    check_one_line("epic name", name)

    def fn(conn, tasks_dir):
        if conn.execute("SELECT 1 FROM epics WHERE name = ?", (name,)).fetchone():
            die("epic %s exists" % name)
        pos = conn.execute("SELECT COALESCE(MAX(pos), 0) + 1 FROM epics").fetchone()[0]
        conn.execute("INSERT INTO epics (name, pos) VALUES (?, ?)", (name, pos))
        return os.path.join(tasks_dir, name)
    folder = change(args, fn)
    if os.path.isdir(folder):
        print("added epic %s" % name)
    else:
        try:
            os.mkdir(folder)
            print("added epic %s (new folder %s)" % (name, folder))
        except OSError as e:
            print("added epic %s (could not create the folder %s: %s)" % (name, folder, e.strerror))


def cmd_add(args):
    title = args.title
    check_one_line("title", title)
    if not title.strip():
        die("the title is empty")
    check_one_line("description", args.desc)
    if args.number is not None and not NUMBER_RE.fullmatch(args.number):
        die("bad number %r: use letters, digits, . - and _" % args.number)
    for f in args.file:
        check_file(f)

    def fn(conn, tasks_dir):
        row = conn.execute("SELECT id FROM epics WHERE name = ?", (args.epic,)).fetchone()
        if not row:
            no_epic(conn, args.epic)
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
        cur = conn.execute("INSERT INTO stories (epic_id, parent_id, number, title, description, status, files, pos) "
                           "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                           (epic_id, parent, args.number, title, args.desc, args.status,
                            json.dumps(args.file, ensure_ascii=False), pos))
        return cur.lastrowid
    sid = change(args, fn)
    num = "/" + args.number if args.number is not None else ""
    print("added @%d %s%s: %s (%s)" % (sid, args.epic, num, title, args.status))


def cmd_status(args):
    def fn(conn, tasks_dir):
        sid = resolve(conn, args.ref)[0]
        old = conn.execute("SELECT status FROM stories WHERE id = ?", (sid,)).fetchone()[0]
        conn.execute("UPDATE stories SET status = ? WHERE id = ?", (args.status, sid))
        return sid, old
    sid, old = change(args, fn)
    ref = args.ref if not args.ref.startswith("@") else None
    if ref is None:
        conn = sqlite3.connect("file:%s?mode=ro" % urllib.parse.quote(os.path.abspath(default_db())), uri=True)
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
            num = s["number"] + " " if s["number"] is not None else ""
            print("%s@%d %s%s [%s]" % ("  " * depth, s["id"], num, s["title"], tag))
            show(subs, depth + 1)
    for e in epics:
        if args.epic and e["name"] != args.epic:
            continue
        d = sum(is_done(s) for s in e["stories"])
        print("%s (%d open, %d done)" % (e["name"], len(e["stories"]) - d, d))
        show(e["stories"], 1)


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
    a.set_defaults(fn=cmd_add_epic)
    a = sub.add_parser("add", parents=[common], help="add a story to an epic")
    a.add_argument("epic")
    a.add_argument("title")
    a.add_argument("--number")
    a.add_argument("--desc", default="")
    a.add_argument("--status", type=status_arg, choices=STATUSES, default="idea")
    a.add_argument("--parent", metavar="REF")
    a.add_argument("--file", action="append", default=[], metavar="F")
    a.set_defaults(fn=cmd_add)
    a = sub.add_parser("status", parents=[common], help="set a story's status")
    a.add_argument("ref")
    a.add_argument("status", type=status_arg, choices=STATUSES)
    a.set_defaults(fn=cmd_status)
    a = sub.add_parser("list", parents=[common], help="list the epics and stories")
    a.add_argument("epic", nargs="?")
    a.set_defaults(fn=cmd_list)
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
