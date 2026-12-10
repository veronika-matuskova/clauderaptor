# shellcheck shell=bash
# Tests for pr-queue.sh (the reviews' Sniff requests). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - the reviews' Sniff: requests: sniffed at the reviewed commit, saved for the judge; a hard flag fails the job
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

# --- the reviews' Sniff: requests: sniffed at the reviewed commit, saved for the judge; a hard flag fails the job ---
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

finish
