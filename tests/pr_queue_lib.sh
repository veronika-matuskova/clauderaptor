# shellcheck shell=bash
# Shared setup of the tests/test_pr_queue_<part>.sh files (tests for pr-queue.sh): sourced by them, never run by
# itself and not a test file (it has no asserts and no `finish`). A part sources tests/lib.sh itself, first.
export TQ="$TMP/t" PR_QUEUE_DIR="$TMP/state" PR_QUEUE_CHECKS_WAIT=0 PR_QUEUE_POLL=0.2
# review.sh reads the user's rules: give it a stand-in for ~/.claude, which the tests never touch.
export CLAUDE_CONFIG_DIR="$TMP/claude-config"; mkdir -p "$CLAUDE_CONFIG_DIR"
echo "Stand-in user rule." > "$CLAUDE_CONFIG_DIR/CLAUDE.md"
unset REVIEW_DIR REVIEW_TIMEOUT PR_QUEUE_REVIEW REVIEW_MODEL REVIEW_EFFORT REVIEW_CONFIG   # reviews go to $PR_QUEUE_DIR/reviews, not a real folder
unset SNIFF_CONFIG SNIFF_IN_SESSION REVIEW_SNIFF REVIEW_BY REVIEW_BRIEF   # REVIEW_BY, REVIEW_BRIEF: a test review of this repo sets them
export PR_QUEUE_BRANCH_CHECK=0   # the tests' branches have no task id; tests/test_pr_queue_task_id.sh unsets it
mkdir -p "$TQ/bin" "$TQ/passed"
Q() { PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" "$@" </dev/null 2>&1; }

# gh: one PR, number 7. Its state, branch, title and body live in files under $TQ; its head is the branch on origin.
# $TQ/checks_seq: check results to report, one per call (the last repeats): pass, fail, pending, cancel, none.
# $TQ/head_lag: report a stale head this many times. $TQ/on_checks: a script run once, at the first checks call.
# With $TQ/create_fail, `pr create` fails; with $TQ/edit_fail, `pr edit` fails and leaves the body; with
# $TQ/body_fail, `pr view --json body` fails; with $TQ/list_fail, `pr list` fails (with $TQ/merged_fail, only for merged PRs);
# `pr list --state merged` prints $TQ/merged_at, one mergedAt per line; with $TQ/title_fail, `pr view --json title` fails. `pr merge` writes
# its --subject to $TQ/merge_subject (no file without one).
cat > "$TQ/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$TQ/gh.log"
echo "$PWD: $*" >> "$TQ/gh.cwd"
origin="$(dirname "$TQ")/origin.git"
case "$1 $2" in
  "pr view")
    [ -f "$TQ/pr_state" ] || exit 1
    case "$5" in
      # Only the query that selects open PRs gets nothing for a CLOSED or MERGED one, as with the real gh.
      number,state) if [ "$7" != 'select(.state=="OPEN") | .number' ] || [ "$(cat "$TQ/pr_state")" = OPEN ]; then echo 7; fi ;;
      number) echo 7 ;;
      body) [ -f "$TQ/body_fail" ] && { echo "gh: body lookup failed" >&2; exit 1; }; cat "$TQ/pr_body" ;;
      title) [ -f "$TQ/title_fail" ] && { echo "gh: title lookup failed" >&2; exit 1; }; cat "$TQ/pr_title" ;;
      state) cat "$TQ/pr_state" ;;
      mergeCommit) echo 1234567890abcdef ;;
      headRefOid)
        n="$(cat "$TQ/head_lag" 2>/dev/null || echo 0)"
        if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$TQ/head_lag"; echo stale; exit 0; fi
        git --git-dir="$origin" rev-parse "refs/heads/$(cat "$TQ/pr_branch")" ;;
    esac ;;
  "pr list")
    [ -f "$TQ/list_fail" ] && { echo "gh: list failed" >&2; exit 1; }
    case "$*" in
      *"--state open"*) if [ "$(cat "$TQ/pr_state" 2>/dev/null)" = OPEN ]; then echo 7; fi ;;
      *"--state merged"*) [ -f "$TQ/merged_fail" ] && { echo "gh: list failed" >&2; exit 1; }; if [ -f "$TQ/merged_at" ]; then cat "$TQ/merged_at"; fi ;;
    esac ;;
  "pr create")
    [ -f "$TQ/create_fail" ] && exit 1
    shift 2; title=""; body=""; head=""
    while [ $# -gt 0 ]; do
      case "$1" in --title) title="$2" ;; --body-file) body="$2" ;; --head) head="$2" ;; esac; shift
    done
    [ -f "$body" ] || { echo "open $body: no such file or directory" >&2; exit 1; }
    echo "gh-create $title" >> "$TQ/created.log"
    printf '%s\n' "$title" > "$TQ/pr_title"
    cp "$body" "$TQ/pr_body"; echo OPEN > "$TQ/pr_state"; echo "$head" > "$TQ/pr_branch" ;;
  "pr edit") [ -f "$TQ/edit_fail" ] && exit 1; cp "$5" "$TQ/pr_body" ;;
  "pr checks")
    [ -f "$TQ/on_checks" ] && { bash "$TQ/on_checks"; rm -f "$TQ/on_checks"; }
    s=pass
    if [ -s "$TQ/checks_seq" ]; then
      s="$(head -1 "$TQ/checks_seq")"; [ "$(wc -l < "$TQ/checks_seq")" -gt 1 ] && sed -i 1d "$TQ/checks_seq"
    fi
    case "$s" in
      none) echo "no checks reported on the branch" >&2; exit 1 ;;
      pending) printf 'pass\tLint\npending\tChecks\n'; exit 8 ;;
      pass) printf 'pass\tLint\npass\tChecks\n' ;;
      *) printf 'pass\tLint\n%s\tChecks\n' "$s"; exit 1 ;;
    esac ;;
  "pr merge")
    [ -f "$TQ/merge_fail" ] && exit 1
    want="$(sed -n 's/.*--match-head-commit \([^ ]*\).*/\1/p' <<<"$*")"
    [ "$want" = "$(git --git-dir="$origin" rev-parse "refs/heads/$(cat "$TQ/pr_branch")")" ] || exit 1
    prev=""; for a in "$@"; do [ "$prev" = --subject ] && printf '%s\n' "$a" > "$TQ/merge_subject"; prev="$a"; done
    echo MERGED > "$TQ/pr_state" ;;
esac
EOF
# node: only `node scripts/e2e-gate.mjs pr-line`: prints the pass line when HEAD has a recorded pass, else fails.
cat > "$TQ/bin/node" <<'EOF'
#!/usr/bin/env bash
sha="$(git rev-parse HEAD)"
[ -f "$TQ/passed/$sha" ] || exit 1
printf 'Full end-to-end suite passed locally on `%s` (1 passed).\n' "$sha"
EOF
# npm run test:e2e:full: records whether it ran under the e2e lock (and if it got PR_QUEUE_CHILD), then passes
# unless $TQ/e2e_fail exists (it exits with the code in it, else 1). $TQ/on_e2e: a script run once, first. $TQ/e2e_nopass: it passes, but records no
# pass (so e2e-gate.mjs pr-line fails).
cat > "$TQ/bin/npm" <<'EOF'
#!/usr/bin/env bash
[ -f "$TQ/on_e2e" ] && { bash "$TQ/on_e2e"; rm -f "$TQ/on_e2e"; }
if flock -n "$PR_QUEUE_DIR/e2e.lock" true; then echo "$* unlocked" >> "$TQ/npm.log"; else echo "$* locked" >> "$TQ/npm.log"; fi
if [ -n "${PR_QUEUE_CHILD+set}" ]; then echo "inherited PR_QUEUE_CHILD" >> "$TQ/npm.log"; fi
[ -f "$TQ/e2e_fail" ] && exit "$(grep -m1 . "$TQ/e2e_fail" || echo 1)"   # its exit code, if it has one
[ -f "$TQ/e2e_nopass" ] && exit 0
touch "$TQ/passed/$(git rev-parse HEAD)"
EOF
# bench (PR_QUEUE_BENCH, the speed check): prints the next line of $TQ/bench_seq (the last repeats; without it, 1.0),
# logs in $TQ/bench.log whether it ran under the e2e lock, and fails (after printing) if $TQ/bench_fail exists.
cat > "$TQ/bin/bench" <<'EOF'
#!/usr/bin/env bash
if flock -n "$PR_QUEUE_DIR/e2e.lock" true; then echo unlocked >> "$TQ/bench.log"; else echo locked >> "$TQ/bench.log"; fi
v=1.0
if [ -s "$TQ/bench_seq" ]; then
  v="$(head -1 "$TQ/bench_seq")"; [ "$(wc -l < "$TQ/bench_seq")" -gt 1 ] && sed -i 1d "$TQ/bench_seq"
fi
echo "$v"
[ ! -f "$TQ/bench_fail" ]
EOF
# The tests never run the real benchmark (but one) and never wait for a slow machine.
export PR_QUEUE_BENCH=bench PR_QUEUE_SPEED_WAIT=0
unset PR_QUEUE_SPEED_MAX
# claude -p (run by review.sh): logs "code <prompt>" for a code review, "tests <first line>" for a test review,
# "judge <its reviews line>" for a judge, and reports the verdict in $TQ/verdict, $TQ/tests_verdict (default
# ready) or $TQ/judge_verdict (default needs changes). $TQ/claude_fail makes them all fail.
# With $TQ/sync, each session waits up to 30 s for the other one to start, and logs in sync.log if it did.
# With $TQ/hang, each session logs its pid in $TQ/hung and hangs for 30 s; on TERM it takes 0.5 s to end.
# $TQ/code_hang, $TQ/tests_hang and $TQ/judge_hang do the same for that kind only. $TQ/code_error, $TQ/tests_error and
# $TQ/judge_error: that kind prints the file and exits 1, as claude does on an API error (once the other kind hangs, if
# it is to), after $TQ/on_error, a script run once, first. A session whose prompt gives it the change's brief logs its
# kind and the brief's text in $TQ/brief.log. $TQ/code_sniff, $TQ/tests_sniff and $TQ/judge_sniff: lines (e.g.
# findings, or a Sniff: line) added to that kind's result, before its verdict. A judge given a sniff file also logs
# "judge-sniff <that line>". A sniff session (review.sh --sniff) only logs "sniff <its first line>".
cat > "$TQ/bin/claude" <<'EOF'
#!/usr/bin/env bash
if [[ "$2" == "Sniff the claims in one text"* ]]; then
  echo "sniff ${2%%$'\n'*}" >> "$TQ/claude.log"; echo '{"result": "Claims: 0\nRequests: 0\n"}'; exit 0
fi
prev=""; for a in "$@"; do [ "$prev" = --append-system-prompt-file ] && cp "$a" "$TQ/sysprompt"; prev="$a"; done
b="$(grep -oE "change's brief[^/]*(/[^ ]+\.brief)" <<<"$2" | grep -oE '/[^ ]+\.brief' | head -1)"
if [[ "$2" == *"code-review skill"* ]]; then
  kind=code other=tests; echo "code $2" >> "$TQ/claude.log"; v="$(cat "$TQ/verdict" 2>/dev/null || echo ready)"
elif [[ "$2" == "Judge the reviews of one change"* ]]; then
  kind=judge other=""; echo "judge $(grep -m1 '^- Reviews to judge' <<<"$2")" >> "$TQ/claude.log"
  v="$(cat "$TQ/judge_verdict" 2>/dev/null || echo "needs changes")"
  if grep -q '^- Sniff results on this commit' <<<"$2"; then echo "judge-sniff $(grep -m1 '^- Sniff results on this commit' <<<"$2")" >> "$TQ/claude.log"; fi
else
  kind=tests other=code; echo "tests ${2%%$'\n'*}" >> "$TQ/claude.log"; v="$(cat "$TQ/tests_verdict" 2>/dev/null || echo ready)"
fi
if [ -n "$b" ]; then echo "$kind $(cat "$b")" >> "$TQ/brief.log"; fi
[ -f "$TQ/claude_fail" ] && exit 1
if [ -f "$TQ/${kind}_error" ]; then
  if [ -n "$other" ] && [ -f "$TQ/${other}_hang" ]; then for _ in $(seq 300); do [ -s "$TQ/hung" ] && break; sleep 0.1; done; fi
  if [ -f "$TQ/on_error" ]; then bash "$TQ/on_error"; rm -f "$TQ/on_error"; fi
  cat "$TQ/${kind}_error"; exit 1
fi
if [ -f "$TQ/${kind}_hang" ]; then trap 'sleep 0.5; exit 1' TERM; echo "$$" >> "$TQ/hung"; sleep 30; fi
if [ -f "$TQ/hang" ]; then trap 'sleep 0.5; exit 1' TERM; echo "$$" >> "$TQ/hung"; sleep 30; fi
if [ -f "$TQ/sync" ] && [ -n "$other" ]; then
  touch "$TQ/started-$kind"
  for _ in $(seq 300); do
    if [ -f "$TQ/started-$other" ]; then echo "$kind saw $other" >> "$TQ/sync.log"; break; fi
    sleep 0.1
  done
fi
extra="$(cat "$TQ/${kind}_sniff" 2>/dev/null)"
python3 -I -c 'import json, sys; print(json.dumps({"result": "important: a.txt:1: broken\n" + (sys.argv[2] + "\n" if sys.argv[2] else "") + "Verdict: " + sys.argv[1], "total_cost_usd": 0.3, "duration_ms": 1000}))' "$v" "$extra"
EOF
# powershell.exe (the keep-awake helper): it's here from the start, so that no test runs the real one (on WSL
# it's on PATH). It logs its pid in $TQ/awake.pids and its arguments in $TQ/awake.args (one line per start),
# ignores INT, TERM and HUP, and ends only on stdin's EOF, then logs its pid in $TQ/awake.ended. It logs
# "start <pid>" and "end <pid>" in $TQ/awake.seq, and the files its open fds point to in $TQ/awake.fds. With
# $TQ/awake_fail it prints "interop off" to stderr and exits 1 at once; with $TQ/awake_slow it takes 0.5 s to end
# after the EOF, as the real one can.
cat > "$TQ/bin/powershell.exe" <<'EOF'
#!/usr/bin/env bash
echo "$$" >> "$TQ/awake.pids"; printf '%s\n' "$*" >> "$TQ/awake.args"; echo "start $$" >> "$TQ/awake.seq"
for f in /proc/$$/fd/*; do readlink "$f"; done >> "$TQ/awake.fds" 2>/dev/null
if [ -f "$TQ/awake_fail" ]; then echo "interop off" >&2; exit 1; fi
trap '' INT TERM HUP
while read -r _; do :; done
if [ -f "$TQ/awake_slow" ]; then sleep 0.5; fi
echo "end $$" >> "$TQ/awake.seq"; echo "$$" >> "$TQ/awake.ended"
EOF
# systemd-run (wait starts a runner with it): it's here from the start, like powershell.exe, so that no test starts a
# real service. Each call but --help adds the line "call" to $TQ/sdrun_calls and its arguments, one per line, to
# $TQ/sdrun_args; it then does nothing more, unless one of these files is there:
#   - $TQ/sdrun_old: --help doesn't list --expand-environment;
#   - $TQ/sdrun_on: a script run once, first;
#   - $TQ/sdrun_hold: it waits until $TQ/sdrun_go is there (at most 30 s);
#   - $TQ/sdrun_fail: it prints the file to stderr and exits 1;
#   - $TQ/sdrun_run: it runs the command in the background, as the service would: in the working directory, with the
#     output appended to the file of StandardOutput=, and with only the variables passed by --setenv and what the other
#     stubs and git need. It writes the pid to $TQ/sdrun_pid.
cat > "$TQ/bin/systemd-run" <<'EOF'
#!/usr/bin/env bash
if [ "$*" = --help ]; then
  echo "     --collect                    Unload unit after it ran"
  [ -f "$TQ/sdrun_old" ] || echo "     --expand-environment=BOOL    Control expansion of environment variables"
  exit 0
fi
printf '%s\n' "$@" >> "$TQ/sdrun_args"; echo call >> "$TQ/sdrun_calls"
if [ -f "$TQ/sdrun_on" ]; then mv "$TQ/sdrun_on" "$TQ/sdrun_on.ran"; bash "$TQ/sdrun_on.ran"; fi
if [ -f "$TQ/sdrun_hold" ]; then for _ in $(seq 600); do [ -e "$TQ/sdrun_go" ] && break; sleep 0.05; done; fi
if [ -f "$TQ/sdrun_fail" ]; then cat "$TQ/sdrun_fail" >&2; exit 1; fi
[ -f "$TQ/sdrun_run" ] || exit 0
vars=(HOME="$HOME" TQ="$TQ" CAP_OFF=1); dir=""; log=""
for v in "${!GIT_@}"; do vars+=("$v=${!v}"); done
while [ $# -gt 0 ]; do
  case "$1" in
    --setenv=*) vars+=("${1#--setenv=}") ;;
    --working-directory=*) dir="${1#*=}" ;;
    StandardOutput=append:*) log="${1#*:}" ;;
    --) shift; break ;;
  esac
  shift
done
cd "$dir" || exit 1
setsid env -i "${vars[@]}" "$@" </dev/null >> "$log" 2>&1 &
echo $! > "$TQ/sdrun_pid"
EOF
chmod +x "$TQ/bin/"*

# Origin, the main checkout R (with the repo's scripts), and a second clone O that moves main.
git init -q --bare -b main "$TMP/origin.git"
# With $TQ/push_reject, origin rejects every push.
# shellcheck disable=SC2016  # $TQ expands when the hook runs
printf '#!/usr/bin/env bash\n[ ! -f "$TQ/push_reject" ]\n' > "$TMP/origin.git/hooks/pre-receive"; chmod +x "$TMP/origin.git/hooks/pre-receive"
R="$TMP/repo"; git clone -q "$TMP/origin.git" "$R" 2>/dev/null
RQ="$PR_QUEUE_DIR/repos/repo"   # the queue of R's repo
mkdir -p "$R/scripts"; touch "$R/scripts/e2e-gate.mjs"
# a.txt (one line): the stub claude's every result cites a.txt:1, a reference that must hold (sniff.sh --findings).
echo a > "$R/a.txt"
cat > "$R/scripts/create-pr.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$TQ/created.log"; printf '%s\n' "$1: $2" > "$TQ/pr_title"
git push -q -u origin HEAD 2>/dev/null
echo OPEN > "$TQ/pr_state"; git branch --show-current > "$TQ/pr_branch"
printf 'template\n\n## Local end-to-end run\n\n%s\n' "$(node scripts/e2e-gate.mjs pr-line)" > "$TQ/pr_body"
EOF
chmod +x "$R/scripts/create-pr.sh"
git -C "$R" add -A && git -C "$R" commit -q -m init && git -C "$R" push -q origin main 2>/dev/null
O="$TMP/other"; git clone -q "$TMP/origin.git" "$O" 2>/dev/null
advance() { echo "$2" > "$O/$1"; git -C "$O" add -A; git -C "$O" commit -q -m "main: $1"; git -C "$O" push -q origin main 2>/dev/null; }
# mkwt <name> [file] [content] [branch]: a worktree on branch fix/<name> from the current origin/main, with one commit.
mkwt() {
  git -C "$R" fetch -q origin
  git -C "$R" worktree add -q "$TMP/wt-$1" -b "${4:-fix/$1}" origin/main 2>/dev/null
  echo "${3:-$1}" > "$TMP/wt-$1/${2:-$1.txt}"
  git -C "$TMP/wt-$1" add -A && git -C "$TMP/wt-$1" commit -q -m "$1"
}
reset_pr() {
  rm -f "$TQ/pr_state" "$TQ/pr_body" "$TQ/pr_branch" "$TQ/checks_seq" "$TQ/e2e_fail" "$TQ/merge_fail" "$TQ/head_lag" "$TQ/on_checks" \
    "$TQ/verdict" "$TQ/tests_verdict" "$TQ/judge_verdict" "$TQ/judge_hang" "$TQ/claude_fail" "$TQ/sync" "$TQ"/started-* "$TQ/sync.log" \
    "$TQ/e2e_nopass" "$TQ/push_reject" "$TQ/awake.pids" "$TQ/awake.args" "$TQ/awake.ended" "$TQ/awake_fail" \
    "$TQ/awake.seq" "$TQ/awake.fds" "$TQ/awake_slow" "$TQ/bench_seq" "$TQ/bench_fail" "$PR_QUEUE_DIR/speed-baseline" \
    "$TQ/code_sniff" "$TQ/tests_sniff" "$TQ/judge_sniff" "$TQ/create_fail" "$TQ/edit_fail" "$TQ/body_fail" "$TQ/list_fail" "$TQ/merged_fail" "$TQ/merged_at" \
    "$TQ/pr_title" "$TQ/title_fail" "$TQ/merge_subject" \
    "$TQ/code_hang" "$TQ/tests_hang" "$TQ/code_error" "$TQ/tests_error" "$TQ/judge_error" "$TQ/on_error" "$TQ"/sdrun_*
  : > "$TQ/gh.log"; : > "$TQ/created.log"; : > "$TQ/npm.log"; : > "$TQ/claude.log"; : > "$TQ/bench.log"
}
# code_reviews / test_reviews: the review sessions claude.log shows since the last reset
code_reviews() { grep '^code ' "$TQ/claude.log"; }
test_reviews() { grep '^tests ' "$TQ/claude.log"; }
# sd_calls: how many calls of the systemd-run stub there were (--help apart) since the last reset_pr.
sd_calls() { if [ -f "$TQ/sdrun_calls" ]; then wc -l < "$TQ/sdrun_calls"; else echo 0; fi; }
# m_started <repo>: what wait prints when it has started a runner.
m_started() { echo "pr-queue: nobody runs the queue of $1, so wait started a runner; its output: $PR_QUEUE_DIR/repos/$1/runner.log"; }
# called through assert
# shellcheck disable=SC2329
in_done() { test -n "$(find "$RQ/done" -name "*$1.job")"; }
# shellcheck disable=SC2329
in_failed() { test -n "$(find "$RQ/failed" -name "*$1.job")"; }
# hold <lock file>: holds the lock in the background until release (at most 60 s), and returns once it is held
# (at most 30 s), so that what runs next finds it held however slow the machine is.
hold() {
  rm -f "$TQ/held" "$TQ/release"
  # shellcheck disable=SC2016  # expands in the holder
  flock "$1" bash -c 'touch "$1"; for _ in $(seq 1200); do [ -e "$2" ] && break; sleep 0.05; done' _ "$TQ/held" "$TQ/release" &
  HOLDER=$!
  for _ in $(seq 600); do [ -e "$TQ/held" ] && break; sleep 0.05; done
}
# release: ends the hold, and waits until the lock is free.
release() { touch "$TQ/release"; wait "$HOLDER"; }
# Stats events (events.sh) go to the default file, $PR_QUEUE_DIR/events.jsonl.
unset STATS_EVENTS STATS_EVENTS_FILE
EVENTS="$PR_QUEUE_DIR/events.jsonl"
# ev <branch> <python expression>: the expression over `evs`, the events of the branch's latest job (every line
# of the file must be JSON). E.g. ev fix/a 'names()' or ev fix/a 'one("merged")["pr"]'.
ev() {
  python3 -I -c '
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1])]
mine = [r for r in recs if r["branch"] == sys.argv[2]]
last = mine[-1]["job_id"] if mine else None
evs = [r for r in mine if r["job_id"] == last]
names = lambda: " ".join(r["event"] for r in evs)
def one(name):
    found = [r for r in evs if r["event"] == name]
    assert len(found) == 1, (name, len(found))
    return found[0]
failed = lambda: "%s/%s" % (one("job_failed")["step"], one("job_failed")["reason"])
print(eval(sys.argv[3]))' "$EVENTS" "$1" "$2" 2>&1
}
# gone <pid>: the process has ended.
# shellcheck disable=SC2329  # called through assert
gone() { ! kill -0 "$1" 2>/dev/null; }
# sniffs_of <name> [sha]: the sniff files of fix/<name> (at that 12-character sha); revfile <name> <suffix>: its
# review file at $h; s12 <name>: its worktree's HEAD, 12 characters (read before a merge removes the worktree).
sniffs_of() { find "$PR_QUEUE_DIR/reviews" -name "fix-$1-${2:-*}-sniff.md"; }
# shellcheck disable=SC2154  # h is set by the part that calls it
revfile() { echo "$PR_QUEUE_DIR/reviews/fix-$1-$h-$2"; }
s12() { git -C "$TMP/wt-$1" rev-parse --short=12 HEAD; }
# failtmp/mktemp: no temp folder, for the judge's tests: it fails for a folder that pr-queue.sh itself asks for (the
# reference check's), not review.sh's.
mkdir -p "$TQ/failtmp"; REAL_MKTEMP="$(command -v mktemp)"
cat > "$TQ/failtmp/mktemp" <<EOS
#!/usr/bin/env bash
if [ "\$1" = -d ] && tr '\\0' ' ' < /proc/\$PPID/cmdline | grep -q 'pr-queue\.sh'; then exit 1; fi
exec "$REAL_MKTEMP" "\$@"
EOS
chmod +x "$TQ/failtmp/mktemp"
