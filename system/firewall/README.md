# Host firewall

A minimal host firewall for the CardputerZero: **only the Tailscale mesh and
loopback may open new inbound connections.** New inbound from the LAN (or any
physical interface) is dropped, so a service that binds `0.0.0.0` is not
reachable from the LAN unless it's explicitly allowed here. Established/related
replies, the DHCP client, and ICMP stay allowed so outbound traffic and
networking keep working.

Rationale: a pocket device joins café, hotel and conference Wi-Fi. Anything
listening on all interfaces (a pentest tool's web UI, a debug server, SSH with a
weak setting) would otherwise be reachable by everyone on that network. This
closes it by default. SSH and any service stay reachable **over your tailnet**;
the device's own keyboard is the physical backstop if the mesh is ever down.

**Before you turn it on:** set up Tailscale (or your own Headscale) and check you
can SSH in over it. With the firewall on and no tailnet, SSH from the LAN stops
working (the keyboard and screen still do). `./install.sh firewall` checks for a
running `tailscaled` and asks before going ahead without one.

## Files
- `cp0-firewall.sh` → `/usr/local/sbin/cp0-firewall.sh`: idempotent; appends the
  allow rules + a final `ctstate NEW -j DROP` catch-all to the `INPUT` chain.
  Tailscale's `ts-input` chain is jumped first and ACCEPTs `tailscale0`, so the
  mesh is unaffected by the catch-all. UDP 41641 (Tailscale's WireGuard port) is
  opened so peers on the same LAN get a direct path instead of a relay.
- `cp0-firewall.service` → `/etc/systemd/system/`: oneshot, `After=tailscaled`,
  re-applies on boot. `systemctl enable --now cp0-firewall`.

## Apply by hand (safe, with auto-revert)
```sh
sudo install -m755 cp0-firewall.sh /usr/local/sbin/cp0-firewall.sh
sudo iptables-save | sudo tee /etc/cp0-fw-before.rules >/dev/null
# 180s auto-revert in case a rule is wrong (cancel once connectivity confirmed):
sudo systemd-run --on-active=180 --unit=cp0-fw-revert \
  /bin/sh -c 'iptables-restore < /etc/cp0-fw-before.rules'
sudo /usr/local/sbin/cp0-firewall.sh
# verify from another machine: SSH over the tailnet works, `nc -z <lan-ip> 22` is blocked
sudo systemctl stop cp0-fw-revert.timer          # cancel the revert
sudo install -m644 cp0-firewall.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable cp0-firewall.service
```

To open a port to the LAN on purpose, add an `iptables -I INPUT ... -j ACCEPT`
line to `cp0-firewall.sh` above the catch-all. To turn it off:
`sudo systemctl disable --now cp0-firewall` and reboot (or `iptables -F INPUT`).

## Related: pentest services that listen on everything
Some CardputerZero images ship RaspyJack, whose web UI is an **unauthenticated root
web UI** (`web_server.py` on `:8080`, a WebSocket `device_server.py` on `:8765`, and a
Caddy on `:443` fronting them) listening on all interfaces. If you have it, disable it
unless you need it: `sudo systemctl disable --now raspyjack-webui raspyjack-device caddy
raspyjack-caddy-autoconfig raspyjack-provision`.
