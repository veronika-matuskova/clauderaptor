# shellcheck shell=bash
# Tests for pr-queue.sh (a repo's runner restarts itself when scripts/queue/ changes). The shared setup is in
# tests/pr_queue_lib.sh. Covers these behaviours of pr-queue.sh (run_repo, queue_tree, PR_QUEUE_LOCK_PID):
#   - the next job after a change runs with the new pr-queue.sh and events.sh; the restart line; no job is lost or run twice
#   - the restart keeps the process, its group and the lock, and gives the new script its arguments and environment
#   - a job's leftover process with the lock's fd open doesn't stop the restarted runner; another pid in PR_QUEUE_LOCK_PID does nothing
#   - no restart: no change in scripts/queue/, an id git can't read, no job left
#   - run <worktree> with the worktree gone, a crashed job before the restart, a TERM after it, a restart per change
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
export RQ R

# The queue runs from a copy in a git repo of its own, so that the jobs' stub scripts can commit changes to it.
export CLR="$TMP/clr" CQ="$TMP/clr/scripts/queue"
# C <command...>: the copy's pr-queue.sh. A runner that restarts without end is stopped after 120 s.
C() { PATH="$TQ/bin:$PATH" timeout 120 bash "$CQ/pr-queue.sh" "$@" </dev/null 2>&1; }
RESTARTING="restarting with the new version"
# fresh [nogit]: a new copy (a git repo, unless nogit), and empty queues.
fresh() {
  reset_pr; rm -rf "$CLR"; mkdir -p "$CLR/scripts"
  cp -r "$ROOT/scripts/queue" "$CLR/scripts/"; cp "$ROOT/scripts/capped.sh" "$CLR/scripts/"
  [ "${1:-}" = nogit ] || { git init -q -b main "$CLR"; git -C "$CLR" add -A; git -C "$CLR" commit -q -m init; }
  rm -f "$RQ"/{queue,running,failed,done}/* "$RQ/results.log" "$TQ/marks" "$TQ/on_e2e" "$TQ/on_checks"
}
# queue <name>...: a queued job without reviews for each, on branch fix/<name>.
queue() { local n; for n in "$@"; do mkwt "$n"; C add --review none --tests none "$TMP/wt-$n" fix "$n" >/dev/null; done; }
head_of() { git -C "$CLR" rev-parse --short HEAD; }
restarts() { grep -cF "$RESTARTING" <<<"$1"; }
# line_of <text> <needle>: the number of the first line with it.
line_of() { grep -nF -m1 -- "$2" <<<"$1" | cut -d: -f1; }
# called through assert
# shellcheck disable=SC2329
no_jobs() { local d; for d in "$@"; do [ -z "$(ls -A "$RQ/$d")" ] || return 1; done; }

# For the jobs' stub scripts. All write a new file and move it into place: bash still reads the old one.
# mark: the copy's new pr-queue.sh and events.sh log each job they work on in $TQ/marks.
cat > "$TQ/bin/mark" <<'EOF'
#!/usr/bin/env bash
sed 's|^  emit job_started$|&; echo "queue $BRANCH" >> "$TQ/marks"|' "$CQ/pr-queue.sh" > "$CQ/new"; mv "$CQ/new" "$CQ/pr-queue.sh"
{ cat "$CQ/events.sh"; cat <<'EOS'
eval "old_$(declare -f emit)"
emit() { if [ "$1" = job_started ]; then echo "events $EV_BRANCH" >> "$TQ/marks"; fi; old_emit "$@"; }
EOS
} > "$CQ/new"; mv "$CQ/new" "$CQ/events.sh"
EOF
# change [file]: commits a new pr-queue.sh: the file, else the current one with one more comment.
cat > "$TQ/bin/change" <<'EOF'
#!/usr/bin/env bash
if [ $# -gt 0 ]; then cp "$1" "$CQ/new"; else { cat "$CQ/pr-queue.sh"; echo "# changed"; } > "$CQ/new"; fi
mv "$CQ/new" "$CQ/pr-queue.sh"; git -C "$CLR" add -A; git -C "$CLR" commit -q -m change
EOF
# chain: the pids of the "run <checkout>" processes above, from the bottom up: the last is the runner, the one before
# it the job.
cat > "$TQ/bin/chain" <<'EOF'
#!/usr/bin/env bash
p=$PPID
while [ "$p" -gt 1 ]; do
  [ "$(tr '\0' ' ' < "/proc/$p/cmdline")" != "bash $CQ/pr-queue.sh run $R " ] || echo "$p"
  p="$(awk '{ print $4 }' "/proc/$p/stat")"
done
EOF
chmod +x "$TQ/bin/mark" "$TQ/bin/change" "$TQ/bin/chain"

# --- the next job runs with the new pr-queue.sh and events.sh, and the restart says so once ---
fresh; queue new1 new2; old="$(head_of)"
echo 'mark; change' > "$TQ/on_e2e"
out="$(C run "$R")"; new="$(head_of)"
assert "new version: the setup committed a change" test "$old" != "$new"
assert "new version: both files are new for the second job, and only for it" \
  test "$(sort "$TQ/marks")" = "$(printf 'events fix/new2\nqueue fix/new2')"
assert "restart line: whole, with both commits, once" \
  test "$(grep -F "$RESTARTING" <<<"$out")" = "pr-queue: repo: scripts/queue/ changed ($old -> $new); restarting with the new version"
assert_contains "new version: the first merged"  "$out" "MERGED fix/new1"
assert_contains "new version: the second merged" "$out" "MERGED fix/new2"

# --- no job is lost, run twice or given up ---
fresh; queue keep1 keep2 keep3
echo change > "$TQ/on_e2e"
out="$(C run "$R")"
assert "three jobs: one restart" test "$(restarts "$out")" = 1
for n in keep1 keep2 keep3; do
  assert "three jobs: $n merged once" test "$(grep -c "MERGED fix/$n:" "$RQ/results.log")" = 1
  assert "three jobs: $n in done/" in_done "$n"
done
assert "three jobs: three results in all" test "$(wc -l < "$RQ/results.log")" = 3
assert "three jobs: queue/, running/ and failed/ are empty" no_jobs queue running failed
assert_not_contains "three jobs: none left unfinished" "$out" "left unfinished"

# --- the new script's arguments, environment and process, and the lock held without a gap ---
# The new version is a stub that logs what it gets. It exits 1, so that the plain run doesn't start it again.
cat > "$TQ/stub.sh" <<'EOF'
#!/usr/bin/env bash
{ echo "args=$*"; echo "process=$$ $(ps -o pgid= -p $$ | tr -d ' ')"
  echo "lock_pid=${PR_QUEUE_LOCK_PID-unset}"; echo "child=${PR_QUEUE_CHILD-unset}"
  if flock -n "$RQ/run.lock" true; then echo lock=free; else echo lock=held; fi
  echo "queued=$(cd "$RQ/queue" && echo *.job)"; } >> "$TQ/stub.log"
exit 1
EOF
for how in "run <checkout>" "plain run"; do
  fresh; rm -f "$TQ/stub.log" "$TQ/before"; name="env${how%% *}"; queue "${name}1" "${name}2"
  cat > "$TQ/on_e2e" <<'EOF'
p="$(chain | tail -1)"; echo "$p $(ps -o pgid= -p "$p" | tr -d ' ')" > "$TQ/before"; change "$TQ/stub.sh"
EOF
  if [ "$how" = "plain run" ]; then args=(); child=1; else args=("$R"); child="unset"; fi
  second="$(basename "$(find "$RQ/queue" -name "*${name}2.job")")"
  C run "${args[@]}" >/dev/null
  log="$(cat "$TQ/stub.log")"; before="$(cat "$TQ/before")"
  assert "$how: the setup found the runner" test -n "${before%% *}"
  assert "$how: the new script starts once" test "$(grep -c '^args=' <<<"$log")" = 1
  assert "$how: its arguments are run <main checkout>" grep -qxF "args=run $R" <<<"$log"
  assert "$how: the same pid and process group" grep -qxF "process=$before" <<<"$log"
  assert "$how: PR_QUEUE_LOCK_PID is the pid" grep -qxF "lock_pid=${before%% *}" <<<"$log"
  assert "$how: PR_QUEUE_CHILD is $child" grep -qxF "child=$child" <<<"$log"
  assert "$how: the lock is held" grep -qxF "lock=held" <<<"$log"
  assert "$how: the second job is still queued" grep -qxF "queued=$second" <<<"$log"
  assert "$how: the lock is free once it ended" flock -n "$RQ/run.lock" true
done

# --- a leftover process of a job, with the lock's fd open, doesn't stop the restarted runner ---
# Started in on_checks, not on_e2e: there it would also hold the e2e lock.
fresh; rm -f "$TQ/leftover"; queue left1 left2
cat > "$TQ/on_checks" <<'EOF'
sleep 120 </dev/null >/dev/null 2>&1 & echo "$!" > "$TQ/leftover"
change
EOF
out="$(C run "$R")"; pid="$(cat "$TQ/leftover")"
# shellcheck disable=SC2329  # called through assert
has_lock_open() { local f; for f in "/proc/$1"/fd/*; do [ "$f" -ef "$RQ/run.lock" ] && return 0; done; return 1; }
assert "leftover: setup: it is alive" kill -0 "$pid"
assert "leftover: setup: it has run.lock open" has_lock_open "$pid"
kill "$pid"
assert "leftover: one restart" test "$(restarts "$out")" = 1
assert_contains "leftover: the second job merged" "$out" "MERGED fix/left2"
assert_not_contains "leftover: the lock isn't taken for another runner's" "$out" "a runner is already working on the queue"

# --- PR_QUEUE_LOCK_PID with another pid doesn't skip the lock ---
fresh; queue otherpid; hold "$RQ/run.lock"
out="$(PR_QUEUE_LOCK_PID=1 C run "$R")"
assert "another pid: the job stays queued" test -n "$(find "$RQ/queue" -name '*otherpid.job')"
release
assert "another pid: says the lock is taken" test "$out" = "pr-queue: repo: a runner is already working on the queue"

# --- the jobs of a restarted runner don't inherit its variables ---
fresh; rm -f "$TQ/job_env"; queue inherit1 inherit2
# shellcheck disable=SC2016  # expands in the job
echo 'echo "lock_pid=${PR_QUEUE_LOCK_PID+set} child=${PR_QUEUE_CHILD+set}" > "$TQ/job_env"' > "$TQ/next_e2e"
# shellcheck disable=SC2016
echo 'change; cp "$TQ/next_e2e" "$TQ/on_e2e"' > "$TQ/on_checks"
out="$(C run)"
assert "jobs' environment: one restart" test "$(restarts "$out")" = 1
assert "jobs' environment: neither variable is set" test "$(cat "$TQ/job_env")" = "lock_pid= child="

# --- no restart without a change in scripts/queue/ ---
fresh; queue same1 same2; old="$(head_of)"
# shellcheck disable=SC2016
echo 'echo "# x" >> "$CLR/scripts/capped.sh"; git -C "$CLR" commit -qam other' > "$TQ/on_e2e"
out="$(C run "$R")"
assert "another file: the setup committed a change" test "$old" != "$(head_of)"
assert_contains "another file: the second job merged" "$out" "MERGED fix/same2"
assert_not_contains "another file: no restart" "$out" "$RESTARTING"

# --- no restart when git can't read an id: at the start, or later ---
# Each job leaves a new version on disk, which would mark the second job.
# shellcheck disable=SC2016  # they expand in the job
for c in started-without-git git-gone not-in-commit; do
  case "$c" in
    started-without-git) fresh nogit; do='mark; git init -q -b main "$CLR"; git -C "$CLR" add -A; git -C "$CLR" commit -q -m init' ;;
    git-gone) fresh; do='mark; change; mv "$CLR/.git" "$CLR/moved.git"' ;;
    not-in-commit) fresh; do='mark; change; git -C "$CLR" rm -rq --cached scripts/queue; git -C "$CLR" commit -q -m removed' ;;
  esac
  queue "$c-1" "$c-2"; echo "$do" > "$TQ/on_e2e"
  out="$(C run "$R")"
  case "$c" in
    started-without-git) assert "$c: setup: now it is a repo" git -C "$CQ" rev-parse --verify -q HEAD:./ ;;
    git-gone) assert "$c: setup: the repo is gone" test ! -e "$CLR/.git" -a -d "$CLR/moved.git" ;;
    not-in-commit) assert "$c: setup: the folder is on disk, not in the commit" \
      test -f "$CQ/pr-queue.sh" -a "$(git -C "$CLR" ls-tree -r --name-only HEAD)" = scripts/capped.sh ;;
  esac
  assert "$c: setup: the new version is on disk" grep -qF '/marks"' "$CQ/pr-queue.sh"
  assert_contains "$c: the second job merged" "$out" "MERGED fix/$c-2"
  assert "$c: with the old version" test ! -e "$TQ/marks"
  assert_not_contains "$c: no restart" "$out" "$RESTARTING"
  assert_not_contains "$c: no git error" "$out" "fatal:"
done

# --- a change during the last job causes no restart ---
fresh; queue last; old="$(head_of)"; echo change > "$TQ/on_e2e"
out="$(C run "$R")"
assert "last job: the setup committed a change" test "$old" != "$(head_of)"
assert_contains "last job: the queue is empty" "$out" "pr-queue: repo: the queue is empty"
assert_not_contains "last job: no restart" "$out" "$RESTARTING"

# --- run <worktree>, with the worktree removed by its job's merge ---
fresh; queue gone1 gone2; echo change > "$TQ/on_e2e"
out="$(C run "$TMP/wt-gone1")"
assert "worktree: the merge removed it" test ! -e "$TMP/wt-gone1"
assert "worktree: one restart" test "$(restarts "$out")" = 1
assert_contains "worktree: the second job merged" "$out" "MERGED fix/gone2"

# --- a crashed job is reported before the restart, and only once ---
fresh; queue crash1 crash2
# shellcheck disable=SC2016
echo 'change; kill -KILL "$(chain | tail -2 | head -1)"' > "$TQ/on_e2e"
out="$(C run "$R")"
at="$(line_of "$out" "fix-crash1 did not finish; moved to failed/")"; then_at="$(line_of "$out" "$RESTARTING")"
assert "crash: reported, then the restart" test "${at:-0}" -gt 0 -a "${at:-0}" -lt "${then_at:-0}"
assert "crash: reported once" test "$(grep -c 'did not finish' <<<"$out")" = 1
assert_not_contains "crash: not left unfinished too" "$out" "left unfinished"
assert "crash: the job in failed/" in_failed crash1
assert "crash: one job_failed event, abandoned" test "$(ev fix/crash1 'failed()')" = unknown/abandoned
assert_contains "crash: the second job merged" "$out" "MERGED fix/crash2"

# --- a TERM to the top-level run stops the restarted runner and its job ---
fresh; rm -f "$TQ/hung"; queue term1; mkwt term2; C add "$TMP/wt-term2" fix "Term" >/dev/null
echo change > "$TQ/on_e2e"; touch "$TQ/hang"
PATH="$TQ/bin:$PATH" bash "$CQ/pr-queue.sh" run </dev/null >"$TQ/term.out" 2>&1 &
rpid=$!
for _ in $(seq 300); do [ "$(wc -l 2>/dev/null < "$TQ/hung")" = 2 ] && break; sleep 0.1; done
assert "TERM: setup: both sessions of the second job hang" test "$(wc -l < "$TQ/hung")" = 2
assert "TERM: setup: after a restart" test "$(restarts "$(cat "$TQ/term.out")")" = 1
t0=$SECONDS; kill -TERM "$rpid"; { wait "$rpid"; } 2>/dev/null; rc=$?; took=$((SECONDS - t0))
alive=""; while read -r p; do gone "$p" || alive=1; done < "$TQ/hung"
assert "TERM: the run ends by SIGTERM" test "$rc" = 143
assert "TERM: no session is alive" test -z "$alive"
assert "TERM: the lock is free" flock -n "$RQ/run.lock" true
assert "TERM: within 10 s" test "$took" -lt 10
rm -f "$TQ/hang"

# --- each later change causes its own restart ---
fresh; queue each1 each2 each3; c0="$(head_of)"
# shellcheck disable=SC2016
echo 'change; git -C "$CLR" rev-parse --short HEAD > "$TQ/c1"; echo change > "$TQ/on_e2e"' > "$TQ/on_checks"
out="$(C run "$R")"; c1="$(cat "$TQ/c1")"; c2="$(head_of)"
assert "two changes: two restarts, the second from the first's new commit" \
  test "$(grep -F "$RESTARTING" <<<"$out" | sed 's/.*(\(.*\)).*/\1/' | paste -sd,)" = "$c0 -> $c1,$c1 -> $c2"
assert_contains "two changes: the third job merged" "$out" "MERGED fix/each3"

finish
