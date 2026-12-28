#!/usr/bin/env bash
# Checks repos cloned under repos/.
# - None cloned yet: asks which GitHub repos to clone (owner/name or URL).
# - Otherwise: fetches each repo once, shows each folder's status and suggests push/pull; for a branch whose
#   upstream was deleted on the remote, it says to switch branches or publish again. A branch whose upstream has
#   another name (its base, e.g. origin/main) gets the counts without push or pull advice, and says when it isn't
#   pushed under its own name either, or how many of its commits aren't, when it is ahead of its base.
#   A detached HEAD shows its uncommitted changes.
#   The other local branches that differ from their upstream or have none are listed once per repo: by the main
#   clone, or, when it isn't in repos/, by the repo's first worktree there. Branches checked out in a folder in
#   repos/ are left out. A linked worktree's branch with no upstream gets no publish advice.
#   A folder that isn't the top of its own checkout (a plain folder, even inside a git repo, or a bare repo) is
#   skipped as not a git repo.
set -uo pipefail
REPOS="$(cd "$(dirname "$0")/../.." && pwd)/repos"
mkdir -p "$REPOS"

clone_prompt() {
  command -v gh >/dev/null 2>&1 || { echo "gh not found; run scripts/setup/setup-tools.sh first"; exit 1; }
  echo "Your GitHub repos:"
  gh repo list --limit 50 --json nameWithOwner -q '.[].nameWithOwner' | sed 's/^/  /'
  while true; do
    read -rp "Repo to clone (owner/name or URL, empty to stop): " repo
    [ -z "$repo" ] && break
    name="$(basename "${repo%.git}")"
    if [ -e "$REPOS/$name" ]; then
      echo "  repos/$name already exists, skipping"
      continue
    fi
    gh repo clone "$repo" "$REPOS/$name" || echo "  clone of $repo failed"
  done
}

# Number and list of uncommitted changes; $2 says where they are.
list_dirty() {
  local dir="$1" label="$2" dirty="$3"
  echo "   $label$dirty uncommitted change(s)"
  git -C "$dir" status --short | head -10 | sed 's/^/     /'
}

# Filled by scan_repos. A repo is its common git dir, shared by a clone and its worktrees.
declare -A repo_of       # folder -> repo (unset: not a git repo)
declare -A linked        # folder -> 1 when it is a linked worktree
declare -A lister        # repo -> the folder that lists its other branches
declare -A held          # repo -> " branch  branch " checked out in its folders
declare -A fetch_note    # repo -> what to print after its fetch (unset: not fetched yet)

# Which repo each folder belongs to; the blocks need to know about all folders before the first one is printed.
scan_repos() {
  local dir top gitdir common branch
  for dir; do
    # From a plain folder git finds the repo around it (repos/ is inside one), so the folder has to be the top of
    # its checkout; a bare repo has none
    top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" \
      && [ "$(readlink -f "$top")" = "$(readlink -f "$dir")" ] || continue
    { read -r gitdir; read -r common; } \
      < <(git -C "$dir" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)
    repo_of[$dir]=$common
    if [ "$gitdir" != "$common" ]; then
      linked[$dir]=1
      [ -n "${lister[$common]:-}" ] || lister[$common]=$dir
    elif [ -z "${lister[$common]:-}" ] || [ -n "${linked[${lister[$common]}]:-}" ]; then
      lister[$common]=$dir   # the main clone, also when a worktree came first
    fi
    # The full ref name, here and in check_repo: the short one is heads/<branch> when a tag has the same name
    branch="$(git -C "$dir" symbolic-ref -q HEAD)" && held[$common]+=" ${branch#refs/heads/} "
  done
}

# The commits of HEAD that aren't in the remote-tracking ref of the branch's own name (a push leaves one, also
# without -u): the ref on the upstream's remote, or, when the upstream is a local branch ($2 is then "."), the
# smallest count over all remotes that have it. Prints nothing when there is no such ref.
own_ref_unpushed() {
  local dir="$1" branch="$3" remote n least="" remotes=("$2")
  [ "$2" = . ] && mapfile -t remotes < <(git -C "$dir" remote)
  for remote in "${remotes[@]}"; do
    git -C "$dir" show-ref --verify -q "refs/remotes/$remote/$branch" || continue
    n="$(git -C "$dir" rev-list --count "refs/remotes/$remote/$branch..HEAD")"
    if [ -z "$least" ] || [ "$n" -lt "$least" ]; then least=$n; fi
  done
  echo "$least"
}

# The current branch against its upstream.
check_branch() {
  local dir="$1" name="$2" branch="$3" dirty="$4" upstream remote remoteref track ahead behind base="" unpushed
  # for-each-ref is empty when there's no upstream (newer git's rev-parse prints '@{upstream}' instead)
  read -r upstream remote remoteref track < <(git -C "$dir" for-each-ref \
    --format='%(upstream:short) %(upstream:remotename) %(upstream:remoteref) %(upstream:track)' "refs/heads/$branch")
  if [ -z "$upstream" ]; then
    echo "   branch $branch has no upstream"
    # A worktree's branch is published by the PR queue
    [ -n "${linked[$dir]:-}" ] || echo "   -> publish it: cd repos/$name && git push -u origin HEAD"
    return
  fi
  # The upstream is set, but the fetch pruned it: there is nothing to count commits against
  if [ "$track" = "[gone]" ]; then
    echo "   branch $branch: its upstream $upstream is gone (deleted on the remote)"
    echo "   -> if it was merged, switch to another branch; if not, publish it again: cd repos/$name && git push -u origin HEAD"
    return
  fi

  read -r ahead behind < <(git -C "$dir" rev-list --left-right --count "HEAD...$upstream")
  # An upstream with another name is the branch's base: git refuses a plain push to it, so no push or pull advice
  if [ "$remoteref" != "refs/heads/$branch" ]; then
    unpushed="$(own_ref_unpushed "$dir" "$remote" "$branch")"
    if [ -z "$unpushed" ]; then
      base=" (its base; not pushed under its own name)"
    elif [ "$ahead" -eq 0 ] || [ "$unpushed" -eq 0 ]; then
      base=" (its base)"   # only behind: all its commits are in the base
    else
      base=" (its base; $unpushed commit(s) not pushed under its own name)"
    fi
  fi
  if [ "$ahead" -eq 0 ] && [ "$behind" -eq 0 ]; then
    [ "$dirty" -eq 0 ] && echo "   branch $branch: clean, up to date with $upstream"
    [ "$dirty" -gt 0 ] && echo "   branch $branch: in sync with $upstream (apart from local changes)"
  elif [ -n "$base" ]; then
    if [ "$behind" -eq 0 ]; then echo "   branch $branch: $ahead commit(s) ahead of $upstream$base"
    elif [ "$ahead" -eq 0 ]; then echo "   branch $branch: $behind commit(s) behind $upstream$base"
    else echo "   branch $branch: $ahead ahead, $behind behind $upstream$base"
    fi
  elif [ "$behind" -eq 0 ]; then
    echo "   branch $branch: $ahead commit(s) ahead of $upstream"
    echo "   -> push: cd repos/$name && git push"
  elif [ "$ahead" -eq 0 ]; then
    echo "   branch $branch: $behind commit(s) behind $upstream"
    echo "   -> pull: cd repos/$name && git pull --ff-only"
  else
    echo "   branch $branch: diverged ($ahead ahead, $behind behind $upstream)"
    echo "   -> pull --rebase then push: cd repos/$name && git pull --rebase && git push"
  fi
}

check_repo() {
  local dir="$1" name branch dirty repo
  name="$(basename "$dir")"
  echo "== $name"
  repo="${repo_of[$dir]:-}"
  if [ -z "$repo" ]; then
    echo "   not a git repo, skipping"; return
  fi
  if [ -z "${fetch_note[$repo]+fetched}" ]; then
    fetch_note[$repo]=""
    git -C "$dir" fetch --quiet --all --prune 2>/dev/null \
      || fetch_note[$repo]="   (fetch failed; remote info may be stale)"
  fi
  [ -n "${fetch_note[$repo]}" ] && echo "${fetch_note[$repo]}"

  branch="$(git -C "$dir" symbolic-ref -q HEAD)"
  branch="${branch#refs/heads/}"
  [ -z "$branch" ] && echo "   detached HEAD at $(git -C "$dir" rev-parse --short HEAD)"

  dirty="$(git -C "$dir" status --porcelain | wc -l)"
  if [ "$dirty" -gt 0 ]; then
    if [ -z "$branch" ]; then
      list_dirty "$dir" "" "$dirty"   # no commit advice: a commit on a detached HEAD is on no branch
    else
      list_dirty "$dir" "branch $branch: " "$dirty"
      echo "   -> commit or stash them: cd repos/$name && git add -p && git commit"
    fi
  fi

  [ -n "$branch" ] && check_branch "$dir" "$name" "$branch" "$dirty"

  # Other local branches with unpushed commits
  [ "${lister[$repo]}" = "$dir" ] || return 0
  git -C "$dir" for-each-ref --format='%(refname:lstrip=2) %(upstream:short) %(upstream:track)' refs/heads \
    | while read -r b up track; do
        [[ "${held[$repo]:-}" == *" $b "* ]] && continue   # it has a block of its own
        if [ -z "$up" ]; then echo "   other branch $b: not pushed (no upstream)"
        elif [ -n "$track" ]; then echo "   other branch $b: $track vs $up"
        fi
      done
}

shopt -s nullglob
dirs=("$REPOS"/*/)
if [ ${#dirs[@]} -eq 0 ]; then
  echo "No repos cloned in repos/ yet."
  clone_prompt
  dirs=("$REPOS"/*/)
fi

dirs=("${dirs[@]%/}")
scan_repos "${dirs[@]}"
for d in "${dirs[@]}"; do check_repo "$d"; done
