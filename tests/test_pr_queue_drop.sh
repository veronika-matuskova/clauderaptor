#!/usr/bin/env bash
# shellcheck shell=bash
# Tests for pr-queue.sh drop: the DROPPED line it writes, what it refuses (and in which order), which repo's log it
# writes to, and the docs that name it. The shared setup is in tests/pr_queue_lib.sh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"
export PR_QUEUE_REVIEW=0 PR_QUEUE_TEST_REVIEW=0

LOG="$RQ/results.log"
# seed <log> <line without its time>...: the log holds exactly these lines.
seed() { local f="$1"; shift; printf '2026-01-01 00:00:00 %s\n' "$@" > "$f"; }
lines() { wc -l < "$1"; }
# shellcheck disable=SC2329  # called through assert
unchanged() { cmp -s "$TQ/before" "${1:-$LOG}"; }
# dropq <args...>: runs drop, sets out and rc, and keeps the log of before in $TQ/before.
dropq() { cp "$LOG" "$TQ/before"; out="$(Q drop "$@")"; rc=$?; }
# refused <name> <message> <args...>: exit 1, the message, and the log as it was.
refused() {
  local name="$1" msg="$2"; shift 2
  dropq "$@"
  assert_contains "$name: says why" "$out" "pr-queue: $msg"
  assert "$name: exit 1" test "$rc" = 1
  assert "$name: log unchanged" unchanged
}
# accepted <name> <branch> <args...>: exit 0, and the log's new last line drops the branch.
accepted() {
  local name="$1" branch="$2"; shift 2
  dropq "$@"
  assert "$name: exit 0" test "$rc" = 0
  assert_contains "$name: dropped" "$(tail -1 "$LOG")" " DROPPED $branch: "
}
last_of() { awk -v b="$1:" '$4 == b { w = $3 } END { print w }' "$LOG"; }

reset_pr; mkwt x; touch "$TQ/e2e_fail"
Q add "$TMP/wt-x" fix "X" >/dev/null; Q run >/dev/null
assert "setup: fix/x failed" test "$(last_of fix/x)" = FAILED
cp "$LOG" "$TQ/failed.log"

# --- A1, A3: one line, printed; nothing else changes ---
cp "$EVENTS" "$TQ/events.before"; n="$(lines "$LOG")"
dropq "$R" fix/x "task dropped"
assert "A1: exit 0" test "$rc" = 0
assert "A1: one more line" test "$(lines "$LOG")" = $((n + 1))
assert "A1: the earlier lines kept" cmp -s "$TQ/before" <(head -n "$n" "$LOG")
assert "A1: the line" grep -qxE '[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2} DROPPED fix/x: task dropped' <(tail -1 "$LOG")
assert "A1: prints it" test "$out" = "$(tail -1 "$LOG")"
assert "A3: the branch kept" git -C "$R" rev-parse --verify -q refs/heads/fix/x
assert "A3: the worktree kept" test -d "$TMP/wt-x"
assert "A3: the failed job kept" in_failed x
assert "A3: no stats event" cmp -s "$TQ/events.before" "$EVENTS"
refused "A8: a second drop" "the last result of fix/x is DROPPED, not FAILED; nothing to drop" "$R" fix/x again

# --- A19: status ---
assert_contains "A19: status shows it" "$(Q status)" "DROPPED fix/x: task dropped"

# --- the time is local, as in the other lines ---
cp "$TQ/failed.log" "$LOG"
t0="$(TZ=XXX-13 date '+%F %T')"; TZ=XXX-13 Q drop "$R" fix/x later >/dev/null; t1="$(TZ=XXX-13 date '+%F %T')"
at="$(tail -1 "$LOG" | cut -d' ' -f1,2)"
assert "local time" test ! "$at" \< "$t0" -a ! "$at" \> "$t1"

# --- A4, A5: the reason ---
cp "$TQ/failed.log" "$LOG"
refused "A4: empty reason" "the reason must not be empty" "$R" fix/x ""
refused "A4: spaces only" "the reason must not be empty" "$R" fix/x "   "
refused "A4: line breaks only" "the reason must not be empty" "$R" fix/x $'\n\r\n'
n="$(lines "$LOG")"
dropq "$R" fix/x $'one\ntwo\n'
assert "A5: one more line" test "$(lines "$LOG")" = $((n + 1))
assert "A5: line breaks are spaces" grep -q 'DROPPED fix/x: one two$' <(tail -1 "$LOG")
cp "$TQ/failed.log" "$LOG"
dropq "$R" fix/x $'  one\rtwo  '
assert "A5: CR too, and the ends trimmed" grep -q 'DROPPED fix/x: one two$' <(tail -1 "$LOG")

# --- A6: a queued job ---
cp "$TQ/failed.log" "$LOG"
Q add "$TMP/wt-x" fix "X again" >/dev/null
refused "A6: queued job" "fix/x has a queued job; it can't be dropped" "$R" fix/x "task dropped"
assert "A6: still queued" test -n "$(find "$RQ/queue" -name '*fix-x.job')"
# The queued job is looked at before the running one and before the last result.
job="$(find "$RQ/queue" -name '*fix-x.job')"; mkdir -p "$RQ/running"; cp "$job" "$RQ/running/"
refused "order: queued before running" "fix/x has a queued job" "$R" fix/x r
seed "$LOG" "MERGED fix/x: #7"
refused "order: queued before the result" "fix/x has a queued job" "$R" fix/x r
mv "$job" "$TQ/kept.job"
refused "order: running before the result" "fix/x has a running job" "$R" fix/x r
rm "$RQ"/running/*.job

# --- another branch's job doesn't block ---
sed 's/^branch=.*/branch=fix\/x-y/' "$TQ/kept.job" > "$RQ/queue/1-fix-x-y.job"
cp "$RQ/queue/1-fix-x-y.job" "$RQ/running/"
cp "$TQ/failed.log" "$LOG"
accepted "another branch's jobs" fix/x "$R" fix/x r
rm "$RQ"/queue/*.job "$RQ"/running/*.job

# --- A7: a running job, whose branch's last result is still FAILED ---
cp "$TQ/failed.log" "$LOG"
mv "$TQ/kept.job" "$job"
cat > "$TQ/on_e2e" <<EOF
bash "$ROOT/scripts/queue/pr-queue.sh" drop "$R" fix/x "task dropped" > "$TQ/drop.out" 2>&1
echo \$? > "$TQ/drop.rc"
EOF
Q run >/dev/null
assert_contains "A7: running job refused" "$(cat "$TQ/drop.out")" "pr-queue: fix/x has a running job; it can't be dropped"
assert "A7: exit 1" test "$(cat "$TQ/drop.rc")" = 1
assert_not_contains "A7: no DROPPED line" "$(cat "$LOG")" DROPPED

# --- a job that moves while drop looks: back to queue/ (a Claude limit) after the first look there, or on to running/ ---
# moving/sed: moves fix/x's job from $FROM/ to $TO/ when drop reads another branch's job in $FROM/. The names in that
# folder are listed by then, and the other job comes first, so drop doesn't see fix/x's job there.
mkdir -p "$TQ/moving"
cat > "$TQ/moving/sed" <<EOF
#!/usr/bin/env bash
if [ "\${!#}" = "$RQ/\$FROM/0-fix-other.job" ] && [ -e "$RQ/\$FROM/1-fix-x.job" ]; then
  mv "$RQ/\$FROM/1-fix-x.job" "$RQ/\$TO/"; echo moved >> "$TQ/moves"
fi
exec "$(command -v sed)" "\$@"
EOF
chmod +x "$TQ/moving/sed"
while read -r FROM TO word; do
  export FROM TO
  cp "$TQ/failed.log" "$LOG"; rm -f "$TQ/moves"
  printf 'branch=fix/other\n' > "$RQ/$FROM/0-fix-other.job"; printf 'branch=fix/x\n' > "$RQ/$FROM/1-fix-x.job"
  PATH="$TQ/moving:$PATH" refused "moves from $FROM/ to $TO/" "fix/x has a $word job; it can't be dropped" "$R" fix/x r
  assert "moves from $FROM/ to $TO/: setup: it moved, once" test "$(cat "$TQ/moves" 2>&1)" = moved
  rm -f "$RQ"/{queue,running}/{0-fix-other,1-fix-x}.job
done <<'EOF'
running queue queued
queue running running
EOF

# --- A8: only FAILED ---
for word in MERGED READY DROPPED; do
  seed "$LOG" "FAILED fix/x: broken" "$word fix/x: later"
  refused "A8: FAILED then $word" "the last result of fix/x is $word, not FAILED; nothing to drop" "$R" fix/x r
done
seed "$LOG" "MERGED fix/x: #7" "FAILED fix/x: broken"
accepted "A8: MERGED then FAILED" fix/x "$R" fix/x r

# --- A9: no result ---
seed "$LOG" "FAILED fix/other: broken"
refused "A9: not in the log" "fix/x has no result in the queue of repo; nothing to drop" "$R" fix/x r
rm "$LOG"
out="$(Q drop "$R" fix/x r)"; rc=$?
assert_contains "A9: no results.log" "$out" "pr-queue: fix/x has no result in the queue of repo; nothing to drop"
assert "A9: no results.log: exit 1" test "$rc" = 1
assert "A9: no line written" test ! -e "$LOG"

# --- A10, A11: the branch name as a whole, literal string ---
seed "$LOG" "FAILED feat/a-b: broken"
refused "A10: a prefix of a branch" "feat/a has no result" "$R" feat/a r
seed "$LOG" "FAILED fix/v1X2: broken"
refused "A10: a dot is a dot" "fix/v1.2 has no result" "$R" fix/v1.2 r
seed "$LOG" "FAILED feat/a: broken" "MERGED feat/a-b: #7"
accepted "A10: a longer branch merged later" feat/a "$R" feat/a r
seed "$LOG" "FAILED fix/other: see fix/x: broken"
refused "A11: named in another's failure" "fix/x has no result" "$R" fix/x r

# --- A12, A13: not a checkout, or a repo with no queue ---
cp "$TQ/failed.log" "$LOG"
mkdir "$TMP/plain"
before="$(ls "$PR_QUEUE_DIR/repos")"
refused "A12: not a git checkout" "$TMP/plain is not a git checkout" "$TMP/plain" fix/x r
refused "A12: no such folder" "$TMP/nope is not a git checkout" "$TMP/nope" fix/x r
# An empty path is not the current folder's repo.
cd "$R" || exit 1
refused "A12: an empty path" " is not a git checkout" "" fix/x r
cd "$ROOT" || exit 1
git init -q -b main "$TMP/fresh"
refused "A13: no queue yet" "the repo of $TMP/fresh has no queue yet; nothing to drop" "$TMP/fresh" fix/x r
git init -q -b main "$TMP/third/repo"
refused "A13: no queue yet, a name another repo has" "the repo of $TMP/third/repo has no queue yet" "$TMP/third/repo" fix/x r
assert "A12, A13: no new state folder" test "$(ls "$PR_QUEUE_DIR/repos")" = "$before"

# --- A14: a worktree writes to its repo's log only ---
git clone -q "$TMP/origin.git" "$TMP/second" 2>/dev/null; Q run "$TMP/second" >/dev/null
LOG2="$PR_QUEUE_DIR/repos/second/results.log"
seed "$LOG2" "FAILED fix/x: broken"; cp "$LOG2" "$TQ/before2"
cp "$TQ/failed.log" "$LOG"
accepted "A14: through a worktree" fix/x "$TMP/wt-x" fix/x r
assert "A14: the other repo's log unchanged" cmp -s "$TQ/before2" "$LOG2"

# --- A15: two repos whose folders have the same name ---
git clone -q "$TMP/origin.git" "$TMP/elsewhere/repo" 2>/dev/null; Q run "$TMP/elsewhere/repo" >/dev/null
same="$(find "$PR_QUEUE_DIR/repos" -maxdepth 1 -name 'repo-*')"
assert "A15: a queue of its own" test -d "$same"
seed "$same/results.log" "FAILED fix/x: broken"
cp "$TQ/failed.log" "$LOG"; cp "$LOG" "$TQ/before"
out="$(Q drop "$TMP/elsewhere/repo" fix/x r)"; rc=$?
assert "A15: exit 0" test "$rc" = 0
assert_contains "A15: in its own log" "$(tail -1 "$same/results.log")" "DROPPED fix/x: r"
assert "A15: the first repo's log unchanged" unchanged

# --- A16: the number of arguments ---
refused_usage() {
  local name="$1"; shift
  dropq "$@"
  assert_contains "$name: usage" "$out" 'pr-queue.sh drop <checkout> <branch>'
  assert "$name: exit 1" test "$rc" = 1
  assert "$name: log unchanged" unchanged
}
refused_usage "A16: two arguments" "$R" fix/x
refused_usage "A16: an unquoted reason" "$R" fix/x task dropped

# --- A17: a line that can't be written ---
chmod a-w "$LOG"
refused "A17: read-only log" "can't write $LOG" "$R" fix/x r
assert_not_contains "A17: not printed as done" "$out" DROPPED
chmod u+w "$LOG"

# --- A18: a dropped branch can be queued again ---
accepted "A18: dropped" fix/x "$R" fix/x "task dropped"
rm -f "$TQ/e2e_fail"
Q add "$TMP/wt-x" fix "X once more" >/dev/null; Q run >/dev/null
assert "A18: merged" test "$(last_of fix/x)" = MERGED

# --- A2: the branch and its worktree are gone ---
reset_pr; mkwt y; touch "$TQ/e2e_fail"
Q add "$TMP/wt-y" fix "Y" >/dev/null; Q run >/dev/null
git -C "$R" worktree remove --force "$TMP/wt-y" && git -C "$R" branch -q -D fix/y
assert "A2: the branch and worktree are gone" test ! -e "$TMP/wt-y" -a -z "$(git -C "$R" branch --list fix/y)"
accepted "A2: dropped" fix/y "$R" fix/y "task dropped"

# --- A20-A22: the docs ---
contract="$(awk '/^## / { on = ($0 == "## `results.log`") } on' "$ROOT/scripts/queue/stats-contract.md")"
assert_contains "A20: the line's format" "$contract" 'DROPPED <branch>: <reason>'
assert_contains "A20: who writes it" "$contract" 'pr-queue.sh drop'
rule="$(awk '/^- / { on = /^- \*\*You drop the request/ } /^$/ { on = 0 } on' "$ROOT/claude/rules/tasks.md")"
# shellcheck disable=SC2088  # the rule's text, with its ~
assert_contains "A21: the command" "$rule" '~/code/clauderaptor/scripts/queue/pr-queue.sh drop <checkout> <branch> "<reason>"'
assert_contains "A21: when" "$rule" 'FAILED'
assert_contains "A22: README" "$(grep '^- Parallel agents:' "$ROOT/README.md")" 'drop <checkout> <branch>'

finish
