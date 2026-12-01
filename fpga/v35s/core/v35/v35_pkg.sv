`timescale 1ns/1ps

// V35 microinstruction word and decode types. This file is the single source of the word's
// layout: the microcode assembler (validation/v35s/chains/uasm.py) reads the enums and the
// v35_uword_t struct below to pack the ROM, and generates the decode table included at the end
// (v35_udecode_tbl.svh: opcode byte, 0F second byte and group ModR/M -> routine entry and format
// bits).
//
// One word is one CPU clock. A word names registers, an ALU operation, an EA step, a bus
// request, a queue pop, the F wait, the E end, the sequencing and a loop-counter load; no field
// carries a clock count.
package v35_pkg;

    // ---- register selectors: the register RAM's read ports A / B and its write port ----
    // REG / RM the ModR/M fields, OPR the opcode's bits 2:0, DST / SRC by the format's direction
    // bit, the eight word registers by name (BYTE width: the low half, HIGH: the high half),
    // SREG the ModR/M reg field's segment, SOPR the opcode's bits 4:3 segment, the four segments
    // by name, PSW (write only: POP PSW's bits 11:0), BASE / INDEX the ModR/M mode's EA registers
    typedef enum logic [4:0] {
        RS_NONE = 5'd0, RS_REG = 5'd1, RS_RM = 5'd2, RS_OPR = 5'd3, RS_DST = 5'd4,
        RS_SRC = 5'd5, RS_AW = 5'd6, RS_CW = 5'd7, RS_DW = 5'd8, RS_BW = 5'd9, RS_SP = 5'd10,
        RS_BP = 5'd11, RS_IX = 5'd12, RS_IY = 5'd13, RS_SREG = 5'd14, RS_SOPR = 5'd15,
        RS_PS = 5'd16, RS_SS = 5'd17, RS_DS0 = 5'd18, RS_DS1 = 5'd19, RS_PSW = 5'd20,
        RS_BASE = 5'd21, RS_INDEX = 5'd22,
        // PSWA (write only): the whole PSW, RB and MD included
        RS_PSWA = 5'd23,
        // the save slots of the bank in PSW.RB: vector PC (+02), PSW save (+04), PC save (+06)
        RS_VPC = 5'd24, RS_PSWS = 5'd25, RS_PCS = 5'd26
    } v35_rsel_e;

    // ---- the width of this word's register accesses and ALU operation ----
    typedef enum logic [1:0] {
        WD_FMT = 2'd0, WD_BYTE = 2'd1, WD_WORD = 2'd2, WD_HIGH = 2'd3
    } v35_wid_e;

    // ---- sources: the moves', the ALU operands' and the write port's ----
    // RA / RB the RAM ports' data (this clock's read), TA TB TC the temporaries, SIG the last
    // ALU result (SIGMA), IMM the popped immediate by the format (a word, or a byte sign- or
    // zero-extended), IMM8 the first immediate byte zero-extended (a port number), OPR the bus
    // datum (the F word's), DISP the popped displacement / far segment, ADDR the address register,
    // PC the offset of the byte after the last the routine popped, VEC a break's vector address
    // (4n: n the popped type byte, or the format's for BRK 3 / BRKV), ONE 1
    typedef enum logic [3:0] {
        SR_ZERO = 4'd0, SR_RA = 4'd1, SR_RB = 4'd2, SR_TA = 4'd3, SR_TB = 4'd4, SR_TC = 4'd5,
        SR_SIG = 4'd6, SR_IMM = 4'd7, SR_IMM8 = 4'd8, SR_OPR = 4'd9, SR_PSW = 4'd10,
        SR_VEC = 4'd11, SR_DISP = 4'd12, SR_ADDR = 4'd13, SR_ONE = 4'd14, SR_PC = 4'd15
    } v35_src_e;

    // ---- move destinations (two moves a word) ----
    typedef enum logic [2:0] {
        MD_NONE = 3'd0, MD_TA = 3'd1, MD_TB = 3'd2, MD_TC = 3'd3, MD_ADDR = 3'd4,
        MD_OPRW = 3'd5
    } v35_mvd_e;

    // ---- the ALU (SIGMA <= f(x, y); the flags when wf) ----
    // GRP      the format's 3-bit operation (the 00-3F block, the 80-83 group)
    // SHI / SH1 / SHF  the shifter's loop: load, one step under the counter, the flags
    // MULI / MULS / MULF, DIVI / DIVS / DIVF  multiply and restoring divide, one bit a word
    // FLAG     the format's flag operation;  PSWL the PSW's low byte from x's high byte (SAHF)
    // ADD      16-bit x + y, no flags;  CITF the PSW's IE and BRK cleared (a break)
    // ADJ      adjust of AW by the format's operation (op3 1:0: ADJ4A ADJ4S ADJBA ADJBS)
    // CVBI / CVBF  CVTBD's divide: state from AL and the byte divisor y; the finish puts
    //          {quotient, remainder} in SIGMA (a zero divisor gives AH FFh, AL kept), S Z P of AL
    // CVDI / CVDF  CVTDB's multiply: state from AH and ten; the finish: the product's low byte
    //          plus AL into SIGMA's low byte, AH zero, the add's flags
    // BIT      op3 1:0's bit operation (TEST1 CLR1 SET1 NOT1) on x at bit y (modulo the width);
    //          TEST1 sets S Z P of the masked value, clears CY AC V
    // BCDI / BCDS / BCDF  BCD string: init (carry cleared, zero term set); one packed-BCD byte
    //          step (x destination, y source, op3 0 add else subtract, carry and zero term on
    //          the step latch); the string's flags from the latches
    // ROL12    one step of ROL4 / ROR4: the 12-bit ring {tmpb[7:0], tmpc[3:0]} rotated left by
    //          one, tmpb[15:8], tmpc[15:4] and SIGMA kept (ROL4 four steps, ROR4 eight)
    // STEP     x plus the element width (1 / 2), minus it with PSW.DIR set, no flags
    // BFR / BFL  the pair {tmpc, tmpb} rotated right / left by one (SIGMA kept)
    // BFI      tmpb's low w + 1 bits replaced by x's (w = tmpa[3:0], the width field)
    // BFM      tmpb masked to its low w + 1 bits
    // BFK      15 - x into SIGMA with the flags of the byte subtract (sign: the field crosses
    //          into the next word)
    // BFU      x[3:0] + y[3:0] + 1 into SIGMA (bits 3:0 the new offset, bit 15 the carry)
    typedef enum logic [5:0] {
        AL_NONE = 6'd0, AL_PASS = 6'd1, AL_GRP = 6'd2, AL_AND = 6'd3, AL_INC = 6'd4,
        AL_DEC = 6'd5, AL_NOT = 6'd6, AL_NEG = 6'd7, AL_INC2 = 6'd8, AL_DEC2 = 6'd9,
        AL_SEXT = 6'd10, AL_SIGNW = 6'd11, AL_SHI = 6'd12, AL_SH1 = 6'd13, AL_SHF = 6'd14,
        AL_MULI = 6'd15, AL_MULS = 6'd16, AL_MULF = 6'd17, AL_DIVI = 6'd18, AL_DIVS = 6'd19,
        AL_DIVF = 6'd20, AL_FLAG = 6'd21, AL_PSWL = 6'd22, AL_ADD = 6'd23, AL_CITF = 6'd24,
        AL_ADJ = 6'd25, AL_CVBI = 6'd26, AL_CVBF = 6'd27, AL_CVDI = 6'd28, AL_CVDF = 6'd29,
        AL_BIT = 6'd30, AL_BCDI = 6'd31, AL_BCDS = 6'd32, AL_BCDF = 6'd33, AL_ROL12 = 6'd34,
        AL_STEP = 6'd35, AL_BFR = 6'd36, AL_BFL = 6'd37, AL_BFI = 6'd38, AL_BFM = 6'd39,
        AL_BFK = 6'd40, AL_BFU = 6'd41,
        // CITB: CITF and BRKI set (the I/O trap); LTS: SIGMA[15] = x < y signed (CHKIND);
        // SFRA: {0Fh, x[7:0]} (the SFR offset); BTM: 1 << x[10:8] (the bit of BTCLR's IH);
        // BTC: x & ~y; P14: SIGMA[15] = the P14 pin as POLL reads it
        AL_CITB = 6'd42, AL_LTS = 6'd43, AL_SFRA = 6'd44, AL_BTM = 6'd45, AL_BTC = 6'd46,
        AL_P14 = 6'd47,
        // IVEC: SIGMA <- 4 x the vector the dispatch took (NMI 2, a maskable source's, single
        // step 1) and the acknowledge (the source's IF cleared, its level set in ISPR; NMI's
        // request cleared). SIGMA bit 15 marks a bank-switch take (bits 2:0 the level); 0 the
        // INT take (vector from the acknowledge cycle). FINT: the highest-priority level in
        // service cleared in ISPR (SIGMA kept)
        AL_IVEC = 6'd48, AL_FINT = 6'd49,
        // BSW: the bank switch's PSW (RB <- x[2:0], IE and BRK cleared, MD <- N/S); RBR: RB <-
        // x[2:0]; RBP: RB <- x[14:12]; CITN / CITS: CITF with MD <- 1 / 0 (BRKN / BRKS); VEC4:
        // SIGMA <- 4 x x[7:0] (the INT acknowledge's vector byte)
        AL_BSW = 6'd50, AL_RBR = 6'd51, AL_RBP = 6'd52, AL_CITN = 6'd53, AL_CITS = 6'd54,
        AL_VEC4 = 6'd55,
        // macro service: MSCA SIGMA <- 0E00h + 8 x the taken channel (its block in the on-chip
        // page); SFRH 0F00h + x[15:8] (the channel's SFR pointer); MSMD {DIR, 0, the 16-bit
        // mode}; MSEQ the character-search match (x's low byte against y's, mode 100) latched,
        // SIGMA <- x; MSDC SIGMA <- x[7:0] - 1 (the count), the service's end latched (count 0
        // or match: the source's MS bit cleared and its IF set); MSPC SIGMA <- x - 1 when the
        // take followed a HALT (the routine returns to it); MSDR {DIR, 0}
        AL_MSCA = 6'd56, AL_SFRH = 6'd57, AL_MSMD = 6'd58, AL_MSEQ = 6'd59, AL_MSDC = 6'd60,
        AL_MSPC = 6'd61, AL_MSDR = 6'd62,
        // DMA: the macro-service ops above read the DMA take's descriptor while one is taken;
        // DMS SIGMA <- x stepped by DMAC (y 0: SAR by PS, 1: DAR by PD; 01 +, 10 -, by W)
        AL_DMS = 6'd63
    } v35_alu_e;

    // ---- the EA step: the address register from the popped displacement (DISP), or base +
    // index + displacement of the ModR/M mode (BI: base on port A, index on port B) ----
    // REP, on an E word that posts nothing (a REP-page prefix cell's): the opcode this E pops
    // enters the running REP prefix's page (the loader keeps the opcode register and loads the
    // ModR/M register with the popped byte, so the dispatch reads the REP page's cell of it);
    // with `pfx` the segment prefix is the cell's byte's (ModR/M bits 4:3), else the prefix in
    // force is kept
    typedef enum logic [1:0] {
        EA_NONE = 2'd0, EA_DISP = 2'd1, EA_BI = 2'd2, EA_REP = 2'd3
    } v35_ea_e;

    // ---- a bus request posted (address register, write datum OPRW) ----
    typedef enum logic [2:0] {
        BQ_NONE = 3'd0, BQ_MEMR = 3'd1, BQ_MEMW = 3'd2, BQ_IOR = 3'd3, BQ_IOW = 3'd4,
        // INT acknowledge: an I/O read with /INTAK in place of the strobes; the routine posts
        // two, the second's datum D7-D0 the vector
        BQ_INTA = 3'd5,
        // MEMWD: a memory write posted before its datum (store-immediate forms). The request
        // stands from the post but is granted only on the clock the word that loads OPRW
        // executes, and then only when no fetch asks for the bus; after that it is an ordinary
        // write
        BQ_MEMWD = 3'd6,
        // RSV: announces a memory request posted three words later (the C7 / 81 cells with a
        // displacement) on the word that releases the displacement: rq_rs from this word to
        // the post, seen by the bus unit as req_ia with req_v low ("announced, may not
        // start"). Not a post: no request register is loaded
        BQ_RSV = 3'd7
    } v35_bus_e;

    // ---- the request's segment: DEF the default (a prefix's, else SS for a BP mode, else DS0),
    // SS (the stack: no override), DS1, DSP a prefix's else DS0 (an address formed without an EA
    // mode), ZERO segment 0 (the vector table) ----
    typedef enum logic [2:0] {
        SG_DEF = 3'd0, SG_SS = 3'd1, SG_DS1 = 3'd2, SG_DSP = 3'd3, SG_ZERO = 3'd4,
        SG_IDB = 3'd5,     // the on-chip page: segment {IDB, 00h}
        SG_TA = 3'd6,      // tmpa (macro service: the channel's memory segment)
        // NBI, on an E word that posts nothing: the next instruction's start is no boundary for
        // the maskable interrupt or the single step (NMI is still taken). POP PSW, RETI, FINT
        SG_NBI = 3'd7
    } v35_seg_e;

    // ---- a queue pop (one byte from the word register) into a popped-byte register ----
    typedef enum logic [2:0] {
        PP_NONE = 3'd0, PP_MODRM = 3'd1, PP_IL = 3'd2, PP_IH = 3'd3, PP_DL = 3'd4, PP_DH = 3'd5,
        PP_PORT = 3'd6,     // the port number (into IL, no take sync)
        PP_RD = 3'd7        // no byte popped: releases the displacement the EAC word's head
                            //   popped, its byte count by the ModR/M byte's mode
    } v35_pop_e;

    // ---- the loop counter's load ----
    // RB port B's low byte (CL), IL the first immediate byte, BITS the operand's bit count (8 or
    // 16 by the format's width), LEN the instruction's bytes still to pop (the trap routine),
    // CLH (CL + 1) / 2 (the BCD strings' byte pairs), SIG SIGMA's low four bits (the bit fields'
    // loops). STOP: no load; on a halt word it makes the halt STOP's (released by NMI alone,
    // 2^19 clocks after it)
    typedef enum logic [2:0] {
        CN_NONE = 3'd0, CN_RB = 3'd1, CN_IL = 3'd2, CN_BITS = 3'd3, CN_LEN = 3'd4, CN_CLH = 3'd5,
        CN_SIG = 3'd6, CN_STOP = 3'd7
    } v35_cnt_e;

    // ---- sequencing ----
    // JC / JNC on a condition; LOOP: the counter decremented, jump while it is not zero; DISPM
    // the dispatch on the byte this word pops (unused: the assembler rejects it); DISP the
    // dispatch on the opcode the E word popped; EAC: a 0F form's ModR/M byte popped by this word
    // decides the next word (register mode: the target; memory mode: the EA head of the mode
    // called, returning to the next word; mod 00 without a head: the next word); TKI a REP
    // string's take point: the target (the string's interrupt entry) when an interrupt is taken
    // here, else the next word; TRAP: the next word, with the divide error raised
    typedef enum logic [3:0] {
        SQ_NEXT = 4'd0, SQ_JMP = 4'd1, SQ_JC = 4'd2, SQ_JNC = 4'd3, SQ_CALL = 4'd4,
        SQ_RET = 4'd5, SQ_LOOP = 4'd6, SQ_DISPM = 4'd7, SQ_DISP = 4'd8, SQ_EAC = 4'd9,
        SQ_TKI = 4'd10,
        SQ_TRAP = 4'd11
    } v35_seq_e;

    // ---- jump conditions (registered state only) ----
    // CNTZ the loop counter is zero, SGN SIGMA's sign (by the width), DTRAP the divide error,
    // WORD the format's width is a word, XC the transfer's condition by the format (`xc`: the
    // sixteen PSW conditions of 70-7F, BRKV's V, DBNZE / DBNZNE's Z test, DBNZ's and BCWZ's
    // counter test on SIGMA), SNZ SIGMA is not zero, SGD the units' sign latch (MULI: the
    // operands' signs differ; DIVI: the quotient's sign), DN the divide's dividend negative
    typedef enum logic [2:0] {
        CD_CNTZ = 3'd0, CD_SGN = 3'd1, CD_DTRAP = 3'd2, CD_WORD = 3'd3, CD_XC = 3'd4,
        CD_SNZ = 3'd5, CD_SGD = 3'd6, CD_DN = 3'd7
    } v35_cond_e;

    // ---- the operand bytes a word releases from the queue's occupancy ----
    // X: no byte released; the word is a bus request's request word and waits while a fetch
    // cycle started on an earlier clock runs, its last clock included
    typedef enum logic [1:0] {
        RL_0 = 2'd0, RL_1 = 2'd1, RL_2 = 2'd2, RL_X = 2'd3
    } v35_rl_e;


    localparam int UADDR_W = 12;      // microaddress width (sequencer, word target)
    // the decode tables' entry width (the ROM's 2,048 words); the loader zero-extends to UADDR_W
    localparam int UENT_W = 11;

    // ---- the microinstruction (MSB first) ----
    typedef struct packed {
        v35_rsel_e  ra;         // RAM port A's register (read)
        v35_rsel_e  rb;         // RAM port B's register (read)
        v35_rsel_e  wr;         // the write port's register
        v35_src_e   ws;         // ... its data
        v35_wid_e   wid;        // the width of this word's register accesses and ALU op
        v35_mvd_e   d1;         // move 1: d1 <= s1
        v35_src_e   s1;
        v35_mvd_e   d2;         // move 2: d2 <= s2
        v35_src_e   s2;
        v35_alu_e   alu;        // SIGMA <= alu(ax, ay)
        v35_src_e   ax;
        v35_src_e   ay;
        logic       wf;         // W: the ALU's flags written
        v35_ea_e    ea;         // the EA step into the address register
        v35_bus_e   bus;        // a bus request posted
        v35_seg_e   seg;        // ... its segment
        v35_pop_e   pop;        // a queue byte popped
        logic       e;          // E: the next opcode popped (one word follows)
        logic       f;          // F: wait for the requested datum
        v35_cnt_e   cnt;        // the loop counter's load
        v35_seq_e   seq;
        v35_cond_e  cond;
        logic [UADDR_W-1:0] tgt;    // the jump / call / loop target
        logic       pfx;        // the segment prefix set (the format's)
        logic       susp;       // SUSP: prefetching suspended from this word to the FLUSH
        logic       flush;      // the queue flushed, the stream from SIGMA in PS
        logic       halt;       // halted
        logic       vk;         // SR_VEC reads the word's tgt field as the vector number; on a
                                //   bus-wait word (bi or rl=X, no SR_VEC source) the wait's
                                //   second kind `alt`: bi alone C (the commit word), rl=X with
                                //   bi V (the late request word), rl=X alone A (not on a lagged
                                //   slot's first clock)
        logic       ist;        // SR_PC reads the instruction's start (its first prefix's)
        logic       nb;         // on an E word: the next instruction's start is no boundary
                                //   (no interrupt or single step taken: a prefix, EI, DI, a
                                //   segment register's load)
        // The releases: what the word gives back to the queue's occupancy count (the request
        // line's count), independent of the physical pops. The assembler fills the default (a
        // pop word releases its byte, the E word the next opcode) unless the routine names them
        logic       ro;         // the next opcode released
        v35_rl_e    rl;         // operand bytes released (0 to 2); RL_X: none, a request word
        logic       bi;         // B: the word waits while a fetch cycle runs from its third
                                //   clock to its last; on a FLUSH word, while a fetch cycle
                                //   started on an earlier clock runs, its last clock included;
                                //   on a word that posts, until the bus will be free for its
                                //   request on the next clock (no cycle running then, no fetch
                                //   starting now)
    } v35_uword_t;

    localparam int UWORD_BITS = $bits(v35_uword_t);
    localparam int UROM_BANKS = 3;          // 32-bit slices, bank 0 the low bits

    // ---- the decode (generated tables in v35_udecode_tbl.svh) ----
    // the opcode's entry and format bits (the first level, from the E pop's opcode register)
    typedef struct packed {
        logic [UENT_W-1:0] entry;
        logic       trap;       // no routine (the trap routine pops the instruction's bytes)
        logic       has_modrm;
        logic       w;          // the operand width
        logic       d;          // the direction (DST = d ? REG : RM)
        logic       immw;       // the immediate is a word
        logic       sx;         // a byte immediate is sign-extended
        logic [2:0] op3;        // the format's operation (00-3F: bits 5:3; the flag op; the
                                //   vector number of BRK 3 and BRKV)
        logic [2:0] seg;        // a segment prefix: {1, sreg} (0: none)
        logic [2:0] len;        // the bytes after the opcode (no ModR/M form; the trap's)
        logic       e2;         // the E word pops the opcode's second byte with it (a short
                                //   transfer's displacement, into IL)
        logic [4:0] xc;         // the transfer's condition (CD_XC): 0-15 the PSW condition of
                                //   the encoding's low nibble (70-7F; BRKV's V; DBNZNE's NZ and
                                //   DBNZE's Z, the loop's continuing), 16 SIGMA != 0, 17 SIGMA == 0
        logic       pg;         // the 0F page: the E word pops the second opcode byte with the
                                //   opcode (into the ModR/M register); the dispatch reads the
                                //   second level on it
        logic       io;         // an I/O form (IN OUT INM OUTM): with PSW.BRKI 0 the dispatch
                                //   enters the I/O trap (vector 19) instead
        logic [1:0] lead;       // the instruction's boundary comes no sooner than `lead` clocks
                                //   after its opcode's release (0: no bound)
        logic       hlt;        // from the opcode's release nothing more is fetched (HALT)
        logic       m3;         // the boundary waits for three bytes behind the staged opcode
                                //   (a ModR/M opcode other than the groups FE / F7)
        logic       rp;         // a REP prefix: its E pop takes the prefix alone (into the
                                //   ModR/M register too), so its dispatch reads the REP page at
                                //   the prefix's own byte, whose E word (ea=REP) pops the string
                                //   opcode into the page
    } v35_udec_t;

    // the second level, on the popped ModR/M byte (or the 0F page's second byte)
    typedef struct packed {
        logic [UENT_W-1:0] entry;
        logic       trap;
        logic [2:0] op3;        // the group's operation (the reg field), or the block's
        logic       ea;         // a memory cell: the dispatch calls the EA head of the ModR/M
                                //   byte's mode, returning to the routine's entry (its add)
        logic       eab;        // ... the book's EA heads; else the pops alone
        logic       eaq;        // ... the measured heads (MOV r,mem / MOV mem,r): the ModR/M
                                //   byte's release, the request word, the add, the
                                //   displacement's release, one a word, in every mode
        logic       w;          // the 0F page's operand width (the second byte's bit 0 for the
                                //   bit operations; the bit fields' word)
        logic       io;         // a REP I/O string cell (REP INM / OUTM): the I/O trap
    } v35_udecm_t;

    `include "v35_udecode_tbl.svh"

endpackage
