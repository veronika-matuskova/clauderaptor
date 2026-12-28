# shellcheck shell=bash
# Tests for check-repos.sh using local bare remotes (no network) and a stub gh.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

W="$TMP/ws"; mkdir -p "$W/repos" "$W/scripts/setup"
cp "$ROOT/scripts/setup/check-repos.sh" "$W/scripts/setup/"
run() { bash "$W/scripts/setup/check-repos.sh" </dev/null; }

# Remote with one commit; make a clone per scenario
git init -q --bare -b main "$TMP/remote.git"
git clone -q "$TMP/remote.git" "$TMP/seed" 2>/dev/null
git -C "$TMP/seed" commit -q --allow-empty -m init && git -C "$TMP/seed" push -q origin main
clone() { git clone -q "$TMP/remote.git" "$W/repos/$1"; }

clone clean
clone ahead;    git -C "$W/repos/ahead" commit -q --allow-empty -m local
clone dirty;    echo x > "$W/repos/dirty/file.txt"
clone behind
clone diverged; git -C "$W/repos/diverged" commit -q --allow-empty -m local
clone nobranch; git -C "$W/repos/nobranch" checkout -q -b feature
clone other;    git -C "$W/repos/other" branch -q wip
mkdir "$W/repos/notgit"
# Advance the remote so 'behind' and 'diverged' are behind it (they fetch it)
git -C "$TMP/seed" commit -q --allow-empty -m remote && git -C "$TMP/seed" push -q origin main
git -C "$W/repos/clean" pull -q --ff-only
git -C "$W/repos/ahead" pull -q --rebase
git -C "$W/repos/dirty" pull -q --ff-only
git -C "$W/repos/other" pull -q --ff-only

out="$(run)"
assert_contains "clean repo"        "$out" "branch main: clean, up to date with origin/main"
assert_contains "ahead -> push"     "$out" "1 commit(s) ahead of origin/main"
assert_contains "ahead suggestion"  "$out" "cd repos/ahead && git push"
assert_contains "behind -> pull"    "$out" "1 commit(s) behind origin/main"
assert_contains "behind suggestion" "$out" "cd repos/behind && git pull --ff-only"
assert_contains "diverged"          "$out" "diverged (1 ahead, 1 behind origin/main)"
assert_contains "dirty count"       "$out" "branch main: 1 uncommitted change(s)"
assert_contains "dirty file listed" "$out" "file.txt"
assert_contains "no upstream"       "$out" "cd repos/nobranch && git push -u origin HEAD"
assert_contains "other branch"      "$out" "other branch wip: not pushed (no upstream)"
assert_contains "non-git skipped"   "$out" "not a git repo, skipping"
assert "never pushes by itself" test "$(git -C "$TMP/remote.git" rev-list --count main)" = 2

# A current branch with no counts to show (upstream deleted on the remote, detached HEAD, no upstream) still gets
# the uncommitted changes and the other branches. Each clone has an unpushed branch 'wip'.
for r in gone detached noup; do clone "$r"; git -C "$W/repos/$r" branch -q wip; echo x > "$W/repos/$r/file.txt"; done
git -C "$W/repos/gone" checkout -q -b topic
git -C "$W/repos/gone" commit -q --allow-empty -m topic
git -C "$W/repos/gone" push -q -u origin topic
git -C "$TMP/remote.git" branch -q -D topic   # as after a merged PR; the script's fetch --prune sees it
git -C "$W/repos/detached" checkout -q --detach
git -C "$W/repos/noup" checkout -q -b topic
# Another branch one commit ahead of its upstream
clone sidework; git -C "$W/repos/sidework" checkout -q -b side
git -C "$W/repos/sidework" push -q -u origin side
git -C "$W/repos/sidework" commit -q --allow-empty -m local
git -C "$W/repos/sidework" checkout -q main
# A remote that is gone, so the fetch fails
clone nofetch; git -C "$W/repos/nofetch" remote set-url origin "$TMP/missing.git"

# More changed files than the list shows
clone many; for i in 01 02 03 04 05 06 07 08 09 10 11; do echo x > "$W/repos/many/f$i"; done

out="$(run 2>"$TMP/err")"
err="$(cat "$TMP/err")"
# block <repo>: that repo's lines of $out
block() { awk -v h="== $1" '/^== / { on = ($0 == h) } on' <<<"$out"; }
gone="$(block gone)"
many="$(block many)"
assert_contains "long list: counts all"        "$many" "branch main: 11 uncommitted change(s)"
assert_contains "long list: 10th file listed"  "$many" "?? f10"
assert_not_contains "long list: 11th file cut" "$many" "?? f11"
cleanb="$(block clean)"
assert_not_contains "no changes: no count"         "$cleanb" "uncommitted change"
assert_not_contains "no changes: no commit advice" "$cleanb" "commit or stash"
assert_not_contains "gone upstream: current branch not listed as another" "$(block gone)" "other branch topic"
assert_not_contains "no upstream: current branch not listed as another"   "$(block noup)" "other branch topic"
dirtyb="$(block dirty)"
assert_contains "dirty in sync: says so" "$dirtyb" "branch main: in sync with origin/main (apart from local changes)"
assert_not_contains "dirty in sync: not clean" "$dirtyb" "clean, up to date"
assert_contains "dirty in sync: commit advice" "$dirtyb" "   -> commit or stash them: cd repos/dirty && git add -p && git commit"
assert_contains "gone upstream: says so" "$gone" "   branch topic: its upstream origin/topic is gone (deleted on the remote)"
assert_contains "gone upstream: advice"  "$gone" "   -> if it was merged, switch to another branch; if not, publish it again: cd repos/gone && git push -u origin HEAD"
assert_contains "gone upstream: changes" "$gone" "branch topic: 1 uncommitted change(s)"
assert_contains "gone upstream: file"    "$gone" "?? file.txt"
assert_contains "gone upstream: other branch" "$gone" "other branch wip: not pushed (no upstream)"
assert_not_contains "gone upstream: no pull advice" "$gone" "git pull"
assert_not_contains "gone upstream: no diverged"    "$gone" "diverged"
assert "gone upstream: the publish advice is the only push" test "$(grep -c 'git push' <<<"$gone")" = 1
detached="$(block detached)"
assert_contains "detached: sha" "$detached" "detached HEAD at $(git -C "$W/repos/detached" rev-parse --short HEAD)"
assert_contains "detached: changes"      "$detached" "   1 uncommitted change(s)"
assert_contains "detached: file"         "$detached" "?? file.txt"
assert_contains "detached: other branch" "$detached" "other branch wip: not pushed (no upstream)"
assert_not_contains "detached: an in-sync branch is not listed" "$detached" "other branch main"
assert_not_contains "detached: no commit advice" "$detached" "commit or stash"
assert "detached: no branch status line" test "$(grep -c '^   branch ' <<<"$detached")" = 0
noup="$(block noup)"
assert_contains "no upstream: says so"      "$noup" "branch topic has no upstream"
assert_contains "no upstream: advice"       "$noup" "cd repos/noup && git push -u origin HEAD"
assert_contains "no upstream: changes"      "$noup" "branch topic: 1 uncommitted change(s)"
assert_contains "no upstream: other branch" "$noup" "other branch wip: not pushed (no upstream)"
assert_not_contains "no upstream: no sync status" "$noup" "in sync with"
assert_not_contains "stderr: no integer errors" "$err" "integer expected"
assert_not_contains "stderr: no fatal"          "$err" "fatal"
assert_contains "other branch ahead" "$(block sidework)" "other branch side: [ahead 1] vs origin/side"
assert_contains "fetch failure"      "$(block nofetch)" "(fetch failed; remote info may be stale)"

# A branch whose upstream has another name (its base), and worktrees. A second workspace and remote.
B="$TMP/base"; mkdir -p "$B/ws/repos" "$B/ws/scripts/setup" "$B/out" "$B/bin"
cp "$ROOT/scripts/setup/check-repos.sh" "$B/ws/scripts/setup/"
R="$B/ws/repos"
git init -q --bare -b main "$B/remote.git"
git clone -q "$B/remote.git" "$B/seed" 2>/dev/null
git -C "$B/seed" commit -q --allow-empty -m init
git -C "$B/seed" push -q origin main main:develop
bclone() { git clone -q "$B/remote.git" "$1"; }
commit() { git -C "$1" commit -q --allow-empty -m "${2:-local}"; }

# Normal clones on a branch that tracks a base
for r in b-ahead b-behind b-diverged b-develop b-equal b-equaldirty b-local b-gone; do bclone "$R/$r"; done
for r in b-ahead b-diverged b-equal b-equaldirty b-behind; do git -C "$R/$r" checkout -q -b feat/1-x --track origin/main; done
git -C "$R/b-develop" checkout -q -b feat/1-x --track origin/develop
git -C "$R/b-local" checkout -q -b feat/1-x --track main
commit "$R/b-local"
git -C "$R/b-gone" push -q origin main:oldbase
git -C "$R/b-gone" checkout -q -b feat/1-x --track origin/oldbase
git -C "$B/remote.git" branch -q -D oldbase

# app: main clone in repos/, with worktrees in and outside it. 'a-wt' is printed before the main clone.
bclone "$R/app"
git -C "$R/app" branch -q wip
git -C "$R/app" branch -q feat/2        # part of the name of a branch with its own block
git -C "$R/app" branch -q 2-a           # the end of that name
git -C "$R/app" worktree add -q -b feat/2-a "$R/a-wt" origin/main 2>/dev/null
git -C "$R/app" worktree add -q -b feat/3-noup --no-track "$R/app-noup" origin/main 2>/dev/null
git -C "$R/app" worktree add -q --detach "$R/app-det" 2>/dev/null
git -C "$R/app" worktree add -q -b feat/4-away --no-track "$B/out/away" origin/main 2>/dev/null
git -C "$R/app" worktree add -q -b pushed "$R/app-pushed" --no-track origin/main 2>/dev/null
git -C "$R/app-pushed" push -q -u origin pushed
commit "$R/app-pushed"
commit "$R/a-wt"
echo x > "$R/app-noup/file.txt"

# lib and tool: the main clone is outside repos/. tool's first worktree is detached.
for r in lib tool; do
  bclone "$B/out/$r"
  commit "$B/out/$r"
  git -C "$B/out/$r" branch -q "$r-wip"
done
git -C "$B/out/lib" worktree add -q -b lib-one --no-track "$R/lib-a" origin/main 2>/dev/null
git -C "$B/out/lib" worktree add -q -b lib-two --no-track "$R/lib-b" origin/main 2>/dev/null
git -C "$B/out/tool" worktree add -q --detach "$R/tool-a" 2>/dev/null
git -C "$B/out/tool" worktree add -q -b tool-two --no-track "$R/tool-b" origin/main 2>/dev/null

# dead: its remote is gone
bclone "$R/dead"
git -C "$R/dead" worktree add -q -b dead-one "$R/dead-wt" origin/main 2>/dev/null
git -C "$R/dead" branch -q dead-wip
git -C "$R/dead" remote set-url origin "$B/missing.git"

# The remote moves on after all clones: only a fetch shows it
commit "$B/seed" remote && git -C "$B/seed" push -q origin main
commit "$R/b-diverged"
for i in 1 2; do commit "$R/b-ahead"; done
git -C "$R/b-ahead" fetch -q && git -C "$R/b-ahead" rebase -q origin/main
git -C "$R/b-develop" commit -q --allow-empty -m local
git -C "$R/b-equal" fetch -q && git -C "$R/b-equal" merge -q --ff-only origin/main
git -C "$R/b-equaldirty" fetch -q && git -C "$R/b-equaldirty" merge -q --ff-only origin/main
echo x > "$R/b-equaldirty/file.txt"

# Pushed under its own name without -u, as the PR queue pushes: the upstream stays the base
for r in b-pushed b-part b-fork b-localpushed b-localfork b-forksame b-suffix \
  b-full b-partmany b-both b-onlybehind b-localfirst b-locallast b-forkpart; do bclone "$R/$r"; done
git -C "$R/b-pushed" checkout -q -b feat/5-own --track origin/main
commit "$R/b-pushed"
git -C "$R/b-pushed" push -q origin HEAD:refs/heads/feat/5-own
commit "$R/b-pushed"
# Pushed in full
git -C "$R/b-full" checkout -q -b feat/12-full --track origin/main
commit "$R/b-full"
git -C "$R/b-full" push -q origin HEAD:refs/heads/feat/12-full
# More than one commit after the push
git -C "$R/b-partmany" checkout -q -b feat/13-many --track origin/main
commit "$R/b-partmany"
git -C "$R/b-partmany" push -q origin HEAD:refs/heads/feat/13-many
for i in 1 2 3; do commit "$R/b-partmany"; done
# Ahead and behind at once, partly pushed
git -C "$R/b-both" checkout -q -b feat/14-both HEAD~1
git -C "$R/b-both" branch -q -u origin/main
commit "$R/b-both"
git -C "$R/b-both" push -q origin HEAD:refs/heads/feat/14-both
commit "$R/b-both"
# Only behind its base, with a ref of its own name that lacks the last commit of HEAD
commit "$R/b-onlybehind"
git -C "$R/b-onlybehind" push -q origin HEAD:refs/heads/next
git -C "$R/b-onlybehind" reset -q --hard HEAD~1
git -C "$R/b-onlybehind" checkout -q -b feat/15-behind
git -C "$R/b-onlybehind" branch -q -u origin/next
git -C "$R/b-onlybehind" push -q origin HEAD~1:refs/heads/feat/15-behind
# Pushed branches whose names only contain this one's
git -C "$R/b-part" checkout -q -b feat/6 --track origin/main
commit "$R/b-part"
git -C "$R/b-part" push -q origin HEAD:refs/heads/feat/6-x HEAD:refs/heads/old/feat/6
# A second remote: it counts only when the upstream is a local branch. Its name sorts after origin.
for r in b-fork b-localfork b-localpushed b-forksame b-localfirst b-locallast b-forkpart; do
  git init -q --bare -b main "$B/$r.git"
  git -C "$R/$r" remote add zfork "$B/$r.git"
done
git -C "$R/b-fork" checkout -q -b feat/7-fork --track origin/main
git -C "$R/b-localfork" checkout -q -b feat/8-fork --track main
git -C "$R/b-localpushed" checkout -q -b feat/9-own --track main
for r in b-fork b-localfork b-localpushed; do commit "$R/$r"; done
git -C "$R/b-fork" push -q zfork HEAD:refs/heads/feat/7-fork
git -C "$R/b-localfork" push -q zfork HEAD:refs/heads/feat/8-fork
git -C "$R/b-localpushed" push -q origin HEAD:refs/heads/feat/9-own
# A local upstream and the name on both remotes: one is up to date, the other a commit short.
# b-localfirst: origin (first by name) is up to date; b-locallast: zfork is.
# Each has its own branch name: both clones share origin.
for r in b-localfirst:feat/16-two:origin:zfork b-locallast:feat/18-two:zfork:origin; do
  IFS=: read -r dir branch full short <<<"$r"
  git -C "$R/$dir" checkout -q -b "$branch" --track main
  commit "$R/$dir"
  git -C "$R/$dir" push -q "$short" "HEAD:refs/heads/$branch"
  commit "$R/$dir"
  git -C "$R/$dir" push -q "$full" "HEAD:refs/heads/$branch"
done
# A remote upstream: only its remote counts, though the other one is up to date
git -C "$R/b-forkpart" checkout -q -b feat/17-fork --track origin/main
commit "$R/b-forkpart"
git -C "$R/b-forkpart" push -q origin HEAD:refs/heads/feat/17-fork
commit "$R/b-forkpart"
git -C "$R/b-forkpart" push -q zfork HEAD:refs/heads/feat/17-fork
# The same name on the second remote: not a base, so it keeps its advice
git -C "$R/b-forksame" checkout -q -b feat/10-same
git -C "$R/b-forksame" push -q -u zfork feat/10-same
commit "$R/b-forksame"

# A base whose name ends in the branch's name
git -C "$R/b-suffix" push -q origin main:feat/11-x
git -C "$R/b-suffix" checkout -q -b 11-x --track origin/feat/11-x
commit "$R/b-suffix"

# A git that records each fetch
cat > "$B/bin/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = fetch ] && echo "\$*" >> "$B/fetch.log"; done
exec "$(command -v git)" "\$@"
EOF
chmod +x "$B/bin/git"
out="$(PATH="$B/bin:$PATH" bash "$B/ws/scripts/setup/check-repos.sh" </dev/null 2>"$B/err")"
err="$(cat "$B/err")"

base="(its base; not pushed under its own name)"
# base_block <name> <repo> <line>: that whole line is there, with no push or pull advice
base_block() {
  local b; b="$(block "$2")"
  if grep -qxF -- "$3" <<<"$b"; then pass "$1"; else fail "$1"; echo "       expected the line: $3"; echo "$b"; fi
  assert_not_contains "$1: no push advice" "$b" "git push"
  assert_not_contains "$1: no pull advice" "$b" "git pull"
}
base_block "base: ahead"    b-ahead    "   branch feat/1-x: 2 commit(s) ahead of origin/main $base"
base_block "base: behind"   b-behind   "   branch feat/1-x: 1 commit(s) behind origin/main $base"
base_block "base: diverged" b-diverged "   branch feat/1-x: 1 ahead, 1 behind origin/main $base"
base_block "base: not main" b-develop  "   branch feat/1-x: 1 commit(s) ahead of origin/develop $base"
base_block "base: a local branch" b-local "   branch feat/1-x: 1 commit(s) ahead of main $base"
base_block "base: pushed without -u, counts stay on the base" b-pushed \
  "   branch feat/5-own: 2 commit(s) ahead of origin/main (its base; 1 commit(s) not pushed under its own name)"
base_block "base: fully pushed" b-full "   branch feat/12-full: 1 commit(s) ahead of origin/main (its base)"
base_block "base: several commits after the push" b-partmany \
  "   branch feat/13-many: 4 commit(s) ahead of origin/main (its base; 3 commit(s) not pushed under its own name)"
base_block "base: ahead and behind, partly pushed" b-both \
  "   branch feat/14-both: 2 ahead, 1 behind origin/main (its base; 1 commit(s) not pushed under its own name)"
base_block "base: only behind, ref lacks HEAD" b-onlybehind \
  "   branch feat/15-behind: 1 commit(s) behind origin/next (its base)"
base_block "base: a local branch, up to date on the first remote" b-localfirst \
  "   branch feat/16-two: 2 commit(s) ahead of main (its base)"
base_block "base: a local branch, up to date on the last remote" b-locallast \
  "   branch feat/18-two: 2 commit(s) ahead of main (its base)"
base_block "base: only the upstream's remote is counted" b-forkpart \
  "   branch feat/17-fork: 2 commit(s) ahead of origin/main (its base; 1 commit(s) not pushed under its own name)"
base_block "base: only part of a pushed name" b-part "   branch feat/6: 1 commit(s) ahead of origin/main $base"
base_block "base: pushed to another remote than the upstream's" b-fork \
  "   branch feat/7-fork: 1 commit(s) ahead of origin/main $base"
base_block "base: its name ends in the branch's" b-suffix "   branch 11-x: 1 commit(s) ahead of origin/feat/11-x $base"
base_block "base: a local branch, pushed to origin" b-localpushed \
  "   branch feat/9-own: 1 commit(s) ahead of main (its base)"
base_block "base: a local branch, pushed to any remote" b-localfork \
  "   branch feat/8-fork: 1 commit(s) ahead of main (its base)"
forksame="$(block b-forksame)"
assert_contains "same name on another remote: ahead" "$forksame" "branch feat/10-same: 1 commit(s) ahead of zfork/feat/10-same"
assert_contains "same name on another remote: push advice" "$forksame" "-> push: cd repos/b-forksame && git push"
assert_not_contains "same name on another remote: no base note" "$forksame" "its base"
assert_contains "base: equal" "$(block b-equal)" "branch feat/1-x: clean, up to date with origin/main"
assert_not_contains "base: equal has no base note" "$(block b-equal)" "its base"
assert_contains "base: equal, dirty" "$(block b-equaldirty)" "branch feat/1-x: in sync with origin/main (apart from local changes)"
assert_not_contains "base: equal and dirty has no base note" "$(block b-equaldirty)" "its base"
assert_contains "base: gone comes first" "$(block b-gone)" "branch feat/1-x: its upstream origin/oldbase is gone (deleted on the remote)"
assert_not_contains "base: gone has no base note" "$(block b-gone)" "its base"

base_block "worktree on a base" a-wt "   branch feat/2-a: 1 ahead, 1 behind origin/main $base"
assert_contains "worktree, same name: push advice" "$(block app-pushed)" "-> push: cd repos/app-pushed && git push"
noup="$(block app-noup)"
assert_contains "worktree, no upstream: says so" "$noup" "   branch feat/3-noup has no upstream"
assert_not_contains "worktree, no upstream: no publish advice" "$noup" "publish"
assert_not_contains "worktree, no upstream: no push" "$noup" "git push"
assert_contains "worktree: its changes" "$noup" "branch feat/3-noup: 1 uncommitted change(s)"
assert_contains "worktree: detached" "$(block app-det)" "detached HEAD at "
for w in a-wt app-noup app-det app-pushed lib-b tool-b dead-wt; do
  assert_not_contains "$w: no other branches" "$(block "$w")" "other branch"
done
app="$(block app)"
assert_contains "main clone: lists a branch"                  "$app" "other branch wip: not pushed (no upstream)"
assert_contains "main clone: lists a part of a held name"     "$app" "other branch feat/2: not pushed (no upstream)"
assert_contains "main clone: lists the end of a held name"    "$app" "other branch 2-a: not pushed (no upstream)"
assert_contains "main clone: lists a worktree outside repos/" "$app" "other branch feat/4-away: not pushed (no upstream)"
for b in feat/2-a feat/3-noup pushed; do
  assert_not_contains "main clone: $b has its own block" "$app" "other branch $b:"
done
liba="$(block lib-a)"
assert_contains "no main clone: first worktree lists"   "$liba" "other branch lib-wip: not pushed (no upstream)"
assert_contains "no main clone: the outside clone's branch" "$liba" "other branch main: [ahead 1, behind 1] vs origin/main"
assert_not_contains "no main clone: not the second worktree's branch" "$liba" "other branch lib-two"
assert_not_contains "no main clone: not its own branch"              "$liba" "other branch lib-one"
toola="$(block tool-a)"
assert_contains "detached first worktree lists" "$toola" "other branch tool-wip: not pushed (no upstream)"
assert_not_contains "detached first worktree: not the second's branch" "$toola" "other branch tool-two"
# 22 normal clones, and app, lib, tool, dead
assert "one fetch per repo" test "$(wc -l < "$B/fetch.log")" = 26
for w in dead dead-wt; do
  assert_contains "$w: fetch failure noted" "$(block "$w")" "(fetch failed; remote info may be stale)"
done
assert "only those two note a failure" test "$(grep -c 'fetch failed' <<<"$out")" = 2
assert_not_contains "worktrees: no integer errors" "$err" "integer expected"
assert_not_contains "worktrees: no fatal"          "$err" "fatal"

# Folders that aren't the top of their own checkout, in a workspace that is itself inside a git repo
P="$TMP/plain"
git clone -q "$TMP/remote.git" "$P" 2>/dev/null
git -C "$P" checkout -q -b outer-work
git -C "$P" branch -q outer-wip
mkdir -p "$P/repos/a-plain" "$P/repos/b-emptygit/.git" "$P/repos/c-badgit" "$P/scripts/setup"
: > "$P/repos/c-badgit/.git"
cp "$ROOT/scripts/setup/check-repos.sh" "$P/scripts/setup/"
git clone -q "$TMP/remote.git" "$TMP/linked"
git -C "$TMP/linked" commit -q --allow-empty -m local
ln -s "$TMP/linked" "$P/repos/d-link"
git clone -q --bare "$TMP/remote.git" "$P/repos/e-bare"
prun() {
  : > "$B/fetch.log"
  out="$(PATH="$B/bin:$PATH" bash "$P/scripts/setup/check-repos.sh" </dev/null 2>"$TMP/plain.err")"
  err="$(cat "$TMP/plain.err")"
}
prun
for d in a-plain b-emptygit c-badgit e-bare; do
  assert "$d: only skipped" test "$(block "$d")" = "== $d"$'\n'"   not a git repo, skipping"
done
assert "plain folders: only the symlinked repo is fetched" test "$(wc -l < "$B/fetch.log")" = 1
assert_contains "plain folders: that fetch is the symlinked repo's" "$(cat "$B/fetch.log")" "/repos/d-link fetch"
assert_contains "symlinked repo: status" "$(block d-link)" "branch main: 1 commit(s) ahead of origin/main"
assert_contains "symlinked repo: advice" "$(block d-link)" "-> push: cd repos/d-link && git push"
assert "plain folders: nothing on stderr" test -z "$err"
# A real worktree of the outer repo: it still lists the outer clone's branches, also the checked-out one
git -C "$P" worktree add -q -b wt-branch --no-track "$P/repos/f-wt" origin/main 2>/dev/null
prun
fwt="$(block f-wt)"
assert_contains "outer worktree: has its own block" "$fwt" "branch wt-branch has no upstream"
assert_contains "outer worktree: lists the outer clone's branch" "$fwt" "other branch outer-work: not pushed (no upstream)"
assert_contains "outer worktree: lists another branch" "$fwt" "other branch outer-wip: not pushed (no upstream)"
assert "outer worktree: the plain folder stays skipped" test "$(block a-plain)" = "== a-plain"$'\n'"   not a git repo, skipping"
assert "outer worktree: one fetch for it, one for the symlinked repo" test "$(wc -l < "$B/fetch.log")" = 2
assert "outer worktree: nothing on stderr" test -z "$err"

# A tag with the branch's name. A third workspace and remote.
G="$TMP/tags"; mkdir -p "$G/ws/repos" "$G/ws/scripts/setup"
cp "$ROOT/scripts/setup/check-repos.sh" "$G/ws/scripts/setup/"
R="$G/ws/repos"
git init -q --bare -b main "$G/remote.git"
git clone -q "$G/remote.git" "$G/seed" 2>/dev/null
commit "$G/seed" init
git -C "$G/seed" push -q origin main main:rel main:old
# tagged <folder> <branch>: a clone on that branch, tracking origin's, with a tag of the same name
gclone() { git clone -q "$G/remote.git" "$R/$1"; }
tagged() {
  gclone "$1"
  git -C "$R/$1" checkout -q -b "$2" --track "origin/$2"
  git -C "$R/$1" tag "$2"
}
for r in sync ahead behind diverged dirty; do tagged "$r" rel; done
tagged gone old
git -C "$G/remote.git" branch -q -D old
gclone noup; git -C "$R/noup" checkout -q -b topic; git -C "$R/noup" tag topic
gclone other; git -C "$R/other" branch -q side; git -C "$R/other" tag side
git -C "$R/other" branch -q --track rel origin/rel; git -C "$R/other" tag rel
# A main clone and its worktree, whose branch has the tag
gclone app
git -C "$R/app" worktree add -q -b wt-topic --no-track "$R/app-wt" origin/main 2>/dev/null
git -C "$R/app" tag wt-topic
git -C "$G/seed" checkout -q rel
commit "$G/seed" remote && git -C "$G/seed" push -q origin rel
for r in sync dirty; do git -C "$R/$r" pull -q --ff-only origin refs/heads/rel; done
git -C "$R/ahead" pull -q --ff-only origin refs/heads/rel
commit "$R/ahead"
commit "$R/diverged"
echo x > "$R/dirty/file.txt"

out="$(bash "$G/ws/scripts/setup/check-repos.sh" </dev/null)"
# line <name> <repo> <line>: that whole line is in the repo's block
line() { assert "$1" grep -qxF -- "$3" <<<"$(block "$2")"; }
line "tag: in sync"      sync     "   branch rel: clean, up to date with origin/rel"
line "tag: ahead"        ahead    "   branch rel: 1 commit(s) ahead of origin/rel"
line "tag: ahead advice" ahead    "   -> push: cd repos/ahead && git push"
line "tag: behind"       behind   "   branch rel: 1 commit(s) behind origin/rel"
line "tag: behind advice" behind  "   -> pull: cd repos/behind && git pull --ff-only"
line "tag: diverged"     diverged "   branch rel: diverged (1 ahead, 1 behind origin/rel)"
line "tag: dirty"        dirty    "   branch rel: 1 uncommitted change(s)"
line "tag: no upstream"  noup     "   branch topic has no upstream"
line "tag: no upstream advice" noup "   -> publish it: cd repos/noup && git push -u origin HEAD"
line "tag: upstream gone" gone    "   branch old: its upstream origin/old is gone (deleted on the remote)"
line "tag: upstream gone advice" gone \
  "   -> if it was merged, switch to another branch; if not, publish it again: cd repos/gone && git push -u origin HEAD"
line "tag: other branch without upstream" other "   other branch side: not pushed (no upstream)"
line "tag: other branch with upstream"    other "   other branch rel: [behind 1] vs origin/rel"
line "tag: worktree's branch" app-wt "   branch wt-topic has no upstream"
assert_not_contains "tag: worktree's branch is not listed as another" "$(block app)" "other branch"
assert_not_contains "tag: no heads/ in the output" "$out" "heads/"
# The advised publish command, run as printed, works with the tag there
advice="$(block noup | sed -n 's/^   -> publish it: //p')"
# shellcheck disable=SC2016  # $1 and $2 are the inner bash's
assert "tag: the publish advice works" bash -c 'cd "$1" && eval "$2"' _ "$G/ws" "$advice"

# Empty repos/: lists GitHub repos via gh and clones what the user types
E="$TMP/empty"; mkdir -p "$E/bin" "$E/scripts/setup"; cp "$ROOT/scripts/setup/check-repos.sh" "$E/scripts/setup/"
cat > "$E/bin/gh" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$E/gh.log"
case "\$1 \$2" in
  "repo list")  echo "me/one"; echo "me/two" ;;
  "repo clone") git clone -q "$TMP/remote.git" "\$4" ;;
esac
EOF
chmod +x "$E/bin/gh"
out="$(printf 'me/one\nhttps://github.com/me/two.git\nme/one\n\n' | PATH="$E/bin:$PATH" bash "$E/scripts/setup/check-repos.sh")"
assert_contains "prompts when empty" "$out" "No repos cloned in repos/ yet."
assert_contains "lists GitHub repos" "$out" "  me/two"
assert "cloned owner/name"           test -d "$E/repos/one/.git"
assert "cloned URL (strips .git)"    test -d "$E/repos/two/.git"
assert_contains "skips existing"     "$out" "repos/one already exists, skipping"
assert_contains "checks new clones"  "$out" "== one"
assert "clone called twice" test "$(grep -c '^repo clone' "$E/gh.log")" = 2

# Empty repos/ without gh: clear error
M="$TMP/nogh"; mkdir -p "$M/bin" "$M/scripts/setup"; cp "$ROOT/scripts/setup/check-repos.sh" "$M/scripts/setup/"
for c in bash dirname mkdir; do ln -s "$(command -v "$c")" "$M/bin/$c"; done
out="$(PATH="$M/bin" bash "$M/scripts/setup/check-repos.sh" </dev/null)"
assert_contains "asks to run setup-tools without gh" "$out" "run scripts/setup/setup-tools.sh first"

finish
