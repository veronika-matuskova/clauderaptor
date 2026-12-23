#!/usr/bin/env bash
# insights.sh: one review of how the user works with AI, by hand, saved in the private repo's insights/ folder.
#
# Usage:
#   scripts/insights.sh [<private dir>]   refresh the stats, build the digest (insights-digest.py), run one
#                                         read-only, offline claude -p session on it ($5 limit) and save its
#                                         answer as <private dir>/insights/<date>.md (-2, -3, ... on the same day)
#   scripts/insights.sh --print-settings  print the session's settings JSON (sandbox and denied reads)
#   scripts/insights.sh -h | --help       this text
#
# <private dir> defaults to the private/ folder of the checkout this script is in. It must be the top of its own
# git repo, and not a checkout or worktree of the repo this script is in. Nothing is committed there.
# Settings: ${XDG_CONFIG_HOME:-~/.config}/clauderaptor/insights.conf ($INSIGHTS_CONFIG: another file), Bash
# syntax, with stats_ingest (the stats app's Python script) and stats_db (its db). The model and effort are
# insights_model and insights_effort in scripts/queue/review.conf ($REVIEW_CONFIG: another file). The session is
# stopped after $INSIGHTS_TIMEOUT seconds (1800). It needs claude, bwrap and socat.
# The period runs from the newest "to" in the headers of the saved reviews (none: 14 days before its end) to now.
# A failure saves nothing and prints one "insights: <reason>" line on stderr.
# Exit codes: 0 saved, 1 nothing saved, 2 bad arguments.
# More: README.md, "Insights run".
set -uo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
HERE="$(dirname "$SELF")"
ROOT="$(dirname "$HERE")"

die() { echo "insights: $*" >&2; exit 1; }
usage_die() { echo "insights: $*" >&2; exit 2; }
# last_line <file>: its last line that isn't blank
last_line() { LC_ALL=C grep -v '^[[:space:]]*$' "$1" | tail -1; }

# A pattern starting with ~/: on Linux one starting with **/ blocks nothing for Bash.
SETTINGS='{"sandbox": {"enabled": true, "failIfUnavailable": true, "allowUnsandboxedCommands": false,
  "network": {"allowedDomains": [], "strictAllowlist": true, "allowAllUnixSockets": false},
  "filesystem": {"denyRead": ["~/.ssh", "~/.claude/.credentials.json", "~/**/.env", "~/**/.env.*"]}},
  "permissions": {"deny": ["Read(~/.ssh/**)", "Read(~/.claude/.credentials.json)", "Read(~/**/.env)",
  "Read(~/**/.env.*)"]}}'

dir="$ROOT/private"; have_dir=0; print=0
for arg in "$@"; do
  case "$arg" in
    -h|--help) sed -n '2,/^set -uo/p' "$SELF" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    --print-settings) print=1 ;;
    -*) usage_die "unknown argument: $arg" ;;
    *) [ "$have_dir" = 0 ] || usage_die "unknown argument: $arg"
       dir="$arg"; have_dir=1 ;;
  esac
done
if [ "$print" = 1 ]; then
  [ "$have_dir" = 0 ] || usage_die "unknown argument: $dir"
  printf '%s\n' "$SETTINGS"; exit 0
fi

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

# --- 2. the lock ---
state="${XDG_STATE_HOME:-$HOME/.local/state}"
lock="$state/clauderaptor/insights.lock"
if ! mkdir -p "$(dirname "$lock")" 2>/dev/null || ! { exec 9>"$lock"; } 2>/dev/null; then
  die "can't open the lock $lock"
fi
flock -n 9 || die "another run is going (lock $lock)"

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
trap - INT TERM HUP
cd / || die "can't leave $scratch/session"
if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
  die "the session took longer than ${limit}s (INSIGHTS_TIMEOUT) and was stopped; nothing saved"
fi

# Checks the answer and saves it, never over another file; prints the saved path.
python3 -I - "$own/out" "$own/err" "$rc" "$reviews" "$today" "$from" "$until" <<'PY'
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
if not result.strip():
    fail("the session gave an empty answer (session %s)" % session)

found, current = {}, None
for line in result.splitlines():
    if line.startswith("## "):
        current = line[3:].strip()
        found.setdefault(current, False)
    elif current is not None and line.strip():
        found[current] = True
for name in SECTIONS:
    if name not in found:
        fail('the answer has no section "## %s" (session %s)' % (name, session))
    if not found[name]:
        fail('the answer\'s section "## %s" is empty (session %s)' % (name, session))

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
