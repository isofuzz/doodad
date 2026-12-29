# doodad design language & hotkey spec (the contract)

One look, one feel, one keymap across the doodad shell and every cp0 app. Build to this; a
design pass checks new apps against it. Inspiration: instrument panels and SIGINT readouts
(bordered data fields, tiny labels, RF waterfalls). **Rule #1: it must make sense first. Cool second.**
Flipper-intuitive, feature-parity with the OSS alternatives, legible on a tiny mono screen.

## 1. Palette — pure black & white only
`cp0.WHITE / BLACK / DIM / MID`. No colour, ever (the panel is 1-bit-ish). Convey state with
weight/fills/borders, not hue. Selection = reverse/`REV` or a filled bar, never colour.

## 2. Canvas & grammar
Two app kinds; same skeleton (title · divider · body · hint):

**GUI apps (`main.py`, 320×170, cp0 SDK):**
- `app.title("name", right="status")` — name left, 1–2 word status right (e.g. `ready`, `6ms`, `0 unsynced`).
- Divider line under the title.
- Body: **bordered panels with tiny labelled fields** (instrument-panel look). Dense is fine if
  legible. Right-align numbers. Reuse `cp0widgets` (bars, panels, lists, spectrum) — don't re-draw.
- `app.hint("keys …")` pinned at the bottom: the live cheat-sheet of what keys do.
- Always run headless-clean: `cp0-preview` must show **0 lint warnings** (nothing off-screen/overlapping).

**Terminal apps (`cp0-<name>`, ~40×9, line-based):**
- Clear, then **print top-down**; never fixed-height buffers or absolute cursor addressing
  (the shell's terminal is ~9 rows — a fixed layout `IndexError`s or overflows to a blank
  screen). Cap lines to `cols-1`. `pi` and `cp0-notes`
  are the reference pattern. Multi-line entry = cooked `input()` loop with a sentinel, not an arrow editor.

## 3. Hotkeys — identical everywhere (muscle memory)
| Key | Action | Notes |
|---|---|---|
| ↑ ↓ ← → | move / navigate | arrows are Fn+F/Z/X/C on the hw keyboard; SDK abstracts |
| `enter` | select / OK / confirm | |
| `esc` | **back** one level; quit at the top | `app.esc_quits=True` only on a leaf screen |
| `?` | help / cheat-sheet overlay | every app has one |
| `q` | quit (terminal apps / where esc is "back") | |
| `space` | primary toggle (play/pause, capture, start/stop) | |
| digits `1–9` | jump to list item / mode | matches the store's 4–8 convention |
| `del`/`bs` | delete / back | |
Single-key actions beat chords. Shortcut letters shown in the hint bar. Don't rebind these per-app.

## 4. Naming
Lowercase, **≤10 chars**, clear over clever. Two words only if a prefix adds real meaning
(`lora chat`, `lora 1-1`). On-device label = the drawer entry. (The M5 store style is `<Thing> Zero`
/ `Card*` — context only; our on-device labels stay short & plain.)

## 5. Shared modules (build once, reuse)
Put reusable UI in **`sdk/python/cp0widgets.py`** (in cp0-apps); apps import, never fork:
- `spectrum`/`waterfall` — the RF scrolling display (sdr, subghz, jacker all use it). Mono:
  intensity → dither density (`░▒▓█`) or a vertical scroll of signal rows. This is the signature visual.
- panel/box, labelled-field row, h-bar (cpu/ram style), scrolling list w/ reverse selection, status dot.
Non-UI logic stays in a UI-free module (`backend.py`/`tv.py`-style) so a `cp0-<name>` JSON CLI can reuse it.

## 6. House file layout per app (mirror existing apps)
`<name>/` in cp0-apps: `main.py` (GUI) · UI-free logic module · `cli.py` + `cp0-<name>` (JSON CLI, forced
`CP0_HEADLESS=1`+`CP0_REAL=1`) · `cp0app` (`name/label/kind/folder/terminal`) · `run`. FAKE/CP0_REAL
pattern so it serves safe sample data headless and real hardware on-device.

## 7. Verification (no guesswork)
- GUI: `tools/cp0-preview <name> "wait:1 down enter …"` → PNGs, **0 warnings**. Read the PNGs.
- Logic: a `selftest` subcommand with assertions (headless) + PTY tests for terminal flows.
- CLI: `cp0-<name> …` returns one JSON object; branch on exit code.
- On-device (optional, screen must be awake): `cp0-shot out.png`.

## 8. Build-agent checklist
Each app, before "done": follows §1–3, reuses `cp0widgets` (§5), matches feature parity with the
open-source alternatives, passes `cp0-preview` with 0 warnings + a selftest, ships the CLI + `cp0app`,
label ≤10 chars. Then a design pass diffs it against this spec.

## 9. The shell follows the same rules

The doodad shell (`shell/patches/`, mostly 0009) applies this language to the built-in
apps: JetBrains Mono, lowercase labels, reverse-video selection, square 1 px boxes, a
plain-text hint line and a quiet top bar. Upstream UI changes come in only restyled to it
(docs/UPSTREAM.md, the design rule).
