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
t add e1 "Přidat nápad" --number 24 --file "a.md#nadpis" --desc "Popis s háčky" >/dev/null
t add e1 "Podúkol" --parent e1/24 --number 24a >/dev/null
t add e1 "Hluboký" --parent @2 --status "done" >/dev/null
t add e1 "Nápad bez čísla" >/dev/null
t add e1 "Druhý" --number 25 >/dev/null; t move e1/25 --first >/dev/null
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
assert "tasks.json equals the file" test "$(python3 -I -B -c "import json,sys; print(json.load(open(sys.argv[1])) == json.load(open(sys.argv[2])))" "$TJ" "$TMP/a7.json")" = True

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
assert "nested 100 deep: tasks.json equals the file" test "$(python3 -I -B -c "import json,sys; print(json.load(open(sys.argv[1])) == json.load(open(sys.argv[2])))" "$TJ" "$TMP/chain100.json")" = True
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
for v in 2 '"1"' true null; do
  fresh; idfile "$v" 1 ""; t import "$TMP/id.json"
  fails "version $v" "tasks: can't import $TMP/id.json: version $v, but this tasks.py reads version 1; nothing changed"
done
fresh; printf '{"epics": []}\n' > "$TMP/nov.json"; t import "$TMP/nov.json"
fails "no version" "tasks: can't import $TMP/nov.json: version null, but this tasks.py reads version 1; nothing changed"

echo "-- import of another file into an empty db (A12)"
guard() { echo "tasks: $TJ holds a backup but the db $DB has no epics: it would be overwritten. Restore it with tasks.py import, or move the file away to start a new store; nothing changed"; }
for opt in "" --replace; do
  fresh; printf '%s\n' '{"version": 1, "epics": [{"name": "old", "stories": []}]}' > "$TJ"; snap
  t import "$TMP/a7.json" $opt; fails "other file over a backup ${opt:-plain}" "$(guard)"; same "other file ${opt:-plain}"
  t list; assert "other file ${opt:-plain}: no epics" test "$OUT" = "no epics yet: add one with tasks.py add-epic <name>"
done
fresh; t import "$TMP/a7.json"; assert "no tasks.json: other file imported" test "$RC" -eq 0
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
t edit @1 --title T2 --desc d3 --number 26 --add-file z.md
assert "all fields, in order" test "$OUT" = "@1 e1/26: edited title, description, number, files"
t edit e1/26 --number 25 >/dev/null
assert "status, parent and order unchanged" test "$(shape)" = "$SHAPE0"

echo "-- edit refusals (A17)"
t edit e2/33 --number 9 >/dev/null 2>&1; t add e2 Y --number 34 >/dev/null; snap
t edit e1/25; fails "nothing to edit" "tasks: nothing to edit: give --title, --desc, --number, --add-file or --remove-file"; same "nothing to edit"
for ti in "" "  "; do t edit e1/25 --title "$ti"; fails "title '$ti'" "tasks: the title is empty"; same "title '$ti'"; done
t edit e1/25 --title $'a\nb'; fails "newline title" "tasks: the title must be one line"; same "edit newline title"
t edit e1/25 --desc $'a\nb'; fails "newline desc" "tasks: the description must be one line"; same "edit newline desc"
t edit e1/25 --number "a b"; fails "bad number" "tasks: bad number 'a b': use letters, digits, . - and _"; same "edit bad number"
t edit e1/25 --number 33; fails "number of a sub-story" "tasks: number 33 is already used in epic e1 by @2"; same "edit dup number"
t edit e1/25 --add-file ../x; fails "add ../x" "tasks: bad file ../x: use a relative path without .. and an optional #heading"; same "add ../x"
t edit e1/25 --add-file r/25.md; fails "already listed" "tasks: @1 e1/25 already lists r/25.md"; same "already listed"
t edit e1/25 --add-file n.md --add-file n.md; fails "added twice" "tasks: @1 e1/25 already lists n.md"; same "added twice"
t edit e1/25 --remove-file nope.md; fails "not listed" "tasks: @1 e1/25 doesn't list nope.md; its files are: r/25.md, b.md#h"; same "not listed"
t edit @4 --remove-file x.md; fails "not listed, none" "tasks: @4 e1 doesn't list x.md; its files are: (none)"; same "not listed, none"
t edit @99 --title T; fails "unknown story" "tasks: no story @99"; same "edit unknown story"
t edit e2/34 --number 33; assert "same number in e2 accepted" test "$OUT" = "@6 e2/33: edited number"

echo "-- help and docs (A20)"
t -h; assert "-h exits 0" test "$RC" -eq 0
for c in add-epic add status list move import edit; do assert_contains "-h names $c" "$OUT" "$c"; done
assert "tasks.py is executable" test -x "$TS"
for w in CLAUDERAPTOR_TASKS_STATE_DIR CLAUDERAPTOR_TASKS_DIR -- tasks.json '@<id>' 'tasks.py move' 'tasks.py import' 'tasks.py edit' --replace; do
  [ "$w" = -- ] && w=--tasks-dir
  assert "README names $w" grep -q -F -e "$w" "$ROOT/apps/stats/README.md"
done
assert "Data section names the task db" test "$(sed -n '/^## Data/,$p' "$ROOT/apps/stats/README.md" | grep -c 'clauderaptor-tasks/tasks.db')" -ge 1

finish
