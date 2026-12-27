# shellcheck shell=bash
# Tests for tests/run.sh, on a copy with stand-in test files: a file passes only if it exits 0 and got to
# lib.sh's finish() with no failures.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

R="$TMP/r"; mkdir -p "$R/tests" "$TMP/bin"
cp "$ROOT/tests/run.sh" "$R/tests/"
printf '#!/usr/bin/env bash\n' > "$TMP/bin/shellcheck"; chmod +x "$TMP/bin/shellcheck"
# file <name> <body>: a stand-in test file; run: run.sh on the copy, then its exit code.
file() { printf '%s\n' "$2" > "$R/tests/test_$1.sh"; }
run() { (cd "$R" && PATH="$TMP/bin:$PATH" bash tests/run.sh 2>&1); echo "exit=$?"; }
unset TESTS_JOBS

file pass 'echo "  finished: 0 failed"'
out="$(run)"
assert_contains "finished: passes"          "$out" "ALL PASSED"
assert_contains "finished: exit 0"          "$out" "exit=0"
assert_contains "shows the file's output"   "$out" "  finished: 0 failed"

file early 'exit 0'
assert_contains "stopped before finish(): fails" "$(run)" "exit=1"
rm "$R/tests/test_early.sh"
file failed 'echo "  finished: 1 failed"; exit 0'
assert_contains "a failure, then exit 0: fails" "$(run)" "exit=1"
rm "$R/tests/test_failed.sh"
file exit1 'echo "  finished: 0 failed"; exit 1'
assert_contains "exit 1: fails"             "$(run)" "exit=1"

# --- parallel runs. Stand-in files report to $TMP/c: "conc" records how many run at once.
rm -f "$R"/tests/test_*.sh
# waitfor <file> <secs>: a snippet that waits until the file exists (0.05 s steps).
# shellcheck disable=SC2016  # the snippet is written into stand-in files as it is
W='waitfor() { local n=$(( $2 * 20 )); while [ ! -e "$1" ] && [ "$n" -gt 0 ]; do sleep 0.05; n=$((n - 1)); done; [ -e "$1" ]; }'
# a pair that must run at the same time: each touches its own marker and waits for the other's
pair() {
  file "$1" "$W
touch '$TMP/m_$1'
if waitfor '$TMP/m_$2' 3 && touch '$TMP/s_$1' && waitfor '$TMP/s_$2' 3; then echo '  ok   saw $2'; echo '  finished: 0 failed'; else echo '  finished: 1 failed'; fi"
}
rm -rf "$TMP"/m_* "$TMP"/s_*; pair a b; pair b a
export TESTS_JOBS=2
out="$(run)"
assert_contains "A1 parallel: two files at once pass" "$out" "ALL PASSED"
assert_contains "A1 parallel: exit 0"       "$out" "exit=0"
export TESTS_JOBS=1; rm -rf "$TMP"/m_* "$TMP"/s_*
out="$(run)"
assert_contains "A2 jobs=1: the pair can't meet, exit 2" "$out" "exit=2"
assert_contains "A2 jobs=1: reason shown"   "$out" "2 test file(s) failed"

# counters <n> <expect>: <n> files that each mark themselves alive and sample how many are alive, until <expect>
# are (at most 5 s), and for a little longer; maxrun is the most they saw alive at once
counters() {
  rm -rf "$TMP/c" "$R"/tests/test_*.sh; mkdir -p "$TMP/c"; : > "$TMP/c/samples"
  local i
  for i in $(seq "$1"); do
    file "c$i" "touch '$TMP/c/alive_$i'
sample() { ls '$TMP/c' | grep -c '^alive_' >> '$TMP/c/samples'; }
n=100; sample; while [ \$(ls '$TMP/c' | grep -c '^alive_') -lt $2 ] && [ \$n -gt 0 ]; do sleep 0.05; n=\$((n - 1)); done
sample; sleep 0.5; sample
rm -f '$TMP/c/alive_$i'
echo '  finished: 0 failed'"
  done
}
maxrun() { sort -n "$TMP/c/samples" | tail -1; }
counters 3 2; out="$(TESTS_JOBS=2 run)"
assert_contains "A2 jobs=2, 3 files: passes" "$out" "ALL PASSED"
assert "A2 jobs=2, 3 files: at most 2 at once, and 2 did" test "$(maxrun)" = 2

unset TESTS_JOBS
# the default: nproc, at most 8, 2 if nproc fails
printf '#!/usr/bin/env bash\necho 3\n' > "$TMP/bin/nproc"; chmod +x "$TMP/bin/nproc"
counters 4 3; out="$(run)"
assert_contains "A3 nproc 3: passes"        "$out" "ALL PASSED"
assert "A3 nproc 3, 4 files: 3 at once"     test "$(maxrun)" = 3
printf '#!/usr/bin/env bash\necho 9\n' > "$TMP/bin/nproc"
counters 9 8; out="$(run)"
assert "A3 nproc 9, 9 files: capped at 8"   test "$(maxrun)" = 8
printf '#!/usr/bin/env bash\necho 8\n' > "$TMP/bin/nproc"
counters 9 8; out="$(run)"
assert "A3 nproc 8, 9 files: 8 at once"     test "$(maxrun)" = 8
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/nproc"
counters 4 2; out="$(run)"
assert "A3 nproc fails, 4 files: 2 at once" test "$(maxrun)" = 2
assert_contains "A3 nproc fails: passes"    "$out" "ALL PASSED"

# a bad TESTS_JOBS: a warning that names it, and the default (nproc 3 here)
printf '#!/usr/bin/env bash\necho 3\n' > "$TMP/bin/nproc"
for bad in abc 0 -2 1.5; do
  counters 4 3; out="$(TESTS_JOBS=$bad run)"
  assert_contains "A4 TESTS_JOBS=$bad: warning names it" "$out" "TESTS_JOBS='$bad' is not a positive whole number"
  assert_contains "A4 TESTS_JOBS=$bad: still passes" "$out" "ALL PASSED"
  assert "A4 TESTS_JOBS=$bad: the default limit applies" test "$(maxrun)" = 3
done
rm -f "$TMP/bin/nproc"

# one block per file, never interleaved: the files print by turns (a handshake through markers)
rm -rf "$R"/tests/test_*.sh "$TMP"/t_*
file x "$W
echo '  x1'; touch '$TMP/t_1'; waitfor '$TMP/t_2' 5; echo '  x2'; touch '$TMP/t_3'; waitfor '$TMP/t_4' 5; echo '  x3'
echo '  finished: 0 failed'"
file y "$W
waitfor '$TMP/t_1' 5; echo '  y1'; touch '$TMP/t_2'; waitfor '$TMP/t_3' 5; echo '  y2'; touch '$TMP/t_4'
echo '  y3'; echo '  finished: 0 failed'"
out="$(TESTS_JOBS=2 run)"
assert_contains "A5 blocks: file x as one block" "$out" "== tests/test_x.sh
  x1
  x2
  x3
  finished: 0 failed"
assert_contains "A5 blocks: file y as one block" "$out" "== tests/test_y.sh
  y1
  y2
  y3
  finished: 0 failed"
# finish order: a slow file's block comes after a fast one's
rm -f "$R"/tests/test_*.sh
file aaslow 'sleep 1; echo "  finished: 0 failed"'
file zzfast 'echo "  finished: 0 failed"'
out="$(TESTS_JOBS=2 run)"
assert "A5 blocks: in the order the files finish" test "$(grep -n '^== tests/' <<<"$out" | head -2 | cut -d: -f2 | tr '\n' ' ')" = "== tests/test_zzfast.sh == tests/test_aaslow.sh "

# The shellcheck step runs alongside the files: its stub and a file wait for each other
rm -f "$R"/tests/test_*.sh "$TMP"/s_*
# shellcheck disable=SC2016  # the stub's text expands when it runs
printf '#!/usr/bin/env bash\ntouch "%s/s_sc"\nfor _ in $(seq 100); do [ -e "%s/s_file" ] && exit 0; sleep 0.05; done\nexit 1\n' "$TMP" "$TMP" > "$TMP/bin/shellcheck"
file f "$W
touch '$TMP/s_file'; if waitfor '$TMP/s_sc' 5; then echo '  finished: 0 failed'; else echo '  finished: 1 failed'; fi"
out="$(TESTS_JOBS=2 run)"
assert_contains "A6 shellcheck alongside the files" "$out" "ALL PASSED"
assert_contains "A6 shellcheck: ok line"    "$out" "  ok   no warnings"
# with one worker the same pair can't meet: the shellcheck stub gives up and fails
rm -f "$TMP"/s_*
out="$(TESTS_JOBS=1 run)"
assert_contains "A6 jobs=1: not alongside, only shellcheck fails, exit 1" "$out" "1 test file(s) failed: shellcheck
exit=1"
# a failing shellcheck counts as one failed file
printf '#!/usr/bin/env bash\necho "SC2086: bad thing"\nexit 1\n' > "$TMP/bin/shellcheck"
file p 'echo "  finished: 0 failed"'; rm -f "$R/tests/test_f.sh"
out="$(run)"
assert_contains "A7 shellcheck fails: exit 1" "$out" "exit=1"
assert_contains "A7 shellcheck fails: summary" "$out" "1 test file(s) failed"
assert_contains "A7 shellcheck fails: its line under its header" "$out" "== shellcheck
SC2086: bad thing"
printf '#!/usr/bin/env bash\n' > "$TMP/bin/shellcheck"
# no shellcheck on PATH: counts as one failed file, and the test files still run (PATH keeps only the tools run.sh needs)
mkdir -p "$TMP/nosc"
for c in bash env dirname mktemp cat tail rm mv mkdir sleep kill wait nproc grep awk wc; do p="$(command -v "$c" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$TMP/nosc/$c"; done
nosc() { (cd "$R" && PATH="$TMP/nosc" "$(command -v bash)" tests/run.sh 2>&1); echo "exit=$?"; }
out="$(nosc)"
assert_contains "A8 no shellcheck: exit 1"  "$out" "exit=1"
assert_contains "A8 no shellcheck: summary" "$out" "1 test file(s) failed"
assert_not_contains "A8 no shellcheck: not ALL PASSED" "$out" "ALL PASSED"
assert_contains "A8 no shellcheck: the test file still runs" "$out" "== tests/test_p.sh
  finished: 0 failed"
assert_contains "A8 no shellcheck: its block says why and how to fix it" "$out" "== shellcheck
  FAIL shellcheck is not installed: run scripts/setup/setup-tools.sh"
assert_not_contains "A8 no shellcheck: not called skipped" "$out" "skipped"
assert "r67 missing shellcheck: in the recap and the last line" test "$(sed -n '/^FAILED /,$p' <<<"$out")" = "FAILED shellcheck
  FAIL shellcheck is not installed: run scripts/setup/setup-tools.sh
1 test file(s) failed: shellcheck
exit=1"
# it adds to the other failures
file bad 'echo "  finished: 1 failed"; exit 1'
out="$(nosc)"
assert_contains "A8 no shellcheck and a failing file: exit 2" "$out" "exit=2"
assert_contains "A8 no shellcheck and a failing file: summary" "$out" "2 test file(s) failed"
rm "$R/tests/test_bad.sh"

# the exit code is the number of failed files
file bad1 'echo "  finished: 1 failed"; exit 1'
file bad2 'exit 0'
out="$(run)"
assert_contains "A9 two failing files: exit 2" "$out" "exit=2"
assert_contains "A9 two failing files: summary" "$out" "2 test file(s) failed"

# no temp files left
mkdir -p "$TMP/tmp"
TMPDIR="$TMP/tmp" run >/dev/null
assert "A10 failing run: no temp files left" test -z "$(ls -A "$TMP/tmp")"
rm -f "$R"/tests/test_bad*.sh
out="$(TMPDIR="$TMP/tmp" run)"
assert_contains "A10 passing run: passes"   "$out" "ALL PASSED"
assert "A10 passing run: no temp files left" test -z "$(ls -A "$TMP/tmp")"

# a Ctrl-C (INT to the process group) stops the running files and removes the temp files
rm -f "$R"/tests/test_*.sh "$TMP"/pid_*
for n in 1 2; do file "s$n" "echo \$\$ > '$TMP/pid_$n'; sleep 30; echo '  finished: 0 failed'"; done
# shellcheck disable=SC2016  # $$ and $1 expand in the inner shell
(cd "$R" && TMPDIR="$TMP/tmp" PATH="$TMP/bin:$PATH" setsid --wait bash -c 'echo $$ > "$1"; exec env --default-signal=INT bash tests/run.sh' _ "$TMP/run.pid" >"$TMP/int.out" 2>&1
 echo $? > "$TMP/int.rc") &
for _ in $(seq 100); do [ -s "$TMP/pid_1" ] && [ -s "$TMP/pid_2" ] && break; sleep 0.1; done
assert "A11 INT: both files started"       test -s "$TMP/pid_1" -a -s "$TMP/pid_2"
kill -INT -- "-$(cat "$TMP/run.pid")" 2>/dev/null
for _ in $(seq 100); do [ -s "$TMP/int.rc" ] && break; sleep 0.1; done
assert "A11 INT: run.sh ended within 10 s"  test -s "$TMP/int.rc"
assert "A11 INT: non-zero exit"             test "$(cat "$TMP/int.rc" 2>/dev/null || echo 0)" -ne 0
sleep 0.3
assert "A11 INT: the first file is gone"    bash -c "! kill -0 $(cat "$TMP/pid_1") 2>/dev/null"
assert "A11 INT: the second file is gone"   bash -c "! kill -0 $(cat "$TMP/pid_2") 2>/dev/null"
assert "A11 INT: no temp files left"        test -z "$(ls -A "$TMP/tmp")"
assert_not_contains "r67 A13 INT: no recap" "$(cat "$TMP/int.out")" "FAILED "
assert_not_contains "r67 A13 INT: no summary" "$(cat "$TMP/int.out")" "test file(s) failed"

# a file that kills its own process group (its job dies without a result) is counted as failed, not waited for
rm -f "$R"/tests/test_*.sh
file killer 'echo before-kill; kill -KILL 0'
file fine 'echo "  finished: 0 failed"'
out="$(cd "$R" && PATH="$TMP/bin:$PATH" timeout 20 bash tests/run.sh 2>&1; echo "exit=$?")"
assert "dead job: run.sh ends, exit 1 (not the timeout's 124)" test "${out##*exit=}" = 1
assert_contains "dead job: names the file"   "$out" "== tests/test_killer.sh"
assert_contains "dead job: shows its output" "$out" "before-kill"
assert_contains "dead job: gives the reason" "$out" "tests/test_killer.sh ended without a result (killed?): counted as failed"
assert_contains "dead job: summary"          "$out" "1 test file(s) failed"
assert_contains "dead job: the other file still runs" "$out" "== tests/test_fine.sh"

# --- the recap of a failed run (request 67)
# only <name> <body>: the stand-in file is the only one; recap: the output from the recap's first line to its end
only() { rm -f "$R"/tests/test_*.sh; file "$1" "$2"; }
recap() { sed -n '/^FAILED /,$p' <<<"$1"; }

file killer 'echo before-kill; kill -KILL 0'
out="$(run)"
assert "r67 A6 killed: its last lines and the reason" test "$(recap "$out")" = "FAILED tests/test_killer.sh
  before-kill
  run.sh: tests/test_killer.sh ended without a result (killed?): counted as failed
1 test file(s) failed: tests/test_killer.sh
exit=1"
only dying 'echo "  FAIL dying"; echo after-fail; kill -KILL 0'
out="$(run)"
assert "r67 A6 killed after a FAIL: only the FAIL line" test "$(recap "$out")" = "FAILED tests/test_dying.sh
  FAIL dying
1 test file(s) failed: tests/test_dying.sh
exit=1"

only one 'echo "  ok   fine"; echo "  FAIL broke"; echo "       expected to contain: x"; echo "  finished: 1 failed"; exit 1'
out="$(TESTS_JOBS=1 run)"
assert_contains "r67 A1 the recap comes right after the last block" "$out" "  finished: 1 failed
FAILED tests/test_one.sh"
assert "r67 A1 one failed file: its FAIL line and its name" test "$(recap "$out")" = "FAILED tests/test_one.sh
  FAIL broke
1 test file(s) failed: tests/test_one.sh
exit=1"

# the slow file sorts first and ends last
only aaslow "$W
waitfor '$TMP/r67_fast' 5; sleep 0.5; echo '  FAIL slow one'; exit 1"
file mmpass 'echo "  finished: 0 failed"'
file zzfast "touch '$TMP/r67_fast'; echo '  FAIL fast one'; echo '  FAIL fast two'; exit 1"
out="$(TESTS_JOBS=2 run)"
assert "r67 A2 two failed files: in the blocks' order, all named" test "$(recap "$out")" = "FAILED tests/test_zzfast.sh
  FAIL fast one
  FAIL fast two
FAILED tests/test_aaslow.sh
  FAIL slow one
2 test file(s) failed: tests/test_zzfast.sh, tests/test_aaslow.sh
exit=2"

# numbered <from> <to> <prefix>: the lines "<prefix><n>"
numbered() { local n; for n in $(seq "$1" "$2"); do printf '%s%s\n' "$3" "$n"; done; }
for count in 10 11; do
  only tail "for n in \$(seq $count); do echo \"line \$n\"; done; exit 1"
  out="$(run)"
  assert "r67 A3 $count lines, no FAIL: the last 10, indented" test "$(recap "$out")" = "FAILED tests/test_tail.sh
$(numbered $((count - 9)) "$count" "  line ")
1 test file(s) failed: tests/test_tail.sh
exit=1"
done

# shellcheck disable=SC2016  # the stand-in's text expands when it runs
only many 'for n in $(seq 10); do echo "  FAIL f$n"; done; exit 1'
out="$(run)"
assert "r67 A4 10 FAIL lines: all, no count" test "$(recap "$out")" = "FAILED tests/test_many.sh
$(numbered 1 10 "  FAIL f")
1 test file(s) failed: tests/test_many.sh
exit=1"
# shellcheck disable=SC2016
only many 'for n in $(seq 11); do echo "  FAIL f$n"; done; exit 1'
out="$(run)"
assert "r67 A4 11 FAIL lines: 10 and the count" test "$(recap "$out")" = "FAILED tests/test_many.sh
$(numbered 1 10 "  FAIL f")
  ... and 1 more FAIL line(s)
1 test file(s) failed: tests/test_many.sh
exit=1"

printf '#!/usr/bin/env bash\necho "SC2086: bad thing"\nexit 1\n' > "$TMP/bin/shellcheck"
only p 'echo "  finished: 0 failed"'
out="$(run)"
assert "r67 A5 shellcheck fails: in the recap and the last line" test "$(recap "$out")" = "FAILED shellcheck
  SC2086: bad thing
1 test file(s) failed: shellcheck
exit=1"
printf '#!/usr/bin/env bash\n' > "$TMP/bin/shellcheck"

only quiet 'exit 0'
out="$(TESTS_JOBS=1 run)"
assert_contains "r67 A7 no output: no empty line before the recap" "$out" "== tests/test_quiet.sh
FAILED tests/test_quiet.sh"
assert "r67 A7 no output: says so" test "$(recap "$out")" = "FAILED tests/test_quiet.sh
  (no output)
1 test file(s) failed: tests/test_quiet.sh
exit=1"

only ok 'echo "  finished: 0 failed"'
out="$(TESTS_JOBS=1 run)"
assert "r67 A8 passing run: the whole output, no recap" test "$out" = "== shellcheck
  ok   no warnings
== tests/test_ok.sh
  finished: 0 failed
ALL PASSED
exit=0"

only ok "printf '  finished: 0 failed'"
assert_contains "r67 A8 passing run, no final newline: as before" "$(TESTS_JOBS=1 run)" "  finished: 0 failedALL PASSED"

# one worker: the cut-off file's block is the last one before the recap
only cut "printf 'cut off'"
out="$(TESTS_JOBS=1 run)"
assert "r67 A9 no final newline: the recap starts its own line" grep -qxF "FAILED tests/test_cut.sh" <<<"$out"
assert "r67 A9 no final newline: the last lines end"  grep -qxF "  cut off" <<<"$out"
assert "r67 A9 no final newline: the summary is a line" grep -qxF "1 test file(s) failed: tests/test_cut.sh" <<<"$out"

# the cut-off file passes and its block is the last one, after the failed file's
only aacut 'echo "  FAIL broke"; exit 1'
file zzok "printf '  finished: 0 failed'"
out="$(TESTS_JOBS=1 run)"
assert "r67 A9 a passing last block with no final newline: the recap starts its own line" grep -qxF "FAILED tests/test_aacut.sh" <<<"$out"

only out 'echo "  FAIL broke"; exit 1'
out="$(cd "$R" && PATH="$TMP/bin:$PATH" bash tests/run.sh 2>/dev/null)"
assert "r67 stdout: the recap and the summary line" test "$(recap "$out")" = "FAILED tests/test_out.sh
  FAIL broke
1 test file(s) failed: tests/test_out.sh"

only nul "printf 'a\\0b\\n'; echo '  FAIL after a NUL'; exit 1"
out="$(run | tr -d '\0')"
assert_contains "r67 A10 NUL byte: the FAIL line is found" "$(recap "$out")" "FAILED tests/test_nul.sh
  FAIL after a NUL
1 test file(s) failed"
assert_not_contains "r67 A10 NUL byte: not taken as binary" "$out" "binary file matches"

only quoted 'echo "       |   FAIL quoted"; echo "  FAILURE is not one"; echo "  finished: 0 failed"; exit 1'
out="$(run)"
assert "r67 A11 FAIL further along a line: not a FAIL line" test "$(recap "$out")" = "FAILED tests/test_quoted.sh
         |   FAIL quoted
    FAILURE is not one
    finished: 0 failed
1 test file(s) failed: tests/test_quoted.sh
exit=1"

# TERM while the recap is printed (the awk stub sends it to run.sh): the temp files are still removed
only term 'echo "no FAIL line"; exit 1'
# shellcheck disable=SC2016  # $PPID and $@ expand when the stub runs
printf '#!/usr/bin/env bash\nkill -TERM "$PPID"\nexec "%s" "$@"\n' "$(command -v awk)" > "$TMP/bin/awk"; chmod +x "$TMP/bin/awk"
out="$(TMPDIR="$TMP/tmp" run)"
rm "$TMP/bin/awk"
assert_contains "r67 TERM in the recap: exit 143" "$out" "exit=143"
assert_not_contains "r67 TERM in the recap: no summary" "$out" "test file(s) failed"
assert "r67 TERM in the recap: no temp files left" test -z "$(ls -A "$TMP/tmp")"

finish
