#!/bin/bash

set -euo pipefail

# shellcheck disable=SC1091
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

test_tmp=$(mktemp -d)
trap 'rm -rf "$test_tmp"' EXIT

# The orchestrator resolves its own realpath to find the checkout, so the
# real scripts under test are copied (not symlinked) into a fixture checkout
# whose bin/ otherwise holds logging stubs for every privileged or heavy step.
fake_checkout="$test_tmp/checkout"
test_home="$test_tmp/home"
stub_bin="$test_tmp/stubs"
sudo_log="$test_tmp/sudo.log"
sync_log="$test_tmp/sync.log"
call_log="$test_tmp/calls.log"
pacman_conf="$test_tmp/pacman.conf"
omarchy_conf="$test_tmp/omarchy.conf"
system_root="$test_tmp/system-root"
systemctl_state="$test_tmp/systemctl.state"
installed_state="$test_tmp/installed.state"

mkdir -p "$stub_bin" "$test_home" \
  "$fake_checkout/bin" "$fake_checkout/install/helpers" \
  "$fake_checkout/migrations/desktop-overlay" \
  "$fake_checkout/themes/tokyo-night" "$fake_checkout/themes/catppuccin" \
  "$fake_checkout/default/fonts/omarchy" "$fake_checkout/default/bash" \
  "$fake_checkout/default/uwsm/env.d" "$fake_checkout/default/wayland-sessions" \
  "$fake_checkout/default/splash/ui" "$fake_checkout/default/overlay" "$fake_checkout/etc/pam.d" \
  "$fake_checkout/config/hypr" "$fake_checkout/config/foot" \
  "$fake_checkout/config/git" "$fake_checkout/config/tmux" "$system_root"

cp "$ROOT/bin/omarchy-overlay-setup" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-installation-type" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-overlay-stages" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-overlay-register" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-overlay-status" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-dev-setup-desktop" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-cmd-present" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-refresh-config" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-done" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-system-login" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-system-login-recover" "$fake_checkout/bin/"
cp "$ROOT/bin/omarchy-system-wait-drm" "$fake_checkout/bin/"
cp "$ROOT/default/overlay/login-colors" "$fake_checkout/default/overlay/"
# Upstream's after-sleep recovery and wait-for-GPU drop-ins, as shipped.
for login_unit in \
  systemd-suspend.service.d/10-omarchy-login-recover.conf \
  systemd-hibernate.service.d/10-omarchy-login-recover.conf \
  systemd-hybrid-sleep.service.d/10-omarchy-login-recover.conf \
  systemd-suspend-then-hibernate.service.d/10-omarchy-login-recover.conf \
  greetd.service.d/10-omarchy-wait-drm.conf; do
  install -D -m 0644 "$ROOT/etc/systemd/system/$login_unit" "$fake_checkout/etc/systemd/system/$login_unit"
done
cp "$ROOT/install/helpers/runtime-link.sh" "$fake_checkout/install/helpers/"

cat >"$fake_checkout/install/omarchy-desktop.packages" <<'PKGS'
# fixture manifest
# group: core
hyprland
foot # trailing comment

quickshell
ttf-jetbrains-mono-nerd-basic
omarchy-keyring
# group: audio
alsa-utils
# group: files
nautilus
# group: connectivity
bluez
# group: capture
grim
# group: power
brightnessctl
# group: tpm-access
ssh-tpm-agent
# group: display-manager
greetd
PKGS

echo 'lua' >"$fake_checkout/config/hypr/hyprland.lua"
echo 'ini' >"$fake_checkout/config/foot/foot.ini"
echo 'gitconfig' >"$fake_checkout/config/git/config"
echo 'tmux' >"$fake_checkout/config/tmux/tmux.conf"
# The product default names a cloud dictation backend that overlays never seed.
mkdir -p "$fake_checkout/config/omarchy/defaults"
echo 'superwhisper' >"$fake_checkout/config/omarchy/defaults/dictation"
: >"$fake_checkout/default/fonts/omarchy/omarchy.ttf"
: >"$fake_checkout/default/bash/env-bootstrap"
: >"$fake_checkout/default/uwsm/env.d/10-omarchy"
printf '[Desktop Entry]\n' >"$fake_checkout/default/wayland-sessions/omarchy.desktop"
# The login screen's sources name the packaged /usr/share/omarchy tree, as
# upstream's do; the overlay installs copies that name its own.
splash_source="$fake_checkout/default/splash"
printf '#!/bin/bash\nexec Hyprland --config /usr/share/omarchy/default/splash/greeter.lua\n' >"$splash_source/greeter"
echo 'hl.exec_cmd("quickshell --path /usr/share/omarchy/default/splash/ui/greeter.qml")' >"$splash_source/greeter.lua"
printf '#!/bin/bash\necho XKBLAYOUT=us\n' >"$splash_source/layouts"
printf '#!/bin/bash\nexec uwsm start hyprland.desktop\n' >"$splash_source/login-session"
printf 'XDG_SESSION_TYPE DEFAULT=wayland\n' >"$splash_source/login-session.env"
echo 'session: ["/usr/share/omarchy/default/splash/login-session"]' >"$splash_source/ui/greeter.qml"
echo 'Splash {}' >"$splash_source/ui/Splash.qml"
# The boot splash's pieces stay behind.
printf '#!/usr/bin/ash\n' >"$splash_source/ui-launch"
chmod +x "$splash_source/greeter" "$splash_source/layouts" "$splash_source/login-session" "$splash_source/ui-launch"
printf 'session required pam_env.so conffile=/usr/share/omarchy/default/splash/login-session.env readenv=0\n' \
  >"$fake_checkout/etc/pam.d/omarchy-login"
cp "$ROOT/etc/pam.d/greetd-greeter" "$fake_checkout/etc/pam.d/greetd-greeter"
echo 'about branding' >"$fake_checkout/icon.txt"
echo 'screensaver branding' >"$fake_checkout/logo.txt"
: >"$fake_checkout/migrations/desktop-overlay/100-existing.sh"

# Voxtype is installed here, so its dictation backend is the one config keeps.
printf '#!/bin/bash\n' >"$stub_bin/voxtype"
chmod +x "$stub_bin/voxtype"

cat >"$stub_bin/sudo" <<'SH'
#!/bin/bash
# One line per command, a multi-line script included.
command_line="$*"
printf '%s\n' "${command_line//$'\n'/ }" >>"$OMARCHY_TEST_SUDO_LOG"
if [[ $1 == "pacman-key" && $2 == "--list-keys" && ${OMARCHY_TEST_KEY_PRESENT:-0} == 0 ]]; then
  exit 1
fi
# An interrupted or failing privileged write: the matching command fails, or
# with FAIL_AFTER the one right after the matching command, as if interrupted
# between the two.
if [[ -n ${OMARCHY_TEST_SUDO_FAIL:-} && "$*" =~ $OMARCHY_TEST_SUDO_FAIL ]]; then
  exit 1
fi
if [[ -n ${OMARCHY_TEST_SUDO_FAIL_AFTER:-} ]]; then
  if [[ -e $OMARCHY_TEST_SUDO_LOG.fail-next ]]; then
    rm -f "$OMARCHY_TEST_SUDO_LOG.fail-next"
    exit 1
  fi
  if [[ "$*" =~ $OMARCHY_TEST_SUDO_FAIL_AFTER ]]; then
    touch "$OMARCHY_TEST_SUDO_LOG.fail-next"
  fi
fi
case "$1" in
  pacman)
    if [[ ${OMARCHY_TEST_PACMAN_MUTATES:-0} == "1" ]]; then
      "$@"
    fi
    exit
    ;;
  cat|cp|find|install|ln|mv|rm|sh|sync|systemctl|tee|test)
    OMARCHY_TEST_VIA_SUDO=1 "$@"
    exit
    ;;
esac
if [[ ! -t 0 ]]; then
  cat >/dev/null
fi
SH

printf '#!/bin/bash\nexit 0\n' >"$stub_bin/fc-cache"

cat >"$stub_bin/pacman" <<'SH'
#!/bin/bash
if [[ $1 == "-Qq" ]]; then
  shift
  result=0
  for requested in "$@"; do
    if "$0" -Q "$requested"; then
      echo "$requested"
    else
      result=1
    fi
  done
  exit "$result"
fi
if [[ ( $1 == "-Q" || $1 == "-Qq" ) && -n ${2:-} ]]; then
  for installed in ${OMARCHY_TEST_PRODUCT_INSTALLED:-}; do
    if [[ $2 == "$installed" ]]; then
      exit 0
    fi
  done
  for installed in ${OMARCHY_TEST_INSTALLED_PACKAGES:-}; do
    if [[ $2 == "$installed" ]]; then
      exit 0
    fi
  done
  if [[ -f ${OMARCHY_TEST_INSTALLED_STATE:-} ]] && grep -Fxq "$2" "$OMARCHY_TEST_INSTALLED_STATE"; then
    exit 0
  fi
  exit 1
fi
if [[ $1 == "-Syu" ]]; then
  for package in "$@"; do
    [[ $package == -* ]] || printf '%s\n' "$package" >>"$OMARCHY_TEST_INSTALLED_STATE"
  done
fi
exit 0
SH

# Units are "<name>=enabled|disabled|missing" lines in the state file. Enabling
# a display manager takes the display-manager.service alias in the fake root,
# and, as systemd does, only --force takes it from another unit.
cat >"$stub_bin/systemctl" <<'SH'
#!/bin/bash
state="$OMARCHY_TEST_SYSTEMCTL_STATE"
alias_path="$OMARCHY_TEST_SYSTEM_ROOT/etc/systemd/system/display-manager.service"
force=0
args=()
for arg in "$@"; do
  if [[ $arg == "--force" ]]; then
    force=1
  else
    args+=("$arg")
  fi
done
set -- "${args[@]}"
unit="${@: -1}"
unit="${unit%.service}"
alias_owner=""
if [[ -L $alias_path ]]; then
  alias_owner=$(basename "$(readlink "$alias_path")" .service)
fi
case "$1" in
  get-default)
    # Fails, printing nothing, after OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP answers.
    if [[ -n ${OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP:-} ]]; then
      printf 'x' >>"$state.get-default-calls"
      if (( $(wc -c <"$state.get-default-calls") > OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP )); then
        exit 1
      fi
    fi
    sed -n 's/^default=//p' "$state"
    ;;
  is-enabled)
    # A query systemctl cannot answer prints nothing.
    if [[ -n ${OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL:-} && $unit == "${OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL%.service}" ]]; then
      exit 1
    fi
    if grep -qx "$unit=enabled" "$state"; then
      [[ $2 == "--quiet" ]] || echo enabled
      exit 0
    elif grep -qx "$unit=missing" "$state"; then
      [[ ${2:-} == "--quiet" ]] || echo not-found
      exit 1
    elif grep -qx "$unit=linked" "$state"; then
      # On the search path, not enabled.
      [[ ${2:-} == "--quiet" ]] || echo linked
      exit 1
    else
      [[ ${2:-} == "--quiet" ]] || echo disabled
      exit 1
    fi
    ;;
  enable)
    grep -Eqx "$unit=(enabled|disabled|linked)" "$state" || exit 1
    if [[ -n $alias_owner && $alias_owner != "$unit" ]] && (( ! force )); then
      exit 1
    fi
    mkdir -p "${alias_path%/*}"
    ln -sfn "/usr/lib/systemd/system/$unit.service" "$alias_path"
    sed -i "s/^$unit=.*/$unit=enabled/" "$state"
    ;;
  disable)
    grep -Eqx "$unit=(enabled|disabled|linked)" "$state" || exit 1
    if [[ $alias_owner == "$unit" ]]; then
      rm -f "$alias_path"
    fi
    sed -i "s/^$unit=.*/$unit=disabled/" "$state"
    ;;
  set-default)
    sed -i "s/^default=.*/default=$2/" "$state"
    ;;
esac
SH

# The user's own flushes (transaction records, migration markers) are logged
# apart from privileged commands, and can fail on demand: OMARCHY_TEST_SYNC_FAIL
# matches the command, skipping the first OMARCHY_TEST_SYNC_FAIL_SKIP matches.
cat >"$stub_bin/sync" <<'SH'
#!/bin/bash
if [[ -z ${OMARCHY_TEST_VIA_SUDO:-} ]]; then
  printf 'sync %s\n' "$*" >>"$OMARCHY_TEST_SYNC_LOG"
  if [[ -n ${OMARCHY_TEST_SYNC_FAIL:-} && "sync $*" =~ $OMARCHY_TEST_SYNC_FAIL ]]; then
    printf 'x' >>"$OMARCHY_TEST_SYNC_LOG.matches"
    if (( $(wc -c <"$OMARCHY_TEST_SYNC_LOG.matches") > ${OMARCHY_TEST_SYNC_FAIL_SKIP:-0} )); then
      exit 1
    fi
  fi
fi
exec /usr/bin/sync "$@"
SH

# A listing that fails on demand, as an unreadable directory would.
cat >"$stub_bin/find" <<'SH'
#!/bin/bash
if [[ -n ${OMARCHY_TEST_FIND_FAIL:-} && "find $*" =~ $OMARCHY_TEST_FIND_FAIL ]]; then
  echo "find: injected failure" >&2
  exit 1
fi
exec /usr/bin/find "$@"
SH

# The real visudo checks the rendered grant where it is installed.
cat >"$stub_bin/visudo" <<'SH'
#!/bin/bash
if [[ -x /usr/bin/visudo ]]; then
  exec /usr/bin/visudo "$@"
fi
SH

cat >"$stub_bin/xdg-mime" <<'SH'
#!/bin/bash
printf 'xdg-mime %s\n' "$*" >>"$OMARCHY_TEST_CALL_LOG"
SH

cat >"$fake_checkout/bin/omarchy-dev-link" <<'SH'
#!/bin/bash
printf 'dev-link %s\n' "$*" >>"$OMARCHY_TEST_CALL_LOG"
printf 'export OMARCHY_PATH=%s\n' "$1" >"$OMARCHY_OVERLAY_SETUP_OMARCHY_CONF"
SH

cat >"$fake_checkout/bin/omarchy-apply-lock" <<'SH'
#!/bin/bash
printf 'apply-lock\n' >>"$OMARCHY_TEST_CALL_LOG"
SH

cat >"$fake_checkout/bin/omarchy-theme-set" <<'SH'
#!/bin/bash
printf 'theme-set %s headless=%s\n' "$1" "${OMARCHY_THEME_HEADLESS:-0}" >>"$OMARCHY_TEST_CALL_LOG"
SH

cat >"$fake_checkout/bin/omarchy-theme-set-splash" <<'SH'
#!/bin/bash
printf 'theme-set-splash installation=%s\n' "${OMARCHY_INSTALLATION_CONF_PATH:-}" >>"$OMARCHY_TEST_CALL_LOG"
SH

cat >"$fake_checkout/bin/omarchy-theme-set-gnome" <<'SH'
#!/bin/bash
printf 'theme-set-gnome\n' >>"$OMARCHY_TEST_CALL_LOG"
SH

cat >"$fake_checkout/bin/omarchy-sudo-keepalive" <<'SH'
#!/bin/bash
sudo -v
printf 'sudo-keepalive\n' >>"$OMARCHY_TEST_CALL_LOG"
SH

chmod +x "$stub_bin"/* "$fake_checkout/bin"/*

run_setup() {
  # Each run counts its own matches and get-default answers.
  rm -f "$sync_log.matches" "$systemctl_state.get-default-calls"
  env -i HOME="$test_home" PATH="$stub_bin:/usr/bin" \
    OMARCHY_TEST_SUDO_LOG="$sudo_log" OMARCHY_TEST_CALL_LOG="$call_log" \
    OMARCHY_TEST_PRODUCT_INSTALLED="${OMARCHY_TEST_PRODUCT_INSTALLED:-}" \
    OMARCHY_TEST_INSTALLED_PACKAGES="${OMARCHY_TEST_INSTALLED_PACKAGES:-}" \
    OMARCHY_TEST_KEY_PRESENT="${OMARCHY_TEST_KEY_PRESENT:-0}" \
    OMARCHY_TEST_INSTALLED_STATE="$installed_state" \
    OMARCHY_TEST_PACMAN_MUTATES="${OMARCHY_TEST_PACMAN_MUTATES:-0}" \
    OMARCHY_TEST_SYSTEMCTL_STATE="$systemctl_state" \
    OMARCHY_TEST_SYSTEM_ROOT="$system_root" \
    OMARCHY_TEST_SUDO_FAIL="${OMARCHY_TEST_SUDO_FAIL:-}" \
    OMARCHY_TEST_SUDO_FAIL_AFTER="${OMARCHY_TEST_SUDO_FAIL_AFTER:-}" \
    OMARCHY_TEST_SYNC_LOG="$sync_log" \
    OMARCHY_TEST_SYNC_FAIL="${OMARCHY_TEST_SYNC_FAIL:-}" \
    OMARCHY_TEST_SYNC_FAIL_SKIP="${OMARCHY_TEST_SYNC_FAIL_SKIP:-0}" \
    OMARCHY_TEST_FIND_FAIL="${OMARCHY_TEST_FIND_FAIL:-}" \
    OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL="${OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL:-}" \
    OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP="${OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP:-}" \
    OMARCHY_UPDATE_UNATTENDED="${OMARCHY_UPDATE_UNATTENDED:-0}" \
    OMARCHY_OVERLAY_SETUP_PACMAN_CONF="$pacman_conf" \
    OMARCHY_OVERLAY_SETUP_OMARCHY_CONF="$omarchy_conf" \
    OMARCHY_OVERLAY_SETUP_SYSTEM_ROOT="$system_root" \
    bash "$fake_checkout/bin/omarchy-overlay-setup" "$@"
}

# The line number of the first privileged command matching $2 after line $1
# of the sudo log, empty when there is none.
log_line_after() {
  awk -v start="$1" -v pattern="$2" 'NR > start && $0 ~ pattern { print NR; exit }' "$sudo_log"
}

# Asserts that the privileged commands matching $1, $2, ... happen in that
# order, each one the first match after the one before.
assert_log_order() {
  local description="$1" pattern line=0 next
  shift
  for pattern in "$@"; do
    next=$(log_line_after "$line" "$pattern")
    [[ -n $next ]] || fail "$description" "missing after line $line: $pattern"$'\n'"$(<"$sudo_log")"
    line=$next
  done
}

# A root-owned file published durably takes four privileged steps: install a
# temporary copy, flush it, rename it into place, and flush its directory.
published_file=4

reset_run() {
  rm -rf "$test_home"
  mkdir -p "$test_home"
  rm -rf "$system_root"
  mkdir -p "$system_root"
  rm -f "$omarchy_conf"
  rm -f "$installed_state"
  printf 'sddm=disabled\ngreetd=disabled\ndefault=graphical.target\n' >"$systemctl_state"
  : >"$sudo_log"
  : >"$call_log"
  : >"$sync_log"
  rm -f "$sync_log.matches"
}

seed_registration() {
  local stages="$1"
  mkdir -p "$system_root/etc/omarchy"
  printf 'OMARCHY_INSTALLATION=desktop_overlay\nOMARCHY_DESKTOP_OWNER=%s\nOMARCHY_DESKTOP_STAGES=%s\n' \
    "$(id -un)" "$stages" >"$system_root/etc/omarchy/installation.conf"
}

seed_config_prerequisites() {
  printf 'export OMARCHY_PATH=%s\n' "$fake_checkout" >"$omarchy_conf"
  mkdir -p \
    "$test_home/.config/hypr" \
    "$test_home/.config/omarchy/branding" \
    "$test_home/.config/btop/themes" \
    "$test_home/.config/uwsm/env.d" \
    "$test_home/.local/state/omarchy/done"
  : >"$test_home/.config/hypr/hyprland.lua"
  : >"$test_home/.config/omarchy/branding/about.txt"
  : >"$test_home/.config/omarchy/branding/screensaver.txt"
  : >"$test_home/.local/state/omarchy/done/first-run-user"
  ln -s "$test_home/generated-btop.theme" "$test_home/.config/btop/themes/current.theme"
  cat >"$test_home/.config/uwsm/env.d/10-omarchy" <<'ENV'
# Written by omarchy-overlay-setup. uwsm doesn't source /etc/profile.d,
# so resolve OMARCHY_PATH, then load the packaged session environment
# (session defaults, user overrides, mise activation) from the checkout.
[ -r /etc/omarchy.conf ] && . /etc/omarchy.conf
[ -r "${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/env-bootstrap" ] && . "${OMARCHY_PATH:-/usr/share/omarchy}/default/bash/env-bootstrap"
[ -r "${OMARCHY_PATH:-/usr/share/omarchy}/default/uwsm/env.d/10-omarchy" ] && . "${OMARCHY_PATH:-/usr/share/omarchy}/default/uwsm/env.d/10-omarchy"
ENV
}

seed_display_manager_prerequisites() {
  seed_registration core,link,config
  seed_config_prerequisites
}

# --- No stage or an unknown stage is a usage error, not a silent default.
reset_run
if run_setup >/dev/null 2>&1; then
  fail "running without a stage is refused"
fi
if run_setup frobnicate >/dev/null 2>&1; then
  fail "an unknown stage is refused"
fi
[[ ! -s $sudo_log ]] || fail "usage errors happen before sudo" "$(<"$sudo_log")"
pass "missing or unknown stages are usage errors before sudo"

# --- Checkout entry points locate their sibling orchestrator without relying
# on a link stage having already put the checkout's bin directory on PATH.
for wrapper in omarchy-dev-setup-desktop omarchy-overlay-register omarchy-overlay-status; do
  wrapper_output=$(env -i HOME="$test_home" PATH=/usr/bin bash "$fake_checkout/bin/$wrapper" --help)
  grep -q '^Usage: omarchy-overlay-setup ' <<<"$wrapper_output" ||
    fail "$wrapper cannot launch the sibling setup command before PATH is configured" "$wrapper_output"
done
if env -i HOME="$test_home" PATH=/usr/bin bash "$fake_checkout/bin/omarchy-overlay-status" unknown-stage >/dev/null 2>&1; then
  fail "the overlay status wrapper silently drops its arguments"
fi
pass "checkout wrappers work before link and forward their arguments"

# --- Theme validation happens before sudo, covering the full theme-set rules.
for bad_theme in '<div>' '..' 'nested/theme' 'no-such-theme'; do
  reset_run
  if run_setup config --theme "$bad_theme" >/dev/null 2>&1; then
    fail "theme '$bad_theme' is rejected"
  fi
  if [[ -s $sudo_log ]]; then
    fail "theme '$bad_theme' is rejected before sudo runs" "$(<"$sudo_log")"
  fi
done
pass "invalid themes are rejected before sudo or any system change"

# --- A checkout without the manifest is refused.
reset_run
mv "$fake_checkout/install/omarchy-desktop.packages" "$test_tmp/manifest.stash"
if run_setup core >/dev/null 2>&1; then
  fail "a checkout without the desktop manifest is refused"
fi
mv "$test_tmp/manifest.stash" "$fake_checkout/install/omarchy-desktop.packages"
pass "a checkout without the desktop manifest is refused"

# --- A system with the product packages installed is refused before sudo.
for product_pkg in omarchy omarchy-dev omarchy-settings omarchy-settings-dev; do
  reset_run
  if OMARCHY_TEST_PRODUCT_INSTALLED=$product_pkg run_setup core >/dev/null 2>&1; then
    fail "a system with $product_pkg installed is refused"
  fi
  if [[ -s $sudo_log ]]; then
    fail "the $product_pkg refusal happens before sudo" "$(<"$sudo_log")"
  fi
done
pass "systems with Omarchy product packages installed are refused before sudo"

# --- Root invocation is refused outright.
if command -v fakeroot >/dev/null 2>&1; then
  reset_run
  if fakeroot bash "$fake_checkout/bin/omarchy-overlay-setup" core >/dev/null 2>&1; then
    fail "running as root is refused"
  fi
  pass "running as root is refused"
fi

# --- status is read-only: no sudo, no writes, reports the missing pieces.
reset_run
status_output=$(run_setup status)
[[ ! -s $sudo_log ]] || fail "status never uses sudo" "$(<"$sudo_log")"
[[ ! -e $test_home/.config ]] || fail "status writes nothing to \$HOME"
grep -q 'core: 5 of 5 packages missing' <<<"$status_output" || fail "status reports missing core packages" "$status_output"
grep -q 'link: not linked' <<<"$status_output" || fail "status reports the missing link" "$status_output"
grep -q 'config: not seeded' <<<"$status_output" || fail "status reports unseeded config" "$status_output"
pass "status is read-only and reports missing stages"

# The compatibility status command remains diagnostic on a packaged product;
# it must not mislabel the product descriptor as a repairable overlay failure.
reset_run
mkdir -p "$system_root/etc/omarchy"
printf 'OMARCHY_INSTALLATION=product\n' >"$system_root/etc/omarchy/installation.conf"
status_output=$(OMARCHY_TEST_PRODUCT_INSTALLED=omarchy run_setup status)
grep -q 'installation:  packaged Omarchy product' <<<"$status_output" ||
  fail "overlay status does not identify a packaged product" "$status_output"
grep -q 'desktop overlay not applicable' <<<"$status_output" ||
  fail "overlay status presents a product as an invalid overlay" "$status_output"
if grep -q 'repair' <<<"$status_output"; then
  fail "overlay status tells a product system to convert itself into an overlay" "$status_output"
fi
[[ ! -s $sudo_log ]] || fail "product status is not read-only" "$(<"$sudo_log")"
pass "overlay status reports product systems without an overlay repair hint"

# --- config depends on link.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
if run_setup config >/dev/null 2>&1; then
  fail "config without link is refused"
fi
config_err=$(run_setup config 2>&1 || true)
grep -q "register an existing overlay" <<<"$config_err" ||
  fail "the config-without-link error names the link stage" "$config_err"
pass "config requires link and says so"

# --- An omarchy.conf pointing at a different checkout is not a valid link.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
printf 'export OMARCHY_PATH=/definitely/wrong\n' >"$omarchy_conf"
seed_registration core,link
if OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup config >/dev/null 2>&1; then
  fail "config with a mislinked omarchy.conf is refused"
fi
mislink_err=$(OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup config 2>&1 || true)
grep -q "points at /definitely/wrong, not this checkout" <<<"$mislink_err" ||
  fail "the mislink error names the wrong path" "$mislink_err"
if OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup audio >/dev/null 2>&1; then
  fail "a non-link setup stage can extend a ledger from the wrong checkout"
fi
status_output=$(run_setup status)
grep -q 'link: points at /definitely/wrong, not this checkout' <<<"$status_output" ||
  fail "status reports a mislinked checkout" "$status_output"
pass "an omarchy.conf pointing elsewhere is reported and refused, not accepted"

# --- --no-session-entry cannot silently no-op an explicit session-entry run.
reset_run
if run_setup session-entry --no-session-entry >/dev/null 2>&1; then
  fail "session-entry with --no-session-entry is refused instead of a silent no-op"
fi
[[ ! -s $sudo_log ]] || fail "the contradictory flag combination fails before sudo" "$(<"$sudo_log")"
pass "session-entry plus --no-session-entry is refused"

reset_run
if run_setup display-manager --no-session-entry >/dev/null 2>&1; then
  fail "display-manager accepts --no-session-entry"
fi
[[ ! -s $sudo_log ]] || fail "the display-manager session-entry conflict fails before sudo" "$(<"$sudo_log")"
pass "display-manager cannot be separated from the session entry it launches"

# --- Dependency failures are preflighted before a selected package stage acts.
reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
if run_setup core config >/dev/null 2>&1; then
  fail "core plus config without link is refused"
fi
[[ ! -s $sudo_log ]] || fail "core plus config fails before sudo or pacman" "$(<"$sudo_log")"
pass "stage dependencies are validated before package or system changes"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
if run_setup lock >/dev/null 2>&1; then
  fail "a non-core stage without core is refused"
fi
[[ ! -s $sudo_log ]] || fail "a missing core dependency fails before sudo" "$(<"$sudo_log")"
pass "non-core stages require the core package stage"

# An existing checkout link with no descriptor is the legacy monolithic setup,
# not a fresh staged install. Do not create a core-only ledger that immediately
# makes its already-installed config unreachable through the staged interface.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
printf 'export OMARCHY_PATH=%s\n' "$fake_checkout" >"$omarchy_conf"
if run_setup core >"$test_tmp/legacy-core.out" 2>"$test_tmp/legacy-core.err"; then
  fail "setup core creates a partial ledger over an existing checkout desktop"
fi
grep -q '^  ./bin/omarchy-overlay-register core link config audio files connectivity capture power lock session-entry display-manager$' "$test_tmp/legacy-core.err" ||
  fail "legacy checkout refusal does not lead with the complete adoption command" "$(<"$test_tmp/legacy-core.err")"
grep -qi 'omit stages that are not installed' "$test_tmp/legacy-core.err" ||
  fail "legacy checkout refusal does not explain how to tailor registration" "$(<"$test_tmp/legacy-core.err")"
[[ ! -s $sudo_log ]] || fail "legacy checkout detection happens after system changes" "$(<"$sudo_log")"
[[ ! -e $system_root/etc/omarchy/installation.conf ]] || fail "legacy checkout refusal writes a partial descriptor"
pass "legacy checkout desktops are directed to one-step adoption before setup"

# --- Config writes user state plus the root-owned stage ledger once core and
# link are already recorded.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
printf 'export OMARCHY_PATH=%s\n' "$fake_checkout" >"$omarchy_conf"
seed_registration core,link
mkdir -p "$test_home/.config/omarchy/branding"
echo 'custom about branding' >"$test_home/.config/omarchy/branding/about.txt"
echo 'custom screensaver branding' >"$test_home/.config/omarchy/branding/screensaver.txt"
OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup config >/dev/null
if (( $(wc -l <"$sudo_log") != 1 + published_file )); then
  fail "config uses sudo only to validate credentials and update the stage ledger" "$(<"$sudo_log")"
fi
grep -qx 'sudo-keepalive' "$call_log" ||
  fail "config does not keep its sudo credential alive through the final ledger write" "$(<"$call_log")"
btop_theme_link="$test_home/.config/btop/themes/current.theme"
[[ -L $btop_theme_link ]] || fail "config creates the btop current-theme symlink"
[[ $(readlink "$btop_theme_link") == "$test_home/.local/state/omarchy/current/theme/btop.theme" ]] ||
  fail "btop current-theme symlink targets the generated Omarchy theme" "$(readlink "$btop_theme_link")"
grep -qx 'custom about branding' "$test_home/.config/omarchy/branding/about.txt" ||
  fail "config preserves existing About branding"
grep -qx 'custom screensaver branding' "$test_home/.config/omarchy/branding/screensaver.txt" ||
  fail "config preserves existing screensaver branding"
pass "config preserves custom branding, links btop to the theme, and records completion"
grep -qx 'theme-set-gnome' "$call_log" ||
  fail "config synchronizes the generated theme to GTK applications" "$(<"$call_log")"

# --- Invalid branding targets are refused before config writes begin. A
# successful config stage must never leave a runtime path it knows is broken.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
printf 'export OMARCHY_PATH=%s\n' "$fake_checkout" >"$omarchy_conf"
seed_registration core,link
mkdir -p "$test_home/.config/omarchy/branding"
ln -s "$test_home/missing-branding" "$test_home/.config/omarchy/branding/screensaver.txt"
if OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup config >/dev/null 2>&1; then
  fail "config accepts a dangling screensaver-branding symlink"
fi
[[ ! -e $test_home/.local/share/fonts/omarchy.ttf ]] || fail "branding validation happens before config writes"
pass "config refuses broken branding targets before modifying user config"

# --- core alone: repo plus core packages, nothing user-level.
reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
run_setup core >/dev/null
grep -qx "pacman -Syu --needed hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" "$sudo_log" ||
  fail "core installs exactly the comment-stripped core group" "$(<"$sudo_log")"
grep -q "tee -a $pacman_conf" "$sudo_log" || fail "core adds the repo stanza when missing" "$(<"$sudo_log")"
grep -qx 'SigLevel = Required DatabaseOptional' "$pacman_conf" ||
  fail "core requires Omarchy package signatures while permitting the unsigned repository database" "$(<"$pacman_conf")"
grep -qx "pacman-key --recv-keys 40DFB630FF42BCFFB047046CF0134EE680CAC571 --keyserver keys.openpgp.org" "$sudo_log" ||
  fail "core imports only the pinned Omarchy signing key" "$(<"$sudo_log")"
grep -qx "pacman-key --lsign-key 40DFB630FF42BCFFB047046CF0134EE680CAC571" "$sudo_log" ||
  fail "core locally trusts the pinned Omarchy signing key" "$(<"$sudo_log")"
if (( $(wc -l <"$sudo_log") != 7 + published_file )); then
  fail "core makes exactly seven direct sudo invocations and the stage ledger's publication" "$(<"$sudo_log")"
fi
grep -qx 'sudo-keepalive' "$call_log" || fail "core starts the sudo keepalive for its package transaction" "$(<"$call_log")"
(( $(wc -l <"$call_log") == 1 )) || fail "core runs no link, lock, or theme steps" "$(<"$call_log")"
[[ ! -e $test_home/.config ]] || fail "core writes nothing to \$HOME"
pass "core installs its package group with sudo keepalive and nothing else"

# A freshly recorded core-only overlay has no runtime link yet. The next
# piecemeal stage must be able to classify that descriptor, establish the link,
# and extend the ledger without requiring a new shell first.
: >"$sudo_log"
: >"$call_log"
OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup link >/dev/null
expected_descriptor=$'OMARCHY_INSTALLATION=desktop_overlay\nOMARCHY_DESKTOP_OWNER='"$(id -un)"$'\nOMARCHY_DESKTOP_STAGES=core,link'
[[ $(<"$system_root/etc/omarchy/installation.conf") == "$expected_descriptor" ]] ||
  fail "link extends a core-only overlay ledger" "$(<"$system_root/etc/omarchy/installation.conf")"
grep -qx "tee $omarchy_conf" "$sudo_log" ||
  fail "link writes the runtime checkout immediately after a core-only setup" "$(<"$sudo_log")"
pass "piecemeal core then link setup works without restarting the shell"

# --- A key already present in pacman's keyring is pinned and locally trusted
# without another network retrieval.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
OMARCHY_TEST_KEY_PRESENT=1 run_setup core >/dev/null
grep -qx "pacman-key --list-keys 40DFB630FF42BCFFB047046CF0134EE680CAC571" "$sudo_log" ||
  fail "core checks the complete pinned fingerprint" "$(<"$sudo_log")"
if grep -q "pacman-key --recv-keys" "$sudo_log"; then
  fail "core does not retrieve a signing key that is already present" "$(<"$sudo_log")"
fi
grep -qx "pacman-key --lsign-key 40DFB630FF42BCFFB047046CF0134EE680CAC571" "$sudo_log" ||
  fail "core locally trusts the existing pinned key" "$(<"$sudo_log")"
pass "core reuses an existing exact Omarchy signing key without retrieving it"

# --- The full Arch font package is a functional superset of Omarchy's basic
# package. Preserve it rather than provoking pacman to remove it as a conflict.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
font_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="ttf-jetbrains-mono-nerd" run_setup core)
grep -qx "pacman -Syu --needed hyprland foot quickshell omarchy-keyring" "$sudo_log" ||
  fail "core omits the conflicting basic font when the full font is installed" "$(<"$sudo_log")"
grep -q 'preserving installed package: ttf-jetbrains-mono-nerd' <<<"$font_output" ||
  fail "core reports that it preserves the installed full font" "$font_output"
status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="ttf-jetbrains-mono-nerd" run_setup status)
grep -q 'core: 4 of 5 packages missing' <<<"$status_output" ||
  fail "status counts the full font as satisfying the basic requirement" "$status_output"
pass "core preserves an installed full JetBrains Mono Nerd Font package"

# --- register adopts a fully probed pre-existing overlay without replaying
# installation work. This is the one-time transition used by existing hosts.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_config_prerequisites
core_packages="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register core link config >/dev/null
descriptor="$system_root/etc/omarchy/installation.conf"
expected_descriptor=$'OMARCHY_INSTALLATION=desktop_overlay\nOMARCHY_DESKTOP_OWNER='"$(id -un)"$'\nOMARCHY_DESKTOP_STAGES=core,link,config'
[[ $(<"$descriptor") == "$expected_descriptor" ]] || fail "registration writes the canonical root-owned stage ledger" "$(<"$descriptor")"
[[ ! -s $call_log ]] || fail "registration replays no setup actions" "$(<"$call_log")"
if (( $(wc -l <"$sudo_log") != 1 + published_file )); then
  fail "registration uses sudo only for validation and descriptor installation" "$(<"$sudo_log")"
fi
[[ -f $test_home/.local/state/omarchy/desktop-overlay-migrations/100-existing.sh ]] || fail "registration establishes the separate overlay migration baseline"
[[ -f $test_home/.local/state/omarchy/desktop-overlay-migrations/.baseline-established ]] || fail "registration records that its migration baseline was established"
pass "registration records an existing overlay only after every selected stage probes successfully"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register link >"$test_tmp/register-link.out" 2>"$test_tmp/register-link.err"; then
  fail "registration accepts link without core and writes an unusable ledger"
fi
grep -q "registering 'link' also requires the core stage" "$test_tmp/register-link.err" ||
  fail "link-only registration explains its missing core dependency" "$(<"$test_tmp/register-link.err")"
[[ ! -e $system_root/etc/omarchy/installation.conf ]] || fail "link-only registration writes a descriptor"
pass "registration cannot write a link-only ledger that every overlay command rejects"

# --- An explicit repair replaces invalid or stale descriptors, but only after
# the requested stages pass the same adoption probes as normal registration.
for broken_descriptor in \
  'not-an-assignment' \
  'OMARCHY_INSTALLATION=product'; do
  reset_run
  printf '[omarchy]\nServer = x\n' >"$pacman_conf"
  mkdir -p "$system_root/etc/omarchy"
  printf '%s\n' "$broken_descriptor" >"$system_root/etc/omarchy/installation.conf"
  OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register --repair core >/dev/null
  grep -qx 'OMARCHY_INSTALLATION=desktop_overlay' "$system_root/etc/omarchy/installation.conf" ||
    fail "register --repair did not replace a broken descriptor" "$(<"$system_root/etc/omarchy/installation.conf")"
  grep -qx "OMARCHY_DESKTOP_OWNER=$(id -un)" "$system_root/etc/omarchy/installation.conf" ||
    fail "register --repair did not record the current owner" "$(<"$system_root/etc/omarchy/installation.conf")"
  grep -qx 'OMARCHY_DESKTOP_STAGES=core' "$system_root/etc/omarchy/installation.conf" ||
    fail "register --repair did not write the probed stage ledger" "$(<"$system_root/etc/omarchy/installation.conf")"
  [[ -f $test_home/.local/state/omarchy/desktop-overlay-migrations/100-existing.sh ]] ||
    fail "first overlay registration through repair did not baseline existing migrations"
  [[ -f $test_home/.local/state/omarchy/desktop-overlay-migrations/.baseline-established ]] ||
    fail "first overlay registration through repair did not write its baseline sentinel"
done
pass "register --repair establishes a baseline whenever its sentinel is absent"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
mkdir -p "$system_root/etc/omarchy" "$test_home/.local/state/omarchy/desktop-overlay-migrations"
printf 'not-an-assignment\n' >"$system_root/etc/omarchy/installation.conf"
touch "$test_home/.local/state/omarchy/desktop-overlay-migrations/.baseline-established"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register --repair core >/dev/null
[[ ! -e $test_home/.local/state/omarchy/desktop-overlay-migrations/100-existing.sh ]] ||
  fail "repair re-baselines migrations despite an existing sentinel"
pass "register --repair preserves pending migrations when the baseline sentinel exists"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_config_prerequisites
mkdir -p "$system_root/usr/local/share/wayland-sessions"
cp "$fake_checkout/default/wayland-sessions/omarchy.desktop" "$system_root/usr/local/share/wayland-sessions/omarchy.desktop"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup register core link config display-manager >"$test_tmp/register-dm.out" 2>"$test_tmp/register-dm.err"; then
  fail "registration accepts display-manager packages without the configured greeter"
fi
grep -q "greetd login screen is not fully configured" "$test_tmp/register-dm.err" ||
  fail "display-manager registration reports incomplete greeter state" "$(<"$test_tmp/register-dm.err")"
[[ ! -s $sudo_log ]] || fail "failed display-manager registration happens before sudo" "$(<"$sudo_log")"
pass "display-manager registration proves the greeter configuration, not only its packages"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core,audio,files
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup packages core audio files >/dev/null
grep -qx 'pacman -Syu --needed --noconfirm alsa-utils nautilus' "$sudo_log" ||
  fail "package reconciliation uses one transaction for the recorded package stages" "$(<"$sudo_log")"
grep -qx "pacman-key --list-keys 40DFB630FF42BCFFB047046CF0134EE680CAC571" "$sudo_log" ||
  fail "package reconciliation does not verify its pinned signing key" "$(<"$sudo_log")"
if grep -q "tee -a $pacman_conf\|xdg-mime\|install -Dm644.*installation.conf" "$sudo_log" "$call_log"; then
  fail "package reconciliation rewrites a present repository, file-stage preference, or ledger" "sudo:\n$(<"$sudo_log")\ncalls:\n$(<"$call_log")"
fi
if run_setup packages capture >/dev/null 2>&1; then
  fail "package reconciliation accepts an unrecorded stage"
fi
pass "package reconciliation is ledger-limited, noninteractive, and has no stage-file side effects"

reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
seed_registration core
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup packages core >/dev/null
grep -qx 'pacman -Syu --needed --noconfirm' "$sudo_log" ||
  fail "satisfied requirements still receive a full upgrade without explicit replacement targets" "$(<"$sudo_log")"
grep -qx '\[omarchy\]' "$pacman_conf" || fail "package reconciliation does not restore a missing Omarchy repository"
repo_line=$(grep -n "tee -a $pacman_conf" "$sudo_log" | cut -d: -f1)
key_line=$(grep -n 'pacman-key --lsign-key' "$sudo_log" | cut -d: -f1)
pacman_line=$(grep -n '^pacman -Syu' "$sudo_log" | cut -d: -f1)
(( repo_line < key_line && key_line < pacman_line )) ||
  fail "package reconciliation does not restore repository, key, then packages in order" "$(<"$sudo_log")"
pass "package reconciliation restores a missing repository and pinned signing key"

# An invalid descriptor cannot block restoration of missing core packages.
# Repair installs and verifies core first, then replaces only the bad ledger.
reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
mkdir -p "$system_root/etc/omarchy"
printf 'not-an-assignment\n' >"$system_root/etc/omarchy/installation.conf"
OMARCHY_TEST_PACMAN_MUTATES=1 run_setup core --repair >/dev/null
expected_descriptor=$'OMARCHY_INSTALLATION=desktop_overlay\nOMARCHY_DESKTOP_OWNER='"$(id -un)"$'\nOMARCHY_DESKTOP_STAGES=core'
[[ $(<"$system_root/etc/omarchy/installation.conf") == "$expected_descriptor" ]] ||
  fail "setup core --repair did not replace the invalid descriptor with its verified stage" "$(<"$system_root/etc/omarchy/installation.conf")"
compgen -G "$system_root/etc/omarchy/installation.conf.omarchy-overlay-repair.*.bak" >/dev/null ||
  fail "setup core --repair did not preserve the invalid descriptor"
[[ -f $test_home/.local/state/omarchy/desktop-overlay-migrations/.baseline-established ]] ||
  fail "setup core --repair did not establish migration state"
grep -qx 'pacman -Syu --needed hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring' "$sudo_log" ||
  fail "setup core --repair did not restore missing core packages" "$(<"$sudo_log")"
pass "setup core --repair recovers an invalid descriptor and missing core packages atomically"

reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core,lock
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup artifacts lock >/dev/null
grep -qx 'apply-lock' "$call_log" || fail "artifact reconciliation reapplies the recorded lock artifact" "$(<"$call_log")"
if grep -q 'pacman\|installation.conf' "$sudo_log"; then
  fail "artifact reconciliation starts a package transaction or rewrites the stage ledger" "$(<"$sudo_log")"
fi
if run_setup artifacts session-entry >/dev/null 2>&1; then
  fail "artifact reconciliation accepts an unrecorded static stage"
fi
pass "artifact reconciliation is ledger-limited and package-free"

# --- lock and session-entry are small explicit opt-ins.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core
OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup lock >/dev/null
grep -qx "apply-lock" "$call_log" || fail "lock runs omarchy-apply-lock" "$(<"$call_log")"
if (( $(wc -l <"$sudo_log") != 1 + published_file )); then
  fail "lock primes sudo, delegates PAM setup, and records the stage" "$(<"$sudo_log")"
fi
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core
OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" run_setup session-entry >/dev/null
assert_log_order "session-entry publishes the greeter session file durably in one rename" \
  "^install -Dm644 $fake_checkout/default/wayland-sessions/omarchy.desktop $system_root/usr/local/share/wayland-sessions/.omarchy.desktop.omarchy-new\$" \
  "^sync -- $system_root/usr/local/share/wayland-sessions/.omarchy.desktop.omarchy-new\$" \
  "^mv -fT -- $system_root/usr/local/share/wayland-sessions/.omarchy.desktop.omarchy-new $system_root/usr/local/share/wayland-sessions/omarchy.desktop\$" \
  "^sync -- $system_root/usr/local/share/wayland-sessions $system_root/usr/local/share\$"
if (( $(wc -l <"$sudo_log") != 1 + 2 * published_file )); then
  fail "session-entry primes sudo and publishes exactly the session entry and the stage ledger" "$(<"$sudo_log")"
fi
pass "lock and session-entry are independent opt-in stages"

# --- tpm-access is an explicit opt-in: ssh-tpm-agent and upstream's udev rule,
# applied at once where there is a TPM and refused where there is none. Updates
# keep the rule current without touching udev while it already is.
mkdir -p "$fake_checkout/etc/udev/rules.d"
cp "$ROOT/etc/udev/rules.d/71-omarchy-tpm-uaccess.rules" "$fake_checkout/etc/udev/rules.d/"
tpm_rule="$system_root/etc/udev/rules.d/71-omarchy-tpm-uaccess.rules"
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup tpm-access >"$test_tmp/tpm.out" 2>&1; then
  fail "tpm-access sets up a computer without a TPM"
fi
grep -q 'no /dev/tpmrm0' "$test_tmp/tpm.out" && [[ ! -e $tpm_rule ]] && ! grep -q 'pacman' "$sudo_log" ||
  fail "tpm-access changes something before refusing a computer without a TPM" "$(<"$test_tmp/tpm.out")"
mkdir -p "$system_root/dev" "$system_root/run/udev"
: >"$system_root/dev/tpmrm0"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup tpm-access >"$test_tmp/tpm.out" 2>&1 ||
  fail "tpm-access setup fails on a computer with a TPM" "$(<"$test_tmp/tpm.out")"
grep -qx 'pacman -Syu --needed ssh-tpm-agent' "$sudo_log" || fail "tpm-access installs ssh-tpm-agent" "$(<"$sudo_log")"
cmp -s "$ROOT/etc/udev/rules.d/71-omarchy-tpm-uaccess.rules" "$tpm_rule" || fail "tpm-access installs upstream's udev rule unchanged"
assert_log_order "tpm-access applies the rule it published at once" \
  "^mv -fT -- $system_root/etc/udev/rules.d/.71-omarchy-tpm-uaccess.rules.omarchy-new $tpm_rule\$" \
  "^udevadm control --reload\$" \
  "^udevadm trigger --settle --action=change $system_root/dev/tpmrm0\$"
grep -qx 'OMARCHY_DESKTOP_STAGES=core,tpm-access' "$system_root/etc/omarchy/installation.conf" ||
  fail "tpm-access is recorded" "$(<"$system_root/etc/omarchy/installation.conf")"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages ssh-tpm-agent" run_setup artifacts tpm-access >/dev/null
if grep -q 'udevadm' "$sudo_log"; then
  fail "an update triggers udev for a rule that has not changed" "$(<"$sudo_log")"
fi
echo '# edited' >>"$tpm_rule"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages ssh-tpm-agent" run_setup artifacts tpm-access >/dev/null
cmp -s "$ROOT/etc/udev/rules.d/71-omarchy-tpm-uaccess.rules" "$tpm_rule" &&
  grep -qx "udevadm trigger --settle --action=change $system_root/dev/tpmrm0" "$sudo_log" ||
  fail "an update does not restore and reapply a rule that drifted" "$(<"$sudo_log")"
# A run that changes the rule and stops before udev applies it is finished by
# the next one, although the rule already matches by then, and only once.
echo '# edited again' >>"$tpm_rule"
if OMARCHY_TEST_SUDO_FAIL='^udevadm trigger' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages ssh-tpm-agent" \
  run_setup artifacts tpm-access >/dev/null 2>&1; then
  fail "an update whose udev trigger failed succeeds"
fi
cmp -s "$ROOT/etc/udev/rules.d/71-omarchy-tpm-uaccess.rules" "$tpm_rule" || fail "the failed update did not publish the rule"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages ssh-tpm-agent" run_setup artifacts tpm-access >/dev/null
grep -qx "udevadm trigger --settle --action=change $system_root/dev/tpmrm0" "$sudo_log" ||
  fail "a retry leaves the activation an earlier run owed undone" "$(<"$sudo_log")"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages ssh-tpm-agent" run_setup artifacts tpm-access >/dev/null
if grep -q 'udevadm' "$sudo_log"; then
  fail "a finished activation is owed again" "$(<"$sudo_log")"
fi
pass "tpm-access installs the TPM agent and its access rule only where there is a TPM, and updates keep the rule current"

# The session entry and the stage ledger are each replaced in one flushed
# rename: a failure before the rename leaves the old file live, and a rerun
# publishes the new one.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core
mkdir -p "$system_root/usr/local/share/wayland-sessions"
echo 'old session entry' >"$system_root/usr/local/share/wayland-sessions/omarchy.desktop"
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/ledger.saved"
if OMARCHY_TEST_SUDO_FAIL='^sync -- .*/\.omarchy\.desktop\.omarchy-new$' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup session-entry >/dev/null 2>&1; then
  fail "a session entry that is not on disk reports success"
fi
grep -qx 'old session entry' "$system_root/usr/local/share/wayland-sessions/omarchy.desktop" &&
  cmp -s "$test_tmp/ledger.saved" "$system_root/etc/omarchy/installation.conf" ||
  fail "a session entry that is not on disk replaces the old one or is recorded"
if OMARCHY_TEST_SUDO_FAIL='^sync -- .*/\.installation\.conf\.omarchy-new$' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup session-entry >/dev/null 2>&1; then
  fail "a ledger that is not on disk reports success"
fi
cmp -s "$test_tmp/ledger.saved" "$system_root/etc/omarchy/installation.conf" ||
  fail "a ledger that is not on disk replaces the old one"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup session-entry >/dev/null
cmp -s "$fake_checkout/default/wayland-sessions/omarchy.desktop" "$system_root/usr/local/share/wayland-sessions/omarchy.desktop" &&
  grep -qx 'OMARCHY_DESKTOP_STAGES=core,session-entry' "$system_root/etc/omarchy/installation.conf" ||
  fail "a rerun does not publish the session entry and ledger"
pass "the session entry and ledger are replaced durably, or not at all"

# Registration that wrote its ledger but failed to flush the directory after it
# is finished by running it again; a ledger that is not on disk is never
# renamed in, and the migration baseline is not marked complete before its
# markers are on disk.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_config_prerequisites
baseline_dir="$test_home/.local/state/omarchy/desktop-overlay-migrations"
if OMARCHY_TEST_SYNC_FAIL="^sync -- $baseline_dir\$" OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup register core link config >/dev/null 2>&1; then
  fail "registration succeeds with migration markers that are not on disk"
fi
[[ ! -e $baseline_dir/.baseline-established && ! -e $system_root/etc/omarchy/installation.conf ]] ||
  fail "the migration baseline is marked complete, or the ledger written, before its markers are on disk"
if OMARCHY_TEST_SUDO_FAIL='^sync -- [^ ]*/etc/omarchy [^ ]*/etc$' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup register core link config >/dev/null 2>&1; then
  fail "registration succeeds when its ledger's directory is not on disk"
fi
grep -qx 'OMARCHY_DESKTOP_STAGES=core,link,config' "$system_root/etc/omarchy/installation.conf" ||
  fail "the interrupted registration did not get as far as renaming its ledger"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register core link config >"$test_tmp/register-retry.out" 2>&1 ||
  fail "a rerun does not finish an interrupted registration" "$(<"$test_tmp/register-retry.out")"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup register core link >/dev/null 2>&1; then
  fail "registration replaces a different existing ledger without --repair"
fi
pass "an interrupted registration is finished by a rerun, and only that registration"

# Core repair keeps the invalid descriptor live until the repaired one replaces
# it, and a repair interrupted after that rename is finished by a rerun.
reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
mkdir -p "$system_root/etc/omarchy"
printf 'not-an-assignment\n' >"$system_root/etc/omarchy/installation.conf"
# A ledger that does not render completely is never published, though core
# repair tests the writer's status and so runs it without errexit.
cp "$fake_checkout/bin/omarchy-overlay-setup" "$test_tmp/setup-before-render-failure"
sed -i '/^render_recorded_stages() {/a printf "OMARCHY_INSTALLATION=desktop_overlay\\n"; return 1' "$fake_checkout/bin/omarchy-overlay-setup"
if OMARCHY_TEST_PACMAN_MUTATES=1 run_setup core --repair >"$test_tmp/repair-render.out" 2>&1; then
  fail "core repair publishes a ledger that did not render" "$(<"$test_tmp/repair-render.out")"
fi
cp "$test_tmp/setup-before-render-failure" "$fake_checkout/bin/omarchy-overlay-setup"
grep -qx 'not-an-assignment' "$system_root/etc/omarchy/installation.conf" ||
  fail "a ledger that did not render replaces the invalid descriptor" "$(<"$system_root/etc/omarchy/installation.conf")"
if OMARCHY_TEST_SUDO_FAIL='^sync -- .*/\.installation\.conf\.omarchy-new$' OMARCHY_TEST_PACMAN_MUTATES=1 \
  run_setup core --repair >"$test_tmp/repair-before-rename.out" 2>&1; then
  fail "a core repair whose ledger is not on disk reports success"
fi
grep -qx 'not-an-assignment' "$system_root/etc/omarchy/installation.conf" &&
  grep -q 'the previous file is still in place' "$test_tmp/repair-before-rename.out" ||
  fail "a core repair that failed before its rename removes the invalid descriptor or says otherwise" "$(<"$test_tmp/repair-before-rename.out")"
if OMARCHY_TEST_SUDO_FAIL='^sync -- [^ ]*/etc/omarchy [^ ]*/etc$' OMARCHY_TEST_PACMAN_MUTATES=1 \
  run_setup core --repair >"$test_tmp/repair-after-rename.out" 2>&1; then
  fail "a core repair whose ledger directory is not on disk reports success"
fi
grep -q 'was replaced, but could not be flushed to disk; run the same command again' "$test_tmp/repair-after-rename.out" &&
  ! grep -q 'still in place\|unchanged' "$test_tmp/repair-after-rename.out" ||
  fail "a core repair that failed after its rename claims the original is unchanged" "$(<"$test_tmp/repair-after-rename.out")"
OMARCHY_TEST_PACMAN_MUTATES=1 run_setup core --repair >"$test_tmp/repair-retry.out" 2>&1 ||
  fail "a rerun does not finish an interrupted core repair" "$(<"$test_tmp/repair-retry.out")"
grep -qx 'OMARCHY_DESKTOP_STAGES=core' "$system_root/etc/omarchy/installation.conf" ||
  fail "a finished core repair does not leave the core ledger"
pass "core repair replaces the invalid descriptor durably, and an interrupted repair is finished by a rerun"

# --- display-manager refuses to take over another greeter's systemd alias.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
mkdir -p "$system_root/etc/systemd/system"
ln -s /usr/lib/systemd/system/gdm.service "$system_root/etc/systemd/system/display-manager.service"
if OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring" \
  run_setup display-manager >/dev/null 2>&1; then
  fail "display-manager replaces a display manager other than SDDM"
fi
[[ ! -s $sudo_log ]] || fail "the display-manager conflict is refused before sudo" "$(<"$sudo_log")"
pass "display-manager refuses to replace another greeter"

# A greetd set up outside this stage is refused too, before anything changes:
# a rollback could not put its configuration back before removing this one's.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=disabled\ngreetd=enabled\ndefault=graphical.target\n' >"$systemctl_state"
mkdir -p "$system_root/etc/systemd/system" "$system_root/etc/greetd"
ln -s /usr/lib/systemd/system/greetd.service "$system_root/etc/systemd/system/display-manager.service"
echo 'host greetd config' >"$system_root/etc/greetd/config.toml"
if OMARCHY_TEST_INSTALLED_PACKAGES="hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring greetd" \
  run_setup display-manager >"$test_tmp/host-greetd.out" 2>&1; then
  fail "display-manager takes over a greetd set up outside this stage"
fi
grep -q 'greetd is already this host.s display manager' "$test_tmp/host-greetd.out" ||
  fail "the refusal of an existing greetd does not say why" "$(<"$test_tmp/host-greetd.out")"
[[ ! -s $sudo_log && ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active ]] &&
  grep -qx 'host greetd config' "$system_root/etc/greetd/config.toml" ||
  fail "the refusal of an existing greetd follows changes to the host" "$(<"$sudo_log")"
pass "display-manager refuses a greetd it did not set up, before any change"

# A unit that is only linked into the search path is not enabled: greetd linked
# is no existing greeter, and SDDM linked is recorded as disabled, so rollback
# never enables it.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=linked\ngreetd=linked\ndefault=graphical.target\n' >"$systemctl_state"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager >"$test_tmp/linked.out" 2>&1 ||
  fail "display-manager refuses a greetd that is only linked" "$(<"$test_tmp/linked.out")"
linked_dir="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/transactions/$(<"$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active")"
[[ $(<"$linked_dir/sddm-enabled-before") == "disabled" && $(<"$linked_dir/greetd-enabled-before") == "disabled" ]] ||
  fail "a linked unit is recorded as enabled"
if grep -qx 'systemctl disable sddm.service' "$sudo_log"; then
  fail "setup disables an SDDM that was only linked" "$(<"$sudo_log")"
fi
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager-rollback >/dev/null
if grep -q 'systemctl enable.*sddm' "$sudo_log"; then
  fail "rollback enables an SDDM that was only linked before" "$(<"$sudo_log")"
fi
pass "linked units are not taken for enabled ones"

# The default target is read and checked each time it decides a write: a
# query that fails when greetd is enabled stops setup before it records the
# stage, and leaves the next boot's target as it was.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=disabled\ngreetd=disabled\ndefault=multi-user.target\n' >"$systemctl_state"
if OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP=2 OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup display-manager >"$test_tmp/target-failed.out" 2>&1; then
  fail "setup records the stage although its default-target query failed"
fi
grep -qx 'default=multi-user.target' "$systemctl_state" &&
  ! grep -q 'display-manager' "$system_root/etc/omarchy/installation.conf" ||
  fail "a failed default-target query is taken for graphical, or the stage is recorded" "$(<"$test_tmp/target-failed.out")"
: >"$sudo_log"
if OMARCHY_TEST_GET_DEFAULT_FAIL_SKIP=0 OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup display-manager-rollback >"$test_tmp/target-failed.out" 2>&1; then
  fail "rollback goes ahead although its default-target query failed"
fi
[[ -f $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active ]] &&
  ! grep -q '^systemctl set-default\|^rm -rf' "$sudo_log" ||
  fail "a failed default-target query in rollback changes the target or removes files" "$(<"$sudo_log")"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager-rollback >/dev/null
grep -qx 'default=multi-user.target' "$systemctl_state" && [[ ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active ]] ||
  fail "rollback after a failed default-target query does not finish on retry"
pass "a default-target query that fails stops setup and rollback before they act on it"

# A user may deliberately switch to another greeter after initially recording
# display-manager. Update-time artifact checks must explain how to stop managing
# that stale stage without changing either greeter or the rollback files.
seed_registration core,link,config,session-entry,display-manager
: >"$sudo_log"
if run_setup artifacts --check display-manager >"$test_tmp/stale-dm.out" 2>"$test_tmp/stale-dm.err"; then
  fail "display-manager artifact preflight accepts a different active greeter"
fi
grep -q 'omarchy overlay register --repair core link config session-entry' "$test_tmp/stale-dm.err" ||
  fail "stale display-manager guidance does not print the exact repaired stage ledger" "$(<"$test_tmp/stale-dm.err")"
grep -q 'current greeter and stored rollback files will remain unchanged' "$test_tmp/stale-dm.err" ||
  fail "stale display-manager guidance does not describe its non-destructive effect" "$(<"$test_tmp/stale-dm.err")"
grep -q 'omarchy overlay setup display-manager' "$test_tmp/stale-dm.err" ||
  fail "stale display-manager guidance does not explain re-adoption" "$(<"$test_tmp/stale-dm.err")"
[[ ! -s $sudo_log ]] || fail "stale display-manager preflight changes host state" "$(<"$sudo_log")"
pass "stale display-manager preflight provides a non-destructive repair and re-adoption path"

# --- display-manager switches an SDDM host to greetd's login screen for the
# next boot: root-owned copies of the login screen, SDDM's login carried over,
# and a rollback baseline for every path and service it changes.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=enabled\ngreetd=disabled\ndefault=multi-user.target\n' >"$systemctl_state"
mkdir -p \
  "$system_root/etc/systemd/system" \
  "$system_root/etc/sddm.conf.d" \
  "$system_root/etc/greetd" \
  "$system_root/var/lib/sddm"
ln -s /usr/lib/systemd/system/sddm.service "$system_root/etc/systemd/system/display-manager.service"
printf '[Autologin]\nUser=%s\nSession=omarchy\n' "$(id -un)" >"$system_root/etc/sddm.conf.d/autologin.conf"
printf '[Last]\nUser=root\n' >"$system_root/var/lib/sddm/state.conf"
cp "$system_root/etc/sddm.conf.d/autologin.conf" "$test_tmp/sddm-autologin.saved"
cp "$system_root/var/lib/sddm/state.conf" "$test_tmp/sddm-state.saved"
echo 'package greetd config' >"$system_root/etc/greetd/config.toml"

# A privileged probe that cannot run is never taken for absence: setup stops
# before recording a baseline, and greetd's configuration is never lost.
if OMARCHY_TEST_SUDO_FAIL='^sh -c .* exists [^ ]*/etc/greetd/config\.toml$' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup display-manager >"$test_tmp/probe-failed.out" 2>&1; then
  fail "setup records a baseline although its probe failed" "$(<"$test_tmp/probe-failed.out")"
fi
grep -q 'could not check .*/etc/greetd/config.toml as root' "$test_tmp/probe-failed.out" &&
  [[ ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active && ! -e $system_root/usr/local/share/omarchy-overlay ]] &&
  grep -qx 'package greetd config' "$system_root/etc/greetd/config.toml" ||
  fail "a failed probe is taken for absence or followed by changes" "$(<"$test_tmp/probe-failed.out")"
# The same for a display manager whose enablement systemctl cannot report.
if OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL=sddm.service OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
  run_setup display-manager >"$test_tmp/probe-failed.out" 2>&1; then
  fail "setup records SDDM's state although systemctl could not report it"
fi
[[ ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active && ! -e $system_root/usr/local/share/omarchy-overlay ]] ||
  fail "an unreported SDDM state is recorded or followed by changes" "$(<"$test_tmp/probe-failed.out")"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager >"$test_tmp/dm.out"

grep -qx "pacman -Syu --needed greetd" "$sudo_log" ||
  fail "display-manager installs exactly greetd" "$(<"$sudo_log")"
grep -qx "systemctl set-default graphical.target" "$sudo_log" ||
  fail "display-manager moves a multi-user host to graphical.target" "$(<"$sudo_log")"
enable_line=$(grep -nx 'systemctl enable --force greetd.service' "$sudo_log" | cut -d: -f1 || true)
disable_line=$(grep -nx 'systemctl disable sddm.service' "$sudo_log" | cut -d: -f1 || true)
[[ -n $enable_line && -n $disable_line ]] && (( enable_line < disable_line )) ||
  fail "display-manager hands the display-manager alias to greetd before disabling SDDM" "$(<"$sudo_log")"
[[ $(readlink "$system_root/etc/systemd/system/display-manager.service") == */greetd.service ]] ||
  fail "greetd owns the display-manager alias for the next boot"
if grep -q "systemctl start\|systemctl stop\|systemctl restart\|--now" "$sudo_log"; then
  fail "display-manager starts or stops a live greeter" "$(<"$sudo_log")"
fi

overlay_share="$system_root/usr/local/share/omarchy-overlay"
if grep -rq '/usr/share/omarchy' "$overlay_share" "$system_root/etc/pam.d/omarchy-login"; then
  fail "the installed login screen still names the absent product tree" "$(grep -r '/usr/share/omarchy' "$overlay_share" "$system_root/etc/pam.d/omarchy-login")"
fi
grep -qx 'exec Hyprland --config /usr/local/share/omarchy-overlay/splash/greeter.lua' "$overlay_share/splash/greeter" ||
  fail "the greeter starts its compositor from the overlay's copy" "$(<"$overlay_share/splash/greeter")"
grep -qx 'session: \["/usr/local/share/omarchy-overlay/splash/login-session"\]' "$overlay_share/splash/ui/greeter.qml" ||
  fail "the greeter UI starts the session from the overlay's copy"
grep -qx 'session required pam_env.so conffile=/usr/local/share/omarchy-overlay/splash/login-session.env readenv=0' \
  "$system_root/etc/pam.d/omarchy-login" || fail "the sessions' PAM service reads the overlay's session environment"
cmp -s "$fake_checkout/etc/pam.d/greetd-greeter" "$system_root/etc/pam.d/greetd-greeter" ||
  fail "the greeter gets no PAM service of its own, so greetd runs it under the sessions' stack"
[[ -x $overlay_share/splash/greeter && -x $overlay_share/splash/login-session && ! -x $overlay_share/splash/greeter.lua ]] ||
  fail "the login screen keeps its executables executable and nothing else"
[[ ! -e $overlay_share/splash/ui-launch ]] || fail "display-manager installs the boot splash, which belongs to the host"
cmp -s "$fake_checkout/default/overlay/login-colors" "$overlay_share/login-colors" ||
  fail "display-manager installs the login-colors writer"
if grep -q "cp -a.*$fake_checkout\|install.* $fake_checkout/default/splash" "$sudo_log"; then
  fail "display-manager publishes checkout files with their owner or unrendered" "$(<"$sudo_log")"
fi
[[ -L $overlay_share/splash && $(readlink "$overlay_share/splash") == splash.d/* ]] ||
  fail "greetd runs the login screen through a link to a complete release"
grep -q "^install -m 755 .*/splash/greeter $overlay_share/splash.d/[0-9]*/greeter$" "$sudo_log" ||
  fail "display-manager publishes the login screen through root-owned installs" "$(<"$sudo_log")"
[[ $(stat -c %a "$overlay_share/splash/ui") == "755" && $(stat -c %a "$overlay_share/splash.d") == "755" ]] ||
  fail "the greeter user cannot read every directory of the login screen"

# Upstream's after-sleep recovery and wait-for-GPU guard run root-owned copies,
# never /usr/bin helpers an overlay lacks or the checkout.
cmp -s "$fake_checkout/bin/omarchy-system-login-recover" "$overlay_share/login-recover" && [[ -x $overlay_share/login-recover ]] &&
  cmp -s "$fake_checkout/bin/omarchy-system-wait-drm" "$overlay_share/wait-drm" && [[ -x $overlay_share/wait-drm ]] ||
  fail "display-manager installs root-owned copies of the login recovery and wait-for-GPU helpers"
for sleep_unit in systemd-suspend systemd-hibernate systemd-hybrid-sleep systemd-suspend-then-hibernate; do
  grep -qx 'ExecStopPost=-/usr/local/share/omarchy-overlay/login-recover' \
    "$system_root/etc/systemd/system/$sleep_unit.service.d/10-omarchy-overlay-login-recover.conf" ||
    fail "$sleep_unit does not recover the login screen after sleep"
done
grep -qx 'ExecStartPre=-/usr/local/share/omarchy-overlay/wait-drm' \
  "$system_root/etc/systemd/system/greetd.service.d/10-omarchy-overlay-wait-drm.conf" ||
  fail "greetd does not wait for the GPU's own driver"
if grep -rq "/usr/bin/omarchy-\|$fake_checkout" "$system_root/etc/systemd/system"; then
  fail "a drop-in runs a product helper or the checkout" "$(grep -r "/usr/bin/omarchy-\|$fake_checkout" "$system_root/etc/systemd/system")"
fi
reload_line=$(grep -nx 'systemctl daemon-reload' "$sudo_log" | cut -d: -f1 || true)
[[ -n $reload_line && -n $enable_line ]] && (( reload_line < enable_line )) ||
  fail "systemd reloads the new drop-ins before greetd is enabled" "$(<"$sudo_log")"

# Durability: the rollback baseline and a release's data are on disk before
# anything names them; every rename is followed by its directory's flush
# before the next step; a reload stays owed on disk until it is done.
share="$system_root/usr/local/share/omarchy-overlay"
transactions="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/transactions"
assert_log_order "the rollback baseline is flushed before the login screen is changed" \
  "^sync -- $transactions/[.][0-9]+[.]partial/backup/0\$" \
  "^install -Dm644 .* $system_root/usr/local/share/wayland-sessions/.omarchy.desktop.omarchy-new\$"
grep -Eq "^sync -- .*$transactions/[.][0-9]+[.]partial/inventory.new" "$sync_log" &&
  grep -Eq "^sync -- $transactions\$" "$sync_log" &&
  grep -Eq "^sync -- $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active.new\$" "$sync_log" ||
  fail "the transaction's records and active pointer are not flushed" "$(<"$sync_log")"
assert_log_order "what systemctl changed is on disk before the ledger records the stage" \
  "^systemctl enable --force greetd.service\$" \
  "^sync -f -- $system_root/etc/systemd/system\$" \
  "^install -Dm644 .* $system_root/etc/omarchy/.installation.conf.omarchy-new\$"
assert_log_order "a release is flushed before it is recorded, and each link rename before the next step" \
  "^install -m 755 .* $share/splash.d/[0-9]+/greeter\$" \
  "^sync -- $share/splash.d/[0-9]+ .*$share/splash.d/[0-9]+/greeter( |\$)" \
  "^sync -- $share/splash.d $share $system_root/usr/local/share\$" \
  "^ln -sfn [0-9]+ $share/splash.d/pending.omarchy-new\$" \
  "^mv -fT -- $share/splash.d/pending.omarchy-new $share/splash.d/pending\$" \
  "^sync -- $share/splash.d\$" \
  "^mv -fT -- $share/splash.omarchy-new $share/splash\$" \
  "^sync -- $share\$" \
  "^rm -f -- $share/splash.d/pending\$" \
  "^sync -- $share/splash.d\$"
assert_log_order "a single file is flushed before its rename and its directory after" \
  "^install -Dm644 .* $system_root/etc/pam.d/.omarchy-login.omarchy-new\$" \
  "^sync -- $system_root/etc/pam.d/.omarchy-login.omarchy-new\$" \
  "^mv -fT -- $system_root/etc/pam.d/.omarchy-login.omarchy-new $system_root/etc/pam.d/omarchy-login\$" \
  "^sync -- $system_root/etc/pam.d $system_root/etc\$"
assert_log_order "the owed reload is on disk before the first drop-in changes" \
  "^install -Dm644 /dev/null $share/daemon-reload-pending\$" \
  "^sync -- $share/daemon-reload-pending $share\$" \
  "^install -Dm644 .*/.10-omarchy-overlay-login-recover.conf.omarchy-new\$" \
  "^systemctl daemon-reload\$" \
  "^rm -f -- $share/daemon-reload-pending\$" \
  "^sync -- $share\$"

hex='[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]'
grant="$system_root/etc/sudoers.d/omarchy-overlay-login-colors"
[[ $(grep -v '^#' "$grant") == "$(id -un) ALL=(root) NOPASSWD: /usr/local/share/omarchy-overlay/login-colors $hex $hex $hex $hex" ]] ||
  fail "the login-colors grant covers the owner, the root-owned writer, and four colors only" "$(<"$grant")"
[[ $(stat -c %a "$grant") == "440" ]] || fail "the login-colors grant is installed read-only" "$(stat -c %a "$grant")"
[[ ! -e $overlay_share/daemon-reload-pending && ! -e $overlay_share/splash.d/pending ]] ||
  fail "a completed setup leaves a reload or switch marked unfinished"
grep -qx "mv -fT -- $system_root/etc/sudoers.d/.omarchy-overlay-login-colors.omarchy-new $grant" "$sudo_log" ||
  fail "the login-colors grant replaces the old one in a single rename" "$(<"$sudo_log")"
grep -qx "theme-set-splash installation=$system_root/etc/omarchy/installation.conf" "$call_log" ||
  fail "display-manager colors the login screen with the current theme once it is recorded" "$(<"$call_log")"

greetd_config="$system_root/etc/greetd/config.toml"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$greetd_config" &&
  grep -qx 'service = "omarchy-login"' "$greetd_config" &&
  [[ $(sed -n '/^\[initial_session\]/,$ s/^user = "\(.*\)"$/\1/p' "$greetd_config") == "$(id -un)" ]] ||
  fail "greetd signs in SDDM's autologin user, with autologin, through the sessions' PAM service" "$(<"$greetd_config")"
cmp -s "$test_tmp/sddm-autologin.saved" "$system_root/etc/sddm.conf.d/autologin.conf" &&
  cmp -s "$test_tmp/sddm-state.saved" "$system_root/var/lib/sddm/state.conf" ||
  fail "display-manager changes SDDM's own files, which rolling back to SDDM needs"
cmp -s "$fake_checkout/default/wayland-sessions/omarchy.desktop" "$system_root/usr/local/share/wayland-sessions/omarchy.desktop" ||
  fail "display-manager installs the Omarchy UWSM session entry"

active_record="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active"
[[ -f $active_record ]] || fail "display-manager records an active rollback transaction"
transaction_id=$(<"$active_record")
transaction_dir="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/transactions/$transaction_id"
[[ $(<"$transaction_dir/sddm-enabled-before") == "enabled" && $(<"$transaction_dir/greetd-enabled-before") == "disabled" &&
  $(<"$transaction_dir/default-target-before") == "multi-user.target" ]] ||
  fail "display-manager records both display managers and the default target before changing them"
grep -qx 'package greetd config' "$transaction_dir/backup/0" ||
  fail "display-manager rollback did not capture greetd's own configuration"
[[ $(stat -c %a "$test_home/.local/state/omarchy/dev-setup-desktop/display-manager") == "700" ]] ||
  fail "display-manager keeps rollback state private to the user"
# The real SDDM state directory is private to sddm. Status must remain accurate
# without traversing it as the desktop user.
chmod 000 "$system_root/var/lib/sddm"
status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup status)
chmod 0755 "$system_root/var/lib/sddm"
grep -q 'display-manager: configured and enabled (greetd login screen)' <<<"$status_output" ||
  fail "status recognizes a complete display-manager setup" "$status_output"
grep -q "display-manager-rollback: available (transaction $transaction_id)" <<<"$status_output" ||
  fail "status reports the active display-manager rollback" "$status_output"
pass "display-manager switches SDDM to greetd's login screen for the next boot with a rollback baseline"

# A release must reject unsupported managed paths before touching an existing
# transaction. The writer also enforces this independently of preflight.
cp -a "$transaction_dir" "$test_tmp/transaction-before-rejection"
cp "$fake_checkout/bin/omarchy-overlay-setup" "$test_tmp/setup-before-rejection"
sed -i '/^validate_display_manager_paths()/i display_manager_paths+=("$(system_path /etc/pam.d/sddm)")' "$fake_checkout/bin/omarchy-overlay-setup"
for check_option in --check ''; do
  : >"$sudo_log"
  : >"$call_log"
  check_args=(artifacts)
  [[ -z $check_option ]] || check_args+=("$check_option")
  if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup "${check_args[@]}" display-manager >"$test_tmp/scope.out" 2>&1; then
    fail "unsupported managed path reaches artifact application"
  fi
  grep -q 'managed display-manager paths are outside the supported scope' "$test_tmp/scope.out" || fail "scope refusal lacks guidance"
  [[ ! -s $sudo_log && ! -s $call_log ]] || fail "scope refusal follows privileged or artifact work"
  diff -r "$test_tmp/transaction-before-rejection" "$transaction_dir" || fail "scope rejection changes rollback data"
  [[ $(<"$active_record") == "$transaction_id" ]] || fail "scope rejection changes the active record"
done
(
  # Load the real path definitions and inventory functions without executing
  # the setup orchestrator.
  system_path() {
    printf '%s%s' "$system_root" "$1"
  }
  flush_transaction_records() { :; }
  flush_user_paths() { :; }
  # shellcheck disable=SC1090
  source <(sed -n '/^product_splash_dir=/,/^capture_display_manager_path()/p' "$test_tmp/setup-before-rejection" | sed '$d')
  writer_dir="$test_tmp/writer-control"
  mkdir -p "$writer_dir"
  # Consumed by the real writer sourced above.
  # shellcheck disable=SC2034
  display_manager_recorded_paths=("$system_root/etc/greetd/config.toml")
  write_display_manager_inventory "$writer_dir" >"$test_tmp/writer.out" 2>&1 ||
    fail "inventory writer refuses a managed path" "$(<"$test_tmp/writer.out")"
  # shellcheck disable=SC2034
  display_manager_recorded_paths=("$system_root/etc/pam.d/sddm")
  if write_display_manager_inventory "$transaction_dir" >"$test_tmp/writer.out" 2>&1; then
    fail "inventory writer accepts an unsupported path"
  fi
)
diff -r "$test_tmp/transaction-before-rejection" "$transaction_dir" || fail "writer refusal changes rollback data or creates inventory.new"
cp "$test_tmp/setup-before-rejection" "$fake_checkout/bin/omarchy-overlay-setup"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts --check display-manager >/dev/null
pass "unsupported managed paths cannot poison a transaction through preflight or its writer"

# Status and repair must not turn a valid foreign-owner ledger into a takeover.
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/owner-ledger.saved"
sed -i 's/^OMARCHY_DESKTOP_OWNER=.*/OMARCHY_DESKTOP_OWNER=somebody-else/' "$system_root/etc/omarchy/installation.conf"
for operation_args in 'status' 'register --repair core' 'core --repair'; do
  : >"$sudo_log"
  read -r -a owner_args <<<"$operation_args"
  if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup "${owner_args[@]}" >"$test_tmp/owner.out" 2>&1; then
    fail "foreign-owner operation succeeds: $operation_args"
  fi
  grep -q "registered to 'somebody-else'; run as that user" "$test_tmp/owner.out" || fail "owner error recommends repair"
  [[ ! -s $sudo_log ]] || fail "foreign-owner refusal follows privileged work"
done
status_output=$(OMARCHY_TEST_PRODUCT_INSTALLED=omarchy run_setup status)
grep -q 'desktop overlay not applicable' <<<"$status_output" || fail "stale foreign overlay descriptor hides product status"
[[ ! -s $sudo_log ]] || fail "product status requests sudo"
cp "$test_tmp/owner-ledger.saved" "$system_root/etc/omarchy/installation.conf"
pass "status and both repair routes identify the owner without granting a transfer"

# Registration may adopt display-manager only when the original rollback
# boundary already exists. It must neither invent a post-install baseline nor
# consume the transaction that the earlier setup created.
rm -f "$system_root/etc/omarchy/installation.conf"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup register core link config session-entry display-manager >/dev/null
[[ $(<"$active_record") == "$transaction_id" ]] || fail "display-manager registration replaces its pre-install rollback record"
mv "$active_record" "$active_record.saved"
: >"$sudo_log"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup artifacts display-manager >"$test_tmp/artifacts-no-baseline.out" 2>"$test_tmp/artifacts-no-baseline.err"; then
  fail "display-manager artifact reconciliation invents a post-install rollback baseline"
fi
grep -q 'requires its original rollback transaction' "$test_tmp/artifacts-no-baseline.err" ||
  fail "display-manager artifact reconciliation does not explain the missing baseline" "$(<"$test_tmp/artifacts-no-baseline.err")"
grep -q 'omitting display-manager' "$test_tmp/artifacts-no-baseline.err" ||
  fail "missing display-manager rollback guidance does not name the repair path" "$(<"$test_tmp/artifacts-no-baseline.err")"
[[ ! -s $sudo_log ]] || fail "a missing artifact rollback baseline is detected after privileged writes" "$(<"$sudo_log")"
mv "$active_record.saved" "$active_record"
rm -f "$system_root/etc/omarchy/installation.conf"
mv "$active_record" "$active_record.saved"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup register core link config session-entry display-manager >"$test_tmp/adopt-dm.out" 2>"$test_tmp/adopt-dm.err"; then
  fail "display-manager registration invents a rollback baseline from already-installed Omarchy files"
fi
grep -q 'no valid pre-install rollback transaction exists' "$test_tmp/adopt-dm.err" ||
  fail "display-manager adoption does not explain the missing original baseline" "$(<"$test_tmp/adopt-dm.err")"
[[ ! -e $system_root/etc/omarchy/installation.conf ]] || fail "failed display-manager adoption writes a descriptor"

# Registering without display-manager and then selecting its setup stage must
# not provide a second route to manufacture the same false baseline.
seed_registration core,link,config,session-entry
: >"$sudo_log"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup display-manager >"$test_tmp/setup-adopt-dm.out" 2>"$test_tmp/setup-adopt-dm.err"; then
  fail "display-manager setup invents a rollback baseline from already-installed Omarchy files"
fi
grep -q 'already configured, but its original rollback transaction is missing' "$test_tmp/setup-adopt-dm.err" ||
  fail "display-manager setup does not explain the missing original baseline" "$(<"$test_tmp/setup-adopt-dm.err")"
[[ ! -e $active_record ]] || fail "refused display-manager setup writes an active rollback record"
[[ ! -s $sudo_log ]] || fail "false-baseline setup is detected after privileged writes" "$(<"$sudo_log")"
# The same on a host that has gone back to SDDM with parts of the login screen
# cleaned away. What is left need not match this checkout, be complete, or be
# in use for it to be this overlay's and not the host's: each trace on its own
# stops setup, and so does a configuration that cannot be read.
cp -a "$system_root" "$test_tmp/system-root.saved"
cp "$systemctl_state" "$test_tmp/systemctl.state.saved"
printf 'sddm=enabled\ngreetd=disabled\ndefault=graphical.target\n' >"$systemctl_state"
ln -sfn /usr/lib/systemd/system/sddm.service "$system_root/etc/systemd/system/display-manager.service"
# $3 names the one leftover only root can look for: setup then stops once its
# packages are in, but still before it records a transaction or writes any of
# the login screen's files.
setup_over_leftover() {
  local leftover="$1" message="$2" as_root="${3:-}" recorded_before

  : >"$sudo_log"
  recorded_before=$(ls -A "$transactions")
  if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
    run_setup display-manager >"$test_tmp/setup-leftover.out" 2>"$test_tmp/setup-leftover.err"; then
    fail "display-manager setup takes $leftover for the host's own" "$(<"$sudo_log")"
  fi
  grep -q "$message" "$test_tmp/setup-leftover.err" ||
    fail "display-manager setup does not stop for $leftover" "$(<"$test_tmp/setup-leftover.err")"
  [[ ! -e $active_record && $(ls -A "$transactions") == "$recorded_before" ]] ||
    fail "$leftover is recorded without its rollback transaction" "$(ls -A "$transactions")"
  if [[ -z $as_root ]]; then
    [[ ! -s $sudo_log ]] || fail "$leftover is found only after privileged work" "$(<"$sudo_log")"
  elif grep -q "$system_root/etc/greetd\|$overlay_share\|systemctl" "$sudo_log"; then
    fail "$leftover is written over without its rollback transaction" "$(<"$sudo_log")"
  fi
}
already='already configured, but its original rollback transaction is missing'
# An older release's install, which had no PAM service for the greeter yet.
rm -f "$system_root/etc/pam.d/greetd-greeter"
setup_over_leftover "an older release's login screen" "$already"
# Only greetd's configuration still runs the greeter, under another service.
rm -rf "$overlay_share" "$system_root/etc/pam.d/omarchy-login"
find "$system_root/etc/systemd/system" -name '10-omarchy-overlay-*' -delete
sed -i 's/^service = "omarchy-login"$/service = "greetd"/' "$greetd_config"
grep -qx 'service = "greetd"' "$greetd_config" || fail "the fixture's greetd configuration has no service line to change"
setup_over_leftover "a greetd configuration that runs the overlay's greeter" "$already"
# The same configuration, unreadable: not knowing is not absence.
chmod 000 "$greetd_config"
setup_over_leftover "a greetd configuration it cannot read" 'could not tell whether the Omarchy login screen is already on this host'
chmod 644 "$greetd_config"
# The host's own configuration again, and one of the stage's files left: one
# it installed, the marker of a reload it still owed, and last the sudoers
# grant, which only root can look for.
echo 'package greetd config' >"$greetd_config"
rm -f "$grant"
for leftover in "$overlay_share/splash.d" "$system_root/etc/pam.d/omarchy-login" "$overlay_share/daemon-reload-pending" "$grant"; do
  mkdir -p "$(dirname "$leftover")"
  if [[ -e $test_tmp/system-root.saved${leftover#"$system_root"} ]]; then
    cp -a "$test_tmp/system-root.saved${leftover#"$system_root"}" "$leftover"
  else
    : >"$leftover"
  fi
  if [[ $leftover == "$grant" ]]; then
    setup_over_leftover "a leftover ${leftover#"$system_root"}" "$already" as-root
  else
    setup_over_leftover "a leftover ${leftover#"$system_root"}" "$already"
  fi
  rm -rf "$leftover"
done
rm -rf "$system_root"
mv "$test_tmp/system-root.saved" "$system_root"
cp "$test_tmp/systemctl.state.saved" "$systemctl_state"

mv "$active_record.saved" "$active_record"
seed_registration core,link,config,session-entry,display-manager
pass "display-manager adoption paths require and preserve a real pre-install rollback transaction"

# Who greetd signs in, and autologin, are the host's once the login screen is
# set up: rerunning the stage keeps them instead of carrying SDDM's over again.
# A path a later release manages is captured before it is first written.
cat >"$greetd_config" <<TOML
[terminal]
vt = 1

[general]
service = "omarchy-login"

[default_session]
command = "/usr/local/share/omarchy-overlay/splash/greeter $(id -un)"
user = "greeter"
TOML
cp "$greetd_config" "$test_tmp/greetd-config.saved"
echo 'host future config' >"$system_root/etc/sddm.conf.d/future.conf"
sed -i '/^validate_display_manager_paths()/i display_manager_paths+=("$(system_path /etc/sddm.conf.d/future.conf)")' "$fake_checkout/bin/omarchy-overlay-setup"
# Extending the active transaction's inventory: when the new inventory and the
# records it names cannot be flushed, the one in use stays, and nothing changes.
cp "$transaction_dir/inventory" "$test_tmp/inventory-before-extension"
: >"$sudo_log"
if OMARCHY_TEST_SYNC_FAIL='^sync -- .*/inventory\.new ' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup display-manager >"$test_tmp/extension-failed.out" 2>&1; then
  fail "an inventory extension that is not on disk reports success"
fi
cmp -s "$test_tmp/inventory-before-extension" "$transaction_dir/inventory" ||
  fail "an inventory extension that is not on disk replaces the one in use"
if grep -q "wayland-sessions\|omarchy-overlay\|systemctl" "$sudo_log"; then
  fail "an inventory extension that is not on disk is followed by changes" "$(<"$sudo_log")"
fi
# An unchanged inventory is not rewritten at all.
: >"$sync_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >"$test_tmp/reapply.out"
cmp -s "$test_tmp/greetd-config.saved" "$greetd_config" ||
  fail "rerunning display-manager replaces greetd's login choices" "$(<"$greetd_config")"
grep -Fxq "    rollback: reusing transaction $transaction_id" "$test_tmp/reapply.out" || fail "a rerun does not reuse its transaction"
grep -Fxq "    rollback: captured $system_root/etc/sddm.conf.d/future.conf" "$test_tmp/reapply.out" || fail "extending the transaction does not announce the captured path"
: >"$sync_log"
cp "$transaction_dir/inventory" "$test_tmp/inventory-extended"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >/dev/null
cmp -s "$test_tmp/inventory-extended" "$transaction_dir/inventory" && ! grep -q 'inventory\.new' "$sync_log" ||
  fail "a rerun rewrites an unchanged inventory" "$(<"$sync_log")"
future_line=$(grep -nx "$system_root/etc/sddm.conf.d/future.conf" "$transaction_dir/inventory" | cut -d: -f1 || true)
[[ -n $future_line ]] && grep -qx 'host future config' "$transaction_dir/backup/$((future_line - 2))" ||
  fail "a newly managed path lacks its original backup"
pass "rerunning display-manager keeps greetd's login choices and extends its transaction"

# A transaction an older release recorded knows nothing of the greeter's PAM
# service, and a host may have a service of that name of its own. The next run
# captures the host's file before replacing it, and rollback puts it back.
greeter_pam="$system_root/etc/pam.d/greetd-greeter"
greeter_line=$(grep -nx "$greeter_pam" "$transaction_dir/inventory" | cut -d: -f1)
last_index=$(( $(wc -l <"$transaction_dir/inventory") - 2 ))
sed -i "${greeter_line}d" "$transaction_dir/inventory"
rm -rf "$transaction_dir/path-$((greeter_line - 2))-state" "$transaction_dir/backup/$((greeter_line - 2))"
for (( index = greeter_line - 1; index <= last_index; index++ )); do
  mv "$transaction_dir/path-$index-state" "$transaction_dir/path-$((index - 1))-state"
  if [[ -e $transaction_dir/backup/$index ]]; then
    mv "$transaction_dir/backup/$index" "$transaction_dir/backup/$((index - 1))"
  fi
done
echo 'host greeter stack' >"$greeter_pam"
chmod 640 "$greeter_pam"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >"$test_tmp/reapply-older.out" 2>&1 ||
  fail "a rerun over an older release's transaction fails" "$(<"$test_tmp/reapply-older.out")"
grep -Fxq "    rollback: reusing transaction $transaction_id" "$test_tmp/reapply-older.out" &&
  grep -Fxq "    rollback: captured $greeter_pam" "$test_tmp/reapply-older.out" ||
  fail "an older release's transaction is not extended with the greeter's PAM service" "$(<"$test_tmp/reapply-older.out")"
greeter_line=$(grep -nx "$greeter_pam" "$transaction_dir/inventory" | cut -d: -f1 || true)
[[ -n $greeter_line ]] && grep -qx 'host greeter stack' "$transaction_dir/backup/$((greeter_line - 2))" &&
  [[ $(stat -c %a "$transaction_dir/backup/$((greeter_line - 2))") == "640" ]] ||
  fail "the host's own greeter PAM service is not kept for rollback"
cmp -s "$fake_checkout/etc/pam.d/greetd-greeter" "$greeter_pam" ||
  fail "the greeter's PAM service is not installed over the host's"
pass "an older release's transaction takes in the greeter's PAM service, keeping the host's own for rollback"

: >"$sudo_log"
: >"$call_log"
rm -f "$test_home/.config/btop/themes/current.theme"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts --check display-manager >/dev/null
[[ ! -s $sudo_log && ! -s $call_log ]] ||
  fail "artifact check mode writes before the update package transaction" "sudo:\n$(<"$sudo_log")\ncalls:\n$(<"$call_log")"
OMARCHY_TEST_INSTALLED_PACKAGES="greetd" run_setup artifacts --check display-manager >/dev/null ||
  fail "artifact preflight refuses packages that reconciliation is meant to restore"

# Reconciliation owns the installed login-screen files, not which display
# manager is enabled, the default target, or who greetd signs in.
echo 'drifted greeter' >"$overlay_share/splash/greeter"
wait_drm_unit="$system_root/etc/systemd/system/greetd.service.d/10-omarchy-overlay-wait-drm.conf"
rm "$wait_drm_unit"
status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup status)
grep -q 'display-manager: not configured' <<<"$status_output" ||
  fail "status does not notice a drifted greeter and a missing drop-in" "$status_output"
printf 'sddm=disabled\ngreetd=disabled\ndefault=custom.target\n' >"$systemctl_state"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >/dev/null
grep -qx 'exec Hyprland --config /usr/local/share/omarchy-overlay/splash/greeter.lua' "$overlay_share/splash/greeter" ||
  fail "artifact reconciliation does not restore the login screen"
assert_log_order "the previous link is flushed before the live link switches" \
  "^mv -fT -- $share/splash.d/previous.omarchy-new $share/splash.d/previous\$" \
  "^sync -- $share/splash.d\$" \
  "^ln -sfn splash.d/[0-9]+ $share/splash.omarchy-new\$"
grep -qx 'ExecStartPre=-/usr/local/share/omarchy-overlay/wait-drm' "$wait_drm_unit" && grep -qx 'systemctl daemon-reload' "$sudo_log" ||
  fail "artifact reconciliation does not restore and load a missing drop-in" "$(<"$sudo_log")"
cmp -s "$test_tmp/greetd-config.saved" "$greetd_config" || fail "artifact reconciliation replaces greetd's login choices"
grep -qx "mv -fT -- $system_root/etc/sudoers.d/.omarchy-overlay-login-colors.omarchy-new $grant" "$sudo_log" ||
  fail "artifact reconciliation does not restore the login-colors grant" "$(<"$sudo_log")"
[[ $(<"$systemctl_state") == $'sddm=disabled\ngreetd=disabled\ndefault=custom.target' ]] ||
  fail "display-manager artifact reconciliation changes service or default-target state" "$(<"$systemctl_state")"
if grep -q 'systemctl enable\|systemctl disable\|systemctl set-default' "$sudo_log"; then
  fail "display-manager artifact reconciliation invokes service-state changes" "$(<"$sudo_log")"
fi
[[ $(<"$active_record") == "$transaction_id" ]] || fail "artifact reconciliation replaces its original baseline"
(( $(find "$test_home/.local/state/omarchy/dev-setup-desktop/display-manager/transactions" -mindepth 1 -maxdepth 1 -type d | wc -l) == 1 )) ||
  fail "an idempotent display-manager rerun creates a second transaction"
pass "display-manager artifact reconciliation preserves rollback, login choices, service, and target state"

# --- A publication that fails partway, as an interrupted update would, leaves
# the login screen greetd runs complete and in place. The next one switches to
# a complete release, keeps the replaced one as the last that worked, and drops
# the partial one. The transaction's baseline stays the state before greetd.
release_before=$(readlink "$overlay_share/splash")
cp -a "$overlay_share/$release_before" "$test_tmp/release-before"
releases_before=$(find "$overlay_share/splash.d" -mindepth 1 -maxdepth 1 -type d | wc -l)
printf 'session: ["/usr/share/omarchy/default/splash/login-session"]\nupdated: true\n' >"$splash_source/ui/greeter.qml"
: >"$sudo_log"
if OMARCHY_TEST_SUDO_FAIL='^install -m 644 .*/ui/greeter\.qml ' OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
  run_setup artifacts display-manager >"$test_tmp/interrupted.out" 2>&1; then
  fail "a failed login screen publication reports success"
fi
[[ $(readlink "$overlay_share/splash") == "$release_before" ]] ||
  fail "a failed publication moves greetd off its complete login screen"
diff -r "$test_tmp/release-before" "$overlay_share/splash/" >/dev/null ||
  fail "a failed publication changes the login screen greetd runs"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >/dev/null
[[ $(readlink "$overlay_share/splash") != "$release_before" ]] && grep -qx 'updated: true' "$overlay_share/splash/ui/greeter.qml" ||
  fail "a retried publication does not switch greetd to the new login screen"
[[ $(readlink "$overlay_share/splash.d/previous") == "${release_before#splash.d/}" ]] &&
  diff -r "$test_tmp/release-before" "$overlay_share/$release_before" >/dev/null ||
  fail "the replaced login screen is not kept as the last one that worked"
# Releases are never deleted: the partial one and the replaced one both stay.
(( $(find "$overlay_share/splash.d" -mindepth 1 -maxdepth 1 -type d | wc -l) == releases_before + 2 )) ||
  fail "publication deletes a release" "$(ls "$overlay_share/splash.d")"
for managed_path in "$system_root/usr/local/share/omarchy-overlay/splash" "$system_root/usr/local/share/omarchy-overlay/splash.d"; do
  managed_line=$(grep -nx "$managed_path" "$transaction_dir/inventory" | cut -d: -f1 || true)
  [[ -n $managed_line && $(<"$transaction_dir/path-$((managed_line - 2))-state") == "absent" ]] ||
    fail "republishing the login screen replaces the rollback baseline from before greetd"
done
pass "an interrupted login screen publication leaves the previous one complete and running"

# Interrupted right after the live link is switched, and again right after the
# previous link is written: the next run finishes that switch, previous names
# the release it replaced, and nothing is pruned before then.
for interruption in \
  '^mv -fT -- .*/omarchy-overlay/splash\.omarchy-new ' \
  '^mv -fT -- .*/splash\.d/previous\.omarchy-new '; do
  release_before=$(readlink "$overlay_share/splash")
  releases_before=$(find "$overlay_share/splash.d" -mindepth 1 -maxdepth 1 -type d | wc -l)
  printf 'session: ["/usr/share/omarchy/default/splash/login-session"]\nupdated: %s\n' "$interruption" >"$splash_source/ui/greeter.qml"
  : >"$sudo_log"
  if OMARCHY_TEST_SUDO_FAIL_AFTER="$interruption" OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" \
    run_setup artifacts display-manager >"$test_tmp/switch-interrupted.out" 2>&1; then
    fail "an interrupted switch reports success: $interruption"
  fi
  rm -f "$sudo_log.fail-next"
  [[ -x $overlay_share/splash/greeter && -d $overlay_share/$release_before ]] ||
    fail "an interrupted switch leaves greetd without a complete login screen: $interruption"
  OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >/dev/null
  [[ $(readlink "$overlay_share/splash") != "$release_before" ]] &&
    grep -Fqx "updated: $interruption" "$overlay_share/splash/ui/greeter.qml" ||
    fail "the next run does not finish an interrupted switch: $interruption"
  [[ $(readlink "$overlay_share/splash.d/previous") == "${release_before#splash.d/}" && -d $overlay_share/$release_before ]] ||
    fail "an interrupted switch loses the release it replaced: $interruption" "$(ls -l "$overlay_share/splash.d")"
  [[ ! -e $overlay_share/splash.d/pending ]] &&
    (( $(find "$overlay_share/splash.d" -mindepth 1 -maxdepth 1 -type d | wc -l) == releases_before + 1 )) ||
    fail "a finished switch keeps its record, or deletes a release: $interruption" "$(ls -l "$overlay_share/splash.d")"
done
pass "an interrupted switch is finished by the next run without losing the release it replaced"

# A drop-in change is reloaded even when the reload failed, or the run stopped
# right after the last drop-in was written: the reload stays owed until done.
for interruption in reload-fails after-last-drop-in; do
  echo "# changed upstream: $interruption" >>"$fake_checkout/etc/systemd/system/greetd.service.d/10-omarchy-wait-drm.conf"
  : >"$sudo_log"
  if [[ $interruption == "reload-fails" ]]; then
    fail_now='^systemctl daemon-reload$'
    fail_after=''
  else
    fail_now=''
    fail_after='^mv -fT -- .*/greetd\.service\.d/\.10-omarchy-overlay-wait-drm\.conf\.omarchy-new '
  fi
  if OMARCHY_TEST_SUDO_FAIL="$fail_now" OMARCHY_TEST_SUDO_FAIL_AFTER="$fail_after" \
    OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >"$test_tmp/reload-interrupted.out" 2>&1; then
    fail "an interrupted drop-in update reports success: $interruption"
  fi
  rm -f "$sudo_log.fail-next"
  grep -qx "# changed upstream: $interruption" "$wait_drm_unit" && [[ -e $overlay_share/daemon-reload-pending ]] ||
    fail "a drop-in written without a reload is not marked as owing one: $interruption"
  status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup status)
  grep -q 'display-manager: update to the login screen unfinished' <<<"$status_output" ||
    fail "status does not report an owed reload: $interruption" "$status_output"
  : >"$sudo_log"
  OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >/dev/null
  grep -qx 'systemctl daemon-reload' "$sudo_log" && [[ ! -e $overlay_share/daemon-reload-pending ]] ||
    fail "the next run does not reload the drop-in it already wrote: $interruption" "$(<"$sudo_log")"
done
pass "a failed or interrupted reload of changed drop-ins is done by the next run"

# A flush that fails stops the run before the step it guards: greetd keeps its
# live release, a recorded switch or owed reload stays recorded, and the old
# file stays in place, until a rerun retries.
for failing_flush in release recorded-switch single-file reload-marker; do
  release_before=$(readlink "$overlay_share/splash")
  fail_now=''
  fail_after=''
  case "$failing_flush" in
    release)
      printf 'session: ["/usr/share/omarchy/default/splash/login-session"]\nupdated: flush\n' >"$splash_source/ui/greeter.qml"
      fail_now="^sync -- [^ ]*/splash\\.d/[0-9]+ "
      ;;
    recorded-switch)
      printf 'session: ["/usr/share/omarchy/default/splash/login-session"]\nupdated: recorded\n' >"$splash_source/ui/greeter.qml"
      fail_after='^mv -fT -- .*/splash\.d/pending\.omarchy-new '
      ;;
    single-file)
      echo "# changed upstream: $failing_flush" >>"$fake_checkout/etc/pam.d/omarchy-login"
      fail_now='^sync -- .*/etc/pam\.d/\.omarchy-login\.omarchy-new$'
      ;;
    reload-marker)
      echo "# changed upstream: $failing_flush" >>"$fake_checkout/etc/systemd/system/greetd.service.d/10-omarchy-wait-drm.conf"
      fail_now='^sync -- .*/daemon-reload-pending '
      ;;
  esac
  : >"$sudo_log"
  if OMARCHY_TEST_SUDO_FAIL="$fail_now" OMARCHY_TEST_SUDO_FAIL_AFTER="$fail_after" \
    OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >"$test_tmp/flush-failed.out" 2>&1; then
    fail "a failed flush reports success: $failing_flush"
  fi
  rm -f "$sudo_log.fail-next"
  [[ $(readlink "$overlay_share/splash") == "$release_before" && -x $overlay_share/splash/greeter ]] ||
    fail "a failed flush moves greetd off its live release: $failing_flush"
  [[ $(<"$active_record") == "$transaction_id" ]] || fail "a failed flush changes the rollback transaction: $failing_flush"
  case "$failing_flush" in
    release)
      [[ ! -e $overlay_share/splash.d/pending ]] || fail "a release that is not on disk is recorded for switching"
      ;;
    recorded-switch)
      [[ -L $overlay_share/splash.d/pending ]] || fail "a recorded switch is lost when its flush fails"
      ;;
    single-file)
      if grep -qx "# changed upstream: $failing_flush" "$system_root/etc/pam.d/omarchy-login"; then
        fail "a file that is not on disk replaces the old one"
      fi
      ;;
    reload-marker)
      if grep -qx "# changed upstream: $failing_flush" "$wait_drm_unit"; then
        fail "a drop-in changes before its owed reload is on disk"
      fi
      ;;
  esac
  : >"$sudo_log"
  OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager >/dev/null
  case "$failing_flush" in
    release|recorded-switch)
      [[ $(readlink "$overlay_share/splash") != "$release_before" && $(readlink "$overlay_share/splash.d/previous") == "${release_before#splash.d/}" &&
        ! -e $overlay_share/splash.d/pending ]] || fail "a rerun does not finish the switch after a failed flush: $failing_flush"
      ;;
    single-file)
      grep -qx "# changed upstream: $failing_flush" "$system_root/etc/pam.d/omarchy-login" ||
        fail "a rerun does not replace the file after a failed flush"
      ;;
    reload-marker)
      grep -qx "# changed upstream: $failing_flush" "$wait_drm_unit" && grep -qx 'systemctl daemon-reload' "$sudo_log" &&
        [[ ! -e $overlay_share/daemon-reload-pending ]] || fail "a rerun does not write and reload the drop-in after a failed flush"
      ;;
  esac
done
pass "a failed flush stops before the step it guards, and a rerun completes it"

# Retire the future path again and simulate the intervening release overwriting it.
cp "$test_tmp/setup-before-rejection" "$fake_checkout/bin/omarchy-overlay-setup"
echo 'updated future config' >"$system_root/etc/sddm.conf.d/future.conf"
cp "$transaction_dir/inventory" "$test_tmp/inventory.saved"
for bad_inventory in unknown-version unsafe-path duplicate-path; do
  cp "$test_tmp/inventory.saved" "$transaction_dir/inventory"
  case "$bad_inventory" in
    unknown-version) sed -i '1s/.*/99/' "$transaction_dir/inventory" ;;
    unsafe-path) printf '%s\n' /etc/passwd >>"$transaction_dir/inventory" ;;
    duplicate-path) tail -n 1 "$test_tmp/inventory.saved" >>"$transaction_dir/inventory" ;;
  esac
  : >"$sudo_log"
  if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager-rollback >/dev/null 2>&1; then
    fail "rollback accepts $bad_inventory"
  fi
  [[ ! -s $sudo_log ]] || fail "invalid inventory causes privileged work"
done
cp "$test_tmp/inventory.saved" "$transaction_dir/inventory"
pass "rollback refuses an inventory it cannot trust before any privileged work"

# --- SDDM, which the recorded state logs in with, cannot take the login back
# (removed since the switch). greetd keeps the login with everything it runs
# from, and the rollback stays active and recorded, ready to retry.
: >"$sudo_log"
printf 'sddm=missing\ngreetd=enabled\ndefault=graphical.target\n' >"$systemctl_state"
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/ledger-before-rollback"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager-rollback >"$test_tmp/failed-rollback.out" 2>&1; then
  fail "rollback succeeds although SDDM could not take the login back" "$(<"$test_tmp/failed-rollback.out")"
fi
grep -q 'SDDM did not take the login back' "$test_tmp/failed-rollback.out" &&
  grep -q "run 'omarchy overlay setup display-manager-rollback' again" "$test_tmp/failed-rollback.out" ||
  fail "a failed rollback does not say what failed and how to retry" "$(<"$test_tmp/failed-rollback.out")"
[[ $(<"$active_record") == "$transaction_id" && ! -e $transaction_dir/rolled-back-at ]] ||
  fail "a failed rollback consumes its transaction"
cmp -s "$test_tmp/ledger-before-rollback" "$system_root/etc/omarchy/installation.conf" ||
  fail "a failed rollback changes the stage ledger"
[[ $(readlink "$system_root/etc/systemd/system/display-manager.service") == */greetd.service ]] &&
  grep -qx 'greetd=enabled' "$systemctl_state" ||
  fail "a failed rollback takes the login from greetd" "$(<"$systemctl_state")"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$greetd_config" &&
  [[ -x $overlay_share/splash/greeter && -f $system_root/etc/pam.d/omarchy-login && -f $wait_drm_unit ]] ||
  fail "a failed rollback removes what greetd's login screen runs from"
if grep -q 'systemctl disable\|systemctl set-default\|^rm \|^cp ' "$sudo_log"; then
  fail "a failed rollback changes anything after SDDM failed" "$(<"$sudo_log")"
fi
pass "a rollback SDDM cannot take over leaves greetd's login in place and stays active to retry"

# SDDM is back. A restored file that cannot be flushed stops the rollback
# before it is marked done, with the transaction and ledger as they were. The
# directory it restores into keeps its own mode, even when probing it fails.
chmod 0750 "$system_root/etc/greetd"
: >"$sudo_log"
printf 'sddm=disabled\ngreetd=enabled\ndefault=graphical.target\n' >"$systemctl_state"
if OMARCHY_TEST_SUDO_FAIL='^sh -c .* directory [^ ]*/etc/greetd$' OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback >"$test_tmp/parent-probe.out" 2>&1; then
  fail "a rollback whose parent probe failed reports success"
fi
[[ $(stat -c %a "$system_root/etc/greetd") == "750" && $(<"$active_record") == "$transaction_id" ]] &&
  grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$greetd_config" ||
  fail "a failed parent probe changes the directory, the file, or the transaction" "$(<"$test_tmp/parent-probe.out")"
pass "a privileged probe that cannot run stops setup and rollback before they write"
if OMARCHY_TEST_SUDO_FAIL='^sync -- [^ ]*/etc/greetd/\.config\.toml\.omarchy-restore$' OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback >"$test_tmp/rollback-flush.out" 2>&1; then
  fail "a rollback whose restored file is not on disk reports success"
fi
[[ $(<"$active_record") == "$transaction_id" && ! -e $transaction_dir/rolled-back-at ]] &&
  cmp -s "$test_tmp/ledger-before-rollback" "$system_root/etc/omarchy/installation.conf" ||
  fail "a rollback whose restored file is not on disk is marked done"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$greetd_config" ||
  fail "a restored copy that is not on disk replaces the live file" "$(<"$greetd_config")"
pass "a failed flush of a restored file keeps the rollback active"

# The same rollback is retried and restores everything, but the flush of the
# ledger's directory after its rename fails: the new ledger is visible but not
# known to be on disk. The active record stays, so the retry closes it.
: >"$sudo_log"
printf 'sddm=disabled\ngreetd=enabled\ndefault=graphical.target\n' >"$systemctl_state"
state_root="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager"
if rollback_output=$(OMARCHY_TEST_SUDO_FAIL='^sync -- [^ ]*/etc/omarchy [^ ]*/etc$' OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback 2>&1); then
  fail "a rollback whose ledger is not on disk reports success" "$rollback_output"
fi
assert_log_order "rollback restores a file through a flushed copy renamed into place" \
  "^cp -aT .*/backup/0 $system_root/etc/greetd/.config.toml.omarchy-restore\$" \
  "^sync -- $system_root/etc/greetd/.config.toml.omarchy-restore\$" \
  "^mv -fT -- $system_root/etc/greetd/.config.toml.omarchy-restore $system_root/etc/greetd/config.toml\$" \
  "^sync -- $system_root/etc/greetd\$"
grep -Eq '^sync -- .*/transactions/[0-9]+/rolled-back-at ' "$sync_log" ||
  fail "rollback does not flush its completion record" "$(<"$sync_log")"
[[ $(stat -c %a "$system_root/etc/greetd") == "750" ]] ||
  fail "rollback changes the mode of a directory it restores into" "$(stat -c %a "$system_root/etc/greetd")"
assert_log_order "the display manager the next boot uses is on disk before greetd's files go" \
  "^systemctl disable greetd.service\$" \
  "^sync -f -- $system_root/etc/systemd/system\$" \
  "^rm -rf -- "
enable_line=$(grep -nx 'systemctl enable --force sddm.service' "$sudo_log" | cut -d: -f1 || true)
disable_line=$(grep -nx 'systemctl disable greetd.service' "$sudo_log" | cut -d: -f1 || true)
first_restore_line=$(grep -n '^rm -rf -- ' "$sudo_log" | head -n 1 | cut -d: -f1 || true)
[[ -n $enable_line && -n $disable_line && -n $first_restore_line ]] && (( enable_line < disable_line && disable_line < first_restore_line )) ||
  fail "rollback gives the alias to SDDM before greetd lets go, and both before greetd's files go" "$(<"$sudo_log")"
[[ $(readlink "$system_root/etc/systemd/system/display-manager.service") == */sddm.service ]] ||
  fail "rollback leaves SDDM the display manager for the next boot"
grep -qx "systemctl set-default multi-user.target" "$sudo_log" ||
  fail "rollback restores the prior default target" "$(<"$sudo_log")"
grep -qx 'package greetd config' "$greetd_config" || fail "rollback restores greetd's own configuration"
[[ ! -e $overlay_share/splash && ! -e $overlay_share/splash.d && ! -e $overlay_share/login-colors && ! -e $system_root/etc/pam.d/omarchy-login && ! -e $grant ]] ||
  fail "rollback leaves the login screen, its PAM service, or its grant behind"
grep -qx 'host greeter stack' "$system_root/etc/pam.d/greetd-greeter" && [[ $(stat -c %a "$system_root/etc/pam.d/greetd-greeter") == "640" ]] ||
  fail "rollback does not put back the host's own greeter PAM service as it was"
[[ ! -e $overlay_share/login-recover && ! -e $overlay_share/wait-drm && ! -e $wait_drm_unit &&
  ! -e $system_root/etc/systemd/system/systemd-suspend.service.d/10-omarchy-overlay-login-recover.conf ]] ||
  fail "rollback leaves the recovery and wait-for-GPU helpers or drop-ins behind"
grep -qx 'systemctl daemon-reload' "$sudo_log" || fail "rollback does not reload systemd after removing its drop-ins" "$(<"$sudo_log")"
grep -qx 'host future config' "$system_root/etc/sddm.conf.d/future.conf" || fail "rollback loses a retired path's original backup"
cmp -s "$test_tmp/sddm-autologin.saved" "$system_root/etc/sddm.conf.d/autologin.conf" ||
  fail "rollback loses SDDM's autologin"
[[ ! -e $system_root/usr/local/share/wayland-sessions/omarchy.desktop ]] ||
  fail "rollback removes a session entry that was absent before setup"
[[ $(<"$active_record") == "$transaction_id" && -f $transaction_dir/rolled-back-at ]] &&
  grep -qx 'OMARCHY_DESKTOP_STAGES=core,link,config' "$system_root/etc/omarchy/installation.conf" ||
  fail "a rollback whose ledger is not on disk drops its active record" "$(<"$system_root/etc/omarchy/installation.conf")"
status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup status)
grep -q "display-manager-rollback: transaction $transaction_id restored but not closed" <<<"$status_output" ||
  fail "status does not report a restored rollback that is not closed" "$status_output"
: >"$sudo_log"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >"$test_tmp/during-close.out" 2>&1; then
  fail "setup runs while a rollback has not closed"
fi
grep -q 'has not finished closing' "$test_tmp/during-close.out" && [[ ! -s $sudo_log ]] ||
  fail "setup during an unclosed rollback does not refuse before changes" "$(<"$test_tmp/during-close.out")"
pass "a restored rollback keeps its active record until its ledger is on disk, and nothing else may run"

# A stage reader that fails is not a ledger without the stage: the close stops
# with the transaction open, and the ledger as it was.
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/ledger-during-close"
cp "$fake_checkout/bin/omarchy-overlay-stages" "$test_tmp/overlay-stages.saved"
printf '#!/bin/bash\necho "stage reader unavailable" >&2\nexit 1\n' >"$fake_checkout/bin/omarchy-overlay-stages"
if OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback >"$test_tmp/close-reader.out" 2>&1; then
  fail "closing a rollback succeeds although its ledger could not be read" "$(<"$test_tmp/close-reader.out")"
fi
cp "$test_tmp/overlay-stages.saved" "$fake_checkout/bin/omarchy-overlay-stages"
grep -q 'could not be read, or is invalid; the rollback stays open' "$test_tmp/close-reader.out" &&
  [[ $(<"$active_record") == "$transaction_id" ]] && cmp -s "$test_tmp/ledger-during-close" "$system_root/etc/omarchy/installation.conf" ||
  fail "a ledger that could not be read closes the rollback or changes the ledger" "$(<"$test_tmp/close-reader.out")"
pass "a stage reader that fails keeps the rollback open"

# Closing writes the ledger from a conditional caller: a ledger that does not
# render completely is never published, and the active record stays.
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/ledger-during-close"
cp "$fake_checkout/bin/omarchy-overlay-setup" "$test_tmp/setup-before-render-failure"
sed -i '/^render_recorded_stages() {/a printf "OMARCHY_INSTALLATION=desktop_overlay\\n"; return 1' "$fake_checkout/bin/omarchy-overlay-setup"
if OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback >"$test_tmp/close-render.out" 2>&1; then
  fail "closing a rollback publishes a ledger that did not render" "$(<"$test_tmp/close-render.out")"
fi
cp "$test_tmp/setup-before-render-failure" "$fake_checkout/bin/omarchy-overlay-setup"
cmp -s "$test_tmp/ledger-during-close" "$system_root/etc/omarchy/installation.conf" && [[ -f $active_record ]] ||
  fail "a ledger that did not render replaces the ledger or closes the rollback" "$(<"$system_root/etc/omarchy/installation.conf")"
pass "closing a rollback never publishes a ledger that did not render"

# The retry only closes: it publishes the ledger again, rename and directory
# flush both, before the active record goes, and restores nothing twice.
: >"$sudo_log"
rollback_output=$(OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback 2>&1)
grep -q "transaction $transaction_id is restored; closing it" <<<"$rollback_output" ||
  fail "a retry does not close the restored rollback" "$rollback_output"
if grep -q '^systemctl \|^rm \|^cp ' "$sudo_log"; then
  fail "closing a restored rollback changes services or files again" "$(<"$sudo_log")"
fi
assert_log_order "closing republishes the ledger durably" \
  "^mv -fT -- $system_root/etc/omarchy/.installation.conf.omarchy-new $system_root/etc/omarchy/installation.conf\$" \
  "^sync -- $system_root/etc/omarchy $system_root/etc\$"
[[ ! -e $active_record ]] && grep -qx 'OMARCHY_DESKTOP_STAGES=core,link,config' "$system_root/etc/omarchy/installation.conf" ||
  fail "closing a rollback does not remove its active record" "$(<"$system_root/etc/omarchy/installation.conf")"
grep -q 'retained packages: greetd' <<<"$rollback_output" ||
  fail "rollback states its conservative package-retention boundary" "$rollback_output"
pass "display-manager rollback gives the next boot back to SDDM, and a retry closes it only after its ledger is on disk"

# --- SDDM's autologin is what its drop-ins and main config say together, in
# SDDM's own order: an empty User= in sddm.conf turns off the autologin a
# drop-in names, so greetd signs that user in without it.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=enabled\ngreetd=disabled\ndefault=graphical.target\n' >"$systemctl_state"
mkdir -p "$system_root/etc/systemd/system" "$system_root/etc/sddm.conf.d" "$system_root/etc/greetd"
ln -s /usr/lib/systemd/system/sddm.service "$system_root/etc/systemd/system/display-manager.service"
printf '[Autologin]\nUser=%s\nSession=omarchy\n' "$(id -un)" >"$system_root/etc/sddm.conf.d/autologin.conf"
printf '[Autologin]\nUser=\n' >"$system_root/etc/sddm.conf"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager >"$test_tmp/dm-sddm-conf.out" 2>&1 ||
  fail "display-manager setup fails with SDDM's main config present" "$(<"$test_tmp/dm-sddm-conf.out")"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$system_root/etc/greetd/config.toml" &&
  ! grep -q '^\[initial_session\]' "$system_root/etc/greetd/config.toml" ||
  fail "greetd autologs in a drop-in's user that sddm.conf cleared" "$(<"$system_root/etc/greetd/config.toml")"
pass "greetd carries SDDM's autologin as its drop-ins and main config decide it together"

# --- A deferred install's pending one-boot cleanup marks SDDM's autologin as
# temporary, so greetd signs that user in without making it permanent.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=enabled\ngreetd=disabled\ndefault=graphical.target\n' >"$systemctl_state"
mkdir -p "$system_root/etc/systemd/system/graphical.target.wants" "$system_root/etc/sddm.conf.d" "$system_root/etc/greetd"
ln -s /usr/lib/systemd/system/sddm.service "$system_root/etc/systemd/system/display-manager.service"
ln -s /usr/lib/systemd/system/omarchy-provision-autologin-once.service \
  "$system_root/etc/systemd/system/graphical.target.wants/omarchy-provision-autologin-once.service"
printf '[Autologin]\nUser=%s\nSession=omarchy\n' "$(id -un)" >"$system_root/etc/sddm.conf.d/autologin.conf"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager >"$test_tmp/dm-autologin-once.out" 2>&1 ||
  fail "display-manager setup fails with a pending one-boot autologin" "$(<"$test_tmp/dm-autologin-once.out")"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$system_root/etc/greetd/config.toml" &&
  ! grep -q '^\[initial_session\]' "$system_root/etc/greetd/config.toml" ||
  fail "greetd makes a pending one-boot autologin permanent" "$(<"$system_root/etc/greetd/config.toml")"
pass "greetd keeps a pending one-boot autologin temporary"

# --- With nothing of SDDM's to carry over, greetd signs in the overlay's owner
# without autologin. Rollback still restores its files and target, consumes the
# transaction, and reports the service-state problem if greetd was removed out
# of band.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_display_manager_prerequisites
printf 'sddm=missing\ngreetd=disabled\ndefault=multi-user.target\n' >"$systemctl_state"
# A rollback baseline that cannot be flushed is never made active, and nothing
# it would undo is changed.
# Its records are flushed only once they can all be listed.
for baseline_failure in flush listing; do
  if [[ $baseline_failure == "flush" ]]; then
    sync_fail='^sync -- .*/display-manager/transactions/[.][0-9]+[.]partial/'
    find_fail=''
  else
    sync_fail=''
    find_fail='-maxdepth 1'
  fi
  if OMARCHY_TEST_SYNC_FAIL="$sync_fail" OMARCHY_TEST_FIND_FAIL="$find_fail" OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" \
    run_setup display-manager >"$test_tmp/baseline-flush.out" 2>&1; then
    fail "setup proceeds with a rollback baseline that is not on disk: $baseline_failure"
  fi
  [[ ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active && ! -e $system_root/usr/local/share/omarchy-overlay &&
    ! -e $system_root/usr/local/share/wayland-sessions/omarchy.desktop ]] && grep -qx 'greetd=disabled' "$systemctl_state" ||
    fail "a rollback baseline that is not on disk is made active or followed by changes: $baseline_failure"
done
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup display-manager >/dev/null
[[ -f $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active ]] ||
  fail "a rerun after a failed baseline flush does not record its transaction"
grep -qx "command = \"/usr/local/share/omarchy-overlay/splash/greeter $(id -un)\"" "$system_root/etc/greetd/config.toml" ||
  fail "greetd does not sign in the overlay's owner where SDDM named nobody" "$(<"$system_root/etc/greetd/config.toml")"
if grep -q '^\[initial_session\]' "$system_root/etc/greetd/config.toml"; then
  fail "greetd turns on autologin that SDDM never had" "$(<"$system_root/etc/greetd/config.toml")"
fi
if grep -q 'systemctl.*sddm' "$sudo_log"; then
  fail "display-manager touches an SDDM that is not installed" "$(<"$sudo_log")"
fi
# A greetd that stays enabled keeps its files: disabling it failed, not merely
# found nothing to disable.
if OMARCHY_TEST_SUDO_FAIL='^systemctl disable greetd' OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback >"$test_tmp/greetd-stays.out" 2>&1; then
  fail "rollback completes while greetd stays enabled" "$(<"$test_tmp/greetd-stays.out")"
fi
grep -q 'greetd is still enabled' "$test_tmp/greetd-stays.out" &&
  [[ -f $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active && -x $system_root/usr/local/share/omarchy-overlay/splash/greeter ]] ||
  fail "rollback removes the login screen of a greetd it could not disable" "$(<"$test_tmp/greetd-stays.out")"
# A greetd whose state systemctl cannot report keeps its files too.
if OMARCHY_TEST_SYSTEMCTL_PROBE_FAIL=greetd.service OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback >"$test_tmp/greetd-unknown.out" 2>&1; then
  fail "rollback completes although systemctl could not report greetd's state"
fi
[[ -f $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active && -x $system_root/usr/local/share/omarchy-overlay/splash/greeter ]] ||
  fail "rollback removes the login screen of a greetd whose state it could not read" "$(<"$test_tmp/greetd-unknown.out")"
printf 'sddm=missing\ngreetd=missing\ndefault=graphical.target\n' >"$systemctl_state"
state_root="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager"
ledger="$system_root/etc/omarchy/installation.conf"
# A valid ledger that cannot be read keeps the restored rollback open.
chmod 000 "$ledger"
if rollback_output=$(OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback 2>&1); then
  fail "a rollback closes although its ledger could not be read" "$rollback_output"
fi
chmod 0644 "$ledger"
grep -q 'could not be read, or is invalid; the rollback stays open' <<<"$rollback_output" &&
  [[ -f $state_root/active && -f $state_root/transactions/$(<"$state_root/active")/rolled-back-at ]] &&
  grep -q 'OMARCHY_DESKTOP_STAGES=.*display-manager' "$ledger" ||
  fail "a ledger that could not be read closes the rollback or changes the ledger" "$rollback_output"
grep -q "Warning: could not disable greetd" <<<"$rollback_output" ||
  fail "rollback does not report a missing greetd unit" "$rollback_output"
# Readable again, the retry closes; its last step, flushing the removal of the
# active record, fails. Everything else is done and on disk, so the next retry
# has nothing to do but that flush.
if rollback_output=$(OMARCHY_TEST_SYNC_FAIL="^sync -- $state_root\$" OMARCHY_TEST_INSTALLED_PACKAGES='' \
  run_setup display-manager-rollback 2>&1); then
  fail "a rollback whose last flush failed reports success" "$rollback_output"
fi
grep -q 'is restored; closing it' <<<"$rollback_output" && grep -qx 'OMARCHY_DESKTOP_STAGES=core,link,config' "$ledger" ||
  fail "the retry after the ledger became readable does not close the rollback" "$rollback_output"
# Before that flush, a ledger that cannot be read is no confirmation that
# nothing is left to do.
chmod 000 "$ledger"
if OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback >"$test_tmp/no-active-unreadable.out" 2>&1; then
  fail "a rollback with no active record takes an unreadable ledger for a closed one"
fi
chmod 0644 "$ledger"
grep -q 'could not be read, or is invalid' "$test_tmp/no-active-unreadable.out" ||
  fail "an unreadable ledger with no active record is not reported" "$(<"$test_tmp/no-active-unreadable.out")"
: >"$sudo_log"
: >"$sync_log"
retry_output=$(OMARCHY_TEST_INSTALLED_PACKAGES='' run_setup display-manager-rollback 2>&1) ||
  fail "a retry after the last flush failed does not succeed" "$retry_output"
grep -q 'nothing to roll back' <<<"$retry_output" && grep -qx "sync -- $state_root" "$sync_log" ||
  fail "a retry after the last flush failed does not flush the state directory" "$retry_output"
if grep -q '^systemctl \|^rm \|^cp \|^install \|^mv ' "$sudo_log"; then
  fail "a retry after the last flush failed writes anything else" "$(<"$sudo_log")"
fi
grep -qx 'default=multi-user.target' "$systemctl_state" ||
  fail "a missing greetd unit prevents rollback from restoring the default target" "$(<"$systemctl_state")"
[[ ! -e $test_home/.local/state/omarchy/dev-setup-desktop/display-manager/active ]] ||
  fail "a missing greetd unit leaves the rollback transaction armed"
pass "greetd signs in the owner when SDDM named nobody, and rollback tells a missing greetd from one it cannot disable"

# --- An overlay still on the SDDM login an earlier release set up keeps it
# through updates. Greetd is set up only after that SDDM login is rolled back,
# which its own rollback still does as before.
reset_run
printf '[omarchy]\nServer = x\n' >"$pacman_conf"
seed_registration core,link,config,session-entry,display-manager
seed_config_prerequisites
printf 'sddm=enabled\ngreetd=disabled\ndefault=graphical.target\n' >"$systemctl_state"
mkdir -p \
  "$system_root/etc/systemd/system" \
  "$system_root/etc/sddm.conf.d" \
  "$system_root/usr/share/sddm/themes/omarchy" \
  "$system_root/var/lib/sddm" \
  "$system_root/usr/local/share/wayland-sessions"
ln -s /usr/lib/systemd/system/sddm.service "$system_root/etc/systemd/system/display-manager.service"
echo 'omarchy sddm theme selection' >"$system_root/etc/sddm.conf.d/10-theme.conf"
echo 'omarchy sddm greeter' >"$system_root/usr/share/sddm/themes/omarchy/Main.qml"
printf '[Last]\nUser=%s\n' "$(id -un)" >"$system_root/var/lib/sddm/state.conf"
cp "$fake_checkout/default/wayland-sessions/omarchy.desktop" "$system_root/usr/local/share/wayland-sessions/omarchy.desktop"
# The SDDM release's transaction, from before its inventory was versioned:
# SDDM disabled, multi-user boot, and none of its files present.
legacy_id=1700000000000000000
state_root="$test_home/.local/state/omarchy/dev-setup-desktop/display-manager"
legacy_dir="$state_root/transactions/$legacy_id"
mkdir -p "$legacy_dir/backup"
printf 'disabled\n' >"$legacy_dir/sddm-enabled-before"
printf 'multi-user.target\n' >"$legacy_dir/default-target-before"
for index in 0 1 2 3 4 5 6 7; do
  printf 'absent\n' >"$legacy_dir/path-$index-state"
done
printf '%s\n' "$legacy_id" >"$state_root/active"

OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts --check display-manager >/dev/null ||
  fail "update preflight refuses the SDDM login an earlier release set up"
[[ ! -s $sudo_log ]] || fail "update preflight on an SDDM-era login changes host state" "$(<"$sudo_log")"
legacy_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup artifacts display-manager)
grep -q 'leaves as it is: the SDDM login an earlier release set up' <<<"$legacy_output" &&
  grep -q 'omarchy overlay setup display-manager' <<<"$legacy_output" ||
  fail "update does not say how to switch an SDDM-era login to greetd" "$legacy_output"
if grep -q 'greetd\|systemctl\|omarchy-overlay\|sddm' "$sudo_log"; then
  fail "update changes an SDDM-era login" "$(<"$sudo_log")"
fi
[[ ! -e $system_root/etc/greetd/config.toml && ! -e $system_root/usr/local/share/omarchy-overlay && ! -e $legacy_dir/inventory ]] ||
  fail "update installs greetd's login screen or rewrites the SDDM transaction"
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages" run_setup packages core display-manager >/dev/null
grep -qx 'pacman -Syu --needed --noconfirm' "$sudo_log" ||
  fail "update package reconciliation installs greetd for an SDDM-era login" "$(<"$sudo_log")"
status_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup status)
grep -q 'display-manager: SDDM login from an earlier release, still in use' <<<"$status_output" ||
  fail "status does not report an SDDM-era login that needs the stage rerun" "$status_output"
pass "updates leave the SDDM login an earlier release set up working, and say how to switch"

# Setting up greetd over it is refused before anything changes: the SDDM
# login is rolled back first, by its own rollback.
: >"$sudo_log"
cp "$system_root/etc/omarchy/installation.conf" "$test_tmp/legacy-ledger"
if OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >"$test_tmp/legacy-refused.out" 2>&1; then
  fail "greetd setup goes ahead over an earlier release's SDDM login"
fi
grep -q "still has the SDDM login an earlier release set up (transaction $legacy_id)" "$test_tmp/legacy-refused.out" &&
  grep -q 'omarchy overlay setup display-manager-rollback' "$test_tmp/legacy-refused.out" ||
  fail "the refusal does not say to roll the SDDM login back first" "$(<"$test_tmp/legacy-refused.out")"
[[ ! -s $sudo_log && $(<"$state_root/active") == "$legacy_id" && ! -e $system_root/etc/greetd/config.toml &&
  ! -e $system_root/usr/local/share/omarchy-overlay ]] && cmp -s "$test_tmp/legacy-ledger" "$system_root/etc/omarchy/installation.conf" &&
  [[ $(find "$state_root/transactions" -mindepth 1 -maxdepth 1 | wc -l) == 1 ]] ||
  fail "a refused greetd setup changes the host or the transactions" "$(<"$sudo_log")"
pass "greetd setup is refused over an earlier release's SDDM login, before any change"

# The SDDM stage is rolled back as before. Its ledger is malformed here, so the
# restored rollback stays open; repairing the ledger is allowed meanwhile, and
# the next rollback closes it.
printf 'invalid descriptor\n' >"$system_root/etc/omarchy/installation.conf"
: >"$sudo_log"
if rollback_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager-rollback 2>&1); then
  fail "a rollback closes over a malformed ledger" "$rollback_output"
fi
grep -qx 'systemctl disable sddm.service' "$sudo_log" && grep -qx 'systemctl set-default multi-user.target' "$sudo_log" ||
  fail "the SDDM transaction does not restore its own service and target" "$(<"$sudo_log")"
[[ ! -e $system_root/etc/sddm.conf.d/10-theme.conf && ! -e $system_root/usr/share/sddm/themes/omarchy &&
  ! -e $system_root/var/lib/sddm/state.conf && ! -e $system_root/usr/local/share/wayland-sessions/omarchy.desktop ]] ||
  fail "the SDDM transaction does not restore its frozen paths"
[[ $(<"$state_root/active") == "$legacy_id" && -f $legacy_dir/rolled-back-at ]] && grep -qx 'invalid descriptor' "$system_root/etc/omarchy/installation.conf" &&
  grep -q "register --repair" <<<"$rollback_output" ||
  fail "a malformed ledger closes the rollback, or the error gives no repair path" "$rollback_output"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup register --repair core link config >"$test_tmp/repair-during-close.out" 2>&1 ||
  fail "the ledger cannot be repaired while a rollback waits for it" "$(<"$test_tmp/repair-during-close.out")"
rollback_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager-rollback 2>&1)
grep -q "transaction $legacy_id is restored; closing it" <<<"$rollback_output" ||
  fail "the rollback does not close once its ledger is repaired" "$rollback_output"
[[ ! -e $state_root/active ]] || fail "the SDDM transaction stays armed after its rollback"
if grep -q 'OMARCHY_DESKTOP_STAGES=.*display-manager' "$system_root/etc/omarchy/installation.conf"; then
  fail "the SDDM transaction's rollback still records display-manager"
fi
grep -q 'retained packages: sddm qt6-wayland' <<<"$rollback_output" ||
  fail "the SDDM transaction's rollback states its package boundary" "$rollback_output"
pass "the SDDM-era stage is rolled back through its frozen path mapping, as before"

# Then greetd sets up from the state before the SDDM stage, and rolls back to it.
: >"$sudo_log"
OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager >/dev/null
greetd_id=$(<"$state_root/active")
[[ $greetd_id != "$legacy_id" && $(<"$state_root/transactions/$greetd_id/sddm-enabled-before") == "disabled" ]] &&
  [[ $(<"$state_root/transactions/$greetd_id/default-target-before") == "multi-user.target" ]] ||
  fail "greetd after an SDDM-era rollback does not record the state before the SDDM stage"
rollback_output=$(OMARCHY_TEST_INSTALLED_PACKAGES="$core_packages greetd" run_setup display-manager-rollback 2>&1)
[[ ! -e $state_root/active && ! -e $system_root/usr/local/share/omarchy-overlay/splash ]] &&
  grep -qx 'default=multi-user.target' "$systemctl_state" && grep -qx 'greetd=disabled' "$systemctl_state" ||
  fail "greetd set up after an SDDM-era rollback does not roll back cleanly" "$rollback_output"
pass "after the SDDM-era stage is rolled back, greetd sets up and rolls back on its own"

# --- all: every stage in dependency order, repo missing from pacman.conf.
reset_run
printf '[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pacman_conf"
run_setup all >/dev/null

grep -qx -- "-v" "$sudo_log" || fail "sudo credentials are primed" "$(<"$sudo_log")"
grep -q "cp -f $pacman_conf $pacman_conf.omarchy-overlay-setup." "$sudo_log" ||
  fail "pacman.conf is backed up before the repo is added" "$(<"$sudo_log")"
grep -qx "pacman -Syu --needed hyprland foot quickshell ttf-jetbrains-mono-nerd-basic omarchy-keyring alsa-utils nautilus bluez grim brightnessctl" "$sudo_log" ||
  fail "all installs every package group in one transaction" "$(<"$sudo_log")"
grep -qx "mv -fT -- $system_root/usr/local/share/wayland-sessions/.omarchy.desktop.omarchy-new $system_root/usr/local/share/wayland-sessions/omarchy.desktop" "$sudo_log" ||
  fail "the session entry lands in /usr/local/share/wayland-sessions" "$(<"$sudo_log")"
if (( $(wc -l <"$sudo_log") != 9 + 2 * published_file )); then
  fail "no direct sudo invocations happen beyond the expected nine and two published files" "$(<"$sudo_log")"
fi
pass "direct sudo invocations are exactly the expected ones (apply-lock's contract is its own)"

grep -qx "tee $omarchy_conf" "$sudo_log" ||
  fail "the checkout is linked without the dev sudoers policy" "$(<"$sudo_log")"
grep -qx "apply-lock" "$call_log" || fail "lock screen PAM setup runs" "$(<"$call_log")"
grep -qx "theme-set tokyo-night headless=1" "$call_log" || fail "the default theme is generated headlessly" "$(<"$call_log")"
grep -qx "theme-set-gnome" "$call_log" || fail "the default theme is synchronized to GTK applications" "$(<"$call_log")"
grep -qx "sudo-keepalive" "$call_log" || fail "package installation keeps sudo credentials alive" "$(<"$call_log")"
grep -qx "xdg-mime default folio.desktop inode/directory" "$call_log" ||
  fail "the files stage registers the default directory handler" "$(<"$call_log")"
pass "runtime link, lock PAM, mime registration, and desktop theme generation all run"

uwsm_env="$test_home/.config/uwsm/env.d/10-omarchy"
[[ -f $uwsm_env ]] || fail "the uwsm environment file is written"
grep -q '/etc/omarchy.conf' "$uwsm_env" || fail "uwsm environment resolves OMARCHY_PATH from /etc/omarchy.conf" "$(<"$uwsm_env")"
grep -q 'default/bash/env-bootstrap' "$uwsm_env" || fail "uwsm environment sources env-bootstrap" "$(<"$uwsm_env")"
grep -q 'default/uwsm/env.d/10-omarchy' "$uwsm_env" || fail "uwsm environment chains the packaged session defaults" "$(<"$uwsm_env")"
if grep -qF "$fake_checkout" "$uwsm_env"; then
  fail "uwsm environment embeds no checkout pathname" "$(<"$uwsm_env")"
fi
pass "uwsm environment reproduces the packaged chain without embedding the path"

[[ -f $test_home/.local/share/fonts/omarchy.ttf ]] || fail "the icon font is installed"
[[ -f $test_home/.config/hypr/hyprland.lua ]] || fail "desktop configs are seeded"
[[ -f $test_home/.config/foot/foot.ini ]] || fail "foot config is seeded"
[[ -L $test_home/.config/btop/themes/current.theme ]] || fail "btop follows the generated Omarchy theme"
cmp -s "$fake_checkout/icon.txt" "$test_home/.config/omarchy/branding/about.txt" ||
  fail "config seeds the default About branding when absent"
cmp -s "$fake_checkout/logo.txt" "$test_home/.config/omarchy/branding/screensaver.txt" ||
  fail "config seeds the default screensaver branding when absent"
if [[ -e $test_home/.config/git || -e $test_home/.config/tmux ]]; then
  fail "non-desktop configs are not seeded by default"
fi
[[ -f $test_home/.local/state/omarchy/done/first-run-user ]] || fail "first-run provisioning is marked complete"
pass "font, desktop-only configs, and the first-run marker land in \$HOME"

[[ $(<"$test_home/.config/omarchy/defaults/dictation") == "voxtype" ]] ||
  fail "config records an installed Voxtype instead of the cloud default" "$(<"$test_home/.config/omarchy/defaults/dictation")"
pass "config never seeds the cloud dictation default and keeps an installed Voxtype"

# --- all with existing repo, --no-session-entry, --all-configs, theme
# --- normalization, and backup of a pre-existing uwsm env file.
reset_run
mkdir -p "$test_home/.config/uwsm/env.d"
echo 'user tweak' >"$test_home/.config/uwsm/env.d/10-omarchy"
# shellcheck disable=SC2016
printf '[omarchy]\nSigLevel = Optional TrustAll\nServer = https://pkgs.omarchy.org/stable/$arch\n' >"$pacman_conf"
mkdir -p "$test_home/.config/omarchy/defaults"
echo 'my-backend' >"$test_home/.config/omarchy/defaults/dictation"
run_setup all --no-session-entry --all-configs --theme "Catppuccin" >/dev/null
[[ $(<"$test_home/.config/omarchy/defaults/dictation") == "my-backend" ]] ||
  fail "reseeding every config keeps the chosen dictation backend" "$(<"$test_home/.config/omarchy/defaults/dictation")"

if grep -q "tee -a $pacman_conf" "$sudo_log"; then
  fail "an existing [omarchy] repo is left alone" "$(<"$sudo_log")"
fi
if grep -q "wayland-sessions" "$sudo_log"; then
  fail "--no-session-entry skips the greeter entry" "$(<"$sudo_log")"
fi
if (( $(wc -l <"$sudo_log") != 7 + published_file )); then
  fail "only sudo -v, pinned key setup, pacman, runtime link, and ledger write run as direct sudo invocations" "$(<"$sudo_log")"
fi
grep -qx "theme-set catppuccin headless=1" "$call_log" || fail "theme names are normalized like omarchy-theme-set" "$(<"$call_log")"
[[ -f $test_home/.config/git/config && -f $test_home/.config/tmux/tmux.conf ]] ||
  fail "--all-configs seeds every shipped config"
pass "existing repo, --no-session-entry, --all-configs, and normalization behave"

# uwsm sources every file in env.d, so the backup must land elsewhere and
# env.d must hold nothing but the active file.
mapfile -t uwsm_env_dir_files < <(find "$test_home/.config/uwsm/env.d" -type f)
if (( ${#uwsm_env_dir_files[@]} != 1 )) || [[ ${uwsm_env_dir_files[0]} != "$test_home/.config/uwsm/env.d/10-omarchy" ]]; then
  fail "env.d contains only the active uwsm env file" "${uwsm_env_dir_files[*]}"
fi
mapfile -t uwsm_backups < <(find "$test_home/.config/uwsm/backups" -name '10-omarchy.bak.*')
(( ${#uwsm_backups[@]} == 1 )) || fail "a pre-existing uwsm env file is backed up exactly once outside env.d"
grep -qx 'user tweak' "${uwsm_backups[0]}" || fail "the uwsm backup preserves the previous content"
grep -q '/etc/omarchy.conf' "$test_home/.config/uwsm/env.d/10-omarchy" ||
  fail "the uwsm env file is replaced with the bootstrap version"
pass "a pre-existing uwsm env file is backed up outside env.d, which keeps only the active file"

# --- status after a full run reports completion of the user-level stages.
status_output=$(OMARCHY_TEST_PRODUCT_INSTALLED='' run_setup status)
grep -q 'link: linked to this checkout' <<<"$status_output" || fail "status verifies the link points at this checkout" "$status_output"
grep -q 'link: uwsm environment present' <<<"$status_output" || fail "status sees the uwsm environment" "$status_output"
grep -q 'config: seeded' <<<"$status_output" || fail "status sees the seeded config" "$status_output"
pass "status reflects completed stages"

mv "$test_home/.config/omarchy/branding/screensaver.txt" "$test_home/.config/omarchy/branding/screensaver.txt.missing"
status_output=$(OMARCHY_TEST_PRODUCT_INSTALLED='' run_setup status)
grep -q 'config: not seeded' <<<"$status_output" ||
  fail "status reports config incomplete when required branding is absent" "$status_output"
pass "status includes required runtime branding in config completeness"
