# Hacking apps — the Flipper-easy, teach-while-you-do pattern

The offensive and recon side of the cp0 apps (in the cp0-apps repo). Kali gives the *tools*; these apps give
them a **Flipper-Zero-easy face**: purpose-built, no typing to start, and they
**teach you what's happening** while they do it. Typing is always available (the
Kali terminal) and the on-device agent can drive or explain — but the app is the
fast path. Ethical/authorized use assumed (your own network, a lab, a client with
scope); the copy reinforces it.

## The seven principles (every hacking app follows these)

1. **One primary action per screen.** The thing you came to do is `space`/`enter`.
   No command to type to begin — pick a target with the arrows, hit the button.
2. **Plain-language live status, not tool spew.** "Scanning the network…" →
   "7 devices found." The raw tool output is a *toggle*, never the main view.
3. **Teach as you go.** A persistent one-liner frames what's happening; `?` opens a
   short, plain explanation — what the tool does, the concept behind it, and what
   the result *means* ("open ports are services on that device you could reach").
   Minimalist: a few sentences, house voice, no jargon dump.
4. **Right visual for the job — minimalist.** Give each app the view it actually
   needs: a list for hosts, a signal meter for APs, a sparkline for rates, the shared
   RF `Waterfall` (`cp0widgets`) **only** for real spectrum / over-the-air views — never
   bolted on for looks. Pure B/W house palette, title/divider/body/hint grammar. It
   should look like an instrument, not a console.
5. **Results are actionable.** Select a result → detail → the obvious next step
   (a host → its open ports → "scan ports"; an AP → "capture handshake").
6. **Escape hatches for power users.** A key toggles the raw tool log; a key drops to
   the Kali terminal (`gh0st kali`) to type freely; the agent can take over. The easy
   path never traps you.
7. **Safe by construction.** Each app runs its tool through the SDK's `net_tool` job
   (`Cx::net_tool`): `CAP_NET_RAW` + `CAP_NET_ADMIN` only, **no root**, declared with
   `X-Gh0st-Permissions=nettools` in the `.desktop` (you grant it once in
   Settings > Apps). FAKE sample data renders headless for design + `selftest`; real
   capture only on the device. See Gh0st OS's `docs/kali.md` (Network tools) and the
   design contract [design-language.md](design-language.md).

## v1 lineup (each wraps an approved nettool from Gh0st OS's `docs/kali.md`)

| app | drawer | wraps | one-button flow | teaches |
|---|---|---|---|---|
| **scan** | net | `arp-scan` + `nmap` | space → scan subnet → host list (`ip · vendor · N open`) → select → ports+services | LAN, hosts, ports, services |
| **wifi recon** | wifi | `iw` + `airodump-ng` + `hcxdumptool` | APs as `ssid · ▂▄▆ signal · ch · enc · clients` + band waterfall; space on an AP → capture WPA handshake | APs, channels, encryption, the handshake |
| **sniff** | net | `tcpdump` / `tshark` | space → live top talkers + protocols as a minimal list/meter | packets, protocols, who talks to whom |
| **arp** | net | `arp-scan` | space → "who's on my network" (fast, no port scan) | the simplest device census (may fold into scan) |

Later / more advanced (careful, root-at-terminal): `bettercap` MITM toggle, Kismet-style
survey, responder. These stay power-user / terminal-first until their UX is proven.

## App skeleton (reuse, don't re-roll)

Same shape as every cp0 app: `main.py` (GUI, title/divider/body/hint), `<tool>.py`
(UI-free wrapper with the FAKE/CP0_REAL split — serves sample results headless, runs
the real `net_tool` job on device), `cli.py` + `cp0-<name>` (headless JSON + `selftest`),
`cp0app` (folder + `terminal=false`), `run`. Verify with `tools/cp0-preview` (0 warnings)
and `selftest` before deploy. Shared visuals from `cp0widgets` (meter, list, `Waterfall`).

## Build order

Build **`scan`** first as the pattern-setter — it exercises the whole pattern (target
pick → action → plain-language result → drill-in → teach → raw-log toggle → escape to
terminal) with the simplest tool. Once its feel is right and verified, the rest follow
the same mold.
