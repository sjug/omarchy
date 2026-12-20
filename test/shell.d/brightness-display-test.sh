#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

test_tmp=$(mktemp -d)
mock_bin="$test_tmp/bin"
call_log="$test_tmp/calls"

# Lets go of whatever a failed case left held and waits for it, so no child
# outlives the test.
cleanup() {
  : >"$call_log.release-scan" 2>/dev/null || true
  : >"$call_log.release-read" 2>/dev/null || true
  wait 2>/dev/null || true
  rm -rf "$test_tmp"
}
trap cleanup EXIT

runtime_dir="$test_tmp/runtime"
mkdir -p "$mock_bin" "$runtime_dir"

cat >"$mock_bin/omarchy-hyprland-monitor-focused-apple" <<'SH'
#!/bin/bash
exit 1
SH

cat >"$mock_bin/omarchy-hyprland-monitor-focused" <<'SH'
#!/bin/bash
printf '%s\n' "${FOCUSED_MONITOR:-eDP-1}"
SH

cat >"$mock_bin/omarchy-hw-display" <<'SH'
#!/bin/bash
printf 'mock_backlight\n'
SH

cat >"$mock_bin/brightnessctl" <<'SH'
#!/bin/bash
printf 'brightnessctl %s\n' "$*" >>"$CALL_LOG"
if [[ $* == *" -m"* ]]; then
  printf 'mock_backlight,backlight,40,40%%\n'
fi
SH

cat >"$mock_bin/ddcutil" <<'SH'
#!/bin/bash
printf 'ddcutil %s\n' "$*" >>"$CALL_LOG"

# Waits, for the cases that queue calls behind one another, until the test
# lets go by creating the file. A test that never does has lost track of its
# calls: after ten seconds the command fails, and says so.
hold_until() {
  for _ in {1..500}; do
    [[ -e $1 ]] && return 0
    sleep 0.02
  done
  printf 'held call was never let go: %s\n' "$1" >>"$CALL_LOG"
  rm -rf "$CALL_LOG.scanning" "$CALL_LOG".reading-bus-*
  exit 1
}

if [[ $* == *" detect --brief"* ]]; then
  if [[ -n ${DDC_HOLD_SCAN:-} ]]; then
    mkdir "$CALL_LOG.scanning" 2>/dev/null || printf 'overlapping scans\n' >>"$CALL_LOG"
    hold_until "$CALL_LOG.release-scan"
    rmdir "$CALL_LOG.scanning" 2>/dev/null || true
  fi
  cat <<EOF
Display 1
   I2C bus:             /dev/i2c-${DDC_BUS:-7}
   DRM connector:       card1-${DDC_CONNECTOR:-DP-1}
EOF
  if [[ -n ${DDC_SECOND_CONNECTOR:-} ]]; then
    cat <<EOF

Display 2
   I2C bus:             /dev/i2c-${DDC_SECOND_BUS:-9}
   DRM connector:       card${DDC_SECOND_CARD:-1}-$DDC_SECOND_CONNECTOR
EOF
  fi
elif [[ $* == *" getvcp 10 "* ]]; then
  # A read during a scan, or two reads of one bus at once, make the real
  # ddcutil give up.
  [[ ! -d $CALL_LOG.scanning ]] || printf 'read of bus %s during a scan\n' "$2" >>"$CALL_LOG"
  mkdir "$CALL_LOG.reading-bus-$2" 2>/dev/null || printf 'overlapping reads of bus %s\n' "$2" >>"$CALL_LOG"
  if [[ -n ${DDC_HOLD_READ:-} ]]; then
    hold_until "$CALL_LOG.release-read"
  fi
  rmdir "$CALL_LOG.reading-bus-$2" 2>/dev/null || true
  [[ ${DDC_READ_FAIL:-0} == "1" ]] && exit 1
  # With DDC_READS_THAT_ANSWER only that many reads answer, counted here.
  if [[ -n ${DDC_READS_THAT_ANSWER:-} ]]; then
    printf 'x' >>"$CALL_LOG.reads"
    (( $(wc -c <"$CALL_LOG.reads") <= DDC_READS_THAT_ANSWER )) || exit 1
  fi
  if [[ -n ${DDC_BUS_AS_CURRENT:-} ]]; then
    # Each bus answers with its own number.
    printf 'VCP 10 C %s 100\n' "$2"
  else
    printf 'VCP 10 C %s %s\n' "${DDC_CURRENT:-40}" "${DDC_MAXIMUM:-80}"
  fi
fi
SH

chmod +x "$mock_bin"/*

# A copy of the command reads its platform file from a fixture root (none
# unless a case writes one, whatever the machine running the suite has
# installed) and its DRM connectors from a fixture directory.
platform_root="$test_tmp/platform"
mkdir -p "$platform_root" "$test_tmp/copy"
brightness_display="$test_tmp/copy/omarchy-brightness-display"
platform_root_copy "$ROOT/bin/omarchy-brightness-display" "$brightness_display" "$platform_root"
sed -i "s|/sys/class/drm|$test_tmp/drm|g" "$brightness_display"
grep -qF "$test_tmp/drm/card" "$brightness_display" || fail "omarchy-brightness-display reads DRM connectors from the fixture"

# The real flock, with each call logged beside the call log, so a case that
# queues calls behind one another can tell when they have arrived.
cat >"$mock_bin/flock" <<SH
#!/bin/bash
printf 'flock %s\\n' "\$*" >>"\$CALL_LOG.locks"
exec "$(command -v flock)" "\$@"
SH
chmod +x "$mock_bin/flock"

run_brightness() {
  CALL_LOG="$call_log" XDG_RUNTIME_DIR="$runtime_dir" \
    PATH="$mock_bin:$ROOT/bin:$PATH" "$brightness_display" "$@"
}

# Waits until the call log has $1 lines matching $2. A case goes on only once
# its calls are where it means them to be: if they are not within five
# seconds, it fails here and not on whatever they do next.
wait_for_calls() {
  local count=""

  for _ in {1..250}; do
    count=$(grep -cE "$2" "${3:-$call_log}" 2>/dev/null || true)
    (( ${count:-0} >= $1 )) && return 0
    sleep 0.02
  done
  fail "the calls a case waits for never arrived" "wanted $1 of '$2', saw ${count:-0}"
}

# The same for calls that have asked for a lock: every one of them with $2
# "exclusive", those that asked to share one with "shared".
wait_for_locks() {
  local pattern='^flock [0-9]+$'

  [[ $2 == "exclusive" ]] || pattern='^flock -s [0-9]+$'
  wait_for_calls "$1" "$pattern" "$call_log.locks"
}

# Starts over with nothing cached and no call logged.
ddc_cache="$runtime_dir/omarchy-brightness-display-ddc"
reset_ddc() {
  rm -rf "$ddc_cache" "$call_log".*
  : >"$call_log"
}

brightness=$(run_brightness --monitor DP-1)
[[ $brightness == "50" ]] || fail "external brightness is converted to a percentage" "actual: $brightness"
pass "external brightness is converted to a percentage"

(( $(grep -c '^ddcutil --skip-ddc-checks detect --brief$' "$call_log") == 1 )) || fail "DDC bus is detected once"
run_brightness --monitor DP-1 >/dev/null
(( $(grep -c '^ddcutil --skip-ddc-checks detect --brief$' "$call_log") == 1 )) || fail "DDC bus mapping is cached"
pass "DDC bus mapping is cached"

run_brightness --no-osd --monitor DP-1 25%
grep -F 'ddcutil --bus 7 --noverify setvcp 10 20' "$call_log" >/dev/null || \
  fail "external percentage is converted to the monitor VCP range"
pass "external percentage is converted to the monitor VCP range"

get_count=$(grep -c ' getvcp 10 ' "$call_log")
run_brightness --no-osd --monitor DP-1 30%
(( $(grep -c ' getvcp 10 ' "$call_log") == get_count )) || \
  fail "absolute external brightness reuses the cached VCP range"
grep -F 'ddcutil --bus 7 --noverify setvcp 10 24' "$call_log" >/dev/null || \
  fail "absolute external brightness skips write verification"
pass "absolute external brightness reuses the cached VCP range"

brightness=$(run_brightness --monitor eDP-1)
[[ $brightness == "40" ]] || fail "internal monitor uses the kernel backlight" "actual: $brightness"
grep -F 'brightnessctl -d mock_backlight -m' "$call_log" >/dev/null || \
  fail "internal monitor queries brightnessctl"
pass "internal monitor uses the kernel backlight"

brightness=$(FOCUSED_MONITOR=DP-1 run_brightness)
[[ $brightness == "50" ]] || fail "brightness follows the focused external monitor" "actual: $brightness"
pass "brightness follows the focused external monitor"

detect_count=$(grep -c ' detect --brief' "$call_log")
if DDC_CONNECTOR=DP-1 run_brightness --monitor DP-2 >/dev/null 2>&1; then
  fail "unsupported external monitor has no brightness backend"
fi
if DDC_CONNECTOR=DP-1 run_brightness --monitor DP-2 >/dev/null 2>&1; then
  fail "cached unsupported external monitor has no brightness backend"
fi
(( $(grep -c ' detect --brief' "$call_log") == detect_count + 1 )) || \
  fail "unsupported external monitor detection is temporarily cached"
pass "unsupported external monitor has no brightness backend"

# Right after login nothing is cached, and the monitor panel reads every
# monitor at once from every screen. The first scan is held until all nine
# calls have asked: they are answered by that scan and at most one more, each
# gets its own monitor's brightness from its own bus, one that no scan found
# fails, and no call talks to a bus during a scan or while another call does.
reset_ddc
burst_pids=()
for reader in 1 2 3; do
  for name in DP-1 DP-2 HDMI-A-1; do
    {
      status=0
      brightness=$(DDC_HOLD_SCAN=1 DDC_SECOND_CONNECTOR=DP-2 DDC_BUS_AS_CURRENT=1 run_brightness --monitor "$name" 2>/dev/null) || status=$?
      printf '%s %s\n' "$status" "$brightness" >"$test_tmp/burst-$reader-$name"
    } >/dev/null 2>&1 &
    burst_pids+=($!)
  done
done
wait_for_locks 9 exclusive
: >"$call_log.release-scan"
wait "${burst_pids[@]}"
scans=$(grep -c ' detect --brief' "$call_log")
(( scans >= 1 && scans <= 2 )) ||
  fail "calls that start together with nothing cached share their DDC scans" "$scans scans for 9 calls"
if grep -q 'overlapping\|during a scan' "$call_log"; then
  fail "calls overlap on a bus" "$(grep 'overlapping\|during a scan' "$call_log")"
fi
for reader in 1 2 3; do
  [[ $(<"$test_tmp/burst-$reader-DP-1") == "0 7" && $(<"$test_tmp/burst-$reader-DP-2") == "0 9" && $(<"$test_tmp/burst-$reader-HDMI-A-1") == "1 " ]] ||
    fail "every call of the burst answers for its own monitor" "$(head "$test_tmp"/burst-"$reader"-*)"
done
pass "calls that start together share their DDC scans and take turns on a bus"

# A scan settles nothing for a monitor that did not ask. One that moved to
# another bus since is found there by its own scan, so a write reaches it and
# not whatever now answers on the bus an earlier scan saw it on.
reset_ddc
DDC_SECOND_CONNECTOR=DP-2 run_brightness --monitor DP-1 >/dev/null
[[ ! -e $ddc_cache/DP-2.bus ]] || fail "a scan caches a bus for a monitor that did not ask" "$(<"$ddc_cache/DP-2.bus")"
DDC_SECOND_CONNECTOR=DP-2 DDC_SECOND_BUS=11 run_brightness --no-osd --monitor DP-2 50% >/dev/null
grep -q '^ddcutil --bus 11 --noverify setvcp 10 ' "$call_log" || fail "a write goes to the bus the monitor is on now" "$(grep setvcp "$call_log")"
if grep -q '^ddcutil --bus 9 ' "$call_log"; then
  fail "a write reaches the bus an earlier scan saw the monitor on" "$(grep -- '--bus 9 ' "$call_log")"
fi
pass "a scan answers only for the monitor that asked, so a write follows a monitor to its new bus"

# The same while the scan is still under way: it saw the monitor before the
# write asked, so the write waits for it and then looks for itself.
reset_ddc
DDC_HOLD_SCAN=1 DDC_SECOND_CONNECTOR=DP-2 run_brightness --monitor DP-1 >/dev/null 2>&1 &
scan_pid=$!
wait_for_calls 1 ' detect --brief'
DDC_SECOND_CONNECTOR=DP-2 DDC_SECOND_BUS=11 run_brightness --no-osd --monitor DP-2 50% >/dev/null 2>&1 &
write_pid=$!
wait_for_locks 2 exclusive
: >"$call_log.release-scan"
wait "$scan_pid" "$write_pid" || true
grep -q '^ddcutil --bus 11 --noverify setvcp 10 ' "$call_log" ||
  fail "a write that arrives during a scan goes to the bus the monitor is on now" "$(grep -- '--bus' "$call_log")"
if grep -q '^ddcutil --bus 9 ' "$call_log"; then
  fail "a write trusts a scan that saw the monitor before the write asked" "$(grep -- '--bus 9 ' "$call_log")"
fi
pass "a write that arrives during a scan does not trust what that scan saw"

# A name two cards both use means the first of them, however the calls fall.
reset_ddc
duplicate=$(DDC_SECOND_CONNECTOR=DP-1 DDC_SECOND_CARD=2 DDC_BUS_AS_CURRENT=1 run_brightness --monitor DP-1)
[[ $duplicate == "7" ]] || fail "a connector name on two cards reads the first card's monitor" "actual: $duplicate"
pass "a connector name on two cards reads the first card's monitor"

# The wait a failed read imposes on its monitor outlasts another monitor's scan.
reset_ddc
if DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "an unreadable monitor reports a brightness"
fi
run_brightness --monitor HDMI-A-1 >/dev/null 2>&1 || true
get_count=$(grep -c ' getvcp 10 ' "$call_log")
if run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "a monitor whose read just failed is read again after another monitor's scan"
fi
(( $(grep -c ' getvcp 10 ' "$call_log") == get_count )) ||
  fail "another monitor's scan lifts the wait after a failed read"
pass "another monitor's scan does not lift the wait after a failed read"

# A call for a cached monitor waits for a scan under way rather than talking
# to a bus the scan is probing.
reset_ddc
DDC_BUS_AS_CURRENT=1 run_brightness --monitor DP-1 >/dev/null
DDC_HOLD_SCAN=1 run_brightness --monitor HDMI-A-1 >/dev/null 2>&1 &
scan_pid=$!
wait_for_calls 2 ' detect --brief'
DDC_BUS_AS_CURRENT=1 run_brightness --monitor DP-1 >"$test_tmp/read-during-scan" 2>/dev/null &
read_pid=$!
wait_for_locks 2 shared
: >"$call_log.release-scan"
wait "$scan_pid" "$read_pid" || true
[[ $(<"$test_tmp/read-during-scan") == "7" ]] || fail "a read that waited for a scan still answers" "actual: $(<"$test_tmp/read-during-scan")"
if grep -q 'during a scan' "$call_log"; then
  fail "a cached monitor is read while a scan probes its bus" "$(grep 'during a scan' "$call_log")"
fi
pass "a read waits for a scan under way"

# Calls queued behind a read act on what it found. The first read of a monitor
# is held until two more calls wait for its bus, and then fails: the monitor is
# left alone for a while, so the other two do not read it too.
reset_ddc
DDC_READ_FAIL=1 DDC_HOLD_READ=1 run_brightness --monitor DP-1 >/dev/null 2>&1 &
queue_pids=($!)
wait_for_calls 1 ' getvcp 10 '
for reader in 2 3; do
  DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1 &
  queue_pids+=($!)
done
wait_for_locks 4 exclusive
: >"$call_log.release-read"
for pid in "${queue_pids[@]}"; do
  if wait "$pid"; then
    fail "a call queued behind a failed read reports a brightness"
  fi
done
(( $(grep -c ' getvcp 10 ' "$call_log") == 1 )) ||
  fail "calls queued behind a failed read each read the monitor again" "$(grep -c ' getvcp 10 ' "$call_log") reads"
pass "calls queued behind a failed read leave the monitor alone"

# A write queued behind a read acts on what the read found as well. The
# monitor's range is cached, a read of it is held, and a write made within the
# range's lifetime waits for the bus. The read then fails, which drops the
# record so the monitor is looked for again: it may have moved, and nothing is
# written to the bus it was on.
reset_ddc
run_brightness --monitor DP-1 >/dev/null
DDC_READ_FAIL=1 DDC_HOLD_READ=1 run_brightness --monitor DP-1 >/dev/null 2>&1 &
read_pid=$!
wait_for_calls 2 ' getvcp 10 '
run_brightness --no-osd --monitor DP-1 50% >/dev/null 2>&1 &
write_pid=$!
wait_for_locks 4 exclusive
: >"$call_log.release-read"
wait "$read_pid" || true
if wait "$write_pid"; then
  fail "a write that wrote nothing reports success"
fi
if grep -q ' setvcp ' "$call_log"; then
  fail "a write goes to a bus whose record the read ahead of it dropped" "$(grep ' setvcp ' "$call_log")"
fi
[[ ! -e $ddc_cache/DP-1.bus ]] || fail "the failed read leaves the monitor's record" "$(<"$ddc_cache/DP-1.bus")"
pass "a write queued behind a read that dropped the monitor's record writes nothing"

# The first read of a monitor answers, and a second call, queued behind it
# before it did, fails once. The monitor has answered, so it is not left alone:
# the next call finds it again.
reset_ddc
DDC_READS_THAT_ANSWER=1 DDC_HOLD_READ=1 run_brightness --monitor DP-1 >/dev/null 2>&1 &
queue_pids=($!)
wait_for_calls 1 ' getvcp 10 '
DDC_READS_THAT_ANSWER=1 run_brightness --monitor DP-1 >/dev/null 2>&1 &
queue_pids+=($!)
wait_for_locks 3 exclusive
: >"$call_log.release-read"
wait "${queue_pids[@]}" || true
(( $(grep -c ' getvcp 10 ' "$call_log") == 2 )) || fail "the second of two queued calls reads the monitor" "$(grep -c ' getvcp 10 ' "$call_log") reads"
brightness=$(run_brightness --monitor DP-1) || fail "one failed read after a good one leaves the monitor alone for a while" "$(cat "$ddc_cache/DP-1.bus" 2>&1)"
[[ $brightness == "50" ]] || fail "the monitor is read again after one failed read" "actual: $brightness"
pass "one failed read behind a good one does not hide the monitor"

reset_ddc
run_brightness --monitor DP-1 >/dev/null

rm -f "$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
detect_count=$(grep -c ' detect --brief' "$call_log")
get_count=$(grep -c ' getvcp 10 ' "$call_log")
if DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "unreadable DDC brightness is reported"
fi
if DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "cached unreadable DDC brightness is reported"
fi
(( $(grep -c ' detect --brief' "$call_log") == detect_count + 1 )) || \
  fail "unreadable DDC brightness is temporarily cached"
(( $(grep -c ' getvcp 10 ' "$call_log") == get_count + 1 )) || \
  fail "cached unreadable DDC brightness is not read again"
pass "unreadable DDC brightness is temporarily cached"

printf 'unavailable 0\n' >"$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
brightness=$(run_brightness --monitor DP-1)
[[ $brightness == "50" ]] || fail "expired unreadable DDC brightness is retried" "actual: $brightness"
pass "expired unreadable DDC brightness is retried"

detect_count=$(grep -c ' detect --brief' "$call_log")
if DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "transient DDC read failure is reported"
fi
brightness=$(run_brightness --monitor DP-1)
[[ $brightness == "50" ]] || fail "transient DDC read failure on a known bus is retried on the next invocation" "actual: $brightness"
(( $(grep -c ' detect --brief' "$call_log") == detect_count + 1 )) || \
  fail "transient DDC read failure on a known bus detects the bus again"
pass "transient DDC read failure on a known bus is retried on the next invocation"

printf '7\n' >"$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
if DDC_READ_FAIL=1 run_brightness --monitor DP-1 >/dev/null 2>&1; then
  fail "unread DDC bus failure is reported"
fi
read -r cached_entry _ <"$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
[[ $cached_entry == "unavailable" ]] || fail "a bus never read successfully is temporarily cached" "actual: $cached_entry"
pass "a bus never read successfully is temporarily cached"
rm -f "$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"

printf '7 80 0\n' >"$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
get_count=$(grep -c ' getvcp 10 ' "$call_log")
DDC_MAXIMUM=100 run_brightness --no-osd --monitor DP-1 50%
(( $(grep -c ' getvcp 10 ' "$call_log") == get_count + 1 )) || \
  fail "expired external brightness range is refreshed"
grep -F 'ddcutil --bus 7 --noverify setvcp 10 50' "$call_log" >/dev/null || \
  fail "expired external brightness range uses the refreshed maximum"
pass "expired external brightness range is refreshed"

rm -f "$runtime_dir/omarchy-brightness-display-ddc/DP-1.bus"
DDC_CURRENT=4 DDC_MAXIMUM=100 run_brightness --no-osd --monitor DP-1 +5%
grep -F 'ddcutil --bus 7 --noverify setvcp 10 5' "$call_log" >/dev/null || \
  fail "external low brightness writes the one-percent target"
pass "external low brightness uses a one-percent step"

cat >"$mock_bin/hyprctl" <<'SH'
#!/bin/bash
printf '%s\n' '[
  {"name":"DP-1","focused":true,"make":"HPN","model":"OMEN X 25f"},
  {"name":"DP-2","focused":false,"make":"Apple Computer Inc","model":"StudioDisplay"}
]'
SH
chmod +x "$mock_bin/hyprctl"

PATH="$mock_bin:$PATH" "$ROOT/bin/omarchy-hyprland-monitor-focused-apple" DP-2 || \
  fail "named Apple display is detected independently of focus"
if PATH="$mock_bin:$PATH" "$ROOT/bin/omarchy-hyprland-monitor-focused-apple"; then
  fail "focused non-Apple display is not detected as Apple"
fi
pass "named Apple display is detected independently of focus"

# A platform whose display driver has no DDC channel says so: an external
# monitor whose connector has no ddc node is not probed and never dims the
# built-in panel in its place.
mkdir -p "$test_tmp/drm/card2-USB-1" "$test_tmp/drm/card2-eDP-1"
# The last line needs no newline.
printf '%s\n%s' '# no DDC channel on the display driver' 'ddc-require-connector-ddc' >"$platform_root/displays.conf"
: >"$call_log"
if run_brightness --monitor USB-1 >/dev/null 2>&1; then
  fail "an external monitor without a ddc node has no brightness backend"
fi
if run_brightness --no-osd --monitor USB-1 +5% >/dev/null 2>&1; then
  fail "setting an external monitor without a ddc node fails"
fi
printf 'ddc-require-connector-ddc\r\n' >"$platform_root/displays.conf"
if run_brightness --monitor USB-1 >/dev/null 2>&1; then
  fail "a displays.conf saved with CRLF line ends reads the same"
fi
printf '%s\n%s' '# no DDC channel on the display driver' 'ddc-require-connector-ddc' >"$platform_root/displays.conf"
[[ ! -s $call_log ]] || fail "an external monitor without a ddc node probes nothing" "$(<"$call_log")"
brightness=$(run_brightness --monitor eDP-1)
(( brightness == 40 )) || fail "the built-in panel still uses the kernel backlight" "actual: $brightness"
pass "a platform without DDC channels skips DDC for a connector without one"

rm -f "$runtime_dir/omarchy-brightness-display-ddc/"*
: >"$test_tmp/drm/card2-USB-1/ddc"
brightness=$(DDC_CONNECTOR=USB-1 run_brightness --monitor USB-1)
(( brightness == 50 )) || fail "an external monitor with a ddc node uses DDC" "actual: $brightness"
pass "a platform without DDC channels still uses DDC where a connector has one"

# Without the directive, every external monitor is probed, ddc node or not.
rm -f "$runtime_dir/omarchy-brightness-display-ddc/"* "$test_tmp/drm/card2-USB-1/ddc"
for conf in "" "ddc-require-connector-ddc extra" "ddc-future"; do
  printf '%s\n' "$conf" >"$platform_root/displays.conf"
  rm -f "$runtime_dir/omarchy-brightness-display-ddc/"*
  brightness=$(DDC_CONNECTOR=USB-1 run_brightness --monitor USB-1)
  (( brightness == 50 )) || fail "an external monitor is probed without the directive" "conf: $conf, actual: $brightness"
done
rm -f "$platform_root/displays.conf"
pass "every external monitor is probed without the directive"
