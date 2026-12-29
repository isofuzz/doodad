#!/usr/bin/env python3
"""Free GPIO22 in the CardputerZero v5 board overlay: num-cs 3 -> 2.

Reads the decompiled overlay (dtc -I dtb -O dts) on stdin, writes the patched
source on stdout. It removes the third SPI0 chip-select (the "gpio-spi-cs"
forwarder that holds GPIO22) and every reference to it. Each edit must match
exactly once; if M5 changes the overlay, this stops instead of guessing.
"""
import re
import sys

src = sys.stdin.read()

EDITS = [
    ("num-cs 3 -> 2", r"num-cs = <0x03>;", "num-cs = <0x02>;"),
    ("drop CS2 from cs-gpios", r", <&gpiospi>, <0x00 0x01>;", ";"),
    ("drop the gpio-spi-cs forwarder node",
     r"\n\tfragment@\d+ \{\n\t\ttarget-path = \"/\";\n\n\t\t__overlay__ \{\n\n"
     r"\t\t\tgpiospi: gpio-spi-cs \{.*?\n\t\t\t\};\n\t\t\};\n\t\};\n", "\n"),
    ("drop its symbol", r"\n\t\tgpiospi = \"[^\"]*\";", ""),
    ("drop its gpio fixup", r", \"/fragment@\d+/__overlay__/gpio-spi-cs:backing-gpios:0\"", ""),
    ("drop its local fixup", r"\n\t\t\t\tcs-gpios = <0x18>;\n", "\n"),
]

for name, pattern, repl in EDITS:
    src, n = re.subn(pattern, repl, src, flags=re.S)
    if n != 1:
        sys.exit(f"patch-overlay: '{name}' matched {n} times (expected 1); overlay changed, not touching it")

sys.stdout.write(src)
