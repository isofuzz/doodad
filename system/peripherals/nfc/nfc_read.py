#!/usr/bin/env python3
"""nfc_read.py -- reusable PN532Killer driver + CLI for the CardputerZero.

EXTRACTED from apps/nfc/reader.py (the serial/PN532Killer backend), trimmed to a
self-contained, hardware-only helper: connect to the dongle, read a 13.56 MHz
ISO14443A tag's UID/type, and (for MIFARE Classic) a best-effort block dump with
the common default keys. No GUI, no cp0 SDK, no ST25R/fake backends -- just the
USB PN532Killer path. Needs `pyserial` for real reads (stdlib otherwise).

Unlike the GPS module there is NO boot service and NO 5V-rail gating to do: the
PN532Killer is a USB (CDC-ACM) device, bus-powered, and appears as /dev/ttyACM0
when plugged. See README.md for the full protocol notes + gotchas.

The PN532Killer speaks a *superset* of the stock NXP PN532 HSU protocol. UID
reads, MIFARE auth/read and Classic emulation use plain PN532 commands (done
here). The advanced modes -- RF sniff, 125 kHz LF, slot-based emulation -- use
PN532Killer-only firmware commands (0x1C/0x1E/0xAC/0x20/0x22, see FW_CMD below);
those are documented here but driven via the on-device pn532-python clone
(~/.local/share/pn532killer), not reimplemented.

CLI:
    nfc_read.py                      # poll once, print UID+type as JSON, exit
    nfc_read.py --watch              # stream tags as they appear (one JSON/line)
    nfc_read.py --dump               # MIFARE Classic dict-attack dump (JSON)
    nfc_read.py --port /dev/ttyACM0 --baud 115200
    nfc_read.py --probe              # just report whether a dongle answers

As a library:
    from nfc_read import Pn532Killer, classify
    k = Pn532Killer()                # opens PORT, puts PN532 in SAM normal mode
    tag = k.read_uid(timeout=0.6)    # -> {"uid","atqa","sak","type","size"} | None
    k.close()
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

# --- config: where this peripheral lives (see README.md) -------------------
DEFAULT_PORT = os.environ.get("CP0_NFC_PORT", "/dev/ttyACM0")  # USB CDC-ACM
DEFAULT_BAUD = 115200          # HSU baud; the clone opens serial.Serial @115200

# --- PN532 UART (HSU) framing ----------------------------------------------
_ACK = bytes([0x00, 0x00, 0xFF, 0x00, 0xFF, 0x00])
_WAKE = bytes([0x55, 0x55] + [0x00] * 14)   # long preamble wakes the UART HSU
_HOST = 0xD4                                 # TFI: host -> PN532
_PN532 = 0xD5                                # TFI: PN532 -> host

# --- PN532Killer-only firmware commands (reference; driven via the clone) ---
# These are NOT stock PN532 commands. apps/nfc uses 0x1E/0xAC for slot emulation;
# sniff (0x20/0x22) and LF (via InListPassiveTarget tag-type 0x06) are bridged
# through ~/.local/share/pn532killer. Kept here so the module documents the whole
# device, not just the UID read.
FW_CMD = {
    "getEmulatorData": 0x1C,
    "setEmulatorData": 0x1E,
    "setWorkMode":     0xAC,   # args: mode, tagtype, slot
    "getSnifferLog":   0x20,
    "clearSnifferLog": 0x22,
}
WORKMODE = {"READER": 1, "EMULATOR": 2, "SNIFFER": 3}
TAGTYPE = {"MFC": 1, "MFU": 2, "ISO15693": 3, "EM4100": 4}  # EM4100 = 125 kHz LF

# Common MIFARE Classic default keys (same well-known set Flipper/Bruce/mfoc use).
DEFAULT_KEYS = [
    "FFFFFFFFFFFF", "A0A1A2A3A4A5", "D3F7D3F7D3F7", "000000000000",
    "B0B1B2B3B4B5", "4D3A99C351DD", "1A982C7E459A", "AABBCCDDEEFF",
    "714C5C886E97", "587EE5F9350F", "A0478CC39091", "533CB6C723F6",
    "8FD0A4F256E9",
]
_SECTORS = {"MIFARE Classic 1K": 16, "MIFARE Classic 4K": 40, "MIFARE Mini": 5}


def _frame(data):
    """Wrap a command body (starting with the TFI) in a PN532 normal frame."""
    n = len(data)
    lcs = (-n) & 0xFF
    dcs = (-sum(data)) & 0xFF
    return bytes([0x00, 0x00, 0xFF, n, lcs]) + bytes(data) + bytes([dcs, 0x00])


def _hex(b):
    return " ".join("%02X" % x for x in b)


def classify(atqa, sak):
    """Best-effort tag family + capacity from ATQA (SENS_RES) and SAK (SEL_RES)."""
    a, s = atqa & 0xFFFF, sak & 0xFF
    if s in (0x08, 0x28, 0x88):
        return "MIFARE Classic 1K", "1024 B"
    if s == 0x18:
        return "MIFARE Classic 4K", "4096 B"
    if s == 0x09:
        return "MIFARE Mini", "320 B"
    if s == 0x00:
        return "MIFARE Ultralight / NTAG", "~ up to 888 B"
    if s == 0x20:
        return "ISO14443-4 (DESFire/JCOP)", "variable"
    if a == 0x0044 and s == 0x00:
        return "NTAG", "variable"
    return "ISO14443A tag", "unknown"


def sector_count(type_str):
    return _SECTORS.get(type_str, 0)


class Pn532Killer:
    """One handle to a PN532Killer (or stock PN532) on USB HSU. Hardware I/O only.

    Methods: read_uid / read_tag (poll a 14443A tag), dump (Classic dict-attack),
    probe (is a dongle answering?), close. .is_killer tells a PN532Killer from a
    plain PN532 (the vendor 0xAA command).
    """

    def __init__(self, port=DEFAULT_PORT, baud=DEFAULT_BAUD, open_now=True):
        self.port = port
        self.baud = baud
        self._ser = None
        self.is_killer = False
        if open_now:
            self.open()

    # -- lifecycle ----------------------------------------------------------
    def open(self):
        """Open the port and put the PN532 in normal SAM mode. Returns True on a
        live dongle. Never raises -- False on any error (missing port, no pyserial,
        unresponsive chip)."""
        try:
            import serial  # pyserial; device-only
        except ImportError:
            return False
        try:
            self._ser = serial.Serial(self.port, self.baud, timeout=0.3)
            # The USB-serial bridge holds the chip unresponsive while DTR/RTS are
            # asserted (pyserial raises them on open). Drop both before talking.
            try:
                self._ser.dtr = False
                self._ser.rts = False
            except Exception:  # noqa: BLE001
                pass
            self._ser.write(_WAKE)
            time.sleep(0.05)
            # SAMConfiguration: normal mode, no timeout, no IRQ.
            if self._cmd([0x14, 0x01, 0x00, 0x01], read=True) is None:
                self.close()
                return False
            # PN532Killer answers vendor cmd 0xAA with status 0x00; a stock PN532
            # does not. Label accordingly (advanced modes need a Killer).
            try:
                chk = self._cmd([0xAA], timeout=0.4)
                self.is_killer = chk is not None and len(chk) >= 1 and chk[0] == 0x00
            except Exception:  # noqa: BLE001
                self.is_killer = False
            return True
        except Exception:  # noqa: BLE001
            self._ser = None
            return False

    def probe(self):
        """Firmware version via GetFirmwareVersion (0x02): (ic, ver, rev) or None."""
        r = self._cmd([0x02], timeout=0.5)
        if r and len(r) >= 3:
            return (r[0], r[1], r[2])
        return None

    def close(self):
        if self._ser is not None:
            try:
                self._ser.close()
            except Exception:  # noqa: BLE001
                pass
            self._ser = None

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # -- low-level HSU transport --------------------------------------------
    def _cmd(self, body, read=True, timeout=1.0):
        """Send D4+body, consume the ACK, return the D5 response body (bytes after
        the response command byte), or None on any error. Returns the instant a
        full frame parses -- never waits out the timeout on a short reply."""
        if self._ser is None:
            return None
        try:
            self._ser.reset_input_buffer()
            self._ser.write(_frame([_HOST] + list(body)))
            end = time.time() + timeout
            buf = b""
            got_ack = False
            while time.time() < end:
                n = self._ser.in_waiting
                chunk = self._ser.read(n if n else 1)
                if chunk:
                    buf += chunk
                if not got_ack:
                    i = buf.find(_ACK)
                    if i < 0:
                        continue
                    got_ack = True
                    buf = buf[i + 6:]
                    if not read:
                        return b""
                j = buf.find(b"\x00\x00\xFF")
                if j < 0 or len(buf) < j + 5:
                    continue
                ln = buf[j + 3]
                if (ln + buf[j + 4]) & 0xFF != 0:   # bad LEN/LCS
                    buf = buf[j + 1:]
                    continue
                frame_end = j + 5 + ln + 2
                if len(buf) < frame_end:
                    continue
                data = buf[j + 5:j + 5 + ln]
                if len(data) >= 2 and data[0] == _PN532:
                    return bytes(data[2:])          # drop TFI + response-cmd byte
                return None
            return None
        except Exception:  # noqa: BLE001
            return None

    # -- READ (primary) -----------------------------------------------------
    def read_uid(self, timeout=0.6):
        """Poll once for a 13.56 MHz ISO14443A target. Returns a dict with
        uid (hex str), atqa (int), sak (int), type, size -- or None if the field
        is empty. This is the InListPassiveTarget (0x4A) 106 kbps type-A path."""
        r = self._cmd([0x4A, 0x01, 0x00], timeout=timeout)
        if not r or r[0] == 0:              # NbTg == 0 -> nothing present
            return None
        # per target: Tg, SENS_RES(2), SEL_RES(1), IDLen, NFCID[IDLen], ...
        try:
            atqa = (r[2] << 8) | r[3]
            sak = r[4]
            idlen = r[5]
            uid = r[6:6 + idlen]
        except IndexError:
            return None
        typ, size = classify(atqa, sak)
        return {"uid": _hex(uid), "atqa": atqa, "sak": sak,
                "type": typ, "size": size, "ts": time.time()}

    def read_tag(self, timeout=0.6):
        """read_uid plus a best-effort block dump (Classic default-key auth, or
        Ultralight/NTAG READ pages). Adds blocks / sectors_unlocked / sectors_total."""
        tag = self.read_uid(timeout)
        if tag is None:
            return None
        blocks, unlocked, total = self._read_blocks(tag["sak"], tag["type"],
                                                    bytes.fromhex(tag["uid"].replace(" ", "")))
        tag.update(blocks=[(a, b) for a, b in blocks] if isinstance(blocks, list) else blocks,
                   sectors_unlocked=unlocked, sectors_total=total)
        return tag

    def _read_blocks(self, sak, typ, uid):
        """Classic: per sector try DEFAULT_KEYS (A then B), read on first that
        authenticates. Ultralight/NTAG: READ (0x30) returns 4 pages per call."""
        out, unlocked, total = [], 0, 0
        try:
            if sak in (0x08, 0x28, 0x88, 0x18, 0x09):       # MIFARE Classic
                total = sector_count(typ)
                for sec in range(total):
                    first = sec * 4 if sec < 32 else 128 + (sec - 32) * 16
                    nblk = 4 if sec < 32 else 16
                    if not self._auth_sector(first, uid):
                        continue
                    unlocked += 1
                    for blk in range(first, first + nblk):
                        d = self._cmd([0x40, 0x01, 0x30, blk])
                        if d and len(d) >= 17 and d[0] == 0x00:
                            out.append((blk, bytes(d[1:17])))
            else:                                            # Ultralight / NTAG
                for page in range(0, 44, 4):
                    d = self._cmd([0x40, 0x01, 0x30, page])
                    if d and len(d) >= 17 and d[0] == 0x00:
                        for k in range(4):
                            out.append((page + k, bytes(d[1 + k * 4:5 + k * 4])))
                    else:
                        break
        except Exception:  # noqa: BLE001
            pass
        return out, unlocked, total

    def _auth(self, kt, block, keyhex, uid):
        d = self._cmd([0x40, 0x01, kt, block] + list(bytes.fromhex(keyhex)) + list(uid[:4]))
        return d is not None and (not d or d[0] == 0x00)

    def _auth_sector(self, block, uid):
        for kt in (0x60, 0x61):             # key A, then key B
            for kh in DEFAULT_KEYS:
                if self._auth(kt, block, kh, uid):
                    return True
        return False


def read_uid(timeout=0.6, port=DEFAULT_PORT, baud=DEFAULT_BAUD):
    """Convenience: open, poll once for a tag UID, close. None if no dongle/tag."""
    k = Pn532Killer(port, baud)
    try:
        if k._ser is None:
            return None
        return k.read_uid(timeout)
    finally:
        k.close()


def _tag_json(tag):
    if tag is None:
        return None
    out = {kk: tag.get(kk) for kk in ("uid", "atqa", "sak", "type", "size",
                                      "sectors_unlocked", "sectors_total")}
    if "blocks" in tag:
        out["blocks"] = [{"addr": a, "data": _hex(d)} for a, d in tag["blocks"]]
    return out


def main():
    ap = argparse.ArgumentParser(description="Read a tag UID from a PN532Killer.")
    ap.add_argument("--port", default=DEFAULT_PORT)
    ap.add_argument("--baud", type=int, default=DEFAULT_BAUD)
    ap.add_argument("--watch", action="store_true", help="stream tags forever")
    ap.add_argument("--dump", action="store_true", help="full read_tag (blocks)")
    ap.add_argument("--probe", action="store_true", help="just report dongle presence")
    ap.add_argument("--timeout", type=float, default=5.0, help="first-tag wait (s)")
    a = ap.parse_args()

    k = Pn532Killer(a.port, a.baud)
    if k._ser is None:
        print(json.dumps({"ok": False, "error": "no PN532Killer at %s" % a.port}))
        return 1
    try:
        if a.probe:
            fw = k.probe()
            print(json.dumps({"ok": fw is not None, "port": a.port,
                              "is_killer": k.is_killer, "firmware": fw}))
            return 0 if fw else 1
        if a.watch:
            last = None
            while True:
                tag = k.read_tag() if a.dump else k.read_uid()
                if tag and tag["uid"] != last:
                    last = tag["uid"]
                    print(json.dumps(_tag_json(tag)), flush=True)
                elif not tag:
                    last = None
                time.sleep(0.2)
        deadline = time.time() + a.timeout
        tag = None
        while time.time() < deadline and tag is None:
            tag = k.read_tag() if a.dump else k.read_uid()
        print(json.dumps({"ok": tag is not None, "is_killer": k.is_killer,
                          "present": tag is not None, "tag": _tag_json(tag)}))
        return 0 if tag else 1
    finally:
        k.close()


if __name__ == "__main__":
    raise SystemExit(main())
