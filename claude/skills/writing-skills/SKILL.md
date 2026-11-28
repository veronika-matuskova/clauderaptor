---
name: writing-skills
description: Use when you write or change an instruction file in this repo - `claude/skills/*`, `claude/rules/*`, `claude/agents/*`, `claude/CLAUDE.md`, or the queue prompts `scripts/queue/plan.md`, `review-judge.md`, `review-tests.md` and `sniff.md`.
---

Adapted from obra/superpowers `writing-skills` (commit 22f0b46, MIT license; see `LICENSE` here).

Guidance in these files applies to every session at once (`~/.claude` is a symlink to this repo's `claude/`).
Write only guidance you have seen fix a failure.

## 1. Baseline first

Before you write or change guidance, watch an agent fail without the guidance. Run the no-guidance control
(section 2) on a task that tempts the failure. If the control doesn't fail, there is nothing to fix: stop, and
don't write the guidance.

## 2. Micro-tests

A micro-test checks the wording itself, sample by sample:

- **One sample = one fresh `claude -p` session**, run under `~/code/clauderaptor/scripts/capped.sh`.
- **The real context** the guidance will live in, the whole file, not the guidance alone:
  - a skill, rule file, agent file or `CLAUDE.md`: the system prompt is the whole file; the user message is a
    task that tempts the failure.
  - a queue prompt (`plan.md`, `sniff.md`, `review-tests.md`, `review-judge.md`): build it the way
    `scripts/queue/review.sh` does. The `-p` message is a task header that tempts the failure, then the whole
    prompt file; the system prompt (`--append-system-prompt-file`) is a rules file.
- **Always run a no-guidance control** next to the wording under test: the same file without the guidance.
- **Reps per variant:** 5 when the guidance runs on Sonnet or Haiku, 3 when it runs on Opus (e.g. `plan.md`,
  `review-judge.md`). One round has at most the control plus 2 wordings.
- **Read every flagged hit by hand.** Score with grep if you like, but template echoes and quoted
  counter-examples look like hits; counts alone overstate both failure and success.
- **Variance is a result.** When the wording binds, the reps land on the same shape. Reps that land on
  different shapes mean the wording doesn't bind: tighten the form before you add words.
- **Use the model the guidance runs on**, with `--model`: `scripts/queue/review.conf` names it for the queue
  prompts, an agent file's `model:` for an agent. Name a cheap model when the guidance runs on a cheap one.
- **Flags,** the ones `scripts/queue/review.sh` starts its sessions with: `--output-format json`,
  `--permission-mode auto`, `--model`, `--effort` (for a queue prompt, its kind's `<kind>_effort` in
  `review.conf`), `--safe-mode`, the system prompt with `--append-system-prompt-file`, and
  `--disallowed-tools "Edit,Write,NotebookEdit"`. Without `--safe-mode` the session loads the installed
  guidance from `~/.claude` (a symlink to this repo's `claude/`), so the control wouldn't be a control.

A sample of `review-judge.md`, run from the checkout, with its files in the test folder (`task.md`: the
task header, then the prompt variant):

```sh
t=~/code/clauderaptor/tasks/skill-tests/<file-slug>-<yyyy-mm-dd>
~/code/clauderaptor/scripts/capped.sh claude -p "$(cat "$t/task.md")" --output-format json --permission-mode auto \
  --model opus --effort high --safe-mode --append-system-prompt-file "$t/rules.md" \
  --disallowed-tools "Edit,Write,NotebookEdit" </dev/null > "$t/control-1.json"
```

**Where they go:** `tasks/skill-tests/<file-slug>-<yyyy-mm-dd>/` in the main checkout (gitignored by
`tasks/*`), never a committed path. It holds the context file of each variant, the task prompt, one
`<variant>-<n>.json` per rep, and `notes.md` with the hand-read score of each rep.

## 3. Match the form to the failure

Name the baseline's failure first, then use its form. The form that fixes one kind of failure makes another
worse.

| Baseline failure | Right form | Wrong form |
|---|---|---|
| A rule skipped under pressure (knows better, does it anyway) | A prohibition plus a rationalization table (excuse -> reality) | Soft guidance ("prefer", "consider") |
| Output with the wrong shape (bloated, verdict buried, spec restated) | A positive recipe: say what the output is, its parts in order | A list of "don't"s |
| A required part left out of something it already writes | A required slot in the template the agent fills in | A prose reminder near the template |
| Behaviour that should depend on a condition | A conditional on an observable predicate ("if the brief exists, name it") | An unconditional rule plus exemptions |

Prohibitions backfire on shape failures: under a competing pull, the agent negotiates with "don't X". A recipe
leaves nothing to negotiate: the output has the stated shape or it doesn't.

Whichever form you pick:

- **No nuance clauses.** "Don't X unless it matters" reopens the negotiation. Write a real exception as its own
  conditional on an observable predicate.
- **Exemption clauses don't scope.** "This limit doesn't apply to code blocks" still suppresses code blocks. If
  part of the output must be exempt, restructure so the rule can't reach it.

## 4. Descriptions

A skill's `description` says only when to use the skill, never its workflow. Start it with "Use when" and
name the situation or trigger. The reason: in the source's testing, an agent that read a description summing
up the workflow followed the description and skipped the skill's body.
