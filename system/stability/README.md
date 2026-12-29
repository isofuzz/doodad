# CardputerZero stability: no hangs, and a hang always recovers

`install.sh` (idempotent, run as root, reboot once after the first run):

    sudo bash system/stability/install.sh      # on the device, from a clone of this repo

## Why: a real hang on a stock image

A maintainer's device froze for minutes: screen stuck, no SSH, the power switch seemed
to do nothing. The logs (`/var/log/cp0-powerlog.log`, `cp0-netlog.log`, from
`system/network/cp0-blackbox.sh`) showed:

- Power was fine (4.17 V, charging, `throttled=0x0`). Not a brownout.
- The recorders slowed to multi-second gaps: the system was starving. A `hashcat -b`
  benchmark (4 cores plus PoCL compiling OpenCL kernels with LLVM in-process) and several
  SSH sessions ran a ~414 MB device out of memory.
- Instead of an OOM kill, the kernel paged into 207 MB of zram and a **4 GB swap file on
  the SD card** (`/var/swap.raspyjack`, left by the RaspyJack installer). Paging to the
  same SD that holds the root filesystem stalls every process, so the screen, SSH and
  the loggers froze.
- Nothing could step in: no early OOM killer, the journal was off (`Storage=none`),
  memory cgroups were disabled by the firmware, and the hardware watchdog was off
  (`RuntimeWatchdogUSec=0`).

Everything below fixes one of those.

## What `install.sh` changes

| What | Where | Why |
|---|---|---|
| SD swap off (file left) | `/etc/fstab` (backup `fstab.bak-cp0-stability`) | fail fast into an OOM kill, not minutes of SD paging; spares the card |
| `kernel.panic=10`, `panic_on_oops=1`, `vm.swappiness=150` | `/etc/sysctl.d/60-cp0-stability.conf` | a panic reboots by itself; compress idle RAM into zram before evicting program code |
| Hardware watchdog 15 s | `/etc/systemd/system.conf.d/60-cp0-watchdog.conf` | kernel/PID 1 lockup → SoC resets itself (bcm2835-wdt max is 15 s) |
| `cgroup_enable=memory` | `/boot/firmware/cmdline.txt` (backup `.bak-cp0-stability`) | the Pi firmware adds `cgroup_disable=memory`, which silently voids every `MemoryMax=` |
| SSH session cap 200M high / 260M max / 64M swap | `/etc/systemd/system/session-.scope.d/60-cp0-memory.conf` | one SSH session running a heavy tool dies in its own cgroup |
| earlyoom | package + `/etc/default/earlyoom` | kills the biggest process at 8% RAM + 40% zram left; never gh0st, sshd, tailscaled, NM, the recorders; heavy tools (hashcat, john, nmap, tshark, compilers, ...) first |
| OOMScoreAdjust -800 / -900 | drop-ins for tailscaled, NetworkManager, wpa_supplicant / cp0-powerlog, cp0-netlog | the kernel OOM killer spares the way in and the evidence |
| `cp0-healthlog` | `/usr/local/sbin`, `cp0-healthlog.service` → `/var/log/cp0-healthlog.log` | every 5 s: MemAvailable, swap, PSI mem/io/cpu, load, temp, SSH count. fsync every 30 s when calm, every line + top-5 RSS when under pressure (`HOT`) |
| `cp0-kmsglog` | `/usr/local/sbin`, `cp0-kmsglog.service` → `/var/log/cp0-kmsglog.log` | kernel warn+ (OOM kills, hung tasks, mmc errors, USB resets), fsync'd per line |
| Persistent journal, 16M, 7 days | `/etc/systemd/journald.conf.d/zz-gh0st-logging.conf` (Gh0st's own Settings > Privacy > Logs file, its "persistent" level) + `60-cp0-journal.conf` (rate limits, sync 2 min, info+) | `journalctl -b -1` works after a reset. Settings > Privacy > Logs can switch it back off |

## After the next hang: what to read

    tail -40 /var/log/cp0-healthlog.log; tail -40 /var/log/cp0-kmsglog.log; journalctl -b -1 -p warning | tail -50

- `healthlog` lines going `HOT` with `avail` near 0 and `psi mem f=` high → memory; the
  `top=[...]` list names the culprit.
- `kmsglog` `hung_task` / `mmc0` errors → SD/driver. `Out of memory: Killed process` →
  the kernel OOM killer fired (earlyoom kills are in `journalctl -u earlyoom`).
- Healthlog fine to the end and powerlog showing a voltage dip or `thr=0x5xxxx` →
  power (see `system/network/README.md`, the Alfa brownout notes).
- A `=== boot` marker with no shutdown in between = hard reset (watchdog, panic or power).

## How a hang recovers now

1. Memory runaway: earlyoom kills the culprit within seconds (or the per-session cgroup
   cap kills it first if it came in over SSH). No SD swap, so no long thrash.
2. Kernel panic/oops: reboots after 10 s.
3. Kernel or PID 1 lockup: the hardware watchdog resets the SoC after 15 s.
4. By hand: **the power switch always works, it is just slow.** `gh0st-power` raises the
   IO expander's OFF_TIME to 65.5 s at the flip so an orderly shutdown can finish, and
   the chip cuts power on its own once that runs out, whatever Linux is doing. So:
   slide it off and **leave it off for about 70 s**. Flipping it back on during that
   window cancels the cut, which is what makes it feel like it does nothing. (Healthy
   shutdowns cut in ~3-4 s.)

## Rules for scripts, agents and apps (the cause was workflow, not hardware)

- The Zero has 414 MB. Don't run benchmarks or builds on it (`hashcat -b`, `cargo`,
  `pip install` of native wheels, `nmap -A` sweeps) and don't fan out many SSH sessions
  at once. Read-only probes (`command -v`, `--help`, `ls`) are fine.
- Anything heavy started by an app should run in a capped scope:
  `systemd-run --user --scope -p MemoryHigh=160M -p MemoryMax=220M -p MemorySwapMax=32M nice -n 10 <cmd>`
  (works only with memory cgroups on, step 4).

## Undo

`/etc/fstab.bak-cp0-stability`, `/boot/firmware/cmdline.txt.bak-cp0-stability`; delete
the files in the table above; `apt remove earlyoom`; `systemctl disable --now
cp0-healthlog cp0-kmsglog`. `install.sh` turns the SD swap off but leaves the file; delete
`/var/swap.raspyjack` yourself if you don't use RaspyJack (re-running its installer
re-creates it and its fstab line).

Writes to the card: healthlog ~20 KB/h of data with an fsync every 30 s; kmsglog only
on kernel warnings; journal capped at 16M. (`cp0-powerlog` fsyncs every 0.5 s, the
heaviest writer on the card; worth slowing down once the Alfa brownout question is
settled.)
