# Tests

Every test of a change covers:

- User-visible messages, hints and failure reasons, with an assert on the text (e.g. the "gh not found"
  hint, `failjob` reasons).
- Both sides of each boundary (e.g. the 12-hour expiry, the 5-minute window, `ago`'s unit boundaries).
- Options passed on arrive where they should (e.g. `--idle` / `--projects` to the server, `timeoutMs`).
- Fallbacks, guards and early returns are run (e.g. `nproc || echo 2`, `!saving`, a source guard).
- Async races: a save or load still in flight while the user acts (e.g. a stale response, sign-out during a
  save, a double submit). The test holds the request and acts meanwhile.

Before `pr-queue.sh add`, run the queue's own test review of your branch, at most two runs (its mutation
check included):

1. Commit all your work. Then start the review with the Bash tool, with both `run_in_background: true` and
   `timeout: 7200000` (2 hours). The review takes up to an hour, and the lock lets one agent's review run at a
   time on the machine, waiting for it at most 50 minutes (`-w 3000`). The default timeout (10 minutes)
   stops the review, and the run is lost. If the task has a brief, keep `REVIEW_BRIEF=<brief file>`; if it has
   none, leave it out.

       REVIEW_BRIEF=<brief file> flock -w 3000 -E 2 ~/.local/state/pr-queue/agent-review.lock ~/code/clauderaptor/scripts/queue/review.sh --tests <worktree>

   Until it ends, don't edit or commit in the worktree: `review.sh` then fails with "moved or changed during
   the review".
2. When it ends, go by its exit code:
   - 0 (ready): `pr-queue.sh add` the branch as it is, with no new commit. The queue reuses the saved review
     while the branch's HEAD stays that commit.
   - 1 (needs changes) after the first run: fix its must-fix findings, commit, and go back to step 1.
   - 1 (needs changes) after the second run: fix its must-fix findings, commit, then `pr-queue.sh add` with no
     third run. The queue's own test review checks these fixes, so pass `--tests none` only if the queue's last
     failure line for the branch says to.
   - Any other (2: the review didn't run): `pr-queue.sh add` anyway.
3. Your report names each run's review file (its last line, "(saved to <file>)") and its verdict. After a
   second run that needs changes, it lists each of that run's must-fix findings as "fixed" (with the commit) or
   "left" (with the reason). For a run that didn't run, it
   says "test review didn't run: <reason>", with the reason from its `review:` line, or "the lock wait ran
   out" when it printed nothing.
