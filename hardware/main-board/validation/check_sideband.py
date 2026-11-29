#!/usr/bin/env python3
"""Read-only U36/U41 routing audit. Run with KiCad's Python and fresh reports.

Example: python check_sideband.py --netlist /tmp/main.net --drc /tmp/main-drc.json
Generate the DRC report with --refill-zones --schematic-parity.
"""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path

import pcbnew
from check_hyperram import parse, children, val

BASE = Path(__file__).resolve().parents[1]
# Signal: FPGA ball, translator, A pin, B pin, socket, socket pin.
ASSIGNMENTS = {
    'TX0': ('E6', 'U41', '1', '20', 'J6', '22'),
    'TX1': ('F6', 'U41', '3', '18', 'J6', '23'),
    'TX2': ('P5', 'U41', '4', '17', 'J6', '24'),
    'TX3': ('E8', 'U41', '5', '16', 'J6', '25'),
    'LX0': ('D9', 'U41', '6', '15', 'J5', '22'),
    'LX1': ('E10', 'U41', '7', '14', 'J5', '23'),
    'LX2': ('E12', 'U41', '8', '13', 'J5', '24'),
    'LX3': ('F10', 'U41', '9', '12', 'J5', '25'),
    'RX0': ('V11', 'U36', '1', '20', 'J7', '22'),
    'RX1': ('V10', 'U36', '3', '18', 'J7', '23'),
    'RX2': ('W10', 'U36', '4', '17', 'J7', '24'),
    'RX3': ('AA10', 'U36', '5', '16', 'J7', '25'),
    'BX0': ('AB8', 'U36', '9', '12', 'J8', '22'),
    'BX1': ('AA9', 'U36', '8', '13', 'J8', '23'),
    'BX2': ('W9', 'U36', '7', '14', 'J8', '24'),
    'BX3': ('AB10', 'U36', '6', '15', 'J8', '25'),
}


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--board', type=Path, default=BASE / 'nuBoard.kicad_pcb')
    ap.add_argument('--netlist', type=Path, required=True)
    ap.add_argument('--drc', type=Path, required=True)
    args = ap.parse_args()
    board = pcbnew.LoadBoard(str(args.board))
    footprints = {f.GetReference(): f for f in board.GetFootprints()}
    pads = {r: {p.GetNumber(): p for p in f.Pads()} for r, f in footprints.items()}
    netlist = next(n for n in children(parse(args.netlist.read_text()), 'nets'))
    endpoints = {val(n, 'name'): {(val(p, 'ref'), val(p, 'pin'))
                                for p in children(n, 'node')}
                 for n in children(netlist, 'net')}
    csvmap = {r['Signal']: r for r in csv.DictReader((BASE / 'fpga_pin_map.csv').open())}
    pinout = {r['FBGA484']: r for r in csv.DictReader((BASE / 't120f484.csv').open())}
    errors = []

    def check(condition, message):
        if not condition:
            errors.append(message)

    widths = {'/~{F_X_OE}': 100000}
    for name, (ball, ref, a, b, socket, pin) in ASSIGNMENTS.items():
        for net, pair, width in [('/F_' + name, [('U1', ball), (ref, a)], 100000),
                                 ('/' + name, [(ref, b), (socket, pin)], 200000)]:
            check(endpoints.get(net) == set(pair), f'{net}: schematic endpoints')
            for r, p in pair:
                check(pads[r][p].GetNetname() == net, f'{r}.{p}: expected {net}')
            widths[net] = width
        row = csvmap.get('F_' + name, {})
        check(row.get('Ball') == ball, f'{name}: CSV ball')
        check(row.get('GPIO') == pinout[ball]['Pin Names'], f'{name}: CSV GPIO')
        check(row.get('Bank') == pinout[ball]['Bank Number'], f'{name}: CSV bank')

    counts = Counter()
    for track in board.GetTracks():
        net = track.GetNetname()
        if net not in widths:
            continue
        counts[net] += 1
        if isinstance(track, pcbnew.PCB_VIA):
            check(track.GetWidth(pcbnew.F_Cu) == 400000 and track.GetDrillValue() == 200000,
                  f'{net}: via must be 0.4/0.2 mm')
        else:
            check(track.GetWidth() == widths[net], f'{net}: incorrect trace width')
    check(all(counts[n] for n in widths), 'Missing data routing')

    banks = Counter(pinout[ball]['Bank Number'] for ball, pad in pads['U1'].items()
                    if ball in pinout and pinout[ball]['Pin Names'].startswith('GPIO')
                    and not pad.GetNetname().startswith('unconnected-'))
    for bank, count in banks.items():
        if bank.startswith(('BANK2', 'BANK4')):
            check(count <= 14, f'{bank}: {count} GPIO exceeds 14')

    zones = [z for z in board.Zones() if z.IsOnLayer(pcbnew.In2_Cu) and not z.GetIsRuleArea()]
    for ref in ('U36', 'U41'):
        for pin, expected in [('2', '+3.3V'), ('19', 'VCCB')]:
            pad = pads[ref][pin]
            containing = [z for z in zones if z.Outline().Contains(pad.GetPosition())]
            check(bool(containing), f'{ref}.{pin}: no supply plane')
            if containing:
                zone = max(containing, key=lambda z: z.GetAssignedPriority())
                check(zone.GetNetname() == expected, f'{ref}.{pin}: wrong underlying supply plane')
            check(pad.GetNetname() == expected, f'{ref}.{pin}: wrong supply net')
        check(pads[ref]['10'].GetNetname() == '/~{F_X_OE}', f'{ref}: enable net')
    check(footprints['U2'].IsLocked(), 'U2 must remain locked')
    fast_hr = {'/HR_CK', '/HR_RWDS'} | {'/HR_DQ' + str(i) for i in range(8)}
    check(all(t.IsLocked() for t in board.GetTracks() if t.GetNetname() in fast_hr),
          'Matched HyperRAM routing must remain locked')

    drc = json.loads(args.drc.read_text())
    check(drc.get('source') == args.board.name, 'DRC source filename mismatch')
    check(not drc.get('unconnected_items'), 'DRC reports unrouted connections')
    check(not drc.get('schematic_parity'), 'DRC reports schematic parity issues')
    for violation in drc.get('violations', []):
        check(violation['type'] == 'silk_edge_clearance', 'DRC: ' + violation['description'])
    print(json.dumps({'errors': errors, 'channels': len(ASSIGNMENTS),
                      'gpio_bank_usage': dict(sorted(banks.items())),
                      'remaining_drc_warnings': len(drc.get('violations', []))}, indent=2))
    raise SystemExit(bool(errors))


if __name__ == '__main__':
    main()
