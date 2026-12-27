# shellcheck shell=bash
# Tests for tasks-sync.sh: real git against local bare remotes in $TMP, a stub systemctl on PATH, HOME and
# XDG_CONFIG_HOME in $TMP. $ROOT/scripts/tasks-sync.sh only runs with a $TMP folder, --help or a bad argument;
# runs without a folder use a copy under $TMP (its default would be the real private/).
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

S="$ROOT/scripts/tasks-sync.sh"
unset INSIGHTS_CONFIG TASKS_SYNC_BACKUP_TIMEOUT
export HOME="$TMP/home"; mkdir -p "$HOME"
export XDG_CONFIG_HOME="$TMP/config"
export XDG_STATE_HOME="$TMP/state"   # the status file goes here, never in the real state folder
SF="$XDG_STATE_HOME/clauderaptor-tasks/sync-status"
ISO='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}'
UD="$XDG_CONFIG_HOME/systemd/user"
BIN="$TMP/bin"; mkdir -p "$BIN"
SCLOG="$TMP/systemctl.log"; : > "$SCLOG"
# The stub logs its arguments. Like systemd, enable/disable fail for a unit file that isn't there. SC_FAIL=1 fails
# every call, SC_FAIL_ON=<subcommand> only that one; a failure prints two lines.
export SC_LOG="$SCLOG"
cat > "$BIN/systemctl" <<'EOF2'
#!/usr/bin/env bash
echo "$*" >> "$SC_LOG"
case "$2" in
  enable|disable)
    unit="${*: -1}"
    [ -e "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit" ] || { echo "Failed to $2 unit: Unit file $unit does not exist."; exit 1; } ;;
esac
if [ -n "${SC_FAIL:-}" ] || [ "${SC_FAIL_ON:-}" = "$2" ]; then echo "Failed to connect to bus"; echo "Is the user manager running?"; exit 1; fi
exit 0
EOF2
chmod +x "$BIN/systemctl"
# gitleaks stub (the secret scan): logs its folder and the staged files, prints $GL_OUT and exits $GL_RC;
# GL_LEAK_IN=<path>: reports a leak while a change there is staged; asked for a report, it prints $GL_REC
export GL_LOG="$TMP/gitleaks.log"; : > "$GL_LOG"
cat > "$BIN/gitleaks" <<'EOF2'
#!/usr/bin/env bash
echo "pwd=$(pwd -P) staged=$(git diff --cached --name-only | tr '\n' ' ')" >> "$GL_LOG"
if [[ "$*" == *--report-path* ]]; then printf '%s\n' "${GL_REC:-}"; exit 1; fi
if [ -n "${GL_LEAK_IN:-}" ] && ! git diff --cached --quiet -- "$GL_LEAK_IN"; then echo "WRN leaks found: 1" >&2; exit 1; fi
[ -z "${GL_OUT:-}" ] || printf '%s\n' "$GL_OUT" >&2   # like gitleaks, which reports on stderr
exit "${GL_RC:-0}"
EOF2
chmod +x "$BIN/gitleaks"
OLDPATH="$PATH"
export PATH="$BIN:$PATH"
# hook_into <root>: the secret scan hook next to a copy of the script in <root>/scripts
hook_into() {
  mkdir -p "$1/.githooks/private" "$1/scripts"
  cp "$ROOT/.githooks/private/pre-commit" "$1/.githooks/private/"; cp "$ROOT/scripts/secret-scan.sh" "$1/scripts/"
}

# run <script> [args]: sets OUT, ERR, RC
run() {
  local script="$1"; shift
  bash "$script" "$@" >"$TMP/out" 2>"$TMP/err"; RC=$?
  OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
}
# status_ok <name>: the status file is one line, ok <time>
status_ok() { assert "$1: status ok" test "$(wc -l < "$SF")" = 1; assert "$1: status line" grep -Eqx "ok $ISO" "$SF"; }
# status_failed <name>: one line, failed <time>: <the last run's stderr line without its prefix>
status_failed() {
  assert "$1: status one line" test "$(wc -l < "$SF")" = 1
  assert "$1: status time" bash -c "cut -d' ' -f2 '$SF' | grep -Eqx '$ISO:'"
  assert "$1: status reason" test "$(head -1 "$SF" | cut -d' ' -f3-)" = "${ERR#tasks-sync: }"
}
# mk <name>: a tasks repo $TMP/t/<name> with one pushed commit, upstream origin/main, bare remote $TMP/rem/<name>.git
mk() {
  mkdir -p "$TMP/t" "$TMP/rem"
  git init -q --bare -b main "$TMP/rem/$1.git"
  git init -q -b main "$TMP/t/$1"
  echo one > "$TMP/t/$1/a.txt"; echo two > "$TMP/t/$1/b.txt"; echo three > "$TMP/t/$1/c.txt"
  git -C "$TMP/t/$1" add -A; git -C "$TMP/t/$1" commit -q -m init
  git -C "$TMP/t/$1" remote add origin "$TMP/rem/$1.git"
  git -C "$TMP/t/$1" push -q -u origin main 2>/dev/null
}
count() { git -C "$1" rev-list --count HEAD; }
today="$(date +%F)"

# --- A1, A2: changed + new + deleted file in one commit, pushed; .gitignore applies
mk a1
printf 'ignored.log\n' > "$TMP/t/a1/.gitignore"; git -C "$TMP/t/a1" add -A; git -C "$TMP/t/a1" commit -q -m ign; git -C "$TMP/t/a1" push -q
echo changed > "$TMP/t/a1/a.txt"; echo new > "$TMP/t/a1/new.txt"; rm "$TMP/t/a1/b.txt"; echo x > "$TMP/t/a1/ignored.log"
before="$(count "$TMP/t/a1")"
run "$S" "$TMP/t/a1"
assert "A1 exit 0" test "$RC" = 0
assert "A1 one new commit" test "$(count "$TMP/t/a1")" = "$((before + 1))"
assert "A1 commit has all three changes" test "$(git -C "$TMP/t/a1" show --name-status --format= HEAD | sort | tr '\n\t' ';;')" = "A;new.txt;D;b.txt;M;a.txt;"
assert "A1 message exactly sync: date" test "$(git -C "$TMP/t/a1" log -1 --format=%B)" = "sync: $today"
assert "A1 author is the test identity" test "$(git -C "$TMP/t/a1" log -1 --format='%an <%ae>')" = "t <t@t>"
assert "A1 remote equals HEAD" test "$(git -C "$TMP/rem/a1.git" rev-parse main)" = "$(git -C "$TMP/t/a1" rev-parse HEAD)"
assert_contains "A1 stdout committed 3" "$OUT" "tasks-sync: committed 3 file(s) as sync: $today"
assert_contains "A1 stdout pushed 1" "$OUT" "tasks-sync: pushed 1 commit(s) to origin/main"
assert "A2 ignored file not committed" test -z "$(git -C "$TMP/t/a1" ls-tree -r HEAD | grep ignored.log)"
status_ok "A1 sync"

# --- A3: nothing changed, nothing ahead: no commit, no network (remote URL now missing)
mk a3
git -C "$TMP/t/a3" remote set-url origin "$TMP/missing.git"
before="$(count "$TMP/t/a3")"
run "$S" "$TMP/t/a3"
assert "A3 exit 0" test "$RC" = 0
assert "A3 no new commit" test "$(count "$TMP/t/a3")" = "$before"
assert_contains "A3 nothing to commit" "$OUT" "tasks-sync: nothing to commit"
assert_contains "A3 nothing to push" "$OUT" "tasks-sync: nothing to push"
status_ok "A1 nothing to do"

# --- A4: failed push keeps the commit; the next run pushes it
mk a4
echo change > "$TMP/t/a4/a.txt"
printf '#!/bin/sh\nexit 1\n' > "$TMP/rem/a4.git/hooks/pre-receive"; chmod +x "$TMP/rem/a4.git/hooks/pre-receive"
run "$S" "$TMP/t/a4"
assert "A4 refused: exit 1" test "$RC" = 1
assert_contains "A4 refused: push failed" "$ERR" "tasks-sync: push failed:"
assert_contains "A4 refused: stays" "$ERR" "the commit stays and goes out on the next run"
assert "A4 refused: commit in HEAD" test "$(git -C "$TMP/t/a4" log -1 --format=%s)" = "sync: $today"
status_failed "A2 refused push"
rm "$TMP/rem/a4.git/hooks/pre-receive"
mk a4b
echo change > "$TMP/t/a4b/a.txt"
git -C "$TMP/t/a4b" remote set-url origin "$TMP/missing.git"
run "$S" "$TMP/t/a4b"
assert "A4 unreachable: exit 1" test "$RC" = 1
assert_contains "A4 unreachable: push failed" "$ERR" "tasks-sync: push failed:"
assert_contains "A4 unreachable: stays" "$ERR" "the commit stays and goes out on the next run"
assert "A4 unreachable: commit in HEAD" test "$(git -C "$TMP/t/a4b" log -1 --format=%s)" = "sync: $today"
git -C "$TMP/t/a4b" remote set-url origin "$TMP/rem/a4b.git"
for n in a4 a4b; do
  before="$(count "$TMP/t/$n")"
  run "$S" "$TMP/t/$n"
  assert "A4 $n retry exit 0" test "$RC" = 0
  assert "A4 $n retry makes no commit" test "$(count "$TMP/t/$n")" = "$before"
  assert_contains "A4 $n retry pushes" "$OUT" "pushed 1 commit(s)"
  assert "A4 $n remote equals HEAD" test "$(git -C "$TMP/rem/$n.git" rev-parse main)" = "$(git -C "$TMP/t/$n" rev-parse HEAD)"
  status_ok "A3 $n retry replaces the line"
done

# --- upstream on a remote that is not origin: only that remote moves
mk r3; git init -q --bare -b main "$TMP/rem/bk3.git"; git -C "$TMP/t/r3" remote add backup "$TMP/rem/bk3.git"
git -C "$TMP/t/r3" push -q -u backup main 2>/dev/null; echo c > "$TMP/t/r3/new.txt"
origin_before="$(git -C "$TMP/rem/r3.git" rev-parse main)"
run "$S" "$TMP/t/r3"
assert "upstream on backup: exit 0" test "$RC" = 0
assert_contains "upstream on backup: names it" "$OUT" "pushed 1 commit(s) to backup/main"
assert "upstream on backup: backup equals HEAD" test "$(git -C "$TMP/rem/bk3.git" rev-parse main)" = "$(git -C "$TMP/t/r3" rev-parse HEAD)"
assert "upstream on backup: origin unchanged" test "$(git -C "$TMP/rem/r3.git" rev-parse main)" = "$origin_before"

# --- A4: a multi-line push error is still one stderr line
mk a4c; echo change > "$TMP/t/a4c/a.txt"
printf '#!/bin/sh\necho first line >&2\necho second line >&2\nexit 1\n' > "$TMP/rem/a4c.git/hooks/pre-receive"; chmod +x "$TMP/rem/a4c.git/hooks/pre-receive"
run "$S" "$TMP/t/a4c"
assert "A4 multi-line: exit 1" test "$RC" = 1
assert "A4 multi-line: exactly one stderr line" test "$(printf '%s\n' "$ERR" | wc -l)" = 1
assert_contains "A4 multi-line: first line in it" "$ERR" "first line"
assert_contains "A4 multi-line: second line in it" "$ERR" "second line"

# --- A7: the whole no-upstream message in each fallback
mk d7; git -C "$TMP/t/d7" checkout -q --detach
run "$S" "$TMP/t/d7"
assert "A7 detached: exit 1" test "$RC" = 1
assert "A7 detached: message" test "$ERR" = "tasks-sync: HEAD has no upstream: run git -C $TMP/t/d7 push -u origin HEAD once; nothing committed"
git init -q -b main "$TMP/t/n7"; echo x > "$TMP/t/n7/f"; git -C "$TMP/t/n7" add -A; git -C "$TMP/t/n7" commit -q -m init
run "$S" "$TMP/t/n7"
assert "A7 no remote: exit 1" test "$RC" = 1
assert "A7 no remote: message" test "$ERR" = "tasks-sync: main has no upstream: run git -C $TMP/t/n7 push -u origin main once; nothing committed"
mk b7; git -C "$TMP/t/b7" remote rename origin backup >/dev/null 2>&1; git -C "$TMP/t/b7" branch -q --unset-upstream
run "$S" "$TMP/t/b7"
assert "A7 only backup remote: exit 1" test "$RC" = 1
assert "A7 only backup remote: message" test "$ERR" = "tasks-sync: main has no upstream: run git -C $TMP/t/b7 push -u backup main once; nothing committed"

# --- A5: not the top of its own repo, or missing
mkdir -p "$TMP/plain"; echo x > "$TMP/plain/f"
mk outer; mkdir -p "$TMP/t/outer/sub"; echo y > "$TMP/t/outer/sub/f"
ohead="$(git -C "$TMP/t/outer" rev-parse HEAD)"; ostat="$(git -C "$TMP/t/outer" status --porcelain)"
run "$S" "$TMP/plain"
assert "A5 plain: exit 1" test "$RC" = 1
assert_contains "A5 plain: message" "$ERR" "tasks-sync: $TMP/plain is not the top of its own git repo; nothing committed"
assert "A5 plain: no .git created" test ! -e "$TMP/plain/.git"
status_failed "A2 plain folder"
run "$S" "$TMP/t/outer/sub"
assert "A5 inside another repo: exit 1" test "$RC" = 1
assert_contains "A5 inside another repo: message" "$ERR" "tasks-sync: $TMP/t/outer/sub is not the top of its own git repo; nothing committed"
assert "A5 outer HEAD unchanged" test "$(git -C "$TMP/t/outer" rev-parse HEAD)" = "$ohead"
assert "A5 outer status unchanged" test "$(git -C "$TMP/t/outer" status --porcelain)" = "$ostat"
run "$S" "$TMP/nonexistent"
assert "A5 missing: exit 1" test "$RC" = 1
assert_contains "A5 missing: message" "$ERR" "tasks-sync: no folder $TMP/nonexistent"

# --- A6, A6b: the repo the script is in, its worktree and its clones are refused
R="$TMP/R6"; mkdir -p "$R/scripts"; git init -q -b main "$R"
git init -q --bare -b main "$TMP/rem/O6.git"; git -C "$R" remote add origin "$TMP/rem/O6.git"
cp "$S" "$R/scripts/tasks-sync.sh"; hook_into "$R"; git -C "$R" add -A; git -C "$R" commit -q -m script; git -C "$R" push -q -u origin main 2>/dev/null
git -C "$R" worktree add -q "$TMP/W6" -b wt
rcount="$(count "$R")"; rstat="$(git -C "$R" status --porcelain)"
echo more > "$R/untracked.txt"; rstat="$(git -C "$R" status --porcelain)"
for d in "$R" "$TMP/W6"; do
  run "$R/scripts/tasks-sync.sh" "$d"
  assert "A6 $d: exit 1" test "$RC" = 1
  assert_contains "A6 $d: message" "$ERR" "tasks-sync: $d is a checkout of the repo this script is in; nothing committed"
  assert "A6 $d: no new commit" test "$(count "$R")" = "$rcount"
  assert "A6 $d: R status unchanged" test "$(git -C "$R" status --porcelain)" = "$rstat"
done
git clone -q "$TMP/rem/O6.git" "$TMP/C6" 2>/dev/null
echo change > "$TMP/C6/new.txt"
cstat="$(git -C "$TMP/C6" status --porcelain)"; ccount="$(count "$TMP/C6")"; ocount="$(git -C "$TMP/rem/O6.git" rev-list --count main)"
run "$R/scripts/tasks-sync.sh" "$TMP/C6"
assert "A6b exit 1" test "$RC" = 1
assert_contains "A6b message" "$ERR" "tasks-sync: $TMP/C6 is a clone of the repo this script is in (remote $TMP/rem/O6.git); nothing committed"
assert "A6b no new commit in C" test "$(count "$TMP/C6")" = "$ccount"
assert "A6b no new commit in O" test "$(git -C "$TMP/rem/O6.git" rev-list --count main)" = "$ocount"
assert "A6b C status unchanged" test "$(git -C "$TMP/C6" status --porcelain)" = "$cstat"
# the other side: a tasks repo with a different remote syncs from the same script copy
mk other; echo c > "$TMP/t/other/new.txt"
run "$R/scripts/tasks-sync.sh" "$TMP/t/other"
assert "A6b other remote syncs" test "$RC" = 0
# the matching URL is a non-origin remote on the script's side, or a non-first remote on the target's side
git init -q --bare -b main "$TMP/rem/E6.git"; git -C "$R" remote add extra "$TMP/rem/E6.git"
mk c4a; git -C "$TMP/t/c4a" remote set-url origin "$TMP/rem/E6.git"; echo c > "$TMP/t/c4a/new.txt"
run "$R/scripts/tasks-sync.sh" "$TMP/t/c4a"
assert "A6b script's second remote: exit 1" test "$RC" = 1
assert_contains "A6b script's second remote: message" "$ERR" "tasks-sync: $TMP/t/c4a is a clone of the repo this script is in (remote $TMP/rem/E6.git); nothing committed"
mk c4b; git -C "$TMP/t/c4b" remote add mirror "$TMP/rem/O6.git"; echo c > "$TMP/t/c4b/new.txt"
run "$R/scripts/tasks-sync.sh" "$TMP/t/c4b"
assert "A6b target's second remote: exit 1" test "$RC" = 1
assert_contains "A6b target's second remote: message" "$ERR" "tasks-sync: $TMP/t/c4b is a clone of the repo this script is in (remote $TMP/rem/O6.git); nothing committed"
assert "A6b second remotes: no commit" test "$(count "$TMP/t/c4a")$(count "$TMP/t/c4b")" = 11

# --- A7: no upstream, refused before staging
mk a7; git -C "$TMP/t/a7" checkout -q -b feature; echo c > "$TMP/t/a7/new.txt"
before="$(count "$TMP/t/a7")"
run "$S" "$TMP/t/a7"
assert "A7 exit 1" test "$RC" = 1
assert_contains "A7 message" "$ERR" "feature has no upstream: run git -C $TMP/t/a7 push -u origin feature once; nothing committed"
assert "A7 no new commit" test "$(count "$TMP/t/a7")" = "$before"
assert "A7 nothing staged" test -z "$(git -C "$TMP/t/a7" diff --cached)"

# --- A8: failing add / commit
mk a8a; echo s > "$TMP/t/a8a/secret"; chmod 000 "$TMP/t/a8a/secret"
remote_before="$(git -C "$TMP/rem/a8a.git" rev-parse main)"
run "$S" "$TMP/t/a8a"
assert "A8 add: exit 1" test "$RC" = 1
assert_contains "A8 add: message" "$ERR" "tasks-sync: add failed:"
assert "A8 add: one stderr line" test "$(printf '%s\n' "$ERR" | wc -l)" = 1
assert "A8 add: remote unchanged" test "$(git -C "$TMP/rem/a8a.git" rev-parse main)" = "$remote_before"
chmod 644 "$TMP/t/a8a/secret"
mk a8b; echo c > "$TMP/t/a8b/new.txt"
printf '#!/bin/sh\necho hook says no\necho and again\nexit 1\n' > "$TMP/t/a8b/.git/hooks/pre-commit"; chmod +x "$TMP/t/a8b/.git/hooks/pre-commit"
remote_before="$(git -C "$TMP/rem/a8b.git" rev-parse main)"
run "$S" "$TMP/t/a8b"
assert "A8 commit: exit 1" test "$RC" = 1
assert_contains "A8 commit: message" "$ERR" "tasks-sync: commit failed: hook says no and again"
assert "A8 commit: one stderr line" test "$(printf '%s\n' "$ERR" | wc -l)" = 1
status_failed "A2 commit hook"
assert "A8 commit: remote unchanged" test "$(git -C "$TMP/rem/a8b.git" rev-parse main)" = "$remote_before"

# --- A9: no <dir>: private/ next to the script's checkout (a copy in a folder that is not a git repo), with the
# tasks and kb links into it
D="$TMP/R9"; mkdir -p "$D/scripts"; cp "$S" "$D/scripts/tasks-sync.sh"; hook_into "$D"
U="$D/scripts/tasks-sync.sh"
mk a9; mv "$TMP/t/a9" "$D/private"; mkdir -p "$D/private/tasks" "$D/private/kb"
ln -s private/tasks "$D/tasks"; ln -s private/kb "$D/kb"
echo c > "$D/tasks/new.txt"; echo d > "$D/kb/a.md"
run "$D/scripts/tasks-sync.sh"
assert "A9 exit 0" test "$RC" = 0
assert_contains "A9 both files committed" "$OUT" "tasks-sync: committed 2 file(s) as sync: $today"
assert "A9 new commit in R/private" test "$(git -C "$D/private" log -1 --format=%s)" = "sync: $today"
assert "A9 tasks/ and kb/ in the commit" test "$(git -C "$D/private" show --name-only --format= HEAD | sort | tr '\n' ' ')" = "kb/a.md tasks/new.txt "
assert "A9 pushed" test "$(git -C "$TMP/rem/a9.git" rev-parse main)" = "$(git -C "$D/private" rev-parse HEAD)"
# A tasks/ repo next to the script (the layout before private/) is no longer the default
O="$TMP/R9old"; mkdir -p "$O/scripts"; cp "$S" "$O/scripts/tasks-sync.sh"
mk a9old; mv "$TMP/t/a9old" "$O/tasks"; echo c > "$O/tasks/new.txt"; before="$(count "$O/tasks")"
run "$O/scripts/tasks-sync.sh"
assert "A9 old layout: exit 1" test "$RC" = 1
assert "A9 old layout: names private/" test "$ERR" = "tasks-sync: no folder $O/scripts/../private"
assert "A9 old layout: no new commit in tasks/" test "$(count "$O/tasks")" = "$before"

# --- an empty <dir> is a missing folder, not the default
E="$TMP/R10"; mkdir -p "$E/scripts"; cp "$S" "$E/scripts/tasks-sync.sh"
mk e10; mv "$TMP/t/e10" "$E/private"; echo c > "$E/private/new.txt"; before="$(count "$E/private")"
run "$E/scripts/tasks-sync.sh" ""
assert "empty folder: exit 1" test "$RC" = 1
assert "empty folder: message" test "$ERR" = "tasks-sync: no folder "
assert "empty folder: no new commit in private/" test "$(count "$E/private")" = "$before"

# --- A10: arguments
run "$S" --help
assert "A10 help exit 0" test "$RC" = 0
assert_contains "A10 help --install" "$OUT" "--install"
assert_contains "A10 help --uninstall" "$OUT" "--uninstall"
assert_contains "A10 help exit codes" "$OUT" "Exit codes: 0 success, 1 failure, 2 unknown argument"
assert_contains "A10 help default folder" "$OUT" "defaults to the private/ folder"
assert_contains "A10 help README" "$OUT" "Back up tasks/ and kb/ to a private repo"
assert_contains "A19 help status file" "$OUT" "clauderaptor-tasks/sync-status"
assert_contains "A19 help status line" "$OUT" "tasks sync failed"
assert_contains "A19 help session" "$OUT" "session"
run "$S" -h
assert "A10 -h exit 0" test "$RC" = 0
run "$S" --bogus
assert "A10 bogus exit 2" test "$RC" = 2
assert_contains "A10 bogus message" "$ERR" "tasks-sync: unknown argument: --bogus"
run "$S" "$TMP/t/a3" "$TMP/t/a1"
assert "A10 second folder exit 2" test "$RC" = 2
assert_contains "A10 second folder message" "$ERR" "tasks-sync: unknown argument: $TMP/t/a1"
run "$S" --uninstall "$TMP/t/a3"
assert "A10 uninstall with folder exit 2" test "$RC" = 2
run "$S" "$TMP/t/a3" --uninstall
assert "A10 folder before --uninstall exit 2" test "$RC" = 2
# a branch whose upstream has another name: pushed to the upstream's branch
mk a10b; git -C "$TMP/t/a10b" checkout -q -b work; git -C "$TMP/t/a10b" push -q -u origin work:other 2>/dev/null
echo c > "$TMP/t/a10b/new.txt"
run "$S" "$TMP/t/a10b"
assert "A10 other-named upstream exit 0" test "$RC" = 0
assert_contains "A10 other-named upstream pushed" "$OUT" "pushed 1 commit(s) to origin/other"
assert "A10 other-named upstream remote equals HEAD" test "$(git -C "$TMP/rem/a10b.git" rev-parse other)" = "$(git -C "$TMP/t/a10b" rev-parse HEAD)"

# --- A4: modes other than sync leave the status file alone
mk m4; mkdir -p "$(dirname "$SF")"; echo "failed 2020-01-01T00:00:00+00:00: known" > "$SF"; cp "$SF" "$TMP/known"
run "$S" --help;               assert "A4 --help: file unchanged" cmp -s "$TMP/known" "$SF"
run "$S" --bogus;              assert "A4 --bogus: exit 2" test "$RC" = 2; assert "A4 --bogus: file unchanged" cmp -s "$TMP/known" "$SF"
run "$S" --install "$TMP/plain"; assert "A4 refused --install: exit 1" test "$RC" = 1; assert "A4 refused --install: file unchanged" cmp -s "$TMP/known" "$SF"
run "$S" --install "$TMP/t/m4"; assert "A4 --install: exit 0" test "$RC" = 0; assert "A4 --install: file unchanged" cmp -s "$TMP/known" "$SF"
rm -rf "$UD"

# --- A5: the state folder
mk s5; echo c > "$TMP/t/s5/new.txt"
rm -rf "$HOME/.local"; mkdir -p "$HOME"
( unset XDG_STATE_HOME; bash "$S" "$TMP/t/s5" >/dev/null 2>&1 ); RC=$?
assert "A5 unset: exit 0" test "$RC" = 0
assert "A5 unset: HOME/.local/state file" grep -Eqx "ok $ISO" "$HOME/.local/state/clauderaptor-tasks/sync-status"
rm -rf "$HOME/.local"; echo c2 > "$TMP/t/s5/new2.txt"
XDG_STATE_HOME="" run "$S" "$TMP/t/s5"
assert "A5 empty: exit 0" test "$RC" = 0
assert "A5 empty: HOME/.local/state file" grep -Eqx "ok $ISO" "$HOME/.local/state/clauderaptor-tasks/sync-status"
cp "$HOME/.local/state/clauderaptor-tasks/sync-status" "$TMP/home-status"
XDG_STATE_HOME="$TMP/newstate" run "$S" "$TMP/t/s5"
assert "A5 missing folder: exit 0" test "$RC" = 0
assert "A5 missing folder: created" grep -Eqx "ok $ISO" "$TMP/newstate/clauderaptor-tasks/sync-status"
assert "A5 missing folder: HOME file unchanged" cmp -s "$TMP/home-status" "$HOME/.local/state/clauderaptor-tasks/sync-status"
rm -rf "$HOME/.local"

# --- A6: a status file that can't be written is reported and the run's result stays
echo x > "$TMP/regfile"
mk w6; echo c > "$TMP/t/w6/new.txt"
XDG_STATE_HOME="$TMP/regfile" run "$S" "$TMP/t/w6"
assert "A6 good run: exit 0" test "$RC" = 0
assert "A6 good run: remote equals HEAD" test "$(git -C "$TMP/rem/w6.git" rev-parse main)" = "$(git -C "$TMP/t/w6" rev-parse HEAD)"
assert "A6 good run: stderr is the one line" test "$ERR" = "tasks-sync: cannot write $TMP/regfile/clauderaptor-tasks/sync-status"
XDG_STATE_HOME="$TMP/regfile" run "$S" "$TMP/plain"
assert "A6 refused run: exit 1" test "$RC" = 1
assert "A6 refused run: refusal then the write line" test "$ERR" = "tasks-sync: $TMP/plain is not the top of its own git repo; nothing committed
tasks-sync: cannot write $TMP/regfile/clauderaptor-tasks/sync-status"

# --- A11, A12: --install
mk i1
: > "$SCLOG"
( cd "$TMP/t" && bash "$S" --install i1 >"$TMP/out" 2>"$TMP/err" ); RC=$?; OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"
real="$(readlink -f "$S")"; abs="$(cd "$TMP/t/i1" && pwd -P)"
assert "A11 install exit 0" test "$RC" = 0
assert "A11 service Type" grep -qx 'Type=oneshot' "$UD/clauderaptor-tasks-sync.service"
assert "A11 service timeout" grep -qx 'TimeoutStartSec=10min' "$UD/clauderaptor-tasks-sync.service"
assert "A11 service ExecStart" grep -qxF "ExecStart=\"$real\" \"$abs\"" "$UD/clauderaptor-tasks-sync.service"
assert "A11 timer OnCalendar" grep -qx 'OnCalendar=daily' "$UD/clauderaptor-tasks-sync.timer"
assert "A11 timer Persistent" grep -qx 'Persistent=true' "$UD/clauderaptor-tasks-sync.timer"
assert "A11 timer WantedBy" grep -qx 'WantedBy=timers.target' "$UD/clauderaptor-tasks-sync.timer"
assert "A12 stub log" test "$(cat "$SCLOG")" = "--user daemon-reload
--user enable --now clauderaptor-tasks-sync.timer"
assert_contains "A12 names service" "$OUT" "$UD/clauderaptor-tasks-sync.service"
assert_contains "A12 names timer" "$OUT" "$UD/clauderaptor-tasks-sync.timer"
assert_contains "A12 journalctl hint" "$OUT" "journalctl --user -u clauderaptor-tasks-sync"
sum1="$(cat "$UD"/*)"
run "$S" --install "$TMP/t/i1"
assert "A11 second install exit 0" test "$RC" = 0
assert "A11 second install same files" test "$(cat "$UD"/*)" = "$sum1"
assert "A11 only two files" test "$(find "$UD" -type f | wc -l)" = 2
# XDG_CONFIG_HOME unset: files land in $HOME/.config/systemd/user
( unset XDG_CONFIG_HOME; bash "$S" --install "$TMP/t/i1" >/dev/null 2>&1 ); RC=$?
assert "A11 no XDG exit 0" test "$RC" = 0
assert "A11 no XDG service in HOME" test -f "$HOME/.config/systemd/user/clauderaptor-tasks-sync.service"
assert "A11 no XDG timer in HOME" test -f "$HOME/.config/systemd/user/clauderaptor-tasks-sync.timer"
# No <dir>: A9's copy writes its private folder
run "$D/scripts/tasks-sync.sh" --install
assert "A11 default dir exit 0" test "$RC" = 0
assert "A11 default dir ExecStart" grep -qxF "ExecStart=\"$(readlink -f "$D/scripts/tasks-sync.sh")\" \"$(cd "$D/private" && pwd -P)\"" "$UD/clauderaptor-tasks-sync.service"
# ExecStart is the script's absolute real path, also when run by a relative path or through a symlink
mkdir -p "$TMP/RP/scripts"; cp "$S" "$TMP/RP/scripts/tasks-sync.sh"; ln -s "$TMP/RP/scripts/tasks-sync.sh" "$TMP/lnk.sh"
( cd "$TMP/RP" && bash scripts/tasks-sync.sh --install "$TMP/t/i1" >/dev/null 2>&1 ); RC=$?
assert "A11 relative script path exit 0" test "$RC" = 0
assert "A11 relative script path: absolute ExecStart" grep -qxF "ExecStart=\"$TMP/RP/scripts/tasks-sync.sh\" \"$(cd "$TMP/t/i1" && pwd -P)\"" "$UD/clauderaptor-tasks-sync.service"
rm "$UD/clauderaptor-tasks-sync.service"
run "$TMP/lnk.sh" --install "$TMP/t/i1"
assert "A11 symlinked script exit 0" test "$RC" = 0
assert "A11 symlinked script: real ExecStart" grep -qxF "ExecStart=\"$TMP/RP/scripts/tasks-sync.sh\" \"$(cd "$TMP/t/i1" && pwd -P)\"" "$UD/clauderaptor-tasks-sync.service"

# a script path and a folder with a space and a %: quoted, % doubled
mkdir -p "$TMP/my code%/scripts"; cp "$S" "$TMP/my code%/scripts/tasks-sync.sh"; mk "my tasks%1"
run "$TMP/my code%/scripts/tasks-sync.sh" --install "$TMP/t/my tasks%1"
assert "A11 space and %: exit 0" test "$RC" = 0
assert "A11 space and %: exact ExecStart" grep -qxF "ExecStart=\"$TMP/my code%%/scripts/tasks-sync.sh\" \"$TMP/t/my tasks%%1\"" "$UD/clauderaptor-tasks-sync.service"
assert "A11 space and %: still two files" test "$(find "$UD" -type f | wc -l)" = 2
# a $ in the script path stays single; a folder with $, " and \ gets them escaped ($ doubled)
# shellcheck disable=SC2016
mkdir -p "$TMP/sd\$x/scripts"; cp "$S" "$TMP/sd\$x/scripts/tasks-sync.sh"
# shellcheck disable=SC2016
mk 'd$q"b\s'
# shellcheck disable=SC2016
run "$TMP/sd\$x/scripts/tasks-sync.sh" --install "$TMP/t/"'d$q"b\s'
assert "A11 \$ \" in folder: exit 0" test "$RC" = 0
# shellcheck disable=SC2016
assert "A11 \$ \" in folder: exact ExecStart" grep -qxF 'ExecStart="'"$TMP"'/sd$x/scripts/tasks-sync.sh" "'"$TMP"'/t/d$$q\"b\\s"' "$UD/clauderaptor-tasks-sync.service"
if command -v systemd-analyze >/dev/null 2>&1; then   # extra check, not required
  systemd-analyze --user verify "$UD/clauderaptor-tasks-sync.service" >/dev/null 2>&1 || echo "  note: systemd-analyze verify complained (not a test)"
fi

# --- A14: --uninstall (after the install above)
: > "$SCLOG"
run "$U" --uninstall
assert "A14 exit 0" test "$RC" = 0
assert "A14 stub log" test "$(cat "$SCLOG")" = "--user disable --now clauderaptor-tasks-sync.timer
--user daemon-reload"
assert "A14 service removed" test ! -e "$UD/clauderaptor-tasks-sync.service"
assert "A14 timer removed" test ! -e "$UD/clauderaptor-tasks-sync.timer"
assert_contains "A14 removed service" "$OUT" "removed: $UD/clauderaptor-tasks-sync.service"
assert_contains "A14 removed timer" "$OUT" "removed: $UD/clauderaptor-tasks-sync.timer"
assert "A7 file gone" test ! -e "$SF"
assert_contains "A7 removed line" "$OUT" "removed: $SF"
: > "$SCLOG"
run "$U" --uninstall
assert "A14 second exit 0" test "$RC" = 0
assert_contains "A14 second says not installed" "$OUT" "not installed"
assert "A14 second calls no systemctl" test ! -s "$SCLOG"
assert "A7 second run: only not installed" test "$OUT" = "not installed"
mkdir -p "$(dirname "$SF")"; echo "ok 2020-01-01T00:00:00+00:00" > "$SF"; : > "$SCLOG"
run "$U" --uninstall
assert "A7 no unit files: exit 0" test "$RC" = 0
assert "A7 no unit files: removed and not installed" test "$OUT" = "removed: $SF
not installed"
assert "A7 no unit files: file gone" test ! -e "$SF"
assert "A7 no unit files: no systemctl" test ! -s "$SCLOG"

# --- A13: --install on a refused folder writes nothing
rm -rf "$UD" "$HOME/.config"; : > "$SCLOG"
run "$S" --install "$TMP/plain"
assert "A13 exit 1" test "$RC" = 1
assert_contains "A13 message" "$ERR" "tasks-sync: $TMP/plain is not the top of its own git repo; nothing committed"
assert "A13 no unit files" test ! -e "$UD"
assert "A13 stub log empty" test ! -s "$SCLOG"

# --- A14: a partial install (one unit file gone) is still uninstalled
for gone in service timer; do
  run "$S" --install "$TMP/t/i1"; rm "$UD/clauderaptor-tasks-sync.$gone"
  [ "$gone" = service ] && left=timer || left=service
  : > "$SCLOG"
  run "$U" --uninstall
  assert "A14 partial ($gone gone): exit 0" test "$RC" = 0
  assert "A14 partial ($gone gone): removes the other" test "$OUT" = "removed: $UD/clauderaptor-tasks-sync.$left"
  assert "A14 partial ($gone gone): other file removed" test ! -e "$UD/clauderaptor-tasks-sync.$left"
  if [ "$gone" = timer ]; then want="--user daemon-reload"; else want="--user disable --now clauderaptor-tasks-sync.timer
--user daemon-reload"; fi   # no disable --now for a timer unit file that is gone (systemd fails it)
  assert "A14 partial ($gone gone): systemctl calls" test "$(cat "$SCLOG")" = "$want"
done

# --- the unit folder cannot be created
echo x > "$TMP/xfile"; : > "$SCLOG"
XDG_CONFIG_HOME="$TMP/xfile" run "$S" --install "$TMP/t/i1"
assert "cannot create: exit 1" test "$RC" = 1
assert "cannot create: message" test "$ERR" = "tasks-sync: cannot create $TMP/xfile/systemd/user"
assert "cannot create: no systemctl calls" test ! -s "$SCLOG"

# --- A13: --install on a branch with no upstream writes nothing, with the message of a run
mk n13; git -C "$TMP/t/n13" checkout -q -b feature; rm -rf "$UD"; : > "$SCLOG"
run "$S" --install "$TMP/t/n13"
assert "A13 no upstream: exit 1" test "$RC" = 1
assert "A13 no upstream: message" test "$ERR" = "tasks-sync: feature has no upstream: run git -C $TMP/t/n13 push -u origin feature once; nothing committed"
assert "A13 no upstream: no unit files" test ! -e "$UD"
assert "A13 no upstream: stub log empty" test ! -s "$SCLOG"

# --- A15: failing systemctl
: > "$SCLOG"
SC_FAIL=1 run "$S" --install "$TMP/t/i1"
assert "A15 install exit 1" test "$RC" = 1
assert_contains "A15 install message" "$ERR" "tasks-sync: systemctl --user daemon-reload failed: Failed to connect to bus"
assert "A15 install: one stderr line" test "$(printf '%s\n' "$ERR" | wc -l)" = 1
run "$S" --install "$TMP/t/i1"   # files for the uninstall
SC_FAIL=1 run "$U" --uninstall
assert "A15 uninstall exit 1" test "$RC" = 1
assert_contains "A15 uninstall message" "$ERR" "tasks-sync: systemctl --user disable --now clauderaptor-tasks-sync.timer failed: Failed to connect to bus"
assert "A15 uninstall keeps files on failure" test -e "$UD/clauderaptor-tasks-sync.timer"
# a later call failing: install's enable --now, uninstall's last daemon-reload
rm -rf "$UD"
SC_FAIL_ON=enable run "$S" --install "$TMP/t/i1"
assert "A15 enable fails: exit 1" test "$RC" = 1
assert_contains "A15 enable fails: message" "$ERR" "tasks-sync: systemctl --user enable --now clauderaptor-tasks-sync.timer failed: Failed to connect to bus"
run "$S" --install "$TMP/t/i1"
SC_FAIL_ON=daemon-reload run "$U" --uninstall
assert "A15 last daemon-reload fails: exit 1" test "$RC" = 1
assert_contains "A15 last daemon-reload fails: message" "$ERR" "tasks-sync: systemctl --user daemon-reload failed: Failed to connect to bus"
assert "A15 last daemon-reload fails: files were removed" test ! -e "$UD/clauderaptor-tasks-sync.timer"

# --- secret scan (46d). Its A-numbers are 46d's: named "scan A<n>"
LEAK="secret scan: pre-commit: leaks found in the staged changes (redacted); remove them, or allow a false alarm in .gitleaks.toml at the top of this repo; commit aborted"
NOTFOUND="secret scan: pre-commit: gitleaks not found: run clauderaptor's scripts/setup/install.sh (it installs the pinned version); commit aborted"
rhead() { git -C "$TMP/rem/$1.git" rev-parse main; }

# scan A10: a clean sync scans in the repo's folder, with the changes staged
mk s10; echo c > "$TMP/t/s10/new.txt"; echo d > "$TMP/t/s10/a.txt"; : > "$GL_LOG"
run "$S" "$TMP/t/s10"
assert "scan A10 exit 0" test "$RC" = 0
assert "scan A10 folder and staged files" test "$(cat "$GL_LOG")" = "pwd=$(cd "$TMP/t/s10" && pwd -P) staged=a.txt new.txt "
assert "scan A10 pushed" test "$(rhead s10)" = "$(git -C "$TMP/t/s10" rev-parse HEAD)"
status_ok "scan A10"

# scan A6, A12: a leak stops the sync before the commit, with no hook set in the repo
mk s6; printf 'one\nmade-up-secret\n' > "$TMP/t/s6/a.txt"
before="$(count "$TMP/t/s6")"; remote_before="$(rhead s6)"
assert "scan A6 no hooksPath set" test -z "$(git -C "$TMP/t/s6" config core.hooksPath)"
GL_RC=1 GL_OUT="WRN leaks found: 1" run "$S" "$TMP/t/s6"
assert "scan A6 exit 1" test "$RC" = 1
assert "scan A6 stderr" test "$ERR" = "tasks-sync: $LEAK"
assert "scan A6 no commit" test "$(count "$TMP/t/s6")" = "$before"
assert "scan A6 remote unchanged" test "$(rhead s6)" = "$remote_before"
assert "scan A6 stays staged" test "$(git -C "$TMP/t/s6" diff --cached --name-only)" = a.txt
status_failed "scan A6"
assert_contains "scan A6 status text" "$(cat "$SF")" ": $LEAK"
# request 64's A16: the reason names the first place, in the error and in the status file (61... is a.txt in hex)
GL_RC=1 GL_OUT=$'made-up-secret\nWRN leaks found: 1' \
  GL_REC=$'made-up-secret\nsecret-scan-leak:612e747874\t2\t"a.txt"\t"made-up-rule"\t' run "$S" "$TMP/t/s6"
PLACE="${LEAK/changes/changes: a.txt:2}"
assert "scan names the place: exit 1" test "$RC" = 1
assert "scan names the place: stderr" test "$ERR" = "tasks-sync: $PLACE"
status_failed "scan names the place"
assert_contains "scan names the place: status text" "$(cat "$SF")" ": $PLACE"
assert_not_contains "scan names the place: no secret" "$OUT$ERR$(cat "$SF")" "made-up-secret"
printf 'one\nfixed\n' > "$TMP/t/s6/a.txt"
run "$S" "$TMP/t/s6"
assert "scan A12 exit 0" test "$RC" = 0
assert "scan A12 one new commit" test "$(count "$TMP/t/s6")" = "$((before + 1))"
assert "scan A12 commit without the secret" test "$(git -C "$TMP/t/s6" show HEAD:a.txt)" = "$(printf 'one\nfixed')"
assert "scan A12 secret in no commit" test -z "$(git -C "$TMP/t/s6" log -p --all | grep made-up-secret)"
assert "scan A12 pushed" test "$(rhead s6)" = "$(git -C "$TMP/t/s6" rev-parse HEAD)"
status_ok "scan A12"

# scan A7: gitleaks' banner, colour codes and the secret it prints stay out of every output
mk s7; echo c > "$TMP/t/s7/new.txt"
banner="$(printf '    o\n    |\\  gitleaks-banner\n\033[90m9:00AM\033[0m FAKE-SECRET-1234\n\033[33mWRN\033[0m leaks found: 1')"
GL_RC=1 GL_OUT="$banner" run "$S" "$TMP/t/s7"
assert "scan A7 exit 1" test "$RC" = 1
assert "scan A7 one stderr line" test "$(wc -l < "$TMP/err")" = 1
assert "scan A7 it is the reason" test "$ERR" = "tasks-sync: $LEAK"
# shellcheck disable=SC2016  # $1 and $2 are for the inner bash
for f in "$SF" "$TMP/out" "$TMP/err"; do
  for text in gitleaks-banner FAKE-SECRET-1234 $'\033' 9:00AM; do
    assert "scan A7 ${f##*/} has no ${text@Q}" bash -c '! grep -qF -e "$1" "$2"' _ "$text" "$f"
  done
done
# a failed scan that is not a leak
GL_RC=2 GL_OUT="$banner" run "$S" "$TMP/t/s7"
NOTRUN="secret scan: pre-commit: the secret scan didn't run: gitleaks, or git inside it, failed; commit aborted"
assert "scan failed: stderr" test "$ERR" = "tasks-sync: $NOTRUN"
status_failed "scan failed"
# git failing inside gitleaks, which exits 0: nothing is committed or pushed
before="$(count "$TMP/t/s7")"; remote_before="$(rhead s7)"
GL_OUT=$'9:00AM ERR gitleaks-banner\n9:00AM INF no leaks found' run "$S" "$TMP/t/s7"
assert "scan ERR: exit 1" test "$RC" = 1
assert "scan ERR: stderr" test "$ERR" = "tasks-sync: $NOTRUN"
assert "scan ERR: no commit" test "$(count "$TMP/t/s7")" = "$before"
assert "scan ERR: remote unchanged" test "$(rhead s7)" = "$remote_before"
status_failed "scan ERR"
assert_contains "scan ERR: status text" "$(cat "$SF")" ": $NOTRUN"
# shellcheck disable=SC2016  # $1 and $2 are for the inner bash
assert "scan ERR: no gitleaks output" bash -c '! grep -qF gitleaks-banner "$1" "$2"' _ "$SF" "$TMP/err"

# scan A8: gitleaks neither on PATH nor in HOME; then only in HOME, as for the timer
NOGL="$TMP/nogl"; mkdir -p "$NOGL"
for c in bash env git grep sed date wc tr dirname readlink head cut mkdir cat timeout mktemp rm; do
  ln -sf "$(PATH="$OLDPATH" command -v $c)" "$NOGL/$c"
done
mk s8; echo c > "$TMP/t/s8/new.txt"; before="$(count "$TMP/t/s8")"; remote_before="$(rhead s8)"
assert "scan A8 no home copy" test ! -e "$HOME/.local/bin/gitleaks"
PATH="$NOGL" run "$S" "$TMP/t/s8"
assert "scan A8 exit 1" test "$RC" = 1
assert "scan A8 stderr" test "$ERR" = "tasks-sync: $NOTFOUND"
assert "scan A8 no commit" test "$(count "$TMP/t/s8")" = "$before"
assert "scan A8 remote unchanged" test "$(rhead s8)" = "$remote_before"
status_failed "scan A8"
mkdir -p "$HOME/.local/bin"; cp "$BIN/gitleaks" "$HOME/.local/bin/gitleaks"; : > "$GL_LOG"
PATH="$NOGL" run "$S" "$TMP/t/s8"
assert "scan A8 home copy: exit 0" test "$RC" = 0
assert "scan A8 home copy: it ran" test "$(wc -l < "$GL_LOG")" = 1
assert "scan A8 home copy: committed" test "$(count "$TMP/t/s8")" = "$((before + 1))"
assert "scan A8 home copy: pushed" test "$(rhead s8)" = "$(git -C "$TMP/t/s8" rev-parse HEAD)"
status_ok "scan A8 home copy"
rm -r "$HOME/.local"

# scan A9: no hook file next to the script
N="$TMP/R46"; mkdir -p "$N/scripts"; cp "$S" "$N/scripts/tasks-sync.sh"
mk s9; echo c > "$TMP/t/s9/new.txt"; before="$(count "$TMP/t/s9")"
run "$N/scripts/tasks-sync.sh" "$TMP/t/s9"
want="secret scan: no $N/.githooks/private/pre-commit; nothing committed"
assert "scan A9 exit 1" test "$RC" = 1
assert "scan A9 stderr" test "$ERR" = "tasks-sync: $want"
assert "scan A9 no commit" test "$(count "$TMP/t/s9")" = "$before"
status_failed "scan A9"
assert_contains "scan A9 status text" "$(cat "$SF")" ": $want"

# scan A11: nothing staged: no scan, and a waiting commit still goes out
mk s11; echo c > "$TMP/t/s11/new.txt"; git -C "$TMP/t/s11" add -A; git -C "$TMP/t/s11" commit -q -m waiting
PATH="$NOGL" run "$S" "$TMP/t/s11"
assert "scan A11 exit 0" test "$RC" = 0
assert_contains "scan A11 nothing to commit" "$OUT" "tasks-sync: nothing to commit"
assert "scan A11 pushed" test "$(rhead s11)" = "$(git -C "$TMP/t/s11" rev-parse HEAD)"
status_ok "scan A11"

# scan A17: --help and the README name the scan
run "$S" --help
assert_contains "scan A17 help: the scan" "$OUT" "Secret scan: before the commit, .githooks/private/pre-commit"
assert_contains "scan A17 help: its failure" "$OUT" "tasks-sync: secret scan: <reason>"
# shellcheck disable=SC2016  # literal text on purpose
section="$(sed -n '/^### Back up tasks\/ and kb\/ to a private repo/,/^## Task store/p' "$ROOT/README.md")"
# shellcheck disable=SC2016  # literal text on purpose
for pat in 'every commit in `private/` is scanned' "re-run it after you make \`private/\` or move the checkout" \
           "hooks in the private repo's \`.git/hooks\` no longer run" '- `secret scan: ...`'; do
  assert_contains "scan A17 README section has: $pat" "$section" "$pat"
done
# shellcheck disable=SC2016  # literal text on purpose
# an allowlist-only .gitleaks.toml turns the default rules off: both places that advise it say so
for pat in '**Secret scan:**' '- `secret scan: ...`'; do
  assert_contains "scan A17 README $pat says useDefault" "$(grep -F -e "$pat" <<<"$section")" 'useDefault = true'
done
# shellcheck disable=SC2016  # literal text on purpose
entry="$(grep -F -e '- `secret scan: ...`' <<<"$section")"
assert_contains "scan A17 README entry: didn't run" "$entry" "the secret scan didn't run: gitleaks, or git inside it, failed"
assert_contains "scan A17 README entry: names the file" "$entry" 'leaks found in the staged changes: <file>:<line> (and <k> more places)'
assert_not_contains "scan A17 README entry: old text gone" "$entry" "gitleaks failed (exit <n>)"
assert "scan A17 README example extends the default rules" \
  test "$(grep -A1 -xE ' +\[extend\]' <<<"$section" | tail -n1 | tr -d ' ')" = 'useDefault=true'
# shellcheck disable=SC2016  # literal text on purpose
assert "scan A17 README install bullet" grep -qE '^- `install` .*secret scan of the private repo' "$ROOT/README.md"
assert "scan A17 setup.sh install line" grep -qE "^#   install .*the private repo's secret scan" "$ROOT/scripts/setup/setup.sh"

# --- the backups of the queue state and the stats db (request 51). Its A-numbers are 51's: named "backup A<n>"
# gh stub: logs its arguments; the release is the folder $GH_REL (missing: "release not found"), its files the assets.
# GH_FAIL_ON=<step> fails that step with two lines, GH_HANG_ON=<step> hangs it, deaf to TERM
# (view, create, upload-new: of a new-stats file, upload: of any other, list, delete-asset).
# Like the real gh, an upload with --clobber deletes the old asset first, also when it then fails or hangs.
# GH_PARTIAL=1: a failed upload leaves an empty asset; the list gives an empty one the state "starter".
export GH_LOG="$TMP/gh.log" GH_REL="$TMP/release"
cat > "$BIN/gh" <<'EOF2'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
[ "$1" = release ] && [ "$3" = state-backup ] || { echo "gh stub: unexpected: $*"; exit 1; }
step="$2"; [[ "$*" != *'--json assets --jq .assets[] | "\(.state) \(.name)"' ]] || step=list
[ "$step" != upload ] || [[ "${4##*/}" != new-stats-* ]] || step=upload-new
[[ "$step" != upload* ]] || [[ "$*" != *--clobber* ]] || rm -f "$GH_REL/${4##*/}"
[ "${GH_HANG_ON:-}" != "$step" ] || { echo $$ > "$GH_LOG.pid"; trap '' TERM; exec sleep 60; }
[ "${GH_FAIL_ON:-}" != "$step" ] || { [[ "${GH_PARTIAL:-}$step" != 1upload* ]] || : > "$GH_REL/${4##*/}"; echo "HTTP 500: made-up $step error" >&2; echo "second line" >&2; exit 1; }
[ "$step" = create ] || [ -d "$GH_REL" ] || { echo "release not found" >&2; exit 1; }
case "$step" in
  view) echo "title: State backup" ;;
  create) mkdir "$GH_REL" ;;
  upload|upload-new) [ ! -e "$GH_REL/${4##*/}" ] || { echo "asset exists"; exit 1; }
          cp "$4" "$GH_REL/" ;;
  list) for f in "$GH_REL"/*; do if [ -s "$f" ]; then echo "uploaded ${f##*/}"; else echo "starter ${f##*/}"; fi; done ;;
  delete-asset) [[ "$*" == *--yes* ]] || { echo "asks first"; exit 1; }; rm "$GH_REL/$4" ;;
esac
EOF2
chmod +x "$BIN/gh"
Q="$XDG_STATE_HOME/pr-queue"; CONF="$XDG_CONFIG_HOME/clauderaptor/insights.conf"; DB="$TMP/made up #1? %41.db"   # with characters that mean something in a URI
asset="stats-$today.db.gz"
# sql <db> <statement>...: runs them and prints the rows
sql() {
  python3 -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
for s in sys.argv[2:]:
    for row in c.execute(s): print(*row)
c.commit()' "$@"
}
# bk <name> [url]: a tasks repo with one change to sync, whose upstream has a github.com URL that git sends to the
# local bare remote; a queue state, a stats db with two rows and its settings file, and no release yet
bk() {
  local url="${2:-https://github.com/made-up/$1.git}"
  mk "$1"; echo changed > "$TMP/t/$1/a.txt"
  git -C "$TMP/t/$1" remote set-url origin "$url"
  git -C "$TMP/t/$1" config "url.$TMP/rem/$1.git.insteadOf" "$url"
  rm -rf "$Q" "$GH_REL" "$DB"; : > "$GH_LOG"
  mkdir -p "$Q/reviews" "$Q/briefs" "${CONF%/*}"
  echo '{"n": 1}' > "$Q/events.jsonl"; echo review > "$Q/reviews/r.md"; echo brief > "$Q/briefs/b.md"
  sql "$DB" "CREATE TABLE runs (n)" "INSERT INTO runs VALUES (1), (2)"
  printf 'echo "a settings file may print"\nstats_ingest=/nowhere/ingest.py\nstats_db="%s"\n' "$DB" > "$CONF"
}
# old <n> [days apart]: a release with <n> dated copies, the newest from yesterday
old() { local i; mkdir -p "$GH_REL"; for ((i = 1; i <= $1; i++)); do echo old > "$GH_REL/stats-$(date -d "$today -$((i * ${2:-1})) days" +%F).db.gz"; done; }
assets() { find "$GH_REL" -type f -printf '%f\n' | LC_ALL=C sort; }
dated() { assets | grep -cE '^stats-[0-9-]+\.db\.gz$'; }
in_remote() { git -C "$TMP/rem/$1.git" show "main:$2"; }
remote_files() { git -C "$TMP/rem/$1.git" ls-tree -r --name-only main; }
# unpack [asset]: today's file, or that one, as $TMP/got.db
unpack() { rm -f "$TMP/got.db"; gzip -dc "$GH_REL/${1:-$asset}" > "$TMP/got.db"; }
# holds <name> <asset> <n>: the asset is a good copy of the db whose newest row is <n>
holds() {
  assert "$1: $2 is there" test -s "$GH_REL/$2"
  unpack "$2"
  assert "$1: $2 is a good db" test "$(sql "$TMP/got.db" "PRAGMA integrity_check")" = ok
  assert "$1: $2 has row $3" test "$(sql "$TMP/got.db" "SELECT max(n) FROM runs")" = "$3"
}
new_files() { assets | grep '^new-'; }
# synced <name> <repo>: the tasks change is in the remote
synced() { assert "$1: tasks change pushed" test "$(in_remote "$2" a.txt)" = changed; }
good() { assert "$1: exit 0" test "$RC" = 0; assert "$1: no stderr" test -z "$ERR"; status_ok "$1"; }
# failed <name> <reason>: exit 1, and the reason as the one stderr line and in the status file
failed() {
  assert "$1: exit 1" test "$RC" = 1
  assert "$1: one stderr line" test "$(wc -l < "$TMP/err")" = 1
  assert_contains "$1: reason" "$ERR" "tasks-sync: $2"
  status_failed "$1"
}

# backup A1, A4, A5: the first run
bk k1; cp "$DB" "$TMP/before.db"
run "$S" "$TMP/t/k1"
good "backup A1"; synced "backup A1" k1
for f in events.jsonl reviews/r.md briefs/b.md; do
  assert "backup A1 $f equals its source" test "$(in_remote k1 "state/pr-queue/$f")" = "$(cat "$Q/$f")"
done
assert "backup A4 the release has only today's file" test "$(assets)" = "$asset"
unpack
assert "backup A4 integrity" test "$(sql "$TMP/got.db" "PRAGMA integrity_check")" = ok
assert "backup A4 rows" test "$(sql "$TMP/got.db" "SELECT n FROM runs" | tr '\n' ' ')" = "1 2 "
assert "backup A4 source unchanged" cmp "$TMP/before.db" "$DB"
assert_contains "backup A4 stdout" "$OUT" "tasks-sync: uploaded $asset to the release state-backup of made-up/k1"
assert "backup A5 missing: one create" test "$(grep -c '^release create state-backup --repo made-up/k1 ' "$GH_LOG")" = 1

# backup A3, A5, A6: the second run on the same day
echo '{"n": 2}' >> "$Q/events.jsonl"; rm "$Q/reviews/r.md"; sql "$DB" "INSERT INTO runs VALUES (3)"; : > "$GH_LOG"
run "$S" "$TMP/t/k1"
good "backup A3"
assert "backup A3 changed file updated" test "$(in_remote k1 state/pr-queue/events.jsonl)" = "$(cat "$Q/events.jsonl")"
assert "backup A3 deleted file kept" test "$(in_remote k1 state/pr-queue/reviews/r.md)" = review
assert "backup A5 existing: no create" test "$(grep -c 'release create' "$GH_LOG")" = 0
assert "backup A6 one file for today" test "$(assets)" = "$asset"
unpack
assert "backup A6 has the new row" test "$(sql "$TMP/got.db" "SELECT max(n) FROM runs")" = 3
assert "backup A6 --clobber" grep -qE "^release upload state-backup .*/$asset --clobber --repo made-up/k1$" "$GH_LOG"
assert "backup A6 a new-stats file first, without --clobber" \
  test "$(grep '^release upload' "$GH_LOG" | sed -E "s/ [^ ]*\/(new-stats-$today-)[0-9]+(\.db\.gz)/ \1N\2/; s/ [^ ]*\/stats-/ stats-/" | tr '\n' ';')" = \
  "release upload state-backup new-stats-$today-N.db.gz --repo made-up/k1;release upload state-backup $asset --clobber --repo made-up/k1;"

# backup A4: rows still in the write-ahead log of a program that has the db open are in the copy
bk k4
python3 -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1])
c.execute("PRAGMA journal_mode=WAL"); c.execute("INSERT INTO runs VALUES (9)"); c.commit()
open(sys.argv[2], "w").close(); time.sleep(60)' "$DB" "$TMP/wal.ready" & holder=$!
for _ in $(seq 100); do [ ! -e "$TMP/wal.ready" ] || break; sleep 0.1; done
assert "backup A4 WAL: the row is in the log" test -s "$DB-wal"
run "$S" "$TMP/t/k4"
kill "$holder"; wait "$holder" 2>/dev/null
good "backup A4 WAL"; unpack
assert "backup A4 WAL: row copied" test "$(sql "$TMP/got.db" "SELECT max(n) FROM runs")" = 9
rm -f "$DB"-*
# the same after a program that was killed: a db opened for writing would now be changed by the backup
bk k4b
python3 -c 'import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("PRAGMA journal_mode=WAL"); c.execute("INSERT INTO runs VALUES (9)"); c.commit(); os._exit(0)' "$DB"
assert "backup A4 killed writer: the row is in the log" test -s "$DB-wal"
cp "$DB" "$TMP/before.db"
run "$S" "$TMP/t/k4b"
good "backup A4 killed writer"; unpack
assert "backup A4 killed writer: row copied" test "$(sql "$TMP/got.db" "SELECT max(n) FROM runs")" = 9
assert "backup A4 killed writer: source unchanged" cmp "$TMP/before.db" "$DB"
rm -f "$DB"-*

# a relative stats_db is taken from the current folder, as in insights.sh
bk k4c; mkdir -p "$TMP/reldir"; mv "$DB" "$TMP/reldir/rel.db"; echo 'stats_db=rel.db' > "$CONF"
echo 'raise SystemExit("shadowed")' > "$TMP/reldir/gzip.py"   # a module of that folder isn't imported
here="$PWD"; cd "$TMP/reldir" || exit 1
run "$S" "$TMP/t/k4c"
cd "$here" || exit 1
good "backup A4 relative stats_db"; synced "backup A4 relative stats_db" k4c
assert "backup A4 relative stats_db: uploaded" test "$(assets)" = "$asset"
unpack
assert "backup A4 relative stats_db: rows" test "$(sql "$TMP/got.db" "SELECT n FROM runs" | tr '\n' ' ')" = "1 2 "

# backup A2: no lock files, and only the results of each repo's folder
bk k2; echo l > "$Q/run.lock"; echo l > "$Q/reviews/deep.lock"; echo loose > "$Q/repos.txt"
for r in r s; do
  mkdir -p "$Q/repos/$r/"{logs,queue,running,done,failed}
  for f in x.lock checkout results.log logs/f queue/f running/f done/f done/y.lock failed/f; do echo "$r $f" > "$Q/repos/$r/$f"; done
done
mkdir "$Q/repos/empty"
run "$S" "$TMP/t/k2"
good "backup A2"
assert "backup A2 exactly these files" test "$(remote_files k2 | grep ^state/ | tr '\n' ' ')" = "state/pr-queue/briefs/b.md \
state/pr-queue/events.jsonl state/pr-queue/repos.txt state/pr-queue/repos/r/done/f state/pr-queue/repos/r/failed/f \
state/pr-queue/repos/r/results.log state/pr-queue/repos/s/done/f state/pr-queue/repos/s/failed/f \
state/pr-queue/repos/s/results.log state/pr-queue/reviews/r.md "
assert "backup A2 content" test "$(in_remote k2 state/pr-queue/repos/s/results.log)" = "s results.log"

# backup A5: any other error of gh release view creates nothing
bk k5
GH_FAIL_ON=view run "$S" "$TMP/t/k5"
failed "backup A5 view error" "stats db backup failed: gh release view: HTTP 500: made-up view error second line"
synced "backup A5 view error" k5
assert "backup A5 view error: only the view" test "$(cat "$GH_LOG")" = "release view state-backup --repo made-up/k5"
GH_FAIL_ON=create run "$S" "$TMP/t/k5"
failed "backup A5 create error" "stats db backup failed: gh release create: HTTP 500: made-up create error second line"

# backup A7: the 7 newest stay
bk k7
for n in 6 7 8; do   # and today's: 7, 8, 9
  rm -rf "$GH_REL"; old "$n"; before="$(assets)"; : > "$GH_LOG"
  run "$S" "$TMP/t/k7"
  good "backup A7 $n old"
  assert "backup A7 $n old: $((n - 6)) deleted" test "$(grep -c 'delete-asset state-backup stats-' "$GH_LOG")" = "$((n - 6))"
  assert "backup A7 $n old: the 6 newest and today's stay" test "$(assets)" = "$(printf '%s\n' "$before" "$asset" | tail -n 7)"
done
rm -rf "$GH_REL"; old 9 21; before="$(assets)"
run "$S" "$TMP/t/k7"
good "backup A7 weeks apart"
assert "backup A7 weeks apart: 7 stay" test "$(assets)" = "$(printf '%s\n' "$before" "$asset" | tail -n 7)"

# backup A8: other files are not counted and stay
bk k8; old 6
others="notes.txt new-notes.txt new-stats-2020-01-01.db.gz my-new-stats-2020-01-01-1.db.gz stats-2020-01-01-1.db.gz stats-old.db.gz stats-2020-01-01.db.gz.txt my-stats-2020-01-01.db.gz stats-2020-01-01xdb.gz"
for f in $others; do echo other > "$GH_REL/$f"; done
run "$S" "$TMP/t/k8"
good "backup A8"
assert "backup A8 nothing deleted at 7" test "$(grep -c 'delete-asset state-backup stats-' "$GH_LOG")" = 0
old 9; run "$S" "$TMP/t/k8"
good "backup A8 with 9 old"
for f in $others; do assert "backup A8 $f stays" test -e "$GH_REL/$f"; rm -f "$GH_REL/$f"; done
assert "backup A8 7 copies stay" test "$(dated)" = 7

# backup A9, A11, A19: a failed upload deletes nothing, and leaves no temp files
mkdir -p "$TMP/tmpdir"
bk k9; old 9; before="$(assets)"
GH_FAIL_ON=upload-new run "$S" "$TMP/t/k9"
failed "backup A9 first upload" "stats db backup failed: gh release upload: HTTP 500: made-up upload-new error second line"
assert "backup A9 first upload: all 9 stay, nothing else" test "$(assets)" = "$before"
assert "backup A9 first upload: no second one" test "$(grep -c 'release upload' "$GH_LOG")" = 1
GH_FAIL_ON=upload TMPDIR="$TMP/tmpdir" run "$S" "$TMP/t/k9"
failed "backup A9" "stats db backup failed: gh release upload: HTTP 500: made-up upload error second line"
synced "backup A11 upload fails" k9
assert "backup A9 all 9 stay" test "$(assets | grep '^stats-')" = "$before"
assert "backup A9 no delete-asset" test "$(grep -c delete-asset "$GH_LOG")" = 0
assert "backup A19 failed upload: no temp files" test -z "$(ls -A "$TMP/tmpdir")"
GH_FAIL_ON=list run "$S" "$TMP/t/k9"
failed "backup A9 list fails" "stats db backup failed: gh release view: HTTP 500: made-up list error second line"
assert "backup A9 list fails: no delete-asset" test "$(grep -c delete-asset "$GH_LOG")" = 0
TMPDIR="$TMP/tmpdir" run "$S" "$TMP/t/k9"
good "backup A19"
assert "backup A19 the temp folder was in TMPDIR" grep -qF "release upload state-backup $TMP/tmpdir/" "$GH_LOG"
assert "backup A19 good run: no temp files" test -z "$(ls -A "$TMP/tmpdir")"
# killed while gh runs
rm -f "$GH_LOG.pid"
GH_HANG_ON=upload TASKS_SYNC_BACKUP_TIMEOUT=60 TMPDIR="$TMP/tmpdir" bash "$S" "$TMP/t/k9" >/dev/null 2>&1 & killed=$!
for _ in $(seq 300); do [ ! -s "$GH_LOG.pid" ] || break; sleep 0.1; done
assert "backup A19 killed run: it had a temp folder" test -n "$(ls -A "$TMP/tmpdir")"
kill -TERM "$killed"; wait "$killed" 2>/dev/null
assert "backup A19 killed run: no temp files" test -z "$(ls -A "$TMP/tmpdir")"
kill -KILL "$(cat "$GH_LOG.pid")"; rm -f "$GH_LOG.pid"
echo x > "$TMP/notdir"
TMPDIR="$TMP/notdir" run "$S" "$TMP/t/k9"
failed "backup no temp folder" "stats db backup failed: mktemp: "

# backup A9: a second run on a day never leaves the release without a good copy of that day
bk k9b; run "$S" "$TMP/t/k9b"; good "backup A9 same day"
sql "$DB" "INSERT INTO runs VALUES (3)"
GH_FAIL_ON=upload-new GH_PARTIAL=1 run "$S" "$TMP/t/k9b"
failed "backup A9 same day, first upload" "stats db backup failed: gh release upload: HTTP 500"
holds "backup A9 same day, first upload" "$asset" 2
rm "$GH_REL"/new-*
GH_FAIL_ON=upload run "$S" "$TMP/t/k9b"
failed "backup A9 same day, second upload" "stats db backup failed: gh release upload: HTTP 500: made-up upload error second line"
only="$(new_files)"
assert "backup A9 same day, second upload: only the new-stats file is left" test "$(assets)" = "$only"
holds "backup A9 same day, second upload" "$only" 3
# that file is now the day's only copy: no later failure touches it, and it doesn't make the next run fail
sql "$DB" "INSERT INTO runs VALUES (4)"
for step in upload-new upload list; do
  GH_FAIL_ON="$step" GH_PARTIAL=1 run "$S" "$TMP/t/k9b"
  failed "backup A9 only copy, $step fails" "stats db backup failed: gh release "
  holds "backup A9 only copy, $step fails" "$only" 3
done
run "$S" "$TMP/t/k9b"
good "backup A9 only copy, good run"
assert "backup A9 only copy, good run: today's file alone" test "$(assets)" = "$asset"
holds "backup A9 only copy, good run" "$asset" 4
# the new-stats file can't be removed: the day's file is good, and the next run removes both
sql "$DB" "INSERT INTO runs VALUES (5)"
GH_FAIL_ON=delete-asset run "$S" "$TMP/t/k9b"
left="$(new_files)"
failed "backup A9 removal fails" "stats db backup failed: gh release delete-asset $left: HTTP 500: made-up delete-asset error second line"
holds "backup A9 removal fails" "$asset" 5
holds "backup A9 removal fails" "$left" 5
run "$S" "$TMP/t/k9b"
good "backup A9 after a failed removal"
assert "backup A9 after a failed removal: today's file alone" test "$(assets)" = "$asset"
# stopped by the time limit during the second upload
sql "$DB" "INSERT INTO runs VALUES (6)"; rm -f "$GH_LOG.pid"
GH_HANG_ON=upload TASKS_SYNC_BACKUP_TIMEOUT=2 run "$S" "$TMP/t/k9b"
[ ! -s "$GH_LOG.pid" ] || kill -KILL "$(cat "$GH_LOG.pid")"
rm -f "$GH_LOG.pid"
failed "backup A9 second upload hangs" "stats db backup failed: timed out after 2 seconds"
assert "backup A9 second upload hangs: the old file is gone" test ! -e "$GH_REL/$asset"
holds "backup A9 second upload hangs" "$(new_files)" 6

# backup A7, A9: new-stats files of earlier days
day() { date -d "$today -$1 days" +%F; }
bk k9c; old 6 2   # with today's: 7 good days, the last 12 days ago
: > "$GH_REL/stats-$(day 1).db.gz"; : > "$GH_REL/stats-$(day 13).db.gz"   # empty: a failed upload
for n in 1 2 11 13; do echo new > "$GH_REL/new-stats-$(day $n)-1.db.gz"; done
want="$(assets | grep -vxF -e "stats-$(day 13).db.gz" -e "new-stats-$(day 2)-1.db.gz" -e "new-stats-$(day 13)-1.db.gz")"
run "$S" "$TMP/t/k9c"
good "backup A9 earlier days"
assert "backup A9 earlier days: only copies stay, the replaced and the too old go" \
  test "$(assets)" = "$(printf '%s\n' "$want" "$asset" | LC_ALL=C sort)"
# under 7 good days nothing is too old
bk k9d; old 5; echo new > "$GH_REL/new-stats-$(day 99)-1.db.gz"
run "$S" "$TMP/t/k9d"
good "backup A9 6 good days"
assert "backup A9 6 good days: the old only copy stays" test "$(new_files)" = "new-stats-$(day 99)-1.db.gz"

# backup A10: a damaged db is not uploaded
bk k10; echo "this is not a database, only a line of text" > "$DB"
run "$S" "$TMP/t/k10"
failed "backup A10 not SQLite" "stats db backup failed: file is not a database"
synced "backup A10 not SQLite" k10
: > "$DB"
run "$S" "$TMP/t/k10"
failed "backup A10 cut to 0 bytes" "stats db backup failed: the db is empty"
rm "$DB"
python3 -c 'import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("PRAGMA page_size=4096"); c.execute("CREATE TABLE t (a)")
c.executemany("INSERT INTO t VALUES (?)", [("x" * 500,)] * 500); c.commit(); c.close()
with open(sys.argv[1], "r+b") as f:
    f.seek(4096 * 10); f.write(b"\xff" * 4096 * 5)' "$DB"
run "$S" "$TMP/t/k10"
failed "backup A10 overwritten pages" "stats db backup failed: "
assert "backup A10 overwritten pages: found by the check" grep -qE 'failed: (integrity_check: |database disk image is malformed)' "$TMP/err"
# a db that can be copied, and only the check finds the damage
rm "$DB"; sql "$DB" "CREATE TABLE t (a CHECK (a > 0))" "PRAGMA ignore_check_constraints=ON" "INSERT INTO t VALUES (-1)"
run "$S" "$TMP/t/k10"
failed "backup A10 only the check finds it" "stats db backup failed: integrity_check: "
assert "backup A10 no upload" test "$(grep -c 'release upload' "$GH_LOG")" = 0

# backup A11: a failed delete, and no gh
bk k11; old 8
GH_FAIL_ON=delete-asset run "$S" "$TMP/t/k11"
gone="stats-$(date -d "$today -7 days" +%F).db.gz"
failed "backup A11 delete fails" "stats db backup failed: gh release delete-asset $gone: HTTP 500: made-up delete-asset error second line"
synced "backup A11 delete fails" k11
bk k11b
NOGH="$TMP/nogh"; mkdir -p "$NOGH"; cp "$BIN/gitleaks" "$NOGH/"
for c in bash env git grep sed date wc tr dirname readlink head cut mkdir cat tar timeout mktemp rm python3; do
  ln -sf "$(PATH="$OLDPATH" command -v $c)" "$NOGH/$c"
done
PATH="$NOGH" run "$S" "$TMP/t/k11b"
failed "backup A11 no gh" "stats db backup failed: gh not found"
assert "backup A11 no gh: whole line" test "$ERR" = "tasks-sync: stats db backup failed: gh not found"
synced "backup A11 no gh" k11b

# backup A12: an unreadable queue file
bk k12; chmod 000 "$Q/briefs/b.md"
run "$S" "$TMP/t/k12"
failed "backup A12" "queue state backup failed: tar: "
assert_contains "backup A12 names the file" "$ERR" "briefs/b.md: Cannot open: Permission denied"
synced "backup A12" k12
assert "backup A12 the db is uploaded" test "$(assets)" = "$asset"
assert "backup A12 the other queue files are there" test "$(in_remote k12 state/pr-queue/reviews/r.md)" = review
# the copy's folder can't be made
bk k12b; echo file > "$TMP/t/k12b/state"
run "$S" "$TMP/t/k12b"
failed "backup A12 state is a file" "queue state backup failed: mkdir: "
synced "backup A12 state is a file" k12b
# the copy can't be written
bk k12d; mkdir -p "$TMP/t/k12d/state/pr-queue/events.jsonl"; echo x > "$TMP/t/k12d/state/pr-queue/events.jsonl/x"
run "$S" "$TMP/t/k12d"
failed "backup A12 a folder in the copy's way" "queue state backup failed: tar: ./events.jsonl: Cannot open: File exists"
synced "backup A12 a folder in the copy's way" k12d
# the queue may be running: tar's exit 1 (a file changed while it was read) is no failure
bk k12c
# shellcheck disable=SC2016  # literal text on purpose
printf '#!/bin/bash\n%s "$@"; rc=$?\n[ "$1" != -c ] || exit 1\nexit $rc\n' "$(command -v tar)" > "$BIN/tar"; chmod +x "$BIN/tar"
run "$S" "$TMP/t/k12c"
rm "$BIN/tar"
good "backup A12 a file changed meanwhile"
assert "backup A12 a file changed meanwhile: copied" test "$(in_remote k12c state/pr-queue/reviews/r.md)" = review

# backup A13: several failures all show
bk k13; chmod 000 "$Q/briefs/b.md"
GH_FAIL_ON=upload run "$S" "$TMP/t/k13"
failed "backup A13 both steps" "queue state backup failed: tar: "
assert_contains "backup A13 both steps: joined" "$ERR" "Permission denied; stats db backup failed: gh release upload: HTTP 500"
bk k13b; printf '#!/bin/sh\nexit 1\n' > "$TMP/rem/k13b.git/hooks/pre-receive"; chmod +x "$TMP/rem/k13b.git/hooks/pre-receive"
GH_FAIL_ON=upload run "$S" "$TMP/t/k13b"
failed "backup A13 push refused" "push failed: "
assert_contains "backup A13 push refused: joined" "$ERR" "goes out on the next run; stats db backup failed: gh release upload: HTTP 500"

# backup A14: a hanging gh, a locked db
bk k14; SECONDS=0
GH_HANG_ON=upload TASKS_SYNC_BACKUP_TIMEOUT=2 TMPDIR="$TMP/tmpdir" run "$S" "$TMP/t/k14"
assert "backup A14 gh hangs: stopped in time" test "$SECONDS" -lt 30
failed "backup A14 gh hangs" "stats db backup failed: timed out after 2 seconds"
synced "backup A14 gh hangs" k14
[ ! -s "$GH_LOG.pid" ] || kill -KILL "$(cat "$GH_LOG.pid")"
assert "backup A14 gh hangs: no temp files" test -z "$(ls -A "$TMP/tmpdir")"
bk k14b
python3 -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1], isolation_level=None); c.execute("BEGIN EXCLUSIVE")
open(sys.argv[2], "w").close(); time.sleep(60)' "$DB" "$TMP/lock.ready" & holder=$!
for _ in $(seq 100); do [ ! -e "$TMP/lock.ready" ] || break; sleep 0.1; done
SECONDS=0
TASKS_SYNC_BACKUP_TIMEOUT=2 run "$S" "$TMP/t/k14b"
took="$SECONDS"; kill "$holder"; wait "$holder" 2>/dev/null
assert "backup A14 locked db: stopped in time" test "$took" -lt 30
failed "backup A14 locked db" "stats db backup failed: timed out after 2 seconds"
synced "backup A14 locked db" k14b
assert "backup A14 locked db: no gh call" test ! -s "$GH_LOG"
for v in 0 soon; do
  TASKS_SYNC_BACKUP_TIMEOUT="$v" run "$S" "$TMP/t/k14b"
  failed "backup A14 limit $v" "stats db backup failed: TASKS_SYNC_BACKUP_TIMEOUT must be a positive whole number, not '$v'"
done
printf '#!/bin/bash\necho "$*" > "%s"\nexec %s "$@"\n' "$TMP/timeout.log" "$(command -v timeout)" > "$BIN/timeout"; chmod +x "$BIN/timeout"
run "$S" "$TMP/t/k14b"
rm "$BIN/timeout"
assert_contains "backup A14 the default is 300 seconds" "start:$(cat "$TMP/timeout.log")" "start:300 bash -c"

# backup A15: a leak in the queue copy leaves only that copy out
bk k15; before="$(count "$TMP/t/k15")"
GL_LEAK_IN=state/pr-queue run "$S" "$TMP/t/k15"
failed "backup A15" "queue state backup failed: $LEAK"
synced "backup A15" k15
assert "backup A15 one commit" test "$(count "$TMP/t/k15")" = "$((before + 1))"
assert "backup A15 no queue copy in it" test -z "$(remote_files k15 | grep '^state/')"
assert_contains "backup A15 counts the rest" "$OUT" "tasks-sync: committed 1 file(s) as sync: $today"
# nothing else changed: no commit
GL_LEAK_IN=state/pr-queue run "$S" "$TMP/t/k15"
failed "backup A15 only the copy" "queue state backup failed: $LEAK"
assert_contains "backup A15 only the copy: nothing to commit" "$OUT" "tasks-sync: nothing to commit"
assert "backup A15 only the copy: no commit" test "$(count "$TMP/t/k15")" = "$((before + 1))"
# the copy can't be left out: nothing is committed
echo more > "$TMP/t/k15/b.txt"
printf '#!/bin/bash\n[[ " $* " != *" reset "* ]] || { echo "made-up reset error"; exit 1; }\nexec %s "$@"\n' "$(command -v git)" > "$BIN/git"; chmod +x "$BIN/git"
GL_LEAK_IN=state/pr-queue run "$S" "$TMP/t/k15"
rm "$BIN/git"
failed "backup A15 reset fails" "$LEAK; reset failed: made-up reset error"
assert "backup A15 reset fails: no commit" test "$(count "$TMP/t/k15")" = "$((before + 1))"
git -C "$TMP/t/k15" checkout -q HEAD -- b.txt
# a leak elsewhere, with the queue copy staged too: nothing is committed
echo again > "$TMP/t/k15/a.txt"
GL_LEAK_IN=a.txt run "$S" "$TMP/t/k15"
assert "backup A15 leak elsewhere: today's message" test "$ERR" = "tasks-sync: $LEAK"
assert "backup A15 leak elsewhere: exit 1" test "$RC" = 1
assert "backup A15 leak elsewhere: no commit" test "$(count "$TMP/t/k15")" = "$((before + 1))"
assert "backup A15 leak elsewhere: stays staged" test "$(git -C "$TMP/t/k15" diff --cached --name-only)" = a.txt
run "$S" "$TMP/t/k15"
good "backup A15 leak gone"
assert "backup A15 leak gone: the copy is committed" test "$(in_remote k15 state/pr-queue/reviews/r.md)" = review

# backup A16: a missing source is skipped
# skipped <name> <repo> <line>: a good run with that stdout line and no gh call
skipped() {
  run "$S" "$TMP/t/$2"
  good "$1"; synced "$1" "$2"
  assert "$1: stdout line" grep -qxF "tasks-sync: $3" "$TMP/out"
  assert "$1: no gh call" test ! -s "$GH_LOG"
}
bk k16a; rm "$CONF"
skipped "backup A16 no settings file" k16a "stats db not backed up: no settings file $CONF"
bk k16b; echo 'stats_ingest=x' > "$CONF"
stats_db="$DB" skipped "backup A16 no stats_db" k16b "stats db not backed up: no stats_db in $CONF"
bk k16c; rm "$DB"
skipped "backup A16 no db" k16c "stats db not backed up: no file $DB"
bk k16d https://git.example.com/made-up/k16d.git
skipped "backup A16 not github.com" k16d "stats db not backed up: the upstream remote origin is not on github.com"
bk k16e https://example.com/github.com/made-up/k16e.git
skipped "backup A16 github.com only in the path" k16e "stats db not backed up: the upstream remote origin is not on github.com"
bk k16f; rm -r "$Q" "$CONF"
skipped "backup A16 no queue folder" k16f "queue state not backed up: no folder $Q"
assert "backup A16 no queue folder: no copy" test ! -e "$TMP/t/k16f/state"
bk k16g; chmod 000 "$CONF"
run "$S" "$TMP/t/k16g"
chmod 644 "$CONF"
failed "backup A16 unreadable settings" "stats db backup failed: can't read $CONF"
bk k16h; mv "$CONF" "$TMP/other.conf"
INSIGHTS_CONFIG="$TMP/other.conf" run "$S" "$TMP/t/k16h"
good "backup A16 INSIGHTS_CONFIG"
assert "backup A16 INSIGHTS_CONFIG: uploaded" test "$(assets)" = "$asset"

# without the XDG variables, as under the timer, both sources are found in their default folders
bk k16i; mkdir -p "$HOME/.local/state" "$HOME/.config/clauderaptor"
mv "$Q" "$HOME/.local/state/pr-queue"; mv "$CONF" "$HOME/.config/clauderaptor/insights.conf"
env -u XDG_STATE_HOME -u XDG_CONFIG_HOME bash "$S" "$TMP/t/k16i" > "$TMP/out" 2> "$TMP/err"; RC=$?
assert "backup A16 default folders: exit 0" test "$RC" = 0
assert "backup A16 default folders: no stderr" test ! -s "$TMP/err"
assert "backup A16 default folders: queue state in the commit" test "$(in_remote k16i state/pr-queue/reviews/r.md)" = review
assert "backup A16 default folders: uploaded" test "$(assets)" = "$asset"
rm -r "$HOME/.local/state/pr-queue" "$HOME/.config/clauderaptor"

# backup A17: the upstream remote's URL names the repo
i=0
for url in https://github.com/own-er/re.po.git https://github.com/own-er/re.po https://github.com/own-er/re.po/ git@github.com:own-er/re.po.git \
           ssh://git@github.com/own-er/re.po.git https://made-up-token@github.com/own-er/re.po.git; do
  i=$((i + 1)); bk "k17$i" "$url"; old 7
  run "$S" "$TMP/t/k17$i"
  good "backup A17 $url"
  assert "backup A17 $url: view, uploads, list, deletes" test "$(cut -d' ' -f2 "$GH_LOG" | tr '\n' ' ')" = "view upload upload view delete-asset delete-asset "
  assert "backup A17 $url: --repo in every call" test "$(grep -cE -- '--repo own-er/re\.po( |$)' "$GH_LOG")" = 6
  assert_not_contains "backup A17 $url: no token in stdout" "$OUT" made-up-token
done
bk k17s; git init -q --bare -b main "$TMP/rem/second.git"
git -C "$TMP/t/k17s" remote add backup git@github.com:made-up/second.git
git -C "$TMP/t/k17s" config "url.$TMP/rem/second.git.insteadOf" git@github.com:made-up/second.git
git -C "$TMP/t/k17s" push -q -u backup main 2>/dev/null
run "$S" "$TMP/t/k17s"
good "backup A17 second remote"
assert "backup A17 second remote: all calls name it" test "$(grep -c -- '--repo made-up/second' "$GH_LOG")" = "$(wc -l < "$GH_LOG")"
assert "backup A17 second remote: uploaded" grep -q '^release upload' "$GH_LOG"

# backup A18: a refused folder gets no backup
bk k18; git -C "$TMP/t/k18" checkout -q -b feature
run "$S" "$TMP/t/k18"
failed "backup A18" "feature has no upstream"
assert "backup A18 no state folder" test ! -e "$TMP/t/k18/state"
assert "backup A18 no gh call" test ! -s "$GH_LOG"
rm -rf "$Q" "$CONF"

# backup A20: --help and the README
run "$S" --help
for pat in state/pr-queue state-backup TASKS_SYNC_BACKUP_TIMEOUT; do assert_contains "backup A20 help: $pat" "$OUT" "$pat"; done
for pat in state/pr-queue state-backup TASKS_SYNC_BACKUP_TIMEOUT 'queue state backup failed: <error>' \
           'stats db backup failed: <error>' 'gh release download state-backup' \
           "--pattern 'new-stats-<date>-<time>.db.gz'" "may be the day's only good copy"; do
  assert_contains "backup A20 README section: $pat" "$section" "$pat"
done
assert_not_contains "backup A20 README: the run may use the network" "$section" "the network wasn't touched"

# --- A17: the README documents it
for pat in '### Back up tasks/ and kb/ to a private repo' 'tasks-sync.sh --install' 'tasks-sync.sh --uninstall' 'gh repo create' \
           'list-timers clauderaptor-tasks-sync' 'journalctl --user -u clauderaptor-tasks-sync' 'has no upstream' \
           'ln -s private/tasks tasks' 'ln -s private/kb kb' "defaults to the \`private/\`" \
           "If the timer was installed before the move, run \`scripts/tasks-sync.sh --install\` again" \
           'sync-status' 'tasks sync failed' 'tasks sync stale' 'SessionStart'; do
  assert "A17 README has: $pat" grep -qF -e "$pat" "$ROOT/README.md"
done
# Step 1 of the setup: the secret scan is on before the first commit, and the commit is there before the push
# shellcheck disable=SC2016  # literal text on purpose
step1="$(sed -n '/^1\. Make `private\/`/,/^2\. /p' "$ROOT/README.md" | grep -E '^ {7}' | sed 's/^ *//')"
order="$(grep -oE '^git -C private init|^scripts/setup/install\.sh$|git -C private commit|^gh repo create .*--push$' <<<"$step1" | cut -d' ' -f1-4 | paste -sd,)"
assert "README setup order: init, scan on, commit, push" \
  test "$order" = "git -C private init,scripts/setup/install.sh,git -C private commit,gh repo create <you>/<name>"
# shellcheck disable=SC2016  # literal text on purpose
assert_not_contains "README: no git init as the fix for a checkout or a clone" "$section" '`git -C <dir> init`'
assert "A19 old not-shown note is gone" bash -c "! grep -qF \"isn't shown anywhere else yet\" '$ROOT/README.md'"
assert "A19 Settings bullet mentions SessionStart" bash -c "grep '^- Settings:' '$ROOT/README.md' | grep -qF SessionStart"
assert "A17 tasks bullet links to the subsection" grep -q 'Clone repos you work on.*(#back-up-tasks-and-kb-to-a-private-repo)' "$ROOT/README.md"

finish
