# shellcheck shell=bash
# shellcheck disable=SC2016  # the single-quoted strings hold literal ${{ }} and $BASE for grep
# Tests for scripts/setup/install-gitleaks.sh (curl, uname and gitleaks are stubs; nothing touches the network or the
# real ~) and for the CI `secrets` job in .github/workflows/test.yml.
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

URL=https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
STUBS="$TMP/stubs"; mkdir -p "$STUBS"
# Fixture tarball holding a stub gitleaks that reports the pinned version
mkdir -p "$TMP/fx"; printf '#!/bin/sh\necho 8.30.1\n' > "$TMP/fx/gitleaks"; chmod +x "$TMP/fx/gitleaks"
tar -czf "$TMP/good.tgz" -C "$TMP/fx" gitleaks
SHA="$(sha256sum "$TMP/good.tgz" | cut -d' ' -f1)"
printf 'different' > "$TMP/bad.tgz"
# curl stub: logs its arguments, writes $FIXTURE to the -o file, exits $CURL_RC
cat > "$STUBS/curl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CURL_LOG"
[ "${CURL_RC:-0}" -eq 0 ] || exit "$CURL_RC"
while [ $# -gt 0 ]; do [ "$1" = -o ] && { cp "$FIXTURE" "$2"; }; shift; done
EOF
cat > "$STUBS/uname" <<'EOF'
#!/usr/bin/env bash
[ "$1" = -m ] && echo "${UNAME_M:-x86_64}" || /usr/bin/uname "$@"
EOF
chmod +x "$STUBS"/*
# An edited copy of the script whose pinned checksum is the fixture's
cp "$ROOT/scripts/setup/install-gitleaks.sh" "$TMP/inst.sh"
sed -i "s/^GITLEAKS_SHA256=.*/GITLEAKS_SHA256=$SHA/" "$TMP/inst.sh"
export CURL_LOG="$TMP/curl.log" FIXTURE="$TMP/good.tgz"
# run <script> [env...]: stdout+stderr on one stream in $out, exit code in $rc
run() { local s="$1"; shift; : > "$CURL_LOG"; out="$(env PATH="$STUBS:$PATH" TMPDIR="$TMP/tmpd" "$@" bash "$s" 2>&1)"; rc=$?; }
mkdir -p "$TMP/tmpd"

# A1 fresh install
B="$TMP/bin1"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B"
assert "fresh: exit 0" test "$rc" -eq 0
assert_contains "fresh: curl follows redirects, fails on errors" "$(cat "$CURL_LOG")" "-fsSL"
assert_contains "fresh: pinned URL reached curl" "$(cat "$CURL_LOG")" "$URL"
assert "fresh: binary executable" test -x "$B/gitleaks"
assert "fresh: mode 755" test "$(stat -c %a "$B/gitleaks")" = 755
assert_contains "fresh: says what it installed" "$out" "installed gitleaks 8.30.1"
assert "fresh: no temp dir left" test -z "$(ls -A "$TMP/tmpd")"

# A2 default dir is $HOME/.local/bin
mkdir -p "$TMP/h2"
run "$TMP/inst.sh" HOME="$TMP/h2"
assert "default dir: binary in HOME/.local/bin" test -x "$TMP/h2/.local/bin/gitleaks"

# A3 version boundary
B="$TMP/bin3"; mkdir -p "$B"; printf '#!/bin/sh\necho 8.30.1\n# old\n' > "$B/gitleaks"; chmod +x "$B/gitleaks"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B"
assert "pinned version present: exit 0" test "$rc" -eq 0
assert "pinned version present: curl not called" test ! -s "$CURL_LOG"
assert_contains "pinned version present: says so" "$out" "gitleaks 8.30.1 already installed"
printf '#!/bin/sh\necho 8.30.0\n' > "$B/gitleaks"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B"
assert "older version: curl called" test -s "$CURL_LOG"
assert "older version: binary replaced" cmp -s "$B/gitleaks" "$TMP/fx/gitleaks"

# A4 checksum mismatch
B="$TMP/bin4"; mkdir -p "$B"; printf '#!/bin/sh\necho 8.0.0\n' > "$B/gitleaks"; chmod +x "$B/gitleaks"; cp "$B/gitleaks" "$TMP/old4"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B" FIXTURE="$TMP/bad.tgz"
assert "mismatch: exit 1" test "$rc" -eq 1
assert_contains "mismatch: install-gitleaks line" "$out" "install-gitleaks:"
assert_contains "mismatch: names the checksum" "$out" "checksum mismatch"
assert "mismatch: old binary unchanged" cmp -s "$B/gitleaks" "$TMP/old4"
assert "mismatch: no temp dir left" test -z "$(ls -A "$TMP/tmpd")"

# A4b a download without a gitleaks member: extraction fails, nothing installed
mkdir -p "$TMP/fx2"; echo x > "$TMP/fx2/other"; tar -czf "$TMP/nomember.tgz" -C "$TMP/fx2" other
sed "s/^GITLEAKS_SHA256=.*/GITLEAKS_SHA256=$(sha256sum "$TMP/nomember.tgz" | cut -d' ' -f1)/" "$ROOT/scripts/setup/install-gitleaks.sh" > "$TMP/inst2.sh"
run "$TMP/inst2.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$TMP/bin4b" FIXTURE="$TMP/nomember.tgz"
assert "no member: exit 1" test "$rc" -eq 1
assert_contains "no member: message" "$out" "install-gitleaks: could not extract gitleaks from the download"
assert "no member: nothing installed" test ! -e "$TMP/bin4b/gitleaks"

# A5 failed download, wrong architecture
B="$TMP/bin5"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B" CURL_RC=22
assert "download fails: exit 1" test "$rc" -eq 1
assert_contains "download fails: names the download" "$out" "install-gitleaks: download failed"
assert "download fails: nothing installed" test ! -e "$B/gitleaks"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$B" UNAME_M=aarch64
assert "aarch64: exit 1" test "$rc" -eq 1
assert_contains "aarch64: names it" "$out" "install-gitleaks: unsupported architecture aarch64"
assert "aarch64: curl not called" test ! -s "$CURL_LOG"
assert "aarch64: nothing installed" test ! -e "$B/gitleaks"

# A6 PATH hint
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$TMP/bin6"
assert_contains "off PATH: hint" "$out" "is not on your PATH: open a new terminal"
mkdir -p "$TMP/bin6b"
run "$TMP/inst.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$TMP/bin6b" PATH="$TMP/bin6b:$STUBS:$PATH"
assert_not_contains "on PATH: no hint" "$out" "PATH"

# A7 the checksum can't be overridden from outside
run "$ROOT/scripts/setup/install-gitleaks.sh" HOME="$TMP/h" GITLEAKS_BIN_DIR="$TMP/bin7" GITLEAKS_SHA256="$SHA"
assert "env checksum ignored: exit 1" test "$rc" -eq 1
assert_contains "env checksum ignored: mismatch" "$out" "checksum mismatch"
assert "env checksum ignored: nothing installed" test ! -e "$TMP/bin7/gitleaks"
assert "pinned checksum is the release's" grep -qx 'GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb' "$ROOT/scripts/setup/install-gitleaks.sh"
assert "pinned version line" grep -qx 'GITLEAKS_VERSION=8.30.1' "$ROOT/scripts/setup/install-gitleaks.sh"

# A13 CI job
WF="$ROOT/.github/workflows/test.yml"
wf="$(cat "$WF")"
assert_contains "ci: secrets job" "$wf" "  secrets:"
assert_contains "ci: full history" "$wf" "fetch-depth: 0"
assert_contains "ci: pinned installer" "$wf" "scripts/setup/install-gitleaks.sh"
assert_contains "ci: bin dir in RUNNER_TEMP" "$wf" 'GITLEAKS_BIN_DIR: ${{ runner.temp }}/gitleaks'
assert "ci: the scan line is exactly the pinned command" grep -Fqx "      - run: 'PATH=\"\$RUNNER_TEMP/gitleaks:\$PATH\" scripts/secret-scan.sh commits \"\$BASE\" \"\$HEAD\"'" "$WF"
assert "ci: base/head sha only under env" test "$(grep -c 'github.event.pull_request' "$WF")" -eq 2
assert "ci: base sha is the BASE env" grep -Fqx '          BASE: ${{ github.event.pull_request.base.sha }}' "$WF"
assert "ci: head sha is the HEAD env" grep -Fqx '          HEAD: ${{ github.event.pull_request.head.sha }}' "$WF"
assert "ci: no third-party gitleaks action" bash -c "! grep -E 'uses:.*gitleaks' '$WF'"

# The workflow's own command, run in a temp repo with a gitleaks stub in $RUNNER_TEMP/gitleaks, which looks for a
# made-up marker among the lines `git log -p` adds
cmd="$(sed -n "s/^      - run: '\(.*secret-scan.*\)'\$/\1/p" "$WF")"
RT="$TMP/runner"; mkdir -p "$RT/gitleaks"
cat > "$RT/gitleaks/gitleaks" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in --log-opts=*) read -ra o <<< "${a#--log-opts=}" ;; esac; done
if git -C . log -p -U0 "${o[@]}" | grep '^+.*MADE-UP-MARKER' >/dev/null; then echo "WRN leaks found: 1"; exit 1; fi
EOF
chmod +x "$RT/gitleaks/gitleaks"
R="$TMP/ci"; git init -q -b main "$R"; mkdir -p "$R/scripts"; cp "$ROOT/scripts/secret-scan.sh" "$R/scripts/"
echo base > "$R/f"; git -C "$R" add -A; git -C "$R" commit -q -m base; base="$(git -C "$R" rev-parse HEAD)"
git -C "$R" checkout -q -b side; echo s > "$R/s"; git -C "$R" add s; git -C "$R" commit -q -m side
# ci <base> <head>: the step as the runner runs it; sets out, rc
ci() { out="$(cd "$R" && env BASE="$1" HEAD="$2" RUNNER_TEMP="$RT" bash -eo pipefail -c "$cmd" 2>&1)"; rc=$?; }
ci "$base" "$(git -C "$R" rev-parse HEAD)"
assert "ci step: clean range passes" test "$rc" -eq 0
git -C "$R" checkout -q main; echo m > "$R/m"; git -C "$R" add m; git -C "$R" commit -q -m main
git -C "$R" merge -q --no-commit side >/dev/null 2>&1; echo MADE-UP-MARKER > "$R/extra"; git -C "$R" add extra
git -C "$R" commit -q -m merge
ci "$base" "$(git -C "$R" rev-parse HEAD)"
assert "ci step: secret only in a merge commit fails" test "$rc" -eq 1
ci 1111111111111111111111111111111111111111 "$(git -C "$R" rev-parse HEAD)"
assert "ci step: unknown base fails" test "$rc" -eq 2

finish
