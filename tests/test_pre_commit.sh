# shellcheck shell=bash
# Tests for .githooks/pre-commit: commit allowed when tests pass, blocked when they fail
# or when stats data is staged, or gitleaks finds a secret or is missing (gitleaks is a stub here).
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

R="$TMP/r"; mkdir -p "$R/.githooks" "$R/tests"
mkdir -p "$R/scripts"
cp "$ROOT/.githooks/pre-commit" "$R/.githooks/"; cp "$ROOT/scripts/secret-scan.sh" "$R/scripts/"
git init -q -b main "$R"; git -C "$R" config core.hooksPath .githooks
# gitleaks stub on PATH: logs its args and pwd, prints $GL_OUT (default when it fails: a leak) and exits $GL_RC
STUBS="$TMP/stubs"; mkdir -p "$STUBS" "$TMP/home"
cat > "$STUBS/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "args=$* pwd=$(pwd)" >> "$GL_LOG"
if [ -n "${GL_OUT:-}" ]; then echo "$GL_OUT"; elif [ "${GL_RC:-0}" -ne 0 ]; then printf 'leak REDACTED\nWRN leaks found: 1\n'; fi
exit "${GL_RC:-0}"
EOF
chmod +x "$STUBS/gitleaks"
export GL_LOG="$TMP/gl.log" HOME="$TMP/home"; : > "$GL_LOG"
PATH="$STUBS:$PATH"
printf '#!/usr/bin/env bash\necho "suite output"\nexit 0\n' > "$R/tests/run.sh"; chmod +x "$R/tests/run.sh"

out="$(git -C "$R" commit --allow-empty -m ok 2>&1)"; rc=$?
assert "passing tests: commit made" test "$rc" -eq 0
assert_contains "passing tests: message" "$out" "pre-commit: all tests passed"
assert "gitleaks: args and repo top" test "$(cat "$GL_LOG")" = "args=git --pre-commit --staged --redact pwd=$(cd "$R" && pwd -P)"

printf '#!/usr/bin/env bash\necho "  FAIL something"\nexit 1\n' > "$R/tests/run.sh"
out="$(git -C "$R" commit --allow-empty -m bad 2>&1)"; rc=$?
assert "failing tests: commit blocked" test "$rc" -ne 0
assert_contains "failing tests: shows output" "$out" "FAIL something"
assert_contains "failing tests: message" "$out" "commit aborted"
assert "failing tests: only 1 commit" test "$(git -C "$R" rev-list --count HEAD)" = 1

# Stats data is refused, even when force-added, before the suite runs (its stub leaves a marker when run).
cp "$ROOT/.gitignore" "$R/"
printf '#!/usr/bin/env bash\ntouch ran\nexit 0\n' > "$R/tests/run.sh"
for f in x.db x.db-journal x.db-wal x.db-shm x.sqlite x.sqlite-journal x.sqlite-wal x.sqlite-shm \
  x.sqlite3 x.sqlite3-journal x.sqlite3-wal x.sqlite3-shm events.jsonl events-old.jsonl sub/report.html sub/queue-stats.html sub/kb.html sub/tasks.html sub/done.html; do
  mkdir -p "$R/$(dirname "$f")"; echo data > "$R/$f"
  assert "$f: ignored by .gitignore" git -C "$R" check-ignore -q "$f"
  git -C "$R" add -f "$f"; : > "$GL_LOG"
  out="$(git -C "$R" commit -m "add $f" 2>&1)"; rc=$?
  assert "$f: commit blocked" test "$rc" -ne 0
  assert_contains "$f: names the file" "$out" "  $f"
  assert_contains "$f: says why" "$out" "refusing to commit stats data"
  assert_contains "$f: says how to unstage" "$out" "git rm --cached"
  assert_contains "$f: commit aborted" "$out" "commit aborted"
  assert "$f: suite not run" test ! -e "$R/ran"
  assert "$f: gitleaks not called" test ! -s "$GL_LOG"
  git -C "$R" rm -q --cached "$f"; rm -f "$R/$f"
done
assert "stats data: only 1 commit" test "$(git -C "$R" rev-list --count HEAD)" = 1

echo hi > "$R/notes.txt"; git -C "$R" add notes.txt
out="$(git -C "$R" commit -m notes 2>&1)"; rc=$?
assert "normal file: commit made" test "$rc" -eq 0
assert_contains "normal file: suite ran" "$out" "pre-commit: all tests passed"
assert "normal file: 2 commits" test "$(git -C "$R" rev-list --count HEAD)" = 2

# Every staged file is checked, not only the first; only the stats files are named.
echo a > "$R/a.txt"; echo d > "$R/y.db"; echo e > "$R/events.jsonl"
git -C "$R" add a.txt; git -C "$R" add -f y.db events.jsonl
out="$(git -C "$R" commit -m mixed 2>&1)"; rc=$?
assert "mixed: commit blocked" test "$rc" -ne 0
assert_contains "mixed: names y.db" "$out" "  y.db"
assert_contains "mixed: names events.jsonl" "$out" "  events.jsonl"
assert_not_contains "mixed: doesn't name a.txt" "$out" "  a.txt"
git -C "$R" rm -q --cached y.db events.jsonl; rm -f "$R/y.db" "$R/events.jsonl"
git -C "$R" commit -q -m a.txt >/dev/null 2>&1
assert "mixed: a.txt alone commits" test "$(git -C "$R" rev-list --count HEAD)" = 3

# A stats file tracked from before (committed with --no-verify): changing it is refused, removing it is allowed.
echo old > "$R/x.db"; git -C "$R" add -f x.db; git -C "$R" commit -q --no-verify -m "tracked x.db"
echo new > "$R/x.db"; git -C "$R" add x.db
out="$(git -C "$R" commit -m "change x.db" 2>&1)"; rc=$?
assert "tracked x.db: change blocked" test "$rc" -ne 0
assert_contains "tracked x.db: change names it" "$out" "  x.db"
git -C "$R" rm -q --cached x.db
out="$(git -C "$R" commit -m "untrack x.db" 2>&1)"; rc=$?
assert "tracked x.db: removal commits" test "$rc" -eq 0
assert_contains "tracked x.db: removal ran the suite" "$out" "pre-commit: all tests passed"
rm -f "$R/x.db"

# Renaming a file into a stats name is refused.
git -C "$R" mv notes.txt report.html
out="$(git -C "$R" commit -m rename 2>&1)"; rc=$?
assert "rename into report.html: blocked" test "$rc" -ne 0
assert_contains "rename into report.html: names it" "$out" "  report.html"
git -C "$R" reset -q --hard

# The hook's text points at the rules instead of a way around them.
hook="$(cat "$ROOT/.githooks/pre-commit")"
assert_not_contains "hook text: no --no-verify" "$hook" "--no-verify"
assert_contains "hook text: points at CLAUDE.md" "$hook" "see CLAUDE.md"

# A leak blocks the commit and the suite doesn't run (its stub leaves a marker).
printf '#!/usr/bin/env bash\ntouch ran\nexit 0\n' > "$R/tests/run.sh"
n="$(git -C "$R" rev-list --count HEAD)"; rm -f "$R/ran"
out="$(GL_RC=1 git -C "$R" commit --allow-empty -m leak 2>&1)"; rc=$?
assert "leak: commit blocked" test "$rc" -ne 0
assert "leak: commit count unchanged" test "$(git -C "$R" rev-list --count HEAD)" = "$n"
assert_contains "leak: shows gitleaks output" "$out" "leak REDACTED"
assert_contains "leak: message" "$out" "pre-commit: gitleaks found secrets in the staged changes (redacted above); remove them, or allow a false alarm in .gitleaks.toml (it must start with [extend] and useDefault = true, or every rule is off); commit aborted"
assert "leak: suite not run" test ! -e "$R/ran"

# A13: a scan that didn't run blocks the commit, isn't called a leak, and the suite doesn't run
NOTRUN="pre-commit: the secret scan didn't run: gitleaks, or git inside it, failed; commit aborted"
notrun() {
  assert "$1: commit blocked" test "$rc" -ne 0
  assert "$1: last line" test "$(printf '%s\n' "$out" | tail -1)" = "$NOTRUN"
  assert_not_contains "$1: no found-secrets text" "$out" "found secrets"
  assert "$1: suite not run" test ! -e "$R/ran"
  assert "$1: commit count unchanged" test "$(git -C "$R" rev-list --count HEAD)" = "$n"
}
out="$(GL_OUT="9:00AM ERR made-up git failure" git -C "$R" commit --allow-empty -m err 2>&1)"; rc=$?
notrun "ERR line, exit 0"
assert_contains "ERR line: shows gitleaks output" "$out" "made-up git failure"
out="$(GL_RC=1 GL_OUT="FTL unable to load gitleaks config" git -C "$R" commit --allow-empty -m config 2>&1)"; rc=$?
notrun "config error"
mv "$R/scripts/secret-scan.sh" "$TMP/scan.bak"
out="$(git -C "$R" commit --allow-empty -m noscript 2>&1)"; rc=$?
notrun "missing script"
mv "$TMP/scan.bak" "$R/scripts/secret-scan.sh"

# gitleaks missing from PATH and from HOME/.local/bin: blocked with the hint
NOGL="$TMP/nogl"; mkdir -p "$NOGL"
for c in git bash env mktemp rm cat dirname sed grep; do ln -sf "$(command -v $c)" "$NOGL/$c"; done
rm -f "$R/ran"
out="$(PATH="$NOGL" git -C "$R" commit --allow-empty -m nogl 2>&1)"; rc=$?
assert "missing: commit blocked" test "$rc" -ne 0
assert_contains "missing: hint" "$out" "pre-commit: gitleaks not found: run scripts/setup/install.sh (it installs the pinned version)"
assert_contains "missing: aborted" "$out" "commit aborted"
assert "missing: suite not run" test ! -e "$R/ran"
assert "missing: commit count unchanged" test "$(git -C "$R" rev-list --count HEAD)" = "$n"

# gitleaks only in $HOME/.local/bin is found; not executable there: the hint again
mkdir -p "$HOME/.local/bin"; : > "$GL_LOG"
# shellcheck disable=SC2016  # the stub's text must stay literal
printf '#!/bin/sh\necho "args=$*" >> "$GL_LOG"\n' > "$HOME/.local/bin/gitleaks"; chmod +x "$HOME/.local/bin/gitleaks"
out="$(PATH="$NOGL" git -C "$R" commit --allow-empty -m home 2>&1)"; rc=$?
assert "home bin: commit made" test "$rc" -eq 0
assert "home bin: ran with the scan args" test "$(cat "$GL_LOG")" = "args=git --pre-commit --staged --redact"
rm -f "$R/ran"; chmod -x "$HOME/.local/bin/gitleaks"
out="$(PATH="$NOGL" git -C "$R" commit --allow-empty -m home2 2>&1)"; rc=$?
assert "home bin not executable: blocked" test "$rc" -ne 0
assert_contains "home bin not executable: hint" "$out" "pre-commit: gitleaks not found: run scripts/setup/install.sh"
# both: the one on PATH wins
chmod +x "$HOME/.local/bin/gitleaks"; : > "$GL_LOG"
out="$(git -C "$R" commit --allow-empty -m both 2>&1)"; rc=$?
assert "both: commit made" test "$rc" -eq 0
assert "both: the PATH one ran, not the home one" grep -q 'pwd=' "$GL_LOG"
assert "both: home one did not run" test "$(wc -l < "$GL_LOG")" -eq 1
rm -rf "$HOME/.local"

# The hook exports GIT_INDEX_FILE; tests/lib.sh must drop it, or git in a test repo writes this repo's index.
# (lib.sh doesn't re-run here under capped.sh, which this copy lacks: TESTS_CAPPED, inherited from this test
# file, says it runs in a cap already.)
cp "$ROOT/tests/lib.sh" "$R/tests/"
cat > "$R/tests/run.sh" <<'EOF'
#!/usr/bin/env bash
echo "hook=${GIT_INDEX_FILE-unset}"
source tests/lib.sh
echo "lib=${GIT_INDEX_FILE-unset}"
exit 1
EOF
out="$(git -C "$R" commit --allow-empty -m env 2>&1)"
assert "hook: git sets GIT_INDEX_FILE" grep -qE '^hook=[./]' <<<"$out"
assert_contains "hook: lib.sh unsets GIT_INDEX_FILE" "$out" "lib=unset"

finish
