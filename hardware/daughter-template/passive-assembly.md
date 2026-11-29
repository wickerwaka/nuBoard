# Hand-soldered 0805 passives

All daughter-board resistors and capacitors use 0805 (2012 metric) SMD
parts on the top side, with enlarged hand-solder pads:

- `Resistor_SMD:R_0805_2012Metric_Pad1.20x1.40mm_HandSolder`
- `Capacitor_SMD:C_0805_2012Metric_Pad1.18x1.45mm_HandSolder`

Component values and signal assignments are unchanged. DUTs, sockets and
mezzanine contacts retain their original through-hole packages. The blank
daughter template has no fitted resistors or capacitors to convert.

The resistor BOM ratings remain ≥0.25 W: select suitably rated 0805 parts
rather than assuming every 0805 resistor meets that specification. Ceramic
bypass capacitors retain their listed voltage ratings and dielectric types.

The 68030's C16 is now a **nonpolar 10 µF, ≥25 V X7R/X5R MLCC**, not an
electrolytic. Check the selected part's effective capacitance at the 5 V
operating bias and temperature before purchasing. High-permittivity ceramic
capacitance can fall under DC bias; nominal value and voltage rating alone
do not establish the available bulk capacitance.
[Murata's DC-bias guidance](https://www.murata.com/en-us/support/faqs/capacitor/ceramiccapacitor/char/0005).

Passives have been locally repositioned and reconnected where necessary.
Transition vias replace plated component holes where those holes previously
connected copper layers. Vias are kept outside the hand-solder pads.

Fit the small passives before installing sockets/DUTs and mating contacts
that could obstruct access. Inspect each joint and check supply-to-ground
resistance before applying power. Bench and timing qualification remain
pending; this change is a footprint/layout conversion.

Historical production archives and overview PDFs predate this conversion;
regenerate fabrication and assembly output from the reviewed current KiCad
projects. Per-project review PDFs and checks are refreshed separately.
