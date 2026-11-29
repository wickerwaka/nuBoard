"""(Work order 55) The save state's proofs (simulation only), run through validation/v35s/sstate.py:

    sstate roundtrip --base DIR [--family F ...] [--per N] [--all F24 F30] [--jobs J] [--out FILE]
    sstate scramble  --base DIR [--family F ...] [--per N] [--all ...] [--jobs J] [--out FILE]
    sstate progrt MODULE [NAME ...] [--parks K] [--jobs J] [--out FILE]
    sstate decode FILE                      (a state file's words as the map's registers)

roundtrip (proof A): a corpus run A is parked at a pseudo-random clock (as `corpus`), its state and
the harness's environment written to a state file at the hold's first tick (+v35_ss_save), and it
runs on. A fresh core B runs ANOTHER corpus run (a different program, chosen by hash) and parks at
a clock of its own (every fifth: at its first instruction, straight from reset: `from_reset`),
loads A's file (+v35_ss_load: the words through the state port, the memory image and the
environment into the harness) and resumes. From the snapshot on, B's trace must equal A's record
for record (every bus cycle and pin record: address, data, flags, start and end ticks), A's writes
must equal the un-parked run's (the --base replays), and neither run may print `v35 chk` (the
IDLE class's checks at every park among them).

scramble (proof B): a corpus run parked as above, its words read and written back (+v35_ss_wb,
the reference), against the same run with every register that is not SAVED, IDLE, CONST, PORT or
SIMONLY (and the bits of SAVED registers the map leaves out) overwritten with random bits between
the read and the write-back (+v35_ss_scr=S): the two traces equal record for record.

progrt (proof C): the round trip over a program set (validation/v35s/<MODULE>.py: its programs,
their stimulus): per program K parks spread over the run and placed around the takes
(+v35_ss_takes: before a take, the request pending; after it, inside the service), B another
program of the set; the traces compared from the snapshot as above. Each park's state is decoded
(the map) and classed: in service (ISPR), request pending (an IF unmasked, NMI), DMA armed /
active, a timer counting, a serial frame in flight, HALT.

State file (D): `1 <index> <hex>` the 1024 port words, `2 <word> <hex>` the model lane's memory
(32768 words), `3 <item> <hex>` the harness's environment (validation/v35s/ss_gen.py ENV); written
by the harness (+v35_ss_save), read by it (+v35_ss_load); read_state_file / write_state_file here."""

from __future__ import annotations

import glob
import json
import os
import tempfile
import time
from collections import Counter
from pathlib import Path

from . import sstate
from .sstate import FLAG_PIN, ROOT, _h, lane, parse_err, park_tick, writes


# ------------------------------------------------------------------ (D) the state file
def read_state_file(path) -> dict:
    words, memory, env = [0] * 1024, [0] * 32768, {}
    for ln in Path(path).read_text().split("\n"):
        f = ln.split()
        if len(f) != 3:
            continue
        tag, idx, v = int(f[0]), int(f[1]), int(f[2], 16)
        if tag == 1:
            words[idx] = v
        elif tag == 2:
            memory[idx] = v
        elif tag == 3:
            env[idx] = v
    return dict(words=words, memory=memory, env=env)


def write_state_file(path, d: dict):
    with open(path, "w") as f:
        for k, v in enumerate(d["words"]):
            f.write(f"1 {k} {v:04x}\n")
        for k, v in enumerate(d["memory"]):
            f.write(f"2 {k} {v:04x}\n")
        for k, v in sorted(d["env"].items()):
            f.write(f"3 {k} {v:x}\n")


def decode_words(words: list) -> dict:
    """The map's registers from the port words: {element: value}."""
    out = {}
    for i, l, w, e, el in sstate.read_map():
        out[e] = out.get(e, 0) | (((words[i] >> l) & ((1 << w) - 1)) << el)
    return out


def park_kind(regs: dict) -> list:
    """The interesting facts of a park's state (proof C's classes)."""
    k = []
    if regs.get("intc.ispr", 0):
        k.append("in_service")
    if regs.get("intc.ir_h", 0) or regs.get("intc.nmi_p", 0) or regs.get("intc.nmi_v", 0) \
            or regs.get("intc.ic_if", 0) or regs.get("intc.nd", 0) \
            or any(regs.get(f"intc.idl[{j}]", 0) for j in range(3)):
        k.append("request_pending")
    if regs.get("sfr.dma.arm", 0) or regs.get("sfr.dma.act", 0) or regs.get("sfr.dma.go", 0) \
            or regs.get("sfr.dma.pend", 0) or regs.get("sfr.dma.dfl", 0):
        k.append("dma")
    t0, t1 = regs.get("sfr.timer.tmc0", 0), regs.get("sfr.timer.tmc1", 0)
    if (t0 & 0x80) or (t1 & 0x80) or (t0 & 0x20):
        k.append("timer_running")
        if ((t0 & 0x80) and regs.get("sfr.timer.tm0", 0xFFFF) <= 2) or \
                ((t1 & 0x80) and regs.get("sfr.timer.tm1", 0xFFFF) <= 2):
            k.append("timer_count_out_due")
    for c in ("ser0", "ser1"):
        if regs.get(f"sfr.{c}.tbusy", 0) or regs.get(f"sfr.{c}.rs", 0):
            k.append("serial_mid_frame")
            break
    if regs.get("intc.hb", 0) or regs.get("intc.ms_hlt", 0):
        k.append("halt")
    if regs.get("sfr.tbc.tbf", 0) or any(regs.get(f"sfr.{c}.{s}", 0) for c in ("ser0", "ser1")
                                         for s in ("sr", "st", "se")) or regs.get("sfr.timer.tf", 0):
        k.append("strobe_standing")
    return k


# ------------------------------------------------------------------ one simulation run
def _run_chain(chain_json, args, limit):
    from .chains.acquire import run_built
    from .chains.image import build_image
    from .chains.types import Chain
    chain = Chain.from_json(chain_json)
    fd, err = tempfile.mkstemp(prefix="ss-", suffix=".err")
    os.close(fd)
    tr, h = lane(args, err)
    try:
        rec = run_built(h, build_image(chain), "sim", limit)
    finally:
        tr.close()
    text = Path(err).read_text()
    os.unlink(err)
    return rec, parse_err(text), text


def _first_diff(a: list, b: list):
    for k, (x, y) in enumerate(zip(a, b)):
        if x != y:
            return k, x, y
    if len(a) != len(b):
        return min(len(a), len(b)), len(a), len(b)
    return None


def from_strobe(trace: list, p0, resume) -> int | None:
    """The index of the first strobed bus record at or after the resume's tick (the brief's "from the
    first strobe after resume": a pin record between the snapshot and it is the restore's own pin
    transition in B, the pins showing B's state until the resume's shift), from p0 on."""
    if p0 is None or not resume:
        return p0
    for k in range(p0, len(trace)):
        t = trace[k]
        if not t["flags"] & FLAG_PIN and t["flags"] & 0x80 and t["start"] >= resume[0]:
            return k
    return len(trace)


def rt_one(item) -> dict:
    """(proof A) one corpus round trip."""
    a_json, base_a, b_json, base_b, seed, hold, limit, from_reset = item
    t_a = park_tick(base_a, seed)
    t_b = 0 if from_reset else park_tick(base_b, f"{seed}/b")
    fd, sf = tempfile.mkstemp(prefix="ss-", suffix=".state")
    os.close(fd)
    started = time.monotonic()
    try:
        rec_a, e_a, _ = _run_chain(a_json, ["+v35_chk", f"+v35_ss_at={t_a}",
                                            f"+v35_ss_hold={hold}", f"+v35_ss_save={sf}"], limit)
        regs = {}
        if e_a["saved"]:
            regs = decode_words(read_state_file(sf + ".1")["words"])
        rec_b, e_b, _ = _run_chain(b_json, ["+v35_chk", f"+v35_ss_at={t_b}",
                                            f"+v35_ss_hold={hold}", f"+v35_ss_load={sf}"], limit)
    finally:
        for f in [sf] + glob.glob(sf + ".*"):
            os.unlink(f)
    ta, tb = rec_a["socket_trace"], rec_b["socket_trace"]
    p0 = e_a["saved"][0][2] if e_a["saved"] else None
    loaded = e_b["loaded"][0] if e_b["loaded"] else None
    ka, kb = from_strobe(ta, p0, e_a["resumes"]), from_strobe(tb, p0, e_b["resumes"])
    diff = None if p0 is None else _first_diff(ta[ka:], tb[kb:])
    wb, wa = writes(base_a["socket_trace"]), writes(ta)
    out = dict(id=a_json["id"], family=a_json["family"], b=b_json["id"], from_reset=from_reset,
               at=t_a, at_b=t_b, passed_a=rec_a["passed"], passed_b=rec_b["passed"],
               complete=rec_a["complete"] and rec_b["complete"],
               saved=bool(e_a["saved"]), loaded=loaded is not None,
               aligned=loaded is not None and e_a["saved"] and loaded[1:] == e_a["saved"][0][1:],
               records=None if p0 is None else len(ta) - ka, equal=diff is None and p0 is not None,
               first=None if diff is None else [diff[0], str(diff[1])[:200], str(diff[2])[:200]],
               writes_equal=wa == wb, parks_a=e_a["parks"], parks_b=e_b["parks"],
               resumes=(e_a["resumes"], e_b["resumes"]), chk=(e_a["chk"] + e_b["chk"])[:5],
               kind=park_kind(regs), idlep=[e_a["idlep"], e_b["idlep"]],
               seconds=round(time.monotonic() - started, 3))
    out["ok"] = bool(out["equal"] and out["writes_equal"] and out["passed_a"] and out["passed_b"]
                     and out["complete"] and out["aligned"] and not out["chk"]
                     and out["resumes"][0] == out["resumes"][1])
    return out


def scr_one(item) -> dict:
    """(proof B) one corpus run, scrambled against its write-back reference."""
    a_json, base_a, seed, hold, limit = item
    t = park_tick(base_a, seed)
    s = 1 + _h(seed, "scr", a_json["id"]) % 0x7FFFFFFE
    started = time.monotonic()
    rec_r, e_r, _ = _run_chain(a_json, ["+v35_chk", f"+v35_ss_at={t}", f"+v35_ss_hold={hold}",
                                        "+v35_ss_wb"], limit)
    rec_s, e_s, _ = _run_chain(a_json, ["+v35_chk", f"+v35_ss_at={t}", f"+v35_ss_hold={hold}",
                                        f"+v35_ss_scr={s}"], limit)
    tr, ts = rec_r["socket_trace"], rec_s["socket_trace"]
    diff = _first_diff(tr, ts)
    out = dict(id=a_json["id"], family=a_json["family"], at=t, seed=s, passed=rec_s["passed"],
               complete=rec_s["complete"] and rec_r["complete"], equal=diff is None,
               first=None if diff is None else [diff[0], str(diff[1])[:200], str(diff[2])[:200]],
               writes_equal=writes(tr) == writes(base_a["socket_trace"]),
               parks=len(e_s["parks"]), chk=(e_r["chk"] + e_s["chk"])[:5], idlep=[e_r["idlep"]],
               seconds=round(time.monotonic() - started, 3))
    out["ok"] = bool(out["equal"] and out["writes_equal"] and out["passed"] and out["complete"]
                     and out["parks"] and not out["chk"])
    return out


def _corpus_items(args, b_too: bool):
    from .chains.acquire import select_chains
    fams = args.family or sstate.FAM
    base = sstate.load_base(Path(args.base), set(sstate.FAM if b_too else fams))
    chains = select_chains(sstate.FAM if b_too else fams, None, None, None)
    by = {}
    for c in chains:
        by.setdefault(c.family, []).append(c)
    pool = sorted((c for c in chains if c.id in base), key=lambda c: _h(args.seed, "b", c.id))
    todo = []
    for f in fams:
        cs = sorted(by.get(f, []), key=lambda c: _h(args.seed, "pick", c.id))
        if f not in (args.all or []):
            cs = cs[:args.per]
        for c in cs:
            if c.id not in base:
                print(f"{c.id}: no base run in {args.base}", flush=True)
                continue
            if b_too:
                # B: another program (another family when there is one), by hash
                j = _h(args.seed, "bpick", c.id) % len(pool)
                while pool[j].id == c.id or (pool[j].family == c.family and len(by) > 1):
                    j = (j + 1) % len(pool)
                b = pool[j]
                todo.append((c.to_json(), base[c.id], b.to_json(), base[b.id], args.seed,
                             args.hold, args.limit, _h(args.seed, "reset", c.id) % 5 == 0))
            else:
                todo.append((c.to_json(), base[c.id], args.seed, args.hold, args.limit))
    return todo


def _pool_run(fn, todo, args, show):
    import multiprocessing
    print(f"{len(todo)} runs, {args.jobs} jobs", flush=True)
    out = open(args.out, "w") if args.out else None
    res = []
    with multiprocessing.get_context("fork").Pool(args.jobs) as pool:
        for r in pool.imap_unordered(fn, todo):
            res.append(r)
            if out:
                out.write(json.dumps(r) + "\n")
                out.flush()
            if not r["ok"]:
                print("  " + show(r), flush=True)
    return res


def roundtrip(args) -> int:
    todo = _corpus_items(args, True)
    res = _pool_run(rt_one, todo, args, lambda r: (
        f"{r['id']} <- {r['b']}{' (from reset)' if r['from_reset'] else ''}: A "
        f"{'PASS' if r['passed_a'] else 'FAIL'} B {'PASS' if r['passed_b'] else 'FAIL'} saved "
        f"{r['saved']} loaded {r['loaded']} aligned {r['aligned']} equal {r['equal']} {r['first']} "
        f"writes {r['writes_equal']} chk {r['chk']}"))
    rt_summary(res)
    return 0


def rt_summary(res):
    fam = Counter(r["family"] for r in res)
    ok = Counter(r["family"] for r in res if r["ok"])
    print("family runs round-trip-exact")
    for f in sstate.FAM:
        if fam[f]:
            print(f"{f} {fam[f]} {ok[f]}")
    fr = [r for r in res if r["from_reset"]]
    lat = sorted(p["clocks"] for r in fr for p in r["parks_b"][:1])
    print(f"all {len(res)} round trips: exact {sum(ok.values())}; records compared "
          f"{sum(r['records'] or 0 for r in res)}; B from reset {len(fr)} (exact "
          f"{sum(r['ok'] for r in fr)}), B after its own program {len(res) - len(fr)} (exact "
          f"{sum(r['ok'] for r in res if not r['from_reset'])}); chk lines "
          f"{sum(len(r['chk']) for r in res)}")
    if lat:
        print(f"park from reset (request at the reset exit): latency in CPU clocks max {lat[-1]}, "
              f"median {lat[len(lat) // 2]}, min {lat[0]}")
    kinds = Counter(k for r in res for k in r["kind"])
    print("park states: " + ", ".join(f"{k} {v}" for k, v in sorted(kinds.items())))
    idlep_summary(d for r in res for d in r.get("idlep", []))


def idlep_summary(dicts):
    """The IDLE class's `=P` elements: one value at every park of every run."""
    vals = {}
    n = 0
    for d in dicts:
        n += 1
        for e, v in d.items():
            vals.setdefault(e, Counter())[v] += 1
    many = {e: dict(c) for e, c in vals.items() if len(c) > 1}
    print(f"IDLE =P elements: {len(vals)} over {n} runs' first parks; with more than one value: "
          f"{len(many)} {many if many else ''}")


def scramble(args) -> int:
    todo = _corpus_items(args, False)
    res = _pool_run(scr_one, todo, args, lambda r: (
        f"{r['id']} at {r['at']} seed {r['seed']}: {'PASS' if r['passed'] else 'FAIL'} equal "
        f"{r['equal']} {r['first']} writes {r['writes_equal']} chk {r['chk']}"))
    fam = Counter(r["family"] for r in res)
    ok = Counter(r["family"] for r in res if r["ok"])
    print("family runs scramble-exact")
    for f in sstate.FAM:
        if fam[f]:
            print(f"{f} {fam[f]} {ok[f]}")
    print(f"all {len(res)} scrambled runs: exact {sum(ok.values())}; chk lines "
          f"{sum(len(r['chk']) for r in res)}")
    idlep_summary(d for r in res for d in r.get("idlep", []))
    return 0


# ------------------------------------------------------------------ (C) the program sets
def _prog_run(module: str, name: str, plus: list, limit=None) -> tuple:
    """One program of a set in the simulation with these plusargs: (the model lane's complete
    trace, the parsed stderr, the receipt). The module's own run_set does the run (its stimulus,
    its windows); its receipt is not saved."""
    import importlib
    from .chains import acquire
    from . import runner, periph, onchip, traps, intr, banks
    mod = importlib.import_module(f"validation.v35s.{module}")
    fd, err = tempfile.mkstemp(prefix="ss-", suffix=".err")
    os.close(fd)
    errf = open(err, "w")
    windows = []
    real_run, real_tr = runner.Harness.run, acquire.sim_transport
    saves = {m: m.save for m in {mod, periph, onchip, traps, intr, banks} if hasattr(m, "save")}

    def run(self, mode="socket", limit=50_000_000, capture_start=0):
        r = real_run(self, mode, limit, capture_start)
        windows.append(list(r["model_trace"]))
        return r

    def sim_transport(core="ucore", diag=False):
        import subprocess
        t = runner.SimulationTransport.__new__(runner.SimulationTransport)
        t.process = subprocess.Popen([str(acquire.V35_BINARY)] + plus, cwd=ROOT,
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errf)
        return t
    runner.Harness.run, acquire.sim_transport = run, sim_transport
    recs = []
    try:
        for m in saves:
            m.save = lambda *a, **k: None
        import contextlib
        import io
        with contextlib.redirect_stdout(io.StringIO()):
            recs = _run_set(module, mod, name)
    finally:
        runner.Harness.run, acquire.sim_transport = real_run, real_tr
        for m, s in saves.items():
            m.save = s
        errf.close()
    text = Path(err).read_text()
    os.unlink(err)
    trace = [t for w in windows for t in w]
    return trace, parse_err(text), (recs[0] if recs else {})


def _run_set(module, mod, name):
    """A program's sim as its set's own command runs it (validation/v35s/<module>.py main)."""
    from . import periph, dma, onchip
    if module in ("intr", "traps", "banks", "periph"):
        return mod.run_set([name], "sim", "-wo55")
    if module == "onchip":
        return onchip.run_sim([name], "-wo55")
    progs = mod.programs()
    if module == "dma":
        dma._with_dma_reads()
        dma._ready_stim(160)
    elif module == "prio":
        dma._with_dma_reads()
        dma._ready_stim(0)
    elif module == "serial":
        mod._keep_ticks()
    elif module == "haltsweep":
        dma._with_dma_reads()
        lim = (mod.ST_LIMIT if name.startswith("f5_hs_pstop") else mod.PF_LIMIT) \
            if getattr(progs[name], "pf", False) else 40_000_000
        return periph.run_set([name], "sim", "-wo55", progs, limit=lim)
    return periph.run_set([name], "sim", "-wo55", progs)


def _probe(item):
    module, name = item
    trace, e, rec = _prog_run(module, name, ["+v35_ss_takes"])
    if not trace:
        return name, 0, 0, []
    return name, trace[0]["start"], trace[-1]["start"], sorted(set(e["takes"]))


def pr_one(item) -> dict:
    module, a, b, t_a, t_b, hold = item
    fd, sf = tempfile.mkstemp(prefix="ss-", suffix=".state")
    os.close(fd)
    started = time.monotonic()
    try:
        ta, e_a, rec_a = _prog_run(module, a, ["+v35_chk", f"+v35_ss_at={t_a}",
                                               f"+v35_ss_hold={hold}", f"+v35_ss_save={sf}"])
        regs = decode_words(read_state_file(sf + ".1")["words"]) if e_a["saved"] else {}
        tb, e_b, rec_b = _prog_run(module, b, ["+v35_chk", f"+v35_ss_at={t_b}",
                                               f"+v35_ss_hold={hold}", f"+v35_ss_load={sf}"])
    finally:
        for f in [sf] + glob.glob(sf + ".*"):
            os.unlink(f)
    t0 = e_a["saved"][0][1] if e_a["saved"] else None       # the total count: the record index
    loaded = e_b["loaded"][0] if e_b["loaded"] else None
    ka, kb = from_strobe(ta, t0, e_a["resumes"]), from_strobe(tb, t0, e_b["resumes"])
    diff = None if t0 is None else _first_diff(ta[ka:], tb[kb:])
    out = dict(module=module, a=a, b=b, at=t_a, at_b=t_b, parked=bool(e_a["parks"]),
               saved=bool(e_a["saved"]), loaded=loaded is not None,
               aligned=loaded is not None and bool(e_a["saved"]) and loaded[1] == e_a["saved"][0][1],
               records=None if t0 is None else len(ta) - ka, equal=diff is None and t0 is not None,
               first=None if diff is None else [diff[0], str(diff[1])[:200], str(diff[2])[:200]],
               passed_a=rec_a.get("passed"), passed_b=rec_b.get("passed"),
               resumes=(e_a["resumes"], e_b["resumes"]), chk=(e_a["chk"] + e_b["chk"])[:5],
               how=[p["how"] for p in e_a["parks"]], kind=park_kind(regs),
               idlep=[e_a["idlep"], e_b["idlep"]],
               seconds=round(time.monotonic() - started, 3))
    out["ok"] = bool(out["equal"] and out["aligned"] and not out["chk"]
                     and out["resumes"][0] == out["resumes"][1])
    return out


def progrt(args) -> int:
    import importlib
    import re
    mod = importlib.import_module(f"validation.v35s.{args.module}")
    progs = mod.programs()
    names = args.names or [n for n, p in progs.items() if getattr(p, "gate", True)]
    # the un-parked runs: each program's length and its takes
    import multiprocessing
    with multiprocessing.get_context("fork").Pool(args.jobs) as pool:
        probes = pool.map(_probe, [(args.module, n) for n in names])
    span = {n: (lo, end, takes) for n, lo, end, takes in probes if end > lo}
    plan = []
    for n in names:
        if n not in span:
            print(f"{n}: no un-parked trace", flush=True)
            continue
        lo, end, takes = span[n]
        ticks = set()
        for j in range(args.parks):
            ticks.add(lo + (end - lo) * (2 * j + 1) // (2 * args.parks))
        for t in takes[:: max(1, len(takes) // args.takes)][:args.takes]:
            ticks.update({max(lo, t - 100), t + 60})
        others = [m for m in names if m != n and m in span] or [n]
        for j, t in enumerate(sorted(t for t in ticks if lo <= t < end)):
            b = others[_h(args.seed, n, j) % len(others)]
            # B's park: from reset (every fourth), else early in its own run
            blo, bend, _ = span[b]
            tb = 0 if j % 4 == 3 else blo + _h(args.seed, n, b, t) % max(1, (bend - blo) // 3)
            plan.append((args.module, n, b, t, tb, args.hold))
    items = plan
    res = _pool_run(pr_one, items, args, lambda r: (
        f"{r['module']} {r['a']} at {r['at']} <- {r['b']} at {r['at_b']}: saved {r['saved']} "
        f"loaded {r['loaded']} aligned {r['aligned']} equal {r['equal']} {r['first']} chk {r['chk']}"))
    by = Counter(r["a"] for r in res)
    ok = Counter(r["a"] for r in res if r["ok"])
    for n in names:
        if by[n]:
            print(f"{args.module} {n} {by[n]} {ok[n]}")
    kinds = Counter(k for r in res for k in r["kind"])
    print(f"{args.module}: {len(res)} round trips, exact {sum(ok.values())}; records compared "
          f"{sum(r['records'] or 0 for r in res)}; park states: "
          + ", ".join(f"{k} {v}" for k, v in sorted(kinds.items())))
    idlep_summary(d for r in res for d in r.get("idlep", []))
    return 0


def decode(args) -> int:
    d = read_state_file(args.file)
    for e, v in decode_words(d["words"]).items():
        print(f"{e} {v:x}")
    return 0
