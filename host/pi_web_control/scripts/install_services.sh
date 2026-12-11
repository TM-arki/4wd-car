#!/usr/bin/env bash
# Install or refresh the robot's systemd units from the checked-out repository.
# Runs as root: from boot_update.sh through `sudo -n`, or manually with sudo.
# Prints one summary line: "unchanged", "updated" or "failed: <reason>".
set -u

APP_DIR=$(cd "$(dirname "$0")/.." && pwd)
SRC_DIR="$APP_DIR/systemd"
DEST_DIR="${ROBOT_SYSTEMD_DIR:-/etc/systemd/system}"
UNITS="robot-boot-update.service robot-hotspot.service robot-web-control.service"

changed=0
hotspot_new=0
for unit in $UNITS; do
  [ -f "$SRC_DIR/$unit" ] || { echo "failed: missing $unit in repository"; exit 1; }
  if ! cmp -s "$SRC_DIR/$unit" "$DEST_DIR/$unit"; then
    [ -f "$DEST_DIR/$unit" ] || [ "$unit" != robot-hotspot.service ] || hotspot_new=1
    install -m 0644 "$SRC_DIR/$unit" "$DEST_DIR/$unit" || { echo "failed: could not write $unit"; exit 1; }
    changed=1
  fi
done

if [ "$changed" = 1 ]; then
  systemctl daemon-reload || { echo "failed: daemon-reload"; exit 1; }
fi

for unit in $UNITS; do
  if ! systemctl is-enabled --quiet "$unit" 2>/dev/null; then
    systemctl enable --quiet "$unit" || { echo "failed: could not enable $unit"; exit 1; }
    changed=1
    [ "$unit" != robot-hotspot.service ] || hotspot_new=1
  fi
done

# A newly installed hotspot unit did not take part in this boot. Queue it
# without waiting; it is ordered after robot-boot-update.service.
if [ "$hotspot_new" = 1 ] && ! systemctl is-active --quiet robot-hotspot.service; then
  systemctl start --no-block robot-hotspot.service || true
fi

if [ "$changed" = 1 ]; then echo updated; else echo unchanged; fi
