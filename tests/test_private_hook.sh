# shellcheck shell=bash
# Tests for .githooks/private/pre-commit, the private repo's secret scan (gitleaks is a stub here): a clean commit,
# a leak and the places it names, gitleaks missing or only in HOME, a failed scan, and that the hook is executable and linted.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

H="$ROOT/.githooks/private"
R="$TMP/r"; git init -q -b main "$R"; git -C "$R" config core.hooksPath "$H"; mkdir -p "$R/sub"
# The stub logs its arguments and folder, prints $GL_OUT and exits $GL_RC; asked for a report, it prints $GL_REC
STUBS="$TMP/stubs"; mkdir -p "$STUBS" "$TMP/home"
cat > "$STUBS/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "path args=$* pwd=$(pwd -P)" >> "$GL_LOG"
if [[ "$*" == *--report-path* ]]; then printf '%s\n' "${GL_REC:-}"; exit 1; fi
[ -z "${GL_OUT:-}" ] || printf '%s\n' "$GL_OUT" >&2   # like gitleaks, which reports on stderr
exit "${GL_RC:-0}"
EOF
chmod +x "$STUBS/gitleaks"
export GL_LOG="$TMP/gl.log" HOME="$TMP/home"; : > "$GL_LOG"
OLDPATH="$PATH"; PATH="$STUBS:$PATH"
TOP="$(cd "$R" && pwd -P)"
count() { git -C "$R" rev-list --count HEAD; }
last() { printf '%s\n' "$1" | tail -1; }
# commit: a commit from a subfolder of the repo; sets OUT, RC
commit() { OUT="$(cd "$R/sub" && git commit --allow-empty -m "$1" 2>&1)"; RC=$?; }

# --- A1: a clean commit is made; gitleaks gets the scan arguments at the repo's top; no tests/run.sh
commit clean
assert "A1 commit made" test "$RC" = 0
assert "A1 one commit" test "$(count)" = 1
assert "A1 args and repo top" test "$(cat "$GL_LOG")" = "path args=git --pre-commit --staged --redact pwd=$TOP"
: > "$GL_LOG"
( cd "$R/sub" && bash "$H/pre-commit" ); RC=$?
assert "A1 run directly in a subfolder: exit 0" test "$RC" = 0
assert "A1 run directly in a subfolder: scans at the top" test "$(cat "$GL_LOG")" = "path args=git --pre-commit --staged --redact pwd=$TOP"

# --- A2: a leak refuses the commit
LEAK="pre-commit: leaks found in the staged changes (redacted); remove them, or allow a false alarm in .gitleaks.toml at the top of this repo (it must start with [extend] and useDefault = true, or every rule is off); commit aborted"
GL_RC=1 GL_OUT="WRN leaks found: 1" commit leak
assert "A2 commit refused" test "$RC" != 0
assert "A2 count unchanged" test "$(count)" = 1
assert "A2 last line" test "$(last "$OUT")" = "$LEAK"
assert_contains "A2 shows gitleaks output" "$OUT" "WRN leaks found: 1"

# --- A13, A15 of request 64: the last line names the first place and counts the others
# rec <file> <line> <rule>: the record gitleaks makes of a leak for scripts/secret-scan.sh
rec() { printf 'secret-scan-leak:%s\t%s\t"%s"\t"%s"\t\n' "$(printf %s "$1" | od -An -v -tx1 | tr -d ' \n')" "$2" "$1" "$3"; }
# places <name> <records> <what the last line says after "changes: ">
places() {
  GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="$2" commit places
  assert "places $1: refused" test "$RC" != 0
  assert "places $1: last line" test "$(last "$OUT")" = "${LEAK/changes/changes: $3}"
  assert_contains "places $1: listed above" "$OUT" "secret scan: leak in ${3%% (and*} (r)"
}
places "one" "$(rec kb/example.md 12 r)" "kb/example.md:12"
places "two" "$(rec b.md 1 r; rec a.md 2 r)" "a.md:2 (and 1 more place)"
assert_contains "places two: the other is listed too" "$OUT" "secret scan: leak in b.md:1 (r)"
places "two rules on one line" "$(rec a.md 2 r; rec a.md 2 r2)" "a.md:2 (and 1 more place)"
places "three" "$(for i in 1 2 3; do rec a.md "$i" r; done)" "a.md:1 (and 2 more places)"
places "25" "$(for i in {1..25}; do rec a.md "$i" r; done)" "a.md:1 (and 24 more places)"
places "a name with ' ('" "$(rec 'a (1).md' 3 r)" "a (1).md:3"
assert "places: count unchanged" test "$(count)" = 1

# --- A4: a scan that failed is refused and not called a leak
GL_RC=1 GL_OUT="FTL unable to load gitleaks config" commit config
assert "A4 exit 1: refused" test "$RC" != 0
NOTRUN="pre-commit: the secret scan didn't run: gitleaks, or git inside it, failed; commit aborted"
assert "A4 exit 1: last line" test "$(last "$OUT")" = "$NOTRUN"
assert_not_contains "A4 exit 1: not a leak" "$OUT" "leaks found"
assert_contains "A4 exit 1: shows gitleaks output" "$OUT" "unable to load gitleaks config"
GL_RC=2 GL_OUT="FTL something else" commit two
assert "A4 exit 2: refused" test "$RC" != 0
assert "A4 exit 2: last line" test "$(last "$OUT")" = "$NOTRUN"
assert_not_contains "A4 exit 2: not a leak" "$OUT" "leaks found"
GL_OUT="9:00AM ERR made-up git failure" commit err
assert "ERR line, exit 0: refused" test "$RC" != 0
assert "ERR line, exit 0: last line" test "$(last "$OUT")" = "$NOTRUN"
assert_not_contains "ERR line, exit 0: not a leak" "$OUT" "leaks found"
assert_contains "ERR line, exit 0: shows gitleaks output" "$OUT" "made-up git failure"
# a copy of the hook in a checkout without scripts/secret-scan.sh
mkdir -p "$TMP/bare/.githooks/private"; cp "$H/pre-commit" "$TMP/bare/.githooks/private/"
git -C "$R" config core.hooksPath "$TMP/bare/.githooks/private"
commit noscript
assert "missing script: refused" test "$RC" != 0
assert "missing script: last line" test "$(last "$OUT")" = "$NOTRUN"
assert_not_contains "missing script: not a leak" "$OUT" "leaks found"
git -C "$R" config core.hooksPath "$H"
assert "A4 count unchanged" test "$(count)" = 1

# --- A3: gitleaks not on PATH: the copy in HOME/.local/bin, if it is executable
NOGL="$TMP/nogl"; mkdir -p "$NOGL"
for c in git bash env grep cat sed dirname; do ln -sf "$(PATH="$OLDPATH" command -v $c)" "$NOGL/$c"; done
NOTFOUND="pre-commit: gitleaks not found: run clauderaptor's scripts/setup/install.sh (it installs the pinned version); commit aborted"
PATH="$NOGL" commit nogl
assert "A3 none: refused" test "$RC" != 0
assert "A3 none: last line" test "$(last "$OUT")" = "$NOTFOUND"
mkdir -p "$HOME/.local/bin"
# shellcheck disable=SC2016  # the stub's text must stay literal
printf '#!/bin/sh\necho "home args=$* pwd=$(pwd -P)" >> "$GL_LOG"\n' > "$HOME/.local/bin/gitleaks"
PATH="$NOGL" commit noexec
assert "A3 home not executable: refused" test "$RC" != 0
assert "A3 home not executable: last line" test "$(last "$OUT")" = "$NOTFOUND"
assert "A3 refused: count unchanged" test "$(count)" = 1
chmod +x "$HOME/.local/bin/gitleaks"; : > "$GL_LOG"
PATH="$NOGL" commit home
assert "A3 home copy: commit made" test "$RC" = 0
assert "A3 home copy: two commits" test "$(count)" = 2
assert "A3 home copy: same args" test "$(cat "$GL_LOG")" = "home args=git --pre-commit --staged --redact pwd=$TOP"
: > "$GL_LOG"
commit both
assert "A3 both: commit made" test "$RC" = 0
assert "A3 both: only the PATH one ran" test "$(cat "$GL_LOG")" = "path args=git --pre-commit --staged --redact pwd=$TOP"

# --- A5: git skips a hook that isn't executable; shellcheck lints it
assert "A5 executable" test -x "$H/pre-commit"
assert "A5 in the shellcheck line" grep -qE '^ *if shellcheck .* \.githooks/private/pre-commit( |$)' "$ROOT/tests/run.sh"

finish
