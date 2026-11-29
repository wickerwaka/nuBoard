# Four bidirectional sideband signals per socket

U41 serves TX0–TX3 and LX0–LX3; U36 serves RX0–RX3 and BX0–BX3.
Socket pin numbers and signal names are unchanged from the expanded schematic.

## Placement and routing

- U41: underside, centre (72.0, 56.0) mm, rotation 180°. Its A/VCCA row
  sits over +3.3V and B/VCCB row over VCCB at the x = 72.5 mm plane boundary.
  C193, C194 and R79 are also on the underside beside it.
- U36: original front-side placement (123.7, 107.1) mm, rotation −90°,
  across the y = 107.5 mm boundary. Existing decoupling is retained.
- FPGA-side data and shared enable traces: 0.10 mm. Socket-side traces:
  0.20 mm. Sideband vias: 0.40 mm diameter / 0.20 mm drill.
- Signal routing uses F.Cu, In3.Cu and B.Cu. In1.Cu and In4.Cu remain
  ground planes. A short 0.15 mm In2.Cu connection restores continuity of
  the +1.2V plane across a neck interrupted by an FPGA escape via; supply
  zone boundaries are unchanged.
- Both translators retain their existing shared enable and pull-ups.
  U41 has a local bypass capacitor and plane connection on each supply.
- U2, its matched HyperRAM routing, and all unrelated existing tracks and
  component placements are preserved.

The data/enable routes have been simplified to longer straight segments
and 45° bends: 2,307 segments reduced to 438, with segments shorter than
0.25 mm reduced from 1,574 to 79. Necessary pad escapes remain. Trace
widths, via locations/sizes, component positions and assignments are unchanged.

## FPGA assignment

| Signal | FPGA ball | Translator A/B pins | Socket pin |
|---|---|---|---|
| TX0 | E6 | U41 1/20 | J6.22 |
| TX1 | F6 | U41 3/18 | J6.23 |
| TX2 | P5 | U41 4/17 | J6.24 |
| TX3 | E8 | U41 5/16 | J6.25 |
| LX0 | D9 | U41 6/15 | J5.22 |
| LX1 | E10 | U41 7/14 | J5.23 |
| LX2 | E12 | U41 8/13 | J5.24 |
| LX3 | F10 | U41 9/12 | J5.25 |
| RX0 | V11 | U36 1/20 | J7.22 |
| RX1 | V10 | U36 3/18 | J7.23 |
| RX2 | W10 | U36 4/17 | J7.24 |
| RX3 | AA10 | U36 5/16 | J7.25 |
| BX0 | AB8 | U36 9/12 | J8.22 |
| BX1 | AA9 | U36 8/13 | J8.23 |
| BX2 | W9 | U36 7/14 | J8.24 |
| BX3 | AB10 | U36 6/15 | J8.25 |

The shared `~{F_X_OE}` remains on AB9. See `fpga_pin_map.csv` for GPIO and
bank names. Allocations stay within the existing top/bottom-bank limit
of 14 single-ended GPIOs per bank; no DDR-bank pins are used.

The template exposes all sixteen lines as `tx[3:0]`, `bx[3:0]`, `lx[3:0]` and
`rx[3:0]` (bit n is F_?Xn). It leaves them high impedance; application logic
must add any drivers.

## Verification

Run `validation/check_sideband.py` using KiCad's Python, a fresh schematic
netlist, and a fresh DRC JSON report generated with `--refill-zones
--schematic-parity`. It checks assignments, trace/via dimensions, supply-plane
straddling, bank usage, matching-route locks and full-board connectivity.
Also run `validation/check_hyperram_surface.py` to recheck the unchanged
0.214807 mm (8.457 mil) PCB-only HyperRAM spread.

Routing validation: zero unconnected items and zero schematic parity
issues; three existing J2 silkscreen/board-edge warnings remain. This is
not an FPGA timing or electrical signal-integrity signoff. TXS0108E loading
and external pull-ups must still suit the attached daughterboard and its
required switching rate.
