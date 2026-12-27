# shellcheck shell=bash
# Tests for claude/statusline.py: feeds sample status JSON, checks the rendered text.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SL="$ROOT/claude/statusline.py"
# The tasks sync status file lives under a state folder: keep it in $TMP, never the real one
export HOME="$TMP/home"; mkdir -p "$HOME"
export XDG_STATE_HOME="$TMP/state"; mkdir -p "$XDG_STATE_HOME"
SF="$XDG_STATE_HOME/clauderaptor-tasks/sync-status"
strip() { sed 's/\x1b\[[0-9;]*m//g'; }   # drop colour codes

git init -q -b main "$TMP/r"; git -C "$TMP/r" commit -q --allow-empty -m init
# resets_at is taken at each call, so "2h 1m" holds however long the file has run
json() { cat <<EOF
{"model":{"display_name":"Opus"},"thinking":{"enabled":true},"effort":{"level":"xhigh"},
 "workspace":{"current_dir":"$TMP/r"},
 "context_window":{"total_input_tokens":150500,"context_window_size":1000000,"used_percentage":15},
 "cost":{"total_duration_ms":3725000,"total_cost_usd":1.234},
 "rate_limits":{"five_hour":{"used_percentage":30,"resets_at":$(($(date +%s) + 7290))},"seven_day":{"used_percentage":90}}}
EOF
}

out="$(json | python3 "$SL" | strip)"
assert_contains "model and effort" "$out" "Opus | xhigh |"
assert_contains "token counts"     "$out" "150.5k/1M (15%)"
assert_contains "duration"         "$out" "1h 2m"
# shellcheck disable=SC2016  # literal dollar sign, not an expansion
assert_contains "cost"             "$out" '$1.23'
assert_contains "branch, clean"    "$out" "| main | ✓"
assert_contains "5h limit + reset" "$out" "5h: 70% - 2h 1m"
assert_contains "7d limit"         "$out" "7d: 10%"
assert_contains "limit separator in bar" "$out" "│"
# A reset days away: 3d 2h 1m, plus 30 s so that the run's own time doesn't reach the next minute down
assert_contains "7d reset: days" \
  "$(echo "{\"rate_limits\":{\"seven_day\":{\"used_percentage\":90,\"resets_at\":$(($(date +%s) + 266490))}}}" | python3 "$SL" | strip)" \
  "7d: 10% - 3d 2h 1m"
# ctx <context_window JSON>: the bar and the token counts of line 1, without colours; stderr in $TMP/err
ctx() { echo "{\"context_window\":$1}" | python3 "$SL" 2>"$TMP/err" | strip | head -1 | cut -d'|' -f3- | sed 's/^ //; s/ | 0s | .*//'; }
E10="░░░░░░░░░" EMPTY="░░░░░░░░░░░░░░░░░░░░"
assert "context %: of the context window, not used_percentage" test \
  "$(ctx '{"total_input_tokens":300000,"context_window_size":1000000,"used_percentage":75}')" = "██│█│█░░░░│$E10 | 300k/1M (30%)"
assert "context %: used_percentage missing" test \
  "$(ctx '{"total_input_tokens":300000,"context_window_size":1000000}')" = "██│█│█░░░░│$E10 | 300k/1M (30%)"
assert_contains "context %: just under the next percent" "$(ctx '{"total_input_tokens":309999,"context_window_size":1000000}')" "(30%)"
assert_contains "context %: at the next percent"         "$(ctx '{"total_input_tokens":310000,"context_window_size":1000000}')" "(31%)"
assert "context %: a full window" test \
  "$(ctx '{"total_input_tokens":200000,"context_window_size":200000,"used_percentage":100}')" = "██████████│█████████ | 200k/200k (100%)"
for c in '{"total_input_tokens":5000,"context_window_size":0,"used_percentage":40}' '{"total_input_tokens":5000,"used_percentage":40}'; do
  assert "context %: 0 with no window size: $c" test "$(ctx "$c")" = "$EMPTY | 5k/0 (0%)"
  assert "context %: no stderr: $c" test ! -s "$TMP/err"
done
assert "three lines" test "$(json | python3 "$SL" | wc -l)" -eq 2   # 2 newlines = 3 lines

touch "$TMP/r/new"
assert_contains "dirty marker" "$(json | python3 "$SL" | strip)" "| main | ✗"

# git runs with GIT_OPTIONAL_LOCKS=0, so it takes no index.lock: a git stub records it, then runs the real git
mkdir -p "$TMP/gitbin"
cat > "$TMP/gitbin/git" <<EOF
#!/usr/bin/env bash
echo "\${GIT_OPTIONAL_LOCKS-unset}" >> "$TMP/git-locks"
exec "$(command -v git)" "\$@"
EOF
chmod +x "$TMP/gitbin/git"
json | env -u GIT_OPTIONAL_LOCKS PATH="$TMP/gitbin:$PATH" python3 "$SL" >/dev/null
assert "git runs with GIT_OPTIONAL_LOCKS=0" test "$(sort -u "$TMP/git-locks")" = 0
assert "no raw ESC bytes in source" bash -c "! grep -q $'\x1b' '$SL'"

out="$(echo 'not json' | python3 "$SL" 2>&1)"; rc=$?
assert "bad input: exits 0" test "$rc" -eq 0
assert_contains "bad input: limits shown as --" "$(echo "$out" | strip)" "7d: -- | 5h: --"

# --- the prompt cache's countdown on line 3, with the clock stopped at 1000000
# cached <prompt_cache JSON>: line 3, colours kept, of a status with only this prompt_cache; stderr in $TMP/err
cached() {
  local o
  o="$(echo "{\"prompt_cache\":$1}" | python3 -c '
import runpy, sys, time
time.time = lambda: 1000000.0
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")' "$SL" 2>"$TMP/err")"
  printf '%s' "${o##*$'\n'}"
}
# left <seconds>: line 3 with a cache that expires in this many seconds
left() { cached "{\"warm\":true,\"caching_observed\":true,\"ttl\":\"1h\",\"expires_at\":$((1000000 + $1)),\"recache_tokens_if_cold\":101000}"; }
NOLIMITS="7d: -- | 5h: --"
GREEN=$'\x1b[38;5;114m' YELLOW=$'\x1b[38;5;226m' CRED=$'\x1b[38;5;167m' END=$'\x1b[0m'
assert "cache: a full hour"             test "$(left 3600)" = "$NOLIMITS | cache: ${GREEN}1h 0m$END"
assert "cache: whole minutes"           test "$(left 2579)" = "$NOLIMITS | cache: ${GREEN}42m$END"
assert "cache: green above 20 minutes"  test "$(left 1201)" = "$NOLIMITS | cache: ${GREEN}20m$END"
assert "cache: yellow at 20 minutes"    test "$(left 1200)" = "$NOLIMITS | cache: ${YELLOW}20m$END"
assert "cache: yellow at 5 minutes"     test "$(left 300)"  = "$NOLIMITS | cache: ${YELLOW}5m$END"
assert "cache: red below 5 minutes"     test "$(left 299)"  = "$NOLIMITS | cache: ${CRED}4m$END"
assert "cache: one minute"              test "$(left 60)"   = "$NOLIMITS | cache: ${CRED}1m$END"
assert "cache: under a minute"          test "$(left 59)"   = "$NOLIMITS | cache: ${CRED}<1m$END"
assert "cache: the last second"         test "$(left 1)"    = "$NOLIMITS | cache: ${CRED}<1m$END"
COLD="$NOLIMITS | cache: ${CRED}cold"
assert "cache: cold when it expires"    test "$(left 0)"    = "$COLD, 101k to rewrite$END"
assert "cache: cold after it"           test "$(left -5000)" = "$COLD, 101k to rewrite$END"
assert "cache: cold, size not known"    test "$(cached '{"warm":true,"caching_observed":true,"expires_at":999999,"recache_tokens_if_cold":null}')" = "$COLD$END"
assert "cache: cold, no expiry time"    test "$(cached '{"warm":false,"caching_observed":true,"expires_at":null,"recache_tokens_if_cold":45200}')" = "$COLD, 45.2k to rewrite$END"
for c in null '{}' '"text"' '{"warm":false,"caching_observed":false,"expires_at":null,"recache_tokens_if_cold":45200}'; do
  assert "cache: nothing for $c" test "$(cached "$c")" = "$NOLIMITS"
  assert "cache: no stderr for $c" test ! -s "$TMP/err"
done

# --- tasks sync warning on line 3 (A8-A12)
# setsf <content>: the status file; clearsf: no file
setsf() { mkdir -p "$(dirname "$SF")"; rm -rf "$SF"; printf '%s\n' "$1" > "$SF"; }
clearsf() { rm -rf "$XDG_STATE_HOME/clauderaptor-tasks"; }
RED=$'\x1b[1;38;2;206;73;73m'
ago() { date -Iseconds -d "$1"; }   # ago "72 hours 5 minutes ago"
setsf "failed $(date -Iseconds): push failed: x"
raw="$(json | python3 "$SL")"
assert_contains "A8 failed: red warning" "$raw" "${RED}tasks sync failed"$'\x1b[0m'
assert_contains "A8 failed: after the 5h limit" "$(echo "$raw" | strip)" "5h: 70% - 2h 1m | tasks sync failed"
assert "A8 failed: still three lines" test "$(printf %s "$raw" | wc -l)" -eq 2
setsf "failed $(ago 'now - 10 days'): old"
out="$(json | python3 "$SL" | strip)"
assert_contains "A8 old failed still failed" "$out" "| tasks sync failed"
assert_not_contains "A8 old failed is not stale" "$out" "stale"
for c in "" "ok $(date -Iseconds)" "ok $(ago 'now + 1 day')" "ok $(ago 'now - 72 hours + 5 minutes')"; do
  if [ -z "$c" ]; then clearsf; else setsf "$c"; fi
  out="$(json | python3 "$SL" | strip)"
  assert_not_contains "A9 nothing for '${c:-no file}'" "$out" "tasks sync"
  assert "A9 line ends with the limit for '${c:-no file}'" test "${out##*$'\n'}" = "7d: 10% | 5h: 70% - 2h 1m"
done
setsf "ok $(ago 'now - 72 hours - 5 minutes')"
raw="$(json | python3 "$SL")"
assert_contains "A10 stale: red warning" "$raw" "${RED}tasks sync stale"$'\x1b[0m'
# A11: unreadable or unparseable files
bad() {   # bad <name> <setup command...>
  local name="$1"; shift
  clearsf; "$@"
  out="$(json | python3 "$SL" 2>"$TMP/err")"; rc=$?
  assert "A11 $name: exit 0" test "$rc" -eq 0
  assert "A11 $name: empty stderr" test ! -s "$TMP/err"
  assert_not_contains "A11 $name: no warning" "$out" "tasks sync"
  assert "A11 $name: two newlines" test "$(printf %s "$out" | wc -l)" -eq 2
}
for c in "" garbage ok "ok not-a-time" "ok 2026-11-26T09:00:00"; do bad "'$c'" setsf "$c"; done
bad "directory" mkdir -p "$SF"
# A12: the state folder
clearsf; mkdir -p "$HOME/.local/state/clauderaptor-tasks"
echo "failed $(date -Iseconds): x" > "$HOME/.local/state/clauderaptor-tasks/sync-status"
assert_contains "A12 XDG_STATE_HOME unset: HOME/.local/state" "$(json | env -u XDG_STATE_HOME python3 "$SL")" "tasks sync failed"
assert_contains "A12 XDG_STATE_HOME empty: HOME/.local/state" "$(json | XDG_STATE_HOME="" python3 "$SL")" "tasks sync failed"
mkdir -p "$TMP/empty-state"
assert_not_contains "A12 XDG_STATE_HOME elsewhere: not shown" "$(json | XDG_STATE_HOME="$TMP/empty-state" python3 "$SL")" "tasks sync"
rm -rf "$HOME/.local"

# --- --session-start hook (A13-A16)
hook() { printf '%s' "${2-}" | python3 "$SL" --session-start >"$TMP/hout" 2>"$TMP/herr"; HRC=$?; }   # hook _ <stdin>
START='{"hook_event_name":"SessionStart","source":"startup"}'
setsf "failed 2026-11-30T00:00:00+01:00: push failed: x"
hook _ "$START"
assert "A13 exit 0" test "$HRC" -eq 0
assert "A13 empty stderr" test ! -s "$TMP/herr"
assert "A13 one line, exactly the systemMessage" python3 -c '
import json, sys
t = open(sys.argv[1]).read()
assert t.count("\n") == 1
assert json.loads(t) == {"systemMessage": "tasks sync failed 2026-11-30T00:00: push failed: x"}' "$TMP/hout"
setsf "failed garbage"
hook _ "$START"
assert "A13 non-ISO time stays as written" python3 -c '
import json, sys
assert json.load(open(sys.argv[1])) == {"systemMessage": "tasks sync failed garbage"}' "$TMP/hout"
stale_t="$(ago 'now - 72 hours - 5 minutes')"
setsf "ok $stale_t"
hook _ "$START"
assert "A14 stale message" python3 -c '
import json, sys
assert json.load(open(sys.argv[1])) == {"systemMessage": "tasks sync stale: last ok " + sys.argv[2][:16]}' "$TMP/hout" "$stale_t"
setsf "ok $(ago 'now - 72 hours + 5 minutes')"
hook _ "$START"
assert "A14 just under 72h: no output" test ! -s "$TMP/hout"
# A15: nothing at all in every other case
for c in "ok $(date -Iseconds)" "" garbage ok "ok not-a-time" "ok 2026-11-26T09:00:00" NOFILE DIR; do
  case "$c" in NOFILE) clearsf ;; DIR) clearsf; mkdir -p "$SF" ;; *) setsf "$c" ;; esac
  for in in "$START" "not json" ""; do
    hook _ "$in"
    assert "A15 '$c' / '$in': no stdout" test ! -s "$TMP/hout"
    assert "A15 '$c' / '$in': no stderr" test ! -s "$TMP/herr"
    assert "A15 '$c' / '$in': exit 0" test "$HRC" -eq 0
  done
done
setsf "failed 2026-11-30T00:00:00+01:00: push failed: x"
for in in "not json" ""; do
  hook _ "$in"
  assert "A15 failed file, stdin '$in': still the JSON" grep -qF '"tasks sync failed 2026-11-30T00:00: push failed: x"' "$TMP/hout"
done
# a hook that can't write its output (stdout closed) still exits 0 with nothing on stderr
setsf "failed 2026-11-30T00:00:00+01:00: push failed: x"
python3 "$SL" --session-start <<< "$START" >&- 2>"$TMP/herr"; HRC=$?
assert "A15 stdout closed: exit 0" test "$HRC" -eq 0
assert "A15 stdout closed: empty stderr" test ! -s "$TMP/herr"
# A16: settings.json registers it
assert "A16 settings.json registers the hook" python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
e = d["hooks"]["SessionStart"]
assert len(e) == 1 and e[0]["matcher"] == "startup|resume"
assert e[0]["hooks"] == [{"type": "command", "command": "~/.claude/statusline.py --session-start"}]' "$ROOT/claude/settings.json"
assert "settings.json runs the status line, every 30 s while idle" python3 -c '
import json, sys
assert json.load(open(sys.argv[1]))["statusLine"] == {
    "type": "command", "command": "~/.claude/statusline.py", "refreshInterval": 30}' "$ROOT/claude/settings.json"
mkdir -p "$TMP/h/.claude"; ln -s "$SL" "$TMP/h/.claude/statusline.py"
cmd="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["hooks"]["SessionStart"][0]["hooks"][0]["command"])' "$ROOT/claude/settings.json")"
setsf "failed 2026-11-30T00:00:00+01:00: push failed: x"
out="$(echo "$START" | HOME="$TMP/h" XDG_STATE_HOME="$XDG_STATE_HOME" sh -c "$cmd")"
assert "A16 the registered command prints the message" test "$out" = '{"systemMessage": "tasks sync failed 2026-11-30T00:00: push failed: x"}'


# --- the weekly insights run's warning, next to the tasks sync's
IF="$XDG_STATE_HOME/clauderaptor/insights-status"
# setif <content>: the insights status file; clearif: no file
setif() { mkdir -p "$(dirname "$IF")"; rm -rf "$IF"; printf '%s\n' "$1" > "$IF"; }
clearif() { rm -rf "$XDG_STATE_HOME/clauderaptor"; }
line3() { local o; o="$(json | python3 "$SL" 2>"$TMP/err" | strip)"; printf '%s' "${o##*$'\n'}"; }
LIMITS_TEXT="7d: 10% | 5h: 70% - 2h 1m"
clearsf; setif "failed $(date -Iseconds): made up"
raw="$(json | python3 "$SL")"
assert_contains "insights failed: red" "$raw" "${RED}insights failed"$'\x1b[0m'
assert "insights failed: at the end of line 3" test "$(line3)" = "$LIMITS_TEXT | insights failed"
assert "insights failed: still three lines" test "$(printf %s "$raw" | wc -l)" -eq 2
setsf "failed $(date -Iseconds): x"
assert "both failed: tasks sync first" test "$(line3)" = "$LIMITS_TEXT | tasks sync failed | insights failed"
assert_contains "cache: before the warnings" \
  "$(echo '{"prompt_cache":{"caching_observed":true,"expires_at":1}}' | python3 "$SL" | strip)" "5h: -- | cache: cold | tasks sync failed"
raw="$(json | python3 "$SL")"
assert_contains "both failed: insights red too" "$raw" "${RED}insights failed"$'\x1b[0m'
setsf "ok $(ago 'now - 73 hours')"
assert "tasks stale, insights failed" test "$(line3)" = "$LIMITS_TEXT | tasks sync stale | insights failed"
clearsf
setif "failed $(date -Iseconds): a cut character $(printf '\303')"
assert "a reason that isn't UTF-8 still shows" test "$(line3)" = "$LIMITS_TEXT | insights failed"
# each file has its own stale limit
setif "ok $(ago 'now - 73 hours')"
assert "insights is not stale after 73 h" test "$(line3)" = "$LIMITS_TEXT"
setif "ok $(ago 'now - 216 hours + 5 minutes')"
assert "just under 216 h: nothing" test "$(line3)" = "$LIMITS_TEXT"
setif "ok $(ago 'now - 216 hours - 5 minutes')"
raw="$(json | python3 "$SL")"
assert_contains "over 216 h: red stale" "$raw" "${RED}insights stale"$'\x1b[0m'
assert "over 216 h: at the end of line 3" test "$(line3)" = "$LIMITS_TEXT | insights stale"
for c in "ok $(date -Iseconds)" NOFILE garbage "" ok "ok not-a-time" "ok 2026-11-26T09:00:00" DIR; do
  case "$c" in NOFILE) clearif ;; DIR) clearif; mkdir -p "$IF" ;; *) setif "$c" ;; esac
  assert "insights '$c': nothing" test "$(line3)" = "$LIMITS_TEXT"
  assert "insights '$c': no stderr" test ! -s "$TMP/err"
  hook _ "$START"
  assert "insights '$c': session start says nothing" test "$HRC" -eq 0 -a ! -s "$TMP/hout" -a ! -s "$TMP/herr"
done
clearif; mkdir -p "$HOME/.local/state/clauderaptor"
echo "failed $(date -Iseconds): x" > "$HOME/.local/state/clauderaptor/insights-status"
assert_contains "insights: XDG_STATE_HOME unset" "$(json | env -u XDG_STATE_HOME python3 "$SL" | strip)" "| insights failed"
assert_contains "insights: XDG_STATE_HOME empty" "$(json | XDG_STATE_HOME="" python3 "$SL" | strip)" "| insights failed"
assert_not_contains "insights: XDG_STATE_HOME elsewhere" "$(json | python3 "$SL")" "insights"
rm -rf "$HOME/.local"
# says <name> <message>: the hook prints one JSON line with exactly this message
says() {
  hook _ "$START"
  assert "$1: exit 0, no stderr" test "$HRC" -eq 0 -a ! -s "$TMP/herr"
  assert "$1" python3 -c '
import json, sys
t = open(sys.argv[1]).read()
assert t.count("\n") == 1
assert json.loads(t) == {"systemMessage": sys.argv[2]}' "$TMP/hout" "$2"
}
setif "failed 2026-12-28T06:12:33+01:00: the made-up reason: with a colon"
says "insights failed message" "insights failed 2026-12-28T06:12: the made-up reason: with a colon"
setif "failed garbage"
says "insights, not an ISO time: as written" "insights failed garbage"
stale_i="$(ago 'now - 216 hours - 5 minutes')"
setif "ok $stale_i"
says "insights stale message" "insights stale: last ok ${stale_i:0:16}"
setif "ok $(ago 'now - 216 hours + 5 minutes')"
hook _ "$START"
assert "insights just under 216 h: no message" test ! -s "$TMP/hout"
setsf "failed 2026-11-30T00:00:00+01:00: push failed: x"
setif "failed 2026-12-28T06:12:33+01:00: made up"
says "both failed: two lines, tasks sync first" \
  $'tasks sync failed 2026-11-30T00:00: push failed: x\ninsights failed 2026-12-28T06:12: made up'
clearif; says "only tasks sync, as before" "tasks sync failed 2026-11-30T00:00: push failed: x"

finish
