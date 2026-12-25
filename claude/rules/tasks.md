# Task store

This rule is for the main session: the one that talks to the user, writes requests and runs the queue. Agents in
worktrees and the queue's `claude -p` sessions (plan, code and test reviews, judge, sniff) never change the store,
and a review raises no finding about it.

The store is `~/code/clauderaptor/scripts/tasks.py` (below, `tasks.py` means that path; run it with `python3`).
A ref is `<epic>/<number>` or `@<id>`, as `tasks.py list` prints them. The epic is the request's top-level folder in
`tasks/`; a file is written relative to the epic folder (`requests/7b-x.md`, not `tasks/...` and not absolute).

- **You write a request file in `tasks/<epic>/…`:** write the file first, then add it to its story with `--file` or
  `--add-file`: `tasks.py` refuses a file that isn't there. First run `tasks.py list <epic>`.
  - No story for it: `tasks.py add <epic> "<title>" --number <n> --desc "<one line>" --status in-progress --file <path>`.
    Add `--parent <epic>/<m>` when it is a part of request `<m>`. If the epic is missing, run `tasks.py add-epic <folder> --repo <repo>` first (the repo the request's work goes
    into; `tasks.py edit-epic <epic> --repo <repo>` sets it on an epic that has none).
  - Before adding a top-level story, run `tasks.py themes <repo>` and reuse a theme that fits with `--theme <theme>`,
    or start a new one. A part gets no `--theme` unless its own theme differs from its request's.
  - A story exists (the idea it came from): `tasks.py edit <ref> --number <n> --add-file <path>`, then
    `tasks.py status <ref> in-progress`.
  - A later file for the same request (a replan, a mockup): `tasks.py edit <ref> --add-file <path>`.
- **Its branch merges:** `tasks.py status <ref> done`.
  - If the merged brief has `## Later parts`, add each part under the request's top story with
    `tasks.py add <epic> "<part title>" --parent <ref> --status idea` (no number), so the top story stays open.
    When that part's request is written, take its story over as above. The top story is done when its last part merges.
  - **A part is left:** this session ends here, and the next part gets a new one. Your message to the user says what
    merged and what the user has to do now, if anything, and its last line is
    `Next part: open a new session and send "start @<id>".`, with the id of the part to do next.
  - **The user told this session to go on after a merge** (e.g. "do all the parts", an overnight delegation,
    `/orchestrate`): start the next part here instead.
- **Work comes out of a request that its brief didn't plan (a finding of an audit or a review, a follow-up, a nit):**
  add it as a top-level story, without `--parent`, and name the request it came from in `--desc`. Only a part
  that the brief lists under `## Later parts` goes under the request's story. That way the request's story is done
  when its own work is.
- **You drop the request:** `tasks.py status <ref> dropped`. If the last queue result of the request's branch is
  FAILED, also run `~/code/clauderaptor/scripts/queue/pr-queue.sh drop <checkout> <branch> "<reason>"`.
- **"add an idea to <project>: <text>":** the epic is the one epic whose name contains the project's name; with no
  match or several, ask the user which (offer `tasks.py add-epic`) and add nothing. Then
  `tasks.py add <epic> "<short title>" --desc "<whole text, line breaks turned into spaces>"` (status idea, no
  number). Quote the `added @<id> …` line in the reply.
- **`tasks: <reason>` (exit 2):** follow its hint (e.g. `tasks.py import` when the db is empty but `tasks.json`
  holds a backup; a db that has epics needs `tasks.py import --replace`) or show the error to the user. Never edit
  `tasks.db` or `tasks.json` by hand, and never repoint `$CLAUDERAPTOR_TASKS_STATE_DIR` or `$CLAUDERAPTOR_TASKS_DIR`
  to get past a guard.

Where it lives: the db is `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db` (or
`$CLAUDERAPTOR_TASKS_STATE_DIR`), never in a checkout. Every change rewrites `tasks.json` in the main checkout's
`tasks/`, also when run from a worktree.

Privacy: nothing from the store, `tasks.json` or `tasks/` (titles, descriptions, epic names, file text) goes into a
public repo: not its files, tests, commits, PR bodies or issues. Tests use made-up data. Request numbers in commit
subjects, such as `(request 28c)`, are fine.
