#!/usr/bin/env python3
"""ir_tool.py -- tiny, dependency-free IR learn/send helper for the CardputerZero.

Reusable helper + CLI for the built-in IR transceiver. No pylirc, no evdev --
just stdlib + the `ir-ctl` (v4l-utils / rc-core) already on the device.

The hardware is two gpio-ir rc-core devices (see README.md):
  * TX = gpio-ir-tx   on GPIO12  -> /dev/lirc0  (send only)
  * RX = gpio_ir_recv on GPIO13  -> /dev/lirc1  (receive only)
We DISCOVER them through /sys/class/rc by driver name rather than trusting the
lircN numbering, so the helper keeps working if a second emitter (e.g. an M5
Unit IR) is added and the node order shifts.

A "code" is captured to, and replayed from, an `ir-ctl` text file: lines of
`pulse <us>` / `space <us>` (a Flipper-style raw on/off dump), optionally with a
leading `carrier <hz>` / `timeout <us>`. That is exactly the format apps/ir
stores under apps/ir/data/<remote>/<button>.ir.

A second emitter/receiver (the stronger M5 Unit IR on the Grove port, GPIO14/15
once its overlay is enabled -- see README.md) registers under the SAME rc-core
drivers as the built-in, differing only by GPIO pin. So the tool can target a
chosen device by pin: `--gpio 14` (Unit IR) vs the default built-in on 12/13.

CLI:
    ir_tool.py devices                       # list ALL IR lirc nodes + their GPIO
    ir_tool.py learn out.ir                  # record one button into out.ir
    ir_tool.py learn out.ir --timeout 15     # give up after 15s of no signal
    ir_tool.py learn out.ir --gpio 15        # learn on the Unit IR receiver (GPIO15)
    ir_tool.py send out.ir                   # replay a learned capture (fires IR!)
    ir_tool.py send out.ir --gpio 14         # replay on the Unit IR emitter (GPIO14)
    ir_tool.py send-scancode nec32 0x20df10ef  # encode+send one scancode (fires IR!)

As a library:
    from ir_tool import find_tx, find_rx, learn, send_file, send_scancode
    rx, tx = find_rx(), find_tx()          # built-in (default)
    learn("power.ir", rx=rx, timeout=15)   # -> path on success, None on timeout
    send_file("power.ir", tx=tx)           # -> True on success
    send_file("power.ir", tx=find_tx(14))  # -> fire on the Unit IR emitter instead
"""
from __future__ import annotations

import argparse
import glob
import os
import subprocess
import sys
import time

# --- where this peripheral lives (see README.md) ---------------------------
TX_FALLBACK = "/dev/lirc0"   # gpio-ir-tx   @ GPIO12 -- built-in blaster (send)
RX_FALLBACK = "/dev/lirc1"   # gpio_ir_recv @ GPIO13 -- built-in sensor  (learn)

# rc-core driver names the gpio-ir overlays register under /sys/class/rc. The
# built-in blaster/sensor AND an M5 Unit IR on the Grove port both use these
# same drivers -- they differ only by GPIO pin (built-in 12/13; Unit IR 14/15,
# the Grove UART pins -- see README.md "The M5 Unit IR"). So telling them apart
# needs the pin, not the driver, which is why list_ir_nodes() also reports gpio.
_TX_DRIVERS = ("gpio-ir-tx", "gpio_ir_tx")
_RX_DRIVERS = ("gpio_ir_recv", "gpio-ir-recv")

# Known GPIO pins, for labelling (built-in verified live; Unit IR per repo
# config, UNVERIFIED on-device -- not plugged in).
BUILTIN_TX_GPIO = 12
BUILTIN_RX_GPIO = 13
UNIT_TX_GPIO = 14     # M5 Unit IR emitter on the Grove port -- UNVERIFIED
UNIT_RX_GPIO = 15     # M5 Unit IR receiver on the Grove port -- UNVERIFIED


def _read_uevent(rc):
    """Return the uevent text for an rc device dir, '' if unreadable. Some
    kernels expose it under device/, some one level up."""
    for p in (os.path.join(rc, "device", "uevent"), os.path.join(rc, "uevent")):
        try:
            with open(p) as f:
                return f.read()
        except OSError:
            continue
    return ""


def _uevent_field(uevent, key):
    for line in uevent.splitlines():
        if line.startswith(key + "="):
            return line.split("=", 1)[1].strip()
    return ""


def _gpio_from_ofname(ofname):
    """Map an OF_NAME like 'gpio-ir-transmitter@c' to its GPIO (0x0c -> 12).
    The gpio-ir overlays name the node by the pin's hex unit-address. Best
    effort: None if absent/unparseable."""
    if "@" in ofname:
        try:
            return int(ofname.rsplit("@", 1)[1], 16)
        except ValueError:
            return None
    return None


def list_ir_nodes():
    """Enumerate every gpio-ir rc-core node present. Returns a list of dicts
    {"node": "/dev/lircN", "driver": str, "dir": "tx"|"rx", "gpio": int|None},
    sorted by node. This is what lets a caller pick the built-in emitter (GPIO12)
    apart from an added M5 Unit IR on the Grove port (GPIO14) -- same driver,
    different pin. rc devices with no lirc child (e.g. HDMI CEC) are skipped."""
    found = []
    for rc in sorted(glob.glob("/sys/class/rc/rc*")):
        uevent = _read_uevent(rc)
        drv = _uevent_field(uevent, "DRIVER")
        if drv in _TX_DRIVERS:
            direction = "tx"
        elif drv in _RX_DRIVERS:
            direction = "rx"
        else:
            continue
        nodes = glob.glob(os.path.join(rc, "lirc*"))
        if not nodes:
            continue
        dev = "/dev/" + os.path.basename(nodes[0])     # e.g. /dev/lirc1
        if not os.path.exists(dev):
            continue
        found.append({"node": dev, "driver": drv, "dir": direction,
                      "gpio": _gpio_from_ofname(_uevent_field(uevent, "OF_NAME"))})
    return found


def _pick(direction, gpio=None):
    """Node for a direction. With gpio=, the one on exactly that pin (None if
    absent). Without, the first/only one (None if none present)."""
    nodes = [n for n in list_ir_nodes() if n["dir"] == direction]
    if gpio is not None:
        for n in nodes:
            if n["gpio"] == gpio:
                return n["node"]
        return None
    return nodes[0]["node"] if nodes else None


def find_tx(gpio=None):
    """The IR emitter node (/dev/lircN). With no gpio: first match, then the
    built-in fallback (unchanged behaviour). With gpio=<pin>: the emitter on
    that pin -- e.g. find_tx(UNIT_TX_GPIO) for an M5 Unit IR -- or None if that
    pin isn't present (so a caller never silently fires the wrong emitter)."""
    node = _pick("tx", gpio)
    if node:
        return node
    return None if gpio is not None else TX_FALLBACK


def find_rx(gpio=None):
    """The IR receiver node (/dev/lircN). Same contract as find_tx: no gpio ->
    first match then built-in fallback; gpio=<pin> -> that receiver or None."""
    node = _pick("rx", gpio)
    if node:
        return node
    return None if gpio is not None else RX_FALLBACK


# --- send ------------------------------------------------------------------
def send_file(path, tx=None, timeout=5):
    """Replay a learned ir-ctl capture file on the emitter. True on success.
    `ir-ctl -s <file> -d <tx>`."""
    tx = tx or find_tx()
    if not os.path.exists(path):
        return False
    try:
        r = subprocess.run(["ir-ctl", "-s", path, "-d", tx],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=timeout)
        return r.returncode == 0
    except Exception:  # noqa: BLE001
        return False


def send_scancode(proto, code, tx=None, timeout=5):
    """Encode+send one scancode via the kernel IR encoders. True on success.
    `ir-ctl -d <tx> -S <proto>:<code>`.

    GOTCHA: for a full 32-bit NEC frame (0xAAAACCCC) use proto `nec32`, not
    `nec`. `nec:0x20df10ef` warns and is re-decoded to a short `nec:0x2010`,
    i.e. a DIFFERENT waveform. `ir-ctl --features -d <tx>` lists the encoders."""
    tx = tx or find_tx()
    try:
        r = subprocess.run(["ir-ctl", "-d", tx, "-S", "%s:%s" % (proto, code)],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           timeout=timeout)
        return r.returncode == 0
    except Exception:  # noqa: BLE001
        return False


# --- learn -----------------------------------------------------------------
def learn(path, rx=None, timeout=15.0, idle=0.6):
    """Record one button press into `path` (ir-ctl text format). Return `path`
    on success, None if nothing arrived before `timeout`.

    Runs `ir-ctl -r -d <rx>` into the file and watches it grow: once bytes land
    (a code was seen) and the file then stops growing for `idle` seconds, the
    press is over and we stop. This is the same capture+idle-detect that
    apps/ir's LearnSession does, factored out and blocking (no GUI loop)."""
    rx = rx or find_rx()
    tmp = path + ".part"
    try:
        fh = open(tmp, "wb")
    except OSError as e:
        raise RuntimeError("cannot open %s: %s" % (tmp, e))
    proc = subprocess.Popen(["ir-ctl", "-r", "-d", rx],
                            stdout=fh, stderr=subprocess.DEVNULL)
    deadline = time.time() + timeout
    size = 0
    grow = time.time()
    got = False
    try:
        while True:
            time.sleep(0.1)
            try:
                sz = os.path.getsize(tmp)
            except OSError:
                sz = 0
            # ir-ctl writes a short "timeout <us>" preamble even with no signal;
            # treat only growth beyond that first line as a real capture.
            if sz > size:
                size, grow = sz, time.time()
                if _has_pulse(tmp):
                    got = True
            if got and (time.time() - grow) > idle:
                break
            if not got and time.time() > deadline:
                break
    finally:
        _kill(proc)
        try:
            fh.close()
        except Exception:  # noqa: BLE001
            pass
    if got and os.path.getsize(tmp) > 0:
        os.replace(tmp, path)
        return path
    if os.path.exists(tmp):
        os.remove(tmp)
    return None


def _has_pulse(path):
    """True once the capture contains at least one real pulse/space line (not
    just the timeout preamble)."""
    try:
        with open(path, errors="replace") as f:
            for line in f:
                p = line.split()
                if len(p) == 2 and p[0] in ("pulse", "space") and p[1].isdigit():
                    return True
    except OSError:
        pass
    return False


def preview(path, limit=24):
    """First few pulse/space durations (us) from a capture, as a space-joined
    string -- the 'what's actually in this file' view. '' if unreadable."""
    nums = []
    try:
        with open(path, errors="replace") as f:
            for line in f:
                p = line.split()
                if len(p) == 2 and p[1].isdigit():
                    nums.append(p[1])
                    if len(nums) >= limit:
                        nums.append("...")
                        break
    except OSError:
        return ""
    return " ".join(nums)


def _kill(proc):
    if proc.poll() is None:
        try:
            proc.terminate()
            proc.wait(timeout=1.0)
        except Exception:  # noqa: BLE001
            try:
                proc.kill()
            except Exception:  # noqa: BLE001
                pass


# --- CLI -------------------------------------------------------------------
def main():
    gpio = lambda s: int(s, 0)   # accept "14" or "0x0e"
    ap = argparse.ArgumentParser(description="Learn / send IR on the CardputerZero.")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("devices", help="list ALL IR lirc nodes + their GPIO")
    sp = sub.add_parser("learn", help="record one button press into a file")
    sp.add_argument("path", help="output .ir file")
    sp.add_argument("--rx", help="receiver node path (overrides --gpio/auto)")
    sp.add_argument("--gpio", type=gpio, help="pick the receiver on this GPIO (e.g. 15 = Unit IR)")
    sp.add_argument("--timeout", type=float, default=15.0, help="give-up seconds")
    sp = sub.add_parser("send", help="replay a captured file (EMITS IR)")
    sp.add_argument("path", help="an .ir capture to replay")
    sp.add_argument("--tx", help="emitter node path (overrides --gpio/auto)")
    sp.add_argument("--gpio", type=gpio, help="pick the emitter on this GPIO (e.g. 14 = Unit IR)")
    sp = sub.add_parser("send-scancode", help="encode+send one scancode (EMITS IR)")
    sp.add_argument("proto", help="protocol token, e.g. nec32 / necx / sony-12")
    sp.add_argument("code", help="scancode, e.g. 0x20df10ef")
    sp.add_argument("--tx", help="emitter node path (overrides --gpio/auto)")
    sp.add_argument("--gpio", type=gpio, help="pick the emitter on this GPIO (e.g. 14 = Unit IR)")
    a = ap.parse_args()

    def resolve(explicit, direction):
        """Turn the --tx/--rx path or --gpio pin into a node, or None for auto.
        Bails loudly if a requested --gpio pin isn't present, so we never
        silently fall back to firing/recording on the wrong emitter."""
        if explicit:
            return explicit
        pin = getattr(a, "gpio", None)
        if pin is None:
            return None                      # library auto-detect (built-in)
        node = find_tx(pin) if direction == "tx" else find_rx(pin)
        if not node:
            print("no %s IR device on GPIO %d -- is the Unit IR plugged in and its "
                  "overlay enabled+rebooted? (see README.md)" % (direction, pin),
                  file=sys.stderr)
            raise SystemExit(3)
        return node

    if a.cmd == "devices":
        nodes = list_ir_nodes()
        if not nodes:
            print("tx %s  (fallback -- no rc-core match)" % TX_FALLBACK)
            print("rx %s  (fallback -- no rc-core match)" % RX_FALLBACK)
            return 0
        labels = {(BUILTIN_TX_GPIO, "tx"): "built-in blaster",
                  (BUILTIN_RX_GPIO, "rx"): "built-in sensor",
                  (UNIT_TX_GPIO, "tx"): "M5 Unit IR emitter (Grove, UNVERIFIED)",
                  (UNIT_RX_GPIO, "rx"): "M5 Unit IR receiver (Grove, UNVERIFIED)"}
        for n in nodes:
            tag = labels.get((n["gpio"], n["dir"]), "")
            print("%s %s  gpio=%s  %s  %s" % (
                n["dir"], n["node"],
                n["gpio"] if n["gpio"] is not None else "?",
                n["driver"], tag))
        return 0
    if a.cmd == "learn":
        print("point a remote at the receiver and press a button...", file=sys.stderr)
        out = learn(a.path, rx=resolve(a.rx, "rx"), timeout=a.timeout)
        if out:
            print("saved %s  [%s ...]" % (out, preview(out, 12)))
            return 0
        print("no IR captured within %ss" % a.timeout, file=sys.stderr)
        return 1
    if a.cmd == "send":
        ok = send_file(a.path, tx=resolve(a.tx, "tx"))
        print("sent" if ok else "send failed", file=sys.stderr)
        return 0 if ok else 1
    if a.cmd == "send-scancode":
        ok = send_scancode(a.proto, a.code, tx=resolve(a.tx, "tx"))
        print("sent" if ok else "send failed", file=sys.stderr)
        return 0 if ok else 1
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
