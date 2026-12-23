# shellcheck shell=bash
# Tests for scripts/insights-digest.py: the digest of the stats db and the transcripts. Every path is in the temp
# dir and all data is made up.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SCRIPT="$ROOT/scripts/insights-digest.py"
export HOME="$TMP/home"
unset CLAUDE_CONFIG_DIR
mkdir -p "$HOME"
DB="$TMP/stats.db"; PROJ="$TMP/projects"; OUTDIR="$TMP/out"
D="$OUTDIR/digest.md"; U="$OUTDIR/user-messages.md"
SINCE=2026-01-10T00:00:00Z; UNTIL=2026-01-20T00:00:00Z
RC=0

# dg <args...>: runs the script; OUT its stdout, ERR its stderr, RC the exit code
dg() { OUT="$(python3 -I -B "$SCRIPT" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
# run [args...]: a run over the usual db, projects and period into a new OUTDIR
run() { rm -rf "$OUTDIR"; dg --db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR" "$@"; }
# sql <statements>: run on the db
sql() { python3 -I -B -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit()' "$DB" "$1"; }
mkdb() {
  rm -f "$DB"
  sql "create table meta(key text, value text);
    create table jobs(job_id text, repo text, branch text, queued text, ended text, outcome text, fail_reason text);
    create table merged_lines(job_id text, repo text, lines integer);
    create table reviews(id text, repo text, branch text, kind text, run_by text, cost_usd real, finished text);
    create table usage_daily(session_id text, model text, day text, msgs integer, cost_usd_est real);
    create table sessions(session_id text, role_eff text);
    create table findings(review_id text, path text, ruling text);"
}
# job <id> <branch> <ended> <outcome> [reason]: an empty ended or outcome is null
job() { sql "insert into jobs values('$1','app','$2','2026-01-12T00:00:00.000Z',nullif('$3',''),nullif('$4',''),nullif('${5:-}',''))"; }
# review <id> <branch> <kind> <run_by> <cost> <finished>
review() { sql "insert into reviews values('$1','app','$2','$3','$4',$5,'$6')"; }
finding() { sql "insert into findings values('$1','$2',nullif('$3',''))"; }
# usage <session> <model> <day> <msgs> <cost or null>
usage() { sql "insert into usage_daily values('$1','$2','$3',$4,$5)"; }
# rec <file under PROJ> <time> <text> [extra fields as JSON, which win]: appends a user record
rec() {
  mkdir -p "$(dirname "$PROJ/$1")"
  python3 -I -B -c 'import json, sys
r = {"type": "user", "entrypoint": "cli", "timestamp": sys.argv[2], "message": {"role": "user", "content": sys.argv[3]}}
r.update(json.loads(sys.argv[4]))
print(json.dumps(r))' "$1" "$2" "$3" "${4:-{\}}" >>"$PROJ/$1"
}
# section <title>: that section's lines of the digest
section() { awk -v t="## $1" '$0 == t {on = 1; next} /^## / {on = 0} on && NF' "$D"; }
# shellcheck disable=SC2329  # run by assert
has_line() { grep -qxF -- "$2" "$1"; }
line() { assert "$1" has_line "$D" "$2"; }
lacks() { assert_not_contains "$1" "$(cat "$D" "$U")" "$2"; }
no_output() { assert "$1: no output files" test ! -e "$D" -a ! -e "$U"; }
# fails <name> <code> <reason>: the last run failed so, on one line, and wrote nothing
fails() {
  assert "$1: exit $2" test "$RC" -eq "$2"
  assert_contains "$1: reason" "$ERR" "insights-digest: $3"
  assert "$1: one line" test "$(wc -l <"$TMP/err")" -eq 1
  no_output "$1"
}

B=Branches; C="Review cost by kind and who ran it"; S="Estimated cost by session role and model"
F="Confirmed findings by file"; M="Main sessions"; L="What was left out"
NOW_DATA=2026-01-15T10:00:00Z

echo "-- files, modes and paths (A1)"
mkdb; mkdir -p "$PROJ"
sql "insert into meta values('last_ingest','2026-01-19T12:00:00.000Z')"
job j1 feat/a 2026-01-15T10:00:00.000Z merged
rec p1/s1.jsonl "$NOW_DATA" "please add a button"
umask_was="$(umask)"; umask 022
run
umask "$umask_was"
assert "exit 0" test "$RC" -eq 0
assert "prints both paths" test "$OUT" = "$D"$'\n'"$U"
assert "no stderr" test -z "$ERR"
assert "folder mode 0700" test "$(stat -c %a "$OUTDIR")" = 700
assert "digest mode 0600" test "$(stat -c %a "$D")" = 600
assert "messages mode 0600" test "$(stat -c %a "$U")" = 600
assert "no temp file left" test "$(find "$OUTDIR" -mindepth 1 | wc -l)" -eq 2
line "period" "$SINCE (included) to $UNTIL (excluded), UTC"
line "last ingest" "last ingest: 2026-01-19T12:00:00.000Z"
assert "message written" has_line "$U" "- please add a button"
assert "session heading" has_line "$U" "## $PROJ/p1/s1.jsonl ($NOW_DATA)"
line "session row" "$PROJ/p1/s1.jsonl | $NOW_DATA | $NOW_DATA | 1 | 0.0 | please add a button"
# An existing folder keeps its mode; old files and a link in their place are replaced, not followed.
chmod 755 "$OUTDIR"; chmod 644 "$D"; echo old >"$TMP/target"; rm "$U"; ln -s "$TMP/target" "$U"
dg --db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR"
assert "second run: exit 0" test "$RC" -eq 0
assert "existing folder keeps its mode" test "$(stat -c %a "$OUTDIR")" = 755
assert "old digest gets 0600" test "$(stat -c %a "$D")" = 600
assert "link replaced" test ! -L "$U"
assert "link's target untouched" test "$(cat "$TMP/target")" = old
NESTED="$TMP/new/deeper"
dg --db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$NESTED"
assert "missing parent: exit 0" test "$RC" -eq 0
assert "missing parent: both files" test -f "$NESTED/digest.md" -a -f "$NESTED/user-messages.md"
assert "missing parent: folder mode 0700" test "$(stat -c %a "$NESTED")" = 700
rm -rf "$OUTDIR"; mkdir -p "$OUTDIR/digest.md"
dg --db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR"
assert "unwritable place: exit 2" test "$RC" -eq 2
assert_contains "unwritable place: reason" "$ERR" "insights-digest: cannot write to $OUTDIR:"
assert "unwritable place: no temp file left" test "$(ls -A "$OUTDIR")" = digest.md

echo "-- the period's ends (A2)"
mkdb; rm -rf "$PROJ"
i=0
for t in 2026-01-09T23:59:59.999Z 2026-01-10T00:00:00.000Z 2026-01-19T23:59:59.999Z 2026-01-20T00:00:00.000Z; do
  i=$((i + 1))
  job "j$i" "feat/$i" "$t" merged
  review "r$i" "feat/$i" "kind$i" queue 1 "$t"
  finding "r$i" "file$i" confirmed
  rec p1/s1.jsonl "$t" "message$i"
done
run
for i in 2 3; do
  assert_contains "job $i in" "$(section "$B")" "feat/$i |"
  assert_contains "review $i in" "$(section "$C")" "kind$i |"
  assert_contains "finding $i in" "$(section "$F")" "file$i |"
  assert "message $i in" has_line "$U" "- message$i"
done
for i in 1 4; do
  assert_not_contains "job $i out" "$(section "$B")" "feat/$i |"
  assert_not_contains "review $i out" "$(section "$C")" "kind$i |"
  assert_not_contains "finding $i out" "$(section "$F")" "file$i |"
  lacks "message $i out" "message$i"
done
# A branch's row, its review cost included: reviews at the ends of the period don't add to a branch with a job in it.
review r5 feat/2 kind2 queue 10 2026-01-09T23:59:59.999Z
review r6 feat/3 kind3 queue 10 2026-01-20T00:00:00.000Z
run
line "review cost at exactly since counts" "app | feat/2 | 1 | 0 | merged | - | 1.00"
line "review cost 1 ms before until counts, not at until" "app | feat/3 | 1 | 0 | merged | - | 1.00"
rec p1/s1.jsonl "$(date -u -d '1 minute ago' +%Y-%m-%dT%H:%M:%S.000Z)" "a minute ago"
rm -rf "$OUTDIR"; dg --db "$DB" --projects "$PROJ" --since "$SINCE" --out "$OUTDIR"
assert "no --until: up to now" has_line "$U" "- a minute ago"
assert_contains "no --until: now in the period line" "$(section Period)" "to $(date -u +%Y-%m-%d)T"
rm -rf "$PROJ"; rec p1/old.jsonl 2026-01-15T00:00:00Z "in an old file"
touch -d 2026-01-09T23:59:00Z "$PROJ/p1/old.jsonl"
run
lacks "a file not written since --since is not read" "in an old file"
rec p1/edge.jsonl "$SINCE" "written at since"
touch -d "$SINCE" "$PROJ/p1/edge.jsonl"
run
assert "a file last written at exactly --since is read" has_line "$U" "- written at since"

echo "-- branches (A3)"
mkdb
job a1 feat/a 2026-01-11T00:00:00.000Z failed "tests failed"
job a2 feat/a 2026-01-12T00:00:00.000Z escalated "needs your decision"
job a3 feat/a 2026-01-13T00:00:00.000Z replaced replaced
job a4 feat/a 2026-01-14T00:00:00.000Z merged
job b1 feat/b "" ""
job c1 feat/c 2026-01-14T00:00:00.000Z replaced replaced
job d1 feat/d 2026-01-13T00:00:00.000Z failed $'two\nlines'
job d2 feat/d 2026-01-14T00:00:00.000Z replaced replaced
# inserted later-first: the last outcome and the changed lines go by the jobs' times, not the rows' order
job e2 feat/e 2026-01-14T00:00:00.000Z merged
job e1 feat/e 2026-01-12T00:00:00.000Z failed early
job g1 feat/g 2026-01-14T00:00:00.000Z failed
job h1 feat/h "2026-01-15 00:00:00" merged  # a time without a zone is UTC
for i in 1 2; do job "k$i" feat/k "2026-01-1${i}T00:00:00.000Z" failed "tests failed"; done
job k3 feat/k 2026-01-13T00:00:00.000Z failed other
job n1 feat/n 2026-01-14T00:00:00.000Z merged
job m1 feat/m 2026-01-12T00:00:00.000Z merged
job m2 feat/m 2026-01-13T00:00:00.000Z merged
sql "insert into merged_lines values('m1','app',7); insert into merged_lines values('m2','app',null)"
review r5 feat/n code queue null 2026-01-12T00:00:00.000Z
sql "insert into merged_lines values('a4','app',42); insert into merged_lines values('e2','app',20); insert into merged_lines values('e1','app',10)"
review r1 feat/a code queue 1.25 2026-01-11T00:00:00.000Z
review r2 feat/a tests agent 2.5 2026-01-12T00:00:00.000Z
review r3 feat/a tests agent 9 2026-01-25T00:00:00.000Z
sql "insert into jobs values('f1','lib','feat/a','2026-01-12T00:00:00.000Z','2026-01-14T00:00:00.000Z','merged',null);
  insert into reviews values('r4','lib','feat/a','code','queue',5,'2026-01-12T00:00:00.000Z')"
run
line "same branch name in another repo: its own cost" "lib | feat/a | 1 | 0 | merged | - | 5.00"
line "failed, escalated, replaced and merged" "app | feat/a | 3 | 2: tests failed (1); needs your decision (1) | merged | 42 | 3.75"
line "rows out of time order" "app | feat/e | 2 | 1: early (1) | merged | 20 | 0.00"
line "the same reason twice" "app | feat/k | 3 | 3: tests failed (2); other (1) | failed | - | 0.00"
line "no review has a cost" "app | feat/n | 1 | 0 | merged | - | -"
line "the latest job's lines are null: the earlier number" "app | feat/m | 2 | 0 | merged | 7 | 0.00"
line "failed without a reason" "app | feat/g | 1 | 1: no reason (1) | failed | - | 0.00"
line "job time without a zone" "app | feat/h | 1 | 0 | merged | - | 0.00"
line "only a running job" "app | feat/b | 1 | 0 | unfinished | - | 0.00"
line "only a replaced job" "app | feat/c | 0 | 0 | replaced | - | 0.00"
line "replaced after failed; reason on one line" "app | feat/d | 1 | 1: two lines (1) | failed | - | 0.00"

echo "-- costs (A4)"
mkdb
review r1 feat/a code queue 1.25 2026-01-11T00:00:00.000Z
review r2 feat/a code queue 2 2026-01-12T00:00:00.000Z
review r3 feat/a tests agent 0.5 2026-01-12T00:00:00.000Z
review r4 feat/a judge queue null 2026-01-12T00:00:00.000Z
sql "insert into sessions values('s1','agent'); insert into sessions values('s2','agent'); insert into sessions values('s3','main')"
usage s1 model-a 2026-01-09 100 100
usage s1 model-a 2026-01-10 3 1.5
usage s2 model-a 2026-01-20 4 2
usage s2 model-a 2026-01-21 100 100
usage s2 model-a 2026-01-15 5 null
usage s3 model-new 2026-01-15 7 null
usage s4 model-a 2026-01-15 1 0.25
usage s5 model-b 2026-01-15 null 1
run
line "queue review sum" "code | queue | 2 | 3.25"
line "agent review sum" "tests | agent | 1 | 0.50"
line "review with no cost" "judge | queue | 1 | -"
line "role and model, first to last day" "agent | model-a | 2 | 12 | 3.50 | 5"
line "null cost is not zero" "main | model-new | 1 | 7 | - | 7"
line "usage without a session row" "- | model-a | 1 | 1 | 0.25 | 0"
line "null message count" "- | model-b | 1 | 0 | 1.00 | 0"
line "whole days note" "whole days, 2026-01-10 to 2026-01-20"

echo "-- confirmed findings (A5)"
mkdb
review r1 feat/a code queue 1 2026-01-11T00:00:00.000Z
for ruling in confirmed confirmed rejected downgraded ""; do finding r1 lib/x.py "$ruling"; done
for _ in 1 2 3; do finding r1 lib/y.py confirmed; done
finding r1 "" confirmed
sql "insert into reviews values('r2','lib','feat/a','code','queue',1,'2026-01-11T00:00:00.000Z')"
finding r2 lib/y.py confirmed
run
assert "confirmed only, by repo and file, most first" test "$(section "$F")" = "repo | file | confirmed findings
app | lib/y.py | 3
app | lib/x.py | 2
app | (no file) | 1
lib | lib/y.py | 1"

echo "-- headless sessions and agents (A6)"
mkdb; rm -rf "$PROJ"
rec p1/headless.jsonl "$NOW_DATA" MARK-headless '{"entrypoint": "sdk-cli"}'
rec p1/headless2.jsonl "$NOW_DATA" MARK-headless2 '{"entrypoint": "sdk-py"}'
rec p1/outside.jsonl 2026-01-01T00:00:00Z MARK-outside '{"entrypoint": "sdk-cli"}'
rec p1/mine/subagents/agent-1.jsonl "$NOW_DATA" MARK-subagent '{"isSidechain": false}'
rec p1/mine.jsonl "$NOW_DATA" MARK-mine
rec p1/mine.jsonl.bak "$NOW_DATA" MARK-backup
rec p1/mixed.jsonl "$NOW_DATA" MARK-mixed-sdk '{"entrypoint": "sdk-cli"}'
rec p1/mixed.jsonl "$NOW_DATA" MARK-mixed-cli
rec p1/earlier.jsonl 2026-01-01T00:00:00Z MARK-earlier-sdk '{"entrypoint": "sdk-cli"}'
rec p1/earlier.jsonl "$NOW_DATA" MARK-earlier-cli
run
assert "cli session in messages" has_line "$U" "- MARK-mine"
assert_contains "cli session in digest" "$(section "$M")" MARK-mine
for m in headless subagent outside mixed earlier backup; do lacks "$m left out" "MARK-$m"; done
assert "headless count, this period's only" test "$(section "$L")" = "headless sessions left out: 4"

echo "-- records with an origin (A7)"
rm -rf "$PROJ"
H='"origin": {"kind": "human"}'
rec p1/s.jsonl 2026-01-15T00:00:01Z "typed text" "{$H, \"promptSource\": \"typed\"}"
rec p1/s.jsonl 2026-01-15T00:00:02Z '<pasted_content id="1">log</pasted_content> what is this' "{$H}"
rec p1/s.jsonl 2026-01-15T00:00:03Z x "{$H, \"message\": {\"content\": [{\"type\": \"image\"}, {\"type\": \"text\", \"text\": \"with a picture\"}, {\"type\": \"text\", \"text\": \"and more\"}]}}"
rec p1/s.jsonl 2026-01-15T00:00:04Z "yes do that" "{$H, \"promptSource\": \"suggestion_accepted\"}"
rec p1/s.jsonl 2026-01-15T00:00:05Z "<b>typed tag</b>" "{$H}"
rec p1/s.jsonl "$NOW_DATA" MARK-task '{"origin": {"kind": "task-notification"}}'
rec p1/s.jsonl "$NOW_DATA" MARK-peer '{"origin": {"kind": "peer"}}'
rec p1/s.jsonl "$NOW_DATA" MARK-auto '{"origin": {"kind": "auto-continuation"}}'
rec p1/s.jsonl "$NOW_DATA" MARK-compact "{$H, \"isCompactSummary\": true}"
rec p1/s.jsonl "$NOW_DATA" MARK-meta "{$H, \"isMeta\": true}"
rec p1/s.jsonl "$NOW_DATA" MARK-result "{$H, \"toolUseResult\": {}}"
rec p1/s.jsonl "$NOW_DATA" x "{\"origin\": {\"kind\": \"command\"}, \"message\": {\"content\": \"MARK-command\"}}"
rec p1/s.jsonl "$NOW_DATA" MARK-badorigin '{"origin": "x"}'
# not a user record, though its line has "user" in it
rec p1/s.jsonl "$NOW_DATA" x '{"type": "assistant", "message": {"content": [{"type": "tool_use", "input": {"role": "user"}}, {"type": "text", "text": "MARK-assistant"}]}}'
run
assert "an origin that isn't an object: exit 0" test "$RC" -eq 0
assert "messages kept, in order" test "$(grep '^- ' "$U")" = '- typed text
- <pasted_content id="1">log</pasted_content> what is this
- with a picture and more
- (accepted suggestion) yes do that
- <b>typed tag</b>'
for m in task peer auto compact meta result command badorigin assistant; do lacks "$m absent" "MARK-$m"; done
assert_contains "typed count" "$(section "$M")" "| 5 |"

echo "-- records without an origin (A8)"
rm -rf "$PROJ"
rec p1/s.jsonl 2026-01-15T00:00:01Z "plain text"
rec p1/s.jsonl 2026-01-15T00:00:02Z '<pasted_content id="1">x</pasted_content> pasted message'
rec p1/s.jsonl 2026-01-15T00:00:03Z "<3 it works"
rec p1/s.jsonl "$NOW_DATA" MARK-meta '{"isMeta": true}'
rec p1/s.jsonl "$NOW_DATA" MARK-side '{"isSidechain": true}'
rec p1/s.jsonl "$NOW_DATA" MARK-compact '{"isCompactSummary": true}'
rec p1/s.jsonl "$NOW_DATA" x '{"message": {"content": [{"type": "tool_result", "content": "MARK-result"}, {"type": "text", "text": "MARK-result"}]}}'
rec p1/s.jsonl "$NOW_DATA" "<command-name>MARK-tag</command-name>"
rec p1/s.jsonl "$NOW_DATA" "  <local-command-stdout>MARK-output</local-command-stdout>"
rec p1/s.jsonl "$NOW_DATA" "[Request interrupted by user] MARK-interrupt"
rec p1/s.jsonl "$NOW_DATA" "   "
run
assert "only the typed ones" test "$(grep '^- ' "$U")" = '- plain text
- <pasted_content id="1">x</pasted_content> pasted message
- <3 it works'
for m in meta side compact result tag output interrupt; do lacks "$m absent" "MARK-$m"; done

echo "-- messages typed while Claude was working (A2, A6, A7)"
# qrec <file under PROJ> <time> <prompt> [attachment fields as JSON] [record fields as JSON]: appends the attachment
# record of a queued message; the fields given win
qrec() {
  mkdir -p "$(dirname "$PROJ/$1")"
  python3 -I -B -c 'import json, sys
a = {"type": "queued_command", "prompt": sys.argv[3], "origin": {"kind": "human"}}
a.update(json.loads(sys.argv[4]))
r = {"type": "attachment", "entrypoint": "cli", "userType": "external", "timestamp": sys.argv[2], "attachment": a}
r.update(json.loads(sys.argv[5]))
print(json.dumps(r))' "$1" "$2" "$3" "${4:-{\}}" "${5:-{\}}" >>"$PROJ/$1"
}
rm -rf "$PROJ"
qrec p1/only.jsonl 2026-01-15T00:00:01Z "only queued"
qrec p1/only.jsonl 2026-01-15T00:00:02Z x '{"prompt": [{"type": "image"}, {"type": "text", "text": "queued with a picture"}]}'
run
assert "only the attachment: listed" test "$(grep '^- ' "$U")" = '- only queued
- queued with a picture'
assert_contains "only the attachment: counted" "$(section "$M")" "| 2 | 0.0 | only queued"

rm -rf "$PROJ"
qrec p1/s.jsonl 2026-01-15T00:00:01Z "same id" '{"source_uuid": "u1"}'
rec p1/s.jsonl 2026-01-15T00:00:02Z "same id" '{"uuid": "u1"}'
rec p1/s.jsonl 2026-01-15T00:00:03Z "same time"
qrec p1/s.jsonl 2026-01-15T00:00:03Z "same time" '{"source_uuid": "u2"}'
qrec p1/s.jsonl 2026-01-15T00:00:03Z "same time, other text"
rec p1/s.jsonl 2026-01-15T00:00:04Z "go on" '{"uuid": "u3"}'
qrec p1/s.jsonl 2026-01-15T00:00:05Z "go on" '{"source_uuid": "u4"}'
rec p1/s.jsonl 2026-01-15T00:00:06Z "again"
qrec p1/s.jsonl 2026-01-15T00:00:07Z "again"
run
assert "both forms once, typed twice stays twice" test "$(grep '^- ' "$U")" = '- same id
- same time
- same time, other text
- go on
- go on
- again
- again'

rm -rf "$PROJ"
qrec p1/s.jsonl 2026-01-15T00:00:01Z kept
qrec p1/s.jsonl "$NOW_DATA" MARK-peer '{"origin": {"kind": "peer"}}'
qrec p1/s.jsonl "$NOW_DATA" MARK-task '{"origin": {"kind": "task-notification"}}'
qrec p1/s.jsonl "$NOW_DATA" MARK-noorigin '{"origin": null}'
qrec p1/s.jsonl "$NOW_DATA" MARK-type '{"type": "other_attachment", "commandMode": "queued_command"}'
qrec p1/s.jsonl "$NOW_DATA" MARK-meta '{}' '{"isMeta": true}'
qrec p1/s.jsonl "$NOW_DATA" MARK-side '{}' '{"isSidechain": true}'
qrec p1/headless.jsonl "$NOW_DATA" MARK-headless '{}' '{"entrypoint": "sdk-cli"}'
qrec p1/mine/subagents/agent-1.jsonl "$NOW_DATA" MARK-subagent
run
assert "only the human queued command" test "$(grep '^- ' "$U")" = '- kept'
for m in peer task noorigin type meta side headless subagent; do lacks "queued $m absent" "MARK-$m"; done
assert "queued headless session counted" test "$(section "$L")" = "headless sessions left out: 1"

rm -rf "$PROJ"
i=0
for t in 2026-01-09T23:59:59.999Z 2026-01-10T00:00:00.000Z 2026-01-19T23:59:59.999Z 2026-01-20T00:00:00.000Z; do
  i=$((i + 1))
  qrec p1/s.jsonl "$t" "queued$i"
done
run
assert "queued: since included, until excluded" test "$(grep '^- ' "$U")" = '- queued2
- queued3'

echo "-- one line each, cut (A9)"
rm -rf "$PROJ"
a600="$(printf 'a%.0s' {1..600})"; b160="$(printf 'b%.0s' {1..160})"
rec p1/s1.jsonl 2026-01-15T00:00:01Z "$a600"
rec p1/s1.jsonl 2026-01-15T00:00:02Z "${a600}z"
rec p1/s1.jsonl 2026-01-15T00:00:03Z $'first\n## Branches\r\nlast'
rec p2/s2.jsonl 2026-01-15T00:00:04Z "$b160"
rec p3/s3.jsonl 2026-01-15T00:00:05Z "${b160}z"
run
assert "600 characters whole" has_line "$U" "- $a600"
assert "601 characters cut" has_line "$U" "- $a600…"
assert "line breaks joined" has_line "$U" "- first ## Branches last"
assert "no forged heading" test "$(grep -c '^## Branches' "$D" "$U" | cut -d: -f2 | tr '\n' ' ')" = "1 0 "
line "first message of 160 whole" "$PROJ/p2/s2.jsonl | 2026-01-15T00:00:04Z | 2026-01-15T00:00:04Z | 1 | 0.0 | $b160"
line "first message of 161 cut" "$PROJ/p3/s3.jsonl | 2026-01-15T00:00:05Z | 2026-01-15T00:00:05Z | 1 | 0.0 | $b160…"

echo "-- main sessions: order, last message and size"
rm -rf "$PROJ"
rec p1/a.jsonl 2026-01-15T00:00:05Z "a second"
rec p1/b.jsonl 2026-01-15T00:00:09Z "b later"
rec p1/b.jsonl 2026-01-15T00:00:01Z "b earlier"
printf '%250000s\n' "" >>"$PROJ/p1/b.jsonl"
run
assert "sessions and their messages by time" test "$(grep -E '^(- |## )' "$U")" = "## $PROJ/p1/b.jsonl (2026-01-15T00:00:01Z)
- b earlier
- b later
## $PROJ/p1/a.jsonl (2026-01-15T00:00:05Z)
- a second"
assert "session rows: first, last, count and MB" test "$(section "$M" | tail -n +2)" = "$PROJ/p1/b.jsonl | 2026-01-15T00:00:01Z | 2026-01-15T00:00:09Z | 2 | 0.3 | b earlier
$PROJ/p1/a.jsonl | 2026-01-15T00:00:05Z | 2026-01-15T00:00:05Z | 1 | 0.0 | a second"

echo "-- a lost table or column (A10)"
full() {
  mkdb
  job j1 feat/a 2026-01-15T00:00:00.000Z merged
  review r1 feat/a code queue 1 2026-01-15T00:00:00.000Z
  finding r1 lib/x.py confirmed
  usage s1 model-a 2026-01-15 1 1
}
full; sql "alter table jobs add column extra text"; run
assert "extra column: exit 0" test "$RC" -eq 0
assert "extra column: no warning" test -z "$ERR"
line "extra column: branch row" "app | feat/a | 1 | 0 | merged | - | 1.00"
full; sql "drop table usage_daily"; run
assert "lost table: exit 0" test "$RC" -eq 0
assert "lost table: one line" test "$(section "$S")" = "not available: no such table: usage_daily"
assert "lost table: warning" test "$ERR" = "insights-digest: warning: Estimated cost by session role and model not available: no such table: usage_daily"
line "lost table: branches there" "app | feat/a | 1 | 0 | merged | - | 1.00"
line "lost table: findings there" "app | lib/x.py | 1"
line "lost table: review cost there" "code | queue | 1 | 1.00"
full; sql "alter table findings drop column ruling"; run
assert "lost column: exit 0" test "$RC" -eq 0
assert "lost column: one line" test "$(section "$F")" = "not available: no such column: f.ruling"
assert_contains "lost column: warning" "$ERR" "insights-digest: warning: Confirmed findings by file not available: no such column: f.ruling"
line "lost column: branches there" "app | feat/a | 1 | 0 | merged | - | 1.00"
full; sql "drop table meta"; run
assert "no meta: exit 0" test "$RC" -eq 0
line "no meta: ingest line" "last ingest: not available: no such table: meta"
assert_contains "no meta: warning" "$ERR" "warning: last ingest not available: no such table: meta"
full; run
line "no ingest recorded" "last ingest: never"

echo "-- a db that can't be read (A11)"
keep="$DB"
DB="$TMP/nothing.db"; run; fails "missing db" 1 "no db $DB"
assert "missing db: not created" test ! -e "$DB"
DB="$TMP/text.db"; echo "not a database, just some text that is long enough to be read as a header" >"$DB"
dbs="$(find "$TMP" -name '*.db*' | sort)"; sum="$(sha256sum "$DB")"
run; fails "not SQLite" 1 "cannot read db $DB: file is not a database"
assert "not SQLite: no new db" test "$(find "$TMP" -name '*.db*' | sort)" = "$dbs"
assert "not SQLite: unchanged" test "$(sha256sum "$DB")" = "$sum"
DB="$TMP/other.db"; sql "create table meta(key text, value text); create table unrelated(a)"
run; fails "no section readable" 1 "cannot read db $DB: no such table: jobs; no such table: reviews; no such table: usage_daily; no such table: findings"
rm "$TMP/text.db" "$TMP/other.db"; DB="$keep"
# Errors that aren't a lost table or column fail the run, also when other sections could be read.
full; sql "update findings set path = cast(x'ff' as text)"
run; fails "text that isn't UTF-8" 1 "cannot read db $DB: "
full; sql "update usage_daily set msgs = 'many'"
run; fails "a value of the wrong type" 1 "cannot read db $DB: "

echo "-- a db being written, and never changed (A12)"
full
before="$(sha256sum "$DB")"; run
assert "db unchanged" test "$(sha256sum "$DB")" = "$before"
# A writer that died before a checkpoint: a writable connection would fold its WAL into the db.
python3 -I -B -c 'import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("pragma journal_mode=wal")
c.execute("pragma wal_autocheckpoint=0")
c.execute("insert into findings values(?, ?, ?)", ("r1", "lib/wal.py", "confirmed"))
os._exit(0)' "$DB"
assert "WAL left behind" test -s "$DB-wal"
before="$(sha256sum "$DB")"; run
line "WAL db: its rows are read" "app | lib/wal.py | 1"
assert "WAL db unchanged" test "$(sha256sum "$DB")" = "$before"
full
# Held for longer than sqlite's own 5 s wait.
python3 -I -B -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1], isolation_level=None)
c.execute("begin exclusive")
open(sys.argv[2], "w").close()
time.sleep(6.5)
c.execute("commit")' "$DB" "$TMP/locked" &
holder=$!
for _ in $(seq 100); do [ -e "$TMP/locked" ] && break; sleep 0.05; done
assert "lock held" test -e "$TMP/locked"
run
wait "$holder"
assert "locked db: exit 0" test "$RC" -eq 0
assert "locked db: no warning" test -z "$ERR"
line "locked db: branch row" "app | feat/a | 1 | 0 | merged | - | 1.00"
line "locked db: findings" "app | lib/x.py | 1"
rm "$TMP/locked"

echo "-- damaged transcripts (A13)"
rm -rf "$PROJ"
rec p1/s.jsonl 2026-01-15T00:00:01Z "before the damage"
{ echo 'not json "user"'; echo '["user"]'; echo '{"type": "user", "message": "user", "timestamp": "2026-01-15T00:00:02Z"}'
  echo '{"type": "user", "timestamp": 5}'; } >>"$PROJ/p1/s.jsonl"
python3 -I -B -c 'print("{\"type\": \"user\", \"x\": " + "[" * 100000 + "]" * 100000 + "}")' >>"$PROJ/p1/s.jsonl"  # too deep to parse
rec p1/s.jsonl 2026-01-15T00:00:03Z "after the damage"
echo '{"type": "attachment", "timestamp": "2026-01-15T00:00:03Z", "attachment": "queued_command"}' >>"$PROJ/p1/s.jsonl"
rec p1/s.jsonl 2026-01-15T00:00:03Z x '{"message": {"content": ["a bare string", {"type": "text", "text": "in a mixed list"}]}}'
printf '{"type": "user", "timestamp": "2026-01-15T00:00:04Z", "message": {"content": "half' >>"$PROJ/p1/s.jsonl"
printf '\xc3' >>"$PROJ/p1/s.jsonl"  # cut inside a multibyte character
mkdir "$PROJ/p1/folder.jsonl"
ln -s "$PROJ/gone" "$PROJ/p1/gone.jsonl"  # as when a transcript is deleted after it was listed
echo x >"$PROJ/stray-file"  # not a project folder: not counted
run
assert "exit 0" test "$RC" -eq 0
assert "good messages" test "$(grep '^- ' "$U")" = '- before the damage
- after the damage
- in a mixed list'
assert "skipped count" test "$(section "$L")" = "transcripts that could not be read, skipped: 2"

rm -rf "$PROJ"
rec p1/s.jsonl "$NOW_DATA" x '{"message": {"content": "lone \ud800 half"}}'
run
assert "text UTF-8 can't encode: exit 0" test "$RC" -eq 0
assert "text UTF-8 can't encode: written" has_line "$U" "- lone ? half"

rm -rf "$PROJ"
rec p1/s.jsonl "$NOW_DATA" readable
rec p2/s.jsonl "$NOW_DATA" locked-away
chmod 000 "$PROJ/p2"; run; chmod 700 "$PROJ/p2"
assert "unlistable project folder: exit 0" test "$RC" -eq 0
assert "unlistable project folder: the others read" test "$(grep '^- ' "$U")" = "- readable"
assert "unlistable project folder: counted" test "$(section "$L")" = "transcripts that could not be read, skipped: 1"
rm -rf "$OUTDIR"; chmod 000 "$PROJ"; dg --db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR"; chmod 700 "$PROJ"
fails "unlistable transcripts folder" 1 "cannot read transcripts folder $PROJ: Permission denied"

echo "-- the transcripts folder (A14)"
rm -rf "$PROJ" "$OUTDIR"
rec p1/s.jsonl "$NOW_DATA" from-option
PROJ_KEEP="$PROJ"
PROJ="$HOME/.claude/projects"; rec p1/s.jsonl "$NOW_DATA" from-home
PROJ="$TMP/config/projects"; rec p1/s.jsonl "$NOW_DATA" from-config
PROJ="$PROJ_KEEP"
dflt() { rm -rf "$OUTDIR"; dg --db "$DB" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR" "$@"; }
dflt
assert "default: ~/.claude" test "$(grep '^- ' "$U")" = "- from-home"
CLAUDE_CONFIG_DIR="$TMP/config" dflt
assert "default: CLAUDE_CONFIG_DIR" test "$(grep '^- ' "$U")" = "- from-config"
CLAUDE_CONFIG_DIR="$TMP/config" dflt --projects "$PROJ"
assert "--projects wins" test "$(grep '^- ' "$U")" = "- from-option"
rm -rf "$OUTDIR"; CLAUDE_CONFIG_DIR="$TMP/none" dflt
fails "no folder" 1 "no transcripts folder $TMP/none/projects"

echo "-- bad arguments (A15)"
rm -rf "$OUTDIR"
a=(--db "$DB" --projects "$PROJ" --since "$SINCE" --until "$UNTIL" --out "$OUTDIR")
dg "${a[@]:2}"; fails "no --db" 2 "the following arguments are required: --db"
dg "${a[@]:0:4}" "${a[@]:6}"; fails "no --since" 2 "the following arguments are required: --since"
dg "${a[@]:0:8}"; fails "no --out" 2 "the following arguments are required: --out"
for t in 2026-01-10 2026-01-10T00:00:00+00:00 2026-01-10T00:00:00.000Z 2026-13-10T00:00:00Z; do
  run --since "$t"; fails "since $t" 2 "argument --since: not a UTC time as YYYY-MM-DDTHH:MM:SSZ: $t"
done
run --until soon; fails "bad --until" 2 "argument --until: not a UTC time"
run --until "$SINCE"; fails "since equals until" 2 "--since is not before --until"
run --until 2026-01-09T23:59:59Z; fails "until before since" 2 "--since is not before --until"
run --until 2026-01-10T00:00:01Z; assert "one second is a period" test "$RC" -eq 0
rm -rf "$OUTDIR"; dg --db "$DB" --projects "$PROJ" --since 2999-01-01T00:00:00Z --out "$OUTDIR"
fails "since after now" 2 "--since is not before --until"
dg "${a[@]:0:8}" --out ""; fails "empty --out" 2 "--out is empty"
echo x >"$TMP/afile"; dg "${a[@]:0:8}" --out "$TMP/afile"; fails "--out a file" 2 "--out is not a folder: $TMP/afile"
git init -q "$TMP/repo"
ln -s "$TMP/repo" "$TMP/link"
for o in "$TMP/repo" "$TMP/repo/new/deeper" "$TMP/link/new"; do
  dg "${a[@]:0:8}" --out "$o"; fails "work tree $o" 2 "--out is inside the git work tree $TMP/repo"
done
assert "work tree: nothing new" test "$(ls -A "$TMP/repo")" = .git
# the two names already linking to places outside don't make the folder safe: writing replaces the links
git init -q "$TMP/linked"
for n in digest.md user-messages.md; do echo "kept $n" >"$TMP/target-$n"; ln -s "$TMP/target-$n" "$TMP/linked/$n"; done
dg "${a[@]:0:8}" --out "$TMP/linked"
fails "work tree, both names linked out" 2 "--out is inside the git work tree $TMP/linked"
for n in digest.md user-messages.md; do
  assert "linked $n: still the link" test "$(readlink "$TMP/linked/$n")" = "$TMP/target-$n"
  assert "linked $n: target unchanged" test "$(cat "$TMP/target-$n")" = "kept $n"
done
assert "linked: nothing new" test "$(ls -A "$TMP/linked")" = $'.git\ndigest.md\nuser-messages.md'

echo "-- no data (A16)"
full
rm -rf "$PROJ"; rec p1/s.jsonl "$NOW_DATA" later
run --since 2025-01-01T00:00:00Z --until 2025-01-02T00:00:00Z
assert "exit 0" test "$RC" -eq 0
for s in "$B" "$C" "$S" "$F" "$M" "$L"; do assert "$s: none" test "$(section "$s")" = none; done
assert "messages file empty" test -f "$U" -a ! -s "$U"

finish
