# MC68020 bank modes

H = enabled host → DUT; D = enabled DUT → host; Z = disabled.
See [pin-map.csv](pin-map.csv) for routing-optimized bit order. These profiles
describe electrical direction, not implemented firmware or timing closure.

| Banks | Functions | Normal direction |
| --- | --- | --- |
| R2, T0, T1, T2 | A0–7, A8–15, A16–23, A24–31 | D; H only after takeover |
| B0, B1, B2, R0 | D24–31, D16–23, D8–15, D0–7 | Per cycle |
| L0 | FC0–2, /RMC | D; H only after takeover |
| L2 | SIZ0–1, R/W, /AS, /DS, /DBEN | D; H only after takeover |
| R1 | /ECS, /OCS, /IPEND, /BG | D or Z only, never H |
| L1 | /DSACK0–1, /AVEC, /BERR | H while powered |

All twelve banks are used. A/C below means the address banks, L0 and L2.

| Phase | A/C | B0 | B1 | B2 | R0 | R1 | L1 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Reset | Z | Z | Z | Z | Z | Z | H |
| Idle / turnaround | D | Z | Z | Z | Z | D | H |
| Read 8-bit port | D | H | Z | Z | Z | D | H |
| Read 16-bit port | D | H | H | Z | Z | D | H |
| Read 32-bit port | D | H | H | H | H | D | H |
| CPU write | D | D | D | D | D | D | H |
| Interrupt vector, 8-bit response | D | H | Z | Z | Z | D | H |
| Autovector | D | Z | Z | Z | Z | D | H |
| Coprocessor read, 32-bit response | D | H | H | H | H | D | H |
| Coprocessor write | D | D | D | D | D | D | H |
| Halt / retry waiting | D | Z | Z | Z | Z | D | H |
| Takeover observe | D | Z | Z | Z | Z | D | H |
| Takeover host test drive | H | H | H | H | H | D | H |
| Return to CPU | D | Z | Z | Z | Z | D | H |

Read width means port width, not operand size. 8-bit ports use D31–24 and
16-bit ports D31–16. Decode A1:A0 and SIZ1:SIZ0 for byte placement and repeated
cycles. DSACK1:DSACK0 = HH wait, HL 8-bit, LH 16-bit, LL 32-bit. Select other
read profiles for other vector/coprocessor port widths. Autovector uses /AVEC
without data. Coprocessor commands use CPU-space transactions, not extra pins.
MC68020 has no 68030 /STERM, burst or MMU-disable signals.

| Function | X signal | J1 pad | Host action |
| --- | --- | --- | --- |
| /RESET | TX2 | 11 | Sink/release; also sense CPU RESET instruction |
| /HALT | LX1 | 114 | Sink/release; also sense CPU halt output |
| /BR | TX0 | 13 | Sink to request bus |
| /BGACK | TX3 | 10 | Sink after valid grant handshake |
| /CDIS | LX0 | 115 | Sink to disable instruction cache |
| /IPL0 | RX1 | 46 | Sink/release bit 0 |
| /IPL1 | RX2 | 45 | Sink/release bit 1 |
| /IPL2 | RX0 | 47 | Sink/release bit 2 |

All X outputs must be open-drain, never actively HIGH. Release IPL0–2 for no
interrupt. LCLK/J1.125 drives CPU clock; other clocks and eight X pins are NC.

## Sequencing and contention prevention

Before power-on, establish /DSACK0–1, /AVEC, /BERR HIGH and tied L1 bits LOW.
Assert /RESET; release /HALT, /BR, /BGACK and IPL0–2; assert /CDIS initially.
Keep CPU output/data banks disabled. Provide a continuous legal clock and hold
/RESET at least 520 clocks after supply/clock stabilize. Start at 8 MHz; target
16 MHz. Grade-16 operation is 8–16.67 MHz, not static clocking.

For direction changes, disable first, wait for translator disable and CPU bus
release plus margin, set DIR/data, then enable. Drive read data only after CPU
release and hold through acknowledgement as required. Disable before a write
or ownership change. Do not infer release solely from a fixed delay.

For takeover assert /BR, observe /BG, wait for cycle completion and bus release
per manual §5.7, then assert /BGACK and enable host bus drivers. R1 remains D
because those CPU outputs are not tri-state. Respect /RMC locking. Before return,
disable host A/C/data drivers and allow release before negating /BGACK; follow
the complete request/grant protocol, not merely the profile table.

For retry, preassert /HALT and confirm LOW before fast /BERR assertion. Use wait
states for the slower X path; follow §5.6 assertion/release timing. Arbitrary
same-clock HALT/BERR transitions are not qualified. Release host /HALT to sense
whether the CPU itself is holding it. A RESET instruction drives /RESET for 512
clocks without resetting the CPU; never drive against that output.

Tied unused bits must always be LOW when H: L0 mask 0x0F, L1 0x0F, L2 0xC0,
R1 0x47 (R1 never H in supported modes). Do not compensate for missing host
sequencing with startup pull resistors.

`reports/bank-profiles.json` records 14 checked direction profiles. No FPGA
latency, setup/hold, translator-delay, X-rise-time or signal-integrity margins
are established by those checks; hardware qualification is required.
