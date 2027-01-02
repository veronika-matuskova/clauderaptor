#!/usr/bin/env bash
# A queue that turns finished branches into merged PRs, one at a time, so agents can build in parallel
# without testing against a main that moves under them.
#
#   pr-queue.sh add [--review <level>] [--tests on|none] [--brief <file>|none] <worktree> <type> "<description>" [body-file]   queue a committed branch
#   pr-queue.sh run [<checkout>]                                     work through the queues until they are empty
#   pr-queue.sh status                                               show the queues and their last results
#   pr-queue.sh drop <checkout> <branch> "<reason>"                  dismiss a failed branch whose task was dropped
#   pr-queue.sh wait <checkout> <branch>                             wait for the result of the branch's latest job
#   pr-queue.sh lock <command...>                                    run a command holding the e2e lock
#
# Without a body file, `add` refuses a branch whose job is being processed now (one in running/ while a runner works on
# the queue): that job's PR may merge before the new one's turn, and the new PR would have no description. Else, when gh
# (run in the worktree) shows no open PR for the branch, it keeps the body file of the branch's latest job (also one a
# dead runner left in running/), if that one didn't merge and has one, and no PR of the branch merged (e.g. by hand)
# since that job was queued. With an open PR the job has no body file, so that `run` keeps the PR's body, with its
# later edits. When there is a body to keep and gh can't list the branch's PRs, `add` refuses.
# A runner may move the latest job while `add` looks for its --review, --tests, body and brief (to running/, back to
# queue/, to failed/ or done/): `add` then looks again, and refuses when the branch's jobs still moved in the 10th look.
#
# A job with a brief (--brief <file>, or the one kept from the branch's earlier job) needs a "Not proven:" line in the
# body `run` would use: the body file (given or kept), else the body of the branch's open PR (read with gh in the
# worktree). A line in its "Local end-to-end run" section doesn't count: `run` replaces that section. `add`
# refuses it, and leaves an already queued job of the branch as it is, when the body file or the PR's body has no
# such line, there is no body file and no open PR, or the PR's body can't be read. The line may be in any case and
# start with spaces, a list mark (-, *, +) or heading marks (#), and be bold ("**Not proven:** none"); what follows
# the colon isn't checked, nor are the single criteria. Without a brief, or with --brief none, the body isn't read.
#
# `add` also refuses a branch whose name isn't <type>/<id>-<slug>, e.g. fix/431-keep-pr-body, before it stores anything:
#   - the type is lower-case letters;
#   - the id is the task's, digits that don't start with 0 (only the form is checked, not that the task exists);
#   - the slug is letters, digits, ".", "_" and "-", and starts with a letter or digit; there is no second "/".
# The refusal gives the command that renames the branch. An old name without the form is let through while the queue of
# the branch's repo knows it: its latest job there exists and didn't end in MERGED (queued, running, failed, dropped,
# READY and abandoned jobs all count). PR_QUEUE_BRANCH_CHECK=0 turns off this refusal and nothing else. It is for the
# tests only.
#
# `status` shows for each repo, under its heading, one line on who runs its queue, then the running and queued
# branches and the last results. The line is one of:
#   - "Runner: pid <pid>, since <YYYY-MM-DD HH:MM:SS>, session "<name>" (<id>)", with the local time the process
#     started, and the Claude session that started it: its CLAUDE_CODE_SESSION_ID, and the name from the last
#     modified ${CLAUDE_CONFIG_DIR:-~/.claude}/sessions/*.json with that sessionId that has one;
#   - "Runner: pid <pid>, since <time>, session <id>": no usable name;
#   - "Runner: pid <pid>, since <time>, not started by a Claude session": no id in its environment, or an empty one;
#   - "Runner: pid <pid>, since <time>, session unknown": its environment can't be read, or reads as empty;
#   - "Runner: none": nobody runs the queue.
# The runner is the bash process that has the repo's run.lock open and whose parent hasn't; of several, the one that
# started first. So after a kill of a runner's pid alone, the line shows the job that lives on. Control characters
# and line breaks are taken out of the name and the id, and nothing else of the environment is shown. The line is
# looked up in /proc each time: nothing is stored, and the lock is never taken.
# Under it, from a stop on a Claude limit or login error (step 2) until a runner starts:
#   - "Stopped: <YYYY-MM-DD HH:MM:SS> <why it stopped and what to do>".
#
# `drop` appends "<time> DROPPED <branch>: <reason>" to the results.log of the checkout's repo and prints the line; it
# changes nothing else. The reason's line breaks become spaces. It refuses a folder that isn't a git checkout, a repo
# with no queue, an empty reason, a branch with a queued or running job, and a branch whose last result isn't FAILED.
#
# `wait` follows the latest job of the branch in the checkout's repo until it has a result, and prints that line of
# results.log. It exits 0 for MERGED only, 2 for FAILED, 1 for wrong arguments or settings, and 3 for anything else: a
# READY or DROPPED line, or one of these lines, when no result will come:
#   - "<branch> has no job in the queue of <repo>";
#   - "<branch> is queued and nobody runs the queue of <repo>, but wait couldn't start a runner: <reason>";
#   - "<branch> is queued, but no runner has worked on the queue of <repo> for <n> s, though wait started one", after
#     $PR_QUEUE_WAIT_NO_RUNNER seconds (default 120) without a runner since the start;
#   - "<branch> is queued, but the queue of <repo> is stopped: <time> <why it stopped and what to do>; then run wait
#     again", when no runner works on it after a stop on a Claude limit or login error (seen in two looks in a row);
#   - "the job of <branch> died without a result";
#   - "<branch> is still <queued|running> after <n> s", after $PR_QUEUE_WAIT_MAX seconds (default 6600).
# Each says what to do. Under a MERGED line it prints the findings that the branch's reviews left open at the merge, as
# the queue saved them (step 6), one "Left open: bug|ask | <file:line> | <what happens>" line each, without control
# characters; none: nothing more. When the job has the mark left_open_failed=1 or its list can't be read, it then says
#   pr-queue: <branch> merged, but its list of findings left open couldn't be <saved|read> in full; look for "Left
#   open:" lines in <reviews folder>/<branch, with - for />-*.md
# and still exits 0. It looks every PR_QUEUE_POLL seconds (default 5). Both limits are whole seconds.
# When two looks in a row find the branch's job queued, nobody running the repo's queue and no stop, `wait` starts a
# runner for the repo, once per `wait`, and prints
#   pr-queue: nobody runs the queue of <repo>, so wait started a runner; its output: <repos/<repo>/runner.log>
# So after `add`, `wait` alone is enough. After a stop on a Claude limit or login error it starts nothing: start `run`
# by hand then. `wait` itself only reads the queue's state and never takes the runner's lock; when two waits start a
# runner at the same time, the lock lets one of them work and the other one ends.
# The runner is `run <main checkout>` in a transient systemd user service, pr-queue-<pid of wait>-<random number>, so it
# outlives `wait` and its session. `systemctl --user list-units 'pr-queue-*'` lists it, and `systemctl --user stop
# <unit>` sends TERM to the runner, its job and the job's reviews at once, and KILL to what is left after 90 s. It gets
# these variables of `wait`'s, the ones that are set and not empty: PATH, CLAUDE_CONFIG_DIR, CLAUDE_CODE_SESSION_ID,
# XDG_STATE_HOME and the settings of the queue, its reviews, its events and capped.sh (the list is in launch_runner).
# No others, and no tokens (e.g. GH_TOKEN): `systemctl --user show` prints the values.
#
# For each job, `run` does, in order:
#   1. merge origin/main into the branch (a conflict fails the job and is aborted);
#   2. review it with scripts/queue/review.sh, in two fresh `claude -p` sessions at the same time:
#      - the code, with the built-in /code-review at the job's level (add --review low|medium|high|xhigh, or
#        none to skip it for that job. Else $PR_QUEUE_REVIEW, else medium). PR_QUEUE_REVIEW=0 skips it (only
#        the code review), except for jobs queued with --review;
#      - the tests (review.sh --tests: mutation check, missing, empty, duplicate and non-atomic tests).
#        add --tests none skips it for that job. PR_QUEUE_TEST_REVIEW=0 skips it, except for jobs queued with
#        --tests on.
#      add --brief <file> (a brief from review.sh --plan, approved by the user) gives both reviews the change's
#      requirements and acceptance criteria, which they check it against, and the judge, which checks the
#      findings that name a criterion (REVIEW_BRIEF). A re-queue of the branch keeps its --review, --tests and
#      --brief: the brief only from its latest job, if that one didn't merge (--brief none drops it). It replaces
#      the branch's older queued jobs only once the new one is stored. The job waits for both reviews, even when one
#      fails early, so the branch's agent gets all the findings in one round. A review that didn't run fails
#      the job. "Needs changes" from either one goes to a judge (review.sh --judge, a third fresh session),
#      which keeps only the findings that are real and worth fixing:
#      - ready: nothing to fix, the job goes on;
#      - needs changes: fails the job with "the judge confirmed changes to make (judge: <file>)", the agent's
#        To fix list;
#        A judged round after the first with no critical finding says "judged round <n>, no critical finding" and
#        to re-queue with --tests none once the findings are fixed;
#      - escalate (it rejected a finding that would be critical if real), a confirmed critical finding in a judged
#        round after the first, or changes to make in the 5th judged round or later: fails the job with "needs
#        your decision", for the user, not the agent.
#      PR_QUEUE_JUDGE=0 skips the judge: "needs changes" then fails the job as it is. The reviews and the
#      judgements are saved in $REVIEW_DIR (default $PR_QUEUE_DIR/reviews), and the failure names them. A
#      commit already reviewed (the code: at that level) or judged as ready isn't reviewed or judged again.
#      The queue runs all three with REVIEW_BY=queue, so their sidecars say "by": "queue" and the stats count
#      them apart from an agent's own review.sh runs ("by": "agent"); a cached review keeps the mark it has.
#      When a review needs changes and the judge runs, the queue first checks each such review's file references
#      (sniff.sh --findings, mechanically: a file or file:line that is neither at the reviewed commit nor at its
#      base; not its Sniff: lines, nor the text after a "Fix:") and appends the marks, "reference not found", to
#      $REVIEW_DIR/<branch>-<sha>-sniff.md, as "## References of the findings in <review file> ...". The judge
#      (REVIEW_SNIFF) and the branch's next reviews get that file, also one saved by an earlier run: a finding with
#      a wrong reference is the review's mistake. A mark never fails the job, and adds no Flags: line and no event;
#      the log says "<n> reference(s) in the findings of <review file> not found at <sha> (sniff: <file>)", and a
#      check that didn't run only "the reference check of <review file> didn't run: <reason>".
#      A review or judge that ends on a Claude usage limit or login error (review.sh's exit 4 or 5) stops the repo's
#      queue: the other review is stopped at once, the job goes back from running/ to queue/ unchanged, with no result
#      line, and the runner takes no further job and exits 1. It prints one of
#        pr-queue: <repo>: stopped by a Claude usage limit while reviewing <branch>: <Claude's text>. The job is back in
#        the queue. Wait for the reset, then start pr-queue.sh run again
#        pr-queue: <repo>: stopped by a Claude login error while reviewing <branch>: <Claude's text>. The job is back in
#        the queue. Log in to Claude Code (/login), then start pr-queue.sh run again
#      and keeps the time and the message (from "stopped by") in repos/<repo>/stopped, for `status` and `wait`, until
#      the repo's next runner starts. If the branch was queued again meanwhile, the stopped job is removed (job_failed,
#      reason replaced) and the message says "A newer job of the branch is in the queue" instead. Any other error of
#      Claude's fails the job, with its text. The next run reuses the reviews that ended as ready.
#      A Ctrl-C of the runner, a hangup, or a TERM to its whole process group (kill -- -<pgid>), stops the
#      reviews, the judge and their sessions; a kill of the runner's pid alone leaves its job running;
#   3. if the repo has scripts/e2e-gate.mjs and the commit has no local pass: `npm run test:e2e:full`, under the lock.
#      First, under the lock, a speed check: a fixed CPU benchmark (the fastest of 3 runs of a python3 loop, in
#      CPU-seconds, which a normal load hardly changes but a throttled machine raises many times), or the command
#      $PR_QUEUE_BENCH (on PATH, prints one number). Its result against the median of the last 20 accepted ones,
#      kept in $PR_QUEUE_DIR/speed-baseline (shared by all repos: it describes the machine; the first one, or a
#      file without a valid number, starts it anew):
#      - at most $PR_QUEUE_SPEED_MAX (default 4) times the baseline: it is added to the file, and e2e runs;
#      - above: it waits $PR_QUEUE_SPEED_WAIT seconds (default 300), still holding the lock, and checks again, up
#        to 6 times; still slow after that fails the job (slow_machine): the machine, not the branch. A slow
#        result is never stored.
#      A benchmark that fails or prints no number leaves e2e to run without it. PR_QUEUE_SPEED_MAX=0 turns it off;
#   4. open the PR (scripts/create-pr.sh <type> "<description>" if the repo has it, else gh pr create), or push to
#      the open one; the body is the body file (else the current one) with a "Local end-to-end run" section for
#      the commit being pushed, set before the push because CI reads it. If the open PR's current body can't be
#      read, it is left unchanged, with a warning, and the job goes on.
#      A new PR's description gets " (task <id>)" at its end, with the id from the branch's name, unless it already
#      ends with that. A branch without an id gets no suffix, and an open PR keeps its title;
#   5. wait until GitHub shows that commit as the PR's head, then until its checks are done (a failed or
#      cancelled check fails the job);
#   6. squash-merge exactly that commit, with the PR's title, read just before, and its number as the commit's subject,
#      "<title> (#<n>)". When the title can't be read or is empty, the job says so and merges without a subject of
#      its own: GitHub chooses it. Then save the findings that the branch's reviews left open at that commit
#      (review.sh --left-open) as done/<job_id>.left-open, next to the finished job, for `wait`; no file without one.
#      When they can't all be read, or the list can't be written or moved, the job file gets the line
#      left_open_failed=1, the log says so, and the merge goes on. Then remove the worktree and branch (kept if the
#      branch has newer commits), delete the remote branch and pull the main checkout.
# Main only moves when the queue merges, so each branch is tested once, on the commit that gets merged.
# PR_QUEUE_MERGE=0 stops after the checks pass and leaves the PR open.
# PR_QUEUE_CHECKS_TIMEOUT (seconds, default 3600) fails the job when checks are still pending after that long.
# Each repo has its own queue, so one repo's jobs never wait for another's: `run` starts a runner for every
# repo with jobs, side by side, and while any works, one for each repo that gets jobs (it looks every
# PR_QUEUE_POLL seconds, default 5) until no repo has any. A repo whose queue another runner has is looked at
# again each time, so it gets a runner once that one ends. `run <checkout>` works only on that checkout's
# repo. Neither starts while a runner of the old version holds its lock. A repo is its main checkout; it is
# named after that folder. Only the e2e lock (`lock`, step 3) is shared by all repos: it
# guards the machine's one local test stack.
# A repo's runner replaces itself when scripts/queue/, in the checkout this script runs from, has changed since it
# started (e.g. a job merged a change to it and the checkout was pulled). It looks once per job, when it has found the
# next one and before it takes it, compares the folder's git tree at HEAD with the one at its start, and prints
#   pr-queue: <repo>: scripts/queue/ changed (<old commit> -> <new commit>); restarting with the new version
# Then it execs the new pr-queue.sh with `run <main checkout>`: the same process, process group and lock (its fd stays
# open, and PR_QUEUE_LOCK_PID, the runner's pid, tells the new script so), with the job still in the queue. It doesn't
# restart during a job, when no job is left, for uncommitted edits, or when git can't read the tree at the start or
# now (the script isn't in a git repo, or the folder isn't in the commit). The top-level `run` (without a checkout)
# never restarts: it keeps its old code, and the runners it starts later run the new script.
# State lives in $PR_QUEUE_DIR (default ${XDG_STATE_HOME:-~/.local/state}/pr-queue): repos/<repo>/ holds a
# repo's jobs (queue, running, done, failed), logs, results.log, run.lock, stopped (above) and runner.log (the output of
# the runners that `wait` started); e2e.lock and reviews/ are shared.
# Jobs of the old single queue ($PR_QUEUE_DIR/queue, ...) move to their repo's queue once no runner of the
# old version holds $PR_QUEUE_DIR/run.lock.
# Each step also appends a stats event (scripts/queue/events.sh: one JSON line, ids and numbers only) to
# $STATS_EVENTS_FILE (default $PR_QUEUE_DIR/events.jsonl), for the local stats collector; STATS_EVENTS=0 turns
# them off. An event that can't be written is skipped, and never changes what the queue does. A job ends with
# merged, job_ready (PR_QUEUE_MERGE=0) or job_failed {step, reason} (the reasons: see failjob); job_failed of a
# review or a judge also has found, the reviews that found changes (code, tests).
# While a repo's runner works on a job, it keeps Windows from sleeping or throttling the WSL VM: just before the
# job it starts a helper, `powershell.exe -NoProfile -NonInteractive -Command <script>`, that holds a "system
# required" request (SetThreadExecutionState(0x80000001): ES_CONTINUOUS | ES_SYSTEM_REQUIRED, not the display),
# one per job. It holds it until its stdin reaches EOF, or for 12 hours (43200 s) at most, then exits, and
# Windows drops the request. Its stdin is a pipe only the runner holds (not the job), so the helper ends when the
# job does, and with the runner however that ends (a signal, a crash, kill -9). The idle time between jobs isn't
# covered. Its output goes to $PR_QUEUE_DIR/repos/<repo>/awake.log; a helper that fails changes no job. Without
# powershell.exe on PATH (also off WSL), the runner says once, before its first job,
# "pr-queue: <repo>: powershell.exe not found; Windows is not kept awake while the queue runs", and runs its
# jobs as before. PR_QUEUE_AWAKE=0 turns it off (default 1).
set -uo pipefail

STATE="${PR_QUEUE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/pr-queue}"
mkdir -p "$STATE/repos"
# Set for the runner `run` starts per repo, which must never start runners itself: one that did would start
# runners without end. Unset at once, so that its jobs (their reviews and tests) don't inherit it.
CHILD="${PR_QUEUE_CHILD:-}"; unset PR_QUEUE_CHILD
# Set by a repo's runner that restarts itself (see run_repo): its pid, so also this process's. Unset for the same reason.
LOCK_PID="${PR_QUEUE_LOCK_PID:-}"; unset PR_QUEUE_LOCK_PID
PASS_HEADING='## Local end-to-end run'
CHECKS_WAIT="${PR_QUEUE_CHECKS_WAIT:-30}"
REVIEWS="${REVIEW_DIR:-$STATE/reviews}"
HERE="$(dirname "$(readlink -f "$0")")"
CHECKS_TIMEOUT="${PR_QUEUE_CHECKS_TIMEOUT:-3600}"
# Stats events (emit), for the local stats collector; without events.sh, emit does nothing. The state files and
# events the stats app reads are listed in scripts/queue/stats-contract.md: update it with any new event.
EV_REPO=""; EV_BRANCH=""; EV_JOB_ID=""; EV_SHA=""
# shellcheck source=scripts/queue/events.sh
source "$HERE/events.sh" 2>/dev/null || emit() { :; }

die() { echo "pr-queue: $*" >&2; exit 1; }
usage() { sed -n 's/^#   \(pr-queue\.sh .*\)/  \1/p' "$0"; exit 1; }

field() { sed -n "s/^$1=//p" "$2" | head -1; }
# set_repo <repo folder>: work on that repo's queue.
RQ=""; REPO=""; QUEUE=""; RUNNING=""; LOGS=""; RESULTS=""
set_repo() {
  RQ="$1"; REPO="$(basename "$1")"
  QUEUE="$RQ/queue"; RUNNING="$RQ/running"; LOGS="$RQ/logs"; RESULTS="$RQ/results.log"
  mkdir -p "$QUEUE" "$RUNNING" "$LOGS" "$RQ/done" "$RQ/failed"
}
# repo_dir <dir>: for the repo that dir is a checkout of (a worktree counts as its main checkout), sets MAIN_CHECKOUT
# and REPO_DIR, the state folder of its queue, and creates nothing. Two repos whose folders have the same name get
# different queues.
MAIN_CHECKOUT=""; REPO_DIR=""
repo_dir() {
  local main name
  main="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
  main="$(dirname "$main")"; name="$(basename "$main")"
  if [ -f "$STATE/repos/$name/checkout" ] && [ "$(cat "$STATE/repos/$name/checkout")" != "$main" ]; then
    name="$name-$(printf '%s' "$main" | cksum | cut -d' ' -f1)"
  fi
  MAIN_CHECKOUT="$main"; REPO_DIR="$STATE/repos/$name"
}
# use_repo <dir>: work on the queue of dir's repo (see repo_dir), creating its state folder.
use_repo() {
  repo_dir "$1" || return 1
  set_repo "$REPO_DIR"
  echo "$MAIN_CHECKOUT" > "$RQ/checkout"
}
# migrate: moves the jobs of the old single queue to their repos' queues (a job of a runner that died to
# failed/), unless a runner of the old version still holds its lock. A job whose worktree is gone, so its repo
# is unknown, goes to $STATE/legacy/.
migrate() {
  local d job dest
  [ -d "$STATE/queue" ] || [ -d "$STATE/running" ] || [ -d "$STATE/failed" ] || [ -d "$STATE/done" ] || return 0
  if ! flock -n -s "$STATE/run.lock" true; then
    echo "pr-queue: a runner of the old version still works on $STATE/queue; its jobs move to their repos' queues when it is done"
    return 0
  fi
  for d in queue running failed "done"; do
    for job in "$STATE/$d"/*.job; do
      [ -f "$job" ] || continue
      if ( use_repo "$(field worktree "$job")" ); then
        use_repo "$(field worktree "$job")"; dest="$RQ/$d"
        if [ "$d" = running ]; then dest="$RQ/failed"; fi
      else
        dest="$STATE/legacy/$d"; mkdir -p "$dest"
      fi
      mv "${job%.job}".* "$dest/"
    done
    rmdir "$STATE/$d" 2>/dev/null
  done
  RQ=""; REPO=""
}
# jobs_for <dir> <branch>: the job files in dir for exactly that branch.
jobs_for() {
  local job
  for job in "$1"/*.job; do
    if [ -f "$job" ] && [ "$(field branch "$job")" = "$2" ]; then echo "$job"; fi
  done
}
# job_files <branch>: the files of the branch's jobs, in all folders, by their names only (fast: reads no file).
job_files() {
  local d f
  for d in failed running queue "done"; do
    for f in "$RQ/$d"/*-"${1//\//-}".{job,body,brief}; do if [ -f "$f" ]; then echo "$f"; fi; done
  done
}

# need_not_proven <worktree> <branch> <body file or ""> [<the file is the earlier job's>]: for a job with a brief.
# Dies unless the body `run` would use (the body file, else the branch's open PR's, as with_line leaves it) has a
# "Not proven:" line (see the header).
need_not_proven() {
  local pr text fine='("Not proven: none" is fine)' why="which a job with a brief needs"
  local out='outside a "Local end-to-end run" section'
  local re='^[[:space:]]*(([-*+]|#+)[[:space:]]+)?(\*\*)?not proven(\*\*)?:'
  if [ -n "$3" ]; then
    # Through stdin, since awk takes a file name with a "=" for an assignment; not piped into grep -q (pipefail).
    text="$(with_line /dev/stdin "" < "$3")"
    if ! grep -qiE "$re" <<<"$text"; then
      # The copy of the earlier job's body is a temp file: its name would tell the reader nothing.
      [ -z "${4:-}" ] || die "the body kept from the earlier job has no \"Not proven:\" line, $why: pass a body file with one $out $fine"
      die "the body file $3 has no \"Not proven:\" line, $why: add one $out $fine"
    fi
    return
  fi
  pr="$(cd "$1" && gh pr view "$2" --json number,state -q 'select(.state=="OPEN") | .number' 2>/dev/null)"
  [ -n "$pr" ] || die "$2 has no body file and gh shows no open PR, so there is no \"Not proven:\" line, $why: pass a body file with one $fine"
  text="$(cd "$1" && gh pr view "$pr" --json body -q .body 2>/dev/null)" ||
    die "can't read the body of the open PR #$pr to find its \"Not proven:\" line, $why: pass a body file with one $fine"
  text="$(with_line /dev/stdin "" <<<"$text")"
  grep -qiE "$re" <<<"$text" ||
    die "the body of the open PR #$pr has no \"Not proven:\" line, $why: add one to the PR, $out, or pass a body file with one $fine"
}

# task_id <branch>: the task's id in a branch name of the form <type>/<id>-<slug> (see the header); nothing for any
# other name. The only place that knows the form.
task_id() {
  local LC_ALL=C   # so that a-z is these 26 letters only
  if [[ "$1" =~ ^[a-z]+/([1-9][0-9]*)-[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then echo "${BASH_REMATCH[1]}"; fi
}
# need_task_id <worktree> <branch> <type>: dies unless the branch's name has the form, or is an old name: one whose latest
# job in this repo's queue didn't end in MERGED (a failed job alone proves nothing: failed/ keeps those of branches that
# merged later).
need_task_id() {
  local LC_ALL=C type="$3" slug="${2#*/}" word
  [ -z "$(task_id "$2")" ] || return 0
  [ "${PR_QUEUE_BRANCH_CHECK:-1}" != 0 ] || return 0
  look "$2"
  read -r _ _ _ word _ <<<"$SEEN"   # "result <date> <time> <WORD> <branch>: ..."
  if [ "$SEEN" != none ] && [ "$word" != MERGED ]; then return 0; fi
  # The new name: the branch's own type if it has one, and the rest without what the form doesn't allow.
  if [[ "$2" =~ ^[a-z]+/ ]]; then type="${2%%/*}"; fi
  slug="${slug//[^A-Za-z0-9._-]/-}"; slug="${slug#"${slug%%[A-Za-z0-9]*}"}"
  [[ "$slug" == *[A-Za-z]* ]] || slug="<slug>"
  die "the branch name $2 isn't <type>/<id>-<slug>, with the id of its task (@<id> in the task store, without the @), e.g. fix/431-keep-pr-body. Add the task first if there is none, then rename the branch, with the id for <id>: git -C '${1//\'/\'\\\'\'}' branch -m '$type/<id>-$slug'"
}

add() {
  local review="" tests="" brief=""
  while :; do
    case "${1:-}" in
      --review)
        review="${2:-}"; shift 2 || usage
        case "$review" in none|low|medium|high|xhigh) ;; *) die "--review takes none, low, medium, high or xhigh, not '$review'" ;; esac ;;
      --tests)
        tests="${2:-}"; shift 2 || usage
        case "$tests" in on|none) ;; *) die "--tests takes on or none, not '$tests'" ;; esac ;;
      --brief)
        brief="${2:-}"; shift 2 || usage
        if [ "$brief" != none ] && { [ ! -f "$brief" ] || [ ! -s "$brief" ]; }; then
          die "no such brief, or it's empty: '$brief'"
        fi ;;
      *) break ;;
    esac
  done
  [ $# -ge 3 ] || usage
  local wt type="$2" desc="$3" body="${4:-}" branch job file
  [ -d "$1" ] || die "no such directory: $1"
  wt="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || die "$1 is not a git checkout"
  migrate; use_repo "$wt" || die "$1 is not a git checkout"
  branch="$(git -C "$wt" branch --show-current)"
  [ -n "$branch" ] || die "$wt is not on a branch"
  [ "$branch" != main ] || die "$wt is on main; queue a feature branch"
  [ -z "$(git -C "$wt" status --porcelain)" ] || die "$wt has uncommitted changes; commit them first"
  [ -n "$(git -C "$wt" log --oneline origin/main..HEAD 2>/dev/null)" ] || die "$branch has no commits ahead of origin/main"
  if [ -z "$type" ] || [ -z "$desc" ]; then die "type and description must not be empty"; fi
  if [ -n "$body" ]; then [ -f "$body" ] || die "no such body file: $body"; fi
  need_task_id "$wt" "$branch" "$type"
  # A running job's PR is still open, but may merge before this job's turn: a job without a body file would then open
  # a new PR with no description.
  # Without a runner, a job in running/ is one a dead runner left: nothing will merge its PR.
  if [ -z "$body" ] && [ -n "$(jobs_for "$RUNNING" "$branch")" ] && runner_alive; then
    die "$branch is being processed now: its PR may merge before this job's turn, and the new PR would have no description: pass a body file"
  fi
  # Without --review or --tests, keep what the branch's latest earlier job asked for (a fix after a failed review).
  # The brief and the body: only the branch's latest job's (by its name, which starts with the time it was queued), and
  # not when that one merged, so that a later branch of the same name never gets an old one.
  # Copies, made before gh is asked below, since a runner may move the job's files at any time. A look counts only when
  # no file of the branch's jobs moved during it: else the job, its options, its brief or its body may have been missed.
  local d old_review old_tests old_brief latest old_body kept kept_body name lost err files now tries=0
  now="$(job_files "$branch")"
  while :; do
    files="$now"; old_review=""; old_tests=""; latest=""; old_brief=""; old_body=""; kept=""; kept_body=""; lost=""; err=""
    for d in "$RQ/failed" "$RUNNING" "$QUEUE" "$RQ/done"; do
      while read -r job; do
        [ -n "$job" ] || continue
        if [[ "$(basename "$job")" > "$(basename "$latest")" ]]; then latest="$job"; fi
        [ "$d" != "$RQ/done" ] || continue
        if [ -n "$(field review "$job")" ]; then old_review="$(field review "$job")"; fi
        if [ -n "$(field tests "$job")" ]; then old_tests="$(field tests "$job")"; fi
      done < <(jobs_for "$d" "$branch")
    done
    if [ -n "$latest" ] && [ "$(dirname "$latest")" != "$RQ/done" ]; then
      # In any of the folders: the files of a job move one by one, so they can be apart for a moment (or for good, when
      # the runner was killed just then).
      name="$(basename "${latest%.job}")"
      for d in "$RQ/failed" "$RUNNING" "$QUEUE"; do
        if [ -f "$d/$name.brief" ]; then old_brief="$d/$name.brief"; fi
        if [ -f "$d/$name.body" ]; then old_body="$d/$name.body"; fi
      done
    fi
    if [ -z "$brief" ] && [ -n "$old_brief" ]; then
      if ! kept="$(mktemp)" || ! err="$(cp "$old_brief" "$kept" 2>&1)"; then lost=brief; fi
    fi
    if [ -z "$lost" ] && [ -z "$body" ] && [ -n "$old_body" ]; then
      if ! kept_body="$(mktemp)" || ! err="$(cp "$old_body" "$kept_body" 2>&1)"; then lost=body; fi
    fi
    now="$(job_files "$branch")"
    if [ "$now" = "$files" ] && [ -z "$lost" ]; then break; fi
    rm -f ${kept:+"$kept"} ${kept_body:+"$kept_body"}
    if [ "$now" = "$files" ]; then [ -z "$err" ] || echo "$err" >&2; die "can't keep the $lost of the earlier job"; fi
    tries=$((tries + 1))
    [ "$tries" -lt 10 ] || die "the jobs of $branch keep moving between the queue's folders, so the earlier job's options, brief and body can't be kept: run add again"
  done
  if [ -z "$review" ] && [ -n "$old_review" ]; then
    review="$old_review"; echo "pr-queue: keeping --review $review from the earlier job"
  fi
  if [ -z "$tests" ] && [ -n "$old_tests" ]; then
    tests="$old_tests"; echo "pr-queue: keeping --tests $tests from the earlier job"
  fi
  if [ -n "$kept_body" ]; then
    # With an open PR the job keeps that PR's body, which may have been edited since the earlier job.
    # `pr list`, not `pr view`: it succeeds with no output when there is no PR, so a failure isn't taken for that.
    local open=""
    if ! open="$(cd "$wt" && gh pr list --head "$branch" --state open --json number -q '.[].number' 2>/dev/null)"; then
      rm -f ${kept:+"$kept"} "$kept_body"
      die "gh can't say whether $branch has an open PR, so whether to keep the earlier job's body: pass a body file"
    fi
    if [ -n "$open" ]; then
      rm -f "$kept_body"; kept_body=""
    else
      # A PR merged since the earlier job was queued, e.g. by hand after it failed: its body is not for a new PR.
      local merged="" queued
      if ! merged="$(cd "$wt" && gh pr list --head "$branch" --state merged --json mergedAt -q '.[].mergedAt' 2>/dev/null)"; then
        rm -f ${kept:+"$kept"} "$kept_body"
        die "gh can't say whether a PR of $branch merged since the earlier job, so whether to keep its body: pass a body file"
      fi
      # The job's name starts with the time it was queued, in ns. In mergedAt's form, the two compare as text.
      queued="${old_body##*/}"; queued="$(date -u -d "@$((10#${queued%%-*} / 1000000000))" +%Y-%m-%dT%H:%M:%SZ)"
      merged="$(sort <<<"$merged" | tail -1)"
      if [ -n "$merged" ] && [[ ! "$merged" < "$queued" ]]; then
        echo "pr-queue: a PR of $branch merged after the earlier job was queued: not keeping that job's body"
        rm -f "$kept_body"; kept_body=""
      fi
    fi
  fi
  # In a subshell, so that a refusal can remove the copies.
  if [ "$brief" != none ] && [ -n "$brief$old_brief" ]; then
    (need_not_proven "$wt" "$branch" "${body:-$kept_body}" ${kept_body:+earlier}) ||
      { rm -f ${kept:+"$kept"} ${kept_body:+"$kept_body"}; exit 1; }
  fi
  if [ "$brief" = none ]; then
    brief=""; echo "pr-queue: no brief for this job"
  fi
  if [ -n "$kept" ]; then brief="$kept"; echo "pr-queue: keeping the brief from the earlier job"; fi
  if [ -n "$kept_body" ]; then body="$kept_body"; echo "pr-queue: keeping the body from the earlier job"; fi
  # Store the new job first, as .new until it is complete, so that a failure (e.g. a full disk) leaves the old one queued.
  file="$QUEUE/$(date +%s%N)-${branch//\//-}"
  unstored() { rm -f "$file.body" "$file.brief" "$file.new" ${kept:+"$kept"} ${kept_body:+"$kept_body"}; die "can't store the $1"; }
  if [ -n "$body" ]; then cp "$body" "$file.body" || unstored body; fi
  if [ -n "$brief" ]; then cp "$brief" "$file.brief" || unstored brief; fi
  printf 'worktree=%s\nbranch=%s\ntype=%s\ndescription=%s\nreview=%s\ntests=%s\n' "$wt" "$branch" "$type" "$desc" "$review" "$tests" > "$file.new" || unstored job
  mv "$file.new" "$file.job" || unstored job
  rm -f ${kept:+"$kept"} ${kept_body:+"$kept_body"}
  # Re-queueing a branch (after a fix) replaces its old job.
  # Its event: job_failed, replaced (no sha: the job file doesn't keep its commit; its job_queued has it).
  # Only older jobs (the name starts with the time): two adds at once must not delete each other's job.
  while read -r job; do
    [[ "$job" < "$file.job" ]] || continue
    EV_REPO="$REPO" EV_BRANCH="$branch" EV_JOB_ID="$(basename "${job%.job}")" EV_SHA="" emit job_failed step=queue reason=replaced
    rm -f "$job" "${job%.job}.body" "${job%.job}.brief"
  done < <(jobs_for "$QUEUE" "$branch")
  if [ -n "$(jobs_for "$RUNNING" "$branch")" ] && runner_alive; then
    echo "pr-queue: $branch is being processed now; this commit is queued to follow (its worktree and branch are kept)"
  fi
  EV_REPO="$REPO" EV_BRANCH="$branch" EV_JOB_ID="$(basename "$file")" EV_SHA="$(git -C "$wt" rev-parse HEAD 2>/dev/null)" \
    emit job_queued review:opt="$review" tests:opt="$tests" type="$type"
  echo "pr-queue: queued $branch ($(find "$QUEUE" -name '*.job' | wc -l) in the queue of $REPO)"
}

# with_line <body-file> <line>: the body without its old "Local end-to-end run" section, plus one for the line.
with_line() {
  awk -v h="$PASS_HEADING" '$0 == h { skip = 1; next } skip && /^## / { skip = 0 } !skip { out[++n] = $0 }
    END { while (n > 0 && out[n] ~ /^[[:space:]]*$/) n--; for (i = 1; i <= n; i++) print out[i] }' "$1"
  if [ -n "$2" ]; then printf '\n%s\n\n%s\n' "$PASS_HEADING" "$2"; fi
}

# failjob <step> <reason> <message> [<emit field>...]: records the message, moves the job to failed/ and
# returns 1. The step, the reason and the fields go to the job_failed event. Reasons: not_ready (the worktree is
# gone, off the branch or dirty), fetch, conflict, review_code, review_tests, review_error, judge, e2e,
# slow_machine (the speed check before e2e), no_e2e_pass, moved (commits after the review), push, pr, head, checks_failed, checks_timeout, merge; and
# abandoned, for a job a dead runner left in running/ (step start) or whose process ended without failjob (step
# unknown), both in run_repo; and replaced (step queue), for a queued job that a re-queue of its branch replaces
# (add, stop_queue).
JOB=""; LOG=""; BRANCH=""
failjob() {
  emit job_failed step="$1" reason="$2" "${@:4}"
  echo "$(date '+%F %T') FAILED $BRANCH: $3 (log: $LOG)" | tee -a "$RESULTS"
  mv "$JOB.job" "$RQ/failed/" 2>/dev/null
  if [ -f "$JOB.body" ]; then mv "$JOB.body" "$RQ/failed/"; fi
  if [ -f "$JOB.brief" ]; then mv "$JOB.brief" "$RQ/failed/"; fi
  return 1
}
# left_open_failed <what failed>: marks the running job, for wait, when its list of findings left open isn't whole.
left_open_failed() {
  echo "   the list of findings left open isn't complete: $1" | tee -a "$LOG"
  echo left_open_failed=1 >> "$JOB.job"
}
# save_left_open <worktree> <merged commit>: writes the findings the branch's reviews left open at that commit
# (review.sh --left-open) next to the running job, as <job_id>.left-open; no file without one. It never fails the job.
save_left_open() {
  local lines
  lines="$(REVIEW_DIR="$REVIEWS" "$HERE/review.sh" --left-open "$1" "$BRANCH" "$2" 2>>"$LOG")" ||
    left_open_failed "review.sh --left-open failed"
  [ -n "$lines" ] || return 0
  { printf '%s\n' "$lines" > "$JOB.left-open"; } 2>>"$LOG" || left_open_failed "can't write $JOB.left-open"
}
# finishjob: moves the job to done/. The list and its mark go first: wait may look the moment the job is there.
finishjob() {
  local list="$RQ/done/${JOB##*/}.left-open"
  if [ -f "$JOB.left-open" ]; then mv -T "$JOB.left-open" "$list" 2>>"$LOG" || left_open_failed "can't move it to $list"; fi
  mv "$JOB.job" "$RQ/done/"; rm -f "$JOB.body"; if [ -f "$JOB.brief" ]; then mv "$JOB.brief" "$RQ/done/"; fi
}
# review_result <name> <output file> <exit code> <kind> <level>: logs a review.sh run, and adds to $problems why it failed.
review_result() {
  local out file
  out="$(cat "$2")"; printf '%s\n' "$out" >> "$LOG"
  if grep -qx 'already reviewed as ready' <<<"$out"; then echo "   $1: already reviewed as ready" | tee -a "$LOG"; fi
  file="$(sed -n 's/^(saved to \(.*\))$/\1/p' <<<"$out" | tail -1)"
  review_finished "$4" "$5" "$3" "$out"
  if [ "$3" -eq 1 ] && [ -n "$file" ]; then found+=("$file"); findings+="; the $1 found changes to make ($1: $file)"; found_kinds+="$4"$'\n'
  elif [ "$3" -ne 0 ]; then problems+="; the $1 didn't run: $(tail -1 <<<"$out")"; fi
}
# review_finished <kind> <level> <exit code> <review.sh output>: the review_finished event. The verdict is the
# exit code's: 0 ready, 1 needs changes, 3 escalate, else error.
review_finished() {
  local verdict file
  case "$3" in 0) verdict=ready ;; 1) verdict="needs changes" ;; 3) verdict=escalate ;; *) verdict=error ;; esac
  file="$(sed -n 's/^(saved to \(.*\))$/\1/p' <<<"$4" | tail -1)"
  emit review_finished kind="$1" level:opt="$2" exit:int="$3" verdict="$verdict" review_file:opt="${file##*/}" \
    cached:bool="$(grep -qx 'already \(reviewed\|judged\) as ready' <<<"$4" && echo 1)"
}
# end_reviews: stops the reviews still running (review.sh then stops its claude -p session and waits for it), waits for
# them and removes their output files. It stops this shell's jobs, not the saved pids: a review started just before a
# signal has no saved pid yet, and a reaped one's pid may belong to another process.
end_reviews() {
  local pid
  for pid in $(jobs -p); do kill "$pid" 2>/dev/null; done
  wait
  rm -f "$code_out" "$tests_out" "$judge_out"; rm -rf "${sniff_tmp:-}"
}
# stop_reviews <signal>: a Ctrl-C, hangup or TERM to the process group during step 2 stops both reviews.
# Then this job's process ends by the same signal, so the runner does too.
stop_reviews() {
  end_reviews
  trap - "$1"; kill -"$1" "$BASHPID"
}
# stop_queue <4|5> <review.sh output>: a Claude usage limit (4) or login error (5) ended a review or the judge. Puts the
# job back in queue/, writes the marker (the stopped file) and prints why. Returns $STOPPED, the job process's exit
# status that ends run_repo: no other path gives it, and it holds even when the marker can't be written.
STOPPED=90
stop_queue() {
  local name="${JOB##*/}" text f job newer="" what="usage limit" todo="Wait for the reset" back="The job is back in the queue" msg
  if [ "$1" -eq 5 ]; then what="login error"; todo="Log in to Claude Code (/login)"; fi
  text="$(tail -1 <<<"$2")"; text="${text#review: }"; text="${text#claude -p failed (exit *): }"
  # The .job file last: a job in queue/ is complete.
  for f in "$JOB.body" "$JOB.brief" "$JOB.job"; do if [ -f "$f" ]; then mv "$f" "$QUEUE/"; fi; done
  # Looked up after the move, as add looks for older jobs after it stored its own: whichever comes last sees both.
  while read -r job; do if [[ "$job" > "$QUEUE/$name.job" ]]; then newer=1; fi; done < <(jobs_for "$QUEUE" "$BRANCH")
  if [ -n "$newer" ]; then
    back="A newer job of the branch is in the queue"
    if rm "$QUEUE/$name.job" 2>/dev/null; then EV_SHA="" emit job_failed step=queue reason=replaced; fi
    rm -f "$QUEUE/$name.body" "$QUEUE/$name.brief"
  fi
  msg="stopped by a Claude $what while reviewing $BRANCH: $text. $back. $todo, then start pr-queue.sh run again"
  { echo "$(date '+%F %T') $msg" > "$RQ/stopped"; } 2>/dev/null
  echo "pr-queue: $REPO: $msg" | tee -a "$LOG"
  return "$STOPPED"
}
# stop_marker: why the current repo's queue is stopped, or nothing.
stop_marker() { head -1 "$RQ/stopped" 2>/dev/null; }

# sniff_title <sha>: the sniff file's title line, if $sniff_file is new (or empty).
sniff_title() {
  if [ ! -s "$sniff_file" ]; then printf '# Sniff of the reviews'"'"' findings: %s at %s\n\n' "$BRANCH" "$1"; fi
}
# sniff_findings <sha> <review file>...: checks the file references of the reviews that need changes, at the
# reviewed commit or its base (sniff.sh --findings, mechanical), before the judge. A review with marks gets a
# block in $sniff_file: "## References of the findings in <review file> (...)" and the marks, never a Flags: line.
# A mark fails nothing: it is the review's mistake, not the agent's, and only tells the judge. A check that didn't
# run only adds a log line.
sniff_findings() {
  local sha="$1" short f rc n reason; shift
  short="$(git rev-parse --short "$sha")"
  for f in "$@"; do
    sniff_tmp="$(mktemp -d)" || { echo "   the reference check of $f didn't run: can't create a temp folder" | tee -a "$LOG"; continue; }
    bash "$HERE/sniff.sh" "$f" --findings --repo "$PWD" --commit "$sha" </dev/null >"$sniff_tmp/out" 2>"$sniff_tmp/err"; rc=$?
    if [ "$rc" -gt 1 ]; then
      reason="$(head -1 "$sniff_tmp/err")"; reason="${reason#sniff: }"
      echo "   the reference check of $f didn't run: ${reason:-sniff.sh exited $rc}" | tee -a "$LOG"
    elif [ "$rc" -eq 1 ] && grep -v '^Flags: ' "$sniff_tmp/out" | grep . > "$sniff_tmp/marks"; then
      n="$(wc -l < "$sniff_tmp/marks")"
      { sniff_title "$sha"; printf '## References of the findings in %s (sniff.sh --findings at %s)\n\n' "$f" "$sha"
        cat "$sniff_tmp/marks"; echo; } >> "$sniff_file" 2>>"$LOG" ||
        echo "   can't write the reference check to $sniff_file" | tee -a "$LOG"
      echo "   $n reference(s) in the findings of $f not found at $short (sniff: $sniff_file)" | tee -a "$LOG"
    fi
    rm -rf "$sniff_tmp"; sniff_tmp=""
  done
}

# The speed check before e2e (step 3). say <message>: to the log and the output (fd 7, in the e2e subshell).
SPEED_TRIES=6
say() { echo "   $*" | tee -a "$LOG" >&7; }
# number <value>: whether it is a number above 0.
number() { [[ "$1" =~ ^[0-9]*\.?[0-9]+$ ]] && awk -v v="$1" 'BEGIN { exit !(v + 0 > 0) }'; }
# speed_bench: one measurement, in CPU-seconds: $PR_QUEUE_BENCH's, else the fastest of 3 runs of a fixed loop (about
# 0.3 s each on this machine).
speed_bench() {
  if [ -n "${PR_QUEUE_BENCH:-}" ]; then command "$PR_QUEUE_BENCH" 2>/dev/null; return; fi
  python3 -I -c '
import time
def once():
    t = time.process_time(); x = 0
    for i in range(1000000): x += i * i % 7
    return time.process_time() - t
print("%.3f" % min(once() for _ in range(3)))'
}
# valid_lines <file>: its lines that are numbers above 0.
valid_lines() { awk '/^[0-9]*\.?[0-9]+$/ && $0 + 0 > 0' "$1"; }
# speed_check <file>: 0 when e2e may run; 75, with the last ratio in the file, when the machine stayed too slow.
speed_check() {
  local max="${PR_QUEUE_SPEED_MAX:-4}" wait="${PR_QUEUE_SPEED_WAIT:-300}" file="$STATE/speed-baseline" v base r n=0
  [ "$max" != 0 ] || return 0
  while :; do
    if ! v="$(speed_bench)" || ! number "$v"; then
      say "speed check failed (the benchmark printed no number); e2e runs without it"; return 0
    fi
    if [ ! -f "$file" ]; then
      echo "$v" > "$file"; say "speed baseline set: $v s CPU ($file)"; return 0
    fi
    base="$(valid_lines "$file" | sort -g | awk '{ a[NR] = $0 } END { if (NR) print (NR % 2 ? a[(NR + 1) / 2] : (a[NR / 2] + a[NR / 2 + 1]) / 2) }')"
    if [ -z "$base" ]; then
      say "speed baseline unreadable ($file); starting a new one"; echo "$v" > "$file"; return 0
    fi
    r="$(awk -v v="$v" -v b="$base" 'BEGIN { printf "%.1f", v / b }')"
    if awk -v v="$v" -v b="$base" -v m="$max" 'BEGIN { exit !(v / b <= m) }'; then
      say "machine speed: ${r}× baseline"
      { valid_lines "$file"; echo "$v"; } | tail -n 20 > "$file.new" && mv "$file.new" "$file"
      return 0
    fi
    if [ "$n" -ge "$SPEED_TRIES" ]; then echo "$r" > "$1"; return 75; fi
    n=$((n + 1))
    say "machine slow: ${r}× baseline; checking again in $wait s ($n of $SPEED_TRIES)"
    sleep "$wait"
  done
}

process() {
  JOB="${1%.job}"
  local wt type desc pr sha line main_dir merged level review_rc reviewed="" tries=0
  wt="$(field worktree "$1")"; BRANCH="$(field branch "$1")"; type="$(field type "$1")"; desc="$(field description "$1")"
  LOG="$LOGS/$BRANCH.log"; mkdir -p "$(dirname "$LOG")"
  EV_REPO="$REPO"; EV_BRANCH="$BRANCH"; EV_JOB_ID="$(basename "$JOB")"; EV_SHA="$(git -C "$wt" rev-parse HEAD 2>/dev/null)"
  emit job_started
  echo "== $(date '+%F %T') $BRANCH" | tee -a "$LOG"
  cd "$wt" 2>/dev/null || { failjob start not_ready "worktree $wt is gone"; return; }
  [ "$(git branch --show-current)" = "$BRANCH" ] || { failjob start not_ready "$wt is no longer on $BRANCH"; return; }
  [ -z "$(git status --porcelain)" ] || { failjob start not_ready "uncommitted changes in $wt"; return; }

  # 1. Up to date with main.
  git fetch -q origin >>"$LOG" 2>&1 || { failjob main fetch "git fetch failed"; return; }
  if ! git merge-base --is-ancestor origin/main HEAD; then
    if ! git merge --no-edit -q origin/main >>"$LOG" 2>&1; then
      local files; files="$(git diff --name-only --diff-filter=U)"
      git merge --abort >>"$LOG" 2>&1
      emit main_merged result=conflict files:list="$files"
      files="$(tr '\n' ' ' <<<"$files")"
      failjob main conflict "merge conflict with origin/main in: ${files% }"; return
    fi
    EV_SHA="$(git rev-parse HEAD)"; emit main_merged result=merged
    echo "   merged origin/main" | tee -a "$LOG"
  else
    emit main_merged result=clean
  fi

  # 2. Review the code and the tests, in fresh sessions at the same time, before the e2e run is spent on it.
  local tests code_pid="" tests_pid="" code_out="" tests_out="" judge_out="" problems="" findings="" found=() found_kinds="" judged
  local sniff_tmp="" sniff_file="" sniff_env=()
  level="$(field review "$1")"; tests="$(field tests "$1")"
  local brief=""; if [ -f "$JOB.brief" ]; then brief="$JOB.brief"; fi
  if [ "$level" = none ]; then
    echo "   not reviewed (queued with --review none)" | tee -a "$LOG"; level=""
  elif [ "${PR_QUEUE_REVIEW:-}" != 0 ] || [ -n "$level" ]; then
    level="${level:-${PR_QUEUE_REVIEW:-medium}}"
  fi
  if [ "$tests" = none ]; then
    echo "   tests not reviewed (queued with --tests none)" | tee -a "$LOG"; tests=""
  elif [ "${PR_QUEUE_TEST_REVIEW:-}" != 0 ] || [ "$tests" = on ]; then
    tests=on
  else
    tests=""
  fi
  if [ -n "$level$tests" ]; then
    reviewed="$(git rev-parse HEAD)"
    code_out="$(mktemp)"; tests_out="$(mktemp)"
    trap 'stop_reviews INT' INT; trap 'stop_reviews TERM' TERM; trap 'stop_reviews HUP' HUP
    if [ -n "$level" ]; then
      echo "   reviewing $(git rev-parse --short HEAD) (/code-review $level)" | tee -a "$LOG"
      emit review_started kind=code level="$level"
      REVIEW_BY=queue REVIEW_DIR="$REVIEWS" REVIEW_SKIP_TESTS="${tests:+1}" REVIEW_BRIEF="$brief" "$HERE/review.sh" "$wt" "$level" >"$code_out" 2>&1 &
      code_pid=$!
    fi
    if [ -n "$tests" ]; then
      echo "   reviewing the tests of $(git rev-parse --short HEAD)" | tee -a "$LOG"
      emit review_started kind=tests level:opt=
      REVIEW_BY=queue REVIEW_DIR="$REVIEWS" REVIEW_BRIEF="$brief" "$HERE/review.sh" --tests "$wt" >"$tests_out" 2>&1 &
      tests_pid=$!
    fi
    # Whichever ends first, so that a limit or login error (4, 5) in one stops the other at once. The results are
    # still taken in this order: the code review's, then the test review's.
    local code_rc="" tests_rc="" left done_pid stopped=""
    while :; do
      left=()
      if [ -n "$code_pid" ] && [ -z "$code_rc" ]; then left+=("$code_pid"); fi
      if [ -n "$tests_pid" ] && [ -z "$tests_rc" ]; then left+=("$tests_pid"); fi
      [ ${#left[@]} -gt 0 ] || break
      done_pid=""; wait -n -p done_pid "${left[@]}"; review_rc=$?
      # wait -n doesn't know a job that bash has already reaped; wait <pid> still has its status.
      if [ -z "${done_pid:-}" ]; then done_pid="${left[0]}"; wait "$done_pid"; review_rc=$?; fi
      if [ "$done_pid" = "$code_pid" ]; then
        code_rc=$review_rc; review_result review "$code_out" "$code_rc" code "$level"
      else
        tests_rc=$review_rc
      fi
      case "$review_rc" in 4|5) stopped="$review_rc"; break ;; esac
    done
    if [ -n "$tests_rc" ]; then review_result "test review" "$tests_out" "$tests_rc" tests ""; fi
    if [ -n "$stopped" ]; then
      local limited="$code_out"; if [ "$tests_rc" = "$stopped" ]; then limited="$tests_out"; fi
      limited="$(cat "$limited")"
      end_reviews; trap - INT TERM HUP
      stop_queue "$stopped" "$limited"; return
    fi
    rm -f "$code_out" "$tests_out"
    if [ -n "$problems" ]; then trap - INT TERM HUP; failjob review review_error "${problems#; }$findings" found:list="${found_kinds%$'\n'}"; return; fi
    if [ ${#found[@]} -gt 0 ] && [ "${PR_QUEUE_JUDGE:-1}" = 0 ]; then
      # Both reviews' findings: the code's is named as the reason, and both kinds are in found.
      trap - INT TERM HUP
      local reason=review_tests; if grep -qx code <<<"$found_kinds"; then reason=review_code; fi
      failjob review "$reason" "${findings#; }" found:list="${found_kinds%$'\n'}"; return
    fi
    if [ ${#found[@]} -gt 0 ]; then
      # The findings' file references that don't exist, marked for the judge in the commit's sniff file.
      sniff_file="$REVIEWS/${BRANCH//\//-}-$(git rev-parse --short=12 "$reviewed")-sniff.md"
      sniff_findings "$reviewed" "${found[@]}"
      if [ -f "$sniff_file" ]; then sniff_env=(REVIEW_SNIFF="$sniff_file"); fi
      echo "   judging the findings (review.sh --judge)" | tee -a "$LOG"
      emit review_started kind=judge level:opt=
      judge_out="$(mktemp)"
      env ${sniff_env[@]+"${sniff_env[@]}"} REVIEW_BY=queue REVIEW_DIR="$REVIEWS" REVIEW_BRIEF="$brief" "$HERE/review.sh" --judge "$wt" "${found[@]}" >"$judge_out" 2>&1 &
      wait $!; review_rc=$?
      trap - INT TERM HUP
      judged="$(cat "$judge_out")"; rm -f "$judge_out"; printf '%s\n' "$judged" >> "$LOG"
      review_finished judge "" "$review_rc" "$judged"
      case "$review_rc" in 4|5) stop_queue "$review_rc" "$judged"; return ;; esac
      local jfile; jfile="$(sed -n 's/^(saved to \(.*\))$/\1/p' <<<"$judged" | tail -1)"
      case "$review_rc" in
        0) echo "   the judge found nothing to fix (judge: $jfile)" | tee -a "$LOG" ;;
        1)
          local rn; rn="$(sed -n 's/^judged round \([0-9][0-9]*\) with changes to make, none critical$/\1/p' <<<"$judged" | tail -1)"
          if [ -n "$rn" ]; then
            failjob judge judge "${findings#; }; the judge confirmed changes to make (judge: $jfile); judged round $rn, no critical finding: once the confirmed findings, code and tests, are fixed, re-queue with --tests none (code review and e2e still run)" found:list="${found_kinds%$'\n'}"; return
          fi
          failjob judge judge "${findings#; }; the judge confirmed changes to make (judge: $jfile)" found:list="${found_kinds%$'\n'}"; return ;;
        3)
          local rn
          rn="$(sed -n 's/^the judge confirmed a critical finding in judged round \([0-9][0-9]*\) .*$/\1/p' <<<"$judged" | tail -1)"
          if [ -n "$rn" ]; then
            emit escalated reason=confirmed_critical review_file:opt="${jfile##*/}"
            failjob judge judge "needs your decision: the judge confirmed a critical finding in judged round $rn (judge: $jfile)" \
              found:list="${found_kinds%$'\n'}"
            return
          fi
          rn="$(sed -n 's/^the judge found changes to make in \([0-9][0-9]*\) judged rounds .*$/\1/p' <<<"$judged" | tail -1)"
          if [ -n "$rn" ]; then
            emit escalated reason=round_limit review_file:opt="${jfile##*/}"
            failjob judge judge "needs your decision: the branch still had changes to make after $rn judged rounds (judge: $jfile)" \
              found:list="${found_kinds%$'\n'}"
            return
          fi
          emit escalated reason=critical_finding review_file:opt="${jfile##*/}"
          failjob judge judge "needs your decision: the judge rejected a finding that would be critical if real (judge: $jfile)" \
            found:list="${found_kinds%$'\n'}"
          return ;;
        *) failjob judge review_error "${findings#; }; the judge didn't run: $(tail -1 <<<"$judged")" found:list="${found_kinds%$'\n'}"; return ;;
      esac
    fi
    trap - INT TERM HUP
  fi

  # 3. The full local suite, once, on this exact commit.
  line=""
  if [ -f scripts/e2e-gate.mjs ]; then
    if ! node scripts/e2e-gate.mjs pr-line >/dev/null 2>&1; then
      echo "   running the full e2e suite on $(git rev-parse --short HEAD)" | tee -a "$LOG"
      # The e2e lock is held on fd 8 for the subshell, so that e2e_started is emitted once it is held.
      # The speed check runs under the lock too, so no other e2e run loads the machine while it measures. Its
      # messages go to fd 7, the output. A slow machine ends the subshell with 75 and its ratio in $slow:
      # failjob and its event only work out here.
      emit e2e_waiting
      local slow; slow="$(mktemp)"
      ( flock 8 || exit 1; speed_check "$slow" || exit 75; emit e2e_started; npm run test:e2e:full 7>&- ) \
        7>&1 8>"$STATE/e2e.lock" >>"$LOG" 2>&1
      local e2e_rc=$?
      if [ "$e2e_rc" -eq 75 ] && [ -s "$slow" ]; then
        local ratio; ratio="$(cat "$slow")"; rm -f "$slow"
        failjob e2e slow_machine "machine too slow: ${ratio}× baseline after $SPEED_TRIES re-checks; e2e not run, the branch was not tested"
        return
      fi
      rm -f "$slow"
      emit e2e_finished rc:int="$e2e_rc"
      [ "$e2e_rc" -eq 0 ] || { failjob e2e e2e "the full e2e suite failed"; return; }
    fi
    line="$(node scripts/e2e-gate.mjs pr-line 2>>"$LOG")" || { failjob e2e no_e2e_pass "no local e2e pass recorded for $(git rev-parse --short HEAD)"; return; }
  fi
  sha="$(git rev-parse HEAD)"
  if [ -n "$reviewed" ] && [ "$sha" != "$reviewed" ]; then
    EV_SHA="$sha"; failjob e2e moved "$BRANCH got commits after the review; queue it again to review them"; return
  fi
  EV_SHA="$sha"

  # 4. Open the PR, or update the open one. The body goes first: CI reads it when the push arrives.
  pr="$(gh pr view "$BRANCH" --json number,state -q 'select(.state=="OPEN") | .number' 2>/dev/null)"
  local new_pr=""; [ -n "$pr" ] || new_pr=1
  # A new PR's title names the task.
  local id title; id="$(task_id "$BRANCH")"
  if [ -n "$id" ] && [[ "$desc" != *" (task $id)" ]]; then desc+=" (task $id)"; fi
  if [ -n "$pr" ]; then
    # A body that can't be read is left alone: the pass line by itself would replace the description.
    if [ -f "$JOB.body" ]; then cp "$JOB.body" "$JOB.base"; else gh pr view "$pr" --json body -q .body > "$JOB.base" 2>>"$LOG"; fi \
      || { echo "   could not read the body of #$pr; left it unchanged" | tee -a "$LOG"; rm -f "$JOB.base"; }
    if [ -f "$JOB.base" ]; then
      with_line "$JOB.base" "$line" > "$JOB.newbody"
      gh pr edit "$pr" --body-file "$JOB.newbody" >>"$LOG" 2>&1 || echo "   could not set the body of #$pr" | tee -a "$LOG"
    fi
    rm -f "$JOB.base" "$JOB.newbody"
    git push -q origin "$sha:refs/heads/$BRANCH" >>"$LOG" 2>&1 || { failjob pr push "git push failed"; return; }
  elif [ -x scripts/create-pr.sh ]; then
    GH_BROWSER=true BROWSER=true scripts/create-pr.sh "$type" "$desc" </dev/null >>"$LOG" 2>&1 \
      || { failjob pr pr "scripts/create-pr.sh failed"; return; }
    pr="$(gh pr view "$BRANCH" --json number -q .number 2>/dev/null)"
    if [ -n "$pr" ] && [ -f "$JOB.body" ]; then
      with_line "$JOB.body" "$line" > "$JOB.newbody"
      gh pr edit "$pr" --body-file "$JOB.newbody" >>"$LOG" 2>&1 || echo "   could not set the body of #$pr" | tee -a "$LOG"
      rm -f "$JOB.newbody"
    fi
  else
    git push -q origin "$sha:refs/heads/$BRANCH" >>"$LOG" 2>&1 || { failjob pr push "git push failed"; return; }
    if [ -f "$JOB.body" ]; then with_line "$JOB.body" "$line"; else with_line /dev/null "$line"; fi > "$JOB.newbody"
    gh pr create --base main --head "$BRANCH" --title "$type: $desc" --body-file "$JOB.newbody" >>"$LOG" 2>&1
    local rc=$?; rm -f "$JOB.newbody"
    [ $rc -eq 0 ] || { failjob pr pr "gh pr create failed"; return; }
  fi
  pr="$(gh pr view "$BRANCH" --json number -q .number 2>/dev/null)"
  [ -n "$pr" ] || { failjob pr pr "no PR found for $BRANCH"; return; }
  emit pr_opened pr:int="$pr" new:bool="$new_pr"

  # 5. Checks of this commit, not of the PR's previous head.
  until [ "$(gh pr view "$pr" --json headRefOid -q .headRefOid 2>/dev/null)" = "$sha" ]; do
    tries=$((tries + 1)); [ $tries -lt 10 ] || { failjob checks head "#$pr does not show $sha as its head"; return; }
    sleep "$CHECKS_WAIT"
  done
  echo "   PR #$pr, waiting for the checks" | tee -a "$LOG"
  # Done when some are reported and none is pending, twice in a row (a workflow can start late).
  # A check that stays pending (a stuck runner, a workflow that never starts) fails the job at the deadline,
  # so it can't block the queue.
  local checks bad pending passes=0 deadline=$((SECONDS + CHECKS_TIMEOUT)) waited polls=0; tries=0
  if [ $((CHECKS_TIMEOUT % 60)) -eq 0 ]; then waited="$((CHECKS_TIMEOUT / 60))m"; else waited="${CHECKS_TIMEOUT}s"; fi
  while :; do
    checks="$(gh pr checks "$pr" --json name,bucket -q '.[] | "\(.bucket)\t\(.name)"' 2>>"$LOG")"; polls=$((polls + 1))
    [ -n "$checks" ] && echo "$checks" >> "$LOG"
    bad="$(awk -F'\t' '$1 == "fail" || $1 == "cancel" { print $2 }' <<<"$checks" | sort -u)"
    if [ -n "$bad" ]; then
      emit checks_finished result=fail failed:list="$bad" polls:int="$polls"
      bad="$(paste -sd, - <<<"$bad")"
      failjob checks checks_failed "checks failed on #$pr: $bad"; return
    fi
    if [ -z "$checks" ]; then
      passes=0; tries=$((tries + 1))
      if [ $tries -ge 10 ]; then
        emit checks_finished result=none failed:list= polls:int="$polls"
        failjob checks checks_timeout "no checks reported on #$pr"; return
      fi
    elif grep -q '^pending' <<<"$checks"; then
      passes=0
      if [ "$SECONDS" -ge "$deadline" ]; then
        pending="$(awk -F'\t' '$1 == "pending" { print $2 }' <<<"$checks" | sort -u)"
        emit checks_finished result=timeout failed:list= pending:list="$pending" polls:int="$polls"
        pending="$(paste -sd, - <<<"$pending")"
        failjob checks checks_timeout "checks still pending on #$pr after $waited: $pending"; return
      fi
    else
      passes=$((passes + 1))
      if [ $passes -ge 2 ]; then emit checks_finished result=pass failed:list= polls:int="$polls"; break; fi
    fi
    sleep "$CHECKS_WAIT"
  done

  # 6. Merge exactly the tested commit, and clean up.
  if [ "${PR_QUEUE_MERGE:-1}" = 0 ]; then
    emit job_ready pr:int="$pr"
    echo "$(date '+%F %T') READY $BRANCH: #$pr passed, left open (PR_QUEUE_MERGE=0)" | tee -a "$RESULTS"
    finishjob; return
  fi
  # The subject is the PR's title: by default GitHub takes a one-commit PR's from the commit. Read now, since it may have
  # been edited while the checks ran.
  local subject=()
  if title="$(gh pr view "$pr" --json title -q .title 2>>"$LOG")" && [ -n "$title" ]; then
    subject=(--subject "$title (#$pr)")
  else
    echo "   could not read the title of #$pr; GitHub chooses the squash commit's subject" | tee -a "$LOG"
  fi
  gh pr merge "$pr" --squash --match-head-commit "$sha" "${subject[@]}" >>"$LOG" 2>&1
  [ "$(gh pr view "$pr" --json state -q .state 2>/dev/null)" = MERGED ] || { failjob merge merge "merging #$pr failed"; return; }
  merged="$(gh pr view "$pr" --json mergeCommit -q .mergeCommit.oid 2>/dev/null)"
  emit merged pr:int="$pr" merge_sha:opt="$merged"
  save_left_open "$wt" "$sha"   # while the worktree is there
  main_dir="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
  cd "$main_dir" || return
  if [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$sha" ]; then
    git worktree remove "$wt" >>"$LOG" 2>&1 || echo "   left the worktree $wt (not clean)" | tee -a "$LOG"
    git branch -D -q "$BRANCH" >>"$LOG" 2>&1
    git push -q origin --delete "$BRANCH" >>"$LOG" 2>&1 || true
  else
    echo "   $BRANCH has commits after the merged $(git rev-parse --short "$sha"); kept the worktree and branch" | tee -a "$LOG"
  fi
  # Untracked files don't block the pull (a fast-forward refuses to overwrite them); changes to tracked files do.
  if [ "$(git branch --show-current)" = main ] && [ -z "$(git status --porcelain --untracked-files=no)" ]; then
    git pull -q --ff-only >>"$LOG" 2>&1 || echo "   could not pull $main_dir" | tee -a "$LOG"
  else
    echo "   did not pull $main_dir: it is not on main or has changes to tracked files" | tee -a "$LOG"
  fi
  echo "$(date '+%F %T') MERGED $BRANCH: #$pr as ${merged:0:7}" | tee -a "$RESULTS"
  finishjob
}

run() {
  case "${PR_QUEUE_REVIEW:-medium}" in
    0|low|medium|high|xhigh) ;;
    *) die "PR_QUEUE_REVIEW must be 0 (no code reviews), low, medium, high or xhigh, not '$PR_QUEUE_REVIEW'" ;;
  esac
  case "${PR_QUEUE_TEST_REVIEW:-1}" in
    0|1) ;;
    *) die "PR_QUEUE_TEST_REVIEW must be 0 (no test reviews) or 1, not '$PR_QUEUE_TEST_REVIEW'" ;;
  esac
  case "${PR_QUEUE_JUDGE:-1}" in
    0|1) ;;
    *) die "PR_QUEUE_JUDGE must be 0 (no judge: a review that needs changes fails the job) or 1, not '$PR_QUEUE_JUDGE'" ;;
  esac
  case "${PR_QUEUE_AWAKE:-1}" in
    0|1) ;;
    *) die "PR_QUEUE_AWAKE must be 0 (don't keep Windows awake) or 1, not '$PR_QUEUE_AWAKE'" ;;
  esac
  local speed="${PR_QUEUE_SPEED_MAX:-4}"
  if [ "$speed" != 0 ] && ! { [[ "$speed" =~ ^[0-9]*\.?[0-9]+$ ]] && awk -v m="$speed" 'BEGIN { exit !(m + 0 > 1) }'; }; then
    die "PR_QUEUE_SPEED_MAX must be 0 (no speed check) or a number above 1, not '$speed'"
  fi
  [[ "${PR_QUEUE_SPEED_WAIT:-300}" =~ ^[0-9]+$ ]] || die "PR_QUEUE_SPEED_WAIT must be a whole number of seconds, not '$PR_QUEUE_SPEED_WAIT'"
  POLL="${PR_QUEUE_POLL:-5}"
  [[ "$POLL" =~ ^[0-9]*\.?[0-9]+$ && "$POLL" =~ [1-9] ]] || die "PR_QUEUE_POLL must be a number of seconds above 0, not '$POLL'"
  migrate
  # A runner of the old version works on all repos' jobs under the old lock; a new one beside it could run a
  # second job of the same repo. A shared lock to check: it fails only beside the old runner's exclusive one,
  # not beside another new runner checking at the same time.
  if ! flock -n -s "$STATE/run.lock" true; then
    die "a runner of the old version (one queue for all repos) is still working; run again when it is done"
  fi
  if [ $# -ge 1 ]; then
    use_repo "$1" || die "$1 is not a git checkout"; run_repo; return
  fi
  [ -z "$CHILD" ] || die "a repo's runner must not start runners for every repo"
  # A runner of its own for every repo with jobs, side by side, each in a process group of its own (so that a
  # TERM to it reaches its job and the job's reviews too). While any works, every $PR_QUEUE_POLL seconds, it
  # notes the ones that ended and starts one for each repo that has jobs by then (a job left in running/ too:
  # run_repo moves it to failed/), so a job queued to a repo never waits for another repo's queue. A repo whose
  # runner failed (it said why) is left out, so this ends. A repo whose queue another runner has is tried again
  # at each poll (said once), so a job queued to it after that runner ends still gets a runner while this one
  # works; when this one has nothing left to do, it ends and names the repos still busy with jobs.
  local d p sig given_up=" " active=" " busy=" "
  local -A repo_of=()  # pid of each repo's runner -> its repo folder
  # A Ctrl-C or kill of this runner stops them with a TERM to each one's process group, waits until each group
  # is gone (its job stopping its reviews too; at most 70 s: a review session gets 30 s to stop, then 30 s
  # more), then ends this one by the same signal.
  for sig in INT TERM HUP; do
    # shellcheck disable=SC2064,SC2154  # $sig now; the pids (and p) are expanded when the trap runs
    trap "for p in \"\${!repo_of[@]}\"; do kill -TERM -- -\$p 2>/dev/null; done
      for p in \"\${!repo_of[@]}\"; do for _ in \$(seq 700); do kill -0 -- -\$p 2>/dev/null || break; sleep 0.1; done; done
      trap - $sig; kill -$sig \$\$" "$sig"
  done
  while :; do
    for d in "$STATE"/repos/*/; do
      d="${d%/}"
      if [[ "$given_up$active" == *" $d "* ]] || [ -z "$(find "$d/queue" "$d/running" -name '*.job' 2>/dev/null | head -1)" ]; then
        continue
      fi
      if ! flock -n "$d/run.lock" true; then
        if [[ "$busy" != *" $d "* ]]; then
          echo "pr-queue: $(basename "$d"): a runner is already working on the queue"; busy+="$d "
        fi
        continue
      fi
      busy="${busy/" $d "/ }"
      PR_QUEUE_CHILD=1 setsid bash "$0" run "$(cat "$d/checkout")" &
      repo_of[$!]="$d"; active+="$d "
    done
    [ ${#repo_of[@]} -gt 0 ] || break
    # In the background, so that a signal is handled at once, not when the sleep ends.
    sleep "$POLL" & wait $!
    # An ended runner: bash has reaped it (kill -0 fails), and wait gives its exit status.
    for p in "${!repo_of[@]}"; do
      kill -0 "$p" 2>/dev/null && continue
      wait "$p" || given_up+="${repo_of[$p]} "
      active="${active/" ${repo_of[$p]} "/ }"; unset "repo_of[$p]"
    done
  done
  trap - INT TERM HUP
  for d in $busy; do
    [[ "$given_up" == *" $d "* ]] || [ -z "$(find "$d/queue" "$d/running" -name '*.job' 2>/dev/null | head -1)" ] ||
      given_up+="$d "
  done
  if [ "$given_up" = " " ]; then echo "pr-queue: the queues are empty"; return; fi
  echo "pr-queue: jobs left in the queue of:$(for d in $given_up; do printf " %s" "$(basename "$d")"; done) (see above)"
}

# The helper's PowerShell (see the header): the request for its thread, then a wait for stdin's EOF, at most
# 12 hours. It has no double quotes (the C# string's come from [char]34), which the way to Windows could mangle.
AWAKE_PS=$(cat <<'EOF'
$k = Add-Type -Name Awake -Namespace PrQueue -PassThru -MemberDefinition ('[DllImport(' + [char]34 + 'kernel32.dll' + [char]34 + ')] public static extern uint SetThreadExecutionState(int f);'); if (-not $k::SetThreadExecutionState(0x80000001)) { 'SetThreadExecutionState failed' }; [void][Console]::In.ReadToEndAsync().Wait([TimeSpan]::FromSeconds(43200))
EOF
)
# awake_start: starts the helper, its stdin the read end of a pipe whose write end is this shell's fd 7. The
# helper gets neither fd 7 nor the runner's lock (fd 9).
AWAKE_PID=""
awake_start() {
  exec 7> >(exec powershell.exe -NoProfile -NonInteractive -Command "$AWAKE_PS" >>"$RQ/awake.log" 2>&1 9>&-)
  AWAKE_PID=$!
}
# awake_stop: closes the pipe, so the helper ends, and waits for it (at most 10 s).
awake_stop() {
  [ -n "$AWAKE_PID" ] || return 0
  exec 7>&-
  for _ in $(seq 100); do kill -0 "$AWAKE_PID" 2>/dev/null || break; sleep 0.1; done
  AWAKE_PID=""
}

# runner_alive: whether any process has the lock file of the current repo's runner open. It looks in /proc and never
# takes the lock, not even for a moment: a runner that starts just then would find it held and give up.
runner_alive() {
  local fd
  for fd in /proc/[0-9]*/fd/*; do
    if [ "$fd" -ef "$RQ/run.lock" ]; then return 0; fi
  done
  return 1
}

# printable <text>: the text without control characters (C0, DEL, C1) and the line breaks U+2028 and U+2029, so
# that it can't fake a line or send escape codes. It works on bytes, so it is the same in every locale.
printable() {
  local LC_ALL=C s="$1" was
  # Until nothing changes: taking one out can join the bytes around it into another.
  while was="$s"; s="${s//[[:cntrl:]]/}"; s="${s//$'\xc2'[$'\x80'-$'\x9f']/}"; s="${s//$'\xe2\x80'[$'\xa8'$'\xa9']/}"
    [ "$s" != "$was" ]; do :; done
  printf '%s' "$s"
}

# session_name <session id>: the name of that Claude session, from its sessions/*.json file (the last modified one
# that has a usable name), cleaned like printable; nothing when there is none.
session_name() {
  python3 -I -X utf8 -c '
import glob, json, os, sys, unicodedata
folder, sid = sys.argv[1:]
breaks = (chr(0x2028), chr(0x2029))
found = []
for path in glob.glob(os.path.join(glob.escape(folder), "*.json")):
    try:
        if not os.path.isfile(path):  # opening a pipe would hang
            continue
        with open(path, encoding="utf-8") as f:
            session = json.load(f)
        if session["sessionId"] != sid or not isinstance(session["name"], str):
            continue
        name = "".join(c for c in session["name"] if unicodedata.category(c) != "Cc" and c not in breaks)
        if name:
            found.append((os.stat(path).st_mtime_ns, name.encode()))
    except Exception:  # unreadable or malformed: as if it were not there
        pass
if found:
    sys.stdout.buffer.write(max(found)[1])
' "${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/sessions" "$1" 2>/dev/null
}

# runner_line: status's "Runner:" line of the current repo (see the header). Like runner_alive, it looks in /proc
# and never takes the lock. A process that ends while it looks is passed over.
runner_line() {
  local fd pid comm stat best="" start=0 since sid="" name var
  local -a f env=()
  local -A held=()   # the pids that have the lock file open
  if [ -e "$RQ/run.lock" ]; then
    for fd in /proc/[0-9]*/fd/*; do
      if [ "$fd" -ef "$RQ/run.lock" ]; then pid="${fd#/proc/}"; held[${pid%%/*}]=1; fi
    done
  fi
  # The runner: a bash among them whose parent hasn't the file open (not a child that inherited it). Of several,
  # the one that started first.
  for pid in "${!held[@]}"; do
    { read -r comm < "/proc/$pid/comm" && stat="$(< "/proc/$pid/stat")"; } 2>/dev/null || continue
    [ "$comm" = bash ] || continue
    [ -n "$stat" ] || continue   # reaped between the open and the read: the file reads as empty, without an error
    read -r -a f <<< "${stat##*) }"   # after "pid (comm) ": f[1] is the parent, f[19] the start in clock ticks
    [ -z "${held[${f[1]}]:-}" ] || continue
    if [ -z "$best" ] || [ "${f[19]}" -lt "$start" ]; then best="$pid"; start="${f[19]}"; fi
  done
  [ -n "$best" ] || { echo "  Runner: none"; return; }
  # /proc counts in ticks of 1/100 s since the boot.
  since="$(date -d "@$(($(sed -n 's/^btime //p' /proc/stat) + start / 100))" '+%F %T')"
  since="  Runner: pid $best, since $since"
  mapfile -d '' -t env < <(cat "/proc/$best/environ" 2>/dev/null)
  # An empty read is no answer either: an ending process gives one.
  if ! wait $! || [ "${#env[@]}" -eq 0 ]; then echo "$since, session unknown"; return; fi
  for var in "${env[@]}"; do
    if [[ "$var" == CLAUDE_CODE_SESSION_ID=* ]]; then sid="${var#*=}"; break; fi
  done
  if [ -z "$(printable "$sid")" ]; then echo "$since, not started by a Claude session"; return; fi
  name="$(session_name "$sid")" || name=""
  sid="$(printable "$sid")"
  if [ -n "$name" ]; then printf '%s, session "%s" (%s)\n' "$since" "$name" "$sid"
  else printf '%s, session %s\n' "$since" "$sid"; fi
}

# queue_tree: the git tree id of this script's folder at HEAD, or nothing when git can't read it.
queue_tree() { git -C "$HERE" rev-parse --verify -q HEAD:./ 2>/dev/null; }

# run_repo: works through the queue of the current repo until it is empty. When scripts/queue/ has changed, it
# replaces itself with the new script before the next job (see the header). A job stopped by a Claude limit or login
# error ends it with 1, with the jobs still queued.
run_repo() {
  # A restarted runner still has the lock on fd 9. Opening the file again would let go of it, and a process that a
  # job left behind with fd 9 open would then keep this runner from getting it back.
  [ "$LOCK_PID" = "$$" ] || exec 9>"$RQ/run.lock"
  flock -n 9 || { echo "pr-queue: $REPO: a runner is already working on the queue"; return 0; }
  local job name awake="${PR_QUEUE_AWAKE:-1}" tree commit now job_rc
  rm -f "$RQ/stopped" 2>/dev/null   # a new runner: an earlier stop is over
  tree="$(queue_tree)"; commit="$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null)"
  # Jobs left in running/ belong to a runner that died (we hold the lock).
  for job in "$RUNNING"/*.job; do
    [ -f "$job" ] || continue
    echo "pr-queue: $REPO: $(field branch "$job") was left unfinished by an earlier runner; moved to failed/"
    EV_REPO="$REPO" EV_BRANCH="$(field branch "$job")" EV_JOB_ID="$(basename "${job%.job}")" \
      EV_SHA="$(git -C "$(field worktree "$job")" rev-parse HEAD 2>/dev/null)" emit job_failed step=start reason=abandoned
    echo abandoned=1 >> "$job"   # for wait: there is no result line for this job
    mv "${job%.job}".* "$RQ/failed/"
  done
  while job="$(find "$QUEUE" -name '*.job' | sort | head -1)"; [ -n "$job" ]; do
    now="$(queue_tree)"
    if [ -n "$tree" ] && [ -n "$now" ] && [ "$now" != "$tree" ]; then
      echo "pr-queue: $REPO: scripts/queue/ changed ($commit -> $(git -C "$HERE" rev-parse --short HEAD)); restarting with the new version"
      [ -z "$CHILD" ] || export PR_QUEUE_CHILD=1
      # The main checkout, not run's argument: that can be a worktree the last merge removed.
      PR_QUEUE_LOCK_PID=$$ exec bash "$HERE/pr-queue.sh" run "$MAIN_CHECKOUT"
    fi
    name="$(basename "${job%.job}")"
    mv "${job%.job}".* "$RUNNING/"
    if [ "$awake" = 1 ] && ! command -v powershell.exe >/dev/null; then
      echo "pr-queue: $REPO: powershell.exe not found; Windows is not kept awake while the queue runs"; awake=0
    fi
    if [ "$awake" = 1 ]; then awake_start; fi
    # The job doesn't get the helper's pipe (fd 7): only this shell's end closes it.
    ( process "$RUNNING/$name.job" ) 7>&-; job_rc=$?
    awake_stop
    if [ "$job_rc" -eq "$STOPPED" ]; then exec 9>&-; return 1; fi
    # A job that left its file behind (a crash) must not loop forever.
    if [ -f "$RUNNING/$name.job" ]; then
      echo "pr-queue: $REPO: $name did not finish; moved to failed/"
      EV_REPO="$REPO" EV_BRANCH="$(field branch "$RUNNING/$name.job")" EV_JOB_ID="$name" \
        EV_SHA="$(git -C "$(field worktree "$RUNNING/$name.job")" rev-parse HEAD 2>/dev/null)" emit job_failed step=unknown reason=abandoned
      echo abandoned=1 >> "$RUNNING/$name.job"
      mv "$RUNNING/$name".* "$RQ/failed/"
    fi
  done
  exec 9>&-
  echo "pr-queue: $REPO: the queue is empty"
}

# drop <checkout> <branch> <reason>: see the header. The branch is looked up in the job files and results.log only,
# never in git: it may be deleted already.
drop() {
  [ $# -eq 3 ] || usage
  local branch="$2" reason="$3" last line
  if [ ! -d "$1" ] || ! repo_dir "$1"; then die "$1 is not a git checkout"; fi
  [ -d "$REPO_DIR" ] || die "the repo of $1 has no queue yet; nothing to drop"
  reason="${reason//[$'\n\r']/ }"
  reason="${reason#"${reason%%[! ]*}"}"; reason="${reason%"${reason##*[! ]}"}"
  [ -n "$reason" ] || die "the reason must not be empty"
  set_repo "$REPO_DIR"
  # queue/ before running/ before the result: a job moves from queue/ to running/, and failjob writes its result
  # before the job leaves running/. queue/ again after running/: a Claude limit or login error moves a job back
  # (stop_queue). So a job that moves once meanwhile isn't missed.
  [ -z "$(jobs_for "$QUEUE" "$branch")" ] || die "$branch has a queued job; it can't be dropped"
  [ -z "$(jobs_for "$RUNNING" "$branch")" ] || die "$branch has a running job; it can't be dropped"
  [ -z "$(jobs_for "$QUEUE" "$branch")" ] || die "$branch has a queued job; it can't be dropped"
  # The word of the branch's last "<date> <time> <WORD> <branch>: " line. A branch name has no spaces.
  last="$(WANT="$branch:" awk '$4 == ENVIRON["WANT"] { word = $3 } END { print word }' "$RESULTS" 2>/dev/null)"
  [ -n "$last" ] || die "$branch has no result in the queue of $REPO; nothing to drop"
  [ "$last" = FAILED ] || die "the last result of $branch is $last, not FAILED; nothing to drop"
  line="$(date '+%F %T') DROPPED $branch: $reason"
  { printf '%s\n' "$line" >> "$RESULTS"; } 2>/dev/null || die "can't write $RESULTS"
  echo "$line"
}

# look <branch>: what there is to say about the branch's latest job. Sets JOB_FILE (empty without a job) and SEEN:
# none, queued, running, died, or "result <its line of results.log>".
look() {
  local d job line
  JOB_FILE=""
  # The folders in the order jobs move, so that one that moves on meanwhile isn't missed. One that goes back from
  # running/ to queue/ (stop_queue) can be: wait_for believes an end only when a second look finds the same. By file
  # name first: reading every finished job is slow. The latest has the highest name, which starts with the time it was queued.
  for d in queue running "done" failed; do
    for job in "$RQ/$d"/*-"${1//\//-}".job; do
      [[ "${job##*/}" < "${JOB_FILE##*/}" ]] && continue
      if [ -f "$job" ] && [ "$(field branch "$job" 2>/dev/null)" = "$1" ]; then JOB_FILE="$job"; fi
    done
  done
  case "$JOB_FILE" in
    "") SEEN=none ;;
    "$RQ"/queue/*) SEEN=queued ;;
    "$RQ"/running/*) if runner_alive; then SEEN=running; else SEEN=died; fi ;;
    *)
      # A repo runs one job at a time and writes its line before it moves the job, so the branch's last line is
      # this job's. An abandoned job has none, and the last line is an earlier job's.
      line=""
      if ! grep -qx 'abandoned=1' "$JOB_FILE" 2>/dev/null; then
        line="$(WANT="$1:" awk '$4 == ENVIRON["WANT"] { last = $0 } END { print last }' "$RQ/results.log" 2>/dev/null)"
      fi
      if [ -n "$line" ]; then SEEN="result $line"; else SEEN=died; fi ;;
  esac
}

# launch_runner: starts a runner for the current repo as a transient systemd user service (see the header), with its
# output in $RQ/runner.log. Returns 1 when that failed, with the reason in LAUNCH_ERROR.
LAUNCH_ERROR=""
launch_runner() {
  local name err rc opts=()
  # Run by bash, by name: runner_line counts only a process named bash.
  local cmd=(bash "$HERE/pr-queue.sh" run "$MAIN_CHECKOUT")
  LAUNCH_ERROR=""
  if ! command -v systemd-run >/dev/null; then LAUNCH_ERROR="systemd-run not found"; return 1; fi
  # As in capped.sh: newer versions expand ${...} and $$ in the command.
  [[ "$(systemd-run --help 2>/dev/null)" != *--expand-environment* ]] || opts+=(--expand-environment=no)
  for name in PATH CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID XDG_STATE_HOME STATS_EVENTS STATS_EVENTS_FILE SNIFF_CONFIG \
    PR_QUEUE_DIR PR_QUEUE_REVIEW PR_QUEUE_TEST_REVIEW PR_QUEUE_JUDGE PR_QUEUE_AWAKE PR_QUEUE_SPEED_MAX \
    PR_QUEUE_SPEED_WAIT PR_QUEUE_BENCH PR_QUEUE_POLL PR_QUEUE_MERGE PR_QUEUE_CHECKS_WAIT PR_QUEUE_CHECKS_TIMEOUT \
    REVIEW_DIR REVIEW_TIMEOUT REVIEW_MODEL REVIEW_EFFORT REVIEW_CONFIG \
    CAP_TASKS CAP_MEMORY CAP_TOTAL_TASKS CAP_TOTAL_MEMORY CAP_TOTAL_CPU CAP_OFF; do
    if [ -n "${!name:-}" ]; then opts+=("--setenv=$name=${!name}"); fi
  done
  # OOMPolicy: one process killed for lack of memory doesn't end the runner. KillMode: a stop sends TERM to every process
  # of the service, so the job's own trap stops its reviews; "mixed" would kill them once the main process has ended.
  err="$(systemd-run --user --quiet --collect --unit="pr-queue-$$-$RANDOM" --working-directory="$MAIN_CHECKOUT" \
    -p OOMPolicy=continue -p KillMode=control-group -p TimeoutStopSec=90 \
    -p StandardOutput=append:"$RQ/runner.log" -p StandardError=append:"$RQ/runner.log" \
    "${opts[@]}" -- "${cmd[@]}" 2>&1 >/dev/null)"; rc=$?
  [ "$rc" -ne 0 ] || return 0
  LAUNCH_ERROR="$(printable "${err##*$'\n'}")"
  [ -n "$LAUNCH_ERROR" ] || LAUNCH_ERROR="systemd-run exited $rc"
  return 1
}

# show_left_open <branch>: for the merged job $JOB_FILE, prints its saved list of findings left open, and a warning when
# the list isn't whole or can't be read.
show_left_open() {
  local list="${JOB_FILE%.job}.left-open" text="" line lost=""
  if grep -qx 'left_open_failed=1' "$JOB_FILE" 2>/dev/null; then lost=saved; fi
  if [ -e "$list" ]; then text="$(cat "$list" 2>/dev/null)" || lost="read"; fi
  if [ -n "$text" ]; then
    while IFS= read -r line; do printf '%s\n' "$(printable "$line")"; done <<<"$text"
  fi
  [ -z "$lost" ] ||
    echo "pr-queue: $1 merged, but its list of findings left open couldn't be $lost in full; look for \"Left open:\" lines in $REVIEWS/${1//\//-}-*.md"
}

# wait_for <checkout> <branch>: `wait`, see the header. (Not named wait: that is bash's own.)
wait_for() {
  [ $# -eq 2 ] || usage
  local branch="$2" poll="${PR_QUEUE_POLL:-5}" idle="${PR_QUEUE_WAIT_NO_RUNNER:-120}" max="${PR_QUEUE_WAIT_MAX:-6600}"
  [[ "$poll" =~ ^[0-9]*\.?[0-9]+$ && "$poll" =~ [1-9] ]] || die "PR_QUEUE_POLL must be a number of seconds above 0, not '$poll'"
  [[ "$idle" =~ ^[0-9]+$ ]] || die "PR_QUEUE_WAIT_NO_RUNNER must be a whole number of seconds, not '$idle'"
  [[ "$max" =~ ^[0-9]+$ ]] || die "PR_QUEUE_WAIT_MAX must be a whole number of seconds, not '$max'"
  # Once, at the start: the merge removes the worktree. Nothing is created (no use_repo).
  if [ ! -d "$1" ] || ! repo_dir "$1"; then die "$1 is not a git checkout"; fi
  RQ="$REPO_DIR"; REPO="${RQ##*/}"
  # Times in microseconds. start: of this wait; seen: the last look that saw a runner, or the attempt to start one.
  # halted: the last look saw a stopped queue. alone: the last look saw the job queued, no runner and no stop.
  # tried: this wait has tried to start a runner. failed: why that failed, until a look sees a runner or a stop.
  local again start seen now sure="" word marker halted="" alone="" was_alone tried="" failed=""
  again="$(awk -v p="$poll" 'BEGIN { print (p < 1 ? p : 1) }')"
  start="${EPOCHREALTIME//[.,]/}"; seen="$start"
  while :; do
    look "$branch"
    now="${EPOCHREALTIME//[.,]/}"
    case "$SEEN" in
      queued|running)
        sure=""; marker=""; was_alone="$alone"; alone=""
        # The marker after the runner: a runner that stops writes it before it lets go of the lock.
        if [ "$SEEN" = running ] || runner_alive; then
          seen="$now"
        else
          marker="$(stop_marker)"
          [ -n "$marker" ] || alone=1
        fi
        # systemd-run can fail (e.g. time out) although the service started, or another runner may have come.
        [ -n "$alone" ] || failed=""
        if [ -n "$marker" ]; then
          # Only at a second look in a row: a runner may just be starting.
          if [ -n "$halted" ]; then
            echo "pr-queue: $branch is queued, but the queue of $REPO is stopped: $marker; then run wait again"
            return 3
          fi
        elif [ -n "$failed" ]; then
          echo "pr-queue: $branch is queued and nobody runs the queue of $REPO, but wait couldn't start a runner: $failed; start pr-queue.sh run, then run wait again"
          return 3
        elif [ -z "$tried" ]; then
          # Only at a second look in a row, here too.
          if [ -n "$alone" ] && [ -n "$was_alone" ]; then
            tried=1
            if launch_runner; then
              echo "pr-queue: nobody runs the queue of $REPO, so wait started a runner; its output: $RQ/runner.log"
            else
              failed="$LAUNCH_ERROR"
            fi
            seen="${EPOCHREALTIME//[.,]/}"
          fi
        elif [ $((now - seen)) -ge $((10#$idle * 1000000)) ]; then
          echo "pr-queue: $branch is queued, but no runner has worked on the queue of $REPO for $(((now - seen) / 1000000)) s, though wait started one; read $RQ/runner.log, start pr-queue.sh run, then run wait again"
          return 3
        fi
        halted="$marker"
        if [ $((now - start)) -ge $((10#$max * 1000000)) ]; then
          echo "pr-queue: $branch is still $SEEN after $(((now - start) / 1000000)) s; run wait again"
          return 3
        fi
        sleep "$poll" ;;
      *)
        halted=""; alone=""
        # An end only if a second look finds the same: add removes the old queued job before it writes the new
        # one, and a runner that finishes lets go of the lock.
        [ "$JOB_FILE $SEEN" != "$sure" ] || break
        sure="$JOB_FILE $SEEN"
        sleep "$again" ;;
    esac
  done
  case "$SEEN" in
    none) echo "pr-queue: $branch has no job in the queue of $REPO; check the name, or queue it with pr-queue.sh add" ;;
    died) echo "pr-queue: the job of $branch died without a result; check $RQ/logs/$branch.log, queue the branch again with pr-queue.sh add, then run wait again" ;;
    *)
      printf '%s\n' "${SEEN#result }"
      read -r _ _ _ word _ <<<"$SEEN"
      case "$word" in MERGED) show_left_open "$branch"; return 0 ;; FAILED) return 2 ;; esac ;;
  esac
  return 3
}

status() {
  local d job any="" marker
  migrate
  for d in "$STATE"/repos/*/; do
    [ -d "$d" ] || continue
    set_repo "${d%/}"; any=1
    echo "$REPO ($(cat "$RQ/checkout" 2>/dev/null)):"
    runner_line
    marker="$(stop_marker)"; if [ -n "$marker" ]; then echo "  Stopped: $marker"; fi
    echo "  Running:"; for job in "$RUNNING"/*.job; do [ -f "$job" ] && echo "    $(field branch "$job")"; done
    echo "  Queued:"; find "$QUEUE" -name '*.job' | sort | while read -r job; do echo "    $(field branch "$job")"; done
    echo "  Last results:"; tail -n "${1:-10}" "$RESULTS" 2>/dev/null | sed 's/^/    /'
  done
  [ -n "$any" ] || echo "No jobs queued yet."
}

case "${1:-}" in
  add) shift; add "$@" ;;
  run) shift; run "$@" ;;
  status) shift; status "$@" ;;
  drop) shift; drop "$@" ;;
  wait) shift; wait_for "$@" ;;
  lock) shift; [ $# -ge 1 ] || usage; exec flock "$STATE/e2e.lock" "$@" ;;
  *) usage ;;
esac
