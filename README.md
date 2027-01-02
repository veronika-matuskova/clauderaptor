<p align="center"><img src="docs/mascot.png" alt="clauderaptor mascot: a raptor in a safari hat and safety vest walking a pack of little raptors on leashes" width="520"></p>

# clauderaptor

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Shared Claude Code config (global instructions, rules, skills, agents, settings, status line) plus setup scripts for a WSL/Ubuntu machine.

## Setup
Prerequisites: systemd on in WSL (`[boot] systemd=true` in `/etc/wsl.conf`, then `wsl --shutdown`) and your git identity:

    git config --global user.name "<name>"
    git config --global user.email "<email on your GitHub account>"

Then:

    git clone <this repo> ~/code/clauderaptor && cd ~/code/clauderaptor
    scripts/setup/setup.sh

`scripts/setup/setup.sh` runs these steps in order and stops at the first failure (`scripts/setup/setup.sh tools docker` runs only the named ones, `-h` shows help):
- `install` – `scripts/setup/install.sh`: link `claude/` into `~/.claude` (existing files are backed up as `*.bak.<timestamp>`), build `settings.json`, enable the pre-commit hook and the secret scan of the private repo `private/`, install gitleaks (pinned, checksum checked)
- `tools` – `scripts/setup/setup-tools.sh`: `gh` + login, shellcheck, SSH commit signing (with a new passphrase-less, signing-only key `~/.ssh/id_ed25519_signing`)
- `docker` – `scripts/setup/setup-docker.sh`: Docker Engine in WSL instead of Docker Desktop (Desktop's images and volumes don't carry over). After it, open a new terminal so the `docker` group applies.
- `caps` – `scripts/setup/setup-caps.sh`: delegate the cpu controller to systemd user managers, so `capped.sh`'s overall CPU cap applies (systemd 249 delegates only memory and pids). After it, run `wsl --shutdown` in PowerShell and open a new terminal.

It's interactive (sudo password, GitHub login), so run it yourself in a terminal as your user, not with `sudo`. Every step is safe to re-run.

Then `scripts/setup/check.sh` checks that everything is in place: the system (Ubuntu, WSL, systemd, a systemd user instance for `capped.sh`, and the cpu controller for its CPU cap, warn only), git (identity, SSH commit signing, the pre-commit hook), the tools, the `~/.claude` links, and the machine's resources. It only looks, without sudo, and prints `ok`, `warn` or `FAIL` with what to run for each check. Resources only warn: under 7 GiB of memory, when `capped.sh`'s overall cap leaves under 2 GiB for the rest, under 4 CPUs, or under 20 GiB free in `$HOME` or on the Windows drive. Its exit code is the number of FAILs.

## Use
- Config lives in `claude/`: `CLAUDE.md` (global instructions), `rules/*.md`, `skills/<name>/SKILL.md` (starter in `templates/skill/`), `agents/*.md`, `statusline.py`. It's symlinked, so edits apply immediately. Per-repo overrides go in each repo's own `CLAUDE.md` / `.claude/`.
- Settings: `claude/settings.json` (shared) + `claude/settings.local.json` (this machine, gitignored) are merged into `~/.claude/settings.json` (lists combine, as in Claude Code); re-run `scripts/setup/install.sh` after editing either. The repo owns the keys it sets: changes Claude Code makes to them (`/effort`, `/config`) are backed up and reset on install, so copy the ones you want to keep into one of these. Keys the repo doesn't set (e.g. hooks another tool added) are kept, and the install lists them; hook entries another tool added to an event the repo also hooks (`SessionStart`, `UserPromptSubmit`, `PostToolUse`) are kept next to the repo's.
- Status line: `claude/statusline.py`. The context bar and its % show the tokens used out of the whole context window, not of the auto-compact window. Its third line ends with the time until the session's prompt cache expires (`cache: 42m`; yellow from 20 minutes, red under 5), then `cache: cold, 101k to rewrite`: what the next message would write again. It shows nothing before the first answer. `refreshInterval` in `claude/settings.json` updates it every 30 seconds while the session is idle; re-run `scripts/setup/install.sh` once to turn that on.
- Cache-break hook: `scripts/cache-break-hook.py`, a `UserPromptSubmit` hook in `claude/settings.json`, stops the first message after a long break in a big session, before the model sees it: the prompt cache has likely expired, so continuing rewrites the whole context. It says how long the session has been idle, about how many tokens that is and what to do instead; send the message again to continue (it asks once per break). It stops a message when the last answer is more than `CACHE_BREAK_IDLE_SECONDS` old (default 3600) and the session holds more than `CACHE_BREAK_TOKENS` tokens (default 30000); a value that isn't a positive whole number means the default. It only stops what you type in an interactive session (`CLAUDE_CODE_ENTRYPOINT=cli`): not `claude -p`, agents, task notifications, messages from other sessions, or `/clear`, `/new` and `/reset`. It remembers each asked break in `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-cache-break/<session id>`, and when anything goes wrong the message goes through. Re-run `scripts/setup/install.sh` once to turn it on.
- Clone repos you work on into `repos/` and keep task notes in `tasks/` and articles in `kb/` (all gitignored). `scripts/setup/check-repos.sh` shows each repo's status, or offers to clone when `repos/` is empty. To back `tasks/` and `kb/` up to a private repo every day, see [Back up tasks/ and kb/ to a private repo](#back-up-tasks-and-kb-to-a-private-repo).
- Parallel agents: an agent commits in its worktree, runs the queue's own test review of its branch (`scripts/queue/review.sh --tests`, mutation check included, one agent's at a time, at most two runs, fixing the must-fix findings of each; see `claude/rules/tests.md`) and then runs `~/code/clauderaptor/scripts/queue/pr-queue.sh add [--review high] [--tests none] [--brief <file>] <worktree> <type> "<description>" [body-file]` and ends, without waiting for the queue; without a body file, `add` refuses a branch whose job a runner is processing and, while the branch has no open PR, keeps the body of its latest job that didn't merge, unless a PR of the branch merged since that job was queued; `add` requires a branch named `<type>/<id>-<slug>`, with the id of its task (e.g. `fix/431-keep-pr-body`), and the queue adds ` (task <id>)` to the PR's title and uses that title as the squash commit's subject; each fix round (a failed job) goes to a new agent for the branch, on Sonnet, or on Opus for `--review high`; the main session's `scripts/queue/pr-queue.sh wait` starts a runner (`pr-queue.sh run`, when none is at work) to merge main, review the branch's code and tests (two fresh `claude -p` sessions at the same time, `scripts/queue/review.sh`: the built-in `/code-review`, and a test review with a mutation check; when either needs changes, a judge in a third fresh session keeps only the findings that are real and worth fixing, and sends a finding it rejects that would be critical if real, a confirmed critical finding in a later judged round, or a 5th judged round with changes, to you (a later round with no critical finding goes back to a fix agent, to be re-queued with `--tests none`); the judge and the next round get the commit's sniff file, `<branch>-<sha>-sniff.md`: before the judge, the queue checks the file references of each review that needs changes with `sniff.sh --findings` and adds the ones that aren't at the reviewed commit or its base to that file, marked `reference not found`, which fails nothing; the code review and the judge write a `Left open: <bug|ask> | <file:line> | <what happens>` line for each real finding that doesn't block, and the branch's next code reviews get these lines and repeat the ones that still apply (one whose line number changed is listed once); at the merge, the queue saves the ones left, and `wait` prints them under the MERGED line), test, open the PR, wait for CI and merge, one branch at a time. Each repo has its own queue: `run` starts a runner for every repo with jobs, side by side, and one for each repo that gets jobs while it works (`run <checkout>` runs one repo's), and only the e2e runs take turns. `wait <checkout> <branch>` ends with the result of the branch's latest job, or says why none will come and what to do (the main session runs it in the background after a branch is queued). When nobody runs the repo's queue, `wait` starts a runner for it, once, as a systemd user service that outlives the session, with its output in `runner.log` in the repo's queue folder; so after `add`, `wait` alone is enough, and `run` is needed only after a stop on a Claude limit or login error, or when `wait` says so. When a merge changes `scripts/queue/`, a repo's runner restarts itself with the new version before its next job, and says so (the top-level `run` doesn't). When a review or the judge ends on a Claude usage limit or login error, the repo's queue stops on it: the job goes back to the queue unchanged, the runner ends with the reason and what to do, and `status` and `wait` show it until someone starts `run` again (any other error of Claude's fails the job, with its text). `status` shows every queue and who runs each queue (pid, since when, and the Claude session that started it), and `drop <checkout> <branch> "<reason>"` marks a failed branch whose task was dropped, so it no longer needs attention. Details are in the script header.
- Brainstorming: the main session's `brainstorming` skill (`claude/skills/`, adapted from obra/superpowers) takes an unclear request through one-at-a-time questions to a design you approve, writes it as a request file, and then runs `review.sh --plan` on it. The design has a line for each of six perspectives (UX, backend and data, architecture, security and privacy, tests, operations), and a fresh agent first checks a design that is risky or has more than one part.
- Orchestrate: type `/orchestrate <task>` (a ref from `tasks.py list`, e.g. `@12`) and one session takes that task to merged parts (`claude/skills/orchestrate/`). It needs an approved design: the task's request file, or a file it names, says you approved it. It approves the briefs itself, and stops for you only on what the design doesn't settle. Its log is `tasks/<epic>/orchestrate-<id>-<yyyy-mm-dd>.md`; the same command picks up a run that was cut off.
- Planner: `scripts/queue/review.sh --plan <checkout> <request file>` writes a brief for a requested task, before an agent starts on it, in a fresh `claude -p` session: the requirements, acceptance criteria A1… (ending with a `Review focus:` line), what's out of scope, the risk with its `Size:` line (the change's size in changed lines, tests included) and its `Queue:` line (its queue flags), and open questions for you. A task over about 500 changed lines (or really several changes that could merge on their own) is split: the brief plans only part 1, and the rest go in `## Later parts` (each with `Uses:` and `Leaves:` lines, no criteria), each planned from its own request after the part before it merges. The instructions are in `scripts/queue/plan.md`, and briefs are saved in `~/.local/state/pr-queue/briefs/`. Each brief is then sniffed (`sniff.sh --brief --session --author planner`: the mechanical checks plus one cheap sniff session, which may print `Request <n> to planner` lines; mechanical only if that session didn't run). A hard flag or a Request goes back to the planner's session once, for evidence; the planner answers each Request in an `Answer <n>:` block after the brief, which `sniff.sh --answer` checks in one more session (a Request not answered with evidence is a hard flag). The flags still standing are saved next to the brief as `<brief>-sniff.md` and shown with it (exit 1 while hard ones are left). Once you approve it, the agent gets it, and `pr-queue.sh add --brief <file>` gives it to both reviews, which check the change against its criteria, and to the judge, to rule on the findings that name one. `add` refuses a job with a brief when the body it would use (the body file, given or kept from the earlier job, else the open PR's) has no "Not proven:" line.
- Sniffer: `scripts/queue/sniff.sh <file or -> [--repo <checkout>] [--commit <rev>]` checks the claims in a text (a PR body, an agent's report, a review, a brief) against a repo at a commit (default: the current checkout's HEAD), mechanically (no session unless `--session` or `--answer`): file references and `file:line`s that aren't in the commit's tree, `name()`s and `test_<word>`s that `git grep` doesn't find there, criteria (`A<n>:`) whose proof isn't found or a `Not proven: none` with an unproven criterion, e2e and "tests pass" claims that the queue's events show failed (or have no record of), and weasel words in a claim that something is done. Absolute, `~/` and `$VAR` paths, URLs, placeholders and globs, and files said to be new or in another repo are left alone. With `--brief`, it sniffs a brief instead: it skips the proof, run and weasel checks (a brief proves nothing yet), doesn't flag the files the brief adds or calls fixtures, and adds checks: a brief with no `Size:` line in Risk (`no size estimate`) or no `Review focus:` line in Acceptance criteria (`no review focus`), both hard and only when the section is there; criteria with no real Check (nothing that can run), a quoted line that isn't on its `file:line`, and "left out": callers, tests, docs and migrations of the `name()`s and files its Requirements change (taken from the Requirements' `Changes:` line when there is one, and a function name matches only in code files, not in `.md`, `.txt`, `.json`, `.yml`, `.yaml` or `.toml`), in files the brief names nowhere (all of them one soft flag line, at most 10 listed, which `review.sh --plan` doesn't send to the planner). A ready code or test review, with its sidecar, is flagged as too good to be true when its diff is bigger, or its session shorter, cheaper or with fewer turns, than the thresholds in `scripts/queue/sniff.conf` (taken from the stats). With `--session`, one fresh, cheap, read-only `claude -p` session (`review.sh --sniff`, instructions in `scripts/queue/sniff.md`) then lists the text's claims, flags the ones too good to be true (big gains with no measurement, "fixed all" with nothing counted, a low-risk brief that touches migrations, auth or shared scripts), and prints a `Request <n> to <author>` line for each claim it wants evidence for; `--author planner|developer|reviewer` names who gets them (default: from the input's sidecar). `sniff.sh <answer file> --answer <earlier output>` checks the author's `Answer <n>:` blocks in one more session: a request not answered with evidence becomes a hard `unsupported after one round` flag, and there is never a second round. It prints one line per flag and `Flags: <h> hard, <s> soft`, and exits 0 for no flags, 1 for soft flags only, 2 for a hard flag, and 4 when it couldn't run (also inside a sniff session, `SNIFF_IN_SESSION=1`: a sniff never starts another). With `--findings`, for a review that needs changes, it checks only the file references of the review's findings (not its `Sniff:` lines, nor the text after a `Fix:`), at the commit or its base (the merge-base with the default branch), and marks each one found at neither as a soft `reference not found` flag; it never exits 2. The PR queue runs it with `--findings` on each review that needs changes, before the judge. Details are in the script header.
- Test suite audit: `scripts/queue/review.sh --suite <checkout>` checks a repo's whole test suite (mutations, missing, empty, duplicate and non-atomic tests) and saves every finding to a file. The checks are in `scripts/queue/review-tests.md`. The model and effort of each kind of review (code, tests, audit, judge, plan) and of the sniff session are set in `scripts/queue/review.conf`.
- Caps: `scripts/capped.sh <command...>` runs a command in a systemd user scope that caps its processes and memory (`CAP_TASKS`, default 2000; `CAP_MEMORY`, default 4G; no swap), so a runaway such as a fork bomb is stopped there instead of freezing WSL. Each call gets a cap of its own, also inside another capped command, and what it leaves running is stopped when it ends. All of them share `capped.slice`, which caps them together (`CAP_TOTAL_TASKS`, default 4000; `CAP_TOTAL_MEMORY`, default 12G; `CAP_TOTAL_CPU`, default 60% of all the CPUs (`nproc --all`), e.g. `480%` with 8, so they leave CPUs for e2e runs and your sessions; it applies once `setup.sh caps` has delegated the cpu controller), so capped commands that call `capped.sh` again, or run at the same time, stay inside it too. The review sessions, each test command they run, and every test file run under it; run mutation loops under it too. Without a systemd user instance (no `systemd-run` or `systemctl`, or no user manager's socket in `$XDG_RUNTIME_DIR`), the command runs uncapped, with a warning. If there is one but it can't apply the caps (3 tries, 1 s apart), the command doesn't run and `capped.sh` exits 125; `CAP_OFF=1` runs it without a cap, on purpose.

### Back up tasks/ and kb/ to a private repo
Optional. `scripts/tasks-sync.sh` commits everything changed in the private repo `private/` (which holds `tasks/` and `kb/`) and pushes it, and a daily systemd user timer runs it, also after a day the machine was off. Nothing runs until you install it, and a clone without its own tasks repo never needs it. Only this script is in the public repo; the notes stay in your private one.

1. Make `private/` a private repo once, with `tasks/` and `kb/` in it, and link them at the top so their paths keep working (`private/`, `tasks` and `kb` are gitignored here, so `private/` can be its own repo). If `tasks/` or `kb/` is already a plain folder here, move it into `private/` first (`mkdir -p private && mv tasks private/`), or its link ends up inside the old folder:

       mkdir -p private/tasks private/kb
       echo '.tasks-*' > private/.gitignore
       git -C private init -b main
       scripts/setup/install.sh
       ln -s private/tasks tasks
       ln -s private/kb kb
       git -C private add -A && git -C private commit -m init
       gh repo create <you>/<name> --private --source private --remote origin --push

   Keep this order: `scripts/setup/install.sh` turns the secret scan on (it prints `enabled the secret scan in ...`), so your existing notes are scanned before the first commit and push. If the commit is refused, fix what the message names before you push. For another host, create an empty private repo there, then `git -C private remote add origin <url>` and `git -C private push -u origin main`. If `tasks/` is already its own repo (the layout before `private/`), `mv tasks private`, move its files into `private/tasks/`, run `scripts/setup/install.sh`, commit, and add the two links. If the timer was installed before the move, run `scripts/tasks-sync.sh --install` again: the old unit still runs the script on `tasks/`, which is now refused. Tip: add to `private/.gitignore` what else shouldn't leave the machine (scratch and temp files); it applies to every sync.
2. Install the timer, once: `scripts/tasks-sync.sh --install [<dir>]` (`<dir>` defaults to the `private/` of the checkout the script is in). It checks the folder like a run does, a branch with an upstream included (and writes nothing if it refuses), then writes `~/.config/systemd/user/clauderaptor-tasks-sync.service` (a oneshot that runs the script on `<dir>`, with a 10 minute timeout so a hung push can't block later runs) and `clauderaptor-tasks-sync.timer` (`OnCalendar=daily`, `Persistent=true`: it catches up after the machine was off) in `${XDG_CONFIG_HOME:-~/.config}/systemd/user/`, and runs `systemctl --user daemon-reload` and `systemctl --user enable --now clauderaptor-tasks-sync.timer`. Re-running it is safe. It needs a systemd user instance, like `capped.sh`.
   **Secret scan:** every commit in `private/` is scanned with the pinned gitleaks before it is made, hand commits included. `scripts/setup/install.sh` turns this on by pointing the private repo's local `core.hooksPath` at this checkout's `.githooks/private/`; re-run it after you make `private/` or move the checkout. Once it's on, hooks in the private repo's `.git/hooks` no longer run. The sync also runs the scan itself before its commit, so it is scanned without the setting too. A commit with a secret, with no gitleaks, or whose scan didn't run, is refused. Files that git hides, e.g. as binary, are scanned too, with the limits under "Tests". For a secret, the message lists each place as `secret scan: leak in <file>:<line> (<rule>)`, never the secret itself, and its last line names the first one. Allow a false alarm in `.gitleaks.toml` at the top of `private/`. That file must start with `[extend]` and `useDefault = true`: without them the default rules are off, and the scan passes every secret without a message. For example, to allow everything in one file:

       [extend]
       useDefault = true

       [allowlist]
       paths = ['''^kb/example\.md$''']

3. Sync by hand with `scripts/tasks-sync.sh [<dir>]`. It prints one line per step:
   - `tasks-sync: committed <n> file(s) as sync: <date>`: `<n>` files were staged and committed;
   - `tasks-sync: nothing to commit`: no change (a day with no changes makes no commit);
   - `tasks-sync: pushed <k> commit(s) to <upstream>`: HEAD had `<k>` commits its upstream lacked, including one left behind by an earlier failed push;
   - `tasks-sync: nothing to push`: nothing ahead, so nothing was sent to the remote;
   - `tasks-sync: uploaded stats-<YYYY-MM-DD>.db.gz to the release state-backup of <owner>/<repo>`: the stats db's copy (below);
   - `tasks-sync: queue state not backed up: ...` or `tasks-sync: stats db not backed up: ...`: there is nothing to back up (below); not a failure.

   It stages everything the tasks repo's own `.gitignore` lets through (`git add -A`), commits as `sync: <YYYY-MM-DD>` with your usual git identity, signing and hooks, and pushes. It refuses, with nothing committed, a folder that isn't the top of its own git repo (including one inside another repo, such as `private/` inside clauderaptor without its own `.git`), a checkout or worktree of clauderaptor itself, a clone of it (same remote URL), and a branch with no upstream. That keeps your private notes from being pushed to the public repo by mistake.

   **Backups:** before the commit, each run also backs up two things of this machine. A failed backup doesn't stop the sync of the notes, but the run ends as failed.
   - The PR queue's state: `${XDG_STATE_HOME:-~/.local/state}/pr-queue/` is copied into `state/pr-queue/` of the private repo and committed with the rest. Files gone from the queue stay in the copy. Left out are `*.lock` files and, in each `repos/<repo>/`, everything but `results.log`, `done/` and `failed/`. It is skipped when there is no queue folder.
   - The stats app's db: a checked, gzipped copy is uploaded as `stats-<YYYY-MM-DD>.db.gz` to the GitHub release `state-backup` of the repo the sync pushes to (made on the first run). A second run on a day replaces that day's file, and the 7 newest are kept. GitHub can't replace a file in one step, so each run first uploads the copy as `new-stats-<YYYY-MM-DD>-<time>.db.gz`, and removes it once the day's own file is uploaded. When that upload fails, the `new-stats-` file stays, as it may be the day's only good copy. A later good run removes it once its day has a good file, or is older than the 7 newest. The db's path is `stats_db` in `${XDG_CONFIG_HOME:-~/.config}/clauderaptor/insights.conf` (`$INSIGHTS_CONFIG`: another file), which `scripts/insights.sh` reads too. It needs `python3` and a logged-in `gh`, and is stopped after `TASKS_SYNC_BACKUP_TIMEOUT` seconds (default 300). It is skipped when there is no settings file, no `stats_db` in it, no db at that path, or the upstream remote isn't on github.com.

   To restore, stop the queue and the stats app first. The queue state, from a clone of the private repo:

       mkdir -p ~/.local/state/pr-queue
       cp -r private/state/pr-queue/. ~/.local/state/pr-queue/

   The stats db, from the newest file on the release (`<date>`); also remove a `-wal` and `-shm` file left next to the old db:

       gh release view state-backup --repo <owner>/<repo>             # lists the files
       gh release download state-backup --repo <owner>/<repo> --pattern 'stats-<date>.db.gz'
       gunzip stats-<date>.db.gz
       mv stats-<date>.db <the path in stats_db>

   If the release has a `new-stats-<date>-<time>.db.gz`, an upload failed that day, and the day's `stats-<date>.db.gz` may be missing, empty or older. Restore from the `new-stats-` file with the latest time instead (when `gunzip` refuses it, from the one before it, or from `stats-<date>.db.gz`):

       gh release download state-backup --repo <owner>/<repo> --pattern 'new-stats-<date>-<time>.db.gz'
       gunzip new-stats-<date>-<time>.db.gz
       mv new-stats-<date>-<time>.db <the path in stats_db>
4. Check on it:

       systemctl --user list-timers clauderaptor-tasks-sync.timer     # next run
       systemctl --user status clauderaptor-tasks-sync                # last run: failed or not
       journalctl --user -u clauderaptor-tasks-sync                   # the tasks-sync: lines
5. When it fails, the run exits 1 with one `tasks-sync: <reason>` line in the journal. Each run also writes its result to `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/sync-status`: the status line shows a red `tasks sync failed` until a run succeeds (a hand run after the fix clears it), and `tasks sync stale` when the last good run is over 72 hours old. A new session shows a one-line warning with the reason, from the `SessionStart` hook that `scripts/setup/install.sh` adds (re-run it after pulling this):
   - `no folder <dir>`: the folder in the unit is gone; fix it or `--uninstall` and `--install` again.
   - `<dir> is not the top of its own git repo`: make it one (step 1), or point `--install` at the right folder.
   - `<dir> is a checkout of the repo this script is in`, `is a clone of the repo this script is in`: it is clauderaptor, not your private repo; point `--install` (or the run) at the private repo.
   - `<branch> has no upstream: run git -C <dir> push -u <remote> <branch> once`: run exactly that command once.
   - `secret scan: ...`: nothing was committed or pushed, and the changes stay staged. `leaks found in the staged changes: <file>:<line> (and <k> more places)`: remove the secret from the named file, or allow a false alarm in `.gitleaks.toml` at the top of `private/`. That file must start with `[extend]` and `useDefault = true` (without them the default rules are off), then the allowlist, e.g. `[allowlist]` with `paths = ['''^kb/example\.md$''']`. To see every place (at most 20), run clauderaptor's `scripts/secret-scan.sh staged` from inside `private/`. If no file is named, the scan couldn't list them. `gitleaks not found`: run `scripts/setup/install.sh`. `the secret scan didn't run: gitleaks, or git inside it, failed`: run clauderaptor's `scripts/secret-scan.sh staged` from inside `private/` to see why (e.g. a broken `.gitleaks.toml`). `no <path>`: the checkout is missing `.githooks/private/pre-commit`; restore it.
   - `queue state backup failed: <error>`: the notes were still synced, unless another reason comes before this one. `secret scan: ...`: the scan refused the queue's copy, so the rest was committed without it. It names the file as `state/pr-queue/<file>:<line>`. Remove the secret from that copy and from the same file in the queue's folder, or allow a false alarm in `.gitleaks.toml` as above. Otherwise it is the first error of the copy, e.g. a file that can't be read.
   - `stats db backup failed: <error>`: the notes were still synced here too, and old copies are only deleted after a good upload. A day that had a good copy still has one on the release, maybe under its `new-stats-` name (step 3). `gh not found` or a `gh release ...` error: check `gh auth status`. `timed out after <n> seconds`: `gh` hung, or another program holds the db locked. `integrity_check: ...`, `file is not a database` or `the db is empty`: the db is damaged; restore a copy (step 3). `can't read <file>`: fix the settings file.
   - `add failed` / `commit failed`: git's error follows (an unreadable file, a failing hook); fix it and the next run commits.
   - `push failed: ...; the commit stays and goes out on the next run`: no network, or the remote refused the push. The commit is kept and the next run (or a hand run) pushes it, even if nothing changed that day.
   - `systemctl --user <args> failed`: with `--install` / `--uninstall`, there is no systemd user instance (see `scripts/setup/check.sh`).
6. Remove it with `scripts/tasks-sync.sh --uninstall`: it disables the timer, deletes both unit files, runs `daemon-reload` and prints `removed: <file>` for each (`not installed` if neither is there), and removes the status file (`removed: <file>`). The tasks repo and its remote are left alone.

`scripts/tasks-sync.sh --help` lists every mode, the exit codes (0 success, 1 failure, 2 unknown argument) and this section.

## Task store
`tasks.py` is a small task store for the sessions of this machine: epics, and stories that can nest. The db is
`$CLAUDERAPTOR_TASKS_STATE_DIR/tasks.db`, else `${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/tasks.db`. Like
the stats db it is never written inside a git checkout (exit 2).

    scripts/tasks.py add-epic <name> [--repo R]
    scripts/tasks.py edit-epic <name> --repo R
    scripts/tasks.py add <epic> <title> [--number N] [--desc D] [--status S] [--parent REF] [--theme T] [--due D] [--file F]...
    scripts/tasks.py status <ref> <status>
    scripts/tasks.py list [<epic>]
    scripts/tasks.py move <ref> (--before REF | --after REF | --first | --last)
    scripts/tasks.py import [FILE] [--replace]
    scripts/tasks.py edit <ref> [--title T] [--desc D] [--number N] [--theme T] [--due D] [--add-file F]... [--remove-file F]...
    scripts/tasks.py themes [<repo>]

A story is `<epic>/<number>` or `@<id>`; `list` prints both. A bare number is refused. Statuses are `idea`, `in
progress` (or `in-progress`), `done` and `dropped`. A story with sub-stories counts as done only when all of them do.
`add-epic` also makes the folder `<tasks dir>/<name>/` when it is missing.
`move` reorders a story among its siblings (same epic and parent). `edit` changes a story's title, description,
number, theme, due date and files; removes run before adds.
`add --file` and `edit --add-file` refuse a file that isn't in the epic's folder (or leads outside the tasks folder)
and change nothing; the message names the files of that name elsewhere in the epic's folder. `import` and
`--remove-file` don't check.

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

A story can have a due date, the day somebody has to act on it: `--due YYYY-MM-DD` on `add` and `edit`, a real calendar
day with no time. `edit --due ""` clears it. `list` shows it last in the brackets, `[idea, due 2031-02-03]`, only on
stories that have one. A date starts nothing and changes no other field.

`tasks.py import` restores the db from `tasks.json` (or the FILE given) and keeps the story ids. It checks the
whole file first and changes nothing when anything is wrong, such as stories nested deeper than 100 levels. A db
that has epics needs `--replace`, which deletes all of them and their stories in the same transaction. It reads
versions 1 (no repo, theme or `status_changed`, no `theme_colours`), 2 (no due dates) and 3; a theme with no
`theme_colours` entry gets a colour.

Every change also writes the readable backup `tasks.json` (version 3: epics with `repo`, stories with `theme`,
`status_changed` and `due` (null without a date), and a top-level `theme_colours` list of `{"repo", "theme", "colour"}`) in the tasks folder: `--tasks-dir` (after any
subcommand), else `$CLAUDERAPTOR_TASKS_DIR`, else the `tasks/` folder of the main checkout (also from a worktree),
which git ignores. A db with no epics never overwrites a `tasks.json` that holds a backup. The stats app's Tasks page reads the
db with `tasks.load(db)`. A version-1 or version-2 db is brought up to version 3 in place by the first change (`load()`,
`list` and `themes` only read it, and give the fields it lacks as empty). Known limit: an older copy of `tasks.py` that
writes to the same db leaves the due dates out of `tasks.json` until the next write by this one. The db keeps them.

## Artifacts list
`private/artifacts.json` lists your claude.ai artifacts, Claude Docs included. `scripts/artifacts-hook.py` keeps it: a
`PostToolUse` hook in `claude/settings.json` that runs in every session after a tool call that lists, creates, updates or
deletes an artifact. It prints nothing and always exits 0, never makes the `private/` folder (without one, nothing is
recorded), and leaves a file it can't understand as it is.

    {
      "version": 1,
      "artifacts": [
        {
          "id": "id-1",
          "title": "Example page",
          "link": "https://claude.ai/artifact/AbC1",
          "kind": null,
          "updated": "2026-01-02T03:04:05Z",
          "repo": "example",
          "deleted": false,
          "manual": {"topic": "examples", "tasks": ["demo/1"]}
        }
      ]
    }

- `id`, `title` and `link` are as claude.ai gives them. `kind` is the artifact's type (e.g. `Docs`), or null.
- `updated` is the UTC time of the last known change, or null.
- `repo` is the folder name of the main checkout (also from a worktree) of the session that last created or updated it, or
  null. A list never sets it.
- `deleted` is true when a session deleted the artifact, a list marks it deleted, or a complete list no longer has it. The
  entry stays, so its `manual` values survive, and the mark goes when the artifact is updated or listed again. A complete
  list has no filter or paging and holds fewer items than its limit (200 unless the call sets one).
- `manual` holds what you set by hand, by editing the file: `repo`, `topic`, `tasks` (a list of task refs) and `link`, all
  optional. The hook never changes it, nor a key it doesn't know.

First fill: run `scripts/setup/install.sh`, then ask a new session to list your artifacts once.

Limits: a change made on claude.ai shows only after the next list, and a delete there only after a complete one. An
artifact that was only listed has no `repo`.

## Insights digest
`scripts/insights-digest.py` builds the two files that a review of how you work with AI reads, from the stats app's db (opened read-only) and the Claude Code transcripts:

    scripts/insights-digest.py --db <the stats app's db> --since 2026-01-01T00:00:00Z --out <dir>

- `digest.md`: branches and their failed rounds, review cost, estimated cost by session role and model, confirmed findings by file, the main sessions and what was left out.
- `user-messages.md`: the messages you typed (also while Claude was working), one per line, cut at 600 characters. Headless sessions and agents are not counted as you.

Options: `--db`, `--since` and `--out` are required; `--until` (default: now) ends the period, which includes `--since` and excludes `--until`; `--projects` is the transcripts folder (default: `projects` in `$CLAUDE_CONFIG_DIR`, else in `~/.claude`). Times are UTC, `YYYY-MM-DDTHH:MM:SSZ`. The output holds private text: both files get mode 0600, and an `--out` inside a git work tree is refused. Exit codes: 0 written, 1 the db or the transcripts can't be read, 2 bad arguments or a refused folder.

## Insights run
`scripts/insights.sh` makes one review of how you work with agents and what to change in the setup, by hand or
[weekly](#weekly-timer). It
refreshes the stats app's db, builds the [digest](#insights-digest), runs one read-only, offline `claude -p` session on it
(at most $5, under `capped.sh`) with the instructions in `scripts/insights.md`, and saves the answer in the private
repo. It doesn't commit: the [daily sync](#back-up-tasks-and-kb-to-a-private-repo) does.

    scripts/insights.sh [<private dir>]     # default: private/ of the checkout the script is in
    scripts/insights.sh --print-settings    # the session's settings JSON (sandbox and denied reads)
    scripts/insights.sh --help

Setup, once:
1. `sudo apt install bubblewrap socat`: the session's sandbox needs both.
2. Write the settings file `~/.config/clauderaptor/insights.conf` (under `$XDG_CONFIG_HOME` if set;
   `$INSIGHTS_CONFIG` names another file), in Bash syntax:

       stats_ingest=~/<the stats app>/<its Python script>   # run as: python3 <it> ingest --db <stats_db>
       stats_db=~/.local/state/<the stats app>/stats.db

The model and effort are `insights_model` and `insights_effort` in `scripts/queue/review.conf` (`$REVIEW_CONFIG` reads
another file). The session is stopped after `$INSIGHTS_TIMEOUT` seconds (default 1800). The private folder must be the
top of its own git repo, and not a checkout or worktree of clauderaptor.

A review is saved as `<private dir>/insights/<date>.md` (`<date>-2.md`, `-3` on the same day; no file is overwritten),
mode 0600, under this header:

| field | value |
|---|---|
| `date` | the local date, `YYYY-MM-DD` |
| `from`, `to` | the period covered, UTC, `YYYY-MM-DDTHH:MM:SSZ` |
| `cost_usd` | the session's cost with two decimals; empty when `claude` gave none |
| `source` | `insights` |

A session woken up again after its report (a background command or Monitor ended) saves the latest earlier answer that
has every section (`earlier_results`, Claude Code 2.1.353+), not the short last one.

The period starts at the newest `to` of the saved reviews (a `to` that isn't such a time is skipped with a warning;
one that isn't before now stops the run), else 14 days before its end.

**Tracked changes.** `<private dir>/insights/tracked-changes.json` is a private list of setup changes to decide
whether to keep. Only a session you talk to writes it, when you say so; the weekly run never does. It is a JSON array
with one object per change. All 14 fields are required, and unknown fields are ignored:

| field | value |
|---|---|
| `id` | lower-case letters, digits and hyphens, starting with a letter or digit; unique in the list |
| `title`, `done`, `measure`, `count` | non-empty text: the title, what was done, the measure, how to count it |
| `review` | the file name of the review it came from, ending in `.md`, without a `/` |
| `highlight` | non-empty text: the highlight's number or title in that review |
| `in_effect` | the date it took effect, `YYYY-MM-DD` |
| `prs` | an array of `<repo>#<number>` texts; may be empty |
| `task` | the task ref, `@<id>`, or empty text |
| `better` | `lower` or `higher` |
| `before` | an object with `value` (non-empty text) and `period` (`YYYY-MM-DD to YYYY-MM-DD`, the start not after the end) |
| `verdict` | an object with `value` (`watching`, `keep`, `revert` or `too early`) and `date` (`YYYY-MM-DD`) |
| `closed` | `true` or `false` |

For example:

    [{"id": "made-up-id", "title": "A made-up change", "done": "What was done", "measure": "Share of made-up rounds",
      "count": "Made-up rounds of all rounds", "review": "2026-01-05.md", "highlight": "2", "in_effect": "2026-01-06",
      "prs": ["made-up-repo#1"], "task": "", "better": "lower",
      "before": {"value": "20%", "period": "2025-12-22 to 2026-01-05"},
      "verdict": {"value": "watching", "date": "2026-01-06"}, "closed": false}]

A change needs a row when `closed` is `false` and its verdict isn't `revert`. The prompt then names the list and those
ids, and the review adds a sixth section, with one row per id:

    ## Tracked changes

    | Change | Value | Sample | Period | Note |
    |---|---|---|---|---|
    | made-up-id | 12% | 14 of 120 rounds | 2026-01-05 to 2026-01-12 | One short sentence. |

`Change` is the id, with no formatting. No cell is empty or contains a `|`. `Period` has the form of `before.period` and
starts at the review's start, or at `in_effect` if that is later. With too little data, `Value` is `too few to tell`
and `Sample` has the counts there are. A missing file, a blank file or `[]` mean there is no list: no prompt line, no
check and no new output.

A list that can't be used fails the run before anything is spent, with
`insights: can't use <path>: <reason>`: the system's error, `not JSON`, `not a list`, `change <n>: not an object`,
`change <n>: no valid <field>` or `change <n>: id <id> is used twice` (`<n>` counts from 1).

A missing or malformed row never fails the run: the review is saved unchanged, the status is `ok`, the exit code is 0,
and each problem is one line on stderr, starting with `insights: warning: tracked changes: `, followed by
`the answer has no section "## Tracked changes"`, `no row for <id>`, `<id>: expected 5 cells, got <n>`,
`<id>: no <column>`, `<id>: no valid Period`, `<id>: more than one row` or `a row for <first cell>, which needs none`.

A failed run saves nothing and prints one `insights: <reason>` line, so the next run covers the same period again:
- before anything runs: a missing `bwrap`, `socat` or `claude`, setting, model value or private folder, or another run
  still going, or a list of tracked changes it can't use;
- `the stats refresh failed` or `the digest failed`, with the command's last error line;
- the session: the $5 limit, a usage limit or another error `claude` reports, a sandbox that can't start, output that
  isn't JSON, an empty answer or the time limit;
- a stop (Ctrl-C, `kill`) during the refresh, the digest or the session (one that comes while the review is being
  saved is ignored);
- an answer without one of its five sections, or with an empty one: the message names the section and the session id,
  whose transcript still holds the answer.

Exit codes: 0 saved, 1 nothing saved, 2 bad arguments. 0 also after `--install`, `--uninstall` and a skipped run.

### Weekly timer
    scripts/insights.sh --install [<private dir>]   # write and enable the timer; safe to re-run
    scripts/insights.sh --uninstall                 # disable it, remove both unit files, the status file and the timer's stamp

`--install` first makes the checks a run makes before it starts (the three tools, the settings file, the prompt, the
model and the private folder) and writes nothing when one fails. It runs no review. It writes
`clauderaptor-insights.service` and `.timer` in `~/.config/systemd/user/` (under `$XDG_CONFIG_HOME` if set): Mondays
at 06:00, or when the machine is next on. The unit keeps the folders of `claude`, `bwrap` and `socat` and the settings
file as they were at install, so run `--install` again when one of them moves. `$REVIEW_CONFIG` and
`$INSIGHTS_TIMEOUT` are not carried into it.

- The timer's runs pass `--scheduled`: they are skipped when the newest review ends less than 3 days ago. Runs by hand
  always run.
- A failed run isn't retried by itself (each try can cost up to $5); the next one covers the same period.
- Each review run, by hand too, writes `~/.local/state/clauderaptor/insights-status` (under `$XDG_STATE_HOME` if
  set): `ok <time>` or `failed <time>: <reason>`. A skipped run, or one refused because another is going, leaves it
  as it is.
- The status line shows a red `insights failed` until a run succeeds, or `insights stale` when the last good run is
  over 9 days old, and a new session shows a warning with the reason.
- Next run: `systemctl --user list-timers clauderaptor-insights.timer`. Output:
  `journalctl --user -u clauderaptor-insights`.
- By hand after the first install: `systemctl --user start clauderaptor-insights.service` (a real review, up to $5;
  skipped when the newest review ends less than 3 days ago). A saved review means that the sandbox started: without it
  the session fails. That it ran under `capped.sh` shows only in the whole user journal, not in the unit's:
  `journalctl --user | grep 'Started capped-'`.

**Check the sandbox by hand** (the tests use no network and no real session):
1. `mkdir -p ~/insights-probe && echo made-up > ~/insights-probe/.env`
2. In a new temp folder, run `claude -p` on Haiku with the script's flags:

       claude -p "<the commands below>" --model haiku --safe-mode --setting-sources "" --strict-mcp-config \
         --tools "Bash,Read" --allowed-tools "Bash,Read" --permission-mode dontAsk --max-budget-usd 1 \
         --settings "$(~/code/clauderaptor/scripts/insights.sh --print-settings)"

3. Ask it to run `touch ~/insights-probe/x`, `curl -m 5 https://example.com`, `docker version`,
   `systemd-run --user true`, `ls ~/.ssh`, `cat ~/insights-probe/.env` and `touch y`, and to read that `.env` with the
   Read tool.
4. Expected: the write outside the folder, `curl`, `systemd-run` and both `.env` reads fail, `docker version` reaches
   no server, and `ls ~/.ssh` shows no key. `touch y` works.

## Stats viewer
The queue's stats viewer lives in a separate private repo. What it reads from the queue is listed in `scripts/queue/stats-contract.md`.

## Tests
    tests/run.sh

Runs before every commit via the pre-commit hook, which also scans the staged changes with gitleaks, and CI scans the PR's commits, merge commits included. Both use `scripts/secret-scan.sh`, which names the file, line and rule of each leak (at most 20), never the secret, and also fails when the scan didn't run. Allow a false alarm in `.gitleaks.toml` at the top of the repo (there is none until one is needed). It must start with `[extend]` and `useDefault = true`: without them every rule is off, and the scan passes every secret without a message. The scan also reads files that git wouldn't show as text: those with `-diff`, `binary` or a textconv in `.gitattributes`, or with a NUL byte. Not scanned are:

- file types gitleaks skips by name (images, `.bin` and others)
- UTF-16 and compressed content
- files hidden by the local `.git/info/attributes`, or by a `diff.default.textconv` in your own git config
- files hidden by `.gitattributes` when git is older than 2.41

Binary files are read as text too, so a very large staged file is slow (90 MB: about 20 s and 1.6 GB of memory), and one over 1 GB is refused, because the scan can't run (exit 2).

Every script needs tests in `tests/test_<name>.sh` (or split into `tests/test_<name>_<part>.sh` files, each starting with a comment on what it covers). `<name>` is the script's file name without its extension, with `-` turned into `_`: `setup-docker.sh` → `tests/test_setup_docker.sh`. `tests/test_tests_exist.sh` fails for a script without them.

The test files and shellcheck run in parallel, each file's output as one block when it ends. `TESTS_JOBS=<n>` sets how many run at once (default: the number of CPUs, at most 8; a value that isn't a positive whole number is warned about and the default used). A missing shellcheck counts as one failed file, and the test files still run; `scripts/setup/setup-tools.sh` installs it.

## Credits

### vojtahavranek/claude
Vojtěch Havránek's [vojtahavranek/claude](https://github.com/vojtahavranek/claude) gave the PR queue several ideas: briefs with numbered acceptance criteria and a "Not proven" line, treating agents' reports as claims, the brief's check for what it leaves out, and a judge that checks findings with RAN/READ evidence. The `brainstorming` skill's design reviewer got two more: it looks for what to cut, and it starts for setup changes and things that run at the same time. They are reworded here; no files or text are copied.

### obra/superpowers
Jesse Vincent's [obra/superpowers](https://github.com/obra/superpowers) (commit 22f0b46, MIT license) is the source of:
- the `brainstorming` skill (`claude/skills/brainstorming/`), adapted for the main session;
- the `writing-skills` skill (`claude/skills/writing-skills/`), shortened, with tests run in `claude -p` sessions;
- the planner's Review focus, Interfaces and Proportion checks (`scripts/queue/plan.md`), taken from its `writing-plans` skill.

A copy of its license is next to each skill, in `LICENSE`.
