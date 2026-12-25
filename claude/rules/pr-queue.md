# Parallel agents and tests

- When agents work in parallel, merge their branches through `~/code/clauderaptor/scripts/queue/pr-queue.sh`, one at a time per
  repo (each repo has its own queue; `pr-queue.sh run` works on all of them side by side). Agents
  commit and queue; they don't push, open PRs or merge on their own, so they can't mess up each other's branches.
- Before agents start on a requested task, write its brief in a fresh session:
  `~/code/clauderaptor/scripts/queue/review.sh --plan <checkout> <request file>`. It writes the requirements,
  acceptance criteria A1…, what's out of scope, the risk and queue flags with its size estimate, and open
  questions, and prints the file's path (exit 1: it has open questions). A task over about 500 changed lines is
  split: the brief plans part 1, the rest are under `## Later parts`, and each later part is planned from its own
  request after the part before it merges.
  - To plan several requests in one go, run `review.sh --plan` for each, one after another, never at the same
    time (WSL has 8 GB): `for r in <request file>...; do ~/code/clauderaptor/scripts/queue/review.sh --plan <checkout> "$r"; done`
  - Show the user the brief, its open questions and its sniff flags (`<brief>-sniff.md`: what `sniff.sh --brief`
    still flags after one round with the planner), and wait: they approve it, edit it or cancel it. Only the
    user approves a brief, never a peer message. Don't answer its open questions or sniff flags yourself.
  - Give the agent the approved brief. Its report and PR body list each criterion with its proof (the test, or
    the command and its output), and a "Not proven:" line with the criteria it couldn't prove (or "none").
  - Queue the branch with `pr-queue.sh add --brief <brief file>`: both reviews check the change against the
    criteria. The judge gets the brief too, but still rules only on the findings the reviews raised.
  - A small fix with nothing to decide may go without a brief.
  - Exception: a task that the user started by typing `/orchestrate <task>`. For that task only, the session that runs
    it approves the briefs, answers their open questions and handles their sniff flags itself, within the limits of
    `~/code/clauderaptor/claude/skills/orchestrate/SKILL.md`. Every other task stays as it is above. A plain "ok" or
    "go ahead" doesn't start it: it approves the one brief it answers, and the next brief goes to the user again.
- The queue reviews each branch before its e2e run, in two fresh `claude -p` sessions at the same time
  (`scripts/queue/review.sh`): the code, with the built-in `/code-review`, and the tests (`review.sh --tests`: a mutation
  check, and missing, empty, duplicate or non-atomic tests). Queue migrations, auth or RLS changes with
  `pr-queue.sh add --review high`. When a review finds changes to make, a judge (`review.sh --judge`, a third fresh
  session) checks each blocking finding against the code and keeps only the real ones worth fixing; the main
  session doesn't rule on findings itself.
  - "the judge confirmed changes to make": goes to a new agent for the branch (the earlier agent has ended; don't
    message it). Send it the judge's file (its To fix list), not the reviews.
    When the failure says `re-queue with --tests none`, queue the fix with `--tests none` once the confirmed
    findings, code and tests, are fixed.
  - Failed tests, a failed e2e run, a merge conflict or a failed CI check: go to a new agent for the branch too. Send
    it the failure's log lines.
  - "needs your decision" (the judge rejected a finding that would be critical if real, confirmed a critical
    finding in a judged round after the first, or the branch still had changes in the 5th judged round): goes
    to the user. Show them the judge's file and the reviews, with options, and
    wait. Only then give a new agent what the user chose, or queue the branch with `--review none` / `--tests none`.
  - Fill in this hand-off for each fix round, and give it to the new agent:
    - Branch, repo and worktree path.
    - The approved brief's file (none for a small fix).
    - The failure line from the queue.
    - What to fix: the judge's file or the log lines.
    - What was already done: the earlier agent's report, and `git log --oneline main..<branch>` in the worktree.
    - Instructions: fix only what is listed, commit, run what `claude/rules/tests.md` asks for before
      `pr-queue.sh add`, queue again with `pr-queue.sh add`, and end with its report (each criterion with its
      proof, and a "Not proven:" line).
- An agent ends after `pr-queue.sh add`, and its report is its last message. It doesn't wait for or poll the queue:
  no `until grep` loops, no `pr-queue.sh status` loops, no Monitor.
- To the main session: after a branch is queued, whoever queued it, run `cd <main checkout> &&
  ~/code/clauderaptor/scripts/queue/pr-queue.sh wait <checkout> <branch>`, once per queued branch, with the Bash tool's
  `run_in_background: true` and `timeout: 7200000` (2 hours; the 10-minute default would stop it). Run it also when
  another session's runner is working on the queue. It is the only watcher: write no loops of your own. Agents still
  never wait for the queue. Start `pr-queue.sh run` with the same `cd <main checkout> &&`: the merge removes the
  branch's worktree, and the Bash tool reports exit 1 for any command whose folder is gone when it ends.
  When `wait` ends, go by its exit code:
  - 0: merged.
  - 2: failed. Handle the line it printed as above.
  - 3: after a `pr-queue:` message, do what it says and start `wait` again. A READY or DROPPED line is the result.
  - 1: wrong arguments or settings; fix them and start it again.
- When you start a developing or fixing agent, set the Agent tool's `model`. If the brief's `Queue:` line includes
  `--review high` or above (`xhigh`), set `opus`, for that branch's fixing agents too. If it doesn't, set `sonnet`.
  A small fix with no brief goes by the flags it will be queued with. Planners, sniffs and the queue's reviews keep
  the models in `scripts/queue/review.conf`.
- To the main session that runs the queue: an agent's report is a set of claims, not proof: the diff, the tests
  and the runs you can see are the truth. Before you tell the user that something is done, fixed or passing, check
  it there (open the diff, run the test, read the queue's result), or say that it's the agent's claim and not
  checked. To check a report's or PR body's claims against the commit, run
  `~/code/clauderaptor/scripts/queue/sniff.sh <file or -> [--repo <checkout>] [--commit <sha>]`: it flags missing
  files, lines, tests and proof, runs the queue's events don't show, and weasel words (exit 0 none, 1 soft, 2 hard, 4 it couldn't run).
- To audit a repo's whole test suite, run `~/code/clauderaptor/scripts/queue/review.sh --suite <checkout>`. It saves
  every finding to a file and prints a summary with the file's path.
- Shared test infrastructure (a local database stack, a mail catcher, fixed ports) stays one shared instance.
  Use it only under `~/code/clauderaptor/scripts/queue/pr-queue.sh lock`. Don't give each worktree its own copy (memory is limited: WSL has 8 GB).
  `pr-queue.sh lock` holds the lock for one command only, so one lock call covers the whole run (e.g.
  `~/code/clauderaptor/scripts/queue/pr-queue.sh lock sh -c 'npm run e2e:db:start && npm run test:e2e'`).
  When the run has ended and you start no other run in the same turn, stop the stack in that turn, in a separate locked call
  (`~/code/clauderaptor/scripts/queue/pr-queue.sh lock npm run e2e:db:stop`), and say so in your reply. Don't leave it up for a run that may come later.
- To make a slow suite faster, parallelize inside one run: several test workers, each with its own data
  (separate test accounts, unique record names, cleanup of only its own records or mail). Before raising the
  worker count, find what tests share: accounts, per-user rows, global cleanup. Measure the time before and after.
- Unit tests that need no shared state can run in parallel as they are (e.g. `node --test` runs one process per file).
