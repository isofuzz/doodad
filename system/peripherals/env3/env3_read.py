#!/usr/bin/env python3
"""env3_read.py -- reader/driver for the M5Stack **Unit ENV III** on the
CardputerZero.

    *** UNVERIFIED SCAFFOLDING (2026-12-17) ***
    Written from DATASHEETS + open-source reference code with the unit NOT
    plugged in. The register maps, commands and the QMP6988 compensation math
    are ported from the sources named in README.md, but NOTHING here has been
    run against real silicon yet. Treat every reading as suspect until you have
    done the "verify when you plug it in" steps in README.md.

The ENV III is a Grove I2C unit carrying TWO chips on one connector:

  * SHT30   temperature + relative humidity   I2C 0x44
  * QMP6988 barometric pressure               I2C 0x70

On the CardputerZero it hangs off the **Grove port**, which is on `/dev/i2c-1`
(the always-on built-in bus, shared with the IMU/battery). The Grove port is
UNPOWERED and un-routed to I2C at a bare boot: you must raise the 5V rail and
flip the signal mux to I2C first -- exactly what `apps/sensors/main.py`
`enable_grove()` makes the port live through cp0caps.grove_live() (the safe
sequence, system/grove/README.md), as apps/sensors does. (See the `system/peripherals/` power-rail
pattern -- gps/README.md -- for why this gating exists.)

Kernel-driver note: the SHT30 HAS a mainline Linux IIO driver (`sht3x`), so on a
kernel that binds it you could instead read it through `/sys/bus/iio/devices/`
like the IMU. The QMP6988 has **no** mainline driver, so it is userspace-only
regardless. This module therefore drives BOTH chips directly over I2C so the
whole unit works with one dependency, no overlay, no reboot. README.md documents
the IIO alternative for the SHT30.

FAKE gate (same convention as battery_read.py / imu_read.py): headless with no
CP0_REAL (or CP0_FAKE=1) returns a plausible sample so the module imports and
previews on a laptop with no i2c / no smbus2 present.

Library:
    from env3_read import Env3
    e = Env3()
    e.start()
    r = e.read()   # -> {"temp_c", "humidity_pct", "pressure_pa", "pressure_hpa"}
CLI:
    env3_read.py              # one JSON reading, exit
    env3_read.py --watch      # stream readings (one JSON per line)
    env3_read.py selftest     # pure math (CRC + QMP6988 compensation), no hardware
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

I2C_BUS = None                  # None = the Grove bus (cp0caps.grove_bus(): its own bus, else i2c-1)
SHT30_ADDR = 0x44
QMP6988_ADDR = 0x70

try:
    import cp0  # noqa: F401 -- only to detect the on-device/preview harness
    _HEADLESS = bool(cp0.HEADLESS)
except Exception:  # noqa: BLE001 -- importable standalone, off-device
    _HEADLESS = os.environ.get("CP0_HEADLESS") == "1"


def _fake():
    if os.environ.get("CP0_FAKE") == "1":
        return True
    return _HEADLESS and os.environ.get("CP0_REAL") != "1"


FAKE = _fake()


def enable_grove():
    """Make the Grove port live the safe way: cp0caps.grove_live() (never write
    grove_fun by hand: a Unit on the wrong side of the Grove mux takes down the
    keyboard bus, system/grove/README.md). -> the Grove bus number, or None."""
    try:
        import cp0caps
        if cp0caps.grove_mode() != "i2c":
            cp0caps.grove_live()
        return cp0caps.grove_bus()
    except Exception:  # noqa: BLE001 - no SDK on this host
        return None

# ------------------------------------------------------------------ I2C shim
# We use smbus2 (already on the device; apps/sensors/main.py uses it too) with
# i2c_msg so QMP6988 register reads get a proper repeated-START. Imported lazily
# so a laptop preview (FAKE) never needs it. A pure-/dev/i2c ioctl path would also
# work; smbus2 is the established house dependency, so we match it.
class _I2C:
    def __init__(self, bus=I2C_BUS):
        from smbus2 import SMBus, i2c_msg
        self._SMBus = SMBus
        self._msg = i2c_msg
        self.bus = SMBus(bus)

    def write(self, addr, data):
        self.bus.i2c_rdwr(self._msg.write(addr, data))

    def read(self, addr, n):
        m = self._msg.read(addr, n)
        self.bus.i2c_rdwr(m)
        return list(m)

    def write_read(self, addr, reg, n):
        """Write a register pointer then read n bytes with a repeated START."""
        wr = self._msg.write(addr, [reg])
        rd = self._msg.read(addr, n)
        self.bus.i2c_rdwr(wr, rd)
        return list(rd)

    def close(self):
        try:
            self.bus.close()
        except Exception:  # noqa: BLE001
            pass


# =============================================================== SHT30 (0x44)
# Datasheet: Sensirion SHT3x-DIS. We use the "single shot, high repeatability,
# clock stretching DISABLED" command 0x2400 -- clock stretching (0x2C06) can hang
# some Linux I2C controllers, so the no-stretch variant + a fixed wait is the
# portable choice. Response is 6 bytes: T_MSB T_LSB CRC  RH_MSB RH_LSB CRC.
SHT30_MEAS_HIGH_NOSTRETCH = (0x24, 0x00)
SHT30_SOFT_RESET = (0x30, 0xA2)


def sht30_crc(b0, b1):
    """Sensirion CRC-8: poly 0x31, init 0xFF, no reflection, over the 2 data
    bytes. Returns the expected checksum byte."""
    crc = 0xFF
    for byte in (b0, b1):
        crc ^= byte
        for _ in range(8):
            crc = ((crc << 1) ^ 0x31) & 0xFF if (crc & 0x80) else (crc << 1) & 0xFF
    return crc


class Sht30:
    """SHT30 temperature + humidity reader. read() -> (temp_c, humidity_pct)."""

    def __init__(self, i2c, addr=SHT30_ADDR, check_crc=True):
        self.i2c = i2c
        self.addr = addr
        self.check_crc = check_crc

    def reset(self):
        self.i2c.write(self.addr, list(SHT30_SOFT_RESET))
        time.sleep(0.002)

    def read(self):
        self.i2c.write(self.addr, list(SHT30_MEAS_HIGH_NOSTRETCH))
        time.sleep(0.020)  # high-rep conversion is <=15 ms; 20 ms is safe
        d = self.i2c.read(self.addr, 6)
        if self.check_crc:
            if sht30_crc(d[0], d[1]) != d[2] or sht30_crc(d[3], d[4]) != d[5]:
                raise OSError("SHT30 CRC mismatch")
        raw_t = (d[0] << 8) | d[1]
        raw_h = (d[3] << 8) | d[4]
        temp_c = -45.0 + 175.0 * raw_t / 65535.0
        humidity = 100.0 * raw_h / 65535.0
        return temp_c, max(0.0, min(100.0, humidity))


# ============================================================= QMP6988 (0x70)
# Datasheet: QST QMP6988. Register + fixed-point compensation ported from the
# M5Unit-ENV and esp-idf-lib QMP6988 drivers (see README.md for URLs). This is
# the SAME integer algorithm in both; it is intricate, so it is the single most
# likely thing to be wrong until verified on hardware.
QMP6988_CHIP_ID_REG = 0xD1
QMP6988_CHIP_ID = 0x5C
QMP6988_RESET_REG = 0xE0
QMP6988_CONFIG_REG = 0xF1            # IIR filter coeff, bits[2:0]
QMP6988_CTRLMEAS_REG = 0xF4          # power mode + osr_t + osr_p
QMP6988_PRESSURE_MSB_REG = 0xF7      # P: F7 F8 F9, then T: FA FB FC (6 bytes)
QMP6988_CALIB_START = 0xA0           # 25 OTP bytes A0..B8
QMP6988_SUBTRACTOR = 8388608         # 2**23, removed from each 24-bit raw read

# ctrl_meas power modes (bits 1:0)
QMP6988_SLEEP, QMP6988_FORCED, QMP6988_NORMAL = 0x00, 0x01, 0x03
# oversampling enum (osr_t<<5 | osr_p<<2 | mode)
OSR_SKIP, OSR_1X, OSR_2X, OSR_4X, OSR_8X, OSR_16X, OSR_32X, OSR_64X = range(8)
# IIR filter coeff
FILTER_OFF, FILTER_2, FILTER_4, FILTER_8, FILTER_16, FILTER_32 = range(6)


def _s16(v):
    return v - 0x10000 if v & 0x8000 else v


def _s20(v):
    return v - 0x100000 if v & 0x80000 else v


def _cdiv(a, b):
    """C-style integer division: truncate toward zero (Python // floors)."""
    q = abs(a) // abs(b)
    return -q if (a < 0) != (b < 0) else q


def qmp6988_calc_ik(cal):
    """Decode 25 OTP bytes -> the scaled integer coefficient struct `ik`.
    Multiply/add constants and Q-formats are from the QST reference / M5 lib."""
    b = cal
    COE_a0 = _s20((b[18] << 12) | (b[19] << 4) | (b[24] & 0x0F))
    COE_b00 = _s20((b[0] << 12) | (b[1] << 4) | ((b[24] & 0xF0) >> 4))
    COE_a1 = _s16((b[20] << 8) | b[21])
    COE_a2 = _s16((b[22] << 8) | b[23])
    COE_bt1 = _s16((b[2] << 8) | b[3])
    COE_bt2 = _s16((b[4] << 8) | b[5])
    COE_bp1 = _s16((b[6] << 8) | b[7])
    COE_b11 = _s16((b[8] << 8) | b[9])
    COE_bp2 = _s16((b[10] << 8) | b[11])
    COE_b12 = _s16((b[12] << 8) | b[13])
    COE_b21 = _s16((b[14] << 8) | b[15])
    COE_bp3 = _s16((b[16] << 8) | b[17])
    return {
        "a0": COE_a0,                                 # 20Q4
        "b00": COE_b00,                               # 20Q4
        "a1": 3608 * COE_a1 - 1731677965,             # 31Q23
        "a2": 16889 * COE_a2 - 87619360,              # 30Q47
        "bt1": 2982 * COE_bt1 + 107370906,            # 28Q15
        "bt2": 329854 * COE_bt2 + 108083093,          # 34Q38
        "bp1": 19923 * COE_bp1 + 1133836764,          # 31Q20
        "b11": 2406 * COE_b11 + 118215883,            # 28Q34
        "bp2": 3079 * COE_bp2 - 181579595,            # 29Q43
        "b12": 6846 * COE_b12 + 85590281,             # 29Q53
        "b21": 13836 * COE_b21 + 79333336,            # 29Q60
        "bp3": 2915 * COE_bp3 + 157155561,            # 28Q65
    }


def qmp6988_conv_temp(ik, dt):
    """Compensated temperature. Returns the Q0 integer `tx` (°C = tx/256).
    `dt` = raw 24-bit temperature - SUBTRACTOR."""
    wk1 = ik["a1"] * dt                               # 54Q23
    wk2 = (ik["a2"] * dt) >> 14                        # 39Q33
    wk2 = (wk2 * dt) >> 10                             # 52Q23
    wk2 = _cdiv(wk1 + wk2, 32767) >> 19                # 13Q4
    return (ik["a0"] + wk2) >> 4                       # 17Q0


def qmp6988_conv_pressure(ik, dp, tx):
    """Compensated pressure. Returns Q4 integer (Pa = value/16). `dp` = raw
    24-bit pressure - SUBTRACTOR; `tx` = integer temperature from conv_temp."""
    wk1 = ik["bt1"] * tx                               # 43Q15
    wk2 = (ik["bp1"] * dp) >> 5                         # 49Q15
    wk1 += wk2                                          # 50Q15
    wk2 = ((ik["bt2"] * tx) >> 1)                       # 48Q37
    wk2 = (wk2 * tx) >> 8                               # 55Q29
    wk3 = wk2                                           # 55Q29
    wk2 = ((ik["b11"] * tx) >> 4)                       # 39Q30
    wk2 = (wk2 * dp) >> 1                               # 61Q29
    wk3 += wk2                                          # 61Q29
    wk2 = ((ik["bp2"] * dp) >> 13)                      # 39Q30
    wk2 = (wk2 * dp) >> 1                               # 61Q29
    wk3 += wk2                                          # 61Q29
    wk1 += wk3 >> 14                                    # Q29 -> Q15
    wk2 = (ik["b12"] * tx)                              # 44Q53
    wk2 = (wk2 * tx) >> 22                              # 37Q31
    wk2 = (wk2 * dp) >> 1                               # 59Q30
    wk3 = wk2                                           # 59Q30
    wk2 = ((ik["b21"] * tx) >> 6)                       # 38Q54
    wk2 = (wk2 * dp) >> 23                              # 38Q31
    wk2 = (wk2 * dp) >> 1                               # 60Q30
    wk3 += wk2                                          # 60Q30
    wk2 = ((ik["bp3"] * dp) >> 12)                      # 39Q53
    wk2 = (wk2 * dp) >> 23                              # 39Q30
    wk2 = wk2 * dp                                      # 62Q30
    wk3 += wk2                                          # 62Q30
    wk1 += wk3 >> 15                                    # Q30 -> Q15
    wk1 = _cdiv(wk1, 32767)
    wk1 >>= 11                                          # Q15 -> Q4
    wk1 += ik["b00"]                                    # Q4
    return wk1                                          # Pa = wk1 / 16


class Qmp6988:
    """QMP6988 barometric pressure reader. read() -> pressure in Pa (float)."""

    def __init__(self, i2c, addr=QMP6988_ADDR):
        self.i2c = i2c
        self.addr = addr
        self.ik = None

    def begin(self, osr_t=OSR_1X, osr_p=OSR_8X, iir=FILTER_4):
        cid = self.i2c.write_read(self.addr, QMP6988_CHIP_ID_REG, 1)[0]
        if cid != QMP6988_CHIP_ID:
            raise OSError("QMP6988 chip id 0x%02X != 0x%02X" % (cid, QMP6988_CHIP_ID))
        # soft reset
        self.i2c.write(self.addr, [QMP6988_RESET_REG, 0xE6])
        time.sleep(0.02)
        self.i2c.write(self.addr, [QMP6988_RESET_REG, 0x00])
        time.sleep(0.02)
        # IIR filter
        self.i2c.write(self.addr, [QMP6988_CONFIG_REG, iir & 0x07])
        time.sleep(0.02)
        # power mode + oversampling -> NORMAL mode
        ctrl = (osr_t << 5) | (osr_p << 2) | QMP6988_NORMAL
        self.i2c.write(self.addr, [QMP6988_CTRLMEAS_REG, ctrl])
        time.sleep(0.02)
        cal = self.i2c.write_read(self.addr, QMP6988_CALIB_START, 25)
        self.ik = qmp6988_calc_ik(cal)

    def read(self):
        if self.ik is None:
            self.begin()
        d = self.i2c.write_read(self.addr, QMP6988_PRESSURE_MSB_REG, 6)
        p_raw = (d[0] << 16) | (d[1] << 8) | d[2]
        t_raw = (d[3] << 16) | (d[4] << 8) | d[5]
        tx = qmp6988_conv_temp(self.ik, t_raw - QMP6988_SUBTRACTOR)
        px = qmp6988_conv_pressure(self.ik, p_raw - QMP6988_SUBTRACTOR, tx)
        return px / 16.0  # Pa


# ================================================================ ENV III unit
class Env3:
    """Combined ENV III reader (SHT30 + QMP6988). Read-only. In FAKE mode (Mac /
    preview) returns a plausible sample without touching i2c."""

    def __init__(self, bus=I2C_BUS, check_crc=True):
        self.bus = bus
        self.check_crc = check_crc
        self.i2c = None
        self.sht = None
        self.qmp = None
        self.error = None

    @property
    def present(self):
        return FAKE or self.i2c is not None

    def start(self):
        """Power the Grove port, open i2c, probe both chips. True on success."""
        if FAKE:
            return True
        b = enable_grove()
        if self.bus is None:
            self.bus = b if b is not None else 1
        time.sleep(0.05)
        try:
            self.i2c = _I2C(self.bus)
        except Exception as e:  # noqa: BLE001
            self.error = "i2c open failed: %s" % e
            return False
        self.sht = Sht30(self.i2c, check_crc=self.check_crc)
        self.qmp = Qmp6988(self.i2c)
        try:
            self.qmp.begin()
        except Exception as e:  # noqa: BLE001
            self.error = "QMP6988 init failed: %s" % e
            # keep going -- SHT30 may still read
        return True

    def read(self):
        if FAKE:
            return {"temp_c": 23.4, "humidity_pct": 41.0,
                    "pressure_pa": 101325.0, "pressure_hpa": 1013.25}
        if self.i2c is None and not self.start():
            return None
        temp = hum = pres_pa = None
        try:
            temp, hum = self.sht.read()
        except Exception as e:  # noqa: BLE001
            self.error = "SHT30 read: %s" % e
        try:
            pres_pa = self.qmp.read()
        except Exception as e:  # noqa: BLE001
            self.error = "QMP6988 read: %s" % e
        return {
            "temp_c": round(temp, 2) if temp is not None else None,
            "humidity_pct": round(hum, 1) if hum is not None else None,
            "pressure_pa": round(pres_pa, 1) if pres_pa is not None else None,
            "pressure_hpa": round(pres_pa / 100.0, 2) if pres_pa is not None else None,
        }

    def close(self):
        if self.i2c is not None:
            self.i2c.close()


# ------------------------------------------------------------------ selftest
def _selftest():
    # SHT30 CRC: the datasheet worked example 0xBEEF -> CRC 0x92.
    assert sht30_crc(0xBE, 0xEF) == 0x92, "SHT30 CRC vector failed"
    # SHT30 scaling endpoints
    assert abs((-45.0 + 175.0 * 0 / 65535.0) - (-45.0)) < 1e-9
    assert abs((-45.0 + 175.0 * 65535 / 65535.0) - 130.0) < 1e-9
    # QMP6988 compensation runs end-to-end on synthetic OTP + mid-scale raws and
    # produces a finite pressure. (Exact value is only meaningful on real OTP;
    # this just guards the arithmetic from exceptions / type errors.)
    cal = [0x10, 0x00, 0x20, 0x00, 0x00, 0x10, 0x30, 0x00, 0x00, 0x05,
           0x40, 0x00, 0x00, 0x02, 0x50, 0x00, 0x00, 0x01, 0x60, 0x00,
           0x70, 0x00, 0x00, 0x08, 0x11]
    ik = qmp6988_calc_ik(cal)
    tx = qmp6988_conv_temp(ik, 100000 - QMP6988_SUBTRACTOR)
    px = qmp6988_conv_pressure(ik, 8600000 - QMP6988_SUBTRACTOR, tx)
    assert isinstance(tx, int) and isinstance(px, int)
    # _cdiv truncates toward zero
    assert _cdiv(-7, 2) == -3 and _cdiv(7, 2) == 3
    # FAKE reader shape
    saved = globals()["FAKE"]
    globals()["FAKE"] = True
    try:
        r = Env3().read()
        assert set(r) == {"temp_c", "humidity_pct", "pressure_pa", "pressure_hpa"}
    finally:
        globals()["FAKE"] = saved
    print("env3 selftest OK (math only -- NOT a hardware verification)")


def main():
    ap = argparse.ArgumentParser(description="Read the M5 Unit ENV III (SHT30 + QMP6988).")
    ap.add_argument("--watch", action="store_true", help="stream readings forever")
    ap.add_argument("--interval", type=float, default=2.0, help="--watch period (s)")
    ap.add_argument("--no-crc", action="store_true", help="skip SHT30 CRC check")
    a, extra = ap.parse_known_args()
    if extra and extra[0] == "selftest":
        _selftest()
        return 0
    e = Env3(check_crc=not a.no_crc)
    if not e.start():
        print(json.dumps({"ok": False, "error": e.error or "start failed"}))
        return 1
    if a.watch:
        while True:
            r = e.read()
            if r is not None:
                print(json.dumps(r), flush=True)
            time.sleep(max(0.2, a.interval))
    r = e.read()
    if r is None:
        print(json.dumps({"ok": False, "error": e.error or "read failed"}))
        return 1
    print(json.dumps(r))
    return 0


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "selftest":
        _selftest()
    else:
        raise SystemExit(main())
