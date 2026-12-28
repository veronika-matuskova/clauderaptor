# shellcheck shell=bash
# Tests for scripts/secret-scan.sh, the gitleaks scan of the hooks and CI. gitleaks is a stub: either one that
# prints $GL_OUT and exits $GL_RC, or one that runs the git command gitleaks runs and looks for an added line with
# a made-up marker. Asked for a report (the second run, after a leak), both print $GL_REC, the records rec makes.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

S="$ROOT/scripts/secret-scan.sh"
M=MADE-UP-MARKER
STUBS="$TMP/stubs"; GITSTUB="$TMP/gitstub"; mkdir -p "$STUBS" "$GITSTUB" "$TMP/home"
cat > "$STUBS/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "path args=$* pwd=$(pwd -P)" >> "$GL_LOG"
if [[ "$*" == *--report-path* ]]; then   # GL_ERR2: its stderr, GL_RC2: its exit code
  while [ "$1" != --report-template ]; do shift; done
  cat "$2" > "$GL_TPL"
  [ -z "${GL_REC:-}" ] || printf '%s\n' "$GL_REC"
  [ -z "${GL_ERR2:-}" ] || printf '%s\n' "$GL_ERR2" >&2
  exit "${GL_RC2:-1}"
fi
[ -z "${GL_OUT:-}" ] || printf '%s\n' "$GL_OUT" >&2
exit "${GL_RC:-0}"
EOF
# like gitleaks, it splits --log-opts at spaces; GL_FAIL_ON=<text> fails the run whose arguments have it, and
# GL_REC_ON=<text> prints records only in the run whose arguments have it, GL_REC_OCTO those of the octopus run;
# GL_DIFF=<file> saves what git printed; GL_ATTR=<file> saves the system attributes' path and git's exit code
cat > "$GITSTUB/gitleaks" <<'EOF'
#!/usr/bin/env bash
echo "args=$*" >> "$GL_LOG"
[ -z "${GL_CFG:-}" ] || git config --get made.up > "$GL_CFG"
[ -z "${GL_ATTR:-}" ] || { git var GIT_ATTR_SYSTEM; echo "rc=$?"; } > "$GL_ATTR" 2>/dev/null
if [ -n "${GL_FAIL_ON:-}" ] && [[ "$*" == *"$GL_FAIL_ON"* ]]; then echo "FTL made-up failure"; exit 2; fi
cmd=()
for a in "$@"; do
  case "$a" in
    --staged) cmd=(diff -U0 --no-ext-diff --staged .) ;;
    --log-opts=*) read -ra o <<< "${a#--log-opts=}"; cmd=(log -p -U0 "${o[@]}") ;;
  esac
done
# into a file: $(...) would drop NUL bytes, and find the marker in UTF-16 too
git -C . "${cmd[@]}" > "$GL_LOG.diff" || { echo "ERR stub: git failed"; exit 0; }
[ -z "${GL_DIFF:-}" ] || cp "$GL_LOG.diff" "$GL_DIFF"
if grep -aq '^+.*MADE-UP-MARKER' "$GL_LOG.diff"; then
  if [[ "$*" == *--report-path* ]]; then
    [[ "$*" != *--min-parents=3* ]] || GL_REC="${GL_REC_OCTO:-${GL_REC:-}}"
    if [ -n "${GL_REC:-}" ] && [[ "$*" == *"${GL_REC_ON:-}"* ]]; then printf '%s\n' "$GL_REC"; fi
    exit 1
  fi
  echo "WRN leaks found: 1"; exit 1
fi
echo "INF no leaks found"
EOF
chmod +x "$STUBS/gitleaks" "$GITSTUB/gitleaks"
export GL_LOG="$TMP/gl.log" GL_TPL="$TMP/template" HOME="$TMP/home"; : > "$GL_LOG"
OLDPATH="$PATH"; PATH="$STUBS:$PATH"
R="$TMP/r"; git init -q -b main "$R"; git -C "$R" commit -q --allow-empty -m init
TOP="$(cd "$R" && pwd -P)"
# scan [args...]: runs the script in $R; sets OUT, RC
scan() { : > "$GL_LOG"; OUT="$(cd "$R" && "$S" "$@" 2>&1)"; RC=$?; }
last() { printf '%s\n' "$OUT" | tail -1; }
runs() { wc -l < "$GL_LOG"; }
# calls: the log, with the template's /dev/fd path as TPL
calls() { sed 's#/dev/fd/[0-9]*#TPL#' "$GL_LOG"; }
REPORT="--report-format template --report-template TPL --report-path -"
# rec <file> <line> <rule> [commit]: the record gitleaks makes of a leak with the script's template
rec() {
  local q
  # shellcheck disable=SC2001  # & in ${1//} needs bash 5.2
  q="$(sed 's/["\\]/\\&/g' <<<"$1" | sed -e ':a' -e 'N' -e '$!ba' -e 's/\n/\\n/g')"
  printf 'secret-scan-leak:%s\t%s\t"%s"\t"%s"\t%s\n' "$(printf %s "$1" | od -An -v -tx1 | tr -d ' \n')" "$2" \
    "${q//$'\033'/\\x1b}" "$3" "${4-}"
}
# listed: the script's own lines (the leaks and what follows them)
listed() { grep '^secret scan: ' <<<"$OUT"; }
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

# --- list A1, A2: settings that change the paths or the hunks of a diff don't reach the git that gitleaks starts, so
# that it names the right file and line
new places
mkdir "$R/kb"; printf '%s\n' {1..39} > "$R/kb/example.md"; git -C "$R" add kb; git -C "$R" commit -q -m kb
sed -i '3s/$/ changed/' "$R/kb/example.md"; echo "$M" >> "$R/kb/example.md"; git -C "$R" add kb
cp "$TMP/colour/.git/hooks/pre-commit" "$R/.git/hooks/pre-commit"
export GL_DIFF="$TMP/diff.seen"
SETTINGS=(diff.noprefix=true diff.interHunkContext=100 diff.srcPrefix=x/ diff.dstPrefix= diff.dstPrefix=x/y/)
scan staged; cp "$GL_DIFF" "$TMP/diff.staged"
assert_contains "places: the path has its prefix" "$(cat "$TMP/diff.staged")" "+++ b/kb/example.md"
assert_contains "list A23 git sees a/ and b/" "$(cat "$TMP/diff.staged")" "diff --git a/kb/example.md b/kb/example.md"
assert_contains "places: the marker's hunk starts at its line" "$(cat "$TMP/diff.staged")" "@@ -39,0 +40 @@"
for set in "${SETTINGS[@]}"; do
  assert "places $set: it does change git's diff" test "$(git -C "$R" -c "$set" diff -U0 --staged)" != "$(cat "$TMP/diff.staged")"
  git -C "$R" config "${set%=*}" "${set#*=}"
  : > "$GL_DIFF"; scan staged
  assert "places $set in config, staged: the same diff" cmp -s "$GL_DIFF" "$TMP/diff.staged"
  git -C "$R" config --unset "${set%=*}"
  : > "$GL_DIFF"; git -C "$R" -c "$set" commit -q -m x >/dev/null 2>&1
  assert "places git -c $set: the same diff" cmp -s "$GL_DIFF" "$TMP/diff.staged"
done
assert "places GIT_DIFF_OPTS: it does change git's diff" test \
  "$(GIT_DIFF_OPTS=-u9 git -C "$R" diff -U0 --staged)" != "$(cat "$TMP/diff.staged")"
: > "$GL_DIFF"; GIT_DIFF_OPTS=-u9 scan staged
assert "places GIT_DIFF_OPTS: the same diff" cmp -s "$GL_DIFF" "$TMP/diff.staged"
rm "$R/.git/hooks/pre-commit"; git -C "$R" commit -q -m leak
scan commits HEAD^ HEAD; cp "$GL_DIFF" "$TMP/diff.commits"
assert_contains "places: the commit's hunk starts at its line" "$(cat "$TMP/diff.commits")" "@@ -39,0 +40 @@"
for set in "${SETTINGS[@]}"; do
  git -C "$R" config "${set%=*}" "${set#*=}"
  : > "$GL_DIFF"; scan commits HEAD^ HEAD
  assert "places $set in config, commits: the same diff" cmp -s "$GL_DIFF" "$TMP/diff.commits"
  git -C "$R" config --unset "${set%=*}"
done
unset GL_DIFF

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
assert "A9 two parents: one scan and its listing" test "$(runs)" = 2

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
assert "A9 octopus: two scans and one listing" test "$(runs)" = 3
h="$(git -C "$R" rev-parse HEAD)"
octo="args=git --redact --log-opts=-m --min-parents=3 $BASE..$h"
assert "A9 octopus: all runs redact" test "$(calls)" = \
  "args=git --redact --log-opts=--remerge-diff $BASE..$h"$'\n'"$octo"$'\n'"$octo $REPORT"
assert "A9 octopus: exit 1" test "$RC" = 1
assert "A9 octopus: last line" test "$(last)" = "$LEAKS"
# log.diffMerges changes what -m shows
git -C "$R" config log.diffMerges off
assert "A9 log.diffMerges: it does hide the leak from git" test -z "$(git -C "$R" log -p -m --min-parents=3 --format= "$BASE..HEAD")"
range
assert "A9 octopus, log.diffMerges=off: exit 1" test "$RC" = 1
git -C "$R" config --unset log.diffMerges
GL_FAIL_ON=--min-parents=3 range
assert "A9 second run fails: two runs" test "$(runs)" = 2
assert "A9 second run fails: exit 2" test "$RC" = 2
assert "A9 second run fails: last line" test "$(last)" = "$NOTRUN gitleaks failed (exit 2)"
# leaks count more than a failed run
commit_file later "$M" later
GL_FAIL_ON=--min-parents=3 range
assert "A9 leak and failed run: exit 1" test "$RC" = 1
assert "A9 leak and failed run: last line" test "$(last)" = "$LEAKS"

# a leak in a root commit that a merge brings in
new root
git -C "$R" checkout -q --orphan other; commit_file r "$M" root; git -C "$R" checkout -q main
git -C "$R" merge -q --no-edit --allow-unrelated-histories -X ours other >/dev/null 2>&1
git -C "$R" config log.showRoot false
assert "log.showRoot: it does hide the leak from git" test -z "$(git -C "$R" log -p --format= other)"
range
assert "log.showRoot=false: exit 1" test "$RC" = 1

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

# --- The list of leaks (request 64). Its A-numbers are 64's: named "list A<n>"
PATH="$STUBS:$OLDPATH"; R="$TMP/r"
NOLIST="secret scan: the files couldn't be listed"
L="secret scan: leak in"
# leak [records]: a staged scan that finds leaks
leak() { GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="${1-}" scan staged; }

# list A1, A3, A4: one staged leak
SECRET=made-up-secret-text
GL_ERR2="$SECRET on stderr" leak "$SECRET on stdout"$'\n'"$(rec kb/example.md 12 github-pat)"$'\n'"x secret-scan-leak:$SECRET"
assert "list A1 exit 1" test "$RC" = 1
assert "list A1 whole output" test "$OUT" = "WRN leaks found: 1"$'\n'"$L kb/example.md:12 (github-pat)"$'\n'"$LEAKS"
first="path args=git --pre-commit --staged --redact"
assert "list A3 the two runs" test "$(calls)" = "$first pwd=$TOP"$'\n'"$first $REPORT pwd=$TOP"
assert_not_contains "list A4 nothing else of the second run is shown" "$OUT" "$SECRET"
assert "list A4 only these fields" test "$(grep -o '\.[A-Za-z]\+' "$GL_TPL" | LC_ALL=C sort -u | tr '\n' ' ')" = ".Commit .File .RuleID .StartLine "
assert "list A4 the template" test "$(cat "$GL_TPL")" = \
  '{{range .}}{{printf "\nsecret-scan-leak:%x\t%d\t%q\t%q\t%s\n" .File .StartLine .File .RuleID .Commit}}{{end}}'
mkdir -p "$R/sub"; : > "$GL_LOG"
OUT="$(cd "$R/sub" && GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="$(rec a 1 r)" "$S" staged 2>&1)"
assert "list A3 from a subfolder: both at the top" test "$(calls)" = "$first pwd=$TOP"$'\n'"$first $REPORT pwd=$TOP"
GL_RC=2 GL_OUT="FTL made-up failure" scan staged
assert "list A3 a failed scan: one run" test "$(calls)" = "$first pwd=$TOP"
assert_not_contains "list A3 a failed scan: no word of files" "$OUT" "couldn't be listed"
# (a clean scan's one run: "A1 args and folder")

# list A2, A3: a commit's leak
h="$(git -C "$R" rev-parse HEAD)"; short="$(git -C "$R" rev-parse --short HEAD)"
GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="$(rec a.txt 5 github-pat "$h")" scan commits HEAD HEAD
assert "list A2 the short commit" test "$(listed)" = "$L a.txt:5 (github-pat) in commit $short"$'\n'"$LEAKS"
first="path args=git --redact --log-opts=--remerge-diff HEAD..HEAD"
assert "list A3 commits: the two runs" test "$(calls)" = "$first pwd=$TOP"$'\n'"$first $REPORT pwd=$TOP"

# a commit git can't shorten is shown as it is
GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="$(rec a.txt 5 github-pat nothex)" scan commits HEAD HEAD
assert "list A2 an unknown commit as it is" test "$(listed)" = "$L a.txt:5 (github-pat) in commit nothex"$'\n'"$LEAKS"

# list A21: a leak without a commit is listed without it, its path as reported (a path without a commit is looked up in
# the index, which has js/base)
mkdir "$R/js"; echo x > "$R/js/base"; git -C "$R" add js
GL_RC=1 GL_OUT="WRN leaks found: 2" GL_REC="$(rec b/js/base 3 r; rec c.txt 5 r "$h")" scan commits HEAD HEAD
assert "list A21 whole output" test "$OUT" = \
  "WRN leaks found: 2"$'\n'"$L b/js/base:3 (r)"$'\n'"$L c.txt:5 (r) in commit $short"$'\n'"$LEAKS"
assert "list A21 exit 1" test "$RC" = 1
git -C "$R" rm -qrf js

# list A22: a bash error in a function that lists the leaks doesn't let them pass
for f in show_leaks list_leaks; do
  # shellcheck disable=SC2016  # the copy's text must stay literal
  sed "s/^$f() {\$/&\n  local -A broken; broken[\$nothing]=1/" "$S" > "$TMP/broken-$f"; chmod +x "$TMP/broken-$f"
  assert "list A22 $f: the copy is broken" test "$(grep -c 'broken\[' "$TMP/broken-$f")" = 1
  for args in staged "commits HEAD HEAD"; do
    # shellcheck disable=SC2086  # the mode's words are separate arguments
    OUT="$(cd "$R" && GL_RC=1 GL_OUT="WRN leaks found: 1" GL_REC="$(rec a 1 r)" "$TMP/broken-$f" $args 2>&1)"; RC=$?
    assert_contains "list A22 $f, $args: the error happened" "$OUT" "bad array subscript"
    assert "list A22 $f, $args: exit 1" test "$RC" = 1
    assert "list A22 $f, $args: said, then the last line" test "$(listed)" = "$NOLIST"$'\n'"$LEAKS"
  done
done

# leaks of two commits: each line names its own, and the same place in both stays two lines
git -C "$R" commit -q --allow-empty -m second
h2="$(git -C "$R" rev-parse HEAD)"; short2="$(git -C "$R" rev-parse --short HEAD)"
recs="$(rec z 1 r "$h"; rec same 5 r "$h2"; rec a 1 r "$h2"; rec same 5 r "$h")"
GL_RC=1 GL_OUT="WRN leaks found: 4" GL_REC="$recs" scan commits HEAD^ HEAD
same="$(printf "$L same:5 (r) in commit %s\n" "$short" "$short2" | LC_ALL=C sort)"
assert "list A2 two commits: each line names its own" test "$(listed)" = \
  "$L a:1 (r) in commit $short2"$'\n'"$same"$'\n'"$L z:1 (r) in commit $short"$'\n'"$LEAKS"

# list A5, A6: the order (bytes, then the line's number), and no duplicates
unsorted="$(rec b.md 10 r; rec a.md 3 r; rec ž.md 1 r; rec b.md 2 r; rec Z.md 1 r; rec a 7 r; rec a-b 1 r; rec a.md 3 r2; rec a.md 3 r)"
sorted="$(printf "$L %s\n" 'Z.md:1 (r)' 'a:7 (r)' 'a-b:1 (r)' 'a.md:3 (r)' 'a.md:3 (r2)' 'b.md:2 (r)' 'b.md:10 (r)' 'ž.md:1 (r)')"$'\n'"$LEAKS"
leak "$unsorted"
assert "list A5, A6 sorted, without duplicates, two rules stay" test "$(listed)" = "$sorted"

# list A12: the same with only the tools the other repos' tests have
FEW="$TMP/few"; mkdir -p "$FEW"
for c in git bash env mktemp rm cat dirname sh sed grep; do ln -sf "$(PATH="$OLDPATH" command -v $c)" "$FEW/$c"; done
ln -sf "$STUBS/gitleaks" "$FEW/gitleaks"
PATH="$FEW" leak "$unsorted"
assert "list A12 few tools: sorted" test "$(listed)" = "$sorted"
assert_not_contains "list A12 few tools: nothing missing" "$OUT" "not found"

# list A7: at most 20 lines
lines() { local i; for ((i = $1; i >= 1; i--)); do rec f "$i" r; done; }
want="$(for i in {1..20}; do echo "$L f:$i (r)"; done)"
leak "$(lines 20)"
assert "list A7 20: all, no more line" test "$(listed)" = "$want"$'\n'"$LEAKS"
leak "$(lines 21)"
assert "list A7 21: the first 20 and 1 more" test "$(listed)" = "$want"$'\n'"secret scan: … and 1 more"$'\n'"$LEAKS"
leak "$(lines 20; rec f 7 r)"
assert "list A7 21 with a duplicate: no more line" test "$(listed)" = "$want"$'\n'"$LEAKS"

# list A8: a listing without records is still a leak; records count whatever the exit code
for case in "nothing::1" "other text:$SECRET:1" "exit 2::2" "exit 0::0"; do
  IFS=: read -r name text code <<<"$case"
  GL_RC2="$code" leak "$text"
  assert "list A8 $name: exit 1" test "$RC" = 1
  assert "list A8 $name: output" test "$OUT" = "WRN leaks found: 1"$'\n'"$NOLIST"$'\n'"$LEAKS"
done
for code in 0 1 2; do
  GL_RC2="$code" leak "$(rec a 1 r)"
  assert "list A8 records and exit $code: listed" test "$(listed)" = "$L a:1 (r)"$'\n'"$LEAKS"
done

# list A11: odd names stay on one line, in every locale
odd="$(rec $'k/new\nline.md' 1 r; rec 'k/two words.md' 1 r; rec 'k/a "q".md' 1 r; rec 'k/žltý.md' 1 r; rec $'k/esc\033[31m.md' 1 r)"
want="$(printf "$L k/%s:1 (r)\n" 'a "q".md' 'esc\x1b[31m.md' 'new\nline.md' 'two words.md' 'žltý.md')"$'\n'"$LEAKS"
leak "$odd"
assert "list A11 odd names" test "$(listed)" = "$want"
assert_not_contains "list A11 no raw escape character" "$OUT" $'\033'
LC_ALL=C leak "$odd"
assert "list A11 odd names, LC_ALL=C" test "$(listed)" = "$want"
assert_not_contains "list A11 no raw escape character, LC_ALL=C" "$OUT" $'\033'

leak "$(rec a 1 'my \"own\" rule')"
assert "list a rule with quotes and spaces" test "$(listed)" = "$L a:1 (my \"own\" rule)"$'\n'"$LEAKS"

# list A10: gitleaks' extra b/ is dropped, a real folder b stays
leak "$(rec b/x 1 r)"
assert "list A10 staged: b/ stays" test "$(listed)" = "$L b/x:1 (r)"$'\n'"$LEAKS"
PATH="$GITSTUB:$OLDPATH"
new bpaths
mkdir "$R/js" "$R/b"; echo x > "$R/js/base"; echo x > "$R/js/ž x"; echo x > "$R/b/real"
echo x > "$R/js/a\\b"; echo x > "$R/b/both"; echo x > "$R/both"; git -C "$R" add -A
commit_file f "$M" leak
h="$(git -C "$R" rev-parse HEAD)"; short="$(git -C "$R" rev-parse --short HEAD)"
GL_REC="$(rec c 1 r "$h"; for f in b/js/base js/base 'b/js/ž x' 'b/js/a\b' b/real b/b/real b/nowhere b/both; do rec "$f" 1 r "$h"; done)" range
assert "list A10 commits: only the extra b/ goes, before sorting and duplicates" test "$(listed)" = \
  "$(printf "$L %s:1 (r) in commit $short\n" b/both b/nowhere b/real c 'js/a\\b' js/base 'js/ž x')"$'\n'"$LEAKS"

# list A6, A9: an octopus range where both runs find leaks
new octolist
for b in one two; do git -C "$R" checkout -q -b "$b" main; commit_file "$b" "$b" "$b"; done
git -C "$R" checkout -q main; commit_file m "$M" main
git -C "$R" merge -q --no-commit one two >/dev/null 2>&1
commit_file extra "$M" octopus
h="$(git -C "$R" rev-parse HEAD)"; short="$(git -C "$R" rev-parse --short HEAD)"
line="$L extra:1 (r) in commit $short"
GL_REC="$(rec extra 1 r "$h")" range
assert "list A6 octopus: two scans, two listings" test "$(runs)" = 4
assert "list A6 octopus: listed once" test "$(listed)" = "$line"$'\n'"$LEAKS"
GL_REC="$(rec z 1 r "$h")" GL_REC_OCTO="$(rec extra 1 r "$h")" range
assert "list octopus: different leaks of both runs" test "$(listed)" = "$line"$'\n'"$L z:1 (r) in commit $short"$'\n'"$LEAKS"
for on in --remerge-diff --min-parents=3; do
  GL_REC_ON="$on" GL_REC="$(rec extra 1 r "$h")" range
  assert "list A9 only $on listed: both lines" test "$(listed)" = "$line"$'\n'"$NOLIST"$'\n'"$LEAKS"
  assert "list A9 only $on listed: exit 1" test "$RC" = 1
done
range
assert "list A9 none listed: said once" test "$(listed)" = "$NOLIST"$'\n'"$LEAKS"
# a failed first run doesn't keep the second one's leaks from being listed
GL_FAIL_ON=--remerge-diff GL_REC="$(rec extra 1 r "$h")" range
assert "list a failed run, then a leak: listed" test "$(listed)" = "$line"$'\n'"$LEAKS"
assert "list a failed run, then a leak: exit 1" test "$RC" = 1
# nor is a failed second run taken for one with leaks
GL_FAIL_ON=--min-parents=3 GL_REC="$(rec extra 1 r "$h")" range
assert "list a leak, then a failed run: two scans, one listing" test "$(runs)" = 3
assert "list a leak, then a failed run: only the leak" test "$(listed)" = "$line"$'\n'"$LEAKS"
assert "list a leak, then a failed run: exit 1" test "$RC" = 1

# --- Files that git hides (request 66). Its A-numbers are 66's: named "hidden A<n>"
PATH="$GITSTUB:$OLDPATH"
# hides <name> <git args...>: this git command prints h's change, but not the marker. In a file: $(...) drops NUL bytes
hides() {
  local name="$1"; shift
  git -C "$R" "$@" > "$TMP/plain.diff"
  assert "$name: plain git shows the file's change" grep -aq '^diff --git a/h b/h$' "$TMP/plain.diff"
  assert "$name: plain git hides the marker" test "$(grep -ac "$M" "$TMP/plain.diff")" = 0
}
leaks() { assert "$1: exit 1" test "$RC" = 1; assert "$1: last line" test "$(last)" = "$LEAKS"; }
clean() { assert "$1: exit 0" test "$RC" = 0; assert "$1: no output" test -z "$OUT"; }
# attrs <line>: commits it as .gitattributes, and scans from there on
attrs() { commit_file .gitattributes "$1" attributes; BASE="$(git -C "$R" rev-parse HEAD)"; }
# both <name>: the file h, already written, is hidden and found: staged, then committed
both() {
  git -C "$R" add h
  hides "$1 staged" diff --staged
  scan staged; leaks "$1 staged"
  git -C "$R" commit -q -m h
  hides "$1 commits" log -p --format= "$BASE..HEAD"
  range; leaks "$1 commits"
}
nul() { printf 'a\0b\n%s\n' "$1" > "$R/h"; }

for attr in -diff binary; do
  new "hidden-attr$attr"; attrs "h $attr"
  echo "$M" > "$R/h"; both "hidden A1 $attr"
done

new hidden-textconv; attrs "h diff=mask"
git -C "$R" config diff.mask.textconv "sed s/$M/masked/"
echo "$M" > "$R/h"; both "hidden A2 textconv"

new hidden-nul
nul "$M"; both "hidden A3 NUL byte"

new hidden-octopus; attrs "h -diff"
for b in one two; do git -C "$R" checkout -q -b "$b" main; commit_file "$b" "$b" "$b"; done
git -C "$R" checkout -q main; commit_file m main main
git -C "$R" merge -q --no-commit one two >/dev/null 2>&1
commit_file h "$M" octopus
assert "hidden A4 the merge has three parents" test "$(git -C "$R" rev-list --parents -n1 HEAD | wc -w)" = 4
hides "hidden A4 octopus" log -p -m --min-parents=3 --format= "$BASE..HEAD"
range; leaks "hidden A4 octopus"

new hidden-global
echo "$M" > "$R/h"; git -C "$R" add h
mkdir -p "$TMP/xdg/git"; echo '* -diff' | tee "$TMP/xdg/git/attributes" > "$TMP/attributes"
git -C "$R" config core.attributesFile "$TMP/attributes"
hides "hidden A5 core.attributesFile" diff --staged
scan staged; leaks "hidden A5 core.attributesFile"
git -C "$R" config --unset core.attributesFile
export XDG_CONFIG_HOME="$TMP/xdg"
hides "hidden A5 XDG_CONFIG_HOME" diff --staged
scan staged; leaks "hidden A5 XDG_CONFIG_HOME"
unset XDG_CONFIG_HOME

assert "hidden A6 git has system attributes" test -n "$(git var GIT_ATTR_SYSTEM)"
GL_ATTR="$TMP/attr.seen" scan staged
assert "hidden A6 gitleaks' git has none" test "$(cat "$TMP/attr.seen")" = "rc=1"

# git may read the unchanged work tree file instead of the staged blob. It does so only for a file older than the
# index, so h gets an old mtime. worktree_diff is the scan's git without core.autocrlf=input: it does reuse the file.
old() { touch -d '1 hour ago' "$R/h"; git -C "$R" add h; }
worktree_diff() {
  GIT_ATTR_SOURCE="$(git -C "$R" hash-object -t tree --stdin </dev/null)" \
    git -C "$R" -c diff.default.binary=false -c core.autocrlf=false diff --staged > "$TMP/plain.diff"
}
new hidden-encoding; attrs "h working-tree-encoding=UTF-16LE"
echo "$M" | iconv -t UTF-16LE > "$R/h"; old
worktree_diff
assert "hidden A7 git shows the added line" grep -aq '^+' "$TMP/plain.diff"
assert "hidden A7 git reads the work tree file" test "$(grep -ac "$M" "$TMP/plain.diff")" = 0
scan staged; leaks "hidden A7 the blob is scanned"

new hidden-filter; attrs "h filter=strip"
git -C "$R" config filter.strip.clean "sed s/$M/stripped/"
echo "$M" > "$R/h"; old
assert "hidden A8 the blob lacks the marker" test "$(git -C "$R" cat-file -p :h)" = stripped
worktree_diff
assert "hidden A8 git reads the work tree file" grep -q "^+$M" "$TMP/plain.diff"
scan staged; clean "hidden A8 the blob is scanned"

# hidden A9: without the empty tree's id, the scan doesn't run
new hidden-hash
NOHASH="$NOTRUN git hash-object failed"
for code in 128 0; do
  BADHASH="$TMP/badhash-$code"; mkdir "$BADHASH"
  # shellcheck disable=SC2016  # the stub's text must stay literal
  printf '#!/usr/bin/env bash\n[ "$1" != hash-object ] || { [ %d = 0 ] || echo "fatal: made-up" >&2; exit %d; }\nexec %q "$@"\n' \
    "$code" "$code" "$(command -v git)" > "$BADHASH/git"
  chmod +x "$BADHASH/git"
  for mode in staged "commits HEAD HEAD"; do
    # shellcheck disable=SC2086  # the mode's words are separate arguments
    PATH="$BADHASH:$PATH" scan $mode
    assert "hidden A9 no id, git exits $code, $mode: exit 2" test "$RC" = 2
    assert "hidden A9 no id, git exits $code, $mode: line" test "$OUT" = "$NOHASH"
    assert "hidden A9 no id, git exits $code, $mode: gitleaks not called" test ! -s "$GL_LOG"
  done
done
# the earlier checks still come first
PATH="$BADHASH:$PATH" scan other
assert "hidden A9 wrong arguments come first" test "$OUT" = "$USAGE"
PATH="$BADHASH:$NOGL" scan staged
assert "hidden A9 a missing gitleaks comes first" test "$OUT" = "$NOTRUN gitleaks not found"
OUT="$(cd "$TMP/norepo" && PATH="$BADHASH:$PATH" GIT_CEILING_DIRECTORIES="$TMP" "$S" staged 2>&1)"
assert "hidden A9 no work tree comes first" test "$OUT" = "$NOTRUN no git work tree here"

R="$TMP/hidden-sha256"; git init -q -b main --object-format=sha256 "$R"; attrs "h -diff"
assert "hidden A10 the repo is SHA-256" test "$(printf %s "$BASE" | wc -c)" = 64
echo clean > "$R/h"; git -C "$R" add h
scan staged; clean "hidden A10 SHA-256, clean"
echo "$M" > "$R/h"; git -C "$R" add h
hides "hidden A10 SHA-256" diff --staged
scan staged; leaks "hidden A10 SHA-256"

# hidden A11: the caller's settings don't undo the script's
new hidden-caller
nul "$M"; git -C "$R" add h
git -C "$R" config diff.default.binary true
hides "hidden A11 diff.default.binary" diff --staged
scan staged; leaks "hidden A11 diff.default.binary in config"
git -C "$R" config --unset diff.default.binary
cp "$TMP/colour/.git/hooks/pre-commit" "$R/.git/hooks/pre-commit"; rm -f "$TMP/hook.rc" "$TMP/hook.out"
git -C "$R" -c diff.default.binary=true commit -q -m x >/dev/null 2>&1
assert "hidden A11 git -c diff.default.binary: exit 1" test "$(cat "$TMP/hook.rc")" = 1
assert "hidden A11 git -c diff.default.binary: last line" test "$(tail -1 "$TMP/hook.out")" = "$LEAKS"
new hidden-source; attrs "h -diff"
echo "$M" > "$R/h"; git -C "$R" add h
export GIT_ATTR_SOURCE=HEAD
hides "hidden A11 GIT_ATTR_SOURCE" diff --staged
scan staged; leaks "hidden A11 GIT_ATTR_SOURCE=HEAD"
unset GIT_ATTR_SOURCE

new hidden-clean
nul fine; git -C "$R" add h
git -C "$R" diff --staged > "$TMP/plain.diff"
assert "hidden A12 git calls the file binary" grep -q '^Binary files' "$TMP/plain.diff"
scan staged; clean "hidden A12 a clean binary file, staged"
git -C "$R" commit -q -m h
range; clean "hidden A12 a clean binary file, commits"

new hidden-readonly; attrs "h -diff"
echo "$M" > "$R/h"; git -C "$R" add h
cp "$R/.git/config" "$TMP/config.before"; objects="$(git -C "$R" count-objects -v)"
scan staged; leaks "hidden A13"
assert "hidden A13 config unchanged" cmp -s "$R/.git/config" "$TMP/config.before"
assert "hidden A13 no object written" test "$(git -C "$R" count-objects -v)" = "$objects"

# --- A17: the README's Tests section
section="$(sed -n '/^## Tests/,/^## Credits/p' "$ROOT/README.md")"
assert_contains "A17 README names the script" "$section" "scripts/secret-scan.sh"
assert_contains "A17 README: merge commits are scanned" "$section" "merge commits included"
assert_contains "list A17 README: the leaks are named" "$section" "names the file, line and rule of each leak (at most 20), never the secret"
for word in .gitattributes "NUL byte" UTF-16 .git/info/attributes diff.default.textconv 2.41; do
  assert_contains "hidden A15 README: $word" "$section" "$word"
done
# shellcheck disable=SC2016  # literal text on purpose
assert_contains "README: a .gitleaks.toml keeps the default rules" "$section" 'It must start with `[extend]` and `useDefault = true`: without them every rule is off'
assert_contains "README: very large files are slow" "$section" "a very large staged file is slow (90 MB: about 20 s and 1.6 GB of memory)"
assert_contains "README: a file over 1 GB is refused" "$section" "one over 1 GB is refused, because the scan can't run (exit 2)"
assert "executable" test -x "$S"

finish
