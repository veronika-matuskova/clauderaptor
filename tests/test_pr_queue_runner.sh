# shellcheck shell=bash
# Tests for pr-queue.sh (Ctrl-C/TERM, keep-awake, dead runner, SIGKILL, one runner per repo, each repo's queue). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - a Ctrl-C of the runner, or a TERM to its process group, during the reviews stops both claude -p sessions and leaves no temp files; the job stays in running/, where the next run moves it to failed/
#   - the keep-awake helper (the powershell.exe stub): one per job, held while it runs, released when it ends
#   - a job left in running/ by a dead runner goes to failed/
#   - a job whose process ends without failjob (here: a SIGKILL during its e2e run) goes to failed/, abandoned
#   - one runner at a time per repo, and the lock command (it waits for the e2e lock and returns the command's code)
#   - each repo has its own queue
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

# --- a Ctrl-C of the runner, or a TERM to its process group, during the reviews stops both claude -p sessions
# and leaves no temp files; the job stays in running/, where the next run moves it to failed/ ---
# awake_alive: the keep-awake helpers (stub pids) still running. awake_end_by <second>: waits until every
# helper has logged its end, or $SECONDS reaches that second.
awake_alive() { local p; while read -r p; do kill -0 "$p" 2>/dev/null && echo "$p"; done < <(cat "$TQ/awake.pids" 2>/dev/null); }
awake_end_by() {
  while [ "$SECONDS" -lt "$1" ]; do
    [ "$(sort "$TQ/awake.ended" 2>/dev/null)" = "$(sort "$TQ/awake.pids" 2>/dev/null)" ] && break; sleep 0.1
  done
}
# stop_runner <INT|TERM|HUP> <name>: runs the queue (branch fix/<name>) with both sessions hanging, then sends the signal to the runner's
# whole process group, as a terminal's Ctrl-C (INT), its closing (HUP) or `kill -- -<pgid>` (TERM) does. python
# gives the runner a group of its own, with SIGINT on (a background job's is off). Sets started, stop_rc, took,
# alive_at_exit (sessions still running when the runner ended) and alive.
stop_runner() {
  local rpid p _
  reset_pr; rm -rf "$TQ/hung" "$TQ/tmp"; mkdir -p "$TQ/tmp"; touch "$TQ/hang"; mkwt "$2"
  Q add "$TMP/wt-$2" fix "Stop" >/dev/null
  PATH="$TQ/bin:$PATH" TMPDIR="$TQ/tmp" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
    bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null >/dev/null 2>&1 &
  rpid=$!
  for _ in $(seq 100); do [ "$(wc -l 2>/dev/null < "$TQ/hung")" = 2 ] && break; sleep 0.1; done
  started="$(wc -l 2>/dev/null < "$TQ/hung")"
  local t0=$SECONDS; kill -"$1" -- "-$rpid"
  { wait "$rpid"; } 2>/dev/null; stop_rc=$?   # (no "Hangup" notice from bash)
  alive_at_exit=""; while read -r p; do gone "$p" || alive_at_exit=1; done < "$TQ/hung"
  # On TERM or HUP the runner ends at once, while its job is still stopping the reviews; the job holds the
  # runner's lock until it ends.
  for _ in $(seq 100); do
    alive=""; while read -r p; do gone "$p" || alive=1; done < "$TQ/hung"
    if [ -z "$alive" ] && [ -z "$(ls -A "$TQ/tmp")" ] && flock -n "$RQ/run.lock" true; then break; fi
    sleep 0.1
  done
  took=$((SECONDS - t0)); signalled=$t0; rm -f "$TQ/hang"
}
for sig in INT TERM HUP; do
  stop_runner "$sig" "stop$sig"
  # The keep-awake helper ignores the signal; the runner's end closes its stdin, which ends it.
  awake_end_by $((signalled + 10))
  case "$sig" in INT) code=130 ;; TERM) code=143 ;; HUP) code=129 ;; esac
  assert "$sig: both sessions started"           test "$started" = 2
  assert "$sig: the runner ends by SIG$sig"      test "$stop_rc" = "$code"
  assert "$sig: both claude -p sessions stopped" test -z "$alive"
  assert "$sig: no temp files left"              test -z "$(ls -A "$TQ/tmp")"
  assert "$sig: at once, not after the sessions' 30 s" test "$took" -lt 10
  assert "$sig: the job stayed in running/"      test -n "$(find "$RQ/running" -name "*stop$sig.job")"
  assert "$sig: the runner's lock is free again" flock -n "$RQ/run.lock" true
  assert "$sig: the keep-awake helper had started" test "$(wc -l < "$TQ/awake.pids")" = 1
  assert "$sig: the helper ended within 10 s"    test "$(cat "$TQ/awake.ended" 2>/dev/null)" = "$(cat "$TQ/awake.pids")"
  assert "$sig: the helper's pid is gone"        test -z "$(awake_alive)"
  rm -f "$RQ"/running/*
done
# A Ctrl-C reaches the job too, so the runner ends only once both sessions have.
stop_runner INT stopINT2
assert "INT: the sessions ended before the runner" test -z "$alive_at_exit"
rm -f "$RQ"/running/*

# --- the keep-awake helper (the powershell.exe stub): one per job, held while it runs, released when it ends ---
# A job that merges: the helper's arguments, and it is alive during e2e (on_e2e notes it in $TQ/awake_held).
# The helper takes 0.5 s to end: the runner waits for it.
reset_pr; rm -f "$TQ/awake_held"; touch "$TQ/awake_slow"; mkwt awake
cat > "$TQ/on_e2e" <<'EOF'
p="$(tail -1 "$TQ/awake.pids")"
if kill -0 "$p" && [ ! -s "$TQ/awake.ended" ]; then touch "$TQ/awake_held"; fi
EOF
Q add --review none --tests none "$TMP/wt-awake" fix "Awake" >/dev/null; out="$(Q run)"
args="$(cat "$TQ/awake.args")"
for a in -NoProfile -NonInteractive '-Command ' SetThreadExecutionState 0x80000001 43200; do
  assert_contains "awake: the helper is given $a" "$args" "$a"
done
assert_not_contains "awake: not the display (0x80000003)" "$args" "0x80000003"
assert_not_contains "awake: not ES_DISPLAY_REQUIRED" "$args" "ES_DISPLAY_REQUIRED"
assert "awake: held while e2e runs"          test -e "$TQ/awake_held"
assert_contains "awake: the job merged"      "$out" "MERGED fix/awake"
assert "awake: one helper for the job"       test "$(wc -l < "$TQ/awake.pids")" = 1
assert "awake: released after a merge"       test "$(cat "$TQ/awake.ended" 2>/dev/null)" = "$(cat "$TQ/awake.pids")"
assert "awake: its pid is gone after a merge" test -z "$(awake_alive)"
assert "awake: its output not in a branch log" test ! -e "$RQ/logs/awake.log"
assert "awake: the helper doesn't hold the runner's lock" test -s "$TQ/awake.fds" -a -z "$(grep 'run\.lock' "$TQ/awake.fds")"
# A failed job releases it too.
reset_pr; touch "$TQ/e2e_fail"; mkwt awakefail
Q add --review none --tests none "$TMP/wt-awakefail" fix "Awake fail" >/dev/null; out="$(Q run)"
assert_contains "awake: the job failed"      "$out" "FAILED fix/awakefail: the full e2e suite failed"
assert "awake: released after a failed job"  test "$(cat "$TQ/awake.ended" 2>/dev/null)" = "$(cat "$TQ/awake.pids")"
assert "awake: its pid is gone after a failed job" test -z "$(awake_alive)"
# Two jobs: one helper each, none left after.
reset_pr; mkwt awake2a; mkwt awake2b
Q add --review none --tests none "$TMP/wt-awake2a" fix "A" >/dev/null; Q add --review none --tests none "$TMP/wt-awake2b" fix "B" >/dev/null
out="$(Q run)"
assert_contains "awake: two jobs, the first merged"  "$out" "MERGED fix/awake2a"
assert_contains "awake: two jobs, the second merged" "$out" "MERGED fix/awake2b"
assert "awake: two jobs, two helpers"        test "$(wc -l < "$TQ/awake.pids")" = 2
assert "awake: two jobs, two ended"          test "$(sort "$TQ/awake.ended" 2>/dev/null)" = "$(sort "$TQ/awake.pids")"
assert "awake: two jobs, none left running"  test -z "$(awake_alive)"
p1="$(sed -n 1p "$TQ/awake.pids")"; p2="$(sed -n 2p "$TQ/awake.pids")"
assert "awake: two jobs, the first's helper ended before the second's started" \
  test "$(paste -sd, "$TQ/awake.seq")" = "start $p1,end $p1,start $p2,end $p2"
# A kill -9 of the runner's pid alone: the orphaned job goes on (its npm hangs until $TQ/npm_go), but the
# helper ends, as the job doesn't hold its pipe.
reset_pr; rm -f "$TQ/npm_pid" "$TQ/npm_go"; touch "$TQ/e2e_fail"; mkwt awakekill
cat > "$TQ/on_e2e" <<'EOF'
echo "$PPID" > "$TQ/npm_pid"; for _ in $(seq 600); do [ -e "$TQ/npm_go" ] && break; sleep 0.05; done
EOF
Q add --review none --tests none "$TMP/wt-awakekill" fix "Awake kill" >/dev/null
PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" run "$R" </dev/null >/dev/null 2>&1 &
rpid=$!
for _ in $(seq 300); do [ -s "$TQ/npm_pid" ] && break; sleep 0.1; done
assert "awake, kill -9: the job reached e2e" test -s "$TQ/npm_pid"
kill -KILL "$rpid"; { wait "$rpid"; } 2>/dev/null
awake_end_by $((SECONDS + 10))
assert "awake, kill -9: the helper ended within 10 s" test "$(cat "$TQ/awake.ended" 2>/dev/null)" = "$(cat "$TQ/awake.pids")"
assert "awake, kill -9: its pid is gone"     test -z "$(awake_alive)"
assert "awake, kill -9: the orphaned job still ran" kill -0 "$(cat "$TQ/npm_pid")"
# The orphaned job holds the runner's lock until it ends.
touch "$TQ/npm_go"; for _ in $(seq 300); do flock -n "$RQ/run.lock" true && break; sleep 0.1; done
rm -f "$RQ"/failed/*awakekill*
# Without powershell.exe on PATH (also on WSL, where the real one is under /mnt/c): one line, the jobs as before.
mkdir -p "$TQ/bin-nops"; for f in "$TQ/bin/"*; do [ "${f##*/}" = powershell.exe ] || ln -sf "$f" "$TQ/bin-nops/"; done
nops_path="$TQ/bin-nops"; IFS=: read -ra dirs <<<"$PATH"
for d in "${dirs[@]}"; do [ -e "$d/powershell.exe" ] || nops_path+=":$d"; done
assert "awake: the test's PATH has no powershell.exe" test -z "$(PATH="$nops_path" command -v powershell.exe)"
reset_pr; mkwt nops1; mkwt nops2
Q add --review none --tests none "$TMP/wt-nops1" fix "A" >/dev/null; Q add --review none --tests none "$TMP/wt-nops2" fix "B" >/dev/null
out="$(PATH="$nops_path" bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null 2>&1)"
assert_contains "awake: no powershell.exe, says so" "$out" "pr-queue: repo: powershell.exe not found; Windows is not kept awake while the queue runs"
assert "awake: no powershell.exe, said once" test "$(grep -c 'powershell.exe not found' <<<"$out")" = 1
assert_contains "awake: no powershell.exe, the first merged"  "$out" "MERGED fix/nops1"
assert_contains "awake: no powershell.exe, the second merged" "$out" "MERGED fix/nops2"
assert "awake: no powershell.exe, no helper" test ! -e "$TQ/awake.pids"
# PR_QUEUE_AWAKE=0: no helper, no line.
reset_pr; mkwt awakeoff
Q add --review none --tests none "$TMP/wt-awakeoff" fix "Off" >/dev/null; out="$(PR_QUEUE_AWAKE=0 Q run)"
assert "awake=0: no helper"                  test ! -e "$TQ/awake.pids"
assert_not_contains "awake=0: no line"       "$out" "powershell.exe not found"
assert_contains "awake=0: merged"            "$out" "MERGED fix/awakeoff"
# Off, and without powershell.exe on PATH: no line either.
reset_pr; mkwt awakeoffnops
Q add --review none --tests none "$TMP/wt-awakeoffnops" fix "Off" >/dev/null
out="$(PR_QUEUE_AWAKE=0 PATH="$nops_path" bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null 2>&1)"
assert_not_contains "awake=0, no powershell.exe: no line" "$out" "powershell.exe not found"
assert_contains "awake=0, no powershell.exe: merged" "$out" "MERGED fix/awakeoffnops"
# A switch that is neither: run stops, the job stays queued.
reset_pr; mkwt awakebad
Q add --review none --tests none "$TMP/wt-awakebad" fix "Bad" >/dev/null; out="$(PR_QUEUE_AWAKE=yes Q run)"; rc=$?
assert_contains "awake=yes: refused"         "$out" "PR_QUEUE_AWAKE must be 0 (don't keep Windows awake) or 1, not 'yes'"
assert "awake=yes: exits with an error"      test "$rc" = 1
assert "awake=yes: the job stays queued"     test -n "$(find "$RQ/queue" -name '*awakebad.job')"
assert "awake=yes: no helper"                test ! -e "$TQ/awake.pids"
rm -f "$RQ"/queue/*awakebad*
# A helper that fails at once (WSL interop off) changes nothing; its output is kept in awake.log.
reset_pr; touch "$TQ/awake_fail"; rm -f "$RQ/awake.log"; mkwt awakeerr
Q add --review none --tests none "$TMP/wt-awakeerr" fix "Err" >/dev/null; out="$(Q run)"
assert "awake: a failing helper was started" test -s "$TQ/awake.pids"
assert_contains "awake: a failing helper, still merged" "$out" "MERGED fix/awakeerr"
assert_contains "awake: its output in awake.log" "$(cat "$RQ/awake.log" 2>/dev/null)" "interop off"

# --- a job left in running/ by a dead runner goes to failed/ ---
mkwt dead; printf 'worktree=%s\nbranch=fix/dead\n' "$TMP/wt-dead" > "$RQ/running/1-fix-dead.job"
out="$(Q run)";                              assert_contains "dead runner: reported" "$out" "fix/dead was left unfinished"
assert "dead runner: job in failed/"         in_failed dead
assert_contains "events: a dead runner's job is abandoned" "$(ev fix/dead 'failed(), one("job_failed")["job_id"], one("job_failed")["repo"]')" "('start/abandoned', '1-fix-dead', 'repo')"
assert_contains "events: with its worktree's sha" "$(ev fix/dead 'one("job_failed")["sha"]')" "$(git -C "$TMP/wt-dead" rev-parse HEAD)"

# --- a job whose process ends without failjob (here: a SIGKILL during its e2e run) goes to failed/, abandoned ---
# on_e2e kills the job's process: of the pr-queue.sh processes above the npm stub, the one just below the runner of
# `run <checkout>` (the topmost). With $TQ/kill_rm, it removes the worktree first.
cat > "$TQ/kill_job" <<'EOF'
p="$(awk '{ print $4 }' "/proc/$PPID/stat")"; chain=()   # from npm's parent up
while [ "$p" -gt 1 ] && grep -q 'pr-queue\.sh' "/proc/$p/cmdline" 2>/dev/null; do chain+=("$p"); p="$(awk '{ print $4 }' "/proc/$p/stat")"; done
[ -f "$TQ/kill_rm" ] && rm -rf "$(cat "$TQ/kill_rm")"
kill -KILL "${chain[-2]}"
EOF
for gone in "" 1; do
  reset_pr; mkwt "killed$gone"; sha="$(git -C "$TMP/wt-killed$gone" rev-parse HEAD)"
  rm -f "$TQ/kill_rm"; [ -z "$gone" ] || echo "$TMP/wt-killed$gone" > "$TQ/kill_rm"
  cp "$TQ/kill_job" "$TQ/on_e2e"
  Q add --review none --tests none "$TMP/wt-killed$gone" fix "Killed" >/dev/null; out="$(Q run "$R")"
  job_id="$(basename "$(find "$RQ/failed" -name "*killed$gone.job")" .job)"
  assert_contains "killed${gone:+, worktree gone}: did not finish" "$out" "$job_id did not finish; moved to failed/"
  assert "killed${gone:+, worktree gone}: job in failed/" in_failed "killed$gone"
  want_sha="'$sha'"; [ -z "$gone" ] || want_sha=None
  assert_contains "events: killed${gone:+, worktree gone}: abandoned at an unknown step" \
    "$(ev "fix/killed$gone" 'evs[-1]["event"], failed(), evs[-1]["job_id"], evs[-1]["repo"], evs[-1]["sha"]')" \
    "('job_failed', 'unknown/abandoned', '$job_id', 'repo', $want_sha)"
done
git -C "$R" worktree prune; rm -f "$TQ/kill_rm" "$TQ/kill_job"

# --- one runner at a time per repo, and the lock command ---
reset_pr; mkwt busy2; Q add "$TMP/wt-busy2" fix "Busy" >/dev/null
hold "$RQ/run.lock"
out="$(Q run)";                              assert_contains "second runner exits" "$out" "repo: a runner is already working on the queue"
assert "second runner: the job stays queued" test -n "$(find "$RQ/queue" -name '*busy2.job')"
release; rm -f "$RQ"/queue/*
# `lock` waits while another process holds e2e.lock. $TQ/order gets "ran" from the command and "released" just
# before the release: the order shows whether it waited. The release comes once the lock command has become a
# flock (or its command has run), and 1 s more, in which a command that didn't wait shows up.
rm -f "$TQ/order"; : > "$TQ/order"
hold "$PR_QUEUE_DIR/e2e.lock"
# shellcheck disable=SC2016  # expands in the locked command
bash "$ROOT/scripts/queue/pr-queue.sh" lock sh -c 'echo ran >> "$TQ/order"; exit 7' </dev/null >/dev/null 2>&1 &
lpid=$!
for _ in $(seq 600); do
  [ -s "$TQ/order" ] && break
  [ "$(head -z -n 1 "/proc/$lpid/cmdline" 2>/dev/null | tr -d '\0')" = flock ] && break
  sleep 0.05
done
for _ in $(seq 20); do [ -s "$TQ/order" ] && break; sleep 0.05; done
echo released >> "$TQ/order"; release
wait "$lpid"; rc=$?
assert "lock: the command runs only once the e2e lock is free" test "$(paste -sd, "$TQ/order")" = released,ran
assert "lock: returns the command's exit code" test "$rc" = 7

# --- each repo has its own queue ---
# R2: a second main checkout (a clone of the same origin, so the stubs work), with its own queue. Its jobs fail at
# the e2e run, before any PR, so both repos' jobs can run at the same time.
R2="$TMP/repo2"; git clone -q "$TMP/origin.git" "$R2" 2>/dev/null; RQ2="$PR_QUEUE_DIR/repos/repo2"
mkwt2() {
  git -C "$R2" worktree add -q "$TMP/wt2-$1" -b "fix/$1" origin/main 2>/dev/null
  echo "$1" > "$TMP/wt2-$1/$1.txt"; git -C "$TMP/wt2-$1" add -A && git -C "$TMP/wt2-$1" commit -q -m "$1"
}
reset_pr; mkwt one; mkwt2 two
out="$(Q add "$TMP/wt2-two" fix "Two")"
assert_contains "repos: add names the repo's queue" "$out" "in the queue of repo2"
assert "repos: queued in its repo's queue"   test -n "$(find "$RQ2/queue" -name '*two.job')"
assert "repos: not in the other repo's"      test -z "$(find "$RQ/queue" -name '*two.job')"
assert "repos: the repo's checkout recorded" test "$(cat "$RQ2/checkout")" = "$R2"
Q add "$TMP/wt-one" fix "One" >/dev/null
out="$(Q status)"
assert_contains "repos: status shows each repo" "$out" "repo2 ($R2):"
assert_contains "repos: and its jobs"        "$out" "fix/two"
# A runner busy on one repo doesn't hold up another repo's jobs.
hold "$RQ/run.lock"
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"; touch "$TQ/e2e_fail"
release
assert_contains "repos: the busy repo is skipped" "$out" "repo: a runner is already working on the queue"
assert_contains "repos: and named at the end, once" "$out" "jobs left in the queue of: repo (see above)"
assert_contains "repos: the other repo's job ran" "$out" "fix/two"
assert "repos: its result in its own log"    grep -q "fix/two" "$RQ2/results.log"
assert "repos: not in the other repo's log"  test -z "$(grep "fix/two" "$RQ/results.log")"
assert "repos: the busy repo's job still queued" test -n "$(find "$RQ/queue" -name '*one.job')"
# `run <checkout>` works on that checkout's repo only.
reset_pr; touch "$TQ/e2e_fail"; mkwt2 three; Q add "$TMP/wt2-three" fix "Three" >/dev/null
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run "$TMP/wt-one")"
assert_contains "run <checkout>: that repo's job" "$out" "fix/one"
assert_not_contains "run <checkout>: not another repo's" "$out" "fix/three"
assert "run <checkout>: the other job still queued" test -n "$(find "$RQ2/queue" -name '*three.job')"
out="$(Q run "$TMP/plain")";                 assert_contains "run <checkout>: not a checkout" "$out" "is not a git checkout"
# Both repos at once: each runner gets its job, and the e2e runs still take turns under the shared lock.
# A setsid stub records PR_QUEUE_CHILD for each repo's runner, then runs the real setsid.
reset_pr; rm -f "$TQ/e2e_fail"; mkwt four
Q add "$TMP/wt-four" fix "Four" >/dev/null
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\necho "child=${PR_QUEUE_CHILD:-}" >> "$TQ/setsid.log"\nexec %q "$@"\n' "$(command -v setsid)" > "$TQ/bin/setsid"
chmod +x "$TQ/bin/setsid"; : > "$TQ/setsid.log"
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 PR_QUEUE_MERGE=0 Q run)"
rm -f "$TQ/bin/setsid"
assert_contains "both repos: one ran"        "$out" "fix/four"
assert_contains "both repos: the other ran"  "$out" "fix/three"
assert "both repos: every e2e run under the lock" test -z "$(grep unlocked "$TQ/npm.log")"
assert "both repos: queues empty"            test -z "$(find "$RQ/queue" "$RQ2/queue" -name '*.job')"
assert "both repos: each runner marked as a repo's runner" test "$(grep -cx 'child=1' "$TQ/setsid.log")" = 2
assert "both repos: the jobs don't inherit the mark" test -z "$(grep PR_QUEUE_CHILD "$TQ/npm.log")"
# A repo's runner that gets to the every-repo path stops there instead of starting runners of its own.
reset_pr; mkwt child; Q add "$TMP/wt-child" fix "Child" >/dev/null
out="$(PR_QUEUE_CHILD=1 PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"; rc=$?
assert_contains "repo's runner: refuses to start runners" "$out" "a repo's runner must not start runners for every repo"
assert "repo's runner: exits with an error"  test "$rc" = 1
assert "repo's runner: the job stays queued" test -n "$(find "$RQ/queue" -name '*child.job')"
rm -f "$RQ"/queue/*
# A job queued to another repo while one repo's runner works starts at once, not after that repo's queue: the
# first job's e2e run queues it, then waits (up to 10 s) until it is running before it ends.
reset_pr; rm -f "$TQ/next_started"; touch "$TQ/e2e_fail"; mkwt first; mkwt second; mkwt2 next
{ printf 'PATH=%q bash %q add %q fix Next >/dev/null\n' "$TQ/bin:$PATH" "$ROOT/scripts/queue/pr-queue.sh" "$TMP/wt2-next"
  # shellcheck disable=SC2016  # expands when on_e2e runs
  printf 'for _ in $(seq 100); do [ -n "$(find %q -name "*next.job")" ] && { touch %q; break; }; sleep 0.1; done\n' \
    "$RQ2/running" "$TQ/next_started"; } > "$TQ/on_e2e"
Q add "$TMP/wt-first" fix "First" >/dev/null; Q add "$TMP/wt-second" fix "Second" >/dev/null
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"
assert "no wait: the other repo's job started during the first job's e2e" test -f "$TQ/next_started"
assert_contains "no wait: it ran"            "$out" "FAILED fix/next"
assert_contains "no wait: the first repo's jobs ran" "$out" "FAILED fix/second"
assert "no wait: no job left queued"         test -z "$(find "$RQ/queue" "$RQ2/queue" -name '*.job')"
# A repo whose runner has ended gets a new one for a job queued to it later, while another repo's runner still
# works (its review sessions hang). The first job's e2e run (1 s) outlasts several polls: a repo whose runner
# still works isn't taken for one that another runner holds, and so isn't left out.
reset_pr; rm -rf "$TQ/hung"; touch "$TQ/e2e_fail" "$TQ/hang"; mkwt slow; mkwt2 b1; mkwt2 b2
echo 'sleep 1' > "$TQ/on_e2e"
Q add "$TMP/wt-slow" fix "Slow" >/dev/null
Q add --review none --tests none "$TMP/wt2-b1" fix "B1" >/dev/null
PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null >"$TQ/ended.out" 2>&1 & rpid=$!
for _ in $(seq 100); do grep -q "fix/b1" "$RQ2/results.log" 2>/dev/null && flock -n "$RQ2/run.lock" true && break; sleep 0.1; done
Q add --review none --tests none "$TMP/wt2-b2" fix "B2" >/dev/null
for _ in $(seq 100); do grep -q "fix/b2" "$RQ2/results.log" 2>/dev/null && break; sleep 0.1; done
assert "ended runner: a job queued to its repo later runs" grep -q "fix/b2" "$RQ2/results.log"
assert "ended runner: while the other repo's job still works" test -n "$(find "$RQ/running" -name '*slow.job')"
assert_not_contains "ended runner: no working repo left out" "$(cat "$TQ/ended.out")" "a runner is already working"
kill -TERM "$rpid"; { wait "$rpid"; } 2>/dev/null
rm -f "$TQ/hang" "$RQ"/running/*
# A repo whose queue another runner has when this one starts gets a runner of this one once that runner ends,
# while this one still works on another repo, and is said once.
reset_pr; rm -f "$TQ/held_started"; touch "$TQ/e2e_fail"; mkwt work; mkwt2 held
# The other runner holds repo2's queue (hold) until the first job's e2e run sees the busy line. That run then
# lets go and waits (up to 30 s) until repo2's job is running (its own e2e run waits for the lock this one holds,
# so it has no result before this run ends), so this runner is still working meanwhile. It then touches a marker.
Q add "$TMP/wt-work" fix "Work" >/dev/null; Q add --review none --tests none "$TMP/wt2-held" fix "Held" >/dev/null
# shellcheck disable=SC2016  # expands when on_e2e runs
printf 'for _ in $(seq 600); do grep -q "repo2: a runner is already working" %q && break; sleep 0.05; done
touch %q
for _ in $(seq 600); do [ -n "$(find %q -name "*held.job" 2>/dev/null)" ] && { touch %q; break; }; sleep 0.05; done\n' \
  "$TQ/busy.out" "$TQ/release" "$RQ2/running" "$TQ/held_started" > "$TQ/on_e2e"
hold "$RQ2/run.lock"
PR_QUEUE_POLL=0.2 PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run > "$TQ/busy.out"; out="$(cat "$TQ/busy.out")"
release; rm -f "$TQ/on_e2e"
assert_contains "busy repo: said it was busy" "$out" "repo2: a runner is already working on the queue"
assert "busy repo: said once"                test "$(grep -c "repo2: a runner is already working" <<<"$out")" = 1
assert "busy repo: its job started while this runner worked" test -e "$TQ/held_started"
assert "busy repo: its job ran once the lock was free" grep -q "fix/held" "$RQ2/results.log"
assert_not_contains "busy repo: not left out at the end" "$out" "jobs left in the queue of"
assert "busy repo: no job left queued"       test -z "$(find "$RQ/queue" "$RQ2/queue" -name '*.job')"
# A busy repo whose runner empties its queue while this one works on another repo isn't named at the end.
reset_pr; touch "$TQ/e2e_fail"; mkwt work2; mkwt2 emptied
# As above, but the first job's e2e run empties repo2's queue (as its runner would) before it lets go.
Q add "$TMP/wt-work2" fix "Work2" >/dev/null; Q add "$TMP/wt2-emptied" fix "Emptied" >/dev/null
# shellcheck disable=SC2016  # expands when on_e2e runs
printf 'for _ in $(seq 600); do grep -q "repo2: a runner is already working" %q && break; sleep 0.05; done
rm -f %q/queue/*; touch %q\n' "$TQ/busy.out" "$RQ2" "$TQ/release" > "$TQ/on_e2e"
hold "$RQ2/run.lock"
PR_QUEUE_POLL=0.2 PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run > "$TQ/busy.out"; out="$(cat "$TQ/busy.out")"
release; rm -f "$TQ/on_e2e"
assert_contains "busy repo, emptied: said it was busy" "$out" "repo2: a runner is already working on the queue"
assert_contains "busy repo, emptied: the queues are empty" "$out" "pr-queue: the queues are empty"
assert_not_contains "busy repo, emptied: not named at the end" "$out" "jobs left in the queue of"
# A job queued in another repo while the runner works is run too.
reset_pr; touch "$TQ/e2e_fail"; mkwt early; mkwt2 late
printf 'PATH=%q bash %q add %q fix Late >/dev/null\n' "$TQ/bin:$PATH" "$ROOT/scripts/queue/pr-queue.sh" "$TMP/wt2-late" > "$TQ/on_e2e"
Q add "$TMP/wt-early" fix "Early" >/dev/null
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"
assert_contains "late job: the first job ran" "$out" "FAILED fix/early"
assert_contains "late job: the one queued meanwhile ran too" "$out" "FAILED fix/late"
assert "late job: no job left queued"        test -z "$(find "$RQ/queue" "$RQ2/queue" -name '*.job')"
assert_contains "late job: then the queues are empty" "$out" "pr-queue: the queues are empty"
# A job queued in a third repo while two repos' runners work is run too, in a round after theirs.
R3="$TMP/repo3"; git clone -q "$TMP/origin.git" "$R3" 2>/dev/null; RQ3="$PR_QUEUE_DIR/repos/repo3"
git -C "$R3" worktree add -q "$TMP/wt3-later" -b fix/later origin/main 2>/dev/null
echo later > "$TMP/wt3-later/later.txt"; git -C "$TMP/wt3-later" add -A; git -C "$TMP/wt3-later" commit -q -m later
reset_pr; touch "$TQ/e2e_fail"; mkwt both1; mkwt2 both2
printf 'PATH=%q bash %q add %q fix Later >/dev/null\n' "$TQ/bin:$PATH" "$ROOT/scripts/queue/pr-queue.sh" "$TMP/wt3-later" > "$TQ/on_e2e"
Q add "$TMP/wt-both1" fix "Both 1" >/dev/null; Q add "$TMP/wt2-both2" fix "Both 2" >/dev/null
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"
assert_contains "late job after two repos: one ran" "$out" "FAILED fix/both1"
assert_contains "late job after two repos: the other ran" "$out" "FAILED fix/both2"
assert_contains "late job after two repos: the third repo's ran too" "$out" "FAILED fix/later"
assert "late job after two repos: no job left queued" test -z "$(find "$RQ3/queue" -name '*.job')"
rm -rf "$RQ3"
# A repo whose runner fails is left out of the next rounds, so the runner ends, and the end says so.
reset_pr; touch "$TQ/e2e_fail"; mkwt live; mkwt2 orphaned
Q add "$TMP/wt-live" fix "Live" >/dev/null; Q add "$TMP/wt2-orphaned" fix "Orphaned" >/dev/null
echo "$TMP/no-such-checkout" > "$RQ2/checkout"
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 PATH="$TQ/bin:$PATH" timeout 120 bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null 2>&1)"; rc=$?
assert "given up: the runner ends"           test "$rc" != 124
assert_contains "given up: the other repo's job ran" "$out" "FAILED fix/live"
assert_contains "given up: says why"         "$out" "$TMP/no-such-checkout is not a git checkout"
assert_contains "given up: says which queue has jobs left" "$out" "jobs left in the queue of: repo2 (see above)"
assert "given up: its job still queued"      test -n "$(find "$RQ2/queue" -name '*orphaned.job')"
echo "$R2" > "$RQ2/checkout"; rm -f "$RQ2"/queue/*
# A repo whose folder has the same name as another repo's gets a queue of its own.
mkdir -p "$TMP/elsewhere"; git clone -q "$TMP/origin.git" "$TMP/elsewhere/repo" 2>/dev/null
git -C "$TMP/elsewhere/repo" worktree add -q "$TMP/wt3-same" -b fix/same origin/main 2>/dev/null
echo same > "$TMP/wt3-same/same.txt"; git -C "$TMP/wt3-same" add -A; git -C "$TMP/wt3-same" commit -q -m same
out="$(Q add "$TMP/wt3-same" fix "Same")"
assert_contains "same name: a queue of its own" "$out" "in the queue of repo-"
assert "same name: not in the first repo's"  test -z "$(find "$RQ/queue" -name '*same.job')"
rm -rf "$PR_QUEUE_DIR"/repos/repo-*

# A signal to the runner of several repos stops each repo's runner, its job and its review sessions before it
# ends itself: a Ctrl-C (INT to its process group), a kill (TERM) or a hangup (HUP) of its pid.
for sig in INT TERM HUP; do
  reset_pr; rm -rf "$TQ/hung" "$TQ/tmp"; mkdir -p "$TQ/tmp"; touch "$TQ/hang"; mkwt "sig$sig"; mkwt2 "sig2$sig"
  Q add "$TMP/wt-sig$sig" fix "A" >/dev/null; Q add "$TMP/wt2-sig2$sig" fix "B" >/dev/null
  # A long poll: the signal must end the runner's sleep, not wait for it.
  PR_QUEUE_POLL=30 PATH="$TQ/bin:$PATH" TMPDIR="$TQ/tmp" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
    bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null >/dev/null 2>&1 &
  rpid=$!
  # Up to 30 s: with another suite running at the same time (a second checkout), 10 s was once not enough.
  for _ in $(seq 300); do [ "$(wc -l 2>/dev/null < "$TQ/hung")" = 4 ] && break; sleep 0.1; done
  assert "several repos, $sig: all four sessions started" test "$(wc -l < "$TQ/hung")" = 4
  t0=$SECONDS
  if [ "$sig" = INT ]; then kill -INT -- "-$rpid"; else kill -"$sig" "$rpid"; fi
  { wait "$rpid"; } 2>/dev/null; rc=$?
  took=$((SECONDS - t0))
  alive_at_exit=""; while read -r p; do gone "$p" || alive_at_exit=1; done < "$TQ/hung"
  case "$sig" in INT) code=130 ;; TERM) code=143 ;; HUP) code=129 ;; esac
  assert "several repos, $sig: ends by SIG$sig" test "$rc" = "$code"
  assert "several repos, $sig: every session stopped before it ended" test -z "$alive_at_exit"
  assert "several repos, $sig: at once, not after the sessions' 30 s" test "$took" -lt 10
  assert "several repos, $sig: no temp files left" test -z "$(ls -A "$TQ/tmp")"
  assert "several repos, $sig: both runners' locks free" flock -n "$RQ/run.lock" flock -n "$RQ2/run.lock" true
  rm -f "$TQ/hang" "$RQ"/running/* "$RQ2"/running/*
done

finish
