<!-- main session only -->
# Task store

This rule is for the main session: the one that talks to the user, writes requests and runs the queue. Agents in
worktrees and the queue's `claude -p` sessions (plan, code and test reviews, judge, sniff) never change the store,
and a review raises no finding about it.

The store is `~/code/clauderaptor/scripts/tasks.py` (below, `tasks.py` means that path; run it with `python3`).
A ref is `<epic>/<number>` or `@<id>`, as `tasks.py list` prints them. The epic is the request's top-level folder in
`tasks/`; a file is written relative to the epic folder (`requests/7b-x.md`, not `tasks/...` and not absolute).

- **You write a request file in `tasks/<epic>/…`:** write the file first, then add it to its story with `--file` or
  `--add-file`. First run `tasks.py list <epic>`.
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
  - **`wait` printed `Left open:` lines under MERGED:** they are real findings that didn't block the merge.
    - `bug`: check that it is still there on main and that the store doesn't have it yet. Then add it without asking,
      as a top-level story that names its request in `--desc`.
    - `ask`: show it to the user, and add it only after their answer.
  - **A part is left:** this session ends here, and the next part gets a new one. Your message to the user says what
    merged and what the user has to do now, if anything, and its last line is
    `Next part: open a new session and send "start @<id>".`, with the id of the part to do next.
  - **The user told this session to go on after a merge** (e.g. "do all the parts", an overnight delegation,
    `/orchestrate`): start the next part here instead.
- **Work comes out of a request that its brief didn't plan (a finding of an audit or a review, a follow-up, a nit):**
  add it as a top-level story, without `--parent`, and name the request it came from in `--desc`. Only a part
  that the brief lists under `## Later parts` goes under the request's story. That way the request's story is done
  when its own work is. The `Left open:` lines of a merge go by "Its branch merges" above: an `ask` line waits for the
  user's answer.
- **Something has to be done or checked on a certain day:** it becomes a task with `--due <YYYY-MM-DD>`, never only a
  note in Claude's memory. That includes a follow-up that this session leaves behind, such as checking the first run of
  a new timer. A story that already exists gets the date with `tasks.py edit <ref> --due <YYYY-MM-DD>`. Name the task to
  the user: a date alone starts nothing. Agents in worktrees still never change the store: they put such a follow-up in
  their report, and the main session adds it.
- **An audit of a whole repo has ended** (security, tests, repo health, UX or the whole app; also `review.sh --suite`),
  its results are saved and its findings are stories: add one entry at the end of the array `audits` in
  `~/code/clauderaptor/private/audits.json`, which raptornest's Home shows. Leave earlier entries as they are, also
  those of the same repo and kind: Home shows only the latest. A review of one branch or PR isn't an audit. A made-up
  entry to copy:
  ```json
  {"repo": "demo", "kind": "Security", "date": "2026-12-22", "results": {"kb": "demo-security-review"},
   "serious": [{"task": 530, "what": "the demo door has no lock"}], "smaller": 6, "next": 540}
  ```
  - `repo`: the repo's name. `kind`: the word an earlier audit of that kind has in the list (Security, Tests, Repo
    health, UX, Whole app), so that the new one replaces it on Home. `date`: the day of the audit, `YYYY-MM-DD`.
  - `results`: exactly one of `{"kb": "<article's file name without .md>"}`,
    `{"file": "<path from the tasks folder, starting with the epic's folder>"}` or
    `{"artifact": "https://claude.ai/..."}`. A `file` result must be in the tasks folder and attached to a story, or Home
    can't open it: a `--suite` report is saved elsewhere, so copy it into the epic's folder and attach it first.
  - `serious`: the findings the audit rated high; in an audit without ratings, those that can lose or leak data or cost
    money. Each has its `task`'s id (a number, without `@`) and a few words in `what`. With none it is `[]`: never leave
    it out, or Home says "Unknown".
  - `smaller`: how many other findings there are. `next`: the id of the next audit's task, a story with `--due`;
    `null` when no next audit is planned.
  - Then check the file, `python3 -m json.tool ~/code/clauderaptor/private/audits.json >/dev/null`, and name the serious
    findings to the user, so they can correct them.
- **You drop the request:** `tasks.py status <ref> dropped`. If the last queue result of the request's branch is
  FAILED, also run `~/code/clauderaptor/scripts/queue/pr-queue.sh drop <checkout> <branch> "<reason>"`.
- **"add an idea to <project>: <text>":** the epic is the one epic whose name contains the project's name; with no
  match or several, ask the user which (offer `tasks.py add-epic`) and add nothing. Then
  `tasks.py add <epic> "<short title>" --desc "<whole text, line breaks turned into spaces>"` (status idea, no
  number). Quote the `added @<id> …` line in the reply.
- **`tasks: <reason>` (exit 2):** follow its hint or show the error to the user. Never edit `tasks.db` or
  `tasks.json` by hand, and never repoint `$CLAUDERAPTOR_TASKS_STATE_DIR` or `$CLAUDERAPTOR_TASKS_DIR` to get past
  a guard.
