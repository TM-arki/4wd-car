import sys
import threading
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app


def watchdog(monkeypatch, send):
    # Advance sender ticks explicitly rather than depending on wall-clock sleep.
    monkeypatch.setattr(app.threading.Thread, "start", lambda self: None)
    return app.DriveWatchdog(SimpleNamespace(send=send), app.RobotState(connected=True))


def test_expired_drive_lease_stops_and_stays_stopped(monkeypatch):
    commands = []
    drive = watchdog(monkeypatch, commands.append)
    drive.update(0.5, 0.5)
    drive.last_update -= app.DRIVE_LEASE_SECONDS + 1
    drive._tick()
    drive._tick()
    assert commands == ["STOP"] * 4
    assert not drive.active


def test_disconnect_does_not_resume_old_command(monkeypatch):
    commands = []
    drive = watchdog(monkeypatch, commands.append)
    drive.update(0.5, 0.5)
    drive.state.connected = False
    drive._tick()
    drive.state.connected = True
    drive._tick()
    assert commands == []
    assert not drive.active


def test_stop_waits_for_inflight_drive_and_is_last_command(monkeypatch):
    entered, release = threading.Event(), threading.Event()
    commands = []

    def send(command):
        if command.startswith("DRIVE"):
            entered.set()
            assert release.wait(2)
        commands.append(command)

    original_start = threading.Thread.start
    drive = watchdog(monkeypatch, send)
    monkeypatch.setattr(threading.Thread, "start", original_start)
    drive.update(0.5, 0.5)
    sender = threading.Thread(target=drive._tick)
    sender.start()
    assert entered.wait(2)
    stopper = threading.Thread(target=drive.stop)
    stopper.start()
    release.set()
    sender.join(2)
    stopper.join(2)
    drive._tick()
    assert not sender.is_alive() and not stopper.is_alive()
    assert commands[0].startswith("DRIVE")
    assert commands[1:] == ["STOP"] * 4
