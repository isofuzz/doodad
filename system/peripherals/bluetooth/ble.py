#!/usr/bin/env python3
"""ble.py -- reusable Bluetooth/BLE helper for the CardputerZero (hci0 / BlueZ).

One small, dependency-light module for the two jobs every BLE app on this device
needs, EXTRACTED from the two working apps that already do them:

  (a) PASSIVE SCAN for advertisements  -- what apps/btradar/btscan.py does, via
      the BlueZ D-Bus API (python3-dbus). Turn the adapter's discovery on, poll
      the object tree BlueZ maintains, read the Device1 properties it collected
      (Address, RSSI, Name, UUIDs, ManufacturerData...). Never connects or pairs.

  (b) CONNECT + READ/WRITE a GATT characteristic -- what apps/drone/drone.py does,
      via bleak (asyncio, bleak->dbus-fast on BlueZ). Scan for a device by name or
      address, connect, then read/write/subscribe a characteristic by UUID.

Why two libraries? That's the split the apps already settled on and it is the
right one: dbus is synchronous and perfect for passive listening (btradar polls a
property tree every frame, no event loop); bleak is asyncio and gives you a clean
GATT client (connect, services, characteristics, notify) that raw dbus does not.
Both drive the SAME adapter -- the onboard hci0 that BlueZ owns.

Adapter facts (see README.md): hci0 is an onboard UART-attached controller
(Infineon/Cypress, BlueZ 5.82). It is UP at boot via bluetooth.service -- there is
NO switchable power rail to flip (unlike the GPS cap). It must be unblocked in
rfkill and the user must be in the `bluetooth` group to scan/connect without root.

FAKE vs REAL (same gate as btscan.py / drone.py / the other radios):
  FAKE = (CP0_FAKE==1) or (HEADLESS and CP0_REAL!=1)
  In FAKE, scan() returns a canned sample so a preview renders on a laptop; the
  GATT calls refuse rather than pretend to talk to real hardware.

Library:
    import ble
    for d in ble.scan(seconds=6):              # passive advertisements
        print(d["address"], d["rssi"], d["name"], d["uuids"])
    val = ble.gatt_read(addr, char_uuid)       # connect, read one characteristic
    ble.gatt_write(addr, char_uuid, b"\\x11\\x22")   # connect, write one

CLI:
    ble.py scan --seconds 6            # passive scan -> table (or --json)
    ble.py adapter                     # hci0 state (powered, address, discovering)
    ble.py read  <addr> <char-uuid>    # connect, read a characteristic (hex+ascii)
    ble.py write <addr> <char-uuid> <hex> [--response]
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time

# ----------------------------------------------------------------- FAKE gate
try:
    import cp0
    _HEADLESS = bool(cp0.HEADLESS)
except Exception:  # noqa: BLE001 -- importable standalone, off the device too
    _HEADLESS = os.environ.get("CP0_HEADLESS") == "1"


def _fake():
    if os.environ.get("CP0_FAKE") == "1":
        return True
    return _HEADLESS and os.environ.get("CP0_REAL") != "1"


ADAPTER_PATH = os.environ.get("CP0_BT_ADAPTER", "/org/bluez/hci0")
ADAPTER_NAME = ADAPTER_PATH.rsplit("/", 1)[-1]          # "hci0"

_SCAN_POLL = 0.5        # seconds between GetManagedObjects() polls during a scan

# One canned device so a Mac preview renders. Mirrors btscan.py's sample shape.
_FAKE_DEVICES = [
    {"address": "AA:BB:CC:00:00:01", "name": "Pixel 7", "alias": "Pixel 7",
     "addr_type": "public", "rssi": -55, "txpower": 8, "cls": None,
     "appearance": 0x0040, "mfg": {0x00E0: b"\x01\x0a\x00"},
     "uuids": ["0000fe9f-0000-1000-8000-00805f9b34fb"]},
    {"address": "C0:FF:EE:00:00:02", "name": None, "alias": "RuuviTag",
     "addr_type": "random", "rssi": -85, "txpower": -72, "cls": None,
     "appearance": None, "mfg": {0x0499: b"\x05\x12\x34\x56\x78\x9a\xbc\xde"},
     "uuids": []},
]


# ================================================================= (a) PASSIVE SCAN
# BlueZ D-Bus, synchronous -- the btradar approach. No asyncio, truly passive.
class DiscoverySession:
    """A live BlueZ discovery handle you can poll. This is the shared engine
    under both the one-shot scan() below and long-lived pollers like
    apps/btradar (which reads poll() every UI frame on a background thread).

    On open it powers the adapter on (remembering its prior state), makes sure
    WE stay invisible (not discoverable/pairable), sets the transport filter and
    starts discovery. poll() returns the current parsed device list straight
    from the object tree BlueZ maintains. close() stops discovery and restores
    the adapter to how it was found. It never connects, pairs or removes a
    device -- strictly listen + read.

    Raises RuntimeError if python3-dbus or the adapter is missing (callers that
    want a FAKE fallback should catch it; scan() does).
    """

    def __init__(self, adapter=ADAPTER_PATH, active=False):
        try:
            import dbus
        except Exception as e:  # noqa: BLE001
            raise RuntimeError("python3-dbus not installed (%s)" % e) from e
        self._dbus = dbus
        try:
            bus = dbus.SystemBus()
            adapter_obj = bus.get_object("org.bluez", adapter)
            self._adp = dbus.Interface(adapter_obj, "org.bluez.Adapter1")
            self._props = dbus.Interface(adapter_obj, "org.freedesktop.DBus.Properties")
            self._mgr = dbus.Interface(bus.get_object("org.bluez", "/"),
                                       "org.freedesktop.DBus.ObjectManager")
        except Exception as e:  # noqa: BLE001
            raise RuntimeError("no BlueZ adapter at %s (%s)" % (adapter, e)) from e

        self._prev_powered = bool(self._props.Get("org.bluez.Adapter1", "Powered"))
        if not self._prev_powered:
            self._props.Set("org.bluez.Adapter1", "Powered", dbus.Boolean(True))
        self._props.Set("org.bluez.Adapter1", "Discoverable", dbus.Boolean(False))
        self._props.Set("org.bluez.Adapter1", "Pairable", dbus.Boolean(False))

        try:  # listen on every transport; filter is best-effort
            self._adp.SetDiscoveryFilter({"Transport": dbus.String("auto")})
        except Exception:  # noqa: BLE001
            pass
        try:
            self._adp.StartDiscovery()
        except Exception as e:  # noqa: BLE001 -- "InProgress" = already discovering
            if "InProgress" not in _dbus_name(e):
                raise RuntimeError("StartDiscovery failed (%s)" % e) from e

    def poll(self):
        """Current devices BlueZ has heard -> [parse_device(...), ...]."""
        out = {}
        for _path, ifaces in self._mgr.GetManagedObjects().items():
            d = ifaces.get("org.bluez.Device1")
            if d is None:
                continue
            parsed = parse_device(d)
            if parsed["address"]:
                out[parsed["address"]] = parsed
        return list(out.values())

    def close(self):
        """Stop discovery and leave the radio as we found it."""
        try:
            self._adp.StopDiscovery()
        except Exception:  # noqa: BLE001
            pass
        if self._prev_powered is False:
            try:
                self._props.Set("org.bluez.Adapter1", "Powered",
                                self._dbus.Boolean(False))
            except Exception:  # noqa: BLE001
                pass


def scan(seconds=6.0, adapter=ADAPTER_PATH, active=False):
    """Passively collect BLE/classic advertisements for `seconds`.

    Returns a list of device dicts sorted by RSSI (strongest first):
        {address, rssi, name, alias, addr_type, uuids, mfg, txpower, cls,
         appearance}

    Thin wrapper over DiscoverySession: open, poll until the deadline, close.
    `active` is accepted for symmetry; discovery here is listen-only regardless.
    In FAKE / with no adapter, returns the canned sample.
    """
    if _fake():
        return [dict(d) for d in _FAKE_DEVICES]
    session = DiscoverySession(adapter=adapter, active=active)
    devices = {}
    deadline = time.time() + seconds
    try:
        while time.time() < deadline:
            for dv in session.poll():
                devices[dv["address"]] = dv
            time.sleep(_SCAN_POLL)
    finally:
        session.close()

    out = list(devices.values())
    out.sort(key=lambda x: (x["rssi"] is None, -(x["rssi"] or -999)))
    return out


def adapter_info(adapter=ADAPTER_PATH):
    """Dict describing the controller: {address, name, powered, discovering,
    discoverable}. In FAKE / no adapter, a plausible stub."""
    if _fake():
        return {"address": "DC:A6:32:00:00:01", "name": "cardputer-zero",
                "powered": True, "discovering": False, "discoverable": False,
                "fake": True}
    import dbus
    bus = dbus.SystemBus()
    props = dbus.Interface(bus.get_object("org.bluez", adapter),
                           "org.freedesktop.DBus.Properties")
    g = lambda k: props.Get("org.bluez.Adapter1", k)  # noqa: E731
    return {"address": str(g("Address")), "name": str(g("Name")),
            "powered": bool(g("Powered")), "discovering": bool(g("Discovering")),
            "discoverable": bool(g("Discoverable"))}


def parse_device(d):
    """A raw org.bluez.Device1 property dict -> plain python types. The single
    parser shared by scan(), DiscoverySession and apps/btradar. `rssi` here is
    the instantaneous advertised value (a consumer may smooth it)."""
    def gi(k):
        v = d.get(k)
        return int(v) if v is not None else None

    def gs(k):
        v = d.get(k)
        return str(v) if v is not None else None

    mfg = {}
    for cid, val in (d.get("ManufacturerData") or {}).items():
        try:
            mfg[int(cid)] = bytes(bytearray(val))
        except Exception:  # noqa: BLE001
            pass
    return {
        "address": gs("Address") or "",
        "rssi": gi("RSSI"),
        "name": gs("Name"),
        "alias": gs("Alias"),
        "addr_type": gs("AddressType"),
        "cls": gi("Class"),
        "uuids": [str(u) for u in (d.get("UUIDs") or [])],
        "mfg": mfg,
        "txpower": gi("TxPower"),
        "appearance": gi("Appearance"),
    }


def adapter_present():
    """True if a Bluetooth controller is attached (hci0 under /sys/class/
    bluetooth). FAKE is always 'present'. This is the cheap pre-flight the apps
    use before trying to scan/connect -- it does NOT prove the adapter is UP or
    unblocked (see README gotchas), just that the kernel enumerated one."""
    if _fake():
        return True
    try:
        import glob
        return bool(glob.glob("/sys/class/bluetooth/hci*"))
    except Exception:  # noqa: BLE001
        return False


def _dbus_name(e):
    getn = getattr(e, "get_dbus_name", None)
    try:
        return getn() if getn else str(e)
    except Exception:  # noqa: BLE001
        return str(e)


# ================================================================= (b) GATT I/O
# bleak (asyncio) -- the drone approach. Each helper does the full
# scan->connect->op->disconnect in a throwaway event loop so callers stay
# synchronous. For sustained streaming/notify, drive bleak yourself (see
# apps/drone/drone.py for a long-lived client + start_notify example).
def gatt_read(target, char_uuid, service=None, timeout=12.0, adapter=ADAPTER_NAME):
    """Connect to `target` (address or advertised-name substring), read the GATT
    characteristic `char_uuid`, disconnect. Returns the value as `bytes`."""
    return _run_async(_gatt_op(target, char_uuid, None, False, service,
                               timeout, adapter))


def gatt_write(target, char_uuid, data, response=False, service=None,
               timeout=12.0, adapter=ADAPTER_NAME):
    """Connect to `target`, write `data` (bytes) to `char_uuid`, disconnect.
    `response=False` = write-without-response (what the drone uses for control)."""
    _run_async(_gatt_op(target, char_uuid, bytes(data), response, service,
                        timeout, adapter))
    return True


def find_device(target, timeout=10.0, adapter=ADAPTER_NAME):
    """Scan for ONE device by address or name substring (bleak). Returns a
    (address, name, rssi) tuple or None. Handy before connecting."""
    return _run_async(_find(target, timeout, adapter))


def _run_async(coro):
    if _fake():
        raise RuntimeError("BLE GATT unavailable in FAKE mode "
                           "(set CP0_REAL=1 on the device to connect)")
    import asyncio
    loop = asyncio.new_event_loop()
    try:
        asyncio.set_event_loop(loop)
        return loop.run_until_complete(coro)
    finally:
        loop.close()


async def _find(target, timeout, adapter):
    from bleak import BleakScanner
    want = target.lower()
    found = {}

    def _cb(dev, ad):
        if (dev.address.lower() == want
                or (ad.local_name and want in ad.local_name.lower())):
            found[dev.address] = (dev, ad)

    scanner = BleakScanner(detection_callback=_cb, adapter=adapter)
    await scanner.start()
    import asyncio
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and not found:
        await asyncio.sleep(0.2)
    await scanner.stop()
    if not found:
        return None
    dev, ad = max(found.values(), key=lambda kv: kv[1].rssi or -999)
    return (dev.address, ad.local_name, ad.rssi)


async def _gatt_op(target, char_uuid, data, response, service, timeout, adapter):
    import asyncio
    from bleak import BleakScanner, BleakClient

    want = target.lower()
    is_addr = want.count(":") == 5

    # Resolve the device object (connecting by a live BLEDevice is more reliable
    # on BlueZ than by a bare address string).
    found = {}

    def _cb(dev, ad):
        if (dev.address.lower() == want
                or (not is_addr and ad.local_name and want in ad.local_name.lower())):
            found[dev.address] = dev

    scanner = BleakScanner(detection_callback=_cb, adapter=adapter)
    await scanner.start()
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and not found:
        await asyncio.sleep(0.2)
    await scanner.stop()
    if not found:
        raise RuntimeError("device %r not found in %.0fs scan" % (target, timeout))
    dev = next(iter(found.values()))

    client = BleakClient(dev, adapter=adapter)
    await client.connect()
    try:
        if service is not None and client.services.get_service(service) is None:
            raise RuntimeError("service %s not present on %s" % (service, target))
        if data is None:
            return bytes(await client.read_gatt_char(char_uuid))
        await client.write_gatt_char(char_uuid, data, response=response)
        return None
    finally:
        try:
            await client.disconnect()
        except Exception:  # noqa: BLE001
            pass


# ================================================================= CLI
def _fmt_mfg(mfg):
    if not mfg:
        return ""
    cid = sorted(mfg)[0]
    return "mfg=0x%04X" % cid


def _cmd_scan(a):
    devs = scan(seconds=a.seconds, active=a.active)
    if a.json:
        print(json.dumps([{k: (v if k != "mfg"
                                else {("0x%04X" % c): d.hex() for c, d in v.items()})
                           for k, v in dev.items()} for dev in devs]))
        return 0
    if not devs:
        print("no advertisers heard (is anything nearby advertising?)")
        return 0
    for d in devs:
        print("%-17s rssi=%-5s %-24s %s" % (
            d["address"], d["rssi"],
            (d["name"] or d["alias"] or "")[:24],
            _fmt_mfg(d["mfg"]) + (" %duuid" % len(d["uuids"]) if d["uuids"] else "")))
    return 0


def _cmd_adapter(_a):
    print(json.dumps(adapter_info(), indent=2))
    return 0


def _cmd_read(a):
    val = gatt_read(a.address, a.char)
    print("%s = %s  |  %r" % (a.char, val.hex(), val))
    return 0


def _cmd_write(a):
    data = bytes.fromhex(a.hex.replace(" ", ""))
    gatt_write(a.address, a.char, data, response=a.response)
    print("wrote %d bytes to %s" % (len(data), a.char))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="CardputerZero BLE helper (hci0/BlueZ).")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("scan", help="passive advertisement scan (D-Bus)")
    s.add_argument("--seconds", type=float, default=6.0)
    s.add_argument("--active", action="store_true",
                   help="allow scan-requests (default is listen-only passive)")
    s.add_argument("--json", action="store_true")
    s.set_defaults(fn=_cmd_scan)

    sub.add_parser("adapter", help="show hci0 state").set_defaults(fn=_cmd_adapter)

    r = sub.add_parser("read", help="connect + read a GATT characteristic (bleak)")
    r.add_argument("address")
    r.add_argument("char")
    r.set_defaults(fn=_cmd_read)

    w = sub.add_parser("write", help="connect + write a GATT characteristic (bleak)")
    w.add_argument("address")
    w.add_argument("char")
    w.add_argument("hex", help="payload as hex, e.g. 11220 7")
    w.add_argument("--response", action="store_true",
                   help="write-with-response (default is without)")
    w.set_defaults(fn=_cmd_write)

    a = ap.parse_args(argv)
    try:
        return a.fn(a)
    except Exception as e:  # noqa: BLE001
        print("error: %s" % e, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
