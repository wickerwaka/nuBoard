`timescale 1ns/1ps

// V35 loader: the opcode staging register, the pop port and the instruction decode.
//
// Every pop takes the queue's window directly (its stored bytes, this clock's delivery bypassed);
// the queue's `pop_n` is the pops. A microinstruction that pops an operand byte (the ModR/M byte,
// an immediate, a displacement, a port number: one a word) takes the queue's head byte into its
// register at the word's end; with no byte in the queue the word stalls (`q_stall`). The E word
// pops the next opcode from the staging register `s` into the opcode register; with the staging
// register empty it stalls.
//
// The staging register is loaded from the queue's head when it is empty and the running
// instruction has no byte left to pop (`need` = 0): the byte after the instruction's last is the
// next opcode. `need` is the instruction's bytes still to pop: loaded at the E pop from the
// popped opcode's decode (its ModR/M byte and its immediate or displacement bytes), extended at
// the ModR/M byte's pop by its displacement and the group's immediate (v35_umodrm) and at the 0F
// page's second byte's pop (v35_upage), counted down by each pop.
//
// The dispatch's target for a ModR/M memory cell is the EA head of the registered ModR/M byte's
// mode, called with the routine's entry as the return (dcall, dret): mod 01 one displacement pop,
// mod 10 and the direct form two. The choice reads the mode's bits and the cell's decode bits only.
//
// Two ticks: tick A decides the pops and the staging load (`pop_n`) from registers and the
// sequencer's tick-A word; the ce_a update reads tick A's decisions and the queue's head bytes
// through the ce_b registers. The outcomes on the queue's port are registers selected by the
// registered stall outcome and the head byte's z1; the head byte enters through its tag (stored
// by the queue beside the byte) or, for the delivered word, through its decode in tick A.
//
// `opc` is the running instruction's opcode (the word after E still runs the last one's acts
// while `op` holds the next); `mp` is the ModR/M byte the E word popped (`modrm` loads from it at
// the dispatch, as fmt and opc do); `s_ip` is the staged opcode's offset.
// Quartus 17.1 reads one import in a module header, so the imports sit in $unit scope
// verilator lint_off IMPORTSTAR
import v35_front_pkg::*;
import v35_pkg::*;
// verilator lint_on IMPORTSTAR
module v35_loader
(
    input  wire        clk,
    input  wire        reset_n,
    input  wire        ce_a,
    input  wire        ce_b,
    // the queue's port
    input  wire [7:0]  qv0,
    input  wire [7:0]  qv1,
    input  wire [2:0]  q_avail,
    input  wire [2:0]  q_stored,        // the queue's stored bytes (the load's source)
    // the queue's registered facts for the head byte's decode: its first stored byte and the
    // in-flight word's parity; with the delivered word (the bus unit's datum register) they are
    // the head byte's candidates, q_stored its select
    input  wire [7:0]  h_q0,
    input  wire        h_odd,
    input  wire [15:0] h_dlv,
    input  wire [15:0] h_dlv_nx,        // tick B: h_dlv's next value and its load (the bus
    input  wire        h_dlv_ld,        //   unit's datum register's D and enable)
    // the byte tags (`bt_f`, below): the queue's stored one of its first stored byte; the delivered
    // word's, formed here on the delivery clock and stored by the queue beside the bytes (high
    // byte's, low byte's)
    input  wire [QTAG_W-1:0] h_q0t,
    output wire [2*QTAG_W-1:0] dlv_tag,
    // secure mode: the queue's table reading of its two head bytes ({T[qv1], T[qv0]}, block RAM
    // read data: valid in tick A) and PSW.MD (1 normal mode, 0 secure mode). The staging load
    // takes the table's byte in secure mode
    input  wire [15:0] tq,
    input  wire        psw_md,
    output wire [1:0]  pop_n,           // the bytes leaving the queue's head (tick A):
                                        //   an operand pop, the staging load (0 to 2)
    input  wire [15:0] q_ip,            // the queue's head byte's offset in PS (hip)
    input  wire        flush_w,         // the word's FLUSH (a register; the loader
                                        //   forms `flush` = ex && flush_w itself)
    // the sequencer (tick A)
    input  wire        ex,
    input  v35_pop_e   pop,
    input  wire        e_pop,           // the word is an E word
    input  wire        dispm,           // the word is a DISPM word
    input  wire        e_rep,           // the E word re-enters the REP page (ea=REP; a register)
    input  wire        e_pfx,           // the E word is a prefix's (pfx: a register)
    input  wire        e_rep_nx,        // ... the next word's (tick B)
    output wire        q_stall,         // the word's pop finds no byte (stall q)
    // the registers
    output reg  [7:0]  opc,             // the running instruction's opcode (loaded with fmt)
    output reg  [7:0]  modrm,
    output reg  [7:0]  il,
    output reg  [7:0]  ih,
    output reg  [7:0]  dl,
    output reg  [7:0]  dh,
    output v35_udec_t  fmt,             // the running instruction's format (registered)
    // tick B: the values opc, modrm and fmt load at the coming ce_a (the datapath's early register
    // read forms the next word's read address from them)
    output wire [7:0]  opc_nx,
    output wire [7:0]  modrm_nx,
    output v35_udec_t  fmt_nx,
    output reg  [2:0]  op3,
    output v35_udecm_t dec2,            // tick A: v35_udec2(op, the byte this word pops)
    output wire [2:0]  len,             // tick A: the bytes still to pop after this clock (LEN)
    output wire [UADDR_W-1:0] dent,     // tick A: the DISP word's target
    output wire        dcall,           // tick A: ... an EA head, called: the return is dret
    output wire [UADDR_W-1:0] dret,     // tick A: ... the routine's entry (the head's return)
    // the EAC word (a 0F form's ModR/M byte popped by a routine word): the byte's mode (tick A,
    // from the byte popped): register mode (the routine's register path), and for a memory mode
    // the EA head to call
    output wire        ec_reg,
    output wire        ec_call,
    output wire [UADDR_W-1:0] ec_head,
    // tick B: the next values of the stall's loader facts (for the sequencer's registered stall),
    // from the next word's pop fields and the queue's and the bus unit's next state
    input  v35_pop_e   pop_nx,
    input  wire        e_pop_nx,
    input  wire [2:0]  q_stored_nx,
    input  wire        q_odd_nx,
    input  wire        q_discard_nx,
    input  wire        q_dlv_nx,        // a fetched word is delivered on the next clock
    input  wire        flush_w_nx,      // the next word's FLUSH, its DISPM
    input  wire        dispm_nx,
    output wire        q_stall_nx,
    // the releases from the queue's occupancy (bytes fetched and not yet released): the word's
    // (`ro` the next opcode, `rl` operand bytes; ro_nx the next word's, tick B: the staging wait)
    // and the ModR/M byte's on the first word after the dispatch (`mra`), counted into `rls`
    input  wire        ro,
    input  v35_rl_e    rl,
    input  wire        ro_nx,
    // the word is the dispatch (the sequencer's registered derived bit; tick B: the next word's):
    // a release on the dispatch word releases the opcode the E word popped and never waits for the
    // staging register; the dispatch executing (`disp`) is ex && w_disp
    input  wire        w_disp,
    input  wire        w_disp_nx,
    // this clock's releases (tick A) to the queue, which owns the occupancy
    output wire [2:0]  rls,
    // tick B: the instruction stream's facts for the next clock's boundary, to the bus unit's
    // pacing (v35_sf_t): the decode lead (short of it, ld; ending, le), a ModR/M opcode (three
    // bytes behind it), HALT released and not yet run, and the next word releasing a staged HALT
    output v35_sf_t    sf_nx,
    input  wire        wl_b,            // the last byte cycle of the EU's write granted now
    // HALT: the word is a halt word; HALT released and not yet run (`hp`, to sf_nx), and a ce_b
    // register of it for the EU (a request posted then is granted a clock later)
    input  wire        w_halt,
    output reg         hp_b,
    input  wire        brki,            // PSW.BRKI (the EU's register): the I/O trap's dispatch
    output reg  [15:0] ins_ip,          // the instruction's start: the offset of the opcode the
                                        //   E word popped, kept through a segment prefix (its first
                                        //   prefix's offset: the I/O and FPO traps push it)
    output wire [15:0] ip               // the instruction pointer (registers): the offset of
                                        //   the byte after the last the routine popped
);
    // declared first: Quartus reads a name only after its declaration
    v35_udec_t dec1;
    typedef struct packed {
        logic [UADDR_W-1:0] ent, ret;
        logic               call, trap, eab, io;
        logic [2:0]         op3;        // the second level's op3 and w of (op, mp)
        logic               w;
    } v35_dsp_t;
    v35_dsp_t  df = '0;
    v35_udec_t d1_nx;
    // the word executing a FLUSH, the dispatch executing (ex: the sequencer's registered stall
    // outcome; the word's bits registers)
    wire       flush = ex && flush_w;
    wire       disp = ex && w_disp;
    reg        s_v = 1'b0;
    reg [7:0]  s_b = 8'h00;
    reg [7:0]  op = 8'h00;              // the opcode the E word popped (the decode's input)
    // the offset in PS of the staged opcode: the instruction pointer a transfer reads (SR_PC)
    // while the slot holds it (else the queue's head offset, q_ip)
    reg [15:0] s_ip = 16'd0;
    reg [2:0]  need = 3'd0;
    reg [7:0]  mp = 8'h00;              // the ModR/M byte the E word popped (the next instruction's)
    initial begin
        ins_ip = 16'd0;
        opc = 8'h00;
        modrm = 8'h00;
        il = 8'h00;
        ih = 8'h00;
        dl = 8'h00;
        dh = 8'h00;
        fmt = '0;
        op3 = 3'd0;
    end

    // ------------------------------------------------------------ tick A
    wire       wants_op = pop != PP_NONE && pop != PP_RD;     // PP_RD pops nothing
    // the bytes the pops can take (sn below) as a function of the window's count: the same
    // expression for this clock and the next
    function automatic logic [1:0] sn_f(input logic [2:0] av);
        sn_f = av >= 3'd2 ? 2'd2 : 2'(av);
    endfunction
    wire [7:0] sb0 = qv0;
    wire [7:0] sb1 = qv1;
    wire [1:0] sn = sn_f(q_avail);
    // The E word pops the staging register's opcode and, when the opcode has one, its second byte
    // from the queue's head: a ModR/M byte, a 0F page's second byte, or (the decode's e2) a short
    // transfer's displacement (into IL). An E word with ea=REP pops the staged opcode alone (the
    // REP page's second byte stays in the queue for the cell's routine); a REP prefix (the
    // decode's rp) pops alone too: its routine pops the string opcode with its own E word.
    // The staging register's decode is a register beside it (`ds`: v35_udec1 of the byte loaded
    // into s_b, decoded in tick B and loaded with s_b at ce_a); ds is v35_udec1(s_b) whenever s_v,
    // and nothing reads it without s_v (the E pop stalls on an empty slot)
    v35_udec_t ds = v35_udec1(8'h00);       // v35_udec1(s_b) from the start
    wire       ds2 = (ds.has_modrm || ds.e2 || (ds.pg && !ds.rp)) && !e_rep;   // the 0F page's second byte
    assign q_stall = (wants_op && sn == 2'd0)
                     || (e_pop && (!s_v || (ds2 && sn == 2'd0)))
                     || (ro && !s_v && !w_disp);    // a release of the staged opcode with none staged
    // the lookups the function reads (registers and the queue's head byte: early in tick A)
    wire       o1 = wants_op && !flush_w;
    wire       m1 = e_pop && ds2;
    wire [2:0] t1 = (o1 ? 3'd1 : 3'd0) - need;
    function automatic logic z1_f(input logic [2:0] us, input logic [2:0] uo, input logic [2:0] ug);
        z1_f = flush_w
               || ((m1 && ds.e2) ? ds.len - 3'd1 == t1
                 : (m1 && ds.pg) ? ug == t1
                 : m1 ? us == t1 - ds.len
                 : e_pop ? ds.len == t1
                 : (o1 && pop == PP_MODRM) ? uo == t1
                 : (o1 && dispm && !dec1.has_modrm) ? ug == t1 : t1 == 3'd0);
    endfunction
    // The head byte's lookups formed per candidate source before the head select: `hd_f` of each
    // candidate (the queue's first stored byte, the delivered word's two bytes), selected by the
    // registered facts that select the byte itself. The selected lookups are hd_f(sb0) on every
    // clock (`+v35_chk`); no lookup sits behind the select
    typedef struct packed {
        logic [2:0] umr_s, umr_o, upg;
        logic       ecr, ecc;
        logic [UADDR_W-1:0] ech;
        logic       z;              // z1's compare for this byte (below)
    } v35_hd_t;
    // The head byte's facts of the byte alone are its tag (`bt_f`): the ModR/M byte's displacement
    // bytes (v35_umdsp), its reg field being 0 or 1 (mb[5:4] == 0), the 0F page's second byte's
    // added bytes (v35_upage) and the direct form (mod 00 rm 110). The tag is formed on the
    // delivered word on its delivery clock and stored by the queue beside each byte (opaque bits
    // to the queue). The opcode's share of v35_umodrm (the form's immediate bytes) is a register
    // beside s_b (`ims`) and beside op (`imo`), loaded with them. So umodrm(s_b, b) is
    // dsp(tag) + ims[r01(tag)] and no decode table sits between a stored candidate and z; the
    // delivered word's two bytes are decoded in tick A.
    typedef struct packed {
        logic [1:0] dsp;
        logic       r01;
        logic [1:0] upg;
        logic       edir;
    } v35_btag_t;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic v35_btag_t bt_f(input logic [7:0] b);
        logic [2:0] d, g;
        d = v35_umdsp(b);
        g = v35_upage(b);
        bt_f.dsp = d[1:0];
        bt_f.r01 = b[5:4] == 2'd0;
        bt_f.upg = g[1:0];
        bt_f.edir = b[7:6] == 2'd0 && b[2:0] == 3'd6;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    // the opcode's share: {v35_umimm(o, 1), v35_umimm(o, 0)}
    function automatic logic [5:0] im_f(input logic [7:0] o);
        im_f = {v35_umimm(o, 1'b1), v35_umimm(o, 1'b0)};
    endfunction
    reg [5:0]  ims = 6'd0, imo = 6'd0;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic v35_hd_t hd_f(input logic [7:0] b, input v35_btag_t t, input logic eab);
        hd_f.umr_s = {1'b0, t.dsp} + (t.r01 ? ims[5:3] : ims[2:0]);
        hd_f.umr_o = {1'b0, t.dsp} + (t.r01 ? imo[5:3] : imo[2:0]);
        hd_f.upg = {1'b0, t.upg};
        hd_f.ecr = b[7:6] == 2'd3;
        // The EAC word's two head sets by the cell's eab: the bare heads (ea8 / ead: the pops,
        // each releasing its byte; mod 00 enters the add) or the hold heads (eas0 / eas8 / eas16,
        // ea=s: two words in every mode, the displacement popped and not released, released later
        // by the routine's PP_RD word)
        hd_f.ecc = !hd_f.ecr && (b[7:6] != 2'd0 || t.edir || eab);
        hd_f.ech = b[7:6] == 2'd1 ? (eab ? UROM_EAS8 : UROM_EA8)
                 : (b[7:6] == 2'd2 || t.edir) ? (eab ? UROM_EAS16 : UROM_EAD)
                 : UROM_EAS0;
        hd_f.z = z1_f(hd_f.umr_s, hd_f.umr_o, hd_f.upg);
    endfunction
`ifndef SYNTHESIS
    // the reference (`+v35_chk`): the facts from the tables on the byte itself
    function automatic v35_hd_t hd_ref(input logic [7:0] b, input logic eab);
        logic edir;
        hd_ref.umr_s = v35_umodrm(s_b, b);
        hd_ref.umr_o = v35_umodrm(op, b);
        hd_ref.upg = v35_upage(b);
        edir = b[7:6] == 2'd0 && b[2:0] == 3'd6;
        hd_ref.ecr = b[7:6] == 2'd3;
        hd_ref.ecc = !hd_ref.ecr && (b[7:6] != 2'd0 || edir || eab);
        hd_ref.ech = b[7:6] == 2'd1 ? (eab ? UROM_EAS8 : UROM_EA8)
                   : (b[7:6] == 2'd2 || edir) ? (eab ? UROM_EAS16 : UROM_EAD)
                   : UROM_EAS0;
        hd_ref.z = z1_f(hd_ref.umr_s, hd_ref.umr_o, hd_ref.upg);
    endfunction
`endif
    /* verilator lint_on UNUSEDSIGNAL */
    // The delivered word's tags are a register beside the bus unit's datum register, loaded with
    // the same enable from the same next value, so no decode table sits between the delivered
    // word and z1: tg_lo / tg_hi are bt_f(h_dlv) on every clock (the datum register starts at
    // FFFFh, bt_f(FFh) = 6'b000010)
    v35_btag_t tg_lo = v35_btag_t'(6'b000010), tg_hi = v35_btag_t'(6'b000010);
    always @(posedge clk) begin
        if (h_dlv_ld) begin
            tg_lo <= bt_f(h_dlv_nx[7:0]);
            tg_hi <= bt_f(h_dlv_nx[15:8]);
        end
    end
    assign dlv_tag = {tg_hi, tg_lo};
    // the head byte's source: 0 the queue's first stored byte, 2 / 3 the delivered word's low /
    // high byte (stored bytes first, then the arrival at its parity)
    wire [2:0] hs = q_stored != 3'd0 ? 3'd0 : h_odd ? 3'd3 : 3'd2;
    v35_hd_t hd0, hd2, hd3, hh;
    assign hh = hs == 3'd0 ? hd0 : hs == 3'd2 ? hd2 : hd3;
    wire [2:0] umr_s = hh.umr_s;
    wire [2:0] umr_o = hh.umr_o;
    wire [2:0] upg_s = hh.upg;
    // Tick A's pops, the staging load and the room facts as a function of the sequencer's late bit
    // `ex` (and the FLUSH it gates): `ta(x, fl)` is the code below with ex = x and flush = fl,
    // every other input a register or a register's lookup; the outputs are
    // `ex ? ta(1, flush_w) : ta(0, 0)`, the late bit selecting last
    typedef struct packed {
        logic       opop, epop, mpop, sload;
        logic [1:0] np;
        logic [2:0] need_n, rd;
    } v35_lta_t;
    // the function's register inputs (and the head byte's lookups, read by need_n only) as a
    // struct: `ln` the facts as they stand, `lx` their next values (tick B)
    typedef struct packed {
        logic       wants_op, e_pop, dispm, d1hm, ds2;
        v35_pop_e   pop;
        // the decode's len / e2 / pg as flat members, not the decode struct: Quartus 17
        // mis-synthesizes a nested member read of a function's struct argument
        logic [2:0] ds_len;
        logic       ds_e2, ds_pg;
        logic [2:0] need, umr_s, umr_o, upg_s;
        logic       s_v;
        logic [1:0] sn;
    } v35_lin_t;
    // z: the bytes still owed after this clock are none (need_n == 0), passed in so that the queue
    // head's decode (the one late input of the ex = 1 case) selects between two outcomes formed
    // early
    function automatic v35_lta_t ta(input logic x, input logic fl, input logic z,
                                    input v35_lin_t L);
        logic [2:0] add;
        logic       s_left;
        ta.opop = x && L.wants_op && !fl;
        ta.epop = x && L.e_pop;
        ta.mpop = ta.epop && L.ds2;               // ... and its second byte
        add = (ta.mpop && L.ds_e2) ? L.ds_len - 3'd1
            : (ta.mpop && L.ds_pg) ? L.upg_s        // the second byte's ModR/M and immediate
            : ta.mpop ? L.ds_len + L.umr_s
            : ta.epop ? L.ds_len
            : (ta.opop && L.pop == PP_MODRM) ? L.umr_o
            : (ta.opop && L.dispm && !L.d1hm) ? L.upg_s : 3'd0;
        ta.need_n = fl ? 3'd0 : L.need + add - (ta.opop ? 3'd1 : 3'd0);
        s_left = L.s_v && !ta.epop;
        // the staging load on the E word's ModR/M pop's clock
        ta.sload = !fl && !s_left && z
                   && L.sn > ((ta.opop || ta.mpop) ? 2'd1 : 2'd0);
        // the bytes popped this clock (an operand or the E word's ModR/M byte, the staging load)
        ta.np = ((ta.opop || ta.mpop) ? 2'd1 : 2'd0) + (ta.sload ? 2'd1 : 2'd0);
        // the queue's port: the bytes leaving its storage
        ta.rd = {1'b0, ta.np};
    endfunction
    v35_lta_t lt0, lt1, ltx;
    // z for ex = 1: need + add - opop == 0 (3 bits) is add == opop - need, each case's add
    // compared with that early target (the head byte's lookups compared, not summed)
    wire       z1 = hh.z;
    v35_lin_t  ln;
    always_comb begin
        ln.wants_op = wants_op;
        ln.e_pop = e_pop;
        ln.dispm = dispm;
        ln.d1hm = dec1.has_modrm;
        ln.ds2 = ds2;
        ln.pop = pop;
        ln.ds_len = ds.len; ln.ds_e2 = ds.e2; ln.ds_pg = ds.pg;
        ln.need = need;
        ln.umr_s = umr_s;
        ln.umr_o = umr_o;
        ln.upg_s = upg_s;
        ln.s_v = s_v;
        ln.sn = sn;
    end
    assign lt0 = ta(1'b0, 1'b0, need == 3'd0, ln);
    assign lt1 = z1 ? ta(1'b1, flush_w, 1'b1, ln) : ta(1'b1, flush_w, 1'b0, ln);
    assign ltx = ex ? lt1 : lt0;
    // The outcomes the queue's port and the pops read: each of ta(1, flush_w, 1), ta(1, flush_w,
    // 0) and ta(0, 0, need == 0) reads registered state only, so each is a ce_a register loaded
    // with ta of the facts' next values (`lx`, tick B). Tick A selects them by the registered
    // stall outcome (ex) and z1 (the head byte's compare, the one content-dependent input):
    // `ex ? (z1 ? lr1 : lr0) : lrx` equals ltx's on every clock
    typedef struct packed {
        logic [2:0] rd;
        logic       opop, mpop, epop;
    } v35_lrg_t;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic v35_lrg_t lrg_f(input v35_lta_t t);
        lrg_f.rd = t.rd;
        lrg_f.opop = t.opop;
        lrg_f.mpop = t.mpop;
        lrg_f.epop = t.epop;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    v35_lrg_t  lr1 = '0, lr0 = '0, lrx = '0;
    v35_lrg_t  lrs, lrv;
    // z1 for these selects: z1_f's cases and targets read registered state only, so they are a
    // register (`zc`, loaded with zc_f of the next values); the head byte enters only through its
    // tag (dsp, r01, upg): z1 is
    //   k || dsp == (r01 ? a1 : a0) || upg == g   (a1, a0, g: 3 when nothing matches)
    // `zt_f` is that compare for one candidate. z1f is hh.z on every clock
    typedef struct packed {
        logic       k;
        logic [1:0] a1, a0;         // the dsp value that matches for r01 = 1 / 0 (3: none)
        logic [1:0] g;              // the upg value that matches (3 with t1 = 3; gv: any)
        logic       gv;
    } v35_zc_t;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic v35_zc_t zc_f(input v35_lin_t l, input logic fw, input logic [5:0] s6,
                                     input logic [5:0] o6);
        logic       zo1, zm1, ce2, cpg, cus, cep, cuo, cug, cu;
        logic [2:0] zt1, ts, i1, i0, za1, za0;
        zo1 = l.wants_op && !fw;
        zm1 = l.e_pop && l.ds2;
        zt1 = (zo1 ? 3'd1 : 3'd0) - l.need;
        ce2 = zm1 && l.ds_e2;
        cpg = zm1 && !l.ds_e2 && l.ds_pg;
        cus = zm1 && !l.ds_e2 && !l.ds_pg;
        cep = !zm1 && l.e_pop;
        cuo = !zm1 && !l.e_pop && zo1 && l.pop == PP_MODRM;
        cug = !zm1 && !l.e_pop && !(zo1 && l.pop == PP_MODRM) && zo1 && l.dispm && !l.d1hm;
        zc_f.k = fw || (ce2 && l.ds_len - 3'd1 == zt1) || (cep && l.ds_len == zt1)
                 || (!zm1 && !l.e_pop && !(zo1 && l.pop == PP_MODRM)
                     && !(zo1 && l.dispm && !l.d1hm) && zt1 == 3'd0);
        cu = !fw && (cus || cuo);
        ts = cus ? zt1 - l.ds_len : zt1;
        i1 = cus ? s6[5:3] : o6[5:3];
        i0 = cus ? s6[2:0] : o6[2:0];
        za1 = ts - i1;
        za0 = ts - i0;
        zc_f.a1 = (cu && za1 <= 3'd2) ? za1[1:0] : 2'd3;
        zc_f.a0 = (cu && za0 <= 3'd2) ? za0[1:0] : 2'd3;
        zc_f.gv = !fw && (cpg || cug) && zt1 <= 3'd3;
        zc_f.g = zt1[1:0];
    endfunction
    function automatic logic zt_f(input v35_zc_t c, input v35_btag_t t);
        zt_f = c.k || (t.dsp == (t.r01 ? c.a1 : c.a0)) || (c.gv && t.upg == c.g);
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    v35_zc_t   zc = '0;
    // the head byte's candidates (hs, above): the stored one's compare from its tag, each of the
    // delivered word's bytes compared, the head select last
    wire       z_st = zt_f(zc, v35_btag_t'(h_q0t));
    wire       z_lo = zt_f(zc, tg_lo);
    wire       z_hi = zt_f(zc, tg_hi);
    (* syn_keep = "true" *) wire z1f = hs == 3'd3 ? z_hi : hs == 3'd2 ? z_lo : z_st;
    // ex, a register, selects first: the head byte's z1 last
    (* syn_keep = "true" *) v35_lrg_t lrq1;
    (* syn_keep = "true" *) v35_lrg_t lrq0;
    assign lrq1 = ex ? lr1 : lrx;
    assign lrq0 = ex ? lr0 : lrx;
    assign lrs = z1f ? lrq1 : lrq0;
    assign lrv = lrs;
    wire       opop = lrv.opop;
    wire       epop = lrv.epop;
    wire       mpop = lrv.mpop;
    // ltx: the function's outcomes the registered ones are checked against; df.trap: the
    // trace's and the function bench's start_trap
    wire unused = &{1'b0, rls_b, ds, q_avail, ltx, df.trap, lrv.rd[2]};
    wire [2:0] need_n = ltx.need_n;
    wire       sload = ltx.sload;
    assign pop_n = lrv.rd[1:0];         // rd[2]: 0, at most two bytes a clock
    assign len = need_n;
    // the instruction pointer: the staged opcode's offset, else the next queue byte's (a routine
    // reads it after its last pop: the bytes owed are none)
    assign ip = s_v ? s_ip : q_ip;
    // the opcode register's decode is a register beside it, loaded with op's next value at ce_a
    // (in reset from op): dec1 is v35_udec1(op) on every clock
    v35_udec_t d1r = v35_udec1(8'h00);      // v35_udec1(op) from the start
    assign dec1 = d1r;
    // dec2: v35_udec2 of the opcode register and the head byte (op3, trap)
    v35_udecm_t dec2r;
    assign dec2r = v35_udec2(op, sb0);
    assign dec2 = dec2r;
    // The dispatch's (DISP) entry: the second level on the registered ModR/M byte for an opcode
    // with one, else the first. A memory cell (ea) dispatches to the EA head of the registered
    // ModR/M byte's mode and returns to the routine's entry: mod 01 one displacement pop, mod 10
    // and the direct form (mod 00 rm 110) two. A mode without a head (mod 00, ea=bare) enters the
    // routine directly. No opcode reaches the choice beyond the cell's decode bits
    wire       d2l = dec1.has_modrm || dec1.pg;    // the dispatch reads the second level
    // the dispatch's facts are a function of op and mp alone (`dsp_f`), held in a register beside
    // them (`df`, loaded at ce_a from the values op and mp load): df is dsp_f(op, mp) on every
    // clock, so the next address reads a register
    /* verilator lint_off UNUSEDSIGNAL */
    // d1 is v35_udec1 of the opcode, d2 the compact second level of (the opcode, m)
    function automatic v35_dsp_t dsp_f(input v35_udec_t d1, input v35_udecm_t d2, input logic [7:0] m);
        logic       mdir, mea, l2;
        logic [UADDR_W-1:0] hd;
        mdir = m[7:6] == 2'd0 && m[2:0] == 3'd6;
        mea = d1.has_modrm && d2.ea;
        l2 = d1.has_modrm || d1.pg;
        // ea=q: one head per mode (mod 00 too); base + index + d16 (mod 10, rm 0-3) has its own
        // head, one word more
        hd = d2.eaq ? (m[7:6] == 2'd1 ? UROM_EAQ8 : (m[7:6] == 2'd2 && !m[2]) ? UROM_EAQ16X
                       : (m[7:6] == 2'd2 || mdir) ? UROM_EAQ16 : UROM_EAQ0)
           : m[7:6] == 2'd1 ? (d2.eab ? UROM_EAB8 : UROM_EA8)
           : (m[7:6] == 2'd2 && d2.eab) ? UROM_EAB16
           : (m[7:6] == 2'd2 || mdir) ? UROM_EAD
           : UROM_EAB0;
        dsp_f.call = mea && (m[7:6] != 2'd0 || mdir || d2.eab || d2.eaq);
        dsp_f.ret = {{(UADDR_W - UENT_W){1'b0}}, d2.entry};
        dsp_f.ent = !l2 ? {{(UADDR_W - UENT_W){1'b0}}, d1.entry} : dsp_f.call ? hd
                  : {{(UADDR_W - UENT_W){1'b0}}, d2.entry};
        dsp_f.trap = l2 ? d2.trap : d1.trap;
        dsp_f.eab = d2.eab;             // the EAC word's head choice
        dsp_f.io = l2 ? d2.io : d1.io;     // an I/O form (no ModR/M: never a call)
        dsp_f.op3 = d2.op3;
        dsp_f.w = d2.w;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    assign dcall = df.call;
    assign hd0 = hd_f(h_q0, v35_btag_t'(h_q0t), df.eab);
    assign hd2 = hd_f(h_dlv[7:0], tg_lo, df.eab);
    assign hd3 = hd_f(h_dlv[15:8], tg_hi, df.eab);
    assign dret = df.ret;
    // The I/O trap: an I/O form (IN, OUT, INM, OUTM, the REP I/O strings) with PSW.BRKI 0
    // dispatches to the trap's routine instead of its own, by BRKI as the PSW register stands
    // while the dispatch word runs
    assign dent = (df.io && !brki) ? UROM_IOT : df.ent;
    // the EAC word: the mode of the byte it pops (sb0) picks the register path or the EA head of
    // that mode
    assign ec_reg = hh.ecr;
    assign ec_call = hh.ecc;
    assign ec_head = hh.ech;

    // ------------------------------------------------------------ the ce_b registers
    reg        e2_b = 1'b0;
    reg        mpop_b = 1'b0, opop_b = 1'b0, epop_b = 1'b0, sload_b = 1'b0, flush_b = 1'b0, disp_b = 1'b0;
    reg        dispm_b = 1'b0;
    reg        erep_b = 1'b0;           // the E pop re-enters the REP page
    reg        rpop_b = 1'b0;           // the E pop is a REP prefix's own (mp <- the prefix)
    reg        epfx_b = 1'b0;           // the E pop is a prefix's own (its word has pfx)
    v35_pop_e  pop_b = PP_NONE;
    reg        mmr_b = 1'b0;            // opop && pop == PP_MODRM, with pop_b
    reg [7:0]  sb0_b = 8'h00;
    // the staging load's twins of sb0_b / sb1_b: the head bytes as the decode reads an opcode
    // (secure mode: the table's reading; normal mode: the bytes themselves). Every other reader of
    // a head byte (the ModR/M and 0F second byte, operands) keeps sb0_b / sb1_b: raw
    reg [7:0]  sx0_b = 8'h00, sx1_b = 8'h00;
`ifndef SYNTHESIS
    // the second head byte raw: since the staging load reads sx1_b, only the checks read it
    reg [7:0]  sb1_b = 8'h00;
    always_ff @(posedge clk) begin
        if (ce_b)
            sb1_b <= sb1;
    end
`endif
    reg [2:0]  need_b = 3'd0;
    v35_udec_t dec1_b = '0;
    reg [2:0]  op3m_b = 3'd0;
    reg        dmw_b = 1'b0;
    reg  [2:0] rls_b = 3'd0;            // this clock's releases
    reg        ex_lb = 1'b0;            // the word executes
    reg        ro_b = 1'b0;             // the next opcode released now
    reg        hrel_b = 1'b0, hw_b = 1'b0;     // HALT released now; the halt word
    initial hp_b = 1'b0;
    always_ff @(posedge clk) begin
        if (ce_b) begin
            rls_b <= rls;
            ex_lb <= ex;
            ro_b <= ex && ro;
            hrel_b <= hrel;
            hw_b <= ex && w_halt;
            hp_b <= hp || hrel;
            opop_b <= opop;
            mpop_b <= mpop;
            e2_b <= ds.e2;
            epop_b <= epop;
            erep_b <= epop && e_rep;
            rpop_b <= epop && !e_rep && ds.rp;     // a REP prefix's own pop
            epfx_b <= epop && e_pfx;
            sload_b <= sload;
            flush_b <= flush;
            disp_b <= disp;
            dispm_b <= ex && dispm;
            pop_b <= pop;
            mmr_b <= opop && pop == PP_MODRM;
            sb0_b <= sb0;
            sx0_b <= psw_md ? sb0 : tq[7:0];
            sx1_b <= psw_md ? sb1 : tq[15:8];
            need_b <= need_n;
            dec1_b <= dec1;
            op3m_b <= dispm ? dec2.op3 : d2l ? df.op3 : dec1.op3;
            dmw_b <= df.w;
        end
    end

    // ------------------------------------------------------------ the releases
    // The queue owns the occupancy (bytes fetched and not released); the loader counts the
    // releases (`rls`: the word's ro and rl, and the ModR/M byte's below) and the stream facts the
    // boundary reads (sf_nx).
    //   mra  the ModR/M (or page) byte the E word popped is released on the first word executed
    //        after the dispatch (the routine's first word, or its EA head's)
    reg        mpm = 1'b0;              // the last E word popped a ModR/M or page byte (not a displacement)
    reg        mra = 1'b0;
    //   lc   the clocks since the last release of a next opcode (`ro`), saturating at 4: the dispatch
    //        into the opcode register's instruction waits while lc is below the decode's lead
    //        (the staged opcode released at t, its boundary at t + lead at the earliest)
    //   hp   HALT's opcode released and the halt word not yet run (cleared there, or at a flush).
    //        From the release (`hrel`: a word releasing the staged opcode HALT) a request the EU
    //        posts is granted a clock later (the EU's, from hp_b)
    reg  [2:0] lc = 3'd4;           // 4 from reset: a lead of 3 ending is seen once
    reg        hp = 1'b0;
    wire       hrel = ex && ro && s_v && ds.hlt;
    // A PP_RD word releases the displacement the EAC word's hold head popped and did not release
    // (SET1 / CLR1 / TEST1 / NOT1 mem,CL): its bytes by the mode of the ModR/M byte the EAC word
    // popped: mod 01 one, mod 10 and the direct form two, else none
    function automatic logic [1:0] mcnt_f(input logic [1:0] md, input logic [2:0] rm);
        mcnt_f = md == 2'd1 ? 2'd1 : (md == 2'd2 || (md == 2'd0 && rm == 3'd6)) ? 2'd2 : 2'd0;
    endfunction
    // the release count's registered part: `rp` = ro + mra + rdc of the word and registers as they
    // stand, loaded with exactly the values those load; rls is then ex and rl over it
    reg  [1:0] rdm = 2'd0;              // mcnt_f(modrm), loaded with modrm
    reg  [2:0] rp = 3'd0;               // {2'd0, ro} + {2'd0, mra} + {1'b0, rdc}
    assign rls = !ex ? 3'd0 : rp + ((rl == RL_X) ? 3'd0 : {1'd0, rl});
    // cleared at the dispatch that arms its release (mra): a second dispatch of the same opcode
    // (the DMA routine's redispatch) releases nothing again
    wire       mpm_nx = epop_b ? (mpop_b && !e2_b) : disp_b ? 1'b0 : mpm;
    wire       mra_nx = flush_b ? 1'b0 : disp_b ? mpm : ex_lb ? 1'b0 : mra;
    // `ew`: the E word waited on this clock for the staging slot alone (empty, not executed) and
    // the slot loaded the arriving opcode now (the byte left the queue on its delivery clock). The
    // E word then executes one clock behind that pop, so its release starts the count at 2: the
    // boundary at the pop + lead
    reg        ew = 1'b0;
    // At a flush target the decode lead runs from the clock the new stream's fourth byte is in the
    // queue when that is later than the opcode's release: `dfl` counts the bytes delivered since
    // the last flush (saturating at 4; 4 from reset), and while it is below 4 the count is held at
    // 0, so it reads 1 on the clock after the fourth byte's delivery clock
    reg  [2:0] dfl = 3'd4;
    // A store releases the next opcode on the first clock of its write's last byte cycle: the bus
    // unit's `wl_b` (that cycle granted now, an off-chip EU memory write) restarts the count as a
    // release on this clock would, while the count still runs from a release (lc below 4)
    wire [2:0] lc_nx = dfl != 3'd4 ? 3'd0
                     : ro_b ? ((ew && epop_b) ? 3'd2 : 3'd1) : (wl_b && lc != 3'd4) ? 3'd1
                     : lc == 3'd4 ? 3'd4 : lc + 3'd1;
    // hp is also cleared by the word executed behind a dispatch (`dsp_q`: the last clock's word
    // was the dispatch): a take out of HALT's loop dispatches with no E, and the stop that the
    // release's E would have lifted must not hold the take's vector read a clock
    reg        dsp_q = 1'b0;
    always_ff @(posedge clk) if (ce_a) dsp_q <= disp_b;
    wire       hp_nx = hrel_b ? 1'b1 : (flush_b || hw_b || (dsp_q && ex_lb)) ? 1'b0 : hp;
    // ------------------------------------------------------------ the end of the clock (ce_a)
    // the staging load's byte (translated in secure mode)
    wire [7:0] s_nb = (opop_b || mpop_b) ? sx1_b : sx0_b;
    // the next values the sequencer's registered stall reads (tick B; the block below loads s_v,
    // ds and d1r with exactly these)
    wire       s_v_nx = flush_b ? 1'b0 : sload_b ? 1'b1 : epop_b ? 1'b0 : s_v;
    v35_udec_t ds_nx;
    assign ds_nx = (!flush_b && sload_b) ? v35_udec1(s_nb) : ds;
    wire       arrive_nx = q_dlv_nx && !q_discard_nx;
    // the bytes delivered since the flush as the coming ce_a leaves them
    wire [3:0] dfl_s = {1'b0, dfl} + (!arrive_nx ? 4'd0 : q_odd_nx ? 4'd1 : 4'd2);
    wire [2:0] dfl_nx = flush_b ? 3'd0 : dfl_s >= 4'd4 ? 3'd4 : dfl_s[2:0];
    wire [3:0] av_w_nx = {1'b0, q_stored_nx}
                         + (!arrive_nx ? 4'd0 : q_odd_nx ? 4'd1 : 4'd2);
    wire [2:0] av_nx = av_w_nx > 4'd7 ? 3'd7 : av_w_nx[2:0];
    wire [1:0] sn_nx = sn_f(av_nx);
    // The stream facts for the next clock's boundary. The opcode and its ModR/M byte whose
    // boundary waits for three bytes behind it counting the bytes a fetch delivers on its last
    // clock (CALL / JMP near and far through memory: the decode's v35_uml) are presented on the
    // stream facts' free code: ld and le both (otherwise never both: le is the count at the lead,
    // ld below it; the uml opcodes have no lead). v35_uml of op_nx and mp_nx is formed by its
    // sources' cases, each lookup on registers, the selects last
    wire       um_s = (mpop_b && !e2_b) ? v35_uml(s_b, sb0_b) : (erep_b || rpop_b) ? v35_uml(s_b, s_b)
                    : v35_uml(s_b, mp);
    wire       um_o = (mpop_b && !e2_b) ? v35_uml(op, sb0_b) : (erep_b || rpop_b) ? v35_uml(op, s_b)
                    : v35_uml(op, mp);
    wire       ml_nx = (epop_b && !erep_b) ? (ds.has_modrm && um_s) : (d1r.has_modrm && um_o);
    assign sf_nx.ld = lc_nx < {1'b0, d1_nx.lead} || ml_nx;
    assign sf_nx.le = (d1_nx.lead != 2'd0 && lc_nx == {1'b0, d1_nx.lead}) || ml_nx;
    assign sf_nx.m3 = d1_nx.m3;     // the decode's m3
    assign sf_nx.hp = hp_nx;
    assign sf_nx.hc = ro_nx && s_v_nx && ds_nx.hlt;     // hrel on the next clock, without ex
    wire       ds2_nx = (ds_nx.has_modrm || ds_nx.e2 || (ds_nx.pg && !ds_nx.rp)) && !e_rep_nx;
    assign q_stall_nx = (pop_nx != PP_NONE && pop_nx != PP_RD && sn_nx == 2'd0)
                        || (e_pop_nx && (!s_v_nx || (ds2_nx && sn_nx == 2'd0)))
                        || (ro_nx && !s_v_nx && !w_disp_nx);
    // the values op and mp load at ce_a (the dispatch facts' register reads them). An E word with
    // ea=REP (a REP-page prefix cell: REP seg / REP BUSLOCK) pops the staged opcode into the ModR/M
    // register and keeps the opcode register (the REP byte): the dispatch reads the REP page's
    // cell of the popped opcode
    wire [7:0] op_nx = (epop_b && !erep_b) ? s_b : op;
    // a REP prefix's pop loads the ModR/M register with the prefix's byte too: the dispatch reads
    // the REP page at it
    wire [7:0] mp_nx = (mpop_b && !e2_b) ? sb0_b : (erep_b || rpop_b) ? s_b : mp;   // exclusive: ds2 is 0 on erep and on a prefix's pop
    // opc, modrm and fmt load exactly these at ce_a
    assign opc_nx = disp_b ? op : opc;
    assign modrm_nx = disp_b ? mp : mmr_b ? sb0_b : modrm;
    always_comb begin
        fmt_nx = fmt;
        if (disp_b) begin
            fmt_nx = dec1_b;
            if (dec1_b.pg)
                fmt_nx.w = dmw_b;   // the 0F form's width (the second level's)
        end
    end
    // The decode of op_nx from the two registered decodes beside its sources: ds is v35_udec1(s_b)
    // and d1r v35_udec1(op) on every clock, so the mux of the decodes is the decode of the mux, and
    // tick B's stream facts start from registers
    assign d1_nx = (epop_b && !erep_b) ? ds : d1r;
    // the function's facts after the coming ce_a (the block below loads these)
    v35_lin_t  lx;
    always_comb begin
        lx = '0;                        // the head byte's lookups are not read by lrg_f's fields
        lx.wants_op = pop_nx != PP_NONE && pop_nx != PP_RD;
        lx.e_pop = e_pop_nx;
        lx.dispm = dispm_nx;
        lx.d1hm = d1_nx.has_modrm;
        lx.ds2 = ds2_nx;
        lx.pop = pop_nx;
        lx.ds_len = ds_nx.len; lx.ds_e2 = ds_nx.e2; lx.ds_pg = ds_nx.pg;
        lx.need = need_b;
        lx.s_v = s_v_nx;
        lx.sn = sn_nx;
    end
    wire [5:0] ims_nx = (!flush_b && sload_b) ? im_f(s_nb) : ims;
    wire [5:0] imo_nx = im_f(op_nx);
    always_ff @(posedge clk) begin
        if (!reset_n)
            zc <= zc_f(ln, flush_w, ims, imo);
        else if (ce_a)
            zc <= zc_f(lx, flush_w_nx, ims_nx, imo_nx);
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            lr1 <= lrg_f(ta(1'b1, flush_w, 1'b1, ln));
            lr0 <= lrg_f(ta(1'b1, flush_w, 1'b0, ln));
            lrx <= lrg_f(ta(1'b0, 1'b0, need == 3'd0, ln));
        end else if (ce_a) begin
            lr1 <= lrg_f(ta(1'b1, flush_w_nx, 1'b1, lx));
            lr0 <= lrg_f(ta(1'b1, flush_w_nx, 1'b0, lx));
            lrx <= lrg_f(ta(1'b0, 1'b0, need_b == 3'd0, lx));
        end
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            // d1r holds in reset: it is v35_udec1(op) on every clock (both hold in reset, both
            // load at ce_a), so no lookup of op is read
            df <= dsp_f(d1r, v35_udec2(op, mp), mp);
            imo <= im_f(op);
        end else if (ce_a) begin
            df <= dsp_f(d1_nx, v35_udec2(op_nx, mp_nx), mp_nx);
            d1r <= d1_nx;
            imo <= imo_nx;
        end
    end
    // rp: the word register's ro / pop load at ce_a and in every reset clock, mra is 0 in reset,
    // rdm (modrm) holds in reset
    always_ff @(posedge clk) begin
        if (!reset_n)
            rp <= {2'd0, ro_nx} + ((pop_nx == PP_RD) ? {1'b0, rdm} : 3'd0);
        else if (ce_a)
            rp <= {2'd0, ro_nx} + {2'd0, mra_nx} + ((pop_nx == PP_RD) ? {1'b0, mcnt_f(modrm_nx[7:6], modrm_nx[2:0])} : 3'd0);
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            mpm <= 1'b0;
            mra <= 1'b0;
            lc <= 3'd4;
            hp <= 1'b0;
            ew <= 1'b0;
            dfl <= 3'd4;
        end else if (ce_a) begin
            dfl <= dfl_nx;
            mpm <= mpm_nx;
            mra <= mra_nx;
            rdm <= mcnt_f(modrm_nx[7:6], modrm_nx[2:0]);
            lc <= lc_nx;
            ew <= e_pop && !ex_lb && !s_v && sload_b && !flush_b;
            hp <= hp_nx;
        end
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            ds <= v35_udec1(s_b);
            ims <= im_f(s_b);
            s_v <= 1'b0;
            need <= 3'd0;
        end else if (ce_a) begin
            fmt <= fmt_nx;
            opc <= opc_nx;
            modrm <= modrm_nx;
            need <= need_b;
            if (flush_b) begin
                s_v <= 1'b0;
            end else begin
                if (sload_b) begin
                    s_v <= 1'b1;
                    s_b <= s_nb;
                    ds <= ds_nx;
                    ims <= ims_nx;
                    s_ip <= q_ip + ((opop_b || mpop_b) ? 16'd1 : 16'd0);
                end else if (epop_b)
                    s_v <= 1'b0;
            end
            if (epop_b && !erep_b) begin
                op <= s_b;
                // kept through a segment prefix's own E word only: a take's routine entered in
                // place of a prefix pops with the prefix's format still loaded; its E word (the
                // handler's first opcode, or the prefix again) starts an instruction
                if (!fmt.seg[2] || !epfx_b)
                    ins_ip <= s_ip;
            end
            if (hw_b)
                ins_ip <= ip;     // a take out of HALT's loop has no E: the pushed PC is behind HALT
            if (mpop_b && !e2_b)
                mp <= sb0_b;
            else if (erep_b || rpop_b)
                mp <= s_b;              // the REP page's second byte (op_nx, mp_nx above)
            if (mpop_b && e2_b)
                il <= sb0_b;            // the short transfer's displacement
            if (opop_b) begin
                case (pop_b)
                    PP_MODRM: ;                 // modrm_nx
                    PP_IL, PP_PORT: il <= sb0_b;
                    PP_IH: ih <= sb0_b;
                    PP_DL: dl <= sb0_b;
                    PP_DH: dh <= sb0_b;
                    default: ;
                endcase
            end
            if (disp_b) begin
                // fmt, opc and modrm: their next values (above)
                op3 <= op3m_b;
            end
            if (dispm_b)
                op3 <= op3m_b;
        end
    end

`ifndef SYNTHESIS
    /* verilator lint_off BLKSEQ */
    reg chk_on = 1'b0;
    integer chk_n = 0;
    initial chk_on = $test$plusargs("v35_chk");
    // The checks stand down while the save state holds the core frozen (no ce_a for 64 fabric
    // clocks out of reset) and for the first 24 CPU clocks after it, until the exit's flush
    // rewrites the front end's registers.
    reg [6:0] chk_age = 7'd0;
    reg [4:0] chk_rs = 5'd31;
    always @(posedge clk) begin
        chk_age <= ce_a ? 7'd0 : (chk_age == 7'd127 ? 7'd127 : chk_age + 7'd1);
        if (reset_n && chk_age == 7'd127)
            chk_rs <= 5'd0;
        else if (ce_a && chk_rs != 5'd31)
            chk_rs <= chk_rs + 5'd1;
    end
    wire chk_ck = chk_on && chk_age < 7'd64 && chk_rs >= 5'd24;
    always @(posedge clk) begin
        if (chk_ck && reset_n && ce_a) begin
            if ((s_v && ds !== v35_udec1(s_b)) || df !== dsp_f(v35_udec1(op), v35_udec2_ref(op, mp), mp) || hh !== hd_ref(sb0, df.eab) || d1r !== v35_udec1(op)
                || imo !== im_f(op) || (s_v && ims !== im_f(s_b))
                || (q_stored != 3'd0 && h_q0t !== bt_f(h_q0))
                || (ex ? z1 : need == 3'd0) !== (need_n == 3'd0)
                || opop_b !== opop || mpop_b !== mpop || e2_b !== ds.e2 || epop_b !== epop || sload_b !== sload || flush_b !== flush
                || disp_b !== disp || dispm_b !== (ex && dispm) || pop_b !== pop
                || mmr_b !== (opop && pop == PP_MODRM)
                || sb0_b !== sb0 || sb1_b !== sb1
                || sx0_b !== (psw_md ? sb0 : tq[7:0]) || sx1_b !== (psw_md ? sb1 : tq[15:8])
                || need_b !== need_n
                || dec1_b !== dec1 || dmw_b !== v35_udec2_ref(op, mp).w) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: loader: a tick A source changed in tick B at %0t", $time);
            end
        end
    end
    // every clock, reset included: d1r is the first level of op (it holds in reset)
    integer d1_n = 0;
    always @(posedge clk) begin
        if (chk_ck && d1r !== v35_udec1(op)) begin
            d1_n = d1_n + 1;
            if (d1_n <= 20)
                $display("v35 chk: loader: d1r is not the first level of op at %0t", $time);
        end
    end
    final if (chk_on && d1_n != 0)
        $display("v35 chk: loader: %0d clocks with d1r off the first level of op", d1_n);
    // every clock: the compact second level of the head byte against the full table
    integer d2_n = 0;
    always @(posedge clk) begin
        if (chk_ck && reset_n && dec2r !== v35_udec2_ref(op, sb0)) begin
            d2_n = d2_n + 1;
            if (d2_n <= 20)
                $display("v35 chk: loader: the compact second level differs from the full table at %0t", $time);
        end
    end
    final if (chk_on && d2_n != 0)
        $display("v35 chk: loader: %0d clocks with the compact second level off the full table", d2_n);
    // every clock: the registered outcomes against the function's
    always @(posedge clk) begin
        if (chk_ck && reset_n && (lrs !== lrg_f(ltx) || z1f !== z1
                                  || tg_lo !== bt_f(h_dlv[7:0]) || tg_hi !== bt_f(h_dlv[15:8])
                                  || zc !== zc_f(ln, flush_w, ims, imo))) begin
            chk_n = chk_n + 1;
            if (chk_n <= 20)
                $display("v35 chk: loader: the registered outcomes differ at %0t", $time);
        end
    end
    // a dispatch where the releases did not match the pops, the stored adjustment against its
    // parts (`d_ref`: the bytes popped into the registers less the releases), and the release
    // count's ce_b copy
    reg  [2:0] d_ref = 3'd0;
    reg  [3:0] oadj_ref = 4'd0;         // bytes taken out of the queue and not released (the queue's occupancy reference)
    reg        mpp = 1'b0;              // the last E word popped a second byte
    wire [2:0] pops_rb = {2'd0, opop_b} + {2'd0, mpop_b} + {2'd0, epop_b};
    wire [3:0] np_b = {3'd0, opop_b || mpop_b} + {3'd0, sload_b};
    wire [3:0] oadj_run = oadj_ref + np_b - {1'b0, rls_b};
    always @(posedge clk) begin
        if (!reset_n) begin
            d_ref <= 3'd0;
            oadj_ref <= 4'd0;
            mpp <= 1'b0;
        end else if (ce_a) begin
            d_ref <= flush_b ? 3'd0 : disp_b ? {2'd0, mpp} : d_ref + pops_rb - rls_b;
            oadj_ref <= flush_b ? 4'd0 : disp_b ? {3'd0, s_v_nx} + {3'd0, mpp} : oadj_run;
            mpp <= epop_b ? mpop_b : disp_b ? 1'b0 : mpp;     // as mpm
        end
    end
    integer rsync_n = 0;
    always @(posedge clk) begin
        if (chk_ck && reset_n && ce_a) begin
            if (disp_b && !flush_b && oadj_run != {3'd0, s_v_nx} + {3'd0, mpp}) begin
                rsync_n = rsync_n + 1;
                if (rsync_n <= 20)
                    $display("v35 chk: loader: releases against pops off by %0d at a dispatch at %0t",
                             $signed(oadj_run) - $signed({3'd0, s_v_nx} + {3'd0, mpp}), $time);
            end
            if (rls_b !== rls || ex_lb !== ex || oadj_ref !== {3'd0, s_v} + {d_ref[2], d_ref}
                || ro_b !== (ex && ro) || hrel_b !== hrel || hw_b !== (ex && w_halt)) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: loader: the occupancy's sources changed in tick B at %0t", $time);
            end
        end
    end
    integer trp_n = 0;
    // the next opcode's decode and v35_uml against the direct lookups
    always @(posedge clk) begin
        if (chk_ck && reset_n && (d1_nx !== v35_udec1(op_nx) || ds !== v35_udec1(s_b)
                                  || ml_nx !== (v35_udec1(op_nx).has_modrm && v35_uml(op_nx, mp_nx)))) begin
            trp_n = trp_n + 1;
            if (trp_n <= 20)
                $display("v35 chk: loader: the next opcode's decode off the lookup at %0t", $time);
        end
    end
    // the registered release part against the direct sum, every clock
    wire [1:0] rdc_x = pop != PP_RD ? 2'd0 : modrm[7:6] == 2'd1 ? 2'd1
                     : (modrm[7:6] == 2'd2 || (modrm[7:6] == 2'd0 && modrm[2:0] == 3'd6)) ? 2'd2 : 2'd0;
    wire [2:0] rls_x = !ex ? 3'd0 : {2'd0, ro} + ((rl == RL_X) ? 3'd0 : {1'd0, rl}) + {2'd0, mra} + {1'b0, rdc_x};
    always @(posedge clk) begin
        if (chk_ck && reset_n && (rls !== rls_x || rdm !== mcnt_f(modrm[7:6], modrm[2:0]))) begin
            trp_n = trp_n + 1;
            if (trp_n <= 20)
                $display("v35 chk: loader: rls %0d against the direct sum %0d at %0t", rls, rls_x, $time);
        end
    end
    final if (chk_on && trp_n != 0)
        $display("v35 chk: loader: %0d clocks with rls off the direct sum", trp_n);
    final if (chk_on && chk_n != 0)
        $display("v35 chk: loader: %0d changes in tick B", chk_n);
    final if (chk_on && rsync_n != 0)
        $display("v35 chk: loader: %0d dispatches with the releases off the pops", rsync_n);
    // +v35_ldbg=FILE: the loader's room facts each clock
    integer lfd = 0;
    string lfn;
    integer lt = 0;
    initial if ($value$plusargs("v35_ldbg=%s", lfn)) lfd = $fopen(lfn, "w");
    always @(posedge clk) begin
        if (lfd != 0 && reset_n && ce_a) begin
            $fdisplay(lfd, "l %0d s_v %0d need %0d need_n %0d epop %0d opop %0d mpop %0d sload %0d np %0d rd %0d win %0d",
                      lt, s_v, need, need_n, epop, opop, mpop, sload, ltx.np, pop_n, q_avail);
            lt <= lt + 1;
        end
    end
    /* verilator lint_on BLKSEQ */
`endif
endmodule
