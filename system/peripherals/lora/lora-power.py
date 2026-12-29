#!/usr/bin/env python3
"""lora-power.py -- raise power + enable the antenna RF switch for the M5 Cap
LoRa-1262 (SX1262) on the CardputerZero.

The SX1262 radio gets NO RF to the antenna until two things happen, and NEITHER
meshtasticd nor a bare `beam` open does them for you:
  1. the switchable 5V rails are turned on (ext_5v_out + grove_5v_out LED nodes);
  2. the cap's antenna RF switch is enabled -- a PI4IOE5V6408 GPIO expander at
     i2c-1 address 0x43, pin P0 driven HIGH.

This is the reusable extraction of the installed meshtasticd pre-start hook
(/usr/local/sbin/meshtasticd-cap-prestart.py) and of apps/chat/radio.py's
`_enable_antenna` / apps/beam/radio.py `Sx1262Radio._enable_antenna`. Run it once
before any LoRa consumer (meshtasticd, beam) opens the radio.

  python3 lora-power.py           # raise rails + enable antenna; exit 0 on success
  python3 lora-power.py --check   # report state only, change nothing

Deps on device: smbus2. Needs write access to /sys/class/leds (run as root, as the
meshtasticd ExecStartPre does with '+'). See README.md. Does NOT configure
meshtasticd and does NOT touch the radio registers -- power/antenna only.
"""
from __future__ import annotations

import sys

ADDR = 0x43        # PI4IOE5V6408 antenna RF-switch expander on i2c-1
I2C_BUS = 1
# PI4IO registers: 0x01 chip-id, 0x03 direction, 0x05 output-state, 0x07 hi-Z
_REG_CHIPID, _REG_DIR, _REG_OUT, _REG_HIZ = 0x01, 0x03, 0x05, 0x07
_P0 = 0x01         # antenna switch is on P0


def _ledw(name, val):
    with open("/sys/class/leds/%s/brightness" % name, "w") as f:
        f.write("%d\n" % val)


def _ledr(name):
    try:
        with open("/sys/class/leds/%s/brightness" % name) as f:
            return int(f.read().strip())
    except OSError:
        return None


def check():
    from smbus2 import SMBus
    out = {"ext_5v_out": _ledr("ext_5v_out"), "grove_5v_out": _ledr("grove_5v_out")}
    b = SMBus(I2C_BUS)
    try:
        cid = b.read_byte_data(ADDR, _REG_CHIPID)
        out["pi4io_chipid"] = "0x%02X" % cid
        out["antenna_p0_high"] = bool(b.read_byte_data(ADDR, _REG_OUT) & _P0) if cid else None
    except Exception as e:  # noqa: BLE001
        out["i2c_error"] = "%s: %s" % (type(e).__name__, e)
    finally:
        b.close()
    out["ok"] = bool(out.get("ext_5v_out")) and bool(out.get("antenna_p0_high"))
    return out


def enable():
    import time
    from smbus2 import SMBus
    try:
        _ledw("ext_5v_out", 1)
        _ledw("grove_5v_out", 1)
    except OSError as e:
        print("lora-power: cannot write 5V rail LED nodes (need root?): %s" % e, file=sys.stderr)
        return 1
    time.sleep(0.2)
    b = SMBus(I2C_BUS)
    try:
        cid = b.read_byte_data(ADDR, _REG_CHIPID)
        if cid == 0:
            print("lora-power: no PI4IO at 0x43 (chipid 0)", file=sys.stderr)
            return 1
        # P0: output-state high, direction output, not hi-Z.
        for reg, on in ((_REG_OUT, True), (_REG_DIR, True), (_REG_HIZ, False)):
            cur = b.read_byte_data(ADDR, reg)
            new = (cur | _P0) if on else (cur & ~_P0)
            if new != cur:
                b.write_byte_data(ADDR, reg, new & 0xFF)
        rb = b.read_byte_data(ADDR, _REG_OUT)
        if not (rb & _P0):
            print("lora-power: antenna enable readback FAILED (0x05=0x%02X)" % rb, file=sys.stderr)
            return 1
        print("lora-power: rails up, antenna enabled (chipid 0x%02X, 0x05=0x%02X)" % (cid, rb))
        return 0
    finally:
        b.close()


def main():
    if "--check" in sys.argv[1:]:
        import json
        print(json.dumps(check()))
        return 0
    return enable()


if __name__ == "__main__":
    sys.exit(main())
