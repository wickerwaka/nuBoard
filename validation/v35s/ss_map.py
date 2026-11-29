"""(Work order 55) The save state's map (fpga/v35s/core/v35/v35_ss_map.tsv), written from the core's
shift path order and the arrays' words.

    PYTHONPATH=host/src:. python3 -m validation.v35s.ss_map [--check]

The map is the host's view of the state (v35_ss.sv; the core README "Work order 55"):
  000h        the format word (5302h: magic 53h, version 02h), read-only
  001h ..     the shift path, 16 bits a word from its tail: word 001h bit 15 is the path's last
              register bit (v35_top's pck[1]), bit 14 the one before it, and so on to v35_eu's
              tmpa bit 0; the last word's low bits 0. CHAIN below is the path, segment by segment
              in the RTL's concatenation order (each segment's MSB nearer the tail)
  080h-0FFh   the register RAM: word {bank, slot[4:1]} (port A's copy names it; every copy is
              written)
  100h-115h   the SFR byte store's live bytes (v35_sfr SS_STO / SS_STM), two a word
  116h-117h   the port pins' keeper bits (v35_sfr `pins`: the bits a store can leave undriven)
Rows with index '-' name the bits of a SAVED element that are deliberately not in the state
(constant, or dead: no logic reads them), so that the map still accounts for every bit.
--check: the file in the tree equals what this writes (the unittest)."""

from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAP_FILE = ROOT / "fpga/v35s/core/v35/v35_ss_map.tsv"
FORMAT = 0x5302

# a field: (element, msb, lsb) of the element's bits in the path (MSB nearer the tail)
def F(name, w, lsb=0):
    return (name, lsb + w - 1, lsb)


SER = lambda c, io: ([F(f"sfr.{c}.tbf", 1), F(f"sfr.{c}.tb", 8), F(f"sfr.{c}.tbusy", 1),
                      F(f"sfr.{c}.tsh", 12), F(f"sfr.{c}.tn", 4), F(f"sfr.{c}.tc", 18)]
                     + ([F(f"sfr.{c}.tio", 1)] if io else []) + [F(f"sfr.{c}.txd", 1)]
                     + ([F(f"sfr.{c}.sck", 1), F(f"sfr.{c}.rsck", 1)] if io else [])
                     + [F(f"sfr.{c}.sr", 1), F(f"sfr.{c}.st", 1), F(f"sfr.{c}.se", 1),
                        F(f"sfr.{c}.rs", 3), F(f"sfr.{c}.rc", 18), F(f"sfr.{c}.rn", 4),
                        F(f"sfr.{c}.rsh", 9), F(f"sfr.{c}.rbf", 1), F(f"sfr.{c}.rerr", 3),
                        F(f"sfr.{c}.rx_l", 1), F(f"sfr.{c}.ct_l", 1), F(f"sfr.{c}.rxb", 8)])
# the path from its tail (MSB first): v35_top, v35_sfr (DMA, serial 1, serial 0, the time base,
# the timer, its own), v35_intc, v35_bus, v35_eu (the head: tmpa bit 0)
CHAIN = (
    [F("pck", 2), F("x_count", 3)]
    + [F("sfr.dma." + n, w) for n, w in (
        ("md0", 3), ("md1", 3), ("w", 2), ("edma", 2), ("go", 2), ("pend", 2), ("dfl", 2),
        ("rq_p", 2), ("pick", 1), ("arm", 2), ("act", 2), ("gate", 1), ("dm_v", 1), ("dic", 2),
        ("dic_p", 2), ("tk_ch", 1), ("tk_in", 1), ("tk_out", 1), ("tk_w", 1), ("tk_ps", 2),
        ("tk_pd", 2))]
    + SER("ser1", False) + SER("ser0", True)
    + [F("sfr.tbc.c", 20), F("sfr.tbc.tbf", 1)]
    + [F("sfr.timer.tm0", 16), F("sfr.timer.md0", 16), F("sfr.timer.tm1", 16),
       F("sfr.timer.md1", 16), ("sfr.timer.tmc0", 7, 2), ("sfr.timer.tmc0", 0, 0),
       ("sfr.timer.tmc1", 7, 6), F("sfr.timer.tf", 3), F("sfr.timer.q", 1),
       F("sfr.timer.s0", 1), F("sfr.timer.sm", 1), F("sfr.timer.s1", 1)]
    + [F("sfr.timer.gph", 3), F("sfr.timer.h12", 1), F("sfr.timer.t128", 7),
       F("sfr.timer.k128", 1)]
    + [F("sfr.h1", 1), F("sfr.hrq", 1)]
    + [F("sfr.otout", 1), F("sfr.ck", 1)]
    + [("sfr.prc", 6, 6), ("sfr.prc", 3, 0), F("sfr.rfm", 8), F("sfr.wtc", 16), F("sfr.idb", 8),
       F("sfr.sbf", 1)]
    # v35_intc: E, D, C, B, ak_q, fint_q, A
    + [F("intc." + n, 1) for n in ("brk_arm", "mi_arm", "nb_r", "ne", "ie_e", "mf", "mf_e",
                                   "ms_hlt", "tk_dm", "rs_hlt")]
    + [F("intc." + n, w) for n, w in (
        ("ir_h", 1), ("ir_int", 1), ("rq_c", 4), ("hw_c", 4), ("hb", 1), ("nmi_v", 1),
        ("i_wake", 1), ("sc", 4), ("sl", 2), ("dv", 1), ("ir_vec", 5), ("ir_i", 4), ("ir_l", 3),
        ("ir_bs", 1))]
    + [F("intc." + n, 1) for n in ("ie_q", "ie_dq", "rs_k", "rs_e", "eu_q", "int_q")]
    + [F("intc." + n, w) for n, w in (
        ("lv", 4), ("ic_if", 15), ("ispr", 8), ("nmi_p", 1), ("tk_k", 3), ("tk_i", 4),
        ("tk_l", 3), ("tk_vec", 5), ("tk_int", 1), ("tk_bs", 1), ("tk_lv", 3), ("tk_ms", 1),
        ("mc_ch", 3), ("ms_mode", 3), ("ms_dir", 1), ("ak_1", 1))]
    + [F("intc.ak_q", 1), F("intc.fint_q", 1)]
    + [F("intc.nd", 4), F("intc.idl[0]", 4), F("intc.idl[1]", 4), F("intc.idl[2]", 4)]
    + [F("bus.hold_e", 1), F("bus.hk", 1), F("bus.hlda_n", 1), F("bus.gph", 3), F("bus.hold", 1)]
    + [F("eu.psw", 16), F("eu.ta", 16)]
)
CHAIN_LEN = sum(m - l + 1 for _, m, l in CHAIN)
# the SFR byte store's live bytes (v35_sfr SS_STO / SS_STM, the same order): (offset, live bits)
ST_LIVE = [
    (0x00, 0xFF), (0x01, 0xFF), (0x02, 0x80), (0x08, 0xF0), (0x09, 0xF0), (0x0A, 0xF8),
    (0x10, 0xFF), (0x11, 0xFF), (0x12, 0xF6), (0x3B, 0x0F), (0x40, 0x55), (0x44, 0xF7),
    (0x45, 0xF7), (0x46, 0xF7), (0x4C, 0x77), (0x4D, 0x70), (0x4E, 0x70), (0x65, 0xF7),
    (0x66, 0xF7), (0x68, 0xFD), (0x69, 0x0F), (0x6A, 0xFF), (0x6C, 0xD7), (0x6D, 0xF0),
    (0x6E, 0xF1), (0x75, 0xF7), (0x76, 0xF7), (0x78, 0xFD), (0x79, 0x0F), (0x7A, 0xFF),
    (0x7C, 0xD7), (0x7D, 0xF0), (0x7E, 0xF1), (0x94, 0xF7), (0x95, 0xF7), (0x96, 0xF7),
    (0x9C, 0x77), (0x9D, 0x70), (0x9E, 0x70), (0xA0, 0x33), (0xA2, 0x33), (0xAC, 0x57),
    (0xAD, 0x50), (0xEC, 0x40)]
ST_BASE = 0x100
# the bits of SAVED elements not in the state: (element, msb, lsb)
NOT_SAVED = (
    [("sfr.pins", 31, 27), ("sfr.pins", 25, 23), ("sfr.pins", 19, 19), ("sfr.pins", 16, 16),
     ("sfr.pins", 10, 8), ("sfr.prc", 7, 7), ("sfr.prc", 5, 4), ("sfr.timer.tmc0", 1, 1),
     ("sfr.timer.tmc1", 5, 0), ("sfr.ser1.tio", 0, 0), ("sfr.ser1.sck", 0, 0),
     ("sfr.ser1.rsck", 0, 0)])


def runs(mask: int):
    """(lsb, width) of each run of 1 bits."""
    out, b = [], 0
    while b < 8:
        if mask >> b & 1:
            e = b
            while e < 8 and mask >> e & 1:
                e += 1
            out.append((b, e - b))
            b = e
        else:
            b += 1
    return out


def rows() -> list:
    """(index, lsb, width, element, element lsb) rows; index None for a NOT_SAVED row."""
    out = []
    pos = 0                                     # bits from the tail
    for name, msb, lsb in CHAIN:
        hi = msb
        while hi >= lsb:
            w, bit = 1 + pos // 16, 15 - pos % 16   # the element's bit hi lands at word w, bit
            n = min(hi - lsb + 1, bit + 1)          # bits down to this word's bit 0
            out.append((w, bit - n + 1, n, name, hi - n + 1))
            hi -= n
            pos += n
    for k in range(128):
        out.append((0x80 + k, 0, 8, f"regram.ae[{k}]", 0))
        out.append((0x80 + k, 8, 8, f"regram.ao[{k}]", 0))
    for j, (o, m) in enumerate(ST_LIVE):
        for b, w in runs(m):
            out.append((ST_BASE + j // 2, b + 8 * (j % 2), w, f"sfr.st[{o}]", b))
    # the pins' keeper bits (v35_sfr: held while the shift path moves, written through these words)
    k = ST_BASE + len(ST_LIVE) // 2
    for i, msb, lsb in ((k, 15, 11), (k, 7, 0), (k + 1, 26, 26), (k + 1, 22, 20), (k + 1, 18, 17)):
        out.append((i, lsb % 16, msb - lsb + 1, "sfr.pins", lsb))
    live = {o: m for o, m in ST_LIVE}
    for o in range(256):
        for b, w in runs(0xFF & ~live.get(o, 0)):
            out.append((None, 0, w, f"sfr.st[{o}]", b))
    for name, msb, lsb in NOT_SAVED:
        out.append((None, 0, msb - lsb + 1, name, lsb))
    return out


HEADER = """# (WO55) the save state's map, version 2 (format word 5302h at index 000h), written by
# validation/v35s/ss_map.py (do not edit by hand): one row a field of a state word. index (hex),
# lsb, width: the word's bits; element: the register's instance path under v35_top (an array
# element as name[k]); elsb: the element's bit that lands at lsb. 001h-{last:03X}h: the shift path
# ({n} bits from its tail, word 001h bit 15 first); 080h-0FFh: the register RAM; 100h-115h: the SFR
# byte store's live bytes; 116h-117h: the pins' keeper bits. Index '-': bits of a SAVED element that are not in the state (constant,
# or no logic reads them). Unlisted indexes read 0. Checked by validation/v35s/chains/test_v35_ss.py
# and in simulation by validation/v35s/sstate.py (the port's words against the registers).
"""


def text() -> str:
    rs = rows()
    last = max(i for i, *_ in rs if i is not None and i < 0x80)
    out = [HEADER.format(last=last, n=CHAIN_LEN), "index\tlsb\twidth\telement\telsb\n"]
    for i, l, w, e, el in rs:
        out.append(f"{'-' if i is None else format(i, '03X')}\t{l}\t{w}\t{e}\t{el}\n")
    return "".join(out)


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    t = text()
    if "--check" in argv:
        ok = MAP_FILE.read_text() == t
        print("up to date" if ok else "differs: run python3 -m validation.v35s.ss_map")
        return 0 if ok else 1
    MAP_FILE.write_text(t)
    print(f"{MAP_FILE}: chain {CHAIN_LEN} bits, {(CHAIN_LEN + 15) // 16} words")
    return 0


if __name__ == "__main__":
    sys.exit(main())
