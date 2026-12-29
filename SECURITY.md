# Security

## Reporting a vulnerability

Please report security problems privately, not in a public issue:

- Use GitHub's **private vulnerability reporting** on this repository (Security tab >
  "Report a vulnerability").

Include what's affected (a `system/` script, a shell patch, `install.sh`), the doodad
and Gh0st versions (`dpkg-query -W gh0st`), and how to reproduce it. We aim to reply
within a week and to fix or publish a mitigation within 90 days, sooner for anything
remotely exploitable. We'll credit you in the fix unless you'd rather we didn't.

## Scope

In scope: this repo's code and defaults: the installer, the firewall, usbguard policy,
stability and network scripts, doodad-lock, and the shell patches (lock screen, root
helper, Settings).

Out of scope here, report upstream instead:

- Gh0st OS code our patches don't touch: [therezor/CardPuterZeroOS](https://github.com/therezor/CardPuterZeroOS)
- the kernel, drivers and firmware: Raspberry Pi, M5Stack, Debian
- the apps: [cp0-apps](https://github.com/isofuzz/cp0-apps)

## Known limits

doodad-lock is experimental and not yet proven on hardware. A device without it relies
on stock sudo (password) and the user's own setup. [docs/MAINTAINING.md](docs/MAINTAINING.md),
section 7, lists the accepted limits.
