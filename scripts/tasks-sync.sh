#!/usr/bin/env bash
# tasks-sync.sh: commit everything changed in the private repo (tasks/ and kb/) and push it (a daily backup).
#
# Usage:
#   scripts/tasks-sync.sh [<dir>]             sync <dir>: git add -A, commit "sync: <YYYY-MM-DD>" if
#                                             anything is staged (after a secret scan), push if HEAD is ahead
#                                             of its upstream
#   scripts/tasks-sync.sh --install [<dir>]   write and enable the user units clauderaptor-tasks-sync.service
#                                             and .timer (daily, catches up after the machine was off) in
#                                             ${XDG_CONFIG_HOME:-~/.config}/systemd/user/; safe to re-run
#   scripts/tasks-sync.sh --uninstall         disable the timer, remove both unit files and the status file
#   scripts/tasks-sync.sh -h | --help         this text
#
# <dir> defaults to the private/ folder of the checkout this script is in: the private repo, with tasks/ and kb/
# in it (tasks and kb at the top are links into it). It must be the top of its own git repo, with an upstream on
# the current branch. It is refused (nothing committed) when it is not its own repo, a checkout or worktree of the
# repo this script is in, or a clone of it (same remote URL).
# Secret scan: before the commit, .githooks/private/pre-commit (from this script's checkout) scans the staged changes
# with gitleaks. A leak, a missing gitleaks, a failed scan or a missing hook file stops the run with nothing
# committed or pushed: "tasks-sync: secret scan: <reason>". The changes stay staged.
# Output: "tasks-sync: committed <n> file(s) as sync: <date>" or "nothing to commit", then
# "pushed <k> commit(s) to <upstream>" or "nothing to push". A failure prints one "tasks-sync: <reason>" line
# on stderr; run by the timer, it shows in: journalctl --user -u clauderaptor-tasks-sync.
# Status file: each sync run replaces ${XDG_STATE_HOME:-~/.local/state}/clauderaptor-tasks/sync-status with one
# line: "ok <time>" or "failed <time>: <reason>". claude/statusline.py shows a red "tasks sync failed" (until a
# run succeeds) or "tasks sync stale" (last good run over 72 hours ago) at the end of line 3, and a new Claude
# Code session shows a one-line warning with the reason (the SessionStart hook, added by scripts/setup/install.sh).
# Exit codes: 0 success, 1 failure, 2 unknown argument.
# Setup and troubleshooting: README.md, "Back up tasks/ and kb/ to a private repo".
set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "$SELF")"
UNIT=clauderaptor-tasks-sync

STATUS_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/clauderaptor-tasks/sync-status"
# write_status <line>: replaces the status file (a sync run only); if it can't, says so and goes on
write_status() {
  { mkdir -p "$(dirname "$STATUS_FILE")" && printf '%s\n' "$1" > "$STATUS_FILE"; } 2>/dev/null ||
    echo "tasks-sync: cannot write $STATUS_FILE" >&2
}
die() {
  echo "tasks-sync: $*" >&2
  if [ "${mode:-}" = run ]; then write_status "failed $(date -Iseconds): $*"; fi
  exit 1
}
oneline() { local s="${1//$'\n'/ }"; echo "${s%"${s##*[![:space:]]}"}"; }

mode=run dir="" have_dir=0
for arg in "$@"; do
  case "$arg" in
    -h|--help) sed -n '2,/^set -uo/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    --install) mode=install ;;
    --uninstall) mode=uninstall ;;
    -*) echo "tasks-sync: unknown argument: $arg" >&2; exit 2 ;;
    *) if [ "$have_dir" = 1 ] || [ "$mode" = uninstall ]; then echo "tasks-sync: unknown argument: $arg" >&2; exit 2; fi
       dir="$arg"; have_dir=1 ;;
  esac
done
if [ "$mode" = uninstall ] && [ "$have_dir" = 1 ]; then echo "tasks-sync: unknown argument: $dir" >&2; exit 2; fi
[ "$have_dir" = 1 ] || dir="$SELF_DIR/../private"

UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE="$UNIT_DIR/$UNIT.service"
TIMER="$UNIT_DIR/$UNIT.timer"

# unit_arg <s> [prog]: s as one quoted ExecStart argument (systemd quoting: \ and " escaped, % as %%, $ as $$;
# not $ in the program path, where systemd expands nothing and "$$" would be part of the name)
unit_arg() {
  local a="$1"
  a="${a//\\/\\\\}"; a="${a//\"/\\\"}"; a="${a//%/%%}"
  [ "${2:-}" = prog ] || a="${a//\$/\$\$}"
  printf '"%s"' "$a"
}

sysctl_user() {
  local out
  out="$(systemctl --user "$@" 2>&1)" || die "systemctl --user $* failed: $(oneline "$out")"
}

# check_dir: refuse a folder that is not safe to commit and push; sets DIR (absolute path), BRANCH and UPSTREAM.
check_dir() {
  [ -d "$dir" ] || die "no folder $dir"
  DIR="$(cd "$dir" && pwd -P)"
  local top
  top="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" && top="$(readlink -f "$top")" || top=""
  [ "$top" = "$DIR" ] || die "$dir is not the top of its own git repo; nothing committed"
  # The repo this script is in (skipped when the script is not in a git repo)
  if git -C "$SELF_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    local mine theirs url murl
    mine="$(readlink -f "$(git -C "$SELF_DIR" rev-parse --path-format=absolute --git-common-dir)")"
    theirs="$(readlink -f "$(git -C "$DIR" rev-parse --path-format=absolute --git-common-dir)")"
    [ "$mine" != "$theirs" ] || die "$dir is a checkout of the repo this script is in; nothing committed"
    while read -r url; do
      while read -r murl; do
        [ "$url" != "$murl" ] || die "$dir is a clone of the repo this script is in (remote $url); nothing committed"
      done < <(git -C "$SELF_DIR" config --get-regexp '^remote\..*\.url$' | cut -d' ' -f2-)
    done < <(git -C "$DIR" config --get-regexp '^remote\..*\.url$' | cut -d' ' -f2-)
  fi
  # The branch needs an upstream, before anything is staged or installed
  BRANCH="$(git -C "$DIR" symbolic-ref --short -q HEAD || echo HEAD)"
  UPSTREAM="$(git -C "$DIR" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || {
    local remote
    remote="$(git -C "$DIR" remote | head -1)"
    die "$BRANCH has no upstream: run git -C $dir push -u ${remote:-origin} $BRANCH once; nothing committed"
  }
}

# scan_staged: runs the private repo's secret scan on what is staged, also when that repo has no hook set (git then
# commits unscanned). The status file and journal get only the hook's last line, not gitleaks' output.
scan_staged() {
  local hook out
  hook="$(dirname "$SELF_DIR")/.githooks/private/pre-commit"
  [ -f "$hook" ] || die "secret scan: no $hook; nothing committed"
  out="$(cd "$DIR" && bash "$hook" 2>&1)" || die "secret scan: ${out##*$'\n'}"
}

do_sync() {
  check_dir
  local out n ahead remote merge branch="$BRANCH" upstream="$UPSTREAM"
  out="$(git -C "$DIR" add -A 2>&1)" || die "add failed: $(oneline "$out")"
  n="$(git -C "$DIR" diff --cached --name-only | wc -l)"
  if [ "$n" -gt 0 ]; then
    scan_staged
    out="$(git -C "$DIR" commit -q -m "sync: $(date +%F)" 2>&1)" || die "commit failed: $(oneline "$out")"
    echo "tasks-sync: committed $n file(s) as sync: $(date +%F)"
  else
    echo "tasks-sync: nothing to commit"
  fi
  ahead="$(git -C "$DIR" rev-list --count '@{u}..HEAD')"
  if [ "$ahead" -gt 0 ]; then
    remote="$(git -C "$DIR" config "branch.$branch.remote")"
    merge="$(git -C "$DIR" config "branch.$branch.merge")"
    out="$(git -C "$DIR" push "$remote" "HEAD:$merge" 2>&1)" ||
      die "push failed: $(oneline "$out"); the commit stays and goes out on the next run"
    echo "tasks-sync: pushed $ahead commit(s) to $upstream"
  else
    echo "tasks-sync: nothing to push"
  fi
}

do_install() {
  check_dir
  mkdir -p "$UNIT_DIR" 2>/dev/null || die "cannot create $UNIT_DIR"
  cat > "$SERVICE" <<UNITEOF
[Unit]
Description=Commit and push the private tasks repo

[Service]
Type=oneshot
ExecStart=$(unit_arg "$SELF" prog) $(unit_arg "$DIR")
TimeoutStartSec=10min
UNITEOF
  cat > "$TIMER" <<UNITEOF
[Unit]
Description=Daily commit and push of the private tasks repo

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
UNITEOF
  sysctl_user daemon-reload
  sysctl_user enable --now "$UNIT.timer"
  echo "wrote: $SERVICE"
  echo "wrote: $TIMER"
  echo "A failed sync shows in: journalctl --user -u $UNIT"
}

do_uninstall() {
  if [ -e "$STATUS_FILE" ]; then rm -f "$STATUS_FILE" && echo "removed: $STATUS_FILE"; fi
  if [ ! -e "$SERVICE" ] && [ ! -e "$TIMER" ]; then echo "not installed"; return; fi
  # disable --now on a unit file that is gone fails in systemd
  if [ -e "$TIMER" ]; then sysctl_user disable --now "$UNIT.timer"; fi
  local f
  for f in "$SERVICE" "$TIMER"; do
    if [ -e "$f" ]; then rm -f "$f" && echo "removed: $f"; fi
  done
  sysctl_user daemon-reload
}

case "$mode" in
  run) do_sync; write_status "ok $(date -Iseconds)" ;;
  install) do_install ;;
  uninstall) do_uninstall ;;
esac
