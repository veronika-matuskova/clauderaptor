# shellcheck shell=bash
# Tests for apps/stats/report.py: a db made by stats.py ingest in the temp dir, filled with known rows, rendered
# to HTML there; --open with msedge.exe and wslpath stubbed (the real Edge never starts).
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

RP="$ROOT/apps/stats/report.py"
ST="$ROOT/apps/stats/stats.py"
export TZ=UTC PR_QUEUE_DIR="$TMP/state" XDG_STATE_HOME="$TMP/xdg"
unset REVIEW_DIR STATS_EVENTS_FILE CLAUDERAPTOR_STATS_DIR CLAUDERAPTOR_WINDOWS_USER
# Never the real ~/.claude: stats.py ingest reads transcripts from $HOME/.claude/projects by default.
export HOME="$TMP/home"; unset CLAUDE_CONFIG_DIR
# report.py loads tasks.py (and finds kb/) through this checkout; here the one under test, never ~/code/clauderaptor.
export CLAUDERAPTOR_DIR="$ROOT"
# The Tasks page reads these (a made-up folder, no store), never the real tasks/ or ~/.local/state/clauderaptor-tasks.
export CLAUDERAPTOR_TASKS_DIR="$TMP/tasksfx" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/tstate"; mkdir -p "$CLAUDERAPTOR_TASKS_DIR"
export STATS_EDGE="$TMP/no-edge/msedge.exe" STATS_WINDOWS_USERS_DIR="$TMP/users"  # never the real Edge
export STATS_MILESTONES_FILE="$TMP/no-milestones.json"  # never the committed milestones.json
mkdir -p "$PR_QUEUE_DIR" "$TMP/out"
# The KB page reads kb.py's folder; never the user's private kb/ (git would find it through the main checkout).
# The fixture articles are made up, written here: newer (a title with & and <>, a question, two tags, a diagram),
# older (no tags), broken (no header) and lost (a diagram whose file is not there).
KBX="$TMP/kbfx"; mkdir -p "$KBX"
printf '%s\n' '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><a href="http://example.com/x"><rect width="5" height="5"/></a></svg>' >"$KBX/flow.svg"
printf -- '---\ntitle: Alpha & <Beta>\ndate: 2026-11-20\nquestion: What is alpha?\ntags: [x, "y z"]\n---\nBody of newer.\n\n![The flow](flow.svg)\n' >"$KBX/newer.md"
printf -- '---\ntitle: Older one\ndate: 2026-10-05\nquestion: Why older?\ntags: []\n---\nBody of older.\n' >"$KBX/older.md"
printf 'Just text, no header.\n' >"$KBX/broken.md"
printf -- '---\ntitle: Lost image\ndate: 2026-09-01\nquestion: Where?\ntags: [t]\n---\n![gone](gone.svg)\n' >"$KBX/lost.md"
export CLAUDERAPTOR_KB_DIR="$KBX"

report() { python3 -I -B "$RP" "$@" 2>&1; }
# sql <db> <sql script>
sql() { python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit()' "$1" "$2"; }
# text <html file>: the page's visible text (no tooltips), tags gone and entities decoded, on one line
text() { python3 -I -B -c 'import html, re, sys
s = re.sub(r"<(style|title)>.*?</\1>", "", open(sys.argv[1]).read(), flags=re.S)
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", s))))' "$1"; }
# sect <html file> <section id>: the visible text of that section, and nothing else
sect() { python3 -I -B -c 'import html, re, sys
s = re.search(r"<section id=\"%s\".*?</section>" % re.escape(sys.argv[2]), open(sys.argv[1]).read(), flags=re.S).group(0)
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", s))).strip())' "$1" "$2"; }
# qs <--out file>: the Queue stats page written next to it
qs() { echo "${1%/*}/queue-stats.html"; }

# mkstore <state dir> <tasks dir> <json>: a made-up task store, loaded with tasks.py import. The json is {"epics":
# {"<name>": [[number|null, title, description, status, [sub-stories...]], ...]}}; ids are made here.
mkstore() { mkdir -p "$2"; python3 -I -B -c 'import json, os, subprocess, sys
state, tdir, spec = sys.argv[1:4]
n = [0]
def story(s):
    n[0] += 1
    return {"id": n[0], "number": s[0], "title": s[1], "description": s[2], "status": s[3], "files": [], "stories": [story(x) for x in s[4]]}
data = {"version": 1, "epics": [{"name": k, "stories": [story(s) for s in v]} for k, v in json.loads(spec)["epics"].items()]}
f = os.path.join(state + ".src", "tasks.json"); os.makedirs(os.path.dirname(f), exist_ok=True)
json.dump(data, open(f, "w"))
env = dict(os.environ, CLAUDERAPTOR_TASKS_STATE_DIR=state, CLAUDERAPTOR_TASKS_DIR=tdir)
r = subprocess.run([sys.argv[4], "import", f], env=env, capture_output=True, text=True)
sys.exit(r.returncode or 0) if r.returncode else None' "$1" "$2" "$3" "$ROOT/scripts/tasks.py"; }
# The main fixture: store epics beta (three stories) and alpha (none); folders alpha, beta, gamma, .hidden, a file.
TX="$TMP/tasksfx"; TS="$TMP/tstate"
mkstore "$TS" "$TX" '{"epics": {"beta": [["1", "Build B", "builds b", "in progress", []], [null, "Idea B", "", "idea", []], ["3", "Done B", "", "done", []]], "alpha": []}}' || echo "mkstore failed"
mkdir -p "$TX/alpha" "$TX/beta" "$TX/gamma" "$TX/.hidden"; : >"$TX/notes.md"

# An empty db: the schema and views of an ingest of an empty queue state.
EMPTY="$TMP/out/empty.db"
python3 -I -B "$ST" ingest --db "$EMPTY" --projects "$TMP/noprojects" >/dev/null 2>&1

# The fixture: 5 merged branches (rounds 1, 1, 2, 2, 3), 5 failed rounds (3 review_code, 1 conflict, 1 escalated),
# over 4 weeks; reviews: code medium 5 x $0.50 (1 ready), code high 5 x $1.20 (all ready), tests 5 x $0.40
# (10 mutants, 8 caught each), judge 2 x $0.30; the judge ruled on 10 findings: 3 confirmed, 5 downgraded,
# 2 rejected; code/test findings with a category: 6 mutation, 2 empty. A suite audit ($9, 100 mutants, none
# caught, 3 duplicate findings) is not part of the queue: left out of the queue's numbers.
FX="$TMP/out/fx.db"
cp "$EMPTY" "$FX"
sql "$FX" "
INSERT INTO jobs (job_id, repo, branch, round, ended, outcome, fail_reason) VALUES
 ('m1', 'app', 'feat/one', 1, '2026-10-05T10:00:00.000Z', 'merged', NULL),
 ('m2', 'app', '<script>alert(1)</script>\"><img src=x onerror=alert(1)>', 1, '2026-10-12T10:00:00.000Z', 'merged', NULL),
 ('m3', 'tool', 'feat/three', 2, '2026-10-19T10:00:00.000Z', 'merged', NULL),
 ('f4a', 'app', 'feat/four', 1, '2026-10-26T09:00:00.000Z', 'failed', 'review_code'),
 ('m4', 'app', 'feat/four', 2, '2026-10-26T10:00:00.000Z', 'merged', NULL),
 ('f5a', 'tool', 'feat/five', 1, '2026-10-26T08:00:00.000Z', 'failed', 'review_code'),
 ('f5b', 'tool', 'feat/five', 2, '2026-10-26T09:00:00.000Z', 'failed', 'review_code'),
 ('m5', 'tool', 'feat/five', 3, '2026-10-26T11:00:00.000Z', 'merged', NULL),
 ('f6', 'app', 'feat/six', 1, '2026-10-27T09:00:00.000Z', 'failed', 'conflict'),
 ('e7', 'app', 'feat/esc', 1, '2026-10-27T10:00:00.000Z', 'escalated', 'judge'),
 ('r8', 'app', 'feat/six', NULL, '2026-10-27T11:00:00.000Z', 'replaced', 'replaced'),
 ('e9', 'app', 'feat/esc-old', 1, '2026-10-20T10:00:00.000Z', 'escalated', 'judge'),
 ('q10', 'app', 'feat/queued', 1, NULL, NULL, NULL);
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, repo, kind, level, verdict, cost_usd, mut_tried, mut_caught, finished)
 SELECT 'cm' || n, 'app', 'code', 'medium', CASE n WHEN 1 THEN 'ready' ELSE 'needs changes' END, 0.5, NULL, NULL,
        '2026-10-26T10:00:00.000Z' FROM i
 UNION ALL SELECT 'ch' || n, 'tool', 'code', 'high', 'ready', 1.2, NULL, NULL, '2026-10-27T10:00:00.000Z' FROM i
 UNION ALL SELECT 't' || n, 'app', 'tests', NULL, 'needs changes', 0.4, 10, 8, '2026-10-27T10:00:00.000Z' FROM i;
INSERT INTO reviews (id, repo, kind, verdict, cost_usd, finished) VALUES
 ('j1', 'app', 'judge', 'needs changes', 0.3, '2026-10-27T10:00:00.000Z'),
 ('j2', 'app', 'judge', 'ready', 0.3, '2026-10-27T10:00:00.000Z'),
 ('s1', 'app', 'suite', NULL, 9.0, '2026-10-27T10:00:00.000Z');
UPDATE reviews SET mut_tried = 100, mut_caught = 0 WHERE id = 's1';
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 10)
INSERT INTO findings (review_id, n, sev_norm, ruling)
 SELECT 'j1', n, 'blocker', CASE WHEN n <= 3 THEN 'confirmed' WHEN n <= 8 THEN 'downgraded' ELSE 'rejected' END FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 8)
INSERT INTO findings (review_id, n, sev_norm, category)
 SELECT 't1', n, CASE WHEN n <= 2 THEN 'blocker' ELSE 'major' END, CASE WHEN n <= 6 THEN 'mutation' ELSE 'empty' END FROM i;
INSERT INTO findings (review_id, n, sev_norm) VALUES ('cm1', 1, 'blocker'), ('cm1', 2, 'minor'), ('cm1', 3, 'minor');
INSERT INTO findings (review_id, n, sev_norm, category) VALUES ('s1', 1, 'blocker', 'duplicate'), ('s1', 2, 'blocker', 'duplicate'), ('s1', 3, 'blocker', 'duplicate');
"

echo "-- the fixture's numbers"
# The fixture's pages: Queue now in $OUT, Queue stats in $QS. Every other test writes its pages under $TMP/o, so
# these two stay as they are.
OUT="$TMP/out/fx.html"; QS="$TMP/out/queue-stats.html"
out="$(report --db "$FX" --out "$OUT")"; rc=$?
assert "exits 0" test "$rc" -eq 0
assert "prints where it wrote: the --out page, one line" test "$out" = "report: $OUT"
assert "pages A1: five files (done.html, kb.html and tasks.html too), no temp file" test "$(cd "$TMP/out" && find . -name '*.html' | sort | tr '\n' ' ')" = "./done.html ./fx.html ./kb.html ./queue-stats.html ./tasks.html "
assert "done A1: done.html is 0600" test "$(stat -c %a "$TMP/out/done.html")" = 600
assert "tasks A1: tasks.html is 0600" test "$(stat -c %a "$TMP/out/tasks.html")" = 600
assert "pages A1: the --out page holds only Queue now" test "$(grep -o '<section id="[a-z-]*"' "$OUT" | tr '\n' ' ')" = '<section id="queue-now" '
assert "pages A1: queue-stats.html holds the six sections, in order" test "$(grep -o '<section id="[a-z-]*"' "$QS" | sed -E 's/.*id="//; s/"//' | tr '\n' ' ')" = \
  "rework review-value milestones tokens timeline data "
T="$(text "$QS")"
H0="$(cat "$QS")"
assert_contains "failure reasons ranked, the replaced job left out" "$T" "review_code 3 judge 2 conflict 1"
assert_contains "failure share with n" "$T" "review_code 3 50% (n=6)"
assert_not_contains "no escalations table" "$T" "Escalations to you"
assert_not_contains "A4: no Rounds to merge in Rework" "$(sect "$QS" rework)" "Rounds to merge"
assert_not_contains "A4: no Flaky in Rework" "$(sect "$QS" rework)" "Flaky"
assert_not_contains "A3: no Merged branches" "$T" "Merged branches"
assert_not_contains "A3: no headline section" "$H0" 'id="headline"'
assert_not_contains "A3: no tile" "$H0" 'class="tile"'
assert_not_contains "A5: no Test review findings" "$(sect "$QS" review-value)" "Test review findings"
assert_not_contains "A5: no Code review findings" "$(sect "$QS" review-value)" "Code review findings"
assert_not_contains "A5: no Judge rulings on blocking findings" "$(sect "$QS" review-value)" "Judge rulings on blocking findings"
assert_not_contains "A5: no Mutation kill rate" "$(sect "$QS" review-value)" "Mutation kill rate"
assert_not_contains "A5: no pair, seg or meter chart" "$H0" "class=\"pair\""
assert_not_contains "A5: no seg chart" "$H0" 'class="chart seg"'
assert_not_contains "A5: no meter chart" "$H0" 'class="chart meter"'
assert_not_contains "A10: no Rounds per day, Rounds table or Rule changes block" "$(sect "$QS" timeline)" "Rounds per day"
assert_not_contains "A10: no Rounds table" "$(sect "$QS" timeline)" "Rounds table"
assert_not_contains "A10: no Rule changes n=" "$(sect "$QS" timeline)" "Rule changes n="
assert_not_contains "A10: no rule-mark" "$H0" 'class="rule-mark"'
assert_not_contains "A10: no rule mark group" "$H0" 'class="mark rule"'
assert_not_contains "A11: no Rows header in Data" "$(sect "$QS" data)" "Rows"
assert_not_contains "A11: no jobs 13 row count" "$(sect "$QS" data)" "jobs 13"
assert_contains "cost per kind/level and per ready verdict" "$T" "code high 5 \$6.00 \$1.20 100% (n=5) \$1.20"
assert_contains "cost per ready: few ready, high cost each" "$T" "code medium 5 \$2.50 \$0.50 20% (n=5) \$2.50"
assert_contains "a share below $((5)) is not enough data" "$T" "suite – 1 \$9.00 \$9.00 not enough data (n=1)"
assert_contains "weekly trends with 4 weeks" "$T" "Week of Rounds Merged First-pass yield Review cost Rule changes 2026-10-05 1 1 not enough data (n=1) – 0 2026-10-12 1 1 not enough data (n=1) – 0 2026-10-19 2 1 not enough data (n=1) – 0 2026-10-26 7 2 not enough data (n=2) \$11.10 0"
assert_contains "queue review cost per day, no suite audits" "$T" "2026-10-27 \$8.60 12"
assert "A10: the cost-per-day chart draws the day's bar" grep -Eq "<title>2026-10-27: \\\$8\\.60 in 12 reviews</title><rect class=\"hit\"[^>]*/><path class=\"s1\"" <(tr -d '\n' <"$QS")
assert_contains "A10: the cost-per-day heading counts the reviews" "$T" "Queue review cost per day n=17 reviews (code, tests, judge)"
assert_contains "data note: stays on this machine" "$T" "The data stays on this machine"

# no_network <html file> <the --out file's name>: the page links only to the pages (the --out file and
# queue-stats.html) and their sections, loads nothing and has no script
no_network() {
  local h B tags png_re uri bad o="${2//./\\.}"
  h="$(cat "$1")"
  # The icon and the logo are the only images, inlined as data: PNGs; with them blanked out, nothing may link out.
  png_re='data:image/png;base64,[A-Za-z0-9+/]*=*'
  assert "the icon and the logo are inlined" test "$(grep -oE "$png_re" "$1" | wc -l)" -eq 2
  while read -r uri; do
    assert "an inlined image decodes to a PNG" test "$(printf '%s' "${uri#*,}" | base64 -d | head -c 4 | tail -c 3)" = PNG
  done < <(grep -oE "$png_re" "$1")
  assert_contains "the icon link inlines icon.png" "$h" \
    "<link rel=\"icon\" type=\"image/png\" href=\"data:image/png;base64,$(base64 -w0 "$ROOT/apps/stats/icon.png")\">"
  assert_contains "the logo img inlines logo.png" "$h" \
    "<img class=\"logo\" src=\"data:image/png;base64,$(base64 -w0 "$ROOT/apps/stats/logo.png")\" alt=\"\">"
  B="$(sed -E "s#$png_re#PNG#g" "$1")"
  assert_contains "the icon is a data: PNG" "$B" '<link rel="icon" type="image/png" href="PNG">'
  assert_contains "the logo is a data: PNG" "$B" '<img class="logo" src="PNG" alt="">'
  for bad in "//" "<script" "url(" "@import"; do
    assert_not_contains "no $bad in the page" "$B" "$bad"
  done
  tags="$(printf '%s' "$B" | grep -o '<[a-zA-Z][^>]*>' | grep -vxF -e '<link rel="icon" type="image/png" href="PNG">' \
    -e '<img class="logo" src="PNG" alt="">')"
  assert_not_contains "no other link" "$tags" "<link"
  assert_not_contains "no other img" "$tags" "<img"
  assert_not_contains "no other tag with a src" "$tags" "src="
  assert "the only other tags with an href are links to the pages and their sections" test -z "$(grep 'href=' <<<"$tags" | grep -vxE \
    -e '<a href="#[a-z0-9-]+">' -e "<a href=\"$o\" data-page=\"queue-now\"( aria-current=\"page\")?>" \
    -e '<a href="tasks\.html(#[a-z0-9-]+)?" data-page="tasks"( aria-current="page")?>' \
    -e '<a href="done\.html" data-page="done"( aria-current="page")?>' \
    -e '<a href="queue-stats\.html(#[a-z-]+)?" data-page="queue-stats"( aria-current="page")?>' \
    -e '<a href="kb\.html" data-page="kb"( aria-current="page")?>' -e '<a href="#kb-[a-zA-Z0-9-]+">')"
  assert_contains "a CSP that allows nothing but inline styles and data: images" "$h" \
    "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'\">"
}
echo "-- no network, no script"
H="$(cat "$QS")"; HN="$(cat "$OUT")"
no_network "$OUT" fx.html
no_network "$QS" fx.html
no_network "$TMP/out/tasks.html" fx.html
no_network "$TMP/out/done.html" fx.html

echo "-- the Refresh button, as a file"
for f in "$OUT" "$QS"; do
  assert_contains "A4: Refresh is a hidden outline button with an icon ($(basename "$f"))" "$(cat "$f")" '<button id="refresh" type="button" hidden><svg '
  assert_contains "A4: its text follows the note and the theme picker ($(basename "$f"))" "$(text "$f")" "Opened as a file: run raptor-stats to refresh. Theme Default Iris Refresh"
  assert_contains "A4: and Last ingested comes before them ($(basename "$f"))" "$(text "$f")" "Last ingested: "
  assert_contains "the note ($(basename "$f"))" "$(text "$f")" "Opened as a file: run raptor-stats to refresh."
done
assert_contains "the data note says it talks only to its local server" "$T" \
  "loads nothing from the network. Opened by raptor-stats, it talks only to its own local server (serve.py, on 127.0.0.1), for Refresh."

echo "-- escaping"
assert_contains "a hostile (merged) branch name is escaped" "$H" "&lt;script&gt;alert(1)&lt;/script&gt;"
assert_contains "a hostile branch's quote and tag are escaped" "$H" "&quot;&gt;&lt;img src=x onerror=alert(1)&gt;"
assert_contains "the escaped name shows as text" "$T" "<script>alert(1)</script>\"><img src=x onerror=alert(1)>"

echo "-- queue now: the live queue state, read from \$PR_QUEUE_DIR's files"
# A fixture queue state: app runs feat/tests (in its test review) and has 3 queued and several failed branches;
# lib runs a job that has only started, web one with no events; idle's failures all have newer results.
Q="$TMP/q"; NOW="$(date +%s)"; XSS='<script>alert(1)</script>'; mkdir -p "$Q"
# job <repo> <folder> <seconds ago> <branch>: a job file queued that long ago; prints its job_id
job() { local id; id="$((NOW - $3))$(printf '%09d' "$RANDOM")-${4//[^A-Za-z0-9]/-}"
  mkdir -p "$Q/repos/$1/$2"
  printf 'worktree=/w/%s\nbranch=%s\ntype=feat\ndescription=d\nreview=\ntests=\n' "$4" "$4" > "$Q/repos/$1/$2/$id.job"
  echo "$id"; }
# ev <job_id> <seconds ago> <event> [kind]: an event in events.jsonl
ev() { printf '{"v":1,"ts":"%s","event":"%s","repo":"app","branch":"%s","job_id":"%s","sha":null,"pid":1%s}\n' \
  "$(date -u -d "@$((NOW - $2))" +%Y-%m-%dT%H:%M:%S.000Z)" "$3" "$XSS" "$1" "${4:+,\"kind\":\"$4\"}" >> "$Q/events.jsonl"; }
# res <repo> <seconds ago> <line after the time>: a results.log line (local time, as pr-queue.sh writes it)
res() { mkdir -p "$Q/repos/$1"; echo "$(date -d "@$((NOW - $2))" '+%F %T') $3" >> "$Q/repos/$1/results.log"; }
J="$(job app running 900 feat/tests)"
ev "$J" 900 job_queued; ev "$J" 800 job_started; ev "$J" 700 main_merged; ev "$J" 400 review_started code
ev "$J" 125 review_started tests; ev "$J" 60 review_finished code
ev "$J-again" 30 e2e_started  # another job's later event (its id starts with this one's): not this one's step
ev "$J" 50 not-json-follows; echo '{"job_id":"'"$J"'", broken' >> "$Q/events.jsonl"
# queued in this order (names sort by time), not in branch order
job app queue 3000 feat/zeta >/dev/null; job app queue 2000 feat/alpha >/dev/null
job app queue 1000 "$XSS" >/dev/null
# failed, oldest first
for i in 1 2 3; do res app $((9000 - i)) "FAILED feat/old$i: the review found changes to make (log: /s/l$i.log)"; done
res app 8000 "FAILED feat/alpha: the full e2e suite failed (log: /s/alpha.log)"  # queued again since: hidden
res app 7000 "FAILED feat/merged: a conflict (log: /s/m.log)"; res app 6900 "MERGED feat/merged: #9 as abc1234"
res app 6000 "FAILED feat/done-newer: checks failed on #3: test (log: /s/dn.log)"
job app "done" 5900 feat/done-newer >/dev/null  # re-queued after the failure and done: hidden
job app "done" 5500 feat/done-older >/dev/null
res app 5000 "FAILED feat/done-older: checks failed on #4: test (log: /s/do.log)"  # failed after its done job: shown
res app 4000 "FAILED feat/twice: first reason (log: /s/t.log)"
res app 3500 "FAILED feat/decide: needs your decision: the branch still had changes to make after two judged rounds (judge: /s/reviews/d-judge.md) (log: /s/d.log)"
res app 3400 "FAILED feat/twice: second reason (log: /s/t.log)"
res app 3300 "FAILED ${XSS/1/2}: <img src=x onerror=alert(1)> (log: /s/x.log)"
J2="$(job lib running 3700 feat/lib-start)"; ev "$J2" 3690 job_started
job web running 10 "${XSS/1/3}" >/dev/null
res idle 500 "FAILED feat/idle: a conflict (log: /s/i.log)"; res idle 400 "MERGED feat/idle: #7 as 1234abc"
mkdir -p "$Q/repos/idle/queue" "$Q/repos/idle/running"
QOUT="$TMP/o/queue.html"
PR_QUEUE_DIR="$Q" report --db "$FX" --out "$QOUT" >/dev/null
QH="$(cat "$QOUT")"
# qcard <repo> [raw|text|head] [html file]: one repo's card, cut from its <div class="repo"> up to the next card
# (the last one up to the end of the grid), as html, as text (tags gone, entities decoded) or just its header's text
# (up to the first <h4> or .empty). An assert on one repo can never match another repo's text.
qcard() { python3 -I -B -c 'import html, re, sys
name, path, mode = sys.argv[1:4]
txt = lambda s: html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", s))).strip()
parts = open(path).read().split("<div class=\"repo\">")[1:]
for i, part in enumerate(parts):
    card = "<div class=\"repo\">" + part
    if i == len(parts) - 1:
        card = card[:card.index("</div></details>")]
    if not card.startswith("<div class=\"repo\"><div class=\"repo-head\"><h3>%s</h3>" % html.escape(name)):
        continue
    if mode == "head":
        card = re.split(r"<h4>|<p class=\"empty\">", card)[0]
    print(card if mode == "raw" else txt(card))
    break' "$1" "${3:-$QOUT}" "${2:-text}"; }
QA="$(qcard app)"
assert_contains "A4: the step from the job's last step event, and for how long" "$QA" "Running feat/tests test review for 2 min Queued"
assert_contains "A4: only job_started: merging main, with the time" "$(qcard lib)" "Running feat/lib-start merging main for 1 h 01 min"
assert_contains "A4: no events: running, with no time" "$(qcard web)" "Running ${XSS/1/3} running"
assert_not_contains "A4: no time without an event" "$(qcard web raw)" 'class="when"'
assert_contains "A4: a running row: the branch, the step pill, the time" "$(qcard app raw)" \
  '<span class="qb">feat/tests</span><span class="badge">test review</span><span class="when">for 2 min</span></li>'
assert_contains "A5: queued in file-name order, with their wait" "$QA" \
  "Queued feat/zeta waiting 50 min feat/alpha waiting 33 min $XSS waiting 16 min Needs attention"
t() { date -d "@$((NOW - $1))" '+%F %T'; }
assert_contains "A6: failed branches with no newer job, newest first, 5 at most: mark, branch, time, then the reason" "$QA" \
  "Needs attention ${XSS/1/2} $(t 3300) <img src=x onerror=alert(1)> (log: /s/x.log) feat/twice $(t 3400) second reason (log: /s/t.log) needs your decision feat/decide $(t 3500) needs your decision: the branch still had changes to make after two judged rounds (judge: /s/reviews/d-judge.md) (log: /s/d.log) feat/done-older $(t 5000) checks failed on #4: test (log: /s/do.log) feat/old3 $(t 8997) the review found changes to make (log: /s/l3.log)"
for b in "the full e2e suite failed" feat/merged feat/done-newer "first reason" feat/old2 feat/old1; do
  assert_not_contains "A6: not shown: $b" "$QA" "$b"
done
assert_contains "A6: a needs your decision line is marked, before its branch" "$QH" \
  '<li><strong class="decide">needs your decision</strong><span class="qb">feat/decide</span><span class="when">'
assert "A6: marked once (the other lines and the header badge aren't)" test "$(grep -o 'class="decide"' "$QOUT" | wc -l)" -eq 1
assert_contains "A8: a repo with nothing running, queued or failed is just its card" "$(qcard idle raw "$QOUT")" \
  '<div class="repo"><div class="repo-head"><h3>idle</h3></div><p class="empty">Nothing running or queued.</p></div>'
assert "A8: said once (the busy repos don't)" test "$(grep -o 'Nothing running or queued' "$QOUT" | wc -l)" -eq 1
assert_not_contains "A7: escaped in the page" "$QH" "<script>alert"
assert_not_contains "A7: an <img> from results.log escaped" "$QH" "<img src=x"
assert_contains "A7: the job file's branch as text" "$QH" "&lt;script&gt;alert(1)&lt;/script&gt;</span><span class=\"when\">waiting"
assert_contains "A7: a running job's branch as text" "$QH" "&lt;script&gt;alert(3)&lt;/script&gt;</span><span class=\"badge\">running</span>"
assert_contains "A7: results.log's text as text" "$QH" \
  "&lt;script&gt;alert(2)&lt;/script&gt;</span><span class=\"when\">$(t 3300)</span><span class=\"why\">&lt;img src=x onerror=alert(1)&gt;"
assert_not_contains "A7: paths are text, not links" "$QH" "href=\"/s"
no_network "$QOUT" queue.html
no_network "$(qs "$QOUT")" queue.html
assert "A1: Queue now is the first section" test "$(grep -o '<section id="[a-z-]*"' "$QOUT" | head -1)" = '<section id="queue-now"'
assert "A1: the As of time is HH:MM:SS, then the grid with the first card" grep -qE '<h2>Queue now</h2></summary><p class="sub">As of [0-2][0-9]:[0-5][0-9]:[0-5][0-9]\.</p><div class="repos"><div class="repo"><div class="repo-head"><h3>app</h3>' "$QOUT"
assert_contains "A1: the repos in order" "$(grep -o '<h3>[a-z]*</h3>' "$QOUT" | tr -d '\n')" "<h3>app</h3><h3>idle</h3><h3>lib</h3><h3>web</h3>"
assert "A1: one card per repo" test "$(grep -o '<div class="repo">' "$QOUT" | wc -l)" -eq 4
# a card left open would hold the next card: each card's parent is the grid, and the page's divs all close
divtree() { python3 -I -B -c 'import sys
from html.parser import HTMLParser
class P(HTMLParser):
    stack, cards, bad = [], 0, 0
    def handle_starttag(self, tag, attrs):
        if tag != "div": return
        cls = dict(attrs).get("class")
        if cls == "repo":
            self.cards += 1
            if self.stack[-1:] != ["repos"]: self.bad += 1
        self.stack.append(cls)
    def handle_endtag(self, tag):
        if tag == "div" and self.stack: self.stack.pop()
p = P(); p.feed(open(sys.argv[1]).read())
print("cards %d, not in the grid %d, left open %d" % (p.cards, p.bad, len(p.stack)))' "$1"; }
assert "A1: each card sits right in the grid, closed" test "$(divtree "$QOUT")" = "cards 4, not in the grid 0, left open 0"
# A2: each header shows only its non-zero counts, in this order
assert "A2: app's header" test "$(qcard app head "$QOUT")" = "app 1 running 3 queued 1 needs your decision"
assert "A2: lib's header" test "$(qcard lib head "$QOUT")" = "lib 1 running"
assert "A2: web's header" test "$(qcard web head "$QOUT")" = "web 1 running"
assert "A2: idle's header is just its name" test "$(qcard idle head "$QOUT")" = idle
assert_contains "A2: the run badge holds the dot and the count" "$(qcard app raw "$QOUT")" '<span class="badge run"><i class="dot"></i>1 running</span>'
assert_contains "A2: the decision badge is badge warn" "$(qcard app raw "$QOUT")" '<span class="badge warn">1 needs your decision</span>'
assert_contains "A9: app's Running group is a ul.q" "$(qcard app raw "$QOUT")" '<h4>Running</h4><ul class="q">'
assert_contains "A9: and its Needs attention group" "$(qcard app raw "$QOUT")" '<h4>Needs attention</h4><ul class="q">'
for r in app idle lib web; do assert_not_contains "A2: no zero count in $r's header" "$(qcard $r head) " " 0 "; done
# A3: the decision count counts the rows shown, so at most 5; A5: a queued job with no time in its name has no wait
Qsave="$Q"; Q="$TMP/q3"; mkdir -p "$Q"
for i in 1 2 3 4 5 6; do res six $((9000 - i * 10)) "FAILED feat/d$i: needs your decision: reason $i (log: /s/d$i.log)"; done
res plain 9000 "FAILED feat/older: needs your decision: too old to show (log: /s/o.log)"  # first in the file: the oldest, so cut by the 5-row cap
for i in 1 2 3 4 5; do res plain $((1000 - i)) "FAILED feat/p$i: plain reason $i (log: /s/p$i.log)"; done
mkdir -p "$Q/repos/nt/queue"
printf 'worktree=/w\nbranch=feat/x\ntype=feat\ndescription=d\nreview=\ntests=\n' > "$Q/repos/nt/queue/notime-feat-x.job"
mkdir -p "$Q/repos/a<b&c/queue"
job two running 900 feat/r1 >/dev/null; job two running 800 feat/r2 >/dev/null
Q3OUT="$TMP/o/queue3.html"
PR_QUEUE_DIR="$Q" report --db "$FX" --out "$Q3OUT" >/dev/null
Q="$Qsave"
assert_contains "A7: a repo's name is escaped in its card's header" "$(cat "$Q3OUT")" '<div class="repo-head"><h3>a&lt;b&amp;c</h3></div>'
assert_not_contains "A7: never as markup" "$(cat "$Q3OUT")" '<h3>a<b&c</h3>'
assert "A2: two running jobs: the header says 2 running" test "$(qcard two head "$Q3OUT")" = "two 2 running"
assert "A3: six decision failures: the header says 5" test "$(qcard six head "$Q3OUT")" = "six 5 needs your decision"
assert "A3: with 5 rows" test "$(qcard six raw "$Q3OUT" | grep -o '<li>' | wc -l)" -eq 5
assert "A3: and 5 marks" test "$(qcard six raw "$Q3OUT" | grep -o 'class="decide"' | wc -l)" -eq 5
assert "A3: a decision failure that is cut off by 5 newer plain ones isn't counted: only the name" test "$(qcard plain head "$Q3OUT")" = plain
assert "A3: its 5 rows" test "$(qcard plain raw "$Q3OUT" | grep -o '<li>' | wc -l)" -eq 5
assert "A3: and no mark" test "$(qcard plain raw "$Q3OUT" | grep -c 'class="decide"')" -eq 0
assert_not_contains "A3: its card isn't empty" "$(qcard plain text "$Q3OUT")" "Nothing running or queued."
assert_contains "A5: a queued job with no time shows only its branch" "$(qcard nt raw "$Q3OUT")" '<li><span class="qb">feat/x</span></li>'
assert_not_contains "A5: and no wait" "$(qcard nt raw "$Q3OUT")" 'class="when"'
assert "A5: its header says 1 queued" test "$(qcard nt head "$Q3OUT")" = "nt 1 queued"
QE="$TMP/q-events.jsonl"; cp "$Q/events.jsonl" "$QE"; ev "$J" 5 e2e_started
STATS_EVENTS_FILE="$QE" PR_QUEUE_DIR="$Q" report --db "$FX" --out "$TMP/o/queue-ev.html" >/dev/null
assert_contains "\$STATS_EVENTS_FILE is read instead of events.jsonl" "$(text "$TMP/o/queue-ev.html")" "feat/tests test review for 2 min"
PR_QUEUE_DIR="$Q" report --db "$FX" --out "$TMP/o/queue-ev.html" >/dev/null
assert_contains "and events.jsonl's newer event: e2e" "$(text "$TMP/o/queue-ev.html")" "feat/tests e2e for "
# the other steps, one event each ("review_started code" is an event and its kind: split on purpose)
for s in "main_merged:reviewing" "review_started code:code review" "review_started judge:judge" "e2e_waiting:waiting for the e2e lock" \
  "pr_opened:waiting for CI" "checks_finished:merging" "job_queued:merging main"; do
  # shellcheck disable=SC2086
  ev "$J" 1 ${s%%:*}
  PR_QUEUE_DIR="$Q" report --db "$FX" --out "$TMP/o/queue-ev.html" >/dev/null
  assert_contains "step of ${s%%:*}: ${s#*:}" "$(text "$TMP/o/queue-ev.html")" "feat/tests ${s#*:} for "
done
PR_QUEUE_DIR="$TMP/no-such-dir" report --db "$FX" --out "$TMP/o/noq.html" >/dev/null; rc=$?
assert "A5: no queue state: still exits 0" test "$rc" -eq 0
NT="$(text "$TMP/o/noq.html")"
assert_contains "A5: says no queue state at the path" "$NT" "Queue now As of "
assert "A5: the path, at the end of the page" test "$(sed -E 's/.*no queue state at //; s/ +$//' <<<"$NT")" = "$TMP/no-such-dir"
NST="$(text "$(qs "$TMP/o/noq.html")")"
assert_contains "A5: and the rest of the report renders" "$NST" "Cost per review kind and level"
assert_contains "A5: to the end" "$NST" "The data stays on this machine"
assert_not_contains "A8: no grid when there is no queue state" "$(cat "$TMP/o/noq.html")" 'class="repos"'
assert_not_contains "A8: and none when there are no repos" "$(cat "$OUT")" 'class="repos"'
assert_contains "no repos yet" "$(text "$OUT")" "Queue now As of "
assert "no repos yet: said so, at the end of the page" test "$(sed -E 's/.*Queue now As of [0-9:]+\. //; s/ +$//' <<<"$(text "$OUT")")" = "No repos in the queue yet."

echo "-- small data: weekly trends"
OK="$TMP/out/ok.db"; cp "$FX" "$OK"
# every round ended in one week
sql "$OK" "UPDATE jobs SET ended = '2026-10-27T10:00:00.000Z' WHERE round IS NOT NULL;"
report --db "$OK" --out "$TMP/o/ok.html" >/dev/null
T2="$(text "$(qs "$TMP/o/ok.html")")"
assert_contains "weekly trends need 4 weeks" "$T2" "not enough data: weekly trends need 4 weeks, there is 1"
assert_not_contains "no What to change section" "$(cat "$QS")" "What to change"

echo "-- weeks across the new year"
# render_case <name> <sql>: the empty db plus the rows, rendered
render_case() { cp "$EMPTY" "$TMP/out/$1.db"; sql "$TMP/out/$1.db" "$2"
  python3 -I -B "$RP" --db "$TMP/out/$1.db" --out "$TMP/o/$1.html" >/dev/null 2>&1; }
ny_rows() { local d i=0; for d in 2025-12-15 2025-12-22 2025-12-29 2025-12-31 2026-01-01 2026-01-04 2026-01-05; do
  i=$((i + 1)); echo "INSERT INTO jobs (job_id, repo, branch, round, ended, outcome) VALUES ('n$i', 'app', 'b$i', 1, '${d}T12:00:00.000Z', 'merged');"
  done; }
render_case newyear "$(ny_rows)"
T6="$(text "$(qs "$TMP/o/newyear.html")")"
assert_contains "Monday 29 Dec to Sunday 4 Jan is one week" "$T6" \
  "Week of Rounds Merged First-pass yield Review cost Rule changes 2025-12-15 1 1 not enough data (n=1) – 0 2025-12-22 1 1 not enough data (n=1) – 0 2025-12-29 4 4 not enough data (n=4) – 0 2026-01-05 1 1 not enough data (n=1) – 0"

echo "-- a review group without any cost"
out="$(render_case nocost "INSERT INTO reviews (id, kind, verdict, cost_usd) VALUES ('j', 'judge', 'ready', NULL);")"
assert "a ready review with no cost: the report is written" test -f "$TMP/o/nocost.html"
assert_contains "its cost per ready is a dash" "$(text "$(qs "$TMP/o/nocost.html")")" "judge – 1 – – not enough data (n=1) –"

echo "-- the queue's reviews apart from the agents' own (reviews.run_by)"
AGENTS_SUB="Reused by the queue: those it found already reviewed as ready."
# A queue test review ($0.50, 10 mutants tried, 6 caught) and an agent's ($0.90, 10 tried, 2 caught, ready), which
# the queue reused once.
AG="$TMP/out/agents.db"; cp "$EMPTY" "$AG"
sql "$AG" "INSERT INTO reviews (id, repo, kind, verdict, cost_usd, mut_tried, mut_caught, cached, finished, run_by) VALUES
 ('tq', 'app', 'tests', 'needs changes', 0.5, 10, 6, 0, '2026-10-27T10:00:00.000Z', 'queue'),
 ('ta', 'app', 'tests', 'ready', 0.9, 10, 2, 1, '2026-10-27T09:00:00.000Z', 'agent');"
report --db "$AG" --out "$TMP/o/agents.html" >/dev/null
AGV="$(sect "$(qs "$TMP/o/agents.html")" review-value)"
assert_contains "A10 (24a-2): cost per kind: the tests row has only the queue review's cost" "$AGV" \
  "Kind Level Reviews Cost Avg Said ready Cost per ready tests – 1 \$0.50 \$0.50 not enough data (n=1) –"
assert_contains "A13 (24a-2): the agents' table: kind, reviews, cost, said ready, mutants caught, reused by the queue" "$AGV" \
  "Agents' reviews before queueing An agent's own review.sh runs (their sidecar says \"by\": \"agent\"), left out of the queue's numbers; their cost still counts toward their branch's. $AGENTS_SUB Kind Reviews Cost Said ready Mutants caught Reused by the queue tests 1 \$0.90 not enough data (n=1) 2 of 10 1"
assert_contains "A13 (24a-2): no agent reviews: none yet" "$(sect "$QS" review-value)" "$AGENTS_SUB none yet"
# An agent's code review that tried no mutants and wasn't reused: a dash and 0.
cp "$AG" "$TMP/out/agents2.db"
sql "$TMP/out/agents2.db" "INSERT INTO reviews (id, kind, level, verdict, cost_usd, run_by) VALUES ('ca', 'code', 'high', 'needs changes', 1.25, 'agent');"
report --db "$TMP/out/agents2.db" --out "$TMP/o/agents2.html" >/dev/null
assert_contains "A13 (24a-2): an agent code review: no mutants tried, none reused" "$(sect "$(qs "$TMP/o/agents2.html")" review-value)" \
  "Reused by the queue code 1 \$1.25 not enough data (n=1) – 0 tests 1"
# Five agents' test reviews, two of them ready: enough for their Said ready share to show.
cp "$EMPTY" "$TMP/out/agents5.db"
sql "$TMP/out/agents5.db" "INSERT INTO reviews (id, kind, verdict, cost_usd, mut_tried, mut_caught, cached, run_by) VALUES
 ('a1', 'tests', 'ready', 0.25, 10, 1, 0, 'agent'), ('a2', 'tests', 'ready', 0.25, 10, 1, 0, 'agent'),
 ('a3', 'tests', 'needs changes', 0.25, 10, 1, 0, 'agent'), ('a4', 'tests', 'needs changes', 0.25, 10, 1, 0, 'agent'),
 ('a5', 'tests', 'needs changes', 0.25, 10, 1, 0, 'agent');"
report --db "$TMP/out/agents5.db" --out "$TMP/o/agents5.html" >/dev/null
assert_contains "A13 (24a-2): five agents' test reviews, two ready: Said ready 40% (n=5)" "$(sect "$(qs "$TMP/o/agents5.html")" review-value)" \
  "Reused by the queue tests 5 \$1.25 40% (n=5) 5 of 50 0"
# The agent's test review reused twice (cached = 2) is one review the queue reused.
cp "$AG" "$TMP/out/agents-twice.db"
sql "$TMP/out/agents-twice.db" "UPDATE reviews SET cached = 2 WHERE id = 'ta';"
report --db "$TMP/out/agents-twice.db" --out "$TMP/o/agents-twice.html" >/dev/null
assert_contains "A13 (24a-2): an agent's review reused twice: Reused by the queue counts it once" \
  "$(sect "$(qs "$TMP/o/agents-twice.html")" review-value)" "Reused by the queue tests 1 \$0.90 not enough data (n=1) 2 of 10 1"
# A12: the fixture plus an agent's test review at a cost of its own ($9.87, with 5 findings of a category of its
# own) and an agent's code review at high ($5.00, ready): none of the queue's numbers change.
FA="$TMP/out/fx-agents.db"; cp "$FX" "$FA"
sql "$FA" "INSERT INTO reviews (id, repo, kind, level, verdict, cost_usd, mut_tried, mut_caught, finished, run_by) VALUES
 ('ag1', 'app', 'tests', NULL, 'ready', 9.87, 10, 0, '2026-10-27T10:00:00.000Z', 'agent'),
 ('ag2', 'tool', 'code', 'high', 'ready', 5.0, NULL, NULL, '2026-10-26T10:00:00.000Z', 'agent');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, category) SELECT 'ag1', n, 'blocker', 'agent-kind' FROM i;"
report --db "$FA" --out "$TMP/o/fx-agents.html" >/dev/null
FAQ="$(qs "$TMP/o/fx-agents.html")"
assert_contains "A12 (24a-2): the agents' reviews are in the db's report" "$(sect "$FAQ" review-value)" "tests 1 \$9.87"
assert "A12 (24a-2): the Timeline (cost per day, weekly review cost) is the same" test "$(sect "$FAQ" timeline)" = "$(sect "$QS" timeline)"
assert_contains "A12 (24a-2): Queue review cost per day" "$(sect "$FAQ" timeline)" "2026-10-27 \$8.60 12"
assert "A12 (24a-2): Review value up to the agents' table is the same" \
  test "$(sect "$FAQ" review-value | sed 's/ Agents. reviews before queueing .*//')" = "$(sect "$QS" review-value | sed 's/ Agents. reviews before queueing .*//')"
# A db without reviews.run_by (schema 7, not ingested since): every review is the queue's.
NR="$TMP/out/norunby.db"; cp "$FX" "$NR"
sql "$NR" "DROP VIEW v_findings_by_severity; DROP VIEW v_cost_by_kind_level; ALTER TABLE reviews DROP COLUMN run_by;"
report --db "$NR" --out "$TMP/o/norunby.html" >/dev/null; rc=$?
NRQ="$(qs "$TMP/o/norunby.html")"
assert "no run_by: exits 0" test "$rc" -eq 0
assert "A12: no run_by: the Timeline is the same" test "$(sect "$NRQ" timeline)" = "$(sect "$QS" timeline)"
assert_contains "A12: no run_by: Review value's cost per kind and level" "$(sect "$NRQ" review-value)" "code high 5 \$6.00"
assert_contains "no run_by: no agents' reviews" "$(sect "$NRQ" review-value)" "$AGENTS_SUB none yet"

echo "-- the transcript views (stats.py's sessions and usage_daily)"
TK="$TMP/out/tokens.db"; cp "$FX" "$TK"
# Rows in stats.py's own sessions and usage_daily tables (role_eff is the rolled-up role the views group by),
# and reviews with a branch, for its views to sum. agent/app: a1, a2 and a1's subagent a3; agent/tool: t1, t2;
# review: r1 and r2 (3 messages without a price); a hostile role: m1 and its subagents m2, m3; judge: j1, j2 with
# messages of no tokens.
sql "$TK" "
INSERT INTO sessions (session_id, role, role_eff, repo, branch, start, parent_session) VALUES
 ('a1', 'agent', 'agent', 'app', 'feat/one', '2026-10-01T10:00:00.000Z', NULL),
 ('a2', 'agent', 'agent', 'app', 'feat/one', '2026-10-02T10:00:00.000Z', NULL),
 ('a3', 'subagent', 'agent', 'app', 'feat/four', '2026-10-20T10:00:00.000Z', 'a1'),
 ('t1', 'agent', 'agent', 'tool', 'feat/x', '2026-10-01T10:00:00.000Z', NULL),
 ('t2', 'agent', 'agent', 'tool', 'feat/x', '2026-10-01T11:00:00.000Z', NULL),
 ('r1', 'review', 'review', 'app', 'feat/one', '2026-10-04T10:00:00.000Z', NULL),
 ('r2', 'review', 'review', 'app', 'feat/one', '2026-10-04T11:00:00.000Z', NULL),
 ('m1', 'main', '<b>main</b>', NULL, 'main', '2026-10-01T09:00:00.000Z', NULL),
 ('m2', 'subagent', '<b>main</b>', NULL, 'main', '2026-10-01T09:10:00.000Z', 'm1'),
 ('m3', 'subagent', '<b>main</b>', NULL, 'main', '2026-10-01T09:20:00.000Z', 'm1'),
 ('j1', 'judge', 'judge', 'app', 'feat/one', '2026-10-04T12:00:00.000Z', NULL),
 ('j2', 'judge', 'judge', 'app', 'feat/one', '2026-10-04T13:00:00.000Z', NULL);
INSERT INTO usage_daily (session_id, model, day, tokens_in, tokens_out, cache_w, cache_w_1h, cache_r, msgs, cost_usd_est) VALUES
 ('a1', 'claude-opus-5-5', '2026-10-01', 600, 1200, 2000, 0, 300000, 60, 6.0),
 ('a2', 'claude-opus-5-5', '2026-10-02', 300, 600, 800, 0, 150000, 30, 4.0),
 ('a3', 'claude-opus-5-5', '2026-10-20', 100, 200, 200, 0, 50000, 10, 2.5),
 ('t1', 'claude-opus-5-5', '2026-10-01', 250, 500, 500, 0, 125000, 25, 3.75),
 ('t2', 'claude-opus-5-5', '2026-10-01', 250, 500, 500, 0, 125000, 25, 3.75),
 ('r1', 'claude-opus-5-5', '2026-10-04', 90, 180, 270, 0, 36000, 37, 1.25),
 ('r2', 'claude-mystery-9', '2026-10-04', 10, 20, 30, 0, 4000, 3, NULL),
 ('m1', 'claude-opus-5-5', '2026-10-01', 4, 8, 12, 0, 1600, 4, 0.25),
 ('m2', 'claude-opus-5-5', '2026-10-01', 3, 6, 9, 0, 1200, 3, 0.15),
 ('m3', 'claude-opus-5-5', '2026-10-01', 3, 6, 9, 0, 1200, 3, 0.10),
 ('j1', '<synthetic>', '2026-10-04', 0, 0, 0, 0, 0, 1, 0.0),
 ('j2', '<synthetic>', '2026-10-04', 0, 0, 0, 0, 0, 1, 0.0);
UPDATE jobs SET branch = '<i>feat/two</i>' WHERE job_id = 'm2';
INSERT INTO reviews (id, repo, branch, kind, verdict, cost_usd, finished) VALUES
 ('rv1', 'app', 'feat/one', 'code', 'ready', 1.0, '2026-10-04T10:00:00.000Z'),
 ('rj1', 'app', 'feat/one', 'judge', 'ready', 0.3, '2026-10-04T12:00:00.000Z'),
 ('rv2', 'app', '<i>feat/two</i>', 'tests', 'ready', 0.5, '2026-10-11T10:00:00.000Z');"
report --db "$TK" --out "$TMP/o/tokens.html" >/dev/null
T4="$(text "$(qs "$TMP/o/tokens.html")")"
assert_contains "A9: est. \$ by role: summed over repos, ranked, each labelled estimate" "$T4" \
  "Estimated \$ by role (estimate) agent \$20.00 est. review \$1.25 est. <b>main</b> \$0.50 est. judge \$0.00 est."
assert_contains "unpriced messages noted" "$T4" "3 messages had no known price and are not in the estimate."
assert_contains "cost per merged branch: how many have agent cost" "$T4" "Agent cost found for 2 of 5 merged branches. A session is linked to a branch by its transcript's worktree and branch, by a job file's worktree, or by the job queued within 10 minutes after it ended; the rest can't be linked. Per branch (5)"
assert_contains "cost per merged branch: newest first, agent est. + review + judge" "$T4" \
  "tool feat/five 2026-10-26 0 – – – – app feat/four 2026-10-26 1 \$2.50 – – \$2.50 tool feat/three 2026-10-19 0 – – – – app <i>feat/two</i> 2026-10-12 0 – \$0.50 – \$0.50 app feat/one 2026-10-05 2 \$10.00 \$1.00 \$0.30 \$11.30"
assert_not_contains "A9: no Cache hit rate" "$T4" "Cache hit rate"
assert_not_contains "A9: no Subagent share" "$T4" "Subagent share"
assert_not_contains "A9: no Subagent est." "$T4" "Subagent est."
H4="$(cat "$(qs "$TMP/o/tokens.html")")"
assert_contains "est. \$ by role: the agent tooltip has its sessions and all its tokens" "$H4" "agent: \$20.00 estimate, 5 sessions, 758.5K tokens"
assert_contains "a role name is escaped" "$H4" "&lt;b&gt;main&lt;/b&gt;"
assert_contains "a branch name is escaped" "$H4" "&lt;i&gt;feat/two&lt;/i&gt;"
# tokslice <text>: the Cost and tokens section's text, from after the sidebar's text
tokslice() { grep -o 'Cost and tokens.*Timeline' <<<"${1#*Timeline Data }"; }
assert_not_contains "A7: the Cost and tokens slice doesn't start at the sidebar" "$(tokslice "$T")" "Rework Review value"
assert_contains "no transcripts ingested: no data yet, but the merged branches are listed" "$(tokslice "$T")" \
  "Estimated \$ by role (estimate) no data yet Cost per merged branch Agent cost found for 0 of 5 merged branches"
NV="$TMP/out/noviews.db"; cp "$FX" "$NV"
sql "$NV" "DROP VIEW v_tokens_by_role; DROP VIEW v_cache_hit_rate; DROP VIEW v_subagent_share; DROP VIEW v_cost_per_merged_branch;
DROP TABLE sessions; DROP TABLE usage_daily;"
report --db "$NV" --out "$TMP/o/noviews.html" >/dev/null
T6="$(text "$(qs "$TMP/o/noviews.html")")"
assert_contains "A9: without the views (a db from before them): no data yet, twice" "$(tokslice "$T6")" \
  "Estimated \$ by role (estimate) no data yet Cost per merged branch no data yet"

echo "-- an empty db"
out="$(report --db "$EMPTY" --out "$TMP/o/empty.html")"; rc=$?
assert "renders an empty db" test "$rc" -eq 0
T5="$(text "$(qs "$TMP/o/empty.html")")"
assert "A13: an empty db renders the six sections" test "$(grep -o '<section id="[a-z-]*"' "$(qs "$TMP/o/empty.html")" | sed -E 's/.*id="//; s/"//' | tr '\n' ' ')" = "rework review-value milestones tokens timeline data "
assert_contains "A13: empty: the weekly trend says not enough data" "$T5" "not enough data: weekly trends need 4 weeks, there are 0"
assert_contains "empty: no data yet" "$T5" "Why rounds failed n=0 no data yet"
: > "$TMP/out/bare.db"
out="$(report --db "$TMP/out/bare.db" --out "$TMP/o/bare.html")"; rc=$?
assert "a db without any table renders too" test "$rc" -eq 0
out="$(report --db "$TMP/out/missing.db" --out "$TMP/o/missing/missing.html")"; rc=$?
assert "a missing db: exit 2" test "$rc" -eq 2
assert_contains "says to ingest first" "$out" "run apps/stats/stats.py ingest first"
assert "and writes nothing, not even its folder" test ! -e "$TMP/o/missing"
assert "nor makes a db" test ! -e "$TMP/out/missing.db"

echo "-- file mode, atomic, default paths"
assert "report is 0600" test "$(stat -c %a "$OUT")" = 600
assert "pages A1: queue-stats.html is 0600" test "$(stat -c %a "$QS")" = 600
chmod 644 "$OUT" "$QS"; report --db "$FX" --out "$OUT" >/dev/null
assert "rewritten 0600" test "$(stat -c %a "$OUT")" = 600
assert "pages A1: queue-stats.html rewritten 0600" test "$(stat -c %a "$QS")" = 600
assert "no temp file left" test -z "$(find "$TMP/out" -name '.report-*')"
SD="$XDG_STATE_HOME/clauderaptor-stats"
mkdir -p "$SD"; chmod 700 "$SD"; cp "$FX" "$SD/stats.db"
out="$(report)"; rc=$?
assert "defaults: exit 0" test "$rc" -eq 0
assert "defaults: report.html next to the default db" test -f "$SD/report.html"
assert "pages A1: defaults: and queue-stats.html" test -f "$SD/queue-stats.html"
assert "pages A1: defaults: says report.html" test "$out" = "report: $SD/report.html"
assert_contains "defaults: the default db's numbers" "$(text "$SD/queue-stats.html")" "code high 5 \$6.00"
CLAUDERAPTOR_STATS_DIR="$TMP/custom/st" report --db "$FX" >/dev/null
assert "CLAUDERAPTOR_STATS_DIR: report there" test -f "$TMP/custom/st/report.html"
assert "its folder made 0700" test "$(stat -c %a "$TMP/custom/st")" = 700

echo "-- refuses a report inside a git work tree"
git init -q "$TMP/repo"; mkdir -p "$TMP/repo/sub"
out="$(report --db "$FX" --out "$TMP/repo/sub/new/report.html")"; rc=$?
assert "exit 2 inside a repo" test "$rc" -eq 2
assert_contains "says why" "$out" "inside the git work tree $TMP/repo"
assert "nothing made there" test ! -e "$TMP/repo/sub/new"
out="$(CLAUDERAPTOR_STATS_DIR="$TMP/repo/st" report --db "$FX")"; rc=$?
assert "exit 2: a default out path inside a repo" test "$rc" -eq 2
assert "nothing made there either" test ! -e "$TMP/repo/st"

echo "-- an --out named like another page's file"
out="$(report --db "$FX" --out "$TMP/o/named/queue-stats.html")"; rc=$?
assert "pages A15: exit 2" test "$rc" -eq 2
assert "pages A15: says why, in one line" test "$out" = \
  "report: --out can't be named queue-stats.html: that is the Queue stats page's file, written next to --out"
assert "pages A15: writes nothing" test ! -e "$TMP/o/named"
out="$(report --db "$FX" --out "$TMP/o/named/my-queue-stats.html")"; rc=$?
assert "pages A15: my-queue-stats.html is fine: exit 0" test "$rc" -eq 0
assert "pages A15: and both pages are written" test -f "$TMP/o/named/my-queue-stats.html" -a -f "$TMP/o/named/queue-stats.html"
assert_contains "pages A15: its Queue now link is its own name" "$(cat "$TMP/o/named/queue-stats.html")" \
  '<a href="my-queue-stats.html" data-page="queue-now">Queue now</a>'

echo "-- --open: an Edge app window"
mkdir -p "$TMP/bin" "$TMP/users/alice/AppData/Local/Microsoft/Edge"
cat > "$TMP/bin/wslpath" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -w ] || exit 1
p="$2"; printf '%s\n' "\\\\wsl.localhost\\Ubuntu${p//\//\\}"
EOF
cat > "$TMP/bin/msedge.exe" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$EDGE_ARGV.tmp"; mv "$EDGE_ARGV.tmp" "$EDGE_ARGV"
sleep 5
EOF
chmod +x "$TMP/bin/wslpath" "$TMP/bin/msedge.exe"
export EDGE_ARGV="$TMP/edge.argv"
# shellcheck disable=SC2329 # called through assert
wait_argv() { for _ in $(seq 50); do [ -f "$EDGE_ARGV" ] && return 0; sleep 0.1; done; return 1; }
edge() { PATH="$TMP/bin:$PATH" STATS_EDGE="$TMP/bin/msedge.exe" python3 -I -B "$RP" --db "$FX" "$@" 2>&1; }
SP="$TMP/my stats"
t0=$(date +%s%N)
out="$(edge --out "$SP/report.html" --open)"; rc=$?
t1=$(date +%s%N)
assert "exit 0" test "$rc" -eq 0
assert "returns without waiting for Edge (it sleeps 5 s)" test $(((t1 - t0) / 1000000)) -lt 3000
assert_contains "says it opens it" "$out" "opening it in an Edge app window"
assert "Edge started" wait_argv
want="--app=file://wsl.localhost/Ubuntu${TMP}/my%20stats/report.html
--user-data-dir=\\\\wsl.localhost\\Ubuntu${TMP//\//\\}\\users\\alice\\AppData\\Local\\clauderaptor-stats\\stats-profile
--no-first-run
--no-default-browser-check"
got="$(cat "$EDGE_ARGV")"
assert "the exact argv: app URL (escaped), its own profile, the flags" test "$got" = "$want"
[ "$got" = "$want" ] || printf '       got:  %s\n       want: %s\n' "$got" "$want"
assert "the profile folder is made" test -d "$TMP/users/alice/AppData/Local/clauderaptor-stats/stats-profile"
assert "the report is written too" test -f "$SP/report.html"
rm -f "$EDGE_ARGV"
mkdir -p "$TMP/users/bob/AppData/Local/Microsoft/Edge" "$TMP/users/carol/Documents"
out="$(edge --out "$SP/report.html" --open)"; rc=$?
assert "several Windows users with Edge: exit 2" test "$rc" -eq 2
assert_contains "names them and the way out" "$out" "several Windows users have an Edge folder (alice, bob); name yours with --windows-user NAME"
sleep 0.3
assert "and starts no Edge" test ! -e "$EDGE_ARGV"
out="$(edge --out "$SP/report.html" --open --windows-user bob)"; rc=$?
assert "--windows-user picks one" test "$rc" -eq 0
assert "Edge started for bob" wait_argv
assert_contains "with bob's profile" "$(cat "$EDGE_ARGV")" "\\users\\bob\\AppData\\Local\\clauderaptor-stats\\stats-profile"
rm -f "$EDGE_ARGV"
out="$(CLAUDERAPTOR_WINDOWS_USER=alice edge --out "$SP/report.html" --open)"; rc=$?
assert "CLAUDERAPTOR_WINDOWS_USER picks one" test "$rc" -eq 0
assert "Edge started for alice" wait_argv
assert_contains "with alice's profile" "$(cat "$EDGE_ARGV")" "\\users\\alice\\AppData"
rm -f "$EDGE_ARGV"
out="$(edge --out "$SP/report.html" --open --windows-user carol)"; rc=$?
assert "a user without an Edge folder: exit 2" test "$rc" -eq 2
assert_contains "says where it looked" "$out" "no Edge folder at $TMP/users/carol/AppData/Local/Microsoft/Edge"
rm -rf "$TMP/users"/*
out="$(edge --out "$SP/report.html" --open)"; rc=$?
assert "no Windows user with Edge: exit 2" test "$rc" -eq 2
assert_contains "and says to name one" "$out" "cannot find your Windows user"

echo "-- --open outside WSL"
out="$(PATH="$TMP/bin:$PATH" python3 -I -B "$RP" --db "$FX" --out "$TMP/o/nowsl.html" --open 2>&1)"; rc=$?
assert "no msedge.exe: exit 0" test "$rc" -eq 0
assert_contains "prints the report's path" "$out" "report: $TMP/o/nowsl.html"
assert_contains "and a hint" "$out" "open it in a browser"
mkdir -p "$TMP/pyonly"; ln -s "$(command -v python3)" "$TMP/pyonly/python3"
out="$(PATH="$TMP/pyonly" STATS_EDGE="$TMP/bin/msedge.exe" "$TMP/pyonly/python3" -I -B "$RP" --db "$FX" --out "$TMP/o/nowsl.html" --open 2>&1)"; rc=$?
assert "no wslpath: exit 0" test "$rc" -eq 0
assert_contains "says wslpath is missing" "$out" "wslpath not found"
sleep 0.3
assert "and starts no Edge" test ! -e "$EDGE_ARGV"

echo "-- derived metrics: rule changes, escaped defects, flaky CI, last ingest"
DV="$TMP/out/derived.db"; cp "$FX" "$DV"
# The fixture's 5 merged branches on main; a fix/ commit 10 days after feat/one touches its file, one 20 days
# after feat/two touches its file; another file of feat/three. 5 failed check runs, 2 passed later. Two rule
# changes on 2026-10-26 (a day with rounds), one with a hostile subject, and one on a day without rounds.
sql "$DV" "
INSERT INTO main_commits (repo, sha, ts, subject, branch, kind) VALUES
 ('app', 'c1', '2026-10-05T10:00:00.000Z', 's', 'feat/one', 'other'),
 ('app', 'c2', '2026-10-12T10:00:00.000Z', 's', 'feat/two', 'other'),
 ('tool', 'c3', '2026-10-19T10:00:00.000Z', 's', 'feat/three', 'other'),
 ('app', 'c4', '2026-10-26T10:00:00.000Z', 's', 'feat/four', 'other'),
 ('tool', 'c5', '2026-10-26T11:00:00.000Z', 's', 'feat/five', 'other'),
 ('app', 'f1', '2026-10-15T10:00:00.000Z', 'fix: one', 'fix/one', 'fix'),
 ('app', 'f2', '2026-11-01T10:00:00.000Z', 'fix: two', NULL, 'fix'),
 ('tool', 'f3', '2026-10-20T10:00:00.000Z', 'fix: three', NULL, 'fix');
INSERT INTO main_commit_files (repo, sha, path) VALUES ('app', 'c1', 'a.js'), ('app', 'c2', 'b.js'), ('tool', 'c3', 'c.js'),
 ('app', 'f1', 'a.js'), ('app', 'f2', 'b.js'), ('tool', 'f3', 'other.js');
INSERT INTO checks (job_id, repo, branch, sha, queued_sha, ts, result) VALUES
 ('k1', 'app', '<b>flaky</b>', 's1', 'q1', '2026-10-26T10:00:00.000Z', 'fail'),
 ('k2', 'app', '<b>flaky</b>', 's1', 'q1', '2026-10-26T11:00:00.000Z', 'pass'),
 ('k3', 'app', 'feat/x', 's3', 'q3', '2026-10-26T09:30:00.000Z', 'fail'),
 ('k4', 'app', 'feat/x', 's4', 'q3', '2026-10-26T12:00:00.000Z', 'pass'),
 ('k5', 'app', 'feat/y', 's5', 'q5', '2026-10-26T10:00:00.000Z', 'fail'),
 ('k6', 'app', 'feat/z', 's6', 'q6', '2026-10-26T10:00:00.000Z', 'fail'),
 ('k7', 'app', 'feat/w', 's7', 'q7', '2026-10-26T10:00:00.000Z', 'fail');
INSERT INTO rule_changes (repo, sha, ts, subject) VALUES
 ('app', 'abc1234', '2026-10-26T08:00:00.000Z', 'docs: tighten the rules <script>x</script>'),
 ('app', 'def5678', '2026-10-26T09:00:00.000Z', 'chore: agents'),
 ('tool', '0123abc', '2026-10-28T09:00:00.000Z', 'docs: CLAUDE.md'),
 ('app', 'old1234', '2025-10-05T09:00:00.000Z', 'docs: a year earlier');
INSERT OR REPLACE INTO meta (key, value) VALUES ('last_ingest', '2026-11-01T08:30:00.000Z');"
report --db "$DV" --out "$TMP/o/derived.html" >/dev/null
TV="$(text "$(qs "$TMP/o/derived.html")")"; HV="$(cat "$(qs "$TMP/o/derived.html")")"
assert_not_contains "no escaped defects block" "$TV" "Escaped defects"
assert_not_contains "A4: no Flaky rate" "$(sect "$(qs "$TMP/o/derived.html")" rework)" "Flaky rate"
assert_not_contains "A4: no data-metric flaky" "$HV" 'data-metric="flaky"'
assert_not_contains "A10: no Rule changes heading" "$(sect "$(qs "$TMP/o/derived.html")" timeline)" "Rule changes n="
assert_not_contains "A10: no rule-mark on a rule-change day" "$HV" 'class="rule-mark"'
assert_not_contains "A10: no mark rule group on a rule-change day" "$HV" 'class="mark rule"'
assert_not_contains "a subject is escaped" "$HV" "<script>x"
assert_contains "the weekly trend counts them" "$TV" "2026-10-26 7 2 not enough data (n=2) \$11.10 3"
assert_contains "last ingested: meta's time, not the file's" "$TV" "Last ingested: 2026-11-01 08:30. Generated"
OLD="$TMP/out/old-meta.db"; cp "$FX" "$OLD"; sql "$OLD" "DROP TABLE meta;"
touch -d '2026-10-30 07:15' "$OLD"
report --db "$OLD" --out "$TMP/o/old-meta.html" >/dev/null
assert_contains "no meta table: the db file's time, said so" "$(text "$(qs "$TMP/o/old-meta.html")")" "Last ingested: 2026-10-30 07:15 (the db file's time)."

echo "-- before and after: the milestones"
# One milestone at 2026-11-10 12:00 (its name hostile) and one not on main yet. Merged branches: b1 started 1 s
# before it, b2 exactly at it; b3's round 1 started before it, its round 2 after; b4 has no started (queued
# before, ended after), b5 only an ended (before); b6 and b7 (rounds 1 and 2) the day before. Test reviews:
# 5 of b6 (3 mutation and 1 empty finding each, and one finding without a category), 1 of b3's round 2 (2
# mutation), 1 without a job written after the milestone (2 mutation, 1 missing); a code review's mutation finding
# doesn't count. The judge: of b6, 6 test-review rulings (3 confirmed), 5 code-review (1 confirmed), 1 of no
# source; of b2, 2 test-review confirmed, 1 code-review rejected. Both milestones have a note, the first's hostile.
MS="$TMP/out/milestones.db"; cp "$EMPTY" "$MS"
sql "$MS" "
INSERT INTO jobs (job_id, repo, branch, round, queued, started, ended, outcome) VALUES
 ('b1', 'app', 'feat/b1', 1, NULL, '2026-11-10T11:59:59.000Z', '2026-11-10T12:30:00.000Z', 'merged'),
 ('b2', 'app', 'feat/b2', 1, NULL, '2026-11-10T12:00:00.000Z', '2026-11-10T12:40:00.000Z', 'merged'),
 ('b3a', 'app', 'feat/b3', 1, NULL, '2026-11-10T11:00:00.000Z', '2026-11-10T11:30:00.000Z', 'failed'),
 ('b3b', 'app', 'feat/b3', 2, NULL, '2026-11-10T13:00:00.000Z', '2026-11-10T13:40:00.000Z', 'merged'),
 ('b4', 'tool', 'feat/b4', 1, '2026-11-10T11:30:00.000Z', NULL, '2026-11-10T12:30:00.000Z', 'merged'),
 ('b5', 'tool', 'feat/b5', 1, NULL, NULL, '2026-11-10T11:45:00.000Z', 'merged'),
 ('b6', 'tool', 'feat/b6', 1, NULL, '2026-11-09T10:00:00.000Z', '2026-11-09T11:00:00.000Z', 'merged'),
 ('b7a', 'app', 'feat/b7', 1, NULL, '2026-11-09T09:00:00.000Z', '2026-11-09T09:30:00.000Z', 'failed'),
 ('b7b', 'app', 'feat/b7', 2, NULL, '2026-11-09T10:00:00.000Z', '2026-11-09T10:30:00.000Z', 'merged');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, finished) SELECT 'tr' || n, 'b6', 'tests', '2026-11-09T11:00:00.000Z' FROM i;
INSERT INTO reviews (id, job_id, kind, finished) VALUES ('tr6', 'b3b', 'tests', '2026-11-10T13:30:00.000Z'),
 ('trA', NULL, 'tests', '2026-11-10T12:30:00.000Z'), ('c1', 'b6', 'code', '2026-11-09T11:00:00.000Z'),
 ('j1', 'b6', 'judge', '2026-11-09T11:00:00.000Z'), ('j2', 'b2', 'judge', '2026-11-10T12:50:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 4)
INSERT INTO findings (review_id, n, sev_norm, category) SELECT r.id, i.n, 'major', CASE WHEN i.n <= 3 THEN 'mutation' ELSE 'empty' END
 FROM i, reviews r WHERE r.job_id = 'b6' AND r.kind = 'tests';
INSERT INTO findings (review_id, n, sev_norm, category) VALUES ('tr1', 5, 'major', NULL), ('tr6', 1, 'major', 'mutation'),
 ('tr6', 2, 'major', 'mutation'), ('trA', 1, 'major', 'mutation'), ('trA', 2, 'major', 'mutation'),
 ('trA', 3, 'major', 'missing'), ('c1', 1, 'major', 'mutation');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 12)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'j1', n, 'blocker',
 CASE WHEN n <= 3 OR n IN (7, 12) THEN 'confirmed' WHEN n <= 6 THEN 'downgraded' ELSE 'rejected' END,
 CASE WHEN n <= 6 THEN 'tests' WHEN n <= 11 THEN 'code' END FROM i;
INSERT INTO findings (review_id, n, sev_norm, ruling, source) VALUES ('j2', 1, 'blocker', 'confirmed', 'tests'),
 ('j2', 2, 'blocker', 'confirmed', 'tests'), ('j2', 3, 'blocker', 'rejected', 'code');
INSERT INTO milestones (name, repo, sha, ts, note) VALUES
 ('<script>alert(9)</script>', 'app', 'abcdef1234567890', '2026-11-10T12:00:00.000Z', 'what <i>x</i> changed'),
 ('later', '<b>m</b>', '1234567abc', NULL, 'not merged yet');"
# msec <html file>: the visible text of the Before and after section, and nothing else
msec() { python3 -I -B -c 'import html, re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", s))).strip())' "$1"; }
# grid <html file> [repo|-] [marks]: a table of the section as lines "cell | cell | ...", its header first; the
# All repos table (the first), or a repo's (the folded one under its name). The marks' arrows are left out unless
# the third argument is "marks".
grid() { python3 -I -B -c 'import html, re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
repo = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] != "-" else None
if repo:
    m = re.search(r"<details><summary>" + re.escape(html.escape(repo)) + r"</summary><div class=\"tbl wide\">(<table>.*?</table>)", s, flags=re.S)
else:
    m = re.search(r"<table>.*?</table>", s, flags=re.S)
t = m.group(m.lastindex or 0)
txt = lambda c: html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", c))).strip()
for row in re.findall(r"<tr>(.*?)</tr>", t, flags=re.S):
    cells = re.findall(r"<t[hd][^>]*>(.*?)</t[hd]>", row, flags=re.S)
    if not (len(sys.argv) > 3 and sys.argv[3] == "marks"):
        cells = [re.sub(r"<span class=\"chg.*?</span>", "", c) for c in cells]
    print(" | ".join(txt(c) for c in cells))' "$@"; }
# cellh <html file> <body row 0-5> <period column 0-n>: the HTML of a cell of the All repos table
cellh() { python3 -I -B -c 'import re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
t = re.search(r"<table>.*?</table>", s, flags=re.S).group(0)
row = re.findall(r"<tr>(.*?)</tr>", t, flags=re.S)[int(sys.argv[2]) + 1]
print(re.findall(r"<td[^>]*>(.*?)</td>", row, flags=re.S)[int(sys.argv[3]) + 1])' "$@"; }
# repos <html file>: the names of the folded repo tables of the section, in order
repos() { python3 -I -B -c 'import html, re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
print(" ".join(html.unescape(r) for r in re.findall(r"<details><summary>([^<]*)</summary><div class=\"tbl wide\"><table>", s)))' "$1"; }
# notes <html file>: how many milestones in the list have a note
notes() { grep -o '<summary>Note</summary>' "$1" | wc -l; }
out="$(report --db "$MS" --out "$TMP/o/ms.html")"; rc=$?
assert "milestones: exits 0" test "$rc" -eq 0
MF="$(qs "$TMP/o/ms.html")"; MT="$(msec "$MF")"; MH="$(cat "$MF")"; MG="$(grid "$MF")"
assert "A1, A3: the columns, oldest to newest: Start, then the milestone's name and date; none for the one not on main yet" \
  test "$(echo "$MG" | head -1)" = "All repos | Start | <script>alert(9)</script> 2026-11-10 12:00"
assert "A3: 2 period columns plus the label column" test "$(echo "$MG" | head -1 | awk -F' [|] ' '{print NF}')" -eq 3
assert_contains "A3: a milestone not on main yet is listed as such, with its note folded" "$MT" "later <b>m</b> 1234567 not on main yet Note not merged yet"
# The list is the <ul> of the milestones section: a hostile repo name shows escaped, and the raw tag is not there.
MLIST="$(python3 -I -B -c 'import re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
print(s[s.index("<h3>Milestones</h3>"):])' "$MF")"
assert_contains "A10: the list escapes a milestone's repo name" "$MLIST" "&lt;b&gt;m&lt;/b&gt;"
assert_not_contains "A10: the raw tag of a milestone's repo name is not in the list" "$MLIST" "<b>m</b>"
assert_contains "A10: the milestone, its repo, short commit and time, then its note" "$MT" \
  "<script>alert(9)</script> app abcdef1, 2026-11-10 12:00 Note what <i>x</i> changed"
assert "A2: the six rows have the plain names, in order" test "$(echo "$MG" | tail -n +2 | awk -F' [|] ' '{print $1}')" = "Weak tests found per test review (mutation findings)
Mutants the tests missed
Test-review findings the judge kept
Code-review findings the judge kept
Branches through on the first try
Review cost per 100 changed lines (estimate)"
assert "A6: no per-repo table: no repos, no folded details" test -z "$(repos "$MF")"
assert_not_contains "A6: no folded app table" "$MH" "<details><summary>app</summary>"
# All repos: before 6 test reviews (17 mutation findings), first-pass b1, b4, b5, b6 of 6 (b3, b7 not);
# after trA (no repo: counted all the same) and b2.
assert_contains "A7: All repos, its five rows in order, trA (no repo) counted" "$MG" \
  "Weak tests found per test review (mutation findings) | 2.8 n=6 | – n=1
Mutants the tests missed | – n=0 | – n=0
Test-review findings the judge kept | 50% n=6 | – n=2
Code-review findings the judge kept | 20% n=5 | – n=1
Branches through on the first try | 67% n=6 | – n=1"
assert "A9: no text between the section's title and its first table" \
  test "$(echo "$MT" | cut -c1-30)" = "Before and after All repos Sta"
# Narrow window: the table sits in its own scrolling box; the row names keep a readable width and wrap between words.
assert "narrow: the All repos table is in a scrolling .tbl.wide box" python3 -I -B -c 'import re, sys
s = re.search(r"<section id=\"milestones\".*?</section>", open(sys.argv[1]).read(), flags=re.S).group(0)
sys.exit(0 if re.search(r"<div class=\"tbl wide\"><table>.*?</table></div>", s, flags=re.S) else 1)' "$MF"
assert_contains "narrow: the box scrolls sideways and never grows past its card" "$(cat "$MF")" '.tbl{max-width:100%;overflow-x:auto}'
assert_contains "narrow: the first column keeps a min-width and wraps between words only" "$(cat "$MF")" \
  '.tbl.wide th:first-child,.tbl.wide td:first-child{min-width:14em;overflow-wrap:normal}'
assert_contains "narrow: number cells keep nowrap" "$(cat "$MF")" 'td.num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap;overflow-wrap:normal}'
assert "narrow: every table of every rendered page is in its own box, closed after the table, and some are plain boxes" python3 -I -B -c 'import glob, re, sys
tot = plain = 0
for f in glob.glob(sys.argv[1] + "/*.html"):
    s = open(f).read()
    n = s.count("<table>")
    if not (n == len(re.findall(r"<div class=\"tbl(?: wide)?\"><table>", s)) == s.count("</table></div>") == s.count("</table>")):
        sys.exit(1)
    tot += n
    plain += s.count("<div class=\"tbl\"><table>")
sys.exit(0 if tot and plain else 1)' "$TMP/o"
# A9: the definitions come under the last table, short, and before the milestone list
assert_contains "A6: the definitions: how the periods are cut, then a line per row" "$MT" \
  "Each column is a period between two milestones (a commit on a repo's main, from apps/stats/milestones.json): it runs from the milestone in its heading to the next one, or to now. A branch counts in the period its first round started in, a review in its branch's, or by its own time without a branch; a start at a milestone's time is in the period it opens. Weak tests found per test review (mutation findings): Mutation findings per test review, over the test reviews counted in the period. Mutants the tests missed: Of the mutants the test reviews tried, the share that survived (over the test reviews that report counts; \"no mutants tried\" when they tried none). Test-review findings the judge kept: Of the judge's rulings on test-review findings, the share it confirmed. Code-review findings the judge kept: Of the judge's rulings on code-review findings, the share it confirmed. Branches through on the first try: Of the branches whose first round has finished, the share whose first round merged (or ended ready): a failed first round is not first-pass even when a later round merges. Review cost per 100 changed lines (estimate): An estimate: the cost of the code, test and judge reviews (the queue's and the agents'), by when they finished, per 100 changed lines of the branches merged in the period, by when they ended: total cost over total lines, the lines being the additions and deletions of each branch's squash commit on main. Changed lines are a rough measure of size (tests, docs and lockfiles count too). A branch with no known line count is left out of the lines while its reviews' cost still counts, so the value is then a little high. A dash with fewer than 5 merged branches, no known lines or no review cost. Milestones"
assert "A9: the definitions come after the last table and before the milestone list" test "$(python3 -I -B -c 'import sys
s = open(sys.argv[1]).read(); a = s.index("<section id=\"milestones\""); s = s[a:s.index("</section>", a)]
print(s.rindex("</table>") < s.index("Each column is a period") < s.index("<h3>Milestones</h3>"))' "$MF")" = True
assert_not_contains "A6: the visible text never says not enough data (it is a tooltip)" "$MT" "not enough data"
assert_not_contains "A10: the name's tag is escaped" "$MH" "<script>alert(9)"
assert_contains "A10: as text" "$MH" "&lt;script&gt;alert(9)&lt;/script&gt;"
assert_not_contains "A10: the note's tag is escaped" "$MH" "<i>x</i>"
assert_contains "A10: as text" "$MH" "&lt;i&gt;x&lt;/i&gt;"
assert_contains "A10: the note sits in a closed details" "$MH" '<details><summary>Note</summary><p class="sub">what &lt;i&gt;x&lt;/i&gt; changed</p></details>'
assert "A10: one note details per milestone with a note" test "$(notes "$MF")" -eq 2
assert_contains "the section comes after Review value" "$(grep -o '<section id="[a-z-]*"' "$MF" | tr '\n' ' ')" \
  '<section id="review-value" <section id="milestones" <section id="tokens"'
# A db whose milestones have no note column (schema 6, not ingested since): the milestones, without notes.
MN="$TMP/out/msnonote.db"; cp "$MS" "$MN"
sql "$MN" "ALTER TABLE milestones RENAME TO m7; CREATE TABLE milestones (name TEXT NOT NULL, repo TEXT NOT NULL,
 sha TEXT NOT NULL, ts TEXT); INSERT INTO milestones SELECT name, repo, sha, ts FROM m7; DROP TABLE m7;"
assert "the copy has no note column" test "$(python3 -I -B -c 'import sqlite3, sys
print(sqlite3.connect(sys.argv[1]).execute("SELECT COUNT(*) FROM pragma_table_info(\"milestones\") WHERE name = \"note\"").fetchone()[0])' "$MN")" -eq 0
out="$(report --db "$MN" --out "$TMP/o/msnonote.html")"; rc=$?
assert "A10: no note column: exits 0" test "$rc" -eq 0
MNT="$(msec "$(qs "$TMP/o/msnonote.html")")"
assert_contains "A10: the milestones are listed, without notes" "$MNT" \
  "Milestones <script>alert(9)</script> app abcdef1, 2026-11-10 12:00 later <b>m</b> 1234567 not on main yet"
assert "A10: no note element" test "$(notes "$(qs "$TMP/o/msnonote.html")")" -eq 0
# fp <db>: the first-pass row of its All repos table (marks left out)
fp() { report --db "$1" --out "$TMP/o/fp.html" >/dev/null; grid "$(qs "$TMP/o/fp.html")" | grep '^Branches through'; }
assert_contains "A2: b3 and b7 (round 1 failed, round 2 merged) count once each, not first-pass: 4 of 6" \
  "$(fp "$MS")" "Branches through on the first try | 67% n=6 | – n=1"
# fp_one <outcome as SQL> <started>: fp of the fixture with one more round-1 job (app), and nothing else changed
fp_one() { cp "$MS" "$TMP/out/fp1.db"; sql "$TMP/out/fp1.db" "INSERT INTO jobs (job_id, repo, branch, round, started, outcome)
 VALUES ('n1', 'app', 'feat/n1', 1, '$2', $1);"; fp "$TMP/out/fp1.db"; }
AFTER=2026-11-10T13:00:00.000Z BEFORE=2026-11-10T11:00:00.000Z
assert_contains "A2: a round 1 failed after the milestone, no later round: counted (n=2, not 1)" \
  "$(fp_one "'failed'" "$AFTER")" "Branches through on the first try | 67% n=6 | – n=2"
assert_contains "A2: the same job with no outcome yet (queued or running): not counted" \
  "$(fp_one NULL "$AFTER")" "Branches through on the first try | 67% n=6 | – n=1"
assert_contains "A2: a round 1 failed before: counted, not first-pass (4 of 7)" \
  "$(fp_one "'failed'" "$BEFORE")" "Branches through on the first try | 57% n=7 | – n=1"
assert_contains "A2: with no outcome, before: not counted (4 of 6)" "$(fp_one NULL "$BEFORE")" "Branches through on the first try | 67% n=6 | – n=1"
assert_contains "A2: a round 1 that ended ready: counted, first-pass (5 of 7)" \
  "$(fp_one "'ready'" "$BEFORE")" "Branches through on the first try | 71% n=7 | – n=1"
assert_contains "A2: a round 1 escalated: counted, not first-pass (4 of 7)" \
  "$(fp_one "'escalated'" "$BEFORE")" "Branches through on the first try | 57% n=7 | – n=1"
assert_contains "A2: a round 1 merged: counted, first-pass (5 of 7)" \
  "$(fp_one "'merged'" "$BEFORE")" "Branches through on the first try | 71% n=7 | – n=1"
cp "$MS" "$TMP/out/ms5.db"; sql "$TMP/out/ms5.db" "UPDATE jobs SET started = '2026-11-10T12:00:00.001Z' WHERE job_id = 'b2';"
assert_contains "A2: started 1 ms after the milestone: in the column it opens" "$(fp "$TMP/out/ms5.db")" "Branches through on the first try | 67% n=6 | – n=1"
sql "$TMP/out/ms5.db" "UPDATE jobs SET started = '2026-11-10T11:59:59.999Z' WHERE job_id = 'b2';"
assert_contains "A2: started 1 ms before it: in the column before" "$(fp "$TMP/out/ms5.db")" "Branches through on the first try | 71% n=7 | – n=0"
cp "$MS" "$TMP/out/ms6.db"; sql "$TMP/out/ms6.db" "UPDATE jobs SET queued = '2026-11-10T12:10:00.000Z' WHERE job_id = 'b4';
UPDATE jobs SET ended = '2026-11-10T12:20:00.000Z' WHERE job_id = 'b5';"
assert_contains "A2: queued and ended after: both after" "$(fp "$TMP/out/ms6.db")" "Branches through on the first try | – n=4 | – n=3"
cp "$MS" "$TMP/out/ms6r.db"; sql "$TMP/out/ms6r.db" "UPDATE reviews SET finished = '2026-11-10T11:00:00.000Z' WHERE id = 'trA';"
report --db "$TMP/out/ms6r.db" --out "$TMP/o/ms6r.html" >/dev/null
MG6="$(grid "$(qs "$TMP/o/ms6r.html")")"
assert_contains "A2: a review without a job written before: before" "$MG6" "Weak tests found per test review (mutation findings) | 2.7 n=7 | – n=0"
cp "$MS" "$TMP/out/msq.db"; sql "$TMP/out/msq.db" "INSERT INTO jobs (job_id, repo, branch, round, queued, started, ended, outcome) VALUES
 ('q1', 'app', 'feat/q1', 1, '2026-11-10T11:00:00.000Z', '2026-11-10T12:00:00.000Z', '2026-11-10T12:50:00.000Z', 'merged');"
assert_contains "A2: queued before the milestone, started at it: after (started comes before queued)" "$(fp "$TMP/out/msq.db")" \
  "Branches through on the first try | 67% n=6 | – n=2"
# A branch merged before the milestone and made again under the same name: its new round 1 starts a new cycle.
cp "$MS" "$TMP/out/msre.db"; sql "$TMP/out/msre.db" "INSERT INTO jobs (job_id, repo, branch, round, started, ended, outcome) VALUES
 ('x1', 'app', 'feat/x', 1, '2026-11-09T08:00:00.000Z', '2026-11-09T09:00:00.000Z', 'merged'),
 ('x2', 'app', 'feat/x', 1, '2026-11-10T13:30:00.000Z', '2026-11-10T14:00:00.000Z', 'merged');"
assert_contains "A2: a branch merged, then started again after the milestone: its second cycle is after" "$(fp "$TMP/out/msre.db")" \
  "Branches through on the first try | 71% n=7 | – n=2"
echo "-- before and after: two milestones"
M2="$TMP/out/ms2.db"; cp "$MS" "$M2"
sql "$M2" "INSERT INTO jobs (job_id, repo, branch, round, started, ended, outcome) VALUES
 ('b8', 'app', 'feat/b8', 1, '2026-11-10T15:00:00.000Z', '2026-11-10T15:30:00.000Z', 'merged');"
assert_contains "A2: one milestone: a branch started later is in its column" "$(fp "$M2")" "Branches through on the first try | 67% n=6 | – n=2"
# A second milestone, and a test review of a repo lib (its reviews.repo, no job) after it. tool's rows are all
# before the first.
sql "$M2" "INSERT INTO milestones (name, repo, sha, ts) VALUES ('second', 'tool', 'fedcba9876', '2026-11-10T14:00:00.000Z');
INSERT INTO reviews (id, job_id, repo, kind, finished) VALUES ('trL', NULL, 'lib', 'tests', '2026-11-10T15:00:00.000Z');"
report --db "$M2" --out "$TMP/o/ms2.html" >/dev/null
M2F="$(qs "$TMP/o/ms2.html")"
assert "A1: Start, the first milestone with its date, and second with its date" test "$(grid "$M2F" | head -1)" \
  = "All repos | Start | <script>alert(9)</script> 2026-11-10 12:00 | second 2026-11-10 14:00"
assert_contains "A2: each period once: the first's after is the second's before" "$(grid "$M2F")" \
  "Weak tests found per test review (mutation findings) | 2.8 n=6 | – n=1 | – n=1
Mutants the tests missed | – n=0 | – n=0 | – n=0
Test-review findings the judge kept | 50% n=6 | – n=2 | – n=0
Code-review findings the judge kept | 20% n=5 | – n=1 | – n=0
Branches through on the first try | 67% n=6 | – n=1 | – n=1"
assert "A6: no per-repo table with two milestones either" test -z "$(repos "$M2F")"
assert_contains "A7: trL (a review of repo lib, no job) counts in All repos' last period" "$(grid "$M2F")" \
  "Weak tests found per test review (mutation findings) | 2.8 n=6 | – n=1 | – n=1"
assert "A10: a milestone without a note has no details" test "$(python3 -I -B -c 'import re, sys
print(re.findall(r"<li>second .*?</li>", open(sys.argv[1]).read())[0].count("<details"))' "$M2F")" -eq 0
assert "A10: the others still have theirs" test "$(notes "$M2F")" -eq 2
echo "-- before and after: boundaries"
# A start exactly at the boundary is in the column it opens, one second before it in the previous one.
MB="$TMP/out/msb.db"; cp "$EMPTY" "$MB"
sql "$MB" "INSERT INTO jobs (job_id, repo, branch, round, started, outcome) VALUES
 ('e1', 'app', 'feat/e1', 1, '2026-11-10T11:59:59.000Z', 'merged'), ('e2', 'app', 'feat/e2', 1, '2026-11-10T12:00:00.000Z', 'failed');
INSERT INTO milestones (name, repo, sha, ts) VALUES ('edge', 'app', 'abcdef1', '2026-11-10T12:00:00.000Z');"
report --db "$MB" --out "$TMP/o/msb.html" >/dev/null
assert_contains "A2: one second before: in Start; exactly at it: in the milestone's column" "$(grid "$(qs "$TMP/o/msb.html")")" \
  "Branches through on the first try | – n=1 | – n=1"
# A4: two milestones with the same time make one boundary and one column
cp "$MS" "$TMP/out/mstwin.db"; sql "$TMP/out/mstwin.db" "INSERT INTO milestones (name, repo, sha, ts) VALUES ('twin', 'tool', 'aaaaaaa', '2026-11-10T12:00:00.000Z');"
report --db "$TMP/out/mstwin.db" --out "$TMP/o/mstwin.html" >/dev/null
TWG="$(grid "$(qs "$TMP/o/mstwin.html")")"
assert "A4: two milestones at one time: 2 period columns, not 3" test "$(echo "$TWG" | head -1 | awk -F' [|] ' '{print NF}')" -eq 3
assert "A4: the header names both, with the date" test "$(echo "$TWG" | head -1)" = "All repos | Start | <script>alert(9)</script>, twin 2026-11-10 12:00"
assert_contains "A4: both are in the list" "$(msec "$(qs "$TMP/o/mstwin.html")")" "twin tool aaaaaaa, 2026-11-10 12:00"
echo "-- before and after: better and worse marks"
# Three periods (2026-11-10 and 2026-11-20 are the milestones), 5 test reviews each without a job: period 1 with 2 of 4
# findings mutation (2.0 per review, 50%), periods 2 and 3 with 1 of 4 (1.0, 25%: row 1 equal in 2 and 3). Round-1
# jobs, 5 each: 3, 4 and 2 merged (60%, 80%, 40%). Judge rulings on test-review findings: 4 (below MIN_N), 5 (all
# kept), 5 (2 kept).
MK="$TMP/out/marks.db"; cp "$EMPTY" "$MK"
sql "$MK" "
INSERT INTO milestones (name, repo, sha, ts) VALUES ('m1', 'app', 'aaaaaaa', '2026-11-10T00:00:00.000Z'),
 ('m2', 'app', 'bbbbbbb', '2026-11-20T00:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 15)
INSERT INTO jobs (job_id, repo, branch, round, started, outcome) SELECT 'k' || n, 'app', 'feat/k' || n, 1,
 CASE WHEN n <= 5 THEN '2026-11-05T10:00:00.000Z' WHEN n <= 10 THEN '2026-11-15T10:00:00.000Z' ELSE '2026-11-25T10:00:00.000Z' END,
 CASE WHEN n IN (1, 2, 3, 6, 7, 8, 9, 11, 12) THEN 'merged' ELSE 'failed' END FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, finished) SELECT 'p1t' || n, NULL, 'tests', '2026-11-05T10:00:00.000Z' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, finished) SELECT 'p2t' || n, NULL, 'tests', '2026-11-15T10:00:00.000Z' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, finished) SELECT 'p3t' || n, NULL, 'tests', '2026-11-25T10:00:00.000Z' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 4)
INSERT INTO findings (review_id, n, sev_norm, category) SELECT r.id, i.n, 'major',
 CASE WHEN i.n <= (CASE WHEN r.id LIKE 'p1t%' THEN 2 ELSE 1 END) THEN 'mutation' ELSE 'empty' END
 FROM i, reviews r WHERE r.kind = 'tests';
INSERT INTO reviews (id, job_id, kind, finished) VALUES ('pj1', NULL, 'judge', '2026-11-05T10:00:00.000Z'),
 ('pj2', NULL, 'judge', '2026-11-15T10:00:00.000Z'), ('pj3', NULL, 'judge', '2026-11-25T10:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'pj1', n, 'blocker', 'confirmed', 'tests' FROM i WHERE n <= 4;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'pj2', n, 'blocker', 'confirmed', 'tests' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'pj3', n, 'blocker',
 CASE WHEN n <= 2 THEN 'confirmed' ELSE 'rejected' END, 'tests' FROM i;"
report --db "$MK" --out "$TMP/o/marks.html" >/dev/null
KF="$(qs "$TMP/o/marks.html")"
assert_contains "A7: the 3 periods' values" "$(grid "$KF")" \
  "Weak tests found per test review (mutation findings) | 2.0 n=5 | 1.0 n=5 | 1.0 n=5
Mutants the tests missed | – n=0 | – n=0 | – n=0
Test-review findings the judge kept | – n=4 | 100% n=5 | 40% n=5
Code-review findings the judge kept | – n=0 | – n=0 | – n=0
Branches through on the first try | 60% n=5 | 80% n=5 | 40% n=5"
assert_contains "A7: a lower-better row going down is better, with its arrow and its title" "$(cellh "$KF" 0 1)" \
  '<span class="chg better" title="better than the previous period">↓</span>'
assert_contains "A7: a higher-better row going up is better" "$(cellh "$KF" 4 1)" \
  '<span class="chg better" title="better than the previous period">↑</span>'
assert_contains "A7: a higher-better row going down is worse" "$(cellh "$KF" 4 2)" \
  '<span class="chg worse" title="worse than the previous period">↓</span>'
assert_not_contains "A7: equal values (row 1, periods 2 and 3): no mark" "$(cellh "$KF" 0 2)" 'class="chg'
assert_not_contains "A7: the previous cell below MIN_N (n=4): no mark" "$(cellh "$KF" 2 1)" 'class="chg'
assert_contains "A7: and with both numbers, a mark again" "$(cellh "$KF" 2 2)" 'class="chg worse"'
assert_not_contains "A7: the first column has no mark (row 5)" "$(cellh "$KF" 4 0)" 'class="chg'
assert "A8: 4 marks, all in the All repos table (no per-repo tables)" test "$(grep -o 'class="chg ' "$KF" | wc -l)" -eq 4
assert_contains "A6: a value with its n in small text" "$(cellh "$KF" 0 0)" '2.0<span class="n">n=5</span>'
assert_contains "A6: n=4 (below MIN_N): a dash, the reason as its title, the n small" "$(cellh "$KF" 2 0)" \
  '<span title="not enough data (n=4)">–</span><span class="n">n=4</span>'
assert_contains "A6: n=5 (MIN_N): its value, the n small" "$(cellh "$KF" 2 1)" '100%<span class="n">n=5</span>'
# Row 2 (mutants the tests missed): lower is better. 5 test reviews before the milestone with 2 of 10 mutants surviving
# (20%), 5 after with 1 of 10 (10%): better. A repo whose rows have no start time at all has no table.
MR="$TMP/out/msrow2.db"; cp "$EMPTY" "$MR"
sql "$MR" "
INSERT INTO milestones (name, repo, sha, ts) VALUES ('m1', 'app', 'aaaaaaa', '2026-11-10T00:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, mut_tried, mut_caught, mut_survived, finished)
 SELECT 'a' || n, NULL, 'tests', 10, 8, 2, '2026-11-05T10:00:00.000Z' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, mut_tried, mut_caught, mut_survived, finished)
 SELECT 'b' || n, NULL, 'tests', 10, 9, 1, '2026-11-15T10:00:00.000Z' FROM i;"
report --db "$MR" --out "$TMP/o/msrow2.html" >/dev/null
assert_contains "A7: row 2 (lower is better) going down is better" "$(cellh "$(qs "$TMP/o/msrow2.html")" 1 1)" \
  '<span class="chg better" title="better than the previous period">↓</span>'
# Row 4 (code-review findings the judge kept): higher is better. Before: 5 code rulings, all kept (100%); after: 5, 2 kept (40%).
# Equal at the shown precision, different underneath: no mark (A7), for each kind. Before the milestone: 6 test reviews
# with 7 mutation findings (7/6 = 1.17), 60 mutants of which 10 survived (16.67%), 7 test rulings with 3 kept (42.86%);
# after: 5 reviews with 6 (1.2), 100 mutants, 17 survived (17.0%), 23 rulings with 10 kept (43.48%): all show the same.
ME="$TMP/out/mseq.db"; cp "$EMPTY" "$ME"
sql "$ME" "
INSERT INTO milestones (name, repo, sha, ts) VALUES ('m1', 'app', 'aaaaaaa', '2026-11-10T00:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 6)
INSERT INTO reviews (id, job_id, kind, mut_tried, mut_caught, mut_survived, finished)
 SELECT 'e0t' || n, NULL, 'tests', 10, 10 - (CASE WHEN n <= 4 THEN 2 ELSE 1 END), CASE WHEN n <= 4 THEN 2 ELSE 1 END, '2026-11-05T10:00:00.000Z' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, job_id, kind, mut_tried, mut_caught, mut_survived, finished)
 SELECT 'e1t' || n, NULL, 'tests', 20, 20 - (CASE WHEN n <= 2 THEN 4 ELSE 3 END), CASE WHEN n <= 2 THEN 4 ELSE 3 END, '2026-11-15T10:00:00.000Z' FROM i;
INSERT INTO findings (review_id, n, sev_norm, category) SELECT id, 1, 'major', 'mutation' FROM reviews WHERE kind = 'tests';
INSERT INTO findings (review_id, n, sev_norm, category) VALUES ('e0t1', 2, 'major', 'mutation'), ('e1t1', 2, 'major', 'mutation');
INSERT INTO reviews (id, job_id, kind, finished) VALUES ('ej0', NULL, 'judge', '2026-11-05T10:00:00.000Z'), ('ej1', NULL, 'judge', '2026-11-15T10:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 23)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'ej1', n, 'blocker', CASE WHEN n <= 10 THEN 'confirmed' ELSE 'rejected' END, 'tests' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 7)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'ej0', n, 'blocker', CASE WHEN n <= 3 THEN 'confirmed' ELSE 'rejected' END, 'tests' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'ej0', n + 7, 'blocker', 'confirmed', 'code' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO findings (review_id, n, sev_norm, ruling, source) SELECT 'ej1', n + 23, 'blocker', CASE WHEN n <= 2 THEN 'confirmed' ELSE 'rejected' END, 'code' FROM i;"
report --db "$ME" --out "$TMP/o/mseq.html" >/dev/null
EQ="$(qs "$TMP/o/mseq.html")"
assert_contains "A7: the shown values, equal in rows 1-3" "$(grid "$EQ")" "Weak tests found per test review (mutation findings) | 1.2 n=6 | 1.2 n=5
Mutants the tests missed | 17% (10 of 60 mutants) n=6 | 17% (17 of 100 mutants) n=5
Test-review findings the judge kept | 43% n=7 | 43% n=23"
assert_not_contains "A7: per review, 1.17 and 1.2 both show 1.2: no mark" "$(cellh "$EQ" 0 1)" 'class="chg'
assert_not_contains "A7: mutants missed, 16.67% and 17.0% both show 17%: no mark" "$(cellh "$EQ" 1 1)" 'class="chg'
assert_not_contains "A7: a share, 42.86% and 43.48% both show 43%: no mark" "$(cellh "$EQ" 2 1)" 'class="chg'
assert_contains "A7: a higher-better row going down (row 4, 100% to 40%) is worse, with its arrow and title" "$(cellh "$EQ" 3 1)" \
  '<span class="chg worse" title="worse than the previous period">↓</span>'
MG0="$TMP/out/msghost.db"; cp "$MS" "$MG0"
sql "$MG0" "INSERT INTO jobs (job_id, repo, branch, round, outcome) VALUES ('g1', 'ghost', 'feat/g', 1, 'merged');"
report --db "$MG0" --out "$TMP/o/msghost.html" >/dev/null
assert "A6: a repo whose only row has no start time (in no period) has no table" test -z "$(repos "$(qs "$TMP/o/msghost.html")")"
assert "A7: and the row counts nowhere: All repos is the same as without it" test "$(grid "$(qs "$TMP/o/msghost.html")")" = "$MG"
echo "-- before and after: only the queue's test reviews"
# A11: five queue test reviews after a milestone (1 mutation finding each, 2 of 10 mutants surviving), and an agent's
# with mutation findings and survivors of its own: the test rows of Before and after are the same as without it.
MA="$TMP/out/ms-agents.db"; cp "$EMPTY" "$MA"
sql "$MA" "INSERT INTO milestones (name, repo, sha, ts) VALUES ('m1', 'app', 'aaaaaaa', '2026-11-10T00:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO reviews (id, kind, mut_tried, mut_caught, mut_survived, finished, run_by)
 SELECT 'q' || n, 'tests', 10, 8, 2, '2026-11-15T10:00:00.000Z', 'queue' FROM i;
INSERT INTO findings (review_id, n, sev_norm, category) SELECT id, 1, 'major', 'mutation' FROM reviews;"
mkdir -p "$TMP/o/ms-q" "$TMP/o/ms-a"   # each its own folder: the Queue stats page is queue-stats.html next to --out
report --db "$MA" --out "$TMP/o/ms-q/r.html" >/dev/null; rq=$?
sql "$MA" "INSERT INTO reviews (id, kind, mut_tried, mut_caught, mut_survived, finished, run_by) VALUES
 ('ag', 'tests', 10, 0, 10, '2026-11-15T10:00:00.000Z', 'agent');
INSERT INTO findings (review_id, n, sev_norm, category) VALUES ('ag', 1, 'major', 'mutation'), ('ag', 2, 'major', 'mutation'),
 ('ag', 3, 'major', 'empty');"
report --db "$MA" --out "$TMP/o/ms-a/r.html" >/dev/null; ra=$?
MAQ="$(grid "$(qs "$TMP/o/ms-q/r.html")")"; MAA="$(grid "$(qs "$TMP/o/ms-a/r.html")")"
assert "A11 (24a-2): both pages are written (exit 0)" test "$rq:$ra" = 0:0
assert_contains "A11 (24a-2): the queue's test reviews: n=5" "$MAQ" \
  "Weak tests found per test review (mutation findings) | – n=0 | 1.0 n=5
Mutants the tests missed | – n=0 | 20% (10 of 50 mutants) n=5"
assert "A11 (24a-2): with an agent's test review: the same table" test "$MAA" = "$MAQ"

echo "-- before and after: only milestones not on main yet"
MP="$TMP/out/msnull.db"; cp "$MS" "$MP"; sql "$MP" "UPDATE milestones SET ts = NULL;"
out="$(report --db "$MP" --out "$TMP/o/msnull.html")"; rc=$?
assert "A11: only milestones not on main yet: exits 0" test "$rc" -eq 0
assert "A11: a single Start column" test "$(grid "$(qs "$TMP/o/msnull.html")" | head -1)" = "All repos | Start"
assert "A11: and no marks" test "$(grep -c 'class="chg' "$(qs "$TMP/o/msnull.html")")" -eq 0
echo "-- before and after: surviving mutations"
# One milestone at 2026-11-10 12:00. Before: 5 test reviews of app without a job that report counts, 12 of 60
# mutants survived (m1-m4: 2 of 10, m5: 4 of 20); tn, which reports none, of tool's branch jt but with app as its
# reviews.repo; jt's round 1 merged; a judge ruling with no repo (jn), and one of repo zz with no source. After: a
# test review of a repo named <b>r</b>.
MM="$TMP/out/mut.db"; cp "$EMPTY" "$MM"
sql "$MM" "
INSERT INTO jobs (job_id, repo, branch, round, started, ended, outcome) VALUES
 ('jt', 'tool', 'feat/t', 1, '2026-11-09T10:00:00.000Z', '2026-11-09T11:00:00.000Z', 'merged');
INSERT INTO reviews (id, job_id, repo, kind, mut_tried, mut_caught, mut_survived, finished) VALUES
 ('m1', NULL, 'app', 'tests', 10, 8, 2, '2026-11-09T10:00:00.000Z'), ('m2', NULL, 'app', 'tests', 10, 8, 2, '2026-11-09T10:00:00.000Z'),
 ('m3', NULL, 'app', 'tests', 10, 8, 2, '2026-11-09T10:00:00.000Z'), ('m4', NULL, 'app', 'tests', 10, 8, 2, '2026-11-09T10:00:00.000Z'),
 ('m5', NULL, 'app', 'tests', 20, 16, 4, '2026-11-09T10:00:00.000Z'),
 ('tn', 'jt', 'app', 'tests', NULL, NULL, NULL, '2026-11-09T11:00:00.000Z'),
 ('jn', NULL, NULL, 'judge', NULL, NULL, NULL, '2026-11-09T11:00:00.000Z'),
 ('jz', NULL, 'zz', 'judge', NULL, NULL, NULL, '2026-11-09T11:00:00.000Z'),
 ('h1', NULL, '<b>r</b>', 'tests', NULL, NULL, NULL, '2026-11-10T13:00:00.000Z');
INSERT INTO findings (review_id, n, sev_norm, ruling, source) VALUES ('jn', 1, 'blocker', 'confirmed', 'tests'),
 ('jz', 1, 'blocker', 'confirmed', NULL);
INSERT INTO milestones (name, repo, sha, ts) VALUES ('mut', 'app', 'aaaaaaa1', '2026-11-10T12:00:00.000Z');"
out="$(report --db "$MM" --out "$TMP/o/mut.html")"; rc=$?
assert "surviving mutations: exits 0" test "$rc" -eq 0
MMF="$(qs "$TMP/o/mut.html")"
assert "A6: no per-repo tables (also none for the repo <b>r</b>)" test -z "$(repos "$MMF")"
assert_contains "A7: All repos counts every row: 12 of 60 mutants survived, n: the 5 reviews with counts (tn, without, left out); jn's ruling (no repo)" "$(grid "$MMF")" \
  "Weak tests found per test review (mutation findings) | 0.0 n=6 | – n=1
Mutants the tests missed | 20% (12 of 60 mutants) n=5 | – n=0
Test-review findings the judge kept | – n=1 | – n=0
Code-review findings the judge kept | – n=0 | – n=0
Branches through on the first try | – n=1 | – n=0"
assert_not_contains "A6: the repo name <b>r</b> is nowhere in the section" "$(msec "$MMF")" "<b>r</b>"
# surv <db>: the Mutants the tests missed row of its All repos table
surv() { report --db "$1" --out "$TMP/o/surv.html" >/dev/null; grid "$(qs "$TMP/o/surv.html")" | grep '^Mutants the tests missed'; }
cp "$MM" "$TMP/out/mut4.db"; sql "$TMP/out/mut4.db" "DELETE FROM reviews WHERE id = 'm5';"
assert_contains "A6: 4 reviews with counts: a dash" "$(surv "$TMP/out/mut4.db")" "Mutants the tests missed | – n=4 | – n=0"
assert_contains "A6: its title says not enough data, with the n" "$(cat "$(qs "$TMP/o/surv.html")")" 'title="not enough data (n=4)">–</span><span class="n">n=4</span>'
cp "$MM" "$TMP/out/mut0.db"; sql "$TMP/out/mut0.db" "UPDATE reviews SET mut_tried = 0, mut_caught = 0, mut_survived = 0 WHERE mut_tried IS NOT NULL;"
out="$(report --db "$TMP/out/mut0.db" --out "$TMP/o/mut0.html")"; rc=$?
assert "A6: 5 reviews with counts, 0 mutants tried: exits 0" test "$rc" -eq 0
assert_contains "A6: a dash with the n" "$(surv "$TMP/out/mut0.db")" "Mutants the tests missed | – n=5 | – n=0"
assert_contains "A6: 'no mutants tried' is its title" "$(cat "$(qs "$TMP/o/surv.html")")" 'title="no mutants tried (n=5)">–</span><span class="n">n=5</span>'
sql "$TMP/out/mut0.db" "UPDATE reviews SET mut_tried = 1 WHERE id = 'm1';"
assert_contains "A2: 1 mutant tried, none survived: a share" "$(surv "$TMP/out/mut0.db")" "Mutants the tests missed | 0% (0 of 1 mutants) n=5 | – n=0"
sql "$TMP/out/mut0.db" "UPDATE reviews SET mut_tried = 0 WHERE id = 'm1'; DELETE FROM reviews WHERE id = 'm5';"
assert_contains "A6: 4 reviews, none tried: not enough data comes first" "$(surv "$TMP/out/mut0.db")" "Mutants the tests missed | – n=4 | – n=0"
assert_contains "A6: as the title" "$(cat "$(qs "$TMP/o/surv.html")")" 'title="not enough data (n=4)"'
echo "-- before and after: review cost per 100 changed lines"
# A milestone at 2026-11-10 12:00. Before it, 5 merged jobs a1..a5 with 100, 900, 0, 0 and 0 changed lines (1,000;
# a3..a5 count, with 0 lines), a queue code review ($1.00) and a queue tests review ($1.00): 2 / 1,000 * 100 = $0.20
# (the mean of the per-branch ratios, 1.00 and 0.11, would be higher). After it, 5 merged jobs of 200 lines each
# (1,000), a queue tests review ($2.50) and an agent judge review ($1.00): 3.5 / 1,000 * 100 = $0.35. Sessions with
# usage are there too: they don't count.
CF="$TMP/out/cost.db"; cp "$EMPTY" "$CF"
sql "$CF" "
INSERT INTO milestones (name, repo, sha, ts) VALUES ('m', 'app', 'abcdef1', '2026-11-10T12:00:00.000Z');
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO jobs (job_id, repo, branch, round, started, ended, outcome)
 SELECT 'a' || n, 'app', 'feat/a' || n, 1, '2026-11-09T10:00:00.000Z', '2026-11-09T11:00:00.000Z', 'merged' FROM i;
WITH RECURSIVE i(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM i WHERE n < 5)
INSERT INTO jobs (job_id, repo, branch, round, started, ended, outcome)
 SELECT 'k' || n, 'app', 'feat/k' || n, 1, '2026-11-11T10:00:00.000Z', '2026-11-11T11:00:00.000Z', 'merged' FROM i;
INSERT INTO merged_lines (job_id, repo, lines) VALUES ('a1', 'app', 100), ('a2', 'app', 900), ('a3', 'app', 0), ('a4', 'app', 0),
 ('a5', 'app', 0), ('k1', 'app', 200), ('k2', 'app', 200), ('k3', 'app', 200), ('k4', 'app', 200), ('k5', 'app', 200);
INSERT INTO sessions (session_id, role, role_eff, start) VALUES ('s1', 'main', 'main', '2026-11-09T09:00:00.000Z'),
 ('s3', 'main', 'main', '2026-11-11T09:00:00.000Z');
INSERT INTO usage_daily (session_id, model, day, cost_usd_est) VALUES ('s1', 'm1', '2026-11-09', 7), ('s3', 'm1', '2026-11-11', 3000);
INSERT INTO reviews (id, job_id, kind, cost_usd, finished, run_by) VALUES ('r1', 'a1', 'code', 1.00, '2026-11-09T12:00:00.000Z', 'queue'),
 ('r1b', 'a2', 'tests', 1.00, '2026-11-09T12:00:00.000Z', 'queue'),
 ('r2', 'k1', 'tests', 2.50, '2026-11-11T12:00:00.000Z', 'queue'), ('r3', 'k2', 'judge', 1.00, '2026-11-11T12:30:00.000Z', 'agent');"
COSTROW="Review cost per 100 changed lines (estimate)"
# cost <db> <name>: the cost row of the All repos table, as a grid line; the page is written to $TMP/o/cost-<name>.html
cost() { report --db "$1" --out "$TMP/o/cost-$2.html" >/dev/null; grid "$(qs "$TMP/o/cost-$2.html")" | grep "^$COSTROW"; }
assert "A9: the pooled value: total cost / total lines * 100, as money, with n; the last of the six rows" \
  test "$(cost "$CF" base)" = "$COSTROW | \$0.20 n=5 | \$0.35 n=5"
assert "A9: it is the last row" test "$(grid "$(qs "$TMP/o/cost-base.html")" | tail -n 1 | cut -d'|' -f1)" = "$COSTROW "
assert_not_contains "A9: the old row is gone from the section" "$(msec "$(qs "$TMP/o/cost-base.html")")" "Cost per merged branch (estimate)"
assert_contains "A9: Cost and tokens keeps its Cost per merged branch heading" "$(cat "$(qs "$TMP/o/cost-base.html")")" "<h3>Cost per merged branch</h3>"
# A10: the queue's and the agents' reviews of the three kinds count (the base has code and tests by the queue, judge
# by an agent); a suite audit and sessions with usage don't; a db without run_by gives the same row
cp "$CF" "$TMP/out/cost4.db"
sql "$TMP/out/cost4.db" "INSERT INTO reviews (id, kind, cost_usd, finished, run_by) VALUES
 ('r4', 'suite', 50, '2026-11-11T13:00:00.000Z', 'queue'), ('r5', 'suite', 50, '2026-11-11T13:00:00.000Z', 'agent');
 INSERT INTO sessions (session_id, role, role_eff, start) VALUES ('s9', 'main', 'main', '2026-11-11T09:00:00.000Z');
 INSERT INTO usage_daily (session_id, model, day, cost_usd_est) VALUES ('s9', 'm1', '2026-11-11', 500);"
assert "A10: suite reviews (the queue's and an agent's) and a session with usage don't change the row" \
  test "$(cost "$TMP/out/cost4.db" a4)" = "$COSTROW | \$0.20 n=5 | \$0.35 n=5"
sql "$TMP/out/cost4.db" "INSERT INTO reviews (id, kind, cost_usd, finished, run_by) VALUES
 ('r6', 'code', 5, '2026-11-11T13:00:00.000Z', 'agent'), ('r7', 'tests', 5, '2026-11-11T13:00:00.000Z', 'queue'),
 ('r8', 'judge', 5, '2026-11-11T13:00:00.000Z', 'queue');"
assert "A10: an agent's code, a queue's tests and a queue's judge review count: (3.5 + 15) / 1,000 * 100" \
  test "$(cost "$TMP/out/cost4.db" a4b)" = "$COSTROW | \$0.20 n=5 | \$1.85 n=5"
cp "$CF" "$TMP/out/cost4n.db"; sql "$TMP/out/cost4n.db" "DROP VIEW v_findings_by_severity; DROP VIEW v_cost_by_kind_level; ALTER TABLE reviews DROP COLUMN run_by;"
assert "A10: a db without the run_by column: the same row" \
  test "$(cost "$TMP/out/cost4n.db" a4n)" = "$COSTROW | \$0.20 n=5 | \$0.35 n=5"
# A11: each item by its own time; a time at the milestone is in the column it opens
for t in 2026-11-10T11:59:59.999Z 2026-11-10T12:00:00.000Z; do
  cp "$CF" "$TMP/out/cost5.db"
  sql "$TMP/out/cost5.db" "INSERT INTO reviews (id, kind, cost_usd, finished, run_by) VALUES ('t2', 'code', 10, '$t', 'queue');"
  echo "$t review: $(cost "$TMP/out/cost5.db" a5r)"
done > "$TMP/out/cost5.txt"
assert "A11: a review 1 ms before the milestone is in the earlier column (12 / 1,000); exactly at it, in the later (13.5 / 1,000)" \
  test "$(cat "$TMP/out/cost5.txt")" = "2026-11-10T11:59:59.999Z review: $COSTROW | \$1.20 n=5 | \$0.35 n=5
2026-11-10T12:00:00.000Z review: $COSTROW | \$0.20 n=5 | \$1.35 n=5"
for t in 2026-11-10T11:59:59.999Z 2026-11-10T12:00:00.000Z; do
  cp "$CF" "$TMP/out/cost5.db"
  sql "$TMP/out/cost5.db" "INSERT INTO jobs (job_id, repo, branch, round, ended, outcome) VALUES ('t3', 'app', 'feat/t3', 1, '$t', 'merged');
   INSERT INTO merged_lines (job_id, repo, lines) VALUES ('t3', 'app', 100);"
  echo "$t job: $(cost "$TMP/out/cost5.db" a5j)"
done > "$TMP/out/cost5.txt"
assert "A11: a merged job 1 ms before the milestone is in the earlier column (2 / 1,100); exactly at it, in the later (3.5 / 1,100)" \
  test "$(cat "$TMP/out/cost5.txt")" = "2026-11-10T11:59:59.999Z job: $COSTROW | \$0.18 n=6 | \$0.35 n=5
2026-11-10T12:00:00.000Z job: $COSTROW | \$0.20 n=5 | \$0.32 n=6"
# A12: MIN_N is on the merged count (failed and ready jobs don't count), left-out branches included
cp "$CF" "$TMP/out/cost7.db"
sql "$TMP/out/cost7.db" "DELETE FROM jobs WHERE job_id = 'k5'; DELETE FROM merged_lines WHERE job_id = 'k5';
 INSERT INTO jobs (job_id, repo, branch, round, ended, outcome) VALUES ('f1', 'app', 'feat/f1', 1, '2026-11-11T11:00:00.000Z', 'failed'),
 ('f2', 'app', 'feat/f2', 1, '2026-11-11T11:00:00.000Z', 'ready');"
assert "A12: 4 merged plus a failed and a ready job: a dash with n=4" \
  test "$(cost "$TMP/out/cost7.db" a7)" = "$COSTROW | \$0.20 n=5 | – n=4"
assert_contains "A12: the dash's title" "$(cellh "$(qs "$TMP/o/cost-a7.html")" 5 1)" 'title="not enough data (n=4)"'
# A13: a branch without a line count is left out of the lines, and the cell says how many; a job with 0 lines isn't
cp "$CF" "$TMP/out/cost13.db"; sql "$TMP/out/cost13.db" "DELETE FROM merged_lines WHERE job_id = 'k5';"
assert "A12, A13: 5 merged, one without a line count: a value (3.5 / 800 * 100, rounded), left out in the n" \
  test "$(cost "$TMP/out/cost13.db" a13)" = "$COSTROW | \$0.20 n=5 | \$0.44 n=5, 1 left out"
# A13: 0-line jobs (a3..a5) and one unknown (a1) in the same period: only the unknown one is left out
cp "$CF" "$TMP/out/cost13b.db"; sql "$TMP/out/cost13b.db" "DELETE FROM merged_lines WHERE job_id = 'a1';"
assert "A13: before the milestone: a1 unknown, a3..a5 with 0 lines: n=5, 1 left out (2 / 900 * 100)" \
  test "$(cost "$TMP/out/cost13b.db" a13b)" = "$COSTROW | \$0.22 n=5, 1 left out | \$0.35 n=5"
assert "A13: with none unknown, the base's n has no left-out text (a3..a5 have 0 lines)" \
  test "$(cost "$CF" base | grep -c left)" -eq 0
# A14: no known lines: a dash, never an error
cp "$CF" "$TMP/out/cost14a.db"; sql "$TMP/out/cost14a.db" "DELETE FROM merged_lines;"
cp "$CF" "$TMP/out/cost14b.db"; sql "$TMP/out/cost14b.db" "DROP TABLE merged_lines;
 INSERT INTO jobs (job_id, repo, branch, round, ended, outcome) VALUES ('f9', 'app', 'feat/f9', 1, '2026-11-11T11:00:00.000Z', 'failed');"
cp "$CF" "$TMP/out/cost14c.db"; sql "$TMP/out/cost14c.db" "UPDATE merged_lines SET lines = 0;"
for c in 14a 14b; do
  out="$(report --db "$TMP/out/cost$c.db" --out "$TMP/o/cost-$c.html")"; rc=$?
  assert "A14 ($c): exits 0" test "$rc" -eq 0
  assert "A14 ($c): both periods a dash, all left out" \
    test "$(grid "$(qs "$TMP/o/cost-$c.html")" | grep "^$COSTROW")" = "$COSTROW | – n=5, 5 left out | – n=5, 5 left out"
  assert_contains "A14 ($c): the title" "$(cellh "$(qs "$TMP/o/cost-$c.html")" 5 1)" 'title="not enough data (n=5, 5 left out)"'
  assert_not_contains "A14 ($c): no mark" "$(cellh "$(qs "$TMP/o/cost-$c.html")" 5 1)" 'class="chg'
done
out="$(report --db "$TMP/out/cost14c.db" --out "$TMP/o/cost-14c.html")"; rc=$?
assert "A14 (14c): all known but 0 lines: exits 0" test "$rc" -eq 0
assert "A14 (14c): a dash, nothing left out" \
  test "$(grid "$(qs "$TMP/o/cost-14c.html")" | grep "^$COSTROW")" = "$COSTROW | – n=5 | – n=5"
assert_not_contains "A14 (14c): no mark" "$(cellh "$(qs "$TMP/o/cost-14c.html")" 5 1)" 'class="chg'
# A15: no priced review cost in the period: a dash, not $0.00
cp "$CF" "$TMP/out/cost15a.db"; sql "$TMP/out/cost15a.db" "DELETE FROM reviews;"
cp "$CF" "$TMP/out/cost15b.db"; sql "$TMP/out/cost15b.db" "UPDATE reviews SET cost_usd = NULL;"
cp "$CF" "$TMP/out/cost15c.db"; sql "$TMP/out/cost15c.db" "UPDATE reviews SET cost_usd = 0;"
for c in 15a 15b 15c; do
  out="$(report --db "$TMP/out/cost$c.db" --out "$TMP/o/cost-$c.html")"; rc=$?
  assert "A15 ($c): exits 0" test "$rc" -eq 0
  assert "A15 ($c): both periods a dash with n=5, though the lines are known" \
    test "$(grid "$(qs "$TMP/o/cost-$c.html")" | grep "^$COSTROW")" = "$COSTROW | – n=5 | – n=5"
  assert_contains "A15 ($c): the title" "$(cellh "$(qs "$TMP/o/cost-$c.html")" 5 1)" 'title="not enough data (n=5)"'
  assert_not_contains "A15 ($c): no mark" "$(cellh "$(qs "$TMP/o/cost-$c.html")" 5 1)" 'class="chg'
done
# A16: lower is better, compared as shown
cost "$CF" base >/dev/null
assert_contains "A16: the cost rising is worse, with its arrow" "$(cellh "$(qs "$TMP/o/cost-base.html")" 5 1)" \
  '<span class="chg worse" title="worse than the previous period">↑</span>'
cp "$CF" "$TMP/out/cost8.db"; sql "$TMP/out/cost8.db" "UPDATE reviews SET cost_usd = 0.25 WHERE id IN ('r2', 'r3');"
assert "A16: the cost falling: 0.20 to 0.5 / 1,000 * 100 = 0.05" \
  test "$(cost "$TMP/out/cost8.db" a8)" = "$COSTROW | \$0.20 n=5 | \$0.05 n=5"
assert_contains "A16: is better, with its arrow" "$(cellh "$(qs "$TMP/o/cost-a8.html")" 5 1)" \
  '<span class="chg better" title="better than the previous period">↓</span>'
sql "$TMP/out/cost8.db" "UPDATE reviews SET cost_usd = 1.002 WHERE id IN ('r2', 'r3');"
assert "A16: 0.20 and 0.2004 both show \$0.20" test "$(cost "$TMP/out/cost8.db" a8e)" = "$COSTROW | \$0.20 n=5 | \$0.20 n=5"
assert_not_contains "A16: and get no mark" "$(cellh "$(qs "$TMP/o/cost-a8e.html")" 5 1)" 'class="chg'

echo "-- before and after: no milestones, an old db"
out="$(report --db "$EMPTY" --out "$TMP/o/nomil.html")"; rc=$?
assert "A11: no milestones: exits 0" test "$rc" -eq 0
assert "A11: no milestones: says where to add one, in one line" test "$(msec "$(qs "$TMP/o/nomil.html")")" \
  = "Before and after No milestones yet: add one to apps/stats/milestones.json."
cp "$EMPTY" "$TMP/out/nomt.db"; sql "$TMP/out/nomt.db" "DROP TABLE milestones;"
out="$(report --db "$TMP/out/nomt.db" --out "$TMP/o/nomt.html")"; rc=$?
assert "A11: a db without the milestones table: exits 0" test "$rc" -eq 0
assert "A11: and says no data yet, in one line" test "$(msec "$(qs "$TMP/o/nomt.html")")" = "Before and after no data yet"

echo "-- file URLs"
py() { python3 -I -B -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("r", sys.argv[1]); r = importlib.util.module_from_spec(spec)
spec.loader.exec_module(r)
exec(sys.argv[2])' "$RP" "$1" 2>&1; }
assert_contains "a UNC path: host, escaped parts" "$(py 'print(r.file_url("\\\\wsl.localhost\\Ubuntu-24.04\\home\\a b\\x#1%.html"))')" \
  "file://wsl.localhost/Ubuntu-24.04/home/a%20b/x%231%25.html"
assert_contains "a drive path" "$(py 'print(r.file_url("C:\\Users\\a b\\r.html"))')" "file:///C:/Users/a%20b/r.html"

echo "-- a failed write"
cp "$OUT" "$TMP/before.html"; cp "$QS" "$TMP/before-stats.html"
out="$(FX="$FX" OUTF="$OUT" py 'import os
def boom(*a):
    raise OSError("disk full")
r.os.replace = boom
r.main(["--db", os.environ["FX"], "--out", os.environ["OUTF"]])')"; rc=$?
assert "exits non-zero" test "$rc" -ne 0
assert_contains "with the error" "$out" "disk full"
assert "leaves no temp file" test -z "$(find "$TMP/out" -name '.report-*')"
assert "leaves the old report as it was" cmp -s "$OUT" "$TMP/before.html"
assert "and the old stats page" cmp -s "$QS" "$TMP/before-stats.html"

echo "-- served_page: the page as serve.py serves it"
N=nonceNONCEnonce1234; K=tokenTOKENtoken-_123456
# served <html file>: the file as served_page serves it, with $N and $K
served() { N=$N K=$K OUTF="$1" py 'import os
print(r.served_page(open(os.environ["OUTF"]).read(), os.environ["N"], os.environ["K"]))'; }
out="$(served "$QS")"; SERVEDN="$(served "$OUT")"
for page in "$out" "$SERVEDN"; do
  assert_contains "the meta CSP gets the nonce and the server" "$page" \
    "content=\"default-src 'none'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'; script-src 'nonce-$N'; connect-src 'self'\">"
  assert_not_contains "and no longer the file's" "$page" "form-action 'none'\">"
  assert "one script" test "$(grep -o '<script' <<<"$page" | wc -l)" -eq 1
  assert_contains "with the nonce, at the end of the body" "$page" "<script nonce=\"$N\">"
  assert_contains "the token in it" "$page" "var T = \"$K\""
  assert_contains "the script is last in the body" "$page" "})();</script></body></html>"
done
assert_contains "still escaped" "$out" "&lt;script&gt;alert(1)&lt;/script&gt;"
assert_contains "pages A10: Queue stats: its own link to the server" "$out" \
  "<a href=\"/queue-stats.html?t=$K\" data-page=\"queue-stats\" aria-current=\"page\">Queue stats</a>"
assert_contains "pages A10: Queue stats: Queue now's link to /" "$out" "<a href=\"/?t=$K\" data-page=\"queue-now\">Queue now</a>"
assert_contains "pages A10: Queue stats: its own sections stay #<id>" "$out" '<li><a href="#rework">Rework</a></li>'
assert "pages A10: Queue stats: no other href" test -z "$(grep -o 'href="[^"]*"' <<<"$out" | grep -v '^href="data:' | \
  grep -vxE "href=\"(#[a-z-]+|/\?t=$K|/queue-stats\.html\?t=$K|/tasks\.html\?t=$K(#[a-z0-9-]+)?|/done\.html\?t=$K|/kb\.html\?t=$K)\"")"
assert "pages A10: Queue stats: its 6 #<id> links kept" test "$(grep -o 'href="#[a-z-]*"' <<<"$out" | wc -l)" -eq 6
assert_contains "pages A10: Queue now: its own link to /" "$SERVEDN" \
  "<a href=\"/?t=$K\" data-page=\"queue-now\" aria-current=\"page\">Queue now</a>"
assert_contains "pages A10: Queue now: a Queue stats section, at the server, the #<id> kept" "$SERVEDN" \
  "<a href=\"/queue-stats.html?t=$K#rework\" data-page=\"queue-stats\">Rework</a>"
assert_contains "pages A10: Queue now: the Queue stats page" "$SERVEDN" \
  "<a href=\"/queue-stats.html?t=$K\" data-page=\"queue-stats\">Queue stats</a>"
assert "pages A10: Queue now: no link left to a file" test -z "$(grep -o 'href="[^"/#][^"]*"' <<<"$SERVEDN" | grep -v '^href="data:')"
assert "pages A10: Queue now: 14 links, each with the token" test "$(grep -o "href=\"/[^\"]*?t=${K}[#a-z0-9-]*\"" <<<"$SERVEDN" | wc -l)" -eq 14
assert_contains "pages A10: a link to a page not in PAGES is left as it is" "$(py 'print(r.served_page(r.CSP_META + "<a href=\"x.html#y\" data-page=\"nope\">x</a></body>", "nonceNONCEnonce1234", "tokenTOKENtoken-_123456"))')" \
  '<a href="x.html#y" data-page="nope">x</a>'
for f in "$QS" "$OUT"; do
  for bad in "x\"y-1234567890123456" "short"; do
    assert_contains "refuses a nonce like $bad ($(basename "$f"))" "$(B="$bad" OUTF="$f" py 'import os
try:
    r.served_page(open(os.environ["OUTF"]).read(), os.environ["B"], "tokenTOKENtoken-_123456")
except ValueError as ex:
    print("ValueError", ex)')" "ValueError"
  done
  for bad in 'tok"en</script><script>alert(1)//' "short"; do
    assert_contains "refuses a token like $bad ($(basename "$f"))" "$(B="$bad" OUTF="$f" py 'import os
try:
    print(r.served_page(open(os.environ["OUTF"]).read(), "nonceNONCEnonce1234", os.environ["B"])[-200:])
except ValueError as ex:
    print("ValueError", ex)')" "ValueError a nonce and a token are token_urlsafe strings"
  done
done
assert_contains "refuses a page that is not a report" "$(py 'try:
    r.served_page("<html><body></body></html>", "nonceNONCEnonce1234", "tokenTOKENtoken-_123456")
except ValueError as ex:
    print("ValueError", ex)')" "ValueError not a report page"
# An --out name that needs URL quoting, with characters outside [a-z.-]: the link to it is quoted in both files,
# and served_page still points it at /?t=<token>.
WO="$TMP/o/weird/My_report #1.html"; WQ="$(qs "$WO")"
report --db "$FX" --out "$WO" >/dev/null; rc=$?
assert "pages A10: --out My_report #1.html: exit 0" test "$rc" -eq 0
assert_contains "pages A10: its own link is quoted (Queue now)" "$(cat "$WO")" \
  '<a href="My_report%20%231.html" data-page="queue-now" aria-current="page">Queue now</a>'
assert_contains "pages A10: and quoted on Queue stats" "$(cat "$WQ")" '<a href="My_report%20%231.html" data-page="queue-now">Queue now</a>'
for f in "$WO" "$WQ"; do
  page="$(served "$f")"; b="$(basename "$f")"
  assert_contains "pages A10: served, the quoted name's link goes to /?t=<token> ($b)" "$page" \
    "<a href=\"/?t=$K\" data-page=\"queue-now\""
  assert_not_contains "pages A10: served, no link left to the file ($b)" "$page" 'href="My_report'
done

echo "-- the top bar, the sidebar, collapsible sections, the layout and the themes"
SERVED="$out"; SEC_IDS="rework review-value milestones tokens timeline data"
# ids <html> <grep -o pattern> <prefix to cut>: the matches' ids, in order, space-separated
ids_of() { grep -o "$2" <<<"$1" | sed -E "s/^$3//; s/\".*//" | tr '\n' ' ' | sed 's/ $//'; }
# navpairs <html file>: the sidebar's links as href|text, one per line
navpairs() { python3 -I -B -c 'import html, re, sys
n = re.findall(r"<nav[ >].*?</nav>", open(sys.argv[1]).read())
for h, t in re.findall(r"<a href=\"([^\"]*)\"[^>]*>([^<]*)</a>", n[0] if len(n) == 1 else ""):
    print("%s|%s" % (h, html.unescape(t)))' "$1"; }
TITLES="Rework|Review value|Before and after|Cost and tokens|Timeline|Data"
# want_pairs <section link prefix>: the sidebar's expected links, with that before each section's #<id>
want_pairs() { local ids titles i id
  read -ra ids <<<"$SEC_IDS"; IFS='|' read -ra titles <<<"$TITLES"
  printf 'fx.html|Queue now\nqueue-stats.html|Queue stats\n'
  for i in "${!ids[@]}"; do printf '%s#%s|%s\n' "$1" "${ids[$i]}" "${titles[$i]}"; done
  printf 'tasks.html|Tasks\n'
  printf '%s#overview|Overview\n%s#now|Now\n%s#next|Next\n' "$2" "$2" "$2"
  printf 'done.html|Done\nkb.html|KB\n'; }
TP="$TMP/out/tasks.html"
for f in "$OUT" "$QS" "$TP"; do
  b="$(basename "$f")"; h="$(cat "$f")"
  assert "pages A5: one <nav ($b)" test "$(grep -o '<nav' "$f" | wc -l)" -eq 1
  assert "pages A5: no other links row: no <nav> without attributes ($b)" test "$(grep -c '<nav>' "$f")" -eq 0
  HD="$(grep -o '<header>.*</header>' "$f")"
  HT="$(python3 -I -B -c 'import html, re, sys
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", sys.argv[1]))).strip())' "$HD")"
  case "$b" in fx.html) crumb="PR queue Queue now" ;; tasks.html) crumb="Work Tasks" ;; *) crumb="PR queue Queue stats" ;; esac
  assert "A4: the top bar's text, in the order of the markup ($b)" grep -qE "^$crumb Last ingested: [^ ]+ [^ ]+\. Opened as a file: run raptor-stats to refresh\. Theme Default Iris Refresh$" <<<"$HT"
  assert_contains "A4: the hidden Refresh button, with its icon ($b)" "$HD" '<button id="refresh" type="button" hidden><svg '
  assert_contains "A4: the file note ($b)" "$HD" '<span class="sub" id="refresh-note">Opened as a file: run raptor-stats to refresh.</span>'
  assert_contains "A4: Last ingested ($b)" "$HD" '<span class="sub">Last ingested: '
  assert_contains "A4: the hidden theme picker ($b)" "$HD" '<label class="palette" id="palette-picker" hidden>Theme <span class="select"><select id="palette">'
  assert_contains "A4: with its two options ($b)" "$HD" '<option value="">Default</option><option value="iris">Iris</option></select><svg '
  assert_contains "A4: the picker and then Refresh are last in the bar ($b)" "$HD" '</svg></span></label><button id="refresh"'
  assert_not_contains "A4: the header has no logo ($b)" "$HD" "<img"
  assert_contains "A4: the breadcrumb: the category, an icon slash, the title ($b)" "$HD" "<header><div class=\"crumb\"><span>$(case "$b" in tasks.html) echo Work ;; *) echo PR queue ;; esac)</span><svg "
  assert "A4: the header comes first in the content column, before main ($b)" grep -q '</nav><div class="col"><header>.*</header><main>' "$f"
  NV="$(grep -o '<nav.*</nav>' "$f")"
  NT="$(python3 -I -B -c 'import html, re, sys
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", sys.argv[1]))).strip())' "$NV")"
  assert "A7: the nav starts with the logo, then the name ($b)" grep -qE '^<nav aria-label="Pages"><img class="logo" src="data:image/png;base64,[A-Za-z0-9+/]*=*" alt=""><div class="brand">clauderaptor<span>stats</span></div><details open data-nav="cat-pr-queue">' <<<"$NV"
  assert "A7: its text starts with the name, then the category ($b)" grep -q '^clauderaptor stats PR queue Queue now Queue stats ' <<<"$NT"
  assert_contains "A7: the category PR queue, a <details open>, then the two page details ($b)" "$NV" '<details open data-nav="cat-pr-queue"><summary>PR queue<svg class="chev"'
  assert_contains "A7: the category's list opens with the Queue now page ($b)" "$NV" '</summary><ul><li><details open data-nav="page-queue-now"><summary>'
  assert "A3: Queue now lists no sections, so its summary has no chevron ($b)" grep -qE '<details open data-nav="page-queue-now"><summary><svg [^>]*>(<path [^>]*>)+</svg><a [^>]*>Queue now</a></summary></details></li><li><details open data-nav="page-queue-stats"><summary><svg [^>]*>(<path [^>]*>)+</svg><a [^>]*>Queue stats</a><svg class="chev"[^>]*>(<path [^>]*>)+</svg></summary><ul><li>' <<<"$NV"
  icons="$(python3 -I -B -c 'import re, sys
for k, s in re.findall(r"<details open data-nav=\"page-([a-z-]+)\"><summary>(.*?)</summary>", sys.argv[1]):
    first = re.match(r"<svg [^>]*aria-hidden=\"true\"[^>]*>(?:<path [^>]*>)+</svg><a [^>]*>[^<]*</a>", s)
    print(k, "one icon before the link" if first and s.count("<svg") == (2 if k in ("queue-stats", "tasks") else 1) and "xmlns" not in s else "bad: " + s[:80])' "$NV")"
  assert "A7: each page's summary has one aria-hidden icon before its link, no xmlns ($b)" test "$icons" = "queue-now one icon before the link
queue-stats one icon before the link
tasks one icon before the link
done one icon before the link
kb one icon before the link"
  assert "pages A3: the sidebar's details are the three categories and the five pages, all open ($b)" test \
    "$(grep -o '<details[^>]*>' <<<"$NV" | tr '\n' ' ')" = '<details open data-nav="cat-pr-queue"> <details open data-nav="page-queue-now"> <details open data-nav="page-queue-stats"> <details open data-nav="cat-work"> <details open data-nav="page-tasks"> <details open data-nav="page-done"> <details open data-nav="cat-knowledge"> <details open data-nav="page-kb"> '
  assert "pages A4: aria-current once ($b)" test "$(grep -o '<a [^>]*aria-current="page"' "$f" | wc -l)" -eq 1
done
assert "pages A3: Queue stats' sidebar: the pages, then its sections as #<id>" test "$(navpairs "$QS")" = "$(want_pairs "" tasks.html)"
assert "pages A3: Queue now's sidebar: the same, its sections as queue-stats.html#<id>" test "$(navpairs "$OUT")" = "$(want_pairs queue-stats.html tasks.html)"
assert "tasks A2: Tasks' sidebar: Overview, Now and Next as #<id>, the Queue stats sections as queue-stats.html#<id>" test "$(navpairs "$TP")" = "$(want_pairs queue-stats.html "")"
assert "pages A3: 14 links in the sidebar" test "$(navpairs "$OUT" | wc -l)" -eq 14
assert "tasks A2: aria-current is Tasks' own link, once, on tasks.html" test "$(grep -o '<a [^>]*aria-current="page"[^>]*>[^<]*</a>' "$TP")" = '<a href="tasks.html" data-page="tasks" aria-current="page">Tasks</a>'
assert_contains "tasks A2: title" "$(cat "$TP")" "<title>Tasks · clauderaptor stats</title>"
assert_contains "tasks A2: the breadcrumb" "$(grep -o '<header>.*</header>' "$TP")" '<div class="crumb"><span>Work</span>'
assert "tasks A2: on the other pages the link to Tasks is tasks.html" test "$(grep -c '<a href="tasks.html" data-page="tasks">Tasks</a>' "$OUT")" -eq 1
assert_contains "pages A4: on Queue now, its own link" "$HN" '<a href="fx.html" data-page="queue-now" aria-current="page">Queue now</a>'
assert_contains "pages A4: on Queue stats, its own link" "$H" '<a href="queue-stats.html" data-page="queue-stats" aria-current="page">Queue stats</a>'
assert_contains "pages A5: Queue now's title" "$HN" "<title>Queue now · clauderaptor stats</title>"
assert_contains "pages A5: Queue stats' title" "$H" "<title>Queue stats · clauderaptor stats</title>"
assert_contains "pages A5: Queue stats starts with today's h1 and its line about n" "$H" \
  '</header><main><h1>clauderaptor: how the PR queue is doing</h1><p class="sub">A round is one run of a branch through the queue. Shares show their n; below 5 they say "not enough data".</p><div class="sections"><section id="rework"'
assert_not_contains "pages A5: Queue now has no h1" "$HN" "<h1>"
assert "A1: the sections are the 6, in order" test "$(ids_of "$H" '<section id="[a-z-]*"' '<section id="')" = "$SEC_IDS"
pairs="$(python3 -I -B -c 'import re, sys
h = open(sys.argv[1]).read()
links = re.findall(r"<a href=\"#([a-z-]+)\">([^<]*)</a>", re.search(r"<nav[ >].*?</nav>", h).group(0))
secs = re.findall(r"<section id=\"([a-z-]+)\"[^>]*><details open><summary><h2>([^<]*)</h2>", h)
print("same" if links == secs and len(links) == 6 else "differ: %r %r" % (links, secs))' "$QS")"
assert_contains "pages A3: each link's text is its section's title" "$pairs" "same"
# No link dangles: on each page (the fixture's and Queue now's), ids are unique, a #<id> is a section of that page
# and a queue-stats.html#<id> a section of queue-stats.html next to it.
for f in "$OUT" "$QS" "$TP" "$QOUT" "$(qs "$QOUT")" "$(dirname "$QOUT")/tasks.html"; do
  b="$(basename "$f")"; s="$(qs "$f")"; t="$(dirname "$f")/tasks.html"
  assert "pages A7: ids are unique ($b)" test -z "$(grep -o ' id="[^"]*"' "$f" | sort | uniq -d)"
  while read -r id; do
    assert "pages A7: #$id is an id once ($b)" test "$(grep -o "id=\"$id\"" "$f" | wc -l)" -eq 1
    assert "pages A7: on a <section> ($b)" test "$(grep -o "<[a-z]* id=\"$id\"" "$f")" = "<section id=\"$id\""
  done < <(grep -o 'href="#[a-z0-9-]*"' "$f" | sed -E 's/href="#//; s/"//' | grep -vxE 'task-[0-9]+|close')  # the story panels: see "panels A9"
  while read -r id; do
    assert "pages A7: queue-stats.html#$id is a section there ($b)" test "$(grep -o "<[a-z]* id=\"$id\"" "$s")" = "<section id=\"$id\""
  done < <(grep -o 'href="queue-stats.html#[a-z-]*"' "$f" | sed -E 's/href="queue-stats.html#//; s/"//')
  while read -r id; do
    assert "tasks A13: tasks.html#$id is a section there ($b)" test "$(grep -o "<[a-z]* id=\"$id\"" "$t")" = "<section id=\"$id\""
  done < <(grep -o 'href="tasks.html#[a-z0-9-]*"' "$f" | sed -E 's/href="tasks.html#//; s/"//')
done
assert "pages A7: Queue stats has its 6 own links" test "$(grep -o 'href="#' "$QS" | wc -l)" -eq 6
assert "pages A7: Queue now has 6 links to them" test "$(grep -o 'href="queue-stats.html#' "$OUT" | wc -l)" -eq 6
assert "pages A7: Queue now's page link is its own file" test "$(grep -o 'href="[a-z.-]*html" data-page="queue-now"' "$QOUT")" = 'href="queue.html" data-page="queue-now"'
CSSX="$(py 'print(r.CSS)')"
# rule <selector> [css]: the declarations of the rules with exactly this selector (media blocks flattened)
rule() { python3 -I -B -c 'import re, sys
css = re.sub(r"/\*.*?\*/", "", sys.argv[2], flags=re.S)
css = re.sub(r"@media[^{]*\{((?:[^{}]*\{[^}]*\})*)\s*\}", r"\1", css)
print(";".join(b for s, b in re.findall(r"([^{}]+)\{([^}]*)\}", css) if s.strip() == sys.argv[1]))' "$1" "${2:-$CSSX}"; }
# decl <selector> <property>: that property's values in those rules
decl() { rule "$1" | tr ';' '\n' | sed -n "s/^$2://p" | tr '\n' ' ' | sed 's/ $//'; }
assert "pages: the sidebar stays in view (sticky)" test "$(decl nav position)" = sticky
assert "pages: at top:0" test "$(decl nav top)" = 0
assert "pages A8: its declared width is all of it (border-box)" test "$(decl nav box-sizing)" = border-box
assert "pages A8: and doesn't shrink" test "$(decl nav flex)" = none
assert "A13: the better mark's colour is a theme variable" test "$(decl '.chg.better' color)" = "var(--series-3)"
assert "A13: the worse mark's colour is a theme variable" test "$(decl '.chg.worse' color)" = "var(--warn)"
assert "A15: the section heading is a flex row, its chevron at the right" test "$(decl 'section>details>summary' display)" = flex
assert "A15: with no margin of its own" test "$(decl 'section>details>summary h2' margin)" = 0
assert "A4: forced colors: the links are LinkText" grep -q '@media (forced-colors:active){[^@]*nav a{color:LinkText}' <<<"$CSSX"
sec5="$(python3 -I -B -c 'import re, sys
h = open(sys.argv[1]).read()
heads = re.findall(r"<section id=\"([a-z-]+)\"(?: class=\"wide\")?><details open><summary><h2>([^<]*)</h2></summary>", h)
bodies = re.findall(r"<section id=\"[a-z-]+\"[^>]*>(.*?)</section>", h)
ok = len(bodies) == 6 and all(b.startswith("<details open>") and b.endswith("</details>") and b.count("<details open>") == 1 for b in bodies)
print(" ".join(i for i, _ in heads), "|", "bodies inside" if ok else "bodies not inside")' "$QS")"
assert_contains "A5: 6 sections, each <details open><summary><h2>, in order" "$sec5" "$SEC_IDS | bodies inside"
assert "A6: only the 6 section details and the sidebar's 8 are open" test "$(grep -o '<details[^>]*>' "$QS" | grep -vx '<details>' | sed 's/ data-nav="[a-z-]*"/ data-nav/' | LC_ALL=C sort | uniq -c | tr -s ' ' | tr '\n' '|')" = " 8 <details open data-nav>| 6 <details open>|"
assert_contains "A6: the Table details are still there, closed" "$H" "<details><summary>Table</summary>"
assert "A8: main is 1536px" test "$(decl main max-width)" = 1536px
assert_not_contains "A8: and nothing is 760px any more" "$CSSX" "max-width:760px"
SW="$(decl nav width)"; NBP=1420
assert "pages A8: the sidebar declares its width in px" grep -qxE '[0-9]+px' <<<"$SW"
assert "pages A8: the sidebar is 248px wide, and the breakpoint a fixed 1420px" test "$SW" = 248px
MQ="$(NBP=$NBP py 'import os, re; m = re.findall(r"@media \(min-width:%spx\)\{[^@]*?\}\}" % os.environ["NBP"], r.CSS); print(m[0] if len(m) == 1 else "")')"
assert "A8: one @media (min-width:${NBP}px) rule" test -n "$MQ"
assert "pages A8: the only min-width media rule" test "$(grep -o '@media (min-width:' <<<"$CSSX" | wc -l)" -eq 1
assert_contains "pages A8: README Layout names it" "$(cat "$ROOT/apps/stats/README.md")" "From a ${NBP}px window (the ${SW} sidebar leaves 1172px for the page)"
assert "A8: from ${NBP}px, the sections are two columns" test "$(decl .sections grid-template-columns)" = "1fr 1fr"
assert_contains "A8: in the ${NBP}px media rule" "$(rule .sections "$MQ")" "display:grid;grid-template-columns:1fr 1fr"
assert_contains "A8: column gap 16px" "$(rule .sections "$MQ")" "column-gap:16px"
assert_contains "A8: rows aligned at the top" "$(rule .sections "$MQ")" "align-items:start"
assert_contains "A8: a 16px row gap" "$(rule .sections "$MQ")" "row-gap:16px"
assert "A8: no section margins in the grid" test "$(rule '.sections>section' "$MQ")" = "margin:0;min-width:0"
assert "A8: wide sections span both columns, in the grid" test "$(rule .wide "$MQ")" = "grid-column:1/-1"
assert "A8: outside it, the wrapper is no grid" test -z "$(rule .sections "${CSSX/"$MQ"/}")$(rule .wide "${CSSX/"$MQ"/}")"
assert "A2: the wide sections" test "$(ids_of "$HN$H" '<section id="[a-z-]*" class="wide"' '<section id="')" = "queue-now milestones tokens timeline"
assert "A8: the header and the sidebar are outside the wrapper" grep -q '</header><main><div class="sections"><section id="queue-now"' "$OUT"
assert "A9: .chart is capped at 722px" test "$(decl .chart max-width)" = 722px
widths="$(python3 -I -B -c 'import re, sys
css = re.sub(r"/\*.*?\*/", "", sys.argv[1], flags=re.S)
for sel, body in re.findall(r"([^{}]+)\{([^{}]*)\}", css):
    if re.search(r"\.chart|\bsvg\b", sel):
        for p, v in re.findall(r"(?:^|;)\s*((?:max-)?width):([^;]*)", body):
            print(sel.strip(), p, v)' "$CSSX")"
assert "A9: no other width on .chart or svg (but the KB figures' svg, which fits its column)" test "$(grep -vxE '\.chart (width 100%|max-width 722px)|\.kb-figure svg max-width 100%' <<<"$widths")" = ""
assert "A9: the table rule keeps width:100%" test "$(decl table width)" = 100%
assert "A9: and has no max-width" test -z "$(decl table max-width)"
sizes="$(grep -oE 'font(-size)?:[0-9.]+[a-z%]*' <<<"$CSSX" | sed -E 's/.*://' | sort -u | tr '\n' ' ')"
assert "A10: only today's font sizes" test "$sizes" = "12px 13px 14px 17px 22px "
for rs in "body:font:14px/1.45" "h1:font-size:22px" "h2:font-size:17px" "h3:font-size:14px" "h4:font-size:13px" \
  "table:font-size:13px" ".chart text:font:12px" "section>details details>summary:font-size:12px" \
  "section>details>summary:font-size:17px"; do
  sel="${rs%%:*}"; want="${rs#*:}"
  assert "A10: $sel keeps $want" grep -q "\(^\|;\)${want//./\\.}" <<<"$(rule "$sel" | tr ';' '\n')"
done
for bad in zoom "vw" "vh" "clamp(" "scale("; do assert_not_contains "A10: no $bad" "$CSSX" "$bad"; done
assert_contains "A11: the script keeps collapsed sections in sessionStorage" "$SERVED" 'sessionStorage.getItem(CK)'
assert_contains "A11: and saves them" "$SERVED" 'sessionStorage.setItem(CK, JSON.stringify(c))'
assert_contains "A11: the collapsed ones (not the open ones)" "$SERVED" \
  '      if (!ds[j].open) c.push(ds[j].parentNode.id);'
# The whole section block, as one string: the restore loop, and a save that replaces only this page's ids and
# keeps the stored ids of the other page's sections (Queue now and Queue stats share CK).
assert_contains "pages A9: the section memory, restore and save, keeps the other page's collapsed ids" "$SERVED" '  function save() {
    var c = [], here = [];
    for (var j = 0; j < ds.length; j++) {
      here.push(ds[j].parentNode.id);
      if (!ds[j].open) c.push(ds[j].parentNode.id);
    }
    for (j = 0; j < shut.length; j++) if (typeof shut[j] === "string" && here.indexOf(shut[j]) < 0) c.push(shut[j]);
    try { sessionStorage.setItem(CK, JSON.stringify(c)); } catch (x) {}
  }
  for (i = 0; i < ds.length; i++) {
    if (shut.indexOf(ds[i].parentNode.id) >= 0) ds[i].open = false;
    ds[i].addEventListener("toggle", save);
  }
  var SK = '
assert_contains "A11: on each section's toggle" "$SERVED" 'ds[i].addEventListener("toggle", save)'
assert_contains "A11: of the sections' details" "$SERVED" 'document.querySelectorAll("section > details")'
assert_contains "A11: closes only the stored sections' ids" "$SERVED" 'if (shut.indexOf(ds[i].parentNode.id) >= 0) ds[i].open = false;'
pos() { local x="${SERVED%%"$1"*}"; echo "${#x}"; }
assert "A11/A19: storage code runs before the Refresh check" test "$(pos 'if (!b || !n) return;')" -gt "$(pos 'addEventListener("toggle"')" -a \
  "$(pos 'if (!b || !n) return;')" -gt "$(pos 'document.cookie.split')"
assert "pages A9: the sidebar's storage runs before the Refresh check too" test "$(pos 'if (!b || !n) return;')" -gt "$(pos 'nd[i].addEventListener("toggle", saveNav)')" -a \
  "$(pos 'nd[i].addEventListener("toggle", saveNav)')" -gt "$(pos 'sessionStorage.setItem(SK')"
assert_contains "pages A9: the sidebar's key" "$SERVED" 'var SK = "clauderaptor-stats-sidebar", nd = document.querySelectorAll("nav details[data-nav]"), fold = [];'
assert_contains "pages A9: read on load, only an array kept" "$SERVED" '    fold = JSON.parse(sessionStorage.getItem(SK) || "[]");
    if (!Array.isArray(fold)) fold = [];
  } catch (x) { fold = []; }'
assert_contains "pages A9: saves the folded ones (not the open ones), by key" "$SERVED" \
  'for (var j = 0; j < nd.length; j++) if (!nd[j].open) c.push(nd[j].getAttribute("data-nav"));
    try { sessionStorage.setItem(SK, JSON.stringify(c)); } catch (x) {}'
assert_contains "pages A9: folds only the stored keys, compared with the page's own" "$SERVED" \
  'if (fold.indexOf(nd[i].getAttribute("data-nav")) >= 0) nd[i].open = false;'
assert_contains "pages A9: on each sidebar details' toggle" "$SERVED" 'nd[i].addEventListener("toggle", saveNav);'
# The whole sidebar block, as one string: the restore loop runs over every sidebar <details>, folds only the
# stored keys, and opens none.
assert_contains "pages A9: the sidebar block, read, save and the restore loop, as one" "$SERVED" '  var SK = "clauderaptor-stats-sidebar", nd = document.querySelectorAll("nav details[data-nav]"), fold = [];
  try {
    fold = JSON.parse(sessionStorage.getItem(SK) || "[]");
    if (!Array.isArray(fold)) fold = [];
  } catch (x) { fold = []; }
  function saveNav() {
    var c = [];
    for (var j = 0; j < nd.length; j++) if (!nd[j].open) c.push(nd[j].getAttribute("data-nav"));
    try { sessionStorage.setItem(SK, JSON.stringify(c)); } catch (x) {}
  }
  for (i = 0; i < nd.length; i++) {
    if (fold.indexOf(nd[i].getAttribute("data-nav")) >= 0) nd[i].open = false;
    nd[i].addEventListener("toggle", saveNav);
  }
  function palette(v) {'
assert_contains "pages A9: the section memory is as it was" "$SERVED" 'var CK = "clauderaptor-stats-collapsed"'
assert "pages A9: the sidebar's details have the keys the script reads" test "$(grep -o 'data-nav="[a-z-]*"' "$QS" | tr '\n' ' ')" = \
  'data-nav="cat-pr-queue" data-nav="page-queue-now" data-nav="page-queue-stats" data-nav="cat-work" data-nav="page-tasks" data-nav="page-done" data-nav="cat-knowledge" data-nav="page-kb" '
untried="$(python3 -I -B -c 'import sys
ls = sys.stdin.read().split("\n")
for k, l in enumerate(ls):
    t = "Storage." if "Storage." in l else "document.cookie" if "document.cookie" in l else None
    if t and not ("try {" in l.split(t)[0] or (k and ls[k - 1].rstrip().endswith("try {"))):
        print(l)' <<<"$SERVED")"
assert "A11/A19: every storage call is inside a try" test -z "$untried"
assert "A11/A19: each try has a catch" test "$(grep -o 'try {' <<<"$SERVED" | wc -l)" -eq "$(grep -o 'catch (x)' <<<"$SERVED" | wc -l)"
assert "A11/A19: storage calls (6 sessionStorage, 2 cookie)" test "$(grep -oE 'sessionStorage\.|document\.cookie' <<<"$SERVED" | wc -l)" -eq 8
assert_not_contains "A11: no innerHTML" "$SERVED" "innerHTML"
assert_not_contains "A11: no insertAdjacentHTML or document.write" "$SERVED" "HTML("
assert_contains "A11: the script starts as before" "$SERVED" "<script nonce=\"$N\">(function () {"
assert_contains "A11: and the page ends as before" "$SERVED" "})();</script></body></html>"
assert_not_contains "A11: the file has no sessionStorage" "$H" "sessionStorage"
assert_not_contains "pages A9: nor the Queue now file" "$HN" "sessionStorage"
assert_contains "A12: the served page has the sidebar, the logo first" "$SERVED" '<nav aria-label="Pages"><img class="logo" src="data:image/png;base64,'
assert "A12: and the 6 open sections" test "$(grep -o '<details open><summary><h2>' <<<"$SERVED" | wc -l)" -eq 6
DEF='.viz-root{color-scheme:light;--surface-1:#fcfcfb;--page:#f9f9f7;--text-primary:#0b0b0b;--text-secondary:#52514e;
--muted:#898781;--grid:#e1e0d9;--axis:#c3c2b7;--border:rgba(11,11,11,.10);--series-1:#2a78d6;--series-2:#eb6834;
--series-3:#1baf7a;--track:#cde2fb}
@media (prefers-color-scheme:dark){:root:where(:not([data-theme="light"])) .viz-root{color-scheme:dark;
--surface-1:#1a1a19;--page:#0d0d0d;--text-primary:#f0efec;--text-secondary:#c3c2b7;--grid:#2c2c2a;--axis:#383835;
--border:rgba(255,255,255,.10);--series-1:#3987e5;--series-2:#d95926;--series-3:#199e70;--track:#184f95}}
:root[data-theme="dark"] .viz-root{color-scheme:dark;--surface-1:#1a1a19;--page:#0d0d0d;--text-primary:#f0efec;
--text-secondary:#c3c2b7;--grid:#2c2c2a;--axis:#383835;--border:rgba(255,255,255,.10);--series-1:#3987e5;
--series-2:#d95926;--series-3:#199e70;--track:#184f95}'
assert_contains "A16: Default's light and dark values, as today, without data-palette" "$CSSX" "$DEF"
assert "A16: they come first, before any Iris rule" test "${CSSX%%"$DEF"*}" = $'\n'
assert_contains "A16: the page has no data-palette (Default)" "$H" '<html lang="en"><head>'
assert "A16: data-palette only in the Iris rules" test "$(grep -o 'data-palette' <<<"$CSSX" | wc -l)" -eq "$(grep -o 'data-palette' "$QS" | wc -l)"
# css_check <mode>: python over $CSSX, for the Iris and contrast asserts below
css_check() { python3 -I -B -c 'import re, sys
mode, css = sys.argv[1], re.sub(r"/\*.*?\*/", "", sys.argv[2], flags=re.S)
MEDIA = re.compile(r"@media[^{]*\{((?:[^{}]*\{[^}]*\})*)\s*\}")
in_media = " ".join(m.group(1) for m in MEDIA.finditer(css))
flat = MEDIA.sub(r"\1", css)
rules = [(s.strip(), dict(d.split(":", 1) for d in b.replace("\n", "").split(";") if d)) for s, b in re.findall(r"([^{}]+)\{([^}]*)\}", flat)]
def props(sel):
    out = {}
    for s, d in rules:
        if s == sel:
            out.update(d)
    return out
IRIS = ":root[data-palette=\"iris\"] .viz-root"
DARK = ":root[data-theme=\"dark\"] .viz-root"
if mode == "iris":
    sels = [s for s, d in rules if "data-palette" in s]
    print("one rule with data-palette:", "ok" if sels == [IRIS] else "differs: %r" % sels)
    print("none in a media block:", "ok" if "data-palette" not in in_media else "a @media block has it")
    got = props(IRIS)
    want = {"color-scheme": "dark", "--page": "#16131f", "--surface-1": "#241f32", "--text-primary": "#ece6f2",
            "--text-secondary": "#aaa1b9", "--muted": "#7a7090", "--grid": "#332c45", "--axis": "#41395a", "--border": "#4b4364",
            "--accent": "#9d7df2", "--series-1": "#3987e5", "--series-2": "#d95926", "--series-3": "#199e70",
            "--track": "#184f95", "--shadow": "none", "--theme-blue": "#7ab3f5", "--theme-teal": "#4fd1c5",
            "--theme-green": "#7bd88f", "--theme-amber": "#f0b94a", "--theme-orange": "#f59a5b", "--theme-red": "#f47a7a",
            "--theme-pink": "#f08cc0", "--theme-violet": "#b9a0ff",
            "--hover": "color-mix(in srgb,var(--text-primary) 5%,transparent)", "--active": "color-mix(in srgb,var(--text-primary) 8%,transparent)",
            "--tint": "color-mix(in srgb,var(--text-primary) 3%,transparent)", "--warn": "color-mix(in srgb,var(--series-2) 72%,var(--text-primary))"}
    print("values:", "ok" if got == want else "differs: %r" % got)
    # every custom property any Default rule sets (the three colour rules and the token rule), so no Default value
    # can reach Iris
    named = {k for s, d in rules if ".viz-root" in s and "data-palette" not in s for k in d if k.startswith("--")}
    print("every Default property is set:", "ok" if named <= set(got) else "missing %r" % sorted(named - set(got)))
    old = "#ede6fa #fcfaff #241523 #5c4b78 #8b7ba8 #e3daf4 #d3c6ec #d5c8ee #6c47c9".split()
    print("no Iris light value left:", "ok" if not [h for h in old if h in css] else [h for h in old if h in css])
    print("a --shadow in Default light, none in Default dark:", "ok" if "rgba" in props(".viz-root").get("--shadow", "") and props(DARK).get("--shadow") == "none" else "bad")
else:
    def hexc(c): return tuple(int(c[i:i + 2], 16) for i in (1, 3, 5)) + (1.0,)
    def mix(a, pa, b, pb):  # per-channel mix of two (r, g, b, alpha) colours, premultiplied
        pa, pb = pa / (pa + pb), pb / (pa + pb)
        al = a[3] * pa + b[3] * pb
        return tuple((a[k] * a[3] * pa + b[k] * b[3] * pb) / al for k in range(3)) + (al,)
    def ev(v, env):
        v = v.strip()
        if v.startswith("#"): return hexc(v)
        if v == "transparent": return (0, 0, 0, 0.0)
        m = re.fullmatch(r"var\((--[a-z0-9-]+)\)", v)
        if m: return ev(env[m.group(1)], env)
        m = re.fullmatch(r"color-mix\(in srgb,(.*)\)", v)
        if m:
            parts = re.findall(r"((?:var\([^)]*\)|#[0-9a-f]{6}|transparent))(?: (\d+)%)?", m.group(1))
            (c1, p1), (c2, p2) = parts
            p1 = float(p1) if p1 else 100 - float(p2)
            p2 = float(p2) if p2 else 100 - p1
            return mix(ev(c1, env), p1, ev(c2, env), p2)
        raise SystemExit("cannot read " + v)
    def over(fg, bg):
        return tuple(fg[k] * fg[3] + bg[k] * (1 - fg[3]) for k in range(3)) + (1.0,)
    def lum(c):
        v = [x / 255 for x in c[:3]]
        v = [x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in v]
        return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
    def ratio(a, b):
        a, b = sorted((lum(a), lum(b)), reverse=True)
        return (a + 0.05) / (b + 0.05)
    # the checker itself: #eb6834 on #fcfcfb is 3.12 and fails; black on it passes
    low = ratio(hexc("#eb6834"), hexc("#fcfcfb")); high = ratio(hexc("#0b0b0b"), hexc("#fcfcfb"))
    print("checker: %.2f fails, %.2f passes:" % (low, high), "ok" if round(low, 2) == 3.12 and low < 4.5 <= high else "bad")
    light = props(".viz-root")
    themes = {"Default light": light, "Default dark": {**light, **props(DARK)}, "Iris": {**light, **props(IRIS)}}
    for name, env in themes.items():
        page, surf = ev(env["--page"], env), ev(env["--surface-1"], env)
        tint = over(ev(env["--tint"], env), surf)
        bad = []
        for t, need in (("--text-primary", 4.5), ("--text-secondary", 4.5), ("--muted", 3.0)):
            for bg, bgname in ((page, "--page"), (surf, "--surface-1"), (tint, "--tint")):
                if t == "--muted" and bgname == "--tint": continue
                r = ratio(ev(env[t], env), bg)
                if r < need: bad.append((t, bgname, round(r, 2)))
        dec = props(".decide")
        dbg = over(ev(dec["background"], env), surf)
        r = ratio(ev(dec["color"], env), dbg)
        if r < 4.5: bad.append((".decide", "its background", round(r, 2)))
        bdg = props(".badge"); bbg = over(ev(bdg["background"], env), surf)
        r = ratio(ev(bdg["color"], env), bbg)
        if r < 4.5: bad.append((".badge", "its background", round(r, 2)))
        r = ratio(ev(props(".badge.run")["color"], env), bbg)
        if r < 4.5: bad.append((".badge.run", "the .badge background", round(r, 2)))
        wn = props(".badge.warn"); wbg = over(ev(wn["background"], env), surf)
        r = ratio(ev(wn["color"], env), wbg)
        if r < 4.5: bad.append((".badge.warn", "its background", round(r, 2)))
        for sel in [".theme-label"] + [".tc-" + c for c in ("blue", "teal", "green", "amber", "orange", "red", "pink", "violet")]:
            tl = props(sel); tbg = over(ev(tl["background"], env), surf)
            r = ratio(ev(tl["color"], env), tbg)
            if r < 4.5: bad.append((sel, "its background", round(r, 2)))
        for sel in [".now-card"] + [".nc-" + c for c in ("blue", "teal", "green", "amber", "orange", "red", "pink", "violet")]:
            nbg = over(ev(props(sel)["background"], env), surf)
            for tt in ("--text-primary", "--text-secondary"):
                r = ratio(ev(env[tt], env), nbg)
                if r < 4.5: bad.append((sel, tt, round(r, 2)))
        lbg = over(ev(props("ul.q,ol.q")["background"], env), surf)
        for sel in (".when", ".why"):
            r = ratio(ev(props(sel)["color"], env), lbg)
            if r < 4.5: bad.append((sel, "the row list", round(r, 2)))
        nb = props("ol.q li::before")
        r = ratio(ev(nb["color"], env), over(ev(nb["background"], env), lbg))
        if r < 4.5: bad.append(("ol.q li::before", "its background", round(r, 2)))
        print("%s contrast: %s" % (name, "AA" if not bad else bad))' "$1" "${2:-$CSSX}"; }
IRIS_OUT="$(css_check iris)"; CONTRAST="$(css_check contrast)"
for want in "one rule with data-palette: ok" "none in a media block: ok" "values: ok" "every Default property is set: ok" \
  "no Iris light value left: ok" "a --shadow in Default light, none in Default dark: ok"; do
  assert_contains "A2: Iris is one dark rule outside any @media ($want)" "$IRIS_OUT" "$want"
done
assert_contains "A3: the checker flags #eb6834 on #fcfcfb (3.12) and passes black on it" "$CONTRAST" "checker: 3.12 fails, 19.17 passes: ok"
for m in "Default light" "Default dark" "Iris"; do
  assert_contains "A3: $m: primary and secondary text, the .decide badge and Queue now's badges and rows reach 4.5:1, muted 3:1" "$CONTRAST" "$m contrast: AA"
done
BADWARN="$(css_check contrast "$(sed -E '/^\.badge\.warn\{/,/\}/ s/color:var\(--warn\)/color:var(--series-2)/' <<<"$CSSX")")"
assert_contains "queue A12: the checker names .badge.warn when its colour is --series-2 (Default light)" "$BADWARN" "Default light contrast: [('.badge.warn'"
BADGREEN="$(css_check contrast "$(sed -E 's/--theme-green:#246a29/--theme-green:#7bd88f/' <<<"$CSSX")")"
assert_contains "done A8: the checker names .tc-green when its light colour is the dark one (Default light)" "$BADGREEN" "Default light contrast: [('.tc-green'"
assert_contains "done A8: and it stays AA on the others" "$BADGREEN" "Default dark contrast: AA"
assert "A4: the top bar is 56px high at least" test "$(decl header min-height)" = 56px
assert "A4: with a bottom border" grep -q '^1px solid' <<<"$(decl header border-bottom)"
# A5: in the plain file the controls with a hidden attribute stay hidden, though their class sets a display
hidcheck() { python3 -I -B -c 'import re, sys
page, css = sys.argv[1], re.sub(r"/\*.*?\*/", "", sys.argv[2], flags=re.S)
css = re.sub(r"@media[^{]*\{((?:[^{}]*\{[^}]*\})*)\s*\}", r"\1", css)
rules = [(s.strip(), b) for s, b in re.findall(r"([^{}]+)\{([^}]*)\}", css)]
page = re.sub(r"<style>.*?</style>", "", page, flags=re.S)
tags = re.findall(r"<[a-z]+ [^>]*? hidden>", page)
print("%d hidden elements" % len(tags))
for t in tags:
    cls, eid = re.search(r"class=\"([^\"]*)\"", t), re.search(r"id=\"([^\"]*)\"", t)
    tag = re.match(r"<([a-z]+)", t).group(1)
    key = "." + cls.group(1).split()[0] if cls else "#" + eid.group(1) if eid else tag
    # what sets its own display: its class, its id or, for a button without either, the .tools button rule
    own = [i for i, (s, b) in enumerate(rules) if "display:" in b and (s == key or s.endswith(" " + tag) and not cls)]
    hide = [i for i, (s, b) in enumerate(rules) if s in (key + "[hidden]", "[hidden]") and re.search(r"display:none", b)]
    ok = hide and (rules[hide[0]][0] != "[hidden]" or all(h > o for h in hide for o in own) or "!important" in rules[hide[0]][1])
    print("%s: %s" % (key, "hidden wins" if ok else "can show"))' "$(cat "$1")" "$CSSX"; }
hid="$(hidcheck "$QS")"
assert_contains "A5: Refresh and the theme picker have a [hidden] rule that wins over their display" "$hid" "2 hidden elements
.palette: hidden wins
#refresh: hidden wins"
# the sidebar sticks: the shell aligns to the top (stretch would make the nav as high as the page, so it never moves),
# and the content column draws the line that runs the full height, over the nav's own border
assert "A6: the shell aligns its children to the top, so the sticky nav sticks" test "$(decl .shell align-items)" = flex-start
assert "A6: the content column's left border overlaps the nav's right one" test "$(decl .col margin-left) $(decl .col border-left)" = "-1px 1px solid var(--border)"
# A6: the sidebar's box and look
assert "A6: nav is 248px wide" test "$(decl nav width)" = 248px
assert "A6: with a right border" grep -q '^1px solid' <<<"$(decl nav border-right)"
assert "A6: the logo is 96px wide" test "$(decl .logo width)" = 96px
assert "A6: and 96px high" test "$(decl .logo height)" = 96px
assert "A6: links have no underline" test "$(decl 'nav a' text-decoration)" = none
assert "A6: summaries have no marker" test "$(decl 'nav summary' list-style)" = none
assert "A6: not in WebKit either" test "$(decl 'nav summary::-webkit-details-marker' display)" = none
assert "A6: the current page has a background" test -n "$(decl 'nav a[aria-current="page"]' background)"
assert "A6: and medium weight" test "$(decl 'nav a[aria-current="page"]' font-weight)" = 500
assert "A6: the section links sit on a guide line" grep -q '^1px solid' <<<"$(decl 'nav details details>ul' border-left)"
assert "A6: the picker's chevron lets clicks through to the select" test "$(decl '.select svg' pointer-events)" = none
assert "A6: and so do the page icons, to the link under them" test "$(decl 'nav .ico' pointer-events)" = none
assert "A6: the sidebar's summaries place their icon and chevron, not the sticky nav" test "$(decl 'nav summary' position)" = relative
# A10: sections are cards, Headline is not
assert "A10: a section is a 12px card" test "$(decl section border-radius)" = 12px
assert "A10: with a 1px border" grep -q '^1px solid' <<<"$(decl section border)"
assert "A10: and the shadow token" test "$(decl section box-shadow)" = "var(--shadow)"
assert "A10: its chevron is a ::after of the summary" test -n "$(decl 'section>details>summary::after' content)"
assert "A10: that turns when the section is closed" test -n "$(decl 'section>details:not([open])>summary::after' transform)" -a \
  "$(decl 'section>details:not([open])>summary::after' transform)" != "$(decl 'section>details>summary::after' transform)"
assert "A3: no #headline rule: no background" test -z "$(decl '#headline' background)"
assert "A3: and no .tile rule: no border-radius" test -z "$(decl .tile border-radius)"
# A11: inside the sections
assert "A11: h3 is semibold" test "$(decl h3 font-weight)" = 600
assert "A11: .n is a pill" test "$(decl .n border-radius)" = 999px
assert "A11: with a border" grep -q '^1px solid' <<<"$(decl .n border)"
assert "A11: a table is one frame: separate borders" test "$(decl table border-collapse)" = separate
assert "A11: rounded" test -n "$(decl table border-radius)"
assert "A11: clipping to it" test "$(decl table overflow)" = hidden
assert "A11: no border under the last row" test "$(decl 'tbody tr:last-child td' border-bottom)" = 0
assert "A11: rows have a hover" test -n "$(rule 'tbody tr:hover td')"
assert "A11: the chart grid is dashed" test -n "$(decl .grid stroke-dasharray)"
assert "A11: .decide's text is --warn" test "$(decl .decide color)" = "var(--warn)"
assert "queue A6: the reason breaks onto its own line" test "$(decl .why flex-basis)" = 100%
assert "queue A5: queued rows are numbered by a CSS counter" test "$(decl 'ol.q li::before' content)" = "counter(q)"
assert "queue A5: at 12px" test "$(decl 'ol.q li::before' font-size)" = 12px
assert "queue A5: the counter is reset on the list" test "$(decl 'ul.q,ol.q' counter-reset)" = q
assert "queue A5: and counted up by each numbered row" test "$(decl 'ol.q li::before' counter-increment)" = q
assert "queue A9: a row is a flex row" test "$(decl '.q li' display)" = flex
assert "queue A9: that wraps" test "$(decl '.q li' flex-wrap)" = wrap
assert "queue A9: .repos is a grid" test "$(decl .repos display)" = grid
assert "queue A9: of auto-fit columns that keep a card inside a narrow container" test "$(decl .repos grid-template-columns)" = "repeat(auto-fit,minmax(min(100%,440px),1fr))"
assert "queue A9: .repo has a 1px border" grep -q '^1px solid' <<<"$(decl .repo border)"
assert "queue A9: a radius" test -n "$(decl .repo border-radius)"
assert "queue A9: and the tint background" test "$(decl .repo background)" = "var(--tint)"
assert "queue A9: .repo-head is a flex row" test "$(decl .repo-head display)" = flex
assert "queue A9: the row lists have no bullets" test "$(decl 'ul.q,ol.q' list-style)" = none
assert "queue A9: a 1px border" grep -q '^1px solid' <<<"$(decl 'ul.q,ol.q' border)"
assert "queue A9: on the surface" test "$(decl 'ul.q,ol.q' background)" = "var(--surface-1)"
assert "queue A9: .qb is semibold" test "$(decl .qb font-weight)" = 600
assert "queue A9: .when sits at the right" test "$(decl .when margin-left)" = auto
assert "queue A9: .badge is a pill" test "$(decl .badge border-radius)" = 999px
assert "queue A9: .dot is green" test "$(decl .dot background)" = "var(--series-3)"
assert "queue A9: .dot is 7px wide" test "$(decl .dot width)" = 7px
assert "queue A9: and 7px high" test "$(decl .dot height)" = 7px
assert "queue A9: a row breaks long names anywhere" test "$(decl '.q li' overflow-wrap)" = anywhere
assert "queue A9: the queue number is a 20px wide circle" test "$(decl 'ol.q li::before' width)" = 20px -a "$(decl 'ol.q li::before' border-radius)" = 50%
assert "queue A9: 20px high" test "$(decl 'ol.q li::before' height)" = 20px
assert "queue A9: the repo's name takes the free space before the badges" test "$(decl '.repo-head h3' margin)" = "0 auto 0 0"
kf="$(decl .dot animation | sed -E 's/^([a-z-]+) .*/\1/')"
assert "queue A10: the dot pulses" test -n "$kf" -a "$kf" != none
assert_contains "queue A10: with a keyframes rule of that name" "$CSSX" "@keyframes $kf{"
assert "queue A10: not under reduced motion" grep -qE '@media \(prefers-reduced-motion:reduce\)\{[^@]*\.dot\{animation:none\}' <<<"$CSSX"
assert "queue A11: .badge.warn has .decide's colour" test "$(decl .badge.warn color)" = "var(--warn)"
assert "queue A11: and its background" test "$(decl .badge.warn background)" = "$(decl .decide background)" -a -n "$(decl .badge.warn background)"
assert "queue A11: .decide keeps its own rule" test "$(rule .decide)" = "display:inline-block;padding:0 9px;border:1px solid color-mix(in srgb,var(--series-2) 40%,transparent);border-radius:999px;
background:color-mix(in srgb,var(--series-2) 12%,var(--surface-1));color:var(--warn);font-size:12px;font-weight:500;line-height:20px"
# A12: the toggle buttons are scoped to the sections, and the sidebar's nested details don't pick them up
assert "A12: the toggle rule is under section: a border" test -n "$(decl 'section>details details>summary' border)"
assert "A12: and 12px text" test "$(decl 'section>details details>summary' font-size)" = 12px
leak="$(python3 -I -B -c 'import re, sys
css = re.sub(r"/\*.*?\*/", "", sys.argv[1], flags=re.S)
css = re.sub(r"@media[^{]*\{((?:[^{}]*\{[^}]*\})*)\s*\}", r"\1", css)
for sel, b in re.findall(r"([^{}]+)\{([^}]*)\}", css):
    for part in sel.split(","):
        part = part.strip()
        last = re.split(r"[\s>+~]+", part)[-1]  # the last compound: what the rule styles
        if re.match(r"summary(:[a-z-]+(\([^)]*\))?)*$", last) and "section" not in part and re.search(r"(^|;)\s*border:|display:inline-flex", b):
            print(part)' "$CSSX")"
assert "A12: no selector (each comma part) that can match a sidebar summary and is not under section sets a border or inline-flex" test -z "$leak"
# A13: what stays
assert_contains "A13: from 1420px: the single min-width rule" "$CSSX" "@media (min-width:1420px){.sections{display:grid;"
assert_not_contains "A13: no outline of its own: the focus outline stays the browser's" "$CSSX" "outline"
assert "A13: no max-width media rule is left (the .pair one went)" test -z "$(grep -o '@media (max-width:[^{]*{[^}]*}' <<<"$CSSX")"
assert_not_contains "A14: no url() in the stylesheet" "$CSSX" "url("
assert_not_contains "A14: no xmlns in the page's inline SVG" "$H" "xmlns"
assert_contains "A17: the source and its licence named" "$CSSX" "skydeck's Iris palette (skydeck, web/style.css, MIT licence)"
assert_contains "A19: the picker is in the top bar, hidden in the file" "$H" '<label class="palette" id="palette-picker" hidden>Theme <span class="select"><select id="palette"><option value="">Default</option><option value="iris">Iris</option></select><svg '
assert_contains "A19: one cookie name" "$SERVED" 'PK = "clauderaptor-stats-palette"'
assert "A19: named once" test "$(grep -o 'clauderaptor-stats-palette' <<<"$SERVED" | wc -l)" -eq 1
assert_contains "A19: read on load from the cookie, only iris kept" "$SERVED" \
  'var cs = document.cookie.split(";");
    for (i = 0; i < cs.length; i++) if (cs[i].trim() === PK + "=iris") pv = "iris";'
# A cookie on 127.0.0.1 (no Domain, path=/) is sent to every port, so the next raptor-stats run's server, on a new
# port, gets it too; localStorage is per port.
assert_contains "A19: saved on change, for a year, on the whole host, or cleared for Default" "$SERVED" \
  'try { document.cookie = PK + "=" + (v ? "iris; max-age=31536000" : "; max-age=0") + "; path=/; SameSite=Strict"; } catch (x) {}'
assert_not_contains "A19: no Domain on the cookie" "$SERVED" "domain="
assert_not_contains "A19: no localStorage (it is per port)" "$SERVED" "localStorage"
assert_contains "A19: the picker shows the stored choice" "$SERVED" "palette(pv);
  if (ps && pw) {
    ps.value = pv;"
assert_contains "A19: a change applies only iris" "$SERVED" 'var v = ps.value === "iris" ? "iris" : "";'
assert_contains "A19: sets only iris, else removes data-palette" "$SERVED" \
  'if (v === "iris") root.setAttribute("data-palette", "iris"); else root.removeAttribute("data-palette");'
assert "A19: the only setAttribute for the palette (the other is the Done page's aria-pressed)" test "$(grep -o 'setAttribute("data-palette"' <<<"$SERVED" | wc -l)" -eq 1 -a "$(grep -o 'setAttribute(' <<<"$SERVED" | wc -l)" -eq 2
assert_contains "A19: the script shows the picker" "$SERVED" "pw.hidden = false;"
assert_not_contains "A19: the file has no localStorage" "$H" "localStorage"
assert_not_contains "A19: and no cookie code" "$H" "cookie"

echo "-- compact numbers"
assert_contains "in full under 10,000, compact from it" "$(py 'print(" ".join(r.compact(v) for v in (9999, 10000, 12345, 999949, 999950, 1000000, 2500000000, 1.5)))')" \
  "9,999 10K 12.3K 999.9K 1M 1M 2.5B 1.50"

echo "-- ago: how long, in the Queue now section"
assert_contains "seconds, minutes, hours and days, at each boundary" \
  "$(py 'print(" | ".join(r.ago(v) for v in (-3, 0, 5, 59, 60, 3599, 3600, 86399, 86400, 90000, 172799)))')" \
  "0 s | 0 s | 5 s | 59 s | 1 min | 59 min | 1 h 00 min | 23 h 59 min | 1 d 0 h | 1 d 1 h | 1 d 23 h"

echo "-- the KB page (request 33, part 3)"
KO="$TMP/o/kb"; mkdir -p "$KO"
out="$(report --db "$FX" --out "$KO/r.html")"; rc=$?
KH="$KO/kb.html"
assert "A3: exits 0" test "$rc" -eq 0
assert "A3: five html files, the four from before and kb.html, no temp file" test "$(find "$KO" -maxdepth 1 -type f -printf '%f\n' | sort | tr '\n' ' ')" = "done.html kb.html queue-stats.html r.html tasks.html "
assert "A3: each 0600" test "$(stat -c %a "$KO/r.html" "$KO/queue-stats.html" "$KH" | sort -u | tr '\n' ' ')" = "600 "
out="$(report --db "$FX" --out "$TMP/o/named/kb.html")"; rc=$?
assert "A3: --out named kb.html exits 2" test "$rc" -eq 2
assert "A3: and says why" test "$out" = "report: --out can't be named kb.html: that is the KB page's file, written next to --out"

echo "-- the KB page: the sidebar and the top bar"
assert "A4: the Knowledge category comes after PR queue, on all five pages" test "$(for f in "$KO/r.html" "$KO/queue-stats.html" "$KO/tasks.html" "$KO/done.html" "$KH"; do grep -o '<details open data-nav="cat-[a-z-]*"' "$f" | sed 's/.*cat-//; s/"//' | tr '\n' ' '; done)" = "pr-queue work knowledge pr-queue work knowledge pr-queue work knowledge pr-queue work knowledge pr-queue work knowledge "
for f in "$KO/r.html" "$KO/queue-stats.html" "$KH"; do
  b="$(basename "$f")"
  assert "A4: the navpairs end with kb.html|KB, no KB section links ($b)" test "$(navpairs "$f" | tail -1)" = "kb.html|KB"
  assert "A4: no link to a kb section ($b)" test "$(navpairs "$f" | grep -c '^[^|]*kb.html#')" -eq 0
done
assert "A4: kb.html has aria-current on its KB link, once" test "$(grep -o '<a [^>]*aria-current="page"[^>]*>[^<]*</a>' "$KH")" = '<a href="kb.html" data-page="kb" aria-current="page">KB</a>'
assert_contains "A4: kb.html's crumb names the category and the page" "$(grep -o '<header>.*</header>' "$KH")" '<div class="crumb"><span>Knowledge</span>'
assert_contains "A4: and ends with the page's title" "$(grep -o '<div class="crumb">.*</div>' "$KH")" '<b>KB</b>'
assert_contains "A4: the title is KB" "$(grep -o '<title>[^<]*</title>' "$KH")" "<title>KB · clauderaptor stats</title>"
assert "A4: one section, kb, wide" test "$(grep -o '<section id="[a-z-]*"[^>]*>' "$KH")" = '<section id="kb" class="wide">'

echo "-- the KB page: the list"
# kbv <html file> <attr>: the values of that attribute on the list items, one per line, in order
kbv() { python3 -I -B -c 'import html, re, sys
for m in re.findall(r"<li class=\"kb-item[^\"]*\"([^>]*)>", open(sys.argv[1]).read()):
    print(html.unescape(re.search(sys.argv[2] + r"=\"([^\"]*)\"", m).group(1)))' "$1" "$2"; }
# kbitem <html file> <title>: the list item with that data-kb-title (HTML-escaped title as in the attribute)
kbitem() { python3 -I -B -c 'import re, sys
for li in re.findall(r"<li class=\"kb-item.*?</li>(?=<li class=\"kb-item|</ol>)", open(sys.argv[1]).read(), flags=re.S):
    if "data-kb-title=\"%s\"" % sys.argv[2] in li: print(li)' "$1" "$2"; }
assert "A5: the list is in load_articles order, undated last" test "$(kbv "$KH" data-kb-title | tr '\n' '|')" = "Alpha & <Beta>|Older one|Lost image|broken|"
NEWER="$(kbitem "$KH" 'Alpha &amp; &lt;Beta&gt;')"; OLDER="$(kbitem "$KH" 'Older one')"
BROKEN="$(kbitem "$KH" 'broken')"; LOST="$(kbitem "$KH" 'Lost image')"
assert_contains "A6: newer shows its date" "$NEWER" '20. 11. 2026'
assert_contains "A6: and its question" "$NEWER" 'Q: What is alpha?'
assert "A6: and two tag chips, x and y z" test "$(grep -o '<span class="kb-tag">[^<]*</span>' <<<"$NEWER" | tr '\n' ' ')" = '<span class="kb-tag">x</span> <span class="kb-tag">y z</span> '
assert_contains "A6: data-kb-tags joins the tags with a comma and a space" "$NEWER" 'data-kb-tags="x, y z"'
assert_contains "A6: data-kb-question" "$NEWER" 'data-kb-question="What is alpha?"'
assert_not_contains "A6: older has no tag chip" "$OLDER" 'class="kb-tag"'
assert_not_contains "A6: broken has no question" "$BROKEN" 'Q:'
assert_not_contains "A6: and no date" "$BROKEN" 'kb-date'
assert_contains "A7: broken is marked as a problem" "$BROKEN" '<li class="kb-item kb-problem"'
assert_contains "A7: with a warn badge, 1 problem" "$BROKEN" '<span class="badge warn">1 problem</span>'
assert_contains "A7: and the problem listed" "$BROKEN" '<li>no header</li>'
assert_contains "A7: lost lists its missing image" "$LOST" '<li>image gone.svg not found</li>'
assert_not_contains "A7: older has no kb-problem" "$OLDER" 'kb-problem'
assert_not_contains "A7: and no badge" "$OLDER" 'badge warn'
assert_not_contains "A7: newer (a good diagram) has none either" "$NEWER" 'badge warn'

echo "-- the KB page: the count"
assert_contains "A8: four articles" "$(cat "$KH")" '<p id="kb-count">4 articles, newest first</p>'
K2="$TMP/kb2"; mkdir -p "$K2"; cp "$KBX/newer.md" "$KBX/older.md" "$KBX/flow.svg" "$K2/"
K1="$TMP/kb1"; mkdir -p "$K1"; cp "$KBX/older.md" "$K1/"
mkdir -p "$KO/two" "$KO/one"; report --db "$FX" --out "$KO/two/r.html" --kb-dir "$K2" >/dev/null
report --db "$FX" --out "$KO/one/r.html" --kb-dir "$K1" >/dev/null
assert_contains "A8: two articles" "$(cat "$KO/two/kb.html")" '<p id="kb-count">2 articles, newest first</p>'
assert_contains "A8: one article, singular" "$(cat "$KO/one/kb.html")" '<p id="kb-count">1 article, newest first</p>'

echo "-- the KB page: the reading pane"
# kbpane <html file>: the pane's articles' ids, in order
kbpane() { grep -o '<article class="kb-article" id="[^"]*"' "$1" | sed 's/.*id="//; s/"//' | tr '\n' ' '; }
assert "A9: one article per list item, in the list's order" test "$(kbpane "$KH")" = "kb-a-newer kb-a-older kb-a-lost kb-a-broken "
assert "A9: each list link is # plus an article id, in the same order" test "$(grep -o '<li class="kb-item[^>]*><a href="#[^"]*"' "$KH" | sed 's/.*href="#//; s/"//' | tr '\n' ' ')" = "kb-a-newer kb-a-older kb-a-lost kb-a-broken "
assert "A9: every direct child of the pane is an article.kb-article (the first-child rule needs it)" python3 -I -B -c 'import re, sys
m = re.search(r"<div id=\"kb-pane\">(.*)</div></div></details></section>", open(sys.argv[1]).read(), flags=re.S)
rest = re.sub(r"<article class=\"kb-article\" id=\"[^\"]*\">.*?</article>", "", m.group(1), flags=re.S)
sys.exit(0 if m and rest == "" else 1)' "$KH"
NA="$(python3 -I -B -c 'import re, sys
print(re.search(r"<article class=\"kb-article\" id=\"kb-a-newer\">.*?</article>", open(sys.argv[1]).read(), flags=re.S).group(0))' "$KH")"
BA="$(python3 -I -B -c 'import re, sys
print(re.search(r"<article class=\"kb-article\" id=\"kb-a-broken\">.*?</article>", open(sys.argv[1]).read(), flags=re.S).group(0))' "$KH")"
assert "A9: newer's article holds, in order, the path, the title, the chips, the question and the figure" python3 -I -B -c 'import re, sys
s = sys.argv[1]
want = ["kb/newer.md", "<h2 class=\"kb-title\">Alpha &amp; &lt;Beta&gt;</h2>", "<span class=\"kb-tag\">x</span>", "<div class=\"kb-question\">", "<figure id=\"kb_newer_1\" class=\"kb-figure\"><svg"]
pos = [s.find(w) for w in want]
sys.exit(0 if all(p >= 0 for p in pos) and pos == sorted(pos) else 1)' "$NA"
OA="$(python3 -I -B -c 'import re, sys
print(re.search(r"<article class=\"kb-article\" id=\"kb-a-older\">.*?</article>", open(sys.argv[1]).read(), flags=re.S).group(0))' "$KH")"
LA="$(python3 -I -B -c 'import re, sys
print(re.search(r"<article class=\"kb-article\" id=\"kb-a-lost\">.*?</article>", open(sys.argv[1]).read(), flags=re.S).group(0))' "$KH")"
assert_contains "A9: older's article holds its own body" "$OA" 'Body of older.'
assert_not_contains "A9: and not newer's" "$OA" 'Body of newer.'
assert_contains "A9: newer's article shows its date" "$NA" '<span class="kb-date">20. 11. 2026</span>'
assert "A9: lost's article lists its problems before the question" python3 -I -B -c 'import sys
s = sys.argv[1]
p, q = s.find("<ul class=\"kb-problems\">"), s.find("<div class=\"kb-question\">")
sys.exit(0 if 0 <= p < q else 1)' "$LA"
assert_contains "A9: newer's kb-question box holds the question, not the title" "$NA" '<div class="kb-question">What is alpha?</div>'
assert_not_contains "A9: broken's article has no kb-question" "$BA" 'kb-question'
assert_contains "A9: but its path and problems" "$BA" '<li>no header</li>'

echo "-- the KB page: the folder can't be used"
EMP="$TMP/kbempty"; mkdir -p "$EMP"
for c in none empty; do mkdir -p "$KO/$c"; done
out="$(report --db "$FX" --out "$KO/none/r.html" --kb-dir "$TMP/none")"; rc=$?
assert "A10: a missing folder: exit 0" test "$rc" -eq 0
assert "A10: and all five pages" test "$(find "$KO/none" -type f | wc -l)" -eq 5
assert_contains "A10: the one line" "$(text "$KO/none/kb.html")" "No KB folder at $TMP/none: give --kb-dir or set CLAUDERAPTOR_KB_DIR."
KFILE="$TMP/kbfile"; printf 'x\n' >"$KFILE"; mkdir -p "$KO/isfile"
out="$(report --db "$FX" --out "$KO/isfile/r.html" --kb-dir "$KFILE")"; rc=$?
assert "A10: a file instead of a folder: exit 0" test "$rc" -eq 0
assert_contains "A10: the one line" "$(text "$KO/isfile/kb.html")" "No KB folder at $KFILE: give --kb-dir or set CLAUDERAPTOR_KB_DIR."
out="$(report --db "$FX" --out "$KO/empty/r.html" --kb-dir "$EMP")"; rc=$?
assert "A10: an empty folder: exit 0" test "$rc" -eq 0
assert "A10: and all five pages" test "$(find "$KO/empty" -type f | wc -l)" -eq 5
assert_contains "A10: the one line" "$(text "$KO/empty/kb.html")" "No articles in $EMP yet."
assert_not_contains "A10: no count, list or pane when empty" "$(cat "$KO/empty/kb.html")" 'id="kb-count"'
# no option, no variables: kb/ of ~/code/clauderaptor under HOME (no git lookup, so also outside any repo)
mkdir -p "$TMP/h2" "$KO/nohome"
out="$(env -u CLAUDERAPTOR_KB_DIR -u CLAUDERAPTOR_DIR HOME="$TMP/h2" GIT_CEILING_DIRECTORIES="$TMP" python3 -I -B "$RP" --db "$FX" --out "$KO/nohome/r.html" 2>&1)"; rc=$?
assert "A7: no variables: exit 0" test "$rc" -eq 0
assert_contains "A7: the default KB folder is named" "$(text "$KO/nohome/kb.html")" "No KB folder at $TMP/h2/code/clauderaptor/kb: give --kb-dir or set CLAUDERAPTOR_KB_DIR."
assert_not_contains "A7: the old no-git line is gone" "$(cat "$KO/nohome/kb.html")" "Can't find the KB folder"
helptxt="$(report --help | tr -s ' \n' '  ')"
# shellcheck disable=SC2016
assert_contains "A7: --kb-dir help names \$CLAUDERAPTOR_DIR/kb" "$helptxt" '$CLAUDERAPTOR_DIR/kb'
# shellcheck disable=SC2088
assert_contains "A7: --kb-dir help names the default folder" "$helptxt" '~/code/clauderaptor/kb'
mkdir -p "$TMP/cdk/kb" "$KO/cdk"; printf -- '---\ntitle: From the checkout\ndate: 2026-11-03\nquestion: Where?\ntags: []\n---\nBody.\n' >"$TMP/cdk/kb/x.md"
out="$(env -u CLAUDERAPTOR_KB_DIR CLAUDERAPTOR_DIR="$TMP/cdk" python3 -I -B "$RP" --db "$FX" --out "$KO/cdk/r.html" 2>&1)"
assert_contains "A7: CLAUDERAPTOR_DIR/kb is used" "$(text "$KO/cdk/kb.html")" "From the checkout"
out="$(report --db "$FX" --out "$KO/none/r.html" --kb-dir "$TMP/<b>x&y")"
assert_contains "A12: the folder in the message is escaped" "$(cat "$KO/none/kb.html")" "No KB folder at $TMP/&lt;b&gt;x&amp;y:"
EMP2="$TMP/<e>&mpty"; mkdir -p "$EMP2" "$KO/empty2"
out="$(report --db "$FX" --out "$KO/empty2/r.html" --kb-dir "$EMP2")"
assert_contains "A12: the folder in 'No articles in' is escaped" "$(cat "$KO/empty2/kb.html")" "No articles in $TMP/&lt;e&gt;&amp;mpty yet."
assert_not_contains "A12: and not raw" "$(cat "$KO/empty2/kb.html")" "<e>&mpty"

echo "-- the KB page: an unreadable article"
if [ "$(id -u)" -eq 0 ]; then
  echo "  skip A11 (root reads mode 000 files)"
else
  K3="$TMP/kb3"; mkdir -p "$K3" "$KO/unread"; cp "$KBX/older.md" "$K3/"; cp "$KBX/newer.md" "$K3/locked.md"; chmod 000 "$K3/locked.md"
  out="$(report --db "$FX" --out "$KO/unread/r.html" --kb-dir "$K3")"; rc=$?
  chmod 600 "$K3/locked.md"
  assert "A11: exit 0" test "$rc" -eq 0
  assert "A11: the other pages are written" test -f "$KO/unread/r.html" -a -f "$KO/unread/queue-stats.html"
  assert_contains "A11: kb.html says it can't read the folder, with the reason" "$(text "$KO/unread/kb.html")" "Can't read the KB folder $K3: Permission denied."
  K3b="$TMP/<k>&3"; mkdir -p "$K3b" "$KO/unread2"; cp "$KBX/newer.md" "$K3b/locked.md"; chmod 000 "$K3b/locked.md"
  out="$(report --db "$FX" --out "$KO/unread2/r.html" --kb-dir "$K3b")"
  chmod 600 "$K3b/locked.md"
  assert_contains "A12: the folder in the unreadable message is escaped" "$(cat "$KO/unread2/kb.html")" "Can't read the KB folder $TMP/&lt;k&gt;&amp;3: Permission denied."
fi

echo "-- the KB page: no double escaping, odd slugs"
K4="$TMP/kb4"; mkdir -p "$K4" "$KO/odd"; cp "$KBX/newer.md" "$KBX/flow.svg" "$K4/"
printf -- '---\ntitle: Odd\ndate: 2026-01-01\nquestion: q\ntags: []\n---\nBody\n' >"$K4/a&b.md"
report --db "$FX" --out "$KO/odd/r.html" --kb-dir "$K4" >/dev/null
OD="$(cat "$KO/odd/kb.html")"
assert_contains "A12: the title in the link" "$OD" '>Alpha &amp; &lt;Beta&gt;</a>'
assert_contains "A12: the title in the pane" "$OD" '<h2 class="kb-title">Alpha &amp; &lt;Beta&gt;</h2>'
assert_contains "A12: the title in data-kb-title" "$OD" 'data-kb-title="Alpha &amp; &lt;Beta&gt;"'
assert_not_contains "A12: nowhere &amp;amp;" "$(cat "$KH" "$KO/odd/kb.html")" '&amp;amp;'
assert_not_contains "A12: nor &amp;lt;" "$(cat "$KH" "$KO/odd/kb.html")" '&amp;lt;'
HEX="$(printf '%s' 'a&b' | od -An -tx1 | tr -d ' \n')"
assert_contains "A12: a&b's path is escaped once" "$OD" 'kb/a&amp;b.md'
assert_contains "A12: and its id is kb-ax-<hex>" "$OD" "<article class=\"kb-article\" id=\"kb-ax-$HEX\">"
assert_contains "A12: its link points there" "$OD" "<a href=\"#kb-ax-$HEX\">"

echo "-- the KB page: several problems, escaping once, a file name that isn't UTF-8"
K5="$TMP/kb5"; mkdir -p "$K5" "$KO/multi"
printf -- '---\ntitle: Multi\ndate: 2026-02-02\nquestion: Why <x> & y?\ntags: []\n---\nBody\n\n![pic](a&<b>.svg)\n' >"$K5/multi.md"
printf -- '---\ntitle: Twice\n---\nBody\n' >"$K5/twice.md"
printf -- 'no header, so the title comes from the file name\n' >"$K5/x-"$'\xff'".md"
out="$(report --db "$FX" --out "$KO/multi/r.html" --kb-dir "$K5")"; rc=$?
assert "A12: a non-UTF-8 file name: exit 0" test "$rc" -eq 0
assert "A12: and all five pages" test "$(find "$KO/multi" -type f | wc -l)" -eq 5
MH="$(cat "$KO/multi/kb.html")"
assert_contains "A12: its id is kb-ax-782dff" "$MH" 'id="kb-ax-782dff"'
assert_contains "A12: its link points there" "$MH" '<a href="#kb-ax-782dff">'
assert_contains "A12: its path shows the byte as \\xff" "$MH" 'kb/x-\xff.md'
assert_contains "A12: and its default title too" "$MH" '<h2 class="kb-title">x \xff</h2>'
MULTI="$(kbitem "$KO/multi/kb.html" Multi)"
assert_contains "A7: two or more problems: the plural badge" "$(kbitem "$KO/multi/kb.html" Twice)" '<span class="badge warn">2 problems</span>'
assert "A7: two or more problems: each is a list item" test "$(grep -o '<li>[^<]*</li>' <<<"$(kbitem "$KO/multi/kb.html" Twice)" | wc -l)" -eq 2
assert_contains "A12: the question in the list is escaped once" "$MULTI" 'Q: Why &lt;x&gt; &amp; y?'
assert_contains "A12: the question in the pane is escaped once" "$MH" '<div class="kb-question">Why &lt;x&gt; &amp; y?</div>'
assert_contains "A12: a problem is escaped once" "$MH" '<li>image a&amp;&lt;b&gt;.svg not found</li>'
assert_not_contains "A12: nowhere double escaped" "$MH" '&amp;amp;'
assert_not_contains "A12: nor &amp;lt;" "$MH" '&amp;lt;'

echo "-- the KB page: --kb-dir beats the env"
mkdir -p "$KO/prec"
CLAUDERAPTOR_KB_DIR="$K1" report --db "$FX" --out "$KO/prec/r.html" --kb-dir "$K2" >/dev/null
assert "A13: --kb-dir's folder is listed, not the env's" test "$(kbv "$KO/prec/kb.html" data-kb-title | tr '\n' '|')" = "Alpha & <Beta>|Older one|"
mkdir -p "$KO/prec2"
CLAUDERAPTOR_KB_DIR="$K1" report --db "$FX" --out "$KO/prec2/r.html" >/dev/null
assert "A13: with the env alone, its folder is listed" test "$(kbv "$KO/prec2/kb.html" data-kb-title | tr '\n' '|')" = "Older one|"

echo "-- the KB page: loads nothing, no script"
KB_B="$(sed -E 's#data:image/png;base64,[A-Za-z0-9+/]*=*#PNG#g' "$KH")"
assert "A15: the CSP meta, once" test "$(grep -o 'Content-Security-Policy' "$KH" | wc -l)" -eq 1
assert_not_contains "A15: no script" "$(cat "$KH")" '<script'
assert "A15: the two PNGs only" test "$(grep -oE 'data:image/png' "$KH" | wc -l)" -eq 2
assert "A15: no src or href load but the PNGs, the page links and the article anchors" test -z "$(grep -oE '(src|href)="[^"]*"' <<<"$KB_B" | grep -vxE 'src="PNG"|href="PNG"|href="#[a-zA-Z0-9-]+"|href="(r|queue-stats|kb|tasks|done)\.html(#[a-z0-9-]+)?"')"
assert "A15: the inlined svg has no href" test -z "$(grep -o '<figure.*</figure>' <<<"$KB_B" | grep -o 'href=')"
assert "A15: the figure is there to check" test "$(grep -o '<figure' <<<"$KB_B" | wc -l)" -eq 1
assert_contains "A15: the figure is inlined" "$(cat "$KH")" '<figure id="kb_newer_1" class="kb-figure"><svg'

echo "-- the KB page: CSS"
KBC="$(py 'print(r.CSS)')"
assert_contains "A16: a rule hides .kb-article" "$(rule .kb-article)" "display:none"
assert_contains "A16: :target shows it" "$(rule '.kb-article:target')" "display:block"
assert_contains "A16: and the first one shows when none is targeted" "$(rule '#kb-pane:not(:has(.kb-article:target)) .kb-article:first-child')" "display:block"
assert "A17: no colour literals in any kb rule" test -z "$(python3 -I -B -c 'import re, sys
css = re.sub(r"/\*.*?\*/", "", sys.argv[1], flags=re.S)
for sel, body in re.findall(r"([^{}@]+)\{([^{}]*)\}", css):
    if ("kb-" in sel or "#kb" in sel) and re.search(r"#[0-9a-fA-F]{3,8}\b|rgb\(|hsl\(", body):
        print(sel.strip())' "$KBC")"
assert_contains "A17: kb rules exist (the check above is not empty)" "$(rule .kb-tag)" "var(--border)"
assert_contains "A16: the figure's svg fits its column" "$(rule '.kb-figure svg')" "max-width:100%;height:auto"
assert_contains "the list and the pane sit side by side in the 1420px media rule" "$MQ" ".kb-layout{grid-template-columns:"
assert "the base .kb-layout rule comes before the 1420px media rule, so the media rule wins" python3 -I -B -c 'import sys
css, mq = sys.argv[1], sys.argv[2]
sys.exit(0 if 0 <= css.find(".kb-layout{display:grid") < css.find(mq) else 1)' "$KBC" "$MQ"

echo "-- the Tasks page (request 28, part 3)"
TD="$TMP/ts"; mkdir -p "$TD"
# rt <name> <state dir> <tasks dir>: report.py with that task store and tasks folder; the pages go to $TD/<name>/
rt() { mkdir -p "$TD/$1"; CLAUDERAPTOR_TASKS_STATE_DIR="$2" CLAUDERAPTOR_TASKS_DIR="$3" report --db "$FX" --out "$TD/$1/r.html"; }
# shead <html file> <section id>: whether the section starts open, and its heading's text
shead() { python3 -I -B -c 'import html, re, sys
h = open(sys.argv[1]).read()
m = re.search(r"<section id=\"%s\"[^>]*><details( open)?><summary>(.*?)</summary>" % re.escape(sys.argv[2]), h, re.S)
print(("open" if m.group(1) else "closed") + ": " + html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", m.group(2))).strip()))' "$1" "$2"; }
secids() { grep -o '<section id="[^"]*"' "$1" | sed -E 's/<section id="//; s/"//' | tr '\n' ' '; }

# A1: tasks.html is rewritten as 0600 over a 0644 file; no temp file is left, the printed line stays
chmod 644 "$TMP/out/tasks.html"
out="$(report --db "$FX" --out "$OUT")"
assert "tasks A1: a 0644 tasks.html is rewritten 0600" test "$(stat -c %a "$TMP/out/tasks.html")" = 600
assert "tasks A1: the printed line is the same" test "$out" = "report: $OUT"
assert "tasks A1: no .report-* file is left" test -z "$(find "$TMP/out" -name '.report-*')"

# A3: the page's file name is refused for --out
mkdir -p "$TMP/o/tn"
out="$(report --db "$FX" --out "$TMP/o/tn/tasks.html")"; rc=$?
assert "tasks A3: --out named tasks.html exits 2" test "$rc" -eq 2
assert "tasks A3: and says why" test "$out" = "report: --out can't be named tasks.html: that is the Tasks page's file, written next to --out"
assert "tasks A3: and writes nothing" test -z "$(find "$TMP/o/tn" -type f)"
out="$(report --db "$FX" --out "$TMP/o/tn/my-tasks.html")"; rc=$?
assert "tasks A3: --out my-tasks.html exits 0" test "$rc" -eq 0
assert "tasks A3: and writes all five pages" test "$(find "$TMP/o/tn" -type f -printf '%f\n' | sort | tr '\n' ' ')" = "done.html kb.html my-tasks.html queue-stats.html tasks.html "

# A4: the main fixture: epic beta (a story in progress, an idea, a done one), epic alpha (no stories): the board
assert "tasks A4: sections: Overview, Now, Next, all wide, no Task store and no epic-* section" test "$(grep -o '<section id="[a-z-]*" class="wide">' "$TP" | tr '\n' ' ')" = '<section id="overview" class="wide"> <section id="now" class="wide"> <section id="next" class="wide"> '
assert "tasks A4: and secids lists the same three" test "$(secids "$TP")" = "overview now next "

# The "Task store" notes escape the paths they show: a path with <b> in it comes out as &lt;b&gt;, never as a tag
mkdir -p "$TMP/tx<b>ok" "$TMP/ts<b>bad"; printf 'not a database' >"$TMP/ts<b>bad/tasks.db"
rt esc1 "$TMP/ts<b>none" "$TMP/tx<b>ok" >/dev/null; E1="$(cat "$TD/esc1/tasks.html")"
assert_contains "tasks: a missing store's path is escaped in the Task store note" "$E1" "no task store yet at $TMP/ts&lt;b&gt;none/tasks.db"
assert_not_contains "tasks: and no raw <b> from that path is in the page" "$E1" "ts<b>none"
rt esc2 "$TMP/ts<b>bad" "$TMP/tx<b>ok" >/dev/null; E2="$(cat "$TD/esc2/tasks.html")"
assert_contains "tasks: an unreadable store's path is escaped in the Task store note" "$E2" "can't read the task store $TMP/ts&lt;b&gt;bad/tasks.db: "
assert_not_contains "tasks: and no raw <b> from that path is in the page" "$E2" "ts<b>bad"
# The sqlite error in the note is escaped too: a db whose stories view reads a dropped table named <b>x
mkdir -p "$TMP/ts-view"; python3 -I -B -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("create table epics(id integer primary key, name text); create table \"<b>x\"(a); create view stories as select * from \"<b>x\"; drop table \"<b>x\"")
c.commit()' "$TMP/ts-view/tasks.db"
rt esc4 "$TMP/ts-view" "$TMP/tx<b>ok" >/dev/null; E4="$(cat "$TD/esc4/tasks.html")"
assert_contains "tasks: the sqlite error in the unreadable-store note is escaped" "$E4" "main.&lt;b&gt;x"
assert_not_contains "tasks: and no raw <b>x from the error is in the page" "$E4" "main.<b>x"

# A9: no store at all, and a store with no epics
NS="$TMP/nostate"; SD1="$TMP/solo"; mkdir -p "$SD1/solo"
out="$(rt nodb "$NS" "$SD1")"; rc=$?
assert "tasks A9: no tasks.db: exit 0" test "$rc" -eq 0
assert "tasks A9: and all five pages" test "$(find "$TD/nodb" -type f -printf '%f\n' | sort | tr '\n' ' ')" = "done.html kb.html queue-stats.html r.html tasks.html "
NT="$(text "$TD/nodb/tasks.html")"
assert_contains "tasks A9: the note, with the db's path" "$NT" "no task store yet at $NS/tasks.db: start one with tasks.py add-epic <name>, or restore tasks.json with tasks.py import"
assert "tasks A9: a missing store gives only the Task store section" test "$(secids "$TD/nodb/tasks.html")" = "task-store "
assert_not_contains "tasks A9: the tasks folder is not scanned: its folder is no section and no note" "$NT" "solo"
ES="$TMP/estate"; mkstore "$ES" "$TMP/efx" '{"epics": {}}' || echo "mkstore failed"
out="$(rt noepics "$ES" "$SD1")"; rc=$?
assert "tasks A9: a db with no epics: exit 0" test "$rc" -eq 0
assert_contains "tasks A9: its note" "$(text "$TD/noepics/tasks.html")" "no epics yet: add one with tasks.py add-epic <name>"
assert "tasks A9: the notes' section is titled Task store, open" test "$(shead "$TD/nodb/tasks.html" task-store)" = "open: Task store"
assert_contains "tasks A9: each note is a p.empty" "$(cat "$TD/nodb/tasks.html")" '<p class="empty">no task store yet at '
assert_not_contains "tasks A9: and no missing-store note" "$(text "$TD/noepics/tasks.html")" "no task store yet"
assert "tasks A9: a db with no epics gives only the Task store section" test "$(secids "$TD/noepics/tasks.html")" = "task-store "

# A10: a store that can't be read
BS="$TMP/badstate"; mkdir -p "$BS"; printf 'this is not a database\n' >"$BS/tasks.db"
out="$(rt bad1 "$BS" "$SD1")"; rc=$?
assert "tasks A10: a text file as tasks.db: exit 0" test "$rc" -eq 0
assert "tasks A10: all pages" test "$(find "$TD/bad1" -type f | wc -l)" -eq 5
assert_contains "tasks A10: the note, with sqlite's reason" "$(text "$TD/bad1/tasks.html")" "can't read the task store $BS/tasks.db: file is not a database"
assert "tasks A10: a store of junk bytes gives only the Task store section" test "$(secids "$TD/bad1/tasks.html")" = "task-store "
ZS="$TMP/zerostate"; mkdir -p "$ZS"; : >"$ZS/tasks.db"
out="$(rt bad2 "$ZS" "$SD1")"; rc=$?
assert "tasks A10: a 0-byte tasks.db: exit 0" test "$rc" -eq 0
assert "tasks A10: all pages" test "$(find "$TD/bad2" -type f | wc -l)" -eq 5
assert_contains "tasks A10: the note, with sqlite's reason" "$(text "$TD/bad2/tasks.html")" "can't read the task store $ZS/tasks.db: no such table: stories"

# A17: the colours of CSS are the ones from before the Tasks page, and the 16 theme label colours of the Done page
assert "tasks A17: the # colour literals of CSS are the same set as before" test "$(py 'import re
print(" ".join(sorted(set(re.findall(r"#[0-9a-fA-F]{3,8}\b", r.CSS)))))')" = "#0b0b0b #0b7066 #0d0d0d #16131f #184f95 #199e70 #1a1a19 #1baf7a #1f5fb8 #241f32 #246a29 #2a78d6 #2c2c2a #332c45 #383835 #3987e5 #41395a #4b4364 #4fd1c5 #52514e #6a48c0 #7a7090 #7ab3f5 #7bd88f #865600 #898781 #9c3e0b #9d7df2 #aaa1b9 #b0306a #b9a0ff #bd2830 #c3c2b7 #cde2fb #d95926 #e1e0d9 #eb6834 #ece6f2 #f08cc0 #f0b94a #f0efec #f47a7a #f59a5b #f9f9f7 #fcfcfb"
assert "tasks A17: no rgb( or hsl( in CSS" test "$(py 'print("rgb(" in r.CSS or "hsl(" in r.CSS)')" = False
assert "tasks A17: the Tasks rules use theme variables only (no literal colours)" test -z "$(py 'import re
print("\n".join(l for l in r.CSS.split("\n") if (".task" in l) and re.search(r"#[0-9a-fA-F]{3}|rgb|hsl", l)))')"

echo "-- the Done page (request 36, part 2)"
# mkstore2 <state dir> <tasks dir> <json>: a made-up version-2 task store, loaded with tasks.py import. The json is
# {"epics": [{"name", "repo", "stories": [story...]}], "colours": [[repo, theme, colour]...]}; a story is [number|null,
# title, description, status, parts, theme, status_changed, files], the last four optional.
mkstore2() { mkdir -p "$2"; python3 -I -B -c 'import json, os, subprocess, sys
state, tdir, spec = sys.argv[1:4]
n = [0]
def story(s):
    n[0] += 1
    s = list(s) + [[], None, None, []][len(s) - 4:]
    return {"id": n[0], "number": s[0], "title": s[1], "description": s[2], "status": s[3], "theme": s[5],
            "status_changed": s[6], "files": s[7], "stories": [story(x) for x in s[4]]}
d = json.loads(spec)
data = {"version": 2, "epics": [{"name": e["name"], "repo": e["repo"], "stories": [story(s) for s in e["stories"]]} for e in d["epics"]],
        "theme_colours": [{"repo": r, "theme": t, "colour": c} for r, t, c in d.get("colours", [])]}
f = os.path.join(state + ".src", "tasks.json"); os.makedirs(os.path.dirname(f), exist_ok=True)
json.dump(data, open(f, "w"))
env = dict(os.environ, CLAUDERAPTOR_TASKS_STATE_DIR=state, CLAUDERAPTOR_TASKS_DIR=tdir)
r = subprocess.run([sys.argv[4], "import", f], env=env, capture_output=True, text=True)
if r.returncode: print(r.stdout, r.stderr); sys.exit(r.returncode)' "$1" "$2" "$3" "$ROOT/scripts/tasks.py"; }
# dtitles <done.html>: the entries' titles, in order, "|"-separated
dtitles() { python3 -I -B -c 'import re, sys
print("|".join(re.findall(r"<li class=\"task done-entry[^>]*>.*?<span class=\"task-title\">([^<]*)</span>", open(sys.argv[1]).read())))' "$1"; }
# dentry <done.html> <title>: that entry'"'"'s html, from its <li> to the next entry
dentry() { python3 -I -B -c 'import re, sys
for c in open(sys.argv[1]).read().split("<li class=\"task done-entry")[1:]:
    if "<span class=\"task-title\">%s</span>" % sys.argv[2] in c.split("</div>")[0]:
        print("<li class=\"task done-entry" + c.split("</ul></details></section>")[0])' "$1" "$2"; }
# plain <html fragment>: its visible text on one line
plain() { python3 -I -B -c 'import html, re, sys
print(html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", sys.argv[1]))).strip())' "$1"; }
# dopts <done.html>: the repo filter's options, text, "|"-separated, and the values the same way
dopts() { python3 -I -B -c 'import html, re, sys
o = re.findall(r"<option value=\"([^\"]*)\">([^<]*)</option>", re.search(r"<select id=\"repo-filter\">(.*?)</select>", open(sys.argv[1]).read()).group(1))
print("|".join(html.unescape(t) for v, t in o), "/", "|".join(html.unescape(v) for v, t in o))' "$1"; }
DNS="$TMP/dnstate"; DNX="$TMP/dntasks"
mkstore2 "$DNS" "$DNX" '{"epics": [
 {"name": "gamma", "repo": "zed", "stories": [["1", "Zed idea", "", "idea"]]},
 {"name": "alpha", "repo": "app", "stories": [
  ["1", "Old done", "first story desc", "done", [["1a", "Part one", "", "done", [[null, "Nested part", "", "dropped"]]], [null, "Idea part", "", "idea"], [null, "Going part", "", "in progress"]], "Quality", "2026-11-05T10:00:00Z", ["docs/a.md", "docs/b.md"]],
  [null, "Same day A", "", "done", [], "Quality", "2026-11-20T09:00:00Z"],
  ["3", "Open idea", "", "idea"],
  ["4", "All parts done", "", "in progress", [[null, "Done part one", "", "done"], [null, "Done part two", "", "done"]]],
  ["5", "Undated done", "", "done"],
  ["6", "Dropped new", "", "dropped", [], "Speed", "2026-12-01T08:00:00Z"]]},
 {"name": "beta", "repo": null, "stories": [
  ["1", "Beta same day", "", "done", [], "Q", "2026-11-20T09:00:00Z"],
  ["2", "Open with a done part", "", "in progress", [[null, "Done part of open", "", "done"]]],
  ["3", "Beta undated dropped", "", "dropped", [], "Q"],
  [null, "Beta pure", "", "done", [], null, "2026-11-10T12:00:00Z"]]},
 {"name": "delta", "repo": "app", "stories": [["1", "App idea", "", "idea"]]}],
 "colours": [["app", "Quality", "teal"], ["app", "Speed", "amber"], [null, "Q", "violet"]]}' || echo "mkstore2 failed"
out="$(rt dn "$DNS" "$DNX")"; rc=$?
DDD="$TD/dn/done.html"; DDT="$(text "$DDD")"
assert "done A1: exits 0 and writes done.html next to --out" test "$rc" -eq 0 -a -f "$DDD"
assert_contains "done A1: its title" "$(cat "$DDD")" "<title>Done · clauderaptor stats</title>"
assert "done A1: aria-current is Done's own link, once" test "$(grep -o '<a [^>]*aria-current="page"[^>]*>[^<]*</a>' "$DDD")" = '<a href="done.html" data-page="done" aria-current="page">Done</a>'
assert "done A1: the sidebar lists Done right after Tasks, in Work" test "$(grep -o 'data-nav="[a-z-]*"' "$DDD" | sed 's/data-nav=//' | tr '\n' ' ' | grep -o '"cat-work" "page-tasks" "page-done" "cat-knowledge"')" = '"cat-work" "page-tasks" "page-done" "cat-knowledge"'
assert "done A1: one section, id done, wide, titled Done and dropped" test "$(grep -o '<section id="[a-z-]*"[^>]*><details open><summary><h2>[^<]*' "$DDD")" = '<section id="done" class="wide"><details open><summary><h2>Done and dropped'
assert_contains "done A1: the crumb is Work / Done" "$(grep -o '<header>.*</header>' "$DDD")" '<div class="crumb"><span>Work</span>'
assert_contains "done A1: and ends with the page's title" "$(grep -o '<div class="crumb">.*</div>' "$DDD")" '<b>Done</b>'
assert "done A8: the pressed status button is filled with --active" test "$(decl '#status-filter button[aria-pressed="true"]' background)" = "var(--active)"
assert "done A8: the description wraps anywhere" test "$(decl .done-desc overflow-wrap)" = anywhere
out="$(report --db "$FX" --out "$TMP/o/named/done.html")"; rc=$?
assert "done A1: --out named done.html exits 2" test "$rc" -eq 2
assert "done A1: and says why" test "$out" = "report: --out can't be named done.html: that is the Done page's file, written next to --out"
# A2, A3: which stories, in which order (dated newest first, a tie in stored order, then the undated ones in stored order)
assert "done A2/A3: the done and dropped top-level stories of both epics, newest first, the undated last in stored order" test "$(dtitles "$DDD")" = "Dropped new|Same day A|Beta same day|Beta pure|Old done|Undated done|Beta undated dropped"
for t in "Open idea" "All parts done" "Done part one" "Open with a done part" "Done part of open" "Zed idea"; do
  assert_not_contains "done A2: '$t' is not listed (an open story, or a part of one)" "$(dtitles "$DDD")" "$t"
done
assert_contains "done A2: a done story's idea part shows with the idea badge" "$(plain "$(dentry "$DDD" "Old done")")" "Idea part idea"
assert "done A2: a part is never an entry of its own" test "$(grep -o '<li class="task done-entry' "$DDD" | wc -l)" -eq 7
# A4: the entry's content
DOLD="$(dentry "$DDD" "Old done")"
assert "done A4: number, title, label, date, description, parts with badges (a nested one too), then the files" test "$(plain "$DOLD")" = "1 @2 Old done app · Quality 2026-11-05 first story desc 1a @3 Part one done @4 Nested part dropped @5 Idea part idea @6 Going part in progress Files (2) docs/a.md docs/b.md"
assert_contains "done A4: Files (2) is a closed <details> with both paths as text" "$DOLD" '<details><summary>Files (2)</summary><ul class="tasks"><li class="done-file">docs/a.md</li><li class="done-file">docs/b.md</li></ul></details>'
assert "done A4: and the only links in the entry are its titles' links to the panels" test "$(grep -o '<a [^>]*>' <<<"$DOLD" | sed -E 's/#task-[0-9]+/#task-N/' | sort | uniq -c | tr -s ' ')" = ' 5 <a href="#task-N">'
assert_contains "done A4: the date is in a <time> with the raw timestamp" "$DOLD" '<time datetime="2026-11-05T10:00:00Z">2026-11-05</time>'
assert_contains "done A4: an in-progress part's badge has the run class" "$DOLD" '<span class="badge run">in progress</span>'
assert_contains "done A4: a dropped part is struck through too" "$DOLD" '<li class="task done-dropped"><div class="task-row"><span class="task-ref">@4</span><a href="#task-4"><span class="task-title">Nested part</span></a>'
DSAME="$(dentry "$DDD" "Same day A")"
assert_not_contains "done A4: an entry with no files has no Files fold" "$DSAME" "Files ("
assert_not_contains "done A4: and no empty list (no parts, no <ul)" "$DSAME" "<ul"
assert_not_contains "done A4: no description: no empty paragraph" "$DSAME" "done-desc"
assert_not_contains "done A4: a story with no number shows no number span" "$DSAME" "task-num"
assert_contains "done A4: and the entry's data-repo is its epic's repo" "$DSAME" 'data-status="done" data-repo="app"'
# A3: a status_changed that is not a date counts as undated: it sorts with them and shows no <time>
sql "$DNS/tasks.db" "UPDATE stories SET status_changed = 'yesterday' WHERE title = 'Beta pure'"
out="$(rt dy "$DNS" "$DNX")"
assert "done A3: 'yesterday' sorts with the undated stories, in stored order" test "$(dtitles "$TD/dy/done.html")" = "Dropped new|Same day A|Beta same day|Old done|Undated done|Beta undated dropped|Beta pure"
assert_not_contains "done A3: and shows no <time>" "$(dentry "$TD/dy/done.html" "Beta pure")" "<time"
assert_not_contains "done A3: nor does an undated story" "$(dentry "$DDD" "Undated done")" "<time"
# A3: a date that matches the pattern but is not on the calendar counts as undated too, and the build does not fail
sql "$DNS/tasks.db" "UPDATE stories SET status_changed = '2026-02-30T10:00:00Z' WHERE title = 'Beta pure'"
out="$(rt dy2 "$DNS" "$DNX")"; rc=$?
assert "done A3: an impossible date: report exits 0" test "$rc" -eq 0
assert "done A3: and every page is written" test "$(find "$TD/dy2" -name "*.html" | wc -l)" -eq "$(find "$TD/dy" -name "*.html" | wc -l)"
assert "done A3: it sorts with the undated stories, in stored order" test "$(dtitles "$TD/dy2/done.html")" = "Dropped new|Same day A|Beta same day|Old done|Undated done|Beta undated dropped|Beta pure"
assert_not_contains "done A3: and shows no <time>" "$(dentry "$TD/dy2/done.html" "Beta pure")" "<time"
assert_contains "done A3: a valid date still shows its <time>" "$(dentry "$TD/dy2/done.html" "Dropped new")" "<time datetime="
# A3: a pattern-less timestamp, and dates at the calendar's edges (no local date to show), count as undated; no build fails
i=0
for bad in '2026-1-5T1:2:3Z' '2026-11-05T10:00:00' '2026-11-05T10:00:00+01:00' '0001-01-01T00:00:00Z' '9999-12-31T23:59:59Z'; do
  i=$((i+1))
  sql "$DNS/tasks.db" "UPDATE stories SET status_changed = '$bad' WHERE title = 'Beta pure'"
  out="$(TZ=CET-1 rt dz$i "$DNS" "$DNX")"; rc=$?
  assert "done A3: '$bad' (CET-1): report exits 0" test "$rc" -eq 0
  assert "done A3: '$bad': every page is written" test "$(find "$TD/dz$i" -name "*.html" | wc -l)" -eq "$(find "$TD/dy" -name "*.html" | wc -l)"
  assert "done A3: '$bad': it sorts with the undated stories, in stored order" test "$(dtitles "$TD/dz$i/done.html")" = "Dropped new|Same day A|Beta same day|Old done|Undated done|Beta undated dropped|Beta pure"
  assert_not_contains "done A3: '$bad': no <time>" "$(dentry "$TD/dz$i/done.html" "Beta pure")" "<time"
  assert_contains "done A3: '$bad': a valid date still shows its <time>" "$(dentry "$TD/dz$i/done.html" "Dropped new")" "<time datetime="
done
# A5: the local date, on both sides of midnight
DTZS="$TMP/dntzstate"; DTZX="$TMP/dntztasks"
mkstore2 "$DTZS" "$DTZX" '{"epics": [{"name": "t", "repo": "r", "stories": [
 [null, "Late", "", "done", [], null, "2026-11-30T23:30:00Z"], [null, "Early", "", "done", [], null, "2026-11-30T22:59:59Z"]]}]}' || echo "mkstore2 failed"
( export TZ=CET-1; rt tz "$DTZS" "$DTZX" >/dev/null )
assert_contains "done A5: 23:30Z is the next local day (CET-1)" "$(dentry "$TD/tz/done.html" Late)" '<time datetime="2026-11-30T23:30:00Z">2026-12-01</time>'
assert_contains "done A5: 22:59:59Z is still the day itself" "$(dentry "$TD/tz/done.html" Early)" '<time datetime="2026-11-30T22:59:59Z">2026-11-30</time>'
# A6: the theme label, in every case
assert_contains "done A6: a repo, a theme with a colour" "$(cat "$DDD")" '<span class="theme-label tc-teal">app · Quality</span>'
assert_contains "done A6: no theme: grey, no tc- class" "$(dentry "$DDD" "Undated done")" '<span class="theme-label">app · no theme</span>'
assert_contains "done A6: no repo, a theme with its no-repo colour" "$(dentry "$DDD" "Beta same day")" '<span class="theme-label tc-violet">no repo · Q</span>'
assert_contains "done A6: no repo and no theme" "$(dentry "$DDD" "Beta pure")" '<span class="theme-label">no repo · no theme</span>'
sql "$DNS/tasks.db" "DELETE FROM theme_colours WHERE theme = 'Speed'; UPDATE theme_colours SET colour = 'black' WHERE theme = 'Quality'"
out="$(rt dg "$DNS" "$DNX")"
assert_contains "done A6: a theme whose colour row is gone: grey" "$(dentry "$TD/dg/done.html" "Dropped new")" '<span class="theme-label">app · Speed</span>'
assert_contains "done A6: a colour that is not in the palette: grey" "$(dentry "$TD/dg/done.html" "Same day A")" '<span class="theme-label">app · Quality</span>'
assert_not_contains "done A6: no tc-black anywhere" "$(cat "$TD/dg/done.html")" "tc-black"
# A7: dropped entries look dropped
assert_contains "done A7: a dropped entry has the done-dropped class and its status" "$(dentry "$DDD" "Dropped new")" '<li class="task done-entry done-dropped" data-status="dropped" data-repo="app">'
assert_contains "done A7: so has a dropped story with no repo" "$(dentry "$DDD" "Beta undated dropped")" 'done-entry done-dropped" data-status="dropped" data-repo="(no repo)"'
assert_contains "done A7: a done entry has no dropped class" "$(dentry "$DDD" "Old done")" '<li class="task done-entry" data-status="done" data-repo="app">'
assert "done A7: the class strikes the title through" test "$(decl '.done-dropped>.task-row .task-title' text-decoration)" = line-through
assert "done A7: and greys it" test "$(decl '.done-dropped>.task-row .task-title' color)" = "var(--text-secondary)"
assert "done A7: and greys the entry's text" test "$(decl .done-dropped color)" = "var(--text-secondary)"
# A9: the plain file shows everything
hid="$(hidcheck "$DDD")"
assert_contains "done A9: the filters stay hidden in the file, and [hidden] wins over their display" "$hid" "5 hidden elements
.palette: hidden wins
#refresh: hidden wins
#status-filter: hidden wins
.repo-filter: hidden wins
#filter-none: hidden wins"
assert "done A9: no entry is hidden" test "$(grep -o '<li class="task done-entry[^>]*>' "$DDD" | grep -c hidden)" -eq 0
assert "done A9: each of the 7 entries has a data-status and a data-repo" test "$(grep -o '<li class="task done-entry[^>]*data-status="[a-z]*" data-repo="[^"]*">' "$DDD" | wc -l)" -eq 7
assert_contains "done A9: the status group, All pressed" "$(cat "$DDD")" '<div id="status-filter" role="group" aria-label="Status" hidden><button type="button" data-show="" aria-pressed="true">All</button><button type="button" data-show="done" aria-pressed="false">Done</button><button type="button" data-show="dropped" aria-pressed="false">Dropped</button></div>'
assert_contains "done A9: the none line" "$DDT" "Nothing matches these filters."
assert "done A9: its options: All repos, every epic's repo sorted (gamma has nothing done), then no repo last" test "$(dopts "$DDD")" = "All repos|app|zed|no repo / |app|zed|(no repo)"
sql "$DNS/tasks.db" "UPDATE epics SET repo = 'bee' WHERE name = 'beta'"
out="$(rt dr "$DNS" "$DNX")"
assert "done A9: with a repo on every epic there is no no repo option" test "$(dopts "$TD/dr/done.html")" = "All repos|app|bee|zed / |app|bee|zed"
no_network "$DDD" r.html
# A11: empty and error states
assert_contains "done A11: no store: the one line" "$(text "$TD/nodb/done.html")" "Nothing done or dropped yet."
assert_not_contains "done A11: and no repo filter" "$(cat "$TD/nodb/done.html")" 'id="repo-filter"'
DOS="$TMP/dnopenstate"; mkstore2 "$DOS" "$TMP/dnopentasks" '{"epics": [{"name": "o", "repo": "r", "stories": [["1", "Idea", "", "idea"], ["2", "Going", "", "in progress", [[null, "Part", "", "done"]]]]}]}' || echo "mkstore2 failed"
out="$(rt onlyopen "$DOS" "$TMP/dnopentasks")"
assert_contains "done A11: only open stories: the one line" "$(text "$TD/onlyopen/done.html")" "Nothing done or dropped yet."
assert_not_contains "done A11: and no filters" "$(cat "$TD/onlyopen/done.html")" 'id="status-filter"'
assert_not_contains "done A11: nor the none line" "$(cat "$TD/onlyopen/done.html")" 'id="filter-none"'
assert_contains "done A11: a store of junk bytes: the reason, escaped, and the page still built" "$(text "$TD/bad1/done.html")" "can't read the task store $BS/tasks.db: file is not a database"
mkdir -p "$TMP/ts<b>&amp;junk"; printf 'not a database' >"$TMP/ts<b>&amp;junk/tasks.db"
rt bad3 "$TMP/ts<b>&amp;junk" "$TMP/dnopentasks" >/dev/null; DE="$(cat "$TD/bad3/done.html")"
assert_contains "done A11: the error line escapes the store path" "$DE" "can't read the task store $TMP/ts&lt;b&gt;&amp;amp;junk/tasks.db: "
assert_not_contains "done A11: and no raw tag from that path is in the page" "$DE" "ts<b>"
assert_not_contains "done A11: no filters on the error line" "$(cat "$TD/bad1/done.html")" 'id="repo-filter"'
# A11: load_theme_colours fails while load works (no colour column): the error line, not a failed build
DCS="$TMP/dncolstate"; mkstore2 "$DCS" "$TMP/dncoltasks" '{"epics": [{"name": "c", "repo": "r", "stories": [["1", "Done", "", "done", [], "T"]]}], "colours": [["r", "T", "blue"]]}' || echo "mkstore2 failed"
sql "$DCS/tasks.db" "ALTER TABLE theme_colours RENAME COLUMN colour TO colr"
out="$(rt nocol "$DCS" "$TMP/dncoltasks")"; rc=$?
assert "done A11: a failing load_theme_colours: exit 0" test "$rc" -eq 0
assert_contains "done A11: the error line names the db and the reason" "$(text "$TD/nocol/done.html")" "can't read the task store $DCS/tasks.db: no such column: colour"
assert_not_contains "done A11: and the story is not listed" "$(cat "$TD/nocol/done.html")" '<li class="task done-entry'
# A12: everything from the store is escaped
DXS="$TMP/dnxstate"; DXD="$TMP/dnxtasks"
mkstore2 "$DXS" "$DXD" '{"epics": [{"name": "e", "repo": "r", "stories": [
 [null, "<b>x</b>&", "\"><img src=x onerror=1>", "done", [[null, "<u>p</u>&", "", "done"]], "<i>", "2026-11-05T10:00:00Z", ["docs/<s>.md"]]]}]}' || echo "mkstore2 failed"
sql "$DXS/tasks.db" "UPDATE epics SET repo = '<r>'"
out="$(rt esc2 "$DXS" "$DXD")"; rc=$?
XH2="$(cat "$TD/esc2/done.html")"; XT2="$(text "$TD/esc2/done.html")"
assert "done A12: exit 0" test "$rc" -eq 0
for want in '&lt;b&gt;x&lt;/b&gt;&amp;' '&quot;&gt;&lt;img src=x onerror=1&gt;' 'docs/&lt;s&gt;.md' '&lt;r&gt; · &lt;i&gt;' 'data-repo="&lt;r&gt;"' '<option value="&lt;r&gt;">&lt;r&gt;</option>' '&lt;u&gt;p&lt;/u&gt;&amp;'; do
  assert_contains "done A12: escaped in the html: $want" "$XH2" "$want"
done
for want in '<b>x</b>&' '"><img src=x onerror=1>' 'docs/<s>.md' '<r> · <i>' '<u>p</u>&'; do
  assert_contains "done A12: and the original text shows: $want" "$XT2" "$want"
done
for raw in '<img src=x' '<s>' '<b>x' '<i>' '<r>' '<u>'; do
  assert_not_contains "done A12: no raw $raw tag" "$XH2" "$raw"
done
# A15: the docs
DREADME="$(cat "$ROOT/apps/stats/README.md")"
for want in '**Done**' 'done.html' '/done.html' 'clauderaptor-stats-repo' 'Nothing done or dropped yet.'; do
  assert_contains "done A15: the README names $want" "$DREADME" "$want"
done
assert_contains "done A15: the docstring names Done: done.html" "$(py 'print(r.__doc__)')" "Done: done.html"
# A10: the served script's filter
assert "done A10: the repo key, named once" test "$(grep -o 'clauderaptor-stats-repo' <<<"$SERVED" | wc -l)" -eq 1
assert_contains "done A10: the key is in a var" "$SERVED" 'var RK = "clauderaptor-stats-repo"'
assert_contains "done A10: the stored choice is restored only when it is one of the options' values, else All repos" "$SERVED" '    for (i = 0; i < rs.options.length; i++) if (rs.options[i].value === want) found = true;
    rs.value = found ? want : "";'
assert_contains "done A10: it is read inside a try" "$SERVED" 'try { want = sessionStorage.getItem(RK) || ""; } catch (x) { want = ""; }'
assert_contains "done A10: and saved on change, inside a try" "$SERVED" 'rs.addEventListener("change", function () {
      try { sessionStorage.setItem(RK, rs.value); } catch (x) {}
      filter();'
assert_contains "done A10: the setup: the filter's elements, no status chosen, the repo select wired up, the status buttons" "$SERVED" '  var RK = "clauderaptor-stats-repo", rs = document.getElementById("repo-filter"), sf = document.getElementById("status-filter");
  if (rs) {
    var rl = document.getElementById("repo-filter-label"), nn = document.getElementById("filter-none"), sv = "", want = "", found = false;
    var sb = sf ? sf.getElementsByTagName("button") : [];'
assert_contains "done A10: the whole filter function: hides by repo and status, counts the visible ones, shows the none line" "$SERVED" '    var filter = function () {
      var els = document.querySelectorAll("main [data-repo]"), shown = 0, k, hide, st;
      for (k = 0; k < els.length; k++) {
        st = els[k].getAttribute("data-status");
        hide = (rs.value !== "" && els[k].getAttribute("data-repo") !== rs.value) || (st !== null && sv !== "" && st !== sv);
        els[k].hidden = hide;
        if (!hide) shown++;
      }
      if (nn) nn.hidden = shown > 0;
    };'
assert_contains "done A10: a status button sets the status, updates aria-pressed and filters" "$SERVED" '    for (i = 0; i < sb.length; i++) sb[i].addEventListener("click", function () {
      sv = this.getAttribute("data-show");
      for (var j = 0; j < sb.length; j++) sb[j].setAttribute("aria-pressed", sb[j] === this ? "true" : "false");
      filter();
    });'
assert_contains "done A10: on load the controls are shown, then it filters (a restored choice applies)" "$SERVED" '    if (sf) sf.hidden = false;
    if (rl) rl.hidden = false;
    filter();
  }'
assert "done A10: the stored value never goes into a selector: the script's only selectors are literals" test "$(grep -o 'querySelector[A-Za-z]*([^)]*)' <<<"$SERVED" | tr '\n' ' ')" = 'querySelectorAll("section > details") querySelectorAll("nav details[data-nav]") querySelectorAll("main [data-repo]") '

echo "-- the Tasks board (request 36, part 3)"
# bitems <tasks.html> <section id>: one line per card or item of the section: "<class> | <data-repo> | <visible text>"
bitems() { python3 -I -B -c 'import html, re, sys
h = open(sys.argv[1]).read()
sec = re.search(r"<section id=\"%s\".*?</section>" % sys.argv[2], h, re.S).group(0)
sec = re.sub(r"<ul class=\"tasks\">.*?</ul>", "", sec, flags=re.S)  # a fold'"'"'s parts are not cards
for cls, repo, body in re.findall(r"<li class=\"((?:now-card|next-item)[^\"]*)\" data-repo=\"([^\"]*)\">(.*?)</li>", sec, re.S):
    print("%s | %s | %s" % (cls, html.unescape(repo), html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", body))).strip()))' "$1" "$2"; }
# blegend <tasks.html>: one line per legend item: "<data-repo> | <text> | <dot colour or grey>"
blegend() { python3 -I -B -c 'import html, re, sys
h = open(sys.argv[1]).read()
for repo, dot, txt in re.findall(r"<li class=\"legend-item\" data-repo=\"([^\"]*)\"><span class=\"legend-dot\"( style=\"[^\"]*\")?></span>([^<]*)</li>", h):
    print("%s | %s | %s" % (html.unescape(repo), html.unescape(txt), (re.search(r"--theme-([a-z]+)", dot).group(1) if dot else "grey")))' "$1"; }
# bstore <name> <json>: a made-up version-2 store (see mkstore2), the pages in $TD/<name>/; BP is its Tasks page
bstore() { mkstore2 "$TMP/bs-$1" "$TMP/bt-$1" "$2" || echo "mkstore2 failed"; rt "$1" "$TMP/bs-$1" "$TMP/bt-$1" >/dev/null; BP="$TD/$1/tasks.html"; }
bstore bd '{"epics": [
 {"name": "gamma", "repo": "zed", "stories": [["1", "Zed idea", "", "idea"]]},
 {"name": "alpha", "repo": "app", "stories": [
  ["1", "Going two parts", "", "in progress", [["1a", "First part", "", "idea"], [null, "Second part", "", "in progress"]], "Quality"],
  ["2", "Going mid", "", "in progress", [[null, "M1", "", "done"], ["2b", "M2", "", "idea"], [null, "M3", "", "done"]], "Speed"],
  ["3", "Going all done", "", "in progress", [[null, "F1", "", "done"], [null, "F2", "", "dropped"], [null, "F3", "", "done"]], "Quality"],
  ["4", "Going no parts", "", "in progress", [], "Quality"],
  ["5", "Going dropped parts", "", "in progress", [[null, "D1", "", "dropped"]], "Quality"],
  ["6", "Going nested", "", "in progress", [[null, "N1", "", "in progress", [[null, "N1a", "", "done"]]]], "Quality"],
  ["7", "Idea with parts", "", "idea", [[null, "I1", "", "done"], [null, "I2", "", "idea"]], "Speed"],
  ["8", "Done story", "", "done", [], "Gone"],
  ["9", "Dropped story", "", "dropped", [], "Gone"],
  ["10", "Idea no parts", "", "idea"]]},
 {"name": "beta", "repo": null, "stories": [
  ["1", "Beta going", "", "in progress", [], "Q"],
  [null, "Beta no theme", "", "in progress"],
  [null, "Beta nocolour", "", "in progress", [], "Nocol"],
  [null, "Beta black", "", "in progress", [], "Blk"],
  [null, "Beta idea", "", "idea", [], "Q"]]}],
 "colours": [["app", "Quality", "teal"], ["app", "Speed", "green"], ["app", "Gone", "red"], [null, "Q", "violet"], [null, "Nocol", "pink"], [null, "Blk", "pink"]]}'
sql "$TMP/bs-bd/tasks.db" "DELETE FROM theme_colours WHERE theme = 'Nocol'; UPDATE theme_colours SET colour = 'black' WHERE theme = 'Blk'"
rt bd "$TMP/bs-bd" "$TMP/bt-bd" >/dev/null
# bsec <tasks.html> <section id>: that section's html
bsec() { python3 -I -B -c 'import re, sys
print(re.search(r"<section id=\"%s\".*?</section>" % sys.argv[2], open(sys.argv[1]).read(), re.S).group(0))' "$1" "$2"; }
# nofold <tasks.html> <section id>: bsec without the folds' lists of parts
nofold() { bsec "$1" "$2" | python3 -I -B -c 'import re, sys
print(re.sub(r"<ul class=\"tasks\">.*?</ul>", "", sys.stdin.read(), flags=re.S))'; }
# btitles <tasks.html> <section id>: the titles of the section's cards or items, in order, "|"-separated
btitles() { nofold "$1" "$2" | grep -o '<span class="task-title">[^<]*' | sed 's/.*>//' | tr '\n' '|'; }
BD="$(cat "$BP")"
# A1: the sections
assert "tasks A1: the generated Tasks page has the sections overview now next" test "$(secids "$BP")" = "overview now next "
assert "tasks A1: all wide, no epic-* section" test "$(grep -o '<section id="[a-z-]*" class="wide">' "$BP" | tr '\n' ' ')" = '<section id="overview" class="wide"> <section id="now" class="wide"> <section id="next" class="wide"> '
assert "tasks A1: the sidebar of the Tasks page: #overview #now #next" test "$(navpairs "$BP" | grep -E '^#(overview|now|next)\|' | tr '\n' ' ')" = '#overview|Overview #now|Now #next|Next '
assert "tasks A1: and on Queue now: tasks.html#overview, #now, #next" test "$(navpairs "$TD/bd/r.html" | grep '^tasks.html#' | tr '\n' ' ')" = 'tasks.html#overview|Overview tasks.html#now|Now tasks.html#next|Next '
# A2: one card per top-level in-progress story, across epics, in stored order
assert "tasks A2: the cards' titles: alpha's six in stored order, then beta's four; the epics in stored order" test "$(btitles "$BP" now)" = 'Going two parts|Going mid|Going all done|Going no parts|Going dropped parts|Going nested|Beta going|Beta no theme|Beta nocolour|Beta black|'
for gone in 'Zed idea' 'Idea with parts' 'Done story' 'Dropped story' 'Second part' 'M1' 'Beta idea'; do
  assert_not_contains "tasks A2: no card for $gone (an idea, a done or dropped story, or a part)" "$(nofold "$BP" now)" "$gone"
done
# A3: label, number, title and tint follow the theme's colour
assert "tasks A3: a themed story: its colour's class, its label, number and title" test "$(bitems "$BP" now | grep ' Going mid ')" = 'now-card nc-green | app | app · Speed 2 @5 Going mid alpha 2/3 parts · next: 2b @7 M2'
assert_contains "tasks A3: the card's html: class, data-repo, then the label, number and title" "$BD" '<li class="now-card nc-green" data-repo="app"><div class="task-row"><span class="theme-label tc-green">app · Speed</span><span class="task-num">2</span><span class="task-ref">@5</span><a href="#task-5"><span class="task-title">Going mid</span></a>'
assert "tasks A3: no theme: a neutral card and the grey label" test "$(bitems "$BP" now | grep 'Beta no theme')" = 'now-card | (no repo) | no repo · no theme @26 Beta no theme beta'
assert "tasks A3: a theme with no colour row: neutral, grey label" test "$(bitems "$BP" now | grep 'Beta nocolour')" = 'now-card | (no repo) | no repo · Nocol @27 Beta nocolour beta'
assert "tasks A3: a theme whose colour is unknown (black): neutral, grey label" test "$(bitems "$BP" now | grep 'Beta black')" = 'now-card | (no repo) | no repo · Blk @28 Beta black beta'
assert "tasks A3: no card or label has a class for the black colour" test "$(grep -c 'nc-black\|tc-black' "$BP")" -eq 0
assert "tasks A3: the cards' classes follow their colours: the neutral ones have none" test "$(grep -o '<li class="now-card[^"]*"' "$BP" | tr '\n' ' ')" = '<li class="now-card nc-teal" <li class="now-card nc-green" <li class="now-card nc-teal" <li class="now-card nc-teal" <li class="now-card nc-teal" <li class="now-card nc-teal" <li class="now-card nc-violet" <li class="now-card" <li class="now-card" <li class="now-card" '
# A4: the progress line at each boundary
assert_contains "tasks A4: no parts: the card ends after its row, no bar and no parts text" "$BD" '<span class="task-num">4</span><span class="task-ref">@13</span><a href="#task-13"><span class="task-title">Going no parts</span></a><span class="card-epic">alpha</span></div></li>'
assert_contains "tasks A4: only dropped parts: the same" "$BD" '<span class="task-num">5</span><span class="task-ref">@14</span><a href="#task-14"><span class="task-title">Going dropped parts</span></a><span class="card-epic">alpha</span></div></li>'
assert_contains "tasks A4: [idea, in progress]: 0 of 2, next is the first part, with its number" "$BD" '<progress value="0" max="2"></progress><details class="parts"><summary><span class="nc-parts">0/2 parts · next: 1a <span class="task-ref">@3</span> First part</span></summary>'
assert_contains "tasks A4: [done, idea, done]: 2 of 3, next is the second part" "$BD" '<progress value="2" max="3"></progress><details class="parts"><summary><span class="nc-parts">2/3 parts · next: 2b <span class="task-ref">@7</span> M2</span></summary>'
assert_contains "tasks A4: [done, dropped, done]: 2 of 2, all done, no next" "$BD" '<progress value="2" max="2"></progress><details class="parts"><summary><span class="nc-parts">2/2 parts · all done</span></summary>'
assert_not_contains "tasks A4: and no next on it" "$(bitems "$BP" now | grep 'Going all done')" 'next'
assert_contains "tasks A4: a part in progress whose own sub-parts are all done counts as not done" "$BD" '<progress value="0" max="1"></progress><details class="parts"><summary><span class="nc-parts">0/1 parts · next: <span class="task-ref">@17</span> N1</span></summary>'
assert "tasks A4: a part with no number: next shows its title alone (no stray space)" test "$(grep -c 'next: <span class="task-ref">@17</span> N1<' "$BP")" -eq 1
assert "tasks A4: one bar per card with parts: 4" test "$(grep -o '<progress' "$BP" | wc -l)" -eq 4
# A5: Next lists the top-level ideas in stored order
assert "tasks A5: the ideas' labels, numbers and titles, in stored order, one with a/b parts" test "$(bitems "$BP" next)" = 'next-item | zed | zed · no theme 1 @1 Zed idea gamma
next-item | app | app · Speed 7 @19 Idea with parts alpha 1/2 parts
next-item | app | app · no theme 10 @24 Idea no parts alpha
next-item | (no repo) | no repo · Q @29 Beta idea beta'
assert_contains "tasks A5: the item's html: the row, then a/b parts" "$BD" '<a href="#task-19"><span class="task-title">Idea with parts</span></a><span class="card-epic">alpha</span></div><details class="parts"><summary><span class="task-kids">1/2 parts</span></summary>'
# A6: the epic name shows once two epics have stories
assert_contains "tasks A6: three epics with stories: a card shows its epic" "$BD" '<span class="task-title">Beta going</span></a><span class="card-epic">beta</span>'
bstore ep1 '{"epics": [{"name": "solo", "repo": "app", "stories": [["1", "Only going", "", "in progress", [], "Quality"], ["2", "Only idea", "", "idea"]]}, {"name": "empty", "repo": "app", "stories": []}], "colours": [["app", "Quality", "teal"]]}'
assert_not_contains "tasks A6: one epic with stories and an empty epic: no epic name on the cards" "$(bsec "$BP" now)" 'card-epic'
assert_not_contains "tasks A6: nor on the items" "$(bsec "$BP" next)" 'card-epic'
assert "tasks A6: and its card and item read without it" test "$(bitems "$BP" now; bitems "$BP" next)" = 'now-card nc-teal | app | app · Quality 1 @1 Only going
next-item | app | app · no theme 2 @2 Only idea'
bstore ep2 '{"epics": [{"name": "one", "repo": "app", "stories": [["1", "First going", "", "in progress"]]}, {"name": "two", "repo": "app", "stories": [["1", "Second idea", "", "idea"]]}]}'
assert "tasks A6: two epics with stories: each card and item shows its epic, even in one repo" test "$(bitems "$BP" now; bitems "$BP" next)" = 'now-card | app | app · no theme 1 @1 First going one
next-item | app | app · no theme 1 @2 Second idea two'
# A7: the legend
assert "tasks A7: one item per (repo, theme) of the Now and Next stories, by theme then repo, no theme last; Gone (done only) is absent" test "$(blegend "$TD/bd/tasks.html")" = '(no repo) | no repo · Blk | grey
(no repo) | no repo · Nocol | grey
(no repo) | no repo · Q | violet
app | app · Quality | teal
app | app · Speed | green
(no repo) | no repo · no theme | grey
app | app · no theme | grey
zed | zed · no theme | grey'
bstore lg1 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Speed"], ["2", "S2", "", "idea", [], "Quality"], ["3", "S3", "", "idea"], ["4", "S4", "", "done", [], "Old"]]}, {"name": "b", "repo": "app", "stories": [["1", "S5", "", "in progress", [], "Quality"]]}], "colours": [["app", "Quality", "teal"], ["app", "Speed", "amber"], ["app", "Old", "red"]]}'
assert "tasks A7: one repo: the theme alone, each pair once" test "$(blegend "$BP")" = 'app | Quality | teal
app | Speed | amber
app | no theme | grey'
bstore lg2 '{"epics": [{"name": "a", "repo": null, "stories": [["1", "S1", "", "in progress", [], "Q"]]}], "colours": [[null, "Q", "violet"]]}'
assert "tasks A7: no repo is a repo group of its own: one group, the theme alone, its data-repo is (no repo)" test "$(blegend "$BP")" = '(no repo) | Q | violet'
bstore lg3 '{"epics": [{"name": "a", "repo": null, "stories": [["1", "S1", "", "in progress", [], "Q"]]}, {"name": "b", "repo": "app", "stories": [["1", "S2", "", "idea", [], "Q"]]}], "colours": [[null, "Q", "violet"], ["app", "Q", "teal"]]}'
assert "tasks A7: no repo and one repo: two groups, so repo · theme" test "$(blegend "$BP")" = '(no repo) | no repo · Q | violet
app | app · Q | teal'
bstore lg4 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Zeta"]]}, {"name": "b", "repo": "zed", "stories": [["1", "S2", "", "idea", [], "Alpha"]]}], "colours": [["app", "Zeta", "teal"], ["zed", "Alpha", "red"]]}'
assert "tasks A7: sorted by theme first, then repo: Alpha (zed) comes before Zeta (app)" test "$(blegend "$BP")" = 'zed | zed · Alpha | red
app | app · Zeta | teal'
bstore lg5 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Q"]]}, {"name": "b", "repo": "zed", "stories": [["1", "S2", "", "idea"]]}], "colours": [["app", "Q", "teal"]]}'
assert "tasks A7: themes from one repo group and a no-theme story of another: the themes come from one group, so no repo prefix; the no-theme item keeps its own data-repo" test "$(blegend "$BP")" = 'app | Q | teal
zed | no theme | grey'
bstore lg6 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Q"]]}, {"name": "b", "repo": "zed", "stories": [["1", "S2", "", "idea"]]}, {"name": "c", "repo": null, "stories": [["1", "S3", "", "idea"]]}], "colours": [["app", "Q", "teal"]]}'
assert "tasks A7: themes from one group, no-theme stories of two other repos: one no theme item per repo (each stays under the repo filter), told apart by repo, last" test "$(blegend "$BP")" = 'app | Q | teal
(no repo) | no repo · no theme | grey
zed | zed · no theme | grey'
bstore lg7 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Q"], ["2", "S2", "", "idea"], ["3", "S3", "", "idea"]]}, {"name": "b", "repo": "zed", "stories": [["1", "S4", "", "idea", [], "Q"]]}], "colours": [["app", "Q", "teal"], ["zed", "Q", "red"]]}'
assert "tasks A7: two repos prefixed, two unthemed stories in one repo: that repo's no theme item once" test "$(blegend "$BP")" = 'app | app · Q | teal
zed | zed · Q | red
app | app · no theme | grey'
bstore lg8 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "S1", "", "in progress", [], "Q"]]}, {"name": "b", "repo": "zed", "stories": [["1", "S2", "", "in progress", [], "Q"]]}], "colours": [["app", "Q", "teal"], ["zed", "Q", "red"]]}'
assert "tasks A3: one theme name in two repos: each Now card is tinted by its own repo's colour" test "$(grep -o '<li class="now-card[^"]*" data-repo="[a-z]*"' "$BP" | tr '\n' ' ')" = '<li class="now-card nc-teal" data-repo="app" <li class="now-card nc-red" data-repo="zed" '
# A8: the board is filterable by the served script
assert "tasks A8: every card, item and legend item has a data-repo" test "$(grep -o '<li class="\(now-card\|next-item\|legend-item\)[^"]*"' "$TD/bd/tasks.html" | wc -l)" -eq "$(grep -o '<li class="\(now-card\|next-item\|legend-item\)[^"]*" data-repo="[^"]*"' "$TD/bd/tasks.html" | wc -l)"
assert "tasks A8: the repo select: the same options as the Done page's" test "$(dopts "$TD/bd/tasks.html")" = "$(dopts "$TD/bd/done.html")"
assert "tasks A8: which are All repos, the epics' repos sorted, then no repo" test "$(dopts "$TD/bd/tasks.html")" = 'All repos|app|zed|no repo / |app|zed|(no repo)'
assert_contains "tasks A8: the none line is in the Overview, hidden" "$(bsec "$TD/bd/tasks.html" overview)" '<p id="filter-none" hidden>Nothing matches these filters.</p>'
assert_contains "tasks A8: the legend comes before the filter in the Overview" "$(bsec "$TD/bd/tasks.html" overview | grep -o '<ul class="theme-legend">\|<label class="repo-filter"' | tr '\n' ' ')" '<ul class="theme-legend"> <label class="repo-filter"'
SERVED_T="$(served "$TD/bd/tasks.html")"
assert_contains "tasks A8: the served Tasks page has the filter's script" "$SERVED_T" 'document.querySelectorAll("main [data-repo]")'
assert_contains "tasks A8: filtered-out cards, items and legend items are hidden although their classes set a display" "$CSSX" '.now-card[hidden],.next-item[hidden],.legend-item[hidden]{display:none}'
# A5: an idea whose parts are none done
bstore ip1 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Idea none done", "", "idea", [[null, "P1", "", "idea"], [null, "P2", "", "in progress"]]]]}]}'
assert_contains "tasks A5: an idea with two parts, none done: 0/2 parts" "$(bsec "$BP" next)" '<span class="task-kids">0/2 parts</span>'
# A6: an epic whose stories are all done or dropped still counts for the epic names
bstore en1 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Going", "", "in progress"]]}, {"name": "b", "repo": "app", "stories": [["1", "Fin", "", "done"]]}]}'
assert_contains "tasks A6: one epic on the board and one with only a done story: the card shows its epic" "$(bsec "$BP" now)" '<span class="card-epic">a</span>'
# A8: the repo select lists every repo of the store, also one with nothing on the board
bstore rs1 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Going", "", "in progress"]]}, {"name": "b", "repo": "other", "stories": [["1", "Fin", "", "done"]]}]}'
assert "tasks A8: the select has the repo of an epic with only done stories" test "$(dopts "$BP")" = 'All repos|app|other / |app|other'
# A9: empty states
bstore em1 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Only idea", "", "idea"]]}]}'
assert_contains "tasks A9: only ideas: Now says nothing in progress" "$(bsec "$BP" now)" '<p class="empty">Nothing in progress.</p>'
assert "tasks A9: and the sections are still overview now next" test "$(secids "$BP")" = "overview now next "
assert_not_contains "tasks A9: Next has no empty line then" "$(bsec "$BP" next)" 'No ideas yet.'
bstore em2 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Only going", "", "in progress"]]}]}'
assert_contains "tasks A9: only in-progress stories: Next says no ideas yet" "$(bsec "$BP" next)" '<p class="empty">No ideas yet.</p>'
assert_not_contains "tasks A9: and Now has no empty line" "$(bsec "$BP" now)" 'Nothing in progress.'
assert "tasks A9: one in-progress story is enough for the Overview" test "$(secids "$BP")" = "overview now next "
bstore em3 '{"epics": [{"name": "a", "repo": "app", "stories": [["1", "Fin", "", "done"], ["2", "Out", "", "dropped"], [null, "Part going", "", "done", [[null, "x", "", "in progress"]]]]}]}'
assert "tasks A9: all done or dropped: Now and Next only, no Overview" test "$(secids "$BP")" = "now next "
assert_contains "tasks A9: both empty lines show" "$(cat "$BP")" '<p class="empty">Nothing in progress.</p>'
assert_contains "tasks A9: and the other" "$(cat "$BP")" '<p class="empty">No ideas yet.</p>'
assert_not_contains "tasks A9: and there is no repo filter" "$(cat "$BP")" 'id="repo-filter"'
bstore em4 '{"epics": [{"name": "a", "repo": "app", "stories": []}]}'
assert "tasks A9: an epic with no stories at all: the same, no Overview" test "$(secids "$BP")" = "now next "
# A10: store notes, with the paths escaped
mkdir -p "$TMP/ts<b>&amp;junk2"; printf 'not a database' >"$TMP/ts<b>&amp;junk2/tasks.db"
rt esc5 "$TMP/ts<b>&amp;junk2" "$TMP/bt-em1" >/dev/null; E5="$(cat "$TD/esc5/tasks.html")"
assert_contains "tasks A10: an unreadable store's path with <b> and &amp; is escaped in its note" "$E5" "can't read the task store $TMP/ts&lt;b&gt;&amp;amp;junk2/tasks.db: file is not a database"
assert_not_contains "tasks A10: and no raw <b> from it" "$E5" 'ts<b>'
rt esc6 "$TMP/ts<b>&amp;none2" "$TMP/bt-em1" >/dev/null; E6="$(cat "$TD/esc6/tasks.html")"
assert_contains "tasks A10: a missing store's path likewise" "$E6" "no task store yet at $TMP/ts&lt;b&gt;&amp;amp;none2/tasks.db: start one with"
assert_not_contains "tasks A10: and no raw <b> from it" "$E6" 'ts<b>'
assert "tasks A10: each of those pages has only the Task store section" test "$(secids "$TD/esc5/tasks.html")$(secids "$TD/esc6/tasks.html")" = "task-store task-store "
# A11: every store string is escaped: title, number, theme, repo, epic name and the next part's title
bstore xs '{"epics": [
 {"name": "<e>\"&", "repo": "app", "stories": [["1", "<b>x</b>&", "", "in progress", [[null, "<u>p</u>&", "", "idea"]], "<i>"], [null, "Idea", "", "idea"]]},
 {"name": "plain", "repo": "app", "stories": [["2", "Other", "", "in progress", [], "<i>"], [null, "Plain idea", "", "idea"]]}], "colours": [["app", "<i>", "blue"]]}'
sql "$TMP/bs-xs/tasks.db" "UPDATE epics SET repo = '<r>&' WHERE name = 'plain'; UPDATE stories SET number = '<n>\"><img src=x onerror=1>' WHERE title = '<b>x</b>&'; UPDATE stories SET number = '<p>&' WHERE title = '<u>p</u>&'"
rt xs "$TMP/bs-xs" "$TMP/bt-xs" >/dev/null; XB="$(cat "$BP")"
for want in '<span class="task-title">&lt;b&gt;x&lt;/b&gt;&amp;</span>' '<span class="task-num">&lt;n&gt;&quot;&gt;&lt;img src=x onerror=1&gt;</span>' 'tc-blue">app · &lt;i&gt;</span>' \
  '<span class="card-epic">&lt;e&gt;&quot;&amp;</span>' 'next: &lt;p&gt;&amp; <span class="task-ref">@2</span> &lt;u&gt;p&lt;/u&gt;&amp;</span>' '&lt;r&gt;&amp; · &lt;i&gt;</li>' 'data-repo="&lt;r&gt;&amp;"' '<option value="&lt;r&gt;&amp;">&lt;r&gt;&amp;</option>' \
  'app · &lt;i&gt;</li>'; do
  assert_contains "tasks A11: escaped in the html: $want" "$XB" "$want"
done
for raw in '<b>x' '<img src=x' '<i>' '<e>' '<r>' '<u>p' '<n>' '<p>&'; do
  assert_not_contains "tasks A11: no raw $raw" "$XB" "$raw"
done
assert "tasks A11: a Next item's data-repo is escaped too" test "$(grep -c '<li class="next-item" data-repo="&lt;r&gt;&amp;">' <<<"$XB")" -eq 1
assert_contains "tasks A11: the original text shows as text" "$(text "$BP")" '<b>x</b>& <e>"&'
assert "tasks A12: the .nc-<colour> rules come after .now-card, so their background wins at equal specificity" test "$(py 'import re
c = r.CSS
n = c.index("\n.now-card{")
print(all(c.index("\n.nc-%s{" % k) > n for k in r.load_tasks().THEME_COLOURS))')" = True
assert_contains "tasks A12: the legend item lays its dot and label out inline, centred" "$CSSX" '.legend-item{display:inline-flex;align-items:center;'
assert_contains "tasks A12: the legend dot has a size, a round shape and a grey background" "$CSSX" '.legend-dot{width:10px;height:10px;border-radius:50%;background:var(--muted)}'
assert "tasks A12: each .nc-<colour> mixes its own --theme-<colour>" test "$(py 'import re
print(all(re.search(r"\n\.nc-%s\{background:color-mix\(in srgb,var\(--theme-%s\) " % (k, k), r.CSS) for k in r.load_tasks().THEME_COLOURS))')" = True
# A12: card tints keep the contrast of the text
assert_contains "tasks A12: the eight .nc-<colour> rules have only a background" "$(py 'import re
print(" ".join(re.findall(r"^\.nc-[a-z]+\{background:color-mix\(in srgb,var\(--theme-[a-z]+\) \d+%,var\(--surface-1\)\)\}$", r.CSS, re.M)).count("nc-"))')" 8
BADNC="$(css_check contrast "$(sed -E '/^\.nc-green\{/ s/14%/60%/' <<<"$CSSX")")"
assert_contains "tasks A12: the checker names .nc-green when its tint is 60% (Default light)" "$BADNC" "Default light contrast: [('.nc-green'"
# A14: the docs
README_T="$(cat "$ROOT/apps/stats/README.md")"
for want in '"Overview"' '"Now"' '"Next"' 'Nothing in progress.' 'No ideas yet.' 'a/b parts'; do
  assert_contains "tasks A14: the README names $want" "$README_T" "$want"
done
assert_not_contains "tasks A14: and not Show done" "$README_T" 'Show done'
assert_not_contains "tasks A14: nor one link per epic" "$README_T" 'one link per epic'
assert_contains "tasks A14: the docstring has the Tasks board line" "$(py 'print(r.__doc__)')" "The Tasks board (p_tasks) shows the in-progress top-level stories"

echo "-- task refs, unfolding parts and the details panel (request 28f, part 1)"
# panel <page.html> <id>: that story's panel
panel() { python3 -I -B -c 'import re, sys
print("".join(re.findall(r"<article class=\"story-panel\" id=\"task-%s\">.*?</article>" % sys.argv[2], open(sys.argv[1]).read(), re.S)))' "$1" "$2"; }
# pids <page.html>: the panels' ids, sorted
pids() { grep -o '<article class="story-panel" id="task-[0-9]*">' "$1" | grep -o '[0-9]*">' | tr -d '">' | sort -n | tr '\n' ' '; }
# card <tasks.html> <id>: the Now card or Next line of the story with that id, its fold included
card() { python3 -I -B -c 'import re, sys
parts = re.split(r"(?=<li class=\"(?:now-card|next-item))", open(sys.argv[1]).read())
for p in parts[1:]:
    if "<a href=\"#task-%s\">" % sys.argv[2] in p.split("</div>")[0]:
        print(p.split("</ul></details></section>")[0])' "$1" "$2"; }
# fold <html>: the parts folds' html in it
fold() { python3 -I -B -c 'import re, sys
print("".join(re.findall(r"<details class=\"parts\">.*?</details>", sys.argv[1], re.S)))' "$1"; }
# pcheck <page.html> <mode>: what is wrong in the page, or nothing
pcheck() { python3 -I -B -c 'import re, sys
h, mode = open(sys.argv[1]).read(), sys.argv[2]
panels = re.findall(r"<article class=\"story-panel\".*?</article>", h, re.S)
if mode == "reflink":  # a ref inside a link
    print("".join(x for x in re.findall(r"<a\b[^>]*>.*?</a>", h, re.S) if "task-ref" in x))
elif mode == "links":  # a #task- link with no panel
    ids = set(re.findall(r" id=\"(task-[0-9]+)\"", h))
    print(" ".join(sorted(set(re.findall(r"href=\"#(task-[0-9]+)\"", h)) - ids)))
elif mode == "titles":  # a title that is no link to a panel, other than the panel heading itself
    rest = re.sub(r"<a href=\"#task-[0-9]+\"><span class=\"task-title\">[^<]*</span></a>", "", h)
    print(rest.count("<span class=\"task-title\">") - len(panels))
elif mode == "section":  # a panel inside a section
    print("".join(s for s in re.findall(r"<section .*?</section>", h, re.S) if "story-panel" in s))
elif mode == "datarepo":  # a data-repo inside a panel or a parts list
    inside = panels + re.findall(r"<details class=\"parts\">.*?</details>", h, re.S)
    print("".join(x for x in inside if "data-repo" in x))
elif mode == "close":  # panels without the Close link
    print(sum("<a href=\"#close\">Close</a>" not in p for p in panels))' "$1" "$2"; }
bstore pn '{"epics": [{"name": "alpha", "repo": "app", "stories": [
  ["1", "Full", "Full description, all of it.", "in progress", [
    ["1a", "Part own", "", "done", [], "Speed"],
    [null, "Part bare", "", "idea", [[null, "Nested under bare", "", "idea"]]],
    [null, "Part themed", "", "idea", [[null, "Nested under themed", "", "idea"]], "Other"],
    [null, "Part dropped", "", "dropped"]], "Quality", null, ["docs/a.md", "docs/b.md"]],
  [null, "Only dropped", "", "in progress", [[null, "Gone part", "", "dropped"]]],
  [null, "Empty one", "", "idea"],
  [null, "Only desc", "Just words.", "idea"],
  [null, "Only part", "", "idea", [[null, "Lone", "", "idea"]]],
  [null, "Only file", "", "idea", [], null, null, ["docs/c.md"]],
  [null, "Old full", "Old words.", "done", [[null, "Old part", "", "done", [[null, "Old nested", "", "done"]]]], "Quality", null, ["docs/d.md"]],
  [null, "Old dropped", "", "dropped"]]}],
 "colours": [["app", "Quality", "teal"], ["app", "Speed", "amber"], ["app", "Other", "red"]]}'
PT="$TD/pn/tasks.html"; PD="$TD/pn/done.html"
# A1, A14: refs and title links on cards and lines
assert_contains "panels A1: a numbered card reads number, ref, title" "$(card "$PT" 1)" '<span class="task-num">1</span><span class="task-ref">@1</span><a href="#task-1"><span class="task-title">Full</span></a>'
assert_contains "panels A1: a card without a number reads ref, title" "$(card "$PT" 8)" '</span><span class="task-ref">@8</span><a href="#task-8"><span class="task-title">Only dropped</span></a>'
assert_not_contains "panels A1: and has no number span" "$(card "$PT" 8)" 'task-num'
assert_contains "panels A1: a line too" "$(card "$PT" 10)" '</span><span class="task-ref">@10</span><a href="#task-10"><span class="task-title">Empty one</span></a>'
# A3: Done entries and their parts, at every depth
assert_contains "panels A3: a Done entry and its parts show the ref before each title, the nested one too" "$(plain "$(dentry "$PD" "Old full")")" "@15 Old full app · Quality Old words. @16 Old part done @17 Old nested done Files (1) docs/d.md"
assert_contains "panels A14: the Done entry's title opens its panel" "$(dentry "$PD" "Old full")" '<span class="task-ref">@15</span><a href="#task-15"><span class="task-title">Old full</span></a>'
assert_contains "panels A14: a part on Done" "$(dentry "$PD" "Old full")" '<span class="task-ref">@16</span><a href="#task-16"><span class="task-title">Old part</span></a>'
assert_contains "panels A14: a nested part on Done" "$(dentry "$PD" "Old full")" '<span class="task-ref">@17</span><a href="#task-17"><span class="task-title">Old nested</span></a>'
# A4: a ref is never inside a link, and is readable
for f in "$PT" "$PD"; do
  b="$(basename "$f")"
  assert "panels A4: $b has refs" grep -q 'class="task-ref"' "$f"
  assert "panels A4: no ref inside a link ($b)" test -z "$(pcheck "$f" reflink)"
  assert "panels A14: every title but a panel's own heading is a link to a panel ($b)" test "$(pcheck "$f" titles)" = 0
  assert "panels A9: every #task- link has its panel ($b)" test -z "$(pcheck "$f" links)"
  assert "panels A9: ids are unique ($b)" test -z "$(grep -o ' id="[^"]*"' "$f" | sort | uniq -d)"
  assert "panels A17: no panel is inside a section ($b)" test -z "$(pcheck "$f" section)"
  assert "panels A18: every panel has its Close link ($b)" test "$(pcheck "$f" close)" = 0
  assert_not_contains "panels A18: no element has the id close ($b)" "$(cat "$f")" 'id="close"'
  assert "panels A20: nothing inside a panel or a parts list has data-repo ($b)" test -z "$(pcheck "$f" datarepo)"
  assert_not_contains "panels A17: the sidebar lists no panel ($b)" "$(navpairs "$f")" 'task-'
  no_network "$f" r.html
done
assert "panels A4: the ref's colour" test "$(decl .task-ref color)" = "var(--text-secondary)"
assert "panels A4: and it is small" test "$(decl .task-ref font-size)" = 12px
# A5, A6, A7: the fold
for id in 1 12; do
  assert_contains "panels A5: story $id's parts text is the label of a closed fold" "$(card "$PT" $id)" '<details class="parts"><summary>'
done
assert "panels A5: on a card, the direct parts in stored order with number, ref, title and status; no part of a part" test "$(plain "$(fold "$(card "$PT" 1)")")" = "1/3 parts · next: @3 Part bare 1a @2 Part own done @3 Part bare idea @5 Part themed idea @7 Part dropped dropped"
assert "panels A5: on a line too" test "$(plain "$(fold "$(card "$PT" 12)")")" = "0/1 parts @13 Lone idea"
assert_contains "panels A14: a part in a fold opens its panel" "$(fold "$(card "$PT" 1)")" '<span class="task-ref">@2</span><a href="#task-2"><span class="task-title">Part own</span></a>'
ADONE="$(fold "$(card "$TD/bd/tasks.html" 9)")"
assert "panels A6: [done, dropped, done]: three items" test "$(grep -o '<li class="task' <<<"$ADONE" | wc -l)" -eq 3
assert "panels A6: the second is struck through" test "$(grep -o '<li class="task[^"]*"' <<<"$ADONE" | tr '\n' ' ')" = '<li class="task" <li class="task done-dropped" <li class="task" '
assert_contains "panels A6: and not counted" "$ADONE" '2/2 parts'
assert_not_contains "panels A7: no parts: no fold" "$(card "$TD/bd/tasks.html" 13)" '<details'
assert_contains "panels A7: (the card is there)" "$(card "$TD/bd/tasks.html" 13)" 'Going no parts'
assert_not_contains "panels A7: only dropped parts: no fold" "$(card "$TD/bd/tasks.html" 14)" '<details'
assert_contains "panels A7: (the card is there)" "$(card "$TD/bd/tasks.html" 14)" 'Going dropped parts'
assert_contains "panels A7: its panel lists the dropped part" "$(plain "$(panel "$TD/bd/tasks.html" 14)")" "Parts @15 D1 dropped"
assert "panels A16: the panel lies above the refs and folds, so none shows through it" test "$(decl .story-panel z-index)" -gt "$(rule '.now-card .task-ref,.next-item .task-ref,.parts' | tr ';' '\n' | sed -n 's/^z-index://p')"
assert "panels A16: its padding is inside its width" test "$(decl .story-panel box-sizing)" = border-box
assert "panels A8: a long next: title wraps in the fold's label" test "$(decl 'section>details details.parts>summary' height)" = auto
# A9: one panel per story the page lists and per part, and no others
assert "panels A9: Tasks: the in-progress and idea stories and all their parts" test "$(pids "$PT")" = "1 2 3 4 5 6 7 8 9 10 11 12 13 14 "
assert "panels A9: Done: the done and dropped stories and all their parts" test "$(pids "$PD")" = "15 16 17 18 "
# A10: everything about a story
P1="$(panel "$PT" 1)"
assert "panels A10: number, ref, title, status, label, description, each part and each file" test "$(plain "$P1")" = "Close 1 @1 Full in progress app · Quality Full description, all of it. Parts 1a @2 Part own done @3 Part bare idea @5 Part themed idea @7 Part dropped dropped Files docs/a.md docs/b.md"
assert_contains "panels A10: the files are links to their views" "$P1" '<ul class="tasks"><li class="done-file"><a href="#task-1-f1">docs/a.md</a></li><li class="done-file"><a href="#task-1-f2">docs/b.md</a></li></ul>'
assert_contains "panels A14: a part in a panel opens its panel" "$P1" '<span class="task-ref">@2</span><a href="#task-2"><span class="task-title">Part own</span></a>'
# A11: a part's panel names the story directly above it
assert_contains "panels A11: a part links to its task" "$(panel "$PT" 3)" '<p class="panel-up">Part of <span class="task-num">1</span> <span class="task-ref">@1</span> <a href="#task-1"><span class="task-title">Full</span></a></p>'
assert_contains "panels A11: a nested part to the part above it" "$(panel "$PT" 4)" '<p class="panel-up">Part of <span class="task-ref">@3</span> <a href="#task-3"><span class="task-title">Part bare</span></a></p>'
assert_not_contains "panels A11: a top-level story has no such line" "$P1" 'Part of'
# A12: the theme of the nearest story above
assert_contains "panels A12: a part with its own theme" "$(panel "$PT" 2)" '<span class="theme-label tc-amber">app · Speed</span>'
assert_contains "panels A12: a part without one" "$(panel "$PT" 3)" '<span class="theme-label tc-teal">app · Quality</span>'
assert_contains "panels A12: nested, two levels without one" "$(panel "$PT" 4)" '<span class="theme-label tc-teal">app · Quality</span>'
assert_contains "panels A12: nested, its parent has its own" "$(panel "$PT" 6)" '<span class="theme-label tc-red">app · Other</span>'
# A13: empty
assert_contains "panels A13: nothing to show says so" "$(panel "$PT" 10)" '<p class="empty">No description, parts or files.</p>'
for id in 11 12 14; do
  P="$(panel "$PT" $id)"
  assert_contains "panels A13: panel $id is there" "$P" '<a href="#close">Close</a>'
  assert_not_contains "panels A13: $id has one of the three: no empty line" "$P" 'No description'
  assert_not_contains "panels A13: $id: no empty list" "$P" '<ul class="tasks"></ul>'
done
assert_not_contains "panels A13: only a description: no heading" "$(panel "$PT" 11)" '<h3>'
assert "panels A13: only a part: the Parts heading alone" test "$(grep -o '<h3>[^<]*</h3>' <<<"$(panel "$PT" 12)")" = '<h3>Parts</h3>'
assert "panels A13: only a file: the Files heading alone" test "$(grep -o '<h3>[^<]*</h3>' <<<"$(panel "$PT" 14)")" = '<h3>Files</h3>'
# A15: the whole card or line is the link's, but for the ref and the fold
assert "panels A15: the title's link is stretched over its card or line" test "$(rule '.now-card>.task-row>a::after,.next-item>.task-row>a::after')" = 'content:"";position:absolute;inset:0'
assert "panels A15: inside the card" test "$(decl .now-card position)" = relative
assert "panels A15: inside the line" test "$(decl .next-item position)" = relative
assert "panels A15: the ref and the fold are above it" test "$(rule '.now-card .task-ref,.next-item .task-ref,.parts')" = "position:relative;z-index:1"
assert "panels A15: a closed fold takes only its label's width" test "$(decl .parts width)" = fit-content
# A16: hidden until targeted, at the right over the page
assert "panels A16: hidden" test "$(decl .story-panel display)" = none
assert "panels A16: fixed" test "$(decl .story-panel position)" = fixed
assert "panels A16: at the right, full height" test "$(decl .story-panel right) $(decl .story-panel top) $(decl .story-panel bottom)" = "0 0 0"
assert "panels A16: its width" test "$(decl .story-panel width)" = "min(480px,100%)"
assert "panels A16: scrolls on its own" test "$(decl .story-panel overflow-y)" = auto
assert "panels A16: with its own background" test "$(decl .story-panel background)" = "var(--surface-1)"
assert "panels A16: shown when targeted" test "$(decl .story-panel:target display)" = block
# A19: Esc and the focus, in the served page only
PANELJS="$(cat <<'JS'
  var opener = null;
  document.addEventListener("click", function (ev) {
    var a = ev.target.closest('a[href^="#task-"]');
    if (a && !a.closest(".story-panel")) opener = a;
  });
  document.addEventListener("keydown", function (ev) {
    if (ev.key === "Escape" && /^#task-[0-9]/.test(location.hash)) location.hash = "close";
  });
  window.addEventListener("hashchange", function () {
    if (location.hash === "#close" && opener) opener.focus({preventScroll: true});
  });
  if (!b || !n) return;
JS
)"
for f in "$PT" "$PD"; do
  assert_contains "panels A19: the served script's Esc and focus block, before the Refresh guard ($(basename "$f"))" "$(served "$f")" "$PANELJS"
done
# A21: escaped in panels and folds
bstore px '{"epics": [{"name": "e", "repo": "r", "stories": [
  [null, "<b>top</b>", "<d>&", "in progress", [[null, "<u>part</u>", "", "idea", [[null, "deep", "", "idea"]]]], "<i>", null, ["docs/<s>.md"]]]}]}'
sql "$TMP/bs-px/tasks.db" "UPDATE epics SET repo = '<r>'; UPDATE stories SET number = '<n>' WHERE title = '<b>top</b>'"
rt px "$TMP/bs-px" "$TMP/bt-px" >/dev/null; PX="$TD/px/tasks.html"
X1="$(panel "$PX" 1)"
for want in '<span class="task-num">&lt;n&gt;</span>' '&lt;b&gt;top&lt;/b&gt;' '&lt;d&gt;&amp;' 'docs/&lt;s&gt;.md' '&lt;r&gt; · &lt;i&gt;' '&lt;u&gt;part&lt;/u&gt;'; do
  assert_contains "panels A21: escaped in the panel: $want" "$X1" "$want"
done
assert_contains "panels A21: the parent's title and number in the part's panel" "$(panel "$PX" 2)" '<p class="panel-up">Part of <span class="task-num">&lt;n&gt;</span> <span class="task-ref">@1</span> <a href="#task-1"><span class="task-title">&lt;b&gt;top&lt;/b&gt;</span></a></p>'
assert_contains "panels A21: escaped in the fold" "$(fold "$(card "$PX" 1)")" '&lt;u&gt;part&lt;/u&gt;'
for raw in '<b>top' '<u>' '<d>' '<s>' '<i>' '<r>' '<n>'; do
  assert_not_contains "panels A21: no raw $raw" "$(cat "$PX")" "$raw"
done
# A7: a Next line whose only part is dropped
bstore nl '{"epics": [{"name": "a", "repo": "app", "stories": [[null, "Line dropped parts", "", "idea", [[null, "Gone", "", "dropped"]]]]}]}'
assert_contains "panels A7: (the line is there)" "$(card "$BP" 1)" 'Line dropped parts'
assert_not_contains "panels A7: only dropped parts: a line has no fold either" "$(card "$BP" 1)" '<details'
# A23: the docs
for want in '@<id>' 'details panel' "\`Esc\`" 'No description, parts or files.'; do
  assert_contains "panels A23: the README names $want" "$README_T" "$want"
done
assert_contains "panels A23: the docstring names the panel" "$(py 'print(r.__doc__)')" "details panel per story and part (story_panel)"

echo "-- a task's files in the details panel (request 28g)"
# view <page.html> <id>-f<n>: that file's view
view() { python3 -I -B -c 'import re, sys
print("".join(re.findall(r"<article class=\"story-panel file-panel\" id=\"task-%s\">.*?</article>" % sys.argv[2], open(sys.argv[1]).read(), re.S)))' "$1" "$2"; }
# ftext <page.html> <id>-f<n>: what the view's file-text block holds
ftext() { python3 -I -B -c 'import re, sys
m = re.search(r"<div class=\"file-text\">(.*)</div></article>", sys.argv[1], re.S)
print(m.group(1) if m else "no file-text block")' "$(view "$1" "$2")"; }
# vids <page.html>: the views' ids, in page order
vids() { grep -o '<article class="story-panel file-panel" id="task-[^"]*"' "$1" | sed 's/.*id="task-//; s/"$//' | tr '\n' ' '; }
why() { printf '<p class="empty">%s</p>' "$1"; }
# A made-up tasks folder beside a sibling "<folder>-old", with every kind of file
F="$TMP/ff"; FD="$F/tasks"; mkdir -p "$FD/ep/sub" "$FD/other" "$F/tasks-old" "$FD/ep/adir"
printf '# Big head\n\n- one item\n\n**bold word**\n\n[web](http://example.com/p)\n\n![the alt](p.svg)\n' >"$FD/ep/a.md"
printf '<svg xmlns="http://www.w3.org/2000/svg"><rect width="1" height="1"/></svg>\n' >"$FD/ep/p.svg"
printf '<script>alert(1)</script> <b>bee</b>\n' >"$FD/ep/b.html"
printf '# line\n' >"$FD/ep/c.txt"
printf 'first words\n\n## second\n\nlast words\n' >"$FD/ep/h.md"
printf 'other epic words\n' >"$FD/other/x.md"
ln -s ../other/x.md "$FD/ep/in-link.md"
printf 'SECRET-UP\n' >"$F/up.md"; printf 'SECRET-ABS\n' >"$F/abs.md"; printf 'SECRET-LINK\n' >"$F/linked.md"
printf 'SECRET-OLD\n' >"$F/tasks-old/o.md"
ln -s "$F/linked.md" "$FD/ep/out-link.md"
mkfifo "$FD/ep/fifo"
printf 'locked words\n' >"$FD/ep/locked.md"; chmod 000 "$FD/ep/locked.md"
printf 'bad \xff byte\n' >"$FD/ep/latin.txt"
printf 'caf\xc3\xa9\n' >"$FD/ep/utf.txt"
printf '\xef\xbb\xbf# Bom head\r\nnext\r\n' >"$FD/ep/bom.md"
: >"$FD/ep/empty.md"; printf '\n' >"$FD/ep/nl.md"; printf 'z' >"$FD/ep/one.md"
printf '\nsecond line\n' >"$FD/ep/lead.txt"
ln -s loop "$FD/ep/loop"
# fstore <name> <tasks dir> <json>: bstore, but with the store's tasks folder being <tasks dir>, where the files are
fstore() { mkstore2 "$TMP/bs-$1" "$TMP/bt-$1" "$3" || echo "mkstore2 failed"; rt "$1" "$TMP/bs-$1" "$2" >/dev/null; FP="$TD/$1/tasks.html"; }
FJSON='{"epics": [{"name": "ep", "repo": "app", "stories": [
  [null, "Show", "d", "in progress", [[null, "Part", "", "idea", [[null, "Deep", "", "done", [], null, null, ["c.txt"]]], null, null, ["c.txt"]]]],
  [null, "Out", "", "in progress", []],
  [null, "Bad", "", "idea", []],
  [null, "Old", "", "done", [[null, "Old part", "", "done", [], null, null, ["a.md"]]], null, "2026-11-01T00:00:00Z", ["c.txt", "b.html"]]]}]}'
mkstore2 "$TMP/bs-ff" "$TMP/bt-ff" "$FJSON" || echo "mkstore2 failed"
# tasks.py refuses absolute and .. paths; the report must not trust that, so these lists go into the db directly
# sfiles <db> <story id> <json list>
sfiles() { sql "$1" "UPDATE stories SET files = '$3' WHERE id = $2"; }
sfiles "$TMP/bs-ff/tasks.db" 1 '["a.md", "b.html", "c.txt", "h.md#second", "../other/x.md", "in-link.md"]'
sfiles "$TMP/bs-ff/tasks.db" 4 '["../../up.md", "'"$F"'/abs.md", "out-link.md", "../../tasks-old/o.md", "gone.md", "../../gone.md", "c.txt/under"]'
sfiles "$TMP/bs-ff/tasks.db" 5 '["adir", "fifo", "locked.md", "latin.txt", "utf.txt", "empty.md", "nl.md", "one.md", "bom.md", "lead.txt", "loop", "#only"]'
mkdir -p "$TD/ff"
out="$(CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/bs-ff" CLAUDERAPTOR_TASKS_DIR="$FD" timeout 20 python3 -I -B "$RP" --db "$FX" --out "$TD/ff/r.html" 2>&1)"; rc=$?
assert "files A14: a folder and a FIFO among the files: the build ends, exit 0" test "$rc" -eq 0
FT="$TD/ff/tasks.html"; FDONE="$TD/ff/done.html"
# ids: Show 1, Part 2, Deep 3, Out 4, Bad 5, Old 6, Old part 7
FP1="$(panel "$FT" 1)"
assert_contains "files A1: a file name is a link to its view" "$FP1" '<li class="done-file"><a href="#task-1-f1">a.md</a></li><li class="done-file"><a href="#task-1-f2">b.html</a></li>'
assert "files A1: and underlined" test "$(decl '.done-file>a' text-decoration)" = underline
assert "files A1: that rule comes after the one that takes the underline off #task- links" test "$(py 'print(r.CSS.index("\n.done-file>a{") > r.CSS.index("\na[href^=\"#task-\"]{"))')" = True
V="$(ftext "$FT" 1-f1)"
for want in '<h2>Big head</h2>' '<li>one item</li>' '<strong>bold word</strong>' '<a href="http://example.com/p">web</a>'; do
  assert_contains "files A2: .md is rendered: $want" "$V" "$want"
done
assert_contains "files A2: an image shows its alt text" "$V" '<span class="kb-image">the alt</span>'
assert_not_contains "files A2: and the unlisted image file is not read" "$V" '<svg'
V="$(ftext "$FT" 1-f2)"
assert "files A3: any other file is escaped text in a pre" test "$V" = "$(printf '<pre class="file-plain">\n&lt;script&gt;alert(1)&lt;/script&gt; &lt;b&gt;bee&lt;/b&gt;\n</pre>')"
assert_not_contains "files A3: no raw script in the page" "$(cat "$FT")" '<script'
assert_not_contains "files A3: no raw b in the page" "$(cat "$FT")" '<b>bee'
assert_contains "files A3: a .txt file's # line stays as typed" "$(ftext "$FT" 1-f3)" '# line'
assert_contains "files A4: a task's view leads back to its panel, then names the file" "$(view "$FT" 1-f3)" \
  '<a href="#close">Close</a><p class="panel-up">Back to <span class="task-ref">@1</span> <a href="#task-1"><span class="task-title">Show</span></a></p><h3>c.txt</h3><div class="file-text">'
assert_contains "files A4: a part's view leads back to the part" "$(view "$FT" 2-f1)" 'Back to <span class="task-ref">@2</span> <a href="#task-2"><span class="task-title">Part</span></a></p>'
assert_not_contains "files A4: not to the task" "$(view "$FT" 2-f1)" '#task-1"'
assert "files A5: Tasks: one view per file of the board's stories and their parts, at any depth" test "$(vids "$FT")" = \
  "1-f1 1-f2 1-f3 1-f4 1-f5 1-f6 2-f1 3-f1 4-f1 4-f2 4-f3 4-f4 4-f5 4-f6 4-f7 5-f1 5-f2 5-f3 5-f4 5-f5 5-f6 5-f7 5-f8 5-f9 5-f10 5-f11 5-f12 "
assert "files A5: Done: likewise" test "$(vids "$FDONE")" = "6-f1 6-f2 7-f1 "
# links <page.html>: the #task- links, file views too, with no element of that id
links() { python3 -I -B -c 'import re, sys
h = open(sys.argv[1]).read()
ids = set(re.findall(r" id=\"(task-[0-9]+(?:-f[0-9]+)?)\"", h))
print(" ".join(sorted(set(re.findall(r"href=\"#(task-[^\"]*)\"", h)) - ids)))' "$1"; }
for f in "$FT" "$FDONE"; do
  b="$(basename "$f")"
  assert "files A5: every #task- link has a target ($b)" test -z "$(links "$f")"
  assert "files A5: ids are unique ($b)" test -z "$(grep -o ' id="[^"]*"' "$f" | sort | uniq -d)"
  assert "files A7: no view inside a section ($b)" test -z "$(pcheck "$f" section | grep file-panel)"
  assert "files A7: every view has its Close link ($b)" test "$(for i in $(vids "$f"); do view "$f" "$i" | grep -c '<a href="#close">Close</a>'; done | grep -c '^1$')" -eq "$(vids "$f" | wc -w)"
  assert "files A7: every view's id starts with task- and a digit ($b)" test "$(grep -o 'class="story-panel file-panel" id="task-[0-9]' "$f" | wc -l)" -eq "$(grep -o 'file-panel" id=' "$f" | wc -l)"
  for i in $(vids "$f"); do
    assert_not_contains "files A7: no data-repo in view $i ($b)" "$(view "$f" "$i")" 'data-repo'
  done
done
assert_contains "files A6: the Done page's own list stays text" "$(cat "$FDONE")" '<summary>Files (2)</summary><ul class="tasks"><li class="done-file">c.txt</li><li class="done-file">b.html</li></ul>'
assert_contains "files A8: the link keeps the name as listed" "$FP1" '<a href="#task-1-f4">h.md#second</a>'
V="$(ftext "$FT" 1-f4)"
assert_contains "files A8: the whole file opens: before the heading" "$V" 'first words'
assert_contains "files A8: the heading" "$V" '<h3>second</h3>'
assert_contains "files A8: and after it" "$V" 'last words'
for i in 4-f1 4-f2 4-f3 4-f4; do
  assert "files A10: $i is outside the folder" test "$(ftext "$FT" "$i")" = "$(why 'Outside the tasks folder.')"
done
assert_not_contains "files A10: none of their text is in the page" "$(cat "$FT")" 'SECRET'
assert_contains "files A11: ../<other epic> stays in the tasks folder" "$(ftext "$FT" 1-f5)" 'other epic words'
assert_contains "files A11: a symlink to it too" "$(ftext "$FT" 1-f6)" 'other epic words'
assert "files A12: a missing file" test "$(ftext "$FT" 4-f5)" = "$(why 'File not found.')"
assert "files A12: missing and outside reads outside" test "$(ftext "$FT" 4-f6)" = "$(why 'Outside the tasks folder.')"
assert "files A12: a path through a file is not found" test "$(ftext "$FT" 4-f7)" = "$(why 'File not found.')"
assert "files A14: a folder" test "$(ftext "$FT" 5-f1)" = "$(why 'Not a file.')"
assert "files A14: a FIFO" test "$(ftext "$FT" 5-f2)" = "$(why 'Not a file.')"
assert "files A14: a name that is only a #heading is the epic's folder" test "$(ftext "$FT" 5-f12)" = "$(why 'Not a file.')"
if [ "$(id -u)" -eq 0 ]; then echo "  skip files A13: running as root"; else
  assert "files A13: an unreadable file says why" test "$(ftext "$FT" 5-f3)" = "$(why "Can't read the file: Permission denied.")"
fi
assert "files A13: a symlink loop says why, with no path" test "$(ftext "$FT" 5-f11)" = "$(why "Can't read the file: Too many levels of symbolic links.")"
assert "files A15: not UTF-8" test "$(ftext "$FT" 5-f4)" = "$(why 'Not UTF-8 text.')"
assert_contains "files A15: é in UTF-8 shows" "$(ftext "$FT" 5-f5)" 'café'
assert "files A16: an empty file" test "$(ftext "$FT" 5-f6)" = "$(why 'The file is empty.')"
assert "files A16: only a newline" test "$(ftext "$FT" 5-f7)" = "$(why 'The file is empty.')"
assert "files A16: one letter shows" test "$(ftext "$FT" 5-f8)" = '<p>z</p>'
assert_contains "files A2: a BOM and CRLF don't stop the heading" "$(ftext "$FT" 5-f9)" '<h2>Bom head</h2>'
assert "files A3: a leading blank line is kept" test "$(ftext "$FT" 5-f10)" = "$(printf '<pre class="file-plain">\n\nsecond line\n</pre>')"
chmod 600 "$FD/ep/locked.md"
assert "files A19: a view's pre scrolls" test "$(decl '.file-text pre' overflow-x)" = auto
assert "files A19: a plain file's pre wraps" test "$(decl '.file-text pre.file-plain' white-space)" = pre-wrap
assert "files A19: a wide table scrolls inside the block" test "$(decl .file-text overflow-x)" = auto
assert "files A19: and its short words don't break apart" test "$(decl '.file-text th,.file-text td' overflow-wrap)" = break-word

# A9: tasks/ is a link into private/, found through CLAUDERAPTOR_DIR's git repo with CLAUDERAPTOR_TASKS_DIR unset
L="$TMP/linked"; mkcl="$L/repo"; mkdir -p "$mkcl/scripts" "$mkcl/private/tasks/ep"
cp "$ROOT/scripts/tasks.py" "$mkcl/scripts/tasks.py"; ln -s private/tasks "$mkcl/tasks"; git init -q "$mkcl"
printf 'linked folder words\n' >"$mkcl/private/tasks/ep/n.md"
mkstore2 "$TMP/bs-ln" "$TMP/bt-ln" '{"epics": [{"name": "ep", "repo": "app", "stories": [[null, "S", "about it", "in progress", [], null, null, ["n.md", "gone.md"]]]}]}' || echo "mkstore2 failed"
mkdir -p "$TD/ln"
out="$(env -u CLAUDERAPTOR_TASKS_DIR CLAUDERAPTOR_DIR="$mkcl" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/bs-ln" python3 -I -B "$RP" --db "$FX" --out "$TD/ln/r.html" 2>&1)"
assert_contains "files A9: the file's text shows through the link" "$(ftext "$TD/ln/tasks.html" 1-f1)" 'linked folder words'

# A17: no tasks folder
mkdir -p "$TD/nf"
out="$(CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/bs-ln" CLAUDERAPTOR_TASKS_DIR="$TMP/no-such-folder" python3 -I -B "$RP" --db "$FX" --out "$TD/nf/r.html" 2>&1)"; rc=$?
assert "files A17: exit 0" test "$rc" -eq 0
assert "files A17: all five pages" test "$(find "$TD/nf" -type f -name '*.html' | wc -l)" -eq 5
for i in 1-f1 1-f2; do
  assert "files A17: $i says so, with no path" test "$(ftext "$TD/nf/tasks.html" "$i")" = "$(why "Can't find the tasks folder.")"
done
assert_contains "files A17: the panel keeps its description" "$(panel "$TD/nf/tasks.html" 1)" '<p class="done-desc">about it</p>'

# A17: a NUL byte in a listed name, and no git to find the folder with: the build still ends
python3 -I -B -c 'import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("UPDATE stories SET files = ?", (json.dumps(["a" + chr(0) + "b", "n.md"]),)); c.commit()' "$TMP/bs-ln/tasks.db"
mkdir -p "$TD/nul" "$TD/nogit" "$TMP/nogitbin"
out="$(CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/bs-ln" CLAUDERAPTOR_TASKS_DIR="$mkcl/private/tasks" python3 -I -B "$RP" --db "$FX" --out "$TD/nul/r.html" 2>&1)"; rc=$?
assert "files A17: a NUL byte in a name: exit 0" test "$rc" -eq 0
assert "files A17: and that view says not found" test "$(ftext "$TD/nul/tasks.html" 1-f1)" = "$(why 'File not found.')"
ln -s "$(command -v python3)" "$TMP/nogitbin/python3"
out="$(env -u CLAUDERAPTOR_TASKS_DIR PATH="$TMP/nogitbin" CLAUDERAPTOR_DIR="$mkcl" CLAUDERAPTOR_TASKS_STATE_DIR="$TMP/bs-ln" "$TMP/nogitbin/python3" -I -B "$RP" --db "$FX" --out "$TD/nogit/r.html" 2>&1)"; rc=$?
assert "files A17: no git on PATH: exit 0" test "$rc" -eq 0
assert "files A17: and the view says the folder can't be found" test "$(ftext "$TD/nogit/tasks.html" 1-f2)" = "$(why "Can't find the tasks folder.")"

# A18: a file's text can't break the page or the served version of it
mkdir -p "$TMP/inj/ep"
CSPTAG="$(py 'print(r.CSP_META)')"
printf '</article></body>\n%s\n<a href="x" data-page="tasks">y</a>\n' "$CSPTAG" >"$TMP/inj/ep/i.txt"
cp "$TMP/inj/ep/i.txt" "$TMP/inj/ep/i.md"
fstore inj "$TMP/inj" '{"epics": [{"name": "ep", "repo": "app", "stories": [[null, "S", "", "in progress", [], null, null, ["i.txt", "i.md"]]]}]}'
assert "files A18: one panel and two views, so three articles" test "$(grep -o '<article' "$FP" | wc -l) $(grep -o '</article>' "$FP" | wc -l)" = "3 3"
assert "files A18: the served page has exactly one script" test "$(served "$FP" | grep -o '<script' | wc -l)" -eq 1
assert_contains "files A18: and the file's link is still text" "$(served "$FP")" '&lt;a href=&quot;x&quot; data-page=&quot;tasks&quot;&gt;'

# A20: built pages with views load nothing and have no script
printf 'plain words\n' >"$TMP/inj/ep/p.md"
fstore nn "$TMP/inj" '{"epics": [{"name": "ep", "repo": "app", "stories": [[null, "S", "", "in progress", [], null, null, ["p.md"]], [null, "D", "", "done", [], null, "2026-11-01T00:00:00Z", ["p.md"]]]}]}'
assert "files A20: (both pages have a view)" test "$(vids "$FP")$(vids "$TD/nn/done.html")" = "1-f1 2-f1 "
no_network "$FP" r.html
no_network "$TD/nn/done.html" r.html

# A21: the docs
README_T="$(cat "$ROOT/apps/stats/README.md")"
for want in '<tasks folder>/<epic>/<file>' 'CLAUDERAPTOR_TASKS_DIR' 'so Refresh updates it' "Can't find the tasks folder." \
  'Outside the tasks folder.' 'File not found.' 'Not a file.' "Can't read the file: <reason>." 'Not UTF-8 text.' 'The file is empty.'; do
  assert_contains "files A21: the README names $want" "$README_T" "$want"
done
assert_not_contains "files A21: and no longer says the names are text" "$README_T" 'text, not links'
DOC="$(py 'print(r.__doc__)')"
assert_contains "files A21: the docstring names the file views" "$DOC" "that file's view in the panel's place (file_panel)"
assert_contains "files A21: and that web links stay links" "$DOC" "A file's web links stay links."

# Two epics that each list an n.md: a view reads it from its own story's epic. Also the text of the two panel lines
mkdir -p "$TMP/two/one" "$TMP/two/two"
printf 'words of one\n' >"$TMP/two/one/n.md"; printf 'words of two\n' >"$TMP/two/two/n.md"
fstore two "$TMP/two" '{"epics": [{"name": "one", "repo": "app", "stories": [
  ["1", "Sample story one", "", "in progress", [["1a", "Sample part", "", "idea", [[null, "Sample deep", "", "idea"]], null, null, ["n.md"]]], null, null, ["n.md"]],
  [null, "Sample done one", "", "done", [], null, "2026-11-01T00:00:00Z", ["n.md"]]]},
 {"name": "two", "repo": "app", "stories": [
  [null, "Sample story two", "", "in progress", [], null, null, ["n.md"]],
  ["2", "Sample done two", "", "done", [], null, "2026-11-02T00:00:00Z", ["n.md"]]]}]}'
# ids: story one 1, its part 2, deep 3, done one 4, story two 5, done two 6
assert "files: (two epics: the views of both pages)" test "$(vids "$FP")/$(vids "$TD/two/done.html")" = "1-f1 2-f1 5-f1 /4-f1 6-f1 "
for i in 1-f1 2-f1; do
  assert "files: Tasks: view $i shows its own epic's n.md" test "$(ftext "$FP" "$i")" = '<p>words of one</p>'
done
assert "files: Tasks: the other epic's story shows its own n.md" test "$(ftext "$FP" 5-f1)" = '<p>words of two</p>'
assert "files: Done: view 4-f1 shows its own epic's n.md" test "$(ftext "$TD/two/done.html" 4-f1)" = '<p>words of one</p>'
assert "files: Done: the other epic's story shows its own n.md" test "$(ftext "$TD/two/done.html" 6-f1)" = '<p>words of two</p>'
# uptext <html>: the text of its "Back to" or "Part of" line, as copying it gives it
uptext() { python3 -I -B -c 'import html, re, sys
print(html.unescape(re.sub(r"<[^>]*>", "", re.search(r"<p class=\"panel-up\">(.*?)</p>", sys.argv[1]).group(1))))' "$1"; }
assert "files A4: the Back to line's text, with a number" test "$(uptext "$(view "$FP" 1-f1)")" = 'Back to 1 @1 Sample story one'
assert "files A4: the Back to line's text, without a number" test "$(uptext "$(view "$FP" 5-f1)")" = 'Back to @5 Sample story two'
assert "panels A11: the Part of line's text, with a number" test "$(uptext "$(panel "$FP" 2)")" = 'Part of 1 @1 Sample story one'
assert "panels A11: the Part of line's text, under a numbered part" test "$(uptext "$(panel "$FP" 3)")" = 'Part of 1a @2 Sample part'
assert "panels A11: the Part of line's text, without a number" test "$(uptext "$(panel "$PT" 4)")" = 'Part of @3 Part bare'
assert_contains "files A4: the Back to line's ref stays outside the link" "$(view "$FP" 1-f1)" \
  '<p class="panel-up">Back to <span class="task-num">1</span> <span class="task-ref">@1</span> <a href="#task-1"><span class="task-title">Sample story one</span></a></p>'

echo "-- no bytecode in the checkout"
assert "no __pycache__ in scripts/" test -z "$(find "$ROOT/scripts" -name __pycache__)"

echo "-- tasks.py is loaded from the clauderaptor checkout (request 37, part 1)"
TK="$TMP/tk"; mkdir -p "$TK"
# mkcd <dir>: a clauderaptor checkout stand-in holding only scripts/tasks.py
mkcd() { mkdir -p "$1/scripts"; cp "$ROOT/scripts/tasks.py" "$1/scripts/tasks.py"; }
mkstore "$TK/state" "$TK/tdir" '{"epics": {"zeta": [["1", "Zed story", "", "in progress", []]]}}' || echo "mkstore failed"
mkcd "$TK/cd"; mkcd "$TK/h/code/clauderaptor"
mkdir -p "$TK/oa" "$TK/ob" "$TK/oc"
export CLAUDERAPTOR_TASKS_STATE_DIR="$TK/state" CLAUDERAPTOR_TASKS_DIR="$TK/tdir"
out="$(CLAUDERAPTOR_DIR="$TK/cd" report --db "$FX" --out "$TK/oa/r.html")"
assert_contains "A4a: CLAUDERAPTOR_DIR: the store's story shows" "$(text "$TK/oa/tasks.html")" "Zed story"
out="$(env -u CLAUDERAPTOR_DIR HOME="$TK/h" python3 -I -B "$RP" --db "$FX" --out "$TK/ob/r.html" 2>&1)"
assert_contains "A4b: unset: ~/code/clauderaptor/scripts/tasks.py" "$(text "$TK/ob/tasks.html")" "Zed story"
out="$(CLAUDERAPTOR_DIR="" HOME="$TK/h" report --db "$FX" --out "$TK/oc/r.html")"
assert_contains "A4c: empty counts as unset" "$(text "$TK/oc/tasks.html")" "Zed story"
assert_not_contains "A4: no note when it loads" "$(text "$TK/oc/tasks.html")" "can't load tasks.py"

mkdir -p "$TK/empty" "$TK/oe"
out="$(CLAUDERAPTOR_DIR="$TK/empty" report --db "$FX" --out "$TK/oe/r.html")"; rc=$?
assert "A5: a missing tasks.py: exit 0" test "$rc" -eq 0
assert "A5: all five pages are written" test "$(find "$TK/oe" -type f | wc -l)" -eq 5
NOTE="can't load tasks.py at $TK/empty/scripts/tasks.py: set CLAUDERAPTOR_DIR to the clauderaptor checkout"
assert_contains "A5: the Tasks page says so" "$(sect "$TK/oe/tasks.html" task-store)" "$NOTE"
assert_contains "A5: the Done page says so" "$(sect "$TK/oe/done.html" task-store)" "$NOTE"
assert_contains "A5: the other pages are written (KB shows its articles)" "$(text "$TK/oe/kb.html")" "Older one"
BAD="$TK/<b>&x"; mkdir -p "$BAD" "$TK/oesc"
out="$(CLAUDERAPTOR_DIR="$BAD" report --db "$FX" --out "$TK/oesc/r.html")"
assert_contains "A5: the path is escaped" "$(cat "$TK/oesc/tasks.html")" "can't load tasks.py at $TK/&lt;b&gt;&amp;x/scripts/tasks.py: set CLAUDERAPTOR_DIR"
assert_not_contains "A5: and not raw" "$(cat "$TK/oesc/tasks.html")" "<b>&x"

mkdir -p "$TK/bad/scripts" "$TK/of" "$TK/og"
printf 'raise RuntimeError("boom")\n' >"$TK/bad/scripts/tasks.py"
out="$(CLAUDERAPTOR_DIR="$TK/bad" python3 -I -B "$RP" --db "$FX" --out "$TK/of/r.html" 2>"$TK/of/err")"; rc=$?
assert "A6: a tasks.py that raises: exit 0" test "$rc" -eq 0
assert "A6: all five pages are written" test "$(find "$TK/of" -type f -name '*.html' | wc -l)" -eq 5
assert_contains "A6: the note is in the Tasks page" "$(sect "$TK/of/tasks.html" task-store)" "can't load tasks.py at $TK/bad/scripts/tasks.py: set CLAUDERAPTOR_DIR to the clauderaptor checkout"
assert "A6: no traceback on stderr" test -z "$(grep -c Traceback "$TK/of/err" | grep -v '^0$')"
printf 'import sys\nsys.exit(3)\n' >"$TK/bad/scripts/tasks.py"
out="$(CLAUDERAPTOR_DIR="$TK/bad" python3 -I -B "$RP" --db "$FX" --out "$TK/og/r.html" 2>&1)"; rc=$?
assert "A6: a tasks.py that exits: exit 0" test "$rc" -eq 0
assert_contains "A6: and the same note" "$(sect "$TK/og/tasks.html" task-store)" "can't load tasks.py at $TK/bad/scripts/tasks.py"

mkdir -p "$TK/oh" "$TK/oi"
printf 'raise KeyboardInterrupt\n' >"$TK/bad/scripts/tasks.py"
out="$(CLAUDERAPTOR_DIR="$TK/bad" python3 -I -B "$RP" --db "$FX" --out "$TK/oi/r.html" 2>&1)"; rc=$?
assert "A6: a Ctrl-C while loading is not swallowed: non-zero exit" test "$rc" -ne 0
assert_not_contains "A6: and shows no note" "$out$(cat "$TK/oi/tasks.html" 2>/dev/null)" "can't load tasks.py"
# no -B here: -B would hide a missing sys.dont_write_bytecode
out="$(CLAUDERAPTOR_DIR="$ROOT" python3 -I "$RP" --db "$FX" --out "$TK/oh/r.html" 2>&1)"
assert "A9: the run wrote its Tasks page" test -f "$TK/oh/tasks.html"
assert "A9: loading scripts/tasks.py leaves no bytecode" test -z "$(find "$ROOT/scripts" -name __pycache__)"

finish
