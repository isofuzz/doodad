#!/bin/sh
# The doodad home layout: folders in a grid, apps placed, old tools hidden.
# Config only, runs on the device as the user. No restart: the shell re-reads
# config.json and the pins whenever an app closes, so open and close any app to
# see it.
#
#   home-layout.sh          place apps that have no folder yet; keep the rest
#                           (moves, renames and pins made on the device stay)
#   home-layout.sh --reset  the whole layout below, over anything changed
#
#   homelab  camera    hardware
#   learn    net       radio
#   sounds   system    tools       (one page, 9 folders)
#
#   radio/   bluetooth  ir  lora  nfc  nrf  sdr  sub-ghz  wifi   (+ morse loose)
#
# homelab is pinned first, everything else in letter order. Anything that is
# literally a radio lives under radio, one subfolder per radio (needs the doodad
# shell's patch 0014: a folder may be a path, `radio/wifi`); detectors sit under
# their main radio.
#   homelab  apps for your own servers and house (Home Assistant, ntfy, media...);
#            the on-device agent (the pi app, shown as "agent") and notes first
#   camera   makes a picture          learn  wiki, hamexam, handbook
#   hardware what you plug in or wire up, plug-in sensors included
#   system   the Zero itself (configures or reports on the device)
#   tools    things you use for a job, map and compass included
#
# Edit the lists below to change the layout; they are plain data. Apps from
# cp0-apps also carry their own folder (cp0app `folder=`), which `cp0-app
# install` uses for anything this file doesn't list.
#
# Internals (gh0st 0.7.x):
#   folder  config.json gh0st.app.<file, non-alnum -> _>.folder
#   hide    config.json app_desktop_<file _-ized>_<fnv1a32 hex of file> = 0
#           (the unhashed app_desktop_<x> keys are stock APPLaunch's; gh0st ignores them)
#   order   ~/.local/state/gh0st/pinned leads each level in file order;
#           the rest follow gh0st.home_sort (name = alphabetical).
set -eu
python3 - "$@" <<'PY'
import glob, json, os, sys

RESET = "--reset" in sys.argv[1:]
HOME = os.path.expanduser("~")
CFG = HOME + "/.config/cardputerzero/config.json"
PINS = HOME + "/.local/state/gh0st/pinned"
CP0 = HOME + "/.config/cp0/folders"

# Top-level folders. homelab is pinned first; the rest follow home_sort=name,
# so this list's order after homelab is only for the summary line.
ORDER = ["homelab", "camera", "hardware", "learn", "net", "radio", "sounds", "system", "tools"]
PINNED_FOLDERS = ["homelab"]

# Folder (a path: "radio/wifi" is wifi inside radio) -> .desktop files
# (without ".desktop"). Missing files are fine: their key waits for the install.
FOLDERS = {
    "homelab": ["pi", "notes", "user-notes", "user-home", "user-pulse", "user-spend",
                "user-todo", "user-alerts", "tailscale", "user-tailscale",
                "user-jukebox", "user-tv", "user-arcade"],
    # Makes a picture.
    "camera":  ["user-camera", "camera", "user-microscope"],
    # What you plug in or wire up, USB and plug-in sensors included.
    "hardware": ["user-tigard", "user-logic", "user-flasher", "user-gear",
                 "user-usbsee", "user-badusb", "user-sensors", "user-geiger"],
    "learn":   ["user-wiki", "user-hamexam", "user-handbook"],
    "net":     ["user-scan", "user-sniff", "user-lookup", "user-mitm", "user-catch",
                "user-webscan", "user-lanwatch", "user-kali", "user-shell",
                "user-implant", "exploits"],
    "radio/bluetooth": ["user-btradar", "user-trackers", "user-blewatch", "user-skimmer",
                        "user-droneid", "user-drone", "user-badbt"],
    "radio/lora":    ["user-lora-chat", "user-meshtastic", "user-meshcore", "cap-lora-1262"],
    # 13.56 MHz NFC + the UHF RFID reader (different band, but close enough to share).
    "radio/nfc":     ["user-nfc", "user-uhf", "cap-cc1101-nfc"],
    # The IR remote and IR chat.
    "radio/ir":      ["user-ir", "user-ir-chat"],
    # Nordic 2.4 GHz chips: the nRF24 (MouseJack) and the nRF52840 dongle.
    "radio/nrf":     ["user-jacker", "user-nrf52840"],
    "radio":         ["user-morse"],
    "radio/sdr":     ["user-sdr", "user-cellwatch", "user-bugsweep"],
    "radio/sub-ghz": ["user-subghz", "user-subghz-chat", "cap-cc1101-subg-chat"],
    "radio/wifi":    ["user-recon", "user-radar", "user-wraith", "user-eviltwin",
                      "user-handshake", "user-apwatch", "user-pineap", "user-deauth",
                      "user-probe", "user-sentry", "user-wardrive", "user-findcam"],
    "sounds":  ["media", "mote", "user-mote", "piano", "user-piano",
                "user-recorder", "recorder", "tick", "user-tick", "user-sonify", "sonify"],
    # The Zero itself: configures it or reports on it.
    "system":  ["settings", "update", "store", "keyboard", "keyring",
                "user-opsec", "user-status"],
    # Things you use for a job.
    "tools":   ["user-calc", "user-convert", "user-qr", "user-pass", "user-recover",
                "text", "files", "terminal", "user-loot", "user-map", "user-compass", "user-weather",
                "compass"],
}
# Lead their folder; the rest A-Z. agent then notes lead homelab.
APP_PINS = ["pi", "notes", "user-notes"]
# Names on home (gh0st patch 0002: gh0st.app.<id>.name). pi is the on-device agent.
NAMES = {"pi": "agent"}
# Old cp0-menu tools a new app covers: lookup (dns whois trace myports),
# scan (hosts portscan), sniff (listen), wifi recon (monitor grab deauth).
# raspyjack: the broken RaspyJack launcher, replaced by the mitm app.
# kali: the raw `gh0st kali` shell entry, replaced by the kali launcher app
# (which points to the shell for power users).
HIDE = ["dns", "whois", "trace", "ports-here", "my-network", "port-scan", "listen",
        "wifi-mon", "wifi-handshake", "wifi-deauth", "raspyjack", "kali"]
DEFAULT = "tools"  # anything installed but not listed

def ident(f):
    return "".join(c if c.isalnum() else "_" for c in f)

def hide_key(f):
    h = 0x811C9DC5
    for b in f.encode():
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
    return "app_desktop_%s_%08x" % (ident(f), h)

c = json.load(open(CFG))
g = c.setdefault("gh0st", {})
app = g.setdefault("app", {})
g["home_sort"] = "name"
g["home_layout"] = "text"

placed = {}
for fld, names in FOLDERS.items():
    for n in names:
        placed[n + ".desktop"] = fld
installed = set()
for d in ("/usr/share/gh0st/applications", "/usr/share/APPLaunch/applications"):
    installed |= {os.path.basename(p) for p in glob.glob(d + "/*.desktop")}
for f in sorted(installed):
    if f not in placed and f[:-8] not in HIDE:
        placed[f] = DEFAULT
        print("unlisted, into %s: %s" % (DEFAULT, f))
for f, fld in placed.items():
    a = app.setdefault(ident(f), {})
    if RESET or not a.get("folder"):
        a["folder"] = fld
    if RESET or hide_key(f) not in c:
        c[hide_key(f)] = 1
for n, label in NAMES.items():
    a = app.setdefault(ident(n + ".desktop"), {})
    if RESET or not a.get("name"):
        a["name"] = label
for n in HIDE:
    # Always force hidden: an app may have been shown by an earlier run before
    # it was added to HIDE, so only writing when absent would leave it visible.
    c[hide_key(n + ".desktop")] = 0

tmp = CFG + ".tmp"
with open(tmp, "w") as fh:
    json.dump(c, fh, indent=2)
os.replace(tmp, CFG)

if RESET or not os.path.exists(PINS):
    pins = ["folder:" + f for f in PINNED_FOLDERS] + [n + ".desktop" for n in APP_PINS]
    os.makedirs(os.path.dirname(PINS), exist_ok=True)
    with open(PINS + ".tmp", "w") as fh:
        fh.write("\n".join(pins) + "\n")
    os.replace(PINS + ".tmp", PINS)

# cp0-app's own map (<app> <folder>), kept in step for user-<app>.desktop.
lines = ["%s %s\n" % (f[5:-8], app[ident(f)]["folder"]) for f in sorted(placed)
         if f.startswith("user-")]
os.makedirs(os.path.dirname(CP0), exist_ok=True)
with open(CP0 + ".tmp", "w") as fh:
    fh.writelines(lines)
os.replace(CP0 + ".tmp", CP0)

shown = sorted(f for f in installed if f[:-8] not in HIDE)
print(("reset: " if RESET else "filled gaps: ") + "placed %d installed apps in %d folders, hid %d" %
      (len(shown), len(ORDER), len([h for h in HIDE if h + ".desktop" in installed])))
print("open and close any app to reload home")
PY
