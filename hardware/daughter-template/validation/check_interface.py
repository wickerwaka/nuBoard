#!/usr/bin/env python3
"""Check the daughter interface against the current host and exported netlists.

Run from any directory with ordinary Python after refreshing each project's
reports/netlist.xml and reports/drc.json. Does not modify project files.
"""
from pathlib import Path
import json
import re
import sys
import xml.etree.ElementTree as ET

HARDWARE = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(HARDWARE / '68030' / 'validation'))
from sexpr import parse, child, children, val

PROJECTS = {'daughter-template': 'nuDaughter', '68000': '68000',
            '68030': '68030', 'z80': 'z80', 'v33': 'v33', 'v35s': 'v35s'}
ROWS = {'T': ('J6', 0), 'R': ('J7', 34), 'B': ('J8', 68), 'L': ('J5', 102)}


def footprints(board):
    return {next(p[2] for p in children(f, 'property') if p[1] == 'Reference'): f
            for f in children(board, 'footprint')}


def pads(footprint):
    return {p[1]: p for p in children(footprint, 'pad')}


def pin_names(symbol):
    return {val(p, 'number'): val(p, 'name')
            for unit in children(symbol, 'symbol') for p in children(unit, 'pin')}


def main():
    host = footprints(parse((HARDWARE / 'main-board' / 'nuBoard.kicad_pcb').read_text()))
    template = parse((HARDWARE / 'daughter-template' / 'nuDaughter.kicad_pcb').read_text())
    template_j = footprints(template)['J1']
    template_pads = pads(template_j)
    results = {}
    for folder, stem in PROJECTS.items():
        base = HARDWARE / folder
        board = parse((base / (stem + '.kicad_pcb')).read_text())
        schematic = parse((base / (stem + '.kicad_sch')).read_text())
        connector = next(s for s in children(child(schematic, 'lib_symbols'), 'symbol')
                         if s[1] == 'nuBoard:nuMezzanine_4x34')
        names = pin_names(connector)
        local = next(s for s in children(parse((base / 'nuBoard.kicad_sym').read_text()), 'symbol')
                     if s[1] == 'nuMezzanine_4x34')
        assert names == pin_names(local), (folder, 'local and embedded symbol mismatch')
        assert len(names) == 136
        assert sum(bool(re.fullmatch(r'[TLBR](?:[012][0-7]|X[0-3]|CLK)', n))
                   for n in names.values()) == 116
        assert sum(n == 'GND' for n in names.values()) == 14
        assert 'NC' not in names.values()
        fps = footprints(board)
        jp = pads(fps['J1'])
        assert len(jp) == 136 and child(fps['J1'], 'at') == child(template_j, 'at')
        for pin, pad in jp.items():
            for field in ('at', 'size', 'drill', 'layers'):
                assert children(pad, field) == children(template_pads[pin], field), (folder, pin, field)
        root = ET.parse(base / 'reports' / 'netlist.xml').getroot()
        net_nodes = {n.get('name'): {(x.get('ref'), x.get('pin')) for x in n.findall('node')}
                     for n in root.findall('./nets/net')}
        expected = {node: name for name, nodes in net_nodes.items() for node in nodes}
        for ref, footprint in fps.items():
            for pin, pad in pads(footprint).items():
                assert val(pad, 'net') == expected[(ref, pin)], (folder, ref, pin)
        for side, (header, offset) in ROWS.items():
            hp = pads(host[header])
            # Check every mating contact, not just the expanded sidebands.
            for host_pin, host_pad in hp.items():
                daughter_pin = str(offset + 35 - int(host_pin))
                host_net = val(host_pad, 'net')
                if host_net == 'VCC_DUT':
                    supply = {'T': 'VCC_TL', 'R': 'VCC_TR', 'B': 'VCC_BR', 'L': 'VCC_BL'}[side]
                    assert names[daughter_pin] == supply, (folder, daughter_pin, supply)
                else:
                    assert names[daughter_pin] == host_net.lstrip('/'), (folder, daughter_pin, host_net)
                if host_net == 'GND':
                    assert val(jp[daughter_pin], 'net') == 'GND', (folder, daughter_pin, 'ground net')
                    assert val(jp[daughter_pin], 'pintype') == 'power_in'
            for index in range(4):
                host_pin = str(22 + index)
                daughter_pin = str(offset + 35 - int(host_pin))
                name = side + 'X' + str(index)
                assert val(hp[host_pin], 'net') == '/' + name
                assert names[daughter_pin] == name
                assert val(jp[daughter_pin], 'pinfunction') in (name, name + '_' + daughter_pin)
                net = val(jp[daughter_pin], 'net')
                assert net != 'GND'
                if folder == 'daughter-template':
                    assert net == '/' + name
                elif index in (0, 3):
                    assert net.startswith('unconnected-') and name in net
                    assert net_nodes[net] == {('J1', daughter_pin)}
                    assert not any(val(t, 'net') == net for t in children(board, 'segment') + children(board, 'via'))
        drc = json.loads((base / 'reports' / 'drc.json').read_text())
        assert not drc['schematic_parity'], (folder, 'schematic parity')
        if folder != 'daughter-template':
            assert not drc['unconnected_items'], (folder, 'unrouted connections')
        for violation in drc['violations']:
            assert folder == '68000' and violation['type'] == 'silk_overlap', (folder, violation)
        results[folder] = {'connector_pads': 136, 'sideband_signals': 16,
                           'host_contacts_checked': 136, 'ground_contacts': 14,
                           'new_contacts_isolated': True,
                           'unconnected_items': len(drc['unconnected_items']),
                           'drc_warnings': len(drc['violations'])}
    print(json.dumps({'status': 'pass', 'projects': results}, indent=2))


if __name__ == '__main__':
    main()
