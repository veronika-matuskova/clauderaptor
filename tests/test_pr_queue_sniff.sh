# shellcheck shell=bash
# Tests for pr-queue.sh (Sniff: lines in the reviews, and old sniff files). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - a Sniff: line of a review is plain text: nothing is sniffed, and it fails nothing
#   - a commit's sniff file from before that change, with hard flags: it fails nothing, and ends no failure message
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

# --- a Sniff: line of a review is plain text; an old sniff file's hard flags fail nothing ---
# No Sniff: line: nothing new.
reset_pr; mkwt plain4a
Q add "$TMP/wt-plain4a" fix "Plain" >/dev/null; out="$(Q run)"
assert "A1 (4a): no Sniff: line, no sniff file"   test -z "$(find "$PR_QUEUE_DIR/reviews" -name '*-sniff.md')"
assert "A1 (4a): no sniff session"                test -z "$(grep '^sniff ' "$TQ/claude.log")"
assert_not_contains "A1 (4a): no sniff in the job's log" "$(cat "$RQ/logs/fix/plain4a.log")" "sniff"
assert_contains "A1 (4a): merged"                 "$out" "MERGED fix/plain4a"
assert "A1 (4a): the same events as before" test "$(ev fix/plain4a 'names()')" = \
  "job_queued job_started main_merged review_started review_started review_finished review_finished e2e_waiting e2e_started e2e_finished pr_opened checks_finished merged"
# Both reviews ready, each with a Sniff: line about a line past the end of the job's one-line file.
reset_pr; mkwt text167
echo 'Sniff: text167.txt:99 holds the fix | text167.txt:99 | the file has one line' > "$TQ/code_sniff"
echo '- **Sniff: the test reads text167.txt:99 | text167.txt:99 | the file has one line**' > "$TQ/tests_sniff"
Q add "$TMP/wt-text167" fix "Text" >/dev/null; out="$(Q run)"; joblog="$(cat "$RQ/logs/fix/text167.log")"
assert_contains "A1 (16-7): the code review has the Sniff: line" "$joblog" "Sniff: text167.txt:99 holds the fix"
assert_contains "A1 (16-7): the test review has the Sniff: line" "$joblog" "Sniff: the test reads text167.txt:99"
assert_contains "A1 (16-7): merged"              "$out" "MERGED fix/text167"
assert "A1 (16-7): no sniff file"                test -z "$(sniffs_of text167)"
assert_not_contains "A1 (16-7): nothing sniffed" "$out$joblog" "sniffing"
assert_not_contains "A1 (16-7): no flags of the requests" "$out$joblog" "the sniff of the reviews' requests"
assert "A1 (16-7): no sniff session"             test -z "$(grep '^sniff ' "$TQ/claude.log")"
# old_sniff <name>: a sniff file of fix/<name>'s commit from before the change, with a hard flag; its path in $sf.
old_sniff() {
  h="$(s12 "$1")"; sf="$PR_QUEUE_DIR/reviews/fix-$1-$h-sniff.md"; mkdir -p "$PR_QUEUE_DIR/reviews"
  printf '# Sniff of the reviews'"'"' requests: fix/%s at x\n\n## Requests of then (sniff.sh at x)\n\nSniffed 1: %s.txt:99 is it | %s.txt:99 | x\n### Flags\n\nhard missing reference (line 1): %s.txt:99\nFlags: 1 hard, 0 soft\n\n' "$1" "$1" "$1" "$1" > "$sf"
}
reset_pr; mkwt old167; old_sniff old167; before="$(cat "$sf")"
Q add "$TMP/wt-old167" fix "Old" >/dev/null; out="$(Q run)"
assert_contains "A3 (16-7): an old file's hard flag doesn't fail the job: merged" "$out" "MERGED fix/old167"
assert "A3 (16-7): the old file is unchanged"    test "$(cat "$sf")" = "$before"
# Step 2's failures, with a Sniff: line in the review and an old file with a hard flag: no sniff part at the end.
for c in confirm escalate nojudge testserr; do
  reset_pr; mkwt "end$c"; old_sniff "end$c"; jz=1
  echo "Sniff: end$c.txt:99 is the fix | end$c.txt:99 | one line" > "$TQ/code_sniff"
  echo "needs changes" > "$TQ/verdict"; judge="$PR_QUEUE_DIR/reviews/fix-end$c-$h-judge.md"
  found="the review found changes to make (review: $(revfile "end$c" medium-notests.md))"
  case "$c" in
    confirm) step=judge/judge; want="$found; the judge confirmed changes to make (judge: $judge)" ;;
    escalate) echo escalate > "$TQ/judge_verdict"; step=judge/judge
      want="needs your decision: the judge rejected a finding that would be critical if real (judge: $judge)" ;;
    nojudge) jz=0; step=review/review_code; want="$found" ;;
    testserr) echo ready > "$TQ/verdict"; echo failed > "$TQ/tests_verdict"; step=review/review_error
      want="the test review didn't run: review: no verdict in the review" ;;
  esac
  Q add "$TMP/wt-end$c" fix "End $c" >/dev/null; out="$(PR_QUEUE_JUDGE=$jz Q run)"
  assert_contains "A5 (16-7): $c: the message, then the log" "$out" "FAILED fix/end$c: $want (log: "
  assert "A5 (16-7): $c: job_failed $step"       test "$(ev "fix/end$c" 'failed()')" = "$step"
  assert_not_contains "A5 (16-7): $c: no sniff part" "$out" "the sniff has"
done

finish
