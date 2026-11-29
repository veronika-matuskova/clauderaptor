# shellcheck shell=bash
# Tests for apps/stats/tasks.py: the task store, its CLI and the tasks.json backup. Every path is in the temp dir.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

TS="$ROOT/apps/stats/tasks.py"
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/xdg"
export CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/state" CLAUDERAPTOR_TASKS_DIR="$TMP/tasks"
mkdir -p "$HOME" "$CLAUDERAPTOR_TASKS_DIR"
DB="$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db"; TJ="$CLAUDERAPTOR_TASKS_DIR/tasks.json"
RC=0
# t <args...>: runs tasks.py; OUT holds stdout and stderr, RC the exit code
t() { OUT="$(python3 -I -B "$TS" "$@" 2>&1)"; RC=$?; }
# fresh: a new empty store (db and tasks folder)
fresh() { rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR" "$CLAUDERAPTOR_TASKS_DIR"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"; }
# fails <name> <message>: the last t failed with exit 2 and that message, and tasks.json is as before (BEFORE)
fails() { assert "$1: exit 2" test "$RC" -eq 2; assert_contains "$1: message" "$OUT" "$2"; }
jq_py() { python3 -I -B -c "import json,sys; d=json.load(open(sys.argv[1])); $2" "$1"; }
snap() { cp "$TJ" "$TMP/before.json"; }
same() { assert "$1: tasks.json unchanged" cmp "$TJ" "$TMP/before.json"; }

echo "-- add-epic, files and modes (A1)"
t add-epic e1
assert_contains "add-epic prints" "$OUT" "added epic e1"
assert "state dir 0700" test "$(stat -c %a "$CLAUDERAPTOR_TASKS_STATE_DIR")" = 700
assert "db 0600" test "$(stat -c %a "$DB")" = 600
assert "tasks.json 0600" test "$(stat -c %a "$TJ")" = 600
assert "tasks.json content" test "$(jq_py "$TJ" 'print(d == {"version": 1, "epics": [{"name": "e1", "stories": []}]})')" = True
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
t add e1 "Přidat nápad" --number 24 --desc "one line" --status "done" --file requests/24.md --file improvements.md#24
assert "add line 1" test "$OUT" = "added @1 e1/24: Přidat nápad (done)"
t add e1 Sub --parent e1/24
assert "add line 2 (unnumbered)" test "$OUT" = "added @2 e1: Sub (idea)"
t add e1 Third
assert "third story" test "$OUT" = "added @3 e1: Third (idea)"
assert "tasks.json first story" test "$(jq_py "$TJ" 's=d["epics"][0]["stories"]; print(list(s[0]), s[0]["title"], s[0]["files"], s[0]["description"], s[0]["status"])')" = "['id', 'number', 'title', 'description', 'status', 'files', 'stories'] Přidat nápad ['requests/24.md', 'improvements.md#24'] one line done"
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
assert "load left no bytecode" test -z "$(find "$ROOT/apps/stats" -name __pycache__)"

echo "-- tasks folder (A13)"
fresh; mkdir -p "$TMP/A" "$TMP/B"
t add-epic x --tasks-dir "$TMP/A" >/dev/null
assert "--tasks-dir wins" test -f "$TMP/A/tasks.json" -a ! -e "$TMP/B/tasks.json"
fresh; CLAUDERAPTOR_TASKS_DIR="$TMP/B" t add-epic x
assert "env var used" test -f "$TMP/B/tasks.json"
fresh; t add-epic y --tasks-dir "$TMP/none"; fails "missing folder" "tasks: no tasks folder at $TMP/none"
assert "nothing written" test ! -e "$TMP/none" -a ! -e "$DB"
mkdir "$TMP/copy"; cp "$ROOT/apps/stats/tasks.py" "$ROOT/apps/stats/stats.py" "$TMP/copy/"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$TMP/copy/tasks.py" add-epic z 2>&1)"; RC=$?
fails "no git, no option" "tasks: can't find the tasks folder: give --tasks-dir or set CLAUDERAPTOR_TASKS_DIR"
assert "no db made" test ! -e "$DB"

echo "-- worktree uses the main checkout's tasks/ (A14)"
fresh; M="$TMP/main"; mkdir -p "$M/apps/stats" "$M/tasks"
cp "$ROOT/apps/stats/tasks.py" "$ROOT/apps/stats/stats.py" "$M/apps/stats/"; touch "$M/tasks/.gitkeep"
git init -q "$M"; git -C "$M" add -A; git -C "$M" commit -q -m i; git -C "$M" worktree add -q "$TMP/wt" 2>/dev/null
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$TMP/wt/apps/stats/tasks.py" add-epic w 2>&1)"; RC=$?
assert "worktree run ok" test "$RC" -eq 0
assert "main's tasks.json written" test -f "$M/tasks/tasks.json"
assert "worktree has none" test ! -e "$TMP/wt/tasks/tasks.json"
rm "$M/tasks/tasks.json"; rm -rf "$CLAUDERAPTOR_TASKS_STATE_DIR"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR python3 -I -B "$M/apps/stats/tasks.py" add-epic w 2>&1)"; RC=$?
assert "main's own copy writes the same file" test -f "$M/tasks/tasks.json"
# tasks itself, not tasks/tasks.json: git refuses a path beyond a link, and tasks may be a link into private/
assert "the repo's tasks folder (and its tasks.json) is gitignored" git -C "$ROOT" check-ignore -q tasks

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
  fails "backup '${content:0:12}'" "tasks: $TJ holds a backup but the db $DB has no epics: it would be overwritten. Move the file away to start a new store; nothing changed"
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
assert "schema_version holds 1" test "$(python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT version FROM schema_version').fetchall())" "$DB")" = "[(1,)]"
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
fresh; mkdir "$TMP/nogit"; cp "$ROOT/apps/stats/tasks.py" "$ROOT/apps/stats/stats.py" "$TMP/nogit/"
OUT="$(env -u CLAUDERAPTOR_TASKS_DIR PATH="$TMP/nobin" /usr/bin/python3 -I -B "$TMP/nogit/tasks.py" add-epic e1 2>&1)"; RC=$?
fails "git missing" "tasks: git: No such file or directory"
fresh; t add-epic e1 >/dev/null; t add-epic e2 >/dev/null
t add e1 A >/dev/null; t add e1 B >/dev/null; t add e1 C --parent @1 >/dev/null; t add e2 D >/dev/null; t add e1 E --parent @1 >/dev/null
assert "epic pos 1, 2" test "$(python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT name, pos FROM epics ORDER BY id').fetchall())" "$DB")" = "[('e1', 1), ('e2', 2)]"
assert "story pos per sibling group" test "$(python3 -I -B -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT title, pos FROM stories ORDER BY id').fetchall())" "$DB")" = "[('A', 1), ('B', 2), ('C', 1), ('D', 1), ('E', 2)]"
fresh; t add-epic e1 >/dev/null; t add e1 "Přidat" --number 1 --file a.md --file "b.md#h" >/dev/null
printf '%s\n' '{' '  "version": 1,' '  "epics": [' '    {' '      "name": "e1",' '      "stories": [' '        {' '          "id": 1,' '          "number": "1",' '          "title": "Přidat",' '          "description": "",' '          "status": "idea",' '          "files": [' '            "a.md",' '            "b.md#h"' '          ],' '          "stories": []' '        }' '      ]' '    }' '  ]' '}' > "$TMP/expected.json"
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

echo "-- help and docs (A20)"
t -h; assert "-h exits 0" test "$RC" -eq 0
for c in add-epic add status list; do assert_contains "-h names $c" "$OUT" "$c"; done
assert "tasks.py is executable" test -x "$TS"
for w in CLAUDERAPTOR_TASKS_STATE_DIR CLAUDERAPTOR_TASKS_DIR -- tasks.json '@<id>'; do
  [ "$w" = -- ] && w=--tasks-dir
  assert "README names $w" grep -q -F -e "$w" "$ROOT/apps/stats/README.md"
done
assert "Data section names the task db" test "$(sed -n '/^## Data/,$p' "$ROOT/apps/stats/README.md" | grep -c 'clauderaptor-tasks/tasks.db')" -ge 1

finish
