# shellcheck shell=bash
# shellcheck disable=SC2016  # the backticks in the stats contract's texts are meant literally
# Tests for pr-queue.sh when Claude itself fails a review or the judge: a usage limit or a login error stops the
# repo's queue (the job back in queue/, the runner's message and exit code, the other review stopped, the "stopped"
# marker, a job queued again meanwhile), any other error fails the job, and what status, wait, the next run and
# another repo's runner make of a stop. The shared setup is in tests/pr_queue_lib.sh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
unset PR_QUEUE_WAIT_NO_RUNNER   # 120 s: a wait that ends sooner ended for another reason
export PR_QUEUE_WAIT_MAX=60     # a wait that a failing test leaves behind still ends
QS="$ROOT/scripts/queue/pr-queue.sh"

LIMIT="You've hit your 5-hour limit · resets 7:40pm (Europe/Prague)"
LOGIN="Failed to authenticate: OAuth session expired and could not be refreshed"
# error_json <text> [status]: what claude -p prints for an API error.
error_json() {
  python3 -I -c 'import json, sys
print(json.dumps({"type": "result", "subtype": "success", "is_error": True, "result": sys.argv[1],
                  "api_error_status": int(sys.argv[2]) if sys.argv[2] else None, "session_id": "s-1"}))' "$1" "$2"
}
error_json "$LIMIT" 429 > "$TMP/limit.json"; error_json "$LOGIN" "" > "$TMP/login.json"
printf 'What it does.\n\nNot proven: none\n' > "$TMP/body.md"; echo "A made-up brief." > "$TMP/brief.md"

# sleep: runs $TQ/on_sleep once, at the next sleep (it may write the next hook).
REAL_SLEEP="$(command -v sleep)"
cat > "$TQ/bin/sleep" <<EOF
#!/usr/bin/env bash
if [ -f "$TQ/on_sleep" ]; then mv "$TQ/on_sleep" "$TQ/on_sleep.ran"; bash "$TQ/on_sleep.ran"; fi
exec "$REAL_SLEEP" "\$@"
EOF
chmod +x "$TQ/bin/sleep"

# fresh: an empty queue for R's repo, and the stubs as they were.
fresh() { reset_pr; rm -rf "$RQ" "$TQ/hung" "$TQ/on_sleep" "$TQ/on_sleep.ran"; }
# is <name> <got> <want>: the whole text.
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       want: %s\n       got:  %s\n' "$3" "$2"; fi; }
# snap: the names and contents of the files in queue/.
snap() { (cd "$RQ/queue" && cksum -- *); }
# msg_of <limit|login> <branch> [text]: the runner's message, from "stopped by" (the job is back in the queue).
msg_of() {
  local back="The job is back in the queue"
  if [ -n "$NEWER" ]; then back="A newer job of the branch is in the queue"; fi
  case "$1" in
    limit) echo "stopped by a Claude usage limit while reviewing $2: ${3:-$LIMIT}. $back. Wait for the reset, then start pr-queue.sh run again" ;;
    login) echo "stopped by a Claude login error while reviewing $2: ${3:-$LOGIN}. $back. Log in to Claude Code (/login), then start pr-queue.sh run again" ;;
  esac
}
NEWER=""
# marker_is <name> <message>: the stopped file holds one line, the time and the message.
marker_is() {
  is "$1: the marker, one line" "$(sed -E '1s/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} //' "$RQ/stopped" 2>/dev/null)" "$2"
  assert "$1: the marker starts with the time" grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} stopped by' "$RQ/stopped"
}
# starts <branch>: how many job_started events the branch has.
starts() { python3 -I -c 'import json, sys
print(sum(r["event"] == "job_started" and r["branch"] == sys.argv[2] for r in map(json.loads, open(sys.argv[1]))))' "$EVENTS" "$1"; }
# finished <branch>: the kind, exit code and verdict of its latest job's review_finished events.
finished() { ev "$1" '[(r["kind"], r["exit"], r["verdict"]) for r in evs if r["event"] == "review_finished"]'; }
# stopped_ok <name> <branch> <limit|login>: after a run of R's queue (out, rc) that stopped at the branch, with the
# queue/ files as in $before.
stopped_ok() {
  assert "$1: the runner exits 1" test "$rc" = 1
  is "$1: the runner's message, its last line" "$(tail -1 <<<"$out")" "pr-queue: repo: $(msg_of "$3" "$2")"
  assert "$1: said once" test "$(grep -c "stopped by" <<<"$out")" = 1
  is "$1: the jobs' files are back, unchanged" "$(snap)" "$before"
  assert "$1: failed/ is empty" test -z "$(ls -A "$RQ/failed")"
  assert "$1: running/ is empty" test -z "$(ls -A "$RQ/running")"
  assert "$1: no result line" test -z "$(grep " $2: " "$RQ/results.log" 2>/dev/null)"
  assert_not_contains "$1: no job_failed event" "$(ev "$2" 'names()')" job_failed
  marker_is "$1" "$(msg_of "$3" "$2")"
  assert "$1: the lock is free" flock -n "$RQ/run.lock" true
}
# runq [checkout]: runs the queue, sets out and rc. A runner that took the stopped job again and again would never
# end: it is stopped after 60 s.
runq() { out="$(PATH="$TQ/bin:$PATH" timeout 60 bash "$QS" run "$@" </dev/null 2>&1)"; rc=$?; }
waitq() { out="$(Q wait "$@")"; rc=$?; }
# ends <name> <code> <whole output>: of the last waitq.
ends() { assert "$1: exit $2" test "$rc" = "$2"; is "$1: output" "$out" "$3"; }
halted_line() { echo "pr-queue: $1 is queued, but the queue of repo is stopped: $(cat "$RQ/stopped"); then run wait again"; }

echo "-- A10, A11: a limit in the code review"
fresh; cp "$TMP/limit.json" "$TQ/code_error"; mkwt lim; mkwt next
Q add --brief "$TMP/brief.md" "$TMP/wt-lim" fix "Lim" "$TMP/body.md" >/dev/null; Q add "$TMP/wt-next" fix "Next" >/dev/null
before="$(snap)"
is "A10: setup: a job with a body and a brief, and a second one" "$(find "$RQ/queue" -type f | sed 's/.*\.//' | sort | paste -sd,)" "body,brief,job,job"
assert_not_contains "A16: no Stopped: line before" "$(Q status)" "Stopped:"
runq "$R"
stopped_ok "A10, A11: limit" fix/lim limit
assert "A10: the keep-awake helper had started" test -s "$TQ/awake.pids"
is "A10: and has ended" "$(cat "$TQ/awake.ended" 2>/dev/null)" "$(cat "$TQ/awake.pids")"
assert "A11: the next job wasn't started" test "$(starts fix/next)" = 0
is "A11: and is still behind the first" "$(find "$RQ/queue" -name '*.job' | sort | sed 's/.*-fix-//' | paste -sd,)" "lim.job,next.job"
assert_contains "events: the limit's review_finished: exit 4, error" "$(finished fix/lim)" "('code', 4, 'error')"
assert_contains "the log has Claude's fields" "$(cat "$RQ/logs/fix/lim.log")" 'claude error fields: {"subtype": "success", "is_error": true, "api_error_status": 429,'
assert_contains "the log has the message" "$(cat "$RQ/logs/fix/lim.log")" "pr-queue: repo: $(msg_of limit fix/lim)"

echo "-- A16: status; A17: wait, after a stop"
is "A16: status: the whole line, under the Runner line" "$(Q status | grep -A1 '^  Runner: ')" "  Runner: none
  Stopped: $(cat "$RQ/stopped")"
t0=$SECONDS
waitq "$R" fix/lim;  ends "A17: wait on the stopped branch" 3 "$(halted_line fix/lim)"
waitq "$R" fix/next; ends "A17: wait on another queued branch" 3 "$(halted_line fix/next)"
assert "A17: well before PR_QUEUE_WAIT_NO_RUNNER" test $((SECONDS - t0)) -lt 30
PR_QUEUE_WAIT_NO_RUNNER=0 waitq "$R" fix/lim
ends "A17: the stop is named, not the missing runner" 3 "$(halted_line fix/lim)"
is "after a stop, wait starts no runner" "$(sd_calls)" 0
mkdir -p "$RQ/done"; printf 'branch=fix/old\n' > "$RQ/done/1-fix-old.job"; echo "2026-01-01 00:00:00 MERGED fix/old: made up" >> "$RQ/results.log"
waitq "$R" fix/old;  ends "A17: a branch with a result gets its line" 0 "2026-01-01 00:00:00 MERGED fix/old: made up"
# The next runner: no Stopped: line while it works (seen from its e2e run), nor after it.
rm "$TQ/code_error"
echo "bash '$QS' status > '$TQ/status.during' 2>&1" > "$TQ/on_e2e"
runq "$R"
assert_contains "A16: setup: status ran during the next run" "$(cat "$TQ/status.during")" "  Runner: pid "
assert_not_contains "A16: no Stopped: line while the next runner works" "$(cat "$TQ/status.during")" "Stopped:"
assert_not_contains "A16: nor after it" "$(Q status)" "Stopped:"
assert "the next run exits 0" test "$rc" = 0
assert_contains "the next run takes the job again" "$out" "MERGED fix/lim"

echo "-- A11: a login error, in the test review; A17: a wait started before the stop"
fresh; cp "$TMP/login.json" "$TQ/tests_error"; mkwt login; mkwt next2
Q add "$TMP/wt-login" fix "Login" >/dev/null; Q add "$TMP/wt-next2" fix "Next" >/dev/null; before="$(snap)"
# The wait starts once the runner is at work (earlier, it could start one itself): the test review holds until then.
rm -f "$TQ/at_review" "$TQ/go_on"
echo "touch '$TQ/at_review'; for _ in \$(seq 600); do [ -e '$TQ/go_on' ] && break; '$REAL_SLEEP' 0.05; done" > "$TQ/on_error"
{ for _ in $(seq 600); do [ -e "$TQ/at_review" ] && break; "$REAL_SLEEP" 0.05; done
  Q wait "$R" fix/login > "$TQ/wait.out" & wpid=$!
  "$REAL_SLEEP" 0.6; touch "$TQ/go_on"; wait "$wpid"; } &
wpid=$!
runq "$R"
stopped_ok "A11: login" fix/login login
assert "A11: login: the next job wasn't started" test "$(starts fix/next2)" = 0
assert_contains "events: a login error's review_finished: exit 5, error" "$(finished fix/login)" "('tests', 5, 'error')"
wait "$wpid"; rc=$?; out="$(cat "$TQ/wait.out")"
ends "A17: a wait started before the stop" 3 "$(halted_line fix/login)"
is "a wait started before the stop starts no runner" "$(sd_calls)" 0
# A login error known by its status alone has no text: the failure stands for it.
fresh; echo '{"is_error": true, "api_error_status": 401}' > "$TQ/tests_error"
Q add "$TMP/wt-login" fix "Login" >/dev/null; runq "$R"
is "a login error without a text" "$(tail -1 <<<"$out")" "pr-queue: repo: $(msg_of login fix/login "claude -p failed (exit 1)")"

echo "-- A12: a limit or a login error in the judge"
fresh; echo "needs changes" > "$TQ/verdict"; cp "$TMP/login.json" "$TQ/judge_error"; mkwt jlogin
Q add "$TMP/wt-jlogin" fix "J" >/dev/null; before="$(snap)"; runq "$R"
stopped_ok "A12: judge, login" fix/jlogin login
fresh; echo "needs changes" > "$TQ/verdict"; cp "$TMP/limit.json" "$TQ/judge_error"; mkwt jlim; mkwt next3
Q add "$TMP/wt-jlim" fix "J" >/dev/null; Q add "$TMP/wt-next3" fix "Next" >/dev/null; before="$(snap)"
mkdir -p "$TQ/tmp"; TMPDIR="$TQ/tmp" runq "$R"
stopped_ok "A12: judge" fix/jlim limit
is "A12: both reviews ran, then the judge" "$(finished fix/jlim)" "[('code', 1, 'needs changes'), ('tests', 0, 'ready'), ('judge', 4, 'error')]"
assert "A12: the next job wasn't started" test "$(starts fix/next3)" = 0
assert "A12: no temp files left" test -z "$(ls -A "$TQ/tmp")"

echo "-- A13: the other review is stopped, whichever one hits the limit"
for kind in code tests; do
  other=tests; if [ "$kind" = tests ]; then other=code; fi
  fresh; rm -rf "$TQ/tmp"; mkdir -p "$TQ/tmp"; cp "$TMP/limit.json" "$TQ/${kind}_error"; touch "$TQ/${other}_hang"; mkwt "half$kind"
  Q add "$TMP/wt-half$kind" fix "Half" >/dev/null; before="$(snap)"
  t0=$SECONDS; TMPDIR="$TQ/tmp" runq "$R"; took=$((SECONDS - t0))
  assert "A13: $kind: the $other session hung" test "$(wc -l < "$TQ/hung")" = 1
  assert "A13: $kind: its pid is gone" gone "$(cat "$TQ/hung")"
  assert "A13: $kind: long before its 30 s" test "$took" -lt 20
  assert "A13: $kind: no temp files left" test -z "$(ls -A "$TQ/tmp")"
  stopped_ok "A13: $kind" "fix/half$kind" limit
  is "A13: $kind: only its own review_finished" "$(finished "fix/half$kind")" "[('$kind', 4, 'error')]"
done
# wait -n that knows none of the reviews (BASH_ENV makes wait a function): each is then waited for by its pid.
cat > "$TQ/nowait" <<'EOF'
wait() { if [ "${1:-}" = -n ]; then echo "$*" >> "$TQ/waits"; return 127; fi; builtin wait "$@"; }
EOF
fresh; rm -f "$TQ/waits"; mkwt fallback; Q add "$TMP/wt-fallback" fix "F" >/dev/null
cp "$TMP/limit.json" "$TQ/tests_error"; before="$(snap)"; BASH_ENV="$TQ/nowait" runq "$R"
assert "wait -n without a result: setup: it was asked" test -s "$TQ/waits"
stopped_ok "wait -n without a result" fix/fallback limit
is "wait -n without a result: both exit codes" "$(finished fix/fallback)" "[('code', 0, 'ready'), ('tests', 4, 'error')]"

echo "-- A14: another error fails the job, as before"
fresh; other_text="API Error: Server is temporarily limiting requests (not your usage limit)"
error_json "$other_text" 429 > "$TQ/code_error"; mkwt odd; mkwt next4
Q add "$TMP/wt-odd" fix "Odd" >/dev/null; Q add --review none --tests none "$TMP/wt-next4" fix "Next" >/dev/null
runq "$R"
is "A14: the result line" "$(grep ' fix/odd: ' "$RQ/results.log" | cut -d' ' -f3-)" \
  "FAILED fix/odd: the review didn't run: review: claude -p failed (exit 1): $other_text (log: $RQ/logs/fix/odd.log)"
assert "A14: the job is in failed/" in_failed odd
assert "A14: no stopped file" test ! -e "$RQ/stopped"
assert_contains "A14: the next job runs" "$out" "MERGED fix/next4"
assert "A14: the runner exits 0" test "$rc" = 0

echo "-- A15: another repo's runner goes on"
R2="$TMP/repo2"; git clone -q "$TMP/origin.git" "$R2" 2>/dev/null; RQ2="$PR_QUEUE_DIR/repos/repo2"
git -C "$R2" worktree add -q "$TMP/wt2-two" -b fix/two origin/main 2>/dev/null
echo two > "$TMP/wt2-two/two.txt"; git -C "$TMP/wt2-two" add -A; git -C "$TMP/wt2-two" commit -q -m two
fresh; cp "$TMP/limit.json" "$TQ/code_error"; touch "$TQ/e2e_fail"; mkwt one
Q add "$TMP/wt-one" fix "One" >/dev/null; Q add --review none --tests none "$TMP/wt2-two" fix "Two" >/dev/null
# The other repo's job ends 1 s after the stop, so the top-level run looks for jobs several times after it.
echo "for _ in \$(seq 600); do [ -e '$RQ/stopped' ] && break; '$REAL_SLEEP' 0.05; done; '$REAL_SLEEP' 1; touch '$TQ/after_stop'" > "$TQ/on_e2e"
rm -f "$TQ/after_stop"; runq
assert "A15: setup: the other repo's job worked after the stop" test -e "$TQ/after_stop" -a -e "$RQ/stopped"
assert_contains "A15: the other repo's job got its result" "$(cat "$RQ2/results.log")" "FAILED fix/two: the full e2e suite failed"
assert "A15: the stopped repo's job started once" test "$(starts fix/one)" = 1
is "A15: the last line names the stopped repo" "$(tail -1 <<<"$out")" "pr-queue: jobs left in the queue of: repo (see above)"
assert "A15: no marker for the other repo" test ! -e "$RQ2/stopped"

echo "-- A18: the next run reuses the review that ended as ready"
# until_saved <branch as in a file name> <kind>: an on_error hook that waits until that review is over.
until_saved() { echo "for _ in \$(seq 600); do ls '$PR_QUEUE_DIR/reviews/$1-'*'-$2.json' && break; '$REAL_SLEEP' 0.05; done >/dev/null 2>&1; '$REAL_SLEEP' 0.5" > "$TQ/on_error"; }
fresh; cp "$TMP/limit.json" "$TQ/tests_error"; mkwt reuse; Q add "$TMP/wt-reuse" fix "Reuse" >/dev/null; before="$(snap)"
until_saved fix-reuse medium-notests; runq "$R"
stopped_ok "A18" fix/reuse limit
is "A18: the code review had ended as ready" "$(finished fix/reuse)" "[('code', 0, 'ready'), ('tests', 4, 'error')]"
rm "$TQ/tests_error"; : > "$TQ/claude.log"; runq "$R"
assert_contains "A18: the next run reuses it" "$out" "   review: already reviewed as ready"
assert "A18: no second code review" test -z "$(code_reviews)"
assert "A18: a second test review" test -n "$(test_reviews)"
assert_contains "A18: the branch merges" "$out" "MERGED fix/reuse"
assert "A18: the same job started twice" test "$(ev fix/reuse 'names().split().count("job_started")')" = 2
waitq "$R" fix/reuse
ends "A18: wait" 0 "$(grep ' MERGED fix/reuse: ' "$RQ/results.log")"
# A test review that ended while the code review still ran has its event too, though the code review hit the limit.
fresh; cp "$TMP/limit.json" "$TQ/code_error"; mkwt reuse2; Q add "$TMP/wt-reuse2" fix "Reuse" >/dev/null
until_saved fix-reuse2 tests; runq "$R"
is "a test review that ended first is recorded" "$(finished fix/reuse2)" "[('code', 4, 'error'), ('tests', 0, 'ready')]"
# The limit wins over a review that ended with changes to make: no judge, and the job isn't failed.
fresh; echo "needs changes" > "$TQ/verdict"; cp "$TMP/limit.json" "$TQ/tests_error"; mkwt wins; Q add "$TMP/wt-wins" fix "W" >/dev/null; before="$(snap)"
until_saved fix-wins medium-notests; runq "$R"
stopped_ok "a limit beside a review that needs changes" fix/wins limit
is "a limit beside a review that needs changes: no judge ran" "$(finished fix/wins)" "[('code', 1, 'needs changes'), ('tests', 4, 'error')]"

echo "-- A19: only two looks in a row at a stopped queue end a wait"
# by_hand: a queued job and a marker, no runner. merged_now: a shell line that gives the job a result.
by_hand() {
  fresh; mkdir -p "$RQ/queue" "$RQ/done"; echo "$R" > "$RQ/checkout"
  printf 'branch=fix/x\n' > "$RQ/queue/1-fix-x.job"; echo "2026-01-01 00:00:00 stopped by a made-up limit" > "$RQ/stopped"
}
RESULT="2026-01-02 00:00:00 MERGED fix/x: made up"
merged_now="echo '$RESULT' >> '$RQ/results.log'; mv '$RQ/queue/1-fix-x.job' '$RQ/done/'"
by_hand; rm -f "$TQ/held"
cat > "$TQ/on_sleep" <<EOF
rm "$RQ/stopped"
setsid flock "$RQ/run.lock" bash -c "touch '$TQ/held'; '$REAL_SLEEP' 1; $merged_now" </dev/null >/dev/null 2>&1 &
for _ in \$(seq 600); do [ -e "$TQ/held" ] && break; "$REAL_SLEEP" 0.05; done
EOF
waitq "$R" fix/x
assert "A19: setup: a runner started between the looks" test -e "$TQ/held"
ends "A19: a runner that starts between two looks" 0 "$RESULT"
# The marker is gone at the second look and back at the third: a new first one.
by_hand; cp "$RQ/stopped" "$TQ/marker"
echo "rm '$RQ/stopped'; echo \"cp '$TQ/marker' '$RQ/stopped'; cp '$TQ/finish' '$TQ/on_sleep'\" > '$TQ/on_sleep'" > "$TQ/on_sleep"
echo "$merged_now" > "$TQ/finish"
waitq "$R" fix/x; ends "A19: looks that aren't in a row" 0 "$RESULT"
# The same with no job at the second look, as inside a re-queue.
by_hand
echo "mv '$RQ/queue/1-fix-x.job' '$TQ/aside.job'; cp '$TQ/back' '$TQ/on_sleep'" > "$TQ/on_sleep"
echo "mv '$TQ/aside.job' '$RQ/queue/1-fix-x.job'; cp '$TQ/finish' '$TQ/on_sleep'" > "$TQ/back"
waitq "$R" fix/x; ends "A19: no job at the look between" 0 "$RESULT"
is "a stop at every look with a job: no runner started" "$(sd_calls)" 0
# A runner at work: its queue isn't stopped, whatever the marker says (one that it couldn't remove).
by_hand; hold "$RQ/run.lock"; PR_QUEUE_WAIT_MAX=1 waitq "$R" fix/x; release
ends "a marker beside a runner at work" 3 "pr-queue: fix/x is still queued after 1 s; run wait again"
# A second run beside a runner at work: it ends without the lock, so the marker isn't its to remove.
by_hand; hold "$RQ/run.lock"; runq "$R"; release
ends "A16: a run that doesn't get the lock" 0 "pr-queue: repo: a runner is already working on the queue"
is "A16: it leaves the marker" "$(cat "$RQ/stopped" 2>&1)" "2026-01-01 00:00:00 stopped by a made-up limit"

echo "-- a runner that wait started stops on a limit"
fresh; touch "$TQ/sdrun_run"; cp "$TMP/limit.json" "$TQ/code_error"; mkwt bywait; Q add "$TMP/wt-bywait" fix "B" >/dev/null
waitq "$R" fix/bywait
ends "started by wait: the stop's line is the last" 3 "$(m_started repo)
$(halted_line fix/bywait)"
is "started by wait: one start" "$(sd_calls)" 1
is "started by wait: the runner's log ends with the stop" "$(tail -1 "$RQ/runner.log")" "pr-queue: repo: $(msg_of limit fix/bywait)"

echo "-- A20: a branch queued again while its job ran"
fresh; cp "$TMP/limit.json" "$TQ/code_error"; mkwt twice
Q add --brief "$TMP/brief.md" "$TMP/wt-twice" fix "Older" "$TMP/body.md" >/dev/null
old="$(basename "$(find "$RQ/queue" -name '*.job')" .job)"
echo "bash '$QS' add '$TMP/wt-twice' fix Newer '$TMP/body.md' > '$TQ/add.out' 2>&1; cp -r '$RQ/queue' '$TQ/newer'" > "$TQ/on_error"
rm -rf "$TQ/newer"; runq "$R"
assert_contains "A20: setup: queued while running" "$(cat "$TQ/add.out")" "fix/twice is being processed now"
is "A20: only the newer job is in queue/" "$(snap)" "$(cd "$TQ/newer" && cksum -- *)"
assert_contains "A20: it is the newer one" "$(cat "$RQ"/queue/*.job)" "description=Newer"
assert "A20: running/ and failed/ are empty" test -z "$(find "$RQ/running" "$RQ/failed" -type f)"
# ended <job id>: its job_failed events.
ended() { python3 -I -c 'import json, sys
print([(r["step"], r["reason"], r["branch"], r["sha"]) for r in map(json.loads, open(sys.argv[1])) if r["event"] == "job_failed" and r["job_id"] == sys.argv[2]])' "$EVENTS" "$1"; }
is "A20: the older one is replaced, once, with no sha, as add does it" "$(ended "$old")" "[('queue', 'replaced', 'fix/twice', None)]"
NEWER=1; is "A20: the message" "$(tail -1 <<<"$out")" "pr-queue: repo: $(msg_of limit fix/twice)"
marker_is "A20" "$(msg_of limit fix/twice)"; NEWER=""
assert "A20: the runner exits 1" test "$rc" = 1
# Queued again just after the job went back (mv runs $TQ/on_mv once, after a move into queue/): add removes the older
# job itself, and the stop doesn't record it a second time.
cat > "$TQ/bin/mv" <<EOF
#!/usr/bin/env bash
"$(command -v mv)" "\$@"; rc=\$?
if [[ "\$1" == *.job ]] && [ "\${*: -1}" = "$RQ/queue/" ] && [ -f "$TQ/on_mv" ]; then bash "$TQ/on_mv"; rm -f "$TQ/on_mv"; fi
exit "\$rc"
EOF
chmod +x "$TQ/bin/mv"
fresh; cp "$TMP/limit.json" "$TQ/code_error"; mkwt race
Q add --brief "$TMP/brief.md" "$TMP/wt-race" fix "Older" "$TMP/body.md" >/dev/null
old="$(basename "$(find "$RQ/queue" -name '*.job')" .job)"
echo "ls '$RQ/queue' > '$TQ/at_mv'; bash '$QS' add '$TMP/wt-race' fix Newer '$TMP/body.md' > '$TQ/add.out' 2>&1" > "$TQ/on_mv"
runq "$R"; rm "$TQ/bin/mv"
assert_contains "A20: just after: setup: queued then" "$(cat "$TQ/add.out")" "queued fix/race (1 in the queue of repo)"
is "A20: the .job file goes back last, after its body and brief" "$(cat "$TQ/at_mv")" "$(printf '%s\n' "$old.body" "$old.brief" "$old.job")"
is "A20: just after: only the newer job is left" "$(cat "$RQ"/queue/*.job | grep '^description=')" "description=Newer"
is "A20: just after: the older one is replaced, once" "$(ended "$old")" "[('queue', 'replaced', 'fix/race', None)]"
NEWER=1; is "A20: just after: the message" "$(tail -1 <<<"$out")" "pr-queue: repo: $(msg_of limit fix/race)"; NEWER=""

# Queued again without --brief while the job runs, and the job moves during add's look for its brief: back to queue/
# (a limit) or to failed/ (another error). looking/sed holds that look (its read of done/) until the job has moved.
mkdir -p "$TQ/looking"
cat > "$TQ/looking/sed" <<EOF
#!/usr/bin/env bash
if [ "\${!#}" = "$RQ/done/0-fix-other.job" ] && [ ! -e "$TQ/looks" ]; then
  touch "$TQ/looks"
  for _ in \$(seq 600); do [ -z "\$(ls -A "$RQ/running")" ] && break; "$REAL_SLEEP" 0.05; done
fi
exec "$(command -v sed)" "\$@"
EOF
chmod +x "$TQ/looking/sed"
for to in queue failed; do
  fresh; rm -f "$TQ/looks" "$TQ/add.rc"; mkwt "look$to"; mkdir -p "$RQ/done"; printf 'branch=fix/other\n' > "$RQ/done/0-fix-other.job"
  if [ "$to" = queue ]; then cp "$TMP/limit.json" "$TQ/code_error"; else error_json "made up" 500 > "$TQ/code_error"; fi
  Q add --brief "$TMP/brief.md" "$TMP/wt-look$to" fix "Older" "$TMP/body.md" >/dev/null
  cat > "$TQ/again" <<EOF
PATH="$TQ/looking:\$PATH" bash "$QS" add "$TMP/wt-look$to" fix Newer "$TMP/body.md" > "$TQ/add.out" 2>&1; echo \$? > "$TQ/add.rc"
EOF
  echo "setsid bash '$TQ/again' </dev/null >/dev/null 2>&1 & for _ in \$(seq 600); do [ -e '$TQ/looks' ] && break; '$REAL_SLEEP' 0.05; done" > "$TQ/on_error"
  runq "$R"
  for _ in $(seq 600); do [ -s "$TQ/add.rc" ] && break; "$REAL_SLEEP" 0.05; done
  name="moved to $to/ during add's look"
  assert "$name: setup: add was looking" test -e "$TQ/looks"
  assert_contains "$name: setup: how the job ended" "$out" "$(if [ "$to" = queue ]; then echo "stopped by a Claude usage limit while reviewing fix/lookqueue"; else echo "FAILED fix/lookfailed: the review didn't run"; fi)"
  is "$name: add exits 0" "$(cat "$TQ/add.rc")" 0
  assert_contains "$name: add keeps the brief" "$(cat "$TQ/add.out")" "pr-queue: keeping the brief from the earlier job"
  # A runner that failed the older job may have taken the newer one already.
  newer="$(grep -lrx "description=Newer" "$RQ" --include='*.job')"
  is "$name: the newer job has the brief" "$(cat "${newer%.job}.brief" 2>&1)" "$(cat "$TMP/brief.md")"
  is "$name: and its body" "$(cat "${newer%.job}.body" 2>&1)" "$(cat "$TMP/body.md")"
done
is "moved to queue/ or failed/: the older job of the failed run stays in failed/" "$(grep -lrx "description=Older" "$RQ" --include='*.job' | xargs dirname)" "$RQ/failed"

echo "-- A21: a marker that can't be written"
fresh; cp "$TMP/limit.json" "$TQ/code_error"; mkwt nomark; Q add "$TMP/wt-nomark" fix "N" >/dev/null; before="$(snap)"
mkdir -p "$RQ/stopped/x"
runq "$R"
assert "A21: the runner exits 1" test "$rc" = 1
is "A21: its message" "$(tail -1 <<<"$out")" "pr-queue: repo: $(msg_of limit fix/nomark)"
assert_not_contains "A21: no error of the shell's" "$out" "irectory"
assert "A21: one job_started" test "$(starts fix/nomark)" = 1
is "A21: the job is in queue/" "$(snap)" "$before"
assert_not_contains "A21: status shows no Stopped: line" "$(Q status)" "Stopped:"

echo "-- A22: the docs"
header="$(sed -n '/^set -uo pipefail/q; p' "$QS" | sed 's/^# *//' | tr '\n' ' ' | tr -s ' ')"
for text in '- "Stopped: <YYYY-MM-DD HH:MM:SS> <why it stopped and what to do>"' \
  '"<branch> is queued, but the queue of <repo> is stopped: <time> <why it stopped and what to do>; then run wait again"' \
  "pr-queue: <repo>: stopped by a Claude usage limit while reviewing <branch>: <Claude's text>. The job is back in the queue. Wait for the reset, then start pr-queue.sh run again" \
  "pr-queue: <repo>: stopped by a Claude login error while reviewing <branch>: <Claude's text>. The job is back in the queue. Log in to Claude Code (/login), then start pr-queue.sh run again" \
  '"A newer job of the branch is in the queue"'; do
  assert_contains "A22: pr-queue.sh's header: $text" "$header" "$text"
done
assert_contains "A22: README" "$(grep '^- Parallel agents:' "$ROOT/README.md")" \
  "When a review or the judge ends on a Claude usage limit or login error, the repo's queue stops on it"
contract="$(tr '\n' ' ' < "$ROOT/scripts/queue/stats-contract.md" | tr -s ' ')"
for text in '4 is a Claude usage limit and 5 a login error, both with the verdict `error`' 'It can come twice or more for one job' \
  'A job can go back from `running/` to `queue/`, under the same name' '`repos/<repo>/stopped`: why a repo'"'"'s queue is stopped'; do
  assert_contains "A22: stats contract: $text" "$contract" "$text"
done

finish
