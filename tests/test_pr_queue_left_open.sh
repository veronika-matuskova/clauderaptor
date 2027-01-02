#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016  # the backticks in the docs' texts are meant literally
# Tests for the findings left open at the merge in pr-queue.sh: the list that save_left_open writes and finishjob moves to
# done/<job_id>.left-open, the mark left_open_failed=1 when it isn't whole, the order of those moves, what `wait` prints
# under a MERGED line (the lines, the two warnings), and the docs that name them. Which lines are still open is
# review.sh --left-open's: tests/test_review.sh. The shared setup is in tests/pr_queue_lib.sh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
export PR_QUEUE_TEST_REVIEW=0
unset PR_QUEUE_WAIT_NO_RUNNER
export PR_QUEUE_WAIT_MAX=60   # a wait that a failing test leaves behind still ends
REVS="$PR_QUEUE_DIR/reviews"
BUG="Left open: bug | a.js:4 | made up"
ASK="Left open: ask | a.js:9 | an idea"

# is <name> <got> <want>: the whole text.
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1"; printf '       want: %s\n       got:  %s\n' "$3" "$2"; fi; }
# waits <name> <branch> <code> <whole output>: wait's exit code and output.
waits() { local out rc; out="$(Q wait "$R" "$2")"; rc=$?; is "$1: exit code" "$rc" "$3"; is "$1: output" "$out" "$4"; }
result_of() { grep " $1 $2: " "$RQ/results.log" | tail -1; }
# file_of <folder> <name> <suffix>: the file of fix/<name>'s only job there, or nothing.
file_of() { find "$RQ/$1" -name "*-fix-$2.$3"; }
warning() { echo "pr-queue: $1 merged, but its list of findings left open couldn't be $2 in full; look for \"Left open:\" lines in $REVS/${1//\//-}-*.md"; }
# queue_up <name> <line>...: a queued job of fix/<name>, whose code review will report these lines.
queue_up() {
  local name="$1"; shift
  reset_pr; mkwt "$name"; if [ $# -gt 0 ]; then printf '%s\n' "$@" > "$TQ/code_sniff"; fi
  Q add "$TMP/wt-$name" fix "Made up" >/dev/null
}
# unmarked <name> <folder>: the job has no mark and no list.
# shellcheck disable=SC2329  # called through assert
unmarked() { [ -n "$(file_of "$2" "$1" job)" ] && ! grep -q left_open "$(file_of "$2" "$1" job)" && [ -z "$(find "$RQ" -name "*-fix-$1.left-open")" ]; }

echo "-- A10, A13: saved at the merge, shown by wait"
queue_up two "$ASK" "$BUG"; Q run >/dev/null
is "A10: the list" "$(cat "$(file_of "done" two left-open)")" "$BUG
$ASK"
is "A10: it has the job's name" "$(file_of "done" two left-open)" "$(file_of "done" two job | sed 's/\.job$/.left-open/')"
assert "A10: the worktree is gone" test ! -e "$TMP/wt-two"
assert "A10: the result line is as before" grep -qxE '[0-9-]{10} [0-9:]{8} MERGED fix/two: #7 as 1234567' <<<"$(tail -1 "$RQ/results.log")"
assert "A10: no mark" test -z "$(grep left_open "$(file_of "done" two job)")"
assert "A10: nothing is left in running/" test -z "$(ls -A "$RQ/running")"
waits "A13: started after the merge" fix/two 0 "$(result_of MERGED fix/two)
$BUG
$ASK"
queue_up own "$BUG"; touch "$TQ/sdrun_run"
out="$(Q wait "$R" fix/own)"; rc=$?
is "A13: started the runner itself: exit code" "$rc" 0
is "A13: started the runner itself: output" "$out" "$(m_started repo)
$(result_of MERGED fix/own)
$BUG"
flock "$RQ/run.lock" true   # the started runner has ended
queue_up dir "$BUG"; REVIEW_DIR="$TMP/other-reviews" Q run >/dev/null
is "the reviews are looked up in REVIEW_DIR" "$(cat "$(file_of "done" dir left-open)")" "$BUG"

echo "-- A11: --review none: the earlier review counts"
queue_up again "$BUG"; touch "$TQ/e2e_fail"; Q run >/dev/null
assert "A11: setup: the first job failed" in_failed fix-again
rm "$TQ/e2e_fail" "$TQ/code_sniff"; git -C "$TMP/wt-again" commit -q --allow-empty -m more
Q add --review none "$TMP/wt-again" fix "Made up" >/dev/null; : > "$TQ/claude.log"; Q run >/dev/null
is "A11: setup: no second review" "$(code_reviews)" ""
is "A11: the line in the merged job's list" "$(cat "$(file_of "done" again left-open)")" "$BUG"

echo "-- A12: no lines, or no merge: nothing extra"
queue_up none; out="$(Q run)"
assert "A12: merged without lines: no list, no mark" unmarked none "done"
assert_not_contains "A12: merged without lines: nothing in the output" "$out" "left open"
waits "A12: merged without lines" fix/none 0 "$(result_of MERGED fix/none)"
queue_up bad "$BUG"; touch "$TQ/e2e_fail"; Q run >/dev/null
assert "A12: failed: no list, no mark" unmarked bad failed
waits "A12: failed" fix/bad 2 "$(result_of FAILED fix/bad)"
queue_up ready "$BUG"; PR_QUEUE_MERGE=0 Q run >/dev/null
assert "A12: ready: no list, no mark" unmarked ready "done"
waits "A12: ready" fix/ready 3 "$(result_of READY fix/ready)"
# Even a list that is there is shown for a merge only.
for n in "bad failed 2 FAILED" "ready done 3 READY"; do
  read -r n folder code word <<<"$n"
  echo "$BUG" > "$(file_of "$folder" "$n" job | sed 's/\.job$/.left-open/')"
  waits "A12: $word, with a list placed by hand" "fix/$n" "$code" "$(result_of "$word" "fix/$n")"
done
for n in bad ready; do assert "A12: setup: the line is in the review of $n" grep -qxF "$BUG" "$(find "$REVS" -name "fix-$n-*-medium.md")"; done

echo "-- A14, A16, A17: placed by hand"
# job <n> <branch> [<line of the job file>...]: a merged job; its list, if any, is stdin's text.
job() {
  local f="$RQ/done/$1-${2//\//-}" text; text="$(cat)"
  printf 'worktree=%s\nbranch=%s\ntype=fix\ndescription=%s\nreview=\ntests=\n' "$TMP/none" "$2" "${3:-d}" > "$f.job"
  if [ $# -gt 3 ]; then printf '%s\n' "${@:4}" >> "$f.job"; fi
  if [ -n "$text" ]; then printf '%s\n' "$text" > "$f.left-open"; fi
  echo "2026-01-01 00:00:00 MERGED $2: made up" | tee -a "$RQ/results.log" > "$TQ/line"
}
job 1 fix/x <<<"$ASK"; job 2 fix/x <<<"$BUG"
waits "A14: only the later job's list" fix/x 0 "$(cat "$TQ/line")
$BUG"
job 1 fix/y <<<"$ASK"; job 2 fix/y </dev/null
waits "A14: only the older job has a list" fix/y 0 "$(cat "$TQ/line")"
job 1 fix/mark "says left_open_failed=1" </dev/null
waits "A16: the mark only in the description" fix/mark 0 "$(cat "$TQ/line")"
job 1 fix/part d left_open_failed=1 <<<"$BUG"
waits "the lines, then the warning" fix/part 0 "$(cat "$TQ/line")
$BUG
$(warning fix/part saved)"
if [ "$(id -u)" -ne 0 ]; then
  job 1 fix/locked <<<"$BUG"; chmod 000 "$RQ/done/1-fix-locked.left-open"
  waits "A16: a list that can't be read" fix/locked 0 "$(cat "$TQ/line")
$(warning fix/locked "read")"
fi
job 1 fix/ctl <<<$'Left open: bug | a.js:4 | \e[31mred\r  two   spaces\\n *'
waits "A17: no control characters, the rest as it is" fix/ctl 0 "$(cat "$TQ/line")
Left open: bug | a.js:4 | [31mred  two   spaces\\n *"

echo "-- A15: a list that can't be saved"
# before_merge: runs the script (stdin) at the first look at the checks.
before_merge() { cat > "$TQ/on_checks"; }
queue_up blocked "$BUG"
before_merge <<<"mkdir \"\$(find '$RQ/running' -name '*-fix-blocked.job' | sed 's/\\.job\$/.left-open/')\""
out="$(Q run)"
assert_contains "A15: merged" "$out" " MERGED fix/blocked: #7 as 1234567"
assert "A15: the job is in done/, with the mark" grep -qx left_open_failed=1 "$(file_of "done" blocked job)"
said="   the list of findings left open isn't complete: can't write $(file_of running blocked left-open)"
assert_contains "A15: said in the output" "$out" "$said"
assert_contains "A15: and in the log" "$(cat "$RQ/logs/fix/blocked.log")" "$said"
assert "A15: the merge cleaned up" test ! -e "$TMP/wt-blocked"
waits "A15: the warning" fix/blocked 0 "$(result_of MERGED fix/blocked)
$(warning fix/blocked saved)"
if [ "$(id -u)" -ne 0 ]; then
  queue_up judge "$BUG"
  # A judge file of the merged commit that can't be read.
  before_merge <<<"f='$REVS/fix-judge-$(s12 judge)-judge.md'; echo 'Left open: bug | b.js:7 | unreadable' > \"\$f\"; chmod 000 \"\$f\""
  out="$(Q run)"
  assert_contains "A15: an unreadable judge file: merged" "$out" " MERGED fix/judge: #7 as 1234567"
  assert_contains "A15: an unreadable judge file: said" "$out" "   the list of findings left open isn't complete: review.sh --left-open failed"
  assert_contains "A15: an unreadable judge file: the log names it" "$(cat "$RQ/logs/fix/judge.log")" \
    "review: can't read the findings left open in $REVS/fix-judge-"
  waits "A15: an unreadable judge file: the other lines, then the warning" fix/judge 0 "$(result_of MERGED fix/judge)
$BUG
$(warning fix/judge saved)"
fi

echo "-- A3: the merged commit decides, not a later one in the worktree"
queue_up later "$BUG"
before_merge <<EOF2
git -C "$TMP/wt-later" commit -q --allow-empty -m later
printf '%s\n' "$ASK" "Verdict: ready" > "$REVS/fix-later-\$(git -C "$TMP/wt-later" rev-parse --short=12 HEAD)-medium.md"
EOF2
Q run >/dev/null
is "A3: setup: a review of a later commit" "$(find "$REVS" -name 'fix-later-*-medium.md' | wc -l)" 2
is "A3: only the merged commit's line" "$(cat "$(file_of "done" later left-open)")" "$BUG"

echo "-- A18: the list and the mark are there before the job"
# mv: when a .job file goes to done/, first notes what is there. With $TQ/mv_fail, moving a list fails.
REAL_MV="$(command -v mv)"
cat > "$TQ/bin/mv" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *.left-open* ]] && [ -f "$TQ/mv_fail" ]; then echo "mv: made up" >&2; exit 1; fi
if [[ "\$1" == *.job && "\$2" == */done/ ]]; then
  n="\$(basename "\$1" .job)"
  { echo "list: \$(cat "\$2/\$n.left-open" 2>/dev/null)"; echo "marks: \$(grep -c '^left_open_failed=1\$' "\$1")"; } > "$TQ/at_mv"
fi
exec "$REAL_MV" "\$@"
EOF
chmod +x "$TQ/bin/mv"
queue_up order "$BUG"; Q run >/dev/null
is "A18: the list is in done/ first" "$(cat "$TQ/at_mv")" "list: $BUG
marks: 0"
touch "$TQ/mv_fail"; queue_up stuck "$BUG"; out="$(Q run)"; rm "$TQ/mv_fail"
is "A18: a list that can't be moved: the mark is in the job file first" "$(cat "$TQ/at_mv")" "list: 
marks: 1"
assert_contains "A18: a list that can't be moved: said" "$out" \
  "   the list of findings left open isn't complete: can't move it to $RQ/done/$(basename "$(file_of "done" stuck job)" .job).left-open"
waits "A18: a list that can't be moved: the warning" fix/stuck 0 "$(result_of MERGED fix/stuck)
$(warning fix/stuck saved)"
rm "$TQ/bin/mv"

echo "-- A20: the docs"
oneline() { sed 's/^# *//' | tr '\n' ' ' | tr -s ' '; }
head="$(sed '/^set -uo/,$d' "$ROOT/scripts/queue/pr-queue.sh" | oneline)"
assert_contains "A20: the header: the list" "$head" \
  "save the findings that the branch's reviews left open at that commit (review.sh --left-open) as done/<job_id>.left-open, next to the finished job, for \`wait\`; no file without one"
assert_contains "A20: the header: the mark" "$head" \
  "When they can't all be read, or the list can't be written or moved, the job file gets the line left_open_failed=1, the log says so, and the merge goes on"
assert_contains "A20: the header: what wait prints" "$head" "Under a MERGED line it prints the findings that the branch's reviews left open at the merge"
assert_contains "A20: the header: both warnings" "$head" \
  "When the job has the mark left_open_failed=1 or its list can't be read, it then says $(warning '<branch>' '<saved|read>' | sed "s|$REVS/<branch>|<reviews folder>/<branch, with - for />|") and still exits 0"
state="$(sed -n '/^## Other state/,/^## Environment/p' "$ROOT/scripts/queue/stats-contract.md" | oneline)"
assert_contains "A20: stats-contract.md: the job line isn't read" "$state" "gets the line \`left_open_failed=1\`, also for \`wait\`. Not read."
assert_contains "A20: stats-contract.md: the file isn't read" "$state" \
  "\`repos/<repo>/done/<job_id>.left-open\`: the \`Left open:\` lines that still applied when the job's branch merged, for \`pr-queue.sh wait\`; no file without one. Not read."
assert_contains "A20: the README's Parallel agents item" "$(grep '^- Parallel agents:' "$ROOT/README.md")" \
  '(one whose line number changed is listed once); at the merge, the queue saves the ones left, and `wait` prints them under the MERGED line)'

finish
