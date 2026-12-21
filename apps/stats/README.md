<p align="center"><img src="logo.png" alt="clauderaptor stats logo: a raptor with glasses and a clipboard pointing at three little raptors" width="192"></p>

# clauderaptor stats

How effective the PR queue is: why rounds failed, review cost, the cost per review kind and level, tokens from
the Claude transcripts. It reads the queue's
state and the transcripts into a local SQLite db and renders it as one self-contained HTML page, opened in its own
Edge app window under WSL.

## Install

    ~/code/clauderaptor/apps/stats/install.sh

It links `raptor-stats` into `${XDG_BIN_HOME:-~/.local/bin}` (and says so if that folder isn't on your PATH).
Nothing is copied, so a `git pull` of clauderaptor updates the app. `install.sh --uninstall` removes the link.

## Use

    raptor-stats [--windows-user NAME]

collects fresh stats (`stats.py ingest`), writes the report (`report.py`) and opens it from a small local
server (`serve.py open`). The parts on their own: `stats.py` (ingest, `stats.py -h`), `report.py` (render,
`report.py -h`; `report.py --open` opens the plain file, without Refresh) and `serve.py` (`serve.py -h`).

## Refresh

The top bar of every page has a **Refresh** button and the time of the last ingest. Refresh runs the ingest and
rebuilds all pages, then reloads the page you are on; an error shows next to the button (the details are in
`serve.log`).

The button needs `serve.py`, which `raptor-stats` starts in the background: Python's standard library only, on
`127.0.0.1` and a free port, for this stats folder. Running `raptor-stats` again while it is up reuses it and
opens another window, unless the stats app's code changed since it started (a hash of the folder's `.py` files,
kept in `serve.json`): then it stops that server and starts a new one. Until then the old server answers Refresh,
and a page it doesn't know, with "the stats app was updated: run raptor-stats again". It answers only with a random token that it keeps in `serve.json` (0600) in the stats
folder, only for a Host of `127.0.0.1:<port>` or `localhost:<port>`, and a POST only from its own page. Edge gets
a one-time link, not the token. The page's script runs under a CSP nonce and can talk only to that server. The
page sends a heartbeat every minute; the server stops 10 minutes after its last request (`--idle`), so soon
after the window closes. Opened as a plain file, the page has no script and the button stays hidden.

The server serves Queue now at `/` (the `--out` file, `report.html`) and every other page at `/<file>` (Queue
stats at `/queue-stats.html`, Tasks at `/tasks.html`, Done at `/done.html`, from the files next to `report.html`), each with the token; the sidebar's links on a
served page carry it. Any other path is 404, and Edge's one-time link opens only `/`.

## Layout

The app is a set of pages in a shadcn-like look. Each has the same top bar and the same sidebar. The top bar (56px)
shows a breadcrumb, "PR queue / <page>", and on the right the last ingest, the **Theme** picker and **Refresh**. The
sidebar (248px, on the left) starts with the logo and the name "clauderaptor stats", then lists the categories and
their pages, so far "PR queue" with **Queue now** (`report.html`) and **Queue stats** (`queue-stats.html`, next to
it), "Work" with **Tasks** (`tasks.html`, next to it, see Tasks below) and **Done** (`done.html`, next to it, see Done below), and "Knowledge" with **KB** (`kb.html`, next to it, see KB below), and under each page the links to its sections (Queue now has only one, so none). Categories and pages can be
folded (a page with sections by its chevron); the served pages remember what is folded while the window is open.
Each section is a card that can be collapsed by clicking its heading, and the served page remembers collapsed
sections across Refresh (the plain file starts with all open).

From a 1420px window (the 248px sidebar leaves 1172px for the page) Queue stats shows two columns: Before and after, Cost and
tokens and Timeline span both, Rework sits next to Review value, and Data comes last. Charts never
render larger than in one column (722px); tables use the section's full width. The theme picker in the top bar
switches between Default (light or dark, as the system is set) and Iris (skydeck's palette, MIT), which is dark only;
the served page keeps the choice in a cookie on 127.0.0.1, so it survives Refresh and a new `raptor-stats` run (which
gets a new port).

## KB

The **KB** page (category Knowledge, `kb.html`) lists the knowledge-base articles, newest first, with a reading pane on
the same page. The first article shows at first; clicking another in the list shows that one, without a script
(`:target` in CSS), and the address (`kb.html#kb-a-<slug>`) keeps it across a reload.

- Where the articles live: one file per article, `kb/<slug>.md` (the private repo's `kb/`, reached through the
  `kb` link in the main checkout). The page is private like the stats: `kb.html` is in `.gitignore` and the
  pre-commit hook refuses it.
- The header: a `---` first line, then `title`, `date` (YYYY-MM-DD), `question` and `tags` (`[a, b]` or a `- a` list),
  and a closing `---`. An article with a broken header is still listed, marked with a "problem" badge and the
  problems found (no header, no date, ...).
- Diagrams: an image line `![caption](name.svg)` whose file sits next to the article is inlined as a cleaned SVG
  (no script, no links); a missing or invalid file shows the caption and is listed as a problem.
- How the folder is found: `report.py --kb-dir PATH`, else `$CLAUDERAPTOR_KB_DIR`, else `kb/` of the main checkout
  (git's common dir, so also from a worktree). `serve.py` runs `report.py` without `--kb-dir`, so the served app
  uses the variable or the default.
- Empty page: never an error and every other page is still written. The section then holds one line: `Can't find
  the KB folder: give --kb-dir or set CLAUDERAPTOR_KB_DIR.` (no git), `No KB folder at <path>: ...` (missing),
  `No articles in <path> yet.` (empty) or `Can't read the KB folder <path>: <reason>.` (an unreadable file).

## Queue now

The Queue now page, the one the window opens on, shows what the PR queue is doing right now. Each repo is a card
in a grid (one column on a narrow window, more when there is room). The card's header has the repo's name and its
counts: "running", "queued" and "needs your decision", each shown only when it isn't 0 (the decision count counts
the rows shown, so at most 5). Below it, three row lists: Running (the branch, its step - merging main, code
review, test review, judge, e2e, waiting for CI, merging - and for how long), Queued (the branches in order,
numbered, with their wait) and Needs attention (the last failures that nobody has re-queued yet, 5 per repo, with
"needs your decision" marked and the reason under the branch). A repo with nothing running, queued or failed says
"Nothing running or queued.". It is read from the queue's files (`$PR_QUEUE_DIR`) each time the report is built,
not from the db, so Refresh shows the current queue; "As of" says when that was.

## Agents' reviews

Each review's sidecar says who ran it: `"by": "queue"` when `pr-queue.sh` ran it (`REVIEW_BY=queue`), else
`"by": "agent"`, an agent's own `review.sh` run before it queues the branch. `stats.py` keeps it as `reviews.run_by`
(a review without the mark is the queue's). The queue's numbers count only its own reviews: Review
value's cost per kind and level, the test rows of Before and after and the Timeline. Review value lists the agents' reviews in a
table of their own, "Agents' reviews before queueing" (a suite audit, which the queue never runs, is listed there
too), with how many the queue reused as "already reviewed as ready": a reused review keeps the agent's mark. Their
cost still counts toward their branch's in Cost and tokens. When the queue reviews a commit again whose agent
review said "needs changes" (main hasn't moved), the queue's review replaces the agent's file and sidecar: that
agent review leaves the stats, and its session's cost moves to the agent estimate from the transcripts. Their cost also counts in the cost row of Before and after.

## Milestones

A milestone is a commit on a repo's main that splits the stats into periods, such as the merge of a rule change.
The report's "Before and after" section is one table with a column per period, oldest to newest: "Start", then
one column per milestone, headed by its name and date, running to the next milestone (or now). Its six rows, each with
its n in small text: weak tests found per test review (mutation findings); the mutants the tests missed, the share
of the mutants the test reviews tried that survived (over the test reviews that report counts, which are its n;
"no mutants tried" when they tried none); the share of test-review and of code-review findings the judge kept;
the branches through on the first try; and last, "Cost per merged branch (estimate)": the transcript cost of
every session except the reviews' own (by `role_eff`, so a review's subagents are left out too), by when the
session started, plus the cost of the code, test and judge reviews (the queue's and the agents'), by when they
finished, divided by the jobs merged in the period, by when they ended. These three times are each item's own, not
the branch's first-round start. A period with fewer than 5 merged branches, or with no transcript cost at all,
shows a dash. A long session counts wholly in the period it started in, so short periods can move a lot.

A branch is through on the first try when its first round has finished (merged, ready, failed or escalated; a
first round still queued or running doesn't count yet) and merged (or ended ready, with the PR left open). A
branch whose first round failed is not, even when a later round merges it.

How to read it:

- Columns are periods. A column starts at the milestone in its heading and ends at the next one's time. Milestones
  with the same time share one boundary and one column, whose heading names them all.
- A branch counts by when its first round started (the round-1 job's start, else its queue time, else its end), so a
  branch started before a milestone stays in the earlier column even when it merges after it; its reviews count
  with it, and a review without a job by its own time. A start exactly at a milestone's time is in the column it opens.
- An arrow (green for better, red for worse than the previous period; hover for the words) shows from the second
  column on, when both values are numbers and differ as shown. Lower is better for the first two rows and the last, higher for
  the three between.
- The small n is how many branches, reviews or rulings the value is over. Below 5 the cell shows a dash, and
  hovering it says "not enough data" (or "no mutants tried").
- The table counts all repos, including the reviews and rulings that have no repo.
- Under the table: what each row measures, then the milestones, each with its note folded. A milestone not on main
  yet has no column and is listed as "not on main yet".

To add one, append an entry to `apps/stats/milestones.json` (a committed list, `[]` at first) once its commit is
on main, and run `raptor-stats` (or Refresh):

    [{"name": "test rules (17a-17c)", "repo": "clauderaptor", "commit": "<sha of the last merge>"}]

An optional `"note"` says in a sentence what changed there; the report's "Before and after" shows it, folded, in the milestone list.

Its time is that commit's time on the repo's main; until the commit is there, the report lists it as "not on main
yet".

## Tasks
`tasks.py` is a small task store for the sessions of this machine: epics, and stories that can nest. The db is
`$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db`, else `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db`. Like
the stats db it is never written inside a git checkout (exit 2).

    apps/stats/tasks.py add-epic <name> [--repo R]
    apps/stats/tasks.py edit-epic <name> --repo R
    apps/stats/tasks.py add <epic> <title> [--number N] [--desc D] [--status S] [--parent REF] [--theme T] [--file F]...
    apps/stats/tasks.py status <ref> <status>
    apps/stats/tasks.py list [<epic>]
    apps/stats/tasks.py move <ref> (--before REF | --after REF | --first | --last)
    apps/stats/tasks.py import [FILE] [--replace]
    apps/stats/tasks.py edit <ref> [--title T] [--desc D] [--number N] [--theme T] [--add-file F]... [--remove-file F]...
    apps/stats/tasks.py themes [<repo>]

A story is `<epic>/<number>` or `@<id>`; `list` prints both. A bare number is refused. Statuses are `idea`, `in
progress` (or `in-progress`), `done` and `dropped`. A story with sub-stories counts as done only when all of them do.
`add-epic` also makes the folder `<tasks dir>/<name>/` when it is missing.
`move` reorders a story among its siblings (same epic and parent). `edit` changes a story's title, description,
number, theme and files; removes run before adds.

An epic has a `repo` (letters, digits, `.`, `-` and `_`; set with `--repo` on `add-epic`, or later with
`tasks.py edit-epic`). A story has a `theme` (free text, one line, stored stripped; `edit --theme ""` clears it) and
`status_changed`, the UTC time (`YYYY-MM-DDTHH:MM:SSZ`) of its last status change: `add` sets it, `status` sets it
only when the status changes, and stories from before version 2 keep it empty. The first time a (repo, theme) pair is
used (by `add`, `edit`, `edit-epic` or `import`), it takes a colour name from `tasks.THEME_COLOURS` (`blue, teal,
green, amber, orange, red, pink, violet`): the first that the repo's themes don't use yet, and once all 8 are used, the
one the fewest use (the first on a tie). The command then prints `new theme <T> in <R>: <colour>`. A theme keeps its
colour, also when no story uses it any more. The themes of epics with no repo are a group of their own, `(no repo)`.
`tasks.py themes [<repo>]` lists each theme with its colour and how many stories use it, so a new story can reuse one.
`tasks.load_theme_colours(db)` returns `{(repo, theme): colour}`.

`tasks.py import` restores the db from `tasks.json` (or the FILE given) and keeps the story ids. It checks the
whole file first and changes nothing when anything is wrong, such as stories nested deeper than 100 levels. A db
that has epics needs `--replace`, which deletes all of them and their stories in the same transaction. It reads
version 1 (the new fields empty, no `theme_colours`) and version 2; a theme with no `theme_colours` entry gets a colour.

Every change also writes the readable backup `tasks.json` (version 2: epics with `repo`, stories with `theme` and
`status_changed`, and a top-level `theme_colours` list of `{"repo", "theme", "colour"}`) in the tasks folder: `--tasks-dir` (after any
subcommand), else `$CLAUDERAPTOR_TASKS_DIR`, else the `tasks/` folder of the main checkout (also from a worktree),
which git ignores. A db with no epics never overwrites a `tasks.json` that holds a backup. The Tasks page reads the
db with `tasks.load(db)`. A version-1 db is brought up to version 2 in place by the first change (`load()`, `list`
and `themes` only read it, and give the new fields as empty).

The **Tasks** page (category Work, `tasks.html`) is a board of the top-level stories of every epic, in three wide
sections. "Overview" has the theme legend (one dot and name per theme of the stories on the board, sorted by theme name;
"repo · theme" once the themes come from two or more repos; a grey "no theme" item last) and the repo filter that the Done
page has. "Now" has one card per story that is in progress, in stored order (epics, then stories): its "repo · theme"
label, number and title, tinted by the theme's colour (neutral with no theme, no colour or an unknown colour name), and,
when it has parts that are not dropped, a bar and "a/b parts · next: <number> <title>" (a counts the parts with status
`done`; "next" is the first part that isn't), or "b/b parts · all done". "Next" is one line per idea, with "a/b parts"
when it has parts. The epic's name shows on cards and lines only when two or more epics have stories. With nothing in
progress Now reads "Nothing in progress."; with no ideas Next reads "No ideas yet."; with neither there is no Overview.
Done, dropped and part stories get no card. The page reads the same db as `tasks.py` (no option of its own:
`$CLAUDERAPTOR_TASKS_STATE_DIR`, which Refresh's rebuild inherits). It never fails: a missing, empty or unreadable store
gives only a "Task store" section, `no task store yet at <db>: ...`, `no epics yet: ...` or
`can't read the task store <db>: <reason>`. Like the db, `tasks.html` is in `.gitignore` and the pre-commit hook
refuses it.

The **Done** page (category Work, `done.html`) lists the done and dropped stories of every epic with their details, so
they can be reviewed: one wide section, "Done and dropped". Only top-level stories whose own status is `done` or
`dropped` are listed (a parent that is in progress with all its parts done is not; parts are never entries of their
own). The newest status change comes first (equal dates keep stored order), then the stories with no date, in stored
order (epics in stored order, and the stories within each). An entry shows, on one row, its number, title, a "repo ·
theme" label and the local date of its last status change (the UTC `status_changed` in local time, `YYYY-MM-DD`); below
it the whole description, then its parts at any depth with their status badges, then its files as text (never links) in
a closed "Files (n)". The label is coloured by the theme's colour in the task store (`theme_colours`: blue, teal, green,
amber, orange, red, pink or violet, each readable on Default light, Default dark and Iris); a story with no theme, a
theme with no colour or an unknown colour name gets a grey label, and an epic with no repo reads "no repo". A dropped
entry has its title struck through and its text greyed.

The filters work in the served page only; the plain file stays unfiltered and shows every entry. The status buttons
All / Done / Dropped start at All and are not remembered. The repo select lists All repos, then the repo of every epic of
the store (also one with nothing done), sorted by name, then "no repo" when an epic has none; the choice is kept in
`sessionStorage` (`clauderaptor-stats-repo`) like the collapsed sections, so it survives pages and Refresh within one
`raptor-stats` window and is forgotten with a new run, and it is restored only when it is one of the select's options.
The script acts on every `main [data-repo]` element (with a `data-status` it also checks the status), and shows
"Nothing matches these filters." when none is left. With no store, no stories, or none done or dropped, the page shows
"Nothing done or dropped yet." and no filters; an unreadable store shows `can't read the task store <db>: <reason>`.
It never fails the build. Like the db, `done.html` is in `.gitignore` and the pre-commit hook refuses it.

## Data
The db and the report stay on this machine, in `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-stats/`, never in
a git checkout: `report.py` and `serve.py` refuse one, and the repo's pre-commit hook refuses stats data. So do the
server's `serve.json`, `serve.log` and `serve.lock`. The page loads nothing from the network: it talks only to its
own server on 127.0.0.1.

The task db, `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db`, stays there too.
