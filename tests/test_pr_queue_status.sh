#!/usr/bin/env bash
# Tests for pr-queue.sh: the "Runner:" line of status, which says who runs each repo's queue. The shared setup is
# in tests/pr_queue_lib.sh. Covers these sections of pr-queue.sh behaviour:
#   - its five forms (session name and id; id alone; not started by a Claude session; session unknown; none), its
#     place under the repo's heading, one per repo, the local start time
#   - which process is the runner: not a child, a later opener of run.lock or another program; a surviving job
#   - the session's name from sessions/*.json: bad files, several files, control characters, non-ASCII names
#   - only the runner's own CLAUDE_CODE_SESSION_ID is used; no lock is taken, nothing stored; a runner that ends
#     while status looks
#   - the header and README describe it
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=tests/pr_queue_lib.sh
source "$(dirname "$0")/pr_queue_lib.sh"

# A stand-in home: status must never look at the real ~/.claude.
export HOME="$TMP/home"; unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID   # after pr_queue_lib.sh, which sets the first
SESSIONS="$HOME/.claude/sessions"
SID=11111111-aaaa-bbbb-cccc-000000000001

# start_runner <run argument or ""> <env argument...>: a real runner, in a process group of its own, held in the
# e2e step of one job (which then fails) until $TQ/go exists (at most 150 s). Sets RPID, its pid, and T0, the
# second it started.
RPID=""; T0=0; N=0
start_runner() {
  local arg="$1"; shift
  N=$((N + 1)); rm -f "$TQ/go" "$TQ/busy"; reset_pr; touch "$TQ/e2e_fail"; mkwt "busy$N"
  cat > "$TQ/on_e2e" <<'EOF'
touch "$TQ/busy"; for _ in $(seq 3000); do [ -e "$TQ/go" ] && break; sleep 0.05; done
EOF
  Q add --review none --tests none "$TMP/wt-busy$N" fix "Busy" >/dev/null
  T0="$(date +%s)"
  # shellcheck disable=SC2086  # no argument when empty
  env "$@" PATH="$TQ/bin:$PATH" setsid bash "$ROOT/scripts/queue/pr-queue.sh" run $arg </dev/null >/dev/null 2>&1 &
  RPID=$!
  for _ in $(seq 600); do [ -e "$TQ/busy" ] && break; sleep 0.05; done
  assert "setup $N: the runner's job reached e2e" test -e "$TQ/busy"
}
# has_lock <pid>: the process has the repo's run.lock open.
has_lock() { local fd; for fd in "/proc/$1"/fd/*; do [ "$fd" -ef "$RQ/run.lock" ] && return 0; done; return 1; }
openers() { local p; for p in /proc/[0-9]*; do has_lock "${p#/proc/}" && echo "${p#/proc/}"; done; }
# unlocked: waits until no process has run.lock open.
unlocked() { for _ in $(seq 300); do [ -z "$(openers)" ] && return 0; sleep 0.1; done; return 1; }
stop_runner() { touch "$TQ/go"; wait "$RPID" 2>/dev/null; unlocked; rm -f "$RQ"/failed/*; }

# st <env argument...>: status; its output in $out, its stderr in $err, its exit code in $rc. A status that hangs
# (e.g. on a pipe among the session files) is stopped after 20 s, with exit code 124: the check then fails.
out=""; err=""; rc=0
st() {
  out="$(env "$@" timeout 20 bash "$ROOT/scripts/queue/pr-queue.sh" status </dev/null 2>"$TQ/err")"; rc=$?
  err="$(cat "$TQ/err")"
}
# runner_lines: the Runner lines of $out, their time (when it has the format) replaced by <time>.
runner_lines() {
  grep '^  Runner: ' <<<"$out" | sed -E 's/since [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2},/since <time>,/'
}
# shown <name> <what follows the time>: status's one Runner line is the runner's with this, with no error.
shown() {
  local want="  Runner: pid $RPID, since <time>, $2" got; got="$(runner_lines)"
  if [ "$got" = "$want" ] && [ "$rc" = 0 ] && [ -z "$err" ]; then pass "$1"
  else fail "$1"; printf '       want: %s\n       got (exit %s): %s\n       stderr: %s\n' "$want" "$rc" "$got" "$err"; fi
}
since() { sed -n 's/^  Runner: pid [0-9]*, since \([^,]*\),.*/\1/p' <<<"$out"; }
# session <file> <JSON text>: writes a session file.
session() { mkdir -p "$SESSIONS"; printf '%s' "$2" > "$SESSIONS/$1"; }
# named <file> <name, as it stands between the JSON quotes> [session id]
named() { session "$1" "{\"sessionId\": \"${3:-$SID}\", \"name\": \"$2\"}"; }
# pynamed <file> <python expression>: a session file whose name is that value, escaped by python's json.
pynamed() {
  mkdir -p "$SESSIONS"
  python3 -I -c 'import json, sys; print(json.dumps({"sessionId": sys.argv[1], "name": eval(sys.argv[2])}))' \
    "$SID" "$2" > "$SESSIONS/$1"
}
clear_sessions() { rm -rf "$SESSIONS"; }
# stub <dir> <command>: an executable $TQ/<dir>/<command> from stdin.
stub() { mkdir -p "$TQ/$1"; cat > "$TQ/$1/$2"; chmod +x "$TQ/$1/$2"; }

# --- A5: nobody runs the queue ---
PR_QUEUE_DIR="$TMP/none" st
assert "A5: no repos: only that line" test "$out" = "No jobs queued yet."
mkwt idle; Q add --review none --tests none "$TMP/wt-idle" fix "Idle" >/dev/null
assert "A5: setup: no run.lock" test ! -e "$RQ/run.lock"
st
assert "A5: a queued job, no run.lock" test "$(runner_lines)" = "  Runner: none"
assert "A5: no run.lock: no error" test "$rc" = 0 -a -z "$err"
assert "A5: status creates no run.lock" test ! -e "$RQ/run.lock"
reset_pr; Q run >/dev/null
assert "A5: setup: the run left run.lock" test -e "$RQ/run.lock"
st
assert "A5: after a run has ended" test "$(runner_lines)" = "  Runner: none"

# --- a runner of a session: A1, A2, A7, A9, A10, A11, A12, A14, A16, A4 ---
start_runner "$R" CLAUDE_CODE_SESSION_ID="$SID"
assert "setup: the runner's pid has the lock" has_lock "$RPID"

clear_sessions; named one.json "made-up runner"
st
shown "A1: name and id" "session \"made-up runner\" ($SID)"
block="$(grep -A2 -F "repo ($R):" <<<"$out")"
assert "A1: between the heading and Running" test "$block" = "repo ($R):
$(grep '^  Runner: ' <<<"$out")
  Running:"
t="$(date -d "$(since)" +%s 2>/dev/null || echo 0)"
assert "A1: the time is the runner's start" test "$((t - T0))" -ge -2 -a "$((t - T0))" -le 2

clear_sessions; st
shown "A2: no sessions folder" "session $SID"
named other.json "someone else" 99999999-aaaa-bbbb-cccc-000000000009; st
shown "A2: only another session's file" "session $SID"
st -u HOME -u CLAUDE_CONFIG_DIR
shown "A2: HOME and CLAUDE_CONFIG_DIR unset" "session $SID"
# Its name has characters that mean something in a glob.
mkdir -p "$TMP/cfg[1]/sessions"; printf '{"sessionId": "%s", "name": "from the config dir"}' "$SID" > "$TMP/cfg[1]/sessions/c.json"
st CLAUDE_CONFIG_DIR="$TMP/cfg[1]"
shown "CLAUDE_CONFIG_DIR: its sessions folder is used" "session \"from the config dir\" ($SID)"
named one.json "from the home folder"; st CLAUDE_CONFIG_DIR=
shown "CLAUDE_CONFIG_DIR empty: the one under HOME" "session \"from the home folder\" ($SID)"

# A7: others with the lock file open
clear_sessions; named one.json "made-up runner"
assert "A7: setup: the runner's children have the file open too" test "$(openers | wc -l)" -ge 3
st; shown "A7: not the runner's children" "session \"made-up runner\" ($SID)"
others=()
for i in 1 2 3 4 5 6; do
  # shellcheck disable=SC2016  # expands in the other bash
  bash -c 'exec 5<"$1"; touch "$2"; for _ in $(seq 600); do [ -e "$3" ] && break; sleep 0.05; done' _ \
    "$RQ/run.lock" "$TQ/opened$i" "$TQ/others_go" &
  others+=($!)
done
for i in 1 2 3 4 5 6; do for _ in $(seq 200); do [ -e "$TQ/opened$i" ] && break; sleep 0.05; done; done
assert "A7: setup: an unrelated bash has it open" has_lock "${others[0]}"
st; shown "A7: not an unrelated bash that opened it later" "session \"made-up runner\" ($SID)"
touch "$TQ/others_go"; wait "${others[@]}"

# A15: a process that has the lock file open ends while status looks at it. $TQ/hook.sh, which status's bash reads
# at its start (BASH_ENV), runs before each of its commands, so it acts right before the read of that process's comm
# or stat: it ends the process, or has its stat read as empty, as a process reaped between the open and the read does.
cat > "$TQ/hook.sh" <<'EOF'
victim_hook() {
  [ "${pid:-}" = "$VICTIM" ] && [[ "$BASH_COMMAND" == "$AT"* ]] && [ ! -e "$TQ/hooked" ] || return 0
  touch "$TQ/hooked"
  if [ "$DO" = empty ]; then pid="..$TQ/reaped"; return 0; fi   # /proc/..<folder>/stat is <folder>/stat
  kill -KILL "$VICTIM"
  for _ in $(seq 500); do [ -e "/proc/$VICTIM" ] || return 0; sleep 0.01; done
}
set -T
trap victim_hook DEBUG
EOF
mkdir -p "$TQ/reaped"; : > "$TQ/reaped/stat"
# meanwhile <name> <start of the command to act before> <end|empty>: status with another bash on the lock file.
meanwhile() {
  local victim
  rm -f "$TQ/hooked" "$TQ/victim_up" "$TQ/others_go"
  # Started by a subshell that ends at once, so that it is reaped as soon as it is killed.
  # shellcheck disable=SC2016  # expands in the other bash
  victim="$(bash -c 'exec 5<"$1"; touch "$2"; for _ in $(seq 600); do [ -e "$3" ] && break; sleep 0.05; done' _ \
    "$RQ/run.lock" "$TQ/victim_up" "$TQ/others_go" </dev/null >/dev/null 2>&1 & echo $!)"
  for _ in $(seq 200); do [ -e "$TQ/victim_up" ] && break; sleep 0.05; done
  assert "A15: $1: setup: another bash has the file open" has_lock "$victim"
  st BASH_ENV="$TQ/hook.sh" VICTIM="$victim" AT="$2" DO="$3"
  assert "A15: $1: setup: status came to it" test -e "$TQ/hooked"
  shown "A15: $1" "session \"made-up runner\" ($SID)"
  touch "$TQ/others_go"
  for _ in $(seq 200); do [ -e "/proc/$victim" ] || break; sleep 0.05; done
}
meanwhile "it ends before its comm is read" "read -r comm " end
meanwhile "it ends before its stat is read" "stat=" end
meanwhile "its stat reads as empty" "stat=" empty

# python runs isolated: a json.py in the folder status is run from is not its json
mkdir -p "$TMP/planted"; printf 'open(%s, "w").close()\n' "'$TQ/planted_ran'" > "$TMP/planted/json.py"
( cd "$TMP/planted" && env -u PYTHONSAFEPATH python3 -c 'import json' )
assert "python -I: setup: python3 without it imports the planted file" test -e "$TQ/planted_ran"
rm -rf "$TQ/planted_ran" "$TMP/planted/__pycache__"
cd "$TMP/planted" || exit 1
st -u PYTHONSAFEPATH
cd "$ROOT" || exit 1
assert "python -I: a planted json.py is not run" test ! -e "$TQ/planted_ran"
shown "python -I: the line is as without it" "session \"made-up runner\" ($SID)"

# A9: bad session files
bad() { st; shown "A9: $1" "session $SID"; clear_sessions; }
clear_sessions
session b.json '{"sessionId": '; bad "invalid JSON"
session b.json "[\"$SID\"]"; bad "a JSON list"
mkdir -p "$SESSIONS"; printf '{"sessionId": "%s", "name": "\xff\xfe"}' "$SID" > "$SESSIONS/b.json"; bad "invalid UTF-8"
named b.json "unreadable"; chmod 000 "$SESSIONS/b.json"; bad "no read permission"
session b.json "{\"sessionId\": \"$SID\"}"; bad "no name"
pynamed b.json '7'; bad "a number as name"
pynamed b.json '["a"]'; bad "a list as name"
named b.json ""; bad "an empty name"
pynamed b.json 'chr(10) + chr(27) + chr(0x9b) + chr(0x2028)'; bad "only control characters"
mkdir -p "$SESSIONS"; mkfifo "$SESSIONS/b.json"; bad "a pipe, which would hang an open"
stub badpy python3 <<'EOF'
#!/usr/bin/env bash
echo "boom" >&2; echo "half a name"; exit 1
EOF
named b.json "good"; st PATH="$TQ/badpy:$PATH"; shown "A9: python3 fails" "session $SID"
clear_sessions
session a.json '{'; session b.json '[1]'; named c.json "the good one"; session d.json "{\"sessionId\": \"$SID\"}"
st; shown "A9: bad files beside a good one" "session \"the good one\" ($SID)"

# A10: two files of the same session
two() {
  clear_sessions; named "$1" "older"; named "$2" "newer"
  touch -d '2026-01-01' "$SESSIONS/$1"; touch -d '2026-02-01' "$SESSIONS/$2"
}
two z.json a.json; st; shown "A10: the newer one, first by name" "session \"newer\" ($SID)"
two a.json z.json; st; shown "A10: the newer one, last by name" "session \"newer\" ($SID)"
two a.json z.json; session z.json "{\"sessionId\": \"$SID\"}"; touch -d '2026-02-01' "$SESSIONS/z.json"
st; shown "A10: the newer one has no name" "session \"older\" ($SID)"

# A11: a name can't fake a line or send escape codes
clear_sessions
pynamed b.json '"ev" + chr(27) + "[31mil" + chr(13) + chr(10) + "  Running:" + "".join(map(chr, (0x7f, 0x9b, 0x2028, 0x2029))) + "x"'
st; shown "A11: control characters and line breaks are taken out" "session \"ev[31mil  Running:x\" ($SID)"
assert "A11: one Running line" test "$(grep -c '^  Running:' <<<"$out")" = 1
clear_sessions; named b.json 'a\\nb %s \\x41'
st; shown "A11: backslashes and % are printed as they are" "session \"a\\nb %s \\x41\" ($SID)"

# A12: non-ASCII
clear_sessions; named b.json "Žaneta čaká – naïve 🦖"
st LC_ALL=C.UTF-8; shown "A12: a UTF-8 locale" "session \"Žaneta čaká – naïve 🦖\" ($SID)"
st LC_ALL=C; shown "A12: LC_ALL=C" "session \"Žaneta čaká – naïve 🦖\" ($SID)"
clear_sessions; pynamed b.json 'chr(0xd800)'
st; shown "A12: a lone surrogate" "session $SID"

# A14: no lock taken, with a runner
stub logflock flock <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$TQ/flock.log"
exec "$(command -v flock)" "\$@"
EOF
PATH="$TQ/logflock:$PATH" flock "$TMP/lk" true
assert "A14: setup: the stub logs" test -s "$TQ/flock.log"
: > "$TQ/flock.log"
st PATH="$TQ/logflock:$PATH"
assert "A14: a runner: its line" test "$(runner_lines | grep -c "pid $RPID,")" = 1
assert "A14: a runner: no flock call" test ! -s "$TQ/flock.log"

# A16: local time
st TZ=UTC0; a="$(date -u -d "$(since)" +%s)"
st TZ=XXX-9; b="$(date -u -d "$(since)" +%s)"
assert "A16: 9 hours apart" test "$((b - a))" -ge 32398 -a "$((b - a))" -le 32402

# A4: the environment can't be read
stub failcat cat <<EOF
#!/usr/bin/env bash
case "\$1" in */environ) printf 'CLAUDE_CODE_SESSION_ID=half-read\0'; echo "cat: denied" >&2; exit 1 ;; esac
exec "$(command -v cat)" "\$@"
EOF
stub emptycat cat <<EOF
#!/usr/bin/env bash
case "\$1" in */environ) exit 0 ;; esac
exec "$(command -v cat)" "\$@"
EOF
st PATH="$TQ/failcat:$PATH"; shown "A4: the read fails" "session unknown"
st PATH="$TQ/emptycat:$PATH"; shown "A4: the read returns nothing" "session unknown"
stop_runner
st
assert "A5: once the runner has ended" test "$(runner_lines)" = "  Runner: none"

# A14: without a runner, nothing is stored and no lock taken
files() { find "$PR_QUEUE_DIR" -printf '%p %s %T@\n' | sort; }
before="$(files)"; : > "$TQ/flock.log"
st PATH="$TQ/logflock:$PATH"
assert "A14: no runner: its line" test "$(runner_lines)" = "  Runner: none"
assert "A14: no runner: no flock call" test ! -s "$TQ/flock.log"
assert "A14: no runner: the state is unchanged" test "$(files)" = "$before"

# A7: only the hold helper (flock and its child)
hold "$RQ/run.lock"
assert "A7: setup: the holder has the file open" test "$(openers | wc -l)" -ge 2
st
assert "A7: flock and its child are no runner" test "$(runner_lines)" = "  Runner: none"
release

# Of several that qualify, the one that started first, by its start ticks: 20 bashes that open the file 20 ms
# apart, from the start of a second since the boot, so that whole seconds wouldn't tell them apart.
for _ in $(seq 300); do read -r up _ < /proc/uptime; [[ "$up" == *.0* ]] && break; sleep 0.01; done
rm -f "$TQ/others_go" "$TQ"/opened*
others=()
for i in $(seq 20); do
  # shellcheck disable=SC2016  # expands in the other bash
  bash -c 'exec 5<"$1"; touch "$2"; for _ in $(seq 600); do [ -e "$3" ] && break; sleep 0.05; done' _ \
    "$RQ/run.lock" "$TQ/opened$i" "$TQ/others_go" &
  others+=($!)
  for _ in $(seq 200); do [ -e "$TQ/opened$i" ] && break; sleep 0.01; done
  sleep 0.02
done
st
RPID="${others[0]}"
shown "A7: of several, the one that started first" "not started by a Claude session"
touch "$TQ/others_go"; wait "${others[@]}"

# --- A3, A13: no session id ---
start_runner "$R" -u CLAUDE_CODE_SESSION_ID
st; shown "A3: unset" "not started by a Claude session"
stop_runner
start_runner "$R" CLAUDE_CODE_SESSION_ID=
st; shown "A3: empty" "not started by a Claude session"
stop_runner
start_runner "$R" -u CLAUDE_CODE_SESSION_ID MADE_UP_SECRET=$'hidden-value\nCLAUDE_CODE_SESSION_ID=fake-id-123'
st; shown "A13: a line inside another variable is not the id" "not started by a Claude session"
assert_not_contains "A13: no fake id" "$out" "fake-id-123"
assert_not_contains "A13: no variable name" "$out" "MADE_UP_SECRET"
assert_not_contains "A13: no variable value" "$out" "hidden-value"
stop_runner

# --- A11: an id with escape codes, line breaks, and bytes that would join into a control character ---
# The last bytes are a C1 character around a line separator: it only shows once the separator is taken out.
start_runner "$R" CLAUDE_CODE_SESSION_ID=$'ab\e[31m\ncd\x7f\xc2\x9b\xe2\x80\xa8\xe2\x80\xa9\xc2\xe2\x80\xa8\x9bef'
clear_sessions; st
shown "A11: the id is cleaned" "session ab[31mcdef"
stop_runner
start_runner "$R" CLAUDE_CODE_SESSION_ID=$'\e\n\xc2\x9b'
st; shown "A11: an id of control characters only is none" "not started by a Claude session"
stop_runner

# --- A8: a kill -9 of the runner alone leaves its job ---
start_runner "$R" CLAUDE_CODE_SESSION_ID="$SID"
clear_sessions
kill -KILL "$RPID"; { wait "$RPID"; } 2>/dev/null
old="$RPID"; st
RPID="$(sed -n 's/^  Runner: pid \([0-9]*\),.*/\1/p' <<<"$out")"
assert "A8: another pid" test -n "$RPID" -a "$RPID" != "$old"
assert "A8: it is alive" kill -0 "$RPID"
assert "A8: it has the lock file open" has_lock "$RPID"
shown "A8: with the same session" "session $SID"
touch "$TQ/go"
assert "A8: setup: the job ended" unlocked
st
assert "A8: none once the job has ended" test "$(runner_lines)" = "  Runner: none"
rm -f "$RQ"/running/* "$RQ"/failed/*

# --- A6: two repos, a plain run ---
mkdir -p "$PR_QUEUE_DIR/repos/quiet"; echo "$TMP/quiet" > "$PR_QUEUE_DIR/repos/quiet/checkout"
start_runner "" CLAUDE_CODE_SESSION_ID="$SID"
outer="$RPID"; RPID=""
for p in /proc/[0-9]*; do
  if [ "$(sed -n 's/^PPid:[[:space:]]*//p' "$p/status" 2>/dev/null)" = "$outer" ] && has_lock "${p#/proc/}"; then
    RPID="${p#/proc/}"
  fi
done
assert "A6: setup: the repo's runner is a child of run" test -n "$RPID" -a "$RPID" != "$outer"
st
assert "A6: one line each" test "$(runner_lines)" = "  Runner: none
  Runner: pid $RPID, since <time>, session $SID"
assert "A6: the idle repo's is under its heading" test "$(grep -A1 '^quiet (' <<<"$out" | tail -1)" = "  Runner: none"
RPID="$outer"; stop_runner
rm -rf "$PR_QUEUE_DIR/repos/quiet"

# --- A15: the runner ends while status looks ---
start_runner "$R" CLAUDE_CODE_SESSION_ID="$SID"
assert "A15: setup: a process group of its own" test "$(ps -o pgid= -p "$RPID" | tr -d ' ')" = "$RPID"
stub killpy python3 <<EOF
#!/usr/bin/env bash
kill -KILL -- -$RPID
for _ in \$(seq 100); do "$(command -v flock)" -n "$RQ/run.lock" true && break; sleep 0.1; done
touch "$TQ/killed"
exec "$(command -v python3)" "\$@"
EOF
{ st PATH="$TQ/killpy:$PATH"; wait "$RPID"; } 2>/dev/null   # (no "Killed" notice from bash)
assert "A15: setup: the runner was killed meanwhile" test -e "$TQ/killed"
assert "A15: exit 0" test "$rc" = 0
assert "A15: no error" test -z "$err"
assert "A15: exactly one line" test "$(runner_lines | wc -l)" = 1
forms='^  Runner: (none|pid [0-9]+, since <time>, (session ".+" \(.+\)|session .+|not started by a Claude session))$'
assert "A15: in one of the forms" grep -qE "$forms" <<<"$(runner_lines)"
assert "A15: the lock is free" unlocked

# --- A17: the docs ---
header="$(sed -n '/^set -uo pipefail/q; p' "$ROOT/scripts/queue/pr-queue.sh")"
for text in 'Runner: none' 'not started by a Claude session' 'session unknown'; do
  assert_contains "A17: header: $text" "$header" "$text"
done
assert_contains "A17: README" "$(grep '^- Parallel agents:' "$ROOT/README.md")" "\`status\` shows every queue and who runs each queue"

finish
