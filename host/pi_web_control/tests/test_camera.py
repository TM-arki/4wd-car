import sys
import threading
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import app
import camera as camera_module
from camera import RealSenseCamera


def test_camera_is_optional_and_idle_on_startup():
    web = app.create_app("auto", False)
    camera = web.config["camera"]
    assert camera.thread is None
    response = web.test_client().get("/api/camera/status")
    assert response.get_json()["viewers"] == 0
    assert response.get_json()["streaming"] is False
    assert b"Start camera" in web.test_client().get("/").data


def test_capture_shares_frames_and_releases_camera_after_last_viewer(monkeypatch):
    monkeypatch.setattr(camera_module.sys, "platform", "win32")
    monkeypatch.setattr(camera_module, "discover_rgb_device", lambda: None)
    stopped = threading.Event()
    starts = []
    frame = SimpleNamespace(get_data=lambda: b"pixels")
    pipeline = SimpleNamespace(
        start=lambda config: starts.append(config),
        wait_for_frames=lambda timeout: SimpleNamespace(get_color_frame=lambda: frame),
        stop=stopped.set,
    )
    monkeypatch.setitem(sys.modules, "pyrealsense2", SimpleNamespace(
        pipeline=lambda: pipeline,
        config=lambda: SimpleNamespace(enable_stream=lambda *args: None),
        stream=SimpleNamespace(color=1), format=SimpleNamespace(bgr8=1),
    ))
    monkeypatch.setitem(sys.modules, "numpy", SimpleNamespace(asanyarray=lambda data: data))
    monkeypatch.setitem(sys.modules, "cv2", SimpleNamespace(
        IMWRITE_JPEG_QUALITY=1,
        imencode=lambda *args: (True, SimpleNamespace(tobytes=lambda: b"jpeg")),
    ))
    camera = RealSenseCamera()
    first, second = camera.frames(), camera.frames()
    try:
        assert b"Content-Type: image/jpeg" in next(first)
        assert next(second).endswith(b"jpeg\r\n")
        assert camera.snapshot()["viewers"] == 2
        assert len(starts) == 1
        first.close()
        assert camera.snapshot()["viewers"] == 1
    finally:
        first.close()
        second.close()
    assert stopped.wait(3), "Capture should release the USB camera"


def test_mjpeg_endpoint_headers_and_payload():
    web = app.create_app("auto", False)
    web.config["camera"] = SimpleNamespace(frames=lambda: iter([b"--frame\r\n"]))
    response = web.test_client().get("/camera/stream.mjpg")
    assert response.status_code == 200
    assert response.content_type == "multipart/x-mixed-replace; boundary=frame"
    assert response.headers["Cache-Control"] == "no-store"
    assert response.data == b"--frame\r\n"


def test_linux_rgb_capture_releases_device_on_read_failure(monkeypatch):
    released = []
    frames = iter([(True, b"rgb"), (False, None)])
    capture = SimpleNamespace(
        isOpened=lambda: True,
        set=lambda *args: True,
        read=lambda: next(frames),
        release=lambda: released.append(True),
    )
    monkeypatch.setattr(camera_module, "discover_rgb_device", lambda: "/dev/video4")
    cv2 = SimpleNamespace(
        VideoCapture=lambda device, backend: capture,
        VideoWriter_fourcc=lambda *args: 0,
        CAP_V4L2=0, CAP_PROP_FOURCC=1, CAP_PROP_FRAME_WIDTH=2,
        CAP_PROP_FRAME_HEIGHT=3, CAP_PROP_FPS=4, CAP_PROP_BUFFERSIZE=5,
    )
    source = camera_module.color_frames(cv2)
    assert next(source) == b"rgb"
    import pytest
    with pytest.raises(RuntimeError, match="No RGB frame"):
        next(source)
    assert released == [True]


def test_linux_missing_camera_reports_hardware_error(monkeypatch):
    import pytest
    monkeypatch.setattr(camera_module.sys, "platform", "linux")
    monkeypatch.setattr(camera_module, "discover_rgb_device", lambda: None)
    with pytest.raises(RuntimeError, match="D435 RGB device not found"):
        next(camera_module.color_frames(None))


def test_rgb_discovery_skips_depth_and_metadata_nodes(monkeypatch, tmp_path):
    root = tmp_path / "video4linux"
    for name, interface, index in [("video0", "00", "0"), ("video3", "03", "1"), ("video8", "03", "0")]:
        node = root / name
        (node / "device").mkdir(parents=True)
        (node / "name").write_text("Intel RealSense D435")
        (node / "device/bInterfaceNumber").write_text(interface)
        (node / "index").write_text(index)
    monkeypatch.delenv("ROBOT_CAMERA_DEVICE", raising=False)
    monkeypatch.setattr(camera_module, "Path", lambda path: root)
    assert camera_module.discover_rgb_device() == "/dev/video8"


def test_rgb_discovery_honors_explicit_device(monkeypatch):
    monkeypatch.setenv("ROBOT_CAMERA_DEVICE", "/dev/v4l/by-id/camera-rgb")
    assert camera_module.discover_rgb_device() == "/dev/v4l/by-id/camera-rgb"
