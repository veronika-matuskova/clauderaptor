#!/usr/bin/env bash
# The gitleaks secret scan, shared by the pre-commit hooks (.githooks/) and CI. It scans the repo it is called in.
#
#   secret-scan.sh staged                  the staged changes
#   secret-scan.sh commits <base> <head>   the commits in <base>..<head>, merge commits included
#
# gitleaks (pinned by scripts/setup/install-gitleaks.sh) is looked up on PATH, then in ~/.local/bin. Exit codes:
# 0 clean (no output), 1 leaks, 2 the scan didn't run (wrong arguments included), 3 gitleaks not found. A non-zero
# exit prints gitleaks' output, then one last line that starts "secret scan: ".

case "${1-}:$#" in
  staged:1 | commits:3) ;;
  *) echo "secret scan: usage: secret-scan.sh staged | secret-scan.sh commits <base> <head>"; exit 2 ;;
esac
gl="$(command -v gitleaks || true)"
[ -n "$gl" ] || { [ -x "${HOME-}/.local/bin/gitleaks" ] && gl="$HOME/.local/bin/gitleaks"; }
[ -n "$gl" ] || { echo "secret scan: the scan didn't run: gitleaks not found"; exit 3; }

# Colour set to always hides every added line from gitleaks. Appended to GIT_CONFIG_PARAMETERS, which is where
# `git -c` puts its settings, so this also beats those (GIT_CONFIG_COUNT would lose to them). No config is written.
export GIT_CONFIG_PARAMETERS="${GIT_CONFIG_PARAMETERS:+$GIT_CONFIG_PARAMETERS }'color.ui=false' 'color.diff=false'"

leaked=0
failed=""
# scan <gitleaks args...>: one gitleaks run; notes a leak or a failure, and shows the output of either
scan() {
  local out rc plain
  out="$("$gl" "$@" 2>&1)"; rc=$?
  # shellcheck disable=SC2001  # a pattern of any length, which ${out//} can't match
  plain="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$out")"
  if [ "$rc" -eq 1 ] && grep -q 'leaks found: [0-9]' <<<"$plain"; then
    leaked=1
  elif [ "$rc" -ne 0 ]; then
    failed="gitleaks failed (exit $rc)"
  elif grep -Eq '^([^ ]+ )?ERR ' <<<"$plain"; then
    # gitleaks logs a failed git as an error, then says "no leaks found" and exits 0
    failed="git failed inside gitleaks"
  else
    return 0
  fi
  printf '%s\n' "$out"
}
didnt_run() { echo "secret scan: the scan didn't run: $1"; exit 2; }

# gitleaks and the git it starts look only at the current folder: scan from the top
{ top="$(git rev-parse --show-toplevel 2>/dev/null)" && cd "$top"; } || didnt_run "no git work tree here"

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

[ "$leaked" -eq 0 ] || { echo "secret scan: leaks found (redacted above)"; exit 1; }
[ -z "$failed" ] || didnt_run "$failed"
exit 0
