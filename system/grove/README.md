# Grove port: how it's wired, why a Unit can freeze the Zero, and the fix

## The wiring (schematic C154 CardputerZERO SCH V0.6.1, page 10 "GROVE")

- **U34 (FSW7227, a 2:1 analog switch)** connects the two Grove signal pins to either:
  - G15/G14, the UART, when SEL is LOW;
  - G3/G2, **i2c-1**, when SEL is HIGH.
- **SEL is GPIO4**, the `grove_fun` LED node, with a 100k pull-down (R184).
- **Pin mapping:** Grove P0 is the SCL wire, on G15 (UART) or G3 (I2C). Grove P1 is the SDA wire, on G14 or G2.
- **i2c-1 is the board bus.** It carries the keyboard controller 0x34, the power expander 0x4F (which owns every rail switch), the gauge 0x55, the IMU 0x68, the RTC 0x32 and the codec 0x10.
- **The switch's enable comes from the GROVE_5V node itself** (Q10, a 2N7002 on /EN). It conducts whenever that node is high.
- **The 5 V load switch U35 (AW35112FDR) has no output discharge** (Awinic: "Output Discharge NO"). About 30 uF sit on GROVE_5V with no bleed resistor.
  - So after `grove_5v_out=0` with nothing plugged in, the node stays charged, the switch stays on, and SEL still decides where the pins go.
  - **"5 V off" alone does not take a Unit off i2c-1.**
- **Boot default:** GPIO4's reset pull-up (BCM GPIO0-8, about 50k) fights the 100k pull-down, which leaves SEL at about 2.1 V. The FSW7227's VIH is 1.6 V, so the switch reads that as HIGH until `leds-gpio` drives GPIO4 low, about 10 s into boot. This is inferred, not measured. Gh0st measured it (upstream `51d86df`, 2026-12-26: GPIO4 reads high after a power off without the line, low with it). **Fixed by `gpio=4=op,dl` in `/boot/firmware/config.txt`** (M5's own config has it too), which drives SEL low from the firmware on. `install.sh` adds it.
- **The EXT header is different.** Its I2C, UART and SPI lines go through translators (AW39112 x2, TXB0104) whose OE is EXT_3V3, so caps are isolated while `ext_5v_out` is off.
- **Units:** M5 Units like the ENV Pro (BME688) have 4.7k pull-ups to their own LDO's 3.3 V and no buffer. Unpowered, they drag SDA/SCL into a dead rail.

## What happened (2026-12-23, /var/log/cp0-kmsglog.log)

The "safe" mode then only cut 5 V and left SEL HIGH. An ENV Pro plugged in that way caused this:
- 12:31:22: the first gauge error;
- 12:31:23: an I2C timeout;
- after that, continuous -121 (NACK) from every board chip and a keyboard IRQ storm, so the Zero looked frozen.

The next boot had the ENV Pro still attached:
- the power expander "Failed to read REV -121";
- the gauge, IMU, RTC and codec all NACKed;
- no LED nodes, no keyboard, so Gh0st didn't load.

After unplugging it, the Zero booted clean.

**Inferred:** a warm reboot keeps VSYS up. The Unit back-feeds GROVE_5V from the i2c-1 pull-ups (through its pull-ups, its 3.3 V rail and the LDO body diode), so the switch stays on across the reboot. Only an unplug or a real power cut breaks that loop.

## The rules now (code: `apps/sdk/python/cp0caps.py`, the Grove section)

1. **SEL rests LOW.** Only `cp0caps._sel_up()` raises it, and only through the live sequence:
   - 5 V on;
   - wait 250 ms;
   - precheck the Grove side: in the UART position, read G14/G15 with pull-downs; both high means a powered Unit's pull-ups are there;
   - SEL high;
   - verify that the keyboard controller still answers and SDA/SCL are high;
   - otherwise SEL goes back down, i2c-1 is unstuck, and it reports "unplug it".
   - The precheck can't tell while an EXT cap drives G14/G15, so it relies on the verify step then.
2. **safe** = SEL LOW first, then 5 V off.
3. **Scripts never write `grove_fun`.** They use `python3 -m cp0caps grove live|safe|uart|idle|scan|state`.
4. **cp0-grove-guard** (root, enabled) watches the kernel log, the same stream cp0-kmsglog uses, with no polling. On the first error from a board chip on i2c-1 while SEL is HIGH it:
   - drops SEL;
   - unsticks the bus (9 clocks + STOP) if SDA is still held;
   - logs one journal line and posts one Gh0st notice.

   On a normal day it writes nothing.
   - **Opt-in boot rescue:** with `CP0_GROVE_GUARD_BOOT_RESCUE=1` in the unit, it rebinds the expander and keyboard if they failed to bind at boot.

## The separate Grove bus (option b, `cp0-grove-i2c.dts`)

i2c-gpio on G14 (SDA) / G15 (SCL) as **i2c-20**, with SEL never raised. A Grove Unit then can't reach the keyboard bus in any state, so you can plug a Unit in at any time.

- **Load at runtime:** `sudo cp0-grove-bus load`. It goes through configfs, because `dtoverlay` isn't on the image. `unload` hands the pins back to ttyS0.
- **cp0caps routes Grove I2C to i2c-20 when:**
  - the bus exists, and
  - no powered EXT cap uses G14/G15 (LoRa cap GPS, CC1101 RF_SW0/GDO0).
  - Otherwise it falls back to i2c-1 with the guarded sequence. `~/.config/cp0/grove.conf`: `route = auto|gpio|i2c1`.
- **UART users** (Grove GPS, Unit IR) call `grove_claim(owner, "uart")`, which re-muxes G14/G15 to ALT5. Release puts the rest state back.
- **Costs:**
  - bit-banged, about 100 kHz: fine for sensors, slower frames for the thermal camera;
  - Grove I2C and a G14/G15 cap can't run at once;
  - Units without their own pull-ups only get the SoC's weak pull-ups.
- **Making it permanent is a boot change, so it is your call:**
  - `sudo systemctl enable cp0-grove-bus`, or
  - copy the dtbo to /boot/firmware/overlays and add `dtoverlay=cp0-grove-i2c`.
- **Status:** built and installed, not yet tried with a Unit.

## Not done yet (boot changes, opt-in)

- The overlay's `grove_fun_pins` pull changed from none to down.
- The trial: `cp0-grove-bus load`, then the ENV Pro on i2c-20.

## Sources

- **CardputerZero schematic:** https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/1243/C154-CardputerZERO_SCH_V0.6.1_20260702.pdf (p10 GROVE, p7 EXT translators)
- **CardputerZero docs:** https://docs.m5stack.com/en/CardputerZero ("default function is UART"; caps not hot-swappable)
- **ENV Pro schematic:** https://m5stack-doc.oss-cn-shenzhen.aliyuncs.com/622/Sch_UNIT-ENV_Pro.pdf
- **AW35112FDR:** https://www.awinic.com/en/productDetail/AW35112FDR
