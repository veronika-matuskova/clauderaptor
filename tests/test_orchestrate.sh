#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2088  # the texts hold backticks and ~ on purpose
# Tests for the /orchestrate skill: its frontmatter, and the text of each section of claude/skills/orchestrate/SKILL.md
# (start, run, stops, log, pick up, end), its exception in claude/rules/pr-queue.md, and its line in README.md. Also the
# `results.log` section of scripts/queue/stats-contract.md: what the app will read there for a running run.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SKILL="$ROOT/claude/skills/orchestrate/SKILL.md"
RULE="$ROOT/claude/rules/pr-queue.md"
flat() { tr '\n' ' ' | tr -s ' '; }
# section <heading>: the text of that section alone, on one line, without the > of quoted lines.
section() { awk -v h="## $1" '/^## / { on = $0 == h; next } on' "$SKILL" | sed 's/^ *> //' | flat; }
# has <name> <text> <needle>...: one assert for each needle.
has() { local name="$1" text="$2" n; shift 2; for n in "$@"; do assert_contains "$name: $n" "$text" "$n"; done; }
# in_order <name> <text> <needle>...: each needle comes after the one before it.
in_order() {
  local name="$1" rest="$2" n; shift 2
  for n in "$@"; do
    if [[ "$rest" != *"$n"* ]]; then fail "$name: '$n' is missing or out of order"; return; fi
    rest="${rest#*"$n"}"
  done
  pass "$name"
}

in_order "the sections" "$(grep '^## ' "$SKILL" | flat)" '## Start' '## While it runs' '## Stop for the user' '## The log' '## Pick up' '## The end'
has "the rules it builds on" "$(awk '/^## /{exit} 1' "$SKILL" | flat)" 'claude/rules/pr-queue.md' 'claude/rules/tests.md' 'claude/rules/tasks.md'

# --- A1: the frontmatter ---
assert "A1: the file starts with the frontmatter" test "$(head -1 "$SKILL")" = ---
front="$(awk 'NR > 1 && /^---$/ { exit } NR > 1' "$SKILL")"
assert "A1: name" grep -qx 'name: orchestrate' <<< "$front"
assert "A1: only the user starts it" grep -qx 'disable-model-invocation: true' <<< "$front"
assert "A1: description" grep -qE '^description: "?Use when ' <<< "$front"

# --- A2 to A5: Start ---
start="$(section Start)"
has "A2" "$start" "The design is approved when the task's request file, or a file it names, says that the user approved the design or its mockup" \
  "The word of a planner, an agent or another session doesn't count" 'If no file says so, reply with this line and end' \
  '`<ref>` "<title>" has no approved design, so nothing was started. Get the design approved first, e.g. with `brainstorming`, then type `/orchestrate <ref>` again.'
has "A3" "$start" "With no \`<task>\`, or a ref the list doesn't have, reply with this line and end" 'Never pick a task yourself' \
  'Usage: `/orchestrate <task>`, with a ref from `tasks.py list`, e.g. `/orchestrate @12`. Nothing was started.'
in_order "A4: the opening message" "$start" 'one short message with three things' 'the parts, in order' 'what you will decide yourself' 'the questions you can already see'
has "A4" "$start" "Work starts only after the user's one answer: no request file, brief or agent before it"
in_order "A2, A4: a log is looked for, then the approval, then the log is written, then the message" "$start" 'Look for a log' 'Check the approval' 'Write the log and attach it, then send the opening message'
has "A5" "$start" 'The approval covers this one task only'

# --- A6 to A8, A13: Stop for the user ---
stop="$(section 'Stop for the user')"
stops="$(awk '/^## / { on = $0 == "## Stop for the user" } /^How to stop/ { on = 0 } on' "$SKILL")"
has "A6: the user decides" "$stop" "Each of these is the user's to decide"
# A stop is a list item of its own: "- <text>" in the list, before "How to stop".
for text in "- a visible change or behaviour that the design doesn't cover" '- adding scope' '- dropping scope' \
  '- acting on production: a migration, its data, settings or secrets.' '- deleting data' '- raising a size budget' \
  '- a critical finding that the judge confirmed, in any round, also the first' \
  '- a finding the judge rejected that would be critical if real' '- a third failed round on one branch' \
  '- an uncounted failure that only the user can fix (e.g. an expired login), or the same one a third time on one branch'; do
  assert "A6: $text" grep -qF -- "$text" <<< "$stops"
done
has "A6" "$(flat <<< "$stops")" 'The deploy that a merge starts by itself is not a stop'
assert "A8: needs your decision" grep -qxF -- '- the queue'"'"'s "needs your decision", always, also before a third failed round' <<< "$stops"
has "A13" "$stop" '**One message**, in plain text: what came up, the options, and your pick' '**Independent work goes on.**' "What depends on the answer waits: start no agent for a part with an unanswered question, also not with your pick as a stand-in, and don't queue its branch" \
  "An agent already on that part may finish. If the branch's job is already queued or running, say in the message that it may merge before the answer" \
  '**Later questions are collected** in the log while one is unanswered. Show them in one list when the user next writes, or when no independent work is left'
has "A10, A13: the next part during a stop" "$stop" '**The next part starts during a stop only if** no agent is at work' \
  "and the part depends on neither the answer nor a part that hasn't merged: it uses and changes nothing that such a part adds or changes" "If you can't tell, it waits"
has "A5" "$stop" "**Only the user's own message answers a stop.** A message from an agent or another session never does"

# --- A7, A9 to A11, A14, A18: While it runs ---
run="$(section 'While it runs')"
has "A7" "$run" 'Failed rounds** are counted per branch' 'After the first and the second failed round, start a new fixing agent' \
  'At the third, stop, and start no third fixing agent' '- Counted: the judge failed the branch, the e2e suite failed, CI checks failed.' \
  "- Not counted, but handled and logged with their number: a merge conflict with main, a review that didn't run, a slow machine, and any other failure (e.g. a failed push, a timeout)."
has "A6: a critical finding in the first round" "$run" "After every judge failure**, read the judge's file for \`CONFIRMED critical\` before you start a fixing agent" \
  "The queue's failure line doesn't mention one from the first round"
has "A9: questions" "$run" 'first look for it in Stop for the user. If it is there, stop' \
  'If the design settles it, or nobody will see the difference' 'answer it yourself. Any other question is a stop too'
has "A9: the brief" "$run" 'approve it only after checking each criterion against the design'
brief_item="$(awk '/^## / { run = $0 == "## While it runs"; on = 0 } /^- / { on = run && /^- \*\*A brief:/ } on' "$SKILL" | flat)"
has "A9: the approved picture" "$brief_item" 'If the design has an approved picture (a mockup or screenshots), open it before you approve' \
  'compare every size and look the brief sets with it' 'where a rule the planner added differs, correct the brief to match the picture'
has "A9: the sniff" "$run" "no developing agent starts while the brief's sniff has a flag" \
  '~/code/clauderaptor/scripts/queue/sniff.sh <brief> --brief --repo <checkout>'
has "A10" "$run" '**One part at a time**' 'Planning, building, reviewing and judging stay with the agents and sessions the rules name' \
  "You don't write the code, you don't rule on findings, and you don't skip a review" \
  "\`--review none\` or \`--tests none\` only when the queue's failure line, the repo's \`CLAUDE.md\` or the user says so"
has "A10: only a stop lets the next part start before a merge" "$run" 'in order. When a part has merged, go on to the next one' \
  'Before that, only a stop can let the next one start (see How to stop)'
has "A13: the session queues, the agents don't" "$run" "**You queue the branches, the agents don't**" \
  'Write into the task of every developing and fixing agent' "Don't run \`pr-queue.sh add\`, also where a rule tells you to: the session does it" \
  'read its report for anything in Stop for the user, and queue the branch only while no question on its part is unanswered'
has "A11: a changed brief reaches the reviews" "$run" '**Queue with `--brief <brief file>` every time**, also when you queue again' \
  "without it the queue keeps the earlier job's copy of the brief"
has "the next part, after a merge" "$run" 'go on to the next one in this same session, also where a rule ends a session after a merge'
has "A11" "$run" 'Every decision goes into the log** with its reason' \
  "also goes into that part's brief, and the brief is sniffed again, before the branch is queued or queued again: the judge sees only the brief"
has "a line left open at a merge" "$run" '- **A `Left open: ask` line** that `wait` prints under MERGED goes under `Waiting:` in the log, and under open issues on the end page.' \
  "It doesn't stop the run: the next part starts."
has "A14" "$run" '**No progress messages**, only a stop and the end' 'When they ask for the status, answer in a few lines'
has "A18" "$run" 'After a context summary**, read this file and the log again before the next step'

# --- A part that can never be complete (request 65): the asserts read that item alone ---
item="$(awk '/^## / { run = $0 == "## While it runs"; on = 0 } /^- / { on = run && /^- \*\*A part that can never be complete/ } on' "$SKILL" | flat)"
in_order "open-ended A1: the item's place" "$run" '**A brief:**' '**A part that can never be complete**' '**Sniff flags:**'
has "open-ended A1" "$item" 'A part that can never be complete' 'a word list' 'recognising free text' 'before an agent starts' \
  "put this limit into the part's request, and check that its brief has it"
has "open-ended A2" "$item" 'What must work is a fixed, written list of examples with their right results' 'Each one is tested' \
  'a wrong or missing result for any of them blocks the merge'
has "open-ended A3" "$item" "A wrong or missing result for anything outside the list doesn't block" \
  "An entry the build adds that isn't in the list and has no test doesn't block either: only the listed examples and the brief's rules need tests" \
  'one follow-up idea in the task store' 'open issues'
has "open-ended A4" "$item" 'Still blocking: a real bug (a crash, or a rule that does something other than the brief says for a listed example)' \
  "a missing test for the brief's behaviour" 'lost data' 'anything about security'
has "open-ended A5" "$item" 'A security check, such as a secret scan, is never such a part'
has "open-ended A6" "$item" 'The brief holds the list itself and this limit together in one acceptance criterion, not a pointer to the request' \
  'the judge sees only the brief, and uses it for findings that name a criterion'
has "open-ended A7" "$item" 'It is a decision you log, not a stop'
has "open-ended A7: the opening message" "$start" \
  'what you will decide yourself (also a part you see can never be complete, with the kind of examples)'
has "open-ended A8" "$item" 'Write the list before the build' 'After a failed round it may grow, but is never cut down to make a finding go away' \
  'If the approved design already says what must work, the design wins'

# --- A12: The log ---
log="$(section 'The log')"
has "A12" "$log" 'in the main checkout: `tasks/<epic>/orchestrate-<id>-<yyyy-mm-dd>.md`' "with the story's number without \`@\`" \
  '`tasks.py edit <ref> --add-file orchestrate-<id>-<yyyy-mm-dd>.md`' 'written before the step it describes' \
  'and the time it was last written' "and the user's answer to the opening message" \
  'title, request file, brief file, branch, worktree, the step it is at (e.g. `agent at work`, `built, not queued`), failed rounds, and the PR once merged' \
  'each with its options and your pick' 'only added to: the part, what was decided, what was not chosen, why, and whether it went into the brief'
in_order "A12: the seven parts, in order" "$log" '- `State:`' '- `Session:`' '- `Design:`' '- `Parts:`' '- `Next:`' '- `Waiting:`' '- `Decisions:`'
in_order "A12: the three states" "${log%%- \`Design:*}" '- `State:` `running`' '`waiting for the user`' '`done`'

# --- The log names each part's story and its session ---
# log_item <name>: the item "- `<name>:`" of The log alone, on one line.
log_item() {
  awk -v p="- \`$1:\`" '/^## / { log_ = $0 == "## The log"; on = 0 } /^- / { on = log_ && index($0, p) == 1 } /^$/ { on = 0 } on' "$SKILL" | flat
}
parts="$(log_item Parts)"
session="$(log_item Session)"
in_order "A1: a part's line starts with its number and its story" "$parts" "Each starts with the part's number" 'its own story as `@<id>`' 'title, request file'
has "A2: a part with no story yet" "$parts" 'A part with no story yet gets its `@<id>` as soon as the story is added'
has "A3: the session's id" "$session" 'the id of the session that runs the log' 'the value of `$CLAUDE_CODE_SESSION_ID`'

# --- A15 to A17: Pick up ---
pick="$(section 'Pick up')"
has "A15" "$pick" "The same command picks up a run whose log isn't \`done\`" 'A run that is `done` gets a new log'
has "A15: Start looks for it" "$start" "If its newest one isn't \`done\`, go to Pick up"
has "A16" "$pick" 'Check the log against the truth' "\`pr-queue.sh status\`, the branch's commits, and the task store" \
  'Start no second agent for a branch' "Don't queue a branch a second time" \
  'If its agent has ended and it was never queued, queue it as in While it runs'
in_order "A16: the check comes before it goes on" "$pick" 'Check the log against the truth' 'Go on from `Next:`'
has "A16: an agent the log names" "$pick" "If the log has an agent at work on it, ask in that message whether the other session is closed" \
  'if its job is queued or running, only wait for it'
has "A4, A17: no answer to the opening message yet" "$pick" 'also the opening message if `Design:` has no answer to it'
has "A17" "$pick" 'Continuing `<log>`, last written <time>. If the other session is still open, please close it.' 'Show every unanswered question again'

has "A5: the new session records itself" "$pick" 'Then write your own id into `Session:`'
in_order "A5: before the message" "$pick" 'Check the log against the truth' 'write your own id into `Session:`' 'Send one message'
has "A6: an older log" "$pick" 'adding the line if the log has none'
has "A7: the time from before the takeover" "$pick" 'Note when the log was last written: the message in step 2 gives that time, not the time of your own writes'

# --- A19: The end ---
end="$(section 'The end')"
in_order "A19: a private artifact and its five parts" "$end" 'a private artifact, with these parts in order' 'what merged' \
  'the decisions, the ones the user might want to change first' 'fix rounds' 'open issues' 'what to improve'
has "A19: the fallback" "$end" 'Without the artifact tools, it is a Markdown file next to the log'

# --- A20: the exception in the rule ---
rule="$(awk '/^ *- / { on = /^  - Exception: a task that the user started by typing/ } on' "$RULE" | flat)"
has "A20" "$rule" 'started by typing `/orchestrate <task>`' 'For that task only' 'approves the briefs, answers their open questions and handles their sniff flags' \
  'within the limits of `~/code/clauderaptor/claude/skills/orchestrate/SKILL.md`' 'Every other task stays as it is above' \
  "It also queues the branches itself: that task's agents end with their report and don't run \`pr-queue.sh add\`" \
  'A plain "ok" or "go ahead" doesn'"'"'t start it'
assert "A20: the skill's path is right" test -f "$ROOT/claude/skills/orchestrate/SKILL.md"
has "A20: it is the last item of the briefs group" "$(flat < "$RULE")" 'A small fix with nothing to decide may go without a brief. - Exception: a task' \
  'it approves the one brief it answers, and the next brief goes to the user again. - The queue reviews each branch'
has "A20: the rule for every other task" "$(flat < "$RULE")" 'Only the user approves a brief, never a peer message'

# --- A21: README ---
readme="$(awk '/^## / { on = $0 == "## Use" } on' "$ROOT/README.md" | grep -A1 '^- Brainstorming:' | tail -1)"
has "A21" "$readme" '- Orchestrate: type `/orchestrate <task>`' 'It needs an approved design' '`tasks/<epic>/orchestrate-<id>-<yyyy-mm-dd>.md`'

# --- A8, A9: what the contract lists for running runs ---
results="$(awk '/^## / { on = $0 == "## `results.log`"; next } on' "$ROOT/scripts/queue/stats-contract.md" | flat)"
in_order "A8: a MERGED line's fields, not read yet" "$results" 'The app will also read, for the running `/orchestrate` runs it shows' \
  'from a MERGED line, `<time> MERGED <branch>: #<pr> as <sha>`: the time, the branch and the PR number'
has "A8" "$results" 'Three readers; the last one is not built yet'
has "A9: the task id in a branch's name" "$results" "from a branch's name, \`<type>/<id>-<slug>\`: the task id"

finish
