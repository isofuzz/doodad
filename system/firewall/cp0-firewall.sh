#!/bin/sh
# cp0 host firewall: only the mesh (tailscale0) and loopback may OPEN new
# inbound connections. New inbound from the LAN / any physical interface is
# dropped, so a service that binds 0.0.0.0 is not reachable from the LAN unless
# it's explicitly opened here. Established/related replies, DHCP client, and
# ICMP stay allowed so outbound traffic and basic networking keep working.
#
# Tailscale's own ts-input chain is jumped first from INPUT and ACCEPTs
# tailscale0, so the mesh -- and SSH over it -- is unaffected by the catch-all
# drop below. ts-input does NOT accept tailscaled's WireGuard UDP port, though,
# so we open 41641 ourselves: without it a peer on the same LAN can only reach
# us if *we* happen to punch first, and otherwise falls back to a DERP relay.
# Matters for bulk transfers to a machine on the same LAN.
# WireGuard silently drops anything not from a known peer key, so this exposes
# nothing new.
# Idempotent: safe to re-run / on boot.
set -e
add() { iptables -C "$@" 2>/dev/null || iptables -A "$@"; }

add INPUT -i lo -j ACCEPT
add INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
add INPUT -p udp --sport 67 --dport 68 -j ACCEPT      # DHCP client
add INPUT -p icmp -j ACCEPT                            # ping/path MTU
# tailscale direct paths (WireGuard); insert before the DROP if it's already there
iptables -C INPUT -p udp --dport 41641 -j ACCEPT 2>/dev/null || {
  n=$(iptables -L INPUT --line-numbers -n | awk '/DROP .*ctstate NEW/{print $1; exit}')
  if [ -n "$n" ]; then iptables -I INPUT "$n" -p udp --dport 41641 -j ACCEPT
  else iptables -A INPUT -p udp --dport 41641 -j ACCEPT; fi
}
# Catch-all: drop any remaining NEW inbound. Mesh traffic was already ACCEPTed
# upstream by ts-input, so this only affects LAN/physical interfaces.
add INPUT -m conntrack --ctstate NEW -j DROP
