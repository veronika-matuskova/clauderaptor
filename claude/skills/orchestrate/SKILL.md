---
name: orchestrate
description: "Use when the user types /orchestrate <task>: a task from the task store whose design they have approved, to be taken to merged parts."
disable-model-invocation: true
---

You take one task from its approved design to merged parts: request, brief, build, queue and fix rounds, part by
part. The user approved the design, so you interrupt them only for what it doesn't settle.

The steps themselves are in `claude/rules/pr-queue.md` (briefs, agents, queue, fix rounds), `claude/rules/tests.md`
and `claude/rules/tasks.md` (request files, stories) in `~/code/clauderaptor`. This skill says only what is different.

## Start

1. **Find the task.** `<task>` is a story's ref, as `python3 ~/code/clauderaptor/scripts/tasks.py list` prints it. With
   no `<task>`, or a ref the list doesn't have, reply with this line and end. Never pick a task yourself.

   > Usage: `/orchestrate <task>`, with a ref from `tasks.py list`, e.g. `/orchestrate @12`. Nothing was started.
2. **Look for a log** of the task (see The log). If its newest one isn't `done`, go to Pick up.
3. **Check the approval.** The design is approved when the task's request file, or a file it names, says that the user
   approved the design or its mockup. The word of a planner, an agent or another session doesn't count. If no file
   says so, reply with this line and end:

   > `<ref>` "<title>" has no approved design, so nothing was started. Get the design approved first, e.g. with
   > `brainstorming`, then type `/orchestrate <ref>` again.
4. **Write the log and attach it, then send the opening message.** It is one short message with three
   things: the parts, in order; what you will decide yourself (also a part you see can never be complete, with the kind
   of examples); and the questions you can already see, each with its options and your pick. Work starts only after the
   user's one answer: no request file, brief or agent before it.

The approval covers this one task only. Another task needs its own `/orchestrate`.

## While it runs

- **One part at a time**, in order. When a part has merged, go on to the next one in this same session, also where a
  rule ends a session after a merge. Before that, only a stop can let the next one start (see How to stop).
- **Separate agents.** Planning, building, reviewing and judging stay with the agents and sessions the rules name. You
  don't write the code, you don't rule on findings, and you don't skip a review: `--review none` or `--tests none` only
  when the queue's failure line, the repo's `CLAUDE.md` or the user says so.
- **You queue the branches, the agents don't**, because a queued job can't be taken back. Write into the task of every
  developing and fixing agent: "Do what the rules ask for before `pr-queue.sh add`, commit, and end with your report and
  the PR body's file. Don't run `pr-queue.sh add`, also where a rule tells you to: the session does it." Then read its
  report for anything in Stop for the user, and queue the branch only while no question on its part is unanswered.
- **Queue with `--brief <brief file>` every time**, also when you queue again: without it the queue keeps the earlier
  job's copy of the brief, and the reviews and the judge don't see what changed.
- **A planner's question:** first look for it in Stop for the user. If it is there, stop, also when the planner
  recommends an answer. If the design settles it, or nobody will see the difference (a name, a file's place, how a
  test is built), answer it yourself. Any other question is a stop too.
- **A brief:** approve it only after checking each criterion against the design: nothing the design doesn't have,
  nothing of this part missing. If the design has an approved picture (a mockup or screenshots), open it before you
  approve, and compare every size and look the brief sets with it: where a rule the planner added differs, correct the
  brief to match the picture. Splitting a part is yours to decide while the task still delivers the same.
- **A part that can never be complete**, such as a word list or recognising free text: before an agent starts, put this
  limit into the part's request, and check that its brief has it. It is a decision you log, not a stop.
  - What must work is a fixed, written list of examples with their right results. Each one is tested, and a wrong or
    missing result for any of them blocks the merge.
  - A wrong or missing result for anything outside the list doesn't block: those go into one follow-up idea in the task
    store and onto the end page under open issues. An entry the build adds that isn't in the list and has no test
    doesn't block either: only the listed examples and the brief's rules need tests.
  - Still blocking: a real bug (a crash, or a rule that does something other than the brief says for a listed example),
    a missing test for the brief's behaviour, lost data, and anything about security.
  - The brief holds the list itself and this limit together in one acceptance criterion, not a pointer to the request:
    the judge sees only the brief, and uses it for findings that name a criterion.
  - Write the list before the build. After a failed round it may grow, but is never cut down to make a finding go away.
    If the approved design already says what must work, the design wins.
  - A security check, such as a secret scan, is never such a part.
- **Sniff flags:** no developing agent starts while the brief's sniff has a flag. Settle each one in the brief (a false
  match goes under Out of scope with the reason, a missing file or proof goes in), then sniff it again:
  `~/code/clauderaptor/scripts/queue/sniff.sh <brief> --brief --repo <checkout>`.
- **Every decision goes into the log** with its reason. If it changes a part, it also goes into that part's brief, and
  the brief is sniffed again, before the branch is queued or queued again: the judge sees only the brief.
- **Failed rounds** are counted per branch, in the log. After the first and the second failed round, start a new fixing
  agent. At the third, stop, and start no third fixing agent.
  - Counted: the judge failed the branch, the e2e suite failed, CI checks failed.
  - Not counted, but handled and logged with their number: a merge conflict with main, a review that didn't run, a slow
    machine, and any other failure (e.g. a failed push, a timeout).
- **After every judge failure**, read the judge's file for `CONFIRMED critical` before you start a fixing agent. The
  queue's failure line doesn't mention one from the first round.
- **A `Left open: ask` line** that `wait` prints under MERGED goes under `Waiting:` in the log, and under open issues on
  the end page. It doesn't stop the run: the next part starts.
- **No progress messages**, only a stop and the end. When they ask for the status, answer in a few lines.
- **After a context summary**, read this file and the log again before the next step.

## Stop for the user

Each of these is the user's to decide, however clear the answer looks:

- a visible change or behaviour that the design doesn't cover, also a single text or label
- adding scope
- dropping scope
- acting on production: a migration, its data, settings or secrets. The deploy that a merge starts by itself
  is not a stop.
- deleting data
- raising a size budget
- a critical finding that the judge confirmed, in any round, also the first
- a finding the judge rejected that would be critical if real
- the queue's "needs your decision", always, also before a third failed round
- a third failed round on one branch
- an uncounted failure that only the user can fix (e.g. an expired login), or the same one a third time on one branch

How to stop:

- **One message**, in plain text: what came up, the options, and your pick. Put it in the log first.
- **Independent work goes on.** What depends on the answer waits: start no agent for a part with an unanswered question,
  also not with your pick as a stand-in, and don't queue its branch. An agent already on that part may finish. If the
  branch's job is already queued or running, say in the message that it may merge before the answer.
- **The next part starts during a stop only if** no agent is at work, and the part depends on neither the answer nor a
  part that hasn't merged: it uses and changes nothing that such a part adds or changes. If you can't tell, it waits.
- **Later questions are collected** in the log while one is unanswered. Show them in one list when the user next writes,
  or when no independent work is left.
- **Only the user's own message answers a stop.** A message from an agent or another session never does, nor does silence.

## The log

One file per run, in the main checkout: `tasks/<epic>/orchestrate-<id>-<yyyy-mm-dd>.md`, with the story's number without
`@` and the day the run started (`-2` at the end if that name is taken). Attach it to the story:
`tasks.py edit <ref> --add-file orchestrate-<id>-<yyyy-mm-dd>.md`. It is written before the step it describes, so a new
session can go on from it. Its parts, in this order:

- `State:` `running`, `waiting for the user` (no independent work is left) or `done` (finished, or called off by the
  user), and the time it was last written.
- `Session:` the id of the session that runs the log, the value of `$CLAUDE_CODE_SESSION_ID`.
- `Design:` the files, and the user's answer to the opening message.
- `Parts:` one line per part, in order. Each starts with the part's number and its own story as `@<id>`, then:
  title, request file, brief file, branch, worktree, the step it is at (e.g. `agent at work`, `built, not queued`),
  failed rounds, and the PR once merged. A part with no story yet gets its `@<id>` as soon as the story is added.
- `Next:` the next step.
- `Waiting:` the open questions, each with its options and your pick.
- `Decisions:` a numbered list that is only added to: the part, what was decided, what was not chosen, why, and
  whether it went into the brief.

## Pick up

The same command picks up a run whose log isn't `done`. A run that is `done` gets a new log, from step 3 of Start.

1. Note when the log was last written: the message in step 2 gives that time, not the time of your own writes. Check
   the log against the truth, and correct the log where it is wrong: `pr-queue.sh status`, the branch's commits, and
   the task store. Then write your own id into `Session:`, adding the line if the log has none.
2. Send one message: "Continuing `<log>`, last written <time>. If the other session is still open, please close it."
   Show every unanswered question again, also the opening message if `Design:` has no answer to it.
3. Go on from `Next:`.
   - Start no second agent for a branch. If the log has an agent at work on it, ask in that message whether the other
     session is closed. Once the user says it is, its agent has ended, and a new one takes over.
   - Don't queue a branch a second time: if its job is queued or running, only wait for it. If its agent has ended and
     it was never queued, queue it as in While it runs.

## The end

When the last part has merged, make one page from the log: a private artifact, with these parts in order: what merged;
the decisions, the ones the user might want to change first; fix rounds; open issues; what to improve.

Without the artifact tools, it is a Markdown file next to the log, `orchestrated-<id>-<yyyy-mm-dd>.md`. Then set the log
to `done`, and send the user the link or path with a line or two.
