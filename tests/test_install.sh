# shellcheck shell=bash
# Tests for install.sh, run against a copy of the repo layout so the real config is untouched.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SRC="$TMP/repo"; DEST="$TMP/home/.claude"
mkdir -p "$SRC/scripts/setup" "$SRC/claude/rules" "$SRC/claude/skills" "$SRC/claude/agents" "$SRC/claude/themes"
cp "$ROOT/scripts/setup/install.sh" "$SRC/scripts/setup/"
# stub installer: logs each run, exits $GL_RC (its output must not contain "pre-commit")
# shellcheck disable=SC2016  # the stub's text must stay literal
printf '#!/usr/bin/env bash\necho ran >> "%s"\nexit "${GL_RC:-0}"\n' "$TMP/gl.log" > "$SRC/scripts/setup/install-gitleaks.sh"
echo "# g" > "$SRC/claude/CLAUDE.md"; echo "x" > "$SRC/claude/statusline.py"
cat > "$SRC/claude/settings.json" <<'EOF'
{"theme": "dark", "permissions": {"deny": ["a", "b"]}, "items": [{"x": 1, "y": 2}],
 "modelSettings": {"a": {"effortLevel": "low"}, "b": {"effortLevel": "low"}}}
EOF
cat > "$SRC/claude/settings.local.json" <<'EOF'
{"permissions": {"deny": ["b", "c"]}, "items": [{"y": 2, "x": 1}, {"z": 3}],
 "modelSettings": {"a": {"effortLevel": "xhigh"}}, "extra": true}
EOF
run() { CLAUDE_CONFIG_DIR="$DEST" bash "$SRC/scripts/setup/install.sh" 2>&1; }
get() { python3 -c "import json,sys; d=json.load(open('$DEST/settings.json')); print(eval(sys.argv[1]))" "$1"; }
# edit <python statement on d>: changes the live settings.json, as another tool or /config would
edit() { python3 -c "import json,sys; p='$DEST/settings.json'; d=json.load(open(p)); exec(sys.argv[1]); json.dump(d, open(p, 'w'), indent=2)" "$1"; }
hook='d["hooks"]["SessionStart"][0]["hooks"][0]["command"]'

# Pre-existing regular file and a link to somewhere else are backed up, not lost
mkdir -p "$DEST" "$TMP/other-agents"; echo "old" > "$DEST/CLAUDE.md"; ln -s "$TMP/other-agents" "$DEST/agents"
out="$(run)"
assert "existing CLAUDE.md backed up" bash -c "grep -q old '$DEST'/CLAUDE.md.bak.*"
assert "foreign link backed up as a link" bash -c "test \"\$(readlink '$DEST'/agents.bak.*)\" = '$TMP/other-agents'"
assert_contains "foreign link: says where it pointed" "$out" "backed up $DEST/agents (it linked to $TMP/other-agents)"
for item in CLAUDE.md statusline.py rules skills agents themes; do
  assert "$item is a symlink into the repo" test "$(readlink "$DEST/$item")" = "$SRC/claude/$item"
done
assert "commands/ is no longer linked" test ! -e "$DEST/commands"

# settings.json: generated regular file, local merged over shared, lists combined
assert "settings.json is a regular file" test -f "$DEST/settings.json" -a ! -L "$DEST/settings.json"
assert "shared key kept" test "$(get "d['theme']")" = dark
assert "local overrides nested key" test "$(get "d['modelSettings']['a']['effortLevel']")" = xhigh
assert "sibling nested key kept" test "$(get "d['modelSettings']['b']['effortLevel']")" = low
assert "local-only key added" test "$(get "d['extra']")" = True
assert "lists combine, duplicates dropped" test "$(get "d['permissions']['deny']")" = "['a', 'b', 'c']"
assert "list items compared by value" test "$(get "d['items']")" = "[{'x': 1, 'y': 2}, {'z': 3}]"
assert_not_contains "fresh install keeps nothing" "$out" "kept keys"

# Re-run with no changes: idempotent, no settings backup
rm -f "$DEST"/*.bak.*
run >/dev/null
assert "re-run makes no backups" bash -c "! ls '$DEST'/*.bak.* 2>/dev/null"

# Keys another tool added that the repo doesn't set (top-level or under a repo dict) are kept and listed
edit 'd["hooks"] = {"SessionStart": [{"hooks": [{"type": "command", "command": "skydeck-hook"}]}]}; d["modelSettings"]["c"] = {"effortLevel": "high"}'
out="$(run)"
assert "foreign: top-level key kept" test "$(get "$hook")" = skydeck-hook
assert "foreign: nested key kept" test "$(get "d['modelSettings']['c']['effortLevel']")" = high
assert "foreign: repo keys still set" test "$(get "d['modelSettings']['a']['effortLevel']")" = xhigh
assert_contains "foreign: lists them" "$out" "kept keys not set in the repo: hooks, modelSettings.c"
assert_contains "foreign: says how to keep them" "$out" "add them to claude/settings.local.json"
rm -f "$DEST"/*.bak.*; cp "$DEST/settings.json" "$TMP/settings.before"
run >/dev/null
assert "foreign: re-run makes no backup" bash -c "! ls '$DEST'/*.bak.* 2>/dev/null"
assert "foreign: re-run leaves the file as is" cmp -s "$TMP/settings.before" "$DEST/settings.json"

# A runtime change to a key the repo sets (/config theme) is reset to the repo's value and backed up
edit 'd["theme"] = "light"'
out="$(run)"
assert_contains "warns about runtime changes" "$out" "had changes not in the repo"
assert "runtime settings backed up" bash -c "grep -q light '$DEST'/settings.json.bak.*"
assert "repo value restored" test "$(get "d['theme']")" = dark
assert "foreign keys survive the reset" test "$(get "$hook")" = skydeck-hook

# Old install where settings.json was a symlink gets replaced by a generated file
rm "$DEST/settings.json"; ln -s "$SRC/claude/settings.json" "$DEST/settings.json"
run >/dev/null
assert "symlinked settings.json replaced" test -f "$DEST/settings.json" -a ! -L "$DEST/settings.json"
assert "repo settings.json not overwritten" grep -q '"low"' "$SRC/claude/settings.json"

# A settings.json that isn't valid JSON: backed up, nothing kept from it, a new one written
rm -f "$DEST"/*.bak.*; echo '{"broken": ' > "$DEST/settings.json"
out="$(run)"; rc=$?
assert "invalid: install still succeeds" test "$rc" -eq 0
assert_contains "invalid: warns" "$out" "is not valid JSON"
assert "invalid: backed up" bash -c "grep -q broken '$DEST'/settings.json.bak.*"
assert "invalid: new file written" test "$(get "d['theme']")" = dark

# Missing settings.local.json is fine; a key only it set is no longer the repo's, so it stays and is listed
rm "$SRC/claude/settings.local.json"
out="$(run)"
assert "works without settings.local.json" test "$(get "d['modelSettings']['a']['effortLevel']")" = low
assert "repo-owned list follows the repo" test "$(get "d['permissions']['deny']")" = "['a', 'b']"
assert_contains "key the repo stopped setting: kept and listed" "$out" "kept keys not set in the repo: extra"

# Pre-commit hook: not configured outside a git checkout, configured inside one
mkdir -p "$SRC/.githooks"
assert_not_contains "no hook setup outside git" "$(run)" "pre-commit"
assert "gitleaks installer ran outside git" test -s "$TMP/gl.log"
: > "$TMP/gl.log"
git init -q "$SRC"
assert_contains "announces pre-commit hook" "$(run)" "enabled pre-commit tests"
assert "gitleaks installer ran inside git" test "$(wc -l < "$TMP/gl.log")" -eq 1
assert "core.hooksPath set" test "$(git -C "$SRC" config core.hooksPath)" = .githooks
# A failing gitleaks install fails the install; the links stay
GL_RC=1 run >/dev/null; rc=$?
assert "gitleaks install fails: install.sh exits non-zero" test "$rc" -ne 0
assert "gitleaks install fails: links stay" test -L "$DEST/CLAUDE.md"
assert "gitleaks install fails: settings.json stays" test -f "$DEST/settings.json"

# The private repo's secret scan (46d): on only when private/ is its own repo
PRIV="$SRC/private"; HOOKS="$SRC/.githooks/private"
hp() { git -C "$1" config --local core.hooksPath; }
SKIP="skipped the private repo's secret scan: $PRIV is not its own git repo"
out="$(run)"; rc=$?
assert "no private/: exit 0" test "$rc" = 0
assert_contains "no private/: skipped line" "$out" "$SKIP"
assert "no private/: checkout hook unchanged" test "$(hp "$SRC")" = .githooks
mkdir -p "$PRIV"
out="$(run)"; rc=$?
assert "plain private/: exit 0" test "$rc" = 0
assert_contains "plain private/: skipped line" "$out" "$SKIP"
assert "plain private/: checkout hook unchanged" test "$(hp "$SRC")" = .githooks
git init -q "$PRIV"
GL_RC=1 run >/dev/null; rc=$?
assert "failed gitleaks install: exit not 0" test "$rc" -ne 0
assert "failed gitleaks install: private hook on" test "$(hp "$PRIV")" = "$HOOKS"
git -C "$PRIV" config --unset core.hooksPath
out="$(run)"; rc=$?
assert "private repo: exit 0" test "$rc" = 0
assert "private repo: hooksPath" test "$(hp "$PRIV")" = "$HOOKS"
assert "private repo: enabled line" grep -qxF "enabled the secret scan in $PRIV (core.hooksPath=$HOOKS)" <<<"$out"
assert "private repo: checkout hook unchanged" test "$(hp "$SRC")" = .githooks
out="$(run)"
assert "re-run: same value" test "$(hp "$PRIV")" = "$HOOKS"
assert "re-run: line without it was" grep -qxF "enabled the secret scan in $PRIV (core.hooksPath=$HOOKS)" <<<"$out"
git -C "$PRIV" config core.hooksPath /old/hooks
out="$(run)"
assert "other value: replaced" test "$(hp "$PRIV")" = "$HOOKS"
assert "other value: names the old one" grep -qxF "enabled the secret scan in $PRIV (core.hooksPath=$HOOKS) (it was /old/hooks)" <<<"$out"
# the old value is the private repo's own, not one from the global config
git -C "$PRIV" config --unset core.hooksPath
printf '[core]\n\thooksPath = /global/hooks\n' > "$TMP/gitconfig"
out="$(GIT_CONFIG_GLOBAL="$TMP/gitconfig" run)"
assert "global value only: line without it was" grep -qxF "enabled the secret scan in $PRIV (core.hooksPath=$HOOKS)" <<<"$out"
# a checkout reached through a symlink: still the private repo's own top
ln -s "$SRC" "$TMP/linked"
git -C "$PRIV" config --unset core.hooksPath
out="$(CLAUDE_CONFIG_DIR="$DEST" bash "$TMP/linked/scripts/setup/install.sh" 2>&1)"; rc=$?
assert "symlinked checkout: exit 0" test "$rc" = 0
assert "symlinked checkout: enabled line" grep -qxF "enabled the secret scan in $TMP/linked/private (core.hooksPath=$TMP/linked/.githooks/private)" <<<"$out"
assert "symlinked checkout: hooksPath" test "$(hp "$PRIV")" = "$TMP/linked/.githooks/private"
run >/dev/null   # back to the direct paths, for the tests below
rm "$TMP/linked"
rm -rf "$PRIV"

# Themes saved in /theme land in claude/themes through the link: ignored, except the repo's own
G="$TMP/ignore"; mkdir -p "$G/claude/themes"; git -C "$G" init -q; cp "$ROOT/.gitignore" "$G/"
touch "$G/claude/themes/mine.json" "$G/claude/themes/iris-neon-dark.json" "$G/claude/themes/iris-neon-light.json"
assert "themes: a theme saved in /theme is ignored" git -C "$G" check-ignore -q claude/themes/mine.json
assert "themes: iris-neon-dark is tracked" bash -c "! git -C '$G' check-ignore -q claude/themes/iris-neon-dark.json"
assert "themes: iris-neon-light is tracked" bash -c "! git -C '$G' check-ignore -q claude/themes/iris-neon-light.json"

# The private repo is cloned at private/; tasks and kb are links into it: all three ignored, only at the top
mkdir -p "$G/private/tasks" "$G/private/kb" "$G/scripts" "$G/docs/kb" "$G/docs/tasks" "$G/docs/private"
touch "$G/private/tasks/ideas.md" "$G/private/kb/a.md" "$G/scripts/tasks.py" "$G/docs/kb/b.md" "$G/docs/tasks/c.md" \
  "$G/docs/private/d.md"
ln -s private/tasks "$G/tasks"; ln -s private/kb "$G/kb"
assert "private: the private repo is ignored" git -C "$G" check-ignore -q private/tasks/ideas.md
assert "private: the tasks link is ignored" git -C "$G" check-ignore -q tasks
assert "private: the kb link is ignored" git -C "$G" check-ignore -q kb
assert "kb page: kb.html at the top is ignored" git -C "$G" check-ignore -q kb.html
assert "kb page: kb.html in a subfolder is ignored" git -C "$G" check-ignore -q sub/dir/kb.html
assert "private: scripts/tasks.py is tracked" bash -c "! git -C '$G' check-ignore -q scripts/tasks.py"
assert "private: a kb folder below the top is tracked" bash -c "! git -C '$G' check-ignore -q docs/kb/b.md"
assert "private: a tasks folder below the top is tracked" bash -c "! git -C '$G' check-ignore -q docs/tasks/c.md"
assert "private: a private folder below the top is tracked" bash -c "! git -C '$G' check-ignore -q docs/private/d.md"
assert "private: tasks/.gitkeep is no longer an exception" bash -c "! grep -q 'tasks/.gitkeep' '$G/.gitignore'"
# A tracked file under the tasks link shows as deleted, and then the queue won't pull the main checkout
assert "private: nothing under tasks/ is tracked" test -z "$(git -C "$ROOT" ls-files tasks)"

# Hook entries of other tools on an event the repo also hooks are kept next to the repo's (A17, A18)
SRC="$TMP/repo2"; DEST="$TMP/home2/.claude"
mkdir -p "$SRC/scripts/setup" "$SRC/claude"
cp "$ROOT/scripts/setup/install.sh" "$SRC/scripts/setup/"; echo x > "$SRC/claude/statusline.py"
cat > "$SRC/claude/settings.json" <<'EOF'
{"permissions": {"deny": ["a"]},
 "hooks": {"SessionStart": [{"matcher": "startup|resume", "hooks": [{"type": "command", "command": "repo-hook"}]}]}}
EOF
mkdir -p "$DEST"
cat > "$DEST/settings.json" <<'EOF'
{"permissions": {"deny": ["a"]},
 "hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "skydeck-hook"}]}],
           "SessionEnd": [{"hooks": [{"type": "command", "command": "skydeck-end"}]}]}}
EOF
out="$(run)"
assert "hooks: repo's entry first, then skydeck's" test "$(get "[e['hooks'][0]['command'] for e in d['hooks']['SessionStart']]")" = "['repo-hook', 'skydeck-hook']"
assert "hooks: other event kept" test "$(get "d['hooks']['SessionEnd'][0]['hooks'][0]['command']")" = skydeck-end
assert_contains "hooks: listed" "$out" "kept keys not set in the repo: hooks.SessionEnd, hooks.SessionStart"
rm -f "${DEST:?}"/*.bak.*; cp "$DEST/settings.json" "$TMP/settings.before"
out="$(run)"
assert "hooks: re-run makes no backup" bash -c "! ls '$DEST'/*.bak.* 2>/dev/null"
assert "hooks: re-run leaves the file as is" cmp -s "$TMP/settings.before" "$DEST/settings.json"
assert "hooks: repo's entry appears once" test "$(get "len(d['hooks']['SessionStart'])")" = 2
# Other lists stay the repo's: an extra item is reset, and the old file is backed up
edit 'd["permissions"]["deny"].append("extra")'
out="$(run)"
assert "lists: extra item reset" test "$(get "d['permissions']['deny']")" = "['a']"
assert "lists: old file backed up" bash -c "grep -q extra '$DEST'/settings.json.bak.*"
# A live event holding only the repo's own entry: one entry, nothing listed for it
edit 'd["hooks"]["SessionStart"] = [d["hooks"]["SessionStart"][0]]'
out="$(run)"
assert "hooks: only the repo's entry: one entry" test "$(get "len(d['hooks']['SessionStart'])")" = 1
assert_not_contains "hooks: only the repo's entry: not listed" "$out" "hooks.SessionStart"

finish
