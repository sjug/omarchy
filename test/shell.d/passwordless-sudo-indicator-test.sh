#!/bin/bash

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

run_node_test <<'JS'
const fs = require('fs')
const read = name => fs.readFileSync(path.join(root, name), 'utf8')
const indicator = read('shell/plugins/bar/indicators/PasswordlessSudo.qml')
const press = new Function('root', 'disableProc', indicator.match(/onPressed: function\(\) \{([\s\S]*?)\n  \}/)[1])
const launched = []
const button = { granted: true, bar: { run: command => launched.push(command) } }
const revoke = { running: false }
press(button, revoke)
assert(revoke.running && launched.length === 0, 'clicking active sudo starts background revocation without a terminal')
button.granted = false
press(button, revoke)
assert(launched.length === 0, 'repeat clicks during revocation cannot open the enable flow')
revoke.running = false
press(button, revoke)
assert(!revoke.running && launched.length === 0, 'inactive click does not open interactive setup or revoke')
JS

# Run the public grant flows against the fixture's stand-ins and check the
# refreshes they push, without touching the host shell or user timers.
source "$SHELL_TEST_DIR/fixtures/passwordless-sudo-test.sh"
refresh="omarchy-shell -q omarchy.indicators refresh"
run_grant_flow() {
  : >"$test_tmp/commands"
  env "$@" /usr/bin/bash -p "$test_tmp/omarchy-sudo-passwordless" "${grant_args[@]}" >"$test_tmp/public.log" 2>&1 || true
}
refresh_follows() {
  grep -A1 -- "$1" "$test_tmp/commands" | grep -qxF -- "$refresh"
}
user_timers() {
  grep -c '^systemd-run --user ' "$test_tmp/commands" || true
}

grant_args=(15)
before=$EPOCHSECONDS
run_grant_flow TEST_STATUS=3 TEST_CONFIRM_STATUS=0
after=$EPOCHSECONDS
refresh_follows ' __enable [0-9]* 15$' || fail "timed enable must refresh the indicator after the grant changes"
timer=$(grep '^systemd-run --user ' "$test_tmp/commands") || fail "timed enable must schedule an expiry refresh"
timer_pattern="^systemd-run --user --quiet --collect --on-calendar=@([0-9]+) --timer-property=AccuracySec=1s -- $test_tmp/bin/omarchy-shell -q omarchy.indicators refresh$"
[[ $timer =~ $timer_pattern ]] || fail "unexpected expiry refresh timer: $timer"
deadline=${BASH_REMATCH[1]}
(( deadline >= before + 15 * 60 + 2 && deadline <= after + 15 * 60 + 2 )) || fail "expiry refresh must fire just after the wall-clock deadline"
pass "timed enable refreshes now and on a wall-clock timer just after expiry"

run_grant_flow TEST_STATUS=0
refresh_follows ' __enable [0-9]* 15$' || fail "renewal must refresh the indicator"
(( $(user_timers) == 1 )) || fail "renewal must schedule an expiry refresh"
pass "renewing a timed grant refreshes and reschedules the expiry refresh"

run_grant_flow TEST_STATUS=0 TEST_ENABLE_FAIL=1
refresh_follows ' __enable [0-9]* 15$' || fail "failed renewal must still refresh the indicator"
(( $(user_timers) == 0 )) || fail "failed renewal must not schedule an expiry refresh"
pass "a failed grant change still refreshes the indicator"

grant_args=(permanent)
run_grant_flow TEST_STATUS=3 TEST_CONFIRM_STATUS=0
refresh_follows ' __enable [0-9]* permanent$' || fail "permanent enable must refresh the indicator"
(( $(user_timers) == 0 )) || fail "permanent enable must not schedule an expiry refresh"
pass "permanent enable refreshes without scheduling an expiry refresh"

assert_disable_refreshes() {
  run_grant_flow TEST_STATUS=0
  refresh_follows ' __disable [0-9]*$' || fail "disable ${grant_args[*]} must refresh the indicator"
  (( $(user_timers) == 0 )) || fail "disable must not schedule an expiry refresh"
}
grant_args=()
assert_disable_refreshes
grant_args=(--disable)
assert_disable_refreshes
pass "disabling access refreshes the indicator"

# Without the installed copy this checkout cannot inspect grants, so the
# indicator's probe reports nothing to show, quietly and without asking sudo,
# which would log each refusal as a failed authentication. The stand-in sudo
# here would report an active grant. Usage errors still come first, and grant
# changes say why they stop.
mv "$test_tmp/installed/omarchy-sudo-passwordless" "$test_tmp/installed/absent"
: >"$test_tmp/commands"
without_installed_copy() {
  TEST_STATUS=0 /usr/bin/bash -p "$test_tmp/omarchy-sudo-passwordless" "$@" >"$test_tmp/public.log" 2>&1
}
assert_status 1 without_installed_copy --active
[[ ! -s $test_tmp/public.log ]] || fail "a probe without the installed copy is not quiet: $(<"$test_tmp/public.log")"
assert_status 1 without_installed_copy --active extra
grep -q '^Usage: ' "$test_tmp/public.log" || fail "a malformed probe without the installed copy loses its usage message"
assert_status 1 without_installed_copy 15
grep -q 'is not installed' "$test_tmp/public.log" || fail "enabling without the installed copy does not say why"
assert_status 1 without_installed_copy --disable
grep -q '^No policy was removed' "$test_tmp/public.log" || fail "disabling without the installed copy does not say that nothing was removed"
assert_status 1 without_installed_copy
grep -q '^No policy was removed' "$test_tmp/public.log" || fail "toggling without the installed copy does not say that nothing was removed"
if grep -q '^sudo ' "$test_tmp/commands"; then
  fail "sudo is asked although the installed copy is absent: $(<"$test_tmp/commands")"
fi
mv "$test_tmp/installed/absent" "$test_tmp/installed/omarchy-sudo-passwordless"
pass "without the installed copy, probes stay quiet and grant changes stop before sudo"
