# Camera on the CardputerZero (IMX219 CSI)

Provisioning record + runbook for the **Sony IMX219** camera on the
CardputerZero. Captured so a fresh device has a known-good, headless capture
path, and so the next CSI/libcamera peripheral is solved the same way. Reach the
device: `ssh cardputer`.

## TL;DR

The camera works, with **zero runtime provisioning**. It is a CSI sensor behind
the `dtoverlay=imx219` line already in `/boot/firmware/config.txt`, powered off
the always-on CSI connector. At boot libcamera/`rpicam` enumerate it as camera
`0`. No 5V rail to switch, no service, no daemon (this is the opposite of the
GPS cap, which needed a power rail turned on first).

```sh
cd system/peripherals/camera
scp -r . cardputer:/tmp/camdir/          # from a computer with this repo
ssh cardputer 'cd /tmp/camdir && ./setup.sh'   # verifies + grabs one test frame
```

Grab one still headlessly, from anywhere:

```sh
rpicam-still -n -t 800 --rotation 180 -o /tmp/shot.jpg   # the plain tool
python3 camera_read.py snap -o /tmp/shot.jpg             # the helper (JSON out)
```

## How the camera connects + enumerates

- **Sensor:** Sony **IMX219** (the Raspberry Pi Camera v2 sensor), 8 MP,
  3280x2464 native, 10-bit RGGB Bayer. Mounted on the Cardputer's **CSI**
  connector (not the Grove/EXT header the radio caps use), so it does **not**
  share the UART/SPI/I2C/5V-rail plumbing documented for the other peripherals.
- **Overlay:** `dtoverlay=imx219` in `/boot/firmware/config.txt` (already
  present; loaded at boot). This is the *only* thing that makes the sensor
  appear. **We never edit config.txt and never reboot from here** — the overlay
  is in place and the constraint is runtime-only.
- **Pipeline:** the legacy **vc4 / unicam** Broadcom ISP path (capture logs show
  `RPI vc4.cpp ... Selected unicam format`), i.e. a Pi-3/Zero-class board, not
  the newer PiSP. libcamera tuning files live at
  `/usr/share/libcamera/ipa/rpi/vc4/imx219.json` (+ an `imx219_noir.json`).
- **Enumerate it:**

  ```sh
  rpicam-hello --list-cameras      # (libcamera-hello on older images)
  ```

  Returns:

  ```
  0 : imx219 [3280x2464 10-bit RGGB] (/base/soc/i2c0mux/i2c@1/imx219@10)
      Modes: 'SRGGB10_CSI2P' : 640x480 ... 1640x1232 ... 1920x1080 ... 3280x2464
             'SRGGB8'        : (same four sizes)
  ```

  The sensor control channel is I2C address `0x10` on the camera's own i2c bus
  (`i2c0mux/i2c@1`), which is **separate** from the Grove/EXT I2C the other caps
  use — no contention with `env`/`light` Grove apps.
- **Nodes:** `/dev/video0` is the capture node (plus `/dev/video10..31` and
  `/dev/media0..3`, the ISP/codec sub-devices). Owned `root:video`; the device
  user is in the `video` group, so **no sudo needed** to capture.
- **picamera2** is installed and imports (`from picamera2 import Picamera2`); it
  drives the same libcamera stack from Python.

### The four modes (per `--list-cameras`)

| size | crop | max fps | note |
|---|---|---|---|
| 640x480   | 2x2-binned, centre 1280x960 crop | ~200 | fast preview |
| **1640x1232** | **2x2-binned, full FoV** | ~81 | **default still** — whole frame, fast |
| 1920x1080 | 1080p centre crop (680,692) | ~48 | cropped, not full FoV |
| 3280x2464 | full native | ~21 | max res, slowest |

Both an 8-bit (`SRGGB8`) and packed 10-bit (`SRGGB10_CSI2P`) readout exist for
each. We default to **1640x1232** for stills: it's the full field of view, 2x2
binned so it's quick and lower-noise on this lo-fi sensor.

## How `apps/camera` captures

`apps/camera/camera.py` is a UI-free wrapper over **picamera2** (so it imports
the same libcamera stack, not `rpicam`):

- `Camera.start()` opens `Picamera2()`, configures a **preview** stream
  (`RGB888`, small e.g. 208x120) and a **still** config at `STILL_SIZE =
  1640x1232 RGB888`, then `cam.start()` — the sensor stays **open** for a live
  viewfinder (continuous `capture_array()` grabs).
- `snap()` calls `switch_mode_and_capture_array(still_cfg)` for a full-res frame,
  then applies a Pillow "look" (color / mono / noir / gameboy / dither / invert /
  night) and saves `~/Pictures/cam-YYYYMMDD-HHMMSS.jpg`.
- **Orientation:** the sensor is mounted **upside-down**, so the app flips 180 in
  the pipeline via `libcamera.Transform(hflip=1, vflip=1)`, with a PIL
  `rotate(180)` fallback if `Transform` isn't importable.
- **Headless/sample fallback:** off-device (no sensor) it serves a generated
  SAMPLE scene so preview/looks/save still work; `CP0_REAL=1` forces real
  hardware. `apps/camera/cli.py` (`cp0-camera`) is the headless JSON CLI
  (`state` / `looks` / `snap` / `selftest`).

### Why this module does NOT change `apps/camera` (the gold-template boundary)

Same split as the GPS cap, where the `wardrive` app talks to **gpsd** rather than
importing `gps_read.py`: here both the app and this helper sit on the **same
single source of truth — libcamera** (the app via picamera2, this helper via
`rpicam`/picamera2). Two concrete reasons a code-level "DRY import" would be a
regression, not a cleanup:

1. **Different access pattern.** The app keeps the sensor **open** for a live
   viewfinder; this helper **opens → grabs → closes** per call (light, never
   holds the camera). Routing the viewfinder through a one-shot helper would
   open/close the sensor every frame — unusable.
2. **Deploy boundary.** Only `~/apps` ships to the device; `~/system` does not
   exist there (verified). An `apps/camera` that imported
   `system/peripherals/camera/camera_read.py` would `ImportError` on-device.

So `apps/camera` is left **unchanged and working**; this directory is the
reusable *headless* helper (the `gps_read.py` analog), and libcamera is the
shared interface both ride on.

## Resolution / format notes

- Stills default to **1640x1232 JPEG** (full FoV, 2x2 binned). ~150 KB/frame.
- Internal format is `RGB888` (picamera2) / the Bayer `SRGGB*` readout for raw.
- For max detail use `--width 3280 --height 2464` (slower, ~21 fps ceiling).
- `--rotation` is **0 or 180 only** (libcamera limitation); arbitrary angles need
  a post-rotate in PIL. 90/270 are not offered by `rpicam`.

## Gotchas

- **Upside-down sensor.** Raw frames are inverted; an upright image needs a
  **180** rotation (`--rotation 180`, or `hflip+vflip`). `camera_read.py` and
  `setup.sh` rotate 180 **by default**; pass `--no-rotate` for the raw
  orientation. If photos come out upside-down, this is why.
- **Single consumer at a time.** libcamera gives exclusive access to the sensor.
  If the `camera` app (viewfinder) is open on the device, a headless
  `rpicam-still` will fail to acquire the camera (and vice-versa). Close one
  before the other. `fuser /dev/video0` shows a holder. This is sensor
  contention, **not** display contention.
- **Display vs capture are independent.** Capturing to a file does **not** touch
  the cp0 screen/launcher — we always run `-n` (no preview). Don't fight the
  launcher for the framebuffer; grab to a file. (The *app's* on-screen
  viewfinder is the only thing that draws, and it owns the sensor while open.)
- **Tool name drift.** Newer images ship `rpicam-*`; older ones `libcamera-*`.
  `camera_read.py` resolves either; the raw commands in this README use
  `rpicam-*` (what's on this device).
- **No reboot needed, ever, at runtime.** The overlay is already loaded. If the
  sensor stops enumerating, suspect the ribbon seating or a config.txt edit — a
  reboot (yours to do) re-reads config.txt; nothing here reboots.

## Verify

```sh
rpicam-hello --list-cameras                      # imx219 listed as camera 0
python3 camera_read.py list                      # same, as JSON (modes incl.)
python3 camera_read.py info                       # one-line summary
python3 camera_read.py snap -o /tmp/shot.jpg      # rpicam-still, upright
python3 camera_read.py snap --picam -o /tmp/p.jpg # same via picamera2
file /tmp/shot.jpg                                # JPEG ... 1640x1232
./setup.sh                                         # runs all of the above + checks
```

Verified live on-device 2026-12-17: enumerates as camera 0, both the `rpicam`
and `picamera2` paths grab a valid upright 1640x1232 JPEG headlessly.

## Files

| file | what |
|---|---|
| `setup.sh` | idempotent **verify** (overlay/tools/enumerate + one test frame). No config edit, no reboot. |
| `camera_read.py` | dependency-free helper/CLI: `list` / `info` / `snap` (rpicam-still, or `--picam`) |
| `README.md` | this runbook + the pattern |

## The pattern — solving the NEXT CSI / libcamera peripheral

CSI cameras are a different animal from the UART/SPI/I2C caps on the shared
software-gated header. They have **no 5V rail to switch and no Grove mux** —
they live on the dedicated CSI connector and come up purely from a devicetree
overlay. When a camera "doesn't work":

1. **Overlay first.** Is `dtoverlay=<sensor>` in `/boot/firmware/config.txt`? No
   overlay → no sensor, at any tool. (It's already there for the IMX219; we do
   not edit it.) A change to that line only takes effect on **reboot** — the
   user's call, never automatic.
2. **Enumerate, don't probe.** `rpicam-hello --list-cameras` (or
   `libcamera-hello`) is the ground truth: sensor model, I2C node, and the exact
   supported modes/formats/crops. Read the modes before picking a resolution.
3. **Nodes + group.** `/dev/video0` + `/dev/media*` are `root:video`; put the
   user in the `video` group so capture needs no sudo.
4. **Capture light, headless, one frame.** `rpicam-still -n -t <ms> -o file` (no
   preview, so it never touches the framebuffer/launcher) — opens, grabs,
   releases. Don't hold the sensor: libcamera is single-consumer, so a held
   camera blocks everything else (and the on-screen app blocks headless grabs).
5. **Orientation + make it reusable.** Note the physical mounting (this sensor is
   upside-down → default `--rotation 180`), pick a sensible default still size
   (full-FoV binned), wrap it in a tiny stdlib-only helper that prefers the
   on-image `rpicam` tools (picamera2 as the in-process alternative), and write
   this kind of README. Commit under `system/peripherals/<name>/`. Apps consume
   the **system interface** (libcamera), they do not import this helper — same
   split as the GPS app ↔ gpsd.
