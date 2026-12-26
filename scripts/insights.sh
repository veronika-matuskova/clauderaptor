#!/usr/bin/env bash
# insights.sh: one review of how the user works with AI, by hand or weekly by a timer, saved in the private
# repo's insights/ folder.
#
# Usage:
#   scripts/insights.sh [--scheduled] [<private dir>]
#                                         refresh the stats, build the digest (insights-digest.py), run one
#                                         read-only, offline claude -p session on it ($5 limit) and save its
#                                         answer as <private dir>/insights/<date>.md (-2, -3, ... on the same day)
#                                         --scheduled (the timer's runs): skipped when the newest saved
#                                         review ends less than 3 days ago
#   scripts/insights.sh --install [<private dir>]
#                                         check what a run needs, then write and enable the user units
#                                         clauderaptor-insights.service and .timer (Mondays 06:00, catches up
#                                         after the machine was off) in
#                                         ${XDG_CONFIG_HOME:-~/.config}/systemd/user/; safe to re-run
#   scripts/insights.sh --uninstall       disable the timer, remove both unit files, the status file and the
#                                         timer's stamp (${XDG_DATA_HOME:-~/.local/share}/systemd/timers/)
#   scripts/insights.sh --print-settings  print the session's settings JSON (sandbox and denied reads)
#   scripts/insights.sh -h | --help       this text
#
# <private dir> defaults to the private/ folder of the checkout this script is in. It must be the top of its own
# git repo, and not a checkout or worktree of the repo this script is in. Nothing is committed there.
# Settings: ${XDG_CONFIG_HOME:-~/.config}/clauderaptor/insights.conf ($INSIGHTS_CONFIG: another file), Bash
# syntax, with stats_ingest (the stats app's Python script) and stats_db (its db). The model and effort are
# insights_model and insights_effort in scripts/queue/review.conf ($REVIEW_CONFIG: another file). The session is
# stopped after $INSIGHTS_TIMEOUT seconds (1800). It needs claude, bwrap and socat.
# Tracked changes: <private dir>/insights/tracked-changes.json, a private list (README.md has its fields). With
# one, the prompt names it and the ids that need a row of values. A list it can't use fails the run before anything
# is spent; a missing or malformed row in the answer only warns, and the review is saved.
# The period runs from the newest "to" in the headers of the saved reviews (none: 14 days before its end) to now.
# A failure saves nothing and prints one "insights: <reason>" line on stderr; run by the timer, it shows in:
# journalctl --user -u clauderaptor-insights. A stop (Ctrl-C, kill) is such a failure; one that comes while the
# review is being saved is ignored.
# Status file: each review run replaces ${XDG_STATE_HOME:-~/.local/state}/clauderaptor/insights-status with one
# line: "ok <time>" or "failed <time>: <reason>" (not a skipped run, or one refused because another is going).
# claude/statusline.py shows a red "insights failed" (until a run succeeds) or "insights stale" (last good run
# over 9 days ago) at the end of line 3, and a new Claude Code session shows a warning with the reason.
# A session woken up again after its report saves the latest earlier answer that has every section ("earlier_results",
# Claude Code 2.1.353+).
# Exit codes: 0 saved, 1 nothing saved, 2 bad arguments. 0 also after --install, --uninstall and a skipped run.
# More: README.md, "Insights run".
set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
HERE="$(dirname "$SELF")"
ROOT="$(dirname "$HERE")"

UNIT=clauderaptor-insights
state="${XDG_STATE_HOME:-$HOME/.local/state}"
STATUS_FILE="$state/clauderaptor/insights-status"
# oneline <text>: without line breaks and trailing space (a command's output)
oneline() { local s="${1//[$'\n\r']/ }"; echo "${s%"${s##*[![:space:]]}"}"; }
# write_status <line>: replaces the status file; if it can't, says so and goes on
write_status() {
  { mkdir -p "$(dirname "$STATUS_FILE")" && printf '%s\n' "$1" > "$STATUS_FILE"; } 2>/dev/null ||
    echo "insights: cannot write $STATUS_FILE" >&2
}
# die <reason>: a review run records it in the status file
die() {
  local reason="$*"
  reason="${reason//[$'\n\r']/ }"   # one line
  echo "insights: $reason" >&2
  if [ "${mode:-}" = run ]; then write_status "failed $(date -Iseconds): $reason"; fi
  exit 1
}
usage_die() { echo "insights: $*" >&2; exit 2; }
# last_line <file>: its last line that isn't blank
last_line() { LC_ALL=C grep -v '^[[:space:]]*$' "$1" | tail -1; }

# A pattern starting with ~/: on Linux one starting with **/ blocks nothing for Bash.
SETTINGS='{"sandbox": {"enabled": true, "failIfUnavailable": true, "allowUnsandboxedCommands": false,
  "network": {"allowedDomains": [], "strictAllowlist": true, "allowAllUnixSockets": false},
  "filesystem": {"denyRead": ["~/.ssh", "~/.claude/.credentials.json", "~/**/.env", "~/**/.env.*"]}},
  "permissions": {"deny": ["Read(~/.ssh/**)", "Read(~/.claude/.credentials.json)", "Read(~/**/.env)",
  "Read(~/**/.env.*)"]}}'

mode=run dir="$ROOT/private" have_dir=0 scheduled=0
for arg in "$@"; do
  case "$arg" in
    -h|--help) sed -n '2,/^set -uo/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    --scheduled) scheduled=1 ;;
    --print-settings|--install|--uninstall)
      [ "$mode" = run ] || [ "$mode" = "${arg#--}" ] || usage_die "unknown argument: $arg"
      mode="${arg#--}" ;;
    -*) usage_die "unknown argument: $arg" ;;
    *) [ "$have_dir" = 0 ] || usage_die "unknown argument: $arg"
       dir="$arg"; have_dir=1 ;;
  esac
done
[ "$mode" = run ] || [ "$scheduled" = 0 ] || usage_die "unknown argument: --scheduled"
case "$mode" in
  print-settings|uninstall) [ "$have_dir" = 0 ] || usage_die "unknown argument: $dir" ;;
esac
if [ "$mode" = print-settings ]; then printf '%s\n' "$SETTINGS"; exit 0; fi

UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE="$UNIT_DIR/$UNIT.service"
TIMER="$UNIT_DIR/$UNIT.timer"
# Where systemd notes a Persistent timer's last run: left behind, a later --install could start a run at once
STAMP="${XDG_DATA_HOME:-$HOME/.local/share}/systemd/timers/stamp-$UNIT.timer"

# unit_arg <s> [prog]: s as one quoted ExecStart argument (systemd quoting: \ and " escaped, % as %%, $ as $$;
# not $ in the program path, where systemd expands nothing and "$$" would be part of the name)
unit_arg() {
  local a="$1"
  a="${a//\\/\\\\}"; a="${a//\"/\\\"}"; a="${a//%/%%}"
  [ "${2:-}" = prog ] || a="${a//\$/\$\$}"
  printf '"%s"' "$a"
}

# unit_env <name> <value>: one quoted Environment= assignment (\ and " escaped, % as %%; $ means nothing there)
unit_env() {
  local a="$2"
  a="${a//\\/\\\\}"; a="${a//\"/\\\"}"; a="${a//%/%%}"
  printf '"%s=%s"' "$1" "$a"
}

sysctl_user() {
  local out
  out="$(systemctl --user "$@" 2>&1)" || die "systemctl --user $* failed: $(oneline "$out")"
}

# do_install: after section 1's checks, which set priv and local_conf
do_install() {
  local tool found path="" conf_path
  for tool in claude bwrap socat; do
    found="$(realpath -s "$(dirname "$(command -v "$tool")")")"
    case ":$path" in
      *":$found:"*) ;;
      *) path="$path$found:" ;;
    esac
  done
  conf_path="$(realpath -s "$local_conf")"
  mkdir -p "$UNIT_DIR" 2>/dev/null || die "cannot create $UNIT_DIR"
  { cat > "$SERVICE" <<UNITEOF
[Unit]
Description=Weekly review of how you work with AI

[Service]
Type=oneshot
Environment=$(unit_env PATH "${path}/usr/local/bin:/usr/bin:/bin")
Environment=$(unit_env INSIGHTS_CONFIG "$conf_path")
ExecStart=$(unit_arg "$SELF" prog) $(unit_arg --scheduled) $(unit_arg "$priv")
TimeoutStartSec=2h
UNITEOF
  } 2>/dev/null || die "cannot write $SERVICE"
  { cat > "$TIMER" <<UNITEOF
[Unit]
Description=Weekly review of how you work with AI

[Timer]
OnCalendar=Mon *-*-* 06:00:00
Persistent=true

[Install]
WantedBy=timers.target
UNITEOF
  } 2>/dev/null || die "cannot write $TIMER"
  sysctl_user daemon-reload
  sysctl_user enable --now "$UNIT.timer"
  echo "wrote: $SERVICE"
  echo "wrote: $TIMER"
  echo "A failed review shows in: journalctl --user -u $UNIT"
}

do_uninstall() {
  if [ -e "$STATUS_FILE" ]; then rm -f "$STATUS_FILE" && echo "removed: $STATUS_FILE"; fi
  if [ ! -e "$SERVICE" ] && [ ! -e "$TIMER" ]; then rm -f "$STAMP"; echo "not installed"; return; fi
  # disable --now on a unit file that is gone fails in systemd
  if [ -e "$TIMER" ]; then sysctl_user disable --now "$UNIT.timer"; fi
  rm -f "$STAMP"
  local f
  for f in "$SERVICE" "$TIMER"; do
    if [ -e "$f" ]; then rm -f "$f" && echo "removed: $f"; fi
  done
  sysctl_user daemon-reload
}
if [ "$mode" = uninstall ]; then do_uninstall; exit 0; fi

# The tracked changes: Python that check_list and check_rows share
IFS= read -r -d '' PY_DATES <<'PY' || :
import datetime
import re
import sys

DATE = "[0-9]{4}-[0-9]{2}-[0-9]{2}"


def date(value):
    """value as a date (None: it isn't YYYY-MM-DD)"""
    if not isinstance(value, str) or not re.fullmatch(DATE, value):
        return None
    try:
        return datetime.date.fromisoformat(value)
    except ValueError:
        return None


def period(value):
    """Is value YYYY-MM-DD to YYYY-MM-DD, the start not after the end"""
    match = re.fullmatch("(%s) to (%s)" % (DATE, DATE), value) if isinstance(value, str) else None
    if not match:
        return False
    start, end = date(match.group(1)), date(match.group(2))
    return start is not None and end is not None and start <= end
PY

# Prints why the list can't be used (exit 1), else nothing for no list, else "list" and the ids that need a row.
IFS= read -r -d '' PY_LIST <<'PY' || :
import json


def fail(reason):
    print(reason)
    sys.exit(1)


def text(value):
    return isinstance(value, str) and value.strip() != ""


def matches(pattern):
    return lambda value: isinstance(value, str) and re.fullmatch(pattern, value) is not None


# A field with a dot is inside the object before it
FIELDS = (
    ("id", matches("[a-z0-9][a-z0-9-]*")),
    ("title", text), ("done", text), ("measure", text), ("count", text),
    ("review", matches(r"[^/]+\.md")),
    ("highlight", text),
    ("in_effect", date),
    ("prs", lambda v: isinstance(v, list) and all(map(matches(r"[^#\s]+#[0-9]+"), v))),
    ("task", matches("(@[0-9]+)?")),
    ("better", lambda v: v in ("lower", "higher")),
    ("before", lambda v: isinstance(v, dict)),
    ("before.value", text),
    ("before.period", period),
    ("verdict", lambda v: isinstance(v, dict)),
    ("verdict.value", lambda v: v in ("watching", "keep", "revert", "too early")),
    ("verdict.date", date),
    ("closed", lambda v: isinstance(v, bool)),
)

try:
    with open(sys.argv[1], "rb") as f:
        raw = f.read()
except FileNotFoundError:
    sys.exit(0)
except OSError as e:
    fail(e.strerror)
try:
    content = raw.decode("utf-8")
    if not content.strip():
        sys.exit(0)
    changes = json.loads(content)
except (ValueError, RecursionError):
    fail("not JSON")
if not isinstance(changes, list):
    fail("not a list")
seen, need = set(), []
for n, change in enumerate(changes, 1):
    if not isinstance(change, dict):
        fail("change %d: not an object" % n)
    for name, valid in FIELDS:
        outer, _, inner = name.rpartition(".")
        holder = change[outer] if outer else change
        if inner not in holder or not valid(holder[inner]):
            fail("change %d: no valid %s" % (n, name))
    if change["id"] in seen:
        fail("change %d: id %s is used twice" % (n, change["id"]))
    seen.add(change["id"])
    if not change["closed"] and change["verdict"]["value"] != "revert":
        need.append(change["id"])
if changes:
    print("\n".join(["list"] + need))
PY

# Warns about each problem with the rows of the saved review (argv[1]); argv[2:] are the ids that need one.
IFS= read -r -d '' PY_ROWS <<'PY' || :
COLUMNS = ("Change", "Value", "Sample", "Period", "Note")


def warn(problem):
    line = "insights: warning: tracked changes: %s\n" % " ".join(problem.split())
    sys.stderr.buffer.write(line.encode("utf-8", "replace"))


need = sys.argv[2:]
with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
    lines = f.read().splitlines()
found, inside, rows = False, False, {}
for line in lines:
    line = line.strip() if inside else line
    if line.startswith("## "):
        inside = line[3:].strip() == "Tracked changes"
        found = found or inside
    elif inside and line.startswith("|"):
        line = line[1:-1] if line.endswith("|") else line[1:]
        cells = [c.strip() for c in line.split("|")]
        if cells[0] != COLUMNS[0] and not all(re.fullmatch(":?-+:?", c) for c in cells):
            rows.setdefault(cells[0], []).append(cells)
if need and not found:
    warn('the answer has no section "## Tracked changes"')
    need = []
for change in need:
    if change not in rows:
        warn("no row for %s" % change)
        continue
    if len(rows[change]) > 1:
        warn("%s: more than one row" % change)
    for cells in rows[change]:
        if len(cells) != len(COLUMNS):
            warn("%s: expected %d cells, got %d" % (change, len(COLUMNS), len(cells)))
            continue
        for column, cell in zip(COLUMNS, cells):
            if not cell:
                warn("%s: no %s" % (change, column))
        if cells[3] and not period(cells[3]):
            warn("%s: no valid Period" % change)
for first in rows:
    if first not in sys.argv[2:]:
        warn("a row for %s, which needs none" % first)
PY

# --- 1. the tools, the settings, the prompt, the model and the private folder ---
command -v bwrap >/dev/null || die "bwrap not found: the session's sandbox needs it (sudo apt install bubblewrap)"
command -v socat >/dev/null || die "socat not found: the session's sandbox needs it (sudo apt install socat)"
command -v claude >/dev/null || die "claude not found: install Claude Code"

# config <file>: sources a settings file of Bash syntax
config() {
  local rc
  set +u
  # shellcheck source=/dev/null  # a config file
  . "$1" >/dev/null 2>&1; rc=$?
  set -u
  [ "$rc" -eq 0 ] || die "can't read $1"
}

local_conf="${INSIGHTS_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/clauderaptor/insights.conf}"
[ -f "$local_conf" ] || die "no settings file $local_conf: create it with stats_ingest=<the stats app's Python \
script> and stats_db=<its db>"
unset stats_ingest stats_db   # only the file's values count
config "$local_conf"
[ -n "${stats_ingest:-}" ] || die "no stats_ingest in $local_conf: set it to the stats app's Python script"
[ -n "${stats_db:-}" ] || die "no stats_db in $local_conf: set it to the stats app's db"
[ -f "$stats_ingest" ] || die "no file $stats_ingest: set stats_ingest in $local_conf to the stats app's Python script"

[ -f "$HERE/insights.md" ] || die "missing $HERE/insights.md"

conf="${REVIEW_CONFIG:-$HERE/queue/review.conf}"
[ -f "$conf" ] || die "missing $conf"
unset insights_model insights_effort
config "$conf"
model="${insights_model:-}"; effort="${insights_effort:-}"
[ -n "$model" ] || die "no insights_model in $conf"
case "$effort" in
  low|medium|high|xhigh|max) ;;
  *) die "insights_effort in $conf must be low, medium, high, xhigh or max, not '$effort'" ;;
esac

[ -d "$dir" ] || die "no folder $dir"
priv="$(cd "$dir" && pwd -P)" || die "can't enter $dir"
top="$(git -C "$priv" rev-parse --show-toplevel 2>/dev/null)" && top="$(readlink -f "$top")" || top=""
[ "$top" = "$priv" ] || die "$dir is not the top of its own git repo"
# The repo this script is in (skipped when the script is not in a git repo)
if git -C "$HERE" rev-parse --git-dir >/dev/null 2>&1; then
  mine="$(readlink -f "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")"
  theirs="$(readlink -f "$(git -C "$priv" rev-parse --path-format=absolute --git-common-dir)")"
  [ "$mine" != "$theirs" ] || die "$dir is a checkout of the repo this script is in"
fi
reviews="$priv/insights"
if [ -e "$reviews" ] && [ ! -d "$reviews" ]; then die "$reviews is not a folder"; fi

if [ "$mode" = install ]; then do_install; exit 0; fi

# --- 2. the lock ---
lock="$state/clauderaptor/insights.lock"
if ! mkdir -p "$(dirname "$lock")" 2>/dev/null || ! { exec 9>"$lock"; } 2>/dev/null; then
  die "can't open the lock $lock"
fi
# not die: the run that is going writes the status
flock -n 9 || { echo "insights: another run is going (lock $lock)" >&2; exit 1; }

# --- 3. the period: its end is taken before the refresh ---
FORMAT=+%Y-%m-%dT%H:%M:%SZ
now="$(date +%s)"
until="$(date -u -d "@$now" "$FORMAT")"
today="$(date -d "@$now" +%F)"
from=""; from_file=""; earlier=()
for f in "$reviews"/*.md; do
  [ -f "$f" ] || continue
  earlier+=("$f")
  # "to=<value>" when the file starts with a --- block that has a "to:" line
  t="$(LC_ALL=C awk 'NR == 1 { if ($0 !~ /^---[ \t\r]*$/) exit; next }
    /^---[ \t\r]*$/ { if (found) print "to=" v; exit }
    /^to:/ { v = substr($0, 4); gsub(/^[ \t]+|[ \t\r]+$/, "", v); found = 1 }' "$f")"
  [ -n "$t" ] || continue
  t="${t#to=}"
  if ! [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
     [ "$(date -u -d "$t" "$FORMAT" 2>/dev/null)" != "$t" ]; then
    echo "insights: warning: $f: its to is not a UTC time as YYYY-MM-DDTHH:MM:SSZ, skipped: $t" >&2
    continue
  fi
  if [[ "$t" > "$from" ]]; then from="$t"; from_file="$f"; fi
done
# A catch-up run right after a run by hand would cover next to nothing
if [ "$scheduled" = 1 ] && [ -n "$from" ] && [[ "$from" < "$until" ]] &&
   [ $((now - $(date -u -d "$from" +%s))) -lt $((3 * 86400)) ]; then
  echo "insights: skipped: the newest review ends $from, less than 3 days ago"
  exit 0
fi
# A stop from here on is a failed run (not before the skip: a skipped run leaves the status). Bash runs the
# trap once the command in the foreground has ended.
trap 'die "stopped; nothing saved"' INT TERM HUP
if [ -z "$from" ]; then
  from="$(date -u -d "@$((now - 14 * 86400))" "$FORMAT")"
elif [[ ! "$from" < "$until" ]]; then
  die "the newest to, $from in $from_file, is not before now ($until): fix that header"
fi

# The session runs in $scratch/session; $scratch/own is outside what its sandbox may write.
scratch=""
trap '[ -z "$scratch" ] || rm -rf "$scratch"' EXIT
scratch="$(mktemp -d)" || die "can't create a temp folder"
mkdir "$scratch/session" "$scratch/own" || die "can't create a temp folder"
own="$scratch/own"

# tracked: the list's path when there is one; need: the ids that need a row, in list order
tracked="" need=()
check_list() {
  local path="$reviews/tracked-changes.json" out
  out="$(python3 -I -c "$PY_DATES$PY_LIST" "$path")" || die "can't use $path: $out"
  [ -n "$out" ] || return 0
  tracked="$path"
  mapfile -t need <<<"$out"
  need=("${need[@]:1}")
}
# check_rows <saved review>: warnings only, the review is saved and the run stays good
check_rows() {
  [ -n "$tracked" ] || return 0
  python3 -I -c "$PY_DATES$PY_ROWS" "$1" "${need[@]}"
}
check_list

# --- 4. refresh the stats, 5. build the digest ---
python3 "$stats_ingest" ingest --db "$stats_db" >"$own/ingest" 2>&1 ||
  die "the stats refresh failed (exit $?): $(last_line "$own/ingest")"
python3 "$HERE/insights-digest.py" --db "$stats_db" --since "$from" --until "$until" --out "$scratch/session" \
  >/dev/null 2>"$own/digest" || die "the digest failed (exit $?): $(last_line "$own/digest")"
cat "$own/digest" >&2   # its warnings

# --- 6. the session ---
claude_dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
queue="${PR_QUEUE_DIR:-$state/pr-queue}"
material() {
  echo "Review how the user works with AI, following the instructions after this list."
  echo
  echo "## Material"
  echo "- Period: $from (included) to $until (excluded), UTC"
  echo "- The digest (read it first): $scratch/session/digest.md"
  echo "- Every message the user typed in the period: $scratch/session/user-messages.md"
  echo "- The transcripts: $(realpath -m "$claude_dir/projects")"
  echo "- The stats db (SQLite, open it with mode=ro): $(realpath -m "$stats_db")"
  echo "- The queue's reviews: $(realpath -m "$queue/reviews")"
  echo "- The queue's briefs: $(realpath -m "$queue/briefs")"
  echo "- The request files (tasks): $priv/tasks"
  echo "- The rules in force: $claude_dir/CLAUDE.md, $claude_dir/rules, $ROOT/CLAUDE.md, $ROOT/claude, and each"
  echo "  repo's own CLAUDE.md and .claude/ folder"
  echo "- Rules tried and removed: the git history of $ROOT (git -C $ROOT log -p -- claude CLAUDE.md)"
  if [ -n "$tracked" ]; then
    local ids
    ids="$(printf ', %s' "${need[@]}")"
    [ "${#need[@]}" -gt 0 ] || ids=", none"
    echo "- The tracked changes (JSON): $tracked; ids that need a row: ${ids#, }"
  fi
  if [ "${#earlier[@]}" -eq 0 ]; then
    echo "- Earlier reviews: none"
  else
    echo "- Earlier reviews:"
    printf '  - %s\n' "${earlier[@]}"
  fi
  echo
  cat "$HERE/insights.md"
}
prompt="$(material)" || die "can't write the prompt"
limit="${INSIGHTS_TIMEOUT:-1800}"
cd "$scratch/session" || die "can't enter $scratch/session"
# As review.sh does it: in the background, so that a Ctrl-C or kill stops the session too (timeout runs it in
# a process group of its own). Without the lock's descriptor: what the session leaves running must not hold it.
session=""
trap '[ -z "$session" ] || { kill "$session" 2>/dev/null; wait "$session"; }
  die "stopped, and so was the claude -p session; nothing saved"' INT TERM HUP
timeout -k 30 "$limit" "$HERE/capped.sh" claude -p "$prompt" --output-format json --safe-mode \
  --setting-sources "" --strict-mcp-config --tools "Bash,Read" --allowed-tools "Bash,Read" \
  --permission-mode dontAsk --max-budget-usd 5 --model "$model" --effort "$effort" --settings "$SETTINGS" \
  </dev/null >"$own/out" 2>"$own/err" 9>&- &
session=$!
wait "$session"; rc=$?; session=""
# Ignored while the review is saved, also by the commands that save it (they inherit that): a stop can't then
# leave a saved review with no status, or with one that says nothing was saved.
trap '' INT TERM HUP
cd / || die "can't leave $scratch/session"
if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
  die "the session took longer than ${limit}s (INSIGHTS_TIMEOUT) and was stopped; nothing saved"
fi

# Checks the answer and saves it, never over another file; prints the saved path.
saved="$(python3 -I - "$own/out" "$own/err" "$rc" "$reviews" "$today" "$from" "$until" 2>"$own/save" <<'PY'
import json
import os
import sys
import tempfile

out_path, err_path, rc, folder, today, since, until = sys.argv[1:]
SECTIONS = ("How you work with agents", "What to change in the setup", "Since last time",
            "Looked at and left out", "Coverage")


def one_line(value):
    return " ".join(str(value).split())


def fail(reason):
    text = "insights: %s; nothing saved\n" % one_line(reason)
    sys.stderr.buffer.write(text.encode("utf-8", "replace"))
    sys.exit(1)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


try:
    data = json.loads(read(out_path))
except (ValueError, RecursionError):
    data = None
errors = [line for line in read(err_path).splitlines() if line.strip()]
if not isinstance(data, dict):
    if rc != "0":
        fail("the session failed (exit %s)%s" % (rc, ": " + errors[-1] if errors else ""))
    fail("the session's output is not JSON")

session = data.get("session_id") or "unknown"
result = data.get("result") if isinstance(data.get("result"), str) else ""
subtype = str(data.get("subtype") or "")
if subtype == "error_max_budget_usd":
    fail("the session reached the $5 limit (session %s)" % session)
if data.get("is_error") or subtype.startswith("error"):
    fail("the session failed: %s (session %s)" % (result.strip() or subtype or "no reason given", session))
if rc != "0":
    fail("the session failed (exit %s)%s" % (rc, ": " + errors[-1] if errors else ""))

def problem(text):
    """Why text is not a full report (None: it is one)."""
    if not text.strip():
        return "the session gave an empty answer (session %s)" % session
    found, current = {}, None
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            found.setdefault(current, False)
        elif current is not None and line.strip():
            found[current] = True
    for name in SECTIONS:
        if name not in found:
            return 'the answer has no section "## %s" (session %s)' % (name, session)
        if not found[name]:
            return 'the answer\'s section "## %s" is empty (session %s)' % (name, session)
    return None


# A session woken up again after its report: the last answer is a short note, the report is in an earlier one.
earlier = data.get("earlier_results")
if not isinstance(earlier, list) or not all(isinstance(x, str) for x in earlier):
    earlier = []
reason = problem(result)
if reason is not None:
    for turn in reversed(earlier):
        if problem(turn) is None:
            result, reason = turn, None
            break
if reason is not None:
    fail(reason)

cost = data.get("total_cost_usd")
cost = " %.2f" % cost if isinstance(cost, (int, float)) and not isinstance(cost, bool) else ""
text = "---\ndate: %s\nfrom: %s\nto: %s\ncost_usd:%s\nsource: insights\n---\n\n%s\n" % (
    today, since, until, cost, result.strip("\n"))
temp = None
try:
    os.makedirs(folder, exist_ok=True)
    fd, temp = tempfile.mkstemp(dir=folder, prefix=".insights-")  # mode 0600
    with os.fdopen(fd, "w", encoding="utf-8", errors="replace") as f:
        os.fchmod(f.fileno(), 0o600)
        f.write(text)
    n = 1
    while True:
        path = os.path.join(folder, "%s%s.md" % (today, "-%d" % n if n > 1 else ""))
        try:
            os.link(temp, path)  # fails when the name is taken
            break
        except FileExistsError:
            n += 1
except OSError as e:
    fail("cannot save the review in %s: %s (session %s)" % (folder, e.strerror, session))
finally:
    if temp and os.path.exists(temp):
        os.unlink(temp)
print(path)
PY
)"
rc=$?
cat "$own/save" >&2
if [ "$rc" -eq 0 ]; then
  printf '%s\n' "$saved"
  write_status "ok $(date -Iseconds)"
  check_rows "$saved"
  exit 0
fi
reason="$(LC_ALL=C sed -n 's/^insights: //p' "$own/save" | tail -1)"
[ -n "$reason" ] || die "saving the review failed (exit $rc): $(last_line "$own/save")"
write_status "failed $(date -Iseconds): $reason"
exit 1
