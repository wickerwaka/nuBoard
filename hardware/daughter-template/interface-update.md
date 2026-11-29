# Expanded sideband connector interface

The template and 68000, 68030, Z80, V33 and V35S daughter projects use the
main-board's four sideband signals per edge. Connector mechanics and pad
numbers have not changed.

| Side | X0: former GND | X1: former X | X2: former Y | X3: former GND |
|---|---:|---:|---:|---:|
| Top (TX) | J1.13 | J1.12 | J1.11 | J1.10 |
| Right (RX) | J1.47 | J1.46 | J1.45 | J1.44 |
| Bottom (BX) | J1.81 | J1.80 | J1.79 | J1.78 |
| Left (LX) | J1.115 | J1.114 | J1.113 | J1.112 |

On the main-board these correspond to socket pins 22, 23, 24 and 25,
respectively. The daughter connector reverses the pin order at each edge.

J1.102 and J1.136, formerly NC, are now GND. They mate with main-board
J8.1 and J5.1 respectively. Both pins are included in the symbol's stacked
ground connection and connected to ground copper on each populated daughter
board. The connector now has 14 ground contacts, not 12.

Existing DUT assignments remain on X1/X2 and retain their physical routing.
All eight X0/X3 contacts are explicitly no-connect on the existing daughter
boards. The template exposes labels for all sixteen sideband signals.
Ground fills have been refreshed to isolate the reassigned contacts; the
68030's old ground fanouts to those contacts have also been removed.
Do not add ground straps to the former ground pads listed above.

## Compatibility

Old fabricated daughter boards connect X0/X3 to ground. They must be
reworked or replaced before those channels can be used on the new host.
Conversely, X0/X3 must not be driven when mating a new daughter design to
an old host whose corresponding contacts are ground. The existing X1/X2
contacts retain their locations, but FPGA assignments changed on the new
main-board; use its current pin map and template constraints.

Archived production files and old overview images/PDFs are historical;
they have not been regenerated into manufacturing releases. Use the updated
KiCad projects and their per-project reports. The 68000 production archive
in particular predates this interface change.

## Validation scope

All five daughter PCBs have no unrouted connections or schematic parity
issues. The 68000 retains its pre-existing silkscreen warning and 49 ERC
findings. The other four daughter boards pass ERC and DRC without findings.
The intentionally unrouted template has 13 ground ratsnest connections;
its isolated labels and unused power pins are expected ERC findings.
This migration is a layout/connectivity check, not new firmware or bench
qualification.

The interface checker compares all 136 mating pin names against the current
main-board connectors, including ground contacts and the four supply aliases.
