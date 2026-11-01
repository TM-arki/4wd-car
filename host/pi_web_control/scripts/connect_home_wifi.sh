#!/usr/bin/env bash
set -u

HOME_WIFI="${ROBOT_HOME_WIFI_CONNECTION:-HomeWiFi}"
# This privileged pre-start step only selects a saved profile. The updater and
# git/pip still run as pi. An unavailable home network must not block startup.
if curl --connect-timeout 2 --max-time 3 -fsSI https://github.com >/dev/null 2>&1; then
  exit 0
fi
if nmcli -g connection.id connection show "$HOME_WIFI" >/dev/null 2>&1; then
  nmcli --wait 12 connection up "$HOME_WIFI" || \
    echo "robot-boot-update: home Wi-Fi unavailable; continuing offline"
fi
exit 0
