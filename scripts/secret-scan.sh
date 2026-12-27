#!/usr/bin/env bash
# The gitleaks secret scan, shared by the pre-commit hooks (.githooks/) and CI. It scans the repo it is called in.
#
#   secret-scan.sh staged                  the staged changes
#   secret-scan.sh commits <base> <head>   the commits in <base>..<head>, merge commits included
#
# gitleaks (pinned by scripts/setup/install-gitleaks.sh) is looked up on PATH, then in ~/.local/bin. Exit codes:
# 0 clean (no output), 1 leaks, 2 the scan didn't run (wrong arguments included), 3 gitleaks not found. A non-zero
# exit prints gitleaks' output, then one last line that starts "secret scan: ".
#
# Between the two, leaks are named one a line, never with the secret: "secret scan: leak in <file>:<line> (<rule>)",
# plus " in commit <short commit>" in commits mode, when gitleaks gives the commit. Sorted by file and line, without
# duplicates, at most 20, then "secret scan: … and <n> more". They come from a second gitleaks run, which only names the
# files: when it fails, "secret scan: the files couldn't be listed" is printed, and it is still a leak.
# Tools: only bash, git, sed and grep. The other repos' tests run this with a PATH that has no sort or awk.

case "${1-}:$#" in
  staged:1 | commits:3) ;;
  *) echo "secret scan: usage: secret-scan.sh staged | secret-scan.sh commits <base> <head>"; exit 2 ;;
esac
gl="$(command -v gitleaks || true)"
[ -n "$gl" ] || { [ -x "${HOME-}/.local/bin/gitleaks" ] && gl="$HOME/.local/bin/gitleaks"; }
[ -n "$gl" ] || { echo "secret scan: the scan didn't run: gitleaks not found"; exit 3; }

# Git settings that would mislead gitleaks: colour set to always hides every added line, log.diffMerges those of a merge
# with three or more parents, and log.showRoot those of a root commit; noprefix and the prefixes make it name the wrong
# path, and interHunkContext and GIT_DIFF_OPTS the wrong line.
# Others hide a file's added lines: attributes (-diff, binary, a textconv) from the user's own file
# (core.attributesFile), the system's (GIT_ATTR_NOSYSTEM) or .gitattributes (GIT_ATTR_SOURCE, below), and a NUL byte
# in a file without attributes (diff.default.binary=false makes git show it as text).
# core.autocrlf=input is there for staged diffs: git may read the unchanged work tree file instead of the staged blob,
# unless it knows that the content is converted. Without the attributes it no longer sees a filter or a
# working-tree-encoding, and would scan the wrong bytes; with this setting it reads the blob, except for files that the
# local .git/info/attributes, which still applies, marks -text or binary.
# Appended to GIT_CONFIG_PARAMETERS, which is where `git -c` puts its settings, so this also beats those
# (GIT_CONFIG_COUNT would lose to them). No config is written.
settings="'color.ui=false' 'color.diff=false' 'diff.noprefix=false' 'diff.interHunkContext=0'"
settings+=" 'diff.srcPrefix=a/' 'diff.dstPrefix=b/' 'log.diffMerges=separate' 'log.showRoot=true'"
settings+=" 'core.attributesFile=/dev/null' 'diff.default.binary=false' 'core.autocrlf=input'"
unset GIT_DIFF_OPTS
export GIT_ATTR_NOSYSTEM=1
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS:+$GIT_CONFIG_PARAMETERS }$settings"

leaked=0
failed=""
mode="$1"
max=20          # leaks listed
records=()      # what list_leaks found: one tab-separated record per leak
unlisted=0      # 1: a run found leaks, but none of them could be listed
mark="secret-scan-leak:"
# The report's template. Only these four fields: the secret, the match and the line are never asked for. The file comes
# twice: in hex, for its exact bytes, and as %q, to show on one line (it escapes tabs too, so they can separate).
template='{{range .}}{{printf "\n'"$mark"'%x\t%d\t%q\t%q\t%s\n" .File .StartLine .File .RuleID .Commit}}{{end}}'

# list_leaks <gitleaks args...>: the run that found leaks again, for their places. Its exit code says nothing new, and
# only its marked lines are used: anything else it prints could hold the secret.
list_leaks() {
  local found
  found="$("$gl" "$@" --report-format template --report-template <(printf '%s' "$template") --report-path - 2>/dev/null |
    sed -n "s/^$mark//p")"
  [ -n "$found" ] || { unlisted=1; return; }
  mapfile -t -O "${#records[@]}" records <<<"$found"
}

# show_leaks: prints the leaks of all runs, sorted and without duplicates
show_leaks() {
  local LC_ALL=C   # < compares bytes
  local record hex line file rule commit path text key i total=0 first=()
  local -A seen short
  for record in "${records[@]}"; do
    IFS=$'\t' read -r hex line file rule commit <<<"$record"
    file="${file:1:-1}"; file="${file//\\\"/\"}"
    rule="${rule:1:-1}"; rule="${rule//\\\"/\"}"
    text=""
    # The commit is empty when gitleaks can't read git's header of it, e.g. for a date with an odd time zone
    if [ "$mode" = commits ] && [ -n "$commit" ]; then
      # gitleaks leaves git's b/ on the paths of a merge's conflicts: drop it, unless there is such a folder
      if [[ "$file" == b/* ]]; then
        # shellcheck disable=SC2001  # & in ${hex//} needs bash 5.2
        printf -v path %b "$(sed 's/../\\x&/g' <<<"$hex")"
        if ! git cat-file -e "$commit:$path" 2>/dev/null && git cat-file -e "$commit:${path#b/}" 2>/dev/null; then
          file="${file#b/}"; hex="${hex#622f}"
        fi
      fi
      [ -n "${short[$commit]-}" ] || short[$commit]="$(git rev-parse --short "$commit" 2>/dev/null || echo "$commit")"
      text=" in commit ${short[$commit]}"
    fi
    text="secret scan: leak in $file:$line ($rule)$text"
    [ -z "${seen[$text]-}" ] || continue
    seen[$text]=1
    total=$((total + 1))
    # Into its place among the first $max: hex sorts like the bytes, and a padded line like the number
    printf -v key '%s %09d %s' "$hex" "$line" "$text"
    i=${#first[@]}
    while [ "$i" -gt 0 ] && [[ "$key" < "${first[i - 1]}" ]]; do i=$((i - 1)); done
    first=("${first[@]:0:i}" "$key" "${first[@]:i}")
    first=("${first[@]:0:max}")
  done
  for key in "${first[@]}"; do printf '%s\n' "${key#* * }"; done
  [ "$total" -le "$max" ] || echo "secret scan: … and $((total - max)) more"
  if [ "$unlisted" -eq 1 ] || [ "$total" -eq 0 ]; then echo "secret scan: the files couldn't be listed"; fi
}

# scan <gitleaks args...>: one gitleaks run; notes a leak or a failure, and shows the output of either. This run alone
# decides which it is; a leak is then looked up by list_leaks.
scan() {
  local out rc plain leak=0
  out="$("$gl" "$@" 2>&1)"; rc=$?
  # shellcheck disable=SC2001  # a pattern of any length, which ${out//} can't match
  plain="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")"
  if [ "$rc" -eq 1 ] && grep -q 'leaks found: [0-9]' <<<"$plain"; then
    leaked=1 leak=1
  elif [ "$rc" -ne 0 ]; then
    failed="gitleaks failed (exit $rc)"
  elif grep -Eq '^([^ ]+ )?ERR ' <<<"$plain"; then
    # gitleaks logs a failed git as an error, then says "no leaks found" and exits 0
    failed="git failed inside gitleaks"
  else
    return 0
  fi
  printf '%s\n' "$out"
  [ "$leak" -eq 0 ] || list_leaks "$@"
}
didnt_run() { echo "secret scan: the scan didn't run: $1"; exit 2; }

# gitleaks and the git it starts look only at the current folder: scan from the top
{ top="$(git rev-parse --show-toplevel 2>/dev/null)" && cd "$top"; } || didnt_run "no git work tree here"

# Attributes are read from the empty tree instead of .gitattributes, so none apply. Its id depends on the repo's hash
# (SHA-1 or SHA-256); git knows that tree without storing it. Needs git 2.41: an older one ignores the variable.
{ GIT_ATTR_SOURCE="$(git hash-object -t tree --stdin </dev/null 2>/dev/null)" && [ -n "$GIT_ATTR_SOURCE" ]; } ||
  didnt_run "git hash-object failed"
export GIT_ATTR_SOURCE

if [ "$1" = staged ]; then
  scan git --pre-commit --staged --redact
else
  for sha in "$2" "$3"; do
    git rev-parse -q --verify --end-of-options "$sha^{commit}" >/dev/null 2>&1 ||
      didnt_run "commit $sha is not in this checkout"
  done
  # --remerge-diff shows what a merge commit itself changed, not what it brought in
  scan git --redact --log-opts="--remerge-diff $2..$3"
  # git skips --remerge-diff for merges with three or more parents: those are diffed against each parent
  octopus="$(git rev-list --min-parents=3 "$2..$3")" || didnt_run "git rev-list failed"
  [ -z "$octopus" ] || scan git --redact --log-opts="-m --min-parents=3 $2..$3"
fi

if [ "$leaked" -eq 1 ]; then
  # In a subshell: a bash error in it would otherwise skip the exit 1, and the leak would pass
  (show_leaks) || echo "secret scan: the files couldn't be listed"
  echo "secret scan: leaks found (redacted above)"
  exit 1
fi
[ -z "$failed" ] || didnt_run "$failed"
exit 0
