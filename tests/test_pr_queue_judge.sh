# shellcheck shell=bash
# Tests for pr-queue.sh (the judge and the findings' file references). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - the judge: rules on the reviews that need changes; only its confirmed findings go to the agent
#   - the findings' file references (sniff.sh --findings), before the judge: marked in the sniff file, fail nothing
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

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

finish
