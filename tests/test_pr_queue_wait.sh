#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016  # the backticks in the docs' texts are meant literally
# Tests for pr-queue.sh wait: the result line and exit code it ends with (real queue runs), following a branch's
# latest job, the branch name as a whole, the four ends without a result and their time limits and default
# settings, the abandoned=1 mark run_repo writes, the second look before an end, that it only reads and never
# takes the runner's lock, wrong input, and the rule and docs that name it. The runner that wait starts is in
# tests/test_pr_queue_wait_start.sh; here the systemd-run stub only logs. The shared setup is in tests/pr_queue_lib.sh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
export PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0
unset PR_QUEUE_WAIT_NO_RUNNER
export PR_QUEUE_WAIT_MAX=60   # a wait that a failing test leaves behind still ends

LOG="$RQ/results.log"
# sleep: runs $TQ/on_sleep once, at the next sleep (it may write the next hook), so the queue changes between two looks.
REAL_SLEEP="$(command -v sleep)"
cat > "$TQ/bin/sleep" <<EOF
#!/usr/bin/env bash
if [ -f "$TQ/on_sleep" ]; then mv "$TQ/on_sleep" "$TQ/on_sleep.ran"; bash "$TQ/on_sleep.ran"; fi
exec "$REAL_SLEEP" "\$@"
EOF
chmod +x "$TQ/bin/sleep"

# waitq <args...>: runs wait, sets out and rc.
waitq() { out="$(Q wait "$@")"; rc=$?; }
# ends <name> <code> <whole output>: of the last waitq.
ends() {
  assert "$1: exit $2" test "$rc" = "$2"
  if [ "$out" = "$3" ]; then pass "$1: output"; else fail "$1: output"; printf '       want: %s\n       got:  %s\n' "$3" "$out"; fi
}
# waitbg <args...>: wait in the background (WPID). waited: waits for it (at most 30 s, then kills it), sets out and rc.
waitbg() { PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" wait "$@" </dev/null > "$TQ/wait.out" 2>&1 & WPID=$!; }
waited() {
  for _ in $(seq 600); do kill -0 "$WPID" 2>/dev/null || break; "$REAL_SLEEP" 0.05; done
  kill "$WPID" 2>/dev/null
  wait "$WPID"; rc=$?; out="$(cat "$TQ/wait.out")"
}
# shellcheck disable=SC2329  # called through assert
alive() { kill -0 "$WPID" 2>/dev/null; }
# ms: the time in milliseconds.
ms() { local t="${EPOCHREALTIME//[.,]/}"; echo $((t / 1000)); }
# clear_q: an empty queue for R's repo.
clear_q() {
  rm -rf "$RQ" "$TQ/on_sleep" "$TQ/on_sleep.ran"; mkdir -p "$RQ/queue" "$RQ/running" "$RQ/done" "$RQ/failed" "$RQ/logs"
  echo "$R" > "$RQ/checkout"
}
# job <folder> <name> <branch>: a job file placed by hand.
job() {
  printf 'worktree=%s\nbranch=%s\ntype=fix\ndescription=d\nreview=\ntests=\n' "$TMP/none" "$3" > "$RQ/$1/$2.job"
}
# line <word> <branch>: a result line, added to the log and printed.
line() { echo "2026-01-01 00:00:00 $1 $2: made up" | tee -a "$LOG"; }
m_nojob() { echo "pr-queue: $1 has no job in the queue of ${2:-repo}; check the name, or queue it with pr-queue.sh add"; }
# m_norunner: all that a wait prints that started a runner (the stub: nothing runs) and then saw none.
m_norunner() {
  m_started repo
  echo "pr-queue: $1 is queued, but no runner has worked on the queue of repo for $2 s, though wait started one; read $RQ/runner.log, start pr-queue.sh run, then run wait again"
}
m_died() { echo "pr-queue: the job of $1 died without a result; check $RQ/logs/$1.log, queue the branch again with pr-queue.sh add, then run wait again"; }
m_still() { echo "pr-queue: $1 is still $2 after $3 s; run wait again"; }
result_of() { grep " $1 $2: " "$LOG" | tail -1; }

# --- A1: a finished job's line, exactly; A14: after the merge removed the worktree, through the main checkout ---
reset_pr; mkwt m; Q add "$TMP/wt-m" fix "A" >/dev/null; Q run >/dev/null
assert "A14: the worktree is gone" test ! -e "$TMP/wt-m"
waitq "$R" fix/m
ends "A1, A14: merged" 0 "$(result_of MERGED fix/m)"
assert_contains "A1: it is the log's line" "$out" " MERGED fix/m: #7"
reset_pr; mkwt b; touch "$TQ/e2e_fail"; Q add "$TMP/wt-b" fix "B" >/dev/null; Q run >/dev/null
waitq "$R" fix/b
ends "A1: failed" 2 "$(result_of FAILED fix/b)"
assert_contains "A1: failed: it is the log's line" "$out" " FAILED fix/b: the full e2e suite failed"
assert "A9: a normally failed job has no mark" test -z "$(grep -r abandoned "$RQ/failed")"

# --- A2: DROPPED and READY ---
Q drop "$R" fix/b "not needed" >/dev/null
waitq "$R" fix/b
ends "A2: dropped" 3 "$(result_of DROPPED fix/b)"
assert_contains "A2: dropped: the line" "$out" " DROPPED fix/b: not needed"
reset_pr; mkwt c; Q add "$TMP/wt-c" fix "C" >/dev/null; PR_QUEUE_MERGE=0 Q run >/dev/null
waitq "$R" fix/c
ends "A2: ready" 3 "$(result_of READY fix/c)"
assert_contains "A2: ready: the line" "$out" " READY fix/c: #7"

# --- A3: started while queued, through running; A4: a re-queued branch; A14: through the worktree it loses ---
reset_pr; mkwt d; touch "$TQ/e2e_fail"; Q add "$TMP/wt-d" fix "D" >/dev/null; Q run >/dev/null
rm "$TQ/e2e_fail"; Q add "$TMP/wt-d" fix "D again" >/dev/null
assert "A4: setup: an older failed job and a queued one" test -n "$(find "$RQ/failed" -name '*fix-d.job')" -a -n "$(find "$RQ/queue" -name '*fix-d.job')"
cat > "$TQ/on_e2e" <<EOF
touch "$TQ/in_e2e"; for _ in \$(seq 600); do [ -e "$TQ/go" ] && break; "$REAL_SLEEP" 0.05; done
EOF
rm -f "$TQ/in_e2e" "$TQ/go"
waitbg "$TMP/wt-d" fix/d
"$REAL_SLEEP" 0.6
assert "A3: waits while queued" alive
Q run > "$TQ/run.out" & RPID=$!
for _ in $(seq 600); do [ -e "$TQ/in_e2e" ] && break; "$REAL_SLEEP" 0.05; done
"$REAL_SLEEP" 0.8
assert "A3: waits while running" alive
touch "$TQ/go"; wait "$RPID"; waited
assert "A14: the merge removed the worktree" test ! -e "$TMP/wt-d"
ends "A3, A4, A14: only the new job's line" 0 "$(m_started repo)
$(result_of MERGED fix/d)"
assert_contains "A4: merged" "$out" " MERGED fix/d: "

# --- the latest job is the one with the highest name, in whichever folder ---
clear_q; job "done" 1-fix-x fix/x; job failed 2-fix-x fix/x; echo abandoned=1 >> "$RQ/failed/2-fix-x.job"
line MERGED fix/x >/dev/null
waitq "$R" fix/x
ends "latest: a later failed job" 3 "$(m_died fix/x)"
clear_q; job "done" 3-fix-x fix/x; job failed 2-fix-x fix/x; echo abandoned=1 >> "$RQ/failed/2-fix-x.job"
want="$(line MERGED fix/x)"
waitq "$R" fix/x
ends "latest: a later done job" 0 "$want"

# --- A5: the branch name as a whole, literal string ---
clear_q; job "done" 1-feat-a-b feat/a-b; job "done" 2-x-feat-a x-feat/a
waitq "$R" feat/a
ends "A5: not a longer or a prefixed branch" 3 "$(m_nojob feat/a)"
clear_q; job "done" 1-feat-a-b feat/a/b; line MERGED feat/a-b >/dev/null
waitq "$R" feat/a-b
ends "A5: the same file name, another branch" 3 "$(m_nojob feat/a-b)"
clear_q; job "done" 1-fix-v1X2 fix/v1X2
waitq "$R" fix/v1.2
ends "A5: a dot is a dot" 3 "$(m_nojob fix/v1.2)"
waitq "$R" 'fix/*'
ends "A5: a star is a star" 3 "$(m_nojob 'fix/*')"
clear_q; job "done" 1-fix-x fix/x; echo "2026-01-01 00:00:00 FAILED fix/other: see fix/x: broken" > "$LOG"
waitq "$R" fix/x
ends "A5: named in another branch's line" 3 "$(m_died fix/x)"

# --- A6: no job ---
clear_q
waitq "$R" fix/nothing
ends "A6: unknown branch" 3 "$(m_nojob fix/nothing)"
git init -q -b main "$TMP/fresh"
waitq "$TMP/fresh" fix/x
ends "A6: no queue yet" 3 "$(m_nojob fix/x fresh)"
assert "A6: no state folder created" test ! -e "$PR_QUEUE_DIR/repos/fresh"

# --- A7: queued, no runner ---
clear_q; job queue 1-fix-x fix/x
t0="$(ms)"; PR_QUEUE_WAIT_NO_RUNNER=2 waitq "$R" fix/x; took=$(($(ms) - t0))
ends "A7: no runner" 3 "$(m_norunner fix/x 2)"
assert "A7: not before 2 s" test "$took" -ge 2000
hold "$RQ/run.lock"
PR_QUEUE_WAIT_NO_RUNNER=2 waitbg "$R" fix/x
"$REAL_SLEEP" 3
assert "A7: waits while a runner works" alive
t0="$(ms)"; release; waited; took=$(($(ms) - t0))
ends "A7: after the runner ended" 3 "$(m_norunner fix/x 2)"
assert "A7: not before 2 s after the runner ended" test "$took" -ge 2000
# The limits are decimal, also with a leading 0.
hold "$RQ/run.lock"
PR_QUEUE_WAIT_MAX=00 PR_QUEUE_WAIT_NO_RUNNER=08 waitq "$R" fix/x
ends "leading zeros, with a runner" 3 "$(m_still fix/x queued 0)"
release
PR_QUEUE_WAIT_MAX=00 PR_QUEUE_WAIT_NO_RUNNER=08 waitq "$R" fix/x
ends "leading zeros, without a runner" 3 "$(m_still fix/x queued 0)"

# --- A8: running, no runner ---
clear_q; job running 1-fix-x fix/x
waitq "$R" fix/x
ends "A8: running without a runner" 3 "$(m_died fix/x)"
hold "$RQ/run.lock"
waitbg "$R" fix/x
"$REAL_SLEEP" 1
assert "A8: waits with a runner" alive
release; waited
ends "A8: once the runner is gone" 3 "$(m_died fix/x)"

# --- A9: run_repo marks the jobs it gives up on ---
clear_q; job running 1-fix-left fix/left
Q run "$R" >/dev/null
assert "A9: left in running/: marked" grep -qx abandoned=1 "$RQ/failed/1-fix-left.job"
line FAILED fix/left >/dev/null
waitq "$R" fix/left
ends "A9: left in running/" 3 "$(m_died fix/left)"
# Kills the job's process (of the processes above the npm stub, the one just below the runner) during its e2e run.
cat > "$TQ/kill_job" <<'EOF'
p="$(awk '{ print $4 }' "/proc/$PPID/stat")"; chain=()
while [ "$p" -gt 1 ] && grep -q 'pr-queue\.sh' "/proc/$p/cmdline" 2>/dev/null; do chain+=("$p"); p="$(awk '{ print $4 }' "/proc/$p/stat")"; done
kill -KILL "${chain[-2]}"
EOF
reset_pr; mkwt killed; cp "$TQ/kill_job" "$TQ/on_e2e"; Q add "$TMP/wt-killed" fix "K" >/dev/null; Q run "$R" >/dev/null
assert "A9: killed: marked" grep -qx abandoned=1 "$(find "$RQ/failed" -name '*fix-killed.job')"
waitq "$R" fix/killed
ends "A9: killed during e2e" 3 "$(m_died fix/killed)"

# --- A10: a finished job without a line ---
clear_q; job failed 1-fix-x fix/x
waitq "$R" fix/x
ends "A10: no results.log" 3 "$(m_died fix/x)"
line MERGED fix/other >/dev/null
waitq "$R" fix/x
ends "A10: only other branches" 3 "$(m_died fix/x)"

# Only a whole line is the mark: a description that names it doesn't count.
clear_q; job "done" 1-fix-x fix/x; sed -i 's/^description=.*/description=handle abandoned=1/' "$RQ/done/1-fix-x.job"
want="$(line MERGED fix/x)"
waitq "$R" fix/x
ends "a description with the mark's text" 0 "$want"

# --- A11: the longest wait ---
clear_q; job queue 1-fix-x fix/x
hold "$RQ/run.lock"
t0="$(ms)"; PR_QUEUE_WAIT_MAX=2 waitq "$R" fix/x; took=$(($(ms) - t0))
ends "A11: still queued" 3 "$(m_still fix/x queued 2)"
assert "A11: queued: not before 2 s" test "$took" -ge 2000
mv "$RQ/queue/1-fix-x.job" "$RQ/running/"
t0="$(ms)"; PR_QUEUE_WAIT_MAX=2 waitq "$R" fix/x; took=$(($(ms) - t0))
ends "A11: still running" 3 "$(m_still fix/x running 2)"
assert "A11: running: not before 2 s" test "$took" -ge 2000
release
mv "$RQ/running/1-fix-x.job" "$RQ/done/"; want="$(line MERGED fix/x)"
PR_QUEUE_WAIT_MAX=0 waitq "$R" fix/x
ends "A11: a result at the limit" 0 "$want"

# --- the default settings, with a clock that only sleep moves: BASH_ENV makes EPOCHREALTIME a plain variable and
# sleep a function that adds its argument to it and logs it ---
cat > "$TQ/clock" <<'EOF'
unset EPOCHREALTIME; EPOCHREALTIME=1000.000000
sleep() { echo "$1" >> "$TQ/slept"; EPOCHREALTIME=$((${EPOCHREALTIME%.*} + ${1%.*})).000000; }
EOF
clocked() { : > "$TQ/slept"; BASH_ENV="$TQ/clock" waitq "$R" fix/x; }
slept() { sort "$TQ/slept" | uniq -c | awk '{ printf "%sx%s ", $1, $2 }'; }
clear_q; job queue 1-fix-x fix/x
PR_QUEUE_WAIT_MAX=600 PR_QUEUE_POLL='' clocked
ends "default PR_QUEUE_WAIT_NO_RUNNER" 3 "$(m_norunner fix/x 120)"
# 5 s until the second look starts a runner, then 120 s.
assert "default PR_QUEUE_POLL is 5" test "$(slept)" = "25x5 "
# 08 is no octal number: PR_QUEUE_WAIT_MAX is read as decimal.
hold "$RQ/run.lock"
PR_QUEUE_WAIT_MAX=08 PR_QUEUE_POLL=8 clocked
ends "PR_QUEUE_WAIT_MAX is decimal" 3 "$(m_still fix/x queued 8)"
release
unset PR_QUEUE_WAIT_MAX
hold "$RQ/run.lock"
PR_QUEUE_POLL=600 clocked
ends "default PR_QUEUE_WAIT_MAX" 3 "$(m_still fix/x queued 6600)"
release
export PR_QUEUE_WAIT_MAX=60
# The second look comes after 1 s, or after the poll interval if that is shorter.
clear_q; job "done" 1-fix-x fix/x; want="$(line MERGED fix/x)"
PR_QUEUE_POLL=5 clocked
assert "second look: 1 s with a longer poll" test "$(slept)" = "1x1 "
PR_QUEUE_POLL=0.5 clocked
assert "second look: the poll interval if shorter" test "$(slept)" = "1x0.5 "

# --- A12: wrong input ---
usage_line='pr-queue.sh wait <checkout> <branch>'
waitq "$R"
assert_contains "A12: one argument: usage" "$out" "$usage_line"
assert "A12: one argument: exit 1" test "$rc" = 1
waitq "$R" fix/x more
assert_contains "A12: three arguments: usage" "$out" "$usage_line"
assert "A12: three arguments: exit 1" test "$rc" = 1
mkdir -p "$TMP/plain"
waitq "$TMP/plain" fix/x
ends "A12: a plain folder" 1 "pr-queue: $TMP/plain is not a git checkout"
waitq "$TMP/nope" fix/x
ends "A12: a missing folder" 1 "pr-queue: $TMP/nope is not a git checkout"
cd "$R" || exit 1
waitq "" fix/x
ends "A12: an empty path" 1 "pr-queue:  is not a git checkout"
cd "$ROOT" || exit 1
for bad in 0 x -1; do
  PR_QUEUE_POLL="$bad" waitq "$R" fix/x
  ends "A12: PR_QUEUE_POLL=$bad" 1 "pr-queue: PR_QUEUE_POLL must be a number of seconds above 0, not '$bad'"
done
for name in PR_QUEUE_WAIT_NO_RUNNER PR_QUEUE_WAIT_MAX; do
  for bad in 1.5 -1 x; do
    out="$(export "$name=$bad"; Q wait "$R" fix/x)"; rc=$?
    ends "A12: $name=$bad" 1 "pr-queue: $name must be a whole number of seconds, not '$bad'"
  done
done

# --- A13: it changes nothing ---
# state: every file and folder of the queue's state, with the files' checksums.
state() { (cd "$PR_QUEUE_DIR" && find . | sort && find . -type f -exec cksum {} + | sort); }
clear_q; job "done" 1-fix-x fix/x; line MERGED fix/x >/dev/null; job queue 2-fix-y fix/y
before="$(state)"
waitq "$R" fix/x
assert "A13: with a result: exit 0" test "$rc" = 0
assert "A13: with a result: nothing changed" test "$(state)" = "$before"
PR_QUEUE_WAIT_NO_RUNNER=0 waitq "$R" fix/y
ends "A13: no runner" 3 "$(m_norunner fix/y 0)"
assert "A13: no runner: nothing changed" test "$(state)" = "$before"

# --- A15: an earlier job's late result is not the latest job's ---
reset_pr; clear_q; mkwt late; echo body > "$TMP/late-body.md"   # a running job: add needs a body file
cat > "$TQ/on_e2e" <<EOF
bash "$ROOT/scripts/queue/pr-queue.sh" add "$TMP/wt-late" fix "Late 2" "$TMP/late-body.md" >/dev/null 2>&1
mkdir -p "$TQ/aside"; mv "$RQ"/queue/*.job "$TQ/aside/"
EOF
touch "$TQ/e2e_fail"; Q add "$TMP/wt-late" fix "Late 1" >/dev/null; Q run "$R" >/dev/null
assert_contains "A15: setup: the first job failed after the second was queued" "$(result_of FAILED fix/late)" "FAILED fix/late"
mv "$TQ/aside"/*.job "$RQ/running/"; Q run "$R" >/dev/null
waitq "$R" fix/late
ends "A15: died, not the first job's line" 3 "$(m_died fix/late)"

# --- A16: the moment inside a re-queue ---
for older in failed ""; do
  clear_q; if [ -n "$older" ]; then job failed 1-fix-x fix/x; line FAILED fix/x >/dev/null; fi
  cat > "$TQ/on_sleep" <<EOF
printf 'branch=fix/x\n' > "$RQ/queue/2-fix-x.job"
printf '%s\n' 'mv "$RQ/queue/2-fix-x.job" "$RQ/done/"; echo "2026-01-02 00:00:00 MERGED fix/x: new" >> "$LOG"' > "$TQ/on_sleep"
EOF
  waitq "$R" fix/x
  ends "A16: ${older:-no} job at the first look" 0 "2026-01-02 00:00:00 MERGED fix/x: new"
done

# A queued look between two looks at the older job: both gaps of two re-queues. The next look is a new first one.
clear_q; job failed 1-fix-x fix/x; line FAILED fix/x >/dev/null
echo "echo branch=fix/x > '$RQ/queue/2-fix-x.job'; cp '$TQ/gap' '$TQ/on_sleep'" > "$TQ/on_sleep"
echo "rm '$RQ/queue/2-fix-x.job'; cp '$TQ/merged' '$TQ/on_sleep'" > "$TQ/gap"
echo "echo '2026-01-02 00:00:00 MERGED fix/x: new' >> '$LOG'; echo branch=fix/x > '$RQ/done/3-fix-x.job'" > "$TQ/merged"
waitq "$R" fix/x
ends "A16: a second re-queue gap" 0 "2026-01-02 00:00:00 MERGED fix/x: new"

# --- A17: a runner that finishes between two looks; and a result that changes between them ---
clear_q; job running 1-fix-x fix/x
cat > "$TQ/on_sleep" <<EOF
echo "2026-01-02 00:00:00 MERGED fix/x: new" >> "$LOG"; mv "$RQ/running/1-fix-x.job" "$RQ/done/"
EOF
waitq "$R" fix/x
ends "A17: finished between two looks" 0 "2026-01-02 00:00:00 MERGED fix/x: new"
clear_q; job failed 1-fix-x fix/x; line FAILED fix/x >/dev/null
echo "echo '2026-01-02 00:00:00 DROPPED fix/x: later' >> '$LOG'" > "$TQ/on_sleep"
waitq "$R" fix/x
ends "a line that changed between two looks" 3 "2026-01-02 00:00:00 DROPPED fix/x: later"

# --- A18: never takes the runner's lock ---
clear_q
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$TQ/flock.log" "$(command -v flock)" > "$TQ/bin/flock"
chmod +x "$TQ/bin/flock"
PATH="$TQ/bin:$PATH" flock "$TMP/lk" true
assert "A18: setup: the stub logs" test -s "$TQ/flock.log"
: > "$TQ/flock.log"
job queue 1-fix-x fix/x; job running 2-fix-y fix/y
PR_QUEUE_WAIT_NO_RUNNER=0 waitq "$R" fix/x
waitq "$R" fix/y
hold "$RQ/run.lock"
PR_QUEUE_WAIT_MAX=0 waitq "$R" fix/x
ends "A18: queued, runner held" 3 "$(m_still fix/x queued 0)"
PR_QUEUE_WAIT_MAX=0 waitq "$R" fix/y
ends "A18: running, runner held" 3 "$(m_still fix/y running 0)"
release
assert "A18: no flock calls" test ! -s "$TQ/flock.log"
rm "$TQ/bin/flock"

# --- A19: the rule ---
rule="$(awk '/^- / { on = /^- To the main session: after a branch is queued/ } /^$/ { on = 0 } on' "$ROOT/claude/rules/pr-queue.md")"
# shellcheck disable=SC2088  # the rule's text, with its ~
assert_contains "A19: the command" "$rule" '~/code/clauderaptor/scripts/queue/pr-queue.sh wait <checkout> <branch>'
# shellcheck disable=SC2016  # the rule's backticks
for text in 'once per queued branch' 'run_in_background: true' 'timeout: 7200000' \
  "another session's runner" 'exit 0, the branch is merged' 'With 2 it failed: handle the line it printed as above' \
  'With any other code, do what it printed; a READY or DROPPED line is the result' 'write no loops of your own' 'never wait for the queue' \
  'run `cd <main checkout> && ~/code/clauderaptor/scripts/queue/pr-queue.sh wait' \
  'After `add`, `wait` alone is enough: when nobody runs the repo'"'"'s queue, it starts a runner itself' \
  'Start `pr-queue.sh run` yourself only after a stop on a Claude limit or login error, or when `wait` says so, with the same `cd <main checkout> &&`' \
  'reports exit 1 for any command whose folder is gone'; do
  assert_contains "A19: $text" "$(tr '\n' ' ' <<<"$rule" | tr -s ' ')" "$text"
done

# --- A20: the other docs ---
header="$(sed -n '/^set -uo pipefail/q; p' "$ROOT/scripts/queue/pr-queue.sh")"
for text in 'exits 0 for MERGED only, 2 for FAILED, 1 for wrong arguments' 'and 3 for anything else' '(default 120)' '(default 6600)'; do
  assert_contains "A20: header: $text" "$header" "$text"
done
flat="$(printf '%s\n' "$header" | sed 's/^# *//' | tr '\n' ' ' | tr -s ' ')"
for text in '`wait` starts a runner for the repo, once per `wait`' 'after `add`, `wait` alone is enough' \
  'After a stop on a Claude limit or login error it starts nothing: start `run` by hand then' \
  'pr-queue: nobody runs the queue of <repo>, so wait started a runner; its output: <repos/<repo>/runner.log>' \
  "but wait couldn't start a runner: <reason>" 'for <n> s, though wait started one' \
  'no tokens (e.g. GH_TOKEN): `systemctl --user show` prints the values' 'runner.log (the output of the runners that `wait` started)'; do
  assert_contains "A20: header: $text" "$flat" "$text"
done
assert_not_contains "A20: header: the old behaviour is gone" "$flat" "starts no runner"
readme="$(grep '^- Parallel agents:' "$ROOT/README.md")"
for text in 'wait <checkout> <branch>' "When nobody runs the repo's queue, \`wait\` starts a runner for it, once" 'its output in `runner.log`' \
  '`run` is needed only after a stop on a Claude limit or login error, or when `wait` says so'; do
  assert_contains "A20: README: $text" "$readme" "$text"
done
jobfiles="$(awk '/^- / { on = /^- Job files:/ } /^$/ { on = 0 } on' "$ROOT/scripts/queue/stats-contract.md")"
assert_contains "A20: stats contract" "$jobfiles" 'abandoned=1'
assert_contains "A20: stats contract: runner.log" "$(cat "$ROOT/scripts/queue/stats-contract.md")" \
  '`repos/<repo>/runner.log`: the output of the runners that `pr-queue.sh wait` started. Not read.'

finish
