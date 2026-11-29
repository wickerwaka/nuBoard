# Assembly and bench qualification

Clean ERC/DRC is not electrical qualification. The user accepted direct wiring
with no guaranteed CPU-to-host HIGH margin.

1. Verify CPU A1 against the bottom-view manufacturer grid and top-side board
   marking. Check all 114 holes and body clearance. No socket is qualified.
   Fit hand-soldered 0805 passives before obstructing CPU/connector contacts.
2. Unpowered, check shorts, all 14 connector grounds, every VCC/GND pin,
   5V_SELECT grounded, 3V3_SELECT floating, and the four separate 47 kΩ nets.
3. Verify host startup and X open-drain behavior before DUT power. Use a
   current-limited supply allowing CPU demand and bulk inrush. Probe 4.75–5.25 V
   at all CPU VCC pins through startup and maximum switching. Check feed drop,
   ground bounce, ripple and heating. Copper pours are part of the power path.
4. Verify actual bulk-capacitor effective capacitance at 5–5.25 V, temperature,
   aging and impedance; substitutions require a fresh bias review.
5. Start continuous 8 MHz, probe CPU C2, verify grade-16 duty cycle and ≤5 ns
   transitions. Hold RESET for ≥520 valid clocks after supply/clock settle.
   Do not stop or slow the clock below its specified minimum to single-step.
6. Measure CPU HIGH levels at the host LVC inputs under load, supply and
   temperature extremes; compare to the LVC threshold, not CPU TTL VIH. A
   working sample does not prove worst-case margin. Scope both sides of X paths.
7. Initially use extended waits. Test reset vectors, 8/16/32-bit ports, all
   address/data bits, byte lanes and unaligned operands. Check DSACK encoding,
   read-data setup/hold and break-before-make data-bank transitions.
8. Exercise cache control, all interrupt levels, vector/autovector, CPU-space
   coprocessor transactions, error/retry, and CPU-/host-originated reset/halt.
   Prearm HALT for retry and measure the BERR/HALT timing.
9. Exercise arbitration, locked RMW, takeover and return. Scope contention at
   all direction transitions; R1 must never drive host → DUT.
10. Advance to 16 MHz only after timing and rail margins are established.
    Repeat worst-case tests; safely disable drivers and sequence power-down.

Record firmware revision, CPU lot, passive substitutions, scope captures,
current/voltage/temperature and results. No hardware tests have been performed.
