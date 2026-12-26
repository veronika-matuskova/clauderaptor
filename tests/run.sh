#!/usr/bin/env bash
# Runs every tests/test_*.sh, and shellcheck, at the same time: up to $TESTS_JOBS at once (default:
# nproc, at most 8; 2 if nproc fails; a value that isn't a positive whole number is warned about and the default
# used). Each file's output goes to a temp file and prints as one block after its "== <file>" header when the file
# ends, so blocks never interleave and come in the order the files finish. Exit code = number of failing files.
# A failing shellcheck counts as one, and so does a missing one (the test files still run).
# A file passes if it exits 0 and its last line is lib.sh's finish() line with no failures. When a file failed,
# a recap follows the last block: each failed file with its "  FAIL " lines (at most 10, the rest are counted),
# or its last 10 lines when it has none, and the last line names the failed files. INT or TERM stops the files
# still running; the temp files are always removed.
cd "$(dirname "$0")/.." || exit 1
default="$(nproc 2>/dev/null)" || default=2
[[ "$default" =~ ^[1-9][0-9]*$ ]] || default=2
[ "$default" -le 8 ] || default=8
jobs_max="$default"
if [ -n "${TESTS_JOBS:-}" ]; then
  if [[ "$TESTS_JOBS" =~ ^[1-9][0-9]*$ ]]; then jobs_max="$TESTS_JOBS"
  else echo "run.sh: TESTS_JOBS='$TESTS_JOBS' is not a positive whole number, using $default" >&2; fi
fi
d="$(mktemp -d)" || exit 1
pids=()
# shellcheck disable=SC2329  # runs from the EXIT trap
cleanup() {
  local p
  for p in "${pids[@]}"; do kill -TERM -- "-$p" 2>/dev/null; done
  wait 2>/dev/null
  rm -rf "$d"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
set -m  # each job gets a process group of its own: a Ctrl-C reaches only this script, which stops them all

names=(shellcheck)
for t in tests/test_*.sh; do names+=("$t"); done

# job <i> <name>: runs one file; its output is $d/<i>.out, and $d/<i>.res appears (ok or fail) when it ends.
job() {
  local i="$1" name="$2" rc
  if [ "$name" = shellcheck ] && ! command -v shellcheck >/dev/null 2>&1; then
    echo "  FAIL shellcheck is not installed: run scripts/setup/setup-tools.sh" >"$d/$i.out"; echo fail > "$d/$i.tmp"
  elif [ "$name" = shellcheck ]; then
    if shellcheck -x scripts/*.sh scripts/*/*.sh tests/*.sh .githooks/pre-commit .githooks/private/pre-commit >"$d/$i.out" 2>&1; then
      echo "  ok   no warnings" >> "$d/$i.out"; echo ok > "$d/$i.tmp"; else echo fail > "$d/$i.tmp"; fi
  else
    bash "$name" >"$d/$i.out" 2>&1; rc=$?
    # Passed only if it got to finish() with no failures: a file that stopped early, or that a broken capped.sh
    # never ran, fails even with exit 0.
    if [ "$rc" -eq 0 ] && [ "$(tail -1 "$d/$i.out")" = "  finished: 0 failed" ]; then echo ok > "$d/$i.tmp"; else echo fail > "$d/$i.tmp"; fi
  fi
  mv "$d/$i.tmp" "$d/$i.res"
}

# recap: each failed file with its FAIL lines, or its last lines when it has none; -a: a NUL byte in the output
# doesn't make grep treat it as binary.
recap() {
  local i out n
  # The last block may end in the middle of a line: end that line first.
  if [ -s "$d/$last.out" ] && [ "$(tail -c 1 "$d/$last.out" | wc -l)" -eq 0 ]; then echo; fi
  for i in "${bad[@]}"; do
    out="$d/$i.out"
    echo "FAILED ${names[$i]}"
    n="$(grep -ac '^  FAIL ' "$out")"
    if [ "$n" -gt 0 ]; then
      grep -a -m 10 '^  FAIL ' "$out"
      [ "$n" -le 10 ] || echo "  ... and $((n - 10)) more FAIL line(s)"
    elif [ -s "$out" ]; then
      tail -n 10 "$out" | awk '{ print "  " $0 }'
    else
      echo "  (no output)"
    fi
  done
}

failed=0; next=0; running=0; total=${#names[@]}
bad=(); failed_names=""; last=0
declare -A shown
while [ "${#shown[@]}" -lt "$total" ]; do
  while [ "$running" -lt "$jobs_max" ] && [ "$next" -lt "$total" ]; do
    job "$next" "${names[$next]}" &
    pids[next]=$!; next=$((next + 1)); running=$((running + 1))
  done
  wait -n 2>/dev/null
  for ((i = 0; i < next; i++)); do
    [ -z "${shown[$i]:-}" ] || continue
    if [ ! -f "$d/$i.res" ]; then
      # No result yet: still running, or its subshell died before writing one (e.g. a file that killed its
      # process group). Look again after the pid check, so a result written in between is not missed.
      kill -0 "${pids[$i]}" 2>/dev/null && continue
      [ -f "$d/$i.res" ] || echo "run.sh: ${names[$i]} ended without a result (killed?): counted as failed" >> "$d/$i.out"
      [ -f "$d/$i.res" ] || echo fail > "$d/$i.res"
    fi
    shown[$i]=1; running=$((running - 1))
    echo "== ${names[$i]}"; cat "$d/$i.out"; last=$i
    if [ "$(cat "$d/$i.res")" != ok ]; then
      failed=$((failed + 1)); bad+=("$i"); failed_names="${failed_names:+$failed_names, }${names[$i]}"
    fi
  done
done
[ "$failed" -eq 0 ] || recap
trap - EXIT; rm -rf "$d"
[ "$failed" -eq 0 ] && echo "ALL PASSED" || echo "$failed test file(s) failed: $failed_names"
exit "$failed"
