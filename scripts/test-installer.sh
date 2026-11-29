#!/usr/bin/env bash
# Isolated mocked systemd and synthetic binaries; never touches the real user.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME" "$tmp/bin" "$tmp/bundle/package/bin"
export PATH="$tmp/bin:$PATH"
cat > "$tmp/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
if [[ "${FAIL_BUS:-}" == 1 && "$*" == *show-environment* ]]; then exit 1; fi
if [[ "${FAIL_ENABLE:-}" == 1 && " $* " == *" enable "* ]]; then exit 1; fi
if [[ "${FAIL_NONEXISTENT_STOP:-}" == 1 && ( " $* " == *" disable "* || " $* " == *" stop "* ) ]]; then exit 1; fi
if [[ "$*" == *is-enabled* ]]; then
  if [[ "${FAIL_QUERY:-}" == 1 ]]; then echo 'Failed to connect to bus: No such file or directory' >&2; exit 1; fi
  if [[ "${UNIT_ACTIVE:-1}" == 0 ]]; then echo enabled; exit 0; else echo disabled; exit 1; fi
fi
if [[ "$*" == *is-active* ]]; then
  if [[ "${FAIL_QUERY:-}" == 1 ]]; then echo 'Failed to connect to bus: No such file or directory' >&2; exit 1; fi
  if [[ "${UNIT_ACTIVE:-1}" == 0 ]]; then echo active; exit 0; else echo inactive; exit 3; fi
fi
exit 0
EOF
cat > "$tmp/bin/sha512sum" <<'EOF'
#!/usr/bin/env bash
# Synthetic collector archive; real SHA512 is checked by the bundle builder.
cat >/dev/null
EOF
cat > "$tmp/bundle/device-sync-linux-amd64" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == configure ]]; then
 if [[ "${FAIL_CONFIGURE:-}" == 1 ]]; then exit 1; fi
 mkdir -p "$HOME/.local/state/device-usage-keeper"
 printf '{}\n' > "$HOME/.local/state/device-usage-keeper/config.json"
 printf '{}\n' > "$HOME/.local/state/device-usage-keeper/state.json"
fi
EOF
cat > "$tmp/bundle/package/bin/ccusage" <<'EOF'
#!/usr/bin/env bash
printf 'ccusage 20.0.43\n'
EOF
chmod +x "$tmp/bin/"* "$tmp/bundle/device-sync-linux-amd64" "$tmp/bundle/package/bin/ccusage"
printf 'v1.0.0\n' > "$tmp/bundle/RELEASE_VERSION"
(cd "$tmp/bundle" && tar czf collector.tgz package && sha256sum device-sync-linux-amd64 collector.tgz RELEASE_VERSION > SHA256SUMS)
export DEVICE_USAGE_BUNDLE="$tmp/bundle"
# Fresh install failure during configure must roll back cleanly without spurious rollback error.
if FAIL_CONFIGURE=1 FAIL_NONEXISTENT_STOP=1 bash "$root/install.sh" install >"$tmp/fail-cfg" 2>&1; then echo 'Configure failure should fail'; exit 1; fi
if grep -q 'Rollback incomplete' "$tmp/fail-cfg"; then echo 'Spurious incomplete rollback on fresh install'; cat "$tmp/fail-cfg"; exit 1; fi
test ! -e "$HOME/.local/bin/device-sync"
bash "$root/install.sh" install >/dev/null
test -f "$HOME/.config/systemd/user/device-usage-keeper.timer"
grep -q '^UnsetEnvironment=DEVICE_USAGE_STATE$' "$HOME/.config/systemd/user/device-usage-keeper.service"
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.0.0
if bash "$root/install.sh" install > /dev/null 2>&1; then echo 'Reinstall should reject existing state'; exit 1; fi
before="$(sha256sum "$HOME/.local/bin/device-sync")"
printf 'v1.2.3\n' > "$tmp/bundle/RELEASE_VERSION"
(cd "$tmp/bundle" && sha256sum device-sync-linux-amd64 collector.tgz RELEASE_VERSION > SHA256SUMS)
if FAIL_ENABLE=1 bash "$root/install.sh" update >"$tmp/fail-en" 2>&1; then echo 'Update should fail'; exit 1; fi
grep -q 'restored prior binaries' "$tmp/fail-en"
test "$(sha256sum "$HOME/.local/bin/device-sync")" = "$before"
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.0.0
bash "$root/install.sh" update >/dev/null
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.2.3
# Uninstall must fail and keep files when systemd bus or unit queries fail.
if FAIL_BUS=1 bash "$root/install.sh" uninstall >/dev/null 2>&1; then echo 'Uninstall should fail when systemd bus is unavailable'; exit 1; fi
test -e "$HOME/.local/bin/device-sync"
if FAIL_QUERY=1 bash "$root/install.sh" uninstall >/dev/null 2>&1; then echo 'Uninstall should fail when systemd state query fails'; exit 1; fi
test -e "$HOME/.local/bin/device-sync"
bash "$root/install.sh" uninstall >/dev/null
test ! -e "$HOME/.local/bin/device-sync"
test -f "$HOME/.local/state/device-usage-keeper/state.json"
if GOOS=windows bash "$root/scripts/build-test-bundle.sh" "$tmp/invalid" >/dev/null 2>&1; then echo 'Unsupported build should fail'; exit 1; fi
test ! -e "$tmp/invalid"
echo 'PASS: Linux install/reinstall/update rollback/uninstall/state retention and release markers'
# macOS scheduling is mocked; exercise its marker commit/rollback boundary too.
export HOME="$tmp/mac-home"; mkdir -p "$HOME"
cp "$tmp/bundle/device-sync-linux-amd64" "$tmp/bundle/device-sync-darwin-arm64"
(cd "$tmp/bundle" && sha256sum device-sync-darwin-arm64 collector.tgz RELEASE_VERSION > SHA256SUMS)
cat > "$tmp/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; esac
EOF
cat > "$tmp/bin/launchctl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "${LAUNCHCTL_LOG:-/dev/null}"
if [ "$1" = print ]; then exit "${PRINT_RC:-1}"; fi
if [ "${FAIL_BOOTOUT_PERM:-0}" = 1 ] && [ "$1" = bootout ]; then echo 'Boot-out failed: 1: Operation not permitted' >&2; exit 1; fi
if [ "${BOOTOUT_ABSENT:-0}" = 1 ] && [ "$1" = bootout ]; then echo 'Boot-out failed: 3: No such process' >&2; exit 3; fi
if [ "${FAIL_FIRST_BOOTOUT:-0}" = 1 ] && [ "$1" = bootout ]; then
  if [ ! -f "$LAUNCHCTL_LOG.failed" ]; then touch "$LAUNCHCTL_LOG.failed"; exit 1; fi
fi
if [ "${FAIL_BOOTSTRAP:-0}" = 1 ] && [ "$1" = bootstrap ]; then exit 1; fi
exit 0
EOF
cat > "$tmp/bin/plutil" <<'EOF'
#!/bin/sh
exit "${FAIL_PLUTIL:-0}"
EOF
chmod +x "$tmp/bin/uname" "$tmp/bin/launchctl" "$tmp/bin/plutil"
# Failed fresh macOS configure must clean up binaries so retry works.
if FAIL_CONFIGURE=1 bash "$root/install-macos.sh" install >/dev/null 2>&1; then echo 'macOS configure failure should fail'; exit 1; fi
test ! -e "$HOME/.local/bin/device-sync"
test ! -e "$HOME/.local/lib/device-usage-keeper/ccusage"
bash "$root/install-macos.sh" install >/dev/null
grep -q '<key>DEVICE_USAGE_STATE</key><string></string>' "$HOME/Library/LaunchAgents/com.device-usage-keeper.sync.plist"
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.2.3
printf 'v1.3.0\n' > "$tmp/bundle/RELEASE_VERSION"
(cd "$tmp/bundle" && sha256sum device-sync-darwin-arm64 collector.tgz RELEASE_VERSION > SHA256SUMS)
if FAIL_PLUTIL=1 bash "$root/install-macos.sh" update >/dev/null 2>&1; then echo 'macOS update should fail'; exit 1; fi
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.2.3
# Failed first bootout during update must not run a second bootout in cleanup.
: > "$tmp/launchctl.log"
if LAUNCHCTL_LOG="$tmp/launchctl.log" PRINT_RC=0 FAIL_FIRST_BOOTOUT=1 bash "$root/install-macos.sh" update >/dev/null 2>&1; then echo 'macOS bootout failure should fail'; exit 1; fi
test "$(grep -c '^bootout ' "$tmp/launchctl.log")" = 1
# Failed rollback launchctl bootstrap must report incomplete rollback and retain recovery dir.
if FAIL_BOOTSTRAP=1 bash "$root/install-macos.sh" update >"$tmp/mac-rb" 2>&1; then echo 'macOS bootstrap failure should fail'; exit 1; fi
grep -q 'Rollback incomplete' "$tmp/mac-rb"
recovery="$(awk '/Rollback incomplete/ {print $NF}' "$tmp/mac-rb")"
test -d "$recovery" && rm -rf "$recovery"
bash "$root/install-macos.sh" update >/dev/null
test "$(<"$HOME/.local/lib/device-usage-keeper/release-version")" = v1.3.0
# macOS uninstall must fail and retain files on real bootout error, but succeed if already absent.
if FAIL_BOOTOUT_PERM=1 bash "$root/install-macos.sh" uninstall >/dev/null 2>&1; then echo 'macOS uninstall should fail on bootout permission error'; exit 1; fi
test -e "$HOME/.local/bin/device-sync"
BOOTOUT_ABSENT=1 bash "$root/install-macos.sh" uninstall >/dev/null
test ! -e "$HOME/.local/lib/device-usage-keeper/release-version"
test -f "$HOME/.local/state/device-usage-keeper/state.json"
echo 'PASS: mocked macOS release marker install/update/rollback/uninstall'
