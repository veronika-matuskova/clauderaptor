# shellcheck shell=bash
# Tests for pr-queue.sh: a local bare origin, worktrees, and stub gh/node/npm (no network).
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

export TQ="$TMP/t" PR_QUEUE_DIR="$TMP/state" PR_QUEUE_CHECKS_WAIT=0 PR_QUEUE_POLL=0.2
# review.sh reads the user's rules: give it a stand-in for ~/.claude, which the tests never touch.
export CLAUDE_CONFIG_DIR="$TMP/claude-config"; mkdir -p "$CLAUDE_CONFIG_DIR"
echo "Stand-in user rule." > "$CLAUDE_CONFIG_DIR/CLAUDE.md"
unset REVIEW_DIR REVIEW_TIMEOUT PR_QUEUE_REVIEW REVIEW_MODEL REVIEW_EFFORT REVIEW_CONFIG   # reviews go to $PR_QUEUE_DIR/reviews, not a real folder
unset SNIFF_CONFIG SNIFF_IN_SESSION REVIEW_SNIFF REVIEW_BY REVIEW_BRIEF   # REVIEW_BY, REVIEW_BRIEF: a test review of this repo sets them
mkdir -p "$TQ/bin" "$TQ/passed"
Q() { PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" "$@" </dev/null 2>&1; }

# gh: one PR, number 7. Its state, branch and body live in files under $TQ; its head is the branch on origin.
# $TQ/checks_seq: check results to report, one per call (the last repeats): pass, fail, pending, cancel, none.
# $TQ/head_lag: report a stale head this many times. $TQ/on_checks: a script run once, at the first checks call.
cat > "$TQ/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$TQ/gh.log"
origin="$(dirname "$TQ")/origin.git"
case "$1 $2" in
  "pr view")
    [ -f "$TQ/pr_state" ] || exit 1
    case "$5" in
      number,state) [ "$(cat "$TQ/pr_state")" = OPEN ] && echo 7 ;;
      number) echo 7 ;;
      body) cat "$TQ/pr_body" ;;
      state) cat "$TQ/pr_state" ;;
      mergeCommit) echo 1234567890abcdef ;;
      headRefOid)
        n="$(cat "$TQ/head_lag" 2>/dev/null || echo 0)"
        if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$TQ/head_lag"; echo stale; exit 0; fi
        git --git-dir="$origin" rev-parse "refs/heads/$(cat "$TQ/pr_branch")" ;;
    esac ;;
  "pr create")
    shift 2; title=""; body=""; head=""
    while [ $# -gt 0 ]; do
      case "$1" in --title) title="$2" ;; --body-file) body="$2" ;; --head) head="$2" ;; esac; shift
    done
    [ -f "$body" ] || { echo "open $body: no such file or directory" >&2; exit 1; }
    echo "gh-create $title" >> "$TQ/created.log"
    cp "$body" "$TQ/pr_body"; echo OPEN > "$TQ/pr_state"; echo "$head" > "$TQ/pr_branch" ;;
  "pr edit") cp "$5" "$TQ/pr_body" ;;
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
# $TQ/judge_hang does the same for a judge only. A session whose prompt gives it the change's brief logs its
# kind and the brief's text in $TQ/brief.log. $TQ/code_sniff, $TQ/tests_sniff and $TQ/judge_sniff: lines (e.g.
# Sniff: requests) added to that kind's result, before its verdict. A judge given a sniff file also logs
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
if [ "$kind" = judge ] && [ -f "$TQ/judge_hang" ]; then trap 'sleep 0.5; exit 1' TERM; echo "$$" >> "$TQ/hung"; sleep 30; fi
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
echo "$*" >> "$TQ/created.log"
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
    "$TQ/code_sniff" "$TQ/tests_sniff" "$TQ/judge_sniff"
  : > "$TQ/gh.log"; : > "$TQ/created.log"; : > "$TQ/npm.log"; : > "$TQ/claude.log"; : > "$TQ/bench.log"
}
# code_reviews / test_reviews: the review sessions claude.log shows since the last reset
code_reviews() { grep '^code ' "$TQ/claude.log"; }
test_reviews() { grep '^tests ' "$TQ/claude.log"; }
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

# --- add ---
out="$(Q add "$TMP/nope" fix x)";            assert_contains "add: missing dir refused"   "$out" "no such directory"
mkdir "$TMP/plain"
out="$(Q add "$TMP/plain" fix x)";           assert_contains "add: non-git dir refused"   "$out" "is not a git checkout"
git -C "$R" pull -q --ff-only 2>/dev/null
out="$(Q add "$R" fix x)";                   assert_contains "add: main refused"          "$out" "is on main"
mkwt dirty; echo x >> "$TMP/wt-dirty/dirty.txt"
out="$(Q add "$TMP/wt-dirty" fix x)";        assert_contains "add: dirty tree refused"    "$out" "uncommitted changes"
git -C "$R" worktree add -q "$TMP/wt-empty" -b fix/empty origin/main 2>/dev/null
out="$(Q add "$TMP/wt-empty" fix x)";        assert_contains "add: no commits refused"    "$out" "no commits ahead"

# --- happy path: behind main, needs e2e, gets a body ---
reset_pr; mkwt happy; advance unrelated.txt main
out="$(Q add "$TMP/wt-happy" fix x "$TMP/nobody.md")"; assert_contains "add: missing body refused" "$out" "no such body file"
echo "My summary" > "$TQ/body.md"
out="$(Q add "$TMP/wt-happy" fix "Happy thing" "$TQ/body.md")"; assert_contains "add: queued" "$out" "queued fix/happy"
out="$(Q status)";                           assert_contains "status lists the job"       "$out" "fix/happy"
# Run through the old path, scripts/pr-queue.sh (a link: agents' prompts still use it). It must find review.sh
# in queue/, next to the script the link points to.
out="$(PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/pr-queue.sh" run </dev/null 2>&1)"
assert_contains "happy: merged main in"      "$out" "merged origin/main"
assert_contains "happy: reviewed at medium"  "$out" "(/code-review medium)"
assert_contains "happy: fresh claude -p review" "$(cat "$TQ/claude.log")" 'args "medium fix/happy"'
assert "happy: review saved, without the tests" test -n "$(find "$PR_QUEUE_DIR/reviews" -name 'fix-happy-*-medium-notests.md')"
assert_contains "happy: tests reviewed too"  "$out" "reviewing the tests of"
assert_contains "happy: a test review session" "$(test_reviews)" "Review the tests of one change"
assert "happy: test review saved"            test -n "$(find "$PR_QUEUE_DIR/reviews" -name 'fix-happy-*-tests.md')"
assert_contains "happy: the user's rules from the stand-in, not ~/.claude" "$(cat "$TQ/sysprompt")" "Stand-in user rule."
assert_contains "happy: the code review leaves tests to it" "$(code_reviews)" "a separate test review covers them"
assert_contains "happy: ran e2e"             "$out" "running the full e2e suite"
assert_contains "happy: merged"              "$out" "MERGED fix/happy: #7 as 1234567"
assert_contains "happy: e2e under the lock"  "$(cat "$TQ/npm.log")" "run test:e2e:full locked"
assert_contains "happy: create-pr args"      "$(cat "$TQ/created.log")" "fix Happy thing"
assert_contains "happy: body from the file"  "$(cat "$TQ/pr_body")" "My summary"
assert_contains "happy: pass line kept"      "$(cat "$TQ/pr_body")" "Full end-to-end suite passed locally on"
assert_not_contains "happy: template replaced" "$(cat "$TQ/pr_body")" "template"
assert_contains "happy: merged the tested commit" "$(cat "$TQ/gh.log")" "--match-head-commit"
assert "happy: worktree removed"             test ! -d "$TMP/wt-happy"
assert "happy: local branch deleted"         test -z "$(git -C "$R" branch --list fix/happy)"
assert "happy: remote branch deleted"        test -z "$(git --git-dir="$TMP/origin.git" branch --list fix/happy)"
assert "happy: main checkout pulled"         test -f "$R/unrelated.txt"
assert "happy: job moved to done"            in_done happy
assert "happy: nothing left running"         test -z "$(find "$RQ/running" -type f)"
assert_contains "empty queue says so"        "$out" "the queue is empty"
assert_contains "events: a merged job's sequence" "$(ev fix/happy 'names()')" \
  "job_queued job_started main_merged review_started review_started review_finished review_finished e2e_waiting e2e_started e2e_finished pr_opened checks_finished merged"
job_id="$(basename "$(find "$RQ/done" -name '*happy.job')" .job)"
assert_contains "events: common fields"      "$(ev fix/happy '{(r["v"], r["repo"], r["job_id"], type(r["pid"]).__name__) for r in evs}')" "{(1, 'repo', '$job_id', 'int')}"
assert_contains "events: job_queued's fields" "$(ev fix/happy 'one("job_queued")["type"], one("job_queued")["review"], one("job_queued")["tests"]')" "('fix', None, None)"
assert_contains "events: main merged in"     "$(ev fix/happy 'one("main_merged")["result"]')" "merged"
assert "events: from the merge of main on, the merged commit's sha" \
  test "$(ev fix/happy 'len({r["sha"] for r in evs[2:]}) == 1 and evs[0]["sha"] == evs[1]["sha"] != evs[2]["sha"] and len(evs[2]["sha"]) == 40')" = True
assert_contains "events: the reviews started" "$(ev fix/happy '[(r["kind"], r["level"]) for r in evs if r["event"] == "review_started"]')" "[('code', 'medium'), ('tests', None)]"
code_file="$(basename "$(find "$PR_QUEUE_DIR/reviews" -name 'fix-happy-*-medium-notests.md')")"
tests_file="$(basename "$(find "$PR_QUEUE_DIR/reviews" -name 'fix-happy-*-tests.md')")"
assert_contains "events: the reviews finished, with their files" \
  "$(ev fix/happy '[(r["kind"], r["level"], r["exit"], r["verdict"], r["review_file"], r["cached"]) for r in evs if r["event"] == "review_finished"]')" \
  "[('code', 'medium', 0, 'ready', '$code_file', False), ('tests', None, 0, 'ready', '$tests_file', False)]"
assert_contains "events: e2e rc"             "$(ev fix/happy 'one("e2e_finished")["rc"]')" "0"
assert_contains "events: pr_opened"          "$(ev fix/happy 'one("pr_opened")["pr"], one("pr_opened")["new"]')" "(7, True)"
assert_contains "events: checks_finished"    "$(ev fix/happy 'one("checks_finished")["result"], one("checks_finished")["failed"], one("checks_finished")["polls"]')" "('pass', [], 2)"
assert_contains "events: merged"             "$(ev fix/happy 'one("merged")["pr"], one("merged")["merge_sha"]')" "(7, '1234567890abcdef')"

# --- merge conflict: aborted, no PR ---
reset_pr
mkwt conflict shared.txt branch; advance shared.txt main
Q add "$TMP/wt-conflict" fix "Conflict" >/dev/null; out="$(Q run)"
assert_contains "conflict: failed with files" "$out" "merge conflict with origin/main in: shared.txt"
assert "conflict: merge aborted"             test -z "$(git -C "$TMP/wt-conflict" status --porcelain)"
assert "conflict: no PR opened"              test ! -s "$TQ/created.log"
assert "conflict: job in failed/"            in_failed conflict
assert_contains "events: a conflict fails at main" "$(ev fix/conflict 'failed()')" "main/conflict"
assert_contains "events: no found before the reviews" "$(ev fix/conflict '"found" in one("job_failed")')" "False"
assert_contains "events: the conflict and its files" "$(ev fix/conflict 'one("main_merged")["result"], one("main_merged")["files"]')" "('conflict', ['shared.txt'])"
assert_contains "events: a failed job ends with job_failed" "$(ev fix/conflict 'names()')" "job_queued job_started main_merged job_failed"
assert_contains "results log has it"         "$(Q status)" "FAILED fix/conflict"

# --- review: "needs changes" or no review -> no e2e, no PR; --review sets the level; a ready commit isn't reviewed twice ---
reset_pr; echo "needs changes" > "$TQ/verdict"; mkwt bad
Q add --review high "$TMP/wt-bad" fix "Bad" >/dev/null; out="$(Q run)"
assert_contains "review: needs changes fails the job" "$out" "FAILED fix/bad: the review found changes to make (review: $PR_QUEUE_DIR/reviews/fix-bad-"
assert_contains "review: --review high"      "$(cat "$TQ/claude.log")" 'args "high fix/bad"'
assert "review: no e2e run"                  test ! -s "$TQ/npm.log"
assert "review: no PR opened"                test ! -s "$TQ/created.log"
assert "review: job in failed/"              in_failed bad
assert_contains "events: review needs changes, the judge confirms" "$(ev fix/bad 'failed()')" "judge/judge"
assert_contains "events: the judge's review events" "$(ev fix/bad '[(r["event"], r["kind"], r.get("verdict"), r.get("exit")) for r in evs if r["event"].startswith("review_") and r["kind"] == "judge"]')" "[('review_started', 'judge', None, None), ('review_finished', 'judge', 'needs changes', 1)]"
assert_contains "events: queued with --review high" "$(ev fix/bad 'one("job_queued")["review"]')" "high"
rm -f "$TQ/verdict"; : > "$TQ/claude.log"
out="$(Q add "$TMP/wt-bad" fix "Bad")";      assert_contains "re-queue keeps --review" "$out" "keeping --review high"
out="$(Q run)"
assert_contains "re-queue: reviewed at high again" "$(cat "$TQ/claude.log")" 'args "high fix/bad"'
assert_contains "re-queue: then merged"      "$out" "MERGED fix/bad"
reset_pr; touch "$TQ/claude_fail"; mkwt noreview
Q add "$TMP/wt-noreview" fix "No review" >/dev/null; out="$(Q run)"
assert_contains "review: claude fails"       "$out" "FAILED fix/noreview: the review didn't run"
assert_contains "review: claude fails, the test review too" "$out" "; the test review didn't run: review: claude -p failed"
assert_contains "events: a review that didn't run" "$(ev fix/noreview 'failed()')" "review/review_error"
assert_contains "events: its verdict is error" "$(ev fix/noreview '[(r["kind"], r["verdict"], r["exit"], r["review_file"]) for r in evs if r["event"] == "review_finished"]')" "[('code', 'error', 2, None), ('tests', 'error', 2, None)]"
reset_pr; echo fail > "$TQ/checks_seq"; mkwt again
Q add "$TMP/wt-again" fix "Again" >/dev/null; Q run >/dev/null
rm -f "$TQ/checks_seq"; : > "$TQ/claude.log"
Q add "$TMP/wt-again" fix "Again" >/dev/null; out="$(Q run)"
assert_contains "review: same commit not reviewed again" "$out" "already reviewed"
assert "review: no second claude run"        test ! -s "$TQ/claude.log"
assert_contains "review: then merged"        "$out" "MERGED fix/again"
assert_contains "events: a cached review" "$(ev fix/again '[(r["kind"], r["verdict"], r["cached"]) for r in evs if r["event"] == "review_finished"]')" "[('code', 'ready', True), ('tests', 'ready', True)]"
reset_pr; mkwt late2
echo "echo more >> '$TMP/wt-late2/late2.txt'; git -C '$TMP/wt-late2' commit -qam more" > "$TQ/on_e2e"
Q add "$TMP/wt-late2" fix "Late commit" >/dev/null; out="$(Q run)"
assert_contains "review: a commit after the review fails the job" "$out" "fix/late2 got commits after the review"
assert "review: so no PR"                    test ! -s "$TQ/created.log"
assert_contains "events: commits after the review" "$(ev fix/late2 'failed()')" "e2e/moved"
assert_contains "events: moved, with the new HEAD's sha" "$(ev fix/late2 'one("job_failed")["sha"]')" "$(git -C "$TMP/wt-late2" rev-parse HEAD)"
reset_pr; mkwt skip
Q add "$TMP/wt-skip" fix "Skip" >/dev/null; out="$(PR_QUEUE_REVIEW=0 Q run)"
assert "review: PR_QUEUE_REVIEW=0 skips it"  test -z "$(code_reviews)"
assert_contains "review: skipped, still merged" "$out" "MERGED fix/skip"
reset_pr; mkwt skip2
Q add --review high "$TMP/wt-skip2" fix "Skip 2" >/dev/null; out="$(PR_QUEUE_REVIEW=0 Q run)"
assert_contains "review: --review high still reviewed with PR_QUEUE_REVIEW=0" "$(cat "$TQ/claude.log")" 'args "high fix/skip2"'
reset_pr; mkwt none
Q add --review none "$TMP/wt-none" fix "None" >/dev/null; out="$(Q run)"
assert "review: --review none skips it"      test -z "$(code_reviews)"
assert_contains "review: --review none says so" "$out" "not reviewed (queued with --review none)"
assert_contains "review: --review none merged" "$out" "MERGED fix/none"
out="$(Q add --review max "$TMP/wt-skip" fix x)"; assert_contains "add: bad review level refused" "$out" "--review takes none, low, medium, high or xhigh"
out="$(Q add --review)";                     assert_contains "add: --review needs a level" "$out" "pr-queue.sh add"
out="$(PR_QUEUE_REVIEW=off Q run)";         assert_contains "run: bad PR_QUEUE_REVIEW refused" "$out" "PR_QUEUE_REVIEW must be 0 (no code reviews), low"

# --- the test review: at the same time as the code review; either one's "needs changes" fails the job ---
reset_pr; touch "$TQ/sync"; mkwt both
Q add "$TMP/wt-both" fix "Both" >/dev/null; out="$(Q run)"
assert_contains "tests: the code review saw the test review start" "$(cat "$TQ/sync.log")" "code saw tests"
assert_contains "tests: the test review saw the code review start" "$(cat "$TQ/sync.log")" "tests saw code"
assert_contains "tests: both ready, merged"  "$out" "MERGED fix/both"
reset_pr; echo "needs changes" > "$TQ/tests_verdict"; mkwt weak
Q add "$TMP/wt-weak" fix "Weak" >/dev/null; out="$(Q run)"
assert_contains "tests: needs changes fails the job" "$out" \
  "FAILED fix/weak: the test review found changes to make (test review: $PR_QUEUE_DIR/reviews/fix-weak-"
assert_contains "tests: names the saved test review" "$out" "-tests.md)"
assert "tests: no e2e run"                   test ! -s "$TQ/npm.log"
assert "tests: no PR opened"                 test ! -s "$TQ/created.log"
assert_contains "events: the test review's changes, confirmed" "$(ev fix/weak 'failed()')" "judge/judge"
reset_pr; echo "needs changes" > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; mkwt worse
Q add "$TMP/wt-worse" fix "Worse" >/dev/null; out="$(Q run)"
assert_contains "tests: both need changes, both named" "$out" \
  "-medium-notests.md); the test review found changes to make (test review: $PR_QUEUE_DIR/reviews/fix-worse-"

# --- the test review's own switches: --tests none|on (kept on a re-queue), PR_QUEUE_TEST_REVIEW=0 ---
reset_pr; echo "needs changes" > "$TQ/verdict"; mkwt notests
Q add --tests none --review high "$TMP/wt-notests" fix "No tests" >/dev/null; out="$(Q run)"
assert_contains "--tests none: says so"      "$out" "tests not reviewed (queued with --tests none)"
assert "--tests none: no test review"        test -z "$(test_reviews)"
assert_contains "--tests none: options in any order" "$(code_reviews)" 'args "high fix/notests"'
assert_not_contains "--tests none: the code review keeps the tests" "$(code_reviews)" "a separate test review"
assert "--tests none: saved as a full code review" test -n "$(find "$PR_QUEUE_DIR/reviews" -name 'fix-notests-*-high.md')"
rm -f "$TQ/verdict"; : > "$TQ/claude.log"
out="$(Q add "$TMP/wt-notests" fix "No tests")"; assert_contains "re-queue keeps --tests" "$out" "keeping --tests none"
out="$(Q run)"
assert "re-queue: still no test review"      test -z "$(test_reviews)"
assert_contains "re-queue: --tests none merged" "$out" "MERGED fix/notests"
reset_pr; echo "needs changes" > "$TQ/verdict"; mkwt flags
Q add --tests none --review high "$TMP/wt-flags" fix "Flags" >/dev/null; Q run >/dev/null
rm -f "$TQ/verdict"; : > "$TQ/claude.log"
Q add --review none --tests on "$TMP/wt-flags" fix "Flags" >/dev/null; out="$(Q run)"
assert "re-queue: a new --review beats the kept one" test -z "$(code_reviews)"
assert "re-queue: a new --tests beats the kept one" test -n "$(test_reviews)"
assert_contains "re-queue: new flags, merged" "$out" "MERGED fix/flags"

# --- add --brief: stored with the job, given to both reviews (not the judge), kept on a re-queue ---
reset_pr; rm -f "$TQ/brief.log"; echo "needs changes" > "$TQ/verdict"; mkwt brief
printf '# Brief: x\nA1: the brief text\n' > "$TMP/brief.md"
out="$(Q add --brief "$TMP/brief.md" "$TMP/wt-brief" fix "Brief")"
assert_contains "brief: queued"              "$out" "queued fix/brief"
assert "brief: stored with the job"          grep -q "the brief text" "$(find "$RQ/queue" -name '*fix-brief.brief')"
rm "$TMP/brief.md"; out="$(Q run)"
assert_contains "brief: the code review gets it" "$(cat "$TQ/brief.log")" "code # Brief: x"
assert_contains "brief: the test review gets it" "$(cat "$TQ/brief.log")" "tests # Brief: x"
assert_contains "brief: the judge gets it too"   "$(cat "$TQ/brief.log")" "judge # Brief: x"
assert "brief: kept with the failed job"     test -n "$(find "$RQ/failed" -name '*fix-brief.brief')"
rm -f "$TQ/verdict" "$TQ/brief.log"
out="$(Q add "$TMP/wt-brief" fix "Brief")"; assert_contains "brief: a re-queue keeps it" "$out" "keeping the brief from the earlier job"
assert "brief: the kept copy is stored"      grep -q "the brief text" "$(find "$RQ/queue" -name '*fix-brief.brief')"
out="$(Q run)"
assert_contains "brief: the re-queue's reviews get it" "$(cat "$TQ/brief.log")" "code # Brief: x"
assert_contains "brief: then merged"         "$out" "MERGED fix/brief"
assert "brief: kept with the done job"       test -n "$(find "$RQ/done" -name '*fix-brief.brief')"
mkwt brief2 brief2.txt later fix/brief   # a later branch of the same name
out="$(Q add "$TMP/wt-brief2" fix "Later")"
assert_contains "brief: the later branch is queued" "$out" "queued fix/brief"
assert_not_contains "brief: not from a job that merged" "$out" "keeping the brief"
assert "brief: so the new job has none"      test -z "$(find "$RQ/queue" -name '*fix-brief.brief')"
printf '# Brief: y\n' > "$TMP/brief2.md"; Q add --brief "$TMP/brief2.md" "$TMP/wt-brief2" fix "Later" >/dev/null
out="$(Q add --brief none "$TMP/wt-brief2" fix "Later")"
assert_contains "brief: --brief none drops it" "$out" "no brief for this job"
assert "brief: none stored"                  test -z "$(find "$RQ/queue" -name '*fix-brief.brief')"
Q add --brief "$TMP/brief2.md" "$TMP/wt-brief2" fix "Later" >/dev/null
out="$(Q add "$TMP/wt-brief2" fix "Later")"
assert_contains "brief: kept from the latest queued job" "$out" "keeping the brief from the earlier job"
assert "brief: the latest one"               grep -q "Brief: y" "$(find "$RQ/queue" -name '*fix-brief.brief')"
rm -f "$RQ"/queue/*fix-brief.*
reset_pr; rm -f "$TQ/brief.log"; mkwt nobrief
Q add "$TMP/wt-nobrief" fix "No brief" >/dev/null; out="$(Q run)"
assert "brief: none without --brief"         test ! -s "$TQ/brief.log"
assert_contains "brief: none, merged as before" "$out" "MERGED fix/nobrief"
out="$(Q add --brief "$TMP/missing.md" "$TMP/wt-nobrief" fix x)"
assert_contains "brief: a missing file is refused" "$out" "no such brief, or it's empty: '$TMP/missing.md'"
: > "$TMP/empty.md"; out="$(Q add --brief "$TMP/empty.md" "$TMP/wt-nobrief" fix x)"
assert_contains "brief: an empty file is refused" "$out" "no such brief, or it's empty"
reset_pr; mkwt late3
echo "echo more >> '$TMP/wt-late3/late3.txt'; git -C '$TMP/wt-late3' commit -qam more" > "$TQ/on_e2e"
Q add --review none "$TMP/wt-late3" fix "Late commit" >/dev/null; out="$(Q run)"
assert_contains "tests: a commit after only the test review fails the job" "$out" "fix/late3 got commits after the review"
reset_pr; mkwt tskip
Q add "$TMP/wt-tskip" fix "Tests skip" >/dev/null; out="$(PR_QUEUE_TEST_REVIEW=0 Q run)"
assert "PR_QUEUE_TEST_REVIEW=0 skips the test review" test -z "$(test_reviews)"
assert "PR_QUEUE_TEST_REVIEW=0: the code review runs" test -n "$(code_reviews)"
assert_contains "PR_QUEUE_TEST_REVIEW=0: merged" "$out" "MERGED fix/tskip"
reset_pr; mkwt ton
Q add --tests on "$TMP/wt-ton" fix "Tests on" >/dev/null; PR_QUEUE_TEST_REVIEW=0 Q run >/dev/null
assert "--tests on: reviewed with PR_QUEUE_TEST_REVIEW=0" test -n "$(test_reviews)"
out="$(Q add --tests maybe "$TMP/wt-ton" fix x)"; assert_contains "add: bad --tests refused" "$out" "--tests takes on or none"
out="$(Q add --tests)";                      assert_contains "add: --tests needs a value" "$out" "pr-queue.sh add"
out="$(PR_QUEUE_TEST_REVIEW=yes Q run)";    assert_contains "run: bad PR_QUEUE_TEST_REVIEW refused" "$out" "PR_QUEUE_TEST_REVIEW must be 0"
for poll in 0 0.0 x 1.2.3; do
  out="$(PR_QUEUE_POLL=$poll Q run)";       assert_contains "run: PR_QUEUE_POLL=$poll refused" "$out" "PR_QUEUE_POLL must be a number of seconds above 0"
done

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

# --- a Ctrl-C of the runner, or a TERM to its process group, during the reviews stops both claude -p sessions
# and leaves no temp files; the job stays in running/, where the next run moves it to failed/ ---
# shellcheck disable=SC2329  # called through assert
gone() { ! kill -0 "$1" 2>/dev/null; }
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

# --- the judge: rules on the reviews that need changes; only its confirmed findings go to the agent ---
# judge_line: what the judge session was given, since the last reset
judge_line() { grep '^judge ' "$TQ/claude.log"; }
reset_pr; echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; mkwt falsealarm
Q add "$TMP/wt-falsealarm" fix "False alarm" >/dev/null; out="$(Q run)"
assert_contains "judge: runs on a review that needs changes" "$(judge_line)" "Reviews to judge (read each with cat): $PR_QUEUE_DIR/reviews/fix-falsealarm-"
assert_not_contains "judge: not given the ready test review" "$(judge_line)" "-tests.md"
assert_contains "judge: nothing to fix, says so" "$out" "the judge found nothing to fix (judge: $PR_QUEUE_DIR/reviews/fix-falsealarm-"
assert "judge: nothing to fix, e2e runs"     test -s "$TQ/npm.log"
assert_contains "judge: nothing to fix, merged" "$out" "MERGED fix/falsealarm"
# A judge's ready on the same reviews of the same commit is reused: its review_finished is cached.
reset_pr; echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo fail > "$TQ/checks_seq"; mkwt judgedtwice
Q add "$TMP/wt-judgedtwice" fix "Judged twice" >/dev/null; Q run >/dev/null
assert_contains "events: a judge run is not cached" "$(ev fix/judgedtwice '[r["cached"] for r in evs if r["event"] == "review_finished" and r["kind"] == "judge"]')" "[False]"
rm -f "$TQ/checks_seq"; : > "$TQ/claude.log"
Q add "$TMP/wt-judgedtwice" fix "Judged twice" >/dev/null; out="$(Q run)"
assert_contains "judge: already judged as ready" "$out" "MERGED fix/judgedtwice"
assert "judge: not judged again"             test -z "$(judge_line)"
assert_contains "events: a cached judge" "$(ev fix/judgedtwice '[(r["verdict"], r["cached"], r["review_file"].endswith("-judge.md")) for r in evs if r["event"] == "review_finished" and r["kind"] == "judge"]')" "[('ready', True, True)]"

reset_pr; echo "needs changes" > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; mkwt real
Q add "$TMP/wt-real" fix "Real" >/dev/null; out="$(Q run)"
assert_contains "judge: given both reviews"  "$(judge_line)" "-medium-notests.md $PR_QUEUE_DIR/reviews/fix-real-"
assert_contains "judge: confirmed changes fail the job" "$out" "; the judge confirmed changes to make (judge: $PR_QUEUE_DIR/reviews/fix-real-"
assert_contains "judge: names its file"      "$out" "-judge.md)"
assert "judge: confirmed changes, no e2e"    test ! -s "$TQ/npm.log"
assert "judge: confirmed changes, no PR"     test ! -s "$TQ/created.log"
assert "judge: confirmed changes, job in failed/" in_failed real
assert_contains "events: the judge confirms" "$(ev fix/real 'failed()')" "judge/judge"
assert_contains "events: found: both, for the judge" "$(ev fix/real 'one("job_failed")["found"]')" "['code', 'tests']"
# by <sidecar glob in $PR_QUEUE_DIR/reviews>: the "by" of each sidecar it matches, one per line
by() { find "$PR_QUEUE_DIR/reviews" -name "$1" -exec python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1])).get("by"))' {} \; ; }
assert "A2 (24a-2): the queue's code review: one sidecar, by queue" test "$(by 'fix-real-*-medium-notests.json')" = queue
assert "A2 (24a-2): its test review: by queue" test "$(by 'fix-real-*-tests.json')" = queue
assert "A2 (24a-2): its judge: by queue" test "$(by 'fix-real-*-judge.json')" = queue
assert_not_contains "events: confirmed changes are not escalated" "$(ev fix/real 'names()')" "escalated"
# A second judged round with no critical finding goes back to the agent (A7): re-queue with --tests none.
echo '1. [CONFIRMED important] real.txt:1: x' > "$TQ/judge_sniff"
echo second >> "$TMP/wt-real/real.txt"; git -C "$TMP/wt-real" commit -q -am second
: > "$TQ/claude.log"; Q add "$TMP/wt-real" fix "Real" >/dev/null; out="$(Q run)"
assert_contains "A7: judged round 2, no critical: the failure" "$out" \
  "; the judge confirmed changes to make (judge: $PR_QUEUE_DIR/reviews/fix-real-"
assert_contains "A7: and says to re-queue with --tests none" "$out" \
  "-judge.md); judged round 2, no critical finding: once the confirmed findings, code and tests, are fixed, re-queue with --tests none (code review and e2e still run)"
assert_not_contains "A7: not the user's" "$out" "needs your decision"
assert_not_contains "A7: no escalated event" "$(ev fix/real 'names()')" "escalated"
assert_contains "A7: job_failed has found: both, for the judge" "$(ev fix/real 'one("job_failed")["found"]')" "['code', 'tests']"
assert_contains "A7: job_failed judge/judge" "$(ev fix/real 'failed()')" "judge/judge"
assert "A7: job in failed/"                  in_failed real
assert "A7: no PR"                           test ! -s "$TQ/created.log"
# A confirmed critical finding in a later round goes to the user (A8).
reset_pr; echo "needs changes" > "$TQ/verdict"; mkwt crit8
Q add "$TMP/wt-crit8" fix "Crit8" >/dev/null; Q run >/dev/null
echo '1. [CONFIRMED critical] crit8.txt:1: x' > "$TQ/judge_sniff"
echo second >> "$TMP/wt-crit8/crit8.txt"; git -C "$TMP/wt-crit8" commit -q -am second
Q add "$TMP/wt-crit8" fix "Crit8" >/dev/null; out="$(Q run)"
assert_contains "A8: round 2, confirmed critical: needs the user" "$out" \
  "FAILED fix/crit8: needs your decision: the judge confirmed a critical finding in judged round 2 (judge: $PR_QUEUE_DIR/reviews/fix-crit8-"
assert "A8: no PR"                           test ! -s "$TQ/created.log"
assert "A8: job in failed/"                  in_failed crit8
assert_contains "A8: escalated confirmed_critical" "$(ev fix/crit8 'one("escalated")["reason"], one("escalated")["review_file"].endswith("-judge.md")')" "('confirmed_critical', True)"
assert_contains "A8: job_failed judge/judge" "$(ev fix/crit8 'failed()')" "judge/judge"
assert_contains "A8: job_failed has found: the code review" "$(ev fix/crit8 'one("job_failed")["found"]')" "['code']"
# The round limit (A10): rounds 3 and 4 go back to the agent, round 5 to the user.
echo '1. [CONFIRMED important] crit8.txt:1: x' > "$TQ/judge_sniff"
for r in 3 4 5; do
  echo "round $r" >> "$TMP/wt-crit8/crit8.txt"; git -C "$TMP/wt-crit8" commit -q -am "round $r"
  Q add "$TMP/wt-crit8" fix "Crit8" >/dev/null; out="$(Q run)"
  if [ "$r" -lt 5 ]; then
    assert_contains "A10: round $r, no critical: the agent's" "$out" "judged round $r, no critical finding: once the confirmed findings"
  fi
done
assert_contains "A10: round 5: needs the user" "$out" \
  "FAILED fix/crit8: needs your decision: the branch still had changes to make after 5 judged rounds (judge: $PR_QUEUE_DIR/reviews/fix-crit8-"
assert_contains "A10: escalated round_limit" "$(ev fix/crit8 '[r["reason"] for r in evs if r["event"] == "escalated"]')" "['round_limit']"
assert_contains "A10: job_failed judge/judge" "$(ev fix/crit8 'failed()')" "judge/judge"
assert_contains "A10: job_failed has found: the code review" "$(ev fix/crit8 'one("job_failed")["found"]')" "['code']"

# An agent's own ready test review (review.sh --tests, REVIEW_BY unset) that the queue then reuses keeps its mark;
# the code review the queue runs is the queue's.
reset_pr; mkwt agentrev; : > "$TQ/claude.log"
PATH="$TQ/bin:$PATH" bash "$ROOT/scripts/queue/review.sh" --tests "$TMP/wt-agentrev" >/dev/null 2>&1
ah="$(git -C "$TMP/wt-agentrev" rev-parse --short=12 HEAD)"
assert "A3 (24a-2): the agent's test review: by agent" test "$(by "fix-agentrev-$ah-tests-agent.json")" = agent
Q add "$TMP/wt-agentrev" fix "Agent review" >/dev/null; out="$(Q run)"
assert_contains "A3 (24a-2): the queue reuses it" "$(cat "$RQ/logs/fix/agentrev.log")" "test review: already reviewed as ready"
assert "24a: the queue wrote no test review of its own" test ! -e "$PR_QUEUE_DIR/reviews/fix-agentrev-$ah-tests.md"
assert "A3 (24a-2): one test review session, the agent's" test "$(test_reviews | wc -l)" -eq 1
assert "A3 (24a-2): its sidecar still by agent" test "$(by "fix-agentrev-$ah-tests-agent.json")" = agent
assert "A3 (24a-2): the queue's own code review: by queue" test "$(by "fix-agentrev-$ah-medium-notests.json")" = queue
assert_contains "A3 (24a-2): then merged" "$out" "MERGED fix/agentrev"

reset_pr; echo "needs changes" > "$TQ/verdict"; echo escalate > "$TQ/judge_verdict"; mkwt critical
Q add "$TMP/wt-critical" fix "Critical" >/dev/null; out="$(Q run)"
assert_contains "judge: an escalation needs the user" "$out" \
  "FAILED fix/critical: needs your decision: the judge rejected a finding that would be critical if real (judge: $PR_QUEUE_DIR/reviews/fix-critical-"
assert "judge: escalation, no e2e"           test ! -s "$TQ/npm.log"
assert "judge: escalation, job in failed/"   in_failed critical
assert_contains "events: an escalation" "$(ev fix/critical 'failed()')" "judge/judge"
assert_contains "events: found: the code review, escalated" "$(ev fix/critical 'one("job_failed")["found"]')" "['code']"
assert_contains "events: escalated" "$(ev fix/critical 'one("escalated")["reason"], [r["verdict"] for r in evs if r.get("kind") == "judge" and r["event"] == "review_finished"]')" "('critical_finding', ['escalate'])"

# A judge that didn't run fails the job too, before e2e, naming the reviews' findings and why.
reset_pr; echo "needs changes" > "$TQ/verdict"; echo failed > "$TQ/judge_verdict"; mkwt nojudge
Q add "$TMP/wt-nojudge" fix "No judge" >/dev/null; out="$(Q run)"
assert_contains "judge: didn't run, fails the job" "$out" \
  "FAILED fix/nojudge: the review found changes to make (review: $PR_QUEUE_DIR/reviews/fix-nojudge-"
assert_contains "judge: didn't run, says so" "$out" "; the judge didn't run: review: no verdict in the review"
assert "judge: didn't run, no e2e"           test ! -s "$TQ/npm.log"
assert "judge: didn't run, no PR"            test ! -s "$TQ/created.log"
assert "judge: didn't run, job in failed/"   in_failed nojudge
assert_contains "events: a judge that didn't run" "$(ev fix/nojudge 'failed()')" "judge/review_error"
assert_contains "events: found: the code review, the judge didn't run" "$(ev fix/nojudge 'one("job_failed")["found"]')" "['code']"

# No judge when a review didn't run, or with PR_QUEUE_JUDGE=0.
reset_pr; echo garbage > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; mkwt halfrun
Q add "$TMP/wt-halfrun" fix "Half run" >/dev/null; out="$(Q run)"
assert "judge: not when a review didn't run" test -z "$(judge_line)"
assert_contains "judge: that review named"   "$out" "FAILED fix/halfrun: the review didn't run"
assert_contains "judge: and the other's findings" "$out" "; the test review found changes to make (test review: $PR_QUEUE_DIR/reviews/fix-halfrun-"
assert_contains "events: one review didn't run" "$(ev fix/halfrun 'failed()')" "review/review_error"
assert_contains "events: found: only the review that ran and found changes" "$(ev fix/halfrun 'one("job_failed")["found"]')" "['tests']"
reset_pr; echo "needs changes" > "$TQ/verdict"; mkwt plain
Q add "$TMP/wt-plain" fix "Plain" >/dev/null; out="$(PR_QUEUE_JUDGE=0 Q run)"
assert "PR_QUEUE_JUDGE=0: no judge"          test -z "$(judge_line)"
assert_contains "PR_QUEUE_JUDGE=0: the review fails the job" "$out" "FAILED fix/plain: the review found changes to make (review: "
assert_not_contains "PR_QUEUE_JUDGE=0: no judging" "$out" "judging"
assert_not_contains "PR_QUEUE_JUDGE=0: no judgement named" "$out" "judge:"
assert_contains "events: PR_QUEUE_JUDGE=0, the code review's changes" "$(ev fix/plain 'failed()')" "review/review_code"
assert_contains "events: found: the code review" "$(ev fix/plain 'one("job_failed")["found"]')" "['code']"
reset_pr; echo "needs changes" > "$TQ/tests_verdict"; mkwt plaintests
Q add "$TMP/wt-plaintests" fix "Plain tests" >/dev/null; PR_QUEUE_JUDGE=0 Q run >/dev/null
assert_contains "events: PR_QUEUE_JUDGE=0, the test review's changes" "$(ev fix/plaintests 'failed()')" "review/review_tests"
assert_contains "events: found: the test review" "$(ev fix/plaintests 'one("job_failed")["found"]')" "['tests']"
reset_pr; echo "needs changes" > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; mkwt plainboth
Q add "$TMP/wt-plainboth" fix "Plain both" >/dev/null; PR_QUEUE_JUDGE=0 Q run >/dev/null
assert_contains "events: PR_QUEUE_JUDGE=0, both reviews' changes" "$(ev fix/plainboth 'failed(), one("job_failed")["found"]')" "('review/review_code', ['code', 'tests'])"
out="$(PR_QUEUE_JUDGE=maybe Q run)";         assert_contains "run: bad PR_QUEUE_JUDGE refused" "$out" "PR_QUEUE_JUDGE must be 0"

# A TERM to the runner's process group while the judge works stops the judge's session too.
reset_pr; rm -rf "$TQ/hung" "$TQ/tmp"; mkdir -p "$TQ/tmp"; echo "needs changes" > "$TQ/verdict"; touch "$TQ/judge_hang"; mkwt stopjudge
Q add "$TMP/wt-stopjudge" fix "Stop judge" >/dev/null
PATH="$TQ/bin:$PATH" TMPDIR="$TQ/tmp" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
  bash "$ROOT/scripts/queue/pr-queue.sh" run </dev/null >/dev/null 2>&1 &
rpid=$!
for _ in $(seq 100); do [ -s "$TQ/hung" ] && break; sleep 0.1; done
assert "judge stopped: the judge's session started" test -s "$TQ/hung"
t0=$SECONDS; kill -TERM -- "-$rpid"; { wait "$rpid"; } 2>/dev/null
for _ in $(seq 100); do
  if gone "$(cat "$TQ/hung")" && [ -z "$(ls -A "$TQ/tmp")" ] && flock -n "$RQ/run.lock" true; then break; fi
  sleep 0.1
done
assert "judge stopped: its session ended"    gone "$(cat "$TQ/hung")"
assert "judge stopped: at once, not after the session's 30 s" test $((SECONDS - t0)) -lt 10
assert "judge stopped: no temp files left"   test -z "$(ls -A "$TQ/tmp")"
assert "judge stopped: the job stayed in running/" test -n "$(find "$RQ/running" -name '*stopjudge.job')"
rm -f "$TQ/judge_hang" "$RQ"/running/*

# --- the reviews' Sniff: requests: sniffed at the reviewed commit, saved for the judge; a hard flag fails the job ---
# sniffs_of <name> [sha]: the sniff files of fix/<name> (at that 12-character sha); revfile <name> <suffix>: its
# review file at $h; s12 <name>: its worktree's HEAD, 12 characters (read before a merge removes the worktree).
sniffs_of() { find "$PR_QUEUE_DIR/reviews" -name "fix-$1-${2:-*}-sniff.md"; }
revfile() { echo "$PR_QUEUE_DIR/reviews/fix-$1-$h-$2"; }
s12() { git -C "$TMP/wt-$1" rev-parse --short=12 HEAD; }
# No Sniff: line: nothing new.
reset_pr; mkwt plain4a
Q add "$TMP/wt-plain4a" fix "Plain" >/dev/null; out="$(Q run)"
assert "A1 (4a): no Sniff: line, no sniff file"   test -z "$(find "$PR_QUEUE_DIR/reviews" -name '*-sniff.md')"
assert "A1 (4a): no sniff session"                test -z "$(grep '^sniff ' "$TQ/claude.log")"
assert_not_contains "A1 (4a): no sniff in the job's log" "$(cat "$RQ/logs/fix/plain4a.log")" "sniff"
assert_contains "A1 (4a): merged"                 "$out" "MERGED fix/plain4a"
assert "A1 (4a): the same events as before" test "$(ev fix/plain4a 'names()')" = \
  "job_queued job_started main_merged review_started review_started review_finished review_finished e2e_waiting e2e_started e2e_finished pr_opened checks_finished merged"
# A hard flag: a line past the end of the job's one-line file. Both reviews ask (one as a list item in bold).
reset_pr; mkwt sniffref
echo 'Sniff: sniffref.txt:99 holds the fix | sniffref.txt:99 | the file has one line' > "$TQ/code_sniff"
echo '- **Sniff: the test reads sniffref.txt:1 | sniffref.txt:1 | check the line**' > "$TQ/tests_sniff"
Q add "$TMP/wt-sniffref" fix "Sniff ref" >/dev/null; out="$(Q run)"
h="$(s12 sniffref)"; sf="$PR_QUEUE_DIR/reviews/fix-sniffref-$h-sniff.md"
assert "A2 (4a): the sniff file of the reviewed commit" test -f "$sf"
assert_contains "A2 (4a): sniffed at the reviewed commit" "$(cat "$sf")" "(sniff.sh at $(git -C "$TMP/wt-sniffref" rev-parse HEAD))"
assert_contains "A2 (4a): the request under the code review's file" "$(cat "$sf")" "### The code review: $(revfile sniffref medium-notests.md)

Sniffed 1: sniffref.txt:99 holds the fix | sniffref.txt:99 | the file has one line"
assert_contains "A2 (4a): the hard flag" "$(cat "$sf")" \
  "hard missing reference (line 1): sniffref.txt:99 — sniffref.txt:99, but sniffref.txt has 1 lines"
assert_contains "A3 (4a): the test review's request under its file, its prefix and bold dropped" "$(cat "$sf")" "### The test review: $(revfile sniffref tests.md)

Sniffed 2: the test reads sniffref.txt:1 | sniffref.txt:1 | check the line
"
assert_contains "A3 (4a): one sniff of both"      "$(cat "$sf")" "Flags: 1 hard, 0 soft"
assert_contains "A4 (4a): the log notes the hard flag" "$(cat "$RQ/logs/fix/sniffref.log")" \
  "   the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert_contains "A3 (4a): the log names the run"  "$out" "sniffing 2 request(s) of the reviews at $(git -C "$TMP/wt-sniffref" rev-parse --short HEAD) (sniff.sh)"
assert_contains "A4 (4a): a hard flag fails the job" "$out" \
  "FAILED fix/sniffref: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert "A4 (4a): no e2e"                          test ! -s "$TQ/npm.log"
assert "A4 (4a): no PR"                           test ! -s "$TQ/created.log"
assert "A4 (4a): the job in failed/"              in_failed sniffref
assert_contains "A4 (4a): job_failed review/sniff" "$(ev fix/sniffref 'failed()')" "review/sniff"
assert "A4 (4a): no sniff session"                test -z "$(grep '^sniff ' "$TQ/claude.log")"
# A re-queue of the same commit: its claims were sniffed already, but their hard flags still fail it.
Q add "$TMP/wt-sniffref" fix "Sniff ref" >/dev/null; : > "$TQ/npm.log"; out="$(Q run)"
assert_contains "A4 (4a): a re-queue of the commit: already sniffed" "$out" "sniff: sniffref.txt:99 holds the fix: already sniffed at"
assert_not_contains "A4 (4a): a re-queue of the commit: no new sniff" "$out" "sniffing"
assert_not_contains "A4 (4a): a re-queue of the commit: nothing to sniff is no error" "$out" "can't read the reviews' Sniff: lines"
assert_contains "A4 (4a): a re-queue of the commit fails again on the earlier hard flag" "$out" \
  "FAILED fix/sniffref: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert_contains "A4 (4a): a re-queue of the commit: job_failed review/sniff" "$(ev fix/sniffref 'failed()')" "review/sniff"
assert "A4 (4a): a re-queue of the commit: no e2e" test ! -s "$TQ/npm.log"
assert "A4 (4a): the sniff file isn't added to"  test "$(grep -c '^Flags: ' "$sf")" = 1
# A new request at the same commit (a code review at another level isn't cached): its hard flag adds to the
# earlier one's.
echo 'Sniff: sniffref.txt:50 holds it too | sniffref.txt:50 | still one line' > "$TQ/code_sniff"
Q add --review high "$TMP/wt-sniffref" fix "Sniff ref" >/dev/null; out="$(Q run)"
assert_contains "A4 (4a): a second sniff at the commit: its own run" "$out" "sniffing 1 request(s) of the reviews"
assert "A4 (4a): a second sniff at the commit: appended" test "$(grep -c '^Flags: ' "$sf")" = 2
assert_contains "A4 (4a): the hard flags of both sniffs at the commit count" "$out" \
  "FAILED fix/sniffref: the sniff of the reviews' requests has 2 hard flag(s) (sniff: $sf)"
assert "A2 (4a): one title in the sniff file, a block per sniff" test "$(grep -c '^# Sniff of' "$sf") $(grep -c '^## Requests of' "$sf")" = "1 2"
# A run whose reviews ask for nothing (a code review at a new level, no Sniff: line; no test review) still fails
# on the commit's earlier hard flags.
rm -f "$TQ/code_sniff" "$TQ/tests_sniff"; : > "$TQ/npm.log"
Q add --review xhigh --tests none "$TMP/wt-sniffref" fix "Sniff ref" >/dev/null; out="$(Q run)"
assert_not_contains "A4 (4a): no Sniff: line in this run: nothing sniffed" "$out" "sniffing"
assert_contains "A4 (4a): no Sniff: line in this run: the earlier hard flags still fail it" "$out" \
  "FAILED fix/sniffref: the sniff of the reviews' requests has 2 hard flag(s) (sniff: $sf)"
assert_contains "A4 (4a): no Sniff: line in this run: job_failed review/sniff" "$(ev fix/sniffref 'failed()')" "review/sniff"
assert "A4 (4a): no Sniff: line in this run: no e2e" test ! -s "$TQ/npm.log"
# Hard flags at a commit, then a sniff with none: they still add up, also on a re-queue that sniffs nothing new.
reset_pr; mkwt sum4a; h="$(s12 sum4a)"; sf="$PR_QUEUE_DIR/reviews/fix-sum4a-$h-sniff.md"
echo 'Sniff: sum4a.txt:99 is the fix | sum4a.txt:99 | one line' > "$TQ/code_sniff"
Q add "$TMP/wt-sum4a" fix "Sum" >/dev/null; Q run >/dev/null
echo 'Sniff: sum4a.txt:1 says sum4a | sum4a.txt:1 | check it' > "$TQ/code_sniff"
Q add --review high "$TMP/wt-sum4a" fix "Sum" >/dev/null; out="$(Q run)"
assert_contains "A4 (4a): a clean sniff after a hard one: the clean one ran" "$(cat "$sf")" "Flags: 0 hard, 0 soft"
assert_contains "A4 (4a): a clean sniff after a hard one: the hard flag still counts" "$out" \
  "FAILED fix/sum4a: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
: > "$TQ/npm.log"; Q add "$TMP/wt-sum4a" fix "Sum" >/dev/null; out="$(Q run)"
assert_contains "A4 (4a): a re-queue after the clean sniff: already sniffed" "$out" "sniff: sum4a.txt:1 says sum4a: already sniffed at"
assert_contains "A4 (4a): a re-queue after the clean sniff: every block's hard flags add up" "$out" \
  "FAILED fix/sum4a: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert_contains "A4 (4a): a re-queue after the clean sniff: job_failed review/sniff" "$(ev fix/sum4a 'failed()')" "review/sniff"
assert "A4 (4a): a re-queue after the clean sniff: no e2e" test ! -s "$TQ/npm.log"
# With a judge that fails the job, the sniff's hard flags end its message; the judge gets the sniff file, and
# its own Sniff: lines are never run.
reset_pr; mkwt sniffjudge; echo "needs changes" > "$TQ/verdict"
echo 'Sniff: the fix is on line 7 | sniffjudge.txt:7 | one line' > "$TQ/code_sniff"  # the reference only in <where>
echo 'Sniff: judgeclaim.txt:5 is real | judgeclaim.txt:5 | the judge asks' > "$TQ/judge_sniff"
Q add "$TMP/wt-sniffjudge" fix "Sniff judge" >/dev/null; out="$(Q run)"
sf="$PR_QUEUE_DIR/reviews/fix-sniffjudge-$(s12 sniffjudge)-sniff.md"
assert_contains "A5 (4a): the judge's failure"    "$out" "; the judge confirmed changes to make (judge: "
assert_contains "A5 (4a): ends with the sniff's hard flags" "$out" "-judge.md); the sniff has 1 hard flag(s) (sniff: $sf)"
assert_contains "A5 (4a): job_failed judge/judge" "$(ev fix/sniffjudge 'failed()')" "judge/judge"
assert_contains "A13 (4a): the judge gets the sniff file" "$(grep '^judge-sniff ' "$TQ/claude.log")" \
  "Sniff results on this commit (read with cat): $sf. Use them only"
assert_not_contains "A12 (4a): the judge's Sniff: line isn't sniffed" "$(cat "$sf")" "judgeclaim"
: > "$TQ/claude.log"; Q add "$TMP/wt-sniffjudge" fix "Sniff judge" >/dev/null; out="$(Q run)"
assert_contains "A12 (4a): a re-queue reads the reviews again" "$out" "already sniffed at"
assert_not_contains "A13 (4a): an already-sniffed re-queue: nothing sniffed now" "$out" "sniffing"
assert_contains "A13 (4a): an already-sniffed re-queue: the judge still gets the sniff file" "$(grep '^judge-sniff ' "$TQ/claude.log")" \
  "Sniff results on this commit (read with cat): $sf. Use them only"
assert_not_contains "A12 (4a): not the judge's file" "$(cat "$sf") $out" "judgeclaim"
# A new commit, judged again with changes to make: the second round, with the sniff's flags at the end, for a
# round with no critical finding (A9) and with one.
git -C "$TMP/wt-sniffjudge" commit -q --allow-empty -m again
printf '%s\n1. [CONFIRMED important] x.txt:1: x\n' "$(cat "$TQ/judge_sniff")" > "$TQ/judge_sniff"
Q add "$TMP/wt-sniffjudge" fix "Sniff judge" >/dev/null; out="$(Q run)"
sfj="$PR_QUEUE_DIR/reviews/fix-sniffjudge-$(s12 sniffjudge)"
assert_contains "A9: a round with no critical ends with the sniff's hard flags" "$out" \
  "; the judge confirmed changes to make (judge: ${sfj}-judge.md); judged round 2, no critical finding: once the confirmed findings, code and tests, are fixed, re-queue with --tests none (code review and e2e still run); the sniff has 1 hard flag(s) (sniff: ${sfj}-sniff.md)"
git -C "$TMP/wt-sniffjudge" commit -q --allow-empty -m again2
sfj="$PR_QUEUE_DIR/reviews/fix-sniffjudge-$(s12 sniffjudge)"
printf '%s\n1. [CONFIRMED critical] x.txt:1: x\n' "$(cat "$TQ/judge_sniff")" > "$TQ/judge_sniff"
Q add "$TMP/wt-sniffjudge" fix "Sniff judge" >/dev/null; out="$(Q run)"
assert_contains "A9: a confirmed critical ends with the sniff's hard flags" "$out" \
  "needs your decision: the judge confirmed a critical finding in judged round 3 (judge: ${sfj}-judge.md); the sniff has 1 hard flag(s) (sniff: ${sfj}-sniff.md)"
# The round limit (round 5) ends with the sniff's hard flags too.
for r in 4 5; do
  git -C "$TMP/wt-sniffjudge" commit -q --allow-empty -m "again$r"
  printf '%s\n1. [CONFIRMED important] x.txt:1: x\n' "$(grep '^Sniff:' "$TQ/judge_sniff")" > "$TQ/judge_sniff"
  Q add "$TMP/wt-sniffjudge" fix "Sniff judge" >/dev/null; out="$(Q run)"
done
sfj="$PR_QUEUE_DIR/reviews/fix-sniffjudge-$(s12 sniffjudge)"
assert_contains "A9: the round limit ends with the sniff's hard flags" "$out" \
  "needs your decision: the branch still had changes to make after 5 judged rounds (judge: ${sfj}-judge.md); the sniff has 1 hard flag(s) (sniff: ${sfj}-sniff.md)"
rm -f "$TQ/verdict" "$TQ/judge_sniff"
# Every other failure of step 2 ends with the sniff's hard flags too: no judge (PR_QUEUE_JUDGE=0), a review that
# didn't run, a judge that escalates, a judge that didn't run.
for c in nojudge reverr escal judgefail; do
  reset_pr; mkwt "sn$c"; h="$(s12 "sn$c")"; sf="$PR_QUEUE_DIR/reviews/fix-sn$c-$h-sniff.md"
  echo "Sniff: sn$c.txt:9 is the fix | sn$c.txt:9 | one line" > "$TQ/code_sniff"
  echo "needs changes" > "$TQ/verdict"; jz=1
  case "$c" in
    nojudge) jz=0 ;;
    reverr) rm "$TQ/verdict"; echo failed > "$TQ/tests_verdict"
      echo "Sniff: snreverr.txt:50 from a failed review | snreverr.txt:50 | x" > "$TQ/tests_sniff" ;;
    escal) echo escalate > "$TQ/judge_verdict" ;;
    judgefail) echo failed > "$TQ/judge_verdict" ;;
  esac
  Q add "$TMP/wt-sn$c" fix "Sniff $c" >/dev/null; out="$(PR_QUEUE_JUDGE=$jz Q run)"
  case "$c" in
    nojudge) want="FAILED fix/snnojudge: the review found changes to make (review: $(revfile snnojudge medium-notests.md)); the sniff has 1 hard flag(s) (sniff: $sf)"
      assert_contains "A5 (4a): PR_QUEUE_JUDGE=0: job_failed review/review_code" "$(ev fix/snnojudge 'failed()')" "review/review_code" ;;
    reverr) want="FAILED fix/snreverr: the test review didn't run: review: no verdict in the review; the sniff has 1 hard flag(s) (sniff: $sf)"
      assert_not_contains "A3 (4a): a review that didn't run: its Sniff: lines aren't read" "$(cat "$sf")" "from a failed review"
      assert_contains "A5 (4a): a review that didn't run: job_failed review/review_error" "$(ev fix/snreverr 'failed()')" "review/review_error" ;;
    escal) want="FAILED fix/snescal: needs your decision: the judge rejected a finding that would be critical if real (judge: $PR_QUEUE_DIR/reviews/fix-snescal-$h-judge.md); the sniff has 1 hard flag(s) (sniff: $sf)" ;;
    judgefail) want="; the judge didn't run: review: no verdict in the review; the sniff has 1 hard flag(s) (sniff: $sf)" ;;
  esac
  assert_contains "A5 (4a): $c: the failure ends with the sniff's hard flags" "$out" "$want"
  assert "A5 (4a): $c: no e2e"                    test ! -s "$TQ/npm.log"
done
rm -f "$TQ/verdict" "$TQ/tests_verdict" "$TQ/judge_verdict"
# A hard flag when the judge finds nothing to fix: the job still fails on it.
reset_pr; mkwt judgeok4a; h="$(s12 judgeok4a)"; sf="$PR_QUEUE_DIR/reviews/fix-judgeok4a-$h-sniff.md"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
echo 'Sniff: judgeok4a.txt:9 is the fix | judgeok4a.txt:9 | one line' > "$TQ/code_sniff"
Q add "$TMP/wt-judgeok4a" fix "Judge ok" >/dev/null; out="$(Q run)"
assert_contains "A4 (4a): the judge found nothing to fix" "$out" "the judge found nothing to fix (judge: "
assert_contains "A4 (4a): a ready judge: the hard flag still fails the job" "$out" \
  "FAILED fix/judgeok4a: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert_contains "A4 (4a): a ready judge: job_failed review/sniff" "$(ev fix/judgeok4a 'failed()')" "review/sniff"
assert_contains "A4 (4a): a ready judge: job_failed found the code review" "$(ev fix/judgeok4a 'one("job_failed")["found"]')" "['code']"
assert "A4 (4a): a ready judge: no e2e"          test ! -s "$TQ/npm.log"
rm -f "$TQ/verdict" "$TQ/judge_verdict"
# The judge gets the sniff file also when the sniff has no flag.
reset_pr; mkwt judgeclean4a; h="$(s12 judgeclean4a)"; sf="$PR_QUEUE_DIR/reviews/fix-judgeclean4a-$h-sniff.md"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
echo 'Sniff: judgeclean4a.txt:1 says judgeclean4a | judgeclean4a.txt:1 | check it' > "$TQ/code_sniff"
Q add "$TMP/wt-judgeclean4a" fix "Judge clean" >/dev/null; out="$(Q run)"
assert_contains "A13 (4a): a sniff with no flag: the sniff file says so" "$(cat "$sf")" "Flags: 0 hard, 0 soft"
assert_contains "A13 (4a): a sniff with no flag: the judge still gets the file" "$(grep '^judge-sniff ' "$TQ/claude.log")" \
  "Sniff results on this commit (read with cat): $sf. Use them only"
assert_contains "A13 (4a): a sniff with no flag: merged" "$out" "MERGED fix/judgeclean4a"
rm -f "$TQ/verdict" "$TQ/judge_verdict"
# This job's hard flags come from the sniff's own output: a sniff file that can't be written still fails the job.
reset_pr; mkwt rofile4a; h="$(s12 rofile4a)"; sf="$PR_QUEUE_DIR/reviews/fix-rofile4a-$h-sniff.md"
mkdir -p "$PR_QUEUE_DIR/reviews"; printf '# Sniff of an earlier job\n' > "$sf"; chmod 444 "$sf"
echo 'Sniff: rofile4a.txt:99 is the fix | rofile4a.txt:99 | one line' > "$TQ/code_sniff"
Q add "$TMP/wt-rofile4a" fix "Read-only" >/dev/null; out="$(Q run)"; chmod 644 "$sf"
assert_contains "A4 (4a): a sniff file that can't be written: says so" "$out" \
  "   can't write the sniff to $sf; its flags still count for this job"
assert_contains "A4 (4a): a sniff file that can't be written: the hard flag fails the job" "$out" \
  "FAILED fix/rofile4a: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert "A4 (4a): a sniff file that can't be written: no e2e" test ! -s "$TQ/npm.log"
# A cut-off block (its Sniffed lines, no Flags: line) wasn't sniffed to the end: the claim is sniffed again.
reset_pr; mkwt cut4a; h="$(s12 cut4a)"; sf="$PR_QUEUE_DIR/reviews/fix-cut4a-$h-sniff.md"
{ printf '## Requests of before (sniff.sh at x)\n\n### The code review: x.md\n\nSniffed 1: cut4a.txt:1 done before | cut4a.txt:1 | x\n\n### Flags\n\nFlags: 0 hard, 0 soft\n\n'
  printf '## Requests of then (sniff.sh at x)\n\n### The code review: x.md\n\nSniffed 1: cut4a.txt:99 is the fix | cut4a.txt:99 | one line\n'; } > "$sf"
echo 'Sniff: cut4a.txt:99 is the fix | cut4a.txt:99 | one line' > "$TQ/code_sniff"
Q add "$TMP/wt-cut4a" fix "Cut off" >/dev/null; out="$(Q run)"
assert_not_contains "A10 (4a): a cut-off block: not taken as sniffed" "$out" "already sniffed"
assert_contains "A10 (4a): a cut-off block: sniffed again" "$out" "sniffing 1 request(s) of the reviews"
assert_contains "A10 (4a): a cut-off block: its hard flag fails the job" "$out" \
  "FAILED fix/cut4a: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
# The list forms (numbered, *, +), and only <claim> | <where> in the sniff's input: a bad reference only in
# <why> is no flag. The sniff's temp folder is removed after it ran.
reset_pr; mkwt forms4a; h="$(s12 forms4a)"; sf="$PR_QUEUE_DIR/reviews/fix-forms4a-$h-sniff.md"
rm -rf "$TQ/tmp4a"; mkdir -p "$TQ/tmp4a"
printf 'the docs say Sniff: forms4a.txt:1 prose | forms4a.txt:1 | z\n1. Sniff: forms4a.txt:1 numbered | forms4a.txt:1 | gone.txt:5 is only in why\n* Sniff: forms4a.txt:1 starred | forms4a.txt:1 | a\n+ Sniff: forms4a.txt:1 plussed | forms4a.txt:1 | b\n' > "$TQ/code_sniff"
printf '__Sniff:__ forms4a.txt:1 underscored | forms4a.txt:1 | c__\n1) Sniff: forms4a.txt:1 paren | forms4a.txt:1 | d\n- Sniff: forms4a.txt:1 piped | forms4a.txt:1 | e | f, a pipe in why\n' > "$TQ/tests_sniff"
printf '  - Sniff: forms4a.txt:1 indented | forms4a.txt:1 | g\n**Sniff**: forms4a.txt:1 bold label | forms4a.txt:1 | h\nSniff: forms4a.txt:1 glob | forms4a.txt:1 | matches *\nSniff: forms4a.txt:1 two parts | forms4a.txt:1\nSniff: forms4a.txt:1 no why | forms4a.txt:1 |\n' >> "$TQ/tests_sniff"
printf 'max_sniff_requests=6\n' > "$TMP/limit6.conf"
Q add "$TMP/wt-forms4a" fix "Forms" >/dev/null; out="$(SNIFF_CONFIG="$TMP/limit6.conf" TMPDIR="$TQ/tmp4a" Q run)"
assert_contains "A3 (4a): a numbered Sniff: line is sniffed" "$(cat "$sf")" "Sniffed 1: forms4a.txt:1 numbered | forms4a.txt:1 | gone.txt:5 is only in why"
assert_contains "A3 (4a): a * Sniff: line is sniffed" "$(cat "$sf")" "Sniffed 2: forms4a.txt:1 starred | forms4a.txt:1 | a"
assert_contains "A3 (4a): a + Sniff: line is sniffed" "$(cat "$sf")" "Sniffed 3: forms4a.txt:1 plussed | forms4a.txt:1 | b"
assert_contains "A3 (4a): a __Sniff:__ line is sniffed, its emphasis dropped" "$(cat "$sf")" "Sniffed 4: forms4a.txt:1 underscored | forms4a.txt:1 | c
"
assert_contains "A3 (4a): a 1) Sniff: line is sniffed" "$(cat "$sf")" "Sniffed 5: forms4a.txt:1 paren | forms4a.txt:1 | d"
assert_contains "A9 (4a): a | in <why> stays in it" "$(cat "$sf")" "Sniffed 6: forms4a.txt:1 piped | forms4a.txt:1 | e | f, a pipe in why
"
assert_contains "A2 (4a): <why> isn't sniffed: no flag for its reference" "$(cat "$sf")" "Flags: 0 hard, 0 soft"
assert_not_contains "A3 (4a): a Sniff: in the middle of a line isn't a request" "$(cat "$sf")" "prose"
assert_contains "A3 (4a): an indented Sniff: line is sniffed" "$(cat "$sf")" "Sniffed 7: forms4a.txt:1 indented | forms4a.txt:1 | g"
assert_contains "A3 (4a): a **Sniff**: line is sniffed" "$(cat "$sf")" "Sniffed 8: forms4a.txt:1 bold label | forms4a.txt:1 | h"
assert_contains "A3 (4a): a line without emphasis keeps its last *" "$(cat "$sf")" "Sniffed 9: forms4a.txt:1 glob | forms4a.txt:1 | matches *"
assert_contains "A9 (4a): two parts are refused" "$out" "   sniff: $(revfile forms4a tests.md): Sniff line 7 refused: give <claim> | <where> | <why>"
assert_contains "A9 (4a): an empty <why> is refused" "$out" "   sniff: $(revfile forms4a tests.md): Sniff line 8 refused: give <claim> | <where> | <why>"
assert_contains "A2 (4a): <why> isn't sniffed: merged" "$out" "MERGED fix/forms4a"
assert "A17 (4a): the sniff's temp folder is removed" test -z "$(ls -A "$TQ/tmp4a")"
# The fallbacks: no temp folder, the Sniff: lines can't be read (python3 fails), sniff.sh fails with no reason.
# Each only adds a note, and the job goes on.
mkdir -p "$TQ/failtmp" "$TQ/failpy"; REAL_MKTEMP="$(command -v mktemp)"; REAL_PY="$(command -v python3)"
# failtmp/mktemp fails for a folder that pr-queue.sh itself asks for (the sniff's), not review.sh's; failpy/python3
# fails for a program read from stdin (sniff_parse's), as a python3 that is killed would.
cat > "$TQ/failtmp/mktemp" <<EOS
#!/usr/bin/env bash
if [ "\$1" = -d ] && tr '\\0' ' ' < /proc/\$PPID/cmdline | grep -q 'pr-queue\.sh'; then exit 1; fi
exec "$REAL_MKTEMP" "\$@"
EOS
cat > "$TQ/failpy/python3" <<EOS
#!/usr/bin/env bash
if [ "\$1" = -I ] && [ "\$2" = - ]; then exit 1; fi
exec "$REAL_PY" "\$@"
EOS
chmod +x "$TQ/failtmp/mktemp" "$TQ/failpy/python3"
for c in notmp nopy; do
  reset_pr; mkwt "$c"; echo "Sniff: $c.txt:99 is the fix | $c.txt:99 | one line" > "$TQ/code_sniff"
  if [ "$c" = notmp ]; then bin="$TQ/failtmp"; want="   the sniff didn't run: can't create a temp folder"
  else bin="$TQ/failpy"; want="   the sniff didn't run: can't read the reviews' Sniff: lines"; fi
  Q add "$TMP/wt-$c" fix "Fallback $c" >/dev/null; out="$(PATH="$bin:$PATH" Q run)"
  assert_contains "A17 (4a): $c: the note" "$out" "$want"
  assert_not_contains "A17 (4a): $c: no sniff run" "$out" "sniffing"
  assert_contains "A17 (4a): $c: the job goes on" "$out" "MERGED fix/$c"
done
reset_pr; mkwt exit3; echo 'Sniff: exit3.txt:99 is the fix | exit3.txt:99 | one line' > "$TQ/code_sniff"
rm -rf "$TMP/qcopy"; mkdir -p "$TMP/qcopy"; cp -r "$ROOT/scripts/queue" "$TMP/qcopy/"; cp "$ROOT/scripts/capped.sh" "$TMP/qcopy/"
printf '#!/usr/bin/env bash\nexit 3\n' > "$TMP/qcopy/queue/sniff.sh"
Q add "$TMP/wt-exit3" fix "Exit 3" >/dev/null
out="$(PATH="$TQ/bin:$PATH" bash "$TMP/qcopy/queue/pr-queue.sh" run </dev/null 2>&1)"
assert_contains "A17 (4a): a sniff.sh that fails with no reason: the exit code" "$out" "   the sniff didn't run: sniff.sh exited 3"
assert_contains "A17 (4a): a sniff.sh that fails with no reason: the job goes on" "$out" "MERGED fix/exit3"
# The options reach sniff.sh: the reviewed commit and the worktree (a stub that logs them). And a TERM to the
# runner's process group while sniff.sh runs stops it and removes the sniff's temp folder.
cat > "$TMP/qcopy/queue/sniff.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$TQ/sniff.args"; dirname "$1" > "$TQ/sniff.dir"
if [ -f "$TQ/sniff_hang" ]; then touch "$TQ/sniff.started"; sleep 30; fi
echo "Flags: 0 hard, 0 soft"
EOS
reset_pr; mkwt opts4a; echo 'Sniff: opts4a.txt:1 says opts4a | opts4a.txt:1 | check it' > "$TQ/code_sniff"
full="$(git -C "$TMP/wt-opts4a" rev-parse HEAD)"
Q add "$TMP/wt-opts4a" fix "Options" >/dev/null
out="$(PATH="$TQ/bin:$PATH" bash "$TMP/qcopy/queue/pr-queue.sh" run </dev/null 2>&1)"
assert_contains "A2 (4a): sniff.sh gets the reviewed commit" "$(cat "$TQ/sniff.args")" "--commit
$full"
assert_contains "A2 (4a): sniff.sh gets the worktree" "$(cat "$TQ/sniff.args")" "--repo
$TMP/wt-opts4a"
assert_contains "A2 (4a): the options: merged" "$out" "MERGED fix/opts4a"
reset_pr; mkwt stopsniff4a; echo 'Sniff: stopsniff4a.txt:1 x | stopsniff4a.txt:1 | y' > "$TQ/code_sniff"
rm -rf "$TQ/tmps" "$TQ/sniff.started" "$TQ/sniff.dir"; mkdir -p "$TQ/tmps"; touch "$TQ/sniff_hang"
Q add "$TMP/wt-stopsniff4a" fix "Stop sniff" >/dev/null
PATH="$TQ/bin:$PATH" TMPDIR="$TQ/tmps" python3 -I -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
  bash "$TMP/qcopy/queue/pr-queue.sh" run </dev/null >/dev/null 2>&1 &
rpid=$!
for _ in $(seq 300); do [ -e "$TQ/sniff.started" ] && break; sleep 0.1; done
assert "A17 (4a): stop: sniff.sh was running" test -e "$TQ/sniff.started"
assert "A17 (4a): stop: in the sniff's temp folder" test -d "$(cat "$TQ/sniff.dir")"
t0=$SECONDS; kill -TERM -- "-$rpid"; { wait "$rpid"; } 2>/dev/null
for _ in $(seq 100); do [ -z "$(ls -A "$TQ/tmps")" ] && flock -n "$RQ/run.lock" true && break; sleep 0.1; done
assert "A17 (4a): stop: the sniff's temp folder is removed" test ! -e "$(cat "$TQ/sniff.dir")"
assert "A17 (4a): stop: no temp files left" test -z "$(ls -A "$TQ/tmps")"
assert "A17 (4a): stop: at once, not after the sniff's 30 s" test $((SECONDS - t0)) -lt 10
assert "A17 (4a): stop: the job stayed in running/" test -n "$(find "$RQ/running" -name '*stopsniff4a.job')"
rm -f "$TQ/sniff_hang" "$RQ"/running/*
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/qcopy/queue/sniff.sh"   # no output, no Flags: line
reset_pr; mkwt noflags4a; echo 'Sniff: noflags4a.txt:1 x | noflags4a.txt:1 | y' > "$TQ/code_sniff"
Q add "$TMP/wt-noflags4a" fix "No flags line" >/dev/null
out="$(PATH="$TQ/bin:$PATH" bash "$TMP/qcopy/queue/pr-queue.sh" run </dev/null 2>&1)"
assert_contains "A6 (4a): no Flags: line: counted as none" "$out" \
  "   the sniff of the reviews' requests has 0 soft flag(s) (sniff: $PR_QUEUE_DIR/reviews/fix-noflags4a-"
assert_not_contains "A6 (4a): no Flags: line: no shell error" "$out" "expected"
assert_contains "A6 (4a): no Flags: line: merged" "$out" "MERGED fix/noflags4a"
rm -rf "$TMP/qcopy"
# Soft flags only: the job goes on, with one line in the log; a re-queue of the commit (sniffed already) goes on too.
reset_pr; mkwt softagain; echo fail > "$TQ/checks_seq"
echo 'Sniff: ran the e2e suite again | the PR body | no run is shown' > "$TQ/code_sniff"
Q add "$TMP/wt-softagain" fix "Soft again" >/dev/null; out="$(Q run)"
assert_contains "A6 (4a): soft only: the job goes on (to the checks)" "$out" "FAILED fix/softagain: checks failed"
rm -f "$TQ/checks_seq"; Q add "$TMP/wt-softagain" fix "Soft again" >/dev/null; out="$(Q run)"
assert_contains "A6 (4a): a re-queue of a soft-only commit: already sniffed" "$out" "sniff: ran the e2e suite again: already sniffed at"
assert_not_contains "A6 (4a): a re-queue of a soft-only commit: no hard flags" "$out" "hard flag"
assert_contains "A6 (4a): a re-queue of a soft-only commit merges" "$out" "MERGED fix/softagain"
reset_pr; mkwt sniffsoft
echo 'Sniff: ran the e2e suite | the PR body | no run is shown' > "$TQ/code_sniff"
h="$(s12 sniffsoft)"; sf="$PR_QUEUE_DIR/reviews/fix-sniffsoft-$h-sniff.md"
Q add "$TMP/wt-sniffsoft" fix "Sniff soft" >/dev/null; out="$(Q run)"
assert_contains "A6 (4a): soft flags only: merged" "$out" "MERGED fix/sniffsoft"
assert_contains "A6 (4a): the log notes the soft flag" "$(cat "$RQ/logs/fix/sniffsoft.log")" \
  "the sniff of the reviews' requests has 1 soft flag(s) (sniff: $sf)"
assert_contains "A6 (4a): the soft flag in the sniff file" "$(cat "$sf")" "soft run that didn't happen (line 1): ran the e2e suite"
# A sniff that didn't run (here: inside a sniff session, SNIFF_IN_SESSION=1) only adds a note.
reset_pr; mkwt nested4a
echo 'Sniff: nested4a.txt:99 is the fix | nested4a.txt:99 | one line' > "$TQ/code_sniff"
Q add "$TMP/wt-nested4a" fix "Nested" >/dev/null; out="$(SNIFF_IN_SESSION=1 Q run)"
assert_contains "A17 (4a): exit 4 only adds a note" "$out" "   the sniff didn't run: a sniff doesn't start another sniff"
assert_contains "A17 (4a): exit 4: the job goes on" "$out" "MERGED fix/nested4a"
assert "A17 (4a): exit 4: no sniff file"          test -z "$(sniffs_of nested4a)"
# The limit per review, from SNIFF_CONFIG: the code review's third line is refused; the test review's malformed
# line is refused and doesn't count, so both its others run.
reset_pr; mkwt limit4a; printf 'echo noise\nmax_sniff_requests=2\n' > "$TMP/limit2.conf"   # its output isn't read as the value
printf 'Sniff: limit4a.txt:1 one | limit4a.txt:1 | a\nSniff: limit4a.txt:1 two | limit4a.txt:1 | b\nSniff: limit4a.txt:1 three | limit4a.txt:1 | c\n' > "$TQ/code_sniff"
printf 'Sniff: only a claim\nSniff: limit4a.txt:1 four | limit4a.txt:1 | d\nSniff: limit4a.txt:1 five | | e\nSniff: limit4a.txt:1 six | limit4a.txt:1 | f\n' > "$TQ/tests_sniff"
h="$(s12 limit4a)"; echo fail > "$TQ/checks_seq"; Q add "$TMP/wt-limit4a" fix "Limit" >/dev/null; out="$(SNIFF_CONFIG="$TMP/limit2.conf" Q run)"
sf="$(sniffs_of limit4a)"
assert_contains "A7 (4a): the third line is refused" "$out" \
  "sniff: $(revfile limit4a medium-notests.md): Sniff line 3 refused: over the limit of 2 per session"
assert_contains "A7 (4a): the first two run" "$(cat "$sf")" "Sniffed 1: limit4a.txt:1 one | limit4a.txt:1 | a
Sniffed 2: limit4a.txt:1 two | limit4a.txt:1 | b
Refused (Sniff line 3): limit4a.txt:1 three | limit4a.txt:1 | c — over the limit of 2 per session"
assert_contains "A9 (4a): the sniff file lists the refused line" "$(cat "$sf")" \
  "Refused (Sniff line 1): only a claim — give <claim> | <where> | <why>"
assert_contains "A9 (4a): a line with only a claim is refused" "$out" \
  "sniff: $(revfile limit4a tests.md): Sniff line 1 refused: give <claim> | <where> | <why>"
assert_contains "A9 (4a): an empty part is refused" "$out" "Sniff line 3 refused: give <claim> | <where> | <why>"
assert_contains "A7 (4a): two well-formed lines of a review: both run" "$(cat "$sf")" "Sniffed 3: limit4a.txt:1 four | limit4a.txt:1 | d"
assert_contains "A7 (4a): the refused lines don't count" "$(cat "$sf")" "Sniffed 4: limit4a.txt:1 six | limit4a.txt:1 | f"
assert_not_contains "A7 (4a): the test review's lines aren't over the limit" "$out" "Sniff line 4 refused"
assert_contains "A7 (4a): the input: one line per request" "$(cat "$sf")" "Flags: 0 hard, 0 soft"
assert_contains "A7 (4a): the job goes on (to the checks)" "$out" "FAILED fix/limit4a: checks failed"
# A re-queue of the commit: its already-sniffed lines still count toward the limit, so line 3 stays refused.
rm -f "$TQ/checks_seq"; Q add "$TMP/wt-limit4a" fix "Limit" >/dev/null; out="$(SNIFF_CONFIG="$TMP/limit2.conf" Q run)"
assert_contains "A7 (4a): a re-queue: the lines already sniffed" "$out" "sniff: limit4a.txt:1 two: already sniffed at"
assert_contains "A7 (4a): a re-queue: they count, so line 3 is still refused" "$out" \
  "sniff: $(revfile limit4a medium-notests.md): Sniff line 3 refused: over the limit of 2 per session"
assert_not_contains "A7 (4a): a re-queue: nothing sniffed" "$out" "sniffing"
assert_contains "A7 (4a): merged"                 "$out" "MERGED fix/limit4a"
assert "A7 (4a): the committed limit is 3"        grep -qx 'max_sniff_requests=3' "$ROOT/scripts/queue/sniff.conf"
reset_pr; mkwt zero4a; printf 'max_sniff_requests=0\n' > "$TMP/limit0.conf"
echo 'Sniff: zero4a.txt:99 one | zero4a.txt:1 | a' > "$TQ/code_sniff"
Q add "$TMP/wt-zero4a" fix "Zero" >/dev/null; out="$(SNIFF_CONFIG="$TMP/limit0.conf" Q run)"
assert_contains "A7 (4a): a limit of 0 refuses every line" "$out" "Sniff line 1 refused: over the limit of 0 per session"
assert "A7 (4a): a limit of 0: no sniff file"    test -z "$(sniffs_of zero4a)"
assert_not_contains "A7 (4a): a limit of 0: nothing to sniff is no error" "$out" "can't read the reviews' Sniff: lines"
assert_contains "A7 (4a): a limit of 0: merged"  "$out" "MERGED fix/zero4a"
# A missing or invalid limit: no line runs, the log says why, the job goes on.
for c in nokey bad trail; do
  reset_pr; mkwt "conf$c"
  case "$c" in
    nokey) echo 'max_diff_lines=1' > "$TMP/conf-$c.conf" ;;
    bad) echo 'max_sniff_requests=x' > "$TMP/conf-$c.conf" ;;
    trail) echo 'max_sniff_requests=3x' > "$TMP/conf-$c.conf" ;;
  esac
  echo "Sniff: conf$c.txt:99 is the fix | conf$c.txt:99 | one line" > "$TQ/code_sniff"
  Q add "$TMP/wt-conf$c" fix "Conf $c" >/dev/null; out="$(max_sniff_requests=3 SNIFF_CONFIG="$TMP/conf-$c.conf" Q run)"  # only the file's value counts
  assert_contains "A8 (4a): $c: the log names the key and the file" "$(cat "$RQ/logs/fix/conf$c.log")" \
    "sniff: no valid max_sniff_requests (a whole number of 0 or more) in $TMP/conf-$c.conf: the reviews' Sniff lines are not run"
  assert_not_contains "A8 (4a): $c: no sniff run" "$out" "sniffing"
  assert "A8 (4a): $c: no sniff file"            test -z "$(sniffs_of "conf$c")"
  assert_contains "A8 (4a): $c: merged"          "$out" "MERGED fix/conf$c"
done
# An invalid limit and no Sniff: line: no note (nothing to refuse). A review that needs changes, judged ready,
# with no sniff file: the judge gets none.
reset_pr; mkwt confnone; echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
Q add "$TMP/wt-confnone" fix "Conf none" >/dev/null; out="$(SNIFF_CONFIG="$TMP/conf-bad.conf" Q run)"
assert_not_contains "A1 (4a): no Sniff: line: no note about the limit" "$out" "max_sniff_requests"
assert "A13 (4a): no sniff file: the judge gets none" test -z "$(grep '^judge-sniff ' "$TQ/claude.log")"
assert_contains "A13 (4a): no sniff file: the judge ran, and the job merged" "$out" "MERGED fix/confnone"
rm -f "$TQ/verdict" "$TQ/judge_verdict"
# The same claim (whitespace aside) is sniffed once per commit: again in the same job, in a re-queue of the
# commit (its reviews cached as ready print it again), and once more at a new commit.
reset_pr; mkwt again4a; echo fail > "$TQ/checks_seq"
echo 'Sniff: again4a.txt:1   says  again4a | again4a.txt:1 | check it' > "$TQ/code_sniff"  # sniffed with its spaces
echo 'Sniff: again4a.txt:1 says again4a | elsewhere | twice' > "$TQ/tests_sniff"
Q add "$TMP/wt-again4a" fix "Again" >/dev/null; out="$(Q run)"
short="$(git -C "$TMP/wt-again4a" rev-parse --short HEAD)"; sf="$(sniffs_of again4a)"
assert_contains "A10 (4a): the same claim in one job: already sniffed" "$out" "sniff: again4a.txt:1 says again4a: already sniffed at $short"
assert_contains "A10 (4a): listed as such" "$(cat "$sf")" "Already sniffed (Sniff line 1): again4a.txt:1 says again4a | elsewhere | twice — at $short"
assert_contains "A10 (4a): the first one sniffed as written" "$(cat "$sf")" "Sniffed 1: again4a.txt:1   says  again4a | again4a.txt:1 | check it"
assert_contains "A10 (4a): the first run failed at the checks" "$out" "FAILED fix/again4a: checks failed"
echo fail > "$TQ/checks_seq"; : > "$TQ/claude.log"
Q add "$TMP/wt-again4a" fix "Again" >/dev/null; out="$(Q run)"
assert_contains "A10 (4a): a re-queue: the review is cached" "$out" "review: already reviewed as ready"
assert_contains "A10 (4a): a re-queue: already sniffed" "$out" "sniff: again4a.txt:1 says again4a: already sniffed at $short"
assert_not_contains "A10 (4a): a re-queue: no sniff run" "$out" "sniffing"
assert "A10 (4a): the request is listed once (its spaces read back as one)" test "$(grep -c '^Sniffed [0-9]*: again4a' "$sf")" = 1
reset_pr; echo again > "$TMP/wt-again4a/again4a.txt"; git -C "$TMP/wt-again4a" commit -qam "again"
echo 'Sniff: again4a.txt:1 says again4a | again4a.txt:1 | check it' > "$TQ/code_sniff"
h="$(s12 again4a)"; Q add "$TMP/wt-again4a" fix "Again" >/dev/null; out="$(Q run)"
sf2="$(sniffs_of again4a "$h")"
assert "A10 (4a): a new commit has its own sniff file" test -n "$sf2" -a "$sf2" != "$sf"
assert_contains "A10 (4a): sniffed again there" "$(cat "$sf2")" "Sniffed 1: again4a.txt:1 says again4a | again4a.txt:1 | check it"
assert_contains "A6 (4a): no flags: the sniff file says so" "$(cat "$sf2")" "Flags: 0 hard, 0 soft"
assert_contains "A6 (4a): no flags: merged" "$out" "MERGED fix/again4a"

# --- the findings' file references (sniff.sh --findings), before the judge: marked in the sniff file, fail nothing ---
# base12: origin's main, 12 characters: the base of a branch that mkwt just made.
base12() { git --git-dir="$TMP/origin.git" rev-parse --short=12 main; }
# A code review that needs changes cites a line past the end of the job's one-line file; the judge is ready.
reset_pr; mkwt refs4b; h="$(s12 refs4b)"; b="$(base12)"; full="$(git -C "$TMP/wt-refs4b" rev-parse HEAD)"
short="$(git -C "$TMP/wt-refs4b" rev-parse --short HEAD)"; sf="$PR_QUEUE_DIR/reviews/fix-refs4b-$h-sniff.md"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo 'important: refs4b.txt:500: broken' > "$TQ/code_sniff"
rm -rf "$TQ/tmp4b"; mkdir -p "$TQ/tmp4b"
Q add "$TMP/wt-refs4b" fix "Refs" >/dev/null; out="$(TMPDIR="$TQ/tmp4b" Q run)"
assert_contains "A7 (4b): the sniff file has a block for the code review" "$(cat "$sf")" \
  "## References of the findings in $(revfile refs4b medium-notests.md) (sniff.sh --findings at $full)

soft missing reference (line 4): refs4b.txt:500 — reference not found: refs4b.txt:500, but refs4b.txt has 1 lines at $h and isn't at the base $b"
assert_contains "A7 (4b): the mark names the reference" "$(cat "$sf")" "refs4b.txt:500 — reference not found:"
assert "A7 (4b): a new sniff file gets 4a's title" test "$(head -1 "$sf")" = "# Sniff of the reviews' requests: fix/refs4b at $full"
assert_contains "A7 (4b): the log line" "$(cat "$RQ/logs/fix/refs4b.log")" \
  "   1 reference(s) in the findings of $(revfile refs4b medium-notests.md) not found at $short (sniff: $sf)"
assert "A7 (4b): the judge gets the sniff file, with 4a's line" test "$(grep '^judge-sniff ' "$TQ/claude.log")" = \
  "judge-sniff - Sniff results on this commit (read with cat): $sf. Use them only for the findings they concern."
assert_contains "A7 (4b): the job goes on: merged" "$out" "MERGED fix/refs4b"
assert "A7 (4b): no temp files left" test -z "$(ls -A "$TQ/tmp4b")"
assert "A8 (4b): the references block has no Flags: line" test "$(grep -c '^Flags: ' "$sf")" = 0
assert_not_contains "A8 (4b): a mark is no hard flag" "$out" "hard flag"
refs_events="$(ev fix/refs4b 'names()')"
# The same run with no bad reference: the review's only reference (the stub's a.txt:1) is valid, and no Sniff: line.
reset_pr; mkwt refsok4b; echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
Q add "$TMP/wt-refsok4b" fix "Refs ok" >/dev/null; out="$(Q run)"
assert "A12 (4b): only valid references: no sniff file" test -z "$(sniffs_of refsok4b)"
assert "A12 (4b): only valid references: the judge gets no sniff file" test -z "$(grep '^judge-sniff ' "$TQ/claude.log")"
assert_contains "A12 (4b): only valid references: the judge ran" "$(judge_line)" "Reviews to judge (read each with cat): $PR_QUEUE_DIR/reviews/fix-refsok4b-"
assert_not_contains "A12 (4b): only valid references: no log line" "$(cat "$RQ/logs/fix/refsok4b.log")" "reference"
assert_contains "A12 (4b): only valid references: merged" "$out" "MERGED fix/refsok4b"
assert "A15 (4b): a mark adds no event" test "$refs_events" = "$(ev fix/refsok4b 'names()')"
assert_contains "A15 (4b): the events of a judged, merged job" "$refs_events" "review_finished review_started review_finished e2e_waiting"
# A 4a Sniff: request with a hard flag and a marked finding: only the sniff's hard flag counts.
reset_pr; mkwt hard4b; h="$(s12 hard4b)"; sf="$PR_QUEUE_DIR/reviews/fix-hard4b-$h-sniff.md"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
printf 'Sniff: hard4b.txt:99 is the fix | hard4b.txt:99 | one line\nimportant: hard4b.txt:77: broken\n' > "$TQ/code_sniff"
Q add "$TMP/wt-hard4b" fix "Hard" >/dev/null; out="$(Q run)"
assert_contains "A8 (4b): the 4a block, then the references block" "$(cat "$sf")" \
  "Flags: 1 hard, 0 soft

## References of the findings in $(revfile hard4b medium-notests.md)"
assert_contains "A8 (4b): the finding is marked" "$(cat "$sf")" "(line 5): hard4b.txt:77 — reference not found:"
assert_not_contains "A8 (4b): the Sniff: request isn't marked" "$(sed -n '/^## References of/,$p' "$sf")" "hard4b.txt:99"
assert_contains "A8 (4b): the failure counts the sniff's hard flag only" "$out" \
  "FAILED fix/hard4b: the sniff of the reviews' requests has 1 hard flag(s) (sniff: $sf)"
assert_contains "A8 (4b): job_failed review/sniff" "$(ev fix/hard4b 'failed()')" "review/sniff"
# A cut-off "## Requests of" block, then a references block this queue writes: the claim is still sniffed again.
reset_pr; mkwt cut4b; h="$(s12 cut4b)"; sf="$PR_QUEUE_DIR/reviews/fix-cut4b-$h-sniff.md"
mkdir -p "$PR_QUEUE_DIR/reviews"
printf '## Requests of then (sniff.sh at x)\n\n### The code review: x.md\n\nSniffed 1: cut4b.txt:1 says cut4b | cut4b.txt:1 | x\n' > "$sf"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo 'important: cut4b.txt:9: broken' > "$TQ/code_sniff"
echo fail > "$TQ/checks_seq"; Q add "$TMP/wt-cut4b" fix "Cut" >/dev/null; out="$(Q run)"
assert_contains "A8 (4b): the references block follows the cut-off one" "$(cat "$sf")" "Sniffed 1: cut4b.txt:1 says cut4b | cut4b.txt:1 | x
## References of the findings in"
assert_contains "A8 (4b): the first run fails at the checks" "$out" "FAILED fix/cut4b: checks failed"
rm -f "$TQ/checks_seq"; echo 'Sniff: cut4b.txt:1 says cut4b | cut4b.txt:1 | x' > "$TQ/code_sniff"
Q add "$TMP/wt-cut4b" fix "Cut" >/dev/null; out="$(Q run)"
assert_not_contains "A8 (4b): the cut-off block isn't taken as sniffed" "$out" "already sniffed"
assert_contains "A8 (4b): the claim is sniffed again" "$out" "sniffing 1 request(s) of the reviews"
assert_contains "A8 (4b): and the job merges" "$out" "MERGED fix/cut4b"
# The check is at the reviewed commit: a file that the merge of main brought in (not on the branch's commit).
reset_pr; mkwt at4b; advance main4b.txt main
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo 'important: main4b.txt:1: broken' > "$TQ/code_sniff"
Q add "$TMP/wt-at4b" fix "At" >/dev/null; out="$(Q run)"
assert_contains "A9 (4b): main was merged in" "$out" "merged origin/main"
assert "A9 (4b): a reference from the merged main isn't marked" test -z "$(sniffs_of at4b)"
assert_not_contains "A9 (4b): no log line" "$out" "reference(s) in the findings"
assert_contains "A9 (4b): merged" "$out" "MERGED fix/at4b"
# Both reviews need changes: each one's marks under its own file, the code review's first.
reset_pr; mkwt tests4b; h="$(s12 tests4b)"; b="$(base12)"; full="$(git -C "$TMP/wt-tests4b" rev-parse HEAD)"
sf="$PR_QUEUE_DIR/reviews/fix-tests4b-$h-sniff.md"
echo "needs changes" > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; echo ready > "$TQ/judge_verdict"
printf 'important: tests4b.txt:2: broken\nminor: gone4b.sh is gone\n' > "$TQ/code_sniff"; echo '1. [must-fix] [mutation] gone4b.txt:3: x' > "$TQ/tests_sniff"
Q add "$TMP/wt-tests4b" fix "Tests" >/dev/null; out="$(Q run)"
assert_contains "A10 (4b): the code review's block" "$(cat "$sf")" "## References of the findings in $(revfile tests4b medium-notests.md) (sniff.sh --findings at $full)

soft missing reference (line 4): tests4b.txt:2 — reference not found: tests4b.txt:2, but tests4b.txt has 1 lines at $h and isn't at the base $b
soft missing reference (line 5): gone4b.sh — reference not found: gone4b.sh isn't in the tree at $h or at the base $b

## References of the findings in $(revfile tests4b tests.md)"
assert_contains "A10 (4b): the test review's block, with its mark" "$(cat "$sf")" "## References of the findings in $(revfile tests4b tests.md) (sniff.sh --findings at $full)

soft missing reference (line 4): gone4b.txt:3 — reference not found: gone4b.txt isn't in the tree at $h or at the base $b"
assert_contains "A10 (4b): the code review's log line counts its two marks" "$out" "   2 reference(s) in the findings of $(revfile tests4b medium-notests.md) not found at"
assert_contains "A10 (4b): the test review's log line" "$out" "   1 reference(s) in the findings of $(revfile tests4b tests.md) not found at"
assert_contains "A10 (4b): merged" "$out" "MERGED fix/tests4b"
rm -f "$TQ/tests_verdict"
# Nothing runs without a judge: every review ready, or PR_QUEUE_JUDGE=0.
for c in ready nojudge; do
  reset_pr; mkwt "none4b$c"; echo "important: none4b$c.txt:500: broken" > "$TQ/code_sniff"; jz=1
  if [ "$c" = nojudge ]; then echo "needs changes" > "$TQ/verdict"; jz=0; fi
  Q add "$TMP/wt-none4b$c" fix "None $c" >/dev/null; out="$(PR_QUEUE_JUDGE=$jz Q run)"
  assert "A11 (4b): $c: no sniff file" test -z "$(sniffs_of "none4b$c")"
  assert_not_contains "A11 (4b): $c: no references block" "$(cat "$PR_QUEUE_DIR"/reviews/*-sniff.md)" "fix-none4b$c-"
  assert_not_contains "A11 (4b): $c: no log line" "$(cat "$RQ/logs/fix/none4b$c.log")" "reference(s) in the findings"
  assert "A11 (4b): $c: no judge" test -z "$(judge_line)"
done
assert_contains "A11 (4b): every review ready: merged" "$(cat "$RQ/results.log")" "MERGED fix/none4bready"
assert_contains "A11 (4b): PR_QUEUE_JUDGE=0: the review's failure" "$out" "FAILED fix/none4bnojudge: the review found changes to make"
# A check that didn't run (inside a sniff session, SNIFF_IN_SESSION=1) only adds a log line: the judge runs.
reset_pr; mkwt nested4b; h="$(s12 nested4b)"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo 'important: nested4b.txt:500: broken' > "$TQ/code_sniff"
Q add "$TMP/wt-nested4b" fix "Nested" >/dev/null; out="$(SNIFF_IN_SESSION=1 Q run)"
assert_contains "A13 (4b): the check didn't run: says why" "$out" \
  "   the reference check of $(revfile nested4b medium-notests.md) didn't run: a sniff doesn't start another sniff"
assert "A13 (4b): the check didn't run: the judge ran" test -n "$(judge_line)"
assert "A13 (4b): the check didn't run: no sniff file" test -z "$(sniffs_of nested4b)"
assert_contains "A13 (4b): the check didn't run: merged" "$out" "MERGED fix/nested4b"
# A sniff file that can't be written: says so, and the judge still runs, with the file.
reset_pr; mkwt ro4b; h="$(s12 ro4b)"; sf="$PR_QUEUE_DIR/reviews/fix-ro4b-$h-sniff.md"
mkdir -p "$PR_QUEUE_DIR/reviews"; printf '# Sniff of an earlier job\n' > "$sf"; chmod 444 "$sf"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo 'important: ro4b.txt:500: broken' > "$TQ/code_sniff"
Q add "$TMP/wt-ro4b" fix "Read-only" >/dev/null; out="$(Q run)"; chmod 644 "$sf"
assert_contains "A13 (4b): a sniff file that can't be written: says so" "$out" "   can't write the reference check to $sf"
assert "A13 (4b): a sniff file that can't be written: unchanged" test "$(cat "$sf")" = "# Sniff of an earlier job"
assert_contains "A13 (4b): a sniff file that can't be written: the judge ran, with it" "$(grep '^judge-sniff ' "$TQ/claude.log")" \
  "Sniff results on this commit (read with cat): $sf. Use them only"
assert_contains "A13 (4b): a sniff file that can't be written: merged" "$out" "MERGED fix/ro4b"
# No temp folder for the check: only a log line for each review (4a's sniff says so too), and the judge runs.
reset_pr; mkwt notmp4b; h="$(s12 notmp4b)"
echo "needs changes" > "$TQ/verdict"; echo "needs changes" > "$TQ/tests_verdict"; echo ready > "$TQ/judge_verdict"
echo 'important: notmp4b.txt:500: broken' > "$TQ/code_sniff"
Q add "$TMP/wt-notmp4b" fix "No tmp" >/dev/null; out="$(PATH="$TQ/failtmp:$PATH" Q run)"
assert_contains "the check without a temp folder: says so" "$out" \
  "   the reference check of $(revfile notmp4b medium-notests.md) didn't run: can't create a temp folder"
assert_contains "the check without a temp folder: the next review is still checked, and says so" "$out" \
  "   the reference check of $(revfile notmp4b tests.md) didn't run: can't create a temp folder"
assert "the check without a temp folder: the judge ran" test -n "$(judge_line)"
assert_contains "the check without a temp folder: merged" "$out" "MERGED fix/notmp4b"
rm -f "$TQ/tests_verdict"
# Through a stub sniff.sh (it logs its arguments, and does what $TQ/findings_do says): the options arrive; exit 1
# with only a Flags: line is no mark; any exit code above 1 is a check that didn't run; a TERM to the runner's
# process group while it runs removes its temp folder.
rm -rf "$TMP/qcopy4b"; mkdir -p "$TMP/qcopy4b"; cp -r "$ROOT/scripts/queue" "$TMP/qcopy4b/"; cp "$ROOT/scripts/capped.sh" "$TMP/qcopy4b/"
cat > "$TMP/qcopy4b/queue/sniff.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$@" >> "$TQ/findings.args"
if [ -f "$TQ/findings_hang" ]; then dirname "$(readlink "/proc/$$/fd/1")" > "$TQ/findings.dir"; touch "$TQ/findings.started"; sleep 30; fi
case "$(cat "$TQ/findings_do" 2>/dev/null)" in
  flagsonly) echo "Flags: 0 hard, 0 soft"; exit 1 ;;
  exit*) exit "$(sed 's/^exit//' "$TQ/findings_do")" ;;
  *) echo "soft missing reference (line 4): stub4b.txt:9 — reference not found: stub"; echo "Flags: 0 hard, 1 soft"; exit 1 ;;
esac
EOS
QC() { PATH="$TQ/bin:$PATH" bash "$TMP/qcopy4b/queue/pr-queue.sh" "$@" </dev/null 2>&1; }
for c in marks flagsonly exit2 exit3; do
  reset_pr; mkwt "stub4b$c"; h="$(s12 "stub4b$c")"; full="$(git -C "$TMP/wt-stub4b$c" rev-parse HEAD)"; sf="$PR_QUEUE_DIR/reviews/fix-stub4b$c-$h-sniff.md"
  rm -f "$TQ/findings.args"; echo "$c" > "$TQ/findings_do"; echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"
  QC add "$TMP/wt-stub4b$c" fix "Stub $c" >/dev/null; out="$(QC run)"
  case "$c" in
    marks)
      assert "the options reach sniff.sh: the review file, --findings, the worktree and the reviewed commit" \
        test "$(cat "$TQ/findings.args")" = "$(printf '%s\n' "$(revfile stub4bmarks medium-notests.md)" --findings --repo "$TMP/wt-stub4bmarks" --commit "$full")"
      assert "a stub's mark: its line, without its Flags: line" test "$(sed -n '/^## References of/,$p' "$sf")" = \
        "## References of the findings in $(revfile stub4bmarks medium-notests.md) (sniff.sh --findings at $full)

soft missing reference (line 4): stub4b.txt:9 — reference not found: stub" ;;
    flagsonly)
      assert "exit 1 with only a Flags: line: no sniff file" test -z "$(sniffs_of stub4bflagsonly)"
      assert_not_contains "exit 1 with only a Flags: line: no log line" "$out" "reference(s) in the findings" ;;
    exit*)
      assert_contains "$c with no reason: the check didn't run" "$out" \
        "   the reference check of $(revfile "stub4b$c" medium-notests.md) didn't run: sniff.sh exited ${c#exit}"
      assert "$c: no sniff file" test -z "$(sniffs_of "stub4b$c")" ;;
  esac
  assert "$c: the judge ran" test -n "$(judge_line)"
  assert_contains "$c: merged" "$out" "MERGED fix/stub4b$c"
done
reset_pr; mkwt stop4b; rm -rf "$TQ/tmps4b" "$TQ/findings.started" "$TQ/findings.dir"; mkdir -p "$TQ/tmps4b"
echo "needs changes" > "$TQ/verdict"; echo ready > "$TQ/judge_verdict"; echo marks > "$TQ/findings_do"; touch "$TQ/findings_hang"
QC add "$TMP/wt-stop4b" fix "Stop" >/dev/null
PATH="$TQ/bin:$PATH" TMPDIR="$TQ/tmps4b" python3 -I -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
  bash "$TMP/qcopy4b/queue/pr-queue.sh" run </dev/null >/dev/null 2>&1 &
rpid=$!
for _ in $(seq 300); do [ -e "$TQ/findings.started" ] && break; sleep 0.1; done
assert "stop: the check was running" test -e "$TQ/findings.started"
assert "stop: in its temp folder" test -d "$(cat "$TQ/findings.dir")"
kill -TERM -- "-$rpid"; { wait "$rpid"; } 2>/dev/null
for _ in $(seq 100); do [ -z "$(ls -A "$TQ/tmps4b")" ] && flock -n "$RQ/run.lock" true && break; sleep 0.1; done
assert "stop: the check's temp folder is removed" test ! -e "$(cat "$TQ/findings.dir")"
assert "stop: no temp files left" test -z "$(ls -A "$TQ/tmps4b")"
assert "stop: the judge didn't run" test -z "$(judge_line)"
rm -f "$TQ/findings_hang" "$TQ/findings_do" "$TQ/verdict" "$TQ/judge_verdict" "$RQ"/running/*; rm -rf "$TMP/qcopy4b"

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

# --- jobs of the old single queue move to their repos' queues ---
reset_pr; mkwt old; old_branch_job() { printf 'worktree=%s\nbranch=%s\ntype=fix\ndescription=x\nreview=\ntests=\n' "$1" "$2"; }
mkdir -p "$PR_QUEUE_DIR/queue" "$PR_QUEUE_DIR/running" "$PR_QUEUE_DIR/failed" "$PR_QUEUE_DIR/done"
old_branch_job "$TMP/wt-old" fix/old > "$PR_QUEUE_DIR/queue/1-fix-old.job"; echo body > "$PR_QUEUE_DIR/queue/1-fix-old.body"
old_branch_job "$TMP/wt-old" fix/old > "$PR_QUEUE_DIR/running/2-fix-old.job"
old_branch_job "$TMP/gone" fix/gone > "$PR_QUEUE_DIR/failed/3-fix-gone.job"
hold "$PR_QUEUE_DIR/run.lock"
out="$(Q status)"
assert_contains "old queue: kept while an old runner works on it" "$out" "a runner of the old version still works"
assert "old queue: not moved yet"            test -f "$PR_QUEUE_DIR/queue/1-fix-old.job"
release
out="$(Q status)"
assert "old queue: a job to its repo's queue" test -f "$RQ/queue/1-fix-old.job"
assert "old queue: with its body"            test -f "$RQ/queue/1-fix-old.body"
assert "old queue: an unfinished job to failed/" test -f "$RQ/failed/2-fix-old.job"
assert "old queue: an unknown repo's job kept apart" test -f "$PR_QUEUE_DIR/legacy/failed/3-fix-gone.job"
assert "old queue: its folders removed"      test ! -e "$PR_QUEUE_DIR/queue" -a ! -e "$PR_QUEUE_DIR/running"
assert_not_contains "old queue: no notice after" "$out" "old version"
rm -f "$RQ"/queue/* "$RQ/failed/2-fix-old.job"
# `add` and `run` move the old queue's jobs too: a re-queue keeps the --review of its job in the old failed/.
reset_pr; mkwt oldflags; mkdir -p "$PR_QUEUE_DIR/failed"
printf 'worktree=%s\nbranch=fix/oldflags\ntype=fix\ndescription=x\nreview=high\ntests=\n' "$TMP/wt-oldflags" \
  > "$PR_QUEUE_DIR/failed/4-fix-oldflags.job"
out="$(Q add "$TMP/wt-oldflags" fix "Old flags")"
assert_contains "old queue: add moves it, so the re-queue keeps --review" "$out" "keeping --review high from the earlier job"
assert "old queue: add moved it"             test ! -e "$PR_QUEUE_DIR/failed"
rm -f "$RQ"/queue/* "$RQ"/failed/*oldflags*
reset_pr; touch "$TQ/e2e_fail"; mkwt oldrun; mkdir -p "$PR_QUEUE_DIR/queue"
old_branch_job "$TMP/wt-oldrun" fix/oldrun > "$PR_QUEUE_DIR/queue/5-fix-oldrun.job"
out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"
assert_contains "old queue: run moves its jobs and runs them" "$out" "FAILED fix/oldrun"
assert "old queue: run moved it"             test ! -e "$PR_QUEUE_DIR/queue"
# While a runner of the old version holds the old lock, `run` refuses: it could run a second job of a repo.
reset_pr; mkwt oldlock; Q add "$TMP/wt-oldlock" fix "Old lock" >/dev/null
hold "$PR_QUEUE_DIR/run.lock"
out="$(Q run)"; rc=$?
assert_contains "old runner: run refuses"    "$out" "a runner of the old version (one queue for all repos) is still working"
assert "old runner: exits with an error"     test "$rc" = 1
assert "old runner: the job stays queued"    test -n "$(find "$RQ/queue" -name '*oldlock.job')"
release; rm -f "$RQ"/queue/*
out="$(Q lock echo hi)";                     assert_contains "lock runs the command" "$out" "hi"
out="$(Q bogus)";                            assert_contains "usage on a bad command" "$out" "pr-queue.sh add"

echo "-- the rule and the README: a new agent for each fix round (request 24b)"
rule="$(cat "$ROOT/claude/rules/pr-queue.md")"
rule_judge="$(grep -A1 'the judge confirmed changes to make' "$ROOT/claude/rules/pr-queue.md")"
rule_sniff="$(grep -A1 'hard flag(s)' "$ROOT/claude/rules/pr-queue.md")"
rule_fail="$(grep -A1 'Failed tests, a failed e2e run' "$ROOT/claude/rules/pr-queue.md")"
rule_decide="$(grep -A3 'needs your decision' "$ROOT/claude/rules/pr-queue.md")"
rule_end="$(grep -A1 '^- An agent ends after' "$ROOT/claude/rules/pr-queue.md")"
rule_model="$(grep -A4 "set the Agent tool's" "$ROOT/claude/rules/pr-queue.md")"
readme_pa="$(grep "^- Parallel agents:" "$ROOT/README.md")"
assert_contains "A1: the rule: an agent ends after add" "$rule_end" "An agent ends after \`pr-queue.sh add\`, and its report is its last message"
assert_contains "A1: the rule: doesn't wait for or poll" "$rule_end" "doesn't wait for or poll the queue"
assert_contains "A1: the rule names pr-queue.sh status" "$rule_end" "no \`pr-queue.sh status\` loops"
assert_contains "A1: the rule names Monitor" "$rule_end" "no Monitor"
assert_contains "A2: judge bullet: a new agent" "$rule_judge" "new agent for the branch"
assert_contains "A2: judge bullet: the judge's file" "$rule_judge" "the judge's file"
assert_not_contains "A2: no more back to the branch's agent" "$rule" "goes back to the branch's agent"
assert_contains "A3: sniff bullet: a new agent" "$rule_sniff" "new agent for the branch"
assert_contains "A3: sniff bullet: the sniff file" "$rule_sniff" "<branch>-<sha>-sniff.md"
assert_contains "A4: failed tests and e2e go to a new agent" "$rule_fail" "Failed tests, a failed e2e run, a merge conflict or a failed CI check: go to a new agent for the branch too"
assert_contains "A4: the failure's log lines" "$rule_fail" "log lines"
assert_contains "A5: decision bullet: a new agent" "$rule_decide" "give a new agent what the user chose"
assert_not_contains "A5: no more send the agent what the user chose" "$rule" "send the agent what the user chose"
assert_contains "A6: hand-off: the brief file" "$rule" "The approved brief's file"
assert_contains "A6: hand-off: the failure line" "$rule" "The failure line from the queue"
assert_contains "A6: hand-off: judge's file, sniff file, log lines" "$rule" "the judge's file, the sniff file or the log lines"
assert_contains "A6: hand-off: the worktree" "$rule" "Branch, repo and worktree path"
assert_contains "A6: hand-off: the earlier report and git log" "$rule" "the earlier agent's report, and \`git log --oneline main..<branch>\`"
assert_contains "A6: hand-off: queue again" "$rule" "queue again with \`pr-queue.sh add\`"
assert_contains "A6: hand-off: ends with its report" "$rule" "end with its report"
assert_contains "A7: developing or fixing agents get the Agent tool's model set" "$rule_model" "When you start a developing or fixing agent, set the Agent tool's \`model\`"
assert_contains "A8: opus with --review high, fixing agents too" "$rule_model" "\`--review high\` or above (\`xhigh\`), set \`opus\`, for that branch's fixing agents too"
assert_contains "A8: sonnet without it" "$rule_model" "If it doesn't, set \`sonnet\`"
assert_contains "A8: no brief goes by the queue flags" "$rule_model" "A small fix with no brief goes by the flags it will be queued with"
rule_model_flat="$(printf '%s' "$rule_model" | tr '\n' ' ' | sed 's/  */ /g')"
assert_contains "A9: the rule: review.conf keeps the other models" "$rule_model_flat" "Planners, sniffs and the queue's reviews keep the models in \`scripts/queue/review.conf\`"
assert_contains "A10: README: an agent ends after add" "$readme_pa" "and ends, without waiting for the queue"
assert_contains "A10: README: a new agent for each fix round" "$readme_pa" "each fix round (a failed job) goes to a new agent for the branch, on Sonnet, or on Opus for \`--review high\`"
assert_not_contains "A10: README: no more back to its agent" "$readme_pa" "fails the job back to its agent"

finish
