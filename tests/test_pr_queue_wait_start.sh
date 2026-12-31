# shellcheck shell=bash
# Tests for the runner that pr-queue.sh wait starts when nobody runs the repo's queue: at which look it starts one and
# when it doesn't, the whole systemd-run call (options, command, folder, the variables passed on), the one attempt per
# wait, a start that fails, a started runner that never works, and real queue runs by such a runner (its result, its
# log, status, two waits at once, a job left by a runner that ends). A stop on a Claude limit is in
# tests/test_pr_queue_limit.sh, and wait's results in tests/test_pr_queue_wait.sh. systemd-run is always the stub of
# tests/pr_queue_lib.sh, which has the shared setup.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
export PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0
unset PR_QUEUE_WAIT_NO_RUNNER
export PR_QUEUE_WAIT_MAX=60   # a wait that a failing test leaves behind still ends
QS="$ROOT/scripts/queue/pr-queue.sh"
LOCK="$RQ/run.lock"

# sleep: when a wait calls it after its look number <n>, it adds the number of systemd-run calls so far to
# $TQ/calls_at, then runs $TQ/at/<n>, so the queue changes between two looks. For any other caller it only sleeps.
REAL_SLEEP="$(command -v sleep)"
cat > "$TQ/bin/sleep" <<EOF
#!/usr/bin/env bash
if tr '\\0' ' ' < "/proc/\$PPID/cmdline" | grep -q 'pr-queue\\.sh wait '; then
  cat "$TQ/sdrun_calls" 2>/dev/null | wc -l >> "$TQ/calls_at"
  n="\$(wc -l < "$TQ/calls_at")"
  if [ -f "$TQ/at/\$n" ]; then bash "$TQ/at/\$n"; fi
fi
exec "$REAL_SLEEP" "\$@"
EOF
chmod +x "$TQ/bin/sleep"
# A clock that only wait's sleep moves (BASH_ENV): the time between two looks is exactly the poll interval.
cat > "$TQ/clock" <<'EOF'
unset EPOCHREALTIME; EPOCHREALTIME=1000.000000
sleep() { command sleep 0; EPOCHREALTIME=$((${EPOCHREALTIME%.*} + $1)).000000; }
EOF

# is <name> <got> <want>: the whole text.
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       want: %s\n       got:  %s\n' "$3" "$2"; fi; }
# waitq <args...>: runs wait, sets out and rc. clocked: the same with the clock and a poll of 1 s.
waitq() { rm -f "$TQ/calls_at"; out="$(Q wait "$@")"; rc=$?; }
clocked() { BASH_ENV="$TQ/clock" PR_QUEUE_POLL=1 waitq "$@"; }
# ends <name> <code> <whole output>: of the last wait.
ends() { is "$1: exit code" "$rc" "$2"; is "$1: output" "$out" "$3"; }
# waitbg <file> <args...>: wait in the background (WPID), its output in the file. waited <pid> <file>: waits for it (at
# most 60 s, then kills it), sets out and rc.
waitbg() { local f="$1"; shift; PATH="$TQ/bin:$PATH" bash "$QS" wait "$@" </dev/null > "$f" 2>&1 & WPID=$!; }
waited() {
  for _ in $(seq 1200); do kill -0 "$1" 2>/dev/null || break; "$REAL_SLEEP" 0.05; done
  kill "$1" 2>/dev/null
  wait "$1"; rc=$?; out="$(cat "$2")"
}
# until_there <file>: waits until it exists, at most 30 s.
until_there() { for _ in $(seq 600); do [ -e "$1" ] && break; "$REAL_SLEEP" 0.05; done; }
# looks: the numbers of calls made by the end of each look but the last, e.g. "0 1 1".
looks() { paste -sd' ' "$TQ/calls_at" 2>/dev/null; }
# at <n>: the script (stdin) that runs after look number <n>.
at() { mkdir -p "$TQ/at"; cat > "$TQ/at/$1"; }
# fresh: an empty queue for R's repo, and the stubs as they were. queued: the same with a job of fix/x, placed by hand.
fresh() {
  reset_pr; rm -rf "$RQ" "$TQ/at" "$TQ/calls_at"; mkdir -p "$RQ/queue" "$RQ/running" "$RQ/done" "$RQ/failed" "$RQ/logs"
  echo "$R" > "$RQ/checkout"
}
queued() { fresh; printf 'branch=fix/x\n' > "$RQ/queue/1-fix-x.job"; }
RESULT="2026-01-02 00:00:00 MERGED fix/x: made up"
merged_now="echo '$RESULT' >> '$RQ/results.log'; mv '$RQ/queue/1-fix-x.job' '$RQ/done/'"
# take_lock, free_lock: shell lines for a hook: a made-up runner takes the repo's lock, and lets go of it.
take_lock="rm -f '$TQ/held' '$TQ/release'
setsid flock '$LOCK' bash -c \"touch '$TQ/held'; for _ in \\\$(seq 1200); do [ -e '$TQ/release' ] && break; '$REAL_SLEEP' 0.05; done\" </dev/null >/dev/null 2>&1 &
for _ in \$(seq 600); do [ -e '$TQ/held' ] && break; '$REAL_SLEEP' 0.05; done"
free_lock="touch '$TQ/release'; flock '$LOCK' true"
m_norunner() { echo "pr-queue: fix/x is queued, but no runner has worked on the queue of repo for $1 s, though wait started one; read $RQ/runner.log, start pr-queue.sh run, then run wait again"; }
m_failed() { echo "pr-queue: fix/x is queued and nobody runs the queue of repo, but wait couldn't start a runner: $1; start pr-queue.sh run, then run wait again"; }
m_still() { echo "pr-queue: fix/x is still queued after $1 s; run wait again"; }
result_of() { grep " $1 $2: " "$RQ/results.log" | tail -1; }
# starts <branch>: how many job_started events the branch has.
starts() { python3 -I -c 'import json, sys
print(sum(r["event"] == "job_started" and r["branch"] == sys.argv[2] for r in map(json.loads, open(sys.argv[1]))))' "$EVENTS" "$1"; }
STARTED="$(m_started repo)"

echo "-- A1: one start, at the second look"
queued; PR_QUEUE_WAIT_MAX=0 clocked "$R" fix/x
ends "A1: one look" 3 "$(m_still 0)"
is "A1: one look: no call" "$(sd_calls)" 0
queued; PR_QUEUE_WAIT_MAX=4 clocked "$R" fix/x
ends "A1: several looks" 3 "$STARTED
$(m_still 4)"
is "A1: several looks: one call, at the second" "$(looks)" "0 1 1 1"
is "A1: several looks: no other call" "$(sd_calls)" 1
# The started line is printed at once, not with the result.
queued; echo "cp '$TQ/wait.out' '$TQ/early.out'" | at 2; echo "$merged_now" | at 3
waitbg "$TQ/wait.out" "$R" fix/x; waited "$WPID" "$TQ/wait.out"
is "A1: the started line, before the next look" "$(cat "$TQ/early.out")" "$STARTED"
ends "A1: the result is the last line" 0 "$STARTED
$RESULT"
is "the unit has wait's pid and a random number" "$(grep -cE "^--unit=pr-queue-$WPID-[0-9]+$" "$TQ/sdrun_args")" 1

echo "-- A2: no start unless two such looks follow each other"
queued; hold "$LOCK"; PR_QUEUE_WAIT_MAX=3 clocked "$R" fix/x; release
ends "A2: a runner at every look" 3 "$(m_still 3)"
is "A2: a runner at every look: no call" "$(looks) $(sd_calls)" "0 0 0 0"
# between <name>: the hooks 1 and 2 are set: look 2 sees something else than look 1 and look 3.
between() {
  echo "$merged_now" | at 4; clocked "$R" fix/x
  is "A2: $1 at the look between: the count starts again" "$(looks)" "0 0 0 1 1"
  ends "A2: $1 at the look between" 0 "$STARTED
$RESULT"
}
queued; echo "$take_lock" | at 1; echo "$free_lock" | at 2; between "a runner"
queued; echo "echo '2026-01-01 00:00:00 stopped by a made-up limit' > '$RQ/stopped'" | at 1; echo "rm '$RQ/stopped'" | at 2; between "a stop"
queued; echo "mv '$RQ/queue/1-fix-x.job' '$TQ/aside.job'" | at 1; echo "mv '$TQ/aside.job' '$RQ/queue/1-fix-x.job'" | at 2; between "no job"

echo "-- A3, A4: the call"
queued; mkwt call; PR_QUEUE_WAIT_NO_RUNNER=0 clocked "$TMP/wt-call" fix/x
is "A3: the options, in order, without the unit and the variables" "$(sed '/^--$/q' "$TQ/sdrun_args" | grep -v '^--unit=\|^--setenv=')" "--user
--quiet
--collect
--working-directory=$R
-p
OOMPolicy=continue
-p
KillMode=control-group
-p
TimeoutStopSec=90
-p
StandardOutput=append:$RQ/runner.log
-p
StandardError=append:$RQ/runner.log
--expand-environment=no
--"
is "A3: the command, with the main checkout" "$(sed '1,/^--$/d' "$TQ/sdrun_args")" "bash
$QS
run
$R"
# Called by a relative path: the service runs in another folder.
queued; out="$(cd "$ROOT" && PATH="$TQ/bin:$PATH" BASH_ENV="$TQ/clock" PR_QUEUE_POLL=1 PR_QUEUE_WAIT_NO_RUNNER=0 \
  bash scripts/queue/pr-queue.sh wait "$R" fix/x </dev/null 2>&1)"
is "A3: the script's absolute path, also when wait is called by a relative one" "$(sed '1,/^--$/d' "$TQ/sdrun_args" | sed -n 2p)" "$QS"
for option in --scope --wait --pipe; do assert "A3: no $option" test "$(grep -c -e "^$option" "$TQ/sdrun_args")" = 0; done
queued; touch "$TQ/sdrun_old"; PR_QUEUE_WAIT_NO_RUNNER=0 clocked "$R" fix/x
is "A4: setup: a call" "$(sd_calls)" 1
assert "A4: an older systemd-run: no --expand-environment" test "$(grep -c -e --expand-environment "$TQ/sdrun_args")" = 0

echo "-- A5: the variables passed on"
passed() { grep '^--setenv=' "$TQ/sdrun_args" | sort; }
made_up=(CLAUDE_CONFIG_DIR="$TMP/a config" CLAUDE_CODE_SESSION_ID=made-up-id XDG_STATE_HOME="$TMP/xdg" STATS_EVENTS=1
  STATS_EVENTS_FILE="$TMP/ev.jsonl" SNIFF_CONFIG="$TMP/sniff.conf" PR_QUEUE_DIR="$PR_QUEUE_DIR" PR_QUEUE_REVIEW=low
  PR_QUEUE_TEST_REVIEW=1 PR_QUEUE_JUDGE=0 PR_QUEUE_AWAKE=0 PR_QUEUE_SPEED_MAX=5 PR_QUEUE_SPEED_WAIT=6 PR_QUEUE_BENCH=bench7
  PR_QUEUE_POLL=1 PR_QUEUE_MERGE=0 PR_QUEUE_CHECKS_WAIT=8 PR_QUEUE_CHECKS_TIMEOUT=9 REVIEW_DIR="$TMP/rev" REVIEW_TIMEOUT=10
  REVIEW_MODEL="a made-up model" REVIEW_EFFORT=high REVIEW_CONFIG="$TMP/review.conf" CAP_TASKS=11 CAP_MEMORY=12G
  CAP_TOTAL_TASKS=13 CAP_TOTAL_MEMORY=14G CAP_TOTAL_CPU=15% CAP_OFF=1)
secret=(GH_TOKEN=made-up ANTHROPIC_API_KEY=made-up PR_QUEUE_CHILD=1 PR_QUEUE_LOCK_PID=1 PR_QUEUE_BRANCH_CHECK=0)
# clean <variables...>: a wait on fix/x with these variables and the few it and the stubs need, no others.
clean() {
  out="$(env -i HOME="$HOME" TQ="$TQ" PATH="$TQ/bin:$PATH" BASH_ENV="$TQ/clock" PR_QUEUE_WAIT_NO_RUNNER=0 PR_QUEUE_POLL=1 \
    PR_QUEUE_DIR="$PR_QUEUE_DIR" "$@" bash "$QS" wait "$R" fix/x </dev/null 2>&1)"
}
queued; clean "${made_up[@]}" "${secret[@]}"
is "A5: each setting, and nothing else" "$(passed)" "$(printf -- '--setenv=%s\n' "PATH=$TQ/bin:$PATH" "${made_up[@]}" | sort)"
queued; clean
is "A5: unset ones are left out" "$(passed)" "$(printf -- '--setenv=%s\n' "PATH=$TQ/bin:$PATH" "PR_QUEUE_DIR=$PR_QUEUE_DIR" PR_QUEUE_POLL=1 | sort)"
queued; clean REVIEW_MODEL= PR_QUEUE_MERGE= CLAUDE_CODE_SESSION_ID= CAP_OFF=
is "A5: empty ones too" "$(passed)" "$(printf -- '--setenv=%s\n' "PATH=$TQ/bin:$PATH" "PR_QUEUE_DIR=$PR_QUEUE_DIR" PR_QUEUE_POLL=1 | sort)"

echo "-- A6, A7: the started runner does the work, and status names its session"
fresh; touch "$TQ/sdrun_run"; mkwt work; Q add "$TMP/wt-work" fix "Work" >/dev/null
is "A16: add starts nothing" "$(sd_calls)" 0
rm -f "$TQ/in_e2e" "$TQ/go"
echo "touch '$TQ/in_e2e'; for _ in \$(seq 600); do [ -e '$TQ/go' ] && break; '$REAL_SLEEP' 0.05; done" > "$TQ/on_e2e"
CLAUDE_CODE_SESSION_ID=made-up-session waitbg "$TQ/wait.out" "$TMP/wt-work" fix/work
until_there "$TQ/in_e2e"
runner="$(Q status | grep '^  Runner: ')"
assert "A7: status: the pid, the time and the session" \
  grep -qxE "  Runner: pid $(cat "$TQ/sdrun_pid"), since [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}, session made-up-session" <<<"$runner"
touch "$TQ/go"; waited "$WPID" "$TQ/wait.out"
ends "A6: merged" 0 "$STARTED
$(result_of MERGED fix/work)"
assert_contains "A6: it is the log's line" "$out" " MERGED fix/work: #7"
is "A6: one call" "$(sd_calls)" 1
until_there "$RQ/runner.log"
for _ in $(seq 600); do grep -q 'the queue is empty' "$RQ/runner.log" && break; "$REAL_SLEEP" 0.05; done
assert_contains "A6: runner.log has the job's result" "$(cat "$RQ/runner.log")" "$(result_of MERGED fix/work)"
is "A6: runner.log: the runner's last line" "$(tail -1 "$RQ/runner.log")" "pr-queue: repo: the queue is empty"

echo "-- A8: two waits at the same moment"
fresh; touch "$TQ/sdrun_run" "$TQ/sdrun_hold"; mkwt two1; mkwt two2
Q add "$TMP/wt-two1" fix "One" >/dev/null; Q add "$TMP/wt-two2" fix "Two" >/dev/null
waitbg "$TQ/wait1.out" "$R" fix/two1; w1=$WPID
waitbg "$TQ/wait2.out" "$R" fix/two2; w2=$WPID
for _ in $(seq 600); do [ "$(sd_calls)" = 2 ] && break; "$REAL_SLEEP" 0.05; done
is "A8: setup: both start a runner, before either works" "$(sd_calls) $(find "$RQ/queue" -name '*.job' | wc -l)" "2 2"
touch "$TQ/sdrun_go"
waited "$w1" "$TQ/wait1.out"; ends "A8: the first wait" 0 "$STARTED
$(result_of MERGED fix/two1)"
waited "$w2" "$TQ/wait2.out"; ends "A8: the second wait" 0 "$STARTED
$(result_of MERGED fix/two2)"
is "A8: each job ran once" "$(starts fix/two1) $(starts fix/two2)" "1 1"
is "A8: two units" "$(grep '^--unit=' "$TQ/sdrun_args" | sort -u | wc -l)" 2

echo "-- A9: a start that fails"
queued; printf 'the first line\nJob \033[31mfailed\r\n' > "$TQ/sdrun_fail"; clocked "$R" fix/x
ends "A9: the last line of its error, without control characters" 3 "$(m_failed 'Job [31mfailed')"
is "A9: said at the next look, one call" "$(looks)" "0 1"
queued; : > "$TQ/sdrun_fail"; clocked "$R" fix/x
ends "A9: no error text" 3 "$(m_failed 'systemd-run exited 1')"
is "A9: no error text: one call" "$(sd_calls)" 1
# A PATH with what wait needs, and no systemd-run.
mkdir -p "$TQ/few"
for tool in bash git awk sed grep head tail sort find cat date readlink dirname basename mkdir cksum cut tr wc; do ln -sf "$(command -v "$tool")" "$TQ/few/$tool"; done
ln -sf "$TQ/bin/sleep" "$TQ/few/sleep"
queued; rm -f "$TQ/calls_at"
out="$(PATH="$TQ/few" BASH_ENV="$TQ/clock" PR_QUEUE_POLL=1 bash "$QS" wait "$R" fix/x </dev/null 2>&1)"; rc=$?
ends "A9: no systemd-run" 3 "$(m_failed 'systemd-run not found')"
# No job at the next look (a re-queue): the failure is said at the next one that finds it.
queued; echo "made up" > "$TQ/sdrun_fail"
echo "mv '$RQ/queue/1-fix-x.job' '$TQ/aside.job'" | at 2; echo "mv '$TQ/aside.job' '$RQ/queue/1-fix-x.job'" | at 3
clocked "$R" fix/x
ends "A9: after a look without the job" 3 "$(m_failed 'made up')"
is "A9: after a look without the job: one call" "$(looks)" "0 1 1"

echo "-- A10: a start that fails, and a runner works anyway"
queued; echo "$take_lock" > "$TQ/sdrun_on"; echo "timed out" > "$TQ/sdrun_fail"
echo "$merged_now; $free_lock" | at 4; clocked "$R" fix/x
ends "A10: goes on to the result" 0 "$RESULT"
is "A10: one call" "$(looks)" "0 1 1 1 1"
# It ends with the job still queued: no second start, and the failure isn't blamed.
queued; echo "$take_lock" > "$TQ/sdrun_on"; echo "timed out" > "$TQ/sdrun_fail"
echo "$free_lock" | at 3; PR_QUEUE_WAIT_NO_RUNNER=2 clocked "$R" fix/x
ends "A10: the runner ends without the job" 3 "$(m_norunner 2)"
is "A10: the runner ends without the job: one call" "$(sd_calls)" 1
# A stop at the next look: its reason is shown, not the failure.
queued; echo "timed out" > "$TQ/sdrun_fail"; echo "echo '2026-01-01 00:00:00 stopped by a made-up limit' > '$RQ/stopped'" | at 2
clocked "$R" fix/x
ends "A10: a stop after the start" 3 "pr-queue: fix/x is queued, but the queue of repo is stopped: 2026-01-01 00:00:00 stopped by a made-up limit; then run wait again"

echo "-- A11: the started runner never works on the queue"
queued; PR_QUEUE_WAIT_NO_RUNNER=2 clocked "$R" fix/x
ends "A11: after the limit" 3 "$STARTED
$(m_norunner 2)"
is "A11: not before 2 s after the attempt, one call" "$(looks)" "0 1 1"
queued; PR_QUEUE_WAIT_NO_RUNNER=0 clocked "$R" fix/x
ends "A11: a limit of 0" 3 "$STARTED
$(m_norunner 1)"
is "A11: a limit of 0: not in the look of the attempt" "$(looks)" "0 1"
# A runner at the looks 3 and 4.
queued; echo "$take_lock" | at 2; echo "$free_lock" | at 4; PR_QUEUE_WAIT_NO_RUNNER=2 clocked "$R" fix/x
ends "A11: a runner that worked and ended" 3 "$STARTED
$(m_norunner 2)"
is "A11: counted from the last look that saw it, one call" "$(looks)" "0 1 1 1 1"
# A slow systemd-run (2 s, by the real clock) doesn't use up the limit.
queued; echo "'$REAL_SLEEP' 2" > "$TQ/sdrun_on"; PR_QUEUE_POLL=0.2 PR_QUEUE_WAIT_NO_RUNNER=1 waitq "$R" fix/x
assert "A11: counted from the end of the attempt" test "$(wc -l < "$TQ/calls_at")" -ge 4
is "A11: a slow systemd-run: one call" "$(sd_calls)" 1

echo "-- A13: after a crash, only for a branch whose own job is queued"
queued; printf 'branch=fix/dead\n' > "$RQ/running/0-fix-dead.job"; clocked "$R" fix/dead
ends "A13: the dead job's branch" 3 "pr-queue: the job of fix/dead died without a result; check $RQ/logs/fix/dead.log, queue the branch again with pr-queue.sh add, then run wait again"
is "A13: the dead job's branch: no call" "$(sd_calls)" 0
PR_QUEUE_WAIT_NO_RUNNER=0 clocked "$R" fix/x
is "A13: the queued branch: one call" "$(sd_calls)" 1

echo "-- A14: a job added just as a runner ends"
fresh; touch "$TQ/sdrun_run"; mkwt left; hold "$LOCK"; Q add "$TMP/wt-left" fix "Left" >/dev/null
rm -f "$TQ/calls_at"; waitbg "$TQ/wait.out" "$R" fix/left
for _ in $(seq 600); do [ "$(cat "$TQ/calls_at" 2>/dev/null | wc -l)" -ge 3 ] && break; "$REAL_SLEEP" 0.05; done
is "A14: no call while the runner works" "$(sd_calls)" 0
release; waited "$WPID" "$TQ/wait.out"
ends "A14: the job is processed" 0 "$STARTED
$(result_of MERGED fix/left)"
is "A14: one call" "$(sd_calls)" 1

finish
