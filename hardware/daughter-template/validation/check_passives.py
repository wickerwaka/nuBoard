#!/usr/bin/env python3
"""Read-only 0805 assembly audit; run with KiCad's Python after fresh DRC."""
from pathlib import Path
import json
import math
import re
import xml.etree.ElementTree as ET
import pcbnew
from shapely.geometry import Point, box
from shapely.affinity import rotate, translate

HARDWARE = Path(__file__).resolve().parents[2]
COUNTS = {'68000': 4, '68030': 18, 'z80': 11, 'v33': 8, 'v35s': 11}
FOOTPRINTS = {
    'R': 'Resistor_SMD:R_0805_2012Metric_Pad1.20x1.40mm_HandSolder',
    'C': 'Capacitor_SMD:C_0805_2012Metric_Pad1.18x1.45mm_HandSolder',
}


def main():
    results = {}
    for name, count in COUNTS.items():
        base = HARDWARE / name
        board = pcbnew.LoadBoard(str(base / (name + '.kicad_pcb')))
        root = ET.parse(base / 'reports' / 'netlist.xml').getroot()
        expected = {(n.get('ref'), n.get('pin')): net.get('name')
                    for net in root.findall('./nets/net') for n in net.findall('node')}
        passives = [f for f in board.GetFootprints() if re.fullmatch(r'[RC]\d+', f.GetReference())]
        assert len(passives) == count, (name, len(passives))
        vias = [v for v in board.GetTracks() if isinstance(v, pcbnew.PCB_VIA)]
        for footprint in passives:
            ref = footprint.GetReference()
            assert footprint.GetFPID().GetUniStringLibId() == FOOTPRINTS[ref[0]], (name, ref)
            assert footprint.GetLayer() == pcbnew.F_Cu, (name, ref, 'assembly side')
            pads = {p.GetNumber(): p for p in footprint.Pads()}
            assert set(pads) == {'1', '2'}
            for pin, pad in pads.items():
                assert pad.GetAttribute() == pcbnew.PAD_ATTRIB_SMD, (name, ref, pin)
                assert pad.GetDrillSize() == pcbnew.VECTOR2I(0, 0)
                assert pad.IsOnLayer(pcbnew.F_Cu) and not pad.IsOnLayer(pcbnew.B_Cu)
                assert pad.GetNetname() == expected[ref, pin]
                sx, sy = pcbnew.ToMM(pad.GetSize())
                assert sx >= 1.17 and sy >= 1.4, (name, ref, 'hand-solder pad size')
                x, y = pcbnew.ToMM(pad.GetPosition())
                shape = translate(rotate(box(-sx/2, -sy/2, sx/2, sy/2),
                                         -pad.GetOrientationDegrees(), origin=(0, 0)), x, y)
                for via in vias:
                    hole = Point(pcbnew.ToMM(via.GetPosition())).buffer(via.GetDrillValue()/2e6)
                    assert not shape.intersects(hole), (name, ref, pin, 'drill in solder pad')
            spacing = math.dist(pcbnew.ToMM(pads['1'].GetPosition()), pcbnew.ToMM(pads['2'].GetPosition()))
            assert abs(spacing - (2.0 if ref[0] == 'R' else 2.075)) < 1e-6
        drc = json.loads((base / 'reports' / 'drc.json').read_text())
        assert not drc['unconnected_items'] and not drc['schematic_parity'], name
        assert all(name == '68000' and v['type'] == 'silk_overlap' for v in drc['violations']), name
        results[name] = {'0805_passives': count, 'through_hole_passives': 0,
                         'unrouted_connections': 0, 'schematic_parity_issues': 0}
    print(json.dumps({'status': 'pass', 'total_passives': sum(COUNTS.values()), 'projects': results}, indent=2))


if __name__ == '__main__':
    main()
