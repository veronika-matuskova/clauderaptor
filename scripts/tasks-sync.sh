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
# committed or pushed: "tasks-sync: secret scan: <reason>". The changes stay staged. (The queue state's copy, below,
# is left out instead.)
# Backups: two steps run before the commit. A failed one doesn't stop the sync, but the run ends as failed, with
# "queue state backup failed: <error>" or "stats db backup failed: <error>" (joined with "; ", after a failure of the
# sync itself).
#   - The PR queue's state, ${XDG_STATE_HOME:-~/.local/state}/pr-queue/, is copied into state/pr-queue/ of <dir> and
#     committed with the rest; nothing is deleted there. Left out: *.lock files, and everything in repos/<repo>/ but
#     results.log, done/ and failed/. When the scan passes only without this copy, the rest is committed without it.
#   - The stats app's db (stats_db in the settings file of scripts/insights.sh) is copied, checked, gzipped and
#     uploaded as stats-<YYYY-MM-DD>.db.gz to the GitHub release state-backup of the repo the sync pushes to. The 7
#     newest are kept. The step is stopped after $TASKS_SYNC_BACKUP_TIMEOUT seconds (300). It needs python3 and gh.
#     Replacing a file deletes it first, so the copy is uploaded as new-stats-<YYYY-MM-DD>-<time>.db.gz before that. This
#     one is removed after the upload of the day's file. After a failed one it stays: it may be the day's only copy.
#   A step with nothing to back up (no queue folder, no settings file, no stats_db in it, no db, a remote that isn't on
#   github.com) prints one line saying so, and isn't a failure.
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
BACKUP_FAILED=""   # the failed backup steps' reasons, joined with "; "
# die <reason>: the backup steps' reasons follow it; an empty <reason> reports only those
die() {
  local reason="$*"
  if [ -n "$BACKUP_FAILED" ]; then reason="${reason:+$reason; }$BACKUP_FAILED"; fi
  echo "tasks-sync: $reason" >&2
  if [ "${mode:-}" = run ]; then write_status "failed $(date -Iseconds): $reason"; fi
  exit 1
}
# backup_failed <step> <error>: notes a failed backup step; the sync goes on
backup_failed() { BACKUP_FAILED="${BACKUP_FAILED:+$BACKUP_FAILED; }$1 backup failed: $(oneline "$2")"; }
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
# commits unscanned). A refusal returns 1 with its reason in SCAN: only the hook's last line, not gitleaks' output.
scan_staged() {
  local hook out
  hook="$(dirname "$SELF_DIR")/.githooks/private/pre-commit"
  [ -f "$hook" ] || die "secret scan: no $hook; nothing committed"
  out="$(cd "$DIR" && bash "$hook" 2>&1)" && return 0
  SCAN="secret scan: ${out##*$'\n'}"
  return 1
}

QUEUE_COPY=state/pr-queue   # in the synced folder
# backup_queue: copies the PR queue's state into $QUEUE_COPY, over the last copy; deletes nothing there
backup_queue() {
  local src="${XDG_STATE_HOME:-$HOME/.local/state}/pr-queue" out
  [ -d "$src" ] || { echo "tasks-sync: queue state not backed up: no folder $src"; return; }
  out="$(
    exec 2>&1
    export LC_ALL=C
    mkdir -p "$DIR/$QUEUE_COPY" && cd "$src" || exit 1
    files=(.)
    for f in repos/*/results.log repos/*/done repos/*/failed; do [ ! -e "$f" ] || files+=("$f"); done
    # The first pattern leaves out ./repos, but not the names added above. The queue may be running: tar's exit 1
    # (a file changed or went away meanwhile) is no failure.
    tar -c -f - --warning=no-file-changed --warning=no-file-removed --warning=no-file-ignored \
      --anchored --exclude=./repos --no-anchored --exclude='*.lock' -- "${files[@]}" |
      tar -x -f - -C "$DIR/$QUEUE_COPY"
    rc=("${PIPESTATUS[@]}")
    [ "${rc[0]}" -le 1 ] && [ "${rc[1]}" -eq 0 ]
  )" || backup_failed "queue state" "${out%%$'\n'*}"
}

# stats_step <settings file> <folder> <branch> <temp folder>: uploads today's copy of the stats db, then deletes the
# old ones. Prints one line: what it did or why it was skipped (exit 0), or the error (exit 1). backup_stats runs it in
# a bash of its own, under a time limit.
# shellcheck disable=SC2329  # run by backup_stats
stats_step() {
  local conf="$1" dir="$2" branch="$3" tmp="$4" skip="tasks-sync: stats db not backed up:" tag=state-backup
  local db remote url repo file new out list days last names name day
  [ -f "$conf" ] || { echo "$skip no settings file $conf"; exit 0; }
  # shellcheck source=/dev/null  # a config file, of Bash syntax
  db="$(unset stats_db; . "$conf" >/dev/null 2>&1 || exit 1; printf '%s' "${stats_db:-}")" ||
    { echo "can't read $conf"; exit 1; }
  [ -n "$db" ] || { echo "$skip no stats_db in $conf"; exit 0; }
  [ -f "$db" ] || { echo "$skip no file $db"; exit 0; }
  # The URL as configured (git remote get-url would apply insteadOf). Not printed: it may hold a token.
  remote="$(git -C "$dir" config "branch.$branch.remote")"
  url="$(git -C "$dir" config "remote.$remote.url")"
  [[ "$url" =~ ^(https://([^/@]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/?$ ]] ||
    { echo "$skip the upstream remote $remote is not on github.com"; exit 0; }
  repo="${BASH_REMATCH[3]%.git}"
  command -v gh >/dev/null || { echo "gh not found"; exit 1; }

  file="stats-$(date +%F).db.gz"
  new="new-${file%.db.gz}-$(date +%H%M%S%N).db.gz"   # a name of its own in each run: never replaces an earlier one
  python3 -I -c '
import gzip, os, shutil, sqlite3, sys
from urllib.parse import quote
db, copy, packed = sys.argv[1:]
try:
    source = sqlite3.connect("file://" + quote(os.fsencode(os.path.abspath(db))) + "?mode=ro", uri=True)
    target = sqlite3.connect(copy)
    source.backup(target)
    check = target.execute("PRAGMA integrity_check").fetchone()[0]
    if check != "ok":
        sys.exit("integrity_check: " + check)
    # SQLite takes a file cut to 0 bytes for a good db
    if not target.execute("SELECT count(*) FROM sqlite_master").fetchone()[0]:
        sys.exit("the db is empty")
    target.close()
    with open(copy, "rb") as f, gzip.open(packed, "wb") as g:
        shutil.copyfileobj(f, g)
except (sqlite3.Error, OSError) as e:
    sys.exit(str(e))
' "$db" "$tmp/copy.db" "$tmp/$new" 2>&1 || exit 1

  if ! out="$(gh release view "$tag" --repo "$repo" 2>&1)"; then
    [[ "$out" == *"release not found"* ]] || { echo "gh release view: $out"; exit 1; }
    out="$(gh release create "$tag" --repo "$repo" --title "State backup" \
      --notes "Daily copies of the stats db, made by tasks-sync.sh" 2>&1)" || { echo "gh release create: $out"; exit 1; }
  fi
  out="$(gh release upload "$tag" "$tmp/$new" --repo "$repo" 2>&1)" || { echo "gh release upload: $out"; exit 1; }
  # --clobber deletes the day's earlier copy before it uploads: if this fails, $new is the good copy
  out="$(mv "$tmp/$new" "$tmp/$file" 2>&1)" || { echo "$out"; exit 1; }
  out="$(gh release upload "$tag" "$tmp/$file" --clobber --repo "$repo" 2>&1)" ||
    { echo "gh release upload: $out"; exit 1; }
  # Only after today's upload: failing uploads never use up the old copies
  list="$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets[] | "\(.state) \(.name)"' 2>&1)" ||
    { echo "gh release view: $list"; exit 1; }
  # The days with a good copy, newest first, and the last one kept. A failed upload can leave an empty asset, whose state
  # isn't "uploaded": it doesn't count.
  days="$(sed -nE 's/^uploaded stats-([0-9]{4}-[0-9]{2}-[0-9]{2})\.db\.gz$/\1/p' <<< "$list" | LC_ALL=C sort -r)"
  last="$(sed -n 7p <<< "$days")"
  names="$(sed -nE 's/^[^ ]+ ((new-stats-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]+|stats-[0-9]{4}-[0-9]{2}-[0-9]{2})\.db\.gz)$/\1/p' <<< "$list" |
    LC_ALL=C sort -r)"
  for name in $names; do
    day="${name#*stats-}"; day="${day:0:10}"
    # Deleted: what is older than the 7 newest, and a new-stats file whose day has its good copy
    [[ "$day" < "$last" ]] || { [[ "$name" == new-* ]] && grep -qxF "$day" <<< "$days"; } || continue
    out="$(gh release delete-asset "$tag" "$name" --yes --repo "$repo" 2>&1)" ||
      { echo "gh release delete-asset $name: $out"; exit 1; }
  done
  echo "tasks-sync: uploaded $file to the release $tag of $repo"
}

# backup_stats: runs stats_step for at most TASKS_SYNC_BACKUP_TIMEOUT seconds, so that a hanging gh or a locked db can't
# use up the unit's 10 minutes
STATS_TMP=""
backup_stats() {
  local limit="${TASKS_SYNC_BACKUP_TIMEOUT:-300}" out rc
  local conf="${INSIGHTS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/clauderaptor/insights.conf}"
  # 0 would mean no limit to timeout
  [[ "$limit" =~ ^[1-9][0-9]*$ ]] ||
    { backup_failed "stats db" "TASKS_SYNC_BACKUP_TIMEOUT must be a positive whole number, not '$limit'"; return; }
  trap 'rm -rf "$STATS_TMP"' EXIT
  STATS_TMP="$(mktemp -d 2>&1)" || { out="$STATS_TMP"; STATS_TMP=""; backup_failed "stats db" "$out"; return; }
  # TERM goes to the whole process group. No -k: a gh that ignores TERM isn't waited for, as this bash dies of it.
  out="$(export -f stats_step
    timeout "$limit" bash -c 'stats_step "$@"' _ "$conf" "$DIR" "$BRANCH" "$STATS_TMP" 2>&1 </dev/null)"; rc=$?
  rm -rf "$STATS_TMP"
  case "$rc" in
    0) echo "$out" ;;
    124) backup_failed "stats db" "timed out after $limit seconds" ;;
    *) backup_failed "stats db" "$out" ;;
  esac
}

do_sync() {
  check_dir
  backup_queue
  backup_stats
  local out n ahead remote merge branch="$BRANCH" upstream="$UPSTREAM"
  out="$(git -C "$DIR" add -A 2>&1)" || die "add failed: $(oneline "$out")"
  n="$(git -C "$DIR" diff --cached --name-only | wc -l)"
  if [ "$n" -gt 0 ] && ! scan_staged; then
    # Is it only the queue's copy? Then the rest goes out without it.
    local refused="$SCAN"
    if git -C "$DIR" diff --cached --quiet -- "$QUEUE_COPY"; then die "$refused"; fi
    out="$(git -C "$DIR" reset -q -- "$QUEUE_COPY" 2>&1)" || die "$refused; reset failed: $(oneline "$out")"
    n="$(git -C "$DIR" diff --cached --name-only | wc -l)"
    if [ "$n" -gt 0 ]; then scan_staged || die "$SCAN"; fi
    backup_failed "queue state" "$refused"
  fi
  if [ "$n" -gt 0 ]; then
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
  if [ -n "$BACKUP_FAILED" ]; then die; fi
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
