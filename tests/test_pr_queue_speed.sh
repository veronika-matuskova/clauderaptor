# shellcheck shell=bash
# Tests for pr-queue.sh (the speed check, the other failures, checks, merge, events). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - e2e fails: no PR
#   - the speed check before e2e: under the e2e lock, against the median of the stored baseline
#   - the other failures before the PR: git fetch, no pass recorded after a passing e2e run, git push
#   - checks fail: PR left open, not merged; a fix is re-queued, pushed to the same PR with a fresh pass line
#   - checks: none yet, then pending, then pass; a cancelled check fails
#   - the PR's head lags behind the push: checks are read only once it shows the pushed commit
#   - a commit made while the job runs is kept, not deleted with the branch
#   - the main checkout is pulled despite untracked files; a change to a tracked file blocks the pull, and it says so
#   - merging fails: job failed, nothing removed
#   - no scripts/create-pr.sh: gh pr create (onto main), with or without a body file; the merge is a squash
#   - events: a job whose worktree is gone, off its branch or dirty when it starts is not_ready
#   - add from a subdirectory queues the worktree's root
#   - re-queueing replaces only that branch's job
#   - PR_QUEUE_MERGE=0 leaves the PR open
#   - events: e2e_waiting before the e2e lock, e2e_started once it's held; an up-to-date branch is "clean"
#   - an events path the queue can't write to changes no outcome
#   - a merge keeps a worktree that got an untracked file while the job ran
#   - a re-queue without a body file keeps the open PR's description; sections after the pass line's stay
#   - the PR failures (create-pr.sh, gh pr create, no PR found), and a body that can't be set (a warning only)
#   - an open PR's body that can't be read is left unchanged, with a warning; a body file needs no lookup
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

echo "My summary" > "$TQ/body.md"
# --- e2e fails: no PR ---
reset_pr; touch "$TQ/e2e_fail"; mkwt e2efail
Q add "$TMP/wt-e2efail" fix "E2e fail" >/dev/null; out="$(Q run)"
assert_contains "e2e fail: job failed"       "$out" "FAILED fix/e2efail: the full e2e suite failed"
assert "e2e fail: no PR opened"              test ! -s "$TQ/created.log"

# --- the speed check before e2e: under the e2e lock, against the median of the stored baseline ---
BASE="$PR_QUEUE_DIR/speed-baseline"
# speedjob <name> [run's env...]: queues fix/<name> (no reviews) and runs the queue; the output is in $out.
speedjob() {
  local name="$1"; shift
  mkwt "$name"; Q add --review none --tests none "$TMP/wt-$name" fix "Speed $name" >/dev/null
  out="$(env PATH="$TQ/bin:$PATH" "$@" bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null 2>&1)"
}
reset_pr; speedjob spfirst
assert_contains "speed: under the e2e lock" "$(cat "$TQ/bench.log")" "locked"
assert_not_contains "speed: never without it" "$(cat "$TQ/bench.log")" "unlocked"
assert_contains "speed: no baseline: set" "$out" "   speed baseline set: 1.0 s CPU ($BASE)"
assert "speed: no baseline: the file holds it" test "$(cat "$BASE")" = 1.0
assert_contains "speed: no baseline: merged" "$out" "MERGED fix/spfirst"
assert_contains "speed: the log has it too" "$(cat "$RQ/logs/fix/spfirst.log")" "speed baseline set: 1.0 s CPU"
# Before npm: the bench ran first (npm logs after it).
assert "speed: e2e ran after it" test "$(wc -l < "$TQ/npm.log")" = 1
# npm's own exit code 75 is a failed e2e run, not a slow machine.
reset_pr; echo 75 > "$TQ/e2e_fail"; speedjob sp75
assert_contains "speed: npm exits 75: e2e failed" "$out" "FAILED fix/sp75: the full e2e suite failed"
assert_contains "events: npm exits 75: e2e/e2e" "$(ev fix/sp75 'failed(), one("e2e_finished")["rc"]')" "('e2e/e2e', 75)"
reset_pr; mkwt sppassed; touch "$TQ/passed/$(git -C "$TMP/wt-sppassed" rev-parse HEAD)"
Q add --review none --tests none "$TMP/wt-sppassed" fix "Speed passed" >/dev/null; out="$(Q run)"
assert_contains "speed: a recorded pass: merged" "$out" "MERGED fix/sppassed"
assert "speed: a recorded pass: no check" test ! -s "$TQ/bench.log"
reset_pr; echo 1.0 > "$BASE"; echo 4.0 > "$TQ/bench_seq"; speedjob spat
assert_contains "speed: 4.0x runs" "$out" "   machine speed: 4.0× baseline"
assert_contains "speed: 4.0x: e2e ran" "$(cat "$TQ/npm.log")" "run test:e2e:full locked"
assert_contains "speed: 4.0x: merged" "$out" "MERGED fix/spat"
assert "speed: 4.0x: stored" test "$(cat "$BASE")" = "1.0"$'\n'"4.0"
reset_pr; echo 1.0 > "$BASE"; echo 4.1 > "$TQ/bench_seq"; speedjob spslow
assert_contains "speed: 4.1x fails the job" "$out" \
  "FAILED fix/spslow: machine too slow: 4.1× baseline after 6 re-checks; e2e not run, the branch was not tested"
assert_contains "speed: 4.1x: said, and checked again" "$out" "   machine slow: 4.1× baseline; checking again in 0 s (6 of 6)"
assert "speed: 4.1x: no e2e" test ! -s "$TQ/npm.log"
assert "speed: 4.1x: 1 check and 6 re-checks" test "$(wc -l < "$TQ/bench.log")" = 7
assert "speed: 4.1x: the baseline unchanged" test "$(cat "$BASE")" = 1.0
assert "speed: 4.1x: job in failed/" in_failed spslow
assert "speed: 4.1x: no PR" test ! -s "$TQ/created.log"
assert_contains "events: a slow machine fails e2e" "$(ev fix/spslow 'failed()')" "e2e/slow_machine"
assert_contains "events: waited, then failed" "$(ev fix/spslow 'names()')" "e2e_waiting job_failed"
assert_not_contains "events: no e2e_started" "$(ev fix/spslow 'names()')" "e2e_started"
assert_not_contains "events: no e2e_finished" "$(ev fix/spslow 'names()')" "e2e_finished"
reset_pr; echo 1.0 > "$BASE"; printf '10\n1.0\n' > "$TQ/bench_seq"; speedjob sprecover
assert_contains "speed: a slow check said" "$out" "   machine slow: 10.0× baseline; checking again in 0 s (1 of 6)"
assert_not_contains "speed: only one re-check" "$out" "(2 of 6)"
assert_contains "speed: the re-check passes" "$out" "   machine speed: 1.0× baseline"
assert_contains "speed: recovered: e2e ran" "$(cat "$TQ/npm.log")" "run test:e2e:full locked"
assert_contains "speed: recovered: merged" "$out" "MERGED fix/sprecover"
assert "speed: recovered: the slow one not stored" test "$(cat "$BASE")" = "1.0"$'\n'"1.0"
reset_pr; printf '1\n1\n1\n1\n10\n' > "$BASE"; echo 4.5 > "$TQ/bench_seq"; speedjob spmedian
assert_contains "speed: against the median, not the mean" "$out" "FAILED fix/spmedian: machine too slow: 4.5×"
# Sorted as numbers (9, 10, 100: median 10), not as text (10, 100, 9: median 100, so 50 would pass as 0.5x).
reset_pr; printf '100\n9\n10\n' > "$BASE"; echo 50 > "$TQ/bench_seq"; speedjob spnumeric
assert_contains "speed: the median of the values sorted as numbers, not as text" "$out" "FAILED fix/spnumeric: machine too slow: 5.0×"
reset_pr; printf '1\n1\n10\n10\n' > "$BASE"; echo 22 > "$TQ/bench_seq"; speedjob speven
assert_contains "speed: an even count's median is the middle two's mean" "$out" "machine speed: 4.0× baseline"
reset_pr; seq 1 19 > "$BASE"; echo 10 > "$TQ/bench_seq"; speedjob sp19
assert "speed: 19 stored + 1: 20 lines, the oldest kept" test "$(head -1 "$BASE") $(tail -1 "$BASE") $(wc -l < "$BASE")" = "1 10 20"
reset_pr; seq 1 20 > "$BASE"; echo 10 > "$TQ/bench_seq"; speedjob sp20
assert "speed: 20 stored + 1: 20 lines, the oldest dropped" test "$(head -1 "$BASE") $(tail -1 "$BASE") $(wc -l < "$BASE")" = "2 10 20"
reset_pr; printf '1\nabc\n0\n' > "$BASE"; echo 1.0 > "$TQ/bench_seq"; speedjob spmixed
assert "speed: unreadable lines ignored and dropped" test "$(cat "$BASE")" = "1"$'\n'"1.0"
for bad in abc 0; do
  reset_pr; echo "$bad" > "$BASE"; echo 2.0 > "$TQ/bench_seq"; speedjob "spbad$bad"
  assert_contains "speed: baseline '$bad': unreadable" "$out" "   speed baseline unreadable ($BASE); starting a new one"
  assert "speed: baseline '$bad': replaced by the new value" test "$(cat "$BASE")" = 2.0
  assert_contains "speed: baseline '$bad': merged" "$out" "MERGED fix/spbad$bad"
done
# A benchmark that exits with an error (after printing a number), prints n/a or prints 0.
for broken in fail nan zero; do
  reset_pr; echo 1.0 > "$BASE"
  case "$broken" in fail) touch "$TQ/bench_fail" ;; nan) echo n/a > "$TQ/bench_seq" ;; zero) echo 0 > "$TQ/bench_seq" ;; esac
  speedjob "spbench$broken"
  assert_contains "speed: benchmark $broken: e2e runs" "$out" "   speed check failed (the benchmark printed no number); e2e runs without it"
  assert_contains "speed: benchmark $broken: merged" "$out" "MERGED fix/spbench$broken"
  assert "speed: benchmark $broken: the baseline unchanged" test "$(cat "$BASE")" = 1.0
done
reset_pr; echo 1.0 > "$BASE"; echo 50 > "$TQ/bench_seq"; speedjob spoff PR_QUEUE_SPEED_MAX=0
assert "speed: PR_QUEUE_SPEED_MAX=0: no check" test ! -s "$TQ/bench.log"
assert_contains "speed: PR_QUEUE_SPEED_MAX=0: merged" "$out" "MERGED fix/spoff"
reset_pr; echo 1.0 > "$BASE"; echo 4.5 > "$TQ/bench_seq"; speedjob spmax PR_QUEUE_SPEED_MAX=5
assert_contains "speed: PR_QUEUE_SPEED_MAX=5: 4.5x runs" "$out" "MERGED fix/spmax"
reset_pr; echo 1.0 > "$BASE"; echo 1.6 > "$TQ/bench_seq"; speedjob spmaxlow PR_QUEUE_SPEED_MAX=1.5
assert_contains "speed: PR_QUEUE_SPEED_MAX=1.5 accepted, and 1.6x is slow" "$out" "machine too slow: 1.6×"
reset_pr; mkwt spinvalid; Q add --review none --tests none "$TMP/wt-spinvalid" fix "Speed invalid" >/dev/null
for m in 1 x -2 0.0; do
  out="$(PR_QUEUE_SPEED_MAX=$m Q run)"
  assert_contains "run: PR_QUEUE_SPEED_MAX=$m refused" "$out" "PR_QUEUE_SPEED_MAX must be 0 (no speed check) or a number above 1, not '$m'"
done
for w in -1 1.5 x; do
  out="$(PR_QUEUE_SPEED_WAIT=$w Q run)"
  assert_contains "run: PR_QUEUE_SPEED_WAIT=$w refused" "$out" "PR_QUEUE_SPEED_WAIT must be a whole number of seconds, not '$w'"
done
assert "run: invalid speed settings: the job stays queued" test -n "$(find "$RQ/queue" -name '*spinvalid.job')"
out="$(Q run)"; assert_contains "speed: valid settings run it" "$out" "MERGED fix/spinvalid"
# A sleep that logs its argument, for this run only.
mkdir -p "$TQ/sleepbin"; rm -f "$TQ/sleep.log"
# shellcheck disable=SC2016  # expands when the stub runs
printf '#!/usr/bin/env bash\necho "$*" >> "$TQ/sleep.log"\nexec %s "$@"\n' "$(command -v sleep)" > "$TQ/sleepbin/sleep"; chmod +x "$TQ/sleepbin/sleep"
reset_pr; echo 1.0 > "$BASE"; printf '10\n10\n1.0\n' > "$TQ/bench_seq"; t0=$SECONDS
speedjob spwait PR_QUEUE_SPEED_WAIT=1 PATH="$TQ/sleepbin:$TQ/bin:$PATH"
assert_contains "speed: PR_QUEUE_SPEED_WAIT arrives" "$out" "machine slow: 10.0× baseline; checking again in 1 s (2 of 6)"
assert "speed: it slept 1 s, twice" test "$(grep -cx 1 "$TQ/sleep.log")" = 2
assert "speed: it waited" test $((SECONDS - t0)) -ge 2
assert_contains "speed: waited, then merged" "$out" "MERGED fix/spwait"
reset_pr; speedjob spreal PR_QUEUE_BENCH=
assert "speed: the built-in benchmark: one number above 0" \
  python3 -I -c 'import sys; l = open(sys.argv[1]).read().split(); assert len(l) == 1 and float(l[0]) > 0' "$BASE"
assert_contains "speed: the built-in benchmark: merged" "$out" "MERGED fix/spreal"
rm -f "$BASE"

# --- the other failures before the PR: git fetch, no pass recorded after a passing e2e run, git push ---
reset_pr; mkwt nofetch
Q add --review none --tests none "$TMP/wt-nofetch" fix "No fetch" >/dev/null
git -C "$R" remote set-url origin "$TMP/no-such-origin.git"; out="$(Q run)"; git -C "$R" remote set-url origin "$TMP/origin.git"
assert_contains "fetch fails: job failed"    "$out" "FAILED fix/nofetch: git fetch failed"
assert_contains "events: fetch fails at main" "$(ev fix/nofetch 'failed(), names()')" "('main/fetch', 'job_queued job_started job_failed')"
reset_pr; touch "$TQ/e2e_nopass"; mkwt nopass
Q add --review none --tests none "$TMP/wt-nopass" fix "No pass" >/dev/null; out="$(Q run)"
assert_contains "no pass recorded: job failed" "$out" "FAILED fix/nopass: no local e2e pass recorded for"
assert "no pass recorded: no PR opened"      test ! -s "$TQ/created.log"
assert_contains "events: e2e passed, no pass recorded" "$(ev fix/nopass 'failed(), one("e2e_finished")["rc"]')" "('e2e/no_e2e_pass', 0)"
# push fails on the open PR's path (a PR is open for the branch) and on gh's (no scripts/create-pr.sh)
reset_pr; mkwt pushopen; echo OPEN > "$TQ/pr_state"; echo fix/pushopen > "$TQ/pr_branch"; echo body > "$TQ/pr_body"; touch "$TQ/push_reject"
Q add --review none --tests none "$TMP/wt-pushopen" fix "Push open" >/dev/null; out="$(Q run)"
assert_contains "push to the open PR fails: job failed" "$out" "FAILED fix/pushopen: git push failed"
assert_contains "events: push to the open PR fails" "$(ev fix/pushopen 'failed()')" "pr/push"
reset_pr; mkwt pushgh; git -C "$TMP/wt-pushgh" rm -q scripts/create-pr.sh; git -C "$TMP/wt-pushgh" commit -qm rm
Q add --review none --tests none "$TMP/wt-pushgh" fix "Push gh" >/dev/null; touch "$TQ/push_reject"; out="$(Q run)"
assert_contains "push before gh pr create fails: job failed" "$out" "FAILED fix/pushgh: git push failed"
assert "push before gh pr create fails: no PR" test ! -s "$TQ/created.log"
assert_contains "events: push before gh pr create fails" "$(ev fix/pushgh 'failed()')" "pr/push"
rm -f "$TQ/push_reject"
assert_contains "events: e2e fails" "$(ev fix/e2efail 'failed()')" "e2e/e2e"
assert_contains "events: the e2e rc" "$(ev fix/e2efail 'one("e2e_finished")["rc"]')" "1"
assert_contains "events: no PR after e2e" "$(ev fix/e2efail 'names()')" "e2e_waiting e2e_started e2e_finished job_failed"

# --- checks fail: PR left open, not merged; a fix is re-queued, pushed to the same PR with a fresh pass line ---
reset_pr; echo fail > "$TQ/checks_seq"; mkwt ci
old="$(git -C "$TMP/wt-ci" rev-parse HEAD)"
Q add "$TMP/wt-ci" fix "Ci" >/dev/null; out="$(Q run)"
assert_contains "checks fail: names the check" "$out" "checks failed on #7: Checks"
assert_not_contains "checks fail: not merged" "$(cat "$TQ/gh.log")" "pr merge"
assert_contains "events: a failed check" "$(ev fix/ci 'failed()')" "checks/checks_failed"
assert_contains "events: names the failed check" "$(ev fix/ci 'one("checks_finished")["result"], one("checks_finished")["failed"]')" "('fail', ['Checks'])"
rm -f "$TQ/checks_seq"; echo fix >> "$TMP/wt-ci/ci.txt"; git -C "$TMP/wt-ci" commit -qam fix
new="$(git -C "$TMP/wt-ci" rev-parse HEAD)"
Q add "$TMP/wt-ci" fix "Ci" >/dev/null; out="$(Q run)"
assert_contains "requeue: merged"            "$out" "MERGED fix/ci: #7"
assert_contains "events: pushed to the open PR" "$(ev fix/ci 'one("pr_opened")["new"]')" "False"
assert "requeue: pushed, not a second PR"    test "$(grep -c '^fix Ci$' "$TQ/created.log")" = 1
assert_contains "requeue: pass line for the new commit" "$(cat "$TQ/pr_body")" "$new"
assert_not_contains "requeue: old pass line gone" "$(cat "$TQ/pr_body")" "$old"
assert "requeue: one pass section"           test "$(grep -c '^## Local end-to-end run' "$TQ/pr_body")" = 1

# --- checks: none yet, then pending, then pass; a cancelled check fails ---
reset_pr; printf 'none\npending\npass\n' > "$TQ/checks_seq"; mkwt slow
Q add "$TMP/wt-slow" fix "Slow" >/dev/null; out="$(Q run)"
assert_contains "slow checks: merged"        "$out" "MERGED fix/slow"
assert "slow checks: polled until done"      test "$(grep -c '^pr checks' "$TQ/gh.log")" -ge 4
# none, pending, pass, pass: polls counts every poll (4), not the passing ones (2).
assert_contains "events: slow checks, every poll counted" \
  "$(ev fix/slow 'one("checks_finished")["result"], one("checks_finished")["polls"]')" "('pass', $(grep -c '^pr checks' "$TQ/gh.log"))"
assert_contains "events: slow checks, 4 polls" "$(ev fix/slow 'one("checks_finished")["polls"]')" "4"
reset_pr; printf 'pass\npending\npass\n' > "$TQ/checks_seq"; mkwt late
Q add "$TMP/wt-late" fix "Late" >/dev/null; out="$(Q run)"
assert_contains "late check: waited for it"  "$out" "MERGED fix/late"
assert "late check: polled after the pending" test "$(grep -c '^pr checks' "$TQ/gh.log")" -ge 4
assert_contains "events: late check, every poll counted" \
  "$(ev fix/late 'one("checks_finished")["result"], one("checks_finished")["polls"]')" "('pass', $(grep -c '^pr checks' "$TQ/gh.log"))"
reset_pr; echo cancel > "$TQ/checks_seq"; mkwt cancel
Q add "$TMP/wt-cancel" fix "Cancel" >/dev/null; out="$(Q run)"
assert_contains "cancelled check: failed"    "$out" "checks failed on #7: Checks"
assert_contains "events: a cancelled check" "$(ev fix/cancel 'failed()')" "checks/checks_failed"
reset_pr; echo none > "$TQ/checks_seq"; mkwt nochecks
Q add "$TMP/wt-nochecks" fix "No checks" >/dev/null; out="$(Q run)"
assert_contains "no checks: gives up"        "$out" "no checks reported on #7"
assert_contains "events: no checks" "$(ev fix/nochecks 'failed()')" "checks/checks_timeout"
assert_contains "events: no checks, 10 polls" "$(ev fix/nochecks 'one("checks_finished")["result"], one("checks_finished")["polls"]')" "('none', 10)"
# A check that never leaves pending fails the job at PR_QUEUE_CHECKS_TIMEOUT (timeout 30 guards against a hang)
reset_pr; echo pending > "$TQ/checks_seq"; mkwt hang
Q add "$TMP/wt-hang" fix "Hang" >/dev/null
out="$(PR_QUEUE_CHECKS_TIMEOUT=1 PATH="$TQ/bin:$PATH" timeout 30 bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null 2>&1)"; rc=$?
assert "stuck pending: runner exits"         test "$rc" -ne 124
assert_contains "stuck pending: gives up, names the check" "$out" "checks still pending on #7 after 1s: Checks"
assert "stuck pending: job in failed/"       in_failed hang
assert_contains "events: checks still pending" "$(ev fix/hang 'failed()')" "checks/checks_timeout"
assert_contains "events: names the pending check" "$(ev fix/hang 'one("checks_finished")["result"], one("checks_finished")["pending"]')" "('timeout', ['Checks'])"
assert_not_contains "stuck pending: not merged" "$(cat "$TQ/gh.log")" "pr merge"

# --- the PR's head lags behind the push: checks are read only once it shows the pushed commit ---
reset_pr; echo 2 > "$TQ/head_lag"; mkwt lag
Q add "$TMP/wt-lag" fix "Lag" >/dev/null; out="$(Q run)"
assert_contains "head lag: merged"           "$out" "MERGED fix/lag"
last_head="$(grep -n 'headRefOid' "$TQ/gh.log" | tail -1 | cut -d: -f1)"
first_checks="$(grep -n '^pr checks' "$TQ/gh.log" | head -1 | cut -d: -f1)"
assert "head lag: checks after the head moved" test "$last_head" -lt "$first_checks"
reset_pr; echo 99 > "$TQ/head_lag"; mkwt stuck
Q add "$TMP/wt-stuck" fix "Stuck" >/dev/null; out="$(Q run)"
assert_contains "head never moves: fails"    "$out" "does not show"
assert_contains "events: the head never moves" "$(ev fix/stuck 'failed()')" "checks/head"

# --- a commit made while the job runs is kept, not deleted with the branch ---
reset_pr; mkwt busy; sha="$(git -C "$TMP/wt-busy" rev-parse HEAD)"
echo "echo more >> '$TMP/wt-busy/busy.txt'; git -C '$TMP/wt-busy' commit -qam more" > "$TQ/on_checks"
Q add "$TMP/wt-busy" fix "Busy" >/dev/null; out="$(Q run)"
assert_contains "busy: merged the tested commit" "$(cat "$TQ/gh.log")" "--match-head-commit $sha"
assert_contains "busy: says it kept them"    "$out" "kept the worktree and branch"
assert "busy: worktree kept"                 test -d "$TMP/wt-busy"
assert "busy: new commit still on the branch" test "$(git -C "$R" rev-list --count "$sha..fix/busy")" = 1

# --- the main checkout is pulled despite untracked files; a change to a tracked file blocks the pull, and it says so ---
reset_pr; mkwt untracked; advance pulled.txt main; touch "$R/untracked.txt"
Q add "$TMP/wt-untracked" fix "Untracked" >/dev/null; out="$(Q run)"
assert "untracked file: main checkout pulled" test -f "$R/pulled.txt"
assert_not_contains "untracked file: no warning" "$out" "did not pull"
reset_pr; mkwt tracked; advance pulled2.txt main; echo local >> "$R/pulled.txt"
Q add "$TMP/wt-tracked" fix "Tracked" >/dev/null; out="$(Q run)"
assert "tracked change: not pulled"          test ! -f "$R/pulled2.txt"
assert_contains "tracked change: says so"    "$out" "has changes to tracked files"
git -C "$R" checkout -q -- pulled.txt; rm -f "$R/untracked.txt"; git -C "$R" pull -q --ff-only

# --- merging fails: job failed, nothing removed ---
reset_pr; touch "$TQ/merge_fail"; mkwt nomerge
Q add "$TMP/wt-nomerge" fix "No merge" >/dev/null; out="$(Q run)"
assert_contains "merge fails: job failed"    "$out" "merging #7 failed"
assert "merge fails: worktree kept"          test -d "$TMP/wt-nomerge"
assert "merge fails: job in failed/"         in_failed nomerge
assert_contains "events: the merge fails" "$(ev fix/nomerge 'failed()')" "merge/merge"
assert_not_contains "events: no merged event" "$(ev fix/nomerge 'names()')" " merged"

# --- no scripts/create-pr.sh: gh pr create, with or without a body file ---
reset_pr; mkwt nocreate; git -C "$TMP/wt-nocreate" rm -q scripts/create-pr.sh; git -C "$TMP/wt-nocreate" commit -qm rm
Q add "$TMP/wt-nocreate" fix "No create" >/dev/null; out="$(Q run)"
assert_contains "gh create: merged"          "$out" "MERGED fix/nocreate"
assert_contains "gh create: title"           "$(cat "$TQ/created.log")" "gh-create fix: No create"
assert_contains "gh create: onto main"       "$(grep '^pr create' "$TQ/gh.log")" "--base main "
assert_contains "gh create: squash merge"    "$(grep '^pr merge' "$TQ/gh.log")" "--squash "
assert_contains "gh create: pass line in body" "$(cat "$TQ/pr_body")" "Full end-to-end suite passed locally on"
reset_pr; mkwt nocreate2; git -C "$TMP/wt-nocreate2" rm -q scripts/create-pr.sh; git -C "$TMP/wt-nocreate2" commit -qm rm
Q add "$TMP/wt-nocreate2" fix "No create" "$TQ/body.md" >/dev/null; out="$(Q run)"
assert_contains "gh create + body: merged"   "$out" "MERGED fix/nocreate2"
assert_contains "gh create + body: body"     "$(cat "$TQ/pr_body")" "My summary"

# --- events: a job whose worktree is gone, off its branch or dirty when it starts is not_ready ---
reset_pr; mkwt gone; mkwt offbranch; mkwt dirtied
for b in gone offbranch dirtied; do Q add --review none --tests none "$TMP/wt-$b" fix "$b" >/dev/null; done
rm -rf "$TMP/wt-gone"; git -C "$TMP/wt-offbranch" checkout -q -b other; echo x >> "$TMP/wt-dirtied/dirtied.txt"
out="$(Q run)"
assert_contains "not ready: worktree gone"   "$out" "worktree $TMP/wt-gone is gone"
assert_contains "not ready: off its branch"  "$out" "is no longer on fix/offbranch"
assert_contains "not ready: dirty"           "$out" "uncommitted changes in $TMP/wt-dirtied"
for b in gone offbranch dirtied; do
  assert_contains "events: fix/$b is not_ready" "$(ev "fix/$b" 'failed(), names()')" "('start/not_ready', 'job_queued job_started job_failed')"
done
git -C "$R" worktree prune; git -C "$TMP/wt-dirtied" checkout -q -- .

# --- add from a subdirectory queues the worktree's root ---
reset_pr; mkwt sub; mkdir "$TMP/wt-sub/src"
Q add "$TMP/wt-sub/src" fix "Sub" >/dev/null; out="$(Q run)"
assert_contains "subdir: e2e still runs"     "$out" "running the full e2e suite"
assert_contains "subdir: create-pr.sh used"  "$(cat "$TQ/created.log")" "fix Sub"
assert "subdir: worktree removed"            test ! -d "$TMP/wt-sub"

# --- re-queueing replaces only that branch's job ---
reset_pr; mkwt login; mkwt login2 login.txt x login
Q add "$TMP/wt-login" fix "Fix login" >/dev/null
Q add "$TMP/wt-login2" fix "Login" >/dev/null
replaced_id="$(basename "$(find "$RQ/queue" -name '*-login.job' ! -name '*-fix-login.job')" .job)"
Q add "$TMP/wt-login2" fix "Login again" >/dev/null
assert "requeue: the old job is gone"         test ! -e "$RQ/queue/$replaced_id.job"
# shellcheck disable=SC2016  # python, not shell
assert_contains "events: the replaced job ends with job_failed, replaced" \
  "$(python3 -I -c 'import json, sys; print([(r["event"], r.get("step"), r.get("reason"), r["branch"], r["sha"]) for r in map(json.loads, open(sys.argv[1])) if r["job_id"] == sys.argv[2]])' "$EVENTS" "$replaced_id")" \
  "[('job_queued', None, None, 'login', '$(git -C "$TMP/wt-login2" rev-parse HEAD)'), ('job_failed', 'queue', 'replaced', 'login', None)]"
assert_contains "events: the new job is just queued" "$(ev login 'names()')" "job_queued"
assert_not_contains "events: the other branch's job isn't replaced" "$(ev fix/login 'names()')" "job_failed"
out="$(Q status)"
assert_contains "similar names: fix/login still queued" "$out" "fix/login"
assert "similar names: one job each"         test "$(find "$RQ/queue" -name '*.job' | wc -l)" = 2
rm -f "$RQ"/queue/*

# --- PR_QUEUE_MERGE=0 leaves the PR open ---
reset_pr; mkwt open
Q add "$TMP/wt-open" fix "Open" >/dev/null; out="$(PR_QUEUE_MERGE=0 Q run)"
assert_contains "no-merge: ready"            "$out" "READY fix/open: #7 passed, left open"
assert "no-merge: PR still open"             test "$(cat "$TQ/pr_state")" = OPEN
assert "no-merge: worktree kept"             test -d "$TMP/wt-open"
assert_contains "events: left open ends with job_ready" "$(ev fix/open 'names().split()[-2:], one("job_ready")["pr"]')" "(['checks_finished', 'job_ready'], 7)"
assert_not_contains "events: left open, not merged" "$(ev fix/open 'names()')" " merged"

# --- events: e2e_waiting before the e2e lock, e2e_started once it's held; an up-to-date branch is "clean" ---
reset_pr; mkwt e2ewait
Q add --review none --tests none "$TMP/wt-e2ewait" fix "E2e wait" >/dev/null
# The lock is held until the job's e2e_waiting is in the events file (at most 30 s), and 1 s more, in which an
# e2e_started (sent without the lock) is noted in $TQ/started_early. Then it is released; the number of lines the
# events file had at the release goes to $TQ/released. The queue can't send e2e_started while the lock is held,
# so no load makes this fail: the 1 s only bounds how soon an e2e_started sent too early shows up. The order is
# read from the file's lines, not from clock times: a clock can step back between two events (one did on CI).
rm -f "$TQ/released" "$TQ/started_early"
# shellcheck disable=SC2016  # expands in the holder
flock "$PR_QUEUE_DIR/e2e.lock" bash -c 'seen() { grep "\"branch\":\"fix/e2ewait\"" "$1" 2>/dev/null | grep -q "\"event\":\"$2\""; }
  for _ in $(seq 600); do seen "$1" e2e_waiting && break; sleep 0.05; done
  for _ in $(seq 20); do seen "$1" e2e_started && { touch "$3"; break; }; sleep 0.05; done
  wc -l < "$1" > "$2"' _ "$EVENTS" "$TQ/released" "$TQ/started_early" &
for _ in $(seq 600); do flock -n "$PR_QUEUE_DIR/e2e.lock" true || break; sleep 0.05; done   # until it is held
out="$(Q run)"; wait
assert_contains "events: waited, then merged" "$out" "MERGED fix/e2ewait"
assert_contains "events: no reviews, no review events" "$(ev fix/e2ewait 'names()')" "job_queued job_started main_merged e2e_waiting e2e_started"
assert_contains "events: clean when main is in" "$(ev fix/e2ewait 'one("main_merged")["result"]')" "clean"
assert_contains "events: --review/--tests none queued" "$(ev fix/e2ewait 'one("job_queued")["review"], one("job_queued")["tests"]')" "('none', 'none')"
assert "events: the lock was released after e2e_waiting" test -s "$TQ/released"
assert "events: no e2e_started while the lock was held" test ! -e "$TQ/started_early"
# The line of an event in the file, against the lines at the release: e2e_waiting among them, e2e_started after.
line_of='(lambda e: [i for i, l in enumerate(open(sys.argv[1]), 1) if json.loads(l) == one(e)][0])'
assert_contains "events: e2e_waiting while the lock was held, e2e_started once it was free" \
  "$(ev fix/e2ewait "($line_of('e2e_waiting') <= $(cat "$TQ/released"), $line_of('e2e_started') > $(cat "$TQ/released"))")" "(True, True)"

# --- an events path the queue can't write to changes no outcome ---
mkdir -p "$TMP/evdir"
reset_pr; mkwt evok
Q add "$TMP/wt-evok" fix "Events dir" >/dev/null; out="$(STATS_EVENTS_FILE="$TMP/evdir" Q run)"
assert_contains "events dir: still merged"   "$out" "MERGED fix/evok: #7 as 1234567"
assert_not_contains "events dir: no error printed" "$out" "Error"
assert "events dir: worktree removed"        test ! -d "$TMP/wt-evok"
reset_pr; echo "needs changes" > "$TQ/verdict"; echo escalate > "$TQ/judge_verdict"; mkwt evfail
Q add "$TMP/wt-evfail" fix "Events dir fail" >/dev/null; out="$(STATS_EVENTS_FILE="$TMP/evdir" Q run)"
assert_contains "events dir: still escalated" "$out" "FAILED fix/evfail: needs your decision: the judge rejected a finding"
assert "events dir: job in failed/"          in_failed evfail
reset_pr; touch "$TQ/e2e_fail"; mkwt evfail2
Q add --review none --tests none "$TMP/wt-evfail2" fix "Events dir e2e" >/dev/null; out="$(STATS_EVENTS_FILE="$TMP/evdir" Q run)"
assert_contains "events dir: e2e still fails" "$out" "FAILED fix/evfail2: the full e2e suite failed"
for b in evok evfail evfail2; do
  assert "events dir: fix/$b's run wrote nothing (only add's event)" test "$(ev "fix/$b" 'names()')" = job_queued
done
assert "events dir: still a directory"       test -d "$TMP/evdir" -a -z "$(ls -A "$TMP/evdir")"
reset_pr; mkwt evoff
Q add "$TMP/wt-evoff" fix "Events off" >/dev/null; out="$(STATS_EVENTS=0 Q run)"
assert_contains "STATS_EVENTS=0: still merged" "$out" "MERGED fix/evoff"
assert "STATS_EVENTS=0: only the add's events" test "$(ev fix/evoff 'names()')" = job_queued

# --- a merge keeps a worktree that got an untracked file while the job ran ---
# The file appears at the first checks call, after the job's own clean check.
reset_pr; mkwt leftover
echo "echo notes > '$TMP/wt-leftover/notes.txt'" > "$TQ/on_checks"
Q add --review none --tests none "$TMP/wt-leftover" fix "Leftover" >/dev/null; out="$(Q run)"
assert "untracked in the worktree: the file is still there" test "$(cat "$TMP/wt-leftover/notes.txt")" = notes
assert "untracked in the worktree: says it left it" grep -qxF "   left the worktree $TMP/wt-leftover (not clean)" <<<"$out"
assert_contains "untracked in the worktree: still merged" "$out" "MERGED fix/leftover: #7"
assert "untracked in the worktree: job in done/" in_done leftover
git -C "$R" worktree remove --force "$TMP/wt-leftover"; git -C "$R" branch -D -q fix/leftover

# --- a re-queue without a body file keeps the open PR's description; sections after the pass line's stay ---
reset_pr; mkwt keepbody
echo OPEN > "$TQ/pr_state"; echo fix/keepbody > "$TQ/pr_branch"
printf '%s\n' "The PR's own description" "" "## Local end-to-end run" "" "the old pass line" "" \
  "## Screenshots" "" "a later section" > "$TQ/pr_body"
Q add --review none --tests none "$TMP/wt-keepbody" fix "Keep body" >/dev/null
sha="$(git -C "$TMP/wt-keepbody" rev-parse HEAD)"; out="$(Q run)"
body="$(cat "$TQ/pr_body")"
assert_contains "open PR, no body file: merged" "$out" "MERGED fix/keepbody: #7"
assert_contains "open PR, no body file: its description stays" "$body" "The PR's own description"
assert_contains "open PR, no body file: the fresh pass line" "$body" "Full end-to-end suite passed locally on \`$sha\`"
assert_contains "a section after the pass line's: stays, with its text" "$body" $'## Screenshots\n\na later section'
assert_not_contains "a section after the pass line's: the old pass line goes" "$body" "the old pass line"
assert "a section after the pass line's: one pass section" test "$(grep -c '^## Local end-to-end run$' "$TQ/pr_body")" = 1

# --- the PR failures: create-pr.sh, gh pr create, no PR found; a body that can't be set is only a warning ---
# prjob <name> [body file]: queues fix/<name> (no reviews) and runs the queue; the output is in $out.
prjob() {
  Q add --review none --tests none "$TMP/wt-$1" fix "PR $1" ${2:+"$2"} >/dev/null; out="$(Q run)"
}
# create_pr <name> <line>: the branch's scripts/create-pr.sh is just this line.
create_pr() {
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$TMP/wt-$1/scripts/create-pr.sh"
  git -C "$TMP/wt-$1" commit -qam create-pr
}
reset_pr; mkwt prscript; create_pr prscript "exit 1"; prjob prscript
assert_contains "create-pr.sh fails: says so" "$out" "FAILED fix/prscript: scripts/create-pr.sh failed (log: "
assert "create-pr.sh fails: job in failed/" in_failed prscript
assert "events: create-pr.sh fails" test "$(ev fix/prscript 'failed()')" = pr/pr
assert_not_contains "create-pr.sh fails: no checks" "$(cat "$TQ/gh.log")" "pr checks"
reset_pr; mkwt prgh; git -C "$TMP/wt-prgh" rm -q scripts/create-pr.sh; git -C "$TMP/wt-prgh" commit -qm rm
touch "$TQ/create_fail"; prjob prgh
assert_contains "gh pr create fails: says so" "$out" "FAILED fix/prgh: gh pr create failed (log: "
assert "gh pr create fails: job in failed/" in_failed prgh
assert "events: gh pr create fails" test "$(ev fix/prgh 'failed()')" = pr/pr
assert_not_contains "gh pr create fails: no checks" "$(cat "$TQ/gh.log")" "pr checks"
reset_pr; mkwt prnone; create_pr prnone "exit 0"; prjob prnone
assert_contains "no PR after create-pr.sh: says so" "$out" "FAILED fix/prnone: no PR found for fix/prnone (log: "
assert "no PR after create-pr.sh: job in failed/" in_failed prnone
assert "events: no PR found" test "$(ev fix/prnone 'failed()')" = pr/pr
assert_not_contains "no PR after create-pr.sh: no checks" "$(cat "$TQ/gh.log")" "pr checks"
reset_pr; mkwt editopen; echo OPEN > "$TQ/pr_state"; echo fix/editopen > "$TQ/pr_branch"; echo "old body" > "$TQ/pr_body"
touch "$TQ/edit_fail"; prjob editopen
assert "open PR, body not set: warns" grep -qxF "   could not set the body of #7" <<<"$out"
assert_contains "open PR, body not set: the job goes on" "$out" "MERGED fix/editopen: #7"
reset_pr; mkwt editnew; touch "$TQ/edit_fail"; prjob editnew "$TQ/body.md"
assert_contains "new PR from create-pr.sh, body not set: create-pr.sh opened it" "$(cat "$TQ/created.log")" "fix PR editnew"
assert "new PR from create-pr.sh, body not set: warns" grep -qxF "   could not set the body of #7" <<<"$out"
assert_contains "new PR from create-pr.sh, body not set: the job goes on" "$out" "MERGED fix/editnew: #7"

# --- an open PR's body that can't be read is left unchanged, with a warning; a body file needs no lookup ---
# open_pr <name>: PR #7 is open for fix/<name>, and its body can't be read.
open_pr() {
  echo OPEN > "$TQ/pr_state"; echo "fix/$1" > "$TQ/pr_branch"; touch "$TQ/body_fail"
  printf '%s\n' "The PR's own description" "" "## Local end-to-end run" "" "the old pass line" > "$TQ/pr_body"
}
reset_pr; mkwt unread; open_pr unread; cp "$TQ/pr_body" "$TQ/pr_body.before"; prjob unread
assert "open PR, body not read: the body is unchanged" cmp -s "$TQ/pr_body" "$TQ/pr_body.before"
assert_not_contains "open PR, body not read: no edit" "$(cat "$TQ/gh.log")" "pr edit"
assert "open PR, body not read: warns" grep -qxF "   could not read the body of #7; left it unchanged" <<<"$out"
assert_not_contains "open PR, body not read: only that warning" "$out" "could not set the body"
log="$(cat "$RQ/logs/fix/unread.log")"
assert_contains "open PR, body not read: the log has gh's error" "$log" "gh: body lookup failed"
assert_contains "open PR, body not read: the log has the warning" "$log" "could not read the body of #7; left it unchanged"
assert_contains "open PR, body not read: the job goes on" "$out" "MERGED fix/unread: #7"
assert "open PR, body not read: no temp body left" test -z "$(find "$RQ" -name '*.base' -o -name '*.newbody')"
reset_pr; mkwt unreadfile; open_pr unreadfile; prjob unreadfile "$TQ/body.md"
assert_contains "open PR, body file: used without a lookup" "$(cat "$TQ/pr_body")" "My summary"
assert_not_contains "open PR, body file: the old description goes" "$(cat "$TQ/pr_body")" "The PR's own description"
assert_not_contains "open PR, body file: no warning" "$out" "could not read the body"
assert_contains "open PR, body file: merged" "$out" "MERGED fix/unreadfile: #7"

finish
