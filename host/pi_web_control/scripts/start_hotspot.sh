#!/usr/bin/env bash
set -euo pipefail

HOTSPOT="${ROBOT_HOTSPOT_CONNECTION:-Hotspot}"
INTERFACE="${ROBOT_WIFI_INTERFACE:-wlan0}"

# Run as root via robot-hotspot.service, without an interactive Polkit agent.
# Preserve the locally configured SSID and password.
if ! nmcli -g connection.id connection show "$HOTSPOT" >/dev/null; then
  echo "robot-hotspot: missing profile '$HOTSPOT'; configure it as described in docs/raspberry-pi-web-control.md" >&2
  exit 1
fi
nmcli radio wifi on
nmcli connection modify "$HOTSPOT" \
  connection.interface-name "$INTERFACE" connection.autoconnect no \
  802-11-wireless.mode ap 802-11-wireless.band bg \
  802-11-wireless.powersave 2 \
  ipv4.method shared ipv4.addresses 10.42.0.1/24 ipv6.method disabled

for attempt in 1 2; do
  echo "robot-hotspot: activating '$HOTSPOT' on $INTERFACE (attempt $attempt)"
  if nmcli --wait 15 connection up "$HOTSPOT" ifname "$INTERFACE"; then
    echo "robot-hotspot: ready at http://10.42.0.1:8080"
    exit 0
  fi
  sleep 2
done
echo "robot-hotspot: activation failed; see journalctl -u robot-hotspot.service" >&2
exit 1
