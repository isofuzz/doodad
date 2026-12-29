# Bluetooth headphones on the CardputerZero

AirPods (or any Bluetooth headphones) play the Zero's sound, and their mic works for the
on-device agent. The rest of Bluetooth is left exactly as it was: the Zero is an infosec
multitool first (BLE scanners, btradar, badbt, the Keyboard app's BLE HID, codrone,
Sniffle on the nRF52840 dongle), and none of that goes through the audio stack.

**Headphones are off by default** (security review, 2026-12-26). Off, BlueZ lists no
A2DP or HFP service at all. **Settings > bluetooth > headphones** turns them on: A2DP
source and the HFP audio gateway only. See "The headphones switch" below.

On the device, from a clone of this repo:

    sudo bash system/bluetooth/install.sh

| Flag | What |
|---|---|
| (none) | install or re-apply; idempotent |
| `--revert` | everything back as before, bluez-alsa included |
| `--wideband` | try the headset mic at 16 kHz (mSBC); unproven on this chip |
| `--narrowband` | back to 8 kHz (CVSD), the default |
| `--status` | what's in place |

No reboot. WirePlumber restarts (a playing stream may skip once); PipeWire and gh0st don't.

## The stack

- **BlueZ 5.82** does pairing and the profiles. **PipeWire 1.4.2 + WirePlumber 0.5.8**
  (`libspa-0.2-bluetooth`) do the audio: SBC, aptX, LDAC, LC3, Opus. Debian builds it
  without AAC, so AirPods play **SBC** (fine at the bitpools AirPods take).
- Pairing, connect, disconnect and forget live in Gh0st's **Settings > bluetooth**, with
  the **headphones** switch on. The output pick is **Settings > sound > output** (a USB
  headset shows its own name there, shell patch 0040). With headphones on, `gh0st session`
  reconnects the audio device used last when Bluetooth turns on (one device, not every
  paired one in turn).
- Shell patch 0039 (`shell/patches/`) adds the headset's battery to its row in
  Settings, a headphones glyph in the top bar while one is connected, and pauses the
  playing music player when the headset drops (as a phone does). Since 0040 only if
  the music played there: with the speaker or a USB headset picked as the output
  (`default.configured.audio.sink`), a headset that drops, or a bluetoothd that
  restarts, leaves the music alone.

## The headphones switch (Settings > bluetooth > headphones, off by default)

Three places hold it, all written when you flip it:

| Where | Off | On |
|---|---|---|
| shell key `gh0st.bluetooth.headphones` (`~/.config/gh0st/settings.json`, a key sandboxed apps can't set) | false, or absent | true |
| WirePlumber: `~/.config/wireplumber/wireplumber.conf.d/70-headphones.conf` (the user's own, no root) | `monitor.bluez = disabled` (or no file: the system file disables it) | `monitor.bluez = optional`, roles from the system file: `a2dp_source hfp_ag` |
| BlueZ, per paired audio device (Audio Sink / Handsfree / Headset UUID; never a phone) | `Trusted=false`, `Blocked=true`, off the kernel accept list | unblocked, trusted, back on the accept list |

- **WirePlumber restarts** on each flip (about a second of skip in a playing stream).
  PipeWire, the shell and apps stay up.
- **Off means off:** no `110a`/`110b`/`111e`/`111f` in `bluetoothctl show`; the shell
  won't pair or connect an audio device ("turn headphones on first"); Settings' agent
  refuses audio services (`AuthorizeService`); the session reconnects nothing and, when
  it starts, blocks any paired audio device it finds unblocked (paired by hand, or
  before the switch existed).
- **Why the accept list needs root:** BlueZ keeps every bonded BR/EDR device on the
  kernel's accept list, and while one is there the radio page scans for it. `Blocked`
  makes the kernel refuse the device's connections but leaves it on the list (tested:
  `PSCAN` stays). Only the management socket (`btmgmt del-device`) takes it off. So
  `cp0-bt-headphones` (root, from `cp0-bt-headphones.path` when Settings rewrites the
  drop-in, and from `cp0-bt-headphones-boot.service` after bluetoothd starts, since
  bluetoothd re-adds bonded devices as it loads) takes paired headphones off the list
  while off and back on when on. The bond is kept. It reads one boolean from the user's
  config; addresses come from BlueZ. The list survives rfkill and power off/on.
- **On is narrow:** `bluez5.roles = [ a2dp_source hfp_ag ]`. No A2DP sink and no HF/HS
  role: the Zero never acts as a speaker or a headset for a phone, so no phone audio
  node (`bluez_input.XX_XX_..`) can appear. No LE Audio (BAP).
- **AVRCP stays listed either way** (`110c`, `110e`): bluetoothd's own avrcp plugin
  registers those records when the adapter comes up, not WirePlumber. Removing them
  needs `-P avrcp` plus a bluetoothd restart, which would take the headset buttons
  away when headphones are on and drop what BLE tools registered on every flip. With
  headphones off nothing can use them: no audio device is trusted or unblocked, the
  adapter isn't pairable, and AVRCP needs an encrypted (paired) link.
- **Pairing** only happens from the pair screen (Settings > bluetooth, a row of a scan),
  with the adapter pairable for 180 s at most. A Just Works request that reaches
  Settings' agent shows the device's name and waits for Enter or Esc. One that Settings
  itself started (`Device1.Pair`) never reaches the agent: bluetoothd accepts it on its
  own (`src/device.c`, `device_confirm_passkey`: `confirm_hint` with `device->bonding`
  set), so for that pairing the confirmation is picking the row by its name. A device
  with a display or a keyboard gets the code to compare or type, as before.
- The agent's mic: see `apps/agents` and `sdk/python/voiceapi.py` (cp0-apps). The headset
  mic is used only when the switch is on, the node is the headset loopback
  `bluez_input.<AA:BB:..>` of a paired, bonded, connected headset (Handsfree/Headset
  UUID). Push-to-talk may use it; hands-free (no key) never does unless `/btmic` is on
  (default off). The screen says "bt mic" while it records from Bluetooth.

## What install.sh changes

1. **bluez-alsa off (masked)**, if `bluez-alsa-utils` is installed (security toolkits
   pull it in). Nothing in doodad or cp0-apps uses it: no `bluealsa:` ALSA device,
   unit, script or app. It registers A2DP endpoints with BlueZ before PipeWire does,
   so headphones could connect into bluealsa, where nothing plays. Masked rather than purged: `--revert` brings it
   back. PipeWire keeps the A2DP sink role, so the Zero can still be a speaker for a
   phone.
2. **`/etc/wireplumber/wireplumber.conf.d/60-cp0-bluetooth.conf`**: the Bluetooth
   monitor disabled (headphones off), roles `a2dp_source hfp_ag`, Bluetooth MIDI off
   (its monitor published a BLE MIDI GATT service, `03b80e5a-...`, to anything in
   range), native HFP backend (no oFono), CVSD mic (mSBC off), hardware volume,
   autoswitch on, no dummy AVRCP player. Playback stays A2DP; the headset goes to its
   call profile (HFP) only while something records from its mic, and back about 2 s
   after. The agent records from it only for a push-to-talk take, or for as long as
   hands-free listens if `/btmic` is on (its cost: call quality the whole time).
3. **The built-in mic stays the default source** (`wpctl set-default`, in the user's
   WirePlumber state; found by its card name `ES8389-Audio`, so a USB mic plugged in
   at install time is never the one pinned). Stock WirePlumber would make a connected headset's mic the
   default (priority 2010 vs 2000), and then every app that records (recorder,
   bugsweep's ultrasonic sweep, morse) would silently drop the music to call quality
   and hear 8-16 kHz instead of the built-in mic. Apps that want the headset ask for
   it by name: the SDK's `voiceapi.voice_source()` (Bluetooth headset loopback, then a
   USB mic, then the built-in one) and the agents app record with
   `pw-record --target <node>`, chosen fresh for every take.
4. **SCO over HCI** (`cp0-bt-sco`, `cp0-bt-sco@.service`, `90-cp0-bt-sco.rules`,
   `91-cp0-bt-sco-rfkill.rules`). The mic channel. See below.
4b. **bluetoothd without SIM Access and Health** (`cp0-plugins.conf` ->
   `/etc/systemd/system/bluetooth.service.d/`, `ExecStart=... -P sap,health`; Debian's
   unit is `/usr/lib/systemd/system/bluetooth.service`). SAP (`112d`) was an advertised
   RFCOMM service lending a SIM the Zero doesn't have; HDP is built into Debian's 5.82
   and unused. install.sh restarts bluetoothd only when this file changes (a restart
   drops what running BLE tools registered).
4c. **The headphones switch's root half** (`cp0-bt-headphones`, its `.service`,
   `-boot.service` and `.path`). See "The headphones switch".
5. **Headset buttons need nothing**, and `mpris-proxy` stays off on purpose. With no
   AVRCP player registered, bluetoothd turns the headset's taps into key presses on a
   uinput device (`<name> (AVRCP)`), and the shell already reads those
   (`gh0st-core` media_keys: play/pause, next, previous, a one-button headset's timed
   taps) and sends them to the player it shows. `mpris-proxy` would register the MPRIS
   players with BlueZ instead and take the taps away from the shell.

## The mic: SCO routing

A headset call's audio is SCO, a separate channel from A2DP. Raspberry Pi's Broadcom/
Cypress chips power up sending SCO to their **PCM pins**, which go nowhere on the CM0.
Raspberry Pi OS fixes that in `bthelper` (package `pi-bluetooth`), which Debian's image
doesn't have. `cp0-bt-sco` sends the same one vendor command:

    hcitool -i hci0 cmd 0x3f 0x1c 0x01 0x02 0x00 0x01 0x01   # Write_SCO_PCM_Int_Param, routing=HCI

- The read-back before (`hcitool cmd 0x3f 0x1d`) on this unit: `00 02 00 01 01`
  (routing=PCM). Only the first byte changes; `cp0-bt-sco off` writes it back.
- It touches SCO only. ACL links, BLE scanning, advertising and GATT are unaffected.
- Tested 2026-12-26: the chip keeps it across BlueZ power off/on and `rfkill`
  block/unblock. It's lost only when the chip re-initialises (boot, driver reload),
  and the udev rule runs it again then (after bluetoothd has powered the adapter).
- **It never turns the radio on.** The old boot path brought a down adapter up with
  `hciconfig up` to send the command (as bthelper does), which switched the radio on
  for a moment even with Bluetooth off. Now a down adapter is left alone ("deferred"),
  and `91-cp0-bt-sco-rfkill.rules` restarts the unit when Bluetooth is unblocked
  (Settings' switch is the rfkill block), so it lands once bluetoothd powers the
  adapter. Tested: blocked, the boot run says deferred and the adapter stays DOWN;
  unblocked, the unit runs and reads back `hci`. A `bluetoothctl power on` without an
  unblock after a boot with Bluetooth off isn't caught; `sudo cp0-bt-sco on` then.
- `cp0-bt-sco status` prints `hci` or `pcm` (or "unknown (Bluetooth is off)").

**Codec: CVSD, 8 kHz.** Phone-call quality, which is the goal here and
plenty for Whisper. The chip lists `<transparent SCO>` and `<extended SCO>`
(`hciconfig hci0 features`) and the kernel accepts transparent SCO sockets, so PipeWire
would offer mSBC (16 kHz) and AirPods would take it. It stays off: SCO over a
Broadcom/Cypress UART has no flow control (BTstack's chipset notes call SCO-over-HCI on
these "partially" working and fragile), and the Pi reports found say mSBC comes out
silent where CVSD works. `install.sh --wideband` tries it; `--narrowband` goes back.

## Pairing AirPods

- In Settings > bluetooth > scan for devices, with the case open and its button held
  until the light flashes white. Pair the row named after them (the Classic address;
  their BLE adverts carry no name, so Settings doesn't list those).
- Turn **headphones** on first (Settings > bluetooth); with it off an audio device's
  row only says "turn headphones on first".
- **Never set `ControllerMode = bredr`** in `/etc/bluetooth/main.conf`, the usual
  "fix" in AirPods-on-Linux guides: it turns BLE off, and with it every scanner,
  badbt and the Keyboard app.
- If pairing sticks, `sudo systemctl restart bluetooth` (clears a stuck discovery
  filter) and try again.

## Later: Apple's own protocol (AACP), not built

AirPods speak Apple's protocol on BR/EDR L2CAP PSM `0x1001`: per-bud and case battery,
ear detection, noise-control modes, conversational awareness, head-tracking motion.
Researched 2026-12-26; none of it is installed. What we'd build from:

| Project | Licence | Use |
|---|---|---|
| [MousePods](https://github.com/starman-tech/Mousepods) | Apache-2.0 (docs CC BY 4.0) | Python, no root: AirPods as a mouse via head tracking (Pro 2/3, AirPods 3/4). Best base. |
| [podctl](https://github.com/Rockykln/podctl) | MIT or Apache-2.0 | Rust: battery, listening mode, conversational awareness. |
| [LibrePods](https://github.com/librepods-org/librepods) | GPL-3.0 | The reference and its protocol docs. Code not reusable in permissive code; the facts are. |
| [pods-head-tracker](https://github.com/batubozkan/pods-head-tracker) | GPL-3.0 | Proof it runs on a Pi Zero 2 W with BlueZ 5.82. |

- It's a plain user-space `SOCK_SEQPACKET` socket (security medium, receive MTU 2582),
  beside bluetoothd and PipeWire: no root, no `Experimental`, no BlueZ patches. Only
  one process may hold the channel, so it'd be one small daemon that others ask.
- Handshake `00 00 04 00 01 00 02 00 00 00 00 00 00 00 00 00`, subscribe
  `04 00 04 00 0F 00 FF FF FF FF`; battery arrives as opcode `0x04`, ear state `0x06`,
  noise mode is set with `04 00 04 00 09 00 0D <01 off|02 anc|03 transparency|04 adaptive> 00 00 00`.
- Don't set BlueZ's `DeviceID = bluetooth:004C:...` (some guides do, for hearing-aid
  features): it would change how the Zero identifies itself to everything, the BLE
  HID keyboard included.
- Not worth it here: the 64 kHz AACP mic (unmerged, AAC-ELD with patent questions).

## Secure Connections Only: left stock (researched 2026-12-26)

`[General] SecureConnections = only` in main.conf would make the kernel refuse every
pairing without Secure Connections, on BR/EDR and LE. Stock is `on`: SC whenever both
sides have it (`btmgmt info` shows `secure-conn` on), legacy only when the other side
has nothing better.

- **AirPods** support Secure Connections (as they use with iPhones), so they likely
  wouldn't mind. Not tested here: no real device was paired.
- **badbt and the Keyboard app** are LE peripherals that *other* hosts pair with. LE
  Secure Connections is fine on modern hosts (Android 6+, iOS, Windows 10+, macOS,
  current BlueZ), but older hosts, and the small embedded ones badbt is aimed at in a
  test (TVs, kiosks, car units, ESP32-based gear), often only do LE legacy pairing.
  With `only` they fail with an authentication-requirements error and type nothing.
  That's a regression in the tools, so it's ruled out.
- So it stays stock. The surface it would close is legacy pairing *we* start from the
  pair screen, which only happens on purpose, with the device in hand.

## Never adopt (from the AirPods research)

- `DeviceID = bluetooth:004C:...` (spoofing Apple's VendorID): it changes how the Zero
  identifies itself to everything, the BLE HID keyboard included.
- `ControllerMode = bredr`: kills BLE (above).
- Powering the adapter on at startup by ourselves (`AutoEnable` stays stock, the user's
  rfkill switch decides; `cp0-bt-sco` never ups the radio).
- An always-on BLE advertisement monitor for AirPods: a permanent software scan on this
  chip that merges with our scanners' filters and changes what they see.
- Requesting, storing or logging the AirPods' IRK or encryption keys.
- Apple's hijack / smart-routing / "media information" packets: they tell the user's
  Apple devices the Zero's MAC.

## Follow-ups (not built)

- **AACP daemon** on BR/EDR L2CAP PSM `0x1001` (above): per-bud and case battery, ear
  detection, pause when the iPhone takes the AirPods (lost ownership), noise mode.
  Handshake, then the `0x4D` feature flags, then `0x0F` subscribe (send it again after
  2 s). Spot AirPods by the AAP UUID `74ec2172-0bad-4d01-8f77-997b2be0722a`.
  **Licence rule:** reimplement the protocol facts from scratch; never copy LibrePods
  code (`aacp.rs` and the rest are GPL-3.0). Permissive references: podctl (MIT or
  Apache-2.0), MousePods (Apache-2.0, keep its NOTICE).
- Pause on *any* output going away (a USB headset or the jack too), from PipeWire's
  default sink rather than BlueZ, and resume what we paused if it comes back within
  30 s. 0040 only pauses when the Bluetooth device was the output.
- Pre-opening the mic: the agent drops the leading silence of a Bluetooth take (the
  ~0.5 s profile switch plus SCO start) instead.

## Regression check (2026-12-26)

Before = 14:21-14:40 (installed 0039 stack, stock bluetoothd). After = this change
installed, headphones off, shell deb installed but not yet live (the shell part
changes nothing in these numbers). No device was paired and nothing played.

| Check | Before | After |
|---|---|---|
| `btmgmt info` current settings | powered ssp br/edr le secure-conn privacy | same (no connectable, bondable, discoverable) |
| `bluetoothctl show` UUIDs | 12: 1800 1801 180a 1200 110a 110b 110c 110e 111e 111f **112d** + BLE MIDI 03b80e5a | headphones off: 6: 1800 1801 180a 1200 110c 110e. On: + 110a 111f (8). No 112d, no MIDI, no 110b/111e |
| bluetoothd | `bluetoothd` | `bluetoothd -P sap,health` |
| 7 s BLE scan, NEW/CHG events (two runs) | 420, 464 | 441, 437 |
| badbt selftest | 37/37 | 37/37 |
| blewatch selftest | 17/17 | 17/17 |
| Keyboard GATT registration (HID/DIS/Battery app, register + unregister, no advert) | registered, 1812 listed | registered, 1812 listed |
| adapter at the end | not discoverable, not pairable, alias "BT Device" | same |
| page scan with a bonded headset (a fake bonded audio device, removed after) | PSCAN (connectable for it) | off: no PSCAN, Blocked, untrusted; on: PSCAN back; bluetoothd restart: boot unit takes it off again |
| SCO routing, Bluetooth off at boot | adapter powered up briefly to set it | stays DOWN, "deferred"; set on unblock (`hci`) |

The GATT check is a scratch script that builds badbt's HID-over-GATT app (the same
services Keyboard registers) and calls `GattManager1.RegisterApplication`, then
unregisters; it touches no advert, pairable state or alias.

Note: at 14:44 the adapter was found `Pairable: yes` with `PairableTimeout 0` while a
Settings window was open on the device; Settings always sets a 180 s timeout, so it
came from elsewhere (badbt's `blehid` and `bluetoothctl pairable on` set no timeout).
It was set back to no. Worth an `opsec` check if it shows again.

## Also not done

- **AAC**: Debian's PipeWire is built without fdk-aac. SBC it is.
- **Automatic headset mic for every app**: deliberate (see 3). To make it the default
  anyway: `wpctl clear-default` as the user.

## Checks

    sudo bash system/bluetooth/install.sh --status
    sudo cp0-bt-headphones status             # on|off, from the shell's key
    hciconfig hci0                            # no PSCAN with headphones off and no other bonded classic device
    bluetoothctl show                         # Powered: yes, Roles: central + peripheral
    timeout 10 bluetoothctl --timeout 7 scan le | grep -c 'NEW\|CHG'   # BLE still sees ads
    sudo journalctl -b -u bluetooth | grep 'Endpoint registered'        # only PipeWire's (/MediaEndpoint/...)
    wpctl status                              # the headset as a sink once connected
