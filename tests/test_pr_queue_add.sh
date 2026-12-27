# shellcheck shell=bash
# Tests for pr-queue.sh (add, reviews, e2e failure, the old single queue, the rule and README checks). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - add
#   - happy path: behind main, needs e2e, gets a body
#   - merge conflict: aborted, no PR
#   - review: "needs changes" or no review -> no e2e, no PR; --review sets the level; a ready commit isn't reviewed twice
#   - the test review: at the same time as the code review; either one's "needs changes" fails the job
#   - the test review's own switches: --tests none|on (kept on a re-queue), PR_QUEUE_TEST_REVIEW=0
#   - add --brief: stored with the job, given to both reviews (not the judge), kept on a re-queue
#   - a job with a brief needs a "Not proven:" line in the body file, else in the open PR's body
#   - jobs of the old single queue move to their repos' queues
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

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
printf 'Summary\n\nNot proven: none\n' > "$TMP/proof.md"   # the body a job with a brief needs
out="$(Q add --brief "$TMP/brief.md" "$TMP/wt-brief" fix "Brief" "$TMP/proof.md")"
assert_contains "brief: queued"              "$out" "queued fix/brief"
assert "brief: stored with the job"          grep -q "the brief text" "$(find "$RQ/queue" -name '*fix-brief.brief')"
rm "$TMP/brief.md"; out="$(Q run)"
assert_contains "brief: the code review gets it" "$(cat "$TQ/brief.log")" "code # Brief: x"
assert_contains "brief: the test review gets it" "$(cat "$TQ/brief.log")" "tests # Brief: x"
assert_contains "brief: the judge gets it too"   "$(cat "$TQ/brief.log")" "judge # Brief: x"
assert "brief: kept with the failed job"     test -n "$(find "$RQ/failed" -name '*fix-brief.brief')"
rm -f "$TQ/verdict" "$TQ/brief.log"
out="$(Q add "$TMP/wt-brief" fix "Brief" "$TMP/proof.md")"; assert_contains "brief: a re-queue keeps it" "$out" "keeping the brief from the earlier job"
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
printf '# Brief: y\n' > "$TMP/brief2.md"; Q add --brief "$TMP/brief2.md" "$TMP/wt-brief2" fix "Later" "$TMP/proof.md" >/dev/null
out="$(Q add --brief none "$TMP/wt-brief2" fix "Later")"
assert_contains "brief: --brief none drops it" "$out" "no brief for this job"
assert "brief: none stored"                  test -z "$(find "$RQ/queue" -name '*fix-brief.brief')"
Q add --brief "$TMP/brief2.md" "$TMP/wt-brief2" fix "Later" "$TMP/proof.md" >/dev/null
out="$(Q add "$TMP/wt-brief2" fix "Later" "$TMP/proof.md")"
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

# --- a job with a brief needs a "Not proven:" line in the body file, else in the open PR's body ---
reset_pr; rm -f "$RQ"/queue/*; mkwt np; mkdir -p "$TMP/np-tmp"
printf '# Brief: np\n' > "$TMP/np-brief.md"
B="$TMP/np-body.md"
why="which a job with a brief needs"; fine='("Not proven: none" is fine)'
no_file="pr-queue: the body file $B has no \"Not proven:\" line, $why: add one $fine"
no_pr="pr-queue: fix/np has no body file and gh shows no open PR, so there is no \"Not proven:\" line, $why: pass a body file with one $fine"
no_line="pr-queue: the body of the open PR #7 has no \"Not proven:\" line, $why: add one to the PR or pass a body file with one $fine"
unread="pr-queue: can't read the body of the open PR #7 to find its \"Not proven:\" line, $why: pass a body file with one $fine"
# np_add [<body file>]: queues fix/np with the brief, from a folder that is no checkout; sets out and rc.
np_add() { out="$(cd "$TMP/plain" && TMPDIR="$TMP/np-tmp" Q add --brief "$TMP/np-brief.md" "$TMP/wt-np" fix "Np" "$@")"; rc=$?; }
np_jobs() { find "$RQ/queue" -name '*fix-np.*' | sort; }
events_count() { wc -l < "$EVENTS"; }

before="$(events_count)"; : > "$TQ/gh.cwd"
np_add
assert "not proven: no body file and no PR: exit 1" test "$rc" = 1
assert "not proven: no body file and no PR: the message" test "$out" = "$no_pr"
assert "not proven: refused, nothing queued"  test -z "$(np_jobs)"
assert "not proven: refused, no event"        test "$(events_count)" = "$before"
assert "not proven: refused, no temp file"    test -z "$(ls -A "$TMP/np-tmp")"
assert_contains "not proven: gh looks the PR up from the worktree" "$(cat "$TQ/gh.cwd")" "$TMP/wt-np: pr view fix/np --json number,state"
for state in CLOSED MERGED; do
  echo "$state" > "$TQ/pr_state"; echo "Not proven: none" > "$TQ/pr_body"; np_add
  assert "not proven: a $state PR is no open PR" test "$out" = "$no_pr"
done
echo OPEN > "$TQ/pr_state"; rm -f "$TQ/pr_body"; np_add
assert "not proven: the PR body can't be read: exit 1" test "$rc" = 1
assert "not proven: the PR body can't be read: the message" test "$out" = "$unread"
printf 'template\r\n' > "$TQ/pr_body"; np_add
assert "not proven: the open PR's body lacks it" test "$out" = "$no_line"
assert "not proven: the PR refusals queue nothing" test -z "$(np_jobs)"
: > "$TQ/gh.cwd"; printf 'Summary\r\n\r\n**Not proven:** none\r\n' > "$TQ/pr_body"; np_add
assert_contains "not proven: the open PR's body has it (CRLF)" "$out" "queued fix/np"
assert_contains "not proven: gh reads the body from the worktree" "$(cat "$TQ/gh.cwd")" "$TMP/wt-np: pr view 7 --json body"
rm -f "$RQ"/queue/*

# The body file wins over the open PR's body, and gh isn't asked.
: > "$TQ/gh.log"; echo "Summary" > "$B"; np_add "$B"
assert "not proven: a body file without it, though the PR has it: exit 1" test "$rc" = 1
assert "not proven: the body file's message"  test "$out" = "$no_file"
: > "$B"; np_add "$B"
assert "not proven: an empty body file"       test "$out" = "$no_file"
echo "template" > "$TQ/pr_body"; echo "Not proven: none" > "$B"; np_add "$B"
assert_contains "not proven: a body file with it, though the PR lacks it" "$out" "queued fix/np"
assert "not proven: a body file: gh isn't called" test ! -s "$TQ/gh.log"
rm -f "$RQ"/queue/*
out="$(cd "$TMP" && Q add --brief "$TMP/np-brief.md" "$TMP/wt-np" fix "Np" np-body.md)"
assert_contains "not proven: a body file relative to the caller's folder" "$out" "queued fix/np"
rm -f "$RQ"/queue/*

rm -f "$TQ/pr_state" "$TQ/pr_body"
for line in 'Not proven: none' 'not proven: none' 'NOT PROVEN: A3' '  Not proven: none' $'\tNot proven: none' \
  '- Not proven: A3' '* Not proven: A3' '+ Not proven: A3' '  - Not proven: A3' '# Not proven: none' '## Not proven:' \
  '**Not proven:** none' '**Not proven**: none' '- **Not proven:** none' '## **Not proven:**' 'Not proven:' \
  $'Not proven: none\r' $'## Not proven:\r'; do
  printf 'Summary\n\n%s\n\nMore\n' "$line" > "$B"; np_add "$B"
  assert_contains "not proven: accepted: $(printf '%q' "$line")" "$out" "queued fix/np"
  rm -f "$RQ"/queue/*
done
for line in 'This is not proven: none' 'See the Not proven: line' 'A3 (not proven: no test)' 'Not proven' 'Not proven none' \
  '**Not proven** none' 'Not proven - none' 'Not-proven: none' '-Not proven: none' 'Proven: all'; do
  printf 'Summary\n\n%s\n' "$line" > "$B"; np_add "$B"
  assert "not proven: refused: $line" test "$out" = "$no_file"
  rm -f "$RQ"/queue/*
done

# A refused re-queue leaves the queued job as it is.
echo "Not proven: A2" > "$B"; np_add "$B"
jobs="$(np_jobs)"; before="$(events_count)"
assert "not proven: a job, a body and a brief are queued" test "$(wc -l <<<"$jobs")" = 3
echo "no line" > "$B"; np_add "$B"
assert "not proven: a re-queue with a new brief is checked" test "$out" = "$no_file"
out="$(TMPDIR="$TMP/np-tmp" Q add "$TMP/wt-np" fix "Np" "$B")"
assert "not proven: a re-queue with the kept brief is checked" test "$out" = "$no_file"
out="$(TMPDIR="$TMP/np-tmp" Q add "$TMP/wt-np" fix "Np")"
assert "not proven: a kept brief, no body file, no PR" test "$out" = "$no_pr"
assert "not proven: refused re-queues keep the old job's files" test "$(np_jobs)" = "$jobs"
assert_contains "not proven: and its body" "$(cat "$RQ"/queue/*fix-np.body)" "Not proven: A2"
assert "not proven: refused re-queues emit no event" test "$(events_count)" = "$before"
assert "not proven: refused re-queues leave no temp file" test -z "$(ls -A "$TMP/np-tmp")"
echo OPEN > "$TQ/pr_state"; echo "Not proven: none" > "$TQ/pr_body"
out="$(Q add "$TMP/wt-np" fix "Np")"
assert_contains "not proven: a kept brief, the open PR has the line" "$out" "keeping the brief from the earlier job"
assert_contains "not proven: a kept brief: queued" "$out" "queued fix/np"

# Without a brief nothing is checked, and gh isn't called.
echo "no line" > "$B"; : > "$TQ/gh.log"; rm -f "$TQ/pr_state"
out="$(Q add --brief none "$TMP/wt-np" fix "Np" "$B")"
assert_contains "not proven: --brief none drops the check with the brief" "$out" "queued fix/np"
out="$(Q add --brief none "$TMP/wt-np" fix "Np")"
assert_contains "not proven: --brief none, no body" "$out" "queued fix/np"
out="$(Q add "$TMP/wt-np" fix "Np")"
assert_contains "not proven: no brief, no body" "$out" "queued fix/np"
assert "not proven: without a brief gh isn't called" test ! -s "$TQ/gh.log"
rm -f "$RQ"/queue/*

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
assert_not_contains "A12 (16-7): the rule: no failure of the reviews' requests" "$rule" "the sniff of the reviews' requests"
assert_contains "A4: failed tests and e2e go to a new agent" "$rule_fail" "Failed tests, a failed e2e run, a merge conflict or a failed CI check: go to a new agent for the branch too"
assert_contains "A4: the failure's log lines" "$rule_fail" "log lines"
assert_contains "A5: decision bullet: a new agent" "$rule_decide" "give a new agent what the user chose"
assert_not_contains "A5: no more send the agent what the user chose" "$rule" "send the agent what the user chose"
rule_other="$(sed -n '/^  - Any other failure/,/^  - Fill in/p' "$ROOT/claude/rules/pr-queue.md" | tr '\n' ' ' | tr -s ' ')"
assert_contains "the rule: any other failure: no new agent, queue again" "$rule_other" "no new agent. Read the log, clear the cause and queue the branch again"
assert_contains "the rule: the same failure twice goes to the user" "$rule_other" "If it fails the same way again, show the user the failure line"
assert_contains "A6: hand-off: the brief file" "$rule" "The approved brief's file"
assert_contains "A6: hand-off: the failure line" "$rule" "The failure line from the queue"
assert_contains "A6: hand-off: judge's file, log lines" "$rule" "the judge's file or the log lines"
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
assert_contains "request 12: the rule: add refuses a body without the line" "$(tr '\n' ' ' <<<"$rule" | tr -s ' ')" "\`add\` refuses it when the PR body has no \"Not proven:\" line"
assert_contains "A10: README: an agent ends after add" "$readme_pa" "and ends, without waiting for the queue"
assert_contains "A10: README: a new agent for each fix round" "$readme_pa" "each fix round (a failed job) goes to a new agent for the branch, on Sonnet, or on Opus for \`--review high\`"
assert_not_contains "A10: README: no more back to its agent" "$readme_pa" "fails the job back to its agent"
assert_not_contains "A13 (16-7): README: no review asks for a sniff" "$readme_pa" "ask for a sniff"
assert_contains "A13 (16-7): README: the reference check" "$readme_pa" "sniff.sh --findings"

finish
