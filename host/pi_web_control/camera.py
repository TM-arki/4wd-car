"""Optional RealSense RGB preview shared by all MJPEG viewers."""

import os
from pathlib import Path
import sys
import threading
import time


def discover_rgb_device():
    """Select the D435 RGB interface, never its depth/IR video nodes."""
    explicit = os.environ.get("ROBOT_CAMERA_DEVICE")
    if explicit:
        return explicit
    for node in sorted(Path("/sys/class/video4linux").glob("video*")):
        try:
            if ("RealSense" in (node / "name").read_text()
                    and (node / "device/bInterfaceNumber").read_text().strip() == "03"
                    and (node / "index").read_text().strip() == "0"):
                return f"/dev/{node.name}"
        except OSError:
            continue
    return None


def color_frames(cv2):
    device = discover_rgb_device()
    if device:
        capture = cv2.VideoCapture(device, cv2.CAP_V4L2)
        try:
            if not capture.isOpened():
                raise RuntimeError(f"Could not open RGB camera: {device}")
            capture.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*"YUYV"))
            capture.set(cv2.CAP_PROP_FRAME_WIDTH, 640)
            capture.set(cv2.CAP_PROP_FRAME_HEIGHT, 480)
            capture.set(cv2.CAP_PROP_FPS, 15)
            capture.set(cv2.CAP_PROP_BUFFERSIZE, 1)
            while True:
                ok, image = capture.read()
                if not ok:
                    raise RuntimeError(f"No RGB frame from {device}")
                yield image
        finally:
            capture.release()
    else:
        if sys.platform.startswith("linux"):
            raise RuntimeError("D435 RGB device not found; check USB connection and video permissions")
        import numpy as np
        import pyrealsense2 as rs

        pipeline = rs.pipeline()
        config = rs.config()
        config.enable_stream(rs.stream.color, 640, 480, rs.format.bgr8, 15)
        pipeline.start(config)
        try:
            while True:
                frame = pipeline.wait_for_frames(2000).get_color_frame()
                if frame:
                    yield np.asanyarray(frame.get_data())
        finally:
            pipeline.stop()


class RealSenseCamera:
    def __init__(self):
        self.condition = threading.Condition()
        self.thread = None
        self.clients = 0
        self.jpeg = None
        self.sequence = 0
        self.last_frame = 0.0
        self.error = ""

    def snapshot(self):
        with self.condition:
            age = time.monotonic() - self.last_frame if self.last_frame else None
            return {
                "streaming": self.clients > 0 and age is not None and age < 3,
                "viewers": self.clients,
                "lastError": self.error,
                "frameAge": round(age, 1) if age is not None else None,
            }

    def frames(self):
        with self.condition:
            self.clients += 1
            if self.thread is None:
                self.thread = threading.Thread(target=self._capture, daemon=True)
                self.thread.start()
            self.condition.notify_all()
        sequence = -1
        try:
            while True:
                with self.condition:
                    ready = self.condition.wait_for(
                        lambda: self.jpeg is not None and self.sequence != sequence,
                        timeout=2,
                    )
                    if not ready:
                        chunk = b"\r\n"  # Allow disconnect detection during camera errors.
                    else:
                        jpeg, sequence = self.jpeg, self.sequence
                        chunk = (b"--frame\r\nContent-Type: image/jpeg\r\nContent-Length: "
                                 + str(len(jpeg)).encode() + b"\r\n\r\n" + jpeg + b"\r\n")
                yield chunk
        finally:
            with self.condition:
                self.clients -= 1
                self.condition.notify_all()

    def _capture(self):
        while True:
            with self.condition:
                self.condition.wait_for(lambda: self.clients > 0)
            source = None
            try:
                # Optional dependencies must never prevent the drive UI starting.
                import cv2
                source = color_frames(cv2)
                while True:
                    with self.condition:
                        if self.clients == 0:
                            break
                    image = next(source)
                    ok, encoded = cv2.imencode(
                        ".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, 70]
                    )
                    if not ok:
                        raise RuntimeError("Could not encode camera frame")
                    with self.condition:
                        self.jpeg = encoded.tobytes()
                        self.sequence += 1
                        self.last_frame = time.monotonic()
                        self.error = ""
                        self.condition.notify_all()
            except Exception as exc:
                with self.condition:
                    self.error = f"{type(exc).__name__}: {exc}"
                    self.jpeg = None
                    self.last_frame = 0.0
                    self.condition.notify_all()
            finally:
                if source is not None:
                    try:
                        source.close()
                    except Exception:
                        pass
                with self.condition:
                    self.jpeg = None
                    self.last_frame = 0.0
            # Release the USB handle before retrying, and wake early if the
            # last viewer leaves during an error.
            with self.condition:
                if self.error and self.clients:
                    self.condition.wait_for(lambda: self.clients == 0, timeout=3)
