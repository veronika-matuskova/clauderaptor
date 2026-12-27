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
assert_contains "no upstream"       "$out" "git push -u origin feature"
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
assert_contains "gone upstream: advice"  "$gone" "   -> if it was merged, switch to another branch; if not, publish it again: cd repos/gone && git push -u origin topic"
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
assert_contains "no upstream: advice"       "$noup" "cd repos/noup && git push -u origin topic"
assert_contains "no upstream: changes"      "$noup" "branch topic: 1 uncommitted change(s)"
assert_contains "no upstream: other branch" "$noup" "other branch wip: not pushed (no upstream)"
assert_not_contains "no upstream: no sync status" "$noup" "in sync with"
assert_not_contains "stderr: no integer errors" "$err" "integer expected"
assert_not_contains "stderr: no fatal"          "$err" "fatal"
assert_contains "other branch ahead" "$(block sidework)" "other branch side: [ahead 1] vs origin/side"
assert_contains "fetch failure"      "$(block nofetch)" "(fetch failed; remote info may be stale)"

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
