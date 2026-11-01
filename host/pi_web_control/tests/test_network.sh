#!/usr/bin/env bash
# Exercise real network scripts with shell stubs; never touch host networking.
set -euo pipefail
APP_DIR=$(cd "$(dirname "$0")/.." && pwd)
LOG_FILE=$(mktemp)
TEST_STATE=$(mktemp -d)
cleanup() {
  rm -f "$LOG_FILE" "$TEST_STATE/last-good-commit" "$TEST_STATE/pending-commit" "$TEST_STATE/update-status.json"
  if [ -d "$TEST_STATE/repo/.git" ]; then rmdir "$TEST_STATE/repo/.git" "$TEST_STATE/repo"; fi
  rmdir "$TEST_STATE"
}
trap cleanup EXIT

nmcli() {
  printf '%s\n' "$*" >> "$LOG_FILE"
  case "$*" in
    *"connection show"*) return "${PROFILE_MISSING:-0}" ;;
    *"connection up"*)
      UP_COUNT=$((UP_COUNT + 1))
      if [ "${FAIL_UP:-0}" = "always" ]; then return 1; fi
      if [ "${FAIL_UP:-0}" = "once" ] && [ "$UP_COUNT" = 1 ]; then return 1; fi ;;
  esac
  return 0
}
curl() { return "${INTERNET_UNAVAILABLE:-0}"; }
sleep() { :; }

run_hotspot() (
  UP_COUNT=0
  source "$APP_DIR/scripts/start_hotspot.sh"
)
run_home() (
  UP_COUNT=0
  source "$APP_DIR/scripts/connect_home_wifi.sh"
)

: > "$LOG_FILE"
run_hotspot
grep -q '802-11-wireless.powersave 2' "$LOG_FILE"
grep -q 'ipv4.method shared ipv4.addresses 10.42.0.1/24' "$LOG_FILE"
grep -q '^--wait 15 connection up Hotspot ifname wlan0$' "$LOG_FILE"
echo 'PASS: hotspot config and bounded activation'

: > "$LOG_FILE"
FAIL_UP=once run_hotspot
test "$(grep -c 'connection up' "$LOG_FILE")" = 2
echo 'PASS: transient hotspot failure retries'

if FAIL_UP=always run_hotspot; then echo 'FAIL: permanent failure was hidden'; exit 1; fi
echo 'PASS: permanent hotspot failure is reported'

: > "$LOG_FILE"
if PROFILE_MISSING=1 run_hotspot; then echo 'FAIL: missing profile was hidden'; exit 1; fi
if grep -q 'connection modify' "$LOG_FILE"; then echo 'FAIL: modified missing profile'; exit 1; fi
echo 'PASS: missing profile is reported without creating credentials'

: > "$LOG_FILE"
run_home
test ! -s "$LOG_FILE"
echo 'PASS: working internet connection is preserved'

: > "$LOG_FILE"
INTERNET_UNAVAILABLE=1 FAIL_UP=always run_home
grep -q '^--wait 12 connection up HomeWiFi$' "$LOG_FILE"
echo 'PASS: unavailable home Wi-Fi does not fail boot'

# Simulate a fetched candidate that fails its import smoke test. No real git
# process is invoked, and the fixture is an empty temporary repository.
mkdir -p "$TEST_STATE/repo/.git"
(
  UP_COUNT=0
  git() {
    case "$*" in
      *'rev-parse HEAD') echo old12345 ;;
      *'rev-parse FETCH_HEAD') echo new12345 ;;
      *'reset --hard new12345')
        test "$(cat "$TEST_STATE/pending-commit")" = new12345 || exit 90
        echo 'candidate-recorded-before-reset' >> "$LOG_FILE" ;;
      *'reset --hard old12345') echo 'rollback-restored' >> "$LOG_FILE" ;;
    esac
    return 0
  }
  timeout() { shift; "$@"; }
  ROBOT_REPO_DIR="$TEST_STATE/repo"
  ROBOT_STATE_DIR="$TEST_STATE"
  ROBOT_ENABLE_ROLLBACK=1
  source "$APP_DIR/scripts/boot_update.sh"
)
grep -q 'candidate-recorded-before-reset' "$LOG_FILE"
grep -q 'rollback-restored' "$LOG_FILE"
grep -q '"state":"rolled-back"' "$TEST_STATE/update-status.json"
test ! -f "$TEST_STATE/pending-commit"
echo 'PASS: candidate is recorded early and a failed release rolls back'

grep -q '^--wait 15 connection up Hotspot$' "$LOG_FILE"
echo 'PASS: old installed service retains hotspot startup after a code-only update'

: > "$LOG_FILE"
(
  ROBOT_REPO_DIR="$TEST_STATE/repo"
  ROBOT_STATE_DIR="$TEST_STATE"
  ROBOT_NETWORK_PREPARED=1
  ROBOT_NETWORK_TIMEOUT_SECONDS=0
  INTERNET_UNAVAILABLE=1
  source "$APP_DIR/scripts/boot_update.sh"
)
test ! -s "$LOG_FILE"
grep -q '"state":"offline"' "$TEST_STATE/update-status.json"
echo 'PASS: new installed service leaves networking to its privileged units'
