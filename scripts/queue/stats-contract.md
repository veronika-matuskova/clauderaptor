# The queue's data contract with the stats app

`pr-queue.sh`, `review.sh` and `events.sh` write state files. The stats app (`stats.py`, which
ingests them, and `report.py`) reads them. The app and its tests are in a separate private repo, not in this one. This page lists what it reads, so that a change to the
queue's output can be checked against it. Anything not listed here is not read. (`report.py` also reads the
events file, for the step a running job shows, and `results.log` and the job files, as below.)

## Changing the queue's output

- A new event, or a new field, is safe to add once it is listed here. The stats app skips an event whose name
  it doesn't know (it stays in `events_raw`) and ignores a field it doesn't read.
- Renaming, removing or changing the meaning of an event, a field, a file or a message that is read here needs
  the stats app changed first (and its tests), then the queue.
- No test in this repo runs the stats app. The queue's own tests check what the queue writes, so a change that updates
  them passes here even when it breaks the app: check the change against this page.
- `tests/test_events.sh` fails when a queue script emits an event that has no `### ` heading below.

## Events

The events file is `events.jsonl` in `PR_QUEUE_DIR`, or the file `STATS_EVENTS_FILE` names. Each line is one
JSON object, written by `emit` in `events.sh`. `stats.py` keeps every line in `events_raw`, and
`rebuild_jobs()` uses only the events below (`KNOWN_EVENTS`). An event with another name is skipped, and so
is a field that isn't listed.

Common fields, on every event:

- `v`: the format version (1). Not read.
- `ts`: the time (UTC, with ms). Orders the events and gives every time the app shows.
- `event`: the name, as a heading below.
- `repo`, `branch`, `job_id`, `sha`: null when unknown. An event without a `job_id` makes no job. `job_id` ties
  an event to its job (its job file's name); `repo` and `branch` fill in the job.
- `pid`: the writing process. Not read.
- `truncated`: true on a line that was shortened to stay under 4 KB. Not read.

### `job_queued`

- `review`, `tests`: the flags the job was queued with, null when not given. Read: the job's review level and
  tests setting.
- `type`: the job's type. Not read.
- `sha` (common): the commit the job was queued at; compared with the commits that CI checked.
- Read by the report, for the step a running job shows.

### `job_started`

- No fields of its own. Read: the job's start time.
- It can come twice or more for one job: a stop on a Claude usage limit or login error puts the job back in
  `queue/`, and the next runner starts it again. The first one is the start time, so the job's times include the stop.
- Read by the report, for the step a running job shows.

### `main_merged`

- `result`: `conflict`, `merged` or `clean`. Not read.
- `files`: the conflicting files, on a conflict. Not read.
- Read by the report, for the step a running job shows.

### `review_started`

- `kind`: `code`, `tests` or `judge`. Read by the report, for the step a running job shows.
- `level`: the review level, null for tests and judge. Not read.

### `review_finished`

- `kind`: which review. Not read.
- `level`: the review level. Not read.
- `exit`: review.sh's exit code; 4 is a Claude usage limit and 5 a login error, both with the verdict `error`. Not read.
- `verdict`: `ready`, `needs changes`, `escalate` or `error`. Not read.
- `review_file`: the review file's name. Read: it links the review to its job.
- `cached`: true when the review was reused. Not read.

### `escalated`

- `reason`: why the user must decide. Read: the job's failure reason.
- `review_file`: the judge's file. Not read.

### `e2e_waiting`

- No fields of its own. Read by the report, for the step a running job shows.

### `e2e_started`

- No fields of its own. Read by the report, for the step.

### `e2e_finished`

- `rc`: the e2e run's exit code. Not read.

### `pr_opened`

- `pr`: the PR number. Not read.
- `new`: true when the PR was opened by this job. Not read.
- Read by the report, for the step.

### `checks_finished`

- `result`: `pass`, `fail`, `none` or `timeout`. Read: `pass` and `fail` make a row in `checks`.
- `failed`, `pending`: lists of check names. Not read.
- `polls`: how often the checks were polled. Not read.
- Read by the report, for the step a running job shows.

### `job_ready`

- `pr`: the PR number. Not read.
- Read: the job ended with its PR left open.

### `merged`

- `pr`: the PR number. Not read.
- `merge_sha`: the commit on main. Read: it links a merged branch to its commit.
- Read: the job ended merged.

### `job_failed`

- `step`: where the job stopped. Not read.
- `reason`: the failure reason (`replaced` means the job never ran, or was stopped by a Claude limit or login error
  after the branch was queued again). Read.
- `found`: the reviews that found changes to make, a list of `code` and `tests`. Read.
- Read: the job ended failed, or escalated if an `escalated` event came before.

## Review sidecars

`review.sh` writes `<review>.json` next to each review file, in `REVIEW_DIR` (default `reviews/` in
`PR_QUEUE_DIR`). `review_row()` reads these fields, and nothing else:

- `kind`, `branch`, `sha`, `level`, `verdict`, `session_id`: strings, used when not empty.
- `cost_usd`, `duration_ms`, `num_turns`: numbers.
- `tests_skipped`: true or false.
- `usage`: an object, of which `input_tokens`, `output_tokens`, `cache_creation_input_tokens` and
  `cache_read_input_tokens` are read.
- `finished`: the time the review ended.
- `by`: `agent` for an agent's own review, anything else is the queue's.
- `file`: the review file's name, used when there is no `.md` file.

Written but not read: `v`, `duration_api_ms`, `exit`, `model_usage`. A field that isn't listed is ignored.

## Brief sidecars

`review.sh --plan` writes a sidecar next to each brief, in `BRIEF_DIR` (default `briefs/` in `PR_QUEUE_DIR`).
`plan_sessions()` reads `kind`, which must be `plan`, and `session_id`: that session is a planner. The other
fields are ignored.

## Review files

The `*.md` files in `REVIEW_DIR`, parsed by `stats.py`. The `*-sniff.md` files sit in the same folder, and the
glob picks them up too (a row without a kind).

- The file name: `FILE_RE` (`<branch>-<sha>-<level|tests|judge>[-notests][-agent].md`) and `SUITE_RE`
  (`<repo>-suite-<sha>.md`) give the sha, the kind and the level.
- The first line: `HEADER_RE`, `# Review|Test review|Judgement|Test suite audit of <branch> at <sha> (<numbers>)`,
  with the cost, the time and the level.
- The findings: numbered lines, read by `finding_from()` for their severity, category, file and line, and a
  judge's `[CONFIRMED]`, `[DOWNGRADED]` and `[REJECTED]` rulings with the review each rules on.
- The mutations line: `Mutations: <n> tried, <n> caught, <n> survived`.
- The verdict: the last line `Verdict: ready|needs changes|escalate`.
- The lines before it, `Left open: <bug|ask> | <file:line> | <what happens>`, the real findings that don't block.
  Not read, and no finding of their own.

## `results.log`

`results.log` in each `repos/<repo>/` folder, and the old single queue's in `PR_QUEUE_DIR`. Each line is
`<time> FAILED <branch>: <text>`, `<time> MERGED <branch>: <text>`, `<time> READY <branch>: <text>` or
`<time> DROPPED <branch>: <reason>`. A DROPPED line is written by `pr-queue.sh drop`, for a failed branch whose task
was dropped, to a repo's log only, with no event. Three readers; the last one is not built yet:

- `stats.py`: for the time before a repo had events, these lines make the jobs.
  - A failed line's text gives the reason, by the first of the `REASONS` patterns it contains (for example
    "the judge confirmed", "merge conflict", "git push failed"). Changing such a message changes the reason.
  - "needs your decision" in a failed line makes it a judge failure.
  - `(review: <file>)`, `(test review: <file>)` and `(judge: <file>)` parts name the review files a job found
    changes in, to link them to the job.
  - It doesn't read DROPPED lines.
- `report.py`, live on every render, for "Needs attention": the last FAILED line of each branch, with its time
  and text, unless a later MERGED, READY or DROPPED line of the branch follows it, the branch has a queued or running job,
  or a done job was queued after the line. At most 5 lines per repo, newest first. A text with "needs your
  decision" is shown as a badge. With no `results.log` the list is empty.
- The app will also read, for the running `/orchestrate` runs it shows:
  - from a MERGED line, `<time> MERGED <branch>: #<pr> as <sha>`: the time, the branch and the PR number.
  - from a branch's name, `<type>/<id>-<slug>`: the task id.

## Other state

- Job files: `<job_id>.job` in the `queue`, `running`, `done` and `failed` folders of `repos/<repo>/`, and in
  the old single queue's folders (`legacy/` and the same folders in `PR_QUEUE_DIR`). The job id is the file's
  name, which starts with the queue time in nanoseconds. Lines read by `stats.py`: `worktree`, `branch`, `type`,
  `description`. `report.py` reads the `queue`, `running` and `done` folders (not `failed`) and only `branch`: a
  running job's row, and which branches have a job queued or running or done. A job can go back from `running/` to
  `queue/`, under the same name: when a Claude usage limit or login error stops the queue. A job that `run` moves to `failed/`
  without a result gets the line `abandoned=1`, for `pr-queue.sh wait`; the stats app doesn't read it. A merged job whose list
  of findings left open (below) couldn't be saved in full gets the line `left_open_failed=1`, also for `wait`. Not read.
- `repos/<repo>/done/<job_id>.left-open`: the `Left open:` lines that still applied when the job's branch merged, for
  `pr-queue.sh wait`; no file without one. Not read.
- `repos/<repo>/checkout`, the file `checkout`: it holds the path of the repo's main checkout, whose git history is read.
- `repos/<repo>/stopped`: why a repo's queue is stopped, one line, for `pr-queue.sh status` and `wait`. Not read.
- `repos/<repo>/runner.log`: the output of the runners that `pr-queue.sh wait` started. Not read.
- Job logs: `repos/<repo>/logs/**/*.log` and the old queue's `logs/`. Read: the `== <time> <branch>` line that
  starts each round, and the `(saved to <file>)` line of a review, for the time of a review without a sidecar.

## Environment variables

These move the files above: `PR_QUEUE_DIR` (the queue's state; default `pr-queue` in `XDG_STATE_HOME`, else
`~/.local/state`), `STATS_EVENTS_FILE` (the events file), `REVIEW_DIR` (the review files and sidecars),
`BRIEF_DIR` (the brief sidecars) and `XDG_STATE_HOME`. The stats app reads the same variables, so setting one for
the queue and not for it points them at different places.
