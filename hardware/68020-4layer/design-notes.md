# MC68020RC16B four-layer alternative

Routed four-layer design for Motorola MC68020RC16B, RC ceramic PGA114,
CASE 791-01. Open `68020-4layer.kicad_pro` in KiCad 10. The user approved direct wiring
without additional buffers and requested the full interface. This is an
experimental direct interface, not a guaranteed-compatible or bench-qualified
design.

## Interface and mechanics

All 114 CPU pins are connected: 91 signals, ten VCC and thirteen GND. Full
address/data buses, 8/16/32-bit dynamic sizing, interrupt/vector, CPU-space/
coprocessor, cache control, reset/halt, error/retry and arbitration signals are
available. See [pin-map.csv](pin-map.csv), [bank-modes.md](bank-modes.md) and
[bench-test.md](bench-test.md). Bit order is routing-optimized, not sequential.
Firmware implementation is outside this board project.

Template connector position, orientation, numbering and outline are unchanged.
All 136 mating contacts were checked against the host, including 14 grounds
and J1.102/J1.136. Eight X0–X3 sidebands and LCLK are used; others are NC.

The custom four-unit CPU symbol and package are in the local `68020` libraries.
The manufacturer grid is a BOTTOM VIEW, reflected for a top-side footprint.
U1 is rotated 180°, placing A1 at upper-left on the board. The sparse 13×13 grid
has 114 positions, 2.54 mm pitch and no row I. Pads are 1.50 mm with 0.80 mm
finished holes for 0.43–0.55 mm leads. Body maximum is 35.05 mm. Check component
orientation and finished-hole tolerances before assembly. This is a direct-mount
footprint: no PGA socket has been selected or mechanically qualified.

## Supply and accepted electrical limitation

Use 5.0 V ±5%. J1.68 (`5V_SELECT`) is grounded; J1.34 (`3V3_SELECT`) floats.
VCC_TL supplies every CPU VCC pin. Other VCC inputs are NC. Although the host
VCC contacts share VCC_DUT, they are not additionally paralleled here. Allow
for up to 2 W CPU dissipation, host losses and capacitor charging; measure the
supply at the CPU, not only the connector.

CPU VOH is guaranteed to 2.4 V at 400 µA; host SN74LVC8T245 inputs need
VIH ≥0.7×VCCI (3.5 V at a 5 V supply). Therefore CPU → host HIGH margin is
not guaranteed. The user accepted direct wiring. No corrective buffers or
signal pulls were added. The current host uses LVC, not the older LVCH part;
older daughter-board bus-hold assumptions do not apply.

RESET/HALT are sink/release signals. Host X outputs must also use open-drain,
never drive HIGH. TXS0108E already provides nominal 4 kΩ HIGH-state and 40 kΩ
LOW-state pulls on both ports. At 5.25/3.465 V, nominal LOW-state pull current
sums to about 0.22 mA, below the CPU's 1.6 mA LOW-output test current. Accelerator
transients and real waveforms still require measurement. No extra X pulls are
fitted. Allow open-drain settling and wait states, especially for HALT/BERR retry.

## Decoupling and hand assembly

C1–C10 are 100 nF 50 V X7R 0805 ceramics, one for each VCC pin: A9, D1, D2,
D3, E3, G11, G13, M8, N13 and N8 respectively. They are outside the CPU courtyard.
Per the user's revision, each bulk site has one 47 µF 10 V X5R 0805 capacitor:

| Site | Components |
| --- | --- |
| Upper-left | C11 |
| Upper-right | C13 |
| Lower-right | C15 |

Bulk part: TDK C2012X5R1A476M125AC. Manufacturer reference curves show only
approximately 14 µF at 5 V per part. The user requested one part at each site
instead of four. Nominal total bulk capacitance is now 141 µF, approximately
42 µF typical effective at 5 V before tolerance/temperature/aging allowances.
This does not provide 47 µF effective per site or meet a 33 µF effective-per-site
target. Qualify rail transients on the assembled host/daughter combination.
Reference curves are not guaranteed limits; substitutions require a new review.
Removed C12, C14 and C16–C22; retained original references for the remaining parts.

R1–R4 are 47 kΩ, 1%, ≥0.125 W, one shared pull-down per partly used bank.
See [unused-bank-pins.csv](unused-bank-pins.csv). All tied bits must be LOW
whenever the bank drives host → DUT. Functional input defaults rely on host
sequencing; no startup resistors were added. All 17 passives are top-side 0805
HandSolder footprints, with no via holes in pads. Fit them before CPU/contacts.

## Layout and validation

This alternative derives from the current two-layer `hardware/68020` design,
including its user-revised single bulk capacitor per site. The source project
is unchanged. Connector mechanics, component placement, pin map, BOM, bank
modes and outer-layer signal routing are preserved. The user's four-layer
request overrides the daughter-board skill's two-layer default.

| Layer | Function |
| --- | --- |
| F.Cu | Top signals, components and short plane fanouts |
| In1.Cu | Continuous GND plane |
| In2.Cu | Continuous 5 V / VCC_TL plane |
| B.Cu | Bottom signals |

Both internal planes are checked as single connected filled regions, with no
signal traces on them. The old outer pours and long ground/power traces have
been removed. Each SMD power/ground pad has a short 0.20 mm connection to a
0.50/0.30 mm through-via outside its hand-solder pad. PGA and connector power
pins connect through their plated holes directly to the relevant plane. All
signal traces remain 0.20 mm with 0.50/0.30 mm through-vias.

The nominal 1.60 mm stack comprises 35 µm copper on each layer and FR-4
dielectrics of 0.20 / 1.06 / 0.20 mm. These are proposed geometry values, not a
selected manufacturer's qualified stack. Confirm laminate, copper and finished
thickness with the fabricator. No controlled impedance is specified. Top traces
reference GND and bottom traces reference VCC; decoupling provides AC coupling
between the references. This is not a timing or signal-integrity qualification.

Fresh results: [verification](reports/verification.json), [ERC](reports/erc.json),
[DRC](reports/drc.json). The audit checks CPU pins, schematic/PCB nets, all host
contacts, template mechanics, bank profiles, supply selection, passive types,
clearances and actual copper dimensions. Run `validation/verify.py` with KiCad's
Python after fresh CLI XML netlist, ERC and refilled/parity DRC exports. This
audit additionally needs the sibling template/main-board projects and Shapely;
opening the project requires only local and standard KiCad libraries.

Hardware, timing, effective bulk capacitance and any socket remain unqualified.
No fabrication ordering, production release or firmware implementation is implied.

## Sources

PDFs saved in `datasheets/`; retrieved 2026-09-26:

- [MC68020/MC68EC020 manual](https://www.nxp.com/docs/en/data-sheet/MC68020UM.pdf),
  first edition 1992 with revised pages: §3 signals, §5 bus, §7 coprocessor,
  §9.3 decoupling, §10 electrical, §11 RC package. Use MC68020 specifications.
- [Readable manufacturer scan](https://www.nxp.com/docs/en/reference-manual/M68020UM.pdf),
  saved as `M68020UM-rev2.pdf`; PDF pages 294–295 show RC grid/CASE 791-01.
  Some text-PDF package footers are erroneous; use section headings.
- [Manual addendum](https://www.nxp.com/docs/en/reference-manual/MC68020UMAD.pdf),
  Rev. 2 January 2003. Pin-assignment correction concerns QFP, not this PGA.
- [Host bank translator](https://www.ti.com/lit/ds/symlink/sn74lvc8t245.pdf),
  TI SCES584D, May 2026, input-threshold table.
- [Host X translator](https://www.ti.com/lit/ds/symlink/txs0108e.pdf),
  TI SCES642L, November 2024, open-drain timing and internal pulls.
- [TDK bulk capacitor](https://media.ret.hu/datasheet/C2012X5R1A476M125AC.pdf),
  TDK-authored characterization February 11, 2021, distributor-hosted copy;
  page 2 bias/temperature curves. Direct TDK characterization download failed.
- [Yageo bypass capacitor](https://www.yageogroup.com/download/specsheet/CC0805KRX7R9BB104)
  and [47 kΩ resistor](https://www.yageogroup.com/component-documentation/download/specsheet/RC0805FR-0747KL)
  manufacturer specifications for the selected 0805 BOM parts.
