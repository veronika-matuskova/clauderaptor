# shellcheck shell=bash
# Tests for apps/stats/stats.py ingest: synthetic queue state (events, review files, sidecars, results.log) made in
# the temp dir, ingested into a db there.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

ST="$ROOT/apps/stats/stats.py"
export TZ=UTC PR_QUEUE_DIR="$TMP/state"
unset REVIEW_DIR STATS_EVENTS_FILE CLAUDERAPTOR_STATS_DIR
export XDG_STATE_HOME="$TMP/xdg" HOME="$TMP/home"
# Never the committed milestones.json, which gets entries over time: no milestones unless a test gives a file.
export STATS_MILESTONES_FILE="$TMP/no-milestones.json"
unset CLAUDE_CONFIG_DIR
R="$PR_QUEUE_DIR/reviews"; EV="$PR_QUEUE_DIR/events.jsonl"
mkdir -p "$R" "$PR_QUEUE_DIR/repos/app" "$PR_QUEUE_DIR/repos/tool/failed" "$TMP/out"
DB="$TMP/out/stats.db"

# Transcripts from $PROJ (an empty folder unless a test sets it), never the real ~/.claude.
ingest() { python3 -I -B "$ST" ingest --db "${1:-$DB}" --projects "${PROJ:-$TMP/noprojects}" 2>&1; }
# q <sql>: the rows, one per line, columns joined by |
q() {
  python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
for r in c.execute(sys.argv[2]):
    print("|".join("" if v is None else str(v) for v in r))
c.commit()' "${DB2:-$DB}" "$1"
}
# py <code>: runs code with the stats module imported as s
py() { python3 -I -B -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("s", sys.argv[1]); s = importlib.util.module_from_spec(spec)
spec.loader.exec_module(s)
exec(sys.argv[2])' "$ST" "$1"; }
ev() {  # ev <ts> <event> <job_id> <extra json fields>
  printf '{"v":1,"ts":"%s","event":"%s","repo":"app","branch":"feat/a","job_id":"%s","sha":"abc","pid":1%s}\n' \
    "$1" "$2" "$3" "${4:+,$4}"
}

echo "-- severity map"
out="$(py 'print(" ".join(s.sev_norm(x) for x in ["must-fix", "important", "should-fix", "nit", "Nit", "pre_existing", "critical", None]))')"
assert_contains "must-fix, important, critical -> blocker; should-fix -> major; nit -> minor; else other" "$out" \
  "blocker blocker major minor minor other blocker other"

echo "-- code-review styles"
cat > "$R/feat-a-111111111111-medium-notests.md" <<'EOF'
# Review of feat/a at 111111111111 (/code-review medium, cost $0.56, 87 s)

Some prose about 3 findings. A nit: in passing. A quoted `Verdict: ready` is not the last one.

1. **important**, `src/a.js:10`
   - **Summary:** synthetic.
   1. A sub-step that is not a finding.
2. **nit**: src/b.js:20
**3. important — `lib/c.py:30`**
4. **Severity: nit.** `d.sh:4`
5. **pre_existing**, `e.md:5`
6. **nit (breaks a repo rule)**: `f.md:6`
2. **nit**, `src/b.js:20` repeated in a summary
```
7. **important**, `in/fence.js:1`
```

Verdict: **needs changes**
EOF
cat > "$R/feat-b-222222222222-high.md" <<'EOF'
# Review of feat/b at 222222222222 (/code-review high, cost $1.20, 300 s, opus at high effort)
important, scripts/x.sh:15
Summary: synthetic.
nit, tests/y.sh:8
important, but this line has no path
Verdict: ready
EOF
echo "-- test-review and judge styles"
cat > "$R/feat-a-111111111111-tests.md" <<'EOF'
# Test review of feat/a at 111111111111 (cost $0.86, 183 s)

Mutations: 7 tried, 4 caught, 3 survived

1. [must-fix] [empty] tests/t.js:104: synthetic.
2. [should-fix] [mutation] cfg/r.yml:73-75: synthetic.
3. [should-fix] lib/z.js:9: no category.
   - Mutation: a sub line, not the count.

Verdict: needs changes
EOF
cat > "$R/feat-a-111111111111-judge.md" <<'EOF'
# Judgement of feat/a at 111111111111 (cost $0.26, 271 s)
1. [CONFIRMED important] [code review #1] src/a.js:10: synthetic.
2. [DOWNGRADED minor] [test review #2] cfg/r.yml:73: synthetic.
3. [REJECTED] [code review #3] `lib/c.py:30`: synthetic.
4. [CONFIRMED critical] [test review #1] tests/t.js:104: synthetic.
Verdict: needs changes
Judged reviews: x y
EOF
cat > "$R/app-suite-333333333333.md" <<'EOF'
# Test suite audit of app at 333333333333 (cost $2.00, 900 s)
**Mutations:** 10 tried, 9 caught, 1 survived.
1. [must-fix] [duplicate] t/a.js:1: synthetic.
Counts: 1
EOF
# A code review whose sidecar says it left out the tests, though its name doesn't.
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/c at 444444444444 (/code-review low, cost $0.10, 5 s)\nVerdict: ready\n' > "$R/feat-c-444444444444-low.md"
printf '{"v":1,"kind":"code","file":"feat-c-444444444444-low.md","tests_skipped":true}\n' > "$R/feat-c-444444444444-low.json"
# The sidecar is authoritative: its numbers replace the header's.
cat > "$R/feat-a-111111111111-tests.json" <<'EOF'
{"v":1,"kind":"tests","branch":"feat/a","sha":"1111111111112222","level":null,"file":"feat-a-111111111111-tests.md",
 "session_id":"sess-1","cost_usd":0.8712,"duration_ms":183500,"num_turns":12,"verdict":"needs changes","exit":1,
 "usage":{"input_tokens":100,"output_tokens":200,"cache_creation_input_tokens":300,"cache_read_input_tokens":400},
 "finished":"2026-02-01T10:09:30.000Z"}
EOF
touch -d '2026-01-01 09:00:00' "$R"/*.md
# Written after the rounds that ended at 10:00 and 11:00 (the times link a review to the next round of its
# branch); the medium review's round is the one whose results.log line names it, not the one its time gives.
touch -d '2026-01-01 10:30:00' "$R/feat-a-111111111111-judge.md"
touch -d '2026-01-01 11:30:00' "$R/feat-a-111111111111-medium-notests.md"

out="$(ingest)"; rc=$?
assert "ingest exits 0" test "$rc" -eq 0
assert_contains "ingest prints its counts" "$out" "reviews read"

F="SELECT n, sev_raw, sev_norm, ifnull(category,''), ifnull(path,''), ifnull(line,'') FROM findings WHERE review_id"
got="$(q "$F = 'feat-a-111111111111-medium-notests.md' ORDER BY n")"
assert_contains "numbered, bold severity, comma" "$got" "1|important|blocker||src/a.js|10"
assert_contains "colon, path without backticks" "$got" "2|nit|minor||src/b.js|20"
assert_contains "bold number, dash separator" "$got" "3|important|blocker||lib/c.py|30"
assert_contains "Severity: label" "$got" "4|nit|minor||d.sh|4"
assert_contains "other severity kept raw" "$got" "5|pre_existing|other||e.md|5"
assert_contains "a broken rule is category rule" "$got" "6|nit|minor|rule|f.md|6"
assert "a repeated number, sub-steps, prose and fenced lines are no findings" test "$(wc -l <<<"$got")" -eq 6
assert_not_contains "nothing from inside a code fence" "$got" "fence"
got="$(q "$F = 'feat-b-222222222222-high.md' ORDER BY n")"
assert_contains "unnumbered style" "$got" "1|important|blocker||scripts/x.sh|15"
assert_contains "unnumbered style, nit" "$got" "2|nit|minor||tests/y.sh|8"
assert "unnumbered needs a path" test "$(wc -l <<<"$got")" -eq 2
got="$(q "$F = 'feat-a-111111111111-tests.md' ORDER BY n")"
assert_contains "test review: severity and category tags" "$got" "1|must-fix|blocker|empty|tests/t.js|104"
assert_contains "test review: should-fix, a line range" "$got" "2|should-fix|major|mutation|cfg/r.yml|73"
assert_contains "test review: no category" "$got" "3|should-fix|major||lib/z.js|9"
assert "test review: three findings" test "$(wc -l <<<"$got")" -eq 3
got="$(q "SELECT n, ifnull(sev_raw,''), sev_norm, ifnull(category,''), ruling, path, line FROM findings WHERE review_id = 'feat-a-111111111111-judge.md' ORDER BY n")"
assert_contains "judge: confirmed, its severity" "$got" "1|important|blocker||confirmed|src/a.js|10"
assert_contains "judge: downgraded" "$got" "2|minor|other||downgraded|cfg/r.yml|73"
assert_contains "judge: rejected, no severity" "$got" "3||other||rejected|lib/c.py|30"
assert_contains "judge: critical is a blocker" "$got" "4|critical|blocker||confirmed|tests/t.js|104"
assert "A1: the judge's source tags: code review, test review; no category" \
  test "$(q "SELECT group_concat(n || ':' || ifnull(source, '-') || ':' || ifnull(category, '-') || ':' || ruling, ' ') FROM (SELECT * FROM findings WHERE review_id = 'feat-a-111111111111-judge.md' ORDER BY n)")" \
  = "1:code:-:confirmed 2:tests:-:downgraded 3:code:-:rejected 4:tests:-:confirmed"
assert "the reviewers' findings have no source" test "$(q "SELECT COUNT(*) FROM findings f JOIN reviews r ON r.id = f.review_id WHERE r.kind != 'judge' AND f.source IS NOT NULL")" -eq 0
assert "reviewers' findings have no ruling" test "$(q "SELECT COUNT(*) FROM findings f JOIN reviews r ON r.id = f.review_id WHERE r.kind != 'judge' AND f.ruling IS NOT NULL")" -eq 0

C="SELECT kind, ifnull(level,''), verdict, cost_usd, duration_s, ifnull(mut_tried,''), ifnull(mut_caught,''), ifnull(mut_survived,'') FROM reviews WHERE id"
assert_contains "code review: header numbers, level, verdict through markdown" \
  "$(q "$C = 'feat-a-111111111111-medium-notests.md'")" "code|medium|needs changes|0.56|87.0|||"
assert_contains "level from the file name and header" "$(q "$C = 'feat-b-222222222222-high.md'")" "code|high|ready|1.2|300.0"
assert_contains "judge kind" "$(q "$C = 'feat-a-111111111111-judge.md'")" "judge||needs changes|0.26|271.0"
assert_contains "suite audit: mutation line in bold" "$(q "$C = 'app-suite-333333333333.md'")" "suite|||2.0|900.0|10|9|1"
assert_contains "suite audit: repo from its name" "$(q "SELECT repo FROM reviews WHERE id = 'app-suite-333333333333.md'")" "app"
got="$(q "SELECT cost_usd, duration_s, num_turns, session_id, tokens_in, tokens_out, tokens_cache_w, tokens_cache_r, sha, mut_tried, mut_caught, mut_survived, sidecar, finished FROM reviews WHERE id = 'feat-a-111111111111-tests.md'")"
assert_contains "sidecar numbers override the .md's" "$got" "0.8712|183.5|12|sess-1|100|200|300|400|1111111111112222|7|4|3|1|2026-02-01T10:09:30.000Z"
assert_contains "without a sidecar: the .md's mtime as finished" \
  "$(q "SELECT sidecar, finished FROM reviews WHERE id = 'feat-b-222222222222-high.md'")" "0|2026-01-01T09:00:00.000Z"

T="SELECT ifnull(tests_skipped, 'null') FROM reviews WHERE id"
assert "tests skipped: from the -notests name" test "$(q "$T = 'feat-a-111111111111-medium-notests.md'")" = 1
assert "tests not skipped: a code review without -notests" test "$(q "$T = 'feat-b-222222222222-high.md'")" = 0
assert "tests skipped: the sidecar's tests_skipped wins" test "$(q "$T = 'feat-c-444444444444-low.md'")" = 1
assert "tests skipped: null for other kinds" test "$(q "$T = 'feat-a-111111111111-tests.md'")" = null
echo "-- file modes and the default db"
assert "db is 0600" test "$(stat -c %a "$DB")" = 600
python3 -I -B "$ST" ingest >/dev/null 2>&1
SD="$XDG_STATE_HOME/clauderaptor-stats"
assert "default db in \$XDG_STATE_HOME/clauderaptor-stats" test -f "$SD/stats.db"
assert "stats dir created 0700" test "$(stat -c %a "$SD")" = 700
assert "default db 0600" test "$(stat -c %a "$SD/stats.db")" = 600
CLAUDERAPTOR_STATS_DIR="$TMP/custom/stats" python3 -I -B "$ST" ingest >/dev/null 2>&1
assert "CLAUDERAPTOR_STATS_DIR wins" test -f "$TMP/custom/stats/stats.db"
assert "custom stats dir 0700" test "$(stat -c %a "$TMP/custom/stats")" = 700

echo "-- refuses a db inside a git work tree"
git init -q "$TMP/repo"; mkdir -p "$TMP/repo/sub"
out="$(ingest "$TMP/repo/sub/new/stats.db")"; rc=$?
assert "exit 2 inside a repo" test "$rc" -eq 2
assert_contains "says why" "$out" "inside the git work tree $TMP/repo"
assert "no db or folder made there" test ! -e "$TMP/repo/sub/new"
git -C "$TMP/repo" commit -q --allow-empty -m i; git -C "$TMP/repo" worktree add -q "$TMP/wt" 2>/dev/null
out="$(ingest "$TMP/wt/stats.db")"; rc=$?
assert "exit 2 inside a linked worktree (.git file)" test "$rc" -eq 2
ln -s "$TMP/repo/sub" "$TMP/link"
out="$(ingest "$TMP/link/stats.db")"; rc=$?
assert "exit 2 through a symlink into a repo" test "$rc" -eq 2
assert "no db through the link" test ! -e "$TMP/repo/sub/stats.db"

echo "-- events: incremental, partial last line, reread"
evs() { q "SELECT COUNT(*) FROM events_raw"; }
{ ev 2026-02-01T10:00:00.000Z job_queued 100-feat-a '"review":"medium","tests":"on","type":"feat"'
  ev 2026-02-01T10:00:01.000Z job_started 100-feat-a
  ev 2026-02-01T10:10:00.000Z review_finished 100-feat-a '"kind":"tests","level":null,"exit":1,"verdict":"needs changes","review_file":"feat-a-111111111111-tests.md"'
  ev 2026-02-01T10:11:00.000Z job_failed 100-feat-a '"step":"review","reason":"review_tests"'; } > "$EV"
ingest >/dev/null
assert "four events" test "$(evs)" -eq 4
ev 2026-02-01T11:00:00.000Z job_queued 200-feat-a '"review":"medium","tests":"on"' >> "$EV"
printf '{"v":1,"ts":"2026-02-01T11:00:01.000Z","event":"job_started","repo":"app","branch":"feat/a","job_id":"200-feat-a"' >> "$EV"
ingest >/dev/null
assert "an appended line is read" test "$(evs)" -eq 5
assert "a partial last line is not" test "$(q "SELECT COUNT(*) FROM events_raw WHERE event = 'job_started'")" -eq 1
off="$(q "SELECT offset FROM ingest_state WHERE path = '$EV'")"
assert "the offset stops before the partial line" test "$off" -lt "$(stat -c %s "$EV")"
printf ',"sha":"abc","pid":1}\n' >> "$EV"
{ ev 2026-02-01T11:20:00.000Z pr_opened 200-feat-a '"pr":7'
  ev 2026-02-01T11:30:00.000Z merged 200-feat-a '"pr":7,"merge_sha":"def"'; } >> "$EV"
ingest >/dev/null
assert "the completed line is read on the next run" test "$(q "SELECT COUNT(*) FROM events_raw WHERE event = 'job_started'")" -eq 2
assert "and the lines after it" test "$(evs)" -eq 8
echo "not json" >> "$EV"; ingest >/dev/null
assert "a bad line is skipped" test "$(evs)" -eq 8
# A new file (another inode) of the same size: read again from the start.
cp "$EV" "$TMP/ev.tmp"; sed -i 's/"pid":1/"pid":2/' "$TMP/ev.tmp"; mv "$TMP/ev.tmp" "$EV"
ingest >/dev/null
assert "another inode is read again from the start" test "$(evs)" -eq 16
# Shorter than the offset (truncated in place): read again from the start.
ev 2026-02-01T12:00:00.000Z job_queued 300-feat-a > "$EV"
ingest >/dev/null
assert "a shrunk file is read again" test "$(q "SELECT COUNT(*) FROM events_raw WHERE json LIKE '%300-feat-a%'")" -eq 1
assert "and its offset is the new size" test "$(q "SELECT offset FROM ingest_state WHERE path = '$EV'")" -eq "$(stat -c %s "$EV")"
STATS_EVENTS_FILE="$TMP/other-events" ingest >/dev/null
assert "STATS_EVENTS_FILE: a missing file is fine" test "$(evs)" -eq 17
{ ev 2026-03-01T10:00:00.000Z escalated 400-feat-a '"reason":"judge rejected a critical finding"'
  ev 2026-03-01T10:00:01.000Z job_failed 400-feat-a '"step":"judge","reason":"judge"'
  ev 2026-03-01T11:00:00.000Z job_queued 500-feat-a '"review":"medium","tests":"on"'
  ev 2026-03-01T11:30:00.000Z job_ready 500-feat-a '"pr":9'
  ev 2026-03-01T12:00:00.000Z job_queued 600-feat-a
  ev 2026-03-01T12:10:00.000Z job_failed 600-feat-a '"step":"review","reason":"review_code","found":["tests","code"]'
  ev 2026-03-01T13:00:00.000Z job_queued 700-feat-a
  ev 2026-03-01T13:10:00.000Z job_failed 700-feat-a '"step":"start","reason":"not_ready"'
  ev 2026-03-01T14:00:00.000Z job_queued 800-feat-a
  ev 2026-03-01T14:10:00.000Z job_failed 800-feat-a '"step":"e2e","reason":"abandoned"'; } >> "$EV"
ingest >/dev/null

echo "-- jobs from events"
J="SELECT repo, branch, round, ifnull(outcome,''), ifnull(fail_reason,''), ifnull(review_level,''), ifnull(tests,''), source FROM jobs WHERE job_id"
assert_contains "failed round 1" "$(q "$J = '100-feat-a'")" "app|feat/a|1|failed|review_tests|medium|on|events"
assert_contains "merged round 2" "$(q "$J = '200-feat-a'")" "app|feat/a|2|merged||medium|on|events"
assert_contains "the view: rounds to merge" "$(q "SELECT repo, branch, rounds FROM v_rounds_per_branch")" "app|feat/a|2"
assert_contains "job times" "$(q "SELECT queued, started, ended FROM jobs WHERE job_id = '100-feat-a'")" \
  "2026-02-01T10:00:00.000Z|2026-02-01T10:00:01.000Z|2026-02-01T10:11:00.000Z"
assert_contains "a review linked to its job by review_finished" \
  "$(q "SELECT job_id, repo, cached FROM reviews WHERE id = 'feat-a-111111111111-tests.md'")" "100-feat-a|app|0"

# (round 2: the job 300-feat-a, queued after the merge, is round 1)
assert_contains "escalated, then failed: escalated" "$(q "$J = '400-feat-a'")" "app|feat/a|2|escalated|judge|"
assert_contains "job_ready: outcome ready, ended" "$(q "SELECT outcome, ended, ifnull(fail_reason,'') FROM jobs WHERE job_id = '500-feat-a'")" "ready|2026-03-01T11:30:00.000Z|"
assert_contains "job_failed's found list, sorted" "$(q "SELECT fail_reason, found FROM jobs WHERE job_id = '600-feat-a'")" "review_code|code,tests"
assert_contains "not_ready kept as the reason" "$(q "SELECT outcome, fail_reason, ifnull(found,'none') FROM jobs WHERE job_id = '700-feat-a'")" "failed|not_ready|none"
assert_contains "abandoned kept as the reason" "$(q "SELECT outcome, fail_reason FROM jobs WHERE job_id = '800-feat-a'")" "failed|abandoned"
echo "-- results.log backfill before the first event of the repo"
cat > "$PR_QUEUE_DIR/repos/app/results.log" <<EOF
2026-01-01 10:00:00 FAILED feat/a: the review found changes to make (review: $R/feat-a-111111111111-medium-notests.md) (log: x)
2026-01-01 11:00:00 FAILED feat/a: merge conflict with origin/main in: a.txt (log: x)
2026-01-01 12:00:00 MERGED feat/a: #5 as abc1234
2026-01-01 12:30:00 FAILED feat/b: the review found changes to make (review: x); the test review found changes to make (test review: y) (log: x)
2026-01-01 13:00:00 FAILED feat/b: needs your decision: the judge rejected a finding (judge: $R/x-judge.md) (log: x)
2026-01-01 14:00:00 READY feat/b: #6 passed, left open (PR_QUEUE_MERGE=0)
2026-02-01 10:11:00 FAILED feat/a: covered by the events (log: x)
garbage line
EOF
# The old single queue's results.log: its repo comes from the job files.
printf 'worktree=/x/tool-wt\nbranch=feat/t\n' > "$PR_QUEUE_DIR/repos/tool/failed/1-feat-t.job"
# A job of the old queue whose worktree is gone: the repo whose name its folder starts with.
mkdir -p "$PR_QUEUE_DIR/legacy/done"; printf 'worktree=/gone/app-legacy\nbranch=feat/l\n' > "$PR_QUEUE_DIR/legacy/done/2-feat-l.job"
cat > "$PR_QUEUE_DIR/results.log" <<'EOF'
2026-01-01 08:00:00 FAILED feat/t: checks still pending on #3 after 3600s: test (log: x)
2026-01-01 08:30:00 MERGED feat/t: #3 as 1234567
2026-01-01 08:40:00 MERGED feat/l: #4 as 7654321
EOF
ingest >/dev/null
B="SELECT branch, round, outcome, ifnull(fail_reason,''), ended, ifnull(found,'') FROM jobs WHERE source = 'results' AND repo"
got="$(q "$B = 'app' ORDER BY ended")"
assert_contains "backfill: review_code reason" "$got" "feat/a|1|failed|review_code|2026-01-01T10:00:00.000Z|code"
assert_contains "backfill: conflict reason, nothing found" "$got" "feat/a|2|failed|conflict|2026-01-01T11:00:00.000Z|"
assert_contains "backfill: both reviews found changes" "$got" "feat/b|1|failed|review_code|2026-01-01T12:30:00.000Z|code,tests"
assert_contains "backfill: merged in round 3" "$got" "feat/a|3|merged||2026-01-01T12:00:00.000Z"
assert_contains "backfill: needs your decision is escalated" "$got" "feat/b|2|escalated|judge|"
assert_contains "backfill: READY" "$got" "feat/b|3|ready||"
assert "lines from the period with events are left out" test "$(q "SELECT COUNT(*) FROM jobs WHERE source = 'results' AND ended >= '2026-02'")" -eq 0
assert "the lines before it are all in" test "$(q "SELECT COUNT(*) FROM jobs WHERE source = 'results'")" -eq 9
assert_contains "after a merge, the branch's next round is 1 again" "$(q "$J = '100-feat-a'")" "app|feat/a|1|failed"
assert_contains "old results.log: repo from the job files" "$(q "$B = 'tool' ORDER BY ended")" "feat/t|1|failed|checks_timeout|"
assert_contains "old results.log: repo from a gone worktree's folder name" "$(q "SELECT repo FROM jobs WHERE branch = 'feat/l'")" "app"
assert_contains "a review is linked to the next round of its branch after it" \
  "$(q "SELECT j.fail_reason FROM reviews r JOIN jobs j ON j.job_id = r.job_id WHERE r.id = 'feat-a-111111111111-judge.md'")" "conflict"
assert_contains "results.log times are local" "$(TZ=Europe/Prague py 'print(s.local_ts("2026-01-01 10:00:00"))')" "2026-01-01T09:00:00.000Z"
assert_contains "a review named in a FAILED line is linked to that round" \
  "$(q "SELECT r.repo, j.fail_reason FROM reviews r JOIN jobs j ON j.job_id = r.job_id WHERE r.id = 'feat-a-111111111111-medium-notests.md'")" "app|review_code"
out="$(py 'print(" ".join(s.fail_reason(x) for x in ["the test review found changes to make (test review: f)", "the review found changes to make; the test review found changes to make", "the review didn'"'"'t run: x", "git push failed", "checks failed on #1: t", "no checks reported on #5 after 600s", "#4 does not show abc as its head", "the full e2e suite failed", "no local e2e pass recorded for a", "f got commits after the review; queue it again", "worktree /w is gone", "/w is no longer on feat/x", "uncommitted changes in /w", "merging #2 failed", "something new"]))')"
assert_contains "failure texts map to the events' reasons" "$out" \
  "review_tests review_code review_error push checks_failed checks_timeout head e2e no_e2e_pass moved not_ready not_ready not_ready merge other"

echo "-- idempotent"
snap() { q "SELECT (SELECT COUNT(*) FROM events_raw), (SELECT COUNT(*) FROM jobs), (SELECT COUNT(*) FROM reviews), (SELECT COUNT(*) FROM findings), (SELECT group_concat(job_id || round || ifnull(outcome,''), ',') FROM (SELECT * FROM jobs ORDER BY job_id)), (SELECT group_concat(id || ifnull(job_id,'') || ifnull(cost_usd,''), ',') FROM (SELECT * FROM reviews ORDER BY id))"; }
a="$(snap)"; ingest >/dev/null; b="$(snap)"
assert "a second run changes nothing" test "$a" = "$b"
q "DELETE FROM ingest_state WHERE path NOT LIKE '%events%'" >/dev/null; ingest >/dev/null; c="$(snap)"
assert "reading every review file again changes nothing" test "$a" = "$c"
DB2="$TMP/out/fresh.db"; ingest "$DB2" >/dev/null; ingest "$DB2" >/dev/null
d="$(snap)"; unset DB2
assert "a fresh db has the same reviews and findings" test "$(cut -d'|' -f3-4 <<<"$d")" = "$(cut -d'|' -f3-4 <<<"$a")"
# A review file that changes is read again, its findings replaced.
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/b at 222222222222 (/code-review high, cost $1.30, 10 s)\nVerdict: ready\n' > "$R/feat-b-222222222222-high.md"
ingest >/dev/null
assert "a changed review is read again" test "$(q "SELECT cost_usd FROM reviews WHERE id = 'feat-b-222222222222-high.md'")" = 1.3
assert "its old findings are gone" test "$(q "SELECT COUNT(*) FROM findings WHERE review_id = 'feat-b-222222222222-high.md'")" -eq 0

echo "-- views"
assert_contains "findings by severity" "$(q "SELECT kind, sev_norm, findings FROM v_findings_by_severity WHERE kind = 'tests' AND sev_norm = 'major'")" "tests|major|2"
assert "findings by severity: code and test reviews only" test "$(q "SELECT group_concat(DISTINCT kind) FROM v_findings_by_severity")" = "code,tests"
got="$(q "SELECT ruling, findings, share, reviewer_precision FROM v_judge_rulings ORDER BY ruling")"
assert_contains "judge rulings: confirmed" "$got" "confirmed|2|0.5|0.5"
assert_contains "judge rulings: downgraded" "$got" "downgraded|1|0.25|0.5"
assert_contains "judge rulings: rejected" "$got" "rejected|1|0.25|0.5"
assert_contains "cost by kind and level" "$(q "SELECT kind, level, reviews, cost_usd FROM v_cost_by_kind_level WHERE kind = 'code' AND level = 'high'")" "code|high|1|1.3"
assert "schema version recorded once" test "$(q "SELECT COUNT(*) || ':' || MAX(version) FROM schema_version")" = "1:8"

# An agent's own test review (its sidecar says "by": "agent"), in $DB's ingest state like the other files: an
# older db reads it again and fills its run_by.
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Test review of feat/ag at 555555555555 (cost $0.30, 40 s)\nVerdict: ready\n' > "$R/feat-ag-555555555555-tests.md"
printf '{"v":1,"kind":"tests","branch":"feat/ag","file":"feat-ag-555555555555-tests.md","cost_usd":0.3,"by":"agent"}\n' \
  > "$R/feat-ag-555555555555-tests.json"
ingest >/dev/null
assert "an agent's review: run_by agent" test "$(q "SELECT run_by FROM reviews WHERE id = 'feat-ag-555555555555-tests.md'")" = agent

echo "-- a version 1 db is migrated"
DB2="$TMP/out/v1.db"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE schema_version (version INTEGER NOT NULL); INSERT INTO schema_version VALUES (1);
CREATE TABLE reviews (id TEXT PRIMARY KEY, job_id TEXT, repo TEXT, branch TEXT, kind TEXT, level TEXT, sha TEXT,
  verdict TEXT, cost_usd REAL, duration_s REAL, num_turns INTEGER, session_id TEXT, tokens_in INTEGER,
  tokens_out INTEGER, tokens_cache_w INTEGER, tokens_cache_r INTEGER, mut_tried INTEGER, mut_caught INTEGER,
  mut_survived INTEGER, cached INTEGER, finished TEXT, sidecar INTEGER);
CREATE TABLE findings (review_id TEXT NOT NULL, n INTEGER NOT NULL, sev_norm TEXT, sev_raw TEXT, category TEXT,
  path TEXT, line INTEGER, PRIMARY KEY (review_id, n));
CREATE TABLE ingest_state (path TEXT PRIMARY KEY, inode INTEGER, size INTEGER, offset INTEGER, mtime REAL);
CREATE TABLE jobs (job_id TEXT PRIMARY KEY, repo TEXT, branch TEXT, round INTEGER, queued TEXT, started TEXT,
  ended TEXT, outcome TEXT, fail_reason TEXT, review_level TEXT, tests TEXT, source TEXT);
CREATE VIEW v_findings_by_severity AS SELECT 1 AS old;
""")
d = sqlite3.connect(sys.argv[2])
c.executemany("INSERT INTO ingest_state VALUES (?, ?, ?, ?, ?)", d.execute("SELECT * FROM ingest_state"))
c.commit()' "$DB2" "$DB"
ingest "$DB2" >/dev/null
assert "migrated: version 8" test "$(q "SELECT group_concat(version) FROM schema_version")" = 8
assert "migrated: jobs.found added and filled" test "$(q "SELECT COUNT(*) FROM jobs WHERE found = 'code,tests'")" -eq 1
assert "migrated: review files read again, rulings filled" test "$(q "SELECT COUNT(*) FROM findings WHERE ruling = 'confirmed'")" -eq 2
assert "migrated: tests_skipped filled" test "$(q "SELECT tests_skipped FROM reviews WHERE id = 'feat-c-444444444444-low.md'")" = 1
assert "migrated: the views are the new ones" test "$(q "SELECT group_concat(DISTINCT kind) FROM v_findings_by_severity")" = "code,tests"
assert "A6 (24a-2): migrated from 1: MAX(version) is 8" test "$(q "SELECT MAX(version) FROM schema_version")" = 8
assert "A6 (24a-2): the agent's review read again, its run_by filled: agent" \
  test "$(q "SELECT run_by FROM reviews WHERE id = 'feat-ag-555555555555-tests.md'")" = agent
assert "A6 (24a-2): a review without a sidecar: queue" test "$(q "SELECT run_by FROM reviews WHERE id = 'feat-b-222222222222-high.md'")" = queue
unset DB2

echo "-- a version 5 db is migrated: the judge's sources filled"
DB5="$TMP/out/v5.db"; cp "$DB" "$DB5"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("ALTER TABLE findings DROP COLUMN source; DROP TABLE milestones; DELETE FROM schema_version; "
  "INSERT INTO schema_version VALUES (5);")
c.commit()' "$DB5"
assert "the v5 db has no source column" test "$(DB2="$DB5" q "SELECT COUNT(*) FROM pragma_table_info('findings') WHERE name = 'source'")" -eq 0
ingest "$DB5" >/dev/null
assert "A2: migrated from 5: version 8" test "$(DB2="$DB5" q "SELECT group_concat(version) FROM schema_version")" = 8
assert "A2: findings.source exists" test "$(DB2="$DB5" q "SELECT COUNT(*) FROM pragma_table_info('findings') WHERE name = 'source'")" -eq 1
assert "A2: the judge file read again, its sources filled" test "$(DB2="$DB5" q "SELECT group_concat(n || ':' || ifnull(source, '-'), ' ') FROM (SELECT * FROM findings WHERE review_id = 'feat-a-111111111111-judge.md' ORDER BY n)")" = "1:code 2:tests 3:code 4:tests"
assert "A2: and the milestones table made" test "$(DB2="$DB5" q "SELECT COUNT(*) FROM milestones")" -eq 0

echo "-- a version 6 db is migrated: milestones get their note"
DB6="$TMP/out/v6.db"; cp "$DB" "$DB6"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("DROP TABLE milestones; CREATE TABLE milestones (name TEXT NOT NULL, repo TEXT NOT NULL, "
  "sha TEXT NOT NULL, ts TEXT); UPDATE findings SET source = NULL; DELETE FROM schema_version; "
  "INSERT INTO schema_version VALUES (6);")
c.commit()' "$DB6"
assert "the v6 db has no note column" test "$(DB2="$DB6" q "SELECT COUNT(*) FROM pragma_table_info('milestones') WHERE name = 'note'")" -eq 0
echo '[{"name": "six", "repo": "app", "commit": "abcdef1", "note": "six to seven"}]' > "$TMP/m6.json"
out="$(STATS_MILESTONES_FILE="$TMP/m6.json" ingest "$DB6")"; rc=$?
assert "note A5: migrated from 6: exit 0" test "$rc" -eq 0
assert "note A5: migrated from 6: version 8" test "$(DB2="$DB6" q "SELECT group_concat(version) FROM schema_version")" = 8
assert "note A5: milestones.note exists" test "$(DB2="$DB6" q "SELECT COUNT(*) FROM pragma_table_info('milestones') WHERE name = 'note'")" -eq 1
assert "note A5: the milestones file's note is filled" test "$(DB2="$DB6" q "SELECT ifnull(note, '-') FROM milestones WHERE name = 'six'")" = "six to seven"
assert "note A5: the review files read again, the judge's sources filled" test "$(DB2="$DB6" q "SELECT group_concat(n || ':' || ifnull(source, '-'), ' ') FROM (SELECT * FROM findings WHERE review_id = 'feat-a-111111111111-judge.md' ORDER BY n)")" = "1:code 2:tests 3:code 4:tests"

echo "-- a version 7 db is migrated: reviews.run_by added and filled"
# A row whose review files are gone isn't read again: it is the queue's, like every review from before the mark.
DB7="$TMP/out/v7.db"; cp "$DB" "$DB7"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("DROP VIEW v_findings_by_severity; DROP VIEW v_cost_by_kind_level; ALTER TABLE reviews DROP COLUMN run_by; "
  "DELETE FROM schema_version; INSERT INTO schema_version VALUES (7);")
c.execute("INSERT INTO reviews (id, kind, cost_usd) VALUES (?, ?, ?)", ("gone-777777777777-tests.md", "tests", 0.1))
c.commit()' "$DB7"
Q7() { DB2="$DB7" q "$1"; }
assert "the v7 db has no run_by column" test "$(Q7 "SELECT COUNT(*) FROM pragma_table_info('reviews') WHERE name = 'run_by'")" -eq 0
ingest "$DB7" >/dev/null
assert "migrated from 7: version 8" test "$(Q7 "SELECT group_concat(version) FROM schema_version")" = 8
assert "migrated from 7: the agent's review: agent" test "$(Q7 "SELECT run_by FROM reviews WHERE id = 'feat-ag-555555555555-tests.md'")" = agent
assert "migrated from 7: a row whose files are gone: queue" test "$(Q7 "SELECT ifnull(run_by, 'null') FROM reviews WHERE id = 'gone-777777777777-tests.md'")" = queue
assert "migrated from 7: the views count it" test "$(Q7 "SELECT reviews FROM v_cost_by_kind_level WHERE kind = 'tests'")" -eq 2

echo "-- linking reviews to jobs, sidecar-only reviews, a branch in two repos"
S2="$TMP/state2"; R2="$S2/reviews"; DB2="$TMP/out/links.db"
mkdir -p "$R2" "$S2/repos/one/failed" "$S2/repos/two/failed"
ev2() {  # ev2 <ts> <event> <job_id> <branch> <extra json fields>
  printf '{"v":1,"ts":"%s","event":"%s","repo":"one","branch":"%s","job_id":"%s","sha":"abc","pid":1%s}\n' \
    "$1" "$2" "$4" "$3" "${5:+,$5}"
}
# feat/r's test review ran in j100 and failed, ran again in j200 (which wrote the file), and j300 got it cached.
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Test review of feat/r at aaaaaaaaaaaa (cost $0.50, 60 s)\nVerdict: ready\n' > "$R2/feat-r-aaaaaaaaaaaa-tests.md"
printf '{"v":1,"kind":"tests","file":"feat-r-aaaaaaaaaaaa-tests.md","cost_usd":0.5,"finished":"2026-04-01T11:04:59.000Z"}\n' \
  > "$R2/feat-r-aaaaaaaaaaaa-tests.json"
F2='"kind":"tests","review_file":"feat-r-aaaaaaaaaaaa-tests.md"'
# feat/s's review, written at 10:45: j-late started after it (10:50) and ended first, j-cover started before it.
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/s at bbbbbbbbbbbb (/code-review medium, cost $0.20, 30 s)\nVerdict: ready\n' > "$R2/feat-s-bbbbbbbbbbbb-medium.md"
touch -d '2026-04-01 10:45:00' "$R2/feat-s-bbbbbbbbbbbb-medium.md"
{ ev2 2026-04-01T10:00:00.000Z job_started j100 feat/r
  ev2 2026-04-01T10:30:00.000Z review_finished j100 feat/r "$F2"
  ev2 2026-04-01T11:00:00.000Z job_started j200 feat/r
  ev2 2026-04-01T11:05:00.000Z review_finished j200 feat/r "$F2"
  ev2 2026-04-01T12:00:00.000Z review_finished j300 feat/r "$F2"
  ev2 2026-04-01T10:30:00.000Z job_started j-cover feat/s
  ev2 2026-04-01T11:00:00.000Z job_failed j-cover feat/s '"reason":"review_code"'
  ev2 2026-04-01T10:50:00.000Z job_started j-late feat/s
  ev2 2026-04-01T10:55:00.000Z job_failed j-late feat/s '"reason":"review_code"'; } > "$S2/events.jsonl"
# A review with only its sidecar (no .md).
printf '{"v":1,"kind":"code","branch":"feat/q","level":"low","file":"feat-q-cccccccccccc-low.md","cost_usd":0.33}\n' \
  > "$R2/feat-q-cccccccccccc-low.json"
# feat/dup has job files in two repos, so its old results.log line can't name one.
printf 'worktree=/x/one-wt\nbranch=feat/dup\n' > "$S2/repos/one/failed/1-feat-dup.job"
printf 'worktree=/x/two-wt\nbranch=feat/dup\n' > "$S2/repos/two/failed/2-feat-dup.job"
printf 'worktree=/x/one-wt2\nbranch=feat/solo\n' > "$S2/repos/one/failed/3-feat-solo.job"
printf '2026-01-01 10:00:00 FAILED feat/dup: git fetch failed (log: x)\n2026-01-01 10:05:00 FAILED feat/solo: git fetch failed (log: x)\n' \
  > "$S2/results.log"
PR_QUEUE_DIR="$S2" ingest "$DB2" >/dev/null
L="SELECT ifnull(job_id,''), ifnull(cached,'') FROM reviews WHERE id"
assert_contains "a review run again: linked to the run that wrote the file" "$(q "$L = 'feat-r-aaaaaaaaaaaa-tests.md'")" "j200|"
assert_contains "a review_finished > 120 s after it is a cache hit" "$(q "$L = 'feat-r-aaaaaaaaaaaa-tests.md'")" "|1"
assert_contains "by time: the job that covers the review, not one started after it" \
  "$(q "$L = 'feat-s-bbbbbbbbbbbb-medium.md'")" "j-cover|"
assert_contains "a review with only a sidecar is stored" \
  "$(q "SELECT kind, level, branch, cost_usd, sidecar FROM reviews WHERE id = 'feat-q-cccccccccccc-low.md'")" "code|low|feat/q|0.33|1"
assert_contains "a branch in two repos' job files: no repo" "$(q "SELECT ifnull(repo,'none') FROM jobs WHERE branch = 'feat/dup'")" "none"
assert_contains "a branch in one repo's job files: that repo" "$(q "SELECT ifnull(repo,'none') FROM jobs WHERE branch = 'feat/solo'")" "one"
unset DB2

echo "-- an agent's own reviews, apart from the queue's (run_by)"
SA="$TMP/state-agents"; RA="$SA/reviews"; DBA="$TMP/out/agents.db"
mkdir -p "$RA" "$SA/repos/app/done"
QA() { DB2="$DBA" q "$1"; }
# review_file <name> <title line> [finding line]: a review's .md in $RA, ending with its verdict
review_file() { { echo "$2"; [ -z "${3:-}" ] || echo "$3"; echo "Verdict: ready"; } > "$RA/$1"; }
# sidecar_file <name> <branch> <kind> <cost> <finished> [by]: its sidecar, with "by" when given
sidecar_file() {
  printf '{"v":1,"kind":"%s","branch":"%s","file":"%s.md","cost_usd":%s,"finished":"%s"%s}\n' \
    "$3" "$2" "$1" "$4" "$5" "${6:+,\"by\":\"$6\"}" > "$RA/$1.json"
}
# feat/ag: an agent's test review, then the queue reuses it 60 s later (job j-ag); feat/qu: a queue test review with
# its own run's event 60 s after it (job j-qu); they differ in cost and findings.
review_file feat-ag-a00000000001-tests.md '# Test review of feat/ag at a00000000001 (60 s)' '1. [nit] [mutation] t/a.sh:1: synthetic.'
sidecar_file feat-ag-a00000000001-tests feat/ag tests 0.25 2026-06-01T10:00:00.000Z agent
review_file feat-qu-a00000000002-tests.md '# Test review of feat/qu at a00000000002 (60 s)' \
  $'1. [should-fix] [mutation] t/b.sh:1: synthetic.\n2. [should-fix] [empty] t/b.sh:9: synthetic.'
sidecar_file feat-qu-a00000000002-tests feat/qu tests 0.75 2026-06-01T10:00:00.000Z queue
# feat/a2: an agent's test review that the queue reuses twice, 60 s and an hour after it (jobs j-a2 and j-a2b).
review_file feat-a2-a00000000008-tests.md '# Test review of feat/a2 at a00000000008 (60 s)'
sidecar_file feat-a2-a00000000008-tests feat/a2 tests 0.2 2026-06-01T10:00:00.000Z agent
# Code reviews whose sidecar has no "by", that have no sidecar, or whose "by" is another value.
review_file feat-nb-a00000000003-low.md '# Review of feat/nb at a00000000003 (/code-review low, 5 s)'
sidecar_file feat-nb-a00000000003-low feat/nb code 0.1 2026-06-01T10:00:00.000Z
review_file feat-ns-a00000000004-low.md '# Review of feat/ns at a00000000004 (/code-review low, 5 s)'
review_file feat-xx-a00000000005-low.md '# Review of feat/xx at a00000000005 (/code-review low, 5 s)'
sidecar_file feat-xx-a00000000005-low feat/xx code 0.1 2026-06-01T10:00:00.000Z x
# feat/mg: an agent's test review at 09:00, with no event and before its branch's job (09:30), then the queue's
# code review in that job; the job merges at 10:00. Its job file names the branch's repo.
review_file feat-mg-a00000000006-tests.md '# Test review of feat/mg at a00000000006 (60 s)'
sidecar_file feat-mg-a00000000006-tests feat/mg tests 0.4 2026-06-01T09:00:00.000Z agent
review_file feat-mg-a00000000007-medium.md '# Review of feat/mg at a00000000007 (/code-review medium, 60 s)'
sidecar_file feat-mg-a00000000007-medium feat/mg code 0.6 2026-06-01T09:40:00.000Z queue
printf 'worktree=/x/app-mg\nbranch=feat/mg\n' > "$SA/repos/app/done/1-feat-mg.job"
{ ev2 2026-06-01T10:01:00.000Z review_finished j-ag feat/ag '"kind":"tests","review_file":"feat-ag-a00000000001-tests.md"'
  ev2 2026-06-01T10:01:00.000Z review_finished j-qu feat/qu '"kind":"tests","review_file":"feat-qu-a00000000002-tests.md"'
  ev2 2026-06-01T10:01:00.000Z review_finished j-a2 feat/a2 '"kind":"tests","review_file":"feat-a2-a00000000008-tests.md"'
  ev2 2026-06-01T11:00:00.000Z review_finished j-a2b feat/a2 '"kind":"tests","review_file":"feat-a2-a00000000008-tests.md"'
  ev2 2026-06-01T09:30:00.000Z job_started j-mg feat/mg
  ev2 2026-06-01T09:40:30.000Z review_finished j-mg feat/mg '"kind":"code","review_file":"feat-mg-a00000000007-medium.md"'
  ev2 2026-06-01T10:00:00.000Z merged j-mg feat/mg '"pr":3'; } | sed 's/"repo":"one"/"repo":"app"/' > "$SA/events.jsonl"
PR_QUEUE_DIR="$SA" ingest "$DBA" >/dev/null
RB="SELECT ifnull(run_by, 'null') FROM reviews WHERE id"
assert "A5 (24a-2): a sidecar's \"by\": \"agent\": run_by agent" test "$(QA "$RB = 'feat-ag-a00000000001-tests.md'")" = agent
assert "A5 (24a-2): \"by\": \"queue\": queue" test "$(QA "$RB = 'feat-qu-a00000000002-tests.md'")" = queue
assert "A5 (24a-2): a sidecar without by: queue" test "$(QA "$RB = 'feat-nb-a00000000003-low.md'")" = queue
assert "A5 (24a-2): an .md with no sidecar: queue" test "$(QA "SELECT sidecar || ':' || run_by FROM reviews WHERE id = 'feat-ns-a00000000004-low.md'")" = 0:queue
assert "A5 (24a-2): another by (x): queue" test "$(QA "$RB = 'feat-xx-a00000000005-low.md'")" = queue
L="SELECT ifnull(job_id, 'none') || '|' || ifnull(cached, 'null') FROM reviews WHERE id"
assert "A7 (24a-2): an agent's review with an event 60 s after it: reused once, linked to that job" \
  test "$(QA "$L = 'feat-ag-a00000000001-tests.md'")" = "j-ag|1"
assert "A7 (24a-2): a queue review with the same 60-s event: its own run, not cached" \
  test "$(QA "$L = 'feat-qu-a00000000002-tests.md'")" = "j-qu|0"
assert "A7 (24a-2): an agent's review with two events: reused twice, linked to the nearest job" \
  test "$(QA "$L = 'feat-a2-a00000000008-tests.md'")" = "j-a2|2"
assert "A8 (24a-2): cost by kind and level: tests, only the queue's review and its cost" \
  test "$(QA "SELECT reviews || '|' || cost_usd FROM v_cost_by_kind_level WHERE kind = 'tests'")" = "1|0.75"
assert "A8 (24a-2): findings by severity: only the queue review's findings" \
  test "$(QA "SELECT group_concat(sev_norm || ':' || findings) FROM v_findings_by_severity WHERE kind = 'tests'")" = "major:2"
assert "A9 (24a-2): the agent's review before the job: no job, its branch's repo" \
  test "$(QA "$L = 'feat-mg-a00000000006-tests.md'")|$(QA "SELECT repo FROM reviews WHERE id = 'feat-mg-a00000000006-tests.md'")" = "none|null|app"
assert "A9 (24a-2): its branch's review cost counts it with the queue's (0.4 + 0.6)" \
  test "$(QA "SELECT review_cost_usd FROM v_cost_per_merged_branch WHERE branch = 'feat/mg'")" = 1.0

echo "-- a job replaced in the queue is no round"
S3="$TMP/state3"; mkdir -p "$S3/reviews"; DB2="$TMP/out/replaced.db"
{ ev2 2026-05-01T10:00:00.000Z job_queued r1 feat/rp
  ev2 2026-05-01T10:10:00.000Z job_failed r1 feat/rp '"step":"review","reason":"review_code"'
  ev2 2026-05-01T11:00:00.000Z job_queued r2 feat/rp
  ev2 2026-05-01T11:05:00.000Z job_failed r2 feat/rp '"step":"queue","reason":"replaced"'
  ev2 2026-05-01T11:06:00.000Z job_queued r3 feat/rp
  ev2 2026-05-01T11:30:00.000Z merged r3 feat/rp '"pr":1'
  ev2 2026-05-01T12:00:00.000Z escalated e1 feat/esc '"reason":"judge rejected a critical finding"'
  ev2 2026-05-01T12:00:01.000Z job_failed e1 feat/esc '"step":"judge","reason":"judge"'; } > "$S3/events.jsonl"
PR_QUEUE_DIR="$S3" ingest "$DB2" >/dev/null
P="SELECT ifnull(round,'none'), outcome FROM jobs WHERE job_id"
assert_contains "the real rounds are 1 and 2: first" "$(q "$P = 'r1'")" "1|failed"
assert_contains "the replaced job keeps its row, with no round" "$(q "$P = 'r2'")" "none|replaced"
assert_contains "the real rounds are 1 and 2: merged" "$(q "$P = 'r3'")" "2|merged"
assert_contains "rounds to merge leave it out" "$(q "SELECT rounds FROM v_rounds_per_branch")" "2"
F3="$(q "SELECT group_concat(fail_reason || ':' || failures) FROM (SELECT * FROM v_failures_by_reason ORDER BY fail_reason)")"
assert "failure counts leave it out, and count an escalated job" test "$F3" = "judge:1,review_code:1"
unset DB2

echo "-- transcripts: synthetic sessions of each role"
S4="$TMP/state4"; R4="$S4/reviews"; PROJ="$TMP/projects"; DB2="$TMP/out/tokens.db"
mkdir -p "$R4" "$S4/repos/app" "$PROJ/-home-u-code-app" "$PROJ/-home-u-code-other-repos-wrong/s-agent/subagents"
CANARY="CANARY-SECRET-7f3a91"
WT=/home/u/code/app/repos/app-feat-x
# line <ts> [<msg_id> <model> <in> <out> <cache_w> <cache_w_1h> <cache_r>]: a transcript line of session $SID
# with $EP, $CWD and $BR; with a message id, an assistant message with that usage and secret content.
line() {
  if [ $# -eq 1 ]; then
    printf '{"type":"user","sessionId":"%s","timestamp":"%s","entrypoint":"%s","cwd":"%s","gitBranch":"%s","message":{"role":"user","content":"%s prompt"}}\n' \
      "$SID" "$1" "$EP" "$CWD" "$BR" "$CANARY"
  else
    printf '{"type":"assistant","sessionId":"%s","timestamp":"%s","entrypoint":"%s","cwd":"%s","gitBranch":"%s","isSidechain":false,"message":{"id":"%s","model":"%s","role":"assistant","content":[{"type":"text","text":"%s answer"}],"usage":{"input_tokens":%s,"output_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":%s},"service_tier":"standard"}}}\n' \
      "$SID" "$1" "$EP" "$CWD" "$BR" "$2" "$3" "$CANARY" "$4" "$5" "$6" "$8" "$7"
  fi
}
O=claude-opus-5-5
# The agent, in a worktree, though its transcripts' folder name points elsewhere: linked by cwd, not that name.
SID=s-agent EP=sdk-cli CWD="$WT/src" BR=feat/x
{ line 2026-11-10T10:00:00.000Z
  # one message streamed in three chunks that repeat its usage: counted once
  line 2026-11-10T10:00:01.000Z m1 $O 1000000 100000 200000 100000 1000000
  line 2026-11-10T10:00:02.000Z m1 $O 1000000 100000 200000 100000 1000000
  line 2026-11-10T10:00:03.000Z m1 $O 1000000 100000 200000 100000 1000000
  printf '{"type":"session-owner","sessionId":"s-agent","accountUuid":"CANARY-ACCT-1111","organizationUuid":"CANARY-ORG-2222"}\n'
  line 2026-11-10T10:30:00.000Z; } > "$PROJ/-home-u-code-other-repos-wrong/s-agent.jsonl"
SID=s-agent EP=sdk-cli CWD="$WT" BR=feat/x
{ line 2026-11-10T10:05:00.000Z m2 claude-haiku-5-5 1000000 0 0 0 0; } \
  > "$PROJ/-home-u-code-other-repos-wrong/s-agent/subagents/agent-a1.jsonl"
SID=s-review EP=sdk-cli CWD="$WT" BR=feat/x
line 2026-11-10T11:00:00.000Z r1 $O 10 20 30 0 40 > "$PROJ/-home-u-code-app/s-review.jsonl"
SID=s-judge; line 2026-11-10T11:10:00.000Z j1 $O 1 2 3 0 4 > "$PROJ/-home-u-code-app/s-judge.jsonl"
SID=s-suite; line 2026-11-10T11:20:00.000Z u1 $O 1 1 1 0 1 > "$PROJ/-home-u-code-app/s-suite.jsonl"
# The planner (review.sh --plan) runs in the main checkout, like main, and has a subagent.
SID=s-plan EP=sdk-cli CWD=/home/u/code/app BR=main line 2026-11-10T11:30:00.000Z p1 $O 2 2 2 0 2 > "$PROJ/-home-u-code-app/s-plan.jsonl"
mkdir -p "$PROJ/-home-u-code-app/s-plan/subagents"
SID=s-plan EP=sdk-cli CWD=/home/u/code/app BR=main line 2026-11-10T11:30:10.000Z p2 $O 3 0 0 0 0 > "$PROJ/-home-u-code-app/s-plan/subagents/agent-p1.jsonl"
# A review from before the sidecars: the sdk-cli session in a worktree that ended as it was written.
SID=s-oldrev; { line 2026-11-10T12:00:00.000Z o1 $O 5 5 5 0 5; line 2026-11-10T12:04:00.000Z; } > "$PROJ/-home-u-code-app/s-oldrev.jsonl"
# An agent session that was still running when a review of its branch, with no session of its own, was
# written: it stays an agent.
SID=s-long CWD=/home/u/code/app/repos/app-feat-w BR=feat/w
{ line 2026-11-10T10:00:00.000Z; line 2026-11-10T14:00:00.000Z; } > "$PROJ/-home-u-code-app/s-long.jsonl"
# Ended 2 minutes after a review of its branch was written: no review either.
SID=s-late CWD=/home/u/code/app/repos/app-feat-v BR=feat/v
{ line 2026-11-10T11:00:00.000Z; line 2026-11-10T12:02:00.000Z; } > "$PROJ/-home-u-code-app/s-late.jsonl"
# A review of its branch written 301 s after it ended: past the 5 minutes, no review.
SID=s-gap CWD=/home/u/code/app/repos/app-feat-t BR=feat/t
{ line 2026-11-10T11:00:00.000Z; line 2026-11-10T12:00:00.000Z; } > "$PROJ/-home-u-code-app/s-gap.jsonl"
# Two reviews of its branch written after it ended: the nearer one.
SID=s-near CWD=/home/u/code/app/repos/app-feat-u BR=feat/u
{ line 2026-11-10T11:00:00.000Z; line 2026-11-10T12:00:00.000Z; } > "$PROJ/-home-u-code-app/s-near.jsonl"
SID=s-main EP=cli CWD=/home/u/code/app BR=main
line 2026-11-10T09:00:00.000Z x1 claude-mystery-9 100 100 0 0 0 > "$PROJ/-home-u-code-app/s-main.jsonl"
SID=s-main2 EP=cli CWD=/home/u/code/app/repos/app BR=main
line 2026-11-10T09:00:00.000Z x2 $O 0 0 0 0 0 > "$PROJ/-home-u-code-app/s-main2.jsonl"
SID=s-cliwt EP=cli CWD="$WT" BR=feat/x; line 2026-11-10T09:00:00.000Z > "$PROJ/-home-u-code-app/s-cliwt.jsonl"
SID=s-tmp EP=sdk-cli CWD=/tmp/x/eval BR=main; line 2026-11-10T09:00:00.000Z > "$PROJ/-home-u-code-app/s-tmp.jsonl"
# A worktree outside repos/, named <repo>-*.
SID=s-side EP=sdk-cli CWD=/home/u/code/app-side BR=feat/z; line 2026-11-10T09:00:00.000Z > "$PROJ/-home-u-code-app/s-side.jsonl"
# A session that moves on: its first cwd and branch count.
SID=s-move EP=sdk-cli CWD="$WT" BR=feat/x
{ line 2026-11-10T09:00:00.000Z; CWD=/tmp/z BR=main EP=cli line 2026-11-10T09:10:00.000Z; } > "$PROJ/-home-u-code-app/s-move.jsonl"
# Subagents: a review's; one of the main session that cd's into a worktree (most of its lines there, in two
# folders, each with fewer lines than another worktree's); one that stays in the main checkout; one whose parent has no transcript.
mkdir -p "$PROJ/-home-u-code-app/s-review/subagents" "$PROJ/-home-u-code-app/s-main/subagents" "$PROJ/-home-u-code-app/s-ghost/subagents"
SID=s-review EP=sdk-cli CWD="$WT" BR=feat/x
line 2026-11-10T11:00:10.000Z r2 $O 100 0 0 0 0 > "$PROJ/-home-u-code-app/s-review/subagents/agent-r2.jsonl"
SID=s-main EP=cli CWD=/home/u/code/app BR=main
SM1="$PROJ/-home-u-code-app/s-main/subagents/agent-m1.jsonl"
{ line 2026-11-10T10:10:00.000Z
  CWD=/home/u/code/app/repos/app-feat-q BR=feat/q line 2026-11-10T10:11:00.000Z
  CWD=/home/u/code/app/repos/app-feat-q BR=feat/q line 2026-11-10T10:11:30.000Z
  CWD="$WT" BR=feat/x line 2026-11-10T10:12:00.000Z m3 $O 1000000 0 0 0 0
  CWD="$WT/src" BR=feat/x line 2026-11-10T10:14:00.000Z
  CWD="$WT" BR=feat/x line 2026-11-10T10:15:00.000Z; } > "$SM1"
line 2026-11-10T10:20:00.000Z m4 $O 0 0 0 0 10 > "$PROJ/-home-u-code-app/s-main/subagents/agent-m2.jsonl"
line 2026-11-10T10:20:00.000Z > "$PROJ/-home-u-code-app/s-ghost/subagents/agent-g.jsonl"
# Only a line still being written: no session yet.
SID=s-partial; line 2026-11-10T09:00:00.000Z | head -c 40 > "$PROJ/-home-u-code-app/s-partial.jsonl"
printf '{"v":1,"kind":"tests","branch":"feat/x","file":"feat-x-abcabcabcabc-tests.md","session_id":"s-review","cost_usd":0.5,"finished":"2026-11-10T11:00:30.000Z"}\n' \
  > "$R4/feat-x-abcabcabcabc-tests.json"
printf '{"v":1,"kind":"judge","branch":"feat/x","file":"feat-x-abcabcabcabc-judge.md","session_id":"s-judge","cost_usd":0.25,"finished":"2026-11-10T11:10:30.000Z"}\n' \
  > "$R4/feat-x-abcabcabcabc-judge.json"
printf '{"v":1,"kind":"suite","file":"app-suite-abcabcabcabc.md","session_id":"s-suite","cost_usd":2,"finished":"2026-11-10T11:20:30.000Z"}\n' \
  > "$R4/app-suite-abcabcabcabc.json"
mkdir -p "$S4/briefs"
printf '{"v":1,"kind":"plan","branch":"main","file":"app-abcabcabcabc-20261110-113000-AbCd.md","session_id":"s-plan","cost_usd":0.4,"finished":"2026-11-10T11:31:00.000Z"}\n' \
  > "$S4/briefs/app-abcabcabcabc-20261110-113000-AbCd.json"
printf '# Brief\n' > "$S4/briefs/app-abcabcabcabc-20261110-113000-AbCd.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/x at abcabcabcabc (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-x-abcabcabcabc-medium.md"
touch -d '2026-11-10 12:04:30' "$R4/feat-x-abcabcabcabc-medium.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/w at dddddddddddd (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-w-dddddddddddd-medium.md"
touch -d '2026-11-10 12:00:00' "$R4/feat-w-dddddddddddd-medium.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/v at ffffffffffff (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-v-ffffffffffff-medium.md"
touch -d '2026-11-10 12:00:00' "$R4/feat-v-ffffffffffff-medium.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/t at 777777777777 (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-t-777777777777-medium.md"
touch -d '2026-11-10 12:05:01' "$R4/feat-t-777777777777-medium.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/u at eeeeeeeeeeee (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-u-eeeeeeeeeeee-medium.md"
touch -d '2026-11-10 12:04:00' "$R4/feat-u-eeeeeeeeeeee-medium.md"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Test review of feat/u at eeeeeeeeeeee (cost $1.00, 60 s)\nVerdict: ready\n' > "$R4/feat-u-eeeeeeeeeeee-tests.md"
touch -d '2026-11-10 12:01:00' "$R4/feat-u-eeeeeeeeeeee-tests.md"
ev2 2026-11-10T13:00:00.000Z merged mx feat/x '"pr":1' | sed 's/"repo":"one"/"repo":"app"/' > "$S4/events.jsonl"
out="$(PR_QUEUE_DIR="$S4" ingest "$DB2")"; rc=$?
assert "ingest with transcripts exits 0" test "$rc" -eq 0
assert_contains "the summary counts the transcripts" "$out" "23 transcripts read, 13 new messages"
assert_contains "the summary names the model with no price" "$out" "no price for claude-mystery-9"
assert_not_contains "a model with no tokens is not unpriced" "$out" "$O:"

echo "-- transcripts: nothing but the allowlist is stored"
dump="$(python3 -I -B -c 'import sqlite3, sys
print("\n".join(sqlite3.connect(sys.argv[1]).iterdump()))' "$DB2")"
assert_not_contains "no message content" "$dump" "$CANARY"
assert_not_contains "no account or organization id" "$dump" "CANARY-ACCT"
assert_not_contains "no organization id" "$dump" "CANARY-ORG"
assert_not_contains "no cwd path" "$dump" "/home/u/code"
assert_not_contains "no transcript folder name (it is the cwd)" "$dump" "-home-u-code"
assert_contains "the cwd as a hash" "$(q "SELECT cwd_hash FROM sessions WHERE session_id = 's-main'")" \
  "$(printf %s /home/u/code/app | sha256sum | cut -c1-16)"

echo "-- transcripts: roles, repo and branch"
SQ="SELECT role, ifnull(repo,''), ifnull(worktree,''), ifnull(branch,''), ifnull(parent_session,''), msgs FROM sessions WHERE session_id"
assert_contains "sdk-cli in a worktree: agent, linked by cwd and gitBranch" "$(q "$SQ = 's-agent'")" "agent|app|app-feat-x|feat/x||1"
assert_contains "a subagent's file: subagent, linked to its parent" "$(q "$SQ = 's-agent:agent-a1'")" "subagent|app|app-feat-x|feat/x|s-agent|1"
assert_contains "a test review's sidecar session: test review" "$(q "$SQ = 's-review'")" "test review|app"
assert_contains "a judge's sidecar session: judge" "$(q "$SQ = 's-judge'")" "judge|app"
assert_contains "a suite audit's sidecar session: suite" "$(q "$SQ = 's-suite'")" "suite|app"
assert_contains "a brief's sidecar session: planner, not main" "$(q "$SQ = 's-plan'")" "planner|app"
assert "a brief is not a review" test "$(q "SELECT COUNT(*) FROM reviews WHERE kind = 'plan' OR session_id = 's-plan'")" -eq 0
assert_contains "no sidecar, ended as a code review of its branch was written: code review" \
  "$(q "SELECT role, review_id FROM sessions WHERE session_id = 's-oldrev'")" "code review|feat-x-abcabcabcabc-medium.md"
assert_contains "a session still running when a review of its branch was written stays an agent" \
  "$(q "SELECT role, ifnull(review_id,'none') FROM sessions WHERE session_id = 's-long'")" "agent|none"
assert_contains "a session that ended after a review of its branch was written stays an agent" \
  "$(q "SELECT role, ifnull(review_id,'none') FROM sessions WHERE session_id = 's-late'")" "agent|none"
assert_contains "a review written 301 s after a session ended is not its" \
  "$(q "SELECT role, ifnull(review_id,'none') FROM sessions WHERE session_id = 's-gap'")" "agent|none"
assert_contains "of two reviews written after a session ended, the nearer one is its" \
  "$(q "SELECT role, review_id FROM sessions WHERE session_id = 's-near'")" "test review|feat-u-eeeeeeeeeeee-tests.md"
assert_contains "cli in the main checkout: main" "$(q "$SQ = 's-main'")" "main|app|app|main"
assert_contains "cli in a main checkout under repos/: main" "$(q "$SQ = 's-main2'")" "main|app|app|main"
assert_contains "cli in a worktree: other" "$(q "$SQ = 's-cliwt'")" "other|app"
assert_contains "sdk-cli in a temp dir: other" "$(q "$SQ = 's-tmp'")" "other|||main"
assert_contains "sdk-cli in a <repo>-* folder outside repos/: agent" "$(q "$SQ = 's-side'")" "agent|app|app-side|feat/z"
assert_contains "the first cwd, branch and entrypoint count" "$(q "$SQ = 's-move'")" "agent|app|app-feat-x|feat/x"
RE="SELECT role, role_eff, ifnull(repo,''), ifnull(worktree,''), ifnull(branch,''), link FROM sessions WHERE session_id"
assert_contains "a test review's subagent rolls up into test review" "$(q "$RE = 's-review:agent-r2'")" "subagent|test review|app|app-feat-x|feat/x|worktree"
assert_contains "a main session's subagent in a worktree: its most frequent worktree and branch, rolled up into agent" \
  "$(q "$RE = 's-main:agent-m1'")" "subagent|agent|app|app-feat-x|feat/x|worktree"
assert_contains "a main session's subagent in the main checkout stays main" "$(q "$RE = 's-main:agent-m2'")" "subagent|main|app|app|main|cwd"
assert_contains "a subagent whose parent has no transcript stays subagent" "$(q "$RE = 's-ghost:agent-g'")" "subagent|subagent|app|app|main|cwd"
assert_contains "a planner's subagent rolls up into planner" "$(q "$RE = 's-plan:agent-p1'")" "subagent|planner|app|app|main|cwd"
# BRIEF_DIR moves the briefs: the planner is found there, not in $PR_QUEUE_DIR/briefs.
BD="$TMP/briefs-elsewhere"; mkdir -p "$BD" "$TMP/state-nobriefs"
cp "$S4/briefs/app-abcabcabcabc-20261110-113000-AbCd.json" "$BD/"
PR_QUEUE_DIR="$TMP/state-nobriefs" BRIEF_DIR="$BD" ingest "$TMP/out/briefdir.db" >/dev/null
assert_contains "BRIEF_DIR: a brief sidecar there makes its session a planner" \
  "$(DB2="$TMP/out/briefdir.db" q "$SQ = 's-plan'")" "planner|"
PR_QUEUE_DIR="$TMP/state-nobriefs" ingest "$TMP/out/nobriefs.db" >/dev/null
assert_contains "without a brief sidecar the same session is no planner" \
  "$(DB2="$TMP/out/nobriefs.db" q "$SQ = 's-plan'")" "other|"
assert_contains "an agent's subagent rolls up into agent" "$(q "$RE = 's-agent:agent-a1'")" "subagent|agent|app|app-feat-x|feat/x"
assert_contains "the lines per place of a subagent" "$(q "SELECT group_concat(worktree || ':' || branch || ':' || lines, ',') FROM (SELECT * FROM session_places WHERE session_id = 's-main:agent-m1' ORDER BY worktree, lines)")" \
  "app:main:1,app-feat-q:feat/q:2,app-feat-x:feat/x:1,app-feat-x:feat/x:2"
assert "a file with only a partial line makes no session yet" test "$(q "SELECT COUNT(*) FROM sessions WHERE session_id = 's-partial'")" -eq 0
assert_contains "start and end of a session" "$(q "SELECT start, end, entrypoint FROM sessions WHERE session_id = 's-agent'")" \
  "2026-11-10T10:00:00.000Z|2026-11-10T10:30:00.000Z|sdk-cli"

echo "-- transcripts: usage, dedupe and prices"
U="SELECT model, day, tokens_in, tokens_out, cache_w, cache_w_1h, cache_r, msgs, ifnull(cost_usd_est,'null') FROM usage_daily WHERE session_id"
assert_contains "a message's repeated usage counts once, priced by its parts" "$(q "$U = 's-agent'")" \
  "$O|2026-11-10|1000000|100000|200000|100000|1000000|1|7.5"
assert_contains "a subagent's usage, at its model's price" "$(q "$U = 's-agent:agent-a1'")" "claude-haiku-5-5|2026-11-10|1000000|0|0|0|0|1|0.1"
assert_contains "an unknown model: null cost" "$(q "$U = 's-main'")" "claude-mystery-9|2026-11-10|100|100|0|0|0|1|null"
assert_contains "the prices table, with its source" "$(q "SELECT usd_in, usd_out, usd_cache_w, usd_cache_w_1h, usd_cache_r, source FROM prices WHERE model = '$O'")" "4.0|20.0|5.0|8.0|0.2|Claude API"
out="$(py 'print(s.price_for("claude-opus-5-5", "2026-11-02"), s.price_for("claude-opus-5-5", "2026-11-03"), s.price_for("nope", "2026-12-01"))
s.PRICES.append(("claude-opus-5-5", "2027-01-01", 1, 2, 3, 4, 5))
print(s.price_for("claude-opus-5-5", "2026-12-31")[0], s.price_for("claude-opus-5-5", "2027-01-01")[0], s.price_for("claude-opus-5-5", "2027-06-01")[0])
print(s.cost_est("claude-opus-5-5", "2026-11-02", 1, 0, 0, 0, 0), s.cost_est("x", "2026-11-10", 0, 0, 0, 0, 0))')"
assert_contains "no price before a model's first effective date" "$out" "None (4.0, 20.0, 5.0, 8.0, 0.2) None"
assert_contains "the price in effect on the day" "$out" $'\n4.0 1 1\n'
assert_contains "cost: null without a price, 0 without tokens" "$out" "None 0.0"

echo "-- transcripts: views"
assert_contains "tokens by role: agent, with its subagent and the main session's subagent in a worktree" \
  "$(q "SELECT sessions, subagent_sessions, msgs, tokens_in, tokens_out, tokens_cache_w, tokens_cache_r, cost_usd_est, subagent_cost_usd_est, unpriced_msgs FROM v_tokens_by_role WHERE role = 'agent' AND repo = 'app'")" \
  "3|2|3|3000000|100000|200000|1000000|11.6|4.1|0"
assert "tokens by role: no subagent row once rolled up" test "$(q "SELECT COUNT(*) FROM v_tokens_by_role WHERE role = 'subagent'")" -eq 0
SS="SELECT role, sessions, subagent_sessions, tokens, subagent_tokens, subagent_token_share, cost_usd_est, subagent_cost_usd_est, subagent_cost_share FROM v_subagent_share WHERE role"
# test review: r1 (10*4 + 20*20 + 30*5 + 40*0.2) + its subagent r2 (100*4) = 598 + 400 per MTok
assert_contains "subagent share of a role's tokens and cost" "$(q "$SS = 'test review'")" "test review|2|1|200|100|0.5|0.001|0.0004|0.4008"
# code review, apart from the test review: o1 (5*4 + 5*20 + 5*5 + 5*0.2) = 146 per MTok, no subagent
assert_contains "the code review is a role of its own" "$(q "$SS = 'code review'")" "code review|1|0|20|0|0.0|0.0001|"
assert_contains "tokens by role: unpriced messages counted" "$(q "SELECT ifnull(cost_usd_est,'null'), unpriced_msgs FROM v_tokens_by_role WHERE role = 'main'")" "0.0|1"
assert_contains "cache hit rate: cache reads / all input" "$(q "SELECT tokens_cache_r, tokens_input, cache_hit_rate FROM v_cache_hit_rate WHERE role = 'agent'")" \
  "1000000|4200000|0.2381"
assert "cache hit rate: per rolled-up role, no subagent row" \
  test "$(q "SELECT group_concat(role) FROM (SELECT role FROM v_cache_hit_rate ORDER BY role)")" = "agent,code review,judge,main,planner,suite,test review"
assert_contains "cost per merged branch: agent and its subagent (est.), review and judge from the review files" \
  "$(q "SELECT repo, branch, job_id, agent_sessions, agent_cost_usd_est, review_cost_usd, judge_cost_usd FROM v_cost_per_merged_branch")" \
  "app|feat/x|mx|3|11.6|1.5|0.25"

# A role whose tokens all come from subagents is still that role in each view.
P5="$TMP/projects5"; mkdir -p "$P5/p/s-boss/subagents"
SID=s-boss EP=cli CWD=/home/u/code/app BR=main; line 2026-11-10T09:00:00.000Z > "$P5/p/s-boss.jsonl"
CWD="$WT" BR=feat/x line 2026-11-10T09:01:00.000Z b1 $O 10 0 0 0 30 > "$P5/p/s-boss/subagents/agent-b.jsonl"
PROJ="$P5" PR_QUEUE_DIR="$S4" ingest "$TMP/out/boss.db" >/dev/null
got="$(DB2="$TMP/out/boss.db" q "SELECT (SELECT group_concat(role) FROM v_tokens_by_role), (SELECT group_concat(role) FROM v_cache_hit_rate), (SELECT group_concat(role) FROM v_subagent_share)")"
assert "only a subagent's tokens: the views name its rolled-up role" test "$got" = "agent|agent|agent"
assert_contains "and its subagent share is all of it" "$(DB2="$TMP/out/boss.db" q "SELECT subagent_token_share, subagent_cost_share, cache_hit_rate FROM v_subagent_share, v_cache_hit_rate")" "1.0|1.0|0.75"

echo "-- transcripts: review matching, merges, repo names, bad transcripts"
S6="$TMP/state6"; P6="$TMP/projects6"; DB6="$TMP/out/six.db"
mkdir -p "$S6/reviews" "$S6/repos/app" "$S6/repos/app-x" "$P6/p" "$P6/p/s-dir.jsonl"
W6=/home/u/code/app/repos/app-feat-r
# Two sessions of one branch end before one review without a sidecar: the review goes to the one that ended
# last before it was written (the review's session), not to the agent that ended first.
SID=s6-agent EP=sdk-cli CWD="$W6" BR=feat/r
{ line 2026-11-10T11:00:00.000Z a61 $O 1000000 0 0 0 0; line 2026-11-10T12:00:00.000Z; } > "$P6/p/s6-agent.jsonl"
SID=s6-rev; { line 2026-11-10T12:01:00.000Z; line 2026-11-10T12:02:00.000Z; } > "$P6/p/s6-rev.jsonl"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
printf '# Review of feat/r at 999999999999 (/code-review medium, cost $1.00, 60 s)\nVerdict: ready\n' > "$S6/reviews/feat-r-999999999999-medium.md"
touch -d '2026-11-10 12:02:05' "$S6/reviews/feat-r-999999999999-medium.md"
# feat/r merged twice: each merge counts only the sessions and reviews since the one before.
SID=s6-agent2; line 2026-11-11T10:00:00.000Z a62 $O 2000000 0 0 0 0 > "$P6/p/s6-agent2.jsonl"
SID=s6-agent3; line 2026-11-12T10:00:00.000Z a63 $O 3000000 0 0 0 0 > "$P6/p/s6-agent3.jsonl"
printf '{"v":1,"kind":"code","branch":"feat/r","level":"low","file":"feat-r-888888888888-low.md","cost_usd":0.7,"finished":"2026-11-11T11:00:00.000Z"}\n' > "$S6/reviews/feat-r-888888888888-low.json"
printf '{"v":1,"kind":"judge","branch":"feat/r","file":"feat-r-888888888888-judge.md","cost_usd":0.2,"finished":"2026-11-11T11:10:00.000Z"}\n' > "$S6/reviews/feat-r-888888888888-judge.json"
{ ev2 2026-11-10T13:00:00.000Z merged r-m1 feat/r '"pr":1'
  ev2 2026-11-11T13:00:00.000Z merged r-m2 feat/r '"pr":2'; } | sed 's/"repo":"one"/"repo":"app"/' > "$S6/events.jsonl"
# A worktree of repo app-x: the longer repo name wins over app.
SID=s6-x CWD=/home/u/code/app/repos/app-x-feat BR=feat/q; line 2026-11-10T09:00:00.000Z > "$P6/p/s6-x.jsonl"
# A cwd that ends in a folder named repos; and a transcript that can't be read (a folder): skipped, counted.
SID=s6-repos CWD=/home/u/repos/app/repos/ BR=main; line 2026-11-10T09:00:00.000Z > "$P6/p/s6-repos.jsonl"
out="$(PROJ="$P6" PR_QUEUE_DIR="$S6" ingest "$DB6")"; rc=$?
assert "a bad transcript doesn't stop the ingest" test "$rc" -eq 0
assert_contains "it is counted as skipped" "$out" "skipped 1 transcripts that could not be read (IsADirectoryError 1)"
assert_contains "and the others are read" "$out" "6 transcripts read"
Q6() { DB2="$DB6" q "$1"; }
assert_contains "the review goes to the session that ended last before it" \
  "$(Q6 "SELECT group_concat(session_id || ':' || role || ':' || ifnull(review_id,''), ' ') FROM (SELECT * FROM sessions WHERE session_id IN ('s6-agent', 's6-rev') ORDER BY session_id)")" \
  "s6-agent:agent: s6-rev:code review:feat-r-999999999999-medium.md"
got="$(Q6 "SELECT job_id, agent_sessions, agent_cost_usd_est, review_cost_usd, ifnull(judge_cost_usd,'none') FROM v_cost_per_merged_branch ORDER BY merged_at")"
assert_contains "first merge: only what came before it" "$got" "r-m1|1|4.0|1.0|none"
assert_contains "second merge: only what came since the first" "$got" "r-m2|1|8.0|0.7|0.2"
assert_contains "the longest repo name a worktree starts with" "$(Q6 "SELECT repo, worktree FROM sessions WHERE session_id = 's6-x'")" "app-x|app-x-feat"
assert_contains "a cwd ending in repos: the folder before it" "$(Q6 "SELECT worktree, place FROM sessions WHERE session_id = 's6-repos'")" "app|repos"
# Any error in one transcript, after some of its rows were written: they are undone, the rest is read.
P7="$TMP/projects7"; mkdir -p "$P7/p"
SID=s7-boom EP=sdk-cli CWD=/home/u/boom BR=main; line 2026-11-10T09:00:00.000Z b71 $O 1 1 0 0 0 > "$P7/p/s7-boom.jsonl"
SID=s7-ok CWD=/home/u/ok; line 2026-11-10T09:00:00.000Z b72 $O 1 1 0 0 0 > "$P7/p/s7-ok.jsonl"
out="$(PR_QUEUE_DIR="$S6" py "
real = s.cwd_facts
def boom(cwd):
    if cwd and 'boom' in cwd:
        raise ValueError('x')
    return real(cwd)
s.cwd_facts = boom
s.ingest('$TMP/out/seven.db', '$P7')" 2>&1)"
assert_contains "an error that is no OSError: skipped and counted" "$out" "skipped 1 transcripts that could not be read (ValueError 1)"
assert "its rows are undone, the other transcript's kept" \
  test "$(DB2="$TMP/out/seven.db" q "SELECT group_concat(session_id) FROM (SELECT session_id FROM usage_msgs UNION SELECT session_id FROM sessions)")" = "s7-ok"
assert "and where it stopped is not saved: the next run reads it again" \
  test "$(DB2="$TMP/out/seven.db" q "SELECT COUNT(*) FROM ingest_state WHERE path LIKE 'transcript:%'")" -eq 1
out="$(py 'h = s.cwd_facts("/home/u/repos/app/repos"); print(h[1:], s.cwd_facts("/home/u/repos/app/repos/")[1:], s.cwd_facts("/a/repos/b/repos/c")[1:])')"
assert_contains "cwd_facts: the last repos/ with a folder after it" "$out" "('app', 'repos') ('app', 'repos') ('c', 'repos')"

echo "-- transcripts: incremental, partial line, reread"
M="$PROJ/-home-u-code-app/s-main.jsonl"
nm() { q "SELECT COUNT(*) FROM usage_msgs WHERE session_id = 's-main'"; }
MK="$(py "print(s.transcript_key('$M'))")"
SID=s-main EP=cli CWD=/home/u/code/app BR=main
line 2026-11-11T09:00:00.000Z x3 $O 1 1 0 0 0 >> "$M"
line 2026-11-11T09:01:00.000Z x4 $O 1 1 0 0 0 | head -c 50 >> "$M"
out="$(PR_QUEUE_DIR="$S4" ingest "$DB2")"
assert "an appended message is read" test "$(nm)" -eq 2
assert_contains "only the new message is new" "$out" "1 new messages"
assert "the offset stops before the partial line" test "$(q "SELECT offset FROM ingest_state WHERE path = '$MK'")" -lt "$(stat -c %s "$M")"
line 2026-11-11T09:01:00.000Z x4 $O 1 1 0 0 0 | tail -c +51 >> "$M"
PR_QUEUE_DIR="$S4" ingest "$DB2" >/dev/null
assert "the completed line is read on the next run" test "$(nm)" -eq 3
assert_contains "and the session's end and days follow" "$(q "SELECT end, (SELECT COUNT(*) FROM usage_daily WHERE session_id = 's-main') FROM sessions WHERE session_id = 's-main'")" "2026-11-11T09:01:00.000Z|2"
SID=s-main EP=sdk-cli CWD=/tmp/q BR=hotfix; line 2026-11-11T08:00:00.000Z >> "$M"
PR_QUEUE_DIR="$S4" ingest "$DB2" >/dev/null
assert_contains "a later run keeps the session's first branch, earliest start and latest end" \
  "$(q "SELECT role, branch, start, end FROM sessions WHERE session_id = 's-main'")" "main|main|2026-11-10T09:00:00.000Z|2026-11-11T09:01:00.000Z"
cp "$M" "$TMP/m.tmp"; mv "$TMP/m.tmp" "$M"
SID=s-main EP=cli CWD="$WT" BR=feat/x; line 2026-11-11T10:00:00.000Z >> "$SM1"
PR_QUEUE_DIR="$S4" ingest "$DB2" >/dev/null
assert "a later run adds to a subagent's lines in a place" \
  test "$(q "SELECT lines FROM session_places WHERE session_id = 's-main:agent-m1' AND worktree = 'app-feat-x' ORDER BY lines DESC LIMIT 1")" -eq 3
cp "$SM1" "$TMP/m.tmp"; mv "$TMP/m.tmp" "$SM1"
out="$(PR_QUEUE_DIR="$S4" ingest "$DB2")"
assert_contains "another inode is read again, its messages not counted twice" "$out" "0 new messages"
assert "the same messages" test "$(nm)" -eq 3
assert "a subagent read again: its places are not counted twice" \
  test "$(q "SELECT SUM(lines) FROM session_places WHERE session_id = 's-main:agent-m1'")" -eq 7
assert "read from the start" test "$(q "SELECT offset FROM ingest_state WHERE path = '$MK'")" -eq "$(stat -c %s "$M")"
SID=s-main EP=cli CWD=/home/u/code/app BR=main; line 2026-11-12T09:00:00.000Z x5 $O 1 1 0 0 0 > "$M"
PR_QUEUE_DIR="$S4" ingest "$DB2" >/dev/null
assert "a shrunk file is read again from the start" test "$(nm)" -eq 4
assert "its offset is the new size" test "$(q "SELECT offset FROM ingest_state WHERE path = '$MK'")" -eq "$(stat -c %s "$M")"
a="$(q "SELECT group_concat(session_id || role || msgs, ',') FROM (SELECT * FROM sessions ORDER BY session_id)")"
PR_QUEUE_DIR="$S4" ingest "$DB2" >/dev/null
assert "a second run changes no session" test "$a" = "$(q "SELECT group_concat(session_id || role || msgs, ',') FROM (SELECT * FROM sessions ORDER BY session_id)")"

echo "-- transcripts: the default folder"
mkdir -p "$HOME/.claude/projects/p"; cp "$PROJ/-home-u-code-app/s-review.jsonl" "$HOME/.claude/projects/p/"
DB3="$TMP/out/default-projects.db"
out="$(PR_QUEUE_DIR="$S4" python3 -I -B "$ST" ingest --db "$DB3" 2>&1)"
assert_contains "\$HOME/.claude/projects without --projects" "$out" "1 transcripts read"
out="$(CLAUDE_CONFIG_DIR="$TMP/nowhere" PR_QUEUE_DIR="$S4" python3 -I -B "$ST" ingest --db "$TMP/out/cfg.db" 2>&1)"
assert_contains "\$CLAUDE_CONFIG_DIR/projects when it is set" "$out" "0 transcripts read"

echo "-- a version 3 db is migrated"
DB3="$TMP/out/v3.db"; cp "$DB2" "$DB3"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("DROP VIEW v_tokens_by_role; DROP VIEW v_cache_hit_rate; DROP VIEW v_cost_per_merged_branch; "
  "DROP TABLE sessions; DROP TABLE session_places; DROP TABLE usage_msgs; DROP TABLE usage_daily; DROP TABLE prices; "
  "DELETE FROM schema_version; INSERT INTO schema_version VALUES (3);")
c.execute("DELETE FROM ingest_state WHERE path LIKE ?", ("transcript:%",))
c.commit()' "$DB3"
PR_QUEUE_DIR="$S4" ingest "$DB3" >/dev/null
DB2="$DB3"
assert "migrated: version 8" test "$(q "SELECT group_concat(version) FROM schema_version")" = 8
assert "migrated: the sessions are read" test "$(q "SELECT COUNT(*) FROM sessions")" -eq 22
assert_contains "migrated: the views work" "$(q "SELECT agent_cost_usd_est FROM v_cost_per_merged_branch")" "11.6"
unset DB2 PROJ

echo "-- sessions linked to jobs"
S8="$TMP/state8"; P8="$TMP/projects8"; DB8="$TMP/out/eight.db"
mkdir -p "$S8/reviews" "$S8/repos/app/done" "$S8/repos/app/failed" "$S8/repos/tool/done" "$P8/p/s8-main/subagents"
# jobfile <repo> <dir> <queued UTC time> <branch> <worktree folder>: a job file named by its queue time in ns
jobfile() { printf 'worktree=/home/u/code/app/repos/%s\nbranch=%s\ntype=feat\ndescription=d\n' "$5" "$4" \
  > "$S8/repos/$1/$2/$(date -ud "$3" +%s)000000000-${4//\//-}.job"; }
jobfile app "done" 2026-11-10T10:05:00Z feat/q app-q
jobfile app failed 2026-11-10T10:08:00Z feat/q2 app-q2
jobfile tool "done" 2026-11-10T11:03:00Z feat/t tool-t
jobfile app "done" 2026-11-10T11:10:01Z feat/late app-late
jobfile app "done" 2026-11-10T11:59:00Z feat/before app-before
jobfile app "done" 2026-11-09T09:00:00Z feat/w app-wt8
jobfile app "done" 2026-11-09T09:00:00Z feat/k app-feat-k
jobfile app "done" 2026-11-09T09:00:00Z feat/r1 app-reused
jobfile app failed 2026-11-09T09:30:00Z feat/r2 app-reused
SID=s8-main EP=cli CWD=/home/u/code/app BR=main; line 2026-11-10T09:00:00.000Z > "$P8/p/s8-main.jsonl"
SA="$P8/p/s8-main/subagents"
# In the main checkout, ended 5 minutes before feat/q was queued (and 8 before feat/q2): the nearest, feat/q.
line 2026-11-10T10:00:00.000Z q1 $O 1000000 0 0 0 0 > "$SA/agent-q.jsonl"
# Ended 10 min 1 s before the next job of its repo (another repo's job came 3 minutes after): not linked.
line 2026-11-10T11:00:00.000Z > "$SA/agent-far.jsonl"
# Ended after the job that came before it: not linked.
line 2026-11-10T12:00:00.000Z > "$SA/agent-after.jsonl"
# In a worktree, on the main checkout's branch: the branch of the job file that names the worktree.
CWD=/home/u/code/app/repos/app-wt8 line 2026-11-12T09:00:00.000Z > "$SA/agent-wt.jsonl"
# In a worktree two branches' job files name, far from any job: not linked.
CWD=/home/u/code/app/repos/app-reused line 2026-11-12T09:00:00.000Z > "$SA/agent-reused.jsonl"
# Its branch was queued: kept.
CWD=/home/u/code/app/repos/app-feat-k BR=feat/k line 2026-11-10T10:00:00.000Z > "$SA/agent-k.jsonl"
# An agent session in a worktree on main that ended 2 minutes before a job_queued event of its repo.
SID=s8-agent EP=sdk-cli CWD=/home/u/code/app/repos/app-nob BR=main
line 2026-11-10T13:00:00.000Z e1 $O 2000000 0 0 0 0 > "$P8/p/s8-agent.jsonl"
{ printf '{"v":1,"ts":"2026-11-10T13:02:00.000Z","event":"job_queued","repo":"app","branch":"feat/e","job_id":"x-feat-e","sha":"e1"}\n'
  printf '{"v":1,"ts":"2026-11-10T14:00:00.000Z","event":"merged","repo":"app","branch":"feat/e","job_id":"x-feat-e","sha":"e1"}\n'
  printf '{"v":1,"ts":"2026-11-10T14:00:00.000Z","event":"merged","repo":"app","branch":"feat/q","job_id":"y-feat-q","sha":"q1"}\n'
} > "$S8/events.jsonl"
PROJ="$P8" PR_QUEUE_DIR="$S8" ingest "$DB8" >/dev/null
Q8() { DB2="$DB8" q "$1"; }
L8="SELECT role_eff, ifnull(branch_eff, ''), link FROM sessions WHERE session_id"
assert_contains "a main session's subagent: the job queued nearest after it ended, as an agent" "$(Q8 "$L8 = 's8-main:agent-q'")" "agent|feat/q|queued"
assert_contains "its transcript's own branch is kept" "$(Q8 "SELECT branch FROM sessions WHERE session_id = 's8-main:agent-q'")" "main"
assert_contains "over 10 minutes, or another repo's job: not linked" "$(Q8 "$L8 = 's8-main:agent-far'")" "main|main|cwd"
assert_contains "only a job queued after it ended" "$(Q8 "$L8 = 's8-main:agent-after'")" "main|main|cwd"
assert_contains "a worktree one job file names: that job's branch" "$(Q8 "$L8 = 's8-main:agent-wt'")" "agent|feat/w|job_worktree"
assert_contains "a worktree of two branches, far from jobs: not linked" "$(Q8 "$L8 = 's8-main:agent-reused'")" "agent|main|worktree"
assert_contains "a branch that was queued is kept" "$(Q8 "$L8 = 's8-main:agent-k'")" "agent|feat/k|worktree"
assert_contains "an agent session on main: the job_queued event 2 minutes after it" "$(Q8 "$L8 = 's8-agent'")" "agent|feat/e|queued"
assert_contains "the linked sessions' cost counts toward their merged branches" \
  "$(Q8 "SELECT group_concat(branch || ':' || agent_sessions || ':' || agent_cost_usd_est, ' ') FROM (SELECT * FROM v_cost_per_merged_branch ORDER BY branch)")" \
  "feat/e:1:8.0 feat/q:1:4.0"
a="$(Q8 "SELECT group_concat(session_id || role_eff || branch_eff || link, ',') FROM (SELECT * FROM sessions ORDER BY session_id)")"
PROJ="$P8" PR_QUEUE_DIR="$S8" ingest "$DB8" >/dev/null
assert "linking again changes nothing" test "$a" = "$(Q8 "SELECT group_concat(session_id || role_eff || branch_eff || link, ',') FROM (SELECT * FROM sessions ORDER BY session_id)")"
out="$(PR_QUEUE_DIR="$S8" py 'print(sorted((j["repo"], j["branch"], j["worktree"], j["queued"]) for j in s.job_files(__import__("os").environ["PR_QUEUE_DIR"]))[0])')"
assert_contains "job_files: repo, branch, worktree folder and the queue time from the name" "$out" "('app', 'feat/before', 'app-before', $(date -ud 2026-11-10T11:59:00Z +%s).0)"

echo "-- a version 4 db is migrated"
DB4="$TMP/out/v4.db"; cp "$DB8" "$DB4"
python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("DROP VIEW v_cost_per_merged_branch; DROP VIEW v_escaped_defects; DROP VIEW v_flaky_checks; "
  "ALTER TABLE sessions DROP COLUMN branch_eff; DROP TABLE meta; DROP TABLE checks; DROP TABLE main_commits; "
  "DROP TABLE main_commit_files; DROP TABLE rule_changes; DELETE FROM schema_version; INSERT INTO schema_version VALUES (4);")
c.commit()' "$DB4"
PROJ="$P8" PR_QUEUE_DIR="$S8" ingest "$DB4" >/dev/null
assert "migrated from 4: version 8" test "$(DB2="$DB4" q "SELECT group_concat(version) FROM schema_version")" = 8
assert_contains "migrated from 4: branch_eff filled, the view works" \
  "$(DB2="$DB4" q "SELECT group_concat(branch || ':' || agent_sessions, ' ') FROM (SELECT * FROM v_cost_per_merged_branch ORDER BY branch)")" "feat/e:1 feat/q:1"

echo "-- git: main's commits, rule changes, escaped defects"
S9="$TMP/state9"; G="$TMP/g/app"; DB9="$TMP/out/nine.db"
mkdir -p "$S9/reviews" "$S9/repos/app/done" "$S9/repos/gone" "$G"
echo "$G" > "$S9/repos/app/checkout"; echo "$TMP/nowhere" > "$S9/repos/gone/checkout"
git -C "$G" init -q -b main
# gc <date> <subject> <file...>: a commit at that date that changes the files
gc() { local d="$1" m="$2" f; shift 2
  for f; do mkdir -p "$(dirname "$G/$f")"; echo "$m" >> "$G/$f"; done
  git -C "$G" add -A && GIT_AUTHOR_DATE="$d" GIT_COMMITTER_DATE="$d" git -C "$G" commit -qm "$m"; }
sha() { git -C "$G" rev-parse HEAD; }
printf 'worktree=/w/app-x\nbranch=feat/x\ntype=feat\ndescription=add x\n' > "$S9/repos/app/done/1-feat-x.job"
printf 'worktree=/w/app-xfix\nbranch=fix/x-bug\ntype=fix\ndescription=repair x\n' > "$S9/repos/app/done/2-fix-x-bug.job"
printf 'worktree=/w/app-n\nbranch=feat/n\ntype=feat\ndescription=no queue merge\n' > "$S9/repos/app/done/3-feat-n.job"
gc 2026-11-01T10:00:00+01:00 "init" a.txt CLAUDE.md
# feat/n's commit, though the queue never merged it (no merged job): not one of the escaped view's branches.
gc 2026-11-01T12:00:00+01:00 "feat: no queue merge (#0)" x.txt
gc 2026-11-02T10:00:00+01:00 "feat: add x (#1)" x.txt claude/other.md
gc 2026-11-03T10:00:00+01:00 "feat: add y (#2)" y.txt scripts/queue/review.sh; Y="$(sha)"
gc 2026-11-05T10:00:00+01:00 "fix: repair x (#3)" x.txt; FIXX="$(sha)"
git -C "$G" checkout -q -b side HEAD~1
gc 2026-11-04T10:00:00+01:00 "z work" z.txt "claude/agents/a b.md"
git -C "$G" checkout -q main
GIT_AUTHOR_DATE=2026-11-06T10:00:00+01:00 GIT_COMMITTER_DATE=2026-11-06T10:00:00+01:00 \
  git -C "$G" merge -q --no-ff -m "Merge pull request #4 from o/feat/z" side
gc 2026-11-07T10:00:00+01:00 "chore: touch y (#5)" y.txt claude/rules/r.md
gc 2026-11-10T10:00:00+01:00 'Revert "Merge pull request #4 from o/feat/z"' z.txt; REV="$(sha)"
gc 2026-11-20T10:00:00+01:00 "fix: y late" y.txt docs/CLAUDE.md
{ for b in feat/x fix/x-bug feat/z; do
    printf '{"v":1,"ts":"2026-11-08T10:00:00.000Z","event":"merged","repo":"app","branch":"%s","job_id":"m-%s"}\n' "$b" "${b//\//-}"
  done
  printf '{"v":1,"ts":"2026-11-08T10:00:00.000Z","event":"merged","repo":"app","branch":"feat/y","job_id":"m-y","merge_sha":"%s"}\n' "$Y"
} > "$S9/events.jsonl"
out="$(PR_QUEUE_DIR="$S9" ingest "$DB9")"
assert_contains "git's numbers in the summary (a checkout that is gone is skipped)" "$out" "git: 9 main commits and 5 rule changes from 1 repos"
Q9() { DB2="$DB9" q "$1"; }
assert_contains "main's commits: first parent only, UTC, the branch from job files, merge_sha or the merge subject" \
  "$(Q9 "SELECT group_concat(ts || ' ' || ifnull(branch, '-') || ' ' || kind, ', ') FROM (SELECT * FROM main_commits ORDER BY ts)")" \
  "2026-11-01T09:00:00.000Z - other, 2026-11-01T11:00:00.000Z feat/n other, 2026-11-02T09:00:00.000Z feat/x other, 2026-11-03T09:00:00.000Z feat/y other, 2026-11-05T09:00:00.000Z fix/x-bug fix, 2026-11-06T09:00:00.000Z feat/z other, 2026-11-07T09:00:00.000Z - other, 2026-11-10T09:00:00.000Z - revert, 2026-11-20T09:00:00.000Z - fix"
assert "the side branch's own commit is not one of main's" test "$(Q9 "SELECT COUNT(*) FROM main_commits WHERE subject = 'z work'")" -eq 0
assert_contains "a merge's files: its diff to the first parent" "$(Q9 "SELECT group_concat(path, ',') FROM (SELECT path FROM main_commit_files f JOIN main_commits c USING (repo, sha) WHERE c.branch = 'feat/z' ORDER BY path)")" \
  "claude/agents/a b.md,z.txt"
assert_contains "rule changes: rules, agents, any CLAUDE.md, review.sh; short sha, date, subject" \
  "$(Q9 "SELECT group_concat(substr(ts, 1, 10) || ' ' || subject, ', ') FROM (SELECT * FROM rule_changes ORDER BY ts)")" \
  "2026-11-01 init, 2026-11-03 feat: add y (#2), 2026-11-06 Merge pull request #4 from o/feat/z, 2026-11-07 chore: touch y (#5), 2026-11-20 fix: y late"
assert "rule changes: the short sha" test "$(Q9 "SELECT sha FROM rule_changes WHERE subject = 'init'")" = "$(git -C "$G" rev-parse --short HEAD~8)"
assert "escaped: the queue's merged branches; a fix within 14 days on their files; a revert; not a chore, nor a fix 17 days later" \
  test "$(Q9 "SELECT group_concat(branch || ':' || ifnull(fixed_by, '-'), ' ') FROM (SELECT * FROM v_escaped_defects ORDER BY branch)")" \
  = "feat/x:$FIXX feat/y:- feat/z:$REV fix/x-bug:-"
echo "-- milestones"
MF="$TMP/milestones.json"; ZW="$(git -C "$G" log --format=%H -1 side)"
printf '[{"name": "y <b>", "repo": "app", "commit": "%s"}, {"name": "fix", "repo": "app", "commit": "%s"},
  {"name": "side", "repo": "app", "commit": "%s"}, {"name": "other repo", "repo": "lib", "commit": "%s"},
  {"name": "short", "repo": "app", "commit": "%s"}]\n' "${Y:0:7}" "${FIXX^^}" "$ZW" "$Y" "${Y:0:6}" > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "milestones: exit 0" test "$rc" -eq 0
assert "A3: a commit on main gets its time there (a short or upper-case sha too); off main, or another repo's: NULL" \
  test "$(Q9 "SELECT group_concat(name || '|' || sha || '|' || ifnull(ts, '-'), ', ') FROM milestones")" \
  = "y <b>|${Y:0:7}|2026-11-03T09:00:00.000Z, fix|$FIXX|2026-11-05T09:00:00.000Z, side|$ZW|-, other repo|$Y|-"
assert_contains "a sha shorter than 7: skipped, with a warning" "$out" "stats: milestones: entry 5 of $MF: commit '${Y:0:6}' is not a commit sha, skipped"
echo '[{"name": "x", "repo": "app"}, {"name": "ok", "repo": "app", "commit": "'"$Y"'"}, "str", {"name": "", "repo": "app", "commit": "'"$Y"'"}]' > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "A4: an entry without a commit: exit 0" test "$rc" -eq 0
assert_contains "A4: and a warning for it" "$out" "stats: milestones: entry 1 of $MF has no name, repo or commit, skipped"
assert_contains "A4: one for an entry that isn't an object" "$out" "stats: milestones: entry 3 of $MF has no name, repo or commit, skipped"
assert_contains "A4: one for an empty name" "$out" "stats: milestones: entry 4 of $MF has no name, repo or commit, skipped"
assert "A4: the other entry is read" test "$(Q9 "SELECT group_concat(name, ',') FROM milestones")" = ok
assert "A4: and the other tables are filled" test "$(Q9 "SELECT COUNT(*) FROM main_commits")" -eq 9
assert_contains "A4: the ingest's summary is printed" "$out" "git: 9 main commits and 5 rule changes from 1 repos"
echo '[{"name": "x", "repo": "app", "commit": ' > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "A4: a file that doesn't parse: exit 0" test "$rc" -eq 0
assert_contains "A4: a warning that it doesn't parse" "$out" "stats: milestones: $MF does not parse, skipped"
assert "A4: no milestones" test "$(Q9 "SELECT COUNT(*) FROM milestones")" -eq 0
assert "A4: the other tables filled" test "$(Q9 "SELECT (SELECT COUNT(*) FROM main_commits) || ':' || (SELECT COUNT(*) FROM jobs)")" = "9:4"
echo '{"name": "x"}' > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"
assert_contains "not a list: a warning" "$out" "stats: milestones: $MF is not a list of milestones, skipped"
# Notes: a string is stored stripped; none, an empty one or a blank one is NULL, without a warning.
printf '[{"name": "n1", "repo": "app", "commit": "%s", "note": "  a sentence <b>  "},
  {"name": "n2", "repo": "app", "commit": "%s"}, {"name": "n3", "repo": "app", "commit": "%s", "note": ""},
  {"name": "n4", "repo": "app", "commit": "%s", "note": "   "}]\n' "$Y" "$Y" "$Y" "$Y" > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "notes: exit 0" test "$rc" -eq 0
assert "note A1: a string note is stored, stripped" test "$(Q9 "SELECT ifnull(note, '-') FROM milestones WHERE name = 'n1'")" = "a sentence <b>"
assert "note A2: no note, an empty one, a blank one: NULL" \
  test "$(Q9 "SELECT group_concat(name || ':' || ifnull(note, '-'), ' ') FROM (SELECT * FROM milestones WHERE name <> 'n1' ORDER BY name)")" = "n2:- n3:- n4:-"
assert_not_contains "note A2: and no note warning" "$out" "note is not a string"
# A note that isn't a string: dropped with a warning, its entry kept; an entry skipped for its commit (none, or
# not a sha) gets no note warning.
printf '[{"name": "n5", "repo": "app", "commit": "%s", "note": 5}, {"name": "n6", "repo": "app", "commit": "%s", "note": null},
  {"name": "n7", "repo": "app", "note": 5}, {"name": "n8", "repo": "app", "commit": "zzzzzzz", "note": 5}]\n' "$Y" "$Y" > "$MF"
out="$(STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "note A3: a note that isn't a string: exit 0" test "$rc" -eq 0
assert_contains "note A3: a number: a warning" "$out" "stats: milestones: entry 1 of $MF: note is not a string, dropped"
assert_contains "note A3: null: a warning" "$out" "stats: milestones: entry 2 of $MF: note is not a string, dropped"
assert "note A3: both entries read, their notes NULL" \
  test "$(Q9 "SELECT group_concat(name || ':' || ifnull(note, '-'), ' ') FROM (SELECT * FROM milestones ORDER BY name)")" = "n5:- n6:-"
assert_contains "note A4: an entry without a commit: its warning" "$out" "stats: milestones: entry 3 of $MF has no name, repo or commit, skipped"
assert_not_contains "note A4: and no note warning for it" "$out" "entry 3 of $MF: note"
assert_contains "note A4: a commit that isn't a sha: its warning" "$out" "stats: milestones: entry 4 of $MF: commit 'zzzzzzz' is not a commit sha, skipped"
assert_not_contains "note A4: and no note warning for it" "$out" "entry 4 of $MF: note"
echo '[{"name": "ok", "repo": "app", "commit": "'"$Y"'"}]' > "$MF"
STATS_MILESTONES_FILE="$MF" PR_QUEUE_DIR="$S9" ingest "$DB9" >/dev/null
out="$(STATS_MILESTONES_FILE="$TMP/no-such.json" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "A4: a missing file: exit 0" test "$rc" -eq 0
assert_not_contains "A4: a missing file: no warning" "$out" "milestones"
assert "A4: a missing file: no milestones (the old ones are gone)" test "$(Q9 "SELECT COUNT(*) FROM milestones")" -eq 0
assert "A4: a missing file: the other tables filled" test "$(Q9 "SELECT COUNT(*) FROM main_commits")" -eq 9
assert "the committed milestones.json is a list" python3 -I -c 'import json, sys; sys.exit(not isinstance(json.load(open(sys.argv[1])), list))' "$ROOT/apps/stats/milestones.json"
out="$(STATS_MILESTONES_FILE="" PR_QUEUE_DIR="$S9" ingest "$DB9")"
assert_not_contains "the committed file: no warning" "$out" "milestones"
notes="$(python3 -I -c 'import json, sys
print("|".join(m["note"].strip() for m in json.load(open(sys.argv[1])) if isinstance(m.get("note"), str) and m["note"].strip()))' "$ROOT/apps/stats/milestones.json")"
assert "note A13: the committed file has a note" test -n "$notes"
assert "note A13: the committed file: its notes are stored" \
  test "$(Q9 "SELECT group_concat(note, '|') FROM (SELECT note FROM milestones WHERE note IS NOT NULL ORDER BY rowid)")" = "$notes"
# git that fails only on the rules log: the repo keeps its rows, and the ingest goes on.
mkdir -p "$TMP/gitstub"
# shellcheck disable=SC2016  # the stub's own $a and $@, not this script's
printf '#!/usr/bin/env bash\nfor a; do [ "$a" = scripts/queue/review.sh ] && exit 1; done\nexec %q "$@"\n' "$(command -v git)" > "$TMP/gitstub/git"
chmod +x "$TMP/gitstub/git"
out="$(PATH="$TMP/gitstub:$PATH" PR_QUEUE_DIR="$S9" ingest "$DB9")"; rc=$?
assert "the rules log fails: exit 0" test "$rc" -eq 0
assert_contains "the rules log fails: no repo read" "$out" "git: 0 main commits and 0 rule changes from 0 repos"
assert "the rules log fails: the repo keeps its commits and rule changes" \
  test "$(Q9 "SELECT (SELECT COUNT(*) FROM main_commits) || ':' || (SELECT COUNT(*) FROM rule_changes)")" = "9:5"
gc 2026-11-21T10:00:00+01:00 "local only" a.txt
git -C "$G" update-ref refs/remotes/origin/main HEAD~1
echo "$TMP/g/nogit" > "$S9/repos/gone/checkout"; mkdir -p "$TMP/g/nogit"
out="$(PR_QUEUE_DIR="$S9" ingest "$DB9")"
assert_contains "origin/main over HEAD; read again, not added to; a folder that isn't a checkout is skipped" "$out" "git: 9 main commits and 5 rule changes from 1 repos"
assert "the same rows" test "$(Q9 "SELECT COUNT(*) FROM main_commits")" -eq 9
echo "$TMP/g/nogit" > "$S9/repos/app/checkout"
PR_QUEUE_DIR="$S9" ingest "$DB9" >/dev/null
assert "a repo whose git fails keeps its rows" test "$(Q9 "SELECT COUNT(*) FROM main_commits WHERE repo = 'app'")" -eq 9

echo "-- git: fixes before or with a merge, shared titles, a fix: subject of a feat/ branch"
S11="$TMP/state11"; G="$TMP/g/lib"; DB11="$TMP/out/eleven.db"
mkdir -p "$S11/reviews" "$S11/repos/lib/done" "$S11/repos/lib/failed" "$G"
echo "$G" > "$S11/repos/lib/checkout"
git -C "$G" init -q -b main
printf 'worktree=/w/lib-p\nbranch=feat/p\ntype=feat\ndescription=add p\n' > "$S11/repos/lib/done/1-feat-p.job"
# Two branches' job files with one title: its squash commit gets no branch.
printf 'worktree=/w/lib-s1\nbranch=feat/s1\ntype=chore\ndescription=same title\n' > "$S11/repos/lib/done/2-feat-s1.job"
printf 'worktree=/w/lib-s2\nbranch=feat/s2\ntype=chore\ndescription=same title\n' > "$S11/repos/lib/failed/3-feat-s2.job"
# A feat/ branch merged under a "fix: ..." subject: not a fix.
printf 'worktree=/w/lib-f\nbranch=feat/fixy\ntype=fix\ndescription=tidy p\n' > "$S11/repos/lib/done/4-feat-fixy.job"
gc 2026-11-01T10:00:00+01:00 "fix: early p" p.txt
gc 2026-11-02T10:00:00+01:00 "feat: add p (#1)" p.txt
gc 2026-11-02T10:00:00+01:00 "fix: same time p" p.txt
gc 2026-11-03T10:00:00+01:00 "chore: same title (#2)" s.txt
gc 2026-11-04T10:00:00+01:00 "fix: tidy p (#3)" p.txt
{ for b in feat/p feat/s1 feat/fixy; do
    printf '{"v":1,"ts":"2026-11-08T10:00:00.000Z","event":"merged","repo":"lib","branch":"%s","job_id":"m-%s"}\n' "$b" "${b//\//-}"
  done; } > "$S11/events.jsonl"
PR_QUEUE_DIR="$S11" ingest "$DB11" >/dev/null
Q11() { DB2="$DB11" q "$1"; }
assert "a shared title: no branch; a feat/ branch's fix: subject: kind other; a fix: of no branch: fix" \
  test "$(Q11 "SELECT group_concat(subject || '|' || ifnull(branch, '-') || '|' || kind, ', ') FROM (SELECT * FROM main_commits ORDER BY ts, subject)")" \
  = "fix: early p|-|fix, feat: add p (#1)|feat/p|other, fix: same time p|-|fix, chore: same title (#2)|-|other, fix: tidy p (#3)|feat/fixy|other"
assert "escaped: not by a fix merged before the branch or at the same time, nor by a feat/ branch's fix: subject" \
  test "$(Q11 "SELECT group_concat(branch || ':' || ifnull(fixed_by, '-'), ' ') FROM (SELECT * FROM v_escaped_defects ORDER BY branch)")" \
  = "feat/fixy:- feat/p:-"
assert "A6: merged lines: the shared-title branch has no row (its commit has no branch); the others have 1 line each" \
  test "$(Q11 "SELECT group_concat(job_id || ':' || lines, ' ') FROM (SELECT * FROM merged_lines ORDER BY job_id)")" = "m-feat-fixy:1 m-feat-p:1"

echo "-- git: merged jobs' changed lines"
S12="$TMP/state12"; G="$TMP/g/ml"; GO="$TMP/g/other"; DB12="$TMP/out/twelve.db"
mkdir -p "$S12/reviews" "$S12/repos/ml/done" "$S12/repos/other/done" "$G" "$GO"
echo "$G" > "$S12/repos/ml/checkout"; echo "$GO" > "$S12/repos/other/checkout"
# gco <date> <subject>: commits what the test changed in $G
gco() { git -C "$G" add -A && GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git -C "$G" commit -qm "$2"; }
# lines <file> <n>: n lines appended to the file in $G
lines() { local i; for ((i = 1; i <= $2; i++)); do echo "line $i" >> "$G/$1"; done; }
git -C "$G" init -q -b main
printf 'a\nb\nc\n' > "$G/base.txt"; printf 'l0\n' > "$G/package-lock.json"; gco 2026-10-01T10:00:00+01:00 init
# a squash commit that adds and deletes: base.txt loses b and gains X and Y (+2 -1), f1.txt gains 2: 5 lines
printf 'a\nX\nY\nc\n' > "$G/base.txt"; lines f1.txt 2; gco 2026-11-02T10:00:00+01:00 "feat: both (#1)"
# a merge: its diff to the first parent is side.txt (+4) and base.txt losing a (-1): 5 lines
git -C "$G" checkout -q -b side
printf 'X\nY\nc\n' > "$G/base.txt"; lines side.txt 4; gco 2026-11-04T10:00:00+01:00 "side work"
git -C "$G" checkout -q main
GIT_AUTHOR_DATE=2026-11-05T10:00:00+01:00 GIT_COMMITTER_DATE=2026-11-05T10:00:00+01:00 \
  git -C "$G" merge -q --no-ff -m "Merge pull request #2 from o/feat/merge" side
# a binary file (0), an npm lockfile (+10) and a text file (+3): 13; a binary file alone: 0
printf '\000\001\002\003' > "$G/bin.dat"; lines package-lock.json 10; lines t.txt 3; gco 2026-11-06T10:00:00+01:00 "chore: mixed (#3)"
printf '\000\001\002\003' > "$G/bin2.dat"; gco 2026-11-07T10:00:00+01:00 "chore: bin (#4)"
# one branch name, two commits (3 and 7 lines), each named by its job's merge_sha
lines n.txt 3; gco 2026-11-02T12:00:00+01:00 "feat: near one (#5)"; N1="$(sha)"
lines n2.txt 7; gco 2026-11-07T12:00:00+01:00 "feat: near two (#6)"; N2="$(sha)"
# a reused branch name without merge_sha: two commits (2 and 6 lines) of two jobs, named by the jobs' titles
lines r.txt 2; gco 2026-11-03T10:00:00+01:00 "feat: reuse one (#7)"; RE1="$(sha)"
lines r2.txt 6; gco 2026-11-12T10:00:00+01:00 "feat: reuse two (#8)"
printf 'worktree=/w/ml-r1\nbranch=feat/re\ntype=feat\ndescription=reuse one\n' > "$S12/repos/ml/done/1-feat-re.job"
printf 'worktree=/w/ml-r2\nbranch=feat/re\ntype=feat\ndescription=reuse two\n' > "$S12/repos/ml/done/2-feat-re.job"
printf 'worktree=/w/ml-b\nbranch=feat/both\ntype=feat\ndescription=both\n' > "$S12/repos/ml/done/3-feat-both.job"
printf 'worktree=/w/ml-m\nbranch=chore/mixed\ntype=chore\ndescription=mixed\n' > "$S12/repos/ml/done/4-chore-mixed.job"
printf 'worktree=/w/ml-i\nbranch=chore/bin\ntype=chore\ndescription=bin\n' > "$S12/repos/ml/done/5-chore-bin.job"
printf 'worktree=/w/ml-l\nbranch=feat/lonely\ntype=feat\ndescription=lonely\n' > "$S12/repos/other/done/1-feat-lonely.job"
# feat/ms: a free commit M1 (2 lines) nearer to a job's end than the commit named by its merge_sha (M2, 5 lines)
lines ms1.txt 2; gco 2026-11-01T12:00:00+01:00 "feat: ms one (#10)"
lines ms2.txt 5; gco 2026-11-20T10:00:00+01:00 "feat: ms two (#11)"; M2="$(sha)"
# feat/one: one commit (4 lines) for a job with a shortened merge_sha, and a job without one
lines o1.txt 4; gco 2026-11-09T10:00:00+01:00 "feat: one (#12)"; O1="$(sha)"
# feat/um: a commit (3 lines) for a merged job, with a job that isn't merged nearer to it
lines um.txt 3; gco 2026-11-09T11:00:00+01:00 "feat: um (#13)"
printf 'worktree=/w/ml-ms\nbranch=feat/ms\ntype=feat\ndescription=ms one\n' > "$S12/repos/ml/done/6-feat-ms.job"
printf 'worktree=/w/ml-on\nbranch=feat/one\ntype=feat\ndescription=one\n' > "$S12/repos/ml/done/8-feat-one.job"
printf 'worktree=/w/ml-um\nbranch=feat/um\ntype=feat\ndescription=um\n' > "$S12/repos/ml/done/7-feat-um.job"
# a commit on a side branch, not on main yet: its job's merge_sha is not on main
git -C "$G" checkout -q -b later
lines l.txt 4; gco 2026-11-15T10:00:00+01:00 "feat: late (#9)"; LATE="$(sha)"
git -C "$G" checkout -q main
# the other repo has the commit of feat/lonely; the job of the same branch name in ml has none
G_SAVE="$G"; G="$GO"; git -C "$G" init -q -b main; gc 2026-11-01T10:00:00+01:00 "init" a.txt; gc 2026-11-08T10:00:00+01:00 "feat: lonely (#1)" l.txt; G="$G_SAVE"
# mev <job> <repo> <branch> <time> [merge_sha]
mev() { printf '{"v":1,"ts":"%s","event":"merged","repo":"%s","branch":"%s","job_id":"%s"%s}\n' "$4" "$2" "$3" "$1" "${5:+,\"merge_sha\":\"$5\"}"; }
{ mev m-both ml feat/both 2026-11-08T10:00:00.000Z; mev m-merge ml feat/merge 2026-11-08T10:00:00.000Z
  mev m-mixed ml chore/mixed 2026-11-08T10:00:00.000Z; mev m-bin ml chore/bin 2026-11-08T10:00:00.000Z
  mev m-near1 ml feat/near 2026-11-08T10:00:00.000Z "$N1"; mev m-near2 ml feat/near 2026-11-07T13:00:00.000Z "$N2"
  mev m-re1 ml feat/re 2026-11-03T11:00:00.000Z; mev m-re2 ml feat/re 2026-11-12T11:00:00.000Z
  mev m-ghost ml feat/near 2026-11-15T12:00:00.000Z "$LATE"; mev m-nocommit ml feat/nocommit 2026-11-08T10:00:00.000Z
  mev m-lonely-ml ml feat/lonely 2026-11-08T10:00:00.000Z; mev m-lonely-other other feat/lonely 2026-11-08T10:00:00.000Z
  printf '{"v":1,"ts":"2026-11-08T10:00:00.000Z","event":"job_ready","repo":"ml","branch":"feat/ready","job_id":"j-ready"}\n'
  mev m-ms1 ml feat/ms 2026-11-02T10:00:00.000Z "$M2"
  mev m-ghost2 ml feat/ms 2026-11-01T13:00:00.000Z ffffffffffffffffffffffffffffffffffffffff
  mev m-o1 ml feat/one 2026-11-09T09:00:00.000Z "${O1:0:10}"; mev m-o2 ml feat/one 2026-11-09T10:00:00.000Z
  printf '{"v":1,"ts":"2026-11-09T10:00:00.000Z","event":"job_ready","repo":"ml","branch":"feat/um","job_id":"j-um-ready"}\n'
  mev m-um ml feat/um 2026-11-09T12:00:00.000Z
} > "$S12/events.jsonl"
out="$(PR_QUEUE_DIR="$S12" ingest "$DB12")"
Q12() { DB2="$DB12" q "$1"; }
ML() { Q12 "SELECT group_concat(job_id || ':' || repo || ':' || lines, ' ') FROM (SELECT * FROM merged_lines ORDER BY job_id)"; }
assert "A1, A2, A3, A5, A6: each merged job's additions + deletions: a squash commit (5), a merge (5), binary + lockfile + text (13), binary only (0, a row), merge_sha beats a nearer commit (3 and 7), a reused branch name (2 and 6); merge_sha beats a free nearer commit (5), a shortened merge_sha (4), and a commit a merge_sha job has isn't used for another job (m-o2 has no row), an unmerged job nearer doesn't take it (3); none for a missing commit, a ghost sha or another repo's commit" \
  test "$(ML)" = "m-bin:ml:0 m-both:ml:5 m-lonely-other:other:1 m-merge:ml:5 m-mixed:ml:13 m-ms1:ml:5 m-near1:ml:3 m-near2:ml:7 m-o1:ml:4 m-re1:ml:2 m-re2:ml:6 m-um:ml:3"
assert "A6: a job that isn't merged has no row" test "$(Q12 "SELECT COUNT(*) FROM merged_lines WHERE job_id IN ('j-ready', 'j-um-ready', 'm-o2')")" -eq 0
assert "A4: a merge_sha that isn't on main: no row, though a free older commit of its branch (feat/ms) is nearer" \
  test "$(Q12 "SELECT COUNT(*) FROM merged_lines WHERE job_id IN ('m-ghost', 'm-ghost2')")" -eq 0
BEFORE="$(ML)"
PR_QUEUE_DIR="$S12" ingest "$DB12" >/dev/null
assert "A7: ingesting again: the same rows" test "$(ML)" = "$BEFORE"
mkdir -p "$TMP/numstub"
# shellcheck disable=SC2016  # the stub's own $a and $@, not this script's
printf '#!/usr/bin/env bash\nfor a; do [ "$a" = --numstat ] && exit 1; done\nexec %q "$@"\n' "$(command -v git)" > "$TMP/numstub/git"
chmod +x "$TMP/numstub/git"
MC="$(Q12 "SELECT COUNT(*) FROM main_commits")"
git -C "$G" commit -q --allow-empty -m "only in git" && git -C "$G" update-ref refs/remotes/origin/main HEAD
out="$(PATH="$TMP/numstub:$PATH" PR_QUEUE_DIR="$S12" ingest "$DB12")"; rc=$?
assert "A7: git fails on --numstat: exit 0" test "$rc" -eq 0
assert_contains "A7: no repo read" "$out" "git: 0 main commits and 0 rule changes from 0 repos"
assert "A7: the repo keeps its merged_lines and main_commits rows" test "$(ML):$(Q12 "SELECT COUNT(*) FROM main_commits")" = "$BEFORE:$MC"
git -C "$G" update-ref -d refs/remotes/origin/main; git -C "$G" reset -q --hard HEAD~1
# A4: the ghost's commit gets on main: its row is there after the next ingest
git -C "$G" merge -q --ff-only later
PR_QUEUE_DIR="$S12" ingest "$DB12" >/dev/null
assert "A4: once its merge_sha is on main, the job has its commit's lines" \
  test "$(Q12 "SELECT lines FROM merged_lines WHERE job_id = 'm-ghost'")" = 4
assert "A4: and the other rows are as before" test "$(Q12 "SELECT COUNT(*) FROM merged_lines")" -eq 13
# A5: with only the first reused commit on main, only its nearer job has a row
git -C "$G" update-ref refs/remotes/origin/main "$RE1"
PR_QUEUE_DIR="$S12" ingest "$DB12" >/dev/null
assert "A5: one of the two commits on main: the nearer job has it, the other none" \
  test "$(Q12 "SELECT group_concat(job_id || ':' || lines, ' ') FROM merged_lines WHERE job_id LIKE 'm-re%' ORDER BY job_id")" = "m-re1:2"
git -C "$G" update-ref -d refs/remotes/origin/main
# A8: a version 8 db without the table: one ingest fills it, the version stays 8
Q12 "DROP TABLE merged_lines" >/dev/null
PR_QUEUE_DIR="$S12" ingest "$DB12" >/dev/null
assert "A8: the table is back and filled (13 rows), the version is 8" \
  test "$(Q12 "SELECT (SELECT COUNT(*) FROM merged_lines) || ':' || (SELECT group_concat(version) FROM schema_version)")" = "13:8"

echo "-- git: merged jobs' lines, match edge cases"
S13="$TMP/state13"; G="$TMP/g/me"; DB13="$TMP/out/thirteen.db"
mkdir -p "$S13/reviews" "$S13/repos/me/done" "$G"
echo "$G" > "$S13/repos/me/checkout"
git -C "$G" init -q -b main
gc 2026-10-01T10:00:00+01:00 "init" base.txt
# feat/two: one commit (2 lines) between two jobs without merge_sha: a-far ended long after, b-near right after it
printf 'a\nb\n' > "$G/two.txt"; gco 2026-11-10T10:00:00+01:00 "feat: two (#1)"
# two commits named by a 6-character and a 7-character merge_sha (the 7-character one in upper case, with spaces)
printf 'a\nb\nc\n' > "$G/s6.txt"; gco 2026-11-11T10:00:00+01:00 "feat: s6 (#2)"; S6="$(sha)"
printf 'a\nb\nc\nd\n' > "$G/s7.txt"; gco 2026-11-12T10:00:00+01:00 "feat: s7 (#3)"; S7="$(sha)"
# feat/bad: a merged event whose time can't be read, so the job has no end time: it takes its branch's commit
printf 'a\n' > "$G/bad.txt"; gco 2026-11-13T10:00:00+01:00 "feat: bad (#4)"
# feat/pair: a job with two free commits of its branch (2 and 5 lines): it takes the nearer one only
printf 'a\nb\n' > "$G/p1.txt"; gco 2026-11-14T10:00:00+01:00 "feat: pair one (#5)"
printf 'a\nb\nc\nd\ne\n' > "$G/p2.txt"; gco 2026-11-20T10:00:00+01:00 "feat: pair two (#6)"
printf 'worktree=/w/me-p1\nbranch=feat/pair\ntype=feat\ndescription=pair one\n' > "$S13/repos/me/done/3-feat-pair.job"
printf 'worktree=/w/me-p2\nbranch=feat/pair\ntype=feat\ndescription=pair two\n' > "$S13/repos/me/done/4-feat-pair.job"
# feat/rank: one commit (3 lines), a job with an unreadable time (earlier id) and a job with a readable one
printf 'a\nb\nc\n' > "$G/rk.txt"; gco 2026-11-15T10:00:00+01:00 "feat: rank (#7)"
printf 'worktree=/w/me-rk\nbranch=feat/rank\ntype=feat\ndescription=rank\n' > "$S13/repos/me/done/5-feat-rank.job"
printf 'worktree=/w/me-t\nbranch=feat/two\ntype=feat\ndescription=two\n' > "$S13/repos/me/done/1-feat-two.job"
printf 'worktree=/w/me-b\nbranch=feat/bad\ntype=feat\ndescription=bad\n' > "$S13/repos/me/done/2-feat-bad.job"
{ mev a-far me feat/two 2026-11-30T10:00:00.000Z; mev b-near me feat/two 2026-11-10T11:00:00.000Z
  mev c-s6 me feat/s6 2026-11-11T11:00:00.000Z "${S6:0:6}"
  mev c-s7 me feat/s7 2026-11-12T11:00:00.000Z "  $(echo "${S7:0:7}" | tr a-f A-F)  "
  mev d-bad me feat/bad "not a time"
  mev e-pair me feat/pair 2026-11-14T11:00:00.000Z
  mev f-badrank me feat/rank "not a time"; mev g-okrank me feat/rank 2026-11-30T10:00:00.000Z
} > "$S13/events.jsonl"
out="$(PR_QUEUE_DIR="$S13" ingest "$DB13")"; rc=$?
assert "A5: an unreadable merged time: ingest exits 0" test "$rc" -eq 0
assert "A5, A4: the nearer job (b-near, the later id) has the commit, not a-far; 6 merge_sha characters: no row; 7 in upper case with spaces: the commit; an unreadable end time: the branch's commit (not before a job with a readable one); a job with two free commits: the nearer only" \
  test "$(DB2="$DB13" q "SELECT group_concat(job_id || ':' || lines, ' ') FROM (SELECT * FROM merged_lines ORDER BY job_id)")" = "b-near:2 c-s7:4 d-bad:1 e-pair:2 g-okrank:3"
# a commit only on origin/main, with the local main behind it: its lines are read from the same ref
git -C "$G" checkout -q -b ahead; printf 'a\nb\nc\nd\ne\nf\ng\n' > "$G/ah.txt"; gco 2026-11-16T10:00:00+01:00 "feat: ahead (#8)"; AH="$(sha)"
git -C "$G" checkout -q main; git -C "$G" update-ref refs/remotes/origin/main "$AH"
mev h-ahead me feat/ahead 2026-11-16T11:00:00.000Z "$AH" >> "$S13/events.jsonl"
PR_QUEUE_DIR="$S13" ingest "$DB13" >/dev/null
assert "A1: a commit only on origin/main (local main behind): its lines (7), not 0" \
  test "$(DB2="$DB13" q "SELECT lines FROM merged_lines WHERE job_id = 'h-ahead'")" = 7

echo "-- flaky CI checks"
S10="$TMP/state10"; mkdir -p "$S10/reviews"
# ck <ts> <event> <job> <branch> <sha> [<result>]
ck() { printf '{"v":1,"ts":"%s","event":"%s","repo":"%s","branch":"%s","job_id":"%s","sha":"%s"%s}\n' \
  "$1" "$2" "${CKREPO:-app}" "$4" "$3" "$5" "${6:+,\"result\":\"$6\"}"; }
{ ck 2026-11-10T10:00:00.000Z job_queued a1 feat/a qa
  ck 2026-11-10T10:10:00.000Z checks_finished a1 feat/a m1 fail
  ck 2026-11-10T11:00:00.000Z job_queued a2 feat/a qa
  ck 2026-11-10T11:10:00.000Z checks_finished a2 feat/a m2 pass
  ck 2026-11-10T10:00:00.000Z job_queued b1 feat/b qb
  ck 2026-11-10T10:10:00.000Z checks_finished b1 feat/b b1 fail
  ck 2026-11-10T11:00:00.000Z job_queued b2 feat/b qb2
  ck 2026-11-10T11:10:00.000Z checks_finished b2 feat/b b2 pass
  # Another repo's job of the same branch, queued at the same commit, passes on the same sha: not feat/b's pass.
  CKREPO=other ck 2026-11-10T10:30:00.000Z job_queued o1 feat/b qb
  CKREPO=other ck 2026-11-10T10:40:00.000Z checks_finished o1 feat/b b1 pass
  ck 2026-11-10T10:10:00.000Z checks_finished c1 feat/c c1 fail
  ck 2026-11-10T10:20:00.000Z checks_finished c2 feat/c c1 pass
  ck 2026-11-10T10:00:00.000Z checks_finished d1 feat/d d1 pass
  ck 2026-11-10T10:30:00.000Z checks_finished d2 feat/d d1 fail
  ck 2026-11-10T10:40:00.000Z checks_finished d3 feat/d d1 timeout
} > "$S10/events.jsonl"
PR_QUEUE_DIR="$S10" ingest "$TMP/out/ten.db" >/dev/null
assert_contains "flaky: passed later on the same sha, or queued again at the same commit; not after new commits, nor a pass before, nor another repo's" \
  "$(DB2="$TMP/out/ten.db" q "SELECT group_concat(branch || ':' || ifnull(passed_at, '-'), ' ') FROM (SELECT * FROM v_flaky_checks ORDER BY branch)")" \
  "feat/a:2026-11-10T11:10:00.000Z feat/b:- feat/c:2026-11-10T10:20:00.000Z feat/d:-"
assert "checks: only pass and fail" test "$(DB2="$TMP/out/ten.db" q "SELECT COUNT(*) FROM checks")" -eq 9

echo "-- the last ingest's time"
before="$(date -u +%Y-%m-%dT%H:%M:%S)"
PR_QUEUE_DIR="$S10" ingest "$TMP/out/ten.db" >/dev/null
got="$(DB2="$TMP/out/ten.db" q "SELECT value FROM meta WHERE key = 'last_ingest'")"
assert "meta's last_ingest: UTC ISO with ms" python3 -I -c 'import re, sys; sys.exit(not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", sys.argv[1]))' "$got"
assert "and it is this run's time" test "${got:0:19}" '>' "$before" -o "${got:0:19}" = "$before"

echo "-- 24a: an agent's own test review, saved as -tests-agent.md, next to the queue's of the same commit"
# The name alone (no title line) gives its kind and commit; both rows are kept, each with its run_by.
S24="$TMP/q24"; mkdir -p "$S24/reviews"
printf 'Verdict: needs changes\n' > "$S24/reviews/feat-ag-666666666666-tests-agent.md"
printf '{"v":1,"file":"feat-ag-666666666666-tests-agent.md","cost_usd":0.2,"by":"agent"}\n' > "$S24/reviews/feat-ag-666666666666-tests-agent.json"
printf 'Verdict: needs changes\n' > "$S24/reviews/feat-ag-666666666666-tests.md"
printf '{"v":1,"file":"feat-ag-666666666666-tests.md","cost_usd":0.3,"by":"queue"}\n' > "$S24/reviews/feat-ag-666666666666-tests.json"
PR_QUEUE_DIR="$S24" REVIEW_DIR='' ingest "$TMP/out/24a.db" >/dev/null
assert_contains "24a: both test reviews of the commit, each by its runner" \
  "$(DB2="$TMP/out/24a.db" q "SELECT id, kind, sha, run_by, cost_usd FROM reviews ORDER BY id")" \
  "feat-ag-666666666666-tests-agent.md|tests|666666666666|agent|0.2
feat-ag-666666666666-tests.md|tests|666666666666|queue|0.3"

echo "-- review times from the job logs, not a reset mtime"
SL="$TMP/state-logtimes"; RL="$SL/reviews"; DBL="$TMP/out/times.db"
mkdir -p "$RL" "$SL/repos/one/logs/feat" "$SL/logs/feat"
# shellcheck disable=SC2016  # literal dollar signs, not expansions
{ printf '# Review of feat/t at dddddddddddd (/code-review medium, cost $0.40, 60 s)\nVerdict: needs changes\n' > "$RL/feat-t-dddddddddddd-medium.md"
  printf '# Test review of feat/t at dddddddddddd (cost $0.30, 30 s)\nVerdict: needs changes\n' > "$RL/feat-t-dddddddddddd-tests.md"
  printf '# Judgement of feat/t at dddddddddddd (cost $0.10, 10 s)\nVerdict: needs changes\n' > "$RL/feat-t-dddddddddddd-judge.md"
  printf '# Review of feat/u at eeeeeeeeeeee (/code-review medium, cost $0.40, 120 s)\nVerdict: needs changes\n' > "$RL/feat-u-eeeeeeeeeeee-medium.md"
  printf '# Judgement of feat/u at eeeeeeeeeeee (cost $0.10, 10 s)\nVerdict: needs changes\n' > "$RL/feat-u-eeeeeeeeeeee-judge.md"
  printf '# Review of feat/v at ffffffffffff (/code-review medium, cost $0.40, 60 s)\nVerdict: ready\n' > "$RL/feat-v-ffffffffffff-medium.md"
  printf '# Judgement of feat/w at 999999999999 (cost $0.10, 10 s)\nVerdict: ready\n' > "$RL/feat-w-999999999999-judge.md"
  printf '# Test review of feat/s at 888888888888 (cost $0.30, 30 s)\nVerdict: ready\n' > "$RL/feat-s-888888888888-tests.md"; }
printf '{"v":1,"kind":"tests","file":"feat-s-888888888888-tests.md","cost_usd":0.3,"finished":"2026-05-03T08:00:00.000Z"}\n' \
  > "$RL/feat-s-888888888888-tests.json"
# The review folder was copied: every .md has the copy's mtime.
# A second judge of feat/u's commit (its header names the branch), one no log names: it takes the code review's
# log time, not the logged judge's later one.
# shellcheck disable=SC2016  # literal dollar signs, not expansions
{ printf '# Judgement of feat/u at eeeeeeeeeeee (cost $0.10, 10 s)\nVerdict: ready\n' > "$RL/feat-u2-eeeeeeeeeeee-judge.md"
  printf '# Judgement of feat/u at eeeeeeeeeeee (cost $0.10, 10 s)\nVerdict: ready\n' > "$RL/feat-u3-eeeeeeeeeeee-judge.md"; }
# feat/g's commit: a code review (60 s) that sorts first by id but finishes later than its test review (30 s),
# a logged judge that ran longest (200 s), and a judge no log names.
# shellcheck disable=SC2016  # literal dollar signs, not expansions
{ printf '# Review of feat/g at aaaaaaaaaaaa (/code-review medium, cost $0.40, 60 s)\nVerdict: needs changes\n' > "$RL/feat-g-aaaaaaaaaaaa-medium.md"
  printf '# Test review of feat/g at aaaaaaaaaaaa (cost $0.30, 30 s)\nVerdict: needs changes\n' > "$RL/feat-g-aaaaaaaaaaaa-tests.md"
  printf '# Judgement of feat/g at aaaaaaaaaaaa (cost $0.10, 200 s)\nVerdict: needs changes\n' > "$RL/feat-g-aaaaaaaaaaaa-judge.md"
  printf '# Judgement of feat/g at aaaaaaaaaaaa (cost $0.10, 10 s)\nVerdict: ready\n' > "$RL/feat-g2-aaaaaaaaaaaa-judge.md"; }
touch -d '2026-12-07 22:31:46' "$RL"/*.md
# feat/t's test review ran in two rounds at the same commit: the file is the second's.
cat > "$SL/repos/one/logs/feat/t.log" <<EOF
== 2026-05-01 10:00:00 feat/t
(saved to $RL/feat-t-dddddddddddd-medium.md)
(saved to $RL/feat-t-dddddddddddd-tests.md)
== 2026-05-01 11:00:00 feat/t
(saved to $RL/feat-t-dddddddddddd-tests.md)
(saved to $RL/feat-s-888888888888-tests.md)
EOF
# The old single queue's logs/: the judge, and feat/u's review; feat/v's line comes before any round.
cat > "$SL/logs/feat/u.log" <<EOF
(saved to $RL/feat-v-ffffffffffff-medium.md)
== 2026-05-01 12:00:00 feat/t
(saved to $RL/feat-t-dddddddddddd-judge.md)
== 2026-05-02 09:00:00 feat/u
(saved to $RL/feat-u-eeeeeeeeeeee-medium.md)
== 2026-05-02 15:00:00 feat/u
(saved to $RL/feat-u2-eeeeeeeeeeee-judge.md)
== 2026-05-04 13:00:00 feat/g
(saved to $RL/feat-g-aaaaaaaaaaaa-tests.md)
== 2026-05-04 14:00:00 feat/g
(saved to $RL/feat-g-aaaaaaaaaaaa-medium.md)
== 2026-05-04 15:00:00 feat/g
(saved to $RL/feat-g-aaaaaaaaaaaa-judge.md)
EOF
PR_QUEUE_DIR="$SL" ingest "$DBL" >/dev/null
FT="SELECT finished FROM reviews WHERE id"
QL() { DB2="$DBL" q "$1"; }
assert "a review in a job log: its round's start plus its duration" \
  test "$(QL "$FT = 'feat-t-dddddddddddd-medium.md'")" = 2026-05-01T10:01:00.000Z
assert "saved in two rounds: the last round's" test "$(QL "$FT = 'feat-t-dddddddddddd-tests.md'")" = 2026-05-01T11:00:30.000Z
assert "a judge in a log: plus the longest code or test review of its commit" \
  test "$(QL "$FT = 'feat-t-dddddddddddd-judge.md'")" = 2026-05-01T12:01:10.000Z
assert "a judge no log names: the latest review of its commit" \
  test "$(QL "$FT = 'feat-u-eeeeeeeeeeee-judge.md'")" = 2026-05-02T09:02:00.000Z
assert "a logged judge: its own log time" test "$(QL "$FT = 'feat-u2-eeeeeeeeeeee-judge.md'")" = 2026-05-02T15:02:10.000Z
assert "a judge no log names: not another judge's later log time" \
  test "$(QL "$FT = 'feat-u3-eeeeeeeeeeee-judge.md'")" = 2026-05-02T09:02:00.000Z
assert "a logged judge longer than the reviews: its own duration plus only the longest code or test review" \
  test "$(QL "$FT = 'feat-g-aaaaaaaaaaaa-judge.md'")" = 2026-05-04T15:04:20.000Z
assert "a judge no log names: the latest log time of its commit's reviews, not the first by id" \
  test "$(QL "$FT = 'feat-g2-aaaaaaaaaaaa-judge.md'")" = 2026-05-04T14:01:00.000Z
assert "a judge with no log and no logged review of its commit: its mtime" \
  test "$(QL "$FT = 'feat-w-999999999999-judge.md'")" = 2026-12-07T22:31:46.000Z
assert "a saved line before any round: its mtime" test "$(QL "$FT = 'feat-v-ffffffffffff-medium.md'")" = 2026-12-07T22:31:46.000Z
assert "a sidecar's finished wins over the log" test "$(QL "$FT = 'feat-s-888888888888-tests.md'")" = 2026-05-03T08:00:00.000Z
touch -d '2026-12-08 00:00:00' "$RL/feat-t-dddddddddddd-medium.md"
PR_QUEUE_DIR="$SL" ingest "$DBL" >/dev/null
assert "a .md read again keeps its log time" test "$(QL "$FT = 'feat-t-dddddddddddd-medium.md'")" = 2026-05-01T10:01:00.000Z
assert "ingesting again changes no time" test "$(QL "SELECT group_concat(finished, ' ') FROM (SELECT finished FROM reviews ORDER BY id)")" \
  = "2026-05-04T15:04:20.000Z 2026-05-04T14:01:00.000Z 2026-05-04T13:00:30.000Z 2026-05-04T14:01:00.000Z 2026-05-03T08:00:00.000Z 2026-05-01T12:01:10.000Z 2026-05-01T10:01:00.000Z 2026-05-01T11:00:30.000Z 2026-05-02T09:02:00.000Z 2026-05-02T09:02:00.000Z 2026-05-02T15:02:10.000Z 2026-05-02T09:02:00.000Z 2026-12-07T22:31:46.000Z 2026-12-07T22:31:46.000Z"

echo "-- the queue contract: unknown events and unknown fields are ignored (scripts/queue/stats-contract.md)"
# cstate <name>: a fresh queue state folder, printed. cdump <state>: ingests it into its own db and prints the rows of
# jobs, checks, reviews and findings, sorted (no event table, no times that come from the files' mtimes).
cstate() { local d="$TMP/c-$1"; rm -rf "$d"; mkdir -p "$d/reviews" "$d/repos/app"; echo "$d"; }
cdump() {
  PR_QUEUE_DIR="$1" ingest "$1/c.db" >/dev/null
  python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
for t in ("jobs", "checks", "reviews", "findings"):
    for r in sorted(repr(r) for r in c.execute("SELECT * FROM " + t)):
        print(t, r)' "$1/c.db"
}
# cbuild <state> <extra event fields> <extra sidecar fields> <unknown events: 1 or 0>: one merged job with a review.
# The extras are JSON text after a comma, or empty.
# shellcheck disable=SC2016  # the review text is literal
cbuild() {
  local d="$1" x="$2" sx="$3"
  printf '# Review of feat/a at 111111111111 (/code-review medium, cost $0.56, 87 s)\n\n1. **important**, `src/a.js:10`\n   - **Summary:** synthetic.\n\nVerdict: ready\n' \
    > "$d/reviews/feat-a-111111111111-medium.md"
  printf '{"v":1,"kind":"code","branch":"feat/a","sha":"111111111111","level":"medium","tests_skipped":false,"file":"feat-a-111111111111-medium.md","session_id":"s1","cost_usd":0.5,"duration_ms":1000,"num_turns":3,"verdict":"ready","by":"queue","usage":{"input_tokens":1,"output_tokens":2},"finished":"2026-02-01T10:05:00.000Z"%s}\n' "$sx" \
    > "$d/reviews/feat-a-111111111111-medium.json"
  { ev 2026-02-01T10:00:00.000Z job_queued 100-feat-a '"review":"medium","tests":"on"'"$x"
    ev 2026-02-01T10:05:00.000Z review_finished 100-feat-a '"kind":"code","review_file":"feat-a-111111111111-medium.md"'"$x"
    ev 2026-02-01T10:10:00.000Z checks_finished 100-feat-a '"result":"pass"'
    ev 2026-02-01T10:20:00.000Z merged 100-feat-a '"pr":5,"merge_sha":"abc"'"$x"
  } > "$d/events.jsonl"
}
EXTRA=',"x_str":"s","x_list":[1,"a",{"k":2}],"x_obj":{"k":{"n":[1,2]}}'
S="$(cstate base)"; cbuild "$S" "" ""; BASE="$(cdump "$S")"
for t in jobs checks reviews findings; do
  assert "contract baseline: has a $t row" grep -q "^$t (" <<<"$BASE"
done
assert_contains "contract baseline: the job merged" "$BASE" "'merged'"

# A9: an unknown event of a queued job (with fields) changes no row, and is kept.
S="$(cstate unk)"; cbuild "$S" "" ""
ev 2026-02-01T10:07:00.000Z brand_new 100-feat-a '"result":"pass","review_file":"feat-a-111111111111-medium.md","reason":"x"' >> "$S/events.jsonl"
assert "unknown event of a job: the jobs, checks, reviews and findings rows are the same" test "$(cdump "$S")" = "$BASE"
assert "unknown event of a job: kept in events_raw" test "$(DB2="$S/c.db" q "SELECT count(*) FROM events_raw WHERE event = 'brand_new'")" = 1

# A10: an unknown event with a job_id of its own, before the first job_queued: no job, no round.
S="$(cstate unkjob)"; cbuild "$S" "" ""
{ ev 2026-02-01T09:00:00.000Z brand_new zz-own; cat "$S/events.jsonl"; } > "$S/e2" && mv "$S/e2" "$S/events.jsonl"
PR_QUEUE_DIR="$S" ingest "$S/c.db" >/dev/null
assert "unknown event with its own job_id: no jobs row" test "$(DB2="$S/c.db" q "SELECT count(*) FROM jobs WHERE job_id = 'zz-own'")" = 0
assert "unknown event with its own job_id: the real job is round 1" test "$(DB2="$S/c.db" q "SELECT round FROM jobs WHERE job_id = '100-feat-a'")" = 1
assert "unknown event with its own job_id: one job" test "$(DB2="$S/c.db" q "SELECT count(*) FROM jobs")" = 1

# A11: an unknown event older than a results.log line doesn't cut the line off.
S="$(cstate unklog)"
ev 2026-01-01T10:00:00.000Z brand_new zz-old > "$S/events.jsonl"
ev 2026-02-01T10:00:00.000Z job_queued 100-feat-a >> "$S/events.jsonl"
echo "2026-01-01 12:00:00 MERGED feat/a: #5 as abc1234" > "$S/repos/app/results.log"
PR_QUEUE_DIR="$S" ingest "$S/c.db" >/dev/null
assert "unknown event before a results.log line: the line still makes a job" \
  test "$(DB2="$S/c.db" q "SELECT count(*) FROM jobs WHERE source = 'results' AND outcome = 'merged'")" = 1

# A12: each of the 14 events alone makes its job's row (names written out here, not taken from KNOWN_EVENTS).
S="$(cstate known)"; : > "$S/events.jsonl"; n=0
for e in job_queued job_started main_merged review_started review_finished escalated e2e_waiting e2e_started e2e_finished \
         pr_opened checks_finished job_ready merged job_failed; do
  n=$((n + 1)); ev 2026-03-01T10:00:00.000Z "$e" "j$n-$e" >> "$S/events.jsonl"
done
PR_QUEUE_DIR="$S" ingest "$S/c.db" >/dev/null
assert "14 known events: 14 jobs" test "$(DB2="$S/c.db" q "SELECT count(*) FROM jobs")" = 14
for e in job_queued job_started main_merged review_started review_finished escalated e2e_waiting e2e_started e2e_finished \
         pr_opened checks_finished job_ready merged job_failed; do
  assert "known event $e makes a jobs row" test "$(DB2="$S/c.db" q "SELECT count(*) FROM jobs WHERE job_id LIKE 'j%-$e'")" = 1
done

# A13: unknown fields in events (a string, a list, an object) change no row.
S="$(cstate xfield)"; cbuild "$S" "$EXTRA" ""
assert "unknown event fields: the same rows" test "$(cdump "$S")" = "$BASE"

# A14: unknown fields in a review sidecar change no row; a brief sidecar's session id is still found.
S="$(cstate xside)"; cbuild "$S" "" "$EXTRA"
assert "unknown sidecar fields: the same rows" test "$(cdump "$S")" = "$BASE"
mkdir -p "$S/briefs"
printf '{"v":1,"kind":"plan","session_id":"s-plan"%s}\n' "$EXTRA" > "$S/briefs/app-abc-1.json"
assert "unknown brief sidecar fields: plan_sessions still finds the session" \
  test "$(unset BRIEF_DIR; py "print(sorted(s.plan_sessions('$S')))" 2>&1)" = "['s-plan']"

echo "-- no bytecode in the checkout"
# Run as a script and imported (the py helper), stats.py leaves no __pycache__ next to it.
assert "no __pycache__ in scripts/" test -z "$(find "$ROOT/scripts" -name __pycache__)"

finish
