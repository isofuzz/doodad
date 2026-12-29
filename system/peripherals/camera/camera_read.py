#!/usr/bin/env python3
"""camera_read.py -- tiny, dependency-free camera helper for the CardputerZero.

Reusable helper + CLI for the IMX219 CSI camera. Default path uses the
`rpicam-*` tools that ship on the image (no Python deps at all -- the analog of
gpsd/gpspipe for the GPS cap): enumerate the sensor, grab one still to a file.
An optional picamera2 path (`--picam`) grabs a frame in-process, matching what
apps/camera does.

CLI:
    camera_read.py list              # enumerate cameras + modes (JSON)
    camera_read.py info              # one-line summary of camera 0 (JSON)
    camera_read.py snap -o out.jpg   # capture one still (rpicam-still), print path
    camera_read.py snap --picam -o out.jpg   # same via picamera2 instead
    camera_read.py snap --no-rotate  # keep the raw (upside-down) orientation

As a library:
    from camera_read import list_cameras, capture_still, grab_frame
    cams = list_cameras()                       # -> [{"id","model","modes":[...]}]
    path = capture_still("/tmp/x.jpg")          # rpicam-still, returns path or None
    arr  = grab_frame()                         # picamera2 RGB ndarray, or None

Orientation: the IMX219 is mounted UPSIDE-DOWN on the Cardputer, so an upright
image needs a 180 rotation. This helper rotates 180 BY DEFAULT (see README);
pass --no-rotate / rotate=False to get the raw sensor orientation.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys

# --- config: where / how this board's camera lives (see README.md) ----------
# CSI IMX219, loaded via `dtoverlay=imx219`, on the vc4 (unicam) pipeline.
DEFAULT_STILL_SIZE = (1640, 1232)   # full-FoV 2x2-binned still: fast, whole frame
DEFAULT_ROTATE = 180                # sensor is mounted upside-down -> 180 for upright
RPICAM_STILL = "rpicam-still"
RPICAM_HELLO = "rpicam-hello"       # legacy name libcamera-hello also works

# A mode block looks like:
#   'SRGGB10_CSI2P' : 640x480 [200.16 fps - ...]
#                     1640x1232 [81.07 fps - ...]     <- continuation, no format
# so we match the (optional) quoted format, then every "WxH [fps" on its own.
_FMT_RE = re.compile(r"'(\w+)'\s*:")
_SIZE_RE = re.compile(r"(\d+x\d+)\s*\[([\d.]+)\s*fps")
_CAM_RE = re.compile(r"^\s*(\d+)\s*:\s*(\S+)\s*\[([^\]]*)\]\s*\(([^)]*)\)")


def _tool(name):
    """Resolve rpicam-* with a libcamera-* fallback (older images)."""
    if shutil.which(name):
        return name
    alt = name.replace("rpicam", "libcamera")
    return alt if shutil.which(alt) else None


def list_cameras():
    """Enumerate attached cameras via `rpicam-hello --list-cameras`.

    Returns a list of dicts: {"id", "model", "native", "node", "modes":[...]}.
    Empty list if the tool or the sensor is missing."""
    tool = _tool(RPICAM_HELLO)
    if not tool:
        return []
    try:
        out = subprocess.run([tool, "--list-cameras"], capture_output=True,
                             text=True, timeout=15).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    cams, cur, fmt = [], None, None
    for line in out.splitlines():
        m = _CAM_RE.match(line)
        if m:
            cur = {"id": int(m.group(1)), "model": m.group(2),
                   "native": m.group(3).strip(), "node": m.group(4).strip(),
                   "modes": []}
            cams.append(cur)
            fmt = None
            continue
        if cur is None:
            continue
        fm = _FMT_RE.search(line)          # a new format label starts a block
        if fm:
            fmt = fm.group(1)
        for size, fps in _SIZE_RE.findall(line):   # sizes carry the current fmt
            cur["modes"].append({"format": fmt, "size": size, "fps": float(fps)})
    return cams


def capture_still(path, size=DEFAULT_STILL_SIZE, rotate=DEFAULT_ROTATE,
                  timeout=15, warmup_ms=800):
    """Grab ONE still to `path` with rpicam-still (no preview). Returns the path
    on success, else None. `rotate` is 0 or 180 (default 180 = upright).

    Light by design: opens the sensor, captures, releases -- never holds it."""
    tool = _tool(RPICAM_STILL)
    if not tool:
        return None
    os.makedirs(os.path.dirname(os.path.abspath(path)) or ".", exist_ok=True)
    cmd = [tool, "-n", "-t", str(warmup_ms),
           "--width", str(size[0]), "--height", str(size[1]), "-o", path]
    if int(rotate) == 180:
        cmd += ["--rotation", "180"]
    try:
        subprocess.run(cmd, check=True, capture_output=True, text=True,
                       timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None
    return path if os.path.exists(path) and os.path.getsize(path) > 0 else None


def grab_frame(size=DEFAULT_STILL_SIZE, rotate=DEFAULT_ROTATE):
    """One RGB frame as a numpy array via picamera2 (the in-process path that
    apps/camera uses). Returns the array, or None if picamera2/sensor missing.
    Opens and closes the camera around the single grab -- never holds it."""
    try:
        from picamera2 import Picamera2
    except Exception:  # noqa: BLE001
        return None
    tf = None
    if int(rotate) == 180:
        try:
            from libcamera import Transform
            tf = Transform(hflip=1, vflip=1)   # 180 == hflip+vflip
        except Exception:  # noqa: BLE001
            tf = None
    cam = Picamera2()
    try:
        cfg = {"main": {"size": tuple(size), "format": "RGB888"}}
        if tf is not None:
            cfg["transform"] = tf
        cam.configure(cam.create_still_configuration(**cfg))
        cam.start()
        arr = cam.capture_array()
        if tf is None and int(rotate) == 180:
            arr = arr[::-1, ::-1]              # rotate 180 in-array fallback
        return arr
    except Exception:  # noqa: BLE001
        return None
    finally:
        try:
            cam.stop(); cam.close()
        except Exception:  # noqa: BLE001
            pass


def _cmd_list():
    cams = list_cameras()
    return {"ok": bool(cams), "cameras": cams}


def _cmd_info():
    cams = list_cameras()
    if not cams:
        return {"ok": False, "error": "no camera enumerated (check overlay/sensor)"}
    c = cams[0]
    return {"ok": True, "id": c["id"], "model": c["model"],
            "native": c["native"], "node": c["node"],
            "num_modes": len(c["modes"])}


def _cmd_snap(a):
    rotate = 0 if a.no_rotate else DEFAULT_ROTATE
    size = (a.width, a.height)
    if a.picam:
        try:
            from PIL import Image
        except Exception as e:  # noqa: BLE001
            return {"ok": False, "error": "picam path needs Pillow: %s" % e}
        arr = grab_frame(size=size, rotate=rotate)
        if arr is None:
            return {"ok": False, "error": "picamera2 grab failed (no sensor?)"}
        Image.fromarray(arr).convert("RGB").save(a.out, "JPEG", quality=90)
        path = a.out if os.path.exists(a.out) else None
        backend = "picamera2"
    else:
        path = capture_still(a.out, size=size, rotate=rotate)
        backend = "rpicam-still"
    if not path:
        return {"ok": False, "error": "capture failed", "backend": backend}
    return {"ok": True, "path": path, "backend": backend,
            "size": "%dx%d" % size, "rotate": rotate,
            "bytes": os.path.getsize(path)}


def main():
    p = argparse.ArgumentParser(description="IMX219 CSI camera helper (JSON).")
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list", help="enumerate cameras + modes")
    sub.add_parser("info", help="one-line summary of camera 0")
    sp = sub.add_parser("snap", help="capture one still")
    sp.add_argument("-o", "--out", default="/tmp/cam-test.jpg")
    sp.add_argument("--width", type=int, default=DEFAULT_STILL_SIZE[0])
    sp.add_argument("--height", type=int, default=DEFAULT_STILL_SIZE[1])
    sp.add_argument("--picam", action="store_true",
                    help="use picamera2 in-process instead of rpicam-still")
    sp.add_argument("--no-rotate", action="store_true",
                    help="keep raw (upside-down) orientation; default rotates 180")
    a = p.parse_args()

    if a.cmd == "list":
        d = _cmd_list()
    elif a.cmd == "info":
        d = _cmd_info()
    elif a.cmd == "snap":
        d = _cmd_snap(a)
    else:  # pragma: no cover
        d = {"ok": False, "error": "unknown command"}
    print(json.dumps(d))
    sys.exit(0 if d.get("ok") else 1)


if __name__ == "__main__":
    raise SystemExit(main())
