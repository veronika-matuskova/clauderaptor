# shellcheck shell=bash
# Tests for apps/stats/serve.py: servers on 127.0.0.1 port 0 over a stats db in the temp dir, talked to with
# python's http.client; open with msedge.exe and wslpath stubbed (the real Edge never starts). Every server the
# tests start is stopped at the end.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SV="$ROOT/apps/stats/serve.py"
ST="$ROOT/apps/stats/stats.py"
RP="$ROOT/apps/stats/report.py"
export TZ=UTC PR_QUEUE_DIR="$TMP/state" XDG_STATE_HOME="$TMP/xdg"
unset REVIEW_DIR STATS_EVENTS_FILE CLAUDERAPTOR_STATS_DIR CLAUDERAPTOR_WINDOWS_USER
# Never the real ~/.claude: the ingest reads transcripts from --projects, and $HOME is in the temp dir.
export HOME="$TMP/home"; unset CLAUDE_CONFIG_DIR
# Refresh's rebuild finds tasks.py (and kb/) through this checkout: the one under test, never ~/code/clauderaptor.
export CLAUDERAPTOR_DIR="$ROOT"
# The KB page reads this folder (made-up articles), never the user's private kb/ that git finds through the checkout.
export CLAUDERAPTOR_KB_DIR="$TMP/kbfx"; mkdir -p "$CLAUDERAPTOR_KB_DIR"
printf -- '---\ntitle: Served one\ndate: 2026-11-01\nquestion: Is it served?\ntags: [s]\n---\nBody.\n' >"$CLAUDERAPTOR_KB_DIR/served.md"
# The Tasks page reads these (a made-up folder, no store at first), never the real tasks/ or ~/.local/state/clauderaptor-tasks.
export CLAUDERAPTOR_TASKS_DIR="$TMP/tasksfx" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/tstate"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"
export STATS_EDGE="$TMP/no-edge/msedge.exe" STATS_WINDOWS_USERS_DIR="$TMP/users"  # never the real Edge
mkdir -p "$PR_QUEUE_DIR/reviews" "$HOME" "$TMP/projects/p" "$TMP/bin" "$TMP/users/alice/AppData/Local/Microsoft/Edge"
# git, as the ingest runs it in the queue's checkouts: it waits while $HOLD is a fifo, until the test writes to it.
mkdir -p "$TMP/gitbin" "$TMP/checkout" "$PR_QUEUE_DIR/repos/app"
cat > "$TMP/gitbin/git" <<EOF
#!/bin/sh
if [ -p "\$HOLD" ]; then cat "\$HOLD" >/dev/null; fi
exec $(command -v git) "\$@"
EOF
chmod +x "$TMP/gitbin/git"
echo "$TMP/checkout" > "$PR_QUEUE_DIR/repos/app/checkout"
export PATH="$TMP/gitbin:$PATH" HOLD="$TMP/hold"
# shellcheck disable=SC2329 # called by the trap
stop_servers() { local p; while read -r p; do kill -9 "$p" 2>/dev/null; done < <(cat "$TMP/pids" 2>/dev/null); rm -rf "$TMP"; }
trap stop_servers EXIT

SD="$XDG_STATE_HOME/clauderaptor-stats"; DB="$SD/stats.db"; OUT="$SD/report.html"; QS="$SD/queue-stats.html"
# event <n>: a merged branch feat/b<n>
event() { printf '{"v":1,"ts":"2026-10-0%dT10:00:00.000Z","event":"merged","repo":"app","branch":"feat/b%d","job_id":"%d-feat-b%d","pr":%d}\n' \
  "$1" "$1" "$1" "$1" "$1" >> "$PR_QUEUE_DIR/events.jsonl"; }
event 1
python3 -I -B "$ST" ingest --db "$DB" --projects "$TMP/projects" >/dev/null 2>&1
python3 -I -B "$RP" --db "$DB" --out "$OUT" >/dev/null 2>&1

# req <port> <method> <path> [Name: value]...: the status, the headers and the body. The Host is 127.0.0.1:<port>
# unless one is given; "Host:" alone sends none.
cat > "$TMP/req.py" <<'EOF'
import http.client, sys
port, method, path = int(sys.argv[1]), sys.argv[2], sys.argv[3]
hdrs = [(h.split(":", 1)[0], h.split(":", 1)[1].strip()) for h in sys.argv[4:]]
c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
if not any(k.lower() == "host" for k, _ in hdrs):
    c.putheader("Host", "127.0.0.1:%d" % port)
for k, v in hdrs:
    if v:
        c.putheader(k, v)
c.endheaders()
r = c.getresponse()
print(r.status)
for k, v in r.getheaders():
    print("%s: %s" % (k, v))
print()
print(r.read().decode("utf-8", "replace"))
EOF
req() { python3 -I -B "$TMP/req.py" "$@" 2>&1; }
code() { req "$@" | head -1; }
body() { req "$@" | sed '1,/^$/d'; }
# state <stats dir> <key>: serve.json's pid, port or token
state() { python3 -I -B -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1/serve.json" "$2" 2>/dev/null; }
# shellcheck disable=SC2329 # called through assert
gone() { for _ in $(seq 150); do
  [ -e "/proc/$1" ] && ! grep -q '^[0-9]* ([^)]*) Z' "/proc/$1/stat" 2>/dev/null || return 0; sleep 0.1; done; return 1; }
alive() { [ -e "/proc/$1" ] && ! grep -q '^[0-9]* ([^)]*) Z' "/proc/$1/stat" 2>/dev/null; }
# start_server <stats dir> [serve.py run args...]: a server in the background; sets PID, PORT and TOKEN
start_server() {
  local sd="$1"; shift
  python3 -I -B ${WRAP:+"$WRAP"} "$SV" run --db "$sd/stats.db" "$@" >"$sd.hs" 2>>"$sd.log" &
  PID=$!; echo "$PID" >> "$TMP/pids"
  for _ in $(seq 150); do grep -q '^ready ' "$sd.hs" 2>/dev/null && break; sleep 0.1; done
  PORT="$(state "$sd" port)"; TOKEN="$(state "$sd" token)"
}

echo "-- a server"
start_server "$SD" --projects "$TMP/projects" --idle 120
assert "says it is ready, with its port" test "$(cat "$SD.hs")" = "ready $PORT"
assert "serve.json has its pid" test "$(state "$SD" pid)" = "$PID"
assert "serve.json is 0600" test "$(stat -c %a "$SD/serve.json")" = 600
assert "a long token" test "${#TOKEN}" -ge 40
assert_not_contains "the token is not in the server's arguments" "$(tr '\0' ' ' < "/proc/$PID/cmdline")" "$TOKEN"
listen="$(python3 -I -B -c 'import sys
for f in ("/proc/net/tcp", "/proc/net/tcp6"):
    for l in open(f).readlines()[1:]:
        a = l.split()
        if a[3] == "0A" and int(a[1].split(":")[1], 16) == int(sys.argv[1]):
            print(a[1].split(":")[0])' "$PORT")"
assert "listens on 127.0.0.1 only" test "$listen" = 0100007F

echo "-- the page"
R="$(req "$PORT" GET "/?t=$TOKEN")"
assert "the right token: 200" test "$(head -1 <<<"$R")" = 200
csp="$(grep -i '^Content-Security-Policy:' <<<"$R")"
nonce="$(sed -n "s/.*'nonce-\([A-Za-z0-9_-]*\)'.*/\1/p" <<<"$csp")"
assert "the CSP header has a nonce" test "${#nonce}" -ge 16
assert_contains "and allows nothing else but inline styles, data: images and the server" "$csp" \
  "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; script-src 'nonce-$nonce'; connect-src 'self'; frame-ancestors 'none'"
assert_contains "the meta CSP has the same nonce" "$R" \
  "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; script-src 'nonce-$nonce'; connect-src 'self'\">"
assert "one script" test "$(grep -o '<script' <<<"$R" | wc -l)" -eq 1
assert_contains "and it carries the nonce" "$R" "<script nonce=\"$nonce\">(function () {"
assert_contains "with the token" "$R" "var T = \"$TOKEN\""
assert_contains "it posts /refresh" "$R" 'post("/refresh")'
assert_contains "and a heartbeat every 60 s" "$R" 'post("/heartbeat").catch(function () {}); }, 60000)'
assert_contains "the button, which the script shows" "$R" '<button id="refresh" type="button" hidden><svg '
assert_contains "the script shows it" "$R" "b.hidden = false;"
assert_contains "Last ingested in the header" "$R" '<div class="tools"><span class="sub">Last ingested: '
assert_not_contains "no inline handlers" "$R" " onclick="
assert_contains "not cached" "$R" "Cache-Control: no-store"
assert_contains "not in a frame" "$R" "X-Frame-Options: DENY"
assert_contains "no referrer (the URL holds the token)" "$R" "Referrer-Policy: no-referrer"
assert_contains "no sniffing" "$R" "X-Content-Type-Options: nosniff"
J="$(req "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN")"
assert_contains "a JSON reply: no sniffing" "$J" "X-Content-Type-Options: nosniff"
assert_contains "a JSON reply: no referrer" "$J" "Referrer-Policy: no-referrer"
nonce2="$(req "$PORT" GET "/?t=$TOKEN" | sed -n "s/^Content-Security-Policy:.*'nonce-\([A-Za-z0-9_-]*\)'.*/\1/p")"
assert "a new nonce for each page" test -n "$nonce2" -a "$nonce2" != "$nonce"
assert_contains "it is Queue now" "$R" '<title>Queue now · clauderaptor stats</title>'
# The sidebar's links on a served page point at the server, with its token.
assert "pages A10: the served sidebar's page links carry the token" test \
  "$(grep -o '<nav.*</nav>' <<<"$R" | grep -o 'href="[^"]*"' | sed -E 's/#[a-z-]+"$/"/' | sort | uniq -c | tr -s ' ' | tr '\n' '|')" = \
  " 1 href=\"/?t=$TOKEN\"| 1 href=\"/done.html?t=$TOKEN\"| 1 href=\"/kb.html?t=$TOKEN\"| 7 href=\"/queue-stats.html?t=$TOKEN\"| 1 href=\"/tasks.html?t=$TOKEN\"|"

# text_of <html>: its visible text on one line, tags gone
text_of() { python3 -I -B -c 'import html, re, sys
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", sys.argv[1]))))' "$1"; }

echo "-- the Queue stats page"
R="$(req "$PORT" GET "/queue-stats.html?t=$TOKEN")"
assert "pages A11: the right token: 200" test "$(head -1 <<<"$R")" = 200
csp="$(grep -i '^Content-Security-Policy:' <<<"$R")"
nonce="$(sed -n "s/.*'nonce-\([A-Za-z0-9_-]*\)'.*/\1/p" <<<"$csp")"
assert "pages A11: the CSP header has a nonce" test "${#nonce}" -ge 16
assert_contains "pages A11: the same CSP" "$csp" \
  "default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; script-src 'nonce-$nonce'; connect-src 'self'; frame-ancestors 'none'"
assert "pages A11: one script" test "$(grep -o '<script' <<<"$R" | wc -l)" -eq 1
assert_contains "pages A11: with the nonce" "$R" "<script nonce=\"$nonce\">(function () {"
assert_contains "pages A11: not in a frame" "$R" "X-Frame-Options: DENY"
assert_contains "pages A11: not cached" "$R" "Cache-Control: no-store"
assert_contains "pages A11: no referrer" "$R" "Referrer-Policy: no-referrer"
assert_contains "pages A11: it is Queue stats" "$R" '<title>Queue stats · clauderaptor stats</title>'
assert_contains "the page has the db's numbers" "$(text_of "$R")" "Agent cost found for 0 of 1 merged branches"
assert "pages A10: its sidebar's page links carry the token" test \
  "$(grep -o '<nav.*</nav>' <<<"$R" | grep -o 'href="[^"]*"' | sed -E 's/^href="#[a-z-]+"$/#/' | sort | uniq -c | tr -s ' ' | tr '\n' '|')" = \
  " 6 #| 1 href=\"/?t=$TOKEN\"| 1 href=\"/done.html?t=$TOKEN\"| 1 href=\"/kb.html?t=$TOKEN\"| 1 href=\"/queue-stats.html?t=$TOKEN\"| 1 href=\"/tasks.html?t=$TOKEN\"|"
assert "pages A12: no token: 403" test "$(code "$PORT" GET /queue-stats.html)" = 403
echo "-- the Tasks page (request 28, part 3)"
R="$(req "$PORT" GET "/tasks.html?t=$TOKEN")"
assert "tasks A15: /tasks.html with the token: 200" test "$(head -1 <<<"$R")" = 200
tn="$(sed -n "s/^Content-Security-Policy:.*'nonce-\([A-Za-z0-9_-]*\)'.*/\1/p" <<<"$R")"
assert "tasks A15: the CSP has a nonce" test "${#tn}" -ge 16
assert "tasks A15: one script, with that nonce" test "$(grep -c "<script nonce=\"$tn\">" <<<"$R")" -eq 1 -a "$(grep -o '<script' <<<"$R" | wc -l)" -eq 1
assert_contains "tasks A15: it is the Tasks page" "$R" '<title>Tasks · clauderaptor stats</title>'
assert "tasks A15: /tasks.html without a token: 403" test "$(code "$PORT" GET /tasks.html)" = 403
assert "tasks A15: /Tasks.html: 404" test "$(code "$PORT" GET "/Tasks.html?t=$TOKEN")" = 404
python3 -I -B "$ROOT/scripts/tasks.py" add-epic delta >/dev/null && python3 -I -B "$ROOT/scripts/tasks.py" add delta "Delta going" --status in-progress >/dev/null || echo "tasks.py failed"
assert_not_contains "tasks A15: before the refresh the new story is not there" "$(body "$PORT" GET "/tasks.html?t=$TOKEN")" 'Delta going'
echo "-- the Done page (request 36, part 2)"
R="$(req "$PORT" GET "/done.html?t=$TOKEN")"
assert "done A13: /done.html with the token: 200" test "$(head -1 <<<"$R")" = 200
assert_contains "done A13: it is the Done page" "$R" '<title>Done · clauderaptor stats</title>'
assert "done A13: /done.html without a token: 403" test "$(code "$PORT" GET /done.html)" = 403
echo "-- the KB page (request 33, part 3)"
R="$(req "$PORT" GET "/kb.html?t=$TOKEN")"
assert "A14: /kb.html with the token: 200" test "$(head -1 <<<"$R")" = 200
assert_contains "A14: it is the KB page, with the article's title" "$R" 'data-kb-title="Served one"'
assert "A14: with the nonce'd script" test "$(grep -c '<script nonce="' <<<"$R")" -eq 1
assert "A14: /kb.html without a token: 403" test "$(code "$PORT" GET /kb.html)" = 403
printf -- '---\ntitle: Added later\ndate: 2026-11-02\nquestion: Is it listed?\ntags: []\n---\nBody.\n' >"$CLAUDERAPTOR_KB_DIR/later.md"
assert_not_contains "A14: before the refresh the new article is not there" "$(body "$PORT" GET "/kb.html?t=$TOKEN")" 'Added later'
assert "pages A12: a wrong token: 403" test "$(code "$PORT" GET "/queue-stats.html?t=${TOKEN%?}x")" = 403
assert "pages A12: an empty token: 403" test "$(code "$PORT" GET "/queue-stats.html?t=")" = 403
assert "pages A12: another host: 403" test "$(code "$PORT" GET "/queue-stats.html?t=$TOKEN" "Host: evil.example:$PORT")" = 403
assert "pages A12: localhost:<port>: 200" test "$(code "$PORT" GET "/queue-stats.html?t=$TOKEN" "Host: localhost:$PORT")" = 200
for pth in /report.html /stats.db /../queue-stats.html /queue-stats.html/ /Queue-Stats.html /queue-stats.htm /x/queue-stats.html; do
  assert "pages A12: GET $pth with the token: 404" test "$(code "$PORT" GET "$pth?t=$TOKEN")" = 404
done
assert "pages A12: POST /queue-stats.html: 404" test "$(code "$PORT" POST /queue-stats.html "X-Raptor-Token: $TOKEN")" = 404

echo "-- the token"
assert "no token: 403" test "$(code "$PORT" GET /)" = 403
assert "a wrong token: 403" test "$(code "$PORT" GET "/?t=${TOKEN%?}x")" = 403
assert "an empty token: 403" test "$(code "$PORT" GET "/?t=")" = 403
assert "the token twice: 403" test "$(code "$PORT" GET "/?t=$TOKEN&t=$TOKEN")" = 403
assert "the token in a header doesn't open the page: 403" test "$(code "$PORT" GET / "X-Raptor-Token: $TOKEN")" = 403
assert "POST without a token: 403" test "$(code "$PORT" POST /refresh)" = 403
assert "POST with a wrong token: 403" test "$(code "$PORT" POST /refresh "X-Raptor-Token: x$TOKEN")" = 403
assert "POST with a query (the token in it): 404" test "$(code "$PORT" POST "/heartbeat?t=$TOKEN")" = 404
assert_contains "a 403 says only forbidden" "$(body "$PORT" GET /)" '{"ok": false, "error": "forbidden"}'

echo "-- the Host"
assert "localhost:<port>: 200" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: localhost:$PORT")" = 200
assert "another host name: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: evil.example:$PORT")" = 403
assert "a rebinding name: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: 127.0.0.1.evil.example:$PORT")" = 403
assert "another port: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: 127.0.0.1:1")" = 403
assert "no port: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: 127.0.0.1")" = 403
assert "no Host: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host:")" = 403
assert "two Hosts: 403" test "$(code "$PORT" GET "/?t=$TOKEN" "Host: 127.0.0.1:$PORT" "Host: evil.example")" = 403
assert "POST, another host: 403" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Host: evil.example:$PORT")" = 403

echo "-- the Origin"
assert "POST, no Origin: 200" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN")" = 200
assert "POST, the same origin: 200" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Origin: http://127.0.0.1:$PORT")" = 200
assert "localhost's own origin: 200" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Host: localhost:$PORT" "Origin: http://localhost:$PORT")" = 200
assert "another origin: 403" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Origin: http://evil.example")" = 403
assert "Origin null: 403" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Origin: null")" = 403
assert "the other name of the server: 403" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Origin: http://localhost:$PORT")" = 403
assert "https: 403" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Origin: https://127.0.0.1:$PORT")" = 403
assert "POST /refresh, another origin: 403" test "$(code "$PORT" POST /refresh "X-Raptor-Token: $TOKEN" "Origin: http://evil.example")" = 403

echo "-- other methods and paths"
for m in PUT DELETE PATCH HEAD OPTIONS; do
  assert "$m: 501" test "$(code "$PORT" "$m" "/?t=$TOKEN")" = 501
done
assert "POST /: 404" test "$(code "$PORT" POST / "X-Raptor-Token: $TOKEN")" = 404
assert "POST /other: 404" test "$(code "$PORT" POST /report.html "X-Raptor-Token: $TOKEN")" = 404
assert "GET /refresh: 404" test "$(code "$PORT" GET "/refresh?t=$TOKEN")" = 404
assert "GET /report.html: 404" test "$(code "$PORT" GET "/report.html?t=$TOKEN")" = 404
assert "GET /../stats.db: 404" test "$(code "$PORT" GET "/../stats.db?t=$TOKEN")" = 404
assert "a large body: 413" test "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN" "Content-Length: 5000")" = 413

echo "-- tickets"
tk="$(body "$PORT" POST /ticket "X-Raptor-Token: $TOKEN" | python3 -I -B -c 'import json, sys; print(json.load(sys.stdin)["ticket"])')"
assert "a ticket" test "${#tk}" -ge 40 -a "$tk" != "$TOKEN"
assert "no ticket without the token: 403" test "$(code "$PORT" POST /ticket)" = 403
assert "a ticket opens the page: 200" test "$(code "$PORT" GET "/?k=$tk")" = 200
assert "only once: 403" test "$(code "$PORT" GET "/?k=$tk")" = 403
assert "a made-up ticket: 403" test "$(code "$PORT" GET "/?k=${tk%?}x")" = 403
assert "the token as a ticket: 403" test "$(code "$PORT" GET "/?k=$TOKEN")" = 403
tk="$(body "$PORT" POST /ticket "X-Raptor-Token: $TOKEN" | python3 -I -B -c 'import json, sys; print(json.load(sys.stdin)["ticket"])')"
assert "pages A12: a ticket doesn't open /queue-stats.html: 403" test "$(code "$PORT" GET "/queue-stats.html?k=$tk")" = 403
assert "pages A12: and isn't used up there: it then opens /" test "$(code "$PORT" GET "/?k=$tk")" = 200
assert "pages A12: once" test "$(code "$PORT" GET "/?k=$tk")" = 403

echo "-- refresh picks up new data"
assert_contains "no sessions yet: no cost by role" "$(body "$PORT" GET "/queue-stats.html?t=$TOKEN")" '<h3>Estimated $ by role (estimate)</h3><p class="empty">no data yet</p>'
assert_contains "the queue: nothing yet" "$(body "$PORT" GET "/?t=$TOKEN")" '<div class="repo-head"><h3>app</h3></div><p class="empty">Nothing running or queued.</p>'
event 2
# a branch queued since: Queue now reads the queue's files at each rebuild
mkdir -p "$PR_QUEUE_DIR/repos/app/queue"
printf 'worktree=/w\nbranch=feat/now-queued\ntype=feat\ndescription=d\nreview=\ntests=\n' \
  > "$PR_QUEUE_DIR/repos/app/queue/$(date +%s)000000000-feat-now-queued.job"
# a transcript in --projects: the ingest reads it from there ($HOME/.claude/projects stays empty)
printf '%s\n' '{"type":"assistant","timestamp":"2026-10-02T10:00:00.000Z","sessionId":"s1","cwd":"/x","message":{"id":"m1","model":"claude-opus-4-1","usage":{"input_tokens":5,"output_tokens":7}}}' \
  > "$TMP/projects/p/s1.jsonl"
R="$(req "$PORT" POST /refresh "X-Raptor-Token: $TOKEN" "Origin: http://127.0.0.1:$PORT")"
assert "200" test "$(head -1 <<<"$R")" = 200
assert_contains "ok" "$R" '{"ok": true, "message": "refreshed"}'
assert_contains "pages A14: the stats page has the new numbers" "$(text_of "$(body "$PORT" GET "/queue-stats.html?t=$TOKEN")")" "Agent cost found for 0 of 2 merged branches"
assert_contains "pages A14: and so does its file" "$(text_of "$(cat "$QS")")" "Agent cost found for 0 of 2 merged branches"
assert_contains "the page shows the queue as it is now" "$(body "$PORT" GET "/?t=$TOKEN")" \
  '<h4>Queued</h4><ol class="q"><li><span class="qb">feat/now-queued</span><span class="when">waiting '
assert_contains "and its header counts it" "$(body "$PORT" GET "/?t=$TOKEN")" '<h3>app</h3><span class="badge">1 queued</span>'
assert_not_contains "and no longer says it is empty" "$(body "$PORT" GET "/?t=$TOKEN")" "Nothing running or queued."
assert_not_contains "which has no script" "$(cat "$OUT")" "<script"
assert "and stays 0600" test "$(stat -c %a "$OUT")" = 600
assert_not_contains "pages A14: the stats file has no script" "$(cat "$QS")" "<script"
assert "pages A14: and stays 0600" test "$(stat -c %a "$QS")" = 600
assert_contains "the ingest read --projects: a session's cost by role" "$(body "$PORT" GET "/queue-stats.html?t=$TOKEN")" '<h3>Estimated $ by role (estimate)</h3><svg'
assert_contains "tasks A15: after the refresh, /tasks.html shows the added story as a card in Now" "$(body "$PORT" GET "/tasks.html?t=$TOKEN" | grep -oP '<section id="now".*?</section>' | grep -o '<span class="task-title">[^<]*</span>')" '<span class="task-title">Delta going</span>'
assert_contains "A14: after the refresh, /kb.html lists the added article" "$(body "$PORT" GET "/kb.html?t=$TOKEN")" 'data-kb-title="Added later"'
assert_contains "the page shows a failed refresh's error, and reloads only on ok" "$(body "$PORT" GET "/?t=$TOKEN")" \
  'if (r.ok && j.ok) { location.reload(); return; }
        say("Refresh failed: " + (j.error || "HTTP " + r.status));'

echo "-- a failed refresh"
cp "$DB" "$TMP/db.bak"
echo "not a db" > "$DB"
R="$(req "$PORT" POST /refresh "X-Raptor-Token: $TOKEN")"
assert "500" test "$(head -1 <<<"$R")" = 500
assert_contains "a short error" "$R" '{"ok": false, "error": "the ingest failed (exit 1); see serve.log in the stats folder"}'
assert_not_contains "no traceback" "$R" "Traceback"
assert_not_contains "no path" "$(sed '1,/^$/d' <<<"$R")" "/"
assert_contains "the log has the details" "$(cat "$SD.log")" "Traceback"
cp "$TMP/db.bak" "$DB"
assert "and the next refresh works" test "$(code "$PORT" POST /refresh "X-Raptor-Token: $TOKEN")" = 200

echo "-- a failed rebuild, a missing report, a file that is not a report"
mv "$OUT" "$TMP/report.bak"; mkdir "$OUT"  # report.py can't replace a folder
R="$(req "$PORT" POST /refresh "X-Raptor-Token: $TOKEN")"
assert "a failed rebuild: 500" test "$(head -1 <<<"$R")" = 500
assert_contains "says so" "$R" '{"ok": false, "error": "the rebuild failed (exit 1); see serve.log in the stats folder"}'
rmdir "$OUT"
R="$(req "$PORT" GET "/?t=$TOKEN")"
assert "no report file: 503" test "$(head -1 <<<"$R")" = 503
assert_contains "says to run raptor-stats" "$R" "no report yet: run raptor-stats"
echo '<html><body>not the report</body></html>' > "$OUT"
R="$(req "$PORT" GET "/?t=$TOKEN")"
assert "a file that is not a report page: 500" test "$(head -1 <<<"$R")" = 500
assert_contains "says so" "$R" "the report file is not a report page"
assert_not_contains "and doesn't serve it" "$R" "not the report"
mv "$TMP/report.bak" "$OUT"
assert "the report again: 200" test "$(code "$PORT" GET "/?t=$TOKEN")" = 200
mv "$QS" "$TMP/stats.bak"
R="$(req "$PORT" GET "/queue-stats.html?t=$TOKEN")"
assert "pages A13: no stats file: 503" test "$(head -1 <<<"$R")" = 503
assert "pages A13: says to run raptor-stats" test "$(sed '1,/^$/d' <<<"$R")" = "no report yet: run raptor-stats"
assert "pages A13: while / still opens" test "$(code "$PORT" GET "/?t=$TOKEN")" = 200
echo '<html><body>not the stats page</body></html>' > "$QS"
R="$(req "$PORT" GET "/queue-stats.html?t=$TOKEN")"
assert "pages A13: a stats file that is not a report page: 500" test "$(head -1 <<<"$R")" = 500
assert "pages A13: says so" test "$(sed '1,/^$/d' <<<"$R")" = "the report file is not a report page: run raptor-stats"
assert_not_contains "pages A13: and doesn't serve it" "$R" "not the stats page"
mv "$TMP/stats.bak" "$QS"
assert "pages A13: the stats page again: 200" test "$(code "$PORT" GET "/queue-stats.html?t=$TOKEN")" = 200

echo "-- one refresh at a time"
mkfifo "$HOLD"  # the ingest's git waits on it until the test writes
cat > "$TMP/conc.py" <<'EOF'
import errno, http.client, os, sys, threading, time
port, token, fifo = int(sys.argv[1]), sys.argv[2], sys.argv[3]
def req(method, path, **kw):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    c.request(method, path, **kw)
    r = c.getresponse()
    return r.status, r.read().decode()
first = {}
t = threading.Thread(target=lambda: first.update(r=req("POST", "/refresh", headers={"X-Raptor-Token": token})))
t.start()
fd, deadline = None, time.monotonic() + 30
while fd is None and time.monotonic() < deadline:  # opens once the ingest's git waits on it
    try:
        fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
    except OSError as e:
        if e.errno != errno.ENXIO:
            raise
        time.sleep(0.05)
if fd is None:
    sys.exit("the ingest never ran git")
second = req("POST", "/refresh", headers={"X-Raptor-Token": token})
page = req("GET", "/?t=" + token)[0]
beat = req("POST", "/heartbeat", headers={"X-Raptor-Token": token})[0]
os.unlink(fifo)  # the ingest's next git calls don't wait
os.write(fd, b"go\n")
os.close(fd)
t.join(60)
print("first %s / second %s %s / page %s / heartbeat %s" % (first.get("r", ("none",))[0], second[0], second[1], page, beat))
EOF
out="$(timeout 90 python3 -I -B "$TMP/conc.py" "$PORT" "$TOKEN" "$HOLD" 2>&1)"
assert_contains "a second refresh while one runs: 409, and the first one finishes" "$out" \
  'first 200 / second 409 {"ok": false, "error": "a refresh is already running"} / page 200 / heartbeat 200'
rm -f "$HOLD"
assert "after it, a refresh runs again" test "$(code "$PORT" POST /refresh "X-Raptor-Token: $TOKEN")" = 200

echo "-- the log"
assert_not_contains "no token in the log" "$(cat "$SD.log")" "$TOKEN"
assert_not_contains "no ticket in the log" "$(cat "$SD.log")" "$tk"
assert_contains "but the requests" "$(cat "$SD.log")" "GET / 200"
assert_contains "pages A12: and the stats page's" "$(cat "$SD.log")" "GET /queue-stats.html 200"

echo "-- stops"
kill "$PID"
assert "on SIGTERM" gone "$PID"
assert "and removes serve.json" test ! -e "$SD/serve.json"

echo "-- --out elsewhere: the other pages are read from next to it"
SD3="$TMP/xdg3/clauderaptor-stats"; mkdir -p "$SD3" "$TMP/xo"; cp "$DB" "$SD3/"
python3 -I -B "$RP" --db "$DB" --out "$TMP/xo/x.html" >/dev/null 2>&1
start_server "$SD3" --out "$TMP/xo/x.html" --idle 120
R="$(req "$PORT" GET "/queue-stats.html?t=$TOKEN")"
assert "pages A11: 200 from <dir>/queue-stats.html (none in the stats folder)" test "$(head -1 <<<"$R")" = 200 -a ! -e "$SD3/queue-stats.html"
assert_contains "pages A11: Cost per merged branch" "$R" "<h3>Cost per merged branch</h3>"
assert_contains "pages A11: / is x.html" "$(body "$PORT" GET "/?t=$TOKEN")" '<title>Queue now · clauderaptor stats</title>'
mv "$TMP/xo/queue-stats.html" "$TMP/xo/moved.html"
assert "pages A11: and it is that file: gone, 503" test "$(code "$PORT" GET "/queue-stats.html?t=$TOKEN")" = 503
kill "$PID"; gone "$PID"

echo "-- Refresh's rebuild gets CLAUDERAPTOR_DIR (request 37, part 1)"
CD8="$TMP/cd8"; mkdir -p "$CD8/scripts" "$CD8/kb" "$TMP/tfx8"; cp "$ROOT/scripts/tasks.py" "$CD8/scripts/"
printf -- '---\ntitle: From the checkout kb\ndate: 2026-11-05\nquestion: Found?\ntags: []\n---\nBody.\n' >"$CD8/kb/a.md"
CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/tstate8" CLAUDERAPTOR_TASKS_DIR="$TMP/tfx8" python3 -I -B "$CD8/scripts/tasks.py" add-epic eta >/dev/null \
  && CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/tstate8" CLAUDERAPTOR_TASKS_DIR="$TMP/tfx8" python3 -I -B "$CD8/scripts/tasks.py" add eta "Eta going" --status in-progress >/dev/null || echo "tasks.py failed"
SD8="$TMP/xdg8/clauderaptor-stats"; mkdir -p "$SD8"; cp "$DB" "$SD8/"
CLAUDERAPTOR_DIR="$CD8" CLAUDERAPTOR_KB_DIR="" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/tstate8" CLAUDERAPTOR_TASKS_DIR="$TMP/tfx8" start_server "$SD8" --idle 120
assert "A8: a refresh with CLAUDERAPTOR_DIR: 200" test "$(code "$PORT" POST /refresh "X-Raptor-Token: $TOKEN")" = 200
assert_contains "A8: the Tasks page shows that store's story" "$(body "$PORT" GET "/tasks.html?t=$TOKEN")" '<span class="task-title">Eta going</span>'
assert_contains "A8: the KB page shows that checkout's article" "$(body "$PORT" GET "/kb.html?t=$TOKEN")" 'data-kb-title="From the checkout kb"'
kill "$PID"; gone "$PID"

echo "-- idle timeout"
SD2="$TMP/xdg2/clauderaptor-stats"; mkdir -p "$SD2"; cp "$DB" "$OUT" "$SD2/"
start_server "$SD2" --idle 1
assert "it starts" alive "$PID"
assert "it stops after --idle seconds without a request" gone "$PID"
assert "and removes serve.json" test ! -e "$SD2/serve.json"
assert_contains "and says why" "$(cat "$SD2.log")" "idle for 1 s: stopping"
start_server "$SD2" --idle 2
end=$(($(date +%s%N) + 6000000000)); beats=0; up=1
while [ "$(date +%s%N)" -lt "$end" ]; do  # 3 times --idle, a heartbeat every 0.5 s
  [ "$(code "$PORT" POST /heartbeat "X-Raptor-Token: $TOKEN")" = 200 ] || { up=0; break; }
  beats=$((beats + 1)); sleep 0.5
done
assert "heartbeats keep it up past --idle" test "$up" -eq 1 -a "$beats" -ge 4
assert "and it is still up" alive "$PID"
assert "then it stops" gone "$PID"
start_server "$SD2" --idle 2
end=$(($(date +%s%N) + 8000000000))
while [ "$(date +%s%N)" -lt "$end" ] && alive "$PID"; do  # requests that fail the token check don't count
  code "$PORT" POST /heartbeat "X-Raptor-Token: wrong" >/dev/null; sleep 0.5
done
assert "requests without the token don't keep it up: it stops while they come" test -z "$(alive "$PID" && echo up)"
gone "$PID"

echo "-- a refresh longer than --idle"
: > "$SD2.log"
start_server "$SD2" --idle 2
mkfifo "$HOLD"
cat > "$TMP/long.py" <<'EOF'
import errno, http.client, os, sys, threading, time
port, token, fifo = int(sys.argv[1]), sys.argv[2], sys.argv[3]
res = {}
def refresh():
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    c.request("POST", "/refresh", headers={"X-Raptor-Token": token})
    res["status"] = c.getresponse().status
t = threading.Thread(target=refresh)
t.start()
fd, deadline = None, time.monotonic() + 30
while fd is None and time.monotonic() < deadline:
    try:
        fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
    except OSError as e:
        if e.errno != errno.ENXIO:
            raise
        time.sleep(0.05)
if fd is None:
    sys.exit("the ingest never ran git")
time.sleep(5)  # the ingest is held for over twice --idle, with no other request
os.unlink(fifo)
os.write(fd, b"go\n")
os.close(fd)
t.join(60)
print("refresh", res.get("status"))
EOF
out="$(timeout 90 python3 -I -B "$TMP/long.py" "$PORT" "$TOKEN" "$HOLD" 2>&1)"
assert_contains "the refresh answers" "$out" "refresh 200"
assert_not_contains "the idle watch left the server alone while it ran" "$(cat "$SD2.log")" "stopping"
assert "the server is still up right after it" alive "$PID"
assert "and stops when idle after it" gone "$PID"
rm -f "$HOLD"

echo "-- open: a new server, then the same one again"
cat > "$TMP/bin/wslpath" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -w ] || exit 1
p="$2"; printf '%s\n' "\\\\wsl.localhost\\Ubuntu${p//\//\\}"
EOF
cat > "$TMP/bin/msedge.exe" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$EDGE_ARGV.tmp"; mv "$EDGE_ARGV.tmp" "$EDGE_ARGV"
EOF
chmod +x "$TMP/bin/wslpath" "$TMP/bin/msedge.exe"
export EDGE_ARGV="$TMP/edge.argv"
# shellcheck disable=SC2329 # called through assert
wait_argv() { for _ in $(seq 50); do [ -f "$EDGE_ARGV" ] && return 0; sleep 0.1; done; return 1; }
sopen() { PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/bin/msedge.exe" python3 -I -B "$SV" open --db "$DB" --idle 60 "$@" 2>&1; }
out="$(sopen --idle 61 --projects "$TMP/projects")"; rc=$?
P1="$(state "$SD" pid)"; PORT="$(state "$SD" port)"; TOKEN="$(state "$SD" token)"; echo "$P1" >> "$TMP/pids"
assert "exit 0" test "$rc" -eq 0
assert_contains "starts a server" "$out" "report: serving it at http://127.0.0.1:$PORT/ (pid $P1; it stops 61 s after its last request)"
args="$(tr '\0' '\n' < "/proc/$P1/cmdline")"
assert_contains "and passes it --idle" "$args" $'\n--idle\n61\n'
assert_contains "and --projects" "$args" $'\n--projects\n'"$TMP/projects"
assert_contains "and opens Edge" "$out" "report: opening it in an Edge app window"
assert "the server runs" alive "$P1"
assert "Edge started" wait_argv
argv="$(cat "$EDGE_ARGV")"
assert_contains "with a ticket link to the server" "$argv" "--app=http://127.0.0.1:$PORT/?k="
assert_contains "and the app's profile" "$argv" "--user-data-dir=\\\\wsl.localhost\\Ubuntu${TMP//\//\\}\\users\\alice\\AppData\\Local\\clauderaptor-stats\\stats-profile"
assert_not_contains "never the token" "$argv" "$TOKEN"
assert_not_contains "nor in the output" "$out" "$TOKEN"
tk1="$(sed -n 's/^--app=.*?k=//p' "$EDGE_ARGV")"
assert "the ticket opens the page" test "$(code "$PORT" GET "/?k=$tk1")" = 200
assert "once" test "$(code "$PORT" GET "/?k=$tk1")" = 403
assert "serve.log is 0600" test "$(stat -c %a "$SD/serve.log")" = 600
assert "serve.lock is 0600" test "$(stat -c %a "$SD/serve.lock")" = 600
assert_not_contains "serve.log has no token" "$(cat "$SD/serve.log")" "$TOKEN"
assert_not_contains "nor the ticket" "$(cat "$SD/serve.log")" "$tk1"
rm -f "$EDGE_ARGV"
out="$(sopen)"; rc=$?
assert "again: exit 0" test "$rc" -eq 0
assert_contains "reuses the running server" "$out" "report: reusing the server at http://127.0.0.1:$PORT/ (pid $P1)"
assert "still one server" test "$(state "$SD" pid)" = "$P1"
assert "Edge started again" wait_argv
tk2="$(sed -n 's/^--app=.*?k=//p' "$EDGE_ARGV")"
assert_contains "on the same port" "$(cat "$EDGE_ARGV")" "--app=http://127.0.0.1:$PORT/?k="
assert "with a new ticket" test -n "$tk2" -a "$tk2" != "$tk1"
assert "which works" test "$(code "$PORT" GET "/?k=$tk2")" = 200

echo "-- open: a server that is gone"
kill -9 "$P1"; assert "killed" gone "$P1"
assert "leaves its serve.json" test -f "$SD/serve.json"
rm -f "$EDGE_ARGV"
out="$(sopen)"; rc=$?
P2="$(state "$SD" pid)"; echo "$P2" >> "$TMP/pids"
assert "exit 0" test "$rc" -eq 0
assert_contains "starts a new one" "$out" "report: serving it at"
assert "another pid" test -n "$P2" -a "$P2" != "$P1"
assert "it runs" alive "$P2"
echo '{"pid": '"$P2"', "port": '"$(state "$SD" port)"', "token": "wrong-token-wrong-token"}' > "$SD/serve.json"
out="$(sopen)"
P3="$(state "$SD" pid)"; echo "$P3" >> "$TMP/pids"
assert_contains "a server that doesn't take serve.json's token is not reused" "$out" "report: serving it at"
assert "another pid again" test -n "$P3" -a "$P3" != "$P2"
sleep 3  # a signalled server would have stopped by now
assert "A5: and the one that did not answer is not signalled" alive "$P2"
kill "$P2"; assert "the old one stops" gone "$P2"
assert "and leaves the new one's serve.json alone" test "$(state "$SD" pid)" = "$P3"
kill "$P3"; assert "the new one stops" gone "$P3"
assert "and removes its serve.json" test ! -e "$SD/serve.json"

echo "-- open: two at the same time"
# The stub wslpath first on the PATH, also where there is none (CI): the missing msedge.exe is what open reports.
PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/no-edge/msedge.exe" python3 -I -B "$SV" open --db "$DB" --idle 60 >"$TMP/o1" 2>&1 &
o1=$!
PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/no-edge/msedge.exe" python3 -I -B "$SV" open --db "$DB" --idle 60 >"$TMP/o2" 2>&1 &
o2=$!
wait "$o1" "$o2"
P4="$(state "$SD" pid)"; echo "$P4" >> "$TMP/pids"
both="$(cat "$TMP/o1" "$TMP/o2")"
assert "one server for both" test "$(grep -c '^report: serving it at' <<<"$both")" -eq 1 -a "$(grep -c "^report: reusing the server at .* (pid $P4)" <<<"$both")" -eq 1
url="$(sed -n 's/^report: open \(http:[^ ]*\) in a browser.*/\1/p' "$TMP/o1")"
assert_contains "outside WSL: a link to open" "$(cat "$TMP/o1")" "the link works once, for 120 s (an Edge app window opens only under WSL: $TMP/no-edge/msedge.exe not found)"
PORT="$(state "$SD" port)"
assert "which opens the page" test "$(code "$PORT" GET "${url#http://127.0.0.1:"$PORT"}")" = 200
kill "$P4"; assert "stops" gone "$P4"

echo "-- open: no wslpath"
mkdir -p "$TMP/pyonly"; ln -s "$(command -v python3)" "$TMP/pyonly/python3"
rm -f "$EDGE_ARGV"
out="$(PATH="$TMP/pyonly" STATS_EDGE="$TMP/bin/msedge.exe" "$TMP/pyonly/python3" -I -B "$SV" open --db "$DB" --idle 60 2>&1)"; rc=$?
P5="$(state "$SD" pid)"; echo "$P5" >> "$TMP/pids"; PORT="$(state "$SD" port)"
assert "exit 0" test "$rc" -eq 0
assert_contains "says wslpath is missing" "$out" "(an Edge app window opens only under WSL: wslpath not found)"
url="$(sed -n 's/^report: open \(http:[^ ]*\) in a browser.*/\1/p' <<<"$out")"
assert "and its link opens the page" test "$(code "$PORT" GET "${url#http://127.0.0.1:"$PORT"}")" = 200
assert "and starts no Edge" test ! -e "$EDGE_ARGV"
kill "$P5"; assert "stops" gone "$P5"

echo "-- open: refusals start no server"
mkdir -p "$TMP/users/bob/AppData/Local/Microsoft/Edge"
rm -f "$EDGE_ARGV"
out="$(sopen)"; rc=$?
assert "several Windows users: exit 2" test "$rc" -eq 2
assert_contains "names them" "$out" "several Windows users have an Edge folder (alice, bob)"
assert "no server started" test ! -e "$SD/serve.json"
assert "and no Edge" test ! -e "$EDGE_ARGV"
out="$(sopen --windows-user bob --out "$TMP/none.html")"; rc=$?
assert "no report file: exit 2" test "$rc" -eq 2
assert_contains "says to make it" "$out" "no report at $TMP/none.html"
out="$(python3 -I -B "$SV" open --db "$TMP/nodb/stats.db" 2>&1)"; rc=$?
assert "no db: exit 2" test "$rc" -eq 2
assert_contains "says to ingest" "$out" "no stats db at $TMP/nodb/stats.db"
git init -q "$TMP/repo"; mkdir -p "$TMP/repo/st"; cp "$DB" "$TMP/repo/st/"
out="$(python3 -I -B "$SV" run --db "$TMP/repo/st/stats.db" 2>&1)"; rc=$?
assert "a stats folder inside a git work tree: exit 2" test "$rc" -eq 2
assert_contains "says why" "$out" "inside the git work tree $TMP/repo"
assert "and writes nothing there" test ! -e "$TMP/repo/st/serve.json"

echo "-- a ticket expires"
out="$(python3 -I -B -c 'import importlib.util, sys
s = importlib.util.spec_from_file_location("serve", sys.argv[1]); m = importlib.util.module_from_spec(s)
s.loader.exec_module(m)
m.TICKET_TTL = 0
srv = m.Server("db", "out", None, 60)
print(srv.use_ticket(srv.new_ticket()))
m.TICKET_TTL = 60
t = srv.new_ticket()
print(srv.use_ticket(t), srv.use_ticket(t))
srv.server_close()' "$SV" 2>&1)"
assert_contains "an expired ticket is refused; one in time works once" "$out" $'False\nTrue False'

echo "-- open: a server running old code"
# A copy of the stats app in the temp dir, so HERE is the copy: only the copy is changed, never the checkout.
APP="$TMP/app"; cp -r "$ROOT/apps/stats" "$APP"; find "$APP" -name __pycache__ -prune -exec rm -rf {} +
sopen2() { PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/bin/msedge.exe" python3 -I -B "$APP/serve.py" open --db "$DB" --idle 60 --windows-user alice 2>&1; }
cur() { state "$SD" "$1"; }
reg() { cur pid >> "$TMP/pids"; }
UPD="the stats app was updated: run raptor-stats again"
rm -f "$EDGE_ARGV"
out="$(sopen2)"; reg; Q1="$(cur pid)"; QP="$(cur port)"
assert_contains "the copy starts a server" "$out" "report: serving it at http://127.0.0.1:$QP/ (pid $Q1;"
assert "A1: serve.json has a 64-hex-character code" test "$(python3 -I -B -c 'import json, re, sys; print(bool(re.fullmatch("[0-9a-f]{64}", json.load(open(sys.argv[1]))["code"])))' "$SD/serve.json")" = True
out="$(sopen2)"
assert_contains "A1: the same code: reuses the server" "$out" "report: reusing the server at http://127.0.0.1:$QP/ (pid $Q1)"
assert_not_contains "A1: no replacing line" "$out" "replacing"
assert "A1: the same pid in serve.json" test "$(cur pid)" = "$Q1"
touch "$APP/report.py"
out="$(sopen2)"
assert_contains "A4: only the mtime changed: reuses" "$out" "report: reusing the server"
assert_not_contains "A4: and does not replace" "$out" "replacing"
echo "x = 1" > "$APP/extra.py"
out="$(sopen2)"; rc=$?; reg; Q2="$(cur pid)"
assert "A4: a new .py file: exit 0" test "$rc" -eq 0
assert_contains "A4: a new .py file replaces the server" "$out" "report: the stats app was updated: replacing the server at http://127.0.0.1:$QP/ (pid $Q1)"
assert "A4: the old one is gone" gone "$Q1"
assert "A4: a new pid" test "$Q2" != "$Q1"
mv "$APP/extra.py" "$APP/extrb.py"
out="$(sopen2)"; rc=$?; reg; Q2b="$(cur pid)"
assert "A4: a renamed .py file (same bytes, same place in the order): exit 0" test "$rc" -eq 0
assert_contains "A4: the name is part of the fingerprint: replaces" "$out" "report: the stats app was updated: replacing the server at"
assert "A4: the old one is gone (renamed)" gone "$Q2"
rm -f "$APP/extrb.py"
out="$(sopen2)"; reg; Q2c="$(cur pid)"
assert_contains "A4: a removed .py file replaces too" "$out" "report: the stats app was updated: replacing the server at"
assert "A4: the old one is gone (removed)" gone "$Q2b"
# an unreadable file (a dangling link, sorted last), added under a running server whose code matched
ln -s "$TMP/nowhere" "$APP/zz.py"
r="$(req "$(cur port)" POST /refresh "X-Raptor-Token: $(cur token)")"
assert "A4: a running server whose code became unreadable: refresh is 409" test "$(head -1 <<<"$r")" = 409
assert_contains "A4: with the message" "$r" "$UPD"
out="$(sopen2)"; rc=$?; reg; Q3="$(cur pid)"
assert "A4: an unreadable .py file: exit 0" test "$rc" -eq 0
assert_contains "A4: it replaces the server" "$out" "report: the stats app was updated: replacing the server at"
assert_contains "A4: and serves a new one" "$out" "report: serving it at"
assert "A4: the old one is gone (2)" gone "$Q2c"
out="$(sopen2)"; rc=$?; reg; Q3b="$(cur pid)"
assert "A4: still unreadable, so none matches: exit 0" test "$rc" -eq 0
assert_contains "A4: a server that started with unreadable code is replaced again" "$out" "replacing the server"
assert "A4: and it is gone" gone "$Q3"
rm -f "$APP/zz.py"
out="$(sopen2)"; reg; Q4="$(cur pid)"
assert_contains "A4: readable again: replaces the server that could not read its code" "$out" "replacing the server"
assert "and is gone" gone "$Q3b"
# A2, A7
rm -f "$EDGE_ARGV"; QP="$(cur port)"
echo "# changed" >> "$APP/report.py"
out="$(PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/bin/msedge.exe" timeout 30 python3 -I -B "$APP/serve.py" open --db "$DB" --idle 60 --windows-user alice 2>&1)"; rc=$?
reg; Q5="$(cur pid)"; NP="$(cur port)"
assert "A2/A7: exit 0, not a timeout" test "$rc" -eq 0
assert_contains "A2: says it replaces the server" "$out" "report: the stats app was updated: replacing the server at http://127.0.0.1:$QP/ (pid $Q4)"
assert_contains "A2: then serves a new one" "$out" "report: serving it at http://127.0.0.1:$NP/ (pid $Q5;"
assert "A2: a new pid" test "$Q5" != "$Q4"
assert "A2/A7: the old pid is gone" gone "$Q4"
assert "A2: Edge started" wait_argv
assert_contains "A2: Edge opened on the new port" "$(cat "$EDGE_ARGV")" "--app=http://127.0.0.1:$NP/?k="
assert "A2: serve.json is still the new server's" test "$(cur pid)" = "$Q5"
# A3
python3 -I -B -c 'import json, sys; d = json.load(open(sys.argv[1])); del d["code"]; json.dump(d, open(sys.argv[1], "w"))' "$SD/serve.json"
out="$(sopen2)"; reg; Q6="$(cur pid)"
assert_contains "A3: a serve.json without code is replaced" "$out" "report: the stats app was updated: replacing the server at http://127.0.0.1:$NP/ (pid $Q5)"
assert "A3: the old pid is gone" gone "$Q5"
# A6
(true) & DEAD=$!; wait "$DEAD"
python3 -I -B -c 'import json, sys; d = json.load(open(sys.argv[1])); json.dump({"pid": int(sys.argv[2]), "port": d["port"], "token": d["token"]}, open(sys.argv[1], "w"))' "$SD/serve.json" "$DEAD"
out="$(sopen2)"; rc=$?; reg; Q7="$(cur pid)"
assert "A6: a pid that can't be signalled: exit 0" test "$rc" -eq 0
assert_contains "A6: a new server is started" "$out" "report: serving it at"
assert "A6: serve.json has the new pid" test "$Q7" != "$DEAD" -a "$Q7" != "$Q6"
kill "$Q6" 2>/dev/null; assert "A6: (the previous server is stopped)" gone "$Q6"
assert "A6: and the new server's serve.json stays" test "$(cur pid)" = "$Q7"
# A8
echo "# changed again" >> "$APP/report.py"
PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/no-edge/msedge.exe" python3 -I -B "$APP/serve.py" open --db "$DB" --idle 60 --windows-user alice >"$TMP/q1" 2>&1 &
qo1=$!
PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/no-edge/msedge.exe" python3 -I -B "$APP/serve.py" open --db "$DB" --idle 60 --windows-user alice >"$TMP/q2" 2>&1 &
qo2=$!
wait "$qo1" "$qo2"
reg; Q8="$(cur pid)"; both="$(cat "$TMP/q1" "$TMP/q2")"
assert "A8: exactly one replacing line" test "$(grep -c '^report: the stats app was updated: replacing' <<<"$both")" -eq 1
assert "A8: exactly one serving line" test "$(grep -c '^report: serving it at' <<<"$both")" -eq 1
assert "A8: the other reuses the new server" test "$(grep -c "^report: reusing the server at .* (pid $Q8)" <<<"$both")" -eq 1
assert "A8: the old server is gone" gone "$Q7"
# A9, A10 on the running server Q8 (the copy's code matches it now)
QP="$(cur port)"; QT="$(cur token)"
assert "A9: refresh works while the code matches" test "$(code "$QP" POST /refresh "X-Raptor-Token: $QT")" = 200
assert "A10: an unknown page is 404 with the token" test "$(code "$QP" GET "/new.html?t=$QT")" = 404
assert_contains "A10: with 'not found'" "$(body "$QP" GET "/new.html?t=$QT")" "not found"
M0="$(stat -c %Y.%y "$OUT")"; D0="$(grep -c 'refresh: done' "$SD/serve.log")"
nev() { python3 -I -B -c 'import sqlite3, sys; print(sqlite3.connect(sys.argv[1]).execute("select count(*) from events_raw").fetchone()[0])' "$DB"; }
event 7; N0="$(nev)"  # an event the ingest would pick up
echo "# changed a third time" >> "$APP/report.py"
r="$(req "$QP" POST /refresh "X-Raptor-Token: $QT")"
assert "A9: refresh on outdated code is 409" test "$(head -1 <<<"$r")" = 409
assert_contains "A9: with the message" "$(sed '1,/^$/d' <<<"$r")" "{\"ok\": false, \"error\": \"$UPD\"}"
assert "A9: report.html is untouched" test "$(stat -c %Y.%y "$OUT")" = "$M0"
assert "A9: no new 'refresh: done'" test "$(grep -c 'refresh: done' "$SD/serve.log")" = "$D0"
assert "A9: the ingest did not run either: the new event is not in the db" test "$(nev)" = "$N0"
r="$(req "$QP" GET "/new.html?t=$QT")"
assert "A10: an unknown page with the token is 409" test "$(head -1 <<<"$r")" = 409
assert_contains "A10: text/plain" "$r" "Content-Type: text/plain; charset=utf-8"
assert "A10: with the message" test "$(sed '1,/^$/d' <<<"$r")" = "$UPD"
assert "A10: without a token it stays 404" test "$(code "$QP" GET /new.html)" = 404
assert "A10: with a wrong token it stays 404" test "$(code "$QP" GET "/new.html?t=nope")" = 404
assert "A10: a known page is still served" test "$(code "$QP" GET "/tasks.html?t=$QT")" = 200
kill "$Q8"; assert "the copy's server stops" gone "$Q8"

echo "-- open: the old server gets SIGTERM, so a refresh in flight ends first"
out="$(sopen2)"; reg; Q9="$(cur pid)"; QP="$(cur port)"; QT="$(cur token)"
mkfifo "$HOLD"
cat > "$TMP/term.py" <<'EOF2'
import errno, http.client, os, sys, threading, time
port, token, fifo, held, release = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
res = {}
def refresh():
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    c.request("POST", "/refresh", headers={"X-Raptor-Token": token})
    res["status"] = c.getresponse().status
t = threading.Thread(target=refresh)
t.start()
fd, deadline = None, time.monotonic() + 30
while fd is None and time.monotonic() < deadline:
    try:
        fd = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
    except OSError as e:
        if e.errno != errno.ENXIO:
            raise
        time.sleep(0.05)
if fd is None:
    sys.exit("the ingest never ran git")
open(held, "w").close()  # the ingest is held now
deadline = time.monotonic() + 30
while not os.path.exists(release) and time.monotonic() < deadline:
    time.sleep(0.05)
os.unlink(fifo)
os.write(fd, b"go\n")
os.close(fd)
t.join(60)
print("refresh", res.get("status"))
EOF2
python3 -I -B "$TMP/term.py" "$QP" "$QT" "$HOLD" "$TMP/held" "$TMP/release" >"$TMP/term.out" 2>&1 &
tpy=$!
for _ in $(seq 300); do [ -e "$TMP/held" ] && break; sleep 0.1; done
assert "SIGTERM: the refresh is held" test -e "$TMP/held"
echo "# changed a fourth time" >> "$APP/report.py"
out="$(sopen2)"; reg; Q10="$(cur pid)"
assert_contains "SIGTERM: open replaces the server with a refresh running" "$out" "replacing the server at http://127.0.0.1:$QP/ (pid $Q9)"
sleep 1
assert "SIGTERM: the old server is still up while its refresh runs (SIGKILL would end it)" alive "$Q9"
touch "$TMP/release"; wait "$tpy"
assert_contains "SIGTERM: the held refresh finished with 200" "$(cat "$TMP/term.out")" "refresh 200"
assert "SIGTERM: then the old server is gone" gone "$Q9"
rm -f "$HOLD"
kill "$Q10"; assert "the newest copy server stops" gone "$Q10"

echo "-- stopping: a refresh's answer is sent before the server exits"
# wrap.py runs serve.py with the answer to POST /refresh slowed down: WRAP_MODE=hold writes $WRAP_ENTERED, then waits
# for $WRAP_GO (at most 30 s) before it writes; WRAP_MODE=fail raises as a closed connection does.
cat > "$TMP/wrap.py" <<'EOF3'
import os, runpy, sys, time
g = runpy.run_path(sys.argv[1], run_name="serve_wrapped")
orig = g["Handler"].reply
def reply(self, code, *a, **k):
    if self.command == "POST" and self.path == "/refresh" and code == 200:
        if os.environ.get("WRAP_MODE") == "hold":
            open(os.environ["WRAP_ENTERED"], "w").close()
            deadline = time.monotonic() + 30
            while not os.path.exists(os.environ["WRAP_GO"]) and time.monotonic() < deadline:
                time.sleep(0.05)
        elif os.environ.get("WRAP_MODE") == "fail" and not os.path.exists(os.environ["WRAP_GO"]):
            open(os.environ["WRAP_GO"], "w").close()  # only the first answer fails
            raise BrokenPipeError("the client is gone")
    return orig(self, code, *a, **k)
g["Handler"].reply = reply
g["main"](sys.argv[2:])
EOF3
# wstart <mode> <stats dir>: a server run through wrap.py (start_server puts $WRAP before serve.py)
wstart() {
  export WRAP_MODE="$1" WRAP_ENTERED="$TMP/entered" WRAP_GO="$TMP/go"
  WRAP="$TMP/wrap.py" start_server "$2" --projects "$TMP/projects" --idle 120
}
SDW="$TMP/wrapsd"; mkdir -p "$SDW"; cp "$DB" "$SDW/stats.db"
wstart hold "$SDW"
WPID="$PID"; WPORT="$PORT"
python3 -I -B "$TMP/req.py" "$WPORT" POST /refresh "X-Raptor-Token: $TOKEN" >"$TMP/wres.out" 2>&1 &
wreq=$!
for _ in $(seq 300); do [ -e "$TMP/entered" ] && break; sleep 0.1; done
assert "stopping: the refresh ran and is about to answer" test -e "$TMP/entered"
kill -TERM "$WPID"
sleep 1
assert "stopping: the server is still up while the answer is not sent" alive "$WPID"
touch "$TMP/go"; wait "$wreq"
assert "stopping: the client got the 200 of the refresh" test "$(head -1 "$TMP/wres.out")" = 200
assert_contains "stopping: with its message" "$(cat "$TMP/wres.out")" '"message": "refreshed"'
assert "stopping: then the server is gone" gone "$WPID"
rm -f "$TMP/entered" "$TMP/go"

echo "-- an answer that cannot be written does not keep the refresh lock"
wstart fail "$SDW"
WPID="$PID"; WPORT="$PORT"
r1="$(req "$WPORT" POST /refresh "X-Raptor-Token: $TOKEN")"
assert "failed write: the client got no 200" test "$(head -1 <<<"$r1")" != 200
r2="$(req "$WPORT" POST /refresh "X-Raptor-Token: $TOKEN")"
assert "failed write: the next refresh is 200, not 409" test "$(head -1 <<<"$r2")" = 200
kill "$WPID"; assert "failed write: the server stops" gone "$WPID"
unset WRAP_MODE
rm -f "$TMP/go"

echo "-- no bytecode in the checkout"
assert "no __pycache__ in apps/" test -z "$(find "$ROOT/apps" -name __pycache__)"

finish
