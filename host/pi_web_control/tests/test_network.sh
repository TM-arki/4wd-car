#!/usr/bin/env bash
# Exercise real network scripts with shell stubs; never touch host networking.
set -euo pipefail
APP_DIR=$(cd "$(dirname "$0")/.." && pwd)
LOG_FILE=$(mktemp)
TEST_STATE=$(mktemp -d)
cleanup() {
  rm -f "$LOG_FILE" "$TEST_STATE/last-good-commit" "$TEST_STATE/pending-commit" "$TEST_STATE/update-status.json"
  rm -f "$TEST_STATE/services-status.json" "$TEST_STATE/sudo.log"
  rm -rf "$TEST_STATE/units" "$TEST_STATE/bin"
  rm -rf "$TEST_STATE/repo"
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
# Never let a test reach real root or the host's systemd: CI runners have
# passwordless sudo. SUDO_OK=1 simulates a successful unit sync.
id() { echo 1000; }
sudo() {
  printf 'sudo %s\n' "$*" >> "$TEST_STATE/sudo.log"
  [ "${SUDO_OK:-0}" = 1 ] || return 1
  case "$*" in *install_services.sh) echo updated ;; esac
}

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
mkdir -p "$TEST_STATE/repo/.git" "$TEST_STATE/repo/host/pi_web_control/scripts"
: > "$TEST_STATE/repo/host/pi_web_control/scripts/install_services.sh"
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

grep -q '"state":"manual-install-required"' "$TEST_STATE/services-status.json"
echo 'PASS: missing sudo is reported instead of failing boot'

: > "$LOG_FILE"
(
  ROBOT_REPO_DIR="$TEST_STATE/repo"
  ROBOT_STATE_DIR="$TEST_STATE"
  ROBOT_NETWORK_TIMEOUT_SECONDS=0
  INTERNET_UNAVAILABLE=1
  SUDO_OK=1
  UP_COUNT=0
  source "$APP_DIR/scripts/boot_update.sh"
)
grep -q '^sudo -n bash .*/scripts/install_services.sh$' "$TEST_STATE/sudo.log"
grep -q '"state":"updated"' "$TEST_STATE/services-status.json"
if grep -q 'connection up Hotspot' "$LOG_FILE"; then echo 'FAIL: legacy hotspot ran after unit sync'; exit 1; fi
echo 'PASS: synced units take over hotspot startup from the legacy path'

# install_services.sh against a temporary unit directory and a stub systemctl.
mkdir -p "$TEST_STATE/units" "$TEST_STATE/bin"
cat > "$TEST_STATE/bin/systemctl" <<STUB
#!/usr/bin/env bash
echo "systemctl \$*" >> "$LOG_FILE"
case "\$*" in
  *is-enabled*) grep -qx "enabled \${@: -1}" "$TEST_STATE/units/.enabled" 2>/dev/null ;;
  *is-active*) exit 3 ;;
  enable*) echo "enabled \${@: -1}" >> "$TEST_STATE/units/.enabled" ;;
esac
STUB
chmod +x "$TEST_STATE/bin/systemctl"
run_install() { PATH="$TEST_STATE/bin:$PATH" ROBOT_SYSTEMD_DIR="$TEST_STATE/units" bash "$APP_DIR/scripts/install_services.sh"; }

: > "$LOG_FILE"
test "$(run_install)" = updated
cmp -s "$APP_DIR/systemd/robot-hotspot.service" "$TEST_STATE/units/robot-hotspot.service"
grep -q 'systemctl daemon-reload' "$LOG_FILE"
grep -q 'systemctl start --no-block robot-hotspot.service' "$LOG_FILE"
echo 'PASS: units are installed, enabled and the new hotspot is queued'

: > "$LOG_FILE"
test "$(run_install)" = unchanged
if grep -qE 'daemon-reload|start ' "$LOG_FILE"; then echo 'FAIL: unchanged units were reloaded'; exit 1; fi
rm -f "$TEST_STATE"/units/*.service "$TEST_STATE/units/.enabled"
echo 'PASS: unchanged units are left alone'
