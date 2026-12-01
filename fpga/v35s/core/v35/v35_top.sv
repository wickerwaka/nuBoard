`timescale 1ns/1ps

// V35 CPU core: top level.
//
// Holds the CPU clock divider, the reset exit, the two ticks of each CPU clock, the pins' idle
// forcing during reset, and the wiring of the front end (bus unit, prefetch queue, loader), the
// microsequencer, the datapath, the register RAM, the interrupt controller, the SFR block and
// the save-state controller. The refresh controller is instantiated but its request is ignored.
//
// Each CPU clock has two ticks (enables `ce_a` / `ce_b`):
//   tick A  from ce_a: the queue's delivery and window; the microinstruction's stalls, pops and
//           RAM read addresses; the decode lookups; the bus unit's grant
//   tick B  from ce_b: the RAM's data, the ALU, the EA step, the write port, the next
//           microaddress (the ROM read at ce_a)
// Quartus 17.1 reads one import in a module header, so the imports sit in $unit scope
// verilator lint_off IMPORTSTAR
import v35_front_pkg::*;
import v35_pkg::*;
// verilator lint_on IMPORTSTAR
module v35_top
#(
    parameter int RESET_REFRESH_STATE = 15,     // CPU state of the reset refresh's /REFRQ
    parameter int RESET_FETCH_STATE = 25        // CPU state of the first fetch
) (
    input  wire        clk,             // fabric clock; every register in the core is clocked by it
    input  wire        ce,              // X1's rise (a CPU clock is 2, 4 or 8 of these: PRC.PCK, 8 from reset)
    input  wire        reset_n,         // RESET, active low
    input  wire [15:0] data_in,         // D15-D0 as the bus drives them (sampled mid-B3)
    // The input pins are asynchronous: each lands in a register before any logic reads it.
    input  wire        ns,              // N/S: 1 normal mode, 0 secure mode
    input  wire        nmi,             // NMI (edge selected by INTM ESNMI)
    input  wire [2:0]  intp_n,          // /INTP0-2 (each edge selected by INTM ES0-2)
    input  wire        int_req,         // INT, high requests (read while PMC1 bit 4 selects P14's INT; POLL reads it while PM1 bit 4 makes P14 an input)
    input  wire [1:0]  dmarq,           // DMARQ0/1, high requests
    input  wire [1:0]  rxd,             // RxD0/1 (idle high)
    input  wire [1:0]  cts_n,           // /CTS0/1
    input  wire        ready,           // READY, low extends a bus cycle; read only while PMC1 bit 7 selects P17's READY (its only source)
    input  wire        hldrq,           // HLDRQ, high requests the bus; read only while PMC2 bit 7 selects P27's HLDRQ (its only source)
    // The multiplexed address: the row in B1, the column in B2.
    output reg         a0,              // A0
    output reg         a19,             // A19
    output reg         a18_ube,         // A18 in B1; /UBE (low: the high byte is accessed) in B2
    output reg  [8:0]  mux_address,     // B1: A17-A9 (the row); B2: A9, A8-A1 (the column)
    output reg  [15:0] data_out,        // the write datum
    output reg         mreq_n,          // /MREQ, active low
    output reg         mstb_n,          // /MSTB, memory strobe, active low
    output reg         iostb_n,         // /IOSTB, I/O strobe, active low
    output reg         read_write,      // R/W: 1 read, 0 write
    output reg         refrq_n,         // /REFRQ, refresh request, active low
    output wire        intak_n,         // /INTAK (P13 while PMC1 bit 3 selects it; 1 otherwise)
    // Ports P0-P2. Where an output enable is 0 the output bit holds the level last driven and the
    // pin is the board's. P10-P12, P20, P23 and P27 are never driven.
    input  wire [7:0]  p0_in,           // P0 pin levels; a bit in input mode reads its pin
    input  wire [7:0]  p1_in,           // P1 pin levels (P10-P12 read NMI, /INTP0-1; P17 its pin, not `ready`)
    input  wire [7:0]  p2_in,           // P2 pin levels (P27 its pin, not `hldrq`)
    output wire [7:0]  p0_out,          // P0 levels the CPU drives (latch or output function, CLKOUT on P07)
    output wire [7:0]  p0_oe,           // 1: the CPU drives the P0 bit (output mode or a selected function)
    output wire [7:0]  p1_out,          // P1 levels the CPU drives
    output wire [7:0]  p1_oe,           // 1: the CPU drives the P1 bit
    output wire [7:0]  p2_out,          // P2 levels the CPU drives
    output wire [7:0]  p2_oe,           // 1: the CPU drives the P2 bit
    // The output functions, each as its pin shows it (same clock as p*_out); each reads its
    // inactive level 1 while its PMC bit does not select it.
    output wire        tout,            // TOUT on P15 (PMC1 bit 5)
    output wire        sck0_n,          // /SCK0 on P16 (PMC1 bit 6)
    output wire [1:0]  dmaak_n,         // /DMAAK0 on P21, /DMAAK1 on P24 (PMC2 bits 1, 4)
    output wire [1:0]  tc_n,            // /TC0 on P22, /TC1 on P25 (PMC2 bits 2, 5)
    output wire        hldak_n,         // /HLDAK on P26 (PMC2 bit 6)
    output wire        clkout,          // CLKOUT on P07 (PMC0 bit 7; also CLKOUT's level in STOP)
    output wire [1:0]  txd,             // TxD0/1, always driven (idle high)
    output wire        rsck0,           // the /CTS0 pin's output: channel 0's RSCK0 while rsck0_oe, else the level last driven
    output wire        rsck0_oe,        // 1: /CTS0 is driven (channel 0 in I/O interface mode)
    // Secure mode translation table load port. Load it while the core is held in reset; the core
    // never initialises it.
    input  wire        tt_we,           // one fabric clock writes tt_d at tt_a
    input  wire [7:0]  tt_a,            // table index (the byte value translated)
    input  wire [7:0]  tt_d,            // table entry
    // Save state. Tie ss_req, ss_rd and ss_we low where it is not used.
    input  wire        ss_req,          // high parks the core; low resumes it (written words loaded back first)
    output wire        ss_parked,       // the core is frozen and its state is in the state port
    input  wire [9:0]  ss_addr,         // state port word address (v35_ss_map.tsv)
    input  wire [15:0] ss_din,          // state port write datum
    input  wire        ss_we,           // while parked: write ss_din at ss_addr (one word a clock)
    input  wire        ss_rd,           // while parked: read the word at ss_addr
    output wire [15:0] ss_dout,         // the word read, valid with ss_valid
    output wire        ss_valid         // ss_dout valid, four fabric clocks after ss_rd
);
    // ---------------------------------------------------------------- SFRs
    wire [7:0] prc, rfm, idb;
    wire [15:0] wtc;
    // the SFR page's access port (the bus unit's on-chip cycle)
    wire sfr_wr;                        // lands at ce_a itself: tick A sees the new value
    wire sfr_pend;                      // a store captured, landing at the coming ce_a
    wire [19:0] sfr_a;
    wire [1:0] sfr_w;
    wire [15:0] sfr_d;
    // the on-chip read and FLAG
    wire [15:0] sfr_rd;
    wire        sfr_rdgo;               // an SFR read cycle started at the last ce_a
    wire [1:0]  psw_f;
    wire        flag_we;
    wire [1:0]  flag_d;
    // the interrupt controller's links: the IC registers' bytes, INTM, the IC stores, and the
    // IF bits and ISPR it owns
    wire [8*15-1:0] ic_b;
    wire [7:0]  intm, ispr;
    wire [14:0] ic_we, ic_wd, ic_if;
    // macro service: the sources' control registers, the end's MS clear, the request, the take's
    // kind and channel / mode / direction, the end (the EU's strobe)
    wire [8*15-1:0] ms_b;
    wire [14:0] ms_clr;
    wire        tk_ms, ms_dir, ms_end;
    wire [2:0]  ms_ch, ms_mode;         // ms_ch: a DMA take's channel too
    wire        ms_hlt;
    wire        int_on;                 // the INT request (the level, PMC1 bit 4)
    wire [14:0] pf_set;                 // the peripherals' IF requests
    wire [14:0] pf_pre;
    // DMA: the request and the take's descriptor (v35_dma's registers), the take, the routine's
    // TC update and last transfer (the EU's), the bus unit's DMA cycle windows
    wire        dm_v, dm_go, dm_ch, dm_in, dm_out, dm_w;
    wire [1:0]  dm_ps, dm_pd;
    wire        take_d, dm_smp, dm_tend, dm_tlast, dm_last, req_dk, b_dk, b_dkt, dm_rs;
    wire        tk_dm;                  // the last take is a DMA transfer's (v35_intc)
    // bus hold and READY (v35_sfr's registers to the bus unit, /HLDAK back to the pins)
    wire        b_hrq, b_hlda_n, b_rdy_en, b_rdy_lv;
    wire        st_nm;                  // STOP's NMI caught (v35_intc), CLKOUT's gate (v35_sfr)
    wire        x_stop;                 // STOP's halt word executes (v35_useq)
    v35_sfr sfr (.clk, .reset_n, .wr(sfr_wr), .wr_pend(sfr_pend), .addr(sfr_a), .width(sfr_w), .data(sfr_d),
                 .prc, .wtc, .rfm, .idb,
                 .ce_rd(ce_b), .rd_data(sfr_rd),
                 .rd_go(sfr_rdgo), .psw_f,
                 .int_req, .dmarq, .rxd, .cts_n, .ready, .hldrq, .flag_we, .flag_d, .poll_p14,
                 .ic_b, .intm, .ic_we, .ic_wd, .ic_if, .ispr, .int_on, .ms_b, .ms_clr,
                 .ce_a, .p0_in, .p1_in, .p2_in, .intak_n, .p0_out, .p0_oe, .p1_out, .p1_oe, .p2_out,
                 .p2_oe, .tout, .sck0_n, .dmaak_n, .tc_n, .hldak_n, .clkout, .txd, .rsck0, .rsck0_oe,
                 .pf_set, .pf_pre,
                 .dm_take(take_d), .dm_tend, .dm_tlast, .dm_rs, .dm_smp, .dm_last, .dk(b_dk),
                 .dkt(b_dkt), .dm_v,
                 .dm_go, .dm_ch, .dm_in, .dm_out, .dm_w, .dm_ps, .dm_pd,
                 .hrq(b_hrq), .hlda_n(b_hlda_n), .rdy_en(b_rdy_en), .rdy_lv(b_rdy_lv),
                 .x_stop, .st_nm, .ss_shn, .ss_ci(ci_sfr), .ss_co(co_sfr), .ss_a, .ss_d, .ss_sw, .ss_q(q_st));

    // ---------------------------------------------------------------- CPU clock
    // The divider is a free-running X1/8 count from reset: `x_count` counts every X1 rise and
    // wraps at 8 whatever the PCK. A CPU clock's edge is where the count's low PCK-dependent bits
    // (`x_last`: 1 at fX/2, 3 at fX/4, 7 at fX/8) are 0, its middle where they equal `x_mid`. A
    // PRC store never re-phases the count: the new PCK is taken at the count's wrap, so the CPU
    // clock stays on the X1/8 grid counted from reset.
    // The save state's freeze (`frz`) stops the count: no ce_a, ce_b, ce_e or ce_mid while
    // frozen, and the first enable after the resume is the ce_b that was due.
    wire frz;
    // save state: the shift path's enable, each segment's input and output ({pck, x_count} is
    // the last segment), the state port's index, datum and write strobes, the byte store's word
    wire        ss_sh, ss_shn, ci_eu, ci_bus, ci_intc, ci_sfr, ci_top, co_eu, co_bus, co_intc, co_sfr;
    wire [9:0]  ss_a;
    wire [15:0] ss_d, q_st;
    wire        ss_rw, ss_sw;
    reg [2:0] x_count = 3'd0;
    reg [1:0] pck = 2'd2;
    wire [2:0] x_last = pck == 2'd0 ? 3'd1 : pck == 2'd1 ? 3'd3 : 3'd7;
    wire [2:0] x_mid = pck == 2'd0 ? 3'd1 : pck == 2'd1 ? 3'd2 : 3'd4;
    wire state_start = reset_n && ce && !frz && (x_count & x_last) == 3'd0;
    wire state_mid = reset_n && ce && !frz && (x_count & x_last) == x_mid;
    always @(posedge clk) begin
        if (!reset_n) begin
            x_count <= 3'd0;
            pck <= 2'd2;
        end else if (ce && !frz) begin
            x_count <= x_count + 1'b1;
            if (x_count == 3'd0)
                pck <= prc[1:0];
        end else if (ss_sh)
            {pck, x_count} <= {pck[0], x_count, ci_top};    // the save state's shift path
    end

    // ---------------------------------------------------------------- the reset exit
    reg [5:0] state_n = 6'd0;
    reg started = 1'b0;
    always @(posedge clk) begin
        if (!reset_n) begin
            state_n <= 6'd0;
            started <= 1'b0;
        end else if (state_start) begin
            started <= 1'b1;
            if (started && state_n != 6'd63)
                state_n <= state_n + 1'b1;
        end
    end
    wire [5:0] state_now = started ? state_n : 6'd0;
    reg core_run = 1'b0;
    always @(posedge clk) begin
        if (!reset_n)
            core_run <= 1'b0;
        else if (state_start && started && state_n + 6'd1 == 6'(RESET_FETCH_STATE - 1))
            core_run <= 1'b1;
    end
    wire core_reset_n = reset_n && core_run;
    localparam int RX_LEN = 5;      // RFM FCh: RFW 2 waits, 5 states
    reg rx_refrq_n = 1'b1;
    always @(posedge clk) begin
        if (!reset_n)
            rx_refrq_n <= 1'b1;
        else if (state_mid && !core_run) begin
            if (state_now == 6'(RESET_REFRESH_STATE))
                rx_refrq_n <= 1'b0;
            else if (state_now == 6'(RESET_REFRESH_STATE + RX_LEN - 1))
                rx_refrq_n <= 1'b1;
        end
    end
    localparam int INIT_COUNTER = (8 + (RESET_FETCH_STATE - 1) - (RESET_REFRESH_STATE - 1)) % 128;

    // The two enables of a CPU clock. A cycle granted on a clock shows B1 from the CPU clock's
    // edge after it, the strobes move at the clock's middle, and a read's datum is on the pins at
    // mid-B3, where it is sampled. The core's clock is placed half a CPU clock later so that its
    // first tick starts from the sampled datum:
    //   ce_a  the CPU clock's middle (ce_mid): every architectural register and the bus unit's
    //         read latch. Tick A runs from here through the grant.
    //   ce_b  the CPU clock's edge: the pipeline registers holding tick A's results; the pins'
    //         edge (B1's address, B2's column) takes the grant there. Tick B runs from here to
    //         the next ce_a.
    // The write datum is driven at mid-B2. No input reaches logic without first landing in a
    // register.
    // Simulation only: +v35_ceb=K puts ce_b K fabric ticks after ce_a (K = 1..3); the pins' edge
    // stays at the CPU clock's edge.
    // ce_a waits for a ce_b since the core left reset, so the ce_b registers hold tick A's
    // results of the clock the ce_a ends.
    wire ce_mid = state_mid;
    wire ce_e = state_start && core_run;            // the pins' edge
    reg  [2:0] ceb_age = 3'd7;          // fabric ticks since the CPU clock's middle (sat 7)
    reg        b_seen = 1'b0;
    wire       ce_b;
    always @(posedge clk) begin
        if (!reset_n)
            ceb_age <= 3'd7;
        else if (state_mid)
            ceb_age <= 3'd1;
        else if (ceb_age != 3'd7 && !frz)       // stands while frozen
            ceb_age <= ceb_age + 3'd1;
        if (!core_reset_n)
            b_seen <= 1'b0;
        else if (ce_b)
            b_seen <= 1'b1;
    end
    wire ce_a = state_mid && core_run && b_seen;
`ifndef SYNTHESIS
    reg  [2:0] ceb_k = 3'd0;
    integer    ceb_arg = 0;
    initial begin
        if ($value$plusargs("v35_ceb=%d", ceb_arg) && ceb_arg >= 0 && ceb_arg <= 3
            && !$test$plusargs("v35_ticks=2"))
            ceb_k = 3'(ceb_arg);
    end
    assign ce_b = core_run && !frz && !state_mid && (ceb_k == 3'd0 ? state_start : ceb_age == ceb_k);
`else
    assign ce_b = core_run && state_start;
`endif
    wire ce_tb = ce_a;                  // the function bench's hook: o_ce

    // ---------------------------------------------------------------- the nets between stages
    // bus
    wire        b_eu_dlv;               // an EU cycle's datum delivered now (either half)
    wire        dlv_fetch, dlv_fetch_nx;    // a fetched word delivered
    wire [15:0] b_done_data;
    wire [15:0] b_done_nx16;            // its next value and load (the loader's tag register)
    wire        b_done_ld;
    // tick B: the next values of the facts the sequencer's stall reads (the D nets of the
    // modules' ce_a registers)
    wire        b_done_nx;
    wire [2:0]  q_st_nx;
    wire        q_od_nx, q_dc_nx;
    wire        l_qs_nx;
    wire        e_ordy_nx, e_rqb_nx;
    // the bus unit's pacing inputs and outputs: the next word's kind, the hold; the EU's request
    // standing and memory request standing next; the queue's occupancy compares; the loader's
    // stream facts and releases; HALT's request delay; the sequencer's dispatch bit
    v35_wk_t    s_wk_nx;
    wire        b_ph_nx, e_rqv_nx, e_rqm_nx;
    wire        b_wl_b;                 // the last byte cycle of the EU's write granted now
    v35_lvq_t   q_lv;
    v35_lvn_t   q_lv_nx;
    v35_sf_t    l_sf_nx;
    wire        l_hp_b, s_wdisp, s_wdisp_nx;
    wire [2:0]  l_rls;
    // the grant and the EU request port
    wire        g_fetch;
    wire        req_v, req_width, req_ack, req_done;
    wire [1:0]  req_cyc;
    wire [19:0] req_addr;
    wire [15:0] req_data;
    // queue
    wire [7:0]  qv0, qv1;
    wire [1:0]  ld_pop;                 // 0 to 2 bytes off the queue's head
    wire [19:0] q_fetch_addr;
    wire [2:0]  q_avail, q_stored;
    wire [15:0] q_ip;                   // the queue's head byte's offset in PS
    wire [7:0]  q_h0;                   // the queue's registered head facts
    wire        q_hod;
    wire [QTAG_W-1:0] q_h0t;            // the byte tag the queue stores
    wire [2*QTAG_W-1:0] ld_dlv_tag;
    wire        q_fetch_req;
    // the loader: the word register, the popped bytes, the decode
    wire        q_stall, dcall;
    wire        ec_reg, ec_call;                // the EAC word's mode facts
    wire [UADDR_W-1:0] ec_head;
    wire [UADDR_W-1:0] dent, dret;
    wire [7:0]  ld_opc, ld_modrm, ld_il, ld_ih, ld_dl, ld_dh;
    wire [2:0]  ld_op3, ld_len;
    v35_udec_t  fmt;
    v35_udecm_t dec2;
    // the sequencer
    v35_uword_t word, word_nx;
    wire [7:0]  ld_opc_nx, ld_modrm_nx;   // tick B: the values loading at ce_a
    v35_udec_t  fmt_nx;
    wire [6:0]  ra_early, rb_early;
    wire        ex, ex_b, halted;
    wire        w_fa;                // the sequencer's access wait, for the EU's datum flag
    wire        w_dispm;                        // the word's derived bits (registers)
    wire        w_dispm_nx;                     // tick B: the next word's
    wire        w_erep, w_erep_nx;              // e && ea == EA_REP (registered; tick B: the next word's)
    // the sequencer's take points and acts: the dispatch, a string's take point, an E word, a
    // FLUSH; STOP's halt word, the take's IVEC word, FINT
    wire        x_disp, x_tki, x_end, x_nb, x_nbi, x_flush, w_stop, x_ivec, x_fint;   // x_stop: declared above
    wire        x_park;                 // the save state's park word executes
    wire        pk;                     // the save-state request held (v35_intc's)
    // the datapath
    wire        opr_rdy, rq_busy, c_sgn, c_dtrap;
    wire        c_xc, c_snz, c_f1, c_dn, q_susp;    // the transfer's conditions; prefetch suspended
    wire [15:0] ld_ip;                  // the instruction pointer
    wire [15:0] ld_ins_ip;              // the instruction's start (its first prefix's)
    wire        psw_md;                 // PSW.MD
    wire [15:0] q_tq;                   // the queue's table reading of its head bytes
    wire        psw_brki, poll_p14;     // PSW.BRKI; the P14 pin as POLL reads it
    wire        psw_ie, psw_brk;        // PSW.IE, PSW.BRK
    wire        psw_ie_r;               // PSW.IE, the register
    wire [4:0]  tk_vec;
    wire        igo;                    // an interrupt taken at the dispatch
    wire        sgo;                    // an interrupt taken at a string's take point
    wire        tk_bs, tk_int;          // the take's kind (bank switch, INT)
    wire [2:0]  tk_lv;                  // the bank-switch take's level
    wire        req_ia;                 // the EU's request is an INT acknowledge
    wire [7:0]  rb_lo;
    wire [3:0]  sig_lo;                             // SIGMA's low four bits
    wire [15:0] flush_off;
    wire [19:0] ps_base;
    wire [6:0]  ra_next, rb_next, wa_addr;
    wire        wa_en;
    wire [1:0]  wa_be;
    wire [15:0] wa_data, ra_data, rb_data;
    // the on-chip data path: the register RAM's port C read, the internal RAM's write (the bus
    // unit's registers: landing at the coming ce_b)
    wire [15:0] oc_rd;
    wire        oc_we;
    wire [6:0]  oc_wa;
    wire [1:0]  oc_be;
    wire [15:0] oc_wd;

    wire        ramen = prc[6];     // PRC.RAMEN

    // ---------------------------------------------------------------- the bus unit
    wire c_a0, c_a19, c_a18_ube, c_mreq_n, c_mstb_n, c_iostb_n, c_read_write, c_refrq_n;
    wire [8:0] c_mux_address;
    wire [15:0] c_data_out;
    v35_bus bus (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b, .ce_e, .ce_mid, .wtc,
        .idb, .ramen, .sfr_rd, .oc_rd,
        .req_v, .req_cyc, .req_addr, .req_width, .req_data, .req_ack, .req_done,
        .req_ia, .intak_n, .req_dk, .dk(b_dk), .dkt(b_dkt),
        .hrq(b_hrq), .hlda_n(b_hlda_n), .rdy_en(b_rdy_en), .rdy_lv(b_rdy_lv),
        .fetch_req(q_fetch_req), .fetch_addr(q_fetch_addr),
        .g_fetch,
        .eu_dlv(b_eu_dlv),
        .dlv_fetch,
        .done_data(b_done_data), .done_nx(b_done_nx16), .done_ld(b_done_ld),
        .dlv_fetch_nx, .eu_done_nx(b_done_nx),
        .wk_nx(s_wk_nx), .ex, .eu_rq_nx(e_rqv_nx), .rqm_nx(e_rqm_nx), .lv_q(q_lv), .lv_nx(q_lv_nx),
        .sf_nx(l_sf_nx), .ph_nx(b_ph_nx), .wl_b(b_wl_b),
        .sfr_wr, .sfr_pend, .sfr_a, .sfr_w, .sfr_d, .sfr_rdgo,
        .oc_we, .oc_wa, .oc_be, .oc_wd,
        .a0(c_a0), .a19(c_a19), .a18_ube(c_a18_ube), .mux_address(c_mux_address),
        .data_out(c_data_out), .mreq_n(c_mreq_n), .mstb_n(c_mstb_n), .iostb_n(c_iostb_n),
        .read_write(c_read_write), .refrq_n(c_refrq_n), .data_in, .ss_shn, .ss_ci(ci_bus), .ss_co(co_bus)
    );

    // ---------------------------------------------------------------- the queue
    // The first fetch's address: FFFF0h (PS FFFFh, IP 0). The function bench sets a test's
    // PS:IP here through `verilator public` hooks (simulation only). The queue's prefetch
    // pointer and head offset are offsets in PS: in reset they load tb_reset_ip.
`ifndef SYNTHESIS
    reg [19:0] tb_reset_addr = 20'hFFFF0;
    reg [15:0] tb_reset_ip = 16'h0000;
`else
    wire [15:0] tb_reset_ip = 16'h0000;
`endif
    // q_susp: the request line held low from a SUSP word to the FLUSH
    v35_queue queue (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b,
        .fetch_req(q_fetch_req), .fetch_addr(q_fetch_addr),
        .fetch_go(g_fetch), .dlv_v(dlv_fetch), .dlv_data(b_done_data), .dlv_tag(ld_dlv_tag),
        .vb0(qv0), .vb1(qv1), .avail(q_avail), .hip(q_ip), .stored(q_stored), .h_q0(q_h0), .h_odd(q_hod), .h_q0t(q_h0t), .pop_n(ld_pop),
        .flush(x_flush), .flush_addr(flush_off), .reset_ip(tb_reset_ip), .susp(q_susp), .ps_base,
        .stored_nx(q_st_nx), .odd_nx(q_od_nx), .discard_nx(q_dc_nx),
        .rls(l_rls), .lv_q(q_lv), .lv_nx(q_lv_nx),
        .dlv_nx(b_done_nx16), .tt_we, .tt_a, .tt_d, .tq(q_tq)
    );

    // ---------------------------------------------------------------- the loader
    v35_loader loader (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b,
        .qv0, .qv1, .q_avail, .q_stored, .h_q0(q_h0), .h_odd(q_hod), .h_dlv(b_done_data), .h_dlv_nx(b_done_nx16), .h_dlv_ld(b_done_ld), .h_q0t(q_h0t), .dlv_tag(ld_dlv_tag), .pop_n(ld_pop),
        .q_ip, .flush_w(word.flush),
        .ex, .pop(word.pop), .e_pop(word.e),
        .dispm(w_dispm), .e_rep(w_erep), .e_pfx(word.pfx), .e_rep_nx(w_erep_nx), .q_stall, .opc(ld_opc), .modrm(ld_modrm), .il(ld_il), .ih(ld_ih),
        .dl(ld_dl), .dh(ld_dh), .fmt, .opc_nx(ld_opc_nx), .modrm_nx(ld_modrm_nx), .fmt_nx, .op3(ld_op3), .dec2, .len(ld_len),
        .dent, .dcall, .dret,
        .ec_reg, .ec_call, .ec_head,
        .pop_nx(word_nx.pop), .e_pop_nx(word_nx.e), .q_stored_nx(q_st_nx),
        .q_odd_nx(q_od_nx), .q_discard_nx(q_dc_nx), .q_dlv_nx(dlv_fetch_nx),
        .flush_w_nx(word_nx.flush), .dispm_nx(w_dispm_nx),
        .q_stall_nx(l_qs_nx),
        .ro(word.ro), .rl(word.rl), .ro_nx(word_nx.ro), .w_disp(s_wdisp), .w_disp_nx(s_wdisp_nx), .rls(l_rls),
        .sf_nx(l_sf_nx), .wl_b(b_wl_b), .w_halt(word.halt), .hp_b(l_hp_b),
        .ip(ld_ip), .brki(psw_brki), .ins_ip(ld_ins_ip), .tq(q_tq), .psw_md
    );

    // ---------------------------------------------------------------- the microsequencer
    wire h_wake;                        // HALT's release (and STOP's)
    v35_useq useq (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b,
        .q_stall, .dent, .dcall, .dret, .dec2, .ec_reg, .ec_call, .ec_head, .len(ld_len), .il(ld_il), .fmt_w(fmt.w),
        .opr_rdy, .rq_busy, .c_sgn, .c_dtrap, .c_xc, .c_snz, .c_f1, .c_dn, .rb_lo, .sig_lo,
        .q_stall_nx(l_qs_nx), .opr_rdy_nx(e_ordy_nx), .rq_busy_nx(e_rqb_nx),
        .wk_nx(s_wk_nx), .ph_nx(b_ph_nx), .w_disp(s_wdisp), .w_disp_nx(s_wdisp_nx),
        .wake(h_wake), .igo, .sgo, .pk, .ramen, .w_fa,
        .word, .word_nx, .w_dispm, .w_dispm_nx, .w_erep, .w_erep_nx, .ex, .ex_b, .q_susp, .halted,
        .x_disp, .x_tki, .x_end, .x_nb, .x_nbi, .x_flush, .w_stop, .x_stop, .x_ivec, .x_fint, .x_park
    );

    // ---------------------------------------------------------------- the datapath
    v35_eu eu (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b,
        .word, .word_nx(word_nx), .op_nx(ld_opc_nx), .modrm_nx(ld_modrm_nx), .fmt_nx,
        .ra_early, .rb_early, .ex_b,
        .fmt, .op3(ld_op3), .op(ld_opc), .modrm(ld_modrm), .il(ld_il), .ih(ld_ih), .dl(ld_dl),
        .dh(ld_dh), .ip(ld_ip), .ins_ip(ld_ins_ip), .idb, .p14(poll_p14), .ramen, .w_fa, .psw_brki, .psw_md,
        .psw_ie, .psw_brk, .psw_ie_r, .tk_vec, .tk_bs, .tk_int, .tk_l(tk_lv), .ns_pin(ns), .req_ia,
        .tk_ms, .ms_ch, .ms_mode, .ms_dir, .ms_hlt, .ms_end,
        .tk_dm, .dm_in, .dm_out, .dm_w, .dm_ps, .dm_pd, .dm_tend, .dm_tlast, .dm_last, .req_dk,
        .ra_next, .rb_next, .ra_data, .rb_data, .wa_en, .wa_addr, .wa_be, .wa_data,
        .req_v, .req_cyc, .req_addr, .req_width, .req_data, .req_ack, .req_done,
        .done_data(b_done_data), .eu_dlv(b_eu_dlv),
        .req_done_nx(b_done_nx), .opr_rdy_nx(e_ordy_nx),
        .rq_busy_nx(e_rqb_nx), .req_v_nx(e_rqv_nx), .rqm_nx(e_rqm_nx), .hp_b(l_hp_b),
        .opr_rdy, .rq_busy, .c_sgn, .c_dtrap, .c_xc, .c_snz, .c_f1, .c_dn, .rb_lo, .sig_lo,
        .flush_off, .ps_base,
        .psw_f, .flag_we, .flag_d,
        .oc_we, .oc_wa, .oc_be, .oc_wd, .ss_shn, .ss_ci(ci_eu), .ss_co(co_eu)
    );

    // ---------------------------------------------------------------- the interrupt controller
    // The take (NMI, the maskable offer, a macro service, DMA, the single step) and STOP: the
    // sequencer's take points in, the take and HALT's release out, the take's parameters to the
    // EU, the DMA take to v35_dma
    v35_intc intc (
        .clk, .reset_n(core_reset_n), .ce_a, .ce_b, .nmi, .intp_n, .intm, .ic_b,
        .wr(sfr_wr), .ic_we, .ic_wd,
        .x_disp, .x_tki, .x_end, .x_nb, .x_nbi, .halted, .w_stop, .x_stop,
        .iack(x_ivec), .fint(x_fint),
        .int_on, .ie(psw_ie), .ie_r(psw_ie_r), .brk(psw_brk), .pf_set, .pf_pre, .ms_b, .ms_end, .dm_go, .dm_v, .dm_ch,
        .ss_req, .frz, .pk, .ss_shn, .ss_ci(ci_intc), .ss_co(co_intc),
        .igo, .sgo, .wake(h_wake), .take_d, .dm_rs, .dm_smp, .tk_dm, .ms_hlt,
        .tk_ms, .ms_ch, .ms_mode, .ms_dir, .ms_clr, .tk_bs, .tk_lv, .tk_int,
        .ic_if, .ispr, .tk_vec, .st_nm
    );

    // ---------------------------------------------------------------- save state: the freeze,
    // the shift path and the state port
    v35_ss ss (
        .clk, .reset_n(core_reset_n), .ce_a, .ss_req, .x_park, .frz, .ss_parked,
        .ss_addr, .ss_din, .ss_we, .ss_rd, .ss_dout, .ss_valid,
        .ss_sh, .ss_shn, .ci_eu, .ci_bus, .ci_intc, .ci_sfr, .ci_top, .co_eu, .co_bus, .co_intc, .co_sfr,
        .co_top(pck[1]), .ss_a, .ss_d, .ss_rw, .ss_sw, .oc_rd, .q_st
    );

    // ---------------------------------------------------------------- the register RAM
    v35_regram regram (
        .clk, .ce_a, .ce_b, .ra_next, .ra_early, .rb_early, .wa_en, .wa_addr, .wa_be, .wa_data, .ra_data, .rb_next, .rb_data,
        .oc_ra(sfr_a[7:1]), .oc_rd, .oc_we, .oc_wa, .oc_be, .oc_wd, .frz, .ss_a(ss_a[6:0]), .ss_d, .ss_rw
    );
    // ---------------------------------------------------------------- refresh (not served)
    wire rf_pending, rf_load;
    wire [7:0] rf_value;
    wire [23:0] rf_state_r, rf_state_e;
    v35_refresh #(.STATE_W(24)) refresh (
        .clk, .reset_n(core_reset_n), .ce(ce_a), .en(1'b1), .rfm, .init_counter(7'(INIT_COUNTER)),
        .start(1'b0), .wr(1'b0), .wr_value(8'd0),
        .pending(rf_pending), .rfm_load(rf_load), .rfm_value(rf_value),
        .state_r(rf_state_r), .state_e(rf_state_e)
    );

    // ---------------------------------------------------------------- pins
    always @* begin
        a0 = c_a0;
        a19 = c_a19;
        a18_ube = c_a18_ube;
        mux_address = c_mux_address;
        data_out = c_data_out;
        mreq_n = c_mreq_n;
        mstb_n = c_mstb_n;
        iostb_n = c_iostb_n;
        read_write = c_read_write;
        refrq_n = c_refrq_n;
        if (!core_run) begin
            a0 = 1'b0;
            a19 = 1'b0;
            a18_ube = 1'b0;
            mux_address = 9'd0;
            mreq_n = 1'b1;
            mstb_n = 1'b1;
            iostb_n = 1'b1;
            read_write = 1'b1;
            refrq_n = rx_refrq_n;
        end
    end

`ifndef SYNTHESIS
    // `+v35_chk`: the queue's occupancy (`ob`) against the queue's stored bytes plus the loader's
    // bytes taken out and not released (`oadj_ref`, the loader's reference), at every ce_a
    /* verilator lint_off BLKSEQ */
    reg chk_ob = 1'b0;
    integer chk_obn = 0;
    initial chk_ob = $test$plusargs("v35_chk");
    // The checks stand down while the save state holds the core frozen (no ce_a for 64 fabric
    // clocks out of reset) and for the first 24 CPU clocks after it, until the exit's flush
    // rewrites the front end's registers.
    reg [6:0] chk_age = 7'd0;
    reg [4:0] chk_rs = 5'd31;
    always @(posedge clk) begin
        chk_age <= ce_a ? 7'd0 : (chk_age == 7'd127 ? 7'd127 : chk_age + 7'd1);
        if (core_reset_n && chk_age == 7'd127)
            chk_rs <= 5'd0;
        else if (ce_a && chk_rs != 5'd31)
            chk_rs <= chk_rs + 5'd1;
    end
    wire chk_obk = chk_ob && chk_age < 7'd64 && chk_rs >= 5'd24;
    always @(posedge clk) begin
        if (chk_obk && core_reset_n && ce_a
            && queue.ob !== $signed({2'b00, queue.cnt}) + $signed({loader.oadj_ref[3], loader.oadj_ref})) begin
            chk_obn = chk_obn + 1;
            if (chk_obn <= 20)
                $display("v35 chk: top: the queue's count differs from the window and the loader's part at %0t", $time);
        end
    end
    // `+v35_chk`: at every staging load, the byte loaded into the staging register against the
    // rule: the head byte itself in normal mode (MD 1), the translation table's entry for it in
    // secure mode (MD 0). MD is the EU's ce_a register, as it stood when the loader took the byte
    integer chk_ttn = 0;
    wire [7:0] chk_raw = (loader.opop_b || loader.mpop_b) ? loader.sb1_b : loader.sb0_b;
    always @(posedge clk) begin
        if (chk_obk && core_reset_n && ce_a && loader.sload_b && !loader.flush_b
            && loader.s_nb !== (eu.psw[15] ? chk_raw : queue.tt0[chk_raw])) begin
            chk_ttn = chk_ttn + 1;
            if (chk_ttn <= 20)
                $display("v35 chk: top: the staged opcode %02x is not the table's reading of %02x (MD %0d) at %0t",
                         loader.s_nb, chk_raw, eu.psw[15], $time);
        end
    end
    final if (chk_ob && chk_ttn != 0)
        $display("v35 chk: top: %0d staging loads off the translation rule", chk_ttn);
    // `+v35_chk`: every on-chip store must land before the instruction after it reads anything:
    // at the ce_a ending the clock the dispatch executes, no store captured or granted to an
    // on-chip target may still be waiting to land
    integer chk_oln = 0;
    always @(posedge clk) begin
        if (chk_obk && core_reset_n && ce_a && x_disp
            && (bus.sfr_open || (bus.g_ocmem && bus.g_kind_b == K_WRITE))) begin
            chk_oln = chk_oln + 1;
            if (chk_oln <= 20)
                $display("v35 chk: top: the dispatch executes before an on-chip store landed at %0t", $time);
        end
    end
    final if (chk_ob && chk_oln != 0)
        $display("v35 chk: top: %0d dispatches before an on-chip store landed", chk_oln);
    // `+v35_chk`: at every freeze (the first fabric clock of `frz`) the bus is at rest: no cycle
    // running or granted, no pair's second half, no datum due, no on-chip store or read open; no
    // fetch in flight, none to discard, no flush wait; the EU's request slot free, no unarmed
    // write, no reservation; prefetch suspended and the bus unit's pend 0
    reg chk_fq = 1'b0;
    integer chk_ssn = 0;
    always @(posedge clk) begin
        chk_fq <= frz;
        if (chk_obk && frz && !chk_fq
            && (bus.c_valid || bus.d_v || bus.p2_v || bus.g_start_b || bus.sfr_open || bus.oc_first
                || bus.oc_we || bus.oc_rdgo || bus.pend || queue.inflight || queue.discard || queue.fdb
                || eu.rq_busy || eu.rq_un || eu.rq_rs || !q_susp)) begin
            chk_ssn = chk_ssn + 1;
            if (chk_ssn <= 20)
                $display("v35 chk: top: the bus is not at rest at the save state's freeze at %0t", $time);
        end
    end
    final if (chk_ob && chk_ssn != 0)
        $display("v35 chk: top: %0d freezes with the bus not at rest", chk_ssn);
    /* verilator lint_on BLKSEQ */

    // ---------------------------------------------------------------- observation (simulation)
    // The trace's and the function bench's views, read from the modules' own nets. `start`: a
    // routine's entry word executes; `start_trap`: and its instruction has no routine;
    // `ir_addr_c`: the linear address of the opcode the E word popped, counted as the loader
    // pops (`o_pc` the next queue byte's address, `o_sa` the staged opcode's, a flush's target
    // {PS, 0} + SIGMA registered at ce_b).
    // A REP prefix is its own routine whose E word pops the string opcode: the instruction's
    // start is the prefix's, so the string routine's entry after it is not counted (`rp_e`).
    reg         rp_e = 1'b0;
    always @(posedge clk) begin
        if (!reset_n)
            rp_e <= 1'b0;
        else if (ce_a) begin
            if (useq.ex && word.e && useq.upc == UROM_REPP)
                rp_e <= 1'b1;
            else if (useq.start)
                rp_e <= 1'b0;
        end
    end
    wire        start = useq.start && !rp_e;
    wire        t_flush = x_flush;      // the function bench's o_flush
    wire        start_trap = loader.df.trap || (word.seq == SQ_DISPM && dec2.trap);
    reg  [19:0] o_pc = 20'hFFFF0, o_sa = 20'd0, ir_addr_c = 20'd0, o_flin = 20'd0;
    wire [19:0] o_pc_pop = o_pc + ((loader.opop_b || loader.mpop_b) ? 20'd1 : 20'd0);
    always @(posedge clk) begin
        if (ce_b)
            o_flin <= ps_base + {4'd0, flush_off};
        if (!core_reset_n) begin
            o_pc <= tb_reset_addr;
            o_sa <= tb_reset_addr;
        end else if (ce_a) begin
            if (loader.flush_b)
                o_pc <= o_flin;
            else begin
                o_pc <= o_pc_pop + (loader.sload_b ? 20'd1 : 20'd0);
                if (loader.sload_b)
                    o_sa <= o_pc_pop;
            end
            if (loader.epop_b && !loader.erep_b)
                ir_addr_c <= o_sa;
        end
    end
    // the function bench's hooks, read from outside
    wire        unused_obs = &{1'b0, start, start_trap, ir_addr_c, eu.trap_o, t_flush};
`ifdef V35S_CORE_V35
    // the bus unit's: a fetch's last clock (the trace's B with the line), an EU cycle issued
    // (either half of a pair: I), the granted cycle's length (X's)
    wire        fetch_last = bus.busy && bus.c_kind == K_FETCH && bus.c_len - bus.pos_now == 3'd1;
    wire        g_eu = bus.g_second || req_ack;
    wire        q_infl_c = bus.busy && bus.c_kind == K_FETCH;      // a fetch in flight
    // ---------------------------------------------------------------- the trace hook
    v35_trace trace (
        .clk, .reset_n(core_reset_n), .ce_a,
        .g_start(bus.g_start), .g_kind(bus.g_kind), .g_addr(bus.g_addr), .g_width(bus.g_width),
        .g_len(bus.grant_len),
        .start, .epop(loader.epop), .start_trap, .entry(useq.upc), .pc(ir_addr_c),
        .take(loader.opop || loader.mpop), .load(loader.sload),
        .post(ex && word.bus != BQ_NONE && word.bus != BQ_RSV), .post_kind(word.bus == BQ_MEMR ? K_READ
                                           : (word.bus == BQ_MEMW || word.bus == BQ_MEMWD) ? K_WRITE
                                           : (word.bus == BQ_IOR || word.bus == BQ_INTA) ? K_IO_READ
                                           : K_IO_WRITE),
        .issue(g_eu), .b2b(fetch_last && q_fetch_req), .abort(1'b0),     // no aborted cycle
        .room(5'sd6 - 5'({2'd0, q_avail} - {3'd0, ld_pop}) - (q_infl_c ? 5'sd2 : 5'sd0)),
        .flag(q_fetch_req), .why(useq.st_r.why), .upc(useq.upc)
    );
`endif
`endif

    wire unused = &{1'b0, ce_tb, prc[7], prc[5:2],
                    rf_pending, rf_load, rf_value, rf_state_r, rf_state_e};
endmodule
