#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016  # the texts hold backticks on purpose
# Tests for the brainstorming skill's Perspectives part: its section in claude/skills/brainstorming/SKILL.md (the six
# lines, the fresh reviewer), where the full path, the short path and the request file ask for it, and README.md.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SKILL="$ROOT/claude/skills/brainstorming/SKILL.md"
flat() { tr '\n' ' ' | tr -s ' '; }
# section <heading>: the text of that section alone, on one line.
section() { awk -v h="## $1" '/^## / { on = $0 == h; next } on' "$SKILL" | flat; }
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

persp="$(section Perspectives)"
in_order "A2: the six lines, in order" "$persp" \
  '**Perspectives:**' \
  '- **UX:** what the user sees and does, the texts, empty and error states' \
  '- **Backend and data:** what is stored or changed, migrations, what happens on failure' \
  '- **Architecture:** the parts that change, what is reused, the effect on other repos' \
  '- **Security and privacy:** access, secrets, untrusted input, what could leak' \
  '- **Tests:** the riskiest behaviours, and how each is proven' \
  '- **Operations:** rollout, undo, cost, docs'
has "A3" "$persp" 'Every design you show, and every request file, short or full, has this part' \
  'All six, in this order, one line or more each' 'or "not affected: <reason>"'
has "A4" "$persp" "Mark the user's decisions as theirs and yours as yours"
# The reviewer's paragraph on: the template's lines also hold words such as "secrets".
reviewer="$(printf '%s' "$persp" | grep -o '\*\*A fresh reviewer\.\*\*.*')"
has "A5" "$reviewer" 'Before you show the design, start one new agent on it if the design touches' \
  'sign-in or permissions' 'stored data' 'secrets' 'production, untrusted input' \
  "the computer's setup (installers, timers, hooks)" 'things that run at the same time' 'or has more than one part'
in_order "A6: the reviewer's input and output" "$persp" \
  'Give it the draft, what the user asked for and the repo, not the conversation' \
  'It changes nothing and returns two lists, each point with its evidence' \
  'Per perspective, the gaps that would change what gets built, or "no gaps"' \
  'What the design could drop or do more simply and still give the user what they asked for, or "nothing to cut"'
has "A7" "$persp" "Check each point yourself. Fix the real gaps, make the real cuts, and turn a choice that is the user's into a question" \
  'Reviewed: 4 gaps, 3 fixed, 1 question for you; 2 cuts made' 'One review round, no repeats'

in_order "A8: the full path, before the approval" "$(section "First: What Do You Actually Know?")" \
  'with its Perspectives part (see Perspectives)' "and get the user's approval of it"
in_order "A9: the short path, before the approval" "$(section 'Your First Message')" \
  'and its Perspectives part' 'ask them to approve it'

# The template holds a "## <n>. <title>" line, so this text ends at <HARD-GATE>, not at the next "## ".
request="$(awk '$0 == "<HARD-GATE>" { on = 0 } $0 == "## The Request File" { on = 1 } on' "$SKILL" | flat)"
in_order "A10: the slot in the request file's template" "$request" \
  '**What:**' '**Perspectives:** the six lines from the design (see Perspectives).' '**Out of scope:**'

in_order "A11: where the section sits" "$(grep '^## ' "$SKILL" | flat)" '## Size the Work' '## Perspectives' '## The Request File'

item="$(awk '/^## / { on = $0 == "## Use" } on' "$ROOT/README.md" | grep '^- Brainstorming:')"
has "A12: the Brainstorming item" "$item" 'six perspectives' 'a fresh agent'
credit="$(awk '/^##/ { on = $0 == "### vojtahavranek/claude"; next } on' "$ROOT/README.md" | flat)"
has "A12: the credit" "$credit" 'what to cut'

finish
