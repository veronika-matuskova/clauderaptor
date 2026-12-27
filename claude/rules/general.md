# General rules

- Keep changes minimal and focused on the request.
- Never commit secrets (.env, credentials).
- Nothing from the knowledge base (`~/code/clauderaptor/kb/`), the task store, `tasks.json` or `tasks/` (titles,
  descriptions, epic names, file text) goes into a public repo: not its files, tests, commits, PR bodies or issues.
  Tests use made-up data. Request numbers and task ids in branch names, PR titles and commit subjects, such as
  `(request 28c)` and `(task 431)`, are fine.
- Run mutation loops, and anything else that may start processes or use memory without end, under
  `~/code/clauderaptor/scripts/capped.sh <command...>`: it caps their processes and memory, so a runaway is
  stopped there instead of freezing WSL.
