# Raspberry Pi connection

- Hostname: `4wdCar`
- Home network DNS: `4wdcar.lan`
- Last verified IP: `192.168.10.52` (2026-10-25)
- SSH user: `pi`
- SSH: `ssh pi@192.168.10.52`
- Web UI: `http://192.168.10.52:8080` or `http://4wdcar.lan:8080`
- Hotspot UI: `http://10.42.0.1:8080`
- Repository: `/home/pi/4wd-car`
- Service: `robot-web-control.service`
- Python: `/home/pi/4wd-car/host/pi_web_control/.venv/bin/python`

Password authentication was confirmed on 2026-10-25. The existing credential
is in the chat **4wd-car – hovedoppgave og opprydding**, dated 2026-09-30.
Do not store passwords in this repository. No SSH private key was found on
the Windows development PC at that time.

For diagnostics:

```bash
hostname
systemctl status robot-web-control.service
journalctl -u robot-web-control.service -n 60 --no-pager
lsusb -t
v4l2-ctl -d /dev/video4 --list-formats-ext
```

The D435 RGB node was `/dev/video4` on 2026-10-25. Device numbering may change;
the app detects the RealSense RGB USB interface (`03`, video index `0`) at
each capture startup. `ROBOT_CAMERA_DEVICE` can override the device path.

## Camera PoC validation, 2026-10-25

Debian 13, aarch64, Python 3.13.5. Installed into the service venv:
`numpy==2.5.4`, `opencv-python-headless==4.14.0.94`.
The D435 currently negotiates USB 2 (480 Mbit/s).

The running Flask service delivered 60 consecutive JPEG frames at 640 × 480,
14.8 fps. Health responded in 12 ms during streaming, with Pico connected.
Closing the stream returned the camera status to zero viewers and idle.
The stream was also received successfully over LAN from the development PC.
These checks do not measure end-to-end display latency.

The PoC files were copied directly from the local workspace for this test.
Original `app.py` and `index.html` are backed up on the Pi under
`.robot_state/camera-backup-20261025/`. At test time these files were not committed
or pushed; the boot updater could replace tracked files from GitHub on reboot.

## Integration changes, 2026-11-01

The main integration includes the camera code, steering adjustments and
an independent `robot-hotspot.service`. Local automated tests cover camera
sharing/discovery, drive timeout and STOP ordering, steering and network-script
failure paths. The Pi did not answer SSH at the last verified IP on this date,
so this integration has not been deployed or hardware-validated.

From 2026-12-11 the boot updater installs missing camera packages and syncs
all three service files, including `robot-hotspot.service`, on its own
(requires passwordless `sudo` for `pi`). One reboot with internet should
therefore bring the Pi up to date. See
[the setup and upgrade instructions](raspberry-pi-web-control.md).
