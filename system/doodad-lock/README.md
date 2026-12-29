# doodad-lock (experimental)

> **Status: built and unit-tested, not yet proven on hardware.** The daemon, the shell's
> lock screen, Settings and the root helper are all written and tested off the device
> (19 unit tests, 6 shell simulations, Settings tests). Nobody has run the full setup
> below on a real CardputerZero yet. Do it with a spare root shell open, and expect to
> need the card reader route under "If it breaks".

Unlock once and you're in. A long **passphrase** at the first unlock after a restart, a
**PIN** after that, sudo free while unlocked, and the folders that matter encrypted
(fscrypt, Adiantum). Design and reasons: [docs/PLANS.md](../../docs/PLANS.md), "Unlock,
sudo and encryption".

The code is the `doodad-lock` crate (patches 0023-0024 in `shell/patches/`), plus the
shell, Settings and root-helper changes in 0025-0028. Until `/usr/bin/doodad-lock` is
installed, the doodad shell behaves like stock (password unlock, stock sudo).

| File | What |
|---|---|
| `doodad-lock.service` | the root daemon, socket `/run/doodad/lock.sock`; copy it as it is (user from `/etc/doodad/lock.env`, else uid 1000) |
| `install.sh base` | fscryptctl, the binary, ext4 `encrypt`, ptrace limits, SSH keys out of `~/.ssh`, the daemon |
| `install.sh auth` | sudo through the daemon, any blanket `NOPASSWD` rule parked, no password hash in shadow |
| `install.sh undo-auth` | the way back to stock sudo (it asks you to set a password again) |
| `encrypt-dir.sh DIR...` / `--list` | moves folders into encryption; `--list` takes them from `folders` |
| `folders` | an example list of what to encrypt: secrets, personal files, app data (cp0-apps). Edit it for your device |
| `bin/` | staged binaries, not in git: `doodad-lock` and `fscryptctl` |

`install.sh` and `encrypt-dir.sh --list` work out the device user from `DOODAD_USER`,
else `sudo` (`SUDO_USER`), else the uid-1000 account, and stop with an error if there
is none.

## Setting it up (once, with the device in hand)

Every step that touches sudo keeps a way back open. Do it in this order.

1. **Back up** anything on the card you can't lose.
2. **Base.** Build `doodad-lock` (`shell/build.sh` builds it next to the debs, or
   `cargo build --release --target aarch64-unknown-linux-musl -p doodad-lock` in the
   patched tree) and copy it into `system/doodad-lock/bin/` on the device (or point
   `DOODAD_LOCK_BIN` at it). Debian 13 has no `fscryptctl` package: build it on the
   device and stage it next to it (or point `FSCRYPTCTL_BIN` at it):
   ```sh
   git clone -q https://github.com/google/fscryptctl ~/tmp/fscryptctl-src
   (cd ~/tmp/fscryptctl-src && git checkout -q v1.3.0 && make -s fscryptctl)
   cp ~/tmp/fscryptctl-src/fscryptctl system/doodad-lock/bin/
   sudo bash system/doodad-lock/install.sh base
   ```
   If the kernel has no Yama (the Raspberry Pi 6.18 kernel doesn't), the ptrace step
   only warns.
   Nothing about sudo or the lock screen changes yet. `base` needs an SSH key in
   `~/.ssh/authorized_keys`, and stops if there is none. It copies that list to
   `/etc/ssh/authorized_keys/<user>` (root-owned) so SSH keeps working when `~/.ssh` is
   encrypted, then removes the `~/.ssh` copy: there is one list, so revoking a key is one
   edit. Add later keys to `/etc/ssh/authorized_keys/<user>` (as root).
3. **Pick the passphrase.** Five or more random words, saved in your password manager
   first.
   - On the device: **Settings > System > Password**, current password, then the
     passphrase twice. This re-wraps the keyring to it.
   - Then give the same passphrase to the daemon: `sudo doodad-lock init` (it reads
     the passphrase from stdin, ended by Enter; secrets never go in argv).
   - Check it took: `doodad-lock check-secret && echo same` (reads it from stdin).
4. **The doodad shell.** Install the shell debs built from these patches
   (`shell/README.md`) and restart the shell with the device in hand. The lock now says
   `passphrase`. Unlock with it.
5. **PIN.** Settings > System > **PIN**: passphrase, then the PIN twice (4 to 10
   characters).
6. **sudo.** Open a spare root shell first and leave it open (`sudo -s` in a second
   SSH session). With the device unlocked:
   `sudo bash system/doodad-lock/install.sh auth`. Then test:
   - unlocked: `sudo -n true` works
   - lock the device: over SSH `sudo -n true` fails; `sudo -S true` with the PIN on
     stdin works
   - a running capture app keeps working after the lock

   Anything wrong: in the spare root shell, `bash system/doodad-lock/install.sh undo-auth`.
7. **Encrypt the folders.** Stop anything that writes into them first. Check `folders`
   against the device (`du -sh ~/* ~/.config/* ~/.local/share/* | sort -h`,
   `ls ~/apps/*/data`) and edit it, then:
   ```sh
   sudo bash system/doodad-lock/encrypt-dir.sh --list
   ```
   or name folders yourself (`encrypt-dir.sh ~/.ssh ~/.config/cp0 ~/Pictures`).
   Folders in the list that don't exist are skipped.
   Then **rotate every token** that lived in them: the old plain copies can linger in
   the card's flash.
8. **Reboot and check:** the lock asks for the passphrase; before you type it, SSH and
   Tailscale work and `ls ~/Pictures` shows scrambled names; after it, everything's
   back. Settings > System > Encryption says the folder count.

## Day to day

- After a restart: the passphrase. Otherwise the PIN. 5 wrong PINs → the passphrase.
- Over SSH while locked: `sudo -S CMD` with the PIN on stdin (pipe it from a password
  prompt on your computer; don't put it in shell history).
- After a remote reboot, open the folders over SSH: `doodad-lock check-secret` with the
  passphrase on stdin.
- Change either in Settings > System.

## Agents

Agents (an AI on your computer over SSH, a script on a server, the on-device agent)
get root on these terms:

- **Unlocked:** sudo is free, as always.
- **An app you started while unlocked** keeps sudo after the lock, and so do its child
  processes. Open the agent app, let the screen lock, and it keeps working.
- **Anything else while locked:** open an **agent window**. The PIN (or passphrase)
  once makes sudo free for every process of the user for up to 4 hours. On the
  device: Settings > System > **Agent window** (Enter, then the PIN; Enter again shuts
  it), with the length in **Agent window length**. From a computer:
  ```sh
  ssh HOST 'doodad-lock window 60'     # PIN on stdin; minutes, 1 to 240
  ssh HOST 'doodad-lock window off'    # shut it early
  ssh HOST 'doodad-lock status'        # ... window=SECONDS left
  ```
  The lock screen says `agents have sudo · N min` while the window is open. A reboot
  or a daemon restart shuts it. While it's open, anything running as you can be root,
  so keep it as short as the job.
- **Narrow rules:** a `NOPASSWD` sudoers line for one root-owned command (never a
  script interpreter, never `SETENV`) works without the PIN. Use it for jobs that run
  on their own, like a backup collector.

## If it breaks

- **Daemon down** (`systemctl status doodad-lock`): the lock screen refuses everything
  and says the lock service isn't answering. SSH still works (keys, not passwords).
  `sudo` needs the daemon too, so use the spare root shell or the card route below.
- **No root, only a Mac or Windows machine**: the boot partition is FAT, so any
  computer can write it. Put a script on it (say `fix.sh`, it runs as root, ends with
  `sed -i 's| systemd.run.*||g' /boot/firmware/cmdline.txt` and `rm` of itself) and
  append to the single line in `cmdline.txt`:
  `systemd.run=/boot/firmware/fix.sh systemd.run_success_action=reboot systemd.unit=kernel-command-line.target`.
  The next boot runs it, cleans up and reboots normally. This is the Raspberry Pi
  Imager first-boot trick.
- **No root at all**: put the card in a Linux machine and, on its root partition,
  restore `etc/pam.d/sudo.pre-doodad` over `etc/pam.d/sudo`, delete
  `etc/sudoers.d/doodad`, and set a password hash for your user in `etc/shadow`
  (or add a temporary `NOPASSWD` rule in `etc/sudoers.d/`, mode 0440, and remove it
  once you're back in).
- **Forgot the passphrase**: the encrypted folders are gone. Keep copies of what's in
  them off the card. Remove `/var/lib/doodad/lock/*` as root and run
  `doodad-lock init` again.
- **Lost the device**: remove it from your tailnet, rotate every token it held, and
  revoke its SSH and deploy keys wherever they're authorized.
