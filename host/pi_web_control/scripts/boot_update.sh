#!/usr/bin/env bash
set -u

REPO_DIR="${ROBOT_REPO_DIR:-/home/pi/4wd-car}"
APP_DIR="$REPO_DIR/host/pi_web_control"
VENV_PYTHON="$APP_DIR/.venv/bin/python"
BRANCH="${ROBOT_GIT_BRANCH:-main}"
REMOTE="${ROBOT_GIT_REMOTE:-origin}"
HOME_WIFI="${ROBOT_HOME_WIFI_CONNECTION:-HomeWiFi}"
HOTSPOT="${ROBOT_HOTSPOT_CONNECTION:-Hotspot}"
NETWORK_TIMEOUT_SECONDS="${ROBOT_NETWORK_TIMEOUT_SECONDS:-45}"
ROLLBACK_ENABLED="${ROBOT_ENABLE_ROLLBACK:-0}"
STATE_DIR="${ROBOT_STATE_DIR:-$REPO_DIR/.robot_state}"
LAST_GOOD_FILE="$STATE_DIR/last-good-commit"
PENDING_FILE="$STATE_DIR/pending-commit"
STATUS_FILE="$STATE_DIR/update-status.json"
SERVICES_STATUS_FILE="$STATE_DIR/services-status.json"
CAMERA_PIP_TIMEOUT_SECONDS="${ROBOT_CAMERA_PIP_TIMEOUT_SECONDS:-30}"
SERVICES_SYNCED=0

mkdir -p "$STATE_DIR"

log() {
  echo "robot-boot-update: $*"
}

write_status() {
  local state="$1"
  local detail="${2:-}"
  printf '{"state":"%s","detail":"%s","time":"%s"}\n' \
    "$state" "$(printf '%s' "$detail" | tr '"' "'")" "$(date -Iseconds)" > "$STATUS_FILE"
}

has_internet() {
  curl --connect-timeout 2 --max-time 3 -fsSI https://github.com >/dev/null 2>&1
}

connection_exists() {
  nmcli -g connection.id connection show "$1" >/dev/null 2>&1
}

current_commit() {
  git -C "$REPO_DIR" rev-parse HEAD 2>/dev/null || true
}

rollback_to_last_good() {
  if [ ! -s "$LAST_GOOD_FILE" ]; then
    log "no last-known-good commit is available"
    return 1
  fi

  local last_good
  last_good=$(cat "$LAST_GOOD_FILE")
  log "rolling back to last-known-good commit $last_good"
  git -C "$REPO_DIR" reset --hard "$last_good" || return 1

  if [ -x "$VENV_PYTHON" ] && [ -f "$APP_DIR/requirements.txt" ]; then
    "$VENV_PYTHON" -m pip install -r "$APP_DIR/requirements.txt" >/dev/null 2>&1 || true
  fi
  rm -f "$PENDING_FILE"
  return 0
}

recover_unconfirmed_release() {
  [ "$ROLLBACK_ENABLED" = "1" ] || return 0
  [ -s "$PENDING_FILE" ] || return 0

  local pending current
  pending=$(cat "$PENDING_FILE")
  current=$(current_commit)
  log "previous release $pending was never health-confirmed"

  if [ "$current" = "$pending" ] && rollback_to_last_good; then
    write_status "rolled-back" "Previous release did not pass health confirmation"
  else
    rm -f "$PENDING_FILE"
  fi
}

initialize_last_good() {
  [ "$ROLLBACK_ENABLED" = "1" ] || return 0
  [ -d "$REPO_DIR/.git" ] || return 0
  [ -s "$LAST_GOOD_FILE" ] && return 0
  [ -s "$PENDING_FILE" ] && return 0

  local current
  current=$(current_commit)
  if [ -n "$current" ]; then
    printf '%s\n' "$current" > "$LAST_GOOD_FILE"
    log "initialized last-known-good commit to ${current:0:8}"
  fi
}

try_home_wifi() {
  if has_internet; then
    log "internet is already available; keeping the active connection"
    return 0
  fi

  # Older installed units have no privileged network pre-start step. Keep
  # their previous behavior until the new systemd files are installed.
  if [ "${ROBOT_NETWORK_PREPARED:-0}" != "1" ] && command -v nmcli >/dev/null 2>&1; then
    if connection_exists "$HOME_WIFI"; then
      log "legacy service: trying home Wi-Fi '$HOME_WIFI'"
      nmcli --wait 12 connection up "$HOME_WIFI" || true
    fi
  fi
  log "waiting for an internet connection"

  local start
  start=$(date +%s)
  while [ "$(($(date +%s) - start))" -lt "$NETWORK_TIMEOUT_SECONDS" ]; do
    if has_internet; then
      log "internet connection is available"
      return 0
    fi
    sleep 2
  done

  log "no internet after ${NETWORK_TIMEOUT_SECONDS}s"
  return 1
}

smoke_test_app() {
  if [ ! -x "$VENV_PYTHON" ]; then
    log "virtualenv not found; cannot run Python smoke test"
    return 1
  fi

  "$VENV_PYTHON" -m py_compile "$APP_DIR/app.py" || return 1
  (
    cd "$APP_DIR"
    "$VENV_PYTHON" -c \
      "import app; flask_app = app.create_app('auto', False); assert flask_app.url_map"
  ) || return 1
}

update_repo() {
  if [ ! -d "$REPO_DIR/.git" ]; then
    log "$REPO_DIR is not a git checkout; skipping code update"
    write_status "local-only" "Repository is not a git checkout"
    return 0
  fi

  if ! has_internet; then
    log "internet is unavailable; keeping installed code"
    write_status "offline" "Internet unavailable; kept installed code"
    return 0
  fi

  local old_commit new_commit
  old_commit=$(current_commit)
  log "fetching $REMOTE/$BRANCH"
  timeout 20 git -C "$REPO_DIR" fetch --depth 1 "$REMOTE" "$BRANCH" || {
    write_status "fetch-failed" "Git fetch failed; kept installed code"
    return 0
  }

  new_commit=$(git -C "$REPO_DIR" rev-parse FETCH_HEAD 2>/dev/null || true)
  if [ -z "$new_commit" ] || [ "$new_commit" = "$old_commit" ]; then
    write_status "up-to-date" "${old_commit:0:8}"
    return 0
  fi

  if [ "$ROLLBACK_ENABLED" = "1" ] && [ -n "$old_commit" ]; then
    printf '%s\n' "$old_commit" > "$LAST_GOOD_FILE"
    # Record the candidate before dependency installation: systemd may time
    # out the updater, and health confirmation must still recover that release.
    printf '%s\n' "$new_commit" > "$PENDING_FILE"
  fi

  log "updating from ${old_commit:0:8} to ${new_commit:0:8}"
  git -C "$REPO_DIR" reset --hard "$new_commit" || {
    rm -f "$PENDING_FILE"
    write_status "update-failed" "git reset failed"
    return 0
  }

  if [ -x "$VENV_PYTHON" ] && [ -f "$APP_DIR/requirements.txt" ]; then
    log "updating Python dependencies"
    timeout 25 "$VENV_PYTHON" -m pip install --retries 0 --timeout 5 -r "$APP_DIR/requirements.txt" || true
  fi

  if ! smoke_test_app; then
    log "new release failed smoke test"
    if [ "$ROLLBACK_ENABLED" = "1" ] && rollback_to_last_good; then
      write_status "rolled-back" "New release failed Python smoke test"
    else
      write_status "smoke-test-failed" "New release failed; automatic rollback unavailable"
    fi
    return 0
  fi

  if [ "$ROLLBACK_ENABLED" = "1" ]; then
    write_status "pending-health" "${new_commit:0:8}"
  else
    write_status "updated" "${new_commit:0:8}; rollback disabled until reliability service is installed"
  fi
}

write_services_status() {
  printf '{"state":"%s","time":"%s"}\n' \
    "$(printf '%s' "$1" | tr '"' "'")" "$(date -Iseconds)" > "$SERVICES_STATUS_FILE"
}

# Keep /etc/systemd/system in step with the repository, so a pulled release
# is complete without manual copying. Needs root or passwordless sudo.
sync_services() {
  local script="$APP_DIR/scripts/install_services.sh" result
  [ -f "$script" ] || return 0
  if [ "$(id -u)" = "0" ]; then
    result=$(bash "$script" 2>&1 | tail -n 1)
  elif command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1; then
    result=$(sudo -n bash "$script" 2>&1 | tail -n 1)
  else
    log "no passwordless sudo; install systemd units manually (see docs)"
    write_services_status "manual-install-required"
    return 0
  fi
  log "systemd units: $result"
  write_services_status "$result"
  case "$result" in
    updated|unchanged) SERVICES_SYNCED=1 ;;
  esac
}

# The RGB preview is optional. Install its packages only when they are
# missing, with a short bound so the hotspot and web app are not delayed long.
ensure_camera_deps() {
  [ -x "$VENV_PYTHON" ] && [ -f "$APP_DIR/requirements-camera.txt" ] || return 0
  "$VENV_PYTHON" -c "import cv2, numpy" >/dev/null 2>&1 && return 0
  log "installing optional camera packages (max ${CAMERA_PIP_TIMEOUT_SECONDS}s)"
  timeout "$CAMERA_PIP_TIMEOUT_SECONDS" "$VENV_PYTHON" -m pip install --retries 0 --timeout 5 \
    -r "$APP_DIR/requirements-camera.txt" >/dev/null 2>&1 || \
    log "camera packages not installed; the web app starts without the camera"
}

start_legacy_hotspot() {
  [ "${ROBOT_NETWORK_PREPARED:-0}" != "1" ] || return 0
  # Freshly synced units start the hotspot with network privileges instead.
  [ "$SERVICES_SYNCED" != "1" ] || return 0
  command -v nmcli >/dev/null 2>&1 || return 0
  if connection_exists "$HOTSPOT"; then
    log "legacy service: starting hotspot '$HOTSPOT'"
    nmcli --wait 15 connection up "$HOTSPOT" || \
      log "hotspot activation failed; install the new robot-hotspot.service for privileged startup"
  else
    log "hotspot profile '$HOTSPOT' is not configured"
  fi
}

recover_unconfirmed_release
initialize_last_good
ONLINE=0
if try_home_wifi; then
  ONLINE=1
  update_repo
else
  write_status "offline" "Internet unavailable; kept installed code"
fi
sync_services
[ "$ONLINE" != "1" ] || ensure_camera_deps
start_legacy_hotspot
log "boot update finished"
exit 0
