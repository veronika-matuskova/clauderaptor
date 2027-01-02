# shellcheck shell=bash
# Tests for scripts/tasks.py: the task store, its CLI and the tasks.json backup. Every path is in the temp dir.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

TS="$ROOT/scripts/tasks.py"
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/xdg"
export CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/state" CLAUDERAPTOR_TASKS_DIR="$TMP/tasks"
mkdir -p "$HOME" "$CLAUDERAPTOR_TASKS_DIR"
DB="$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db"; TJ="$CLAUDERAPTOR_TASKS_DIR/tasks.json"
RC=0
# t <args...>: runs tasks.py; OUT holds stdout and stderr, RC the exit code
t() { OUT="$(python3 -I -B "$TS" "$@" 2>&1)"; RC=$?; }
# fresh: a new empty store (db and tasks folder)
fresh() { rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR" "$CLAUDERAPTOR_TASKS_DIR"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"; }
# mk <epic/file>...: makes the (empty) files in the tasks folder
mk() { local f; for f; do mkdir -p "$(dirname "$CLAUDERAPTOR_TASKS_DIR/$f")"; : >"$CLAUDERAPTOR_TASKS_DIR/$f"; done; }
# fails <name> <message>: the last t failed with exit 2 and that message, and tasks.json is as before (BEFORE)
fails() { assert "$1: exit 2" test "$RC" -eq 2; assert_contains "$1: message" "$OUT" "$2"; }
jq_py() { python3 -I -B -c "import json,sys; d=json.load(open(sys.argv[1])); $2" "$1"; }
snap() { cp "$TJ" "$TMP/before.json"; }
# asv1 <file>: a tasks.json as version 1 would hold it (no repo, theme, status_changed, due or theme_colours), as one line
asv1() { python3 -I -B -c 'import json, sys
def s1(s): return {k: [s1(x) for x in v] if k == "stories" else v for k, v in s.items() if k not in ("theme", "status_changed", "due")}
d = json.load(open(sys.argv[1]))
print(json.dumps([{"name": e["name"], "stories": [s1(x) for x in e["stories"]]} for e in d["epics"]], sort_keys=True))' "$1"; }
same() { assert "$1: tasks.json unchanged" cmp "$TJ" "$TMP/before.json"; }

echo "-- add-epic, files and modes (A1)"
t add-epic e1
assert_contains "add-epic prints" "$OUT" "added epic e1"
assert "state dir 0700" test "$(stat -c %a "$CLAUDERAPTOR_TASKS_STATE_DIR")" = 700
assert "db 0600" test "$(stat -c %a "$DB")" = 600
assert "tasks.json 0600" test "$(stat -c %a "$TJ")" = 600
assert "tasks.json content" test "$(jq_py "$TJ" 'print(d == {"version": 3, "epics": [{"name": "e1", "repo": None, "stories": []}], "theme_colours": []})')" = True
assert "no temp file left" test -z "$(find "$CLAUDERAPTOR_TASKS_DIR" -maxdepth 1 -name '.tasks-*')"

echo "-- db location (A2)"
d0="$CLAUDERAPTOR_TASKS_STATE_DIR"
unset CLAUDERAPTOR_TASKS_STATE_DIR
t add-epic x1
assert "XDG_STATE_HOME fallback" test -f "$XDG_STATE_HOME/clauderaptor-tasks/tasks.db"
rm -rf "$XDG_STATE_HOME" "$CLAUDERAPTOR_TASKS_DIR"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"
env XDG_STATE_HOME= python3 -I -B "$TS" add-epic x2 >/dev/null
assert "HOME fallback" test -f "$HOME/.local/state/clauderaptor-tasks/tasks.db"
export CLAUDERAPTOR_TASKS_STATE_DIR="$d0"; fresh
t add-epic e1

echo "-- bad and duplicate epics (A3)"
snap
for n in "a/b" "." ".." ".x" ""; do
  t add-epic "$n"; fails "epic '$n'" "tasks: bad epic name"; same "epic '$n'"
done
t add-epic e1; fails "duplicate epic" "tasks: epic e1 exists"; same "duplicate epic"

echo "-- epic folder (A4)"
t add-epic e2
assert_contains "new folder said" "$OUT" "added epic e2 (new folder $CLAUDERAPTOR_TASKS_DIR/e2)"
assert "folder made" test -d "$CLAUDERAPTOR_TASKS_DIR/e2"
mkdir "$CLAUDERAPTOR_TASKS_DIR/e3"
t add-epic e3
assert "existing folder: only the plain line" test "$OUT" = "added epic e3"

echo "-- add (A5, A6)"
mk e1/requests/24.md e1/improvements.md
t add e1 "Přidat nápad" --number 24 --desc "one line" --status "done" --file requests/24.md --file improvements.md#24
assert "add line 1" test "$OUT" = "added @1 e1/24: Přidat nápad (done)"
t add e1 Sub --parent e1/24
assert "add line 2 (unnumbered)" test "$OUT" = "added @2 e1: Sub (idea)"
t add e1 Third
assert "third story" test "$OUT" = "added @3 e1: Third (idea)"
assert "tasks.json first story" test "$(jq_py "$TJ" 's=d["epics"][0]["stories"]; print(list(s[0]), s[0]["title"], s[0]["files"], s[0]["description"], s[0]["status"])')" = "['id', 'number', 'title', 'description', 'status', 'theme', 'status_changed', 'due', 'files', 'stories'] Přidat nápad ['requests/24.md', 'improvements.md#24'] one line done"
assert "tasks.json sub-story" test "$(jq_py "$TJ" 's=d["epics"][0]["stories"]; print(s[0]["stories"][0]["number"], repr(s[0]["stories"][0]["description"]), s[0]["stories"][0]["files"], s[1]["title"])')" = "None '' [] Third"
assert "Czech text kept as is" grep -q "Přidat nápad" "$TJ"
t add e1 A --status in-progress; assert_contains "in-progress stored with a space" "$OUT" "(in progress)"
t add e1 B --status "in progress"; assert_contains "'in progress' accepted" "$OUT" "(in progress)"
t status e1/24 dropped
assert "status line" test "$OUT" = "@1 e1/24: done -> dropped"
t status e1/24 open; assert "bad status exit 2" test "$RC" -eq 2
assert_contains "bad status says invalid choice" "$OUT" "invalid choice: 'open'"
for c in idea "in progress" "done" dropped; do assert_contains "bad status names choice $c" "$OUT" "$c"; done
t add e1 C --status bogus; assert "bad --status exit 2" test "$RC" -eq 2

echo "-- refs (A7)"
t status @2 "done"; assert "status by @id" test "$OUT" = "@2 e1: idea -> done"
t status 24 "done"; fails "bare number" "tasks: no such story 24: write <epic>/<number> or @<id> (tasks.py list shows them)"
for r in @99 e1/99 nope/1 @x; do t status "$r" "done"; fails "ref $r" "tasks: no story $r"; done

echo "-- numbers (A8)"
snap
for n in "a b" "a/b" "@1" ""; do t add e1 T --number "$n"; fails "number '$n'" "tasks: bad number"; same "number '$n'"; done
t add e1 T --number 24; fails "duplicate number" "tasks: number 24 is already used in epic e1 by @1"; same "duplicate number"
t add e2 T --number 24; assert "same number in another epic" test "$OUT" = "added @6 e2/24: T (idea)"

echo "-- parents and epics (A9)"
t add e1 T --parent @99; fails "unknown parent" "tasks: no story @99"
t add e1 T --parent e2/24; fails "parent in another epic" "tasks: the parent e2/24 is in epic e2, not e1"
t add nope T; fails "unknown epic" "tasks: no epic nope; the epics are: e1, e2, e3"
t list nope; fails "list unknown epic" "tasks: no epic nope; the epics are: e1, e2, e3"

echo "-- invalid input (A10)"
snap
t add e1 T --file /etc/x; fails "absolute file" "tasks: bad file /etc/x"; same "absolute file"
t add e1 T --file ../x.md; fails "file with .." "tasks: bad file ../x.md"; same "file with .."
t add e1 T --file "a/../x.md#h"; fails "file with .. inside" "tasks: bad file"; same "file with .. inside"
mk e1/a..b.md
t add e1 T --file a..b.md; assert "a name with .. inside is fine" test "$RC" -eq 0
snap
t add e1 ""; fails "empty title" "tasks: the title is empty"; same "empty title"
t add e1 $'a\nb'; fails "newline title" "tasks: the title must be one line"; same "newline title"
t add e1 T --desc $'a\nb'; fails "newline desc" "tasks: the description must be one line"; same "newline desc"

echo "-- list (A11)"
fresh
t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
t add e1 Parent --number 24 --status in-progress >/dev/null
t add e1 One --parent e1/24 --status "done" >/dev/null
t add e1 Two --parent e1/24 >/dev/null
t add e1 Deep --parent @3 --number 24a >/dev/null
t add e1 Loose >/dev/null
t add e2 Other --number 1 --status dropped >/dev/null
t list
want='e1 (2 open, 0 done)
  @1 24 Parent [in progress, 1/2 done]
    @2 One [done]
    @3 Two [idea, 0/1 done]
      @4 24a Deep [idea]
  @5 Loose [idea]
e2 (0 open, 1 done)
  @6 1 Other [dropped]'
assert "list output" test "$OUT" = "$want"
# a parent with done and idea subs is not done: that is only 1 of 2
t list e1; assert "list e1 only" test "$OUT" = "${want%%$'\ne2'*}"
fresh; t list
assert "empty store hint" test "$OUT" = "no epics yet: add one with tasks.py add-epic <name>"
assert "list made no db" test ! -e "$DB"
rm -rf "$CLAUDERAPTOR_TASKS_DIR"; t list
assert "empty store, no tasks folder" test "$OUT" = "no epics yet: add one with tasks.py add-epic <name>"
assert "still no db" test ! -e "$DB"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"

echo "-- is_done and load (A12)"
fresh; t add-epic e1 >/dev/null
t add e1 P1 --number 1 >/dev/null; t add e1 s --parent e1/1 --status "done" >/dev/null; t add e1 s --parent e1/1 >/dev/null
t add e1 P2 --number 2 >/dev/null; t add e1 s --parent e1/2 --status "done" >/dev/null; t add e1 s --parent e1/2 --status dropped >/dev/null
t add e1 P3 --number 3 >/dev/null; t add e1 mid --parent e1/3 >/dev/null; t add e1 leaf --parent @10 >/dev/null
t add e1 P4 --number 4 --status "done" >/dev/null; t add e1 s --parent e1/4 >/dev/null
t add e1 P5 --number 5 --status dropped >/dev/null; t add e1 s --parent e1/5 >/dev/null
t add e1 P6 --number 6 >/dev/null; t add e1 s --parent e1/6 --status "done" >/dev/null
t list
assert_contains "1 of 2 subs done" "$OUT" "P1 [idea, 1/2 done]"
assert_contains "2 of 2 subs done" "$OUT" "P2 [idea, 2/2 done]"
assert_contains "e1 counts only P2 and P6 as done" "$OUT" "e1 (4 open, 2 done)"
done_of() { python3 -I -B -c "
import importlib.util
s = importlib.util.spec_from_file_location('tasks', '$TS'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
st = m.load('$DB')[0]['stories']; print([m.is_done(x) for x in st])"; }
assert "is_done per parent" test "$(done_of)" = "[False, True, False, False, False, True]"
assert "load equals tasks.json epics" test "$(python3 -I -B -c "
import importlib.util, json
s = importlib.util.spec_from_file_location('tasks', '$TS'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load('$DB') == json.load(open('$TJ'))['epics'], m.load('$TMP/missing.db'))")" = "True []"
assert "load of a missing db made nothing" test ! -e "$TMP/missing.db"
assert "load left no bytecode" test -z "$(find "$ROOT/scripts" -name __pycache__)"

echo "-- tasks folder (A13)"
fresh; mkdir -p "$TMP/A" "$TMP/B"
t add-epic x --tasks-dir "$TMP/A" >/dev/null
assert "--tasks-dir wins" test -f "$TMP/A/tasks.json" -a ! -e "$TMP/B/tasks.json"
fresh; CLAUDERAPTOR_TASKS_DIR="$TMP/B" t add-epic x
assert "env var used" test -f "$TMP/B/tasks.json"
fresh; t add-epic y --tasks-dir "$TMP/none"; fails "missing folder" "tasks: no tasks folder at $TMP/none"
assert "nothing written" test ! -e "$TMP/none" -a ! -e "$DB"
mkdir "$TMP/copy"; cp "$TS" "$TMP/copy/"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$TMP/copy/tasks.py" add-epic z 2>&1)"; RC=$?
fails "no git, no option" "tasks: can't find the tasks folder: give --tasks-dir or set CLAUDERAPTOR_TASKS_DIR"
assert "no db made" test ! -e "$DB"

echo "-- tasks.py alone, with no other script next to it (A2)"
fresh; mkdir -p "$TMP/tdir"
OUT="$(CLAUDERAPTOR_TASKS_DIR="$TMP/tdir" python3 -I -B "$TMP/copy/tasks.py" add-epic e1 2>&1)"; RC=$?
assert "alone: add-epic exits 0" test "$RC" -eq 0
assert "alone: tasks.json written" test -f "$TMP/tdir/tasks.json"
fresh; git init -q "$TMP/alonerepo"
OUT="$(CLAUDERAPTOR_TASKS_DIR="$TMP/tdir" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/alonerepo/state" python3 -I -B "$TMP/copy/tasks.py" add-epic e1 2>&1)"; RC=$?
assert "alone: a state dir in a work tree exits 2" test "$RC" -eq 2
assert_contains "alone: the refusal names the work tree" "$OUT" "refusing to write $TMP/alonerepo/state/tasks.db: it is inside the git work tree $TMP/alonerepo"
assert "alone: nothing written there" test ! -e "$TMP/alonerepo/state"

echo "-- work_tree_of follows links and sees a worktree's .git file (A2)"
fresh; git init -q "$TMP/lrepo"; ln -s "$TMP/lrepo" "$TMP/lnk"
OUT="$(CLAUDERAPTOR_TASKS_DIR="$TMP/tdir" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/lnk/state" python3 -I -B "$TMP/copy/tasks.py" add-epic e1 2>&1)"; RC=$?
assert "link into a repo: exit 2" test "$RC" -eq 2
assert_contains "link into a repo: the refusal names the real work tree" "$OUT" "it is inside the git work tree $TMP/lrepo"
assert "link into a repo: nothing written" test ! -e "$TMP/lrepo/state"
M2="$TMP/m2"; mkdir -p "$M2"; git init -q "$M2"; git -C "$M2" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i; git -C "$M2" worktree add -q "$TMP/wt2" 2>/dev/null
assert "the worktree's .git is a file" test -f "$TMP/wt2/.git"
OUT="$(CLAUDERAPTOR_TASKS_DIR="$TMP/tdir" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/wt2/state" python3 -I -B "$TMP/copy/tasks.py" add-epic e1 2>&1)"; RC=$?
assert "inside a worktree: exit 2" test "$RC" -eq 2
assert_contains "inside a worktree: the refusal names it" "$OUT" "it is inside the git work tree $TMP/wt2"
assert "inside a worktree: nothing written" test ! -e "$TMP/wt2/state"

echo "-- worktree uses the main checkout's tasks/ (A14)"
fresh; M="$TMP/main"; mkdir -p "$M/scripts" "$M/tasks"
cp "$TS" "$M/scripts/"; touch "$M/tasks/.gitkeep"
git init -q "$M"; git -C "$M" add -A; git -C "$M" commit -q -m i; git -C "$M" worktree add -q "$TMP/wt" 2>/dev/null
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$TMP/wt/scripts/tasks.py" add-epic w 2>&1)"; RC=$?
assert "worktree run ok" test "$RC" -eq 0
assert "main's tasks.json written" test -f "$M/tasks/tasks.json"
assert "worktree has none" test ! -e "$TMP/wt/tasks/tasks.json"
rm "$M/tasks/tasks.json"; rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$M/scripts/tasks.py" add-epic w 2>&1)"; RC=$?
assert "main's own copy writes the same file" test -f "$M/tasks/tasks.json"
# tasks itself, not tasks/tasks.json: git refuses a path beyond a link, and tasks may be a link into private/
# A copy made with git archive (the queue's test reviews) has no .git; in a worktree .git is a file
if [ -e "$ROOT/.git" ]; then
  assert "the repo's tasks folder (and its tasks.json) is gitignored" git -C "$ROOT" check-ignore -q tasks
else
  echo "  skipped: 'tasks is gitignored': $ROOT has no .git"
fi

echo "-- db inside a git work tree (A15)"
fresh; git init -q "$TMP/repo"
CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/repo/state" t add-epic e1
fails "db in a repo" "refusing to write $TMP/repo/state/tasks.db: it is inside the git work tree $TMP/repo"
assert "no db made in the repo" test ! -e "$TMP/repo/state"

echo "-- tasks.json cannot be written (A16)"
fresh; t add-epic e1 >/dev/null
rm "$TJ"; mkdir "$TJ"
t add e1 T; fails "tasks.json a directory" "tasks: can't write $TJ:"
assert_contains "says nothing changed" "$OUT" "; nothing changed"
t list; assert_not_contains "no new story" "$OUT" "T ["
assert "no temp file left" test -z "$(find "$CLAUDERAPTOR_TASKS_DIR" -maxdepth 1 -name '.tasks-*')"
rmdir "$TJ"

echo "-- empty-db guard (A17)"
fresh; t add-epic e1; assert "no tasks.json: ok" test "$RC" -eq 0
fresh; echo '{"version": 1, "epics": []}' > "$TJ"; t add-epic e1; assert "empty backup: ok" test "$RC" -eq 0
for content in '{"version": 1, "epics": [{"name": "old", "stories": []}]}' 'not json' '[]'; do
  fresh; printf '%s\n' "$content" > "$TJ"; snap
  t add-epic e1
  fails "backup '${content:0:12}'" "tasks: $TJ holds a backup but the db $DB has no epics: it would be overwritten. Restore it with tasks.py import, or move the file away to start a new store; nothing changed"
  same "backup '${content:0:12}'"
  t list; assert "no epics after refusal" test "$OUT" = "no epics yet: add one with tasks.py add-epic <name>"
done

echo "-- concurrent adds (A18)"
fresh; t add-epic e1 >/dev/null
for i in 1 2 3 4 5 6 7 8; do (python3 -I -B "$TS" add e1 "T$i" >"$TMP/c$i.out" 2>&1; echo $? >"$TMP/c$i.rc") & done
wait
assert "all 8 exit 0" test "$(cat "$TMP"/c?.rc | sort -u | tr '\n' ' ')" = "0 "
t list e1; assert "list shows 8" test "$(grep -c ' \[idea\]' <<<"$OUT")" -eq 8
assert "tasks.json holds 8" test "$(jq_py "$TJ" 'print(len(d["epics"][0]["stories"]))')" = 8

echo "-- review fixes: status saves, one-line checks, fallbacks"
fresh; t add-epic e1 >/dev/null; t add e1 T --number 24 >/dev/null
t add e1 T --number $'24\n'; fails "number with a trailing newline" "tasks: bad number"
t status e1/24 "done"
assert "status saved in tasks.json" test "$(jq_py "$TJ" 'print(d["epics"][0]["stories"][0]["status"])')" = "done"
t list; assert_contains "status saved, seen in list" "$OUT" "@1 24 T [done]"
t status @1 "dropped"
assert "@id on a numbered story prints epic/number" test "$OUT" = "@1 e1/24: done -> dropped"
snap
t add e1 "   "; fails "whitespace title" "tasks: the title is empty"; same "whitespace title"
t add e1 T --file ""; fails "empty file" "tasks: bad file"; same "empty file"
t add e1 T --file "#h"; fails "file with only a heading" "tasks: bad file"; same "file with only a heading"
t add e1 T --file $'a\nb'; fails "newline file" "tasks: the file must be one line"; same "newline file"
t add e1 $'a\rb'; fails "CR title" "tasks: the title must be one line"; same "CR title"
t add-epic $'a\nb'; fails "newline epic name" "tasks: the epic name must be one line"; same "newline epic name"
touch "$CLAUDERAPTOR_TASKS_DIR/blocked"
t add-epic blocked; assert "folder fallback: exit 0" test "$RC" -eq 0
assert_contains "folder fallback message" "$OUT" "added epic blocked (could not create the folder $CLAUDERAPTOR_TASKS_DIR/blocked: "
assert "folder fallback: epic stored" test "$(jq_py "$TJ" 'print([e["name"] for e in d["epics"]])')" = "['e1', 'blocked']"
fresh; t list e1; fails "list on a store with no epics" "tasks: no epic e1; the epics are: (none)"
t add e1 T; fails "add on a store with no epics" "tasks: no epic e1; the epics are: (none)"
mkdir -p "$CLAUDERAPTOR_TASKS_STATE_DIR"; echo "this is not a database, just text" > "$DB"
t add-epic e1; fails "db that is not sqlite" "tasks: db error: "
assert_contains "db error says nothing changed" "$OUT" "; nothing changed"
fresh

echo "-- second review round"
fresh; t add-epic e1 >/dev/null; t add e1 T --number 1 >/dev/null
t status e1/1 in-progress
assert "status in-progress prints and stores 'in progress'" test "$OUT" = "@1 e1/1: idea -> in progress"
assert "tasks.json holds 'in progress'" test "$(jq_py "$TJ" 'print(d["epics"][0]["stories"][0]["status"])')" = "in progress"
ln "$TJ" "$TMP/hardlink.json"; cp "$TJ" "$TMP/hardlink.before"
t add e1 U; assert "tasks.json replaced, not written in place" cmp "$TMP/hardlink.json" "$TMP/hardlink.before"
assert "and the new tasks.json has the change" grep -q '"U"' "$TJ"
assert "schema_version holds 3" test "$(python3 -I -B -c "import sqlite3,sys; c = sqlite3.connect(sys.argv[1]); print(c.execute('SELECT version FROM schema_version').fetchall(), c.execute('SELECT MAX(version) FROM schema_version').fetchone()[0])" "$DB")" = "[(3,)] 3"
chmod 644 "$DB"; t add e1 V
assert "an existing db is tightened to 0600" test "$(stat -c %a "$DB")" = 600
t list --tasks-dir "$TMP/A"; assert "list accepts --tasks-dir" test "$RC" -eq 0
assert_contains "list --tasks-dir lists" "$OUT" "@1 1 T [in progress]"
fresh; HASHSTATE="$TMP/a#b"
CLAUDERAPTOR_TASKS_STATE_DIR="$HASHSTATE" t add-epic e1
CLAUDERAPTOR_TASKS_STATE_DIR="$HASHSTATE" t add e1 T --number 1 >/dev/null
CLAUDERAPTOR_TASKS_STATE_DIR="$HASHSTATE" t list
assert "list with a # in the state dir" test "$OUT" = "$(printf 'e1 (1 open, 0 done)\n  @1 1 T [idea]')"
CLAUDERAPTOR_TASKS_STATE_DIR="$HASHSTATE" t status @1 "done"
assert "status @id with a # in the state dir" test "$OUT" = "@1 e1/1: idea -> done"
fresh

echo "-- third review round"
fresh; mkdir -p "$DB"
t add-epic e1; fails "tasks.db is a directory" "tasks: $DB: Is a directory"
if [ "$(id -u)" -ne 0 ]; then
  fresh; mkdir "$TMP/ro"; chmod 555 "$TMP/ro"
  CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/ro/s" t add-epic e1
  fails "state dir under a read-only folder" "tasks: $TMP/ro/s: Permission denied"
  chmod 755 "$TMP/ro"
fi
fresh; mkdir "$TMP/nogit"; cp "$TS" "$TMP/nogit/"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR PATH="$TMP/nobin" /usr/bin/python3 -I -B "$TMP/nogit/tasks.py" add-epic e1 2>&1)"; RC=$?
fails "git missing" "tasks: git: No such file or directory"
fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
t add e1 A >/dev/null; t add e1 B >/dev/null; t add e1 C --parent @1 >/dev/null; t add e2 D >/dev/null; t add e1 E --parent @1 >/dev/null
assert "epic pos 1, 2" test "$(python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT name, pos FROM epics ORDER BY id').fetchall())" "$DB")" = "[('e1', 1), ('e2', 2)]"
assert "story pos per sibling group" test "$(python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT title, pos FROM stories ORDER BY id').fetchall())" "$DB")" = "[('A', 1), ('B', 2), ('C', 1), ('D', 1), ('E', 2)]"
fresh; t add-epic e1 >/dev/null; mk e1/a.md e1/b.md; t add e1 "Přidat" --number 1 --file a.md --file "b.md#h" >/dev/null
D="$(jq_py "$TJ" 'print(d["epics"][0]["stories"][0]["status_changed"])')"
printf '%s\n' '{' '  "version": 3,' '  "epics": [' '    {' '      "name": "e1",' '      "repo": null,' '      "stories": [' '        {' '          "id": 1,' '          "number": "1",' '          "title": "Přidat",' '          "description": "",' '          "status": "idea",' '          "theme": null,' "          \"status_changed\": \"$D\"," '          "due": null,' '          "files": [' '            "a.md",' '            "b.md#h"' '          ],' '          "stories": []' '        }' '      ]' '    }' '  ],' '  "theme_colours": []' '}' > "$TMP/expected.json"
assert "tasks.json raw text, indent 2" cmp "$TJ" "$TMP/expected.json"
fresh

echo "-- fourth review round"
fresh; t add-epic e1 >/dev/null; t add e1 T >/dev/null; snap
for r in '@²' '@99999999999999999999'; do
  t status "$r" "done"; fails "status $r" "tasks: no story $r"
  t add e1 U --parent "$r"; fails "--parent $r" "tasks: no story $r"
done
same "bad @ refs"
t status @9223372036854775807 "done"; fails "largest sqlite id, absent" "tasks: no story @9223372036854775807"
t status @9223372036854775808 "done"; fails "first id past the range" "tasks: no story @9223372036854775808"
t add-epic @a; fails "epic name starting with @" "tasks: bad epic name '@a': one folder name, not empty, no /, not starting with . or @ (@ starts an @<id> ref)"
same "epic @a"
fresh

echo "-- move: the four options (A1)"
# order: the ids of e1's top-level stories, from list and from tasks.json
order() { t list e1; local l j; l="$(grep -oE '^  @[0-9]+' <<<"$OUT" | tr -d ' @' | tr '\n' ' ')"
  j="$(jq_py "$TJ" 'print(" ".join(str(s["id"]) for s in d["epics"][0]["stories"]), end=" ")')"
  [ "$l" = "$j" ] && echo "${l% }" || echo "list '$l' != tasks.json '$j'"; }
fresh; t add-epic e1 >/dev/null
for i in 1 2 3 4; do t add e1 "S$i" --number "$i" >/dev/null; done
t move e1/4 --first; assert "move --first line" test "$OUT" = "@4 e1/4: position 4 -> 1 of 4"
assert "move --first order" test "$(order)" = "4 1 2 3"
t move e1/4 --last; assert "move --last line" test "$OUT" = "@4 e1/4: position 1 -> 4 of 4"
assert "move --last order" test "$(order)" = "1 2 3 4"
t move e1/4 --before e1/2; assert "move --before line" test "$OUT" = "@4 e1/4: position 4 -> 2 of 4"
assert "move --before order" test "$(order)" = "1 4 2 3"
t move e1/1 --after e1/2; assert "move --after line" test "$OUT" = "@1 e1/1: position 1 -> 3 of 4"
assert "move --after order" test "$(order)" = "4 2 1 3"

echo "-- move boundaries (A2)"
t move e1/4 --last >/dev/null; t move e1/1 --first >/dev/null
assert "back to 1 2 3 4" test "$(order)" = "1 2 3 4"
t move e1/1 --first; assert "--first on the first" test "$OUT" = "@1 e1/1: position 1 -> 1 of 4"
assert "--first on the first keeps the order" test "$(order)" = "1 2 3 4"
t move e1/4 --last; assert "--last on the last" test "$OUT" = "@4 e1/4: position 4 -> 4 of 4"
assert "--last on the last keeps the order" test "$(order)" = "1 2 3 4"
t move e1/3 --before e1/1; assert "--before the first sibling" test "$OUT" = "@3 e1/3: position 3 -> 1 of 4"
assert "--before the first: now first" test "$(order)" = "3 1 2 4"
t move e1/3 --after e1/4; assert "--after the last sibling" test "$OUT" = "@3 e1/3: position 1 -> 4 of 4"
assert "--after the last: now last" test "$(order)" = "1 2 4 3"
t add e1 Kid --parent e1/1 >/dev/null
t move @5 --first; assert "only child" test "$OUT" = "@5 e1: position 1 -> 1 of 1"

echo "-- move of a sub-story (A3)"
for k in K1 K2 K3; do t add e1 "$k" --parent e1/2 >/dev/null; done
t move @8 --first; assert "sub-story line" test "$OUT" = "@8 e1: position 3 -> 1 of 3"
assert "top level unchanged" test "$(order)" = "1 2 4 3"
assert "each group's pos is 1..n; parent 2's order" test "$(python3 -I -B -c "
import sqlite3, sys
g = {}
for p, pos, i in sqlite3.connect(sys.argv[1]).execute('SELECT parent_id, pos, id FROM stories ORDER BY pos'):
    g.setdefault(p, []).append((pos, i))
print(all([x[0] for x in v] == list(range(1, len(v) + 1)) for v in g.values()), [x[1] for x in g[2]])" "$DB")" = "True [8, 6, 7]"

echo "-- move refusals (A4)"
t add-epic e2 >/dev/null; t add e2 X --number 1 >/dev/null; snap
sib="move reorders a story only among the stories with the same epic and parent"
t move e1/1 --before @6; fails "target under another parent" "tasks: @6 is not a sibling of e1/1: $sib"; same "other parent"
t move e1/1 --after e2/1; fails "target in another epic" "tasks: e2/1 is not a sibling of e1/1: $sib"; same "other epic"
t move e1/1 --before e1/1; fails "itself" "tasks: can't move e1/1 before or after itself"; same "itself"
t move e1/1 --after @1; fails "itself by @id" "tasks: can't move e1/1 before or after itself"; same "itself by @id"
t move e1/1; fails "no option" "one of the arguments --before --after --first --last is required"; same "no option"
t move e1/1 --first --last; fails "two options" "not allowed with argument"; same "two options"
t move @99 --first; fails "unknown story" "tasks: no story @99"; same "unknown story"
t move e1/1 --before @99; fails "unknown target" "tasks: no story @99"; same "unknown target"
for o in --before --after; do
  t move e1/1 "$o" ""; fails "empty $o ref" "tasks: no such story : write <epic>/<number> or @<id> (tasks.py list shows them)"
  same "empty $o ref"
done

echo "-- concurrent moves (A5)"
fresh; t add-epic e1 >/dev/null
for i in 1 2 3 4 5 6; do t add e1 "M$i" >/dev/null; done
for i in 1 2 3 4 5 6; do (python3 -I -B "$TS" move "@$i" --first >"$TMP/m$i.out" 2>&1; echo $? >"$TMP/m$i.rc") & done
wait
assert "all 6 moves exit 0" test "$(cat "$TMP"/m?.rc | sort -u | tr '\n' ' ')" = "0 "
assert "pos is 1..6" test "$(python3 -I -B -c "import sqlite3,sys; print(sorted(r[0] for r in sqlite3.connect(sys.argv[1]).execute('SELECT pos FROM stories')))" "$DB")" = "[1, 2, 3, 4, 5, 6]"
t list e1; assert "list shows 6" test "$(grep -c ' M[1-6] \[idea\]' <<<"$OUT")" -eq 6

echo "-- import: restore into an empty db (A6)"
fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
mk e1/a.md
t add e1 "Přidat nápad" --number 24 --file "a.md#nadpis" --desc "Popis s háčky" >/dev/null
t add e1 "Podúkol" --parent e1/24 --number 24a --due 2031-02-03 >/dev/null
t add e1 "Hluboký" --parent @2 --status "done" >/dev/null
t add e1 "Nápad bez čísla" >/dev/null
t add e1 "Druhý" --number 25 --due 2032-12-31 >/dev/null; t move e1/25 --first >/dev/null
t add e2 "Jiný" --number 1 --status dropped >/dev/null
t list; LIST0="$OUT"; cp "$TJ" "$TMP/a6.json"
rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR"
t import; assert "restore exit 0" test "$RC" -eq 0
assert "restore line" test "$OUT" = "imported 2 epics, 6 stories from $TJ"
assert "tasks.json byte-identical" cmp "$TJ" "$TMP/a6.json"
t list; assert "list as before" test "$OUT" = "$LIST0"
assert "load(db) equals the copy" test "$(python3 -I -B -c "
import importlib.util, json, sys
s = importlib.util.spec_from_file_location('tasks', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load(sys.argv[2]) == json.load(open(sys.argv[3]))['epics'])" "$TS" "$DB" "$TMP/a6.json")" = True

echo "-- import keeps the ids (A7)"
fresh
printf '%s\n' '{"version": 1, "epics": [{"name": "e1", "stories": [{"id": 3, "number": "1", "title": "Three", "description": "", "status": "idea", "files": [], "stories": [{"id": 9, "number": null, "title": "Nine", "description": "", "status": "idea", "files": ["n.md"], "stories": []}]}]}]}' > "$TMP/a7.json"
t import "$TMP/a7.json"; assert "import a hand-written file" test "$OUT" = "imported 1 epics, 2 stories from $TMP/a7.json"
t status @9 "done"; assert "status of a kept id" test "$OUT" = "@9 e1: idea -> done"
t add e1 New; assert "next id after the largest" test "$OUT" = "added @10 e1: New (idea)"
assert "new story listed last" test "$(order)" = "3 10"
t add e1 Sub --parent @3; assert "add under a kept id" test "$OUT" = "added @11 e1: Sub (idea)"
assert "nested under 3" test "$(jq_py "$TJ" 'print([s["id"] for s in d["epics"][0]["stories"][0]["stories"]])')" = "[9, 11]"
t move @9 --first; assert "move a kept id" test "$OUT" = "@9 e1: position 1 -> 1 of 2"

echo "-- import into a db with data, --replace (A8, A9)"
fresh; t add-epic only1 >/dev/null; snap; t list; LIST0="$OUT"
notempty() { echo "tasks: the db $DB is not empty ($1 epics, $2 stories): give --replace to replace them all; nothing changed"; }
t import "$TMP/a7.json"; fails "not empty" "$(notempty 1 0)"; same "not empty"
t list; assert "not empty: list unchanged" test "$OUT" = "$LIST0"
t add only1 Old >/dev/null; t list; LIST0="$OUT"
rm "$TJ"; mkdir "$TJ"
t import "$TMP/a7.json" --replace; fails "tasks.json a directory" "tasks: can't write $TJ: "
assert_contains "can't write: nothing changed" "$OUT" "; nothing changed"
t list; assert "old db kept" test "$OUT" = "$LIST0"
rmdir "$TJ"
t import "$TMP/a7.json" --replace
assert "--replace line" test "$OUT" = "imported 1 epics, 2 stories from $TMP/a7.json (replaced 1 epics, 1 stories)"
t list; assert "only the file's data" test "$OUT" = "$(printf 'e1 (1 open, 0 done)\n  @3 1 Three [idea, 0/1 done]\n    @9 Nine [idea]')"
t status @1 "done"; fails "old id gone" "tasks: no story @1"
assert "tasks.json equals the file (as version 1)" test "$(asv1 "$TJ")" = "$(asv1 "$TMP/a7.json")"

echo "-- import: bad files (A10)"
mkdir -p "$TMP/bad"
python3 -I -B - "$TMP/bad" <<'PY' > "$TMP/bad/cases"
import json, sys
d = sys.argv[1]
def st(i, **kw):
    s = {"id": i, "number": None, "title": "T", "description": "", "status": "idea", "files": [], "stories": []}
    s.update(kw)
    return s
ok = {"name": "ok", "stories": [st(50, number="1")]}
def f(*rest): return {"version": 1, "epics": [ok] + list(rest)}
def e(*stories): return {"name": "e1", "stories": list(stories)}
notitle = st(1); del notitle["title"]
titel = st(1); titel["titel"] = "x"
P = "epics[1].stories[0]"
cases = [
    ("notjson", "not json", "not JSON (Expecting value: line 1 column 1 (char 0))"),
    ("list", [], "top level: a list, not an object"),
    ("noepics", {"version": 1}, "epics: missing"),
    ("epicsstr", {"version": 1, "epics": "x"}, "epics: a string, not a list"),
    ("slash", f({"name": "a/b", "stories": []}), "epics[1].name: bad epic name 'a/b': one folder name, not empty, no /, not starting with . or @ (@ starts an @<id> ref)"),
    ("twoe1", f(e(), e()), "epics[2].name: e1 is used twice"),
    ("epicnum", f(5), "epics[1]: a number, not an object"),
    ("epicnokey", f({"name": "x"}), "epics[1]: missing key stories"),
    ("namenull", f({"name": None, "stories": []}), "epics[1].name: null, not a string"),
    ("notitle", f(e(notitle)), P + ": missing key title"),
    ("titel", f(e(titel)), P + ": unknown key titel"),
    ("status", f(e(st(1, status="open"))), P + '.status: bad status "open": use idea, in progress, done, dropped'),
    ("number", f(e(st(1, number="a b"))), P + ".number: bad number 'a b': use letters, digits, . - and _"),
    ("dupnum", f(e(st(1, number="24", stories=[st(2, number="24")]))), P + ".stories[0].number: number 24 is already used in epic e1 by @1"),
    ("dupid", f(e(st(3)), {"name": "e2", "stories": [st(3)]}), "epics[2].stories[0].id: 3 is used twice"),
    ("dotdot", f(e(st(1, files=["../x"]))), P + ".files[0]: bad file ../x: use a relative path without .. and an optional #heading"),
    ("filestr", f(e(st(1, files="a.md"))), P + ".files: a string, not a list"),
    ("filebool", f(e(st(1, files=[True]))), P + ".files[0]: true/false, not a string"),
    ("nltitle", f(e(st(1, title="a\nb"))), P + ".title: the title must be one line"),
    ("emptytitle", f(e(st(1, title=" "))), P + ".title: the title is empty"),
    ("descnum", f(e(st(1, description=5))), P + ".description: a number, not a string"),
    ("nldesc", f(e(st(1, description="a\nb"))), P + ".description: the description must be one line"),
    ("substr", f(e(st(1, stories="x"))), P + ".stories: a string, not a list"),
    ("numint", f(e(st(1, number=24))), P + ".number: bad number 24: use letters, digits, . - and _"),
    ("titleint", f(e(st(1, title=5))), P + ".title: a number, not a string"),
    ("titlefloat", f(e(st(1, title=1.5))), P + ".title: a number, not a string"),
    ("epicsobj", {"version": 1, "epics": {}}, "epics: an object, not a list"),
    ("storyobj", f(e({})), P + ": missing key id, number, title, description, status, files, stories"),
]
def st2(i, **kw):
    s = st(i, theme=None, status_changed=None)
    s.update(kw)
    return s
def f2(*rest, colours=None):
    return {"version": 2, "epics": [{"name": "ok", "repo": None, "stories": [st2(50, number="1")]}] + list(rest),
            "theme_colours": [] if colours is None else colours}
def e2(*stories, repo=None): return {"name": "e1", "repo": repo, "stories": list(stories)}
def tc(repo, theme, colour): return {"repo": repo, "theme": theme, "colour": colour}
nocolours = f2(); del nocolours["theme_colours"]
cases += [
    ("v1theme", f(e(st(1, theme="A"))), P + ": unknown key theme"),
    ("v2storyv1", f2(e2(st(1))), P + ": missing key theme, status_changed"),
    ("v2norepo", f2({"name": "e1", "stories": []}), "epics[1]: missing key repo"),
    ("badrepo", f2(e2(repo="a b")), "epics[1].repo: bad repo 'a b': use letters, digits, . - and _"),
    ("repoint", f2(e2(repo=5)), "epics[1].repo: a number, not a string"),
    ("nltheme", f2(e2(st2(1, theme="a\nb"))), P + ".theme: the theme must be one line"),
    ("blanktheme", f2(e2(st2(1, theme="  "))), P + ".theme: the theme is empty"),
    ("themeint", f2(e2(st2(1, theme=5))), P + ".theme: a number, not a string"),
    ("baddate", f2(e2(st2(1, status_changed="2020-01-01"))), P + '.status_changed: bad date "2020-01-01": use YYYY-MM-DDTHH:MM:SSZ (UTC)'),
    ("baddate13", f2(e2(st2(1, status_changed="2020-13-01T00:00:00Z"))), P + '.status_changed: bad date "2020-13-01T00:00:00Z": use YYYY-MM-DDTHH:MM:SSZ (UTC)'),
    ("dateint", f2(e2(st2(1, status_changed=5))), P + ".status_changed: a number, not a string"),
    ("black", f2(colours=[tc("r", "A", "black")]), 'theme_colours[0].colour: bad colour "black": use blue, teal, green, amber, orange, red, pink, violet'),
    ("duptheme", f2(colours=[tc("r", "A", "blue"), tc("r", "A", "teal")]), "theme_colours[1]: theme A in r is listed twice"),
    ("dupnorepo", f2(colours=[tc(None, "A", "blue"), tc(None, " A", "teal")]), "theme_colours[1]: theme A (no repo) is listed twice"),
    ("tcbadrepo", f2(colours=[tc("a/b", "A", "blue")]), "theme_colours[0].repo: bad repo 'a/b': use letters, digits, . - and _"),
    ("tcnokey", f2(colours=[{"repo": None, "theme": "A"}]), "theme_colours[0]: missing key colour"),
    ("coloursobj", dict(f2(), theme_colours={}), "theme_colours: an object, not a list"),
    ("nocolours", nocolours, "theme_colours: missing"),
    ("v1colours", dict(f(), theme_colours=[tc("a b", "x", "black")]), "theme_colours: only from version 2 on"),
]
def st3(i, **kw):
    s = st2(i, due=None)
    s.update(kw)
    return s
def f3(*stories):
    return {"version": 3, "epics": [{"name": "ok", "repo": None, "stories": [st3(50)]}, e2(*stories)], "theme_colours": []}
cases += [
    ("v1due", f(e(st(1, due="2031-02-03"))), P + ": unknown key due"),
    ("v2due", f2(e2(st2(1, due="2031-02-03"))), P + ": unknown key due"),
    ("nodue", f3(st2(1)), P + ": missing key due"),
    ("dueint", f3(st3(1, due=5)), P + ".due: a number, not a string"),
    ("dueempty", f3(st3(1, due="")), P + '.due: bad due date "": use YYYY-MM-DD, a real calendar day'),
    ("due30feb", f3(st3(1, due="2031-02-30")), P + '.due: bad due date "2031-02-30": use YYYY-MM-DD, a real calendar day'),
]
for name, data, reason in cases:
    with open("%s/%s.json" % (d, name), "w") as out:
        out.write(data if isinstance(data, str) else json.dumps(data))
    print("%s\t%s" % (name, reason))
PY
printf '\xff\n' > "$TMP/bad/latin.json"; printf 'latin\tnot JSON (\n' >> "$TMP/bad/cases"
printf 'missing\tNo such file or directory\n' >> "$TMP/bad/cases"
fresh; t add-epic e1 >/dev/null; t add e1 Keep --number 1 >/dev/null; snap; t list; LIST0="$OUT"
while IFS=$'\t' read -r name reason; do
  t import "$TMP/bad/$name.json" --replace
  fails "bad file $name" "tasks: can't import $TMP/bad/$name.json: $reason"
  [ "$name" = latin ] || assert_contains "bad file $name: ends with nothing changed" "$OUT" "$reason; nothing changed"
  same "bad file $name"
  t list; assert "bad file $name: list unchanged" test "$OUT" = "$LIST0"
done < "$TMP/bad/cases"
for name in slash missing; do
  fresh; t import "$TMP/bad/$name.json"; fails "fresh store, $name" "tasks: can't import $TMP/bad/$name.json: "
  assert "fresh store, $name: no db" test ! -e "$DB" -a ! -e "$CLAUDERAPTOR_TASKS_STATE_DIR"
done
printf '%s\n' '{"version": 1, "epics": [{"name": "e1", "stories": [{"id": 1, "number": null, "title": "a\ud800", "description": "", "status": "idea", "files": [], "stories": []}]}]}' > "$TMP/surrogate.json"
fresh; t import "$TMP/surrogate.json"
fails "lone surrogate" "tasks: can't import $TMP/surrogate.json: epics[0].stories[0].title: not valid UTF-8 (surrogates not allowed); nothing changed"
assert "lone surrogate: no db" test ! -e "$DB"
python3 -I -B -c 'print("[" * 100000)' > "$TMP/deep.json"
fresh; t import "$TMP/deep.json"
# 3.10's decoder hits its recursion limit; newer ones reach the end of the input ("Expecting value")
fails "deep nesting" "tasks: can't import $TMP/deep.json: not JSON ("
assert "deep nesting: the output starts with the can't import line" test "${OUT%%"tasks: can't import $TMP/deep.json: not JSON ("*}" = ""
assert "deep nesting: ends with nothing changed" test "${OUT%"); nothing changed"}" != "$OUT"
assert "deep nesting: no traceback" test "$(grep -c Traceback <<<"$OUT")" = 0
assert "deep nesting: no db" test ! -e "$DB"
# chain <n>: writes $TMP/chain<n>.json, one epic with stories nested n levels deep (valid JSON on every Python)
chain() {
  python3 -I -B -c 'import json,sys
n = int(sys.argv[1]); kids = []
for i in range(n, 0, -1):
    kids = [{"id": i, "number": None, "title": "s%d" % i, "description": "", "status": "idea", "files": [], "stories": kids}]
json.dump({"version": 1, "epics": [{"name": "e1", "stories": kids}]}, open(sys.argv[2], "w"))' "$1" "$TMP/chain$1.json"
}
# place <n>: the path of the story at level n
place() { local p="epics[0].stories[0]" i; for ((i = 1; i < $1; i++)); do p+=".stories[0]"; done; echo "$p"; }
chain 100; fresh; t import "$TMP/chain100.json"
assert "nested 100 deep: imported" test "$RC:$OUT" = "0:imported 1 epics, 100 stories from $TMP/chain100.json"
assert "nested 100 deep: tasks.json equals the file (as version 1)" test "$(asv1 "$TJ")" = "$(asv1 "$TMP/chain100.json")"
for n in 101 400; do
  chain "$n"; fresh; t import "$TMP/chain$n.json"
  fails "nested $n deep" "tasks: can't import $TMP/chain$n.json: $(place 101): nested deeper than 100 levels; nothing changed"
  assert "nested $n deep: no traceback" test "$(grep -c Traceback <<<"$OUT")" = 0
  assert "nested $n deep: no db" test ! -e "$DB"
done

echo "-- import: id and version boundaries (A11)"
idfile() { printf '{"version": %s, "epics": [{"name": "e1", "stories": [{"id": %s, "number": null, "title": "T", "description": "", "status": "idea", "files": [], "stories": []}%s]}]}\n' "$1" "$2" "$3" > "$TMP/id.json"; }
fresh; idfile 1 1 ', {"id": 9223372036854775807, "number": null, "title": "Max", "description": "", "status": "idea", "files": [], "stories": []}'
t import "$TMP/id.json"; assert "ids 1 and 2^63-1 imported" test "$OUT" = "imported 1 epics, 2 stories from $TMP/id.json"
t list; assert_contains "largest id listed" "$OUT" "@9223372036854775807 Max [idea]"
for id in 0 -1 9223372036854775808 '"3"' true 1.0; do
  fresh; idfile 1 "$id" ""; t import "$TMP/id.json"
  fails "id $id" "tasks: can't import $TMP/id.json: epics[0].stories[0].id: bad id $id: use an integer from 1 to 9223372036854775807; nothing changed"
  assert "id $id: no db" test ! -e "$DB"
done
fresh; idfile 1 1 ""; t import "$TMP/id.json"; assert "version 1 accepted" test "$RC:$OUT" = "0:imported 1 epics, 1 stories from $TMP/id.json"
fresh; printf '%s\n' '{"version": 2, "epics": [{"name": "e1", "repo": null, "stories": [{"id": 1, "number": null, "title": "T", "description": "", "status": "idea", "theme": null, "status_changed": null, "files": [], "stories": []}]}], "theme_colours": []}' > "$TMP/v2.json"
t import "$TMP/v2.json"; assert "version 2 accepted" test "$RC:$OUT" = "0:imported 1 epics, 1 stories from $TMP/v2.json"
assert "version 2: no due date" test "$(jq_py "$TJ" 'print(d["version"], d["epics"][0]["stories"][0]["due"])')" = "3 None"
fresh; sed 's/"version": 2/"version": 3/; s/"files"/"due": null, "files"/' "$TMP/v2.json" > "$TMP/v3.json"
t import "$TMP/v3.json"; assert "version 3 accepted" test "$RC:$OUT" = "0:imported 1 epics, 1 stories from $TMP/v3.json"
for v in 0 4 '"3"' '"1"' true null; do
  fresh; idfile "$v" 1 ""; t import "$TMP/id.json"
  fails "version $v" "tasks: can't import $TMP/id.json: version $v, but this tasks.py reads version 1, 2 or 3; nothing changed"
done
fresh; printf '{"epics": []}\n' > "$TMP/nov.json"; t import "$TMP/nov.json"
fails "no version" "tasks: can't import $TMP/nov.json: version null, but this tasks.py reads version 1, 2 or 3; nothing changed"

echo "-- import of another file into an empty db (A12)"
guard() { echo "tasks: $TJ holds a backup but the db $DB has no epics: it would be overwritten. Restore it with tasks.py import, or move the file away to start a new store; nothing changed"; }
for opt in "" --replace; do
  fresh; printf '%s\n' '{"version": 1, "epics": [{"name": "old", "stories": []}]}' > "$TJ"; snap
  t import "$TMP/a7.json" $opt; fails "other file over a backup ${opt:-plain}" "$(guard)"; same "other file ${opt:-plain}"
  t list; assert "other file ${opt:-plain}: no epics" test "$OUT" = "no epics yet: add one with tasks.py add-epic <name>"
done
fresh; echo '{"version": 1, "epics": []}' > "$TJ"; t import "$TMP/a7.json"; assert "empty backup: other file imported" test "$RC" -eq 0
fresh; echo '{"version": 1, "epics": []}' > "$TMP/empty.json"; t import "$TMP/empty.json"
assert "empty file into a fresh store" test "$OUT" = "imported 0 epics, 0 stories from $TMP/empty.json"
printf '%s\n' '{"version": 1, "epics": [{"name": "e1", "stories": [{"id": 1, "number": "1", "title": "A", "description": "", "status": "idea", "files": [], "stories": []}]}, {"name": "e2", "stories": [{"id": 2, "number": "1", "title": "B", "description": "", "status": "idea", "files": [], "stories": []}]}]}' > "$TMP/two.json"
fresh; t import "$TMP/two.json" --replace
assert "--replace into a fresh store: no replaced suffix; same number in two epics" test "$RC:$OUT" = "0:imported 2 epics, 2 stories from $TMP/two.json"
t status e2/1 "done"; assert "e2/1 imported" test "$OUT" = "@2 e2/1: idea -> done"
fresh; ln -s "$TMP/nowhere.json" "$TJ"; t import "$TMP/a7.json"
fails "dangling tasks.json link: not the same file, guard refuses" "$(guard)"; assert "link kept" test -L "$TJ"
fresh; printf '%s\n' '{"version": 1, "epics": [{"name": "old", "stories": []}]}' > "$TJ"; cd "$CLAUDERAPTOR_TASKS_DIR" || exit 1
t import tasks.json; cd - >/dev/null || exit 1
assert "restore by a relative path from the tasks folder" test "$OUT" = "imported 1 epics, 0 stories from tasks.json"
rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR"; ln -sf "$TJ" "$TMP/link.json"; t import "$TMP/link.json"
assert "restore through a symlink to the backup" test "$OUT" = "imported 1 epics, 0 stories from $TMP/link.json"

echo "-- import, move and edit: options and paths (A13)"
fresh; mkdir -p "$TMP/A13a" "$TMP/A13b"; cp "$TMP/a7.json" "$TMP/A13a/tasks.json"
CLAUDERAPTOR_TASKS_DIR="$TMP/A13b" t import --tasks-dir "$TMP/A13a"
assert "--tasks-dir: its tasks.json read" test "$OUT" = "imported 1 epics, 2 stories from $TMP/A13a/tasks.json"
assert "--tasks-dir: tasks.json rewritten" test "$(jq_py "$TMP/A13a/tasks.json" 'print(len(open(sys.argv[1]).readlines()) > 1, d["epics"][0]["stories"][0]["title"])')" = "True Three"
CLAUDERAPTOR_TASKS_DIR="$TMP/A13b" t move @9 --first --tasks-dir "$TMP/A13a"; assert "move --tasks-dir runs" test "$RC" -eq 0
CLAUDERAPTOR_TASKS_DIR="$TMP/A13b" t edit @9 --title Moved --tasks-dir "$TMP/A13a"
assert "edit --tasks-dir writes A" test "$(jq_py "$TMP/A13a/tasks.json" 'print(d["epics"][0]["stories"][0]["stories"][0]["title"])')" = Moved
CLAUDERAPTOR_TASKS_DIR="$TMP/A13b" t move @9 --last --tasks-dir "$TMP/A13a"
assert "nothing written to B" test -z "$(ls -A "$TMP/A13b")"
fresh; mkdir -p "$TMP/w"; cp "$TMP/a7.json" "$TMP/w/rel.json"; cd "$TMP/w" || exit 1
t import rel.json; cd - >/dev/null || exit 1
assert "relative FILE read from the current folder" test "$OUT" = "imported 1 epics, 2 stories from rel.json"

echo "-- concurrent imports (A14)"
fresh; t import "$TMP/empty.json" >/dev/null
for i in 1 2; do (python3 -I -B "$TS" import "$TMP/a7.json" >"$TMP/i$i.out" 2>&1; echo $? >"$TMP/i$i.rc") & done
wait
assert "one 0, one 2" test "$(cat "$TMP"/i?.rc | sort | tr '\n' ' ')" = "0 2 "
assert_contains "the other is refused as not empty" "$(cat "$TMP"/i?.out)" "$(notempty 1 2)"
t list; assert "stories once" test "$(grep -c '@3 1 Three' <<<"$OUT"),$(grep -c '@9 Nine' <<<"$OUT")" = "1,1"

echo "-- the guard's hint leads to import (A15)"
fresh; printf '%s\n' '{"version": 1, "epics": [{"name": "old", "stories": []}]}' > "$TJ"
t add-epic e1; fails "guard refuses" "$(guard)"
t import; assert "then import restores" test "$OUT" = "imported 1 epics, 0 stories from $TJ"
t add-epic e1 >/dev/null; t list
assert "old and e1" test "$OUT" = "$(printf 'old (0 open, 0 done)\ne1 (0 open, 0 done)')"

echo "-- edit (A16)"
shape() { jq_py "$TJ" '
def sh(ss): return [(s["id"], s["status"], sh(s["stories"])) for s in ss]
print([(e["name"], sh(e["stories"])) for e in d["epics"]])'; }
story() { jq_py "$TJ" "
def walk(ss):
    for s in ss:
        yield s; yield from walk(s['stories'])
s = [x for e in d['epics'] for x in walk(e['stories']) if x['id'] == $1][0]; print($2)"; }
fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
mk e1/a.md e1/b.md e1/c.md e1/r/25.md e1/z.md
t add e1 Old --number 24 --file a.md --desc d1 --status in-progress >/dev/null; t add e1 Sub --parent e1/24 >/dev/null
t add e1 Other --status "done" >/dev/null; t add e1 F --file "b.md#h" --file c.md >/dev/null; t add e2 X >/dev/null
SHAPE0="$(shape)"
t edit e1/24 --title "Nový název" --desc d2; assert "edit title, desc" test "$OUT" = "@1 e1/24: edited title, description"
assert "title and desc stored" test "$(story 1 's["title"], s["description"]')" = "Nový název d2"
t edit e1/24 --number 25; assert "edit number" test "$OUT" = "@1 e1/25: edited number"
t edit e1/24 --title X; fails "old number gone" "tasks: no story e1/24"
t edit @2 --number 33; assert "number an unnumbered sub-story" test "$OUT" = "@2 e1/33: edited number"
t edit e1/25 --add-file r/25.md --add-file "b.md#h"; assert "add files line" test "$OUT" = "@1 e1/25: edited files"
assert "files appended in order" test "$(story 1 's["files"]')" = "['a.md', 'r/25.md', 'b.md#h']"
t edit e1/25 --remove-file a.md; assert "remove keeps the order" test "$(story 1 's["files"]')" = "['r/25.md', 'b.md#h']"
t edit @4 --remove-file "b.md#h" --add-file "b.md#h"; assert "remove then add: last" test "$(story 4 's["files"]')" = "['c.md', 'b.md#h']"
t edit e1/25 --desc ""; assert "clear desc line" test "$OUT" = "@1 e1/25: edited description"
assert "desc cleared" test "$(story 1 'repr(s["description"])')" = "''"
t edit @4 --remove-file c.md --remove-file "b.md#h"; assert "all files removed" test "$(story 4 's["files"]')" = "[]"
t edit e1/25 --number 25; assert "own number accepted" test "$RC:$OUT" = "0:@1 e1/25: edited number"
t edit @1 --title T2 --desc d3 --number 26 --theme Q --due 2031-02-03 --add-file z.md
assert "all fields, in order" test "$OUT" = "$(printf '@1 e1/26: edited title, description, number, theme, due, files\nnew theme Q (no repo): blue')"
t edit e1/26 --number 25 >/dev/null
assert "status, parent and order unchanged" test "$(shape)" = "$SHAPE0"

echo "-- edit refusals (A17)"
t add e2 Y --number 34 >/dev/null; snap
t edit e1/25; fails "nothing to edit" "tasks: nothing to edit: give --title, --desc, --number, --theme, --due, --add-file or --remove-file"; same "nothing to edit"
for ti in "" "  "; do t edit e1/25 --title "$ti"; fails "title '$ti'" "tasks: the title is empty"; same "title '$ti'"; done
t edit e1/25 --title $'a\nb'; fails "newline title" "tasks: the title must be one line"; same "edit newline title"
t edit e1/25 --desc $'a\nb'; fails "newline desc" "tasks: the description must be one line"; same "edit newline desc"
t edit e1/25 --number "a b"; fails "bad number" "tasks: bad number 'a b': use letters, digits, . - and _"; same "edit bad number"
t edit e1/25 --number 33; fails "number of a sub-story" "tasks: number 33 is already used in epic e1 by @2"; same "edit dup number"
t edit e1/25 --add-file ../x; fails "add ../x" "tasks: bad file ../x: use a relative path without .. and an optional #heading"; same "add ../x"
t edit e1/25 --add-file r/25.md; fails "already listed" "tasks: @1 e1/25 already lists r/25.md"; same "already listed"
mk e1/n.md
t edit e1/25 --add-file n.md --add-file n.md; fails "added twice" "tasks: @1 e1/25 already lists n.md"; same "added twice"
t edit e1/25 --remove-file nope.md; fails "not listed" "tasks: @1 e1/25 doesn't list nope.md; its files are: r/25.md, b.md#h"; same "not listed"
t edit @4 --remove-file x.md; fails "not listed, none" "tasks: @4 e1 doesn't list x.md; its files are: (none)"; same "not listed, none"
t edit @99 --title T; fails "unknown story" "tasks: no story @99"; same "edit unknown story"
t edit e2/34 --number 33; assert "same number in e2 accepted" test "$OUT" = "@6 e2/33: edited number"

echo "-- version-1 db: migration on the first change (request 36 A2)"
# the schema of version 1, as tasks.py made it before request 36
V1SCHEMA='
CREATE TABLE IF NOT EXISTS schema_version (version INTEGER PRIMARY KEY);
CREATE TABLE IF NOT EXISTS epics (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, pos INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS stories (
  id INTEGER PRIMARY KEY,
  epic_id INTEGER NOT NULL REFERENCES epics(id),
  parent_id INTEGER REFERENCES stories(id),
  number TEXT,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '"''"',
  status TEXT NOT NULL CHECK (status IN ('"'idea', 'in progress', 'done', 'dropped'"')),
  files TEXT NOT NULL DEFAULT '"'[]'"',
  pos INTEGER NOT NULL,
  UNIQUE (epic_id, number));'
# mkv1: a fresh store whose db is version 1: epic e1 with P (e1/1), its sub-story Kid and Kid's sub-story Deep
mkv1() {
  fresh; mkdir -p "$CLAUDERAPTOR_TASKS_STATE_DIR"
  python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2])
c.execute("INSERT INTO schema_version VALUES (1)"); c.execute("INSERT INTO epics (name, pos) VALUES (?, 1)", ("e1",))
for row in ((1, None, "1", "P", "d", "in progress", "[\"a.md\"]", 1), (2, 1, None, "Kid", "", "done", "[]", 1),
            (3, 2, None, "Deep", "", "idea", "[]", 1)):
    c.execute("INSERT INTO stories (id, parent_id, number, title, description, status, files, pos, epic_id) "
              "VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1)", row)
c.commit()' "$DB" "$V1SCHEMA"; chmod 600 "$DB"; }
DATEPAT='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
maxver() { python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT MAX(version) FROM schema_version').fetchone()[0])" "$DB"; }
mkv1; assert "v1 db: version 1 before" test "$(maxver)" = 1
t add e1 X --due 2031-02-03; assert "add on a v1 db" test "$RC:$OUT" = "0:added @4 e1: X (idea)"
assert "migrated to version 3" test "$(maxver)" = 3
assert "old stories unchanged, new fields null" test "$(jq_py "$TJ" '
e = d["epics"][0]; p = e["stories"][0]; k = p["stories"][0]; dp = k["stories"][0]
print(e["name"], e["repo"], [(s["id"], s["number"], s["title"], s["description"], s["status"], s["files"], s["theme"], s["status_changed"], s["due"]) for s in (p, k, dp)])')" = "e1 None [(1, '1', 'P', 'd', 'in progress', ['a.md'], None, None, None), (2, None, 'Kid', '', 'done', [], None, None, None), (3, None, 'Deep', '', 'idea', [], None, None, None)]"
assert "X has its due date" test "$(jq_py "$TJ" 'print(d["epics"][0]["stories"][1]["due"])')" = 2031-02-03
assert "X has a date" grep -qE "$DATEPAT" <<<"$(jq_py "$TJ" 'print(d["epics"][0]["stories"][1]["status_changed"])')"
assert "theme_colours empty" test "$(jq_py "$TJ" 'print(d["version"], d["theme_colours"])')" = "3 []"
t add e1 Y >/dev/null; assert "a migrated db opens again" test "$RC:$(maxver)" = "0:3"

echo "-- version-1 db: concurrent first opens (request 36 A3)"
mkv1
for i in 1 2 3 4 5 6 7 8; do (python3 -I -B "$TS" add e1 "T$i" >"$TMP/v$i.out" 2>&1; echo $? >"$TMP/v$i.rc") & done
wait
assert "all 8 exit 0" test "$(cat "$TMP"/v?.rc | sort -u | tr '\n' ' ')" = "0 "
assert "no duplicate column" test "$(cat "$TMP"/v?.out | grep -c 'duplicate column')" = 0
t list e1; assert "list shows the 8 new stories" test "$(grep -cE '^  @[0-9]+ T[1-8] \[idea\]$' <<<"$OUT")" -eq 8
assert "version 3 after the race" test "$(maxver)" = 3

echo "-- version-1 db: load, list and themes only read it (request 36 A4)"
mkv1; cp "$DB" "$TMP/v1.db"
t list; assert "list on v1" test "$RC" -eq 0; assert_contains "list on v1 shows P" "$OUT" "@1 1 P [in progress, 0/1 done]"
t themes; assert "themes on v1" test "$RC:$OUT" = "0:no themes yet: give one with tasks.py add --theme or edit --theme"
assert "load on v1: new keys None; no colours" test "$(python3 -I -B -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('tasks', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
e = m.load(sys.argv[2])[0]; p = e['stories'][0]
print(e['repo'], p['theme'], p['status_changed'], p['stories'][0]['theme'], m.load_theme_colours(sys.argv[2]), m.load_theme_colours(sys.argv[3]))" "$TS" "$DB" "$TMP/missing.db")" = "None None None None {} {}"
assert "v1 db unchanged" cmp "$DB" "$TMP/v1.db"
assert "no tasks.json written" test ! -e "$TJ"
assert "load_theme_colours of a missing db made nothing" test ! -e "$TMP/missing.db"

echo "-- repos: add-epic and edit-epic (request 36 A5)"
fresh; t add-epic e1; assert "add-epic without --repo: as before" test "$OUT" = "added epic e1 (new folder $CLAUDERAPTOR_TASKS_DIR/e1)"
t add-epic e2 --repo a.b_c-1; assert "add-epic --repo line" test "$OUT" = "added epic e2 in repo a.b_c-1 (new folder $CLAUDERAPTOR_TASKS_DIR/e2)"
assert "repos in tasks.json" test "$(jq_py "$TJ" 'print([(e["name"], e["repo"]) for e in d["epics"]])')" = "[('e1', None), ('e2', 'a.b_c-1')]"
t edit-epic e1 --repo r; assert "edit-epic: none -> r" test "$RC:$OUT" = "0:epic e1: repo (none) -> r"
t edit-epic e2 --repo s; assert "edit-epic: old -> new" test "$OUT" = "epic e2: repo a.b_c-1 -> s"
assert "edited repos in tasks.json" test "$(jq_py "$TJ" 'print([e["repo"] for e in d["epics"]])')" = "['r', 's']"
snap
t edit-epic nope --repo r; fails "edit-epic unknown epic" "tasks: no epic nope; the epics are: e1, e2"; same "edit-epic nope"
t edit-epic e1; fails "edit-epic without --repo" "the following arguments are required: --repo"; same "edit-epic no --repo"
for r in "a b" "a/b" "" $'a\n'; do
  n="${r//$'\n'/\\n}"
  t add-epic e9 --repo "$r"; fails "add-epic repo '$n'" "tasks: bad repo"; same "add-epic repo '$n'"
  t edit-epic e1 --repo "$r"; fails "edit-epic repo '$n'" "tasks: bad repo"; same "edit-epic repo '$n'"
done
assert_contains "bad repo reason" "$OUT" "tasks: bad repo 'a\\n': use letters, digits, . - and _"

echo "-- themes: no repo (request 36 A6)"
fresh; t add-epic e1 >/dev/null
t add e1 T --theme Q; assert "no-repo theme: line" test "$RC:$OUT" = "$(printf '0:added @1 e1: T (idea)\nnew theme Q (no repo): blue')"
assert "one entry, repo null" test "$(jq_py "$TJ" 'print(d["theme_colours"])')" = "[{'repo': None, 'theme': 'Q', 'colour': 'blue'}]"
t add e1 U --theme Q; assert "second use: no new-theme line" test "$OUT" = "added @2 e1: U (idea)"
t edit @1 --theme Q; assert "edit to the same: no new-theme line" test "$OUT" = "@1 e1: edited theme"
assert "still one entry" test "$(jq_py "$TJ" 'print(len(d["theme_colours"]))')" = 1
for i in 1 2 3 4 5 6 7 8; do (python3 -I -B "$TS" add e1 "N$i" --theme Same >"$TMP/n$i.out" 2>&1; echo $? >"$TMP/n$i.rc") & done
wait
assert "8 parallel no-repo adds exit 0" test "$(cat "$TMP"/n?.rc | sort -u | tr '\n' ' ')" = "0 "
assert "one (null, Same) entry" test "$(jq_py "$TJ" 'print([c["colour"] for c in d["theme_colours"] if c["repo"] is None and c["theme"] == "Same"])')" = "['teal']"
assert "one new-theme line for Same" test "$(grep -l 'new theme Same (no repo): teal' "$TMP"/n?.out | wc -l)" = 1
t edit-epic e1 --repo r
assert "edit-epic gives Q and Same colours in r" test "$OUT" = "$(printf 'epic e1: repo (none) -> r\nnew theme Q in r: blue\nnew theme Same in r: teal')"
assert "no-repo entries stay" test "$(jq_py "$TJ" 'print([(c["repo"], c["theme"], c["colour"]) for c in d["theme_colours"]])')" = "[(None, 'Q', 'blue'), (None, 'Same', 'teal'), ('r', 'Q', 'blue'), ('r', 'Same', 'teal')]"
t edit-epic e1 --repo r; assert "edit-epic to the same repo: no new themes" test "$OUT" = "epic e1: repo r -> r"

echo "-- themes: text checks (request 36 A7)"
fresh; t add-epic e1 >/dev/null; t add e1 Base >/dev/null; snap
t add e1 T --theme $'a\nb'; fails "newline theme" "tasks: the theme must be one line"; same "newline theme"
t add e1 T --theme "   "; fails "blank theme" "tasks: the theme is empty"; same "blank theme"
t edit @1 --theme $'a\rb'; fails "edit CR theme" "tasks: the theme must be one line"; same "edit CR theme"
t edit @1 --theme "  "; fails "edit blank theme" "tasks: the theme is empty"; same "edit blank theme"
t add e1 T --theme " Q "; assert "theme stripped: line" test "$OUT" = "$(printf 'added @2 e1: T (idea)\nnew theme Q (no repo): blue')"
assert "theme stored stripped" test "$(jq_py "$TJ" 'print(repr(d["epics"][0]["stories"][1]["theme"]), d["theme_colours"][0]["theme"])')" = "'Q' Q"
t edit @2 --theme ""; assert "clear line" test "$OUT" = "@2 e1: edited theme"
assert "theme cleared" test "$(jq_py "$TJ" 'print(d["epics"][0]["stories"][1]["theme"])')" = None
assert "colour kept after clearing" test "$(jq_py "$TJ" 'print(len(d["theme_colours"]))')" = 1
t edit @1 --theme " Q "; assert "edit --theme stripped: Q exists, no new-theme line" test "$OUT" = "@1 e1: edited theme"
assert "edit --theme stored stripped" test "$(jq_py "$TJ" 'print(repr(d["epics"][0]["stories"][0]["theme"]), len(d["theme_colours"]))')" = "'Q' 1"

echo "-- themes: colours (request 36 A8)"
colours() { jq_py "$TJ" 'print(" ".join("%s/%s=%s" % (c["repo"], c["theme"], c["colour"]) for c in d["theme_colours"]))'; }
fresh; t add-epic e1 --repo r >/dev/null; t add-epic e2 --repo s >/dev/null; t add-epic e3 >/dev/null
t add e1 S1 --theme A; assert_contains "A first use" "$OUT" "new theme A in r: blue"
t add e1 S2 --theme B; assert_contains "B first use" "$OUT" "new theme B in r: teal"
t add e1 S3 --theme C; assert_contains "C first use" "$OUT" "new theme C in r: green"
t add e1 S4 --theme A; assert "A again: no new-theme line" test "$OUT" = "added @4 e1: S4 (idea)"
assert "A, B, C" test "$(colours)" = "r/A=blue r/B=teal r/C=green"
t edit @1 --theme D; assert "edit to D: line" test "$OUT" = "$(printf '@1 e1: edited theme\nnew theme D in r: amber')"
t edit @4 --theme D; assert "edit to D again: no new-theme line" test "$OUT" = "@4 e1: edited theme"
assert "A keeps blue with no story; D amber" test "$(colours)" = "r/A=blue r/B=teal r/C=green r/D=amber"
t add e2 S5 --theme A; assert_contains "A in s" "$OUT" "new theme A in s: blue"
t add e3 S6 --theme E; t add e3 S7 --theme B --parent @6; t edit-epic e3 --repo t
assert "edit-epic to t: lines" test "$OUT" = "$(printf 'epic e3: repo (none) -> t\nnew theme E in t: blue\nnew theme B in t: teal')"
assert "colours of all" test "$(colours)" = "r/A=blue r/B=teal r/C=green r/D=amber s/A=blue None/E=blue None/B=teal t/E=blue t/B=teal"
t add e1 S8 --theme B --status "done"; assert "B in r reused" test "$OUT" = "added @8 e1: S8 (done)"

echo "-- themes: palette boundary (request 36 A9)"
fresh; t add-epic e1 --repo r >/dev/null
for i in 1 2 3 4 5 6 7 8 9 10; do t add e1 "S$i" --theme "T$i" >/dev/null; done
assert "8th violet, 9th blue, 10th teal" test "$(jq_py "$TJ" 'print([c["colour"] for c in d["theme_colours"]])')" = "['blue', 'teal', 'green', 'amber', 'orange', 'red', 'pink', 'violet', 'blue', 'teal']"
t add e1 S11 --theme T11; assert_contains "11th green" "$OUT" "new theme T11 in r: green"

echo "-- status dates (request 36 A10)"
date_of() { jq_py "$TJ" "print(d['epics'][0]['stories'][$1]['status_changed'])"; }
fresh; printf '%s\n' '{"version": 2, "epics": [{"name": "e1", "repo": "r", "stories": [{"id": 1, "number": "1", "title": "Old", "description": "", "status": "idea", "theme": null, "status_changed": "2020-01-01T00:00:00Z", "files": [], "stories": []}, {"id": 2, "number": null, "title": "Undated", "description": "", "status": "idea", "theme": null, "status_changed": null, "files": [], "stories": []}]}], "theme_colours": []}' > "$TMP/dates.json"
t import "$TMP/dates.json" >/dev/null
t status e1/1 idea; assert "same status: line" test "$OUT" = "@1 e1/1: idea -> idea"
assert "same status keeps the date" test "$(date_of 0)" = "2020-01-01T00:00:00Z"
t edit e1/1 --title Renamed >/dev/null; assert "edit --title keeps the date" test "$(date_of 0)" = "2020-01-01T00:00:00Z"
t edit e1/1 --theme X >/dev/null; assert "edit --theme keeps the date" test "$(date_of 0)" = "2020-01-01T00:00:00Z"
t move e1/1 --last >/dev/null; assert "move keeps the date" test "$(date_of 1)" = "2020-01-01T00:00:00Z"
t edit-epic e1 --repo r2 >/dev/null; assert "edit-epic keeps the date" test "$(date_of 1)" = "2020-01-01T00:00:00Z"
assert "undated story stays null" test "$(date_of 0)" = None
t status e1/1 "done"; D1="$(date_of 1)"
assert "new status: new date in format" grep -qE "$DATEPAT" <<<"$D1"
assert "new status: not the 2020 date" test "$D1" != "2020-01-01T00:00:00Z"
assert "new status: the date is now (within a minute)" python3 -I -B -c "import calendar,sys,time; sys.exit(abs(calendar.timegm(time.strptime(sys.argv[1], '%Y-%m-%dT%H:%M:%SZ')) - time.time()) > 60)" "$D1"
t status @2 in-progress >/dev/null; assert "undated story gets a date on a change" grep -qE "$DATEPAT" <<<"$(date_of 0)"
t add e1 New >/dev/null; assert "add sets a date" grep -qE "$DATEPAT" <<<"$(date_of 2)"

echo "-- import of version 1 and 2 (request 36 A11)"
fresh; t import "$TMP/a7.json" >/dev/null
assert "v1 file: new fields null" test "$(jq_py "$TJ" 'e = d["epics"][0]; s = e["stories"][0]; print(e["repo"], s["theme"], s["status_changed"], s["stories"][0]["theme"], s["stories"][0]["status_changed"], s["due"], s["stories"][0]["due"], d["theme_colours"])')" = "None None None None None None None []"
fresh; t add-epic e1 --repo r >/dev/null; t add-epic e2 >/dev/null
t add e1 "Přidat" --number 1 --theme "Téma" >/dev/null; t add e1 Sub --parent e1/1 --theme B >/dev/null
t add e2 X --theme Q --status "done" >/dev/null; t edit @3 --theme Z >/dev/null; t status @1 "done" >/dev/null
cp "$TJ" "$TMP/round.json"; rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR"
t import; assert "import with colours: no new-theme lines" test "$OUT" = "imported 2 epics, 3 stories from $TJ"
assert "round trip with colours: byte-identical" cmp "$TJ" "$TMP/round.json"
python3 -I -B -c 'import json, sys
d = json.load(open(sys.argv[1])); d["theme_colours"] = [c for c in d["theme_colours"] if c["theme"] != "B"]
d["theme_colours"].append({"repo": "r", "theme": "Other", "colour": "green"})
json.dump(d, open(sys.argv[2], "w"))' "$TMP/round.json" "$TMP/nocolour.json"
fresh; t import "$TMP/nocolour.json"
assert "theme without an entry gets a colour on import" test "$OUT" = "$(printf 'imported 2 epics, 3 stories from %s\nnew theme B in r: teal' "$TMP/nocolour.json")"
assert "colours after import: listed order kept, B added last with the first unused name" test "$(colours)" = "r/Téma=blue None/Q=blue None/Z=teal r/Other=green r/B=teal"
# --replace over a db with colours: the file's colours replace them all (Téma changes colour, B and Other go)
python3 -I -B -c 'import json, sys
d = json.load(open(sys.argv[1])); s = d["epics"][0]["stories"][0]; s["stories"] = []
d["theme_colours"] = [{"repo": "r", "theme": "Téma", "colour": "pink"}, {"repo": None, "theme": "Q", "colour": "red"}, {"repo": None, "theme": "Z", "colour": "violet"}]
json.dump(d, open(sys.argv[2], "w"))' "$TMP/round.json" "$TMP/repl.json"
t import "$TMP/repl.json" --replace
assert "--replace with colours: line" test "$OUT" = "imported 2 epics, 2 stories from $TMP/repl.json (replaced 2 epics, 3 stories)"
assert "--replace: theme_colours equal the file's" test "$(colours)" = "r/Téma=pink None/Q=red None/Z=violet"
# padded themes in a file are stored stripped, in the stories and in theme_colours
python3 -I -B -c 'import json, sys
d = json.load(open(sys.argv[1])); d["epics"][0]["stories"][0]["theme"] = " Téma "
d["theme_colours"][0]["theme"] = "Téma  "
json.dump(d, open(sys.argv[2], "w"))' "$TMP/repl.json" "$TMP/padded.json"
fresh; t import "$TMP/padded.json"; assert "padded import: no new-theme line" test "$OUT" = "imported 2 epics, 2 stories from $TMP/padded.json"
assert "padded import: stored stripped" test "$(jq_py "$TJ" 'print(repr(d["epics"][0]["stories"][0]["theme"]), repr(d["theme_colours"][0]["theme"]))')" = "'Téma' 'Téma'"
assert "padded import: colours" test "$(colours)" = "r/Téma=pink None/Q=red None/Z=violet"

echo "-- themes command (request 36 A13)"
fresh; t themes; assert "themes on an empty store" test "$RC:$OUT" = "0:no themes yet: give one with tasks.py add --theme or edit --theme"
assert "themes made no db" test ! -e "$DB"
t add-epic e1 --repo s >/dev/null; t add-epic e2 --repo r >/dev/null; t add-epic e3 >/dev/null
t themes; assert "themes with epics but none" test "$OUT" = "no themes yet: give one with tasks.py add --theme or edit --theme"
t add e1 A --theme Zeta >/dev/null; t add e1 B --theme Alpha >/dev/null; t add e1 C --theme Zeta >/dev/null
t add e2 D --theme Beta >/dev/null; t add e2 E --theme Gamma >/dev/null; t edit @5 --theme Beta >/dev/null
t add e3 F --theme Loose >/dev/null
t themes
want='r · Beta: blue (2 stories)
r · Gamma: teal (0 stories)
s · Zeta: blue (2 stories)
s · Alpha: teal (1 stories)
(no repo) · Loose: blue (1 stories)'
assert "themes output" test "$OUT" = "$want"
t themes r; assert "themes r" test "$OUT" = "$(printf 'r · Beta: blue (2 stories)\nr · Gamma: teal (0 stories)')"
assert "load_theme_colours" test "$(python3 -I -B -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('tasks', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.load_theme_colours(sys.argv[2]))" "$TS" "$DB")" = "{('s', 'Zeta'): 'blue', ('s', 'Alpha'): 'teal', ('r', 'Beta'): 'blue', ('r', 'Gamma'): 'teal', (None, 'Loose'): 'blue'}"
# one theme name in two repos and the no-repo group, each with its own count
t add e2 G --theme Zeta >/dev/null; t add e3 H --theme Zeta >/dev/null; t add e3 I --theme Zeta >/dev/null; t add e3 J --theme Zeta >/dev/null
t themes
want='r · Beta: blue (2 stories)
r · Gamma: teal (0 stories)
r · Zeta: green (1 stories)
s · Zeta: blue (2 stories)
s · Alpha: teal (1 stories)
(no repo) · Loose: blue (1 stories)
(no repo) · Zeta: teal (3 stories)'
assert "themes: same name in two repos and no repo, own counts" test "$OUT" = "$want"
t themes nope; assert "themes of a repo with none" test "$RC:$OUT" = "0:no themes yet: give one with tasks.py add --theme or edit --theme"
t themes "a b"; fails "themes bad repo" "tasks: bad repo 'a b'"

echo "-- concurrent new theme (request 36 A14)"
fresh; t add-epic e1 --repo r >/dev/null
for i in 1 2 3 4 5 6 7 8; do (python3 -I -B "$TS" add e1 "T$i" --theme Same >"$TMP/c$i.out" 2>&1; echo $? >"$TMP/c$i.rc") & done
wait
assert "all 8 exit 0" test "$(cat "$TMP"/c?.rc | sort -u | tr '\n' ' ')" = "0 "
assert "one (r, Same) entry" test "$(jq_py "$TJ" 'print(sum(1 for c in d["theme_colours"] if (c["repo"], c["theme"]) == ("r", "Same")))')" = 1
assert "one new-theme line" test "$(grep -l 'new theme Same' "$TMP"/c?.out | wc -l)" = 1
assert "8 stories with Same" test "$(jq_py "$TJ" 'print(sum(s["theme"] == "Same" for s in d["epics"][0]["stories"]))')" = 8

echo "-- a listed file must be there (request 28i)"
# refused <name> <message>: exit 2 with exactly that message, and tasks.json as it was
refused() { assert "$1: exit 2" test "$RC" -eq 2; assert "$1: message" test "$OUT" = "$2"; same "$1"; }
E="$CLAUDERAPTOR_TASKS_DIR"
fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
mk e1/a.md e1/b.md; t add e1 T --file a.md >/dev/null; assert "add an existing file" test "$RC:$(story 1 's["files"]')" = "0:['a.md']"
t edit @1 --add-file b.md; assert "add-file an existing file" test "$RC:$(story 1 's["files"]')" = "0:['a.md', 'b.md']"
snap
t add e1 N --file requests/x.md; refused "missing file" "tasks: no file requests/x.md in e1"
t list e1; assert "missing file: no story added" test "$(grep -c '@' <<<"$OUT")" -eq 1
t edit @1 --title Changed --remove-file a.md --add-file requests/x.md
refused "add-file missing" "tasks: no file requests/x.md in e1"
assert "add-file missing: title and files kept" test "$(story 1 's["title"], s["files"]')" = "T ['a.md', 'b.md']"

fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null; t add e1 T >/dev/null; snap
mk e1/specs/requests/a.md e2/requests/a.md e2/only.md
t add e1 T --file requests/a.md; refused "one match" "tasks: no file requests/a.md in e1; did you mean specs/requests/a.md?"
t edit @1 --add-file requests/a.md; refused "one match, edit" "tasks: no file requests/a.md in e1; did you mean specs/requests/a.md?"
t add e1 T --file requests/a.md#h; refused "heading kept" "tasks: no file requests/a.md#h in e1; did you mean specs/requests/a.md#h?"
t add e1 T --file only.md; refused "another epic's file not offered" "tasks: no file only.md in e1"
mk e1/c/a.md
t add e1 T --file a.md; refused "two matches" "tasks: no file a.md in e1; did you mean c/a.md or specs/requests/a.md?"
mk e1/b/a.md
t add e1 T --file a.md#h; refused "three matches" "tasks: no file a.md#h in e1; did you mean b/a.md#h, c/a.md#h or specs/requests/a.md#h?"
mk e1/z/a.md
t add e1 T --file a.md; refused "four matches" "tasks: no file a.md in e1; did you mean b/a.md, c/a.md or specs/requests/a.md (and 1 more)?"
mk e1/zz/a.md
t add e1 T --file a.md; refused "five matches" "tasks: no file a.md in e1; did you mean b/a.md, c/a.md or specs/requests/a.md (and 2 more)?"
t add e1 T --file specs/requests/a.md#h; assert "an existing file with a heading" test "$RC:$(story 2 's["files"]')" = "0:['specs/requests/a.md#h']"
t add e1 T --file specs; assert "a folder counts as there" test "$RC" -eq 0

echo "-- a listed file: several on one command, order of the checks (request 28i)"
fresh; t add-epic e1 >/dev/null; mk e1/ok.md e1/ok2.md; t add e1 T --file ok.md >/dev/null; snap
t add e1 U --file ok.md --file missing.md --file other.md; refused "add: one bad of several" "tasks: no file missing.md in e1"
t edit @1 --add-file ok2.md --add-file missing.md; refused "edit: one bad of several" "tasks: no file missing.md in e1"
assert "edit: one bad of several: files kept" test "$(story 1 's["files"]')" = "['ok.md']"
t add e1 U --file ../missing.md; refused "form error wins" "tasks: bad file ../missing.md: use a relative path without .. and an optional #heading"
t add nope U --file missing.md; refused "unknown epic wins" "tasks: no epic nope; the epics are: e1"
rm "$E/e1/ok.md"
t edit @1 --add-file ok.md; refused "a listed, missing path" "tasks: @1 e1 already lists ok.md"
t edit @1 --remove-file ok.md --add-file ok.md; refused "a re-add is checked" "tasks: no file ok.md in e1"
t edit @1 --title T2; assert "edit a story whose file is gone" test "$RC:$(story 1 's["title"], s["files"]')" = "0:T2 ['ok.md']"
t edit @1 --remove-file ok.md; assert "remove a missing file" test "$RC:$(story 1 's["files"]')" = "0:[]"

echo "-- a listed file: the epic has no folder (request 28i)"
rm -rf "$E/e1"; snap
t add e1 U --file a.md; refused "no epic folder" "tasks: no file a.md in e1: e1 has no folder in the tasks folder"
: >"$E/e1"
t add e1 U --file a.md; refused "epic folder is a file" "tasks: no file a.md in e1: e1 has no folder in the tasks folder"
printf '%s\n' '{"version": 1, "epics": [{"name": "a\u0000b", "stories": [{"id": 1, "number": null, "title": "N", "description": "", "status": "idea", "files": [], "stories": []}]}]}' >"$TMP/nul.json"
fresh; t import "$TMP/nul.json"; snap
t edit @1 --add-file x.md 2>/dev/null
assert "NUL in an epic's name: exit 2" test "$RC" -eq 2
assert_contains "NUL in an epic's name: a reason" "$OUT" "has no folder in the tasks folder"
assert_not_contains "NUL in an epic's name: no traceback" "$OUT" Traceback

echo "-- a listed file: links (request 28i)"
fresh; t add-epic e1 >/dev/null; t add e1 T >/dev/null; mk shared/in.md e1/sub/keep.md
mkdir "$TMP/outside"; : >"$TMP/outside/out.md"; : >"$TMP/outside/o.md"
ln -s ../shared/in.md "$E/e1/in.md"
t add e1 U --file in.md; assert "link to a file in the tasks folder" test "$RC" -eq 0
ln -s "$TMP/outside/out.md" "$E/e1/out.md"
ln -s "$TMP/outside/nothing.md" "$E/e1/away.md"
ln -s ../shared/nothing.md "$E/e1/dangling.md"
ln -s nothing.md "$E/e1/sub/gone.md"
ln -s "$TMP/outside/o.md" "$E/e1/sub/o.md"
ln -s ../../shared/in.md "$E/e1/sub/linked.md"
ln -s ../../shared "$E/e1/sub/folder"
ln -s loop.md "$E/e1/loop.md"
ln -s twist.md "$E/e1/sub/twist.md"
snap
t add e1 U --file out.md; refused "link leading outside" "tasks: file out.md in e1 leads outside the tasks folder"
t add e1 U --file away.md; refused "dangling link leading outside" "tasks: file away.md in e1 leads outside the tasks folder"
t add e1 U --file dangling.md; refused "dangling link" "tasks: no file dangling.md in e1"
t add e1 U --file gone.md; refused "dangling link not offered" "tasks: no file gone.md in e1"
t add e1 U --file o.md; refused "outside link not offered" "tasks: no file o.md in e1"
t add e1 U --file twist.md; refused "a match that can't be looked at is not offered" "tasks: no file twist.md in e1"
t add e1 U --file linked.md; refused "a link to a file inside is offered" "tasks: no file linked.md in e1; did you mean sub/linked.md?"
t add e1 U --file x/keep.md; refused "the hint goes by the file name" "tasks: no file x/keep.md in e1; did you mean sub/keep.md?"
t add e1 U --file x/in.md; refused "linked folders are not searched" "tasks: no file x/in.md in e1; did you mean in.md?"
t add e1 U --file loop.md; refused "a link loop" "tasks: can't look at loop.md in e1: Too many levels of symbolic links"
ln -s "$TMP/outside" "$E/e3"; t add-epic e3 >/dev/null; snap
t add e3 U --file out.md; refused "epic folder leading outside" "tasks: file out.md in e3 leads outside the tasks folder"
t add e3 U --file none.md; refused "outside epic folder: nothing looked at" "tasks: file none.md in e3 leads outside the tasks folder"

echo "-- a listed file: which tasks folder (request 28i)"
fresh; mkdir "$TMP/real"; ln -s "$TMP/real" "$TMP/tlink"
CLAUDERAPTOR_TASKS_DIR="$TMP/tlink" t add-epic e1; mkdir -p "$TMP/real/e1/s"; : >"$TMP/real/e1/a.md"; : >"$TMP/real/e1/s/b.md"
CLAUDERAPTOR_TASKS_DIR="$TMP/tlink" t add e1 T --file a.md; assert "a tasks folder that is a link" test "$RC" -eq 0
CLAUDERAPTOR_TASKS_DIR="$TMP/tlink" t add e1 U --file b.md
assert "linked tasks folder: the hint" test "$RC:$OUT" = "2:tasks: no file b.md in e1; did you mean s/b.md?"
fresh; mkdir -p "$TMP/other/e1"; : >"$TMP/other/e1/opt.md"; t add-epic e1 >/dev/null; mk e1/env.md
t add e1 T --file opt.md --tasks-dir "$TMP/other"; assert "a file only in --tasks-dir" test "$RC" -eq 0
cp "$TMP/other/tasks.json" "$TMP/other.json"
t add e1 U --file env.md --tasks-dir "$TMP/other"
assert "a file only in the env folder" test "$RC:$OUT" = "2:tasks: no file env.md in e1"
assert "a file only in the env folder: nothing written" cmp "$TMP/other/tasks.json" "$TMP/other.json"

echo "-- a listed file: names and folders that can't be read (request 28i)"
fresh; t add-epic e1 >/dev/null; t add e1 T >/dev/null; mk e1/$'\xff'.md e1/$'\xfe'/b.md e1/locked/a.md; snap
t add e1 U --file $'\xff'.md; refused "non-UTF-8 name" 'tasks: bad file \xff.md: not valid UTF-8'
t edit @1 --add-file $'a.md#\xff'; refused "non-UTF-8 heading" 'tasks: bad file a.md#\xff: not valid UTF-8'
t add e1 U --file b.md; refused "a non-UTF-8 match is not offered" "tasks: no file b.md in e1"
if [ "$(id -u)" -ne 0 ]; then
  chmod 000 "$E/e1/locked"
  t add e1 U --file locked/a.md; refused "can't look at it" "tasks: can't look at locked/a.md in e1: Permission denied"
  t add e1 U --file c/a.md; refused "an unreadable folder is not searched" "tasks: no file c/a.md in e1"
  chmod 755 "$E/e1/locked"
fi
fresh

echo "-- due date: add and edit (request 73)"
# dues: [id, due] of every story in tasks.json, sub-stories after their parent
dues() { jq_py "$TJ" '
def walk(ss):
    for s in ss:
        yield s; yield from walk(s["stories"])
print(" ".join("%d=%s" % (s["id"], s["due"]) for e in d["epics"] for s in walk(e["stories"])))'; }
fresh; t add-epic e1 >/dev/null
t add e1 Top --number 1 --status in-progress --due 2031-02-03; assert "add --due: the line as before" test "$RC:$OUT" = "0:added @1 e1/1: Top (in progress)"
t add e1 Sub --parent e1/1 --status "done" --due 2031-02-04; assert "add --due, sub-story: the line" test "$RC:$OUT" = "0:added @2 e1: Sub (done)"
t add e1 Idea --due 2031-02-05; assert "add --due, idea: the line" test "$RC:$OUT" = "0:added @3 e1: Idea (idea)"
t add e1 Undated; assert "add without --due: the line" test "$RC:$OUT" = "0:added @4 e1: Undated (idea)"
assert "due dates in tasks.json" test "$(dues)" = "1=2031-02-03 2=2031-02-04 3=2031-02-05 4=None"
t list; assert "list shows the dates" test "$OUT" = 'e1 (2 open, 1 done)
  @1 1 Top [in progress, 1/1 done, due 2031-02-03]
    @2 Sub [done, due 2031-02-04]
  @3 Idea [idea, due 2031-02-05]
  @4 Undated [idea]'
t edit @4 --due 2031-03-01; assert "edit sets the date: line" test "$RC:$OUT" = "0:@4 e1: edited due"
assert "edit sets the date" test "$(story 4 's["due"]')" = 2031-03-01
t edit e1/1 --due 2031-03-02; assert "edit changes the date: line" test "$RC:$OUT" = "0:@1 e1/1: edited due"
assert "edit changes the date" test "$(story 1 's["due"]')" = 2031-03-02
t edit e1/1 --due ""; assert "edit clears the date: line" test "$RC:$OUT" = "0:@1 e1/1: edited due"
assert "edit clears only that date" test "$(dues)" = "1=None 2=2031-02-04 3=2031-02-05 4=2031-03-01"

echo "-- due date: which values are accepted (request 73)"
fresh; t add-epic e1 >/dev/null; t add e1 T >/dev/null
for v in 2028-02-29 2027-04-30 2027-12-31; do
  t add e1 "D$v" --due "$v"; assert "add accepts $v" test "$RC:$(jq_py "$TJ" 'print(d["epics"][0]["stories"][-1]["due"])')" = "0:$v"
  t edit @1 --due "$v"; assert "edit accepts $v" test "$RC:$(story 1 's["due"]')" = "0:$v"
done
snap
# the value as the message shows it (JSON); the last two have Arabic-Indic digits
for v in 2027-02-29 2027-04-31 2027-13-01 2031-2-3 2031-2-03 2031-02-3 20310203 03.02.2031 2031-02-03T00:00:00Z " " " 2031-02-03" $'2031-02-03\n' ٢٠٣١-02-03 ٢٠٣١-٠٢-٠٣; do
  n="${v//$'\n'/\\n}"
  bad="tasks: bad due date \"$n\": use YYYY-MM-DD, a real calendar day"
  t add e1 X --due "$v"; refused "add --due '$n'" "$bad"
  t edit @1 --due "$v"; refused "edit --due '$n'" "$bad"
done
t add e1 X --due ""; refused "add --due ''" 'tasks: bad due date "": use YYYY-MM-DD, a real calendar day'
t edit @1 --title New --due 2031-02-30; refused "a bad date with a good title" 'tasks: bad due date "2031-02-30": use YYYY-MM-DD, a real calendar day'
t list; assert_contains "a bad date with a good title: the db keeps the title and the date" "$OUT" "@1 T [idea, due 2027-12-31]"

echo "-- due date: other changes keep it, and it keeps status_changed (request 73)"
fresh; t import "$TMP/dates.json" >/dev/null
t edit e1/1 --due 2031-02-03 >/dev/null; assert "edit --due keeps status_changed" test "$(story 1 's["due"], s["status_changed"]')" = "2031-02-03 2020-01-01T00:00:00Z"
t edit e1/1 --due "" >/dev/null; assert "clearing keeps status_changed" test "$(story 1 's["due"], s["status_changed"]')" = "None 2020-01-01T00:00:00Z"
t edit e1/1 --due 2031-02-03 >/dev/null
t status e1/1 "done" >/dev/null; assert "status keeps the due date" test "$(story 1 's["status"], s["due"]')" = "done 2031-02-03"
t move e1/1 --last >/dev/null; assert "move keeps the due date" test "$(dues)" = "2=None 1=2031-02-03"
t edit e1/1 --title Renamed >/dev/null; assert "edit --title keeps the due date" test "$(story 1 's["title"], s["due"]')" = "Renamed 2031-02-03"
t edit-epic e1 --repo r2 >/dev/null; assert "edit-epic keeps the due date" test "$(story 1 's["due"]')" = 2031-02-03

echo "-- due date: a tasks.json written by an older copy (request 73)"
python3 -I -B -c 'import json, sys
d = json.load(open(sys.argv[1])); d["version"] = 2
for s in d["epics"][0]["stories"]: del s["due"]
json.dump(d, open(sys.argv[1], "w"))' "$TJ"
assert "the older copy's file has no dates" test "$(grep -c '"due"' "$TJ")" = 0
t status @2 "done" >/dev/null
assert "the next write brings the dates back" test "$(jq_py "$TJ" 'print(d["version"])') $(dues)" = "3 2=None 1=2031-02-03"

echo "-- version-2 db: the due column (request 73)"
# mkv2: a fresh store whose db is version 2, with the schema tasks.py had before request 73: epic e1 (repo r) with P
# (e1/1, theme A) and its sub-story Kid; theme A is pink, which a new theme would not get
mkv2() {
  fresh; mkdir -p "$CLAUDERAPTOR_TASKS_STATE_DIR"
  python3 -I -B - "$DB" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE schema_version (version INTEGER PRIMARY KEY);
CREATE TABLE epics (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, pos INTEGER NOT NULL, repo TEXT);
CREATE TABLE stories (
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
  UNIQUE (epic_id, number));
CREATE TABLE theme_colours (
  id INTEGER PRIMARY KEY, repo TEXT, theme TEXT NOT NULL, colour TEXT NOT NULL);
CREATE UNIQUE INDEX theme_colours_key ON theme_colours (COALESCE(repo, ''), theme);
INSERT INTO schema_version VALUES (2);
INSERT INTO epics VALUES (1, 'e1', 1, 'r');
INSERT INTO stories VALUES (1, 1, NULL, '1', 'P', 'd', 'in progress', '["a.md"]', 1, 'A', '2020-01-01T00:00:00Z');
INSERT INTO stories VALUES (2, 1, 1, NULL, 'Kid', '', 'done', '[]', 1, NULL, NULL);
INSERT INTO theme_colours VALUES (1, 'r', 'A', 'pink');
""")
PY
  chmod 600 "$DB"; }
mkv2; cp "$DB" "$TMP/v2.db"
t list; assert "list on v2" test "$RC:$OUT" = "$(printf '0:e1 (0 open, 1 done)\n  @1 1 P [in progress, 1/1 done]\n    @2 Kid [done]')"
assert "load on v2: due None" test "$(python3 -I -B -c "
import importlib.util, sys
s = importlib.util.spec_from_file_location('tasks', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
p = m.load(sys.argv[2])[0]['stories'][0]; print(p['title'], p['due'], p['stories'][0]['due'])" "$TS" "$DB")" = "P None None"
assert "v2 db unchanged by reading" cmp "$DB" "$TMP/v2.db"
t add e1 X --due 2031-02-03; assert "add --due on a v2 db" test "$RC:$OUT:$(maxver)" = "0:added @3 e1: X (idea):3"
assert "v2 db: old data kept, due null" test "$(jq_py "$TJ" 'e = d["epics"][0]; del e["stories"][1]; print(d == {"version": 3, "epics": [{"name": "e1", "repo": "r", "stories": [
  {"id": 1, "number": "1", "title": "P", "description": "d", "status": "in progress", "theme": "A", "status_changed": "2020-01-01T00:00:00Z", "due": None, "files": ["a.md"], "stories": [
    {"id": 2, "number": None, "title": "Kid", "description": "", "status": "done", "theme": None, "status_changed": None, "due": None, "files": [], "stories": []}]}]}],
  "theme_colours": [{"repo": "r", "theme": "A", "colour": "pink"}]})')" = True
t edit @1 --due 2031-02-04; assert "a second change on the v2 db" test "$RC:$(dues)" = "0:1=2031-02-04 2=None 3=2031-02-03"

echo "-- version-2 db: concurrent first opens (request 73)"
# racer <args...>: tasks.py, but whoever sees no due column waits 1 s before adding it. Each of the 8 would see none, and
# all but one fail, if looking and adding were not in one transaction.
racer() { python3 -I -B -c "
import importlib.util, sys, time
s = importlib.util.spec_from_file_location('tasks', sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
real = m.columns
def slow(conn, table):
    c = real(conn, table)
    if table == 'stories' and 'due' not in c:
        time.sleep(1)
    return c
m.columns = slow; sys.exit(m.main(sys.argv[2:]))" "$TS" "$@"; }
mkv2
for i in 1 2 3 4 5 6 7 8; do (racer add e1 "T$i" --due "2031-02-0$i" >"$TMP/w$i.out" 2>&1; echo $? >"$TMP/w$i.rc") & done
wait
assert "all 8 exit 0" test "$(cat "$TMP"/w?.rc | tr '\n' ' ')" = "0 0 0 0 0 0 0 0 "
assert_not_contains "v2 race: no duplicate column" "$(cat "$TMP"/w?.out)" "duplicate column"
assert "all 8 dates stored, each with its story" test "$(jq_py "$TJ" 'print(sorted((s["title"], s["due"]) for s in d["epics"][0]["stories"][1:]) == [("T%d" % i, "2031-02-0%d" % i) for i in range(1, 9)])')" = True

echo "-- due date: the rule and the docs (request 73)"
assert "rules/tasks.md: first line" test "$(head -n 1 "$ROOT/claude/rules/tasks.md")" = "<!-- main session only -->"
# the due-date bullet alone, as one line
rule="$(awk '/^- /{on = /^- \*\*Something has to be done or checked on a certain day/} on' "$ROOT/claude/rules/tasks.md" | tr -s '\n ' ' ')"
for w in '--due <YYYY-MM-DD>' "never only a note in Claude's memory" 'checking the first run of a new timer' 'tasks.py edit <ref> --due' 'Name the task to the user' 'a date alone starts nothing' \
  'Agents in worktrees still never change the store: they put such a follow-up in their report'; do
  assert_contains "the due-date rule says: $w" "$rule" "$w"
done
t -h
for c in add edit; do assert_contains "-h: --due on the $c line" "$(grep "^  tasks.py $c " <<<"$OUT")" "[--due D]"; done
readme="$(sed -n '/^## Task store$/,/^## Artifacts list$/p' "$ROOT/README.md" | tr '\n' ' ')"
# shellcheck disable=SC2016
for w in 'tasks.py add <epic> <title> [--number N] [--desc D] [--status S] [--parent REF] [--theme T] [--due D]' \
  'tasks.py edit <ref> [--title T] [--desc D] [--number N] [--theme T] [--due D]' 'edit --due ""' 'version 3' \
  'an older copy of `tasks.py` that writes to the same db leaves the due dates out of `tasks.json` until the next write'; do
  assert_contains "README's Task store says: $w" "$readme" "$w"
done

echo "-- the lines left open at a merge: the rule (request 83)"
# bullet_of <start>: that top-level bullet alone, as one line
bullet_of() { START="- **$1" awk '/^- /{on = index($0, ENVIRON["START"]) == 1} on' "$ROOT/claude/rules/tasks.md" | tr -s '\n ' ' '; }
rule="$(bullet_of 'Its branch merges:')"
# shellcheck disable=SC2016
for w in '**`wait` printed `Left open:` lines under MERGED:**' \
  '- `bug`: check that it is still there on main and that the store doesn'\''t have it yet. Then add it without asking, as a top-level story that names its request in `--desc`.' \
  '- `ask`: show it to the user, and add it only after their answer.'; do
  assert_contains "the merge rule says: $w" "$rule" "$w"
done
# shellcheck disable=SC2016
assert_contains "the rule for unplanned work points to it" "$(bullet_of "Work comes out of a request that its brief didn't plan")" \
  'The `Left open:` lines of a merge go by "Its branch merges" above: an `ask` line waits for the user'\''s answer.'

echo "-- audits: the rule (request 73)"
# the audits bullet alone, with its lines and as one line
bullet="$(awk '/^- /{on = /^- \*\*An audit of a whole repo has ended/} on' "$ROOT/claude/rules/tasks.md")"
rule="$(tr -s '\n ' ' ' <<<"$bullet")"
# shellcheck disable=SC2016,SC2088
for w in 'An audit of a whole repo has ended' '(security, tests, repo health, UX or the whole app; also `review.sh --suite`)' \
  'its results are saved and its findings are stories' "A review of one branch or PR isn't an audit" \
  'add one entry at the end of the array `audits`' '~/code/clauderaptor/private/audits.json' \
  'Leave earlier entries as they are, also those of the same repo and kind' \
  '`repo`: the repo'\''s name' '`kind`: the word an earlier audit of that kind has in the list (Security, Tests, Repo health, UX, Whole app)' \
  '`date`: the day of the audit' '`results`: exactly one of' "{\"kb\": \"<article's file name without .md>\"}" \
  "{\"file\": \"<path from the tasks folder, starting with the epic's folder>\"}" '{"artifact": "https://claude.ai/' \
  'A `file` result must be in the tasks folder and attached to a story' \
  'a `--suite` report is saved elsewhere, so copy it into the epic'\''s folder and attach it first' \
  'With none it is `[]`' 'never leave it out' 'a number, without `@`' \
  '`smaller`: how many other findings there are' '`next`: the id of the next audit'\''s task, a story with `--due`' \
  '`null` when no next audit is planned' 'the findings the audit rated high' \
  'in an audit without ratings, those that can lose or leak data or cost money' \
  '`python3 -m json.tool ~/code/clauderaptor/private/audits.json >/dev/null`' \
  'name the serious findings to the user, so they can correct them'; do
  assert_contains "the audits rule says: $w" "$rule" "$w"
done
# the example to copy is an entry that raptornest reads
# shellcheck disable=SC2016
example="$(sed -n '/^ *```json$/,/^ *```$/{/```/!p}' <<<"$bullet")"
OUT="$(python3 -I -c 'import datetime, json, re, sys
e = json.loads(sys.argv[1])
def whole(v): return type(v) is int
assert sorted(e) == ["date", "kind", "next", "repo", "results", "serious", "smaller"], "keys"
assert re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", e["date"]), "date form"
datetime.date.fromisoformat(e["date"])
assert len(e["results"]) == 1 and set(e["results"]) <= {"kb", "file", "artifact"}, "results"
assert type(e["serious"]) is list and e["serious"], "serious"
assert all(whole(f["task"]) and type(f["what"]) is str and f["what"].strip() for f in e["serious"]), "serious item"
assert whole(e["smaller"]) and whole(e["next"]), "smaller, next"
print("valid")' "$example" 2>&1)"
assert "the audits rule's example is a valid entry: $OUT" test "$OUT" = valid

echo "-- help and docs (A20)"
t -h; assert "-h exits 0" test "$RC" -eq 0
for c in add-epic add status list move import edit edit-epic themes; do assert_contains "-h names $c" "$OUT" "$c"; done
assert "tasks.py is executable" test -x "$TS"
for w in CLAUDERAPTOR_TASKS_STATE_DIR CLAUDERAPTOR_TASKS_DIR -- tasks.json '@<id>' 'tasks.py move' 'tasks.py import' 'tasks.py edit' --replace; do
  [ "$w" = -- ] && w=--tasks-dir
  assert "README names $w" grep -q -F -e "$w" "$ROOT/README.md"
done
for w in --repo --theme 'tasks.py themes' 'tasks.py edit-epic' status_changed; do
  assert "README names $w" grep -q -F -e "$w" "$ROOT/README.md"
done
# shellcheck disable=SC2016
assert "README names the db's default path" grep -q -F '${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db' "$ROOT/README.md"
# shellcheck disable=SC2088
assert "rules/tasks.md names the new path" grep -q -F '~/code/clauderaptor/scripts/tasks.py' "$ROOT/claude/rules/tasks.md"
assert "nothing but this file names apps/stats" test -z "$(git -C "$ROOT" grep -n 'apps/stats' -- . ':!tests/test_tasks.sh')"
assert "apps/stats is not tracked" test -z "$(git -C "$ROOT" ls-files apps/stats)"
for w in --repo 'tasks.py themes'; do assert "rules/tasks.md names $w" grep -q -F -e "$w" "$ROOT/claude/rules/tasks.md"; done
# shellcheck disable=SC2016
assert "rules/tasks.md says to write the file first" grep -q -F 'write the file first, then add it to its story' "$ROOT/claude/rules/tasks.md"
# shellcheck disable=SC2016
assert "README names the refusal" grep -q -F '`add --file` and `edit --add-file` refuse a file' "$ROOT/README.md"

finish
