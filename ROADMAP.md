# Roadmap

Roughly in order. Designs and reasoning for the OS features are in [docs/PLANS.md](docs/PLANS.md).

## Packaging

- **Rename the shell packages.** `gh0st`, `gh0st-term` and `gh0st-media` become
  `doodad-shell` (and friends) with `Provides`/`Replaces`/`Conflicts: gh0st...`, so a
  doodad build can never be mistaken for upstream's and apt sorts it out on its own.
  Today `shell/build.sh` keeps Gh0st's package names and only changes the version,
  maintainer and description.
- **Run `shell/build.sh debs` end to end** and fix what the first run turns up (the
  upstream pipeline it drives hasn't been run for this repo yet), then add CI that
  applies the patches and runs `cargo test --workspace` on every change.
- **Our own apt repo.** Publish the shell debs (and later the kernel set) so devices
  update from doodad instead of by hand. Upstream's `os/repo/publish.sh` and `apt.yml`
  are a working model (signed, `Valid-Until`, a daily re-sign).
- **Apps as .debs in the CardputerZero store.** cp0-apps packaged per app reaches
  people on stock M5 OS, Gh0st and other images without a reflash.

## A flashable image

- **`doodad.img.xz`** from upstream's own `os/build.sh image` pipeline with an
  `os/image/variants/doodad` hook: the doodad shell debs, the Quiet palette and text
  home as defaults, firewall, usbguard and stability on, cp0-apps and the SDK
  preinstalled, no passwordless sudo, a first-boot prompt for the user name, password
  and (optionally) Tailscale. Ship a GPL source pointer for the kernel modules it
  contains.
- Until then: install Gh0st, then `install.sh`.

## Security

- **doodad-lock on hardware**: run the setup on a real device, fix what breaks, then make
  it an `install.sh` step that does the whole flow (README in `system/doodad-lock/`).
- **Decide how upstream's root-access prompts and doodad-lock fit together**
  (docs/UPSTREAM.md, "later").
- **Gate the active-attack apps** in cp0-apps (deauth, evil twin, MITM, BadUSB, replay)
  behind an explicit opt-in.
- **External keyboards**: the guarded usbguard override and a second key reader
  (docs/PLANS.md, Keyboards).

## Shell

- `doodad-home`: manage the home screen from scripts and the on-device agent.
- Port upstream's no-128-app-limit change (`2bde0fc`) onto our folders-in-folders patch.
- Hide the update-channel row once devices stop using Gh0st's apt repo.

## Maintenance

- **Reconcile with the maintainer's private repo.** This public repo was generated from a
  private working repo that also holds one person's device profile. Next: an export
  script plus `tools/oss-scan.sh` that regenerates this repo from it, so fixes flow one
  way without hand copying, and personal settings stay in a private profile overlay
  (settings, extra apps, home layout) applied after `install.sh`.
- A `settings.example` here for the system-side keys, matching cp0-apps' one.
