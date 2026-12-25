#!/usr/bin/env bash
# Tests for scripts/cache-break-hook.py: made-up transcripts and session ids, a temp HOME, no network. A1-A16 are
# the acceptance criteria of the change that added it.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

export HOME="$TMP/home"; mkdir -p "$HOME"
# The tests may run inside a Claude session: none of its settings may reach the hook.
unset XDG_STATE_HOME CLAUDE_CODE_ENTRYPOINT CACHE_BREAK_IDLE_SECONDS CACHE_BREAK_TOKENS CACHE_BREAK_NOW
H="$ROOT/scripts/cache-break-hook.py"
STATE="$HOME/.local/state/clauderaptor-cache-break"
T="$TMP/transcript.jsonl"
AT=2026-01-01T00:00:00.000Z   # the last answer, unless a test says otherwise
EPOCH=1767225600              # the same in epoch seconds
N=0

# answer [size] [timestamp] [model] [sidechain]: an assistant record; its size is split over the three usage fields
answer() {
  local size=${1:-100600}
  printf '{"type": "assistant", "timestamp": "%s", "isSidechain": %s, "message": {"model": "%s", "usage": {"input_tokens": %d, "cache_read_input_tokens": %d, "cache_creation_input_tokens": %d, "output_tokens": 999999}}}\n' \
    "${2:-$AT}" "${4:-false}" "${3:-claude-test-1}" $((size / 10)) $((size / 2)) $((size - size / 10 - size / 2))
}
user() { echo '{"type": "user", "timestamp": "2026-01-01T00:00:01.000Z", "message": {"content": "hi"}}'; }
boundary() { echo "{\"type\": \"system\", \"subtype\": \"${2:-compact_boundary}\", \"compactMetadata\": {$1}}"; }
# chat [size]: a transcript with one answer
chat() { { user; answer "$@"; } > "$T"; }
new() { N=$((N + 1)); S="sess-$N"; }

# payload [prompt] [python statement on d]: the hook's stdin, for session $S and transcript $T
payload() {
  python3 -c '
import json, sys
s, t, prompt, change = sys.argv[1:]
d = {"hook_event_name": "UserPromptSubmit", "session_id": s, "transcript_path": t, "cwd": "/x", "prompt": prompt}
exec(change)
print(json.dumps(d))' "$S" "$T" "${1-go on}" "${2-}"
}
# hook: runs the script on stdin as a session the user types into, idle IDLE seconds after the answer at AT
hook() {
  CACHE_BREAK_NOW=${NOW-$((EPOCH + ${IDLE:-8040}))} CLAUDE_CODE_ENTRYPOINT=${ENTRY-cli} \
    python3 -I -B "$H" >"$TMP/out" 2>"$TMP/err"; RC=$?
}
send() { payload "$@" > "$TMP/stdin"; hook < "$TMP/stdin"; }
through() { assert "$1: goes through" test "$RC" = 0 -a ! -s "$TMP/out" -a ! -s "$TMP/err"; }
# stopped <name> [idle text] [tokens text]: exit 0, and stdout is the block with exactly these four lines
stopped() {
  assert "$1: stopped" python3 -c '
import json, sys
rc, out, err, idle, tokens = sys.argv[1:]
reason = "\n".join([f"Cache likely expired: idle {idle}, about {tokens} tokens to rewrite.",
                    "Status: pr-queue.sh status in a terminal, or the raptornest page.",
                    "Next part: a new session with \"start @<id>\".",
                    "Send the message again to continue here."])
assert rc == "0" and not open(err).read()
got = json.load(open(out))
assert got == {"decision": "block", "reason": reason}, got' "$RC" "$TMP/out" "$TMP/err" "${2:-2 h 14 min}" "${3:-101,000}"
}
no_state() { assert "$1: no state file" test ! -e "$STATE/$S"; }

# --- A1: a message after a long break in a big session is stopped
chat
new; send; stopped "A1 2 h 14 min, 100,600 tokens"
new; IDLE=$((49 * 3600 + 300)) send; stopped "A1 more than a day" "49 h 5 min"
new; IDLE=8099 send; stopped "A1 minutes are not rounded up" "2 h 14 min"
# a usage field that is missing counts as 0
echo "{\"type\": \"assistant\", \"timestamp\": \"$AT\", \"message\": {\"usage\": {\"input_tokens\": 40000}}}" > "$T"
new; send; stopped "A1 only input_tokens" "2 h 14 min" "40,000"
chat 100499; new; send; stopped "A1 tokens round down" "2 h 14 min" "100,000"
chat 100500; new; send; stopped "A1 tokens round half up" "2 h 14 min" "101,000"
# without CACHE_BREAK_NOW the clock is the real one
chat; new; NOW='' send; assert "A1 real clock, old answer: stopped" grep -q '"block"' "$TMP/out"
chat 100600 "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"; new; NOW='' send; through "A1 real clock, an answer just now"

# --- A2: the idle limit is "more than"
chat
new; IDLE=3600 send; through "A2 3600 s"; no_state "A2 3600 s"
new; IDLE=3601 send; stopped "A2 3601 s" "1 h 0 min"

# --- A3: the size limit is "more than"
chat 30000; new; send; through "A3 30,000 tokens"; no_state "A3 30,000 tokens"
chat 30001; new; send; stopped "A3 30,001 tokens" "2 h 14 min" "30,000"

# --- A4: both limits can be changed
chat
new; CACHE_BREAK_IDLE_SECONDS=120 IDLE=120 send; through "A4 idle 120 of 120"
new; CACHE_BREAK_IDLE_SECONDS=120 IDLE=121 send; stopped "A4 idle 121 of 120" "0 h 2 min"
new; CACHE_BREAK_IDLE_SECONDS=9000 IDLE=9000 send; through "A4 idle 9000 of 9000"
chat 2000; new; CACHE_BREAK_TOKENS=2000 send; through "A4 2,000 tokens of 2000"
chat 2001; new; CACHE_BREAK_TOKENS=2000 send; stopped "A4 2,001 tokens of 2000" "2 h 14 min" "2,000"
chat 50000; new; CACHE_BREAK_TOKENS=50000 send; through "A4 a higher token limit"
for bad in abc 0 '' -5 1.5; do
  chat; new; CACHE_BREAK_IDLE_SECONDS=$bad IDLE=3600 send; through "A4 idle limit '$bad', 3600 s"
  new; CACHE_BREAK_IDLE_SECONDS=$bad IDLE=3601 send; stopped "A4 idle limit '$bad', 3601 s" "1 h 0 min"
  chat 30000; new; CACHE_BREAK_TOKENS=$bad send; through "A4 token limit '$bad', 30,000"
  chat 30001; new; CACHE_BREAK_TOKENS=$bad send; stopped "A4 token limit '$bad', 30,001" "2 h 14 min" "30,000"
done

# --- A5: it asks once per break
chat; new; send; stopped "A5 first send"
assert "A5 the answer's timestamp is saved" test "$(cat "$STATE/$S")" = "$AT"
send; through "A5 second send"
IDLE=90000 send "something else"; through "A5 much later in the same break"
answer 100600 2026-01-01T03:00:00.000Z >> "$T"
IDLE=$((3 * 3600 + 3601)) send; stopped "A5 a new break" "1 h 0 min"
assert "A5 the new timestamp is saved" test "$(cat "$STATE/$S")" = 2026-01-01T03:00:00.000Z
IDLE=$((3 * 3600 + 3601)) send; through "A5 the new break, second send"

# --- A6: sessions don't share state
chat; new; send; stopped "A6 one session"
assert "A6 state under ~/.local/state" test -f "$STATE/$S"
new; send; stopped "A6 another session"
new; XDG_STATE_HOME="$TMP/xdg" send; stopped "A6 XDG_STATE_HOME set"
assert "A6 state under XDG_STATE_HOME" test -f "$TMP/xdg/clauderaptor-cache-break/$S"
no_state "A6 XDG_STATE_HOME set"
XDG_STATE_HOME="$TMP/xdg" send; through "A6 XDG_STATE_HOME set, second send"
new; XDG_STATE_HOME='' send; stopped "A6 XDG_STATE_HOME empty"
assert "A6 empty means ~/.local/state" test -f "$STATE/$S"

# --- A7: only sessions the user types into are stopped
chat; new
ENTRY=sdk-cli send; through "A7 sdk-cli"
ENTRY='' send; through "A7 entrypoint empty"
payload > "$TMP/stdin"; CACHE_BREAK_NOW=$((EPOCH + 8040)) python3 -I -B "$H" <"$TMP/stdin" >"$TMP/out" 2>"$TMP/err"; RC=$?
through "A7 entrypoint unset"
send "go on" 'd["agent_id"] = "a-1"'; through "A7 inside an agent"
no_state "A7"
send; stopped "A7 the same input with cli"

# --- A8: messages the user didn't type go through and leave no state file
chat
for prompt in '<task-notification>\n<task-id>b1</task-id>' 'Another Claude session sent a message:\nhello' \
  'Your claude.ai usage limit has reset. Continue.' ''; do
  prompt="$(printf '%b' "$prompt")"
  new; send "$prompt"; through "A8 '${prompt%%$'\n'*}'"; no_state "A8 '${prompt%%$'\n'*}'"
  send; stopped "A8 a typed message after '${prompt%%$'\n'*}'"
done
new; send "why did <task-notification> arrive?"; stopped "A8 the opening later in a typed message"

# --- A9: /clear, /new and /reset go through
for prompt in /clear /new /reset '/clear and then some' $'/new\nnext'; do
  new; send "$prompt"; through "A9 '${prompt//$'\n'/ }'"; no_state "A9 '${prompt//$'\n'/ }'"
done
for prompt in /clearer 'please /clear' /compact; do
  new; send "$prompt"; stopped "A9 '$prompt'"
done

# --- A10: only real answers of the main conversation count
NEWER=2026-01-01T02:00:00.000Z
for extra in synthetic sidechain no-usage not-assistant; do
  { user; answer
    case "$extra" in
      synthetic) answer 0 "$NEWER" '<synthetic>' ;;
      sidechain) answer 5 "$NEWER" claude-test-1 true ;;
      no-usage) echo "{\"type\": \"assistant\", \"timestamp\": \"$NEWER\", \"message\": {\"model\": \"m\"}}" ;;
      not-assistant) answer 5 "$NEWER" | sed 's/"type": "assistant"/"type": "progress"/' ;;
    esac
    user; echo; } > "$T"
  new; send; stopped "A10 a newer $extra record is skipped"
done
{ answer 5 2025-12-31T00:00:00.000Z; answer; } > "$T"; new; send; stopped "A10 the last answer, not an earlier one"
{ answer; answer 100 "$NEWER"; } > "$T"; new; send; through "A10 a newer small answer counts"

# --- A11: a compacted session is measured by its new size
compacted() { { user; answer; boundary "$@"; user; } > "$T"; new; send; }
compacted '"preTokens": 100600, "postTokens": 12000'; through "A11 postTokens 12,000"
compacted '"postTokens": 40000'; stopped "A11 postTokens 40,000" "2 h 14 min" "40,000"
compacted '"preTokens": 100600'; through "A11 no postTokens"; no_state "A11 no postTokens"
compacted '"postTokens": 12000' other_subtype; stopped "A11 another system record changes nothing"
{ answer; boundary '"postTokens": 90000'; boundary '"postTokens": 12000'; } > "$T"; new; send; through "A11 the last of two boundaries"
{ answer; boundary '"postTokens": 90000'; boundary '"preTokens": 90000'; } > "$T"; new; send; through "A11 the last boundary has no postTokens"
{ boundary '"postTokens": 12000'; answer; } > "$T"; new; send; stopped "A11 a boundary before the answer"
{ answer 5; boundary '"postTokens": 40000'; } > "$T"; new; send; stopped "A11 the boundary's size, not the answer's" "2 h 14 min" "40,000"

# --- A12: when the state can't be saved, the message goes through every time
chat; new
echo x > "$TMP/file"; mkdir -p "$TMP/a12"; echo x > "$TMP/a12/clauderaptor-cache-break"
for n in first second; do
  XDG_STATE_HOME="$TMP/a12" send; through "A12 the folder is a file, $n send"
  XDG_STATE_HOME="$TMP/file" send; through "A12 XDG_STATE_HOME is a file, $n send"
done
# the state can be read (there is none) but not written
mkdir -p "$TMP/ro/clauderaptor-cache-break"; chmod 500 "$TMP/ro/clauderaptor-cache-break"
for n in first second; do XDG_STATE_HOME="$TMP/ro" send; through "A12 read-only folder, $n send"; done
chmod 700 "$TMP/ro/clauderaptor-cache-break"
mkdir -p "$TMP/dir/clauderaptor-cache-break/$S"
XDG_STATE_HOME="$TMP/dir" send; through "A12 the state file is a folder"
# a state file that can be written but not read: stopping would stop every send
mkdir -p "$TMP/wo/clauderaptor-cache-break"; : > "$TMP/wo/clauderaptor-cache-break/$S"; chmod 200 "$TMP/wo/clauderaptor-cache-break/$S"
for n in first second; do XDG_STATE_HOME="$TMP/wo" send; through "A12 unreadable state file, $n send"; done

# --- A13: every other error goes through silently
chat; new
hook < /dev/null; through "A13 empty stdin"
hook <<< 'not json'; through "A13 stdin that isn't JSON"
hook <<< '[1, 2]'; through "A13 a JSON list"
for key in transcript_path session_id prompt; do send "go on" "del d['$key']"; through "A13 no $key"; done
send "go on" 'd["prompt"] = 5'; through "A13 a prompt that is no string"
send "go on" 'd["transcript_path"] = "/no/such/file"'; through "A13 a missing transcript"
{ user; boundary '"postTokens": 40000'; } > "$T"; send; through "A13 a transcript with no answer"
: > "$T"; send; through "A13 an empty transcript"
chat 100600 yesterday; send; through "A13 a bad timestamp"
{ answer; echo '{"type": "assist'; } > "$T"; send; through "A13 a broken line after the last answer"
{ answer; printf '\377\n'; } > "$T"; send; through "A13 a line that isn't UTF-8 after the last answer"
chat; NOW=soon send; through "A13 a bad clock"
no_state "A13"
{ echo '{"type": "assist'; answer; } > "$T"; send; stopped "A13 a broken line before the last answer"
{ answer; echo '5'; echo '[]'; } > "$T"; new; send; stopped "A13 lines that are no records"
chat
before="$(find "$HOME" "$TMP/x1" 2>/dev/null | sort)"
for id in ../x a/b . '' "$TMP/abs"; do
  S="$id"; XDG_STATE_HOME="$TMP/x1/state" send; through "A13 session_id '$id'"
done
assert "A13 a bad session_id writes no file" test "$(find "$HOME" "$TMP/x1" 2>/dev/null | sort)" = "$before" -a ! -e "$TMP/abs"

# --- A14: the hook is registered and can't block by failing
SETTINGS="$ROOT/claude/settings.json"
assert "A14 the UserPromptSubmit entry" python3 -c '
import json, sys
assert json.load(open(sys.argv[1]))["hooks"]["UserPromptSubmit"] == [{"hooks": [{"type": "command",
    "command": "python3 -I -B ~/code/clauderaptor/scripts/cache-break-hook.py 2>/dev/null || true", "timeout": 10}]}]' "$SETTINGS"
cmd="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"])' "$SETTINGS")"
C="$TMP/h/code/clauderaptor/scripts"; mkdir -p "$C"; cp "$H" "$C/"
chat; new; payload > "$TMP/stdin"
# registered: the command as settings.json has it, with a temp HOME holding the copy
registered() {
  HOME="$TMP/h" CLAUDE_CODE_ENTRYPOINT=cli CACHE_BREAK_NOW=$((EPOCH + 8040)) sh -c "$cmd" <"$TMP/stdin" >"$TMP/out" 2>"$TMP/err"; RC=$?
}
registered; stopped "A14 the registered command"
rm "$C/cache-break-hook.py"; new; payload > "$TMP/stdin"; registered; through "A14 script missing"

# --- A15: the hook only reads the transcript
chat; cp "$T" "$TMP/before"; stat_before="$(stat -c '%i %y' "$T")"; new; send; stopped "A15 stop"
assert "A15 the transcript is byte-identical" cmp -s "$T" "$TMP/before"
assert "A15 the transcript was not rewritten" test "$(stat -c '%i %y' "$T")" = "$stat_before"

# --- A16: README.md documents the hook
# shellcheck disable=SC2016  # literal backquotes
assert_contains "A16 the Settings line lists the event" "$(grep '^- Settings:' "$ROOT/README.md")" '(`SessionStart`, `UserPromptSubmit`, `PostToolUse`)'
item="$(sed -n '/^## Use/,/^## Task store/p' "$ROOT/README.md" | grep '^- Cache-break hook:')"
# shellcheck disable=SC2016  # literal ${...}, as the README writes it
for w in scripts/cache-break-hook.py CACHE_BREAK_IDLE_SECONDS CACHE_BREAK_TOKENS '${XDG_STATE_HOME:-~/.local/state}/clauderaptor-cache-break' \
  'send the message again'; do
  assert_contains "A16 README item names $w" "$item" "$w"
done

finish
