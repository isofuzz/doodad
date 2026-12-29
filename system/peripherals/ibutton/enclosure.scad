// ============================================================================
// iButton cloner dongle — enclosure for the CardputerZero
// Parametric OpenSCAD case: hollow box for a Pro Micro, an M18 boss on the top
// face for a DS9092L probe, a USB cutout at one end, and a LEGO-compatible
// stud baseplate underneath so it clips onto the Cardputer ADV / a LEGO brick.
//
// STATUS: SCAFFOLD. This geometry has NEVER been printed or test-fit. The
// numbers below are plausible defaults from datasheets + typical module sizes,
// NOT measured off the real parts. TUNE the board cavity, the M18 boss bore,
// and the USB cutout to YOUR actual Pro Micro + DS9092L + cable BEFORE printing.
// It is a clean approximation meant to look right and be easy to adjust.
//
// Render a preview (once OpenSCAD is installed):
//   openscad -o enclosure.png --imgsize=1000,750 --colorscheme=Tomorrow enclosure.scad
// ============================================================================

// ---------------------------------------------------------------- parameters
$fn = 64;                 // curve smoothness

// --- Pro Micro board cavity (ATmega32U4 board ~33 x 18 mm) ---
board_len   = 33.0;       // board length (mm)  [measure yours]
board_wid   = 18.0;       // board width  (mm)  [measure yours]
board_clear = 1.5;        // clearance all round the board
board_stand = 3.0;        // standoff height under the board (room for pins)
board_thk   = 1.6;        // PCB thickness (clearance budget)

// --- wall / shell ---
wall        = 2.0;        // side wall thickness
floor_thk   = 2.0;        // bottom floor thickness
lid_gap     = 0.3;        // nominal clearance for the (separate) lid, informational
inner_head  = 10.0;       // headroom above the board for the probe boss + wiring

// --- DS9092L probe boss (M18 panel mount, on the TOP face) ---
probe_bore      = 18.2;   // through-hole for the M18 probe barrel (18 mm + fit)
probe_boss_od   = 24.0;   // outer diameter of the reinforcing boss
probe_boss_h    = 4.0;    // extra boss height above the top face
probe_off_x     = 0.0;    // probe offset from box center along length (+ = toward USB end)
probe_off_y     = 0.0;    // probe offset from box center along width

// --- USB cutout (one end) ---
usb_w       = 10.0;       // cutout width  (micro-USB ~8mm; USB-C ~9mm; +slack)
usb_h       = 6.0;        // cutout height
usb_z       = board_stand + board_thk;  // centered roughly on the board plane

// --- LEGO-compatible studs (standard geometry) ---
stud_d      = 4.8;        // stud diameter (mm)  [LEGO standard]
stud_h      = 1.8;        // stud height   (mm)
stud_pitch  = 8.0;        // stud center-to-center pitch (mm)
baseplate_t = 1.2;        // added baseplate thickness carrying the studs
stud_margin = 2.0;        // keep studs this far inside the footprint edge

// ---------------------------------------------------------------- derived
inner_len = board_len + 2*board_clear;
inner_wid = board_wid + 2*board_clear;
inner_h   = board_stand + board_thk + inner_head;

outer_len = inner_len + 2*wall;
outer_wid = inner_wid + 2*wall;
outer_h   = inner_h   + floor_thk;

// how many whole studs fit under the footprint
studs_x = floor((outer_len - 2*stud_margin) / stud_pitch);
studs_y = floor((outer_wid - 2*stud_margin) / stud_pitch);

// ---------------------------------------------------------------- modules

// hollow shell: outer box minus the inner cavity (open top; print + separate lid)
module shell() {
    difference() {
        // outer box, rounded-ish via minkowski-free simple cube (keep it printable)
        cube([outer_len, outer_wid, outer_h]);

        // inner cavity
        translate([wall, wall, floor_thk])
            cube([inner_len, inner_wid, inner_h + 1]);  // +1 opens the top
    }
}

// the board standoff rails (two ledges the PCB rests on)
module standoffs() {
    rail_w = 2.0;
    z = floor_thk;
    translate([wall + board_clear, wall, z])
        cube([board_len, rail_w, board_stand]);
    translate([wall + board_clear, outer_wid - wall - rail_w, z])
        cube([board_len, rail_w, board_stand]);
}

// probe boss on the top face, with its through bore
module probe_boss() {
    cx = outer_len/2 + probe_off_x;
    cy = outer_wid/2 + probe_off_y;
    // boss ring sits on the top rim of the shell
    translate([cx, cy, outer_h])
        cylinder(d = probe_boss_od, h = probe_boss_h);
    // (the bore is cut in the top-level difference, see main())
}

module probe_bore_cut() {
    cx = outer_len/2 + probe_off_x;
    cy = outer_wid/2 + probe_off_y;
    translate([cx, cy, outer_h - 2])
        cylinder(d = probe_bore, h = probe_boss_h + 4);
}

// USB cutout at the +X end wall
module usb_cut() {
    translate([outer_len - wall - 1, outer_wid/2 - usb_w/2, floor_thk + usb_z - usb_h/2])
        cube([wall + 2, usb_w, usb_h]);
}

// one LEGO stud
module stud() {
    cylinder(d = stud_d, h = stud_h);
}

// baseplate carrying an array of studs, under the box
module lego_base() {
    // flat plate
    translate([0, 0, -baseplate_t])
        cube([outer_len, outer_wid, baseplate_t]);

    // stud array, centered in the footprint
    ox = (outer_len - (studs_x - 1) * stud_pitch) / 2;
    oy = (outer_wid - (studs_y - 1) * stud_pitch) / 2;
    for (i = [0 : studs_x - 1])
        for (j = [0 : studs_y - 1])
            translate([ox + i*stud_pitch, oy + j*stud_pitch, -baseplate_t - stud_h])
                stud();
}

// ---------------------------------------------------------------- assembly
module main() {
    difference() {
        union() {
            shell();
            standoffs();
            probe_boss();
            lego_base();
        }
        usb_cut();
        probe_bore_cut();
    }
}

main();

// echo a quick summary to the console on render
echo(str("outer box LxWxH = ", outer_len, " x ", outer_wid, " x ", outer_h, " mm"));
echo(str("LEGO studs = ", studs_x, " x ", studs_y, " @ ", stud_pitch, " mm pitch"));
