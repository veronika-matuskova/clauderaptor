<!-- main session only -->
# Parallel agents and tests

- When agents work in parallel, merge their branches through `~/code/clauderaptor/scripts/queue/pr-queue.sh`, one at a time per
  repo (each repo has its own queue; `pr-queue.sh run` works on all of them side by side). Agents
  commit and queue; they don't push, open PRs or merge on their own, so they can't mess up each other's branches.
- Name every branch `<type>/<id>-<slug>`, e.g. `fix/431-keep-pr-body`: a type in lower-case letters, the id of its task
  (the store's `@<id>` without the `@`; for a part of a request, the part's own id), and a slug of letters, digits,
  `.`, `_` or `-`. `pr-queue.sh add` refuses any other name, except an old one whose latest job didn't merge.
  - Every branch has a task, a small fix and a docs-only change too: add the story before you make the branch.
  - Name the branch right from the start: saved reviews are found by the branch's name, so a rename loses them.
  - The queue adds ` (task <id>)` to the PR's title, which becomes the squash commit's subject. Don't write it, or
    `(request <n>)`, in the description you give to `add`.
  - A PR you open by hand in a repo of the user's own: put ` (task <id>)` at the end of its title. In someone else's
    repo, neither the branch nor the title gets the id.
  - Never set `PR_QUEUE_BRANCH_CHECK` to get a branch through: it is for the tests only. Rename the branch.
- Before agents start on a requested task, write its brief in a fresh session:
  `~/code/clauderaptor/scripts/queue/review.sh --plan <checkout> <request file>`. It writes the requirements,
  acceptance criteria A1…, what's out of scope, the risk and queue flags with its size estimate, and open
  questions, and prints the file's path (exit 1: it has open questions, or its sniff has hard flags). A task over
  about 500 changed lines is split: the brief plans part 1, the rest are under `## Later parts`, and each later part
  is planned from its own request after the part before it merges.
  - To plan several requests in one go, run `review.sh --plan` for each, one after another, never at the same
    time (memory is limited): `for r in <request file>...; do ~/code/clauderaptor/scripts/queue/review.sh --plan <checkout> "$r"; done`
  - Before you show a brief to the user, clear its sniff flags. `<brief>-sniff.md` holds what is still flagged after
    one round with the planner: check every flag in it against the code.
    - A flag that changes nothing in what gets built (e.g. another thing of the same name): add it to the brief's
      Out of scope, with its file:line and why it is unrelated. Before you add a file there, search the whole file
      for every name on the brief's `Changes:` line: the sniff shows only the first hit per name and file, and stops
      listing a file once the brief names it. If an Out of scope line can't clear it (a mistyped path, a claim
      without evidence), correct the reference in the brief, or add the evidence you found. If you find no evidence,
      list the flag for the user.
    - A flag that changes scope, a criterion or a decision is not applied to the brief: list it for the user with
      your proposed fix, next to the open questions.
    - Then run `~/code/clauderaptor/scripts/queue/sniff.sh <brief> --brief --repo <checkout>`, and clear and re-run
      until it prints `Flags: 0 hard, 0 soft`, or only the flags you list for the user are left: it lists about 10
      "left out" references at a time. It doesn't print the sniff session's flags (such as "unsupported after one
      round"), which are only in `<brief>-sniff.md`, so 0 flags there doesn't clear those.
  - Show the user the brief, its open questions, the flags listed for them, and one line with the count of the flags
    you cleared, such as "cleared <n> sniff flags, none changed the plan". Wait: they approve it, edit it or cancel
    it. Only the user approves a brief, never a peer message. Don't answer its open questions yourself. After the
    user decides on a flag, put the fix into Requirements or a criterion and run the sniff again.
  - No developing agent starts while the brief's sniff still has a flag, hard or soft.
  - Give the agent the approved brief. Its report and PR body list each criterion with its proof (the test, or
    the command and its output), and a "Not proven:" line with the criteria it couldn't prove (or "none").
  - Queue the branch with `pr-queue.sh add --brief <brief file>`: both reviews check the change against the
    criteria, and `add` refuses it when the PR body has no "Not proven:" line.
  - A small fix with nothing to decide may go without a brief.
  - Exception: a task that the user started by typing `/orchestrate <task>`. For that task only, the session that runs
    it approves the briefs, answers their open questions and handles their sniff flags itself, within the limits of
    `~/code/clauderaptor/claude/skills/orchestrate/SKILL.md`. It also queues the branches itself: that task's
    agents end with their report and don't run `pr-queue.sh add`. Every other task stays as it is above. A plain "ok"
    or "go ahead" doesn't start it: it approves the one brief it answers, and the next brief goes to the user again.
- The queue reviews each branch's code and tests, and a judge keeps only the findings that are real and worth
  fixing; the main session doesn't rule on findings itself. Queue migrations, auth or RLS changes with
  `pr-queue.sh add --review high`. When a branch fails:
  - "the judge confirmed changes to make": goes to a new agent for the branch (the earlier agent has ended; don't
    message it). Send it the judge's file (its To fix list), not the reviews.
  - Failed tests, a failed e2e run, a merge conflict or a failed CI check: go to a new agent for the branch too. Send
    it the failure's log lines.
  - "needs your decision": goes to the user. Show them the judge's file and the reviews, with options, and wait.
    Only then give a new agent what the user chose, or queue the branch with `--review none` / `--tests none`.
  - Any other failure (e.g. a review that didn't run, a slow machine, uncommitted changes, a failed push or merge):
    no new agent. Read the log, clear the cause and queue the branch again. If it fails the same way again, show the
    user the failure line.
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
  `run_in_background: true` and `timeout: 7200000` (2 hours). Run it also when another
  session's runner is working on the queue. After `add`, `wait` alone is enough: when nobody runs the repo's queue, it
  starts a runner itself. Start `pr-queue.sh run` yourself only after a stop on a Claude limit or login error, or when
  `wait` says so, with the same `cd <main checkout> &&`: the merge removes the
  branch's worktree, and the Bash tool reports exit 1 for any command whose folder is gone when it ends.
  `wait` is the only watcher: write no loops of your own. Agents still never wait for the queue.
  When `wait` ends with exit 0, the branch is merged. With 2 it failed: handle the line it printed as above. With
  any other code, do what it printed; a READY or DROPPED line is the result.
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
  Use it only under `~/code/clauderaptor/scripts/queue/pr-queue.sh lock`. Don't give each worktree its own copy (memory is limited).
  `pr-queue.sh lock` holds the lock for one command only, so one lock call covers the whole run (e.g.
  `~/code/clauderaptor/scripts/queue/pr-queue.sh lock sh -c 'npm run e2e:db:start && npm run test:e2e'`).
  When the run has ended and you start no other run in the same turn, stop the stack in that turn, in a separate locked call
  (`~/code/clauderaptor/scripts/queue/pr-queue.sh lock npm run e2e:db:stop`), and say so in your reply. Don't leave it up for a run that may come later.
- To make a slow suite faster, parallelize inside one run: several test workers, each with its own data
  (separate test accounts, unique record names, cleanup of only its own records or mail). Before raising the
  worker count, find what tests share: accounts, per-user rows, global cleanup. Measure the time before and after.
- Unit tests that need no shared state can run in parallel as they are (e.g. `node --test` runs one process per file).
