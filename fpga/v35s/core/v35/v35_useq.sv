`timescale 1ns/1ps

// V35 microsequencer. One microinstruction per CPU clock. The ROM (a 40-bit compressed word,
// v35_l40_rom.hex, with its tables v35_l40_x.hex / v35_l40_y.hex, assembled by
// validation/v35s/chains/uasm.py) is read at ce_b with the next address decided in tick A, and
// the word register loads at ce_a, so the executing word is a register from its first tick on.
//
// A stalled word performs none of its acts and is read again. The stall outcome (`st_r`) is
// itself a register, loaded at ce_a from the next values of its inputs:
//   q     the word pops a byte and there is none (an operand byte, or E's opcode)
//   f     F: the requested datum has not arrived
//   slot  the word posts a request while the EU's one request is still outstanding
//   pace  the bus unit's hold (ph_nx): the front end's waits at the instruction boundary and on
//         the bus-wait words (bi, rl=x), decided by the bus unit from the next word's kind
//         (`wk_nx`) presented here
//
// The next address: the same word (stalled), the next, a jump on a registered condition, a call
// (one return register: calls do not nest), a return, a loop on the counter, a dispatch (the
// word after E, on the opcode the E word popped), EAC (a 0F form's ModR/M mode) or a TKI take
// point. The dispatch of a ModR/M memory cell is a call: the target is the EA head of the
// ModR/M byte's mode, the return register loads the routine's entry.
//
// The loop counter (9 bits) is loaded by a word from CL, the immediate, the operand's bit
// count, the trap's remaining byte count or SIGMA's low four bits, and stepped by LOOP.
// Quartus 17.1 reads one import in a module header, so the imports sit in $unit scope
// verilator lint_off IMPORTSTAR
import v35_front_pkg::*;
import v35_pkg::*;
// verilator lint_on IMPORTSTAR
module v35_useq
#(
    parameter string UROM_DIR = "fpga/v35s/core/v35/"
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        ce_a,
    input  wire        ce_b,
    // the loader (tick A: registers)
    input  wire        q_stall,         // the word's pop finds no byte (the loader's)
    input  wire [UADDR_W-1:0] dent,     // the DISP word's target (the loader's)
    input  wire        dcall,           // ... an EA head, called (the return register <- dret)
    input  wire [UADDR_W-1:0] dret,     // ... the routine's entry (the head's return)
    input  v35_udecm_t dec2,            // the second-level decode (unread)
    input  wire        ec_reg,          // the EAC word's popped byte: register mode
    input  wire        ec_call,         // ... a memory mode with an EA head (called)
    input  wire [UADDR_W-1:0] ec_head,  // ... the head
    input  wire [2:0]  len,             // the instruction's bytes still to pop (the trap's LEN)
    input  wire [7:0]  il,              // the first immediate byte
    input  wire        fmt_w,           // the running form's width
    // the datapath (tick A: registers; rb_lo: tick B)
    input  wire        opr_rdy,         // F's datum is here
    input  wire        rq_busy,         // the request slot is taken
    input  wire        c_sgn,           // SIGMA's sign
    input  wire        c_dtrap,         // the divide error
    input  wire        c_xc,            // the transfer's condition (by the format)
    input  wire        c_snz,           // SIGMA is not zero
    input  wire        c_f1,            // F1, the units' sign latch
    input  wire        c_dn,            // the divide's dividend negative
    input  wire [7:0]  rb_lo,           // port B's low byte (tick B)
    input  wire [3:0]  sig_lo,          // SIGMA's low four bits (a register)
    input  wire        wake,            // HALT's release (NMI or an unmasked IF; a register)
    input  wire        igo,             // an interrupt is taken at this dispatch: the DISP word goes
                                        //   to UROM_INT, not dent
    input  wire        sgo,             // an interrupt is taken at a string's take point (TKI word)
    input  wire        pk,              // the save-state request as the interrupt controller holds
                                        //   it: dispatch and TKI targets go to the park routine
    input  wire        ramen,           // PRC.RAMEN, the internal RAM enabled; 0 enables the early
                                        //   end and the mode posts (below)
    // tick B: the next values of the stall's inputs (the D nets of their ce_a registers)
    input  wire        q_stall_nx,
    input  wire        opr_rdy_nx,
    input  wire        rq_busy_nx,
    // the pace: the next word's kind (tick B, to the bus unit) and the bus unit's hold for the
    // next clock (tick B)
    output v35_wk_t    wk_nx,
    input  wire        ph_nx,
    // the word is the dispatch word (a register; _nx: the next word's, tick B)
    output wire        w_disp,
    output wire        w_disp_nx,
    // the word and its execution
    output v35_uword_t word,            // the current microinstruction (a register)
    output v35_uword_t word_nx,         // tick B: the next word's early fields only (late fields 0
                                        //   except KW as d1 = OPRW and POST as bus = MEMR)
    output wire        w_dispm,         // seq == SQ_DISPM (never set)
    output wire        w_dispm_nx,      // ... the next word's
    output wire        w_erep,          // e && ea == EA_REP (a register)
    output wire        w_erep_nx,       // ... tick B: the next word's
    output wire        ex,              // the word executes this clock (tick A)
    output wire        w_fa,            // the word is an access wait (`fa`): an F word that takes
                                        //   no datum
    output reg         ex_b,            // ex registered at ce_b
    // take points and acts read by the interrupt controller (v35_intc): tick A
    output wire        x_disp,          // the dispatch word executes: an instruction boundary
    output wire        x_tki,           // a TKI word executes: a string's take point
    output wire        x_end,           // the instruction's look (below): the word releasing
                                        //   the next opcode, held open to the dispatch ...
    output wire        x_nb,            // ... marking its end no boundary (a prefix, EI, DI, a
                                        //   segment register's load: `nb`)
    output wire        x_nbi,           // ... dropping the interrupt arms (POP PSW, RETI, FINT:
                                        //   seg=NBI)
    output wire        x_flush,         // a FLUSH word executes (the queue's and the loader's flush)
    // tick B (ex_b)
    output wire        w_stop,          // the word is STOP's halt word (halt, cnt=stop; a level)
    output wire        x_stop,          // ... and it executes
    output wire        x_ivec,          // the take's IVEC word executes (the controller's acknowledge)
    output wire        x_fint,          // FINT executes
    output wire        x_park,          // the save-state park word executes (tick A)
    output wire        q_susp,          // prefetching suspended
    output wire        halted
);
    // The ROM holds the 40-bit word (L40, constants in v35_l40.svh): 2,048 x 40, read at ce_b.
    // Its early fields (SEQ, K, POP, WID, RA / RB, B) sit at fixed positions and are decoded raw in
    // tick B; the late fields are two codes into the tables X (256 x {alu ax ay wf cnt}) and Y
    // (512 x {d1 s1 d2 s2 wr ws ea bus seg pfx susp halt ist}), block RAMs read at ce_a at the
    // addresses `xa` / `ya` formed from the ROM data. `word` is the full v35_uword_t rebuilt from
    // the early-field flops (`qe`) and the table data (`xq`, `yq`). The address is UADDR_W wide;
    // its top bit is 0.
    /* verilator lint_off UNUSEDPARAM */
    `include "v35_l40.svh"
    /* verilator lint_on UNUSEDPARAM */
    localparam int ROM_WORDS = L40_WORDS;
    reg [L40_BITS-1:0]  rom  [0:ROM_WORDS-1];
    reg [L40_XBITS-1:0] xtab [0:255];
    reg [L40_YBITS-1:0] ytab [0:511];
    initial begin
        $readmemh({UROM_DIR, "v35_l40_rom.hex"}, rom);
        $readmemh({UROM_DIR, "v35_l40_x.hex"}, xtab);
        $readmemh({UROM_DIR, "v35_l40_y.hex"}, ytab);
    end

    reg [UADDR_W-1:0] upc = UROM_RESET;
    reg [L40_BITS-1:0] rd = '0;                         // the ROM's read data (ce_b)
    wire [4:0]  s5  = rd[L40_SEQ_LSB +: L40_SEQ_W];     // SEQ
    wire [8:0]  kk  = rd[L40_K_LSB +: L40_K_W];         // {e f nb bi vk ro rl[1:0] flush}
    wire [2:0]  rpp = rd[L40_POP_LSB +: L40_POP_W];
    wire [1:0]  rwd = rd[L40_WID_LSB +: L40_WID_W];
    wire [4:0]  rra = rd[L40_RA_LSB +: L40_RA_W];
    wire [4:0]  rrb = rd[L40_RB_LSB +: L40_RB_W];
    wire [10:0] rbb = rd[L40_B_LSB +: L40_B_W];
    wire        esc = rra >= L40_ESC;                   // no register: {RA[1:0], RB} is payload P
    wire        tf  = s5[4] || s5[3];                   // B is the target (or the vector number)
    wire [6:0]  p7  = {rra[1:0], rrb};
    // the early one-bit facts: the word posts a request; KW, the word loads OPRW (the arming
    // word of an unarmed write)
    wire        e_post = tf ? (esc && rra[1:0] == 2'd3) : rbb[10];
    wire        e_kw = esc && !tf && s5 != L40_SQ_HOLD && rbb[0];
    // SEQ -> seq, cond, tgt (TKI: the take entry, generated; SEQ >= 8: B)
    logic [3:0] e_seq;
    always_comb begin
        if (s5[4])
            e_seq = s5[3] ? SQ_JNC : SQ_JC;
        else begin
            case (s5)
                L40_SQ_RET: e_seq = SQ_RET;
                L40_SQ_TKI0, L40_SQ_TKI1: e_seq = SQ_TKI;
                L40_SQ_DISP, L40_SQ_DISP + 5'd1: e_seq = SQ_DISP;
                L40_SQ_JMP: e_seq = SQ_JMP;
                L40_SQ_CALL: e_seq = SQ_CALL;
                L40_SQ_LOOP: e_seq = SQ_LOOP;
                L40_SQ_EAC: e_seq = SQ_EAC;
                L40_SQ_TRAP: e_seq = SQ_TRAP;
                default: e_seq = SQ_NEXT;               // NEXT, EREP, VEC (B the vector)
            endcase
        end
    end
    // With the save-state request standing (`pk`) a take point's target is the park's: TKI0's
    // UROM_SS, TKI1's UROM_SSK (TKI1: the overrun's datum outstanding). pk is a register, so the
    // target and the controller's `sgo` agree on every clock, a stalled TKI word's reread included
    wire [UADDR_W-1:0] e_tgt = s5 == L40_SQ_TKI0 ? (pk ? UROM_SS : L40_TKI0)
                             : s5 == L40_SQ_TKI1 ? (pk ? UROM_SSK : L40_TKI1)
                             : tf ? {{(UADDR_W - L40_B_W){1'b0}}, rbb} : '0;
    // `word_nx`: the early fields raw from the ROM data (a word that names no register reads
    // selector 28..31, which v35_eu reads as RS_NONE's address 0); of the late fields only the
    // one-bit facts tick B reads: d1 = OPRW for KW, bus = MEMR for POST; every other late field 0.
    //
    // The early end (RAMEN 0 only). With the internal RAM disabled a data-access routine ends on
    // its last two words: a marked word becomes the routine's E word (the next opcode popped and
    // released) and the word executed after it the dispatch word, whatever their own acts; the
    // routine's own E and dispatch are not reached. Two otherwise free K-field codes mark it
    // (uasm `ee`):
    //   vk alone (no bi, rl not x, no post, no flush) on a NEXT / JMP / CALL / RET / LOOP word;
    //     on a LOOP word only on the loop's exit (counter at 1)
    //   nb with bi on a word that is not E: a bus-idle word, which keeps its wait
    // The forced word is an ordinary E word to every reader (e, ro; nb cleared). With RAMEN 1
    // these codes have no meaning.
    reg [8:0]  cnt = 9'd0;                  // the loop counter (declared here: the early end reads it)
    wire        ee_v = kk[4] && !kk[5] && kk[2:1] != 2'd3 && !e_post        // vk on a post: p1
                       && !kk[0]                                         // vk with flush: er
                       && (s5 == L40_SQ_NEXT || s5 == L40_SQ_JMP || s5 == L40_SQ_CALL || s5 == L40_SQ_RET
                           || (s5 == L40_SQ_LOOP && cnt == 9'd1));
    wire        ee_b = kk[6] && kk[5] && !kk[8];
    // The early end with the release a word ahead (`er`): vk with the flush bit on a plain word
    // (no F, bus wait or post; never a FLUSH word). With RAMEN 0 the word releases the next
    // opcode (ro), the word executed after it is the E word (no release of its own: e2) and the
    // word after that the dispatch; with RAMEN 1 a word with no act
    wire        er_c = kk[4] && kk[0] && !kk[7] && !kk[5] && kk[2:1] != 2'd3 && !e_post;
    wire        er_nx = er_c && !ramen;
    reg         er_q = 1'b0;                // the word now is an `er` word (RAMEN 0)
    reg         e2_q = 1'b0;                // the word now is the E word behind it
    wire        e2_nx = (er_q && ex) || (e2_q && !ex);     // the word read now follows it (or is it still, stalled)
    wire        ee_nx = ((ee_v || ee_b) && !ramen) || e2_nx;
    // Three more free K-field codes, each read with RAMEN:
    //   `fa`, the access wait: f with the flush bit. With RAMEN 1 an F word that takes nothing
    //     (`w_fa` tells the EU to leave the datum-valid flag for the F word behind it); with
    //     RAMEN 0 a plain word
    //   `p1`, a posting word with vk: it posts with RAMEN 1 only
    //   `p0`, a posting word with the flush bit (not f): it posts with RAMEN 0 only
    // A masked post is a word with no post to every reader: the early POST bit and the late bus
    // field (pm_q below)
    wire        fa_c = kk[7] && kk[0];
    wire        e_pm = e_post && ((kk[4] && !ramen) || (kk[0] && !kk[7] && ramen));
    wire        e_post_m = e_post && !e_pm;
    reg         pm_q = 1'b0;                // the word now is a mode post masked in this mode
    reg         fa_q = 1'b0;                // the word now carries the access wait's code
    always_ff @(posedge clk)
        if (!reset_n || ce_a) begin
            pm_q <= e_pm;
            fa_q <= fa_c;
        end
    assign w_fa = fa_q;
    reg         ee_q = 1'b0;                // the word now is an early-end word (RAMEN 0)
    reg         ed_q = 1'b0;                // the word now is its dispatch word
    wire        ed_nx = (ee_q && ex) || (ed_q && !ex);     // the word read now follows it (or is it still, stalled): the dispatch
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            ee_q <= 1'b0;
            ed_q <= 1'b0;
            er_q <= 1'b0;
            e2_q <= 1'b0;
        end else if (ce_a) begin
            ee_q <= ee_nx;
            ed_q <= ed_nx;
            er_q <= er_nx;
            e2_q <= e2_nx;
        end
    end
    v35_uword_t wnx;
    always_comb begin
        wnx = '0;
        {wnx.e, wnx.f, wnx.nb, wnx.bi, wnx.vk, wnx.ro} = kk[8:3];
        if (ee_nx) begin
            wnx.e = 1'b1;
            wnx.ro = !e2_nx;                // behind an `er` word the release is done
            wnx.nb = 1'b0;
        end
        if (er_nx)
            wnx.ro = 1'b1;                  // `er`: the next opcode released a word ahead
        wnx.rl = v35_rl_e'(kk[2:1]);
        wnx.flush = kk[0] && !kk[7] && !e_post && !er_c;    // not fa's, p0's or er's
        if (fa_c && !ramen)
            wnx.f = 1'b0;                   // the access wait with RAMEN 0: a plain word
        wnx.pop = v35_pop_e'(rpp);
        wnx.wid = v35_wid_e'(rwd);
        wnx.ra = v35_rsel_e'(rra);
        wnx.rb = v35_rsel_e'(rrb);
        wnx.seq = ed_nx ? SQ_DISP : v35_seq_e'(e_seq);
        wnx.cond = v35_cond_e'(s5[4] ? s5[2:0] : 3'd0);
        wnx.tgt = e_tgt;
        wnx.d1 = e_kw ? MD_OPRW : MD_NONE;
        wnx.bus = e_post_m ? BQ_MEMR : BQ_NONE;
    end
    assign word_nx = wnx;
    // the tables' addresses by the word's form (uasm l40_table_addr): N (no register,
    // no target) X {P, B[1]}, Y {B[10], B[9:2]}; NT (target) one page code in P; R (a register,
    // no target) X B[9:2], or Y {B[10], B[9:2]}, or both pages; RT none. Address 0 of each table
    // is the empty payload
    logic [7:0] xa;
    logic [8:0] ya;
    always_comb begin
        xa = 8'd0;
        ya = 9'd0;
        if (esc) begin
            if (tf) begin
                if (p7 < 7'd48)
                    xa = {1'b1, p7};                        // X NT (L40_XPAGE_NT = 128)
                else
                    ya = {p7[6] && p7[5], 1'b1, p7};      // 48..95: Y NT, 96..127: Y NT1 (posts)
            end else begin
                xa = {p7, rbb[1]};
                ya = {rbb[10], rbb[9:2]};
            end
        end else if (!tf) begin
            if (rbb[0]) begin
                xa = 8'(L40_XPAGE_R) | {4'd0, rbb[4:1]};
                ya = {rbb[10], 8'(L40_YPAGE_R) | {3'd0, rbb[9:5]}};
            end else if (rbb[1])
                ya = {rbb[10], rbb[9:2]};
            else
                xa = rbb[9:2];
        end
    end
    // the registered word: the early fields' flops (`qe`, RA / RB 0 when the word names no
    // register) and the tables' read data (`xq`, `yq`), all loaded at `!reset_n || ce_a`
    v35_uword_t qe = '0;
    reg [L40_XBITS-1:0] xq = '0;
    reg [L40_YBITS-1:0] yq = '0;
    // one-bit flops beside the word for late facts that head timing paths (bus grant, interrupt
    // controller), decoded from the table address in tick B: SUSP, IVEC, FINT
    reg        su_q = 1'b0, iv_q = 1'b0, fi_q = 1'b0;
    // the park word (the Y entry SUSP with IST alone, uasm's `park`), and the save-state request
    // as the word was loaded (`pk_w`: selects UROM_SS in place of UROM_INT on a taken dispatch)
    reg        pa_q = 1'b0, pk_w = 1'b0;
    always_comb begin
        word = qe;
        {word.alu, word.ax, word.ay, word.wf, word.cnt} = xq;
        {word.d1, word.s1, word.d2, word.s2, word.wr, word.ws, word.ea, word.bus, word.seg,
         word.pfx, word.susp, word.halt, word.ist} = yq;
        if (pm_q)
            word.bus = BQ_NONE;             // the mode post masked in this mode
    end
    // the word's derived bits (the field compares the stall terms and take points read), decoded
    // from the next word in tick B and registered with it: `pd` is always `pre(word)`
    typedef struct packed {
        logic post;         // bus != BQ_NONE, BQ_RSV
        logic disp;         // seq == SQ_DISP
        logic dispm;        // seq == SQ_DISPM
        logic erep;         // e && ea == EA_REP: the E pop re-enters the REP page
        logic tki;          // seq == SQ_TKI: a string's take point
    } v35_upre_t;
    /* verilator lint_off UNUSEDSIGNAL */
    function automatic v35_upre_t pre(input v35_uword_t w);
        pre.post = w.bus != BQ_NONE && w.bus != BQ_RSV;   // RSV posts nothing
        pre.disp = w.seq == SQ_DISP;
        pre.dispm = w.seq == SQ_DISPM;
        pre.erep = w.e && w.ea == EA_REP;
        pre.tki = w.seq == SQ_TKI;
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */
    v35_upre_t pd = '0;
    assign w_dispm = pd.dispm;
    assign w_disp = pd.disp;
    assign w_erep = pd.erep;

    reg [UADDR_W-1:0] retr = '0;
    // HALT's and STOP's wait is the routine's own two-word loop: `halted` is the halt bit of the
    // word standing, not a stall state
    assign halted = word.halt;

    // ------------------------------------------------------------ tick A: the stalls
    // The stall outcome is a register. `stall_f(i)` is the stalls on the facts `i`; `st_r` is
    // loaded at ce_a with stall_f of the facts' next values (`si_nx`: word_nx, its derived bits
    // and the other modules' *_nx nets), in reset with stall_f of the facts as they stand. So
    // st_r == stall_f(si_now) on every clock (checked under `+v35_chk`).
    typedef struct packed {
        logic       halted, f, post;
        logic       q_stall, opr_rdy, rq_busy;
        logic       disp;               // the word is the dispatch (the boundary)
        logic       ph;                 // the bus unit's pace holds the word
    } v35_sin_t;
    typedef struct packed {
        logic       ex;
        logic [4:0] why;    // the stall's reason (the trace's W): 0 none, 1 q, 2 f, 3 slot, 4 hold,
                            //   5 halt, 6 the boundary's pace, 7 a bus-wait word's pace
    } v35_stl_t;
    function automatic v35_stl_t stall_f(input v35_sin_t f);
        logic st_q, st_f, st_slt, st_pc;
        st_q   = f.q_stall;                 // the queue: a pop finds no byte
        st_f   = f.f && !f.opr_rdy;         // the bus cycle: F's datum not here
        st_slt = f.post && f.rq_busy;       // the one request slot taken
        st_pc  = f.ph;                      // the bus unit's pace
        stall_f.ex = !f.halted && !st_q && !st_f && !st_slt && !st_pc;
        stall_f.why = f.halted ? 5'd5 : st_q ? 5'd1 : st_f ? 5'd2 : st_slt ? 5'd3
                    : (st_pc && f.disp) ? 5'd6 : st_pc ? 5'd7 : 5'd0;
    endfunction
    reg        ph = 1'b0;               // the pace's hold as it stands
    reg        sp = 1'b0;
    v35_sin_t  si_now;
    always_comb begin
        si_now.halted = 1'b0;     // no halted stall: the wait is the routine's loop
        si_now.f = word.f;
        si_now.post = pd.post;
        si_now.q_stall = q_stall;
        si_now.opr_rdy = opr_rdy;
        si_now.rq_busy = rq_busy;
        si_now.disp = pd.disp;
        si_now.ph = ph;
    end
    v35_stl_t  st_r = '0;
    assign ex = st_r.ex;
    assign x_disp = ex && pd.disp;
    assign x_tki = ex && pd.tki;
    // `x_end` is the instruction's look: the clock the interrupt controller samples the request
    // line and NMI. It is the word that releases the next opcode (`ro`: the E word unless the
    // routine releases it earlier). When the release is the E word and the dispatch word behind
    // it is held, the look stays open through the held clocks (`lk_o`) while nothing of the
    // routine's own is on the bus: no EU request outstanding (`rq_busy`) and the held word posts
    // nothing. So a routine ending on its E word is looked at up to its dispatch, a store one
    // clock before its write's end however long the wait.
    // A dispatch that follows no E word (`redisp`: the DMA routine's end, the interrupted opcode
    // dispatched again from the kept queue) is looked at on the word in front of it.
    reg        lk_o = 1'b0;
    // (x_end is assigned below pd_nx, the next word's derived bits)
    assign x_nb = ex && word.e && word.nb;
    assign x_nbi = ex && word.e && word.seg == SG_NBI;
    assign x_flush = ex && word.flush;
    assign w_stop = word.halt && word.cnt == CN_STOP;
    assign x_stop = ex_b && w_stop && !wk_b;     // not again under its own release
    assign x_ivec = ex_b && iv_q;       // word.alu == AL_IVEC, a flop
    assign x_fint = ex_b && fi_q;       // ... AL_FINT
    assign x_park = ex && pa_q;
    // SUSP suspends prefetching from the clock the word is reached until the FLUSH (`sp` once it
    // has executed). HALT does not stop the prefetcher; STOP does: `sq` is set from STOP's first
    // halt word (`w_stop`) while halt words of its loop execute.
    reg        sq = 1'b0;
    always_ff @(posedge clk) begin
        if (!reset_n)
            sq <= 1'b0;
        else if (ce_a)
            sq <= word.halt && (w_stop || sq);
    end
    assign q_susp = (sp && !word.flush) || su_q || (halted && sq);     // the FLUSH word issues the target's fetch
    // the suspension stands from the SUSP word's execution to the FLUSH (or an E)
    wire       sp_n = (ex && (word.flush || word.e)) ? 1'b0 : (ex && su_q) ? 1'b1 : sp;

    // ------------------------------------------------------------ the ce_b registers
    reg [UADDR_W-1:0] d1_b = '0, dr_b = '0;
    reg        dc_b = 1'b0;
    reg        ig_b = 1'b0;                 // igo, for tick B's DISP target
    reg        sg_b = 1'b0;                 // sgo, for tick B's TKI target
    reg        wk_b = 1'b0;                 // wake, for tick B's condition
    reg        ecr_b = 1'b0, ecc_b = 1'b0;      // the EAC word's mode facts
    reg [UADDR_W-1:0] ech_b = '0;
    reg        sp_b = 1'b0;
    reg [2:0]  len_b = 3'd0;
    reg [7:0]  il_b = 8'd0;
    reg        w_b = 1'b0;
    always_ff @(posedge clk) begin
        if (ce_b) begin
            ex_b <= ex;
            d1_b <= dent;
            ig_b <= igo;
            sg_b <= sgo;
            wk_b <= wake;
            dc_b <= dcall;
            ecr_b <= ec_reg;
            ecc_b <= ec_call;
            ech_b <= ec_head;
            sp_b <= sp_n;
            dr_b <= dret;
            len_b <= len;
            il_b <= il;
            w_b <= fmt_w;
        end
    end

    // the next word's derived bits, from the raw ROM data (equal to pre() of the full word)
    v35_upre_t pd_nx;
    always_comb begin
        // the slot's stall reads a p1 word as posting in both modes: with RAMEN 0 it posts nothing
        // but still waits for the slot; the cycle is posted by the p0 word behind it. A p0 word
        // with RAMEN 1 neither posts nor waits
        pd_nx.post = e_post && !(kk[0] && !kk[7] && ramen);
        pd_nx.disp = s5[4:1] == L40_SQ_DISP[4:1] || ed_nx;
        pd_nx.dispm = 1'b0;                 // no DISPM source
        pd_nx.erep = kk[8] && s5[0];        // an E word's SEQ is NEXT, EREP or JMP (uasm)
        pd_nx.tki = s5[4:1] == L40_SQ_TKI0[4:1];
    end
    assign w_dispm_nx = pd_nx.dispm;
    assign w_disp_nx = pd_nx.disp;
    assign x_end = (ex && word.ro) || (lk_o && pd.disp && !ex && !rq_busy && !pd.post)
                   || (ex && !word.e && pd_nx.disp);       // the redisp's look (above)
    assign w_erep_nx = pd_nx.erep;
    // The next word's kind for the bus unit's pace. Several word classes are presented as
    // otherwise unused combinations of the kind's bits:
    // a bus-idle word that releases a byte (bi, no vk, not FLUSH, rl 1 / 2 or ro): dispatch with
    // bi (the dispatch word never has bi), the bus unit's `kbp` (its wait against a back-to-back
    // fetch at four or fewer bytes held)
    wire        wk_bp = word_nx.bi && !word_nx.vk && !word_nx.flush && word_nx.rl != RL_X
                        && (word_nx.rl != RL_0 || word_nx.ro);
    // a bus-idle word that pops a queue byte and releases nothing (bi, a pop, rl 0, no ro, no vk,
    // not FLUSH or E): dispatch with bi and alt, the bus unit's `kpp` (B's wait, but also on a
    // fetch's last clock with the request line down)
    wire        wk_pp = word_nx.bi && !word_nx.vk && !word_nx.flush && !word_nx.e && word_nx.rl == RL_0
                        && !word_nx.ro && word_nx.pop != PP_NONE && word_nx.pop != PP_RD;
    assign wk_nx.disp = pd_nx.disp || wk_bp || wk_pp;
    // the strict word (bi vk rl == RL_2): C's code plus flush (a FLUSH word never carries vk), so
    // the bus unit tells it from the commit word C, which passes on the third-last clock of a
    // chained second fetch where the strict word does not
    wire        wk_st = word_nx.bi && word_nx.vk && word_nx.rl == RL_2;
    // nb on a word that is not E: a word with no bus-wait kind followed by a bus-idle word (the
    // assembler's mark): flush with alt and no bi, so the bus unit can keep the fetch chained
    // behind a write's fetch from starting on the clock this word executes
    wire        wk_bn = word_nx.nb && !word_nx.e && !word_nx.bi;     // nb with bi: the early end's mark
    // a word that releases operand bytes (rl 1 / 2) without bi: rl=x with flush, the bus unit's
    // release-word wait (while the EU's memory write has a clock left after the next). No word
    // has rl=x with a FLUSH, and no FLUSH word releases without bi
    wire        wk_rl = (word_nx.rl == RL_1 || word_nx.rl == RL_2) && !word_nx.bi;
    assign wk_nx.flush = word_nx.flush || wk_st || wk_bn || wk_rl;
    assign wk_nx.rlx = word_nx.rl == RL_X || wk_rl;
    // the commit word that releases a byte (bi, vk, rl == RL_1): alt alone (bi low), the bus
    // unit's C wait without the fetch chained behind a write's fetch
    wire        wk_cr = word_nx.bi && word_nx.vk && word_nx.rl == RL_1;
    assign wk_nx.bi = word_nx.bi && !wk_cr;
    assign wk_nx.alt = (word_nx.vk && (word_nx.bi || word_nx.rl == RL_X)) || wk_bn || wk_pp;     // the wait's second kind (C, V)
    v35_sin_t  si_nx;
    always_comb begin
        si_nx.halted = 1'b0;
        si_nx.f = word_nx.f;
        si_nx.post = pd_nx.post;
        si_nx.q_stall = q_stall_nx;
        si_nx.opr_rdy = opr_rdy_nx;
        si_nx.rq_busy = rq_busy_nx;
        si_nx.disp = pd_nx.disp;
        si_nx.ph = ph_nx;
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            st_r <= stall_f(si_now);
            ph <= 1'b0;
        end else if (ce_a) begin
            st_r <= stall_f(si_nx);
            ph <= ph_nx;
        end
    end

    // ------------------------------------------------------------ tick B: the next address
    logic cond_v;
    always_comb begin
        // on a halt word DN reads the release (wake) and SGN the take (sgo): HALT's loop tests.
        // The select sits on those two arms only, keeping the other arms shallow
        case (word.cond)
            CD_CNTZ: cond_v = cnt == 9'd0;
            CD_SGN: cond_v = word.halt ? sg_b : c_sgn;
            CD_DTRAP: cond_v = c_dtrap;
            CD_WORD: cond_v = w_b;
            CD_XC: cond_v = c_xc;
            CD_SNZ: cond_v = c_snz;
            CD_SGD: cond_v = c_f1;
            CD_DN: cond_v = word.halt ? wk_b : c_dn;
            default: cond_v = 1'b0;
        endcase
    end
    wire [UADDR_W-1:0] inc = upc + 1'b1;
    logic [UADDR_W-1:0] upc_n;
    always_comb begin
        if (!ex_b)
            upc_n = upc;
        else begin
            case (word.seq)
                SQ_JMP: upc_n = word.tgt;
                SQ_JC: upc_n = cond_v ? word.tgt : inc;
                SQ_JNC: upc_n = cond_v ? inc : word.tgt;
                SQ_CALL: upc_n = word.tgt;
                SQ_RET: upc_n = retr;
                SQ_LOOP: upc_n = cnt != 9'd1 ? word.tgt : inc;
                SQ_DISP: upc_n = ig_b ? (pk_w ? UROM_SS : UROM_INT) : d1_b;     // interrupt take or park
                SQ_TKI: upc_n = sg_b ? word.tgt : inc;
                // EAC: the register path, the EA head (called), or the next word
                SQ_EAC: upc_n = ecr_b ? word.tgt : ecc_b ? ech_b : inc;
                default: upc_n = inc;
            endcase
        end
    end
    logic [8:0] cnt_n;
    always_comb begin
        cnt_n = cnt;
        if (ex_b) begin
            case (word.cnt)
                CN_RB: cnt_n = {1'b0, rb_lo};
                CN_IL: cnt_n = {1'b0, il_b};
                CN_BITS: cnt_n = w_b ? 9'd16 : 9'd8;
                CN_LEN: cnt_n = {6'd0, len_b};
                // (CL + 1) / 2: CL shifted right by one, its low bit the carry-in
                CN_CLH: cnt_n = {2'd0, rb_lo[7:1]} + {8'd0, rb_lo[0]};
                CN_SIG: cnt_n = {5'd0, sig_lo};
                default: cnt_n = word.seq == SQ_LOOP ? cnt - 9'd1 : cnt;
            endcase
        end
    end

    // ------------------------------------------------------------ tick A: the ROM's address
    // The next address as tick B's upc_n computes it, but on the tick-A sources of its ce_b
    // registers, so the address presented at ce_b equals upc_n at the next ce_a.
    logic cond_a;
    always_comb begin
        case (word.cond)      // a halt word's DN / SGN: the loop's two tests, as tick B's
            CD_CNTZ: cond_a = cnt == 9'd0;
            CD_SGN: cond_a = word.halt ? sgo : c_sgn;
            CD_DTRAP: cond_a = c_dtrap;
            CD_WORD: cond_a = fmt_w;
            CD_XC: cond_a = c_xc;
            CD_SNZ: cond_a = c_snz;
            CD_SGD: cond_a = c_f1;
            CD_DN: cond_a = word.halt ? wake : c_dn;
            default: cond_a = 1'b0;
        endcase
    end
`ifndef SYNTHESIS
    // the reference: raddr below equals `!reset_n ? UROM_RESET : upc_a`
    logic [UADDR_W-1:0] nx_a;
    always_comb begin
        case (word.seq)
            SQ_JMP: nx_a = word.tgt;
            SQ_JC: nx_a = cond_a ? word.tgt : inc;
            SQ_JNC: nx_a = cond_a ? inc : word.tgt;
            SQ_CALL: nx_a = word.tgt;
            SQ_RET: nx_a = retr;
            SQ_LOOP: nx_a = cnt != 9'd1 ? word.tgt : inc;
            SQ_DISP: nx_a = igo ? (pk_w ? UROM_SS : UROM_INT) : dent;
            SQ_TKI: nx_a = sgo ? word.tgt : inc;
            SQ_EAC: nx_a = ec_reg ? word.tgt : ec_call ? ec_head : inc;
            default: nx_a = inc;
        endcase
    end
    wire [UADDR_W-1:0] upc_a = ex ? nx_a : upc;
`endif

    // ------------------------------------------------------------ the end of the clock (ce_a)
    // The ROM reads at ce_b (in reset the reset word); the word register loads at ce_a. The
    // address is formed for timing: the late one-bit facts (the take point's sgo, the dispatch's
    // igo, the EAC word's ec_reg, the condition) are exclusive by the word's seq, so they are
    // merged into one bit (`lt_l`) that selects last between two addresses formed without them
    // (`a1` for the fact 1, `a0` for 0); `ra_e` covers every other sequencing.
    logic [UADDR_W-1:0] ra_e;
    always_comb begin
        if (!reset_n)
            ra_e = UROM_RESET;
        else if (!ex)
            ra_e = upc;
        else begin
            case (word.seq)
                SQ_JMP, SQ_CALL: ra_e = word.tgt;
                SQ_RET: ra_e = retr;
                SQ_LOOP: ra_e = cnt != 9'd1 ? word.tgt : inc;
                default: ra_e = inc;
            endcase
        end
    end
    wire               r_go = reset_n && ex;
    wire               s_ds = r_go && word.seq == SQ_DISP;
    wire               s_ec = r_go && word.seq == SQ_EAC;
    wire               s_tk = r_go && word.seq == SQ_TKI;
    wire               s_jc = r_go && word.seq == SQ_JC;
    wire               s_jn = r_go && word.seq == SQ_JNC;
    wire [UADDR_W-1:0] ec0 = ec_call ? ec_head : inc;
    (* syn_keep = "true" *) wire [UADDR_W-1:0] a1 = s_ec ? word.tgt : s_ds ? (pk_w ? UROM_SS : UROM_INT)
                                                   : (s_tk || s_jc) ? word.tgt : s_jn ? inc : ra_e;
    (* syn_keep = "true" *) wire [UADDR_W-1:0] a0 = s_ec ? ec0 : s_ds ? dent
                                                   : (s_tk || s_jc) ? inc : s_jn ? word.tgt : ra_e;
    (* syn_keep = "true" *) wire lt_l = s_tk ? sgo : s_ds ? igo : s_ec ? ec_reg : cond_a;
    (* syn_keep = "true" *) wire [UADDR_W-1:0] raddr = lt_l ? a1 : a0;
    always_ff @(posedge clk) begin
        if (!reset_n || ce_b)
            rd <= rom[raddr[10:0]];
    end
    always_ff @(posedge clk) begin
        if (!reset_n || ce_a) begin
            qe <= wnx;
            if (esc) begin
                qe.ra <= RS_NONE;
                qe.rb <= RS_NONE;
            end
            xq <= xtab[xa];
            yq <= ytab[ya];
            su_q <= v35_l40_ysusp(ya);
            iv_q <= v35_l40_xivec(xa);
            fi_q <= v35_l40_xfint(xa);
            pa_q <= v35_l40_ypark(ya);
            pk_w <= pk;
            pd <= pd_nx;
        end
    end
    always_ff @(posedge clk) begin
        if (!reset_n) begin
            upc <= UROM_RESET;
            retr <= '0;
            cnt <= 9'd0;
            sp <= 1'b0;
            lk_o <= 1'b0;
        end else if (ce_a) begin
            upc <= upc_n;
            cnt <= cnt_n;
            sp <= sp_b;
            if (ex_b && (word.seq == SQ_CALL || (word.seq == SQ_EAC && !ecr_b && ecc_b)))
                retr <= inc;
            else if (ex_b && word.seq == SQ_DISP && dc_b)
                retr <= dr_b;      // the dispatch's call of an EA head
            // the look held open from an E word that releases the next opcode (not a
            // no-boundary E: nb) to its dispatch word's execution
            if (ex_b && word.e)
                lk_o <= word.ro && !word.nb;
            else if (ex_b && pd.disp)
                lk_o <= 1'b0;
        end
    end

    // (st_r.why is read by v35_top's trace; the address's top bit is always 0)
    wire unused = &{1'b0, dec2, st_r.why, raddr[UADDR_W-1:11]};

`ifndef SYNTHESIS
    // the instruction start (the trace's S, the function bench's o_t_start; v35_top's observation
    // block reads it, no port carries it): a routine's entry word executes (`at_entry`: the word
    // is a routine's entry, not yet executed; an entry word is never the dispatch word, and an
    // entry word that is an E word executes with ex)
    reg        at_entry = 1'b0;
    always_ff @(posedge clk) begin
        if (!reset_n)
            at_entry <= 1'b0;
        else if (ce_a && ex_b)
            at_entry <= word.seq == SQ_DISP;
    end
    wire       start = at_entry && ex;
    // +v35_chk: the ce_b registers against their sources at ce_a, and other invariants
    /* verilator lint_off BLKSEQ */
    reg chk_on = 1'b0;
    integer chk_n = 0;
    initial chk_on = $test$plusargs("v35_chk");
    // the checks stand down while the core is frozen (no ce_a for 64 fabric clocks; a restore
    // may set registers off their sources) and for the first 24 CPU clocks after it, up to the
    // exit's FLUSH, which rewrites the front end's registers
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
    // the address read at ce_b against tick B's, and the derived bits against the word
    reg [UADDR_W-1:0] upc_ab = '0;
    always @(posedge clk) if (ce_b) upc_ab <= upc_a;
    // the ROM's address as formed against upc_a
    reg [UADDR_W-1:0] ra_ab = '0, ra_rb = '0;
    always @(posedge clk) if (ce_b) begin
        ra_ab <= raddr;
        ra_rb <= !reset_n ? UROM_RESET : upc_a;
    end
    // the address against its reference, every clock, and inside the ROM
    always @(posedge clk) begin
        if (chk_ck && (raddr !== (!reset_n ? UROM_RESET : upc_a) || raddr[UADDR_W-1:11] != '0)) begin
            chk_n = chk_n + 1;
            if (chk_n <= 20)
                $display("v35 chk: useq: the ROM's address differs from its reference or leaves the ROM at %0t", $time);
        end
    end
    // the registered stall outcome against the stalls of the facts as they stand
    always @(posedge clk) begin
        if (chk_ck && reset_n && st_r !== stall_f(si_now)) begin
            chk_n = chk_n + 1;
            if (chk_n <= 20)
                $display("v35 chk: useq: the registered stall outcome differs at %0t", $time);
        end
    end
    // the derived bits of the word now: a p1 word masked with RAMEN 0 (pm_q with vk) still reads
    // as posting for the slot (pd_nx.post)
    v35_upre_t pre_w;
    always_comb begin
        pre_w = pre(word);
        if (pm_q && word.vk)
            pre_w.post = 1'b1;
    end
    always @(posedge clk) begin
        if (chk_ck && reset_n && ce_a) begin
            // the sequencer has no DISPM source (uasm rejects it)
            if (ex && word.seq == SQ_DISPM) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: a DISPM word executed at %0t (the source is withdrawn)", $time);
            end
            if (upc_ab !== upc_n || pd !== pre_w || ra_ab !== ra_rb) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: the ROM's address or the derived bits differ at %0t", $time);
            end
            if (ex_b !== ex || d1_b !== dent || ig_b !== igo || sg_b !== sgo || len_b !== len
                || dc_b !== dcall || dr_b !== dret || ecr_b !== ec_reg || ecc_b !== ec_call
                || ech_b !== ec_head || sp_b !== sp_n
                || il_b !== il || w_b !== fmt_w) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: a tick A source changed in tick B at %0t", $time);
            end
        end
    end
    // the reference: the uncompressed 96-bit ROM (v35_urom_b0..b2.hex, same addresses), read
    // with the same address and enables. Every clock the word the core uses is compared with the
    // 96-bit word whole; tick B's early facts (word_nx's raw fields, pd_nx, KW) with the 96-bit
    // read data's; and the one-bit flops beside the word with the fields they stand for
    // the page bases the address select builds in (X NT and Y NT / NT1 at 128 + P, X R at 16 +,
    // Y R at 32 +) against the generated constants
    if (L40_XPAGE_NT != 128 || L40_YPAGE_NT != 128 + 48 || L40_YPAGE_NT1 != 128 + 96
        || L40_XPAGE_R != 16 || L40_YPAGE_R != 32) begin : g_pages
        $error("v35_useq: the L40 page bases differ from the address select's");
    end
    reg [31:0] rom0 [0:ROM_WORDS-1];
    reg [31:0] rom1 [0:ROM_WORDS-1];
    reg [31:0] rom2 [0:ROM_WORDS-1];
    integer i;
    initial begin
        for (i = 0; i < ROM_WORDS; i = i + 1) begin
            rom0[i] = 32'd0;
            rom1[i] = 32'd0;
            rom2[i] = 32'd0;
        end
        $readmemh({UROM_DIR, "v35_urom_b0.hex"}, rom0, 0, ROM_WORDS - 1);
        $readmemh({UROM_DIR, "v35_urom_b1.hex"}, rom1, 0, ROM_WORDS - 1);
        $readmemh({UROM_DIR, "v35_urom_b2.hex"}, rom2, 0, ROM_WORDS - 1);
    end
    reg [31:0] r0 = 32'd0, r1 = 32'd0, r2 = 32'd0;     // the reference's read data (ce_b)
    reg [31:0] q0 = 32'd0, q1 = 32'd0, q2 = 32'd0;     // ... its word register (ce_a)
    always @(posedge clk) begin
        if (!reset_n || ce_b) begin
            r0 <= rom0[raddr[10:0]];
            r1 <= rom1[raddr[10:0]];
            r2 <= rom2[raddr[10:0]];
        end
        if (!reset_n || ce_a) begin
            q0 <= r0;
            q1 <= r1;
            q2 <= r2;
        end
    end
    wire [95:0] rw_ref = {r2, r1, r0};
    wire [95:0] qw_ref = {q2, q1, q0};
    reg         ramen_c = 1'b1;             // RAMEN as the word register has it (the checker's)
    always @(posedge clk)
        if (!reset_n || ce_a)
            ramen_c <= ramen;
    v35_uword_t nx_raw, w_raw, nx_ref, w_ref;
    v35_upre_t  pd_ref;
    assign nx_raw = v35_uword_t'(rw_ref[UWORD_BITS-1:0]);
    assign w_raw = v35_uword_t'(qw_ref[UWORD_BITS-1:0]);
    // the reference with the early end's forcing (RAMEN 0): the E word's e / ro / nb, its
    // dispatch word's seq
    always_comb begin
        nx_ref = nx_raw;
        w_ref = w_raw;
        if (ee_nx) begin
            nx_ref.e = 1'b1;
            nx_ref.ro = !e2_nx;
            nx_ref.nb = 1'b0;
        end
        if (er_nx)
            nx_ref.ro = 1'b1;
        if (ed_nx)
            nx_ref.seq = SQ_DISP;
        if (ee_q) begin
            w_ref.e = 1'b1;
            w_ref.ro = !e2_q;
            w_ref.nb = 1'b0;
        end
        if (er_q)
            w_ref.ro = 1'b1;
        if (ed_q)
            w_ref.seq = SQ_DISP;
        // the access wait and the mode posts, decoded from the reference's own fields
        // (the next word with RAMEN, the word now with RAMEN as it was loaded: ramen_c)
        nx_ref = ref_mode(nx_ref, ramen);
        w_ref = ref_mode(w_ref, ramen_c);
        // a take point's target with the save-state request: the park's entries
        if (nx_ref.seq == SQ_TKI && pk)
            nx_ref.tgt = nx_ref.tgt == L40_TKI0 ? UROM_SS : UROM_SSK;
        if (w_ref.seq == SQ_TKI && pk_w)
            w_ref.tgt = w_ref.tgt == L40_TKI0 ? UROM_SS : UROM_SSK;
        // the derived POST bit the slot reads: a p1 word's in both modes
        pd_ref = pre(nx_ref);
        if (pre(nx_raw).post && nx_raw.vk && !ramen)
            pd_ref.post = 1'b1;
    end
    function automatic v35_uword_t ref_mode(input v35_uword_t w, input logic rm);
        ref_mode = w;
        if (w.f && w.flush) begin               // fa: never a FLUSH; F with RAMEN 1 only
            ref_mode.flush = 1'b0;
            if (!rm)
                ref_mode.f = 1'b0;
        end else if (pre(w).post && w.vk) begin // p1: posts with RAMEN 1 only
            if (!rm)
                ref_mode.bus = BQ_NONE;
        end else if (pre(w).post && w.flush) begin  // p0: posts with RAMEN 0 only, never a FLUSH
            ref_mode.flush = 1'b0;
            if (rm)
                ref_mode.bus = BQ_NONE;
        end else if (w.vk && w.flush && !w.bi && w.rl != RL_X)     // er: never a FLUSH
            ref_mode.flush = 1'b0;
    endfunction
    wire       kw_ref = nx_ref.d1 == MD_OPRW || nx_ref.d2 == MD_OPRW;
    always @(posedge clk) begin
        if (chk_on) begin
            // the word, whole
            if (word !== w_ref) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: the L40 word differs from the 96-bit ROM's at upc %0d at %0t",
                             upc, $time);
            end
            // the early facts of tick B
            if (pd_nx !== pd_ref || (e_kw && !kw_ref)
                || {wnx.e, wnx.f, wnx.nb, wnx.bi, wnx.vk, wnx.ro, wnx.rl, wnx.flush, wnx.pop, wnx.wid,
                    wnx.seq, wnx.cond, wnx.tgt}
                   !== {nx_ref.e, nx_ref.f, nx_ref.nb, nx_ref.bi, nx_ref.vk, nx_ref.ro, nx_ref.rl,
                        nx_ref.flush, nx_ref.pop, nx_ref.wid, nx_ref.seq, nx_ref.cond, nx_ref.tgt}
                || (esc ? (nx_ref.ra != RS_NONE || nx_ref.rb != RS_NONE)
                        : (wnx.ra !== nx_ref.ra || wnx.rb !== nx_ref.rb))) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: an early field or fact of the L40 read differs from the 96-bit ROM's at %0t",
                             $time);
            end
            // the one-bit flops beside the word
            if (su_q !== word.susp || iv_q !== (word.alu == AL_IVEC) || fi_q !== (word.alu == AL_FINT)
                || pa_q !== (word.susp && word.ist && word.d1 == MD_NONE && word.s1 == SR_ZERO
                             && word.d2 == MD_NONE && word.s2 == SR_ZERO && word.wr == RS_NONE
                             && word.ws == SR_ZERO && word.ea == EA_NONE && word.bus == BQ_NONE
                             && word.seg == SG_DEF && !word.pfx && !word.halt)) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: useq: a flop beside the word differs from its field at %0t", $time);
            end
        end
    end
    final if (chk_on && chk_n != 0)
        $display("v35 chk: useq: %0d changes in tick B", chk_n);
    /* verilator lint_on BLKSEQ */
`endif
endmodule
