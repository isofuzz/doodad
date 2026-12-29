# Bluetooth / BLE on the CardputerZero (onboard hci0 / BlueZ)

Provisioning record + runbook + reusable driver for the **onboard Bluetooth/BLE
radio** on the CardputerZero. Captured so a fresh device gets working BLE from
one script, and so the next app that needs to scan or talk GATT reuses one
helper instead of re-deriving the BlueZ dance. Reach the device: `ssh cardputer`.

## TL;DR

Bluetooth works out of the box. `hci0` is an **onboard UART-attached controller**
(Infineon/Cypress, HCI/LMP 5.2) that **BlueZ 5.82** owns; `bluetooth.service`
brings it **UP at boot** with **no switchable power rail and no config.txt /
reboot** needed (contrast the GPS cap, which is dark until you flip a 5V rail).
A non-root passive BLE scan works because the user is in the `bluetooth` group.

```sh
cd system/peripherals/bluetooth
scp -r . cardputer:/tmp/btdir/          # from a computer with this repo
ssh cardputer 'cd /tmp/btdir && sudo ./setup.sh'
# or just use the radio that's already up:
ssh cardputer 'CP0_REAL=1 python3 /tmp/btdir/ble.py scan --seconds 8'
```

Verified live on-device (2026-12-17): `ble.py scan` returns nearby advertisers
with RSSI / names / manufacturer ids (phones as `0x004C` Apple,
smart lights, etc.); `ble.py adapter` reports hci0
with its address, name and `powered=true`.

## The adapter

- **Device:** `hci0`, `/org/bluez/hci0` on the BlueZ D-Bus. `Bus: UART`,
  BD address (example) `DC:A6:32:00:00:01`, Manufacturer *Cypress/Infineon (305)*, HCI 5.2.
  Brought UP by `bluetooth.service` (BlueZ `bluetoothd`); no attach step of ours.
- **No power gating.** There is no `ext_5v_out`-style rail and no `config.txt`
  edit for Bluetooth — it is onboard and always available once unblocked. Runtime
  provisioning only.
- **Stack:** BlueZ 5.82. Two client libraries are present and used (below):
  `python3-dbus` (1.4.0) and `bleak` (0.22.3, on `dbus-fast`).

## How the two apps use it (the real source of truth)

Both apps drive the **same hci0 via BlueZ** — that shared OS layer, not any one
Python file, is the real single source of truth. They pick the library that fits
the job:

### `apps/btradar` — PASSIVE scan (python3-dbus)
A listen-only BLE/classic radar. It never connects, pairs or reads a
characteristic. Mechanics (in `apps/btradar/btscan.py`, and mirrored by `ble.py`
here):
- `dbus.SystemBus()`, service `org.bluez`.
- On `/org/bluez/hci0` (`org.bluez.Adapter1` + `org.freedesktop.DBus.Properties`):
  ensure **Powered**, force **Discoverable=False / Pairable=False** (stay
  invisible), `SetDiscoveryFilter({Transport:"auto"})`, `StartDiscovery()`.
- Poll `org.freedesktop.DBus.ObjectManager.GetManagedObjects()` at `/`; every
  object carrying `org.bluez.Device1` is a heard device — read `Address`, `RSSI`,
  `Name`, `Alias`, `AddressType`, `Class`, `UUIDs`, `ManufacturerData`, `TxPower`.
- `StopDiscovery()` + restore Powered on exit. RSSI is smoothed (median+EMA) into
  a rough log-distance estimate for the radar disc.

### `apps/drone` — CONNECT + GATT read/write (bleak)
A BLE remote for the **CoDrone Pro / BYROBOT PETRONE**. Needs a live GATT client,
notifications and ~20 Hz control writes — so it uses **bleak** (asyncio) in
`apps/drone/drone.py`:
- `BleakScanner(detection_callback=...)` filters advertisements by name
  (`PETRONE`/`CoDrone`) or the service UUID, picks the strongest, then
  `BleakClient(dev).connect()`.
- `client.services.get_service(SERVICE)`, grab the write + notify characteristics,
  `start_notify(...)`, then `write_gatt_char(..., response=False)` for control /
  request packets; parse State/Battery notifications.

**PETRONE GATT (from the app, `apps/drone/drone.py`):**
| role | UUID |
|---|---|
| service | `c320df00-7891-11e5-8bcf-feff819cdc9f` |
| notify (drone→host) | `c320df01-7891-11e5-8bcf-feff819cdc9f` |
| write (host→drone) | `c320df02-7891-11e5-8bcf-feff819cdc9f` |

Packets are unframed `[dtype][payload]`: control `0x10 RR PP YY TT` (int8
−100..100), command `0x11 <cmd> <opt>` (takeoff `11 22 01`, land `11 22 07`,
E-STOP `11 22 06`), request `0x11 0x90 <dtype>`. *Drone BLE was brought up (hci0
UP, bleak imports, non-root scan confirmed) but no packet has been exchanged with
a real drone yet — still NEEDS ON-DEVICE VERIFICATION.*

## `ble.py` — the reusable driver + CLI

Dependency-light helper extracted from the two apps, covering the two core jobs.
Scan uses the synchronous **D-Bus** path (right for passive listening / polling);
GATT uses **bleak** (right for a connected client). Same adapter underneath.

```python
import ble
for d in ble.scan(seconds=6):               # (a) passive advertisements
    print(d["address"], d["rssi"], d["name"], d["uuids"])
sess = ble.DiscoverySession()               # long-lived poller (what a radar wants)
devs = sess.poll(); sess.close()
val  = ble.gatt_read(addr, char_uuid)       # (b) connect, read one characteristic
ble.gatt_write(addr, char_uuid, b"\x11\x22\x07")   # connect, write one
ble.adapter_present()                        # cheap hci0 pre-flight
```

```sh
python3 ble.py scan --seconds 6     # passive scan table (--json for machines)
python3 ble.py adapter              # hci0 state
python3 ble.py read  <addr> <char-uuid>
python3 ble.py write <addr> <char-uuid> <hex> [--response]
```

`ble.py` is a **reference / on-device tool**, not something the apps import today:
`~/apps` is deployed to the device but `~/system` is **not**, so an app that did
`import ble` from here would ImportError on-device. True code-level DRY needs this
helper deployed as a shared library (e.g. installed to site-packages beside
`cp0.py`); that is a separate step. Until then the apps keep their own copies and
this module is the canonical, documented version to copy from.

FAKE/REAL gate matches the other radios: FAKE = `CP0_FAKE=1` or (headless and no
`CP0_REAL`). In FAKE, `scan()` returns a canned sample and the GATT calls refuse
rather than pretend — so previews render without inventing a connection.

## Gotchas

- **rfkill soft-block.** A soft- or hard-block makes `hci0` go DOWN and every
  scan returns nothing. `sudo rfkill unblock bluetooth`; check `rfkill list`.
  (Currently unblocked here.)
- **Non-root BLE needs the `bluetooth` group.** Scanning/connecting over the
  BlueZ D-Bus as a normal user requires membership in `bluetooth` (add the login user;
  re-login after `usermod -aG`). Otherwise D-Bus denies
  `StartDiscovery` / connect and you must use sudo.
- **Random/rotating addresses.** Most modern devices advertise RPAs (iOS/Android
  privacy) — the address changes every ~15 min and `Name` is usually absent, so
  identify by `ManufacturerData` company id + RSSI, not address.
- **Stay invisible when scanning.** Always force `Discoverable=False` /
  `Pairable=False` before `StartDiscovery` so the radar doesn't make the
  Cardputer itself pair-able while listening.
- **`StartDiscovery` "InProgress"** just means discovery is already on (another
  client/our own prior run) — treat it as success, not an error.
- **Don't fight BlueZ for the controller.** Let `bluetoothd` own `hci0`; drive it
  through D-Bus/bleak, not raw `hcitool`/`gatttool` (deprecated) at the same time.
- **bleak RSSI deprecation.** On bleak 0.22 read RSSI from the
  `AdvertisementData` in the detection callback (`ad.rssi`), not `device.rssi`.
- **Classic vs BLE.** Classic devices (e.g. a speaker answering an inquiry) show
  up with a `Class` and often **no RSSI** — expect `rssi=None` for those.

## Verify

```sh
rfkill list bluetooth                         # Soft/Hard blocked: no
systemctl is-active bluetooth                 # active
hciconfig hci0                                # UP RUNNING
python3 ble.py adapter                        # powered=true
CP0_REAL=1 python3 ble.py scan --seconds 8    # nearby advertisers + RSSI
# btradar's own backend, real BLE (passive):
cd ~/apps/btradar && CP0_HEADLESS=1 CP0_REAL=1 python3 btscan.py
```

No devices seen? Unblock rfkill, confirm `bluetooth.service` is active and
`hciconfig hci0` is `UP`, and that you're in the `bluetooth` group. A connect that
fails but a scan that works usually means the target isn't advertising its
service / isn't in range.

## Files

| file | what |
|---|---|
| `setup.sh` | idempotent provisioning (unblock rfkill, enable bluetooth.service, add user to `bluetooth`, verify + scan) |
| `ble.py` | reusable BLE helper + CLI: passive scan (D-Bus) and GATT read/write (bleak) |
| `README.md` | this runbook + the pattern |

## The pattern — adding a BLE feature / app

The hardware is already up; the work is choosing the right BlueZ surface.

1. **Pre-flight.** `ble.adapter_present()` (hci0 enumerated) → `rfkill list`
   (unblocked) → in the `bluetooth` group. Most "nothing found" is one of these,
   not the radio.
2. **Passive vs connected.** Only need to *see* devices (radar, presence,
   beacons, tracker tags)? Use the **D-Bus** path — `ble.scan()` one-shot, or
   `ble.DiscoverySession().poll()` on a thread for a live view. No asyncio, truly
   passive, never pairs. Need to *talk* to a device (read/write/subscribe a
   characteristic)? Use **bleak** — scan→connect→`get_service`→characteristic,
   `start_notify` for streams, `write_gatt_char(response=False)` for control.
3. **Stay invisible + idempotent.** Force Discoverable/Pairable off before
   discovery; restore adapter power on exit; treat `StartDiscovery` "InProgress"
   as OK.
4. **Identify by vendor, not address.** RPAs rotate — key devices on
   `ManufacturerData` company id (+ service UUIDs) and RSSI.
5. **FAKE path for preview.** Mirror the `CP0_FAKE`/`CP0_REAL` gate so the app
   renders on a laptop with no adapter; never fake a *connection* you didn't make.
6. **Reusable.** Keep the BlueZ mechanics in one helper (this `ble.py`) and the
   app-specific logic (protocol packets, UI, smoothing) in the app. Once a shared
   lib is deployed to the device, point the apps at it instead of copies.
