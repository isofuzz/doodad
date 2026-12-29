# CardputerZero network: phone-like Wi-Fi + drop diagnosis

## `cp0-net-fix.sh`
Makes the onboard Wi-Fi (brcmfmac, BCM43439) behave like a phone: rejoin the last
known network on its own and never give up. Idempotent; it never takes down a live
link itself. `sudo bash cp0-net-fix.sh` (log: `/var/log/cp0-net-fix.log`).

- `/etc/NetworkManager/conf.d/10-cp0-wifi-powersave-off.conf`: `wifi.powersave=2`
- every saved Wi-Fi profile: `autoconnect=yes`, `autoconnect-retries=0` (forever),
  `802-11-wireless.powersave=2`
- `cp0-net-watchdog.timer` (every 30s): pings the gateway (falls back to 1.1.1.1). If
  the link is dead it reconnects (`nmcli device connect`), then toggles the radio,
  then reloads `brcmfmac`. Only touches the onboard radio; the Alfa (mt76) is left alone.

## `cp0-blackbox.sh`
Two recorders: `cp0-netlog` (link state every 3s) and `cp0-powerlog` (battery
mV/mA, throttled bits, Alfa presence every 0.5s, fsync'd). Gh0st ships journald
with `Storage=none` (a privacy default, Settings > Privacy > Logs), so these logs
are the only history that survives a reset. `--remove` uninstalls them.

## What "Wi-Fi drops" on a CardputerZero often are
On the maintainer's device they weren't Wi-Fi drops. It was **hard-resetting**: uptime went back to 0,
and files written seconds earlier came back 0 bytes (ext4 `commit=60` loses unflushed
data on a power cut). The Wi-Fi config itself was fine (signal -17..-27 dBm,
power-save off). With the Alfa unplugged it ran 25+ min on battery with no reset (min
3.80 V, max 470 mA draw, `throttled=0x0`). Prime suspect: the **Alfa AWUS036ACM's
TX current spikes browning out the battery-boosted 5 V rail**. To confirm, plug it in
with `cp0-powerlog` running and read the lines before the next `=== boot` marker.
Mitigations: a powered USB hub, or the Zero on USB-C power while the Alfa is in;
passive scans / lower `txpower` for listen-only work.

Also: the DHCP address changes between joins. With `cp0-firewall` on, LAN ping/SSH
to it fail by design (it drops LAN inbound), so reach it over your tailnet. An `arp -an` entry answering on the LAN means Wi-Fi is up.
