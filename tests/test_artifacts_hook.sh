#!/usr/bin/env bash
# Tests for scripts/artifacts-hook.py: a copy of the script in a temp checkout with its own private/, made-up
# artifacts, no network. A1-A20 are the acceptance criteria of the change that added it.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

export HOME="$TMP/home"; mkdir -p "$HOME"
R="$TMP/w/clauderaptor"          # the checkout the script is in
P="$R/private"; F="$P/artifacts.json"; H="$R/scripts/artifacts-hook.py"
mkdir -p "$R/scripts" "$P/tasks/sub"; cp "$ROOT/scripts/artifacts-hook.py" "$R/scripts/"
git init -q -b main "$R"; git init -q -b main "$P"; ln -s private/tasks "$R/tasks"
for r in alpha beta; do
  git init -q -b main "$TMP/w/$r"; git -C "$TMP/w/$r" commit -q --allow-empty -m init; mkdir "$TMP/w/$r/sub"
done
git -C "$TMP/w/alpha" worktree add -q "$TMP/w/alpha-p3-14" -b wt
mkdir "$TMP/nogit"
A="$TMP/w/alpha"; B="$TMP/w/beta"
ART=mcp__claude-artifacts__; DOC=mcp__claude_ai_Claude_Docs__
L=https://claude.ai/artifact   # made-up links only

# payload <tool> <input JSON> <cwd> [text block]...: the hook's stdin
payload() {
  python3 -c '
import json, sys
tool, given, cwd, *blocks = sys.argv[1:]
print(json.dumps({"hook_event_name": "PostToolUse", "tool_name": tool, "tool_input": json.loads(given), "cwd": cwd,
                  "tool_response": [{"type": "text", "text": b} for b in blocks]}))' "$@"
}
# hook: runs the script on stdin. Every run must be silent and exit 0: a run that isn't is a failure of its own.
hook() {
  python3 -I -B "$H" >"$TMP/out" 2>"$TMP/err"; RC=$?
  if [ "$RC" != 0 ] || [ -s "$TMP/out" ] || [ -s "$TMP/err" ]; then fail "hook run: exit $RC, $(cat "$TMP/out" "$TMP/err")"; fi
}
quiet() { assert "$1: exit 0, no output" test "$RC" = 0 -a ! -s "$TMP/out" -a ! -s "$TMP/err"; }
send() { payload "$@" > "$TMP/stdin"; hook < "$TMP/stdin"; }
# check <name> <python expression>: d is the file's JSON, e(id) an entry, n the number of entries, recent(t) says
# whether the time is within the last 2 minutes
check() {
  assert "$1" python3 -c '
import json, sys
from datetime import datetime, timezone
d = json.load(open(sys.argv[1], encoding="utf-8"))
n = len(d["artifacts"])
def e(i):
    [one] = [a for a in d["artifacts"] if a["id"] == i]
    return one
def recent(t):
    when = datetime.strptime(t, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    return 0 <= (datetime.now(timezone.utc) - when).total_seconds() < 120
assert eval(sys.argv[2])' "$F" "$2"
}
# snap, same <name>: the file has the same bytes, inode and modification time as at the last snap
snap() { cp "$F" "$TMP/snap"; STAT="$(stat -c '%i %y' "$F")"; }
same() { assert "$1: same file" test "$(stat -c '%i %y' "$F")" = "$STAT"; assert "$1: same bytes" cmp -s "$F" "$TMP/snap"; }
no_temp() { assert "$1" test -z "$(find "$P" -maxdepth 1 -name '.tasks-*')"; }
# seed: one recorded artifact, id-1 in repo alpha, with hand-set values and a key the hook doesn't know
seed() {
  cat > "$F" <<EOF
{"version": 1, "artifacts": [{"id": "id-1", "title": "T", "link": "$L/AbC1", "kind": "Page",
 "updated": "2026-01-02T03:04:05Z", "repo": "alpha", "deleted": false,
 "manual": {"repo": "gamma", "topic": "x", "tasks": ["demo/1"], "link": "https://example.com/"}, "extra": [1]}]}
EOF
  snap
}
KEPT='e("id-1")["manual"] == {"repo": "gamma", "topic": "x", "tasks": ["demo/1"], "link": "https://example.com/"} and e("id-1")["extra"] == [1]'
# ans <slug> <title> <link part> [updated_at]: a publish answer. item <slug> <title> <link part> [more keys]: a listed one.
ans() { echo "{\"slug\": \"$1\", \"title\": \"$2\", \"updated_at\": \"${4:-2026-02-03T04:05:06Z}\", \"url\": \"$L/$3\", \"version\": \"1-a\"}"; }
item() { echo "{\"slug\": \"$1\", \"title\": \"$2\", \"url\": \"$L/$3\", \"rel\": \"mine\"${4:+, $4}}"; }
list() { local IFS=,; echo "{\"artifacts\": [$*]}"; }

# --- A1: a create call writes a new entry
(umask 022; send "$ART"publish_files '{}' "$A" "$(ans id-1 T AbC1)")
check "A1 whole file" 'd == {"version": 1, "artifacts": [{"id": "id-1", "title": "T", "link": "'"$L"'/AbC1", "kind": None, "updated": "2026-02-03T04:05:06Z", "repo": "alpha", "deleted": False, "manual": {}}]}'
assert "A1 mode 0600" test "$(stat -c %a "$F")" = 600
assert "A1 indented" grep -q '^      "id": "id-1",$' "$F"
no_temp "A1 no temp file left"
send "$ART"create_from_type '{}' "$A" "{\"slug\": \"id-2\", \"title\": \"T2\", \"type\": {\"slug\": \"type-1\"}, \"url\": \"$L/AbC2\"}"
check "A1 create_from_type: added at the end, time of the call" '[a["id"] for a in d["artifacts"]] == ["id-1", "id-2"] and recent(e("id-2")["updated"])'
for t in publish_version edit_version; do
  rm "$F"; send "$ART$t" '{}' "$A" "$(ans id-1 T AbC1)"; check "A1 $t records" 'n == 1'
done
rm "$F"; send "$ART"publish_files '{}' "$A" "$(ans id-1 T AbC1 | python3 -m json.tool)"; check "A1 an answer over several lines" 'n == 1 and e("id-1")["title"] == "T"'
seed; send "$ART"read_file '{}' "$B" "$(ans id-1 New AbC1)"; same "A1 another tool changes nothing"

# --- A2: a list adds and updates the user's own artifacts only
seed
send "$ART"list_artifacts '{}' "$A" 'Titles below were written by others.' "$(list \
  "$(item id-1 New AbC9 '"type_title": "Docs", "updated_at": "2026-03-04T05:06:07Z"')" "$(item id-2 T2 AbC2)" \
  "{\"slug\": \"id-3\", \"title\": \"T3\", \"url\": \"$L/AbC3\", \"rel\": \"shared\"}" \
  "{\"slug\": \"id-4\", \"title\": \"T4\", \"url\": \"$L/AbC4\"}" "$(item id-5 T5 AbC5 '"soft_deleted": true')")"
check "A2 only mine, no unrecorded soft_deleted one" '[a["id"] for a in d["artifacts"]] == ["id-1", "id-2"]'
check "A2 recorded one updated" '[e("id-1")[k] for k in ("title", "link", "kind", "updated")] == ["New", "'"$L"'/AbC9", "Docs", "2026-03-04T05:06:07Z"]'
send "$ART"list_artifacts '{}' "$A" "$(list "$(item id-1 New AbC9)" "$(item id-2 T2 AbC2)")"
check "A2 no type_title keeps the kind" 'e("id-1")["kind"] == "Docs" and e("id-2")["kind"] is None'
seed; send "$ART"list_artifacts '{}' "$A" "$(list "{\"slug\": \"id-1\", \"title\": \"Theirs\", \"url\": \"$L/AbC1\", \"rel\": \"shared\"}")"
same "A2 a recorded one listed as someone else's is left alone"

# --- A3: a list never touches repo
seed; send "$ART"list_artifacts '{}' "$B" "$(list "$(item id-1 New AbC1)" "$(item id-2 T2 AbC2)")"
check "A3 repo null for a new one, kept for a recorded one" 'e("id-2")["repo"] is None and e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'

# --- A4: an update changes the same entry
seed; send "$ART"publish_version '{}' "$B" "$(ans id-1 New AbC1)"
check "A4 one entry with the new title, date and repo" 'n == 1 and [e("id-1")[k] for k in ("title", "updated", "repo")] == ["New", "2026-02-03T04:05:06Z", "beta"]'
check "A4 kind kept" 'e("id-1")["kind"] == "Page"'
seed; send "$ART"publish_version '{}' "$B" "$(ans id-1 First AbC1)" "$(ans id-1 Last AbC1)"
check "A4 the last answer wins" 'n == 1 and e("id-1")["title"] == "Last"'

# --- A5: an answer without a title or link updates a recorded artifact and never adds one
MOVED='n == 1 and e("id-1")["title"] == "T" and recent(e("id-1")["updated"])'
seed; send "$ART"edit_version '{}' "$A" '{"slug": "id-1", "version": "2-b"}'; check "A5 by the answer's slug" "$MOVED"
for id in id-1 "$L/AbC1" AbC1; do
  seed; send "$DOC"update "{\"container\": {\"kind\": \"project\", \"id\": \"$id\"}}" "$A" '{"verdict": "allow", "rev": 2}'
  check "A5 by container.id $id" "$MOVED"
  check "A5 by container.id $id: kind kept" 'e("id-1")["kind"] == "Page"'
done
seed; send "$ART"edit_version "{\"slug\": \"$L/AbC1\"}" "$A" '{"version": "2-b"}'; check "A5 by the input's slug" "$MOVED"
seed; send "$DOC"update '{"ref": {"object": "project", "id": "id-1"}}' "$A" '{"verdict": "allow"}'; check "A5 by a project ref" "$MOVED"
seed; send "$DOC"update '{"ref": {"object": "node", "id": "id-1"}}' "$A" '{"verdict": "allow"}'; same "A5 a node ref is not an artifact"
send "$DOC"update "{\"container\": {\"id\": \"id-9\"}, \"text\": \"see $L/AbC1 and id-1\"}" "$A" '{"verdict": "allow"}'; same "A5 a text with the link is no match"
send "$DOC"update "{\"container\": {\"id\": \"see $L/AbC1\"}}" "$A" '{"verdict": "allow"}'; same "A5 an id that only contains the link is no match"
send "$ART"edit_version '{"slug": "id-1"}' "$A" '{"slug": "id-9", "version": "2-b"}'; same "A5 unknown answer slug"
send "$ART"edit_version '{}' "$A" '{"slug": "id-9", "title": "T9"}'; same "A5 unknown, no link"
send "$ART"edit_version '{}' "$A" "{\"slug\": \"id-9\", \"url\": \"$L/AbC9\"}"; same "A5 unknown, no title"
send "$ART"list_artifacts '{"limit": 1}' "$A" '{"artifacts": [{"slug": "id-9", "title": "T9", "rel": "mine"}]}'; same "A5 listed without a link"
NOSLUG="{\"title\": \"T9\", \"url\": \"$L/AbC9\", \"rel\": \"mine\"}"
seed; send "$ART"publish_files '{}' "$A" "$NOSLUG"; same "A5 a title and link without an id"
send "$ART"list_artifacts '{}' "$A" "$(list "$NOSLUG")"; same "A5 listed without an id"
seed; send "$ART"publish_version '{}' "$A" '{"slug": "id-1", "title": "New", "url": ""}'
check "A5 an empty link keeps the recorded one" 'e("id-1")["link"] == "'"$L"'/AbC1" and e("id-1")["title"] == "New"'
seed; send "$ART"list_artifacts '{}' "$A" '{"artifacts": [{"slug": "id-1", "title": "New", "url": "", "rel": "mine"}]}'
check "A5 an empty link in a list keeps the recorded one" 'e("id-1")["link"] == "'"$L"'/AbC1" and e("id-1")["title"] == "New"'

# --- A6: one date format
while read -r given want; do
  seed; send "$ART"publish_version '{}' "$A" "$(ans id-1 T AbC1 "$given")"
  check "A6 update with $given" 'e("id-1")["updated"] == "'"$want"'"'
  send "$ART"list_artifacts '{}' "$A" "$(list "$(item id-1 T AbC1)" "$(item id-2 T AbC2 "\"updated_at\": \"$given\"")")"
  check "A6 list with $given" 'e("id-2")["updated"] == "'"$want"'"'
done <<'EOF'
2026-05-06T07:08:09Z 2026-05-06T07:08:09Z
2026-01-01T01:30:00+02:00 2025-12-31T23:30:00Z
2026-05-06T07:08:09.987654Z 2026-05-06T07:08:09Z
2026-05-06T07:08:09.5-01:00 2026-05-06T08:08:09Z
2026-05-06T07:08:09 2026-05-06T07:08:09Z
EOF
for bad in '"soon"' 17 null '"0001-01-01T00:00:00+05:00"' NONE; do
  key="\"updated_at\": $bad"; [ "$bad" != NONE ] || key='"x": 1'
  seed; send "$ART"publish_version '{}' "$A" "{\"slug\": \"id-1\", \"title\": \"T\", \"url\": \"$L/AbC1\", $key}"
  check "A6 update, date $bad: time of the call" 'recent(e("id-1")["updated"])'
  seed; send "$ART"list_artifacts '{}' "$A" "$(list "$(item id-1 New AbC1 "$key")" "$(item id-2 T2 AbC2 "$key")")"
  check "A6 list, date $bad: kept, and null for a new one" 'e("id-1")["updated"] == "2026-01-02T03:04:05Z" and e("id-1")["title"] == "New" and e("id-2")["updated"] is None'
done

# --- A7, A10: deleting marks the entry, a return clears the mark; hand-set values survive
seed; send "$ART"delete_artifact '{"slug": "id-1"}' "$B" '{"deleted": true, "slug": "id-1"}'
check "A7 deleted" 'e("id-1")["deleted"] is True'
check "A7 the other keys stay" '{**e("id-1"), "deleted": False} == json.load(open("'"$TMP/snap"'"))["artifacts"][0]'
check "A10 kept after a delete" "$KEPT"
send "$ART"publish_version '{}' "$A" "$(ans id-1 T AbC1)"; check "A7 an update clears it" 'e("id-1")["deleted"] is False'
check "A10 kept after an update" "$KEPT"
send "$ART"list_artifacts '{"query": "T"}' "$A" "$(list "$(item id-1 T AbC1 '"soft_deleted": true')")"; check "A7 soft_deleted in a list" 'e("id-1")["deleted"] is True'
check "A10 kept after a list" "$KEPT"
send "$ART"list_artifacts '{"query": "T"}' "$A" "$(list "$(item id-1 T AbC1)")"; check "A7 a list without it clears it" 'e("id-1")["deleted"] is False'
send "$ART"delete_artifact "{\"slug\": \"$L/AbC1\"}" "$A" '{"deleted": true}'; check "A7 delete found by the input" 'e("id-1")["deleted"] is True'
seed; send "$ART"delete_artifact '{"slug": "id-1"}' "$A" '{"deleted": false, "slug": "id-1"}'; same "A7 a delete that didn't happen"
send "$ART"delete_artifact '{"slug": "id-9"}' "$A" '{"deleted": true, "slug": "id-9"}'; same "A7 delete of an unknown one"

# --- A8: missing from a complete list
# many <n>: a list of n of the user's artifacts, m-1 to m-n, without id-1
many() {
  python3 -c '
import json, sys
print(json.dumps({"artifacts": [{"slug": f"m-{i}", "title": "M", "url": f"{sys.argv[2]}/M{i}", "rel": "mine"}
                                for i in range(1, int(sys.argv[1]) + 1)]}))' "$1" "$L"
}
while read -r n given; do
  seed; send "$ART"list_artifacts "$given" "$A" "$(many "$n")"
  check "A8 complete: $n items, input $given" 'e("id-1")["deleted"] is True and n == '"$n"' + 1'
  check "A8 complete: $n items, input $given: manual kept" "$KEPT"
done <<'EOF'
0 {}
2 {}
2 {"limit": 3}
199 {}
200 {"limit": 201}
200 {"limit": 500}
2 {"limit": 0}
199 {"limit": 501}
EOF
send "$ART"list_artifacts '{}' "$A" "$(list "$(item id-1 T AbC1)")"; check "A8 cleared when listed again" 'e("id-1")["deleted"] is False and e("m-1")["deleted"] is True'
while read -r n given; do
  seed; send "$ART"list_artifacts "$given" "$A" "$(many "$n")"
  check "A8 not complete: $n items, input $given" 'e("id-1") == json.load(open("'"$TMP/snap"'"))["artifacts"][0] and n == '"$n"' + 1'
done <<'EOF'
2 {"limit": 2}
200 {}
200 {"limit": 501}
200 {"limit": 0}
200 {"limit": "300"}
2 {"query": "M"}
2 {"type": "type-1"}
2 {"shared_only": true}
2 {"by_name": true}
2 {"cursor": "c"}
2 {"paged": true}
EOF
seed; send "$ART"list_artifacts '{"limit": 2}' "$A" "$(list "$(item id-2 T2 AbC2)" "{\"slug\": \"id-3\", \"title\": \"T3\", \"url\": \"$L/AbC3\", \"rel\": \"shared\"}")"
check "A8 not complete: someone else's item counts towards the limit" 'e("id-1") == json.load(open("'"$TMP/snap"'"))["artifacts"][0] and n == 2'
seed; send "$ART"list_artifacts '{}' "$A" '{"artifacts": [{"title": "no id", "rel": "mine"}]}'; same "A8 an item without an id: nothing is marked"
send "$ART"list_artifacts '{}' "$A" '{"error": "x"}'; same "A8 an answer that is no list"

# --- A9: the repo is the main checkout's folder name
while read -r want cwd; do
  seed; send "$ART"publish_version '{}' "$cwd" "$(ans id-1 New AbC1)"
  check "A9 $want from ${cwd#"$TMP"/}" 'e("id-1")["repo"] == "'"$want"'" and e("id-1")["title"] == "New"'
done <<EOF
beta $B
beta $B/sub
alpha $TMP/w/alpha-p3-14
clauderaptor $R
clauderaptor $P
clauderaptor $R/tasks/sub
EOF
seed; send "$ART"publish_version '{}' "$TMP/nogit" "$(ans id-1 New AbC1)"; check "A9 outside git: repo stays, title updated" 'e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'
seed; send "$ART"publish_version '{}' "$TMP/gone" "$(ans id-1 New AbC1)"; check "A9 deleted folder: repo stays, title updated" 'e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'
send "$ART"publish_version '{}' "$TMP/nogit" "$(ans id-2 T2 AbC2)"; check "A9 outside git: null for a new one" 'e("id-2")["repo"] is None'
cd "$B" || exit 1   # the hook's own folder is in a repo, and must not stand in for a missing cwd
seed; send "$ART"publish_version '{}' '' "$(ans id-1 New AbC1)"; check "A9 empty cwd: repo stays, title updated" 'e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'
seed; payload "$ART"publish_version '{}' '' "$(ans id-1 New AbC1)" | sed 's/"cwd": "", //' > "$TMP/stdin"; hook < "$TMP/stdin"
check "A9 no cwd: repo stays, title updated" 'e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'
cd "$ROOT" || exit 1
seed; GIT_DIR="$A/.git" send "$ART"publish_version '{}' "$B" "$(ans id-1 New AbC1)"; check "A9 a GIT_DIR in the environment is ignored" 'e("id-1")["repo"] == "beta"'
seed; GIT_COMMON_DIR="$A/.git" send "$ART"publish_version '{}' "$B" "$(ans id-1 New AbC1)"; check "A9 a GIT_COMMON_DIR in the environment is ignored" 'e("id-1")["repo"] == "beta"'
# The hook gives git 3 seconds: a git that takes 1 still counts, one that takes 20 doesn't hold the hook up.
mkdir "$TMP/bin"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/bin/sh\nsleep "$GIT_SLEEP"\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/bin/git"; chmod +x "$TMP/bin/git"
seed; GIT_SLEEP=1 PATH="$TMP/bin:$PATH" send "$ART"publish_version '{}' "$B" "$(ans id-1 New AbC1)"; check "A9 slow git within the limit" 'e("id-1")["repo"] == "beta"'
seed; start=$SECONDS; GIT_SLEEP=20 PATH="$TMP/bin:$PATH" send "$ART"publish_version '{}' "$B" "$(ans id-1 New AbC1)"; took=$((SECONDS - start))
check "A9 git past the limit: repo stays, title updated" 'e("id-1")["repo"] == "alpha" and e("id-1")["title"] == "New"'
assert "A9 git past the limit: stopped before the hook's own 10 s ($took s)" test "$took" -lt 9

# --- A11: bad input changes nothing and is silent
seed
hook < /dev/null; quiet "A11 empty stdin"; same "A11 empty stdin"
for bad in '{"tool_name": ' '[]' '{}' "{\"tool_name\": \"${ART}publish_files\", \"tool_input\": [], \"cwd\": 5, \"tool_response\": \"text\"}" \
  "{\"tool_name\": \"${ART}publish_files\", \"tool_response\": $(ans id-2 T2 AbC2)}" \
  "{\"tool_name\": \"${ART}publish_files\", \"tool_response\": [5, {\"type\": \"image\"}, {\"text\": 5}]}"; do
  hook <<< "$bad"; quiet "A11 $bad"; same "A11 $bad"
done
for block in 'Published.' '[1]' '"text"' '{"slug": ' ''; do
  send "$ART"publish_files '{"slug": "id-1"}' "$A" "$block"; quiet "A11 block '$block'"; same "A11 block '$block'"
done
mv "$P" "$TMP/private.away"
send "$ART"publish_files '{}' "$A" "$(ans id-1 T AbC1)"; quiet "A11 no private/"; assert "A11 private/ not created" test ! -e "$P"
mv "$TMP/private.away" "$P"

# --- A12: a list file the hook can't understand is left alone
for content in '' '{"version": 1, "artifacts": [' '{"version": 2, "artifacts": []}' '{"version": true, "artifacts": []}' \
  '{"artifacts": []}' '{"version": 1, "artifacts": {}}' '{"version": 1}' '[]'; do
  printf '%s' "$content" > "$F"; snap
  send "$ART"publish_files '{}' "$A" "$(ans id-1 T AbC1)"; quiet "A12 file '$content'"; same "A12 file '$content'"
done
echo '{"version": 1, "artifacts": ["note", {"title": "no id"}], "top": 1}' > "$F"
send "$ART"list_artifacts '{}' "$A" "$(list "$(item id-1 T AbC1)")"   # complete: it looks for missing ones
assert "A12 entries and keys it doesn't know are kept" python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["artifacts"][:2] == ["note", {"title": "no id"}] and d["artifacts"][2]["id"] == "id-1" and d["top"] == 1' "$F"

# --- A13: two sessions writing at once lose nothing
seed
exec 8<"$P"; flock 8
payload "$ART"publish_files '{}' "$A" "$(ans id-2 T2 AbC2)" > "$TMP/in2"; payload "$ART"publish_files '{}' "$A" "$(ans id-3 T3 AbC3)" > "$TMP/in3"
python3 -I -B "$H" < "$TMP/in2" 8<&- & p2=$!
python3 -I -B "$H" < "$TMP/in3" 8<&- & p3=$!
# at_lock <pid>: the hook has opened private/, which it does just before it asks for the lock
at_lock() { find "/proc/$1/fd" -lname "$P" 2>/dev/null | grep -q .; }
for _ in $(seq 100); do ! { at_lock "$p2" && at_lock "$p3"; } || break; sleep 0.1; done
sleep 1   # time enough for a hook that ignores the lock to write and end
assert "A13 the first waits for the lock on private/" at_lock "$p2"
assert "A13 the second waits for the lock on private/" at_lock "$p3"
same "A13 unchanged while the lock is held"
exec 8<&-; wait "$p2"; rc2=$?; wait "$p3"; rc3=$?
assert "A13 both exit 0" test "$rc2$rc3" = 00
check "A13 both entries are there" 'n == 3 and e("id-2")["title"] == "T2" and e("id-3")["title"] == "T3"'
# others: what is in private/ besides its own .git, the list and tasks/
others() { find "$P" -mindepth 1 -maxdepth 1 ! -name .git ! -name artifacts.json ! -name tasks "$@"; }
assert "A13 no lock file" test -z "$(others)"

# --- A14: a killed or failed write leaves the old file whole
# patched <replacement for os.replace>: runs the script with it, on an update of id-1
patched() {
  payload "$ART"publish_version '{}' "$A" "$(ans id-1 New AbC1)" > "$TMP/stdin"
  python3 -B -c '
import os, runpy, sys
def fail(*a): raise OSError("disk full")
os.replace = eval(sys.argv[2])
runpy.run_path(sys.argv[1], run_name="__main__")' "$H" "$1" <"$TMP/stdin" >"$TMP/out" 2>"$TMP/err"; RC=$?
}
seed; patched 'lambda *a: os._exit(9)'
assert "A14 killed: the run got to the replace" test "$RC" = 9
same "A14 killed"
assert "A14 killed: one leftover, with the ignored name" test "$(others | wc -l) $(others -name '.tasks-artifacts-*' | wc -l)" = "1 1"
rm "$P"/.tasks-artifacts-*
patched fail; quiet "A14 failed replace"; same "A14 failed replace"; assert "A14 failed replace: temp file removed" test -z "$(others)"
chmod 500 "$P"; send "$ART"publish_version '{}' "$A" "$(ans id-1 New AbC1)"; chmod 700 "$P"
quiet "A14 read-only private/"; same "A14 read-only private/"

# --- A15: an answer that changes nothing doesn't rewrite the file
seed; one="$(list "$(item id-1 New AbC1 '"updated_at": "2026-03-04T05:06:07Z"')" "$(item id-2 T2 AbC2)")"
send "$ART"list_artifacts '{}' "$A" "$one"; check "A15 the first list writes" 'n == 2'
snap; send "$ART"list_artifacts '{}' "$A" "$one"; same "A15 the same list again"
rm "$F"; send "$ART"list_artifacts '{}' "$A" '{"artifacts": []}'; assert "A15 an empty list makes no file" test ! -e "$F"

# --- A16: titles are only data
mkdir "$TMP/x"; cat > "$TMP/title.py" <<'EOF'
import json, sys
emoji = chr(0x1F996)
title = "$(touch x) `touch x` '\" ; touch x\n<b>&amp;</b> " + emoji
if sys.argv[1] == "answer":
    print(json.dumps({"slug": "id-1", "title": title, "url": "https://claude.ai/artifact/AbC1"}))
elif sys.argv[1] == "half":
    print(json.dumps({"slug": "id-1", "title": "cut " + chr(0xD83E)}))
else:
    raw = open(sys.argv[2], encoding="utf-8").read()
    assert json.loads(raw)["artifacts"][0]["title"] == title and emoji in raw
EOF
cd "$TMP/x" || exit 1
send "$ART"publish_files '{}' "$A" "$(python3 "$TMP/title.py" answer)"
cd "$ROOT" || exit 1
assert "A16 stored exactly, as UTF-8" python3 "$TMP/title.py" check "$F"
assert "A16 nothing ran" test -z "$(find "$TMP/x" "$R" "$A" -mindepth 1 -name x)"
seed; send "$ART"publish_files '{}' "$A" "$(python3 "$TMP/title.py" half)"; check "A16 half an emoji doesn't stop the write" 'e("id-1")["title"] == "cut ?"'

# --- A17: settings.json registers the hook
S="$ROOT/claude/settings.json"
assert "A17 matcher, command and timeout" python3 -c '
import json, sys
a, c = "mcp__claude-artifacts__", "mcp__claude_ai_Claude_Docs__"
tools = [a + t for t in ("list_artifacts", "publish_files", "publish_version", "edit_version", "create_from_type", "delete_artifact")] + [c + "batch", c + "update"]
assert json.load(open(sys.argv[1]))["hooks"]["PostToolUse"] == [{"matcher": "|".join(tools), "hooks": [{"type": "command",
    "command": "python3 -I -B ~/code/clauderaptor/scripts/artifacts-hook.py >/dev/null 2>&1 || true", "timeout": 10}]}]' "$S"
cmd="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["hooks"]["PostToolUse"][0]["hooks"][0]["command"])' "$S")"
C="$TMP/h/code/clauderaptor"; mkdir -p "$C/scripts" "$C/private"; cp "$H" "$C/scripts/"
payload "$ART"publish_files '{}' "$A" "$(ans id-1 T AbC1)" > "$TMP/stdin"
: > "$TMP/err"; HOME="$TMP/h" sh -c "$cmd" < "$TMP/stdin" >"$TMP/out" 2>&1; RC=$?
quiet "A17 the registered command"; assert "A17 the registered command records" grep -q '"id": "id-1"' "$C/private/artifacts.json"
rm "$C/scripts/artifacts-hook.py"
HOME="$TMP/h" sh -c "$cmd" < "$TMP/stdin" >"$TMP/out" 2>&1; RC=$?; quiet "A17 script missing"

# --- A20: Claude Docs, with prose after the first line
PROSE=$'\nThe doc is open. {"slug": "id-7"}\nMore prose.'
rm -f "$F"
send "$DOC"batch '{"batch": [], "container": {"kind": "project", "create": {"name": "T2", "doc": {}}}}' "$A" \
  "{\"verdict\": \"allow\", \"created\": {\"minted\": \"id-2\"}, \"frame\": {\"slug\": \"id-2\", \"url\": \"$L/AbC2\"}}$PROSE"
# is_doc <name> <title>: id-2 is the only entry, whole, with this title and the time of the call
is_doc() {
  check "$1" 'n == 1 and recent(e("id-2").pop("updated")) and e("id-2") == {"id": "id-2", "title": "'"$2"'", "link": "'"$L"'/AbC2", "kind": "Docs", "repo": "alpha", "deleted": False, "manual": {}}'
}
is_doc "A20 a new doc" T2
# doc <name> <title> <tool> <input> <answer>: on the recorded doc with an old date
doc() {
  sed -i 's/"updated": ".*"/"updated": "2026-01-01T00:00:00Z"/; s/"title": ".*"/"title": "T2"/' "$F"
  send "$DOC$3" "$4" "$A" "$5$PROSE"; is_doc "$1" "$2"
}
doc "A20 a text edit moves only the date" T2 update '{"ref": {"object": "node", "id": "n-1"}, "container": {"kind": "project", "id": "id-2"}}' '{"verdict": "allow", "rev": 2}'
doc "A20 a rename changes the title" T3 update '{"ref": {"object": "project", "id": "id-2"}}' '{"verdict": "allow", "frame": {"slug": "id-2", "title": "T3", "previousTitle": "T2"}}'
doc "A20 a batch on a doc that exists" T2 batch '{"batch": [], "container": {"kind": "project", "id": "id-2"}}' '{"verdict": "allow", "rev": 3}'
snap
for v in '"verdict": "deny"' '"rev": 2'; do
  send "$DOC"update '{"ref": {"object": "project", "id": "id-2"}}' "$A" "{$v, \"frame\": {\"slug\": \"id-2\", \"title\": \"T4\", \"url\": \"$L/AbC2\"}}$PROSE"
  same "A20 an answer with $v"
done

finish
