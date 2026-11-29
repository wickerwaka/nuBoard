#!/usr/bin/env python3
"""Run with KiCad's Python after fresh CLI ERC, DRC, and XML netlist exports."""
from pathlib import Path
import csv, json, math, re, xml.etree.ElementTree as ET
import pcbnew as p
from shapely.geometry import Point, box
from shapely.affinity import rotate, translate
from sexpr import parse, child, children, val

P = Path(__file__).resolve().parents[1]
H = P.parent
b = p.LoadBoard(str(P/'68020-4layer.kicad_pcb'))
t = p.LoadBoard(str(H/'daughter-template/nuDaughter.kicad_pcb'))
fps = {f.GetReference(): f for f in b.GetFootprints()}
pads = lambda f: {a.GetNumber(): a for a in f.Pads()}
j, u = pads(fps['J1']), pads(fps['U1'])
cap_numbers=list(range(1,11))+[11,13,15]
assert set(fps) == {'U1', 'J1'} | {f'C{i}' for i in cap_numbers} | {f'R{i}' for i in range(1,5)}
tj = pads(next(f for f in t.GetFootprints() if f.GetReference()=='J1'))
assert len(j)==136 and j.keys()==tj.keys()
for n in j:
    assert j[n].GetPosition()==tj[n].GetPosition()
    assert j[n].GetSize()==tj[n].GetSize() and j[n].GetDrillSize()==tj[n].GetDrillSize()
    assert j[n].GetOrientationDegrees()==tj[n].GetOrientationDegrees()
edges=lambda board: sorted((x.GetShape(),x.GetStart().x,x.GetStart().y,x.GetEnd().x,x.GetEnd().y)
                           for x in board.GetDrawings() if isinstance(x,p.PCB_SHAPE) and x.GetLayer()==p.Edge_Cuts)
assert edges(b)==edges(t)
netlist=ET.parse(P/'reports/netlist.xml').getroot()
nodes={n.get('name'):{(v.get('ref'),v.get('pin')) for v in n.findall('node')} for n in netlist.findall('./nets/net')}
expected={key:net for net,keys in nodes.items() for key in keys}
for ref,fp in fps.items():
    for num,pad in pads(fp).items(): assert expected[ref,num]==pad.GetNetname(),(ref,num)

source={r['PGA pin']:r for r in csv.DictReader((P/'dut-pinout.csv').open())}
assert len(source)==len(u)==114
occupied={r:list(range(1,14)) for r in 'ABC LMN'.replace(' ','')}
occupied.update({r:[1,2,3,12,13] for r in 'DEFHJK'})
occupied['G']=[1,2,3,11,12,13]
assert set(u)=={r+str(i) for r,cols in occupied.items() for i in cols}
vcc=set('A9 D1 D2 D3 E3 G11 G13 M8 N8 N13'.split())
gnd=set('A10 B1 B9 C3 F12 G12 H13 J3 K1 K3 L7 L11 N7'.split())
assert {k for k,r in source.items() if r['Function']=='VCC'}==vcc
assert {k for k,r in source.items() if r['Function']=='GND'}==gnd
assert {k for k in u if u[k].GetNetname()=='/VCC_TL'}==vcc
assert {k for k in u if u[k].GetNetname()=='GND'}==gnd
assert fps['U1'].GetOrientationDegrees()==180
for pin,pad in u.items():
    # Independently express top-side placement: A1 upper-left after 180° rotation.
    x=150.99+(int(pin[1:])-7)*2.54
    y=96+('ABCDEFGHJKLMN'.index(pin[0])-6)*2.54
    assert math.dist(p.ToMM(pad.GetPosition()),(x,y))<1e-5,pin
    assert pad.GetDrillSize()==p.VECTOR2I(800000,800000)
    assert pad.GetSize()==p.VECTOR2I(1500000,1500000)
assert u['A1'].GetShape()==p.PAD_SHAPE_RECT
assert fps['U1'].GetFPID().GetUniStringLibId()=='68020:CPGA-114_MC68020_RC'
sch=parse((P/'68020-4layer.kicad_sch').read_text())
symbols=children(child(sch,'lib_symbols'),'symbol')
cpu=next(s for s in symbols if s[1]=='68020:MC68020RC')
local=next(s for s in children(parse((P/'68020.kicad_sym').read_text()),'symbol') if s[1]=='MC68020RC')
pin_defs=lambda sym:{val(pin,'number'):(val(pin,'name'),str(pin[1])) for unit in children(sym,'symbol') for pin in children(unit,'pin')}
want={k:(r['Symbol name'],r['Electrical type']) for k,r in source.items()}
assert pin_defs(cpu)==pin_defs(local)==want
assert want['C1']==('~{RESET}','open_collector') and want['K2']==('~{HALT}','open_collector')
assert {r['Function'] for r in source.values() if r['Electrical type']=='output'}=={'BG','ECS','OCS','IPEND'}

connector=next(s for s in symbols if s[1]=='nuBoard:nuMezzanine_4x34')
names={k:v[0] for k,v in pin_defs(connector).items()}
assert len(names)==136 and sum(v=='GND' for v in names.values())==14
host=p.LoadBoard(str(H/'main-board/nuBoard.kicad_pcb'))
hf={f.GetReference():f for f in host.GetFootprints()}
for ref,offset,supply in [('J6',0,'VCC_TL'),('J7',34,'VCC_TR'),('J8',68,'VCC_BR'),('J5',102,'VCC_BL')]:
    for hp in hf[ref].Pads():
        dp=str(offset+35-int(hp.GetNumber()));net=hp.GetNetname()
        assert names[dp]==(supply if net=='VCC_DUT' else net.lstrip('/')),(ref,dp)
        if net=='GND':assert j[dp].GetNetname()=='GND'
assert j['68'].GetNetname()=='GND'
for num in ['34','35','69','103']:
    net=j[num].GetNetname();assert net.startswith('unconnected-') and nodes[net]=={('J1',num)}
    assert not any(x.GetNetname()==net for x in b.GetTracks())

rows=list(csv.DictReader((P/'pin-map.csv').open()))
assert len(rows)==114 and {r['PGA pin'] for r in rows}==set(u)
assign={r['Function']:r['Connector signal'] for r in rows if r['Function'] not in ['VCC','GND']}
assert len(assign)==91 and len(set(assign.values()))==91
for r in rows:
    pin=r['PGA pin'];net=r['Connector signal']
    assert u[pin].GetNetname()==('GND' if net=='GND' else '/'+net)
    if r['J1 pad']:assert j[r['J1 pad']].GetNetname()==u[pin].GetNetname()
bankfunctions={bank:{fn for fn,s in assign.items() if re.fullmatch(bank+'[0-7]',s)} for bank in [s+str(i) for s in 'TLBR' for i in range(3)]}
for bank,letter,start in [('R2','A',0),('T0','A',8),('T1','A',16),('T2','A',24),('R0','D',0),('B2','D',8),('B1','D',16),('B0','D',24)]:
    assert bankfunctions[bank]=={letter+str(i) for i in range(start,start+8)}
assert bankfunctions['L0']=={'FC0','FC1','FC2','RMC'}
assert bankfunctions['L2']=={'SIZ0','SIZ1','RW','AS','DS','DBEN'}
assert bankfunctions['R1']=={'ECS','OCS','IPEND','BG'}
assert bankfunctions['L1']=={'DSACK0','DSACK1','AVEC','BERR'}
assert {fn for fn,s in assign.items() if re.fullmatch('[TLBR]X[0-3]',s)}=={'RESET','HALT','BR','BGACK','IPL0','IPL1','IPL2','CDIS'}
assert assign['CLK']=='LCLK'
assert all(nodes[j[k].GetNetname()]=={('J1',k)} for k,n in names.items()
           if n not in assign.values() and re.fullmatch('[TLBR](X[0-3]|CLK)',n))
pulls=list(csv.DictReader((P/'unused-bank-pins.csv').open()));assert len(pulls)==4
for r in pulls:
    bank=r['Bank'];signals={bank+str(i) for i in range(8)}-set(assign.values())
    assert set(r['Signals'].split())==signals
    assert {names[pad] for pad in r['J1 pads'].split()}==signals
    assert nodes['/'+bank+'_UNUSED']=={('J1',pad) for pad in r['J1 pads'].split()}|{(r['Resistor'],'1')}
    assert expected[r['Resistor'],'2']=='GND' and fps[r['Resistor']].GetValue()=='47k'
    assert int(r['Host LOW mask'],16)==sum(1<<int(s[-1]) for s in signals)

tracks=[x for x in b.GetTracks() if not isinstance(x,p.PCB_VIA)]
vias=[x for x in b.GetTracks() if isinstance(x,p.PCB_VIA)]
assert b.GetCopperLayerCount()==4
assert all(x.GetLayer() in [p.F_Cu,p.B_Cu] and x.GetWidth()==200000 for x in tracks)
assert all(x.GetWidth(p.F_Cu)==500000 and x.GetDrillValue()==300000 for x in vias)
for ref,fp in fps.items():
    if not re.fullmatch('[RC][0-9]+',ref):continue
    expectedfp=('Resistor_SMD:R_0805_2012Metric_Pad1.20x1.40mm_HandSolder' if ref[0]=='R'
                else 'Capacitor_SMD:C_0805_2012Metric_Pad1.18x1.45mm_HandSolder')
    assert fp.GetFPID().GetUniStringLibId()==expectedfp and fp.GetLayer()==p.F_Cu
    x,y=p.ToMM(fp.GetPosition());assert abs(x-150.99)>19.0 or abs(y-96)>19.0
    for pad in fp.Pads():
        assert pad.GetAttribute()==p.PAD_ATTRIB_SMD and pad.GetDrillSize()==p.VECTOR2I(0,0)
        x,y=p.ToMM(pad.GetPosition());sx,sy=p.ToMM(pad.GetSize())
        shape=translate(rotate(box(-sx/2,-sy/2,sx/2,sy/2),-pad.GetOrientationDegrees(),origin=(0,0)),x,y)
        for v in vias:assert not shape.intersects(Point(p.ToMM(v.GetPosition())).buffer(.15)),(ref,pad.GetNumber(),'via in pad')
for i in cap_numbers:
    ref=f'C{i}';assert fps[ref].GetValue()==('100nF' if i<=10 else '47uF')
    assert expected[ref,'1']=='/VCC_TL' and expected[ref,'2']=='GND'
bom={}
for row in csv.DictReader((P/'bom.csv').open()):
    refs=row['References'].split();assert len(refs)==int(row['Quantity'])
    for ref in refs:
        assert ref not in bom;bom[ref]=row
        assert fps[ref].GetFPID().GetUniStringLibId()==row['Footprint'],ref
        assert fps[ref].GetValue()==row['Value'],ref
assert set(bom)==set(fps)
assert all(bom[f'C{i}']['MPN']=='C2012X5R1A476M125AC' for i in [11,13,15])
assert all(bom[f'C{i}']['MPN']=='CC0805KRX7R9BB104' for i in range(1,11))
assert all(bom[f'R{i}']['MPN']=='RC0805FR-0747KL' for i in range(1,5))
zones=list(b.Zones());assert len(zones)==2
assert {(z.GetLayer(),z.GetNetname()) for z in zones}=={(p.In2_Cu,'/VCC_TL'),(p.In1_Cu,'GND')}
assert all(z.GetIslandRemovalMode()==p.ISLAND_REMOVAL_MODE_ALWAYS for z in zones)
assert all(z.GetFilledPolysList(z.GetLayer()).OutlineCount()==1 for z in zones), 'Split internal plane'
stack=child(child(parse((P/'68020-4layer.kicad_pcb').read_text()),'setup'),'stackup')
stacklayers=children(stack,'layer')
assert [x[1] for x in stacklayers if val(x,'type')=='copper']==['F.Cu','In1.Cu','In2.Cu','B.Cu']
assert all(float(val(x,'thickness'))==.035 for x in stacklayers if val(x,'type')=='copper')
assert [float(val(x,'thickness')) for x in stacklayers if x[1].startswith('dielectric')]==[.2,1.06,.2]
# Alternative preserves the source circuit and signal routing.
source_board=p.LoadBoard(str(H/'68020/68020.kicad_pcb'))
def signals(board):
    return sorted((x.GetNetname(),x.GetLayer(),tuple(p.ToMM(x.GetStart())),tuple(p.ToMM(x.GetEnd())),x.GetWidth()) for x in board.GetTracks() if not isinstance(x,p.PCB_VIA) and x.GetNetname() not in ['GND','/VCC_TL'])
assert signals(b)==signals(source_board)
assert (P/'pin-map.csv').read_bytes()==(H/'68020/pin-map.csv').read_bytes()
assert (P/'bom.csv').read_bytes()==(H/'68020/bom.csv').read_bytes()
assert all(x.GetLength()<=p.FromMM(2.3) for x in tracks if x.GetNetname() in ['GND','/VCC_TL'])
erc=json.loads((P/'reports/erc.json').read_text());drc=json.loads((P/'reports/drc.json').read_text())
assert not any(s['violations'] for s in erc['sheets'])
assert not drc['violations'] and not drc['unconnected_items'] and not drc['schematic_parity']

# Direction profiles: keep CPU push-pull outputs away from host-driven groups.
data=['B0','B1','B2','R0'];tri=['R2','T0','T1','T2','L0','L2']
profiles={}
for phase in ['reset','idle','read8','read16','read32','write','interrupt_vector','autovector','coprocessor_read','coprocessor_write','retry_halt','takeover_observe','takeover_drive','takeover_return']:
    states={bank:('H' if bank=='L1' else 'D') for bank in bankfunctions}
    states.update({bank:'Z' for bank in data})
    if phase=='reset':states.update({bank:'Z' for bank in tri});states['R1']='Z'
    if phase in ['read8','interrupt_vector']:states['B0']='H'
    if phase=='read16':states.update({bank:'H' for bank in data[:2]})
    if phase in ['read32','coprocessor_read']:states.update({bank:'H' for bank in data})
    if phase in ['write','coprocessor_write']:states.update({bank:'D' for bank in data})
    if phase=='takeover_drive':states.update({bank:'H' for bank in data+tri})
    assert states['R1']!='H' and states['L1']=='H'
    for bank,state in states.items():
        if state=='H':assert not bankfunctions[bank]&{'ECS','OCS','IPEND','BG'}
    profiles[phase]=states
(P/'reports/bank-profiles.json').write_text(json.dumps({'host_firmware_implemented':False,'profiles':profiles},indent=2)+'\n')
result={'status':'layout_verified_bench_qualification_pending','dut':'MC68020RC16B','package':'RC CASE 791-01, PGA114 direct mount',
        'kicad_version':p.Version(),'supply_v':5,'copper_layers':4,'supported_clock_range_mhz':[8,16.67],
        'dut_pins_verified':114,'host_contacts_checked':136,'ground_contacts':14,
        'VCC_pins':10,'GND_pins':13,'signal_pins':91,'banks_used':12,'sidebands_used':8,
        'connector_and_outline_unchanged':True,'0805_passives':17,'track_segments':len(tracks),'vias':len(vias),
        'track_width_mm':.2,'via_diameter_mm':.5,'via_drill_mm':.3,
        'filled_regions':{b.GetLayerName(z.GetLayer()):z.GetFilledPolysList(z.GetLayer()).OutlineCount() for z in zones},
        'clock_track_length_mm':round(sum(x.GetLength()/1e6 for x in tracks if x.GetNetname()=='/LCLK'),3),
        'signal_routing_unchanged':True,'pin_map_and_bom_unchanged':True,
        'power_ground_fanouts':sum(x.GetNetname() in ['GND','/VCC_TL'] for x in tracks),
        'max_power_ground_fanout_mm':round(max(x.GetLength()/1e6 for x in tracks if x.GetNetname() in ['GND','/VCC_TL']),3),
        'bank_profiles_checked':len(profiles),'erc_violations':0,'drc_violations':0,'unrouted_connections':0,'schematic_parity_issues':0,
        'direct_interface_authorized':True,'guaranteed_HIGH_margin':False,'hardware_tested':False,'timing_qualified':False,
        'bulk_capacitance_at_bias_reviewed':True,'bulk_capacitance_at_bias_qualified':False}
(P/'reports/verification.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result,indent=2))
