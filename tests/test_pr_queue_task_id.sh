#!/usr/bin/env bash
# shellcheck shell=bash
# Tests for pr-queue.sh and the task's id in branch names and PR titles: add refuses a branch that isn't
# <type>/<id>-<slug> (the message, its rename command and suggested name), except an old name whose latest job in the
# repo's queue didn't merge; run adds " (task <id>)" to a new PR's title and merges with the PR's title as the squash
# commit's subject; PR_QUEUE_BRANCH_CHECK=0 turns off the refusal only; and the rule, README and header that say so.
# The shared setup is in tests/pr_queue_lib.sh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
unset PR_QUEUE_BRANCH_CHECK   # the refusal is on, as for a user
export PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0

# addq <args...>: runs add, sets out and rc.
addq() { out="$(Q add "$@")"; rc=$?; }
queued() { find "$RQ/queue" -name '*.job' 2>/dev/null | wc -l; }
unqueue() { rm -f "$RQ"/queue/*; }
events() { cat "$EVENTS" 2>/dev/null | wc -l; }
# message <branch> <worktree> <new name>: the whole refusal.
message() {
  echo "pr-queue: the branch name $1 isn't <type>/<id>-<slug>, with the id of its task (@<id> in the task store, without the @), e.g. fix/431-keep-pr-body. Add the task first if there is none, then rename the branch, with the id for <id>: git -C '$2' branch -m '$3'"
}
# refused <name> <branch>: the last addq refused that branch and left the queue empty. let_in <name> <branch>: it
# queued that branch, as the only job, which is then removed: the same folder does get a job.
refused() {
  assert_contains "$1: refused" "$out" "pr-queue: the branch name $2 isn't <type>/<id>-<slug>, "
  assert "$1: exit 1" test "$rc" = 1
  assert "$1: nothing queued" test "$(queued)" = 0
}
let_in() { assert_contains "$1: queued" "$out" "pr-queue: queued $2 (1 in the queue of "; unqueue; }
rename() { git -C "$1" branch -m "$2"; }
WT="$TMP/wt-names"; mkwt names names.txt x fix/keep-body

echo "-- A1: a branch without an id is refused, before anything is stored"
printf '# Brief\n' > "$TMP/brief.md"; echo "No such line" > "$TMP/body.md"
addq "$WT" fix "Keep"
assert "A1: the whole message" test "$out" = "$(message fix/keep-body "$WT" 'fix/<id>-keep-body')"
assert "A1: exit 1" test "$rc" = 1
assert "A1: no job" test "$(find "$RQ/queue" -type f | wc -l)" = 0
assert "A1: no event" test "$(events)" = 0
addq --brief "$TMP/brief.md" "$WT" fix "Keep" "$TMP/body.md"
assert "A1: refused before the Not proven check" test "$out" = "$(message fix/keep-body "$WT" 'fix/<id>-keep-body')"
rename "$WT" fix/431-keep-body; addq "$WT" fix "Keep"
assert "A1: with the id: an event in the same file" test "$(events)" = 1
let_in "A1: with the id" fix/431-keep-body

echo "-- A2: near misses, and names of the right form"
for b in fix/431- 431-x fix-431-x fix/431b-x fix/0-x fix/031-x Fix/431-x p3/431-x ci-cd/431-x fix/431-a/b fix/431--x feat/p3-10-1-x; do
  rename "$WT" "$b"; addq "$WT" fix x; refused "A2: $b" "$b"
done
for b in fix/1-x fix/431-keep-pr-body feat/431-v2.1_b; do
  rename "$WT" "$b"; addq "$WT" fix x; let_in "A2: $b" "$b"
done

echo "-- A3: the printed command works, also for a folder with a space and a quote"
mkwt "it's here" words.txt x fix/keep-words
addq "$TMP/wt-it's here" fix x
cmd="git -C ${out##*: git -C }"; bash -c "${cmd/<id>/431}"
addq "$TMP/wt-it's here" fix x
let_in "A3: renamed by the command" fix/431-keep-words

echo "-- A4: the suggested name"
# suggests <branch> <type given to add> <new name>
suggests() {
  rename "$WT" "$1"; addq "$WT" "$2" x
  if [[ "$out" == *": git -C '$WT' branch -m '$3'" ]]; then pass "A4: $1 as $2: $3"; else fail "A4: $1 as $2: $3"; echo "       got: $out"; fi
}
suggests keep-body docs 'docs/<id>-keep-body'
suggests feat/a/b fix 'feat/<id>-a-b'
suggests fix/431 fix 'fix/<id>-<slug>'
suggests Fix/keep docs 'docs/<id>-keep'
suggests fix/_a+b fix 'fix/<id>-a-b'

echo "-- A5: an old name whose latest job didn't merge is let through"
OLD="$TMP/wt-old"; reset_pr; mkwt old
PR_QUEUE_BRANCH_CHECK=0 Q add "$OLD" fix x >/dev/null
addq "$OLD" fix x
assert_contains "A5: queued" "$out" "queued fix/old (1 in"
touch "$TQ/e2e_fail"; echo body > "$TQ/body.md"
echo "bash '$ROOT/scripts/queue/pr-queue.sh' add '$OLD' fix x '$TQ/body.md' > '$TQ/add.out' 2>&1; rm '$RQ'/queue/*" > "$TQ/on_e2e"   # a running job: add needs a body file
Q run >/dev/null
assert_contains "A5: running" "$(cat "$TQ/add.out")" "queued fix/old (1 in"
addq "$OLD" fix x; let_in "A5: failed" fix/old
Q drop "$R" fix/old "not needed" >/dev/null
assert_contains "A5: the drop is its last result" "$(tail -1 "$RQ/results.log")" "DROPPED fix/old: not needed"
addq "$OLD" fix x; assert_contains "A5: dropped" "$out" "queued fix/old (1 in"
rm -f "$TQ/e2e_fail"; PR_QUEUE_MERGE=0 Q run >/dev/null
assert_contains "A5: READY is its last result" "$(tail -1 "$RQ/results.log")" "READY fix/old: #7"
addq "$OLD" fix x; assert_contains "A5: READY" "$out" "queued fix/old (1 in"
# An abandoned job has no result line: the branch's last line, here a merge, is an earlier job's.
mv "$RQ"/queue/*.job "$RQ/running/"; echo "2026-01-01 00:00:00 MERGED fix/old: #6 as 1234567" >> "$RQ/results.log"
out="$(Q run)"; assert_contains "A5: the job was abandoned" "$out" "fix/old was left unfinished by an earlier runner"
addq "$OLD" fix x; let_in "A5: abandoned" fix/old

echo "-- A6: an old name whose latest job merged is refused"
reset_pr; mkwt once; PR_QUEUE_BRANCH_CHECK=0 Q add "$TMP/wt-once" fix x >/dev/null; Q run >/dev/null
assert "A6: merged only: the job is in done/" in_done fix-once
mkwt once; addq "$TMP/wt-once" fix x; refused "A6: merged only" fix/once
reset_pr; mkwt twice; touch "$TQ/e2e_fail"
PR_QUEUE_BRANCH_CHECK=0 Q add "$TMP/wt-twice" fix x >/dev/null; Q run >/dev/null; rm "$TQ/e2e_fail"
addq "$TMP/wt-twice" fix x; assert_contains "A6: after the failure: queued" "$out" "queued fix/twice (1 in"
Q run >/dev/null
assert "A6: failed, then merged: a job in failed/ and one in done/" eval 'in_failed fix-twice && in_done fix-twice'
mkwt twice; addq "$TMP/wt-twice" fix x; refused "A6: failed, then merged" fix/twice

echo "-- A7: a branch that only another repo's queue knows is refused"
S2="$TMP/second"; git clone -q "$TMP/origin.git" "$S2" 2>/dev/null; RQ2="$PR_QUEUE_DIR/repos/second"
git -C "$S2" checkout -q -b fix/shared; git -C "$S2" commit -q --allow-empty -m x
mkdir -p "$RQ2/failed"; printf 'worktree=%s\nbranch=fix/shared\ntype=fix\ndescription=x\n' "$S2" > "$RQ2/failed/1-fix-shared.job"
echo "2026-01-01 00:00:00 FAILED fix/shared: x" > "$RQ2/results.log"
mkwt shared; addq "$TMP/wt-shared" fix x; refused "A7: in the first repo" fix/shared
addq "$S2" fix x; assert_contains "A7: its own repo knows it" "$out" "queued fix/shared (1 in the queue of second)"
rm "$RQ2"/queue/*   # or the next run would work on both repos at once

echo "-- A8: a job that moves from queue/ to running/ during the lookup is still found"
mkwt moves; PR_QUEUE_BRANCH_CHECK=0 Q add "$TMP/wt-moves" fix x >/dev/null
mkdir -p "$TQ/moving"
old="$(find "$RQ/queue" -name '*-fix-moves.job')"
# sed (pr-queue.sh reads a job's fields with it): moves that job away just before it is read in queue/.
# shellcheck disable=SC2016  # expands in the stub
printf '#!/usr/bin/env bash\nif [ "${!#}" = %q ] && [ -f %q ]; then mv %q %q; fi\nexec %q "$@"\n' "$old" "$old" "$old" "$RQ/running/" "$(command -v sed)" > "$TQ/moving/sed"
chmod +x "$TQ/moving/sed"
# (with a body file: add refuses a branch with a running job without one)
out="$(PATH="$TQ/moving:$PATH" Q add "$TMP/wt-moves" fix x "$TQ/body.md")"
assert "A8: the job moved" test -n "$(find "$RQ/running" -name '*-fix-moves.job')"
let_in "A8: the moved job" fix/moves
rm -f "$RQ"/running/*

echo "-- A9, A12: the title gets the id on both PR paths, and is the squash commit's subject"
# nocreate <name>: the worktree's branch has no scripts/create-pr.sh, so the PR is opened with gh pr create.
nocreate() { git -C "$TMP/wt-$1" rm -q scripts/create-pr.sh; git -C "$TMP/wt-$1" commit -qm rm; }
merge_call() { grep '^pr merge ' "$TQ/gh.log"; }
for how in create-pr.sh gh; do
  reset_pr; mkwt "keep-$how" keep.txt "$how" fix/431-x
  want="fix Keep it (task 431)"
  if [ "$how" = gh ]; then nocreate "keep-$how"; want="gh-create fix: Keep it (task 431)"; fi
  addq "$TMP/wt-keep-$how" fix "Keep it"
  assert "A9: $how: the job keeps the description as given" grep -qx 'description=Keep it' "$(find "$RQ/queue" -name '*-fix-431-x.job')"
  Q run >/dev/null
  assert "A9: $how: the PR's title" test "$(cat "$TQ/created.log")" = "$want"
  assert "A12: $how: the subject, one argument" test "$(cat "$TQ/merge_subject")" = "fix: Keep it (task 431) (#7)"
  assert_contains "A12: $how: the other options stay" "$(merge_call)" "pr merge 7 --squash --match-head-commit "
  assert_not_contains "A12: $how: no --body" "$(merge_call)" "--body"
done

echo "-- A10: the suffix is added exactly once"
# titled <how> <description> <title>: the title of the PR that a job of fix/431-<how> opens.
titled() {
  reset_pr; Q add "$TMP/wt-once-$1" fix "$2" >/dev/null; PR_QUEUE_MERGE=0 Q run >/dev/null
  assert "A10: $1: $2" test "$(cat "$TQ/pr_title")" = "fix: $3"
}
mkwt once-create once.txt x fix/431-create; mkwt once-gh once.txt x fix/431-gh; nocreate once-gh
titled create "Keep it (task 431)" "Keep it (task 431)"
titled gh "Keep it (task 431)" "Keep it (task 431)"
titled create "Keep it(task 431)" "Keep it(task 431) (task 431)"
titled create "Keep it (task 43)" "Keep it (task 43) (task 431)"
titled create "Keep it (task 431) again" "Keep it (task 431) again (task 431)"

echo "-- A11: a re-queue of a branch with an open PR leaves its title alone"
reset_pr; echo fail > "$TQ/checks_seq"; mkwt re re.txt x fix/431-re
Q add "$TMP/wt-re" fix "Keep it" >/dev/null; Q run >/dev/null
rm "$TQ/checks_seq"; : > "$TQ/gh.log"
Q add "$TMP/wt-re" fix "Other words" >/dev/null; Q run >/dev/null
edits="$(grep '^pr edit ' "$TQ/gh.log")"
assert_contains "A11: the PR was edited" "$edits" "pr edit 7 --body-file"
assert_not_contains "A11: not its title" "$edits" "--title"
assert "A11: the subject is its title, the suffix once" test "$(cat "$TQ/merge_subject")" = "fix: Keep it (task 431) (#7)"

echo "-- A13: a title edited while the checks run is the subject"
# shellcheck disable=SC2016  # a literal $
new='fix: "Keep"  it'"'"'s $HOME (task 431)'
reset_pr; mkwt edited edited.txt x fix/431-edited; printf '%s\n' "$new" > "$TQ/new_title"
echo "cp '$TQ/new_title' '$TQ/pr_title'" > "$TQ/on_checks"
Q add "$TMP/wt-edited" fix "Keep it" >/dev/null; Q run >/dev/null
assert "A13: the edited title" test "$(cat "$TQ/merge_subject")" = "$new (#7)"

echo "-- A14: a title that can't be read doesn't stop the merge"
warning="   could not read the title of #7; GitHub chooses the squash commit's subject"
for how in fails empty; do
  reset_pr; mkwt "$how" "$how.txt" x "fix/431-$how"; sha="$(git -C "$TMP/wt-$how" rev-parse HEAD)"
  if [ "$how" = fails ]; then touch "$TQ/title_fail"; else echo ": > '$TQ/pr_title'" > "$TQ/on_checks"; fi
  Q add "$TMP/wt-$how" fix "Keep it" >/dev/null; out="$(Q run)"
  assert_contains "A14: $how: merged" "$out" "MERGED fix/431-$how: #7"
  assert "A14: $how: the merge call as before, no --subject" test "$(merge_call)" = "pr merge 7 --squash --match-head-commit $sha"
  assert "A14: $how: the warning, printed" grep -qxF "$warning" <<<"$out"
  assert "A14: $how: the warning, logged" grep -qxF "$warning" "$RQ/logs/fix/431-$how.log"
done
assert_contains "A14: fails: gh's reason, logged" "$(cat "$RQ/logs/fix/431-fails.log")" "gh: title lookup failed"

echo "-- A15: the switch turns off the refusal and nothing else"
mkwt old-style
for v in "" 1 false; do PR_QUEUE_BRANCH_CHECK="$v" addq "$TMP/wt-old-style" fix x; refused "A15: set to '$v'" fix/old-style; done
PR_QUEUE_BRANCH_CHECK=0 addq "$TMP/wt-old-style" fix x; let_in "A15: set to 0" fix/old-style
reset_pr; mkwt switch switch.txt x fix/431-switch
export PR_QUEUE_BRANCH_CHECK=0; Q add "$TMP/wt-switch" fix "Keep it" >/dev/null; Q run >/dev/null; unset PR_QUEUE_BRANCH_CHECK
assert "A15: set to 0: the title still gets the id" test "$(cat "$TQ/pr_title")" = "fix: Keep it (task 431)"

echo "-- A16: the rule"
# Its bullet about the name, on one line.
rule="$(sed -n '/^- Name every branch/,/^- [^N]/p' "$ROOT/claude/rules/pr-queue.md" | sed '$d' | tr '\n' ' ' | tr -s ' ')"
while IFS='|' read -r name text; do assert_contains "A16: $name" "$rule" "$text"; done <<'EOF'
the form|Name every branch `<type>/<id>-<slug>`
the id|(the store's `@<id>` without the `@`; for a part of a request, the part's own id)
every branch has a task|Every branch has a task, a small fix and a docs-only change too: add the story before you make the branch.
right from the start|Name the branch right from the start: saved reviews are found by the branch's name, so a rename loses them.
the queue adds the id|The queue adds ` (task <id>)` to the PR's title
not in the description|Don't write it, or `(request <n>)`, in the description
a PR by hand|A PR you open by hand in a repo of the user's own: put ` (task <id>)` at the end of its title.
someone else's repo|In someone else's repo, neither the branch nor the title gets the id.
the switch|Never set `PR_QUEUE_BRANCH_CHECK` to get a branch through
EOF

echo "-- A18: the README and the header"
readme="$(grep '^- Parallel agents:' "$ROOT/README.md")"
assert_contains "A18: README: the form" "$readme" "\`add\` requires a branch named \`<type>/<id>-<slug>\`"
assert_contains "A18: README: the suffix and the subject" "$readme" "adds \` (task <id>)\` to the PR's title and uses that title as the squash commit's subject"
header="$(sed '/^set -uo pipefail/,$d; s/^# *//' "$ROOT/scripts/queue/pr-queue.sh" | tr '\n' ' ' | tr -s ' ')"
while IFS='|' read -r name text; do assert_contains "A18: header: $name" "$header" "$text"; done <<'EOF'
the form|refuses a branch whose name isn't <type>/<id>-<slug>
old names|An old name without the form is let through while the queue of the branch's repo knows it: its latest job there exists and didn't end in MERGED
the suffix|A new PR's description gets " (task <id>)" at its end
the subject|as the commit's subject, "<title> (#<n>)"
the fallback|When the title can't be read or is empty, the job says so and merges without a subject of its own: GitHub chooses it
the switch|PR_QUEUE_BRANCH_CHECK=0 turns off this refusal and nothing else. It is for the tests only.
EOF

finish
