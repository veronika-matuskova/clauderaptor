# shellcheck shell=bash
# Tests for pr-queue.sh (add, reviews, e2e failure, the old single queue, the rule and README checks). One part of the old tests/test_pr_queue.sh; the shared setup is in
# tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - add
#   - add's refusals (usage, detached HEAD, a brief that can't be kept or stored) and "is being processed now"
#   - happy path: behind main, needs e2e, gets a body
#   - merge conflict: aborted, no PR
#   - review: "needs changes" or no review -> no e2e, no PR; --review sets the level; a ready commit isn't reviewed twice
#   - the test review: at the same time as the code review; either one's "needs changes" fails the job
#   - the test review's own switches: --tests none|on (kept on a re-queue), PR_QUEUE_TEST_REVIEW=0
#   - add --brief: stored with the job, given to both reviews (not the judge), kept on a re-queue
#   - a job with a brief needs a "Not proven:" line in the body file, else in the open PR's body
#   - a re-queue that can't store its body, brief or job leaves the queued job as it was; a runner may take that
#     job meanwhile
#   - a re-queue without a body file: refused while the branch's job runs; else, with no open PR, the latest job's
#     body is kept (and checked for "Not proven:" with a brief); the body reaches the new PR
#   - an earlier job that moves while a re-queue looks for its --review, --tests, brief and body: all are kept, or the
#     re-queue refuses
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

# --- add's refusals: each exits with an error and queues no job; "is being processed now" is only a message ---
queued() { find "$RQ/queue" -name '*.job' 2>/dev/null | wc -l; }
mkwt refuse
usage_line='  pr-queue.sh add [--review <level>] [--tests on|none] [--brief <file>|none] <worktree> <type> "<description>" [body-file]   queue a committed branch'
for n in 0 2; do
  args=("$TMP/wt-refuse" fix); out="$(Q add "${args[@]:0:$n}")"; rc=$?
  assert "add: $n arguments: the usage" grep -qxF "$usage_line" <<<"$out"
  assert "add: $n arguments: exits with an error" test "$rc" = 1
  assert "add: $n arguments: nothing queued" test "$(queued)" = 0
done
git -C "$TMP/wt-refuse" checkout -q --detach
out="$(Q add "$TMP/wt-refuse" fix x)"; rc=$?
assert "add: a detached HEAD is refused" test "$out" = "pr-queue: $TMP/wt-refuse is not on a branch"
assert "add: detached HEAD: exits with an error" test "$rc" = 1
assert "add: detached HEAD: nothing queued"  test "$(queued)" = 0
git -C "$TMP/wt-refuse" checkout -q fix/refuse
# A queued job with a brief, which a re-queue without --brief has to copy.
echo "the brief" > "$TMP/refuse-brief.md"
echo "Not proven: none" > "$TMP/refuse-body.md"   # the body a job with a brief needs
Q add --brief "$TMP/refuse-brief.md" "$TMP/wt-refuse" fix "First" "$TMP/refuse-body.md" >/dev/null
first="$(find "$RQ/queue" -name '*fix-refuse.job')"
mkdir -p "$TQ/nomktemp" "$TQ/nocp" "$TQ/nostore"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TQ/nomktemp/mktemp"
printf '#!/usr/bin/env bash\nexit 1\n' > "$TQ/nocp/cp"
# nostore/cp: fails only for the copy into a job's .brief file.
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\ncase "${!#}" in *.brief) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v cp)" > "$TQ/nostore/cp"
chmod +x "$TQ/nomktemp/mktemp" "$TQ/nocp/cp" "$TQ/nostore/cp"
mkdir -p "$TMP/refuse-tmp"
for stub in nomktemp nocp; do
  out="$(TMPDIR="$TMP/refuse-tmp" PATH="$TQ/$stub:$PATH" Q add "$TMP/wt-refuse" fix x "$TMP/refuse-body.md")"; rc=$?
  assert "add ($stub): the earlier brief can't be kept: says so" grep -qxF "pr-queue: can't keep the brief of the earlier job" <<<"$out"
  assert "add ($stub): brief not kept: exits with an error" test "$rc" = 1
  assert "add ($stub): brief not kept: no temp file" test -z "$(ls -A "$TMP/refuse-tmp")"
  assert "add ($stub): brief not kept: only the earlier job queued" test "$(find "$RQ/queue" -name '*.job')" = "$first"
done
rm -f "$RQ"/queue/*
out="$(PATH="$TQ/nostore:$PATH" Q add --brief "$TMP/refuse-brief.md" "$TMP/wt-refuse" fix x "$TMP/refuse-body.md")"; rc=$?
assert "add: a brief that can't be stored: says so" grep -qxF "pr-queue: can't store the brief" <<<"$out"
assert "add: brief not stored: exits with an error" test "$rc" = 1
assert "add: brief not stored: nothing queued" test "$(queued)" = 0
processing="pr-queue: fix/refuse is being processed now; this commit is queued to follow (its worktree and branch are kept)"
printf 'worktree=%s\nbranch=fix/refuse\n' "$TMP/wt-refuse" > "$RQ/running/1-fix-refuse.job"
hold "$RQ/run.lock"   # stands in for the runner
out="$(Q add "$TMP/wt-refuse" fix x "$TMP/refuse-body.md")"; rc=$?
release
assert "add: a running job: says it is being processed" grep -qxF "$processing" <<<"$out"
assert "add: a running job: exits 0"         test "$rc" = 0
assert "add: a running job: the new one is queued" test "$(queued)" = 1
out="$(Q add "$TMP/wt-refuse" fix x "$TMP/refuse-body.md")"
assert_not_contains "add: a dead runner's job: not being processed" "$out" "is being processed now"
rm -f "$RQ"/running/* "$RQ"/queue/*
out="$(Q add "$TMP/wt-refuse" fix x)"
assert_not_contains "add: no running job: no such message" "$out" "is being processed now"
rm -f "$RQ"/queue/*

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

# --- a re-queue that can't store its files (e.g. a full disk): the queued job stays as it was, and nothing else is left ---
reset_pr; mkwt keepjob
# A job with a brief needs the "Not proven:" line.
printf 'old body\nNot proven: none\n' > "$TMP/keep-old.md"; printf 'new body\nNot proven: none\n' > "$TMP/keep-new.md"
echo "old brief" > "$TMP/keep-brief-old.md"; echo "new brief" > "$TMP/keep-brief-new.md"
Q add --brief "$TMP/keep-brief-old.md" "$TMP/wt-keepjob" fix "Old" "$TMP/keep-old.md" >/dev/null
snapshot() { (cd "$RQ/queue" && grep -r "" . | sort); }
before="$(snapshot)"; events_before="$(cat "$EVENTS")"
assert "keep job: the first add stored a job, a body and a brief" test "$(find "$RQ/queue" -name '*-fix-keepjob.*' | wc -l)" = 3
# full/cp and full/mv: write half the target and fail for a target that ends in $FULL_FOR. full/mktemp: temp files in $TQ/kept.
mkdir -p "$TQ/full" "$TQ/kept"
for cmd in cp mv; do
  # shellcheck disable=SC2016  # expands in the stub
  printf '#!/usr/bin/env bash\ncase "${!#}" in *"$FULL_FOR") echo half > "${!#}"; exit 1 ;; esac\nexec %q "$@"\n' "$(command -v "$cmd")" > "$TQ/full/$cmd"
done
# With mv, a half-written target would be a .job: a failed rename leaves none.
sed -i 's/echo half > "[^"]*"; //' "$TQ/full/mv"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\nexec %q -p "$TQ/kept" "$@"\n' "$(command -v mktemp)" > "$TQ/full/mktemp"
# full/date: with $FULL_TIME, the time in the new job's name.
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\nif [ -n "${FULL_TIME:-}" ] && [ "$1" = +%%s%%N ]; then echo "$FULL_TIME"; else exec %q "$@"; fi\n' "$(command -v date)" > "$TQ/full/date"
chmod +x "$TQ"/full/*
# requeue_full <suffix that can't be written> <name in the message> [<add option>...]
requeue_full() {
  local suffix="$1" what="$2" rc; shift 2
  out="$(FULL_FOR="$suffix" PATH="$TQ/full:$PATH" Q add "$@" "$TMP/wt-keepjob" fix "New" "$TMP/keep-new.md")"; rc=$?
  assert "keep job ($suffix $*): says so"    grep -qxF "pr-queue: can't store the $what" <<<"$out"
  assert "keep job ($suffix $*): exits with an error" test "$rc" = 1
  assert "keep job ($suffix $*): the queue is as it was" test "$(snapshot)" = "$before"
  assert "keep job ($suffix $*): no event"   test "$(cat "$EVENTS")" = "$events_before"
  assert "keep job ($suffix $*): no temp file left" test -z "$(ls -A "$TQ/kept")"
}
requeue_full .body body
requeue_full .brief brief --brief "$TMP/keep-brief-new.md"
requeue_full .brief brief
requeue_full .job job
# The job file itself can't be written: a folder has its name.
mkdir "$RQ/queue/99-fix-keepjob.new"; export FULL_TIME=99
requeue_full .none job
unset FULL_TIME; rmdir "$RQ/queue/99-fix-keepjob.new"
out="$(PATH="$TQ/full:$PATH" FULL_FOR=.none Q add --brief "$TMP/keep-brief-new.md" "$TMP/wt-keepjob" fix "New" "$TMP/keep-new.md")"
assert_contains "keep job: a re-queue that works says so" "$out" "queued fix/keepjob (1 in the queue"
assert "keep job: then only the new job's files are left" test "$(find "$RQ/queue" -type f | wc -l)" = 3
assert "keep job: the new job"               grep -qx "description=New" "$(find "$RQ/queue" -name '*-fix-keepjob.job')"
assert "keep job: the new body"              grep -qx "new body" "$(find "$RQ/queue" -name '*-fix-keepjob.body')"
assert "keep job: the new brief"             grep -qx "new brief" "$(find "$RQ/queue" -name '*-fix-keepjob.brief')"
out="$(PATH="$TQ/full:$PATH" FULL_FOR=.none Q add "$TMP/wt-keepjob" fix "Again" "$TMP/keep-new.md")"
assert "keep job: a kept brief is stored"    grep -qx "new brief" "$(find "$RQ/queue" -name '*-fix-keepjob.brief')"
assert "keep job: and its temp copy removed" test -z "$(ls -A "$TQ/kept")"
# A runner takes the old job while add stores the new one: take/cp moves its files to running/ before it copies the body.
old="$(find "$RQ/queue" -name '*-fix-keepjob.job')"; old_id="$(basename "$old" .job)"; old_job="$(cat "$old")"
mkdir -p "$TQ/take"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\ncase "${!#}" in *.body) mv %q.* %q ;; esac\nexec %q "$@"\n' "${old%.job}" "$RQ/running/" "$(command -v cp)" > "$TQ/take/cp"
chmod +x "$TQ/take/cp"
hold "$RQ/run.lock"   # the runner that takes it
out="$(PATH="$TQ/take:$PATH" Q add "$TMP/wt-keepjob" fix "Taken" "$TMP/keep-new.md")"; rc=$?
release
assert "taken job: exits 0"                  test "$rc" = 0
assert "taken job: says it is being processed" grep -qxF "pr-queue: fix/keepjob is being processed now; this commit is queued to follow (its worktree and branch are kept)" <<<"$out"
assert "taken job: the running job is as it was" test "$(cat "$RQ/running/$old_id.job")" = "$old_job"
assert "taken job: with its brief"           grep -qx "new brief" "$RQ/running/$old_id.brief"
assert "taken job: it isn't marked as replaced" test "$(grep -F "\"$old_id\"" "$EVENTS" | grep -c job_failed)" = 0
assert "taken job: it had its queued event"  test "$(grep -F "\"$old_id\"" "$EVENTS" | grep -c job_queued)" = 1
assert "taken job: the new job is queued"    grep -qx "description=Taken" "$(find "$RQ/queue" -name '*-fix-keepjob.job')"
assert "taken job: the new job has the kept brief" grep -qx "new brief" "$(find "$RQ/queue" -name '*-fix-keepjob.brief')"
# The same while add asks gh for the PR's body (the "Not proven:" check of a re-queue without a body file).
old="$(find "$RQ/queue" -name '*-fix-keepjob.job')"; mkdir -p "$TQ/ghtake"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\ncase "$*" in *"--json body"*) mv %q.* %q ;; esac\nexec %q "$@"\n' "${old%.job}" "$RQ/running/" "$TQ/bin/gh" > "$TQ/ghtake/gh"
chmod +x "$TQ/ghtake/gh"; echo OPEN > "$TQ/pr_state"; echo "Not proven: none" > "$TQ/pr_body"
out="$(PATH="$TQ/ghtake:$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" add "$TMP/wt-keepjob" fix "Taken at gh" </dev/null 2>&1)"; rc=$?
assert "taken at gh: the old job was taken"    test ! -e "$old"
assert "taken at gh: exits 0"                  test "$rc" = 0
assert "taken at gh: the new job is queued"    grep -qx "description=Taken at gh" "$(find "$RQ/queue" -name '*-fix-keepjob.job')"
assert "taken at gh: with the kept brief"      grep -qx "new brief" "$(find "$RQ/queue" -name '*-fix-keepjob.brief')"
rm -f "$TQ/pr_state" "$TQ/pr_body"
rm -f "$RQ"/running/*
# Another add, at almost the same moment, stored a newer job before this one removes the branch's jobs.
older="$(find "$RQ/queue" -name '*-fix-keepjob.job')"; older_id="$(basename "$older" .job)"
newer_id=9999999999999999999-fix-keepjob; newer="$RQ/queue/$newer_id"
sed 's/^description=.*/description=Newer/' "$older" > "$newer.job"
echo "newer body" > "$newer.body"; echo "newer brief" > "$newer.brief"
Q add "$TMP/wt-keepjob" fix "Between" "$TMP/keep-new.md" >/dev/null
assert "newer job: stays queued"             grep -qx "description=Newer" "$newer.job"
assert "newer job: with its body"            grep -qx "newer body" "$newer.body"
assert "newer job: with its brief"           grep -qx "newer brief" "$newer.brief"
assert "newer job: it isn't marked as replaced" test "$(grep -F "\"$newer_id\"" "$EVENTS" | grep -c job_failed)" = 0
assert "newer job: the older one is removed" test -z "$(find "$RQ/queue" -name "$older_id.*")"
assert "newer job: the older one is marked as replaced" test "$(grep -F "\"$older_id\"" "$EVENTS" | grep -c job_failed)" = 1
rm -f "$RQ"/queue/*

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
out_of='outside a "Local end-to-end run" section'
no_file="pr-queue: the body file $B has no \"Not proven:\" line, $why: add one $out_of $fine"
no_pr="pr-queue: fix/np has no body file and gh shows no open PR, so there is no \"Not proven:\" line, $why: pass a body file with one $fine"
no_line="pr-queue: the body of the open PR #7 has no \"Not proven:\" line, $why: add one to the PR, $out_of, or pass a body file with one $fine"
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
  '**Not proven** none' 'Not proven - none' 'Not proven : none' 'Not-proven: none' '-Not proven: none' 'Proven: all'; do
  printf 'Summary\n\n%s\n' "$line" > "$B"; np_add "$B"
  assert "not proven: refused: $line" test "$out" = "$no_file"
  rm -f "$RQ"/queue/*
done

# `run` drops the old "Local end-to-end run" section, so a line in it doesn't count.
e2e=$'## Local end-to-end run\n\nPassed.'
inside="Summary"$'\n\n'"$e2e"$'\n\nNot proven: A3'
later="Summary"$'\n\n'"$e2e"$'\n\n## Notes\n\nNot proven: A3'
earlier="Summary"$'\n\nNot proven: A3\n\n'"$e2e"
printf '%s\n' "$inside" > "$B"; np_add "$B"
assert "not proven: a body file, the line only in the e2e section" test "$out" = "$no_file"
assert "not proven: a body file, the e2e section: nothing queued" test -z "$(np_jobs)"
for body in "$later" "$earlier"; do
  printf '%s\n' "$body" > "$B"; np_add "$B"
  assert_contains "not proven: a body file, the line outside the e2e section: $(printf '%q' "$body")" "$out" "queued fix/np"
  rm -f "$RQ"/queue/*
done
printf 'Not proven: none\n' > "$TMP/np=body.md"
out="$(cd "$TMP" && Q add --brief "$TMP/np-brief.md" "$TMP/wt-np" fix "Np" np=body.md)"
assert_contains "not proven: a body file name with a =" "$out" "queued fix/np"
rm -f "$RQ"/queue/*
echo OPEN > "$TQ/pr_state"; printf '%s\n' "$inside" > "$TQ/pr_body"; np_add
assert "not proven: the PR body, the line only in the e2e section" test "$out" = "$no_line"
assert "not proven: the PR body, the e2e section: nothing queued" test -z "$(np_jobs)"
for body in "$later" "$earlier"; do
  printf '%s\n' "$body" > "$TQ/pr_body"; np_add
  assert_contains "not proven: the PR body, the line outside the e2e section: $(printf '%q' "$body")" "$out" "queued fix/np"
  rm -f "$RQ"/queue/*
done
rm -f "$TQ/pr_state" "$TQ/pr_body"

# A refused re-queue leaves the queued job as it is.
echo "Not proven: A2" > "$B"; np_add "$B"
jobs="$(np_jobs)"; before="$(events_count)"
assert "not proven: a job, a body and a brief are queued" test "$(wc -l <<<"$jobs")" = 3
echo "no line" > "$B"; np_add "$B"
assert "not proven: a re-queue with a new brief is checked" test "$out" = "$no_file"
out="$(TMPDIR="$TMP/np-tmp" Q add "$TMP/wt-np" fix "Np" "$B")"
assert "not proven: a re-queue with the kept brief is checked" test "$out" = "$no_file"
assert "not proven: refused re-queues keep the old job's files" test "$(np_jobs)" = "$jobs"
assert_contains "not proven: and its body" "$(cat "$RQ"/queue/*fix-np.body)" "Not proven: A2"
assert "not proven: refused re-queues emit no event" test "$(events_count)" = "$before"
assert "not proven: refused re-queues leave no temp file" test -z "$(ls -A "$TMP/np-tmp")"
echo OPEN > "$TQ/pr_state"; echo "Not proven: none" > "$TQ/pr_body"
out="$(Q add "$TMP/wt-np" fix "Np")"
assert_contains "not proven: a kept brief, the open PR has the line" "$out" "keeping the brief from the earlier job"
assert_contains "not proven: a kept brief: queued" "$out" "queued fix/np"

# Without a brief nothing is checked, and the PR's body isn't read.
echo "no line" > "$B"; : > "$TQ/gh.log"; rm -f "$TQ/pr_state"
out="$(Q add --brief none "$TMP/wt-np" fix "Np" "$B")"
assert_contains "not proven: --brief none drops the check with the brief" "$out" "queued fix/np"
out="$(Q add --brief none "$TMP/wt-np" fix "Np")"
assert_contains "not proven: --brief none, no body" "$out" "queued fix/np"
out="$(Q add "$TMP/wt-np" fix "Np")"
assert_contains "not proven: no brief, no body" "$out" "queued fix/np"
assert_not_contains "not proven: without a brief the PR's body isn't read" "$(cat "$TQ/gh.log")" "--json body"
rm -f "$RQ"/queue/*

# --- a re-queue without a body file: refused while the branch's job runs, else the latest job's body is kept ---
reset_pr; rm -f "$RQ"/queue/*; mkwt kb; mkdir -p "$TMP/kb-tmp"
printf '# Brief: kb\n' > "$TMP/kb-brief.md"
printf 'first body\nNot proven: none\n' > "$TMP/kb-first.md"
# kb_add [<option>...]: re-queues fix/kb without a body file; sets out and rc.
kb_add() { out="$(TMPDIR="$TMP/kb-tmp" Q add "$@" "$TMP/wt-kb" fix "Kb")"; rc=$?; }
kb_jobs() { (cd "$RQ/queue" && grep -r "" . | grep -- '-fix-kb\.' | sort); }
kb_body() { cat "$RQ"/queue/*-fix-kb.body 2>/dev/null; }
# old_job <dir> <time> [<body>]: an earlier job of fix/kb in that folder of the queue.
old_job() {
  printf 'worktree=%s\nbranch=fix/kb\ntype=fix\ndescription=Kb\nreview=\ntests=\n' "$TMP/wt-kb" > "$RQ/$1/$2-fix-kb.job"
  if [ -n "${3:-}" ]; then echo "$3" > "$RQ/$1/$2-fix-kb.body"; fi
}
kb_clear() { rm -f "$RQ"/queue/*fix-kb.* "$RQ"/running/*fix-kb.* "$RQ"/failed/*fix-kb.* "$RQ"/done/*fix-kb.*; }
running_msg="pr-queue: fix/kb is being processed now: its PR may merge before this job's turn, and the new PR would have no description: pass a body file"
keeping="pr-queue: keeping the body from the earlier job"

Q add "$TMP/wt-kb" fix "Kb" "$TMP/kb-first.md" >/dev/null
old_job running 1 "running body"
jobs="$(kb_jobs)"; events_before="$(cat "$EVENTS")"
hold "$RQ/run.lock"   # stands in for the runner, up to the dead runner's case
for opts in "" "--brief none" "--brief $TMP/kb-brief.md"; do
  echo OPEN > "$TQ/pr_state"; echo "Not proven: none" > "$TQ/pr_body"; : > "$TQ/gh.log"
  # shellcheck disable=SC2086  # the options are split on purpose
  kb_add $opts
  assert "running, no body file ($opts): exit 1"   test "$rc" = 1
  assert "running, no body file ($opts): the message" test "$out" = "$running_msg"
  assert "running, no body file ($opts): the queued job stays" test "$(kb_jobs)" = "$jobs"
  assert "running, no body file ($opts): no event" test "$(cat "$EVENTS")" = "$events_before"
  assert "running, no body file ($opts): no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
done
rm -f "$TQ/pr_state" "$TQ/pr_body"
out="$(Q add "$TMP/wt-kb" fix "Kb" "$TMP/kb-first.md")"
assert_contains "running, with a body file: queued" "$out" "queued fix/kb"
assert_contains "running, with a body file: says it is being processed" "$out" "fix/kb is being processed now; this commit"
release
# A dead runner left the job in running/: nothing processes it, so its body is kept like a failed job's.
kb_clear; old_job running 1 "dead runner's body"; kb_add
assert "dead runner: exit 0"    test "$rc" = 0
assert "dead runner: says so"   grep -qxF "$keeping" <<<"$out"
assert "dead runner: the body"  test "$(kb_body)" = "dead runner's body"
assert_not_contains "dead runner: not being processed" "$out" "is being processed now"

# The latest job's body is kept: queued (the replaced job) or failed, and only the latest one's.
for dir in queue failed; do
  kb_clear; old_job "$dir" 1 "body in $dir"
  kb_add
  assert "kept from $dir: says so"    grep -qxF "$keeping" <<<"$out"
  assert "kept from $dir: exit 0"     test "$rc" = 0
  assert "kept from $dir: the body"   test "$(kb_body)" = "body in $dir"
  assert "kept from $dir: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
done
kb_clear; old_job failed 1 "older body"; old_job failed 2 "newer body"; kb_add
assert "latest of two failed: its body" test "$(kb_body)" = "newer body"

# gh is asked, in the worktree, for this branch's open and then merged PRs.
open_call="pr list --head fix/kb --state open --json number -q .[].number"
merged_call="pr list --head fix/kb --state merged --json mergedAt -q .[].mergedAt"
kb_clear; old_job failed 1 "earlier body"; : > "$TQ/gh.log"; : > "$TQ/gh.cwd"; kb_add
for call in "$open_call" "$merged_call"; do
  assert "gh call: $call" grep -qxF "$call" "$TQ/gh.log"
  assert "gh call in the worktree: $call" grep -qxF "$TMP/wt-kb: $call" "$TQ/gh.cwd"
done

# A PR of the branch that merged since the job was queued (its name's time): the job's body isn't kept.
queued_at=1700000000000000000   # 2023-11-14T22:13:20Z
not_keeping="pr-queue: a PR of fix/kb merged after the earlier job was queued: not keeping that job's body"
echo MERGED > "$TQ/pr_state"
kb_clear; old_job failed "$queued_at" "earlier body"; echo 2023-11-14T22:13:19Z > "$TQ/merged_at"; kb_add
assert "merged before the job: the body is kept" test "$(kb_body)" = "earlier body"
assert_not_contains "merged before the job: no such message" "$out" "merged after the earlier job"
# The same second counts as after; of several PRs, the last one merged counts, in any order.
for merged in 2023-11-14T22:13:20Z 2023-11-14T22:13:21Z $'2023-11-01T00:00:00Z\n2023-12-01T00:00:00Z' $'2023-12-01T00:00:00Z\n2023-11-01T00:00:00Z'; do
  kb_clear; old_job failed "$queued_at" "earlier body"; echo "$merged" > "$TQ/merged_at"; kb_add
  assert "merged since ($merged): says so"  grep -qxF "$not_keeping" <<<"$out"
  assert "merged since ($merged): queued"   test "$rc" = 0
  assert "merged since ($merged): no body"  test -z "$(kb_body)"
  assert "merged since ($merged): no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
done
rm -f "$TQ/merged_at" "$TQ/pr_state"
# gh can't list the merged PRs: refused as when it can't list the open ones.
merged_failed="pr-queue: gh can't say whether a PR of fix/kb merged since the earlier job, so whether to keep its body: pass a body file"
kb_clear; old_job queue 1 "Not proven: none"; cp "$TMP/kb-brief.md" "$RQ/queue/1-fix-kb.brief"; jobs="$(kb_jobs)"
touch "$TQ/merged_fail"; events_before="$(cat "$EVENTS")"; kb_add
assert "merged list fails: exit 1"               test "$rc" = 1
assert "merged list fails: the message"          test "$out" = "$merged_failed"
assert "merged list fails: the queued job stays" test "$(kb_jobs)" = "$jobs"
assert "merged list fails: no event"             test "$(cat "$EVENTS")" = "$events_before"
assert "merged list fails: no temp file"         test -z "$(ls -A "$TMP/kb-tmp")"
rm -f "$TQ/merged_fail"
kb_clear; old_job failed 1 "older body"; old_job failed 2; kb_add
assert_not_contains "latest has no body: not the older one's" "$out" "keeping the body"
assert "latest has no body: none stored" test -z "$(kb_body)"
kb_clear; old_job failed 1 "older body"; old_job "done" 2 "merged body"; kb_add
assert_not_contains "latest is done: no body kept" "$out" "keeping the body"
assert "latest is done: none stored" test -z "$(kb_body)"
kb_clear; kb_add
assert_not_contains "no earlier job: nothing kept" "$out" "keeping the body"

# A body file that is given wins.
kb_clear; old_job failed 1 "earlier body"; : > "$TQ/gh.log"
out="$(Q add "$TMP/wt-kb" fix "Kb" "$TMP/kb-first.md")"
assert_not_contains "given body file: nothing kept" "$out" "keeping the body"
assert "given body file: it is stored" test "$(kb_body)" = "$(cat "$TMP/kb-first.md")"
assert "given body file: gh isn't called" test ! -s "$TQ/gh.log"

# With an open PR the job has no body file (run keeps the PR's); a closed or merged PR is not open.
kb_clear; old_job failed 1 "earlier body"; echo OPEN > "$TQ/pr_state"; kb_add
assert_not_contains "open PR: nothing kept" "$out" "keeping the body"
assert_contains "open PR: queued" "$out" "queued fix/kb"
assert "open PR: no body stored" test -z "$(kb_body)"
assert "open PR: no temp file"   test -z "$(ls -A "$TMP/kb-tmp")"
for state in CLOSED MERGED; do
  kb_clear; old_job failed 1 "earlier body"; echo "$state" > "$TQ/pr_state"; kb_add
  assert "$state PR: the body is kept" test "$(kb_body)" = "earlier body"
done
# gh can't list the PRs: one may be open, so nothing is guessed; a given body file needs no gh.
rm -f "$TQ/pr_state"
gh_failed="pr-queue: gh can't say whether fix/kb has an open PR, so whether to keep the earlier job's body: pass a body file"
kb_clear; old_job queue 1 "Not proven: none"; cp "$TMP/kb-brief.md" "$RQ/queue/1-fix-kb.brief"; jobs="$(kb_jobs)"
touch "$TQ/list_fail"; events_before="$(cat "$EVENTS")"; kb_add
assert "gh fails: exit 1"                test "$rc" = 1
assert "gh fails: the message"           test "$out" = "$gh_failed"
assert "gh fails: the queued job stays"  test "$(kb_jobs)" = "$jobs"
assert "gh fails: no event"              test "$(cat "$EVENTS")" = "$events_before"
assert "gh fails: no temp file"          test -z "$(ls -A "$TMP/kb-tmp")"
out="$(Q add "$TMP/wt-kb" fix "Kb" "$TMP/kb-first.md")"
assert_contains "gh fails, with a body file: queued" "$out" "queued fix/kb"
rm -f "$TQ/list_fail"

# Another branch's running job doesn't stop this one's re-queue.
kb_clear; old_job failed 1 "earlier body"
printf 'worktree=%s\nbranch=fix/kb-other\n' "$TMP/wt-kb" > "$RQ/running/1-fix-kb-other.job"
hold "$RQ/run.lock"
kb_add
release
assert "another branch runs: exit 0"     test "$rc" = 0
assert "another branch runs: the body"   test "$(kb_body)" = "earlier body"
rm -f "$RQ/running/1-fix-kb-other.job"

# With a brief and an open PR it is the PR's body that needs the line, not the earlier job's.
kb_pr_refused='pr-queue: the body of the open PR #7 has no "Not proven:" line, which a job with a brief needs: add one to the PR, outside a "Local end-to-end run" section, or pass a body file with one ("Not proven: none" is fine)'
kb_clear; old_job failed 1 "Not proven: none"; cp "$TMP/kb-brief.md" "$RQ/failed/1-fix-kb.brief"
echo OPEN > "$TQ/pr_state"; echo "no line" > "$TQ/pr_body"; kb_add
assert "open PR without the line, earlier body with it: refused" test "$out" = "$kb_pr_refused"
assert "open PR without the line: nothing queued" test -z "$(kb_jobs)"
assert "open PR without the line: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
echo "no line" > "$RQ/failed/1-fix-kb.body"; echo "Not proven: none" > "$TQ/pr_body"; kb_add
assert_contains "open PR with the line, earlier body without it: queued" "$out" "queued fix/kb"
assert "open PR with the line: no body stored" test -z "$(kb_body)"
rm -f "$TQ/pr_state" "$TQ/pr_body"

# With a brief the kept body needs the line, and the refusal names it, not its temp copy.
kb_refused='pr-queue: the body kept from the earlier job has no "Not proven:" line, which a job with a brief needs: pass a body file with one outside a "Local end-to-end run" section ("Not proven: none" is fine)'
kb_clear; old_job failed 1 "no line"; cp "$TMP/kb-brief.md" "$RQ/failed/1-fix-kb.brief"
events_before="$(cat "$EVENTS")"; kb_add
assert "kept body without the line: exit 1"      test "$rc" = 1
assert "kept body without the line: the message" test "$out" = "$kb_refused"
assert "kept body without the line: nothing queued" test -z "$(kb_jobs)"
assert "kept body without the line: no event"    test "$(cat "$EVENTS")" = "$events_before"
assert "kept body without the line: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
cp "$TMP/kb-first.md" "$RQ/failed/1-fix-kb.body"; kb_add
assert "kept brief and body with the line: queued" test "$rc" = 0
assert "kept brief and body: the body" test "$(kb_body)" = "$(cat "$TMP/kb-first.md")"
assert "kept brief and body: the brief" test -n "$(find "$RQ/queue" -name '*-fix-kb.brief')"
assert "kept brief and body: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"

# The body can't be copied, or stored: the queued job stays, and no temp file is left.
kb_clear; old_job queue 1 "queued body"; cp "$TMP/kb-brief.md" "$RQ/queue/1-fix-kb.brief"
echo "Not proven: none" >> "$RQ/queue/1-fix-kb.body"; jobs="$(kb_jobs)"
mkdir -p "$TQ/bodycp" "$TQ/bodymktemp" "$TQ/bodystore"
# bodycp: the copy of the .body fails. bodymktemp: the second temp file (the body's) can't be made. bodystore: the
# copy into the new job's .body fails.
# shellcheck disable=SC2016  # expands in the stubs
printf '#!/usr/bin/env bash\ncase "$1" in *.body) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v cp)" > "$TQ/bodycp/cp"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ ! -e "$TQ/mktemp.used" ] || exit 1\ntouch "$TQ/mktemp.used"\nexec %q "$@"\n' "$(command -v mktemp)" > "$TQ/bodymktemp/mktemp"
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\ncase "${!#}" in *.body) exit 1 ;; esac\nexec %q "$@"\n' "$(command -v cp)" > "$TQ/bodystore/cp"
chmod +x "$TQ/bodycp/cp" "$TQ/bodymktemp/mktemp" "$TQ/bodystore/cp"
for stub in bodycp bodymktemp bodystore; do
  msg="pr-queue: can't keep the body of the earlier job"
  [ "$stub" != bodystore ] || msg="pr-queue: can't store the body"
  rm -f "$TQ/mktemp.used"
  PATH="$TQ/$stub:$PATH" kb_add
  assert "$stub: says so"             grep -qxF "$msg" <<<"$out"
  assert "$stub: exit 1"              test "$rc" = 1
  assert "$stub: the queued job stays" test "$(kb_jobs)" = "$jobs"
  assert "$stub: no temp file"        test -z "$(ls -A "$TMP/kb-tmp")"
done
# The body is copied before gh is asked: a runner that takes the old job meanwhile doesn't lose it.
mkdir -p "$TQ/kbgh"
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\ncase "$*" in "pr list"*) mv %q.* %q 2>/dev/null ;; esac\nexec %q "$@"\n' "$RQ/queue/1-fix-kb" "$RQ/running/" "$TQ/bin/gh" > "$TQ/kbgh/gh"
chmod +x "$TQ/kbgh/gh"
out="$(PATH="$TQ/kbgh:$TQ/bin:$PATH" bash "$ROOT/scripts/queue/pr-queue.sh" add "$TMP/wt-kb" fix "Kb" </dev/null 2>&1)"
assert "body taken at gh: the old job was taken" test -e "$RQ/running/1-fix-kb.job"
assert_contains "body taken at gh: queued" "$out" "queued fix/kb"
assert "body taken at gh: with the body" grep -qx "queued body" <<<"$(kb_body)"
kb_clear

# --- an earlier job that moves while a re-queue looks for its --review, --tests, brief and body ---
# moving/sed: runs $TQ/on_move when $MOVE_AT/0-fix-other.job, another branch's job, is read for the $MOVE_NTH-th time
# ("all": each time). The names in that folder are listed by then, so a job that moves into it now isn't seen there. It
# counts the reads in $TQ/reads: each look reads each folder once; add reads running/ once before the first look.
# moving/cp: runs it before or after (MOVE_AT=before|after) the first copy of the earlier job's brief.
mkdir -p "$TQ/moving"
cat > "$TQ/moving/sed" <<EOF
#!/usr/bin/env bash
if [ "\${!#}" = "$RQ/\$MOVE_AT/0-fix-other.job" ]; then
  echo read >> "$TQ/reads"
  if [ "\$MOVE_NTH" = all ] || [ "\$(wc -l < "$TQ/reads")" = "\$MOVE_NTH" ]; then bash "$TQ/on_move"; fi
fi
exec "$(command -v sed)" "\$@"
EOF
cat > "$TQ/moving/cp" <<EOF
#!/usr/bin/env bash
hook() { if [ "\$MOVE_AT" = "\$1" ] && [[ "\$2" == */1-fix-kb.brief ]] && [ ! -e "$TQ/moves" ]; then bash "$TQ/on_move"; fi; }
hook before "\$1"; "$(command -v cp)" "\$@"; rc=\$?; hook after "\$1"
exit "\$rc"
EOF
chmod +x "$TQ"/moving/*
old_body="$(printf 'moved body\nNot proven: none')"
# moving_job <dir>: only one earlier job of fix/kb, in that folder, with --review high, --tests none, a brief and a body.
moving_job() {
  kb_clear; rm -f "$TQ/reads" "$TQ/moves" "$TQ/on_move"; old_job "$1" 1 "$old_body"; echo "moved brief" > "$RQ/$1/1-fix-kb.brief"
  sed -i 's/^review=$/review=high/; s/^tests=$/tests=none/' "$RQ/$1/1-fix-kb.job"
  for d in failed running "done"; do printf 'branch=fix/other\n' > "$RQ/$d/0-fix-other.job"; done
}
# move_add <folder or moment> <nth>: a re-queue while the job moves then.
move_add() { MOVE_AT="$1" MOVE_NTH="$2" PATH="$TQ/moving:$PATH" kb_add; }
# all_kept <name>: the new job has the earlier job's options, brief and body, and add's whole output says so.
all_kept() {
  local new; new="$(find "$RQ/queue" -name '*-fix-kb.job' ! -name '1-*')"
  assert "$1: exit 0" test "$rc" = 0
  assert "$1: the output" test "$out" = "pr-queue: keeping --review high from the earlier job
pr-queue: keeping --tests none from the earlier job
pr-queue: keeping the brief from the earlier job
$keeping
pr-queue: queued fix/kb ($(find "$RQ/queue" -name '*.job' | wc -l) in the queue of repo)"
  assert "$1: the same --review" grep -qx "review=high" "$new"
  assert "$1: the same --tests" grep -qx "tests=none" "$new"
  assert "$1: the same brief" test "$(cat "${new%.job}.brief" 2>&1)" = "moved brief"
  assert "$1: the same body" test "$(cat "${new%.job}.body" 2>&1)" = "$old_body"
  assert "$1: only the new job is in queue/" test "$(find "$RQ/queue" -name '*-fix-kb.*' | wc -l)" = 3
  assert "$1: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
}
moving_job queue; move_add "done" none
all_kept "nothing moves"
assert "nothing moves: one look" test "$(wc -l < "$TQ/reads")" = 1
while read -r from to at nth; do
  name="moves from $from/ to $to/ ($at)"
  moving_job "$from"; echo "echo moved >> '$TQ/moves'; mv '$RQ/$from'/1-fix-kb.* '$RQ/$to/'" > "$TQ/on_move"
  move_add "$at" "$nth"
  assert "$name: setup: it moved, once" test "$(cat "$TQ/moves")" = moved
  all_kept "$name"
  if [ "$to" != queue ]; then assert "$name: the earlier job stays there" test "$(find "$RQ/$to" -name '1-fix-kb.*' | wc -l)" = 3; fi
done <<'EOF'
running queue done 1
running queue before -
running queue after -
running failed failed 1
running failed done 1
running failed before -
running failed after -
queue running running 2
queue running done 1
queue running after -
EOF
# The job's files are apart: failjob moves the .job file first, stop_queue last.
moving_job running; mv "$RQ/running/1-fix-kb.job" "$RQ/failed/"; move_add "done" none; all_kept "only the .job file is in failed/ yet"
# The .job file is there already, and the brief and the body follow during the look.
moving_job running; mv "$RQ/running/1-fix-kb.job" "$RQ/failed/"
echo "echo moved >> '$TQ/moves'; mv '$RQ/running'/1-fix-kb.* '$RQ/failed/'" > "$TQ/on_move"; move_add before -
assert "brief and body follow the .job file: setup: they moved, once" test "$(cat "$TQ/moves")" = moved
all_kept "brief and body follow the .job file"
moving_job queue; mv "$RQ/queue/1-fix-kb.job" "$RQ/running/"; move_add "done" none
assert "only the .job file is still in running/: the brief" test "$(cat "$(find "$RQ/queue" -name '*-fix-kb.brief' ! -name '1-*')")" = "moved brief"
assert "only the .job file is still in running/: the body" test "$(cat "$(find "$RQ/queue" -name '*-fix-kb.body' ! -name '1-*')")" = "$old_body"
# It merges during the look: nothing is kept from a job that merged.
moving_job running; echo "mv '$RQ/running'/1-fix-kb.* '$RQ/done/'" > "$TQ/on_move"; move_add "done" 1
assert "merges during the look: queued" test "$out" = "pr-queue: queued fix/kb ($(find "$RQ/queue" -name '*.job' | wc -l) in the queue of repo)"
assert "merges during the look: no --review and no --tests" test "$(grep -cxE 'review=|tests=' "$(find "$RQ/queue" -name '*-fix-kb.job')")" = 2
assert "merges during the look: no brief and no body" test "$(find "$RQ/queue" -name '*-fix-kb.*' | wc -l)" = 1
# It moves in each look: add looks 10 times, then refuses. In the first 9 only: the 10th look counts.
to_and_fro="if [ -e '$RQ/running/1-fix-kb.job' ]; then mv '$RQ/running'/1-fix-kb.* '$RQ/failed/'; else mv '$RQ/failed'/1-fix-kb.* '$RQ/running/'; fi"
moving_job running; echo "$to_and_fro" > "$TQ/on_move"; events_before="$(cat "$EVENTS")"; move_add "done" all
assert "moves in each look: exit 1" test "$rc" = 1
assert "moves in each look: the message" test "$out" = "pr-queue: the jobs of fix/kb keep moving between the queue's folders, so the earlier job's options, brief and body can't be kept: run add again"
assert "moves in each look: 10 looks" test "$(wc -l < "$TQ/reads")" = 10
assert "moves in each look: no new job" test -z "$(kb_jobs)"
assert "moves in each look: the earlier job is whole" test "$(find "$RQ/running" -name '1-fix-kb.*' | wc -l)" = 3
assert "moves in each look: no event" test "$(cat "$EVENTS")" = "$events_before"
assert "moves in each look: no temp file" test -z "$(ls -A "$TMP/kb-tmp")"
moving_job running; echo "if [ \"\$(wc -l < '$TQ/reads')\" -lt 10 ]; then $to_and_fro; fi" > "$TQ/on_move"; move_add "done" all
all_kept "moves in 9 looks"
# A copy that fails with nothing moved is refused at once, with cp's own reason.
moving_job queue; mkdir -p "$TQ/cperr"; printf '#!/usr/bin/env bash\necho "cp: made-up reason" >&2; exit 1\n' > "$TQ/cperr/cp"; chmod +x "$TQ/cperr/cp"
MOVE_AT="done" MOVE_NTH=none PATH="$TQ/cperr:$TQ/moving:$PATH" kb_add
assert "a copy that fails: cp's reason, then the refusal" test "$out" = "cp: made-up reason
pr-queue: can't keep the brief of the earlier job"
assert "a copy that fails: one look" test "$(wc -l < "$TQ/reads")" = 1
kb_clear; rm -f "$RQ"/*/0-fix-other.job

# --- several earlier jobs: the latest --review and --tests win, each on its own (a job without one doesn't clear it) ---
# opts_job <dir> <time> <review> <tests>: an earlier job of fix/kb with these options.
opts_job() { old_job "$1" "$2"; sed -i "s/^review=\$/review=$3/; s/^tests=\$/tests=$4/" "$RQ/$1/$2-fix-kb.job"; }
# opts_kept <name> <review> <tests>: a re-queue without the options says that it keeps these, and the new job has them.
opts_kept() {
  kb_add; local new; new="$(find "$RQ/queue" -name '*-fix-kb.job' ! -name '[0-9]-*')"
  assert "$1: exit 0" test "$rc" = 0
  assert "$1: says so" test "$(grep keeping <<<"$out")" = "pr-queue: keeping --review $2 from the earlier job
pr-queue: keeping --tests $3 from the earlier job"
  assert "$1: the new job has them" test "$(grep -E '^(review|tests)=' "$new")" = "review=$2
tests=$3"
  kb_clear
}
opts_job failed 1 high on; opts_job queue 2 xhigh none; opts_kept "options in failed/ and queue/" xhigh none
opts_job failed 1 high on; opts_job failed 2 low none;  opts_kept "options of two failed jobs" low none
opts_job failed 1 high on; opts_job queue 2 "" none;    opts_kept "the later job has no --review" high none
opts_job failed 1 high on; opts_job queue 2 xhigh "";   opts_kept "the later job has no --tests" xhigh on

# End to end: a follow-up queued with a body file while the job waits for its checks opens a second PR with that body.
reset_pr; mkwt kbrun
printf 'First description\n' > "$TMP/kbrun-1.md"; printf 'Follow-up description\n' > "$TMP/kbrun-2.md"
cat > "$TQ/on_checks" <<EOF
echo more >> '$TMP/wt-kbrun/kbrun.txt'; git -C '$TMP/wt-kbrun' commit -qam more
bash '$ROOT/scripts/queue/pr-queue.sh' add '$TMP/wt-kbrun' fix Follow > '$TQ/follow-nobody' 2>&1
bash '$ROOT/scripts/queue/pr-queue.sh' add '$TMP/wt-kbrun' fix Follow '$TMP/kbrun-2.md' > '$TQ/follow' 2>&1
EOF
Q add "$TMP/wt-kbrun" fix "First" "$TMP/kbrun-1.md" >/dev/null; out="$(PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0 Q run)"
assert_contains "follow-up: refused without a body file" "$(cat "$TQ/follow-nobody")" "fix/kbrun is being processed now: its PR may merge"
assert_contains "follow-up: queued with one" "$(cat "$TQ/follow")" "queued fix/kbrun"
assert "follow-up: two PRs opened" test "$(wc -l < "$TQ/created.log")" = 2
assert_contains "follow-up: the second PR has its body" "$(cat "$TQ/pr_body")" "Follow-up description"

# A job re-queued without a body after a failed review opens its PR with the first body.
reset_pr; mkwt kbrev; echo "needs changes" > "$TQ/verdict"
printf 'The first description\n' > "$TMP/kbrev.md"
Q add "$TMP/wt-kbrev" fix "Rev" "$TMP/kbrev.md" >/dev/null; Q run >/dev/null
rm -f "$TQ/verdict"; echo fix >> "$TMP/wt-kbrev/kbrev.txt"; git -C "$TMP/wt-kbrev" commit -qam fix
rm "$TMP/kbrev.md"
out="$(Q add "$TMP/wt-kbrev" fix "Rev")"
assert_contains "after a failed review: says it keeps the body" "$out" "$keeping"
out="$(Q run)"
assert_contains "after a failed review: merged" "$out" "MERGED fix/kbrev"
assert_contains "after a failed review: the PR has the first body" "$(cat "$TQ/pr_body")" "The first description"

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
