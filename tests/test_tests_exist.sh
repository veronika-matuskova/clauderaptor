# shellcheck shell=bash
# Checks that every script of this repo has a test file (the rule in CLAUDE.md), and tests that check on made-up
# folders.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

# test_of <script>: its test file, e.g. scripts/setup/setup-docker.sh -> tests/test_setup_docker.sh
test_of() { local n="${1##*/}"; n="${n%.*}"; echo "tests/test_${n//-/_}.sh"; }

# missing_tests <root>: names each script with neither its exact test file nor a part file (test_<name>_<part>.sh),
# and fails if there is one, or if it finds no scripts. The exact test of another script is no part file. Links
# are left out. It uses find, not git: a test review runs the suite in a copy without .git.
missing_tests() {
  local root="$1" s t p found bad=0 scripts=()
  local -A exact=()
  while IFS= read -r -d '' s; do
    scripts+=("$s"); exact["$(test_of "$s")"]=1
  done < <(cd "$root" && find scripts claude/statusline.py -type f \( -name '*.sh' -o -name '*.py' \) -print0 2>/dev/null)
  if [ "${#scripts[@]}" -eq 0 ]; then echo "no scripts found in $root"; return 1; fi
  for s in "${scripts[@]}"; do
    t="$(test_of "$s")"; found=""
    [ ! -f "$root/$t" ] || found=1
    for p in "$root/${t%.sh}"_?*.sh; do
      if [ -f "$p" ] && [ -z "${exact["tests/${p##*/}"]:-}" ]; then found=1; fi
    done
    [ -n "$found" ] || { echo "$s has no tests: add $t"; bad=1; }
  done
  return "$bad"
}

# folder <file>...: a new made-up folder $F (not a git repo) with these empty files
folder() {
  local f
  F="$(mktemp -d "$TMP/f.XXXX")"
  for f in "$@"; do mkdir -p "$F/$(dirname "$f")"; : > "$F/$f"; done
}
# check: missing_tests on $F; its output in $out, its exit code in $rc
check() { out="$(missing_tests "$F" 2>&1)"; rc=$?; }
# passes <name>, fails <name> <whole output>
passes() { check; assert "$1: passes" test "$rc" -eq 0; assert "$1: prints nothing" test -z "$out"; }
fails() { check; assert "$1: fails" test "$rc" -ne 0; assert "$1: says so" test "$out" = "$2"; [ "$out" = "$2" ] || echo "       | $out"; }

folder scripts/a.sh tests/test_other.sh
fails "A5 no test file" "scripts/a.sh has no tests: add tests/test_a.sh"
: > "$F/tests/test_a.sh"
passes "A5 test file added"

folder scripts/a.sh scripts/b.sh scripts/c.sh tests/test_b.sh
check
assert "A6 two missing: fails" test "$rc" -ne 0
assert_contains "A6 two missing: names the first" "$out" "scripts/a.sh has no tests: add tests/test_a.sh"
assert_contains "A6 two missing: names the second" "$out" "scripts/c.sh has no tests: add tests/test_c.sh"
assert_not_contains "A6 two missing: not the tested one" "$out" "scripts/b.sh"

folder scripts/setup-docker.sh tests/test_setup_docker.sh
passes "A7 - in the name, _ in the test's"
folder scripts/setup-docker.sh tests/test_setup-docker.sh
fails "A7 - kept in the test's name" "scripts/setup-docker.sh has no tests: add tests/test_setup_docker.sh"

folder scripts/pr-queue.sh tests/test_pr_queue_add.sh
passes "A8 only a part file"
folder scripts/setup.sh scripts/setup-caps.sh tests/test_setup_caps.sh
fails "A8 another script's exact test is no part" "scripts/setup.sh has no tests: add tests/test_setup.sh"
folder scripts/setup.sh tests/test_setupcaps.sh
fails "A8 no _ after the name" "scripts/setup.sh has no tests: add tests/test_setup.sh"

folder scripts/a.py tests/test_other.sh
fails "A9 .py" "scripts/a.py has no tests: add tests/test_a.sh"
folder scripts/x/y/a.sh tests/test_other.sh
fails "A9 subfolder" "scripts/x/y/a.sh has no tests: add tests/test_a.sh"
folder claude/statusline.py scripts/a.sh tests/test_a.sh
fails "A9 statusline" "claude/statusline.py has no tests: add tests/test_statusline.sh"
folder scripts/x/a.sh tests/test_a.sh
ln -s x/a.sh "$F/scripts/link.sh"
passes "A9 a link is left out"

folder tests/test_a.sh; mkdir "$F/scripts"
fails "A10 empty scripts/" "no scripts found in $F"
folder tests/test_a.sh
fails "A10 no scripts/" "no scripts found in $F"

F="$ROOT"
passes "A11 this repo"
[ -z "$out" ] || echo "$out"

finish
