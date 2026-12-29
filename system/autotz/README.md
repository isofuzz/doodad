# cp0-autotz: the Zero sets its own timezone

    sudo bash system/autotz/install.sh      # on the device, from a clone of this repo

Idempotent. Check it with `sudo cp0-autotz --status`; changes show up in
`journalctl -u cp0-autotz -u cp0-autotz-gps`.

## Sources, in order

1. **GPS** (only when `gpsd.service` is already running, e.g. the LoRa-1262 cap's GPS,
   see `system/peripherals/gps/`). A 2D/3D fix is turned into a zone offline with
   [tzfpy](https://pypi.org/project/tzfpy/) (prebuilt aarch64 wheel in
   `/opt/cp0-autotz/lib`, 4.4 MB). One GPS answer is enough, and for 6 h after it an
   IP answer can't override it (phone-hotspot and carrier IPs often geolocate to the
   wrong state). At sea you get `Etc/GMT±N`, which is the right offset.
2. **IP lookup**, when online and there's no fix: `https://ipinfo.io/timezone`
   (fallback `https://ipapi.co/timezone/`). Both are no-account services that return just
   the zone name; the request carries no identifiers (generic `curl/8` user agent, no
   cookies, nothing in the URL). A new zone has to come back twice: the first answer
   schedules a confirm run 15 min later (`cp0-autotz-confirm.timer`, transient).
   Skipped when the default route goes through a tunnel (Tailscale exit node, WireGuard,
   tun/ppp), because then the answer would be the tunnel's location.
3. Otherwise the timezone is left alone.

Only a changed zone calls `timedatectl set-timezone` (one write to `/etc/localtime`),
and each change is one journal line.

## Triggers

- `cp0-autotz.timer`: 3 min after boot, then every 4 h (±10 min).
- NetworkManager dispatcher `90-cp0-autotz`: a real uplink comes `up` or connectivity
  turns FULL (lo, tailscale, wg, tun, docker ignored). IP lookups are rate-limited to one
  per 10 min, so event bursts cost nothing.
- `cp0-autotz-gps.service` is `WantedBy=gpsd.service`: whenever gpsd starts, it holds one
  socket to gpsd for up to 15 min, sets the zone from the first fix, and exits.

## Footprint

Nothing stays resident except the GPS watcher, and only while gpsd runs (plain Python
on one socket, ~10 MB; tzfpy is imported only once a fix arrives). Measured on the
Zero: IP pass 12.7 MB peak, ~1 s CPU; GPS pass 35 MB peak for ~0.9 s. Units run with
`Nice=10`, idle I/O, `MemoryMax=80M`.

## Settings and privacy

In `~/.config/cp0/settings`:

    AUTOTZ=off              # turn it off (e.g. you want a zone set by hand to stick)
    AUTOTZ_SOURCES=gps      # GPS only, never ask the network; or ip, or gps,ip (default)

- Coordinates are never written anywhere or logged. The state file
  (`/var/lib/cp0-autotz/state.json`) holds only zone names and timestamps.
- The IP source tells ipinfo.io (or ipapi.co) the Zero's public IP, a few times a day
  at most. That's inherent to an IP lookup. Use `AUTOTZ_SOURCES=gps` to avoid it.

## Apps pick it up on next launch

Programs read the zone when they start. A running app (the agent app's
`X-Voice-Time` offset, clocks in other apps) keeps the old zone until it's relaunched;
the Gh0st launcher clock may need `systemctl restart gh0st` or a reboot.

## Testing without moving or touching the clock

    sudo AUTOTZ_STATE=/run/autotz-test.json AUTOTZ_TEST_FIX=40.75,-73.98 cp0-autotz -n
    #  would set timezone America/Los_Angeles -> America/New_York (source: gps)
    sudo AUTOTZ_STATE=/run/autotz-test.json AUTOTZ_SOURCES=ip AUTOTZ_TEST_IP=America/Denver cp0-autotz -n   # twice

`-n` never changes the zone; with `AUTOTZ_STATE` set it keeps a scratch state so the
two-answer debounce can be exercised. Delete the scratch file afterwards.
