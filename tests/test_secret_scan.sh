# shellcheck shell=bash
# Tests for scripts/secret-scan.sh, the gitleaks scan of the hooks and CI. gitleaks is a stub: either one that
# prints $GL_OUT and exits $GL_RC, or one that runs the git command gitleaks runs and looks for an added line with
# a made-up marker.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

S="$ROOT/scripts/secret-scan.sh"
M=MADE-UP-MARKER
STUBS="$TMP/stubs"; GITSTUB="$TMP/gitstub"; mkdir -p "$STUBS" "$GITSTUB" "$TMP/home"
cat > "$STUBS/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "path args=$* pwd=$(pwd -P)" >> "$GL_LOG"
[ -z "${GL_OUT:-}" ] || printf '%s\n' "$GL_OUT" >&2
exit "${GL_RC:-0}"
EOF
# like gitleaks, it splits --log-opts at spaces; GL_FAIL_ON=<text> fails the run whose arguments have it
cat > "$GITSTUB/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "args=$*" >> "$GL_LOG"
[ -z "${GL_CFG:-}" ] || git config --get made.up > "$GL_CFG"
if [ -n "${GL_FAIL_ON:-}" ] && [[ "$*" == *"$GL_FAIL_ON"* ]]; then echo "FTL made-up failure"; exit 2; fi
cmd=()
for a in "$@"; do
  case "$a" in
    --staged) cmd=(diff -U0 --no-ext-diff --staged .) ;;
    --log-opts=*) read -ra o <<< "${a#--log-opts=}"; cmd=(log -p -U0 "${o[@]}") ;;
  esac
done
out="$(git -C . "${cmd[@]}")" || { echo "ERR stub: git failed"; exit 0; }
if grep -q '^+.*MADE-UP-MARKER' <<< "$out"; then echo "WRN leaks found: 1"; exit 1; fi
echo "INF no leaks found"
EOF
chmod +x "$STUBS/gitleaks" "$GITSTUB/gitleaks"
export GL_LOG="$TMP/gl.log" HOME="$TMP/home"; : > "$GL_LOG"
OLDPATH="$PATH"; PATH="$STUBS:$PATH"
R="$TMP/r"; git init -q -b main "$R"; git -C "$R" commit -q --allow-empty -m init
TOP="$(cd "$R" && pwd -P)"
# scan [args...]: runs the script in $R; sets OUT, RC
scan() { : > "$GL_LOG"; OUT="$(cd "$R" && "$S" "$@" 2>&1)"; RC=$?; }
last() { printf '%s\n' "$OUT" | tail -1; }
runs() { wc -l < "$GL_LOG"; }
NOTRUN="secret scan: the scan didn't run:"

# --- A1: a clean staged scan
scan staged
assert "A1 exit 0" test "$RC" = 0
assert "A1 no output" test -z "$OUT"
assert "A1 args and folder" test "$(cat "$GL_LOG")" = "path args=git --pre-commit --staged --redact pwd=$TOP"

# --- A2: a leak, also with an ERR line
LEAKS="secret scan: leaks found (redacted above)"
ERRLINE=$'\033[90m9:00AM\033[0m \033[31mERR\033[0m\033[0m [git] fatal: made-up git failure'
GL_RC=1 GL_OUT=$'\033[33mWRN\033[0m leaks found: 1' scan staged
assert "A2 exit 1" test "$RC" = 1
assert_contains "A2 gitleaks output" "$OUT" "leaks found: 1"
assert "A2 last line" test "$(last)" = "$LEAKS"
GL_RC=1 GL_OUT="$ERRLINE"$'\nWRN leaks found: 2' scan staged
assert "A2 with ERR: exit 1" test "$RC" = 1
assert "A2 with ERR: last line" test "$(last)" = "$LEAKS"

# --- A3: git failed inside gitleaks, which then exits 0
for mode in staged "commits HEAD HEAD"; do
  # shellcheck disable=SC2086  # the mode's words are separate arguments
  GL_OUT="$ERRLINE"$'\n9:00AM INF no leaks found' scan $mode
  assert "A3 $mode: exit 2" test "$RC" = 2
  assert_contains "A3 $mode: gitleaks output" "$OUT" "made-up git failure"
  assert "A3 $mode: last line" test "$(last)" = "$NOTRUN git failed inside gitleaks"
done
GL_OUT="9:00AM INF no ERR here" scan staged
assert "A3 ERR in a message, not the level: clean" test "$RC" = 0

# --- A4: any other failure is not a leak
for n in 1 2; do
  GL_RC=$n GL_OUT="FTL unable to load gitleaks config" scan staged
  assert "A4 exit $n: exit 2" test "$RC" = 2
  assert_contains "A4 exit $n: output" "$OUT" "unable to load gitleaks config"
  assert "A4 exit $n: last line" test "$(last)" = "$NOTRUN gitleaks failed (exit $n)"
  assert_not_contains "A4 exit $n: not a leak" "$OUT" "leaks found"
done
GL_RC=2 GL_OUT="WRN leaks found: 1" scan staged
assert "A4 exit 2 with a leak count: not a leak" test "$(last)" = "$NOTRUN gitleaks failed (exit 2)"
GL_RC=1 GL_OUT="WRN no leaks found in partial scan" scan staged
assert "A4 exit 1 without a leak count: exit 2" test "$RC" = 2
assert "A4 exit 1 without a leak count: not a leak" test "$(last)" = "$NOTRUN gitleaks failed (exit 1)"

# --- A5: the lookup: PATH, then an executable copy in HOME/.local/bin
NOGL="$TMP/nogl"; mkdir -p "$NOGL"
for c in git bash env sed grep; do ln -sf "$(PATH="$OLDPATH" command -v $c)" "$NOGL/$c"; done
PATH="$NOGL" scan staged
assert "A5 none: exit 3" test "$RC" = 3
assert "A5 none: line" test "$OUT" = "$NOTRUN gitleaks not found"
mkdir -p "$HOME/.local/bin"
# shellcheck disable=SC2016  # the stub's text must stay literal
printf '#!/bin/sh\necho "home args=$*" >> "$GL_LOG"\n' > "$HOME/.local/bin/gitleaks"
PATH="$NOGL" scan staged
assert "A5 home not executable: exit 3" test "$RC" = 3
assert "A5 home not executable: line" test "$OUT" = "$NOTRUN gitleaks not found"
chmod +x "$HOME/.local/bin/gitleaks"
PATH="$NOGL" scan staged
assert "A5 home copy: exit 0" test "$RC" = 0
assert "A5 home copy: it ran" test "$(cat "$GL_LOG")" = "home args=git --pre-commit --staged --redact"
scan staged
assert "A5 both: only the PATH one ran" test "$(cat "$GL_LOG")" = "path args=git --pre-commit --staged --redact pwd=$TOP"
rm -r "$HOME/.local"

# --- A12: wrong arguments
USAGE="secret scan: usage: secret-scan.sh staged | secret-scan.sh commits <base> <head>"
for args in "" "other" "commits HEAD" "commits" "staged HEAD" "commits HEAD HEAD HEAD"; do
  # shellcheck disable=SC2086
  scan $args
  assert "A12 '$args': exit 2" test "$RC" = 2
  assert "A12 '$args': usage" test "$OUT" = "$USAGE"
  assert "A12 '$args': gitleaks not called" test ! -s "$GL_LOG"
done

# --- A11: a bad range is never a pass
UNKNOWN=1111111111111111111111111111111111111111
head="$(git -C "$R" rev-parse HEAD)"
bad() {
  scan commits "$2" "$3"
  assert "A11 $1: exit 2" test "$RC" = 2
  assert "A11 $1: line" test "$OUT" = "$NOTRUN commit $4 is not in this checkout"
  assert "A11 $1: gitleaks not called" test ! -s "$GL_LOG"
}
bad "unknown base" "$UNKNOWN" "$head" "$UNKNOWN"
bad "unknown head" "$head" "$UNKNOWN" "$UNKNOWN"
bad "empty base" "" "$head" ""
bad "empty head" "$head" "" ""

# --- from here on: the stub that runs git
PATH="$GITSTUB:$OLDPATH"
# new <name>: a fresh repo in $R with a file f on main
new() {
  R="$TMP/$1"; git init -q -b main "$R"; echo base > "$R/f"; git -C "$R" add f; git -C "$R" commit -q -m base
  BASE="$(git -C "$R" rev-parse HEAD)"
}
# commit_file <file> <content> <message>
commit_file() { echo "$2" > "$R/$1"; git -C "$R" add "$1"; git -C "$R" commit -q -m "$3"; }
range() { scan commits "$BASE" "$(git -C "$R" rev-parse HEAD)"; }

# --- A6: colour settings don't hide a staged secret
new colour
printf '#!/usr/bin/env bash\n%q staged >"%s" 2>&1; echo $? >"%s"\nexit 1\n' "$S" "$TMP/hook.out" "$TMP/hook.rc" > "$R/.git/hooks/pre-commit"
chmod +x "$R/.git/hooks/pre-commit"
echo "$M" >> "$R/f"; git -C "$R" add f
for key in color.ui color.diff; do
  git -C "$R" config "$key" always; cp "$R/.git/config" "$TMP/config.before"
  assert "A6 $key: git does colour the diff" grep -q $'\033' <(git -C "$R" diff --staged)
  scan staged
  assert "A6 $key in config: exit 1" test "$RC" = 1
  assert "A6 $key in config: config unchanged" cmp -s "$R/.git/config" "$TMP/config.before"
  git -C "$R" config --unset "$key"; cp "$R/.git/config" "$TMP/config.before"
  rm -f "$TMP/hook.rc"
  git -C "$R" -c "$key=always" commit -q -m x >/dev/null 2>&1
  assert "A6 git -c $key: exit 1" test "$(cat "$TMP/hook.rc")" = 1
  assert "A6 git -c $key: config unchanged" cmp -s "$R/.git/config" "$TMP/config.before"
done

# the caller's own `git -c` settings still reach the git that gitleaks starts
GL_CFG="$TMP/cfg.seen" git -C "$R" -c made.up=kept commit -q -m x >/dev/null 2>&1
assert "A6 git -c: other settings survive" test "$(cat "$TMP/cfg.seen")" = kept

# --- staged from a subfolder scans the whole repo, not just that folder
new subfolder
mkdir "$R/sub"; echo "$M" > "$R/top"; git -C "$R" add top
OUT="$(cd "$R/sub" && "$S" staged 2>&1)"; RC=$?
assert "staged from a subfolder: exit 1" test "$RC" = 1
assert "staged from a subfolder: last line" test "$(last)" = "$LEAKS"

# no work tree to go to the top of
mkdir "$TMP/norepo"; : > "$GL_LOG"
OUT="$(cd "$TMP/norepo" && GIT_CEILING_DIRECTORIES="$TMP" "$S" staged 2>&1)"; RC=$?
assert "no work tree: exit 2" test "$RC" = 2
assert "no work tree: line" test "$(last)" = "$NOTRUN no git work tree here"
assert "no work tree: gitleaks not called" test ! -s "$GL_LOG"

# --- A10: ordinary commits
new plain
commit_file f clean one
range
assert "A10 clean: exit 0" test "$RC" = 0
assert "A10 clean: no output" test -z "$OUT"
assert "A10 the commits are scanned redacted" test "$(cat "$GL_LOG")" = "args=git --redact --log-opts=--remerge-diff $BASE..$(git -C "$R" rev-parse HEAD)"
commit_file f "$M" add; commit_file f removed remove
range
assert "A10 added then removed: exit 1" test "$RC" = 1
assert "A10 added then removed: last line" test "$(last)" = "$LEAKS"

# --- A7: a secret only a merge commit adds
new conflict
git -C "$R" checkout -q -b side; commit_file f side side
git -C "$R" checkout -q main; commit_file f main main
git -C "$R" merge -q side >/dev/null 2>&1
commit_file f "$M" resolved
range
assert "A7 conflict resolution: exit 1" test "$RC" = 1
new noconflict
git -C "$R" checkout -q -b side; commit_file s side side
git -C "$R" checkout -q main; commit_file m main main
git -C "$R" merge -q --no-commit side >/dev/null 2>&1
commit_file extra "$M" merge
range
assert "A7 added to a clean merge: exit 1" test "$RC" = 1
assert "A9 two parents: one run" test "$(runs)" = 1

# --- A8: merging main doesn't report main's content
new mainmerge
git -C "$R" checkout -q -b feat; commit_file own own own
git -C "$R" checkout -q main; commit_file secret "$M" on-main; BASE="$(git -C "$R" rev-parse HEAD)"
git -C "$R" checkout -q feat; git -C "$R" merge -q --no-edit main >/dev/null 2>&1
assert "A8 the branch has main's file" test -f "$R/secret"
range
assert "A8 exit 0" test "$RC" = 0

# --- A9: three or more parents
new octopus
for b in one two; do git -C "$R" checkout -q -b "$b" main; commit_file "$b" "$b" "$b"; done
git -C "$R" checkout -q main; commit_file m main main
git -C "$R" merge -q --no-commit one two >/dev/null 2>&1
commit_file extra "$M" octopus
assert "A9 the merge has three parents" test "$(git -C "$R" rev-list --parents -n1 HEAD | wc -w)" = 4
range
assert "A9 octopus: two runs" test "$(runs)" = 2
h="$(git -C "$R" rev-parse HEAD)"
assert "A9 octopus: both runs redact" test "$(cat "$GL_LOG")" = \
  "args=git --redact --log-opts=--remerge-diff $BASE..$h"$'\n'"args=git --redact --log-opts=-m --min-parents=3 $BASE..$h"
assert "A9 octopus: exit 1" test "$RC" = 1
assert "A9 octopus: last line" test "$(last)" = "$LEAKS"
GL_FAIL_ON=--min-parents=3 range
assert "A9 second run fails: two runs" test "$(runs)" = 2
assert "A9 second run fails: exit 2" test "$RC" = 2
assert "A9 second run fails: last line" test "$(last)" = "$NOTRUN gitleaks failed (exit 2)"
# leaks count more than a failed run
commit_file later "$M" later
GL_FAIL_ON=--min-parents=3 range
assert "A9 leak and failed run: exit 1" test "$RC" = 1
assert "A9 leak and failed run: last line" test "$(last)" = "$LEAKS"

# a clean second run doesn't undo a failed first one
new octofail
for b in one two; do git -C "$R" checkout -q -b "$b" main; commit_file "$b" "$b" "$b"; done
git -C "$R" checkout -q main; commit_file m main main
git -C "$R" merge -q --no-edit one two >/dev/null 2>&1
GL_FAIL_ON=--remerge-diff range
assert "A9 first run fails: two runs" test "$(runs)" = 2
assert "A9 first run fails: exit 2" test "$RC" = 2
assert "A9 first run fails: last line" test "$(last)" = "$NOTRUN gitleaks failed (exit 2)"

# git rev-list failing: the octopus merges were never looked for, so a clean first run isn't a pass
new norevlist
commit_file f clean one
FAILGIT="$TMP/failgit"; mkdir -p "$FAILGIT"
# shellcheck disable=SC2016  # the stub's text must stay literal
printf '#!/usr/bin/env bash\n[ "$1" != rev-list ] || exit 128\nexec %q "$@"\n' "$(command -v git)" > "$FAILGIT/git"
chmod +x "$FAILGIT/git"
PATH="$FAILGIT:$PATH" range
assert "rev-list fails: exit 2" test "$RC" = 2
assert "rev-list fails: last line" test "$(last)" = "$NOTRUN git rev-list failed"

# --- A17: the README's Tests section
section="$(sed -n '/^## Tests/,/^## Credits/p' "$ROOT/README.md")"
assert_contains "A17 README names the script" "$section" "scripts/secret-scan.sh"
assert_contains "A17 README: merge commits are scanned" "$section" "merge commits included"
assert "executable" test -x "$S"

finish
