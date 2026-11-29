`timescale 1ns/1ps

// V35S differential harness. The socketed CPU and the model core each get an
// identical v35s_lane responder. Both are clocked from the same X1 divider and
// leave reset on the same system tick.
//
// Debug register map (word addresses, 16-bit):
//   00 ID 0x7033            02 version
//   04 control: 0 arm, 1 start, 2 abort, 9:8 lane mode (1 model, 2 socket)
//   06 status:  0 busy, 1 complete, 3:2 model result, 5:4 socket result,
//               6 overflow, 7 timed out, 8 cold-reset wait active
//   08 X1 half period in 30 ns ticks (2..255; X1 = 16.67 MHz / value)
//   0a READY hold in ticks after the column strobe (0 = always ready)
//   (version 3) c2 READY from /MREQ's fall: 11:0 delay ticks, 12 start on read cycles,
//      13 start on write cycles; c4 11:0 hold ticks (0 = off); c6 7:0 the 128K blocks
//      (A19-A17 of the row) whose cycles start a window (reset FFh); 8e bit 13: READY held low
//   0c/0e run limit          10/12 run ticks
//   14/16 model/socket trace count
//   18 live socket pins (read)
//   1a-28 totals and signatures, 2a/2c capture start
//   2e-3c, 60-7e and 0x5xxxx: scope (m68000_scope ABI 4)
//   40-5e page map: 16 x {valid, 7'b0, A19..A12}
//   84/86 reset hold ticks (minimum 167 = 5 us)
//   88 port mode at start: 2 bits per bank T2, R2, R0, T0 (0 H, 1 Z, 2 D)
//   8a live port mode (read)
//   8c P0 drive levels while T2 is H
//   8e input levels: 0 N/S, 1 NMI, 2 /INTP0, 3 /INTP1, 4 /INTP2, 5 INT,
//      6 DMARQ0, 7 DMARQ1, 8 HLDRQ, 9 RxD0, 10 RxD1, 11 /CTS0, 12 /CTS1
//   90 marker count (socket, model in high byte)   92 last socket marker
//   94/96 ticks since arm (saturating)
//   98/9a live P0, {R2, P2 outputs}
//   (version 2) stimulus and output recording, v35s_stim.sv / v35s_lane.sv:
//   a0 schedule: 5:0 entry count (0-32), 8 answer INTAK with the vector,
//      9 drop INT at /INTAK's falling edge
//   a2 INTAK vector (7:0)
//   a4/a6 RxD0/RxD1 bit time in ticks (2-65535)
//   a8/aa RxD0/RxD1 pattern length in bits (0-2048)
//   ac/ae pin record mask, low/high word (pin vector below; 0 = no records)
//   b0/b2 socket/model stimulus status: 5:0 entry, 10:8 state, 12/13 RxD0/1
//      streaming (read)
//   b4 events {model, socket}   b6 unmatched events {model, socket}
//   b8 last events {model, socket}
//   ba/bc live socket pin vector low/high (unmasked)
//   be/c0 live input levels: socket, model
//   c8 (core v2 builds, write) the secure mode's translation table (C2h until version 3
//      took C2h for READY): {address 15:8, byte 7:0},
//      one entry a write, refused while busy; the core never initialises it (256 writes load
//      it). Model lane only: the socket's table is its mask's
//   Pin vector: 7:0 P0, 11 P13//INTAK, 12 P14, 13 P15/TOUT, 14 P16//SCK0,
//      15 P17, 17 P21//DMAAK0, 18 P22//TC0, 20 P24//DMAAK1, 21 P25//TC1,
//      22 P26//HLDAK, 24 TxD0, 25 TxD1, 26 /CTS0 pin; a bit records only
//      while its bank is CPU-driven (T2, R2, T0, R0 = D; TxD always).
//   0x60000-0x601ff schedule (32 x 8 words), 0x60200-0x602ff RxD0 pattern,
//   0x60300-0x603ff RxD1 pattern (writes go to both lanes; reads the socket's)
//   0x1xxxx model RAM (writes broadcast to both lanes), 0x2xxxx socket RAM,
//   0x3xxxx model trace, 0x4xxxx socket trace
module v35s_harness #(
    parameter MODEL_PRESENT = 1,
    // Ticks of the 33.33 MHz system clock (30 ns).
    parameter [31:0] COLD_RESET_TICKS = 32'd1_000_000,    // 30 ms after power-on
    // DUT power switches on with arming. Translators and X1 stay disabled
    // for 1 ms so no input is driven while the CPU supply is still ramping.
    parameter [31:0] POWER_SETTLE_TICKS = 32'd33_334
) (
    input  wire         clock,
    input  wire         debug_valid,
    input  wire         debug_write,
    input  wire [19:0]  debug_address,
    input  wire [15:0]  debug_write_data,
    output reg          debug_ready,
    output reg          debug_error,
    output reg  [15:0]  debug_read_data,

    // Socket pins, already permuted into CPU order.
    input  wire         socket_a0,
    input  wire         socket_a19,
    input  wire         socket_a18_ube,
    input  wire [8:0]   socket_mux_address,
    input  wire [15:0]  socket_data_out,
    input  wire         socket_mreq_n,
    input  wire         socket_mstb_n,
    input  wire         socket_iostb_n,
    input  wire         socket_read_write,
    input  wire         socket_refrq_n,
    input  wire [7:0]   socket_p0,
    input  wire [4:0]   socket_p2_out,     // DMAAK0, TC0, DMAAK1, HLDAK, TC1
    input  wire [3:0]   socket_r2,         // /CTS0, /INTP2, TOUT, /SCK0
    input  wire [1:0]   socket_t0,         // P14 (INT), P17 (READY) while T0 = D
    input  wire [1:0]   socket_txd,        // TxD0, TxD1
    output wire [15:0]  socket_data_in,
    output wire         socket_data_drive,
    output wire         socket_vector_drive,   // D7..D0 only: the INTAK answer
    output wire         socket_ready,
    output wire         socket_reset_n,
    output wire [15:0]  input_levels,      // the socket's, after its schedule
    output reg  [7:0]   p0_levels,
    output reg  [7:0]   port_mode,
    output reg          socket_armed,
    output wire         socket_powered,
    output reg          x1,
    output wire         busy,
    output reg          complete
);
    initial begin
        debug_ready = 1'b0;
        debug_error = 1'b0;
        debug_read_data = 16'd0;
        socket_armed = 1'b0;
        x1 = 1'b0;
        complete = 1'b0;
        p0_levels = 8'd0;
        port_mode = 8'd0;
    end

    reg [1:0] mode = 2'd2;
    reg [7:0] x_half = 8'd2;
    reg [7:0] ready_ticks = 8'd0;
    reg [13:0] ready_m_delay = 14'd0;   // (version 3) register C2h
    reg [11:0] ready_m_hold = 12'd0;    // (version 3) register C4h
    reg [7:0] ready_m_blocks = 8'hff;   // (version 3) register C6h
    reg [31:0] run_limit = 32'd50_000_000;
    reg [31:0] capture_start = 32'd0;
    reg [31:0] reset_ticks = 32'd1_667;
    reg [7:0] start_port_mode = 8'd0;
    reg run_aborted = 1'b0;
    reg [255:0] page_map = 256'd0;
    reg [1:0] state = 2'd0;
    reg [7:0] divider_count = 8'd0;
    reg [31:0] reset_count = 32'd0;
    reg [31:0] power_ticks = 32'd0;
    reg [31:0] run_ticks = 32'd0;
    reg timed_out = 1'b0;
    reg clear_lanes = 1'b1;
    reg [7:0] socket_markers = 8'd0;
    reg [7:0] model_markers = 8'd0;
    reg [15:0] last_marker = 16'd0;
    reg [15:0] base_levels = 16'h1e1f;
    reg [7:0] model_port_mode = 8'd0;
    reg [5:0] entry_count = 6'd0;
    reg intak_enable = 1'b0;
    reg int_release = 1'b0;
    reg [7:0] intak_vector = 8'hff;
    reg [15:0] bit_time0 = 16'd2, bit_time1 = 16'd2;
    reg [11:0] length0 = 12'd0, length1 = 12'd0;
    reg [31:0] pin_record_mask = 32'd0;

    wire clock_enabled = socket_armed || state != 0;
    wire x_edge = clock_enabled && divider_count == x_half - 1'b1;
    wire x_rise = x_edge && !x1;
    wire x_fall = x_edge && x1;
    wire executing = state == 2'd2;
    // The 30 ms power-on reset applies only when the socket CPU takes part.
    wire cold_wait = mode[1] && power_ticks < COLD_RESET_TICKS;
    assign socket_powered = socket_armed && power_ticks >= POWER_SETTLE_TICKS;
    assign busy = state != 0;
    // Registered 32-bit reset-hold compare; it only lengthens reset by a tick.
    reg reset_done = 1'b0;
    always @(posedge clock)
        reset_done <= state == 2'd1 && reset_count >= reset_ticks &&
                      reset_count >= 32'd167 && !cold_wait;
    assign socket_reset_n = executing && mode[1];

    always @(posedge clock) begin
        if (!clock_enabled) begin
            divider_count <= 8'd0;
            x1 <= 1'b0;
        end else if (x_edge) begin
            divider_count <= 8'd0;
            x1 <= ~x1;
        end else begin
            divider_count <= divider_count + 1'b1;
        end
        if (!socket_armed)
            power_ticks <= 32'd0;
        else if (power_ticks != 32'hffffffff)
            power_ticks <= power_ticks + 1'b1;
    end

    wire model_a0, model_a19, model_a18_ube;
    wire [8:0] model_mux_address;
    wire [15:0] model_data_out;
    wire model_mreq_n, model_mstb_n, model_iostb_n, model_read_write, model_refrq_n;
    wire model_core_intak_n;          // (F3b) the core v2's /INTAK (V35S_CORE_V35)
    wire [15:0] model_lane_data_in;
    wire model_data_drive, model_ready;
    wire [15:0] model_levels;
    wire model_vector_drive, socket_stim_vector_drive;
    wire [31:0] model_core_pins;      // (F4) the core v2's output pins (V35S_CORE_V35)
    // (F4) the port pins as nuboard_v35s.v drives the socket's (each bank while the lane's mode
    // has it H; 0 otherwise): P0 the host's levels (T2); P1: P10-P12 NMI, /INTP0-1 (B1), P13
    // /INTP2 (R2), P14 INT and P17 READY (T0), P15 / P16 low (R2); P2: DMARQ0 / DMARQ1 / HLDRQ
    // (B2, always), the R0 bits low
    wire [23:0] model_pins_in = {
        model_levels[8], 3'd0, model_levels[7], 2'd0, model_levels[6],
        model_port_mode[7:6] == 2'd0 && model_ready, 2'd0,
        model_port_mode[7:6] == 2'd0 && model_levels[5],
        model_port_mode[3:2] == 2'd0 && model_levels[4], model_levels[3:1],
        model_port_mode[1:0] == 2'd0 ? p0_levels : 8'd0
    };
    // The INTAK answer: the vector on D7..D0 while the lane asks for it.
    wire [15:0] model_data_in = model_vector_drive ?
        {model_lane_data_in[15:8], intak_vector} : model_lane_data_in;

`ifdef V35S_CORE_V35
    // the V35S core v2 (docs/v35s-core-v2.md; build_sim.sh direct v35): its named input pins
    // from the levels (register 8E's order), READY and HLDRQ as P17 / P27 carried them; its
    // named output pins packed back into the recorder's pin vector (above, "Pin vector")
    wire [7:0] model_p0_out, model_p1_out, model_p2_out;
    wire [1:0] model_txd;
    wire       model_rsck0;
    v35_top model (
        .clk(clock),
        .ce(x_rise),
        .reset_n(executing && mode[0]),
        .data_in(model_data_in),
        .ns(model_levels[0]), .nmi(model_levels[1]), .intp_n(model_levels[4:2]),
        .int_req(model_levels[5]), .dmarq(model_levels[7:6]), .rxd(model_levels[10:9]),
        .cts_n(model_levels[12:11]),
        .ready(model_pins_in[15]),      // P17 as the board drove it (READY)
        .hldrq(model_pins_in[23]),      // P27 (HLDRQ)
        .a0(model_a0),
        .a19(model_a19),
        .a18_ube(model_a18_ube),
        .mux_address(model_mux_address),
        .data_out(model_data_out),
        .mreq_n(model_mreq_n),
        .mstb_n(model_mstb_n),
        .iostb_n(model_iostb_n),
        .read_write(model_read_write),
        .refrq_n(model_refrq_n),
        .intak_n(model_core_intak_n),   // (F3b) the core v2's /INTAK
        .p0_in(model_pins_in[7:0]), .p1_in(model_pins_in[15:8]), .p2_in(model_pins_in[23:16]),
        .p0_out(model_p0_out), .p0_oe(), .p1_out(model_p1_out), .p1_oe(),
        .p2_out(model_p2_out), .p2_oe(),
        .tout(), .sck0_n(), .dmaak_n(), .tc_n(), .hldak_n(), .clkout(),
        .txd(model_txd), .rsck0(model_rsck0), .rsck0_oe(),
        .tt_we(model_tt_we),            // (work order 29) the translation table's load port
        .tt_a(model_tt_a),
        .tt_d(model_tt_d),
        .ss_req(model_ss_req),          // (work order 54) save state: simulation only (below)
        .ss_parked(model_ss_parked),
        .ss_addr(model_ss_addr), .ss_din(model_ss_din), .ss_we(model_ss_we), .ss_rd(model_ss_rd),
        .ss_dout(model_ss_dout), .ss_valid(model_ss_valid)
    );
    // (each bit's level whether driven or not: the pin vector's bits are the core's pin register)
    assign model_core_pins = {5'd0, model_rsck0, model_txd, model_p2_out, model_p1_out, model_p0_out};
`else
    v35s_model model (
        .clock(clock),
        .x_rise(x_rise),
        .x_fall(x_fall),
        .reset_n(executing && mode[0]),
        .ready(model_ready),
        .data_in(model_data_in),
        .input_levels(model_levels),
        .a0(model_a0),
        .a19(model_a19),
        .a18_ube(model_a18_ube),
        .mux_address(model_mux_address),
        .data_out(model_data_out),
        .mreq_n(model_mreq_n),
        .mstb_n(model_mstb_n),
        .iostb_n(model_iostb_n),
        .read_write(model_read_write),
        .refrq_n(model_refrq_n)
    );
`endif

`ifdef V35S_CORE_V35
    // (work order 29) register c8: one write a table entry, a one-clock tt_we
    reg model_tt_we = 1'b0;
    reg [7:0] model_tt_a = 8'd0, model_tt_d = 8'd0;
    // (work order 54) save state: the core v2's park request. Low (no save state) outside
    // simulation; in simulation the plusargs below drive it, and without them it stays low
    // (work order 55) and the state port's write side (ss_din / ss_we)
    reg model_ss_req = 1'b0;
    wire model_ss_parked;
    reg  [9:0]  model_ss_addr = 10'd0;
    reg         model_ss_rd = 1'b0;
    reg  [15:0] model_ss_din = 16'd0;
    reg         model_ss_we = 1'b0;
    wire [15:0] model_ss_dout;
    wire        model_ss_valid;
`ifndef SYNTHESIS
    // +v35_ss_at=T      raise ss_req at the run's tick T (run_ticks, from the reset exit), hold it
    //                   until ss_parked, then K more ticks (+v35_ss_hold=K, default 1), drop it
    // +v35_ss_every=P   raise it again P ticks after each resume ...
    // +v35_ss_n=N       ... up to N parks a run (default 1; 0: no limit)
    // Each park prints `v35 ss: park ...` (stderr): the request's tick, the park's, the latency in
    // ticks and CPU clocks (ce_a), and the resume's tick
    // +v35_ss_rd=R      (WO54) at each park, before the hold: read every index (000h-3FFh) through
    //                   the state port R times, one a clock; print each pass's words (`v35 ss: read`)
    //                   and every register the map names (`v35 ss: elem`); `v35 chk` if a word's
    //                   ss_valid does not come four clocks after its ss_rd or two passes differ
    // (work order 55)
    // +v35_ss_save=F    at the first park: read every index, then at the hold's first tick write the
    //                   state file F (validation/v35s/sstate.py: the 1024 words, the model lane's
    //                   memory and the harness's own state, `env`: the X1 divider, the run's tick,
    //                   the lane's and the stimulus's registers and memories, this block's own)
    // +v35_ss_load=F    at the first park: read the state file F, write its words through the state
    //                   port (one a clock), and at the hold's first tick (the negative edge) load its
    //                   memory and env into the harness: from there this run is the saved one's
    //                   environment (the pins it presents, the ticks), and the core's state is what the
    //                   port wrote; the resume follows as the saved run's did
    // +v35_ss_scr=S     at each park: read every index, overwrite every register of the core the class
    //                   file does not call SAVED, IDLE, CONST, PORT or SIMONLY (and the bits of SAVED
    //                   ones the map leaves out) with random bits (seed S), write every index back,
    //                   resume: the run must be the one without S (DESIGN-SS 8.3b)
    // +v35_ss_wb        at each park: read every index and write every index back (no scramble:
    //                   the scramble's reference run)
    // At each park (the first parked clock) the IDLE class's values are checked (`v35 chk` if one
    // is off; its `=P` rows against their value at the run's first park).
    integer   ss_at = -1, ss_hold = 1, ss_every = 0, ss_n = 1, ss_rdn = 0, ss_scr = 0, ss_wb = 0, ss_k0 = 0, ss_k1 = 1 << 30;
    string    ss_save = "", ss_load = "";
    // the read-out: the pass, the next index to read, the words read (two passes kept), the clock
    // each read was issued (for ss_valid's delay), the reads issued and answered this pass
    integer    ss_pass = 0, ss_ix = 0, ss_got = 0, ss_bad = 0;
    reg [15:0] ss_w0 [0:1023];
    reg [15:0] ss_w1 [0:1023];
    reg [31:0] ss_tclk = 32'd0;
    reg [31:0] ss_tiss [0:1023];
    string     ss_line;
    // (WO55) the loaded state file: words, memory, env
    reg [15:0] ss_fw [0:1023];
    reg [15:0] ss_fm [0:32767];
    reg [63:0] ss_fe [0:2047];
    integer    ss_fe_n = 0;
    reg [31:0] ss_tot = 32'd0;
    reg        ss_saving = 1'b0, ss_loading = 1'b0, ss_envdo = 1'b0, ss_scr_do = 1'b0, ss_ldp = 1'b0;
    initial begin
        if (!$value$plusargs("v35_ss_at=%d", ss_at)) ss_at = -1;
        if (!$value$plusargs("v35_ss_hold=%d", ss_hold)) ss_hold = 1;
        if (!$value$plusargs("v35_ss_every=%d", ss_every)) ss_every = 0;
        if (!$value$plusargs("v35_ss_n=%d", ss_n)) ss_n = 1;
        if (!$value$plusargs("v35_ss_rd=%d", ss_rdn)) ss_rdn = 0;
        if (!$value$plusargs("v35_ss_scr=%d", ss_scr)) ss_scr = 0;
        ss_wb = $test$plusargs("v35_ss_wb") ? 1 : 0;
        if (!$value$plusargs("v35_ss_scrk0=%d", ss_k0)) ss_k0 = 0;
        if (!$value$plusargs("v35_ss_scrk1=%d", ss_k1)) ss_k1 = 1 << 30;
        if (!$value$plusargs("v35_ss_save=%s", ss_save)) ss_save = "";
        if (!$value$plusargs("v35_ss_load=%s", ss_load)) ss_load = "";
        if (ss_hold < 4) ss_hold = 4;
    end
    reg [3:0]  ss_st = 4'd0;
    reg [31:0] ss_next = 32'd0, ss_treq = 32'd0, ss_tpk = 32'd0, ss_cpu = 32'd0, ss_cnt = 32'd0;
    integer    ss_done = 0;
    reg [1:0]  ss_how = 2'd0;           // the park's take: 1 a dispatch, 2 a string's take point, 3 HALT's
    // (WO55) the states: 0 idle, 1 requested, 2 the hold, 3 resuming, 4 done, 5 the read-out, 6 the
    // file's words written, 7 the words written back (the scramble)
    task automatic ss_file_read(input string fn);
        integer fd, tag, idx, r;
        reg [63:0] v;
        fd = $fopen(fn, "r");
        if (fd == 0) begin
            $display("v35 chk: ss: cannot read the state file %s", fn);
            return;
        end
        for (int k = 0; k < 1024; k++) ss_fw[k] = 16'd0;
        ss_fe_n = 0;
        while (!$feof(fd)) begin
            r = $fscanf(fd, "%d %d %h\n", tag, idx, v);
            if (r != 3) break;
            if (tag == 1) ss_fw[idx] = v[15:0];
            else if (tag == 2) ss_fm[idx] = v[15:0];
            else if (tag == 3) begin
                ss_fe[idx] = v;
                if (idx + 1 > ss_fe_n) ss_fe_n = idx + 1;
            end
        end
        $fclose(fd);
    endtask
    // (WO55) the runs of this process (a program's windows are runs of one process; a register no reset
    // reaches, RxB, the pin keepers, carries from one into the next): the state file is FILE.<run>
    integer ss_run = 0;
    reg     ss_ex = 1'b0;
    always @(posedge clock) begin
        ss_ex <= executing;
        if (executing && !ss_ex)
            ss_run <= ss_run + 1;
    end
    always @(posedge clock) begin
        model_ss_we <= 1'b0;
        if (!executing) begin
            ss_st <= 4'd0;
            ss_next <= 32'(ss_at);
            ss_done <= 0;
            model_ss_req <= 1'b0;
            model_ss_rd <= 1'b0;
        end else begin
            case (ss_st)
                4'd0: if (ss_at >= 0 && run_ticks == ss_next && (ss_n == 0 || ss_done < ss_n)) begin
                    model_ss_req <= 1'b1;
                    ss_treq <= run_ticks;
                    ss_cpu <= 32'd0;
                    ss_st <= 4'd1;
                end
                4'd1: begin
                    if (model.ce_a) begin
                        ss_cpu <= ss_cpu + 32'd1;
                        if (model.intc.pk_x)
                            ss_how <= model.x_tki ? 2'd2 : model.halted ? 2'd3 : 2'd1;
                    end
                    if (model_ss_parked) begin
                        ss_idle_chk();
                        ss_tpk <= run_ticks;
                        ss_cnt <= 32'(ss_hold);
                        ss_saving <= ss_done == 0 && ss_save != "";
                        ss_loading <= ss_done == 0 && ss_load != "";
                        if (ss_done == 0 && ss_load != "") begin
                            ss_file_read($sformatf("%s.%0d", ss_load, ss_run));
                            ss_ix = 1;
                            ss_st <= 4'd6;
                        end else
                            ss_st <= (ss_rdn > 0 || ss_scr != 0 || ss_wb != 0 || (ss_done == 0 && ss_save != ""))
                                     ? 4'd5 : 4'd2;
                        ss_pass = 0;
                        ss_ix = ss_done == 0 && ss_load != "" ? 1 : 0;
                        ss_got = 0;
                        $display("v35 ss: park %0d requested %0d parked %0d latency %0d ticks %0d clocks via %s pc %04x:%04x",
                                 ss_done, ss_treq, run_ticks, run_ticks - ss_treq, ss_cpu,
                                 ss_how == 2'd2 ? "tki" : ss_how == 2'd3 ? "halt" : "disp",
                                 model.eu.ps, model.eu.ta);
                    end
                end
                4'd2: begin
                    if (ss_ldp) begin
                        ss_ldp = 1'b0;
                        $display("v35 ss: loaded %s at %0d total %0d trace %0d", ss_load, run_ticks,
                                 model_lane.total_count, model_lane.trace_count);
                    end
                    if (ss_cnt <= 32'd1) begin
                        model_ss_req <= 1'b0;
                        ss_st <= 4'd3;
                    end else
                        ss_cnt <= ss_cnt - 32'd1;
                end
                4'd3: if (!model_ss_parked && !model.frz) begin
                    $display("v35 ss: resume %0d at %0d (parked %0d ticks)", ss_done, run_ticks,
                             run_ticks - ss_tpk);
                    ss_done <= ss_done + 1;
                    ss_next <= run_ticks + 32'(ss_every);
                    ss_st <= ss_every > 0 ? 4'd0 : 4'd4;
                end
                4'd5: begin                     // the read-out, while parked
                    model_ss_rd <= ss_ix < 1024;
                    if (ss_ix < 1024) begin
                        model_ss_addr <= 10'(ss_ix);
                        ss_tiss[ss_ix] = ss_tclk + 32'd1;   // on the port from the next clock
                        ss_ix = ss_ix + 1;
                    end
                    if (model_ss_valid) begin
                        if (ss_tclk != ss_tiss[ss_got] + 32'd4) begin
                            ss_bad = ss_bad + 1;
                            if (ss_bad <= 5)
                                $display("v35 chk: ss: word %0d valid at clock %0d, read at %0d", ss_got,
                                         ss_tclk, ss_tiss[ss_got]);
                        end
                        if (ss_pass == 0) ss_w0[ss_got] = model_ss_dout; else ss_w1[ss_got] = model_ss_dout;
                        ss_got = ss_got + 1;
                    end
                    if (ss_got == 1024) begin
                        if (ss_rdn > 0) begin
                            ss_line = "";
                            for (int k = 0; k < 1024; k++)
                                ss_line = {ss_line, $sformatf("%04x", ss_pass == 0 ? ss_w0[k] : ss_w1[k])};
                            $display("v35 ss: read %0d %s", ss_pass, ss_line);
                        end
                        if (ss_pass > 0)
                            for (int k = 0; k < 1024; k++)
                                if (ss_w0[k] !== ss_w1[k]) begin
                                    ss_bad = ss_bad + 1;
                                    if (ss_bad <= 5)
                                        $display("v35 chk: ss: word %03x read %04x then %04x", k, ss_w0[k], ss_w1[k]);
                                end
                        ss_pass = ss_pass + 1;
                        ss_ix = 0;
                        ss_got = 0;
                        if (ss_pass >= ss_rdn) begin
                            if (ss_rdn > 0)
                                ss_elem_print();
                            if (ss_scr != 0 || ss_wb != 0) begin
                                ss_scr_do = ss_scr != 0;    // (the negative edge below)
                                for (int k = 0; k < 1024; k++) ss_fw[k] = ss_w0[k];
                                ss_ix = 1;
                                ss_st <= 4'd7;
                            end else
                                ss_st <= 4'd2;
                        end
                    end
                end
                4'd6, 4'd7: begin               // the words written: the file's (6) or the read's (7)
                    model_ss_rd <= 1'b0;
                    if (ss_ix < 1024) begin
                        model_ss_we <= 1'b1;
                        model_ss_addr <= 10'(ss_ix);
                        model_ss_din <= ss_fw[ss_ix];
                        ss_ix = ss_ix + 1;
                    end else begin
                        ss_ix = 0;
                        ss_got = 0;
                        ss_st <= 4'd8;
                    end
                end
                4'd8: begin                     // (WO55) the words read back after the writes
                    model_ss_rd <= ss_ix < 1024;
                    if (ss_ix < 1024) begin
                        model_ss_addr <= 10'(ss_ix);
                        ss_ix = ss_ix + 1;
                    end
                    if (model_ss_valid) begin
                        // (116h / 117h, the pins' keeper bits: a bit the port drives follows its
                        // source again on the clock after the write, and its sources are the shift
                        // path's and the port bytes' copies, written back by the resume)
                        if (model_ss_dout !== ss_fw[ss_got] && ss_got != 'h116 && ss_got != 'h117) begin
                            ss_bad = ss_bad + 1;
                            if (ss_bad <= 5)
                                $display("v35 chk: ss: word %03x written %04x, read back %04x", ss_got,
                                         ss_fw[ss_got], model_ss_dout);
                        end
                        ss_got = ss_got + 1;
                    end
                    if (ss_got == 1024)
                        ss_st <= 4'd2;
                end
                default: ;
            endcase
        end
    end
    always @(posedge clock)
        ss_tclk <= ss_tclk + 32'd1;
    // (WO55) the environment's save (the state file) and load, at the hold's first tick, on the
    // negative edge (no register of the harness, the lane or the stimulus moves there)
    integer ss_fd;
    always @(negedge clock) begin
        // the scramble (+v35_ss_scr): on the negative edge after the read-out, before the first
        // word is written back (the core's registers take it here, none of their own edges)
        if (ss_scr_do) begin
            ss_scr_do = 1'b0;
            ss_scramble(ss_scr, ss_k0, ss_k1);
        end
        if (executing && ss_st == 4'd2 && ss_cnt == 32'(ss_hold) && !ss_envdo) begin
            ss_envdo = 1'b1;
            if (ss_saving) begin
                ss_fd = $fopen($sformatf("%s.%0d", ss_save, ss_run), "w");
                for (int k = 0; k < 1024; k++)
                    $fdisplay(ss_fd, "1 %0d %04x", k, ss_w0[k]);
                for (int k = 0; k < 32768; k++)
                    $fdisplay(ss_fd, "2 %0d %02x%02x", k, model_lane.memory_high[k], model_lane.memory_low[k]);
                ss_env_save(ss_fd);
                $fclose(ss_fd);
                $display("v35 ss: saved %s at %0d total %0d trace %0d", ss_save, run_ticks,
                         model_lane.total_count, model_lane.trace_count);
            end else if (ss_loading) begin
                for (int k = 0; k < 32768; k++) begin
                    model_lane.memory_high[k] <= ss_fm[k][15:8];
                    model_lane.memory_low[k] <= ss_fm[k][7:0];
                end
                ss_env_load();
                ss_ldp = 1'b1;              // (printed at the next edge: the values loaded)
            end
        end
        if (ss_st != 4'd2)
            ss_envdo = 1'b0;
    end
    // (WO55) no output pin moves while the core is frozen, the park's rotation and the resume's
    // feed included (`v35 chk` otherwise), unless this run loads a state (the restore moves them,
    // once, to the saved state's) or scrambles (+v35_ss_scr: the pin register's dead bits are
    // scrambled on purpose and come back on the next clock)
    reg        ss_fq = 1'b0;
    reg [31:0] ss_pq = 32'd0;
    reg [7:0]  ss_bq = 8'd0;
    integer    ss_pin_bad = 0;
    always @(posedge clock) begin
        ss_fq <= model.frz;
        ss_pq <= model_core_pins;
        ss_bq <= {model_mreq_n, model_mstb_n, model_iostb_n, model_read_write, model_core_intak_n,
                  model_refrq_n, 2'd0};
        if (executing && model.frz && ss_fq && ss_load == "" && ss_scr == 0
            && (model_core_pins !== ss_pq
                || {model_mreq_n, model_mstb_n, model_iostb_n, model_read_write, model_core_intak_n,
                    model_refrq_n, 2'd0} !== ss_bq)) begin
            ss_pin_bad = ss_pin_bad + 1;
            if (ss_pin_bad <= 5)
                $display("v35 chk: ss: an output pin moved while frozen at %0d (%08x -> %08x)",
                         run_ticks, ss_pq, model_core_pins);
        end
    end
    // +v35_ss_takes: print every take (an interrupt, NMI, macro service, DMA, the single step) with
    // the run's tick, so that requests can be placed around one (validation/v35s/sstate.py sweep)
    reg ss_takes = 1'b0;
    initial ss_takes = $test$plusargs("v35_ss_takes");
    always @(posedge clock)
        if (ss_takes && executing && model.ce_a
            && (model.intc.take_n || model.intc.take_i || model.intc.take_m || model.intc.take_d
                || model.intc.take_s))
            $display("v35 ss: take at %0d", run_ticks);
    // ---- (WO55) generated by `python3 -m validation.v35s.ss_gen` (do not edit by hand):
    // ss_elem_print, ss_idle_chk, ss_scramble, ss_env_save, ss_env_load
    task automatic ss_elem_print();
        $display("v35 ss: elem pck %0h", model.pck);
        $display("v35 ss: elem x_count %0h", model.x_count);
        $display("v35 ss: elem sfr.dma.md0 %0h", model.sfr.dma.md0);
        $display("v35 ss: elem sfr.dma.md1 %0h", model.sfr.dma.md1);
        $display("v35 ss: elem sfr.dma.w %0h", model.sfr.dma.w);
        $display("v35 ss: elem sfr.dma.edma %0h", model.sfr.dma.edma);
        $display("v35 ss: elem sfr.dma.go %0h", model.sfr.dma.go);
        $display("v35 ss: elem sfr.dma.pend %0h", model.sfr.dma.pend);
        $display("v35 ss: elem sfr.dma.dfl %0h", model.sfr.dma.dfl);
        $display("v35 ss: elem sfr.dma.rq_p %0h", model.sfr.dma.rq_p);
        $display("v35 ss: elem sfr.dma.pick %0h", model.sfr.dma.pick);
        $display("v35 ss: elem sfr.dma.arm %0h", model.sfr.dma.arm);
        $display("v35 ss: elem sfr.dma.act %0h", model.sfr.dma.act);
        $display("v35 ss: elem sfr.dma.gate %0h", model.sfr.dma.gate);
        $display("v35 ss: elem sfr.dma.dm_v %0h", model.sfr.dma.dm_v);
        $display("v35 ss: elem sfr.dma.dic %0h", model.sfr.dma.dic);
        $display("v35 ss: elem sfr.dma.dic_p %0h", model.sfr.dma.dic_p);
        $display("v35 ss: elem sfr.dma.tk_ch %0h", model.sfr.dma.tk_ch);
        $display("v35 ss: elem sfr.dma.tk_in %0h", model.sfr.dma.tk_in);
        $display("v35 ss: elem sfr.dma.tk_out %0h", model.sfr.dma.tk_out);
        $display("v35 ss: elem sfr.dma.tk_w %0h", model.sfr.dma.tk_w);
        $display("v35 ss: elem sfr.dma.tk_ps %0h", model.sfr.dma.tk_ps);
        $display("v35 ss: elem sfr.dma.tk_pd %0h", model.sfr.dma.tk_pd);
        $display("v35 ss: elem sfr.ser1.tbf %0h", model.sfr.ser1.tbf);
        $display("v35 ss: elem sfr.ser1.tb %0h", model.sfr.ser1.tb);
        $display("v35 ss: elem sfr.ser1.tbusy %0h", model.sfr.ser1.tbusy);
        $display("v35 ss: elem sfr.ser1.tsh %0h", model.sfr.ser1.tsh);
        $display("v35 ss: elem sfr.ser1.tn %0h", model.sfr.ser1.tn);
        $display("v35 ss: elem sfr.ser1.tc %0h", model.sfr.ser1.tc);
        $display("v35 ss: elem sfr.ser1.txd %0h", model.sfr.ser1.txd);
        $display("v35 ss: elem sfr.ser1.sr %0h", model.sfr.ser1.sr);
        $display("v35 ss: elem sfr.ser1.st %0h", model.sfr.ser1.st);
        $display("v35 ss: elem sfr.ser1.se %0h", model.sfr.ser1.se);
        $display("v35 ss: elem sfr.ser1.rs %0h", model.sfr.ser1.rs);
        $display("v35 ss: elem sfr.ser1.rc %0h", model.sfr.ser1.rc);
        $display("v35 ss: elem sfr.ser1.rn %0h", model.sfr.ser1.rn);
        $display("v35 ss: elem sfr.ser1.rsh %0h", model.sfr.ser1.rsh);
        $display("v35 ss: elem sfr.ser1.rbf %0h", model.sfr.ser1.rbf);
        $display("v35 ss: elem sfr.ser1.rerr %0h", model.sfr.ser1.rerr);
        $display("v35 ss: elem sfr.ser1.rx_l %0h", model.sfr.ser1.rx_l);
        $display("v35 ss: elem sfr.ser1.ct_l %0h", model.sfr.ser1.ct_l);
        $display("v35 ss: elem sfr.ser1.rxb %0h", model.sfr.ser1.rxb);
        $display("v35 ss: elem sfr.ser0.tbf %0h", model.sfr.ser0.tbf);
        $display("v35 ss: elem sfr.ser0.tb %0h", model.sfr.ser0.tb);
        $display("v35 ss: elem sfr.ser0.tbusy %0h", model.sfr.ser0.tbusy);
        $display("v35 ss: elem sfr.ser0.tsh %0h", model.sfr.ser0.tsh);
        $display("v35 ss: elem sfr.ser0.tn %0h", model.sfr.ser0.tn);
        $display("v35 ss: elem sfr.ser0.tc %0h", model.sfr.ser0.tc);
        $display("v35 ss: elem sfr.ser0.tio %0h", model.sfr.ser0.tio);
        $display("v35 ss: elem sfr.ser0.txd %0h", model.sfr.ser0.txd);
        $display("v35 ss: elem sfr.ser0.sck %0h", model.sfr.ser0.sck);
        $display("v35 ss: elem sfr.ser0.rsck %0h", model.sfr.ser0.rsck);
        $display("v35 ss: elem sfr.ser0.sr %0h", model.sfr.ser0.sr);
        $display("v35 ss: elem sfr.ser0.st %0h", model.sfr.ser0.st);
        $display("v35 ss: elem sfr.ser0.se %0h", model.sfr.ser0.se);
        $display("v35 ss: elem sfr.ser0.rs %0h", model.sfr.ser0.rs);
        $display("v35 ss: elem sfr.ser0.rc %0h", model.sfr.ser0.rc);
        $display("v35 ss: elem sfr.ser0.rn %0h", model.sfr.ser0.rn);
        $display("v35 ss: elem sfr.ser0.rsh %0h", model.sfr.ser0.rsh);
        $display("v35 ss: elem sfr.ser0.rbf %0h", model.sfr.ser0.rbf);
        $display("v35 ss: elem sfr.ser0.rerr %0h", model.sfr.ser0.rerr);
        $display("v35 ss: elem sfr.ser0.rx_l %0h", model.sfr.ser0.rx_l);
        $display("v35 ss: elem sfr.ser0.ct_l %0h", model.sfr.ser0.ct_l);
        $display("v35 ss: elem sfr.ser0.rxb %0h", model.sfr.ser0.rxb);
        $display("v35 ss: elem sfr.tbc.c %0h", model.sfr.tbc.c);
        $display("v35 ss: elem sfr.tbc.tbf %0h", model.sfr.tbc.tbf);
        $display("v35 ss: elem sfr.timer.tm0 %0h", model.sfr.timer.tm0);
        $display("v35 ss: elem sfr.timer.md0 %0h", model.sfr.timer.md0);
        $display("v35 ss: elem sfr.timer.tm1 %0h", model.sfr.timer.tm1);
        $display("v35 ss: elem sfr.timer.md1 %0h", model.sfr.timer.md1);
        $display("v35 ss: elem sfr.timer.tmc0 %0h", model.sfr.timer.tmc0);
        $display("v35 ss: elem sfr.timer.tmc1 %0h", model.sfr.timer.tmc1);
        $display("v35 ss: elem sfr.timer.tf %0h", model.sfr.timer.tf);
        $display("v35 ss: elem sfr.timer.q %0h", model.sfr.timer.q);
        $display("v35 ss: elem sfr.timer.s0 %0h", model.sfr.timer.s0);
        $display("v35 ss: elem sfr.timer.sm %0h", model.sfr.timer.sm);
        $display("v35 ss: elem sfr.timer.s1 %0h", model.sfr.timer.s1);
        $display("v35 ss: elem sfr.timer.gph %0h", model.sfr.timer.gph);
        $display("v35 ss: elem sfr.timer.h12 %0h", model.sfr.timer.h12);
        $display("v35 ss: elem sfr.timer.t128 %0h", model.sfr.timer.t128);
        $display("v35 ss: elem sfr.timer.k128 %0h", model.sfr.timer.k128);
        $display("v35 ss: elem sfr.h1 %0h", model.sfr.h1);
        $display("v35 ss: elem sfr.hrq %0h", model.sfr.hrq);
        $display("v35 ss: elem sfr.otout %0h", model.sfr.otout);
        $display("v35 ss: elem sfr.ck %0h", model.sfr.ck);
        $display("v35 ss: elem sfr.prc %0h", model.sfr.prc);
        $display("v35 ss: elem sfr.rfm %0h", model.sfr.rfm);
        $display("v35 ss: elem sfr.wtc %0h", model.sfr.wtc);
        $display("v35 ss: elem sfr.idb %0h", model.sfr.idb);
        $display("v35 ss: elem sfr.sbf %0h", model.sfr.sbf);
        $display("v35 ss: elem intc.brk_arm %0h", model.intc.brk_arm);
        $display("v35 ss: elem intc.mi_arm %0h", model.intc.mi_arm);
        $display("v35 ss: elem intc.nb_r %0h", model.intc.nb_r);
        $display("v35 ss: elem intc.ne %0h", model.intc.ne);
        $display("v35 ss: elem intc.ie_e %0h", model.intc.ie_e);
        $display("v35 ss: elem intc.mf %0h", model.intc.mf);
        $display("v35 ss: elem intc.mf_e %0h", model.intc.mf_e);
        $display("v35 ss: elem intc.ms_hlt %0h", model.intc.ms_hlt);
        $display("v35 ss: elem intc.tk_dm %0h", model.intc.tk_dm);
        $display("v35 ss: elem intc.rs_hlt %0h", model.intc.rs_hlt);
        $display("v35 ss: elem intc.ir_h %0h", model.intc.ir_h);
        $display("v35 ss: elem intc.ir_int %0h", model.intc.ir_int);
        $display("v35 ss: elem intc.rq_c %0h", model.intc.rq_c);
        $display("v35 ss: elem intc.hw_c %0h", model.intc.hw_c);
        $display("v35 ss: elem intc.hb %0h", model.intc.hb);
        $display("v35 ss: elem intc.nmi_v %0h", model.intc.nmi_v);
        $display("v35 ss: elem intc.i_wake %0h", model.intc.i_wake);
        $display("v35 ss: elem intc.sc %0h", model.intc.sc);
        $display("v35 ss: elem intc.sl %0h", model.intc.sl);
        $display("v35 ss: elem intc.dv %0h", model.intc.dv);
        $display("v35 ss: elem intc.ir_vec %0h", model.intc.ir_vec);
        $display("v35 ss: elem intc.ir_i %0h", model.intc.ir_i);
        $display("v35 ss: elem intc.ir_l %0h", model.intc.ir_l);
        $display("v35 ss: elem intc.ir_bs %0h", model.intc.ir_bs);
        $display("v35 ss: elem intc.ie_q %0h", model.intc.ie_q);
        $display("v35 ss: elem intc.ie_dq %0h", model.intc.ie_dq);
        $display("v35 ss: elem intc.rs_k %0h", model.intc.rs_k);
        $display("v35 ss: elem intc.rs_e %0h", model.intc.rs_e);
        $display("v35 ss: elem intc.eu_q %0h", model.intc.eu_q);
        $display("v35 ss: elem intc.int_q %0h", model.intc.int_q);
        $display("v35 ss: elem intc.lv %0h", model.intc.lv);
        $display("v35 ss: elem intc.ic_if %0h", model.intc.ic_if);
        $display("v35 ss: elem intc.ispr %0h", model.intc.ispr);
        $display("v35 ss: elem intc.nmi_p %0h", model.intc.nmi_p);
        $display("v35 ss: elem intc.tk_k %0h", model.intc.tk_k);
        $display("v35 ss: elem intc.tk_i %0h", model.intc.tk_i);
        $display("v35 ss: elem intc.tk_l %0h", model.intc.tk_l);
        $display("v35 ss: elem intc.tk_vec %0h", model.intc.tk_vec);
        $display("v35 ss: elem intc.tk_int %0h", model.intc.tk_int);
        $display("v35 ss: elem intc.tk_bs %0h", model.intc.tk_bs);
        $display("v35 ss: elem intc.tk_lv %0h", model.intc.tk_lv);
        $display("v35 ss: elem intc.tk_ms %0h", model.intc.tk_ms);
        $display("v35 ss: elem intc.mc_ch %0h", model.intc.mc_ch);
        $display("v35 ss: elem intc.ms_mode %0h", model.intc.ms_mode);
        $display("v35 ss: elem intc.ms_dir %0h", model.intc.ms_dir);
        $display("v35 ss: elem intc.ak_1 %0h", model.intc.ak_1);
        $display("v35 ss: elem intc.ak_q %0h", model.intc.ak_q);
        $display("v35 ss: elem intc.fint_q %0h", model.intc.fint_q);
        $display("v35 ss: elem intc.nd %0h", model.intc.nd);
        $display("v35 ss: elem intc.idl[0] %0h", model.intc.idl[0]);
        $display("v35 ss: elem intc.idl[1] %0h", model.intc.idl[1]);
        $display("v35 ss: elem intc.idl[2] %0h", model.intc.idl[2]);
        $display("v35 ss: elem bus.hold_e %0h", model.bus.hold_e);
        $display("v35 ss: elem bus.hk %0h", model.bus.hk);
        $display("v35 ss: elem bus.hlda_n %0h", model.bus.hlda_n);
        $display("v35 ss: elem bus.gph %0h", model.bus.gph);
        $display("v35 ss: elem bus.hold %0h", model.bus.hold);
        $display("v35 ss: elem eu.psw %0h", model.eu.psw);
        $display("v35 ss: elem eu.ta %0h", model.eu.ta);
        $display("v35 ss: elem regram.ae[0] %0h", model.regram.ae[0]);
        $display("v35 ss: elem regram.ao[0] %0h", model.regram.ao[0]);
        $display("v35 ss: elem regram.ae[1] %0h", model.regram.ae[1]);
        $display("v35 ss: elem regram.ao[1] %0h", model.regram.ao[1]);
        $display("v35 ss: elem regram.ae[2] %0h", model.regram.ae[2]);
        $display("v35 ss: elem regram.ao[2] %0h", model.regram.ao[2]);
        $display("v35 ss: elem regram.ae[3] %0h", model.regram.ae[3]);
        $display("v35 ss: elem regram.ao[3] %0h", model.regram.ao[3]);
        $display("v35 ss: elem regram.ae[4] %0h", model.regram.ae[4]);
        $display("v35 ss: elem regram.ao[4] %0h", model.regram.ao[4]);
        $display("v35 ss: elem regram.ae[5] %0h", model.regram.ae[5]);
        $display("v35 ss: elem regram.ao[5] %0h", model.regram.ao[5]);
        $display("v35 ss: elem regram.ae[6] %0h", model.regram.ae[6]);
        $display("v35 ss: elem regram.ao[6] %0h", model.regram.ao[6]);
        $display("v35 ss: elem regram.ae[7] %0h", model.regram.ae[7]);
        $display("v35 ss: elem regram.ao[7] %0h", model.regram.ao[7]);
        $display("v35 ss: elem regram.ae[8] %0h", model.regram.ae[8]);
        $display("v35 ss: elem regram.ao[8] %0h", model.regram.ao[8]);
        $display("v35 ss: elem regram.ae[9] %0h", model.regram.ae[9]);
        $display("v35 ss: elem regram.ao[9] %0h", model.regram.ao[9]);
        $display("v35 ss: elem regram.ae[10] %0h", model.regram.ae[10]);
        $display("v35 ss: elem regram.ao[10] %0h", model.regram.ao[10]);
        $display("v35 ss: elem regram.ae[11] %0h", model.regram.ae[11]);
        $display("v35 ss: elem regram.ao[11] %0h", model.regram.ao[11]);
        $display("v35 ss: elem regram.ae[12] %0h", model.regram.ae[12]);
        $display("v35 ss: elem regram.ao[12] %0h", model.regram.ao[12]);
        $display("v35 ss: elem regram.ae[13] %0h", model.regram.ae[13]);
        $display("v35 ss: elem regram.ao[13] %0h", model.regram.ao[13]);
        $display("v35 ss: elem regram.ae[14] %0h", model.regram.ae[14]);
        $display("v35 ss: elem regram.ao[14] %0h", model.regram.ao[14]);
        $display("v35 ss: elem regram.ae[15] %0h", model.regram.ae[15]);
        $display("v35 ss: elem regram.ao[15] %0h", model.regram.ao[15]);
        $display("v35 ss: elem regram.ae[16] %0h", model.regram.ae[16]);
        $display("v35 ss: elem regram.ao[16] %0h", model.regram.ao[16]);
        $display("v35 ss: elem regram.ae[17] %0h", model.regram.ae[17]);
        $display("v35 ss: elem regram.ao[17] %0h", model.regram.ao[17]);
        $display("v35 ss: elem regram.ae[18] %0h", model.regram.ae[18]);
        $display("v35 ss: elem regram.ao[18] %0h", model.regram.ao[18]);
        $display("v35 ss: elem regram.ae[19] %0h", model.regram.ae[19]);
        $display("v35 ss: elem regram.ao[19] %0h", model.regram.ao[19]);
        $display("v35 ss: elem regram.ae[20] %0h", model.regram.ae[20]);
        $display("v35 ss: elem regram.ao[20] %0h", model.regram.ao[20]);
        $display("v35 ss: elem regram.ae[21] %0h", model.regram.ae[21]);
        $display("v35 ss: elem regram.ao[21] %0h", model.regram.ao[21]);
        $display("v35 ss: elem regram.ae[22] %0h", model.regram.ae[22]);
        $display("v35 ss: elem regram.ao[22] %0h", model.regram.ao[22]);
        $display("v35 ss: elem regram.ae[23] %0h", model.regram.ae[23]);
        $display("v35 ss: elem regram.ao[23] %0h", model.regram.ao[23]);
        $display("v35 ss: elem regram.ae[24] %0h", model.regram.ae[24]);
        $display("v35 ss: elem regram.ao[24] %0h", model.regram.ao[24]);
        $display("v35 ss: elem regram.ae[25] %0h", model.regram.ae[25]);
        $display("v35 ss: elem regram.ao[25] %0h", model.regram.ao[25]);
        $display("v35 ss: elem regram.ae[26] %0h", model.regram.ae[26]);
        $display("v35 ss: elem regram.ao[26] %0h", model.regram.ao[26]);
        $display("v35 ss: elem regram.ae[27] %0h", model.regram.ae[27]);
        $display("v35 ss: elem regram.ao[27] %0h", model.regram.ao[27]);
        $display("v35 ss: elem regram.ae[28] %0h", model.regram.ae[28]);
        $display("v35 ss: elem regram.ao[28] %0h", model.regram.ao[28]);
        $display("v35 ss: elem regram.ae[29] %0h", model.regram.ae[29]);
        $display("v35 ss: elem regram.ao[29] %0h", model.regram.ao[29]);
        $display("v35 ss: elem regram.ae[30] %0h", model.regram.ae[30]);
        $display("v35 ss: elem regram.ao[30] %0h", model.regram.ao[30]);
        $display("v35 ss: elem regram.ae[31] %0h", model.regram.ae[31]);
        $display("v35 ss: elem regram.ao[31] %0h", model.regram.ao[31]);
        $display("v35 ss: elem regram.ae[32] %0h", model.regram.ae[32]);
        $display("v35 ss: elem regram.ao[32] %0h", model.regram.ao[32]);
        $display("v35 ss: elem regram.ae[33] %0h", model.regram.ae[33]);
        $display("v35 ss: elem regram.ao[33] %0h", model.regram.ao[33]);
        $display("v35 ss: elem regram.ae[34] %0h", model.regram.ae[34]);
        $display("v35 ss: elem regram.ao[34] %0h", model.regram.ao[34]);
        $display("v35 ss: elem regram.ae[35] %0h", model.regram.ae[35]);
        $display("v35 ss: elem regram.ao[35] %0h", model.regram.ao[35]);
        $display("v35 ss: elem regram.ae[36] %0h", model.regram.ae[36]);
        $display("v35 ss: elem regram.ao[36] %0h", model.regram.ao[36]);
        $display("v35 ss: elem regram.ae[37] %0h", model.regram.ae[37]);
        $display("v35 ss: elem regram.ao[37] %0h", model.regram.ao[37]);
        $display("v35 ss: elem regram.ae[38] %0h", model.regram.ae[38]);
        $display("v35 ss: elem regram.ao[38] %0h", model.regram.ao[38]);
        $display("v35 ss: elem regram.ae[39] %0h", model.regram.ae[39]);
        $display("v35 ss: elem regram.ao[39] %0h", model.regram.ao[39]);
        $display("v35 ss: elem regram.ae[40] %0h", model.regram.ae[40]);
        $display("v35 ss: elem regram.ao[40] %0h", model.regram.ao[40]);
        $display("v35 ss: elem regram.ae[41] %0h", model.regram.ae[41]);
        $display("v35 ss: elem regram.ao[41] %0h", model.regram.ao[41]);
        $display("v35 ss: elem regram.ae[42] %0h", model.regram.ae[42]);
        $display("v35 ss: elem regram.ao[42] %0h", model.regram.ao[42]);
        $display("v35 ss: elem regram.ae[43] %0h", model.regram.ae[43]);
        $display("v35 ss: elem regram.ao[43] %0h", model.regram.ao[43]);
        $display("v35 ss: elem regram.ae[44] %0h", model.regram.ae[44]);
        $display("v35 ss: elem regram.ao[44] %0h", model.regram.ao[44]);
        $display("v35 ss: elem regram.ae[45] %0h", model.regram.ae[45]);
        $display("v35 ss: elem regram.ao[45] %0h", model.regram.ao[45]);
        $display("v35 ss: elem regram.ae[46] %0h", model.regram.ae[46]);
        $display("v35 ss: elem regram.ao[46] %0h", model.regram.ao[46]);
        $display("v35 ss: elem regram.ae[47] %0h", model.regram.ae[47]);
        $display("v35 ss: elem regram.ao[47] %0h", model.regram.ao[47]);
        $display("v35 ss: elem regram.ae[48] %0h", model.regram.ae[48]);
        $display("v35 ss: elem regram.ao[48] %0h", model.regram.ao[48]);
        $display("v35 ss: elem regram.ae[49] %0h", model.regram.ae[49]);
        $display("v35 ss: elem regram.ao[49] %0h", model.regram.ao[49]);
        $display("v35 ss: elem regram.ae[50] %0h", model.regram.ae[50]);
        $display("v35 ss: elem regram.ao[50] %0h", model.regram.ao[50]);
        $display("v35 ss: elem regram.ae[51] %0h", model.regram.ae[51]);
        $display("v35 ss: elem regram.ao[51] %0h", model.regram.ao[51]);
        $display("v35 ss: elem regram.ae[52] %0h", model.regram.ae[52]);
        $display("v35 ss: elem regram.ao[52] %0h", model.regram.ao[52]);
        $display("v35 ss: elem regram.ae[53] %0h", model.regram.ae[53]);
        $display("v35 ss: elem regram.ao[53] %0h", model.regram.ao[53]);
        $display("v35 ss: elem regram.ae[54] %0h", model.regram.ae[54]);
        $display("v35 ss: elem regram.ao[54] %0h", model.regram.ao[54]);
        $display("v35 ss: elem regram.ae[55] %0h", model.regram.ae[55]);
        $display("v35 ss: elem regram.ao[55] %0h", model.regram.ao[55]);
        $display("v35 ss: elem regram.ae[56] %0h", model.regram.ae[56]);
        $display("v35 ss: elem regram.ao[56] %0h", model.regram.ao[56]);
        $display("v35 ss: elem regram.ae[57] %0h", model.regram.ae[57]);
        $display("v35 ss: elem regram.ao[57] %0h", model.regram.ao[57]);
        $display("v35 ss: elem regram.ae[58] %0h", model.regram.ae[58]);
        $display("v35 ss: elem regram.ao[58] %0h", model.regram.ao[58]);
        $display("v35 ss: elem regram.ae[59] %0h", model.regram.ae[59]);
        $display("v35 ss: elem regram.ao[59] %0h", model.regram.ao[59]);
        $display("v35 ss: elem regram.ae[60] %0h", model.regram.ae[60]);
        $display("v35 ss: elem regram.ao[60] %0h", model.regram.ao[60]);
        $display("v35 ss: elem regram.ae[61] %0h", model.regram.ae[61]);
        $display("v35 ss: elem regram.ao[61] %0h", model.regram.ao[61]);
        $display("v35 ss: elem regram.ae[62] %0h", model.regram.ae[62]);
        $display("v35 ss: elem regram.ao[62] %0h", model.regram.ao[62]);
        $display("v35 ss: elem regram.ae[63] %0h", model.regram.ae[63]);
        $display("v35 ss: elem regram.ao[63] %0h", model.regram.ao[63]);
        $display("v35 ss: elem regram.ae[64] %0h", model.regram.ae[64]);
        $display("v35 ss: elem regram.ao[64] %0h", model.regram.ao[64]);
        $display("v35 ss: elem regram.ae[65] %0h", model.regram.ae[65]);
        $display("v35 ss: elem regram.ao[65] %0h", model.regram.ao[65]);
        $display("v35 ss: elem regram.ae[66] %0h", model.regram.ae[66]);
        $display("v35 ss: elem regram.ao[66] %0h", model.regram.ao[66]);
        $display("v35 ss: elem regram.ae[67] %0h", model.regram.ae[67]);
        $display("v35 ss: elem regram.ao[67] %0h", model.regram.ao[67]);
        $display("v35 ss: elem regram.ae[68] %0h", model.regram.ae[68]);
        $display("v35 ss: elem regram.ao[68] %0h", model.regram.ao[68]);
        $display("v35 ss: elem regram.ae[69] %0h", model.regram.ae[69]);
        $display("v35 ss: elem regram.ao[69] %0h", model.regram.ao[69]);
        $display("v35 ss: elem regram.ae[70] %0h", model.regram.ae[70]);
        $display("v35 ss: elem regram.ao[70] %0h", model.regram.ao[70]);
        $display("v35 ss: elem regram.ae[71] %0h", model.regram.ae[71]);
        $display("v35 ss: elem regram.ao[71] %0h", model.regram.ao[71]);
        $display("v35 ss: elem regram.ae[72] %0h", model.regram.ae[72]);
        $display("v35 ss: elem regram.ao[72] %0h", model.regram.ao[72]);
        $display("v35 ss: elem regram.ae[73] %0h", model.regram.ae[73]);
        $display("v35 ss: elem regram.ao[73] %0h", model.regram.ao[73]);
        $display("v35 ss: elem regram.ae[74] %0h", model.regram.ae[74]);
        $display("v35 ss: elem regram.ao[74] %0h", model.regram.ao[74]);
        $display("v35 ss: elem regram.ae[75] %0h", model.regram.ae[75]);
        $display("v35 ss: elem regram.ao[75] %0h", model.regram.ao[75]);
        $display("v35 ss: elem regram.ae[76] %0h", model.regram.ae[76]);
        $display("v35 ss: elem regram.ao[76] %0h", model.regram.ao[76]);
        $display("v35 ss: elem regram.ae[77] %0h", model.regram.ae[77]);
        $display("v35 ss: elem regram.ao[77] %0h", model.regram.ao[77]);
        $display("v35 ss: elem regram.ae[78] %0h", model.regram.ae[78]);
        $display("v35 ss: elem regram.ao[78] %0h", model.regram.ao[78]);
        $display("v35 ss: elem regram.ae[79] %0h", model.regram.ae[79]);
        $display("v35 ss: elem regram.ao[79] %0h", model.regram.ao[79]);
        $display("v35 ss: elem regram.ae[80] %0h", model.regram.ae[80]);
        $display("v35 ss: elem regram.ao[80] %0h", model.regram.ao[80]);
        $display("v35 ss: elem regram.ae[81] %0h", model.regram.ae[81]);
        $display("v35 ss: elem regram.ao[81] %0h", model.regram.ao[81]);
        $display("v35 ss: elem regram.ae[82] %0h", model.regram.ae[82]);
        $display("v35 ss: elem regram.ao[82] %0h", model.regram.ao[82]);
        $display("v35 ss: elem regram.ae[83] %0h", model.regram.ae[83]);
        $display("v35 ss: elem regram.ao[83] %0h", model.regram.ao[83]);
        $display("v35 ss: elem regram.ae[84] %0h", model.regram.ae[84]);
        $display("v35 ss: elem regram.ao[84] %0h", model.regram.ao[84]);
        $display("v35 ss: elem regram.ae[85] %0h", model.regram.ae[85]);
        $display("v35 ss: elem regram.ao[85] %0h", model.regram.ao[85]);
        $display("v35 ss: elem regram.ae[86] %0h", model.regram.ae[86]);
        $display("v35 ss: elem regram.ao[86] %0h", model.regram.ao[86]);
        $display("v35 ss: elem regram.ae[87] %0h", model.regram.ae[87]);
        $display("v35 ss: elem regram.ao[87] %0h", model.regram.ao[87]);
        $display("v35 ss: elem regram.ae[88] %0h", model.regram.ae[88]);
        $display("v35 ss: elem regram.ao[88] %0h", model.regram.ao[88]);
        $display("v35 ss: elem regram.ae[89] %0h", model.regram.ae[89]);
        $display("v35 ss: elem regram.ao[89] %0h", model.regram.ao[89]);
        $display("v35 ss: elem regram.ae[90] %0h", model.regram.ae[90]);
        $display("v35 ss: elem regram.ao[90] %0h", model.regram.ao[90]);
        $display("v35 ss: elem regram.ae[91] %0h", model.regram.ae[91]);
        $display("v35 ss: elem regram.ao[91] %0h", model.regram.ao[91]);
        $display("v35 ss: elem regram.ae[92] %0h", model.regram.ae[92]);
        $display("v35 ss: elem regram.ao[92] %0h", model.regram.ao[92]);
        $display("v35 ss: elem regram.ae[93] %0h", model.regram.ae[93]);
        $display("v35 ss: elem regram.ao[93] %0h", model.regram.ao[93]);
        $display("v35 ss: elem regram.ae[94] %0h", model.regram.ae[94]);
        $display("v35 ss: elem regram.ao[94] %0h", model.regram.ao[94]);
        $display("v35 ss: elem regram.ae[95] %0h", model.regram.ae[95]);
        $display("v35 ss: elem regram.ao[95] %0h", model.regram.ao[95]);
        $display("v35 ss: elem regram.ae[96] %0h", model.regram.ae[96]);
        $display("v35 ss: elem regram.ao[96] %0h", model.regram.ao[96]);
        $display("v35 ss: elem regram.ae[97] %0h", model.regram.ae[97]);
        $display("v35 ss: elem regram.ao[97] %0h", model.regram.ao[97]);
        $display("v35 ss: elem regram.ae[98] %0h", model.regram.ae[98]);
        $display("v35 ss: elem regram.ao[98] %0h", model.regram.ao[98]);
        $display("v35 ss: elem regram.ae[99] %0h", model.regram.ae[99]);
        $display("v35 ss: elem regram.ao[99] %0h", model.regram.ao[99]);
        $display("v35 ss: elem regram.ae[100] %0h", model.regram.ae[100]);
        $display("v35 ss: elem regram.ao[100] %0h", model.regram.ao[100]);
        $display("v35 ss: elem regram.ae[101] %0h", model.regram.ae[101]);
        $display("v35 ss: elem regram.ao[101] %0h", model.regram.ao[101]);
        $display("v35 ss: elem regram.ae[102] %0h", model.regram.ae[102]);
        $display("v35 ss: elem regram.ao[102] %0h", model.regram.ao[102]);
        $display("v35 ss: elem regram.ae[103] %0h", model.regram.ae[103]);
        $display("v35 ss: elem regram.ao[103] %0h", model.regram.ao[103]);
        $display("v35 ss: elem regram.ae[104] %0h", model.regram.ae[104]);
        $display("v35 ss: elem regram.ao[104] %0h", model.regram.ao[104]);
        $display("v35 ss: elem regram.ae[105] %0h", model.regram.ae[105]);
        $display("v35 ss: elem regram.ao[105] %0h", model.regram.ao[105]);
        $display("v35 ss: elem regram.ae[106] %0h", model.regram.ae[106]);
        $display("v35 ss: elem regram.ao[106] %0h", model.regram.ao[106]);
        $display("v35 ss: elem regram.ae[107] %0h", model.regram.ae[107]);
        $display("v35 ss: elem regram.ao[107] %0h", model.regram.ao[107]);
        $display("v35 ss: elem regram.ae[108] %0h", model.regram.ae[108]);
        $display("v35 ss: elem regram.ao[108] %0h", model.regram.ao[108]);
        $display("v35 ss: elem regram.ae[109] %0h", model.regram.ae[109]);
        $display("v35 ss: elem regram.ao[109] %0h", model.regram.ao[109]);
        $display("v35 ss: elem regram.ae[110] %0h", model.regram.ae[110]);
        $display("v35 ss: elem regram.ao[110] %0h", model.regram.ao[110]);
        $display("v35 ss: elem regram.ae[111] %0h", model.regram.ae[111]);
        $display("v35 ss: elem regram.ao[111] %0h", model.regram.ao[111]);
        $display("v35 ss: elem regram.ae[112] %0h", model.regram.ae[112]);
        $display("v35 ss: elem regram.ao[112] %0h", model.regram.ao[112]);
        $display("v35 ss: elem regram.ae[113] %0h", model.regram.ae[113]);
        $display("v35 ss: elem regram.ao[113] %0h", model.regram.ao[113]);
        $display("v35 ss: elem regram.ae[114] %0h", model.regram.ae[114]);
        $display("v35 ss: elem regram.ao[114] %0h", model.regram.ao[114]);
        $display("v35 ss: elem regram.ae[115] %0h", model.regram.ae[115]);
        $display("v35 ss: elem regram.ao[115] %0h", model.regram.ao[115]);
        $display("v35 ss: elem regram.ae[116] %0h", model.regram.ae[116]);
        $display("v35 ss: elem regram.ao[116] %0h", model.regram.ao[116]);
        $display("v35 ss: elem regram.ae[117] %0h", model.regram.ae[117]);
        $display("v35 ss: elem regram.ao[117] %0h", model.regram.ao[117]);
        $display("v35 ss: elem regram.ae[118] %0h", model.regram.ae[118]);
        $display("v35 ss: elem regram.ao[118] %0h", model.regram.ao[118]);
        $display("v35 ss: elem regram.ae[119] %0h", model.regram.ae[119]);
        $display("v35 ss: elem regram.ao[119] %0h", model.regram.ao[119]);
        $display("v35 ss: elem regram.ae[120] %0h", model.regram.ae[120]);
        $display("v35 ss: elem regram.ao[120] %0h", model.regram.ao[120]);
        $display("v35 ss: elem regram.ae[121] %0h", model.regram.ae[121]);
        $display("v35 ss: elem regram.ao[121] %0h", model.regram.ao[121]);
        $display("v35 ss: elem regram.ae[122] %0h", model.regram.ae[122]);
        $display("v35 ss: elem regram.ao[122] %0h", model.regram.ao[122]);
        $display("v35 ss: elem regram.ae[123] %0h", model.regram.ae[123]);
        $display("v35 ss: elem regram.ao[123] %0h", model.regram.ao[123]);
        $display("v35 ss: elem regram.ae[124] %0h", model.regram.ae[124]);
        $display("v35 ss: elem regram.ao[124] %0h", model.regram.ao[124]);
        $display("v35 ss: elem regram.ae[125] %0h", model.regram.ae[125]);
        $display("v35 ss: elem regram.ao[125] %0h", model.regram.ao[125]);
        $display("v35 ss: elem regram.ae[126] %0h", model.regram.ae[126]);
        $display("v35 ss: elem regram.ao[126] %0h", model.regram.ao[126]);
        $display("v35 ss: elem regram.ae[127] %0h", model.regram.ae[127]);
        $display("v35 ss: elem regram.ao[127] %0h", model.regram.ao[127]);
        $display("v35 ss: elem sfr.st[0] %0h", model.sfr.st[0]);
        $display("v35 ss: elem sfr.st[1] %0h", model.sfr.st[1]);
        $display("v35 ss: elem sfr.st[2] %0h", model.sfr.st[2]);
        $display("v35 ss: elem sfr.st[8] %0h", model.sfr.st[8]);
        $display("v35 ss: elem sfr.st[9] %0h", model.sfr.st[9]);
        $display("v35 ss: elem sfr.st[10] %0h", model.sfr.st[10]);
        $display("v35 ss: elem sfr.st[16] %0h", model.sfr.st[16]);
        $display("v35 ss: elem sfr.st[17] %0h", model.sfr.st[17]);
        $display("v35 ss: elem sfr.st[18] %0h", model.sfr.st[18]);
        $display("v35 ss: elem sfr.st[59] %0h", model.sfr.st[59]);
        $display("v35 ss: elem sfr.st[64] %0h", model.sfr.st[64]);
        $display("v35 ss: elem sfr.st[68] %0h", model.sfr.st[68]);
        $display("v35 ss: elem sfr.st[69] %0h", model.sfr.st[69]);
        $display("v35 ss: elem sfr.st[70] %0h", model.sfr.st[70]);
        $display("v35 ss: elem sfr.st[76] %0h", model.sfr.st[76]);
        $display("v35 ss: elem sfr.st[77] %0h", model.sfr.st[77]);
        $display("v35 ss: elem sfr.st[78] %0h", model.sfr.st[78]);
        $display("v35 ss: elem sfr.st[101] %0h", model.sfr.st[101]);
        $display("v35 ss: elem sfr.st[102] %0h", model.sfr.st[102]);
        $display("v35 ss: elem sfr.st[104] %0h", model.sfr.st[104]);
        $display("v35 ss: elem sfr.st[105] %0h", model.sfr.st[105]);
        $display("v35 ss: elem sfr.st[106] %0h", model.sfr.st[106]);
        $display("v35 ss: elem sfr.st[108] %0h", model.sfr.st[108]);
        $display("v35 ss: elem sfr.st[109] %0h", model.sfr.st[109]);
        $display("v35 ss: elem sfr.st[110] %0h", model.sfr.st[110]);
        $display("v35 ss: elem sfr.st[117] %0h", model.sfr.st[117]);
        $display("v35 ss: elem sfr.st[118] %0h", model.sfr.st[118]);
        $display("v35 ss: elem sfr.st[120] %0h", model.sfr.st[120]);
        $display("v35 ss: elem sfr.st[121] %0h", model.sfr.st[121]);
        $display("v35 ss: elem sfr.st[122] %0h", model.sfr.st[122]);
        $display("v35 ss: elem sfr.st[124] %0h", model.sfr.st[124]);
        $display("v35 ss: elem sfr.st[125] %0h", model.sfr.st[125]);
        $display("v35 ss: elem sfr.st[126] %0h", model.sfr.st[126]);
        $display("v35 ss: elem sfr.st[148] %0h", model.sfr.st[148]);
        $display("v35 ss: elem sfr.st[149] %0h", model.sfr.st[149]);
        $display("v35 ss: elem sfr.st[150] %0h", model.sfr.st[150]);
        $display("v35 ss: elem sfr.st[156] %0h", model.sfr.st[156]);
        $display("v35 ss: elem sfr.st[157] %0h", model.sfr.st[157]);
        $display("v35 ss: elem sfr.st[158] %0h", model.sfr.st[158]);
        $display("v35 ss: elem sfr.st[160] %0h", model.sfr.st[160]);
        $display("v35 ss: elem sfr.st[162] %0h", model.sfr.st[162]);
        $display("v35 ss: elem sfr.st[172] %0h", model.sfr.st[172]);
        $display("v35 ss: elem sfr.st[173] %0h", model.sfr.st[173]);
        $display("v35 ss: elem sfr.st[236] %0h", model.sfr.st[236]);
        $display("v35 ss: elem sfr.pins %0h", model.sfr.pins);
    endtask
    reg [0:0] ss_ip33 [0:0];
    reg [1:0] ss_ip36 [0:0];
    reg [4:0] ss_ip74 [0:0];
    reg [95:0] ss_ip78 [0:0];
    reg [39:0] ss_ip79 [0:0];
    reg [5:0] ss_ip82 [0:0];
    reg [11:0] ss_ip84 [0:0];
    reg [17:0] ss_ip85 [0:0];
    reg [34:0] ss_ip86 [0:0];
    reg ss_ip_v = 1'b0;
    integer ss_ibad = 0;
    task automatic ss_idle_chk();
        if (model.b_seen !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE b_seen is %0h at the park, not %0h", model.b_seen, 1'h1); end
        if (model.bus.c_valid !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.c_valid is %0h at the park, not %0h", model.bus.c_valid, 1'h0); end
        if (model.bus.d_v !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.d_v is %0h at the park, not %0h", model.bus.d_v, 1'h0); end
        if (model.bus.dk !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.dk is %0h at the park, not %0h", model.bus.dk, 1'h0); end
        if (model.bus.dkt !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.dkt is %0h at the park, not %0h", model.bus.dkt, 1'h0); end
        if (model.bus.dp_v !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.dp_v is %0h at the park, not %0h", model.bus.dp_v, 1'h0); end
        if (model.bus.g_start_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.g_start_b is %0h at the park, not %0h", model.bus.g_start_b, 1'h0); end
        if (model.bus.intak_n !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.intak_n is %0h at the park, not %0h", model.bus.intak_n, 1'h1); end
        if (model.bus.iostb_n !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.iostb_n is %0h at the park, not %0h", model.bus.iostb_n, 1'h1); end
        if (model.bus.mreq_n !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.mreq_n is %0h at the park, not %0h", model.bus.mreq_n, 1'h1); end
        if (model.bus.mstb_n !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.mstb_n is %0h at the park, not %0h", model.bus.mstb_n, 1'h1); end
        if (model.bus.oc_first !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.oc_first is %0h at the park, not %0h", model.bus.oc_first, 1'h0); end
        if (model.bus.oc_rdgo !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.oc_rdgo is %0h at the park, not %0h", model.bus.oc_rdgo, 1'h0); end
        if (model.bus.oc_we !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.oc_we is %0h at the park, not %0h", model.bus.oc_we, 1'h0); end
        if (model.bus.p2_v !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.p2_v is %0h at the park, not %0h", model.bus.p2_v, 1'h0); end
        if (model.bus.pd_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.pd_b is %0h at the park, not %0h", model.bus.pd_b, 1'h0); end
        if (model.bus.pend !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.pend is %0h at the park, not %0h", model.bus.pend, 1'h0); end
        if (model.bus.read_write_r !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.read_write_r is %0h at the park, not %0h", model.bus.read_write_r, 1'h1); end
        if (model.bus.rqo !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.rqo is %0h at the park, not %0h", model.bus.rqo, 1'h0); end
        if (model.bus.rs1 !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.rs1 is %0h at the park, not %0h", model.bus.rs1, 1'h0); end
        if (model.bus.sfr_open !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.sfr_open is %0h at the park, not %0h", model.bus.sfr_open, 1'h0); end
        if (model.bus.sk_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.sk_b is %0h at the park, not %0h", model.bus.sk_b, 1'h0); end
        if (model.bus.wl_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.wl_b is %0h at the park, not %0h", model.bus.wl_b, 1'h0); end
        if (model.bus.wur !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.wur is %0h at the park, not %0h", model.bus.wur, 1'h0); end
        if (model.bus.wur_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.wur_b is %0h at the park, not %0h", model.bus.wur_b, 1'h0); end
        if (model.bus.ych !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.ych is %0h at the park, not %0h", model.bus.ych, 1'h0); end
        if (model.bus.ych_b !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE bus.ych_b is %0h at the park, not %0h", model.bus.ych_b, 1'h0); end
        if (model.core_run !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE core_run is %0h at the park, not %0h", model.core_run, 1'h1); end
        if (model.eu.dm_tend !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.dm_tend is %0h at the park, not %0h", model.eu.dm_tend, 1'h0); end
        if (model.eu.dm_tlast !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.dm_tlast is %0h at the park, not %0h", model.eu.dm_tlast, 1'h0); end
        if (model.eu.ex_w !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.ex_w is %0h at the park, not %0h", model.eu.ex_w, 1'h1); end
        if (model.eu.k_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.k_q is %0h at the park, not %0h", model.eu.k_q, 1'h0); end
        if (model.eu.ms_end !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.ms_end is %0h at the park, not %0h", model.eu.ms_end, 1'h0); end
        if (!ss_ip_v) begin ss_ip33[0] = model.eu.ns; $display("v35 ss: idlep eu.ns[0] %0h", model.eu.ns); end
        if (model.eu.ns !== ss_ip33[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.ns is %0h at the park, not %0h", model.eu.ns, ss_ip33[0]); end
        if (model.eu.opr_v !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.opr_v is %0h at the park, not %0h", model.eu.opr_v, 1'h0); end
        if (model.eu.p_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.p_q is %0h at the park, not %0h", model.eu.p_q, 1'h0); end
        if (!ss_ip_v) begin ss_ip36[0] = model.eu.rq_cyc; $display("v35 ss: idlep eu.rq_cyc[0] %0h", model.eu.rq_cyc); end
        if (model.eu.rq_cyc !== ss_ip36[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_cyc is %0h at the park, not %0h", model.eu.rq_cyc, ss_ip36[0]); end
        if (model.eu.rq_dk !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_dk is %0h at the park, not %0h", model.eu.rq_dk, 1'h0); end
        if (model.eu.rq_hd !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_hd is %0h at the park, not %0h", model.eu.rq_hd, 1'h0); end
        if (model.eu.rq_ia !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_ia is %0h at the park, not %0h", model.eu.rq_ia, 1'h0); end
        if (model.eu.rq_io !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_io is %0h at the park, not %0h", model.eu.rq_io, 1'h0); end
        if (model.eu.rq_off !== 16'hFFF) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_off is %0h at the park, not %0h", model.eu.rq_off, 16'hFFF); end
        if (model.eu.rq_out !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_out is %0h at the park, not %0h", model.eu.rq_out, 1'h0); end
        if (model.eu.rq_pair !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_pair is %0h at the park, not %0h", model.eu.rq_pair, 1'h0); end
        if (model.eu.rq_rd !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_rd is %0h at the park, not %0h", model.eu.rq_rd, 1'h1); end
        if (model.eu.rq_rs !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_rs is %0h at the park, not %0h", model.eu.rq_rs, 1'h0); end
        if (model.eu.rq_un !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_un is %0h at the park, not %0h", model.eu.rq_un, 1'h0); end
        if (model.eu.rq_v !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_v is %0h at the park, not %0h", model.eu.rq_v, 1'h0); end
        if (model.eu.rq_word !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_word is %0h at the park, not %0h", model.eu.rq_word, 1'h0); end
        if (model.eu.rq_wr !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE eu.rq_wr is %0h at the park, not %0h", model.eu.rq_wr, 1'h0); end
        if (model.intc.pk !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.pk is %0h at the park, not %0h", model.intc.pk, 1'h0); end
        if (model.intc.pk1 !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.pk1 is %0h at the park, not %0h", model.intc.pk1, 1'h1); end
        if (model.intc.st_c !== 19'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.st_c is %0h at the park, not %0h", model.intc.st_c, 19'h0); end
        if (model.intc.st_nm !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.st_nm is %0h at the park, not %0h", model.intc.st_nm, 1'h0); end
        if (model.intc.st_rel !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.st_rel is %0h at the park, not %0h", model.intc.st_rel, 1'h0); end
        if (model.intc.stp !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE intc.stp is %0h at the park, not %0h", model.intc.stp, 1'h0); end
        if (model.queue.discard !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE queue.discard is %0h at the park, not %0h", model.queue.discard, 1'h0); end
        if (model.queue.fdb !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE queue.fdb is %0h at the park, not %0h", model.queue.fdb, 1'h0); end
        if (model.queue.inflight !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE queue.inflight is %0h at the park, not %0h", model.queue.inflight, 1'h0); end
        if (model.rx_refrq_n !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE rx_refrq_n is %0h at the park, not %0h", model.rx_refrq_n, 1'h1); end
        if (model.sfr.ck_off !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE sfr.ck_off is %0h at the park, not %0h", model.sfr.ck_off, 1'h0); end
        if (model.sfr.ck_sc !== 4'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE sfr.ck_sc is %0h at the park, not %0h", model.sfr.ck_sc, 4'h0); end
        if (model.sfr.dl_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE sfr.dl_q is %0h at the park, not %0h", model.sfr.dl_q, 1'h0); end
        if (model.ss.frz !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE ss.frz is %0h at the park, not %0h", model.ss.frz, 1'h1); end
        if (model.started !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE started is %0h at the park, not %0h", model.started, 1'h1); end
        if (model.useq.e2_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.e2_q is %0h at the park, not %0h", model.useq.e2_q, 1'h0); end
        if (model.useq.ed_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.ed_q is %0h at the park, not %0h", model.useq.ed_q, 1'h0); end
        if (model.useq.ee_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.ee_q is %0h at the park, not %0h", model.useq.ee_q, 1'h0); end
        if (model.useq.er_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.er_q is %0h at the park, not %0h", model.useq.er_q, 1'h0); end
        if (model.useq.fa_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.fa_q is %0h at the park, not %0h", model.useq.fa_q, 1'h0); end
        if (model.useq.fi_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.fi_q is %0h at the park, not %0h", model.useq.fi_q, 1'h0); end
        if (model.useq.iv_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.iv_q is %0h at the park, not %0h", model.useq.iv_q, 1'h0); end
        if (model.useq.lk_o !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.lk_o is %0h at the park, not %0h", model.useq.lk_o, 1'h0); end
        if (model.useq.pa_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.pa_q is %0h at the park, not %0h", model.useq.pa_q, 1'h0); end
        if (!ss_ip_v) begin ss_ip74[0] = model.useq.pd; $display("v35 ss: idlep useq.pd[0] %0h", model.useq.pd); end
        if (model.useq.pd !== ss_ip74[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.pd is %0h at the park, not %0h", model.useq.pd, ss_ip74[0]); end
        if (model.useq.ph !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.ph is %0h at the park, not %0h", model.useq.ph, 1'h0); end
        if (model.useq.pk_w !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.pk_w is %0h at the park, not %0h", model.useq.pk_w, 1'h1); end
        if (model.useq.pm_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.pm_q is %0h at the park, not %0h", model.useq.pm_q, 1'h0); end
        if (!ss_ip_v) begin ss_ip78[0] = model.useq.qe; $display("v35 ss: idlep useq.qe[0] %0h", model.useq.qe); end
        if (model.useq.qe !== ss_ip78[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.qe is %0h at the park, not %0h", model.useq.qe, ss_ip78[0]); end
        if (!ss_ip_v) begin ss_ip79[0] = model.useq.rd; $display("v35 ss: idlep useq.rd[0] %0h", model.useq.rd); end
        if (model.useq.rd !== ss_ip79[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.rd is %0h at the park, not %0h", model.useq.rd, ss_ip79[0]); end
        if (model.useq.sp !== 1'h1) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.sp is %0h at the park, not %0h", model.useq.sp, 1'h1); end
        if (model.useq.sq !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.sq is %0h at the park, not %0h", model.useq.sq, 1'h0); end
        if (!ss_ip_v) begin ss_ip82[0] = model.useq.st_r; $display("v35 ss: idlep useq.st_r[0] %0h", model.useq.st_r); end
        if (model.useq.st_r !== ss_ip82[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.st_r is %0h at the park, not %0h", model.useq.st_r, ss_ip82[0]); end
        if (model.useq.su_q !== 1'h0) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.su_q is %0h at the park, not %0h", model.useq.su_q, 1'h0); end
        if (!ss_ip_v) begin ss_ip84[0] = model.useq.upc; $display("v35 ss: idlep useq.upc[0] %0h", model.useq.upc); end
        if (model.useq.upc !== ss_ip84[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.upc is %0h at the park, not %0h", model.useq.upc, ss_ip84[0]); end
        if (!ss_ip_v) begin ss_ip85[0] = model.useq.xq; $display("v35 ss: idlep useq.xq[0] %0h", model.useq.xq); end
        if (model.useq.xq !== ss_ip85[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.xq is %0h at the park, not %0h", model.useq.xq, ss_ip85[0]); end
        if (!ss_ip_v) begin ss_ip86[0] = model.useq.yq; $display("v35 ss: idlep useq.yq[0] %0h", model.useq.yq); end
        if (model.useq.yq !== ss_ip86[0]) begin ss_ibad = ss_ibad + 1; if (ss_ibad <= 20) $display("v35 chk: ss: IDLE useq.yq is %0h at the park, not %0h", model.useq.yq, ss_ip86[0]); end
        ss_ip_v = 1'b1;
    endtask
    task automatic ss_scramble(inout integer s, input integer k0, input integer k1);
        if (0 >= k0 && 0 < k1) model.bus.a0_r <= type(model.bus.a0_r)'(1'({$random(s)}));
        if (1 >= k0 && 1 < k1) model.bus.a18_ube_r <= type(model.bus.a18_ube_r)'(1'({$random(s)}));
        if (2 >= k0 && 2 < k1) model.bus.a19_r <= type(model.bus.a19_r)'(1'({$random(s)}));
        if (3 >= k0 && 3 < k1) model.bus.aft <= type(model.bus.aft)'(1'({$random(s)}));
        if (4 >= k0 && 4 < k1) model.bus.b4r <= type(model.bus.b4r)'(1'({$random(s)}));
        if (5 >= k0 && 5 < k1) model.bus.c4r <= type(model.bus.c4r)'(1'({$random(s)}));
        if (6 >= k0 && 6 < k1) model.bus.c5r <= type(model.bus.c5r)'(1'({$random(s)}));
        if (7 >= k0 && 7 < k1) model.bus.c_addr <= type(model.bus.c_addr)'(20'({$random(s)}));
        if (8 >= k0 && 8 < k1) model.bus.c_dk <= type(model.bus.c_dk)'(1'({$random(s)}));
        if (9 >= k0 && 9 < k1) model.bus.c_half <= type(model.bus.c_half)'(2'({$random(s)}));
        if (10 >= k0 && 10 < k1) model.bus.c_ia <= type(model.bus.c_ia)'(1'({$random(s)}));
        if (11 >= k0 && 11 < k1) model.bus.c_internal <= type(model.bus.c_internal)'(1'({$random(s)}));
        if (12 >= k0 && 12 < k1) model.bus.c_kind <= type(model.bus.c_kind)'(3'({$random(s)}));
        if (13 >= k0 && 13 < k1) model.bus.c_len <= type(model.bus.c_len)'(3'({$random(s)}));
        if (14 >= k0 && 14 < k1) model.bus.c_pos <= type(model.bus.c_pos)'(3'({$random(s)}));
        if (15 >= k0 && 15 < k1) model.bus.c_rdy <= type(model.bus.c_rdy)'(1'({$random(s)}));
        if (16 >= k0 && 16 < k1) model.bus.c_tmw <= type(model.bus.c_tmw)'(1'({$random(s)}));
        if (17 >= k0 && 17 < k1) model.bus.c_width <= type(model.bus.c_width)'(2'({$random(s)}));
        if (18 >= k0 && 18 < k1) model.bus.d_kind <= type(model.bus.d_kind)'(3'({$random(s)}));
        if (19 >= k0 && 19 < k1) model.bus.d_p1 <= type(model.bus.d_p1)'(1'({$random(s)}));
        if (20 >= k0 && 20 < k1) model.bus.data_out <= type(model.bus.data_out)'(16'({$random(s)}));
        if (21 >= k0 && 21 < k1) model.bus.dc <= type(model.bus.dc)'(1'({$random(s)}));
        if (22 >= k0 && 22 < k1) model.bus.dc_b <= type(model.bus.dc_b)'(1'({$random(s)}));
        if (23 >= k0 && 23 < k1) model.bus.dcu <= type(model.bus.dcu)'(1'({$random(s)}));
        if (24 >= k0 && 24 < k1) model.bus.dcu_b <= type(model.bus.dcu_b)'(1'({$random(s)}));
        if (25 >= k0 && 25 < k1) model.bus.done_r <= type(model.bus.done_r)'(16'({$random(s)}));
        if (26 >= k0 && 26 < k1) model.bus.dp_half <= type(model.bus.dp_half)'(2'({$random(s)}));
        if (27 >= k0 && 27 < k1) model.bus.dr <= type(model.bus.dr)'(1'({$random(s)}));
        if (28 >= k0 && 28 < k1) model.bus.dr_b <= type(model.bus.dr_b)'(1'({$random(s)}));
        if (29 >= k0 && 29 < k1) model.bus.dst <= type(model.bus.dst)'(1'({$random(s)}));
        if (30 >= k0 && 30 < k1) model.bus.fe <= type(model.bus.fe)'(1'({$random(s)}));
        if (31 >= k0 && 31 < k1) model.bus.fe_b <= type(model.bus.fe_b)'(1'({$random(s)}));
        if (32 >= k0 && 32 < k1) model.bus.fetch_req_b <= type(model.bus.fetch_req_b)'(1'({$random(s)}));
        if (33 >= k0 && 33 < k1) model.bus.few <= type(model.bus.few)'(1'({$random(s)}));
        if (34 >= k0 && 34 < k1) model.bus.few_b <= type(model.bus.few_b)'(1'({$random(s)}));
        if (35 >= k0 && 35 < k1) model.bus.fx <= type(model.bus.fx)'(1'({$random(s)}));
        if (36 >= k0 && 36 < k1) model.bus.fx_b <= type(model.bus.fx_b)'(1'({$random(s)}));
        if (37 >= k0 && 37 < k1) model.bus.g_addr_b <= type(model.bus.g_addr_b)'(20'({$random(s)}));
        if (38 >= k0 && 38 < k1) model.bus.g_dk_b <= type(model.bus.g_dk_b)'(1'({$random(s)}));
        if (39 >= k0 && 39 < k1) model.bus.g_half_b <= type(model.bus.g_half_b)'(2'({$random(s)}));
        if (40 >= k0 && 40 < k1) model.bus.g_ia_b <= type(model.bus.g_ia_b)'(1'({$random(s)}));
        if (41 >= k0 && 41 < k1) model.bus.g_kind_b <= type(model.bus.g_kind_b)'(3'({$random(s)}));
        if (42 >= k0 && 42 < k1) model.bus.g_rdy_b <= type(model.bus.g_rdy_b)'(1'({$random(s)}));
        if (43 >= k0 && 43 < k1) model.bus.g_sfr_b <= type(model.bus.g_sfr_b)'(1'({$random(s)}));
        if (44 >= k0 && 44 < k1) model.bus.g_tmw_b <= type(model.bus.g_tmw_b)'(1'({$random(s)}));
        if (45 >= k0 && 45 < k1) model.bus.g_width_b <= type(model.bus.g_width_b)'(2'({$random(s)}));
        if (46 >= k0 && 46 < k1) model.bus.grant_len_b <= type(model.bus.grant_len_b)'(3'({$random(s)}));
        if (47 >= k0 && 47 < k1) model.bus.lc <= type(model.bus.lc)'(1'({$random(s)}));
        if (48 >= k0 && 48 < k1) model.bus.lc_b <= type(model.bus.lc_b)'(1'({$random(s)}));
        if (49 >= k0 && 49 < k1) model.bus.ler <= type(model.bus.ler)'(1'({$random(s)}));
        if (50 >= k0 && 50 < k1) model.bus.lg <= type(model.bus.lg)'(1'({$random(s)}));
        if (51 >= k0 && 51 < k1) model.bus.lg_b <= type(model.bus.lg_b)'(1'({$random(s)}));
        if (52 >= k0 && 52 < k1) model.bus.lo <= type(model.bus.lo)'(1'({$random(s)}));
        if (53 >= k0 && 53 < k1) model.bus.lo_b <= type(model.bus.lo_b)'(1'({$random(s)}));
        if (54 >= k0 && 54 < k1) model.bus.lw <= type(model.bus.lw)'(1'({$random(s)}));
        if (55 >= k0 && 55 < k1) model.bus.lw_b <= type(model.bus.lw_b)'(1'({$random(s)}));
        if (56 >= k0 && 56 < k1) model.bus.mux_address_r <= type(model.bus.mux_address_r)'(9'({$random(s)}));
        if (57 >= k0 && 57 < k1) model.bus.nl <= type(model.bus.nl)'(1'({$random(s)}));
        if (58 >= k0 && 58 < k1) model.bus.nl_b <= type(model.bus.nl_b)'(1'({$random(s)}));
        if (59 >= k0 && 59 < k1) model.bus.oc_be <= type(model.bus.oc_be)'(2'({$random(s)}));
        if (60 >= k0 && 60 < k1) model.bus.oc_ram <= type(model.bus.oc_ram)'(1'({$random(s)}));
        if (61 >= k0 && 61 < k1) model.bus.oc_sw <= type(model.bus.oc_sw)'(1'({$random(s)}));
        if (62 >= k0 && 62 < k1) model.bus.oc_wa <= type(model.bus.oc_wa)'(7'({$random(s)}));
        if (63 >= k0 && 63 < k1) model.bus.oc_wd <= type(model.bus.oc_wd)'(16'({$random(s)}));
        if (64 >= k0 && 64 < k1) model.bus.pl1 <= type(model.bus.pl1)'(1'({$random(s)}));
        if (65 >= k0 && 65 < k1) model.bus.rh <= type(model.bus.rh)'(1'({$random(s)}));
        if (66 >= k0 && 66 < k1) model.bus.rh_b <= type(model.bus.rh_b)'(1'({$random(s)}));
        if (67 >= k0 && 67 < k1) model.bus.rqvr <= type(model.bus.rqvr)'(1'({$random(s)}));
        if (68 >= k0 && 68 < k1) model.bus.rqx <= type(model.bus.rqx)'(1'({$random(s)}));
        if (69 >= k0 && 69 < k1) model.bus.ry1 <= type(model.bus.ry1)'(1'({$random(s)}));
        if (70 >= k0 && 70 < k1) model.bus.sfr_a <= type(model.bus.sfr_a)'(20'({$random(s)}));
        if (71 >= k0 && 71 < k1) model.bus.sfr_w <= type(model.bus.sfr_w)'(2'({$random(s)}));
        if (72 >= k0 && 72 < k1) model.bus.wkbn <= type(model.bus.wkbn)'(1'({$random(s)}));
        if (73 >= k0 && 73 < k1) model.bus.wkd <= type(model.bus.wkd)'(1'({$random(s)}));
        if (74 >= k0 && 74 < k1) model.bus.wkf <= type(model.bus.wkf)'(1'({$random(s)}));
        if (75 >= k0 && 75 < k1) model.bus.wkm <= type(model.bus.wkm)'(1'({$random(s)}));
        if (76 >= k0 && 76 < k1) model.bus.wkp <= type(model.bus.wkp)'(1'({$random(s)}));
        if (77 >= k0 && 77 < k1) model.bus.wkr <= type(model.bus.wkr)'(1'({$random(s)}));
        if (78 >= k0 && 78 < k1) model.ceb_age <= type(model.ceb_age)'(3'({$random(s)}));
        if (79 >= k0 && 79 < k1) model.eu.ack_b <= type(model.eu.ack_b)'(1'({$random(s)}));
        if (80 >= k0 && 80 < k1) model.eu.addr <= type(model.eu.addr)'(16'({$random(s)}));
        if (81 >= k0 && 81 < k1) model.eu.aq_b <= type(model.eu.aq_b)'(16'({$random(s)}));
        if (82 >= k0 && 82 < k1) model.eu.bac <= type(model.eu.bac)'(1'({$random(s)}));
        if (83 >= k0 && 83 < k1) model.eu.bl <= type(model.eu.bl)'(8'({$random(s)}));
        if (84 >= k0 && 84 < k1) model.eu.bor <= type(model.eu.bor)'(8'({$random(s)}));
        if (85 >= k0 && 85 < k1) model.eu.bs7 <= type(model.eu.bs7)'(1'({$random(s)}));
        if (86 >= k0 && 86 < k1) model.eu.dm_last <= type(model.eu.dm_last)'(1'({$random(s)}));
        if (87 >= k0 && 87 < k1) model.eu.ds0 <= type(model.eu.ds0)'(16'({$random(s)}));
        if (88 >= k0 && 88 < k1) model.eu.ds1 <= type(model.eu.ds1)'(16'({$random(s)}));
        if (89 >= k0 && 89 < k1) model.eu.dtrap <= type(model.eu.dtrap)'(1'({$random(s)}));
        if (90 >= k0 && 90 < k1) model.eu.dv <= type(model.eu.dv)'(75'({$random(s), $random(s), $random(s)}));
        if (91 >= k0 && 91 < k1) model.eu.ea_ss <= type(model.eu.ea_ss)'(1'({$random(s)}));
        if (92 >= k0 && 92 < k1) model.eu.f1 <= type(model.eu.f1)'(1'({$random(s)}));
        if (93 >= k0 && 93 < k1) model.eu.fw_a <= type(model.eu.fw_a)'(7'({$random(s)}));
        if (94 >= k0 && 94 < k1) model.eu.fw_be <= type(model.eu.fw_be)'(2'({$random(s)}));
        if (95 >= k0 && 95 < k1) model.eu.fw_d <= type(model.eu.fw_d)'(16'({$random(s)}));
        if (96 >= k0 && 96 < k1) model.eu.la_b <= type(model.eu.la_b)'(2'({$random(s)}));
        if (97 >= k0 && 97 < k1) model.eu.la_e <= type(model.eu.la_e)'(2'({$random(s)}));
        if (98 >= k0 && 98 < k1) model.eu.lb_b <= type(model.eu.lb_b)'(2'({$random(s)}));
        if (99 >= k0 && 99 < k1) model.eu.lb_e <= type(model.eu.lb_e)'(2'({$random(s)}));
        if (100 >= k0 && 100 < k1) model.eu.mf_b <= type(model.eu.mf_b)'(32'({$random(s)}));
        if (101 >= k0 && 101 < k1) model.eu.mfn_b <= type(model.eu.mfn_b)'(16'({$random(s)}));
        if (102 >= k0 && 102 < k1) model.eu.ms_eq <= type(model.eu.ms_eq)'(1'({$random(s)}));
        if (103 >= k0 && 103 < k1) model.eu.mul <= type(model.eu.mul)'(51'({$random(s), $random(s)}));
        if (104 >= k0 && 104 < k1) model.eu.opr <= type(model.eu.opr)'(16'({$random(s)}));
        if (105 >= k0 && 105 < k1) model.eu.oprw <= type(model.eu.oprw)'(16'({$random(s)}));
        if (106 >= k0 && 106 < k1) model.eu.pfx_c <= type(model.eu.pfx_c)'(1'({$random(s)}));
        if (107 >= k0 && 107 < k1) model.eu.pfx_s <= type(model.eu.pfx_s)'(2'({$random(s)}));
        if (108 >= k0 && 108 < k1) model.eu.pfx_v <= type(model.eu.pfx_v)'(1'({$random(s)}));
        if (109 >= k0 && 109 < k1) model.eu.pist <= type(model.eu.pist)'(2'({$random(s)}));
        if (110 >= k0 && 110 < k1) model.eu.pist_v <= type(model.eu.pist_v)'(1'({$random(s)}));
        if (111 >= k0 && 111 < k1) model.eu.plo <= type(model.eu.plo)'(8'({$random(s)}));
        if (112 >= k0 && 112 < k1) model.eu.ps <= type(model.eu.ps)'(16'({$random(s)}));
        if (113 >= k0 && 113 < k1) model.eu.rae_q <= type(model.eu.rae_q)'(7'({$random(s)}));
        if (114 >= k0 && 114 < k1) model.eu.ramen_a <= type(model.eu.ramen_a)'(1'({$random(s)}));
        if (115 >= k0 && 115 < k1) model.eu.rbe_q <= type(model.eu.rbe_q)'(7'({$random(s)}));
        if (116 >= k0 && 116 < k1) model.eu.rq_addr <= type(model.eu.rq_addr)'(20'({$random(s)}));
        if (117 >= k0 && 117 < k1) model.eu.rq_d <= type(model.eu.rq_d)'(16'({$random(s)}));
        if (118 >= k0 && 118 < k1) model.eu.scy <= type(model.eu.scy)'(1'({$random(s)}));
        if (119 >= k0 && 119 < k1) model.eu.segv_b <= type(model.eu.segv_b)'(16'({$random(s)}));
        if (120 >= k0 && 120 < k1) model.eu.sigma <= type(model.eu.sigma)'(16'({$random(s)}));
        if (121 >= k0 && 121 < k1) model.eu.sist <= type(model.eu.sist)'(16'({$random(s)}));
        if (122 >= k0 && 122 < k1) model.eu.ss <= type(model.eu.ss)'(16'({$random(s)}));
        if (123 >= k0 && 123 < k1) model.eu.stepk <= type(model.eu.stepk)'(16'({$random(s)}));
        if (124 >= k0 && 124 < k1) model.eu.sz <= type(model.eu.sz)'(1'({$random(s)}));
        if (125 >= k0 && 125 < k1) model.eu.tb <= type(model.eu.tb)'(16'({$random(s)}));
        if (126 >= k0 && 126 < k1) model.eu.tc <= type(model.eu.tc)'(16'({$random(s)}));
        if (127 >= k0 && 127 < k1) model.eu.weff <= type(model.eu.weff)'(1'({$random(s)}));
        if (128 >= k0 && 128 < k1) model.eu.x_b <= type(model.eu.x_b)'(16'({$random(s)}));
        if (129 >= k0 && 129 < k1) model.eu.y_b <= type(model.eu.y_b)'(16'({$random(s)}));
        if (130 >= k0 && 130 < k1) model.intc.int_q2 <= type(model.intc.int_q2)'(1'({$random(s)}));
        if (131 >= k0 && 131 < k1) model.intc.isp_l <= type(model.intc.isp_l)'(4'({$random(s)}));
        if (132 >= k0 && 132 < k1) for (int j = 0; j < 6; j++) model.intc.k1[j] <= type(model.intc.k1[j])'(13'({$random(s)}));
        if (133 >= k0 && 133 < k1) for (int j = 0; j < 3; j++) model.intc.k2[j] <= type(model.intc.k2[j])'(13'({$random(s)}));
        if (134 >= k0 && 134 < k1) for (int j = 0; j < 2; j++) model.intc.k3[j] <= type(model.intc.k3[j])'(13'({$random(s)}));
        if (135 >= k0 && 135 < k1) model.intc.lq <= type(model.intc.lq)'(8'({$random(s)}));
        if (136 >= k0 && 136 < k1) model.intc.lvh <= type(model.intc.lvh)'(3'({$random(s)}));
        if (137 >= k0 && 137 < k1) model.intc.ms_i <= type(model.intc.ms_i)'(4'({$random(s)}));
        if (138 >= k0 && 138 < k1) model.intc.ms_v <= type(model.intc.ms_v)'(1'({$random(s)}));
        if (139 >= k0 && 139 < k1) model.intc.nmi_h <= type(model.intc.nmi_h)'(1'({$random(s)}));
        if (140 >= k0 && 140 < k1) model.intc.sel_bs <= type(model.intc.sel_bs)'(1'({$random(s)}));
        if (141 >= k0 && 141 < k1) model.intc.sel_i <= type(model.intc.sel_i)'(4'({$random(s)}));
        if (142 >= k0 && 142 < k1) model.intc.sel_v <= type(model.intc.sel_v)'(1'({$random(s)}));
        if (143 >= k0 && 143 < k1) model.loader.d1r <= type(model.loader.d1r)'(39'({$random(s), $random(s)}));
        if (144 >= k0 && 144 < k1) model.loader.dec1_b <= type(model.loader.dec1_b)'(39'({$random(s), $random(s)}));
        if (145 >= k0 && 145 < k1) model.loader.df <= type(model.loader.df)'(32'({$random(s)}));
        if (146 >= k0 && 146 < k1) model.loader.dfl <= type(model.loader.dfl)'(3'({$random(s)}));
        if (147 >= k0 && 147 < k1) model.loader.dh <= type(model.loader.dh)'(8'({$random(s)}));
        if (148 >= k0 && 148 < k1) model.loader.disp_b <= type(model.loader.disp_b)'(1'({$random(s)}));
        if (149 >= k0 && 149 < k1) model.loader.dispm_b <= type(model.loader.dispm_b)'(1'({$random(s)}));
        if (150 >= k0 && 150 < k1) model.loader.dl <= type(model.loader.dl)'(8'({$random(s)}));
        if (151 >= k0 && 151 < k1) model.loader.dmw_b <= type(model.loader.dmw_b)'(1'({$random(s)}));
        if (152 >= k0 && 152 < k1) model.loader.ds <= type(model.loader.ds)'(39'({$random(s), $random(s)}));
        if (153 >= k0 && 153 < k1) model.loader.dsp_q <= type(model.loader.dsp_q)'(1'({$random(s)}));
        if (154 >= k0 && 154 < k1) model.loader.e2_b <= type(model.loader.e2_b)'(1'({$random(s)}));
        if (155 >= k0 && 155 < k1) model.loader.epfx_b <= type(model.loader.epfx_b)'(1'({$random(s)}));
        if (156 >= k0 && 156 < k1) model.loader.epop_b <= type(model.loader.epop_b)'(1'({$random(s)}));
        if (157 >= k0 && 157 < k1) model.loader.erep_b <= type(model.loader.erep_b)'(1'({$random(s)}));
        if (158 >= k0 && 158 < k1) model.loader.ew <= type(model.loader.ew)'(1'({$random(s)}));
        if (159 >= k0 && 159 < k1) model.loader.ex_lb <= type(model.loader.ex_lb)'(1'({$random(s)}));
        if (160 >= k0 && 160 < k1) model.loader.flush_b <= type(model.loader.flush_b)'(1'({$random(s)}));
        if (161 >= k0 && 161 < k1) model.loader.fmt <= type(model.loader.fmt)'(39'({$random(s), $random(s)}));
        if (162 >= k0 && 162 < k1) model.loader.hp <= type(model.loader.hp)'(1'({$random(s)}));
        if (163 >= k0 && 163 < k1) model.loader.hp_b <= type(model.loader.hp_b)'(1'({$random(s)}));
        if (164 >= k0 && 164 < k1) model.loader.hrel_b <= type(model.loader.hrel_b)'(1'({$random(s)}));
        if (165 >= k0 && 165 < k1) model.loader.hw_b <= type(model.loader.hw_b)'(1'({$random(s)}));
        if (166 >= k0 && 166 < k1) model.loader.ih <= type(model.loader.ih)'(8'({$random(s)}));
        if (167 >= k0 && 167 < k1) model.loader.il <= type(model.loader.il)'(8'({$random(s)}));
        if (168 >= k0 && 168 < k1) model.loader.imo <= type(model.loader.imo)'(6'({$random(s)}));
        if (169 >= k0 && 169 < k1) model.loader.ims <= type(model.loader.ims)'(6'({$random(s)}));
        if (170 >= k0 && 170 < k1) model.loader.ins_ip <= type(model.loader.ins_ip)'(16'({$random(s)}));
        if (171 >= k0 && 171 < k1) model.loader.lc <= type(model.loader.lc)'(3'({$random(s)}));
        if (172 >= k0 && 172 < k1) model.loader.lr0 <= type(model.loader.lr0)'(6'({$random(s)}));
        if (173 >= k0 && 173 < k1) model.loader.lr1 <= type(model.loader.lr1)'(6'({$random(s)}));
        if (174 >= k0 && 174 < k1) model.loader.lrx <= type(model.loader.lrx)'(6'({$random(s)}));
        if (175 >= k0 && 175 < k1) model.loader.mmr_b <= type(model.loader.mmr_b)'(1'({$random(s)}));
        if (176 >= k0 && 176 < k1) model.loader.modrm <= type(model.loader.modrm)'(8'({$random(s)}));
        if (177 >= k0 && 177 < k1) model.loader.mp <= type(model.loader.mp)'(8'({$random(s)}));
        if (178 >= k0 && 178 < k1) model.loader.mpm <= type(model.loader.mpm)'(1'({$random(s)}));
        if (179 >= k0 && 179 < k1) model.loader.mpop_b <= type(model.loader.mpop_b)'(1'({$random(s)}));
        if (180 >= k0 && 180 < k1) model.loader.mra <= type(model.loader.mra)'(1'({$random(s)}));
        if (181 >= k0 && 181 < k1) model.loader.need <= type(model.loader.need)'(3'({$random(s)}));
        if (182 >= k0 && 182 < k1) model.loader.need_b <= type(model.loader.need_b)'(3'({$random(s)}));
        if (183 >= k0 && 183 < k1) model.loader.op <= type(model.loader.op)'(8'({$random(s)}));
        if (184 >= k0 && 184 < k1) model.loader.op3 <= type(model.loader.op3)'(3'({$random(s)}));
        if (185 >= k0 && 185 < k1) model.loader.op3m_b <= type(model.loader.op3m_b)'(3'({$random(s)}));
        if (186 >= k0 && 186 < k1) model.loader.opc <= type(model.loader.opc)'(8'({$random(s)}));
        if (187 >= k0 && 187 < k1) model.loader.opop_b <= type(model.loader.opop_b)'(1'({$random(s)}));
        if (188 >= k0 && 188 < k1) model.loader.pop_b <= type(model.loader.pop_b)'(3'({$random(s)}));
        if (189 >= k0 && 189 < k1) model.loader.rdm <= type(model.loader.rdm)'(2'({$random(s)}));
        if (190 >= k0 && 190 < k1) model.loader.rls_b <= type(model.loader.rls_b)'(3'({$random(s)}));
        if (191 >= k0 && 191 < k1) model.loader.ro_b <= type(model.loader.ro_b)'(1'({$random(s)}));
        if (192 >= k0 && 192 < k1) model.loader.rp <= type(model.loader.rp)'(3'({$random(s)}));
        if (193 >= k0 && 193 < k1) model.loader.rpop_b <= type(model.loader.rpop_b)'(1'({$random(s)}));
        if (194 >= k0 && 194 < k1) model.loader.s_b <= type(model.loader.s_b)'(8'({$random(s)}));
        if (195 >= k0 && 195 < k1) model.loader.s_ip <= type(model.loader.s_ip)'(16'({$random(s)}));
        if (196 >= k0 && 196 < k1) model.loader.s_v <= type(model.loader.s_v)'(1'({$random(s)}));
        if (197 >= k0 && 197 < k1) model.loader.sb0_b <= type(model.loader.sb0_b)'(8'({$random(s)}));
        if (198 >= k0 && 198 < k1) model.loader.sload_b <= type(model.loader.sload_b)'(1'({$random(s)}));
        if (199 >= k0 && 199 < k1) model.loader.sx0_b <= type(model.loader.sx0_b)'(8'({$random(s)}));
        if (200 >= k0 && 200 < k1) model.loader.sx1_b <= type(model.loader.sx1_b)'(8'({$random(s)}));
        if (201 >= k0 && 201 < k1) model.loader.tg_hi <= type(model.loader.tg_hi)'(6'({$random(s)}));
        if (202 >= k0 && 202 < k1) model.loader.tg_lo <= type(model.loader.tg_lo)'(6'({$random(s)}));
        if (203 >= k0 && 203 < k1) model.loader.zc <= type(model.loader.zc)'(8'({$random(s)}));
        if (204 >= k0 && 204 < k1) model.queue.cnt <= type(model.queue.cnt)'(3'({$random(s)}));
        if (205 >= k0 && 205 < k1) model.queue.faddr_r <= type(model.queue.faddr_r)'(16'({$random(s)}));
        if (206 >= k0 && 206 < k1) model.queue.flush_r <= type(model.queue.flush_r)'(1'({$random(s)}));
        if (207 >= k0 && 207 < k1) model.queue.flw <= type(model.queue.flw)'(3'({$random(s)}));
        if (208 >= k0 && 208 < k1) model.queue.fps <= type(model.queue.fps)'(20'({$random(s)}));
        if (209 >= k0 && 209 < k1) model.queue.go_r <= type(model.queue.go_r)'(1'({$random(s)}));
        if (210 >= k0 && 210 < k1) model.queue.hip <= type(model.queue.hip)'(16'({$random(s)}));
        if (211 >= k0 && 211 < k1) model.queue.k4a <= type(model.queue.k4a)'(5'({$random(s)}));
        if (212 >= k0 && 212 < k1) model.queue.k4n <= type(model.queue.k4n)'(5'({$random(s)}));
        if (213 >= k0 && 213 < k1) model.queue.k5a <= type(model.queue.k5a)'(5'({$random(s)}));
        if (214 >= k0 && 214 < k1) model.queue.kfa <= type(model.queue.kfa)'(5'({$random(s)}));
        if (215 >= k0 && 215 < k1) model.queue.kfn <= type(model.queue.kfn)'(5'({$random(s)}));
        if (216 >= k0 && 216 < k1) model.queue.ob <= type(model.queue.ob)'(5'({$random(s)}));
        if (217 >= k0 && 217 < k1) model.queue.odd <= type(model.queue.odd)'(1'({$random(s)}));
        if (218 >= k0 && 218 < k1) model.queue.pfp <= type(model.queue.pfp)'(16'({$random(s)}));
        if (219 >= k0 && 219 < k1) for (int j = 0; j < 7; j++) model.queue.q[j] <= type(model.queue.q[j])'(8'({$random(s)}));
        if (220 >= k0 && 220 < k1) for (int j = 0; j < 7; j++) model.queue.q_t[j] <= type(model.queue.q_t[j])'(6'({$random(s)}));
        if (221 >= k0 && 221 < k1) model.queue.rd_r <= type(model.queue.rd_r)'(3'({$random(s)}));
        if (222 >= k0 && 222 < k1) model.queue.rls_r <= type(model.queue.rls_r)'(3'({$random(s)}));
        if (223 >= k0 && 223 < k1) model.queue.tq0 <= type(model.queue.tq0)'(8'({$random(s)}));
        if (224 >= k0 && 224 < k1) model.queue.tq1 <= type(model.queue.tq1)'(8'({$random(s)}));
        if (225 >= k0 && 225 < k1) model.refresh.r <= type(model.refresh.r)'(24'({$random(s)}));
        if (226 >= k0 && 226 < k1) for (int j = 0; j < 128; j++) model.regram.be[j] <= type(model.regram.be[j])'(8'({$random(s)}));
        if (227 >= k0 && 227 < k1) for (int j = 0; j < 128; j++) model.regram.bo[j] <= type(model.regram.bo[j])'(8'({$random(s)}));
        if (228 >= k0 && 228 < k1) for (int j = 0; j < 128; j++) model.regram.ce[j] <= type(model.regram.ce[j])'(8'({$random(s)}));
        if (229 >= k0 && 229 < k1) for (int j = 0; j < 128; j++) model.regram.co[j] <= type(model.regram.co[j])'(8'({$random(s)}));
        if (230 >= k0 && 230 < k1) model.regram.ra_d <= type(model.regram.ra_d)'(16'({$random(s)}));
        if (231 >= k0 && 231 < k1) model.regram.rb_d <= type(model.regram.rb_d)'(16'({$random(s)}));
        if (232 >= k0 && 232 < k1) model.regram.rc_d <= type(model.regram.rc_d)'(16'({$random(s)}));
        if (233 >= k0 && 233 < k1) model.sfr.dma.rq_r <= type(model.sfr.dma.rq_r)'(2'({$random(s)}));
        if (234 >= k0 && 234 < k1) model.sfr.dma.rq_s <= type(model.sfr.dma.rq_s)'(2'({$random(s)}));
        if (235 >= k0 && 235 < k1) model.sfr.int_on <= type(model.sfr.int_on)'(1'({$random(s)}));
        if (236 >= k0 && 236 < k1) model.sfr.ip_b <= type(model.sfr.ip_b)'(1'({$random(s)}));
        if (237 >= k0 && 237 < k1) model.sfr.op0l <= type(model.sfr.op0l)'(8'({$random(s)}));
        if (238 >= k0 && 238 < k1) model.sfr.op1l <= type(model.sfr.op1l)'(8'({$random(s)}));
        if (239 >= k0 && 239 < k1) model.sfr.op2l <= type(model.sfr.op2l)'(8'({$random(s)}));
        if (240 >= k0 && 240 < k1) model.sfr.opm0 <= type(model.sfr.opm0)'(8'({$random(s)}));
        if (241 >= k0 && 241 < k1) model.sfr.opm1 <= type(model.sfr.opm1)'(8'({$random(s)}));
        if (242 >= k0 && 242 < k1) model.sfr.opm2 <= type(model.sfr.opm2)'(8'({$random(s)}));
        if (243 >= k0 && 243 < k1) model.sfr.opmc0 <= type(model.sfr.opmc0)'(8'({$random(s)}));
        if (244 >= k0 && 244 < k1) model.sfr.opmc1 <= type(model.sfr.opmc1)'(8'({$random(s)}));
        if (245 >= k0 && 245 < k1) model.sfr.opmc2 <= type(model.sfr.opmc2)'(8'({$random(s)}));
        if (246 >= k0 && 246 < k1) model.sfr.p0_oe <= type(model.sfr.p0_oe)'(8'({$random(s)}));
        if (247 >= k0 && 247 < k1) model.sfr.p1_oe <= type(model.sfr.p1_oe)'(8'({$random(s)}));
        if (248 >= k0 && 248 < k1) model.sfr.p2_oe <= type(model.sfr.p2_oe)'(8'({$random(s)}));
        if (249 >= k0 && 249 < k1) model.sfr.pfs <= type(model.sfr.pfs)'(8'({$random(s)}));
        if (250 >= k0 && 250 < k1) model.sfr.pin_r <= type(model.sfr.pin_r)'(26'({$random(s)}));
        if (251 >= k0 && 251 < k1) model.sfr.pin_s <= type(model.sfr.pin_s)'(26'({$random(s)}));
        if (252 >= k0 && 252 < k1) model.sfr.poll_p14 <= type(model.sfr.poll_p14)'(1'({$random(s)}));
        if (253 >= k0 && 253 < k1) model.sfr.rd_data <= type(model.sfr.rd_data)'(16'({$random(s)}));
        if (254 >= k0 && 254 < k1) model.sfr.rsck0_oe <= type(model.sfr.rsck0_oe)'(1'({$random(s)}));
        if (255 >= k0 && 255 < k1) model.sfr.ser0.ct_s <= type(model.sfr.ser0.ct_s)'(2'({$random(s)}));
        if (256 >= k0 && 256 < k1) model.sfr.ser0.per <= type(model.sfr.ser0.per)'(18'({$random(s)}));
        if (257 >= k0 && 257 < k1) model.sfr.ser0.rx_s <= type(model.sfr.ser0.rx_s)'(2'({$random(s)}));
        if (258 >= k0 && 258 < k1) model.sfr.ser1.ct_s <= type(model.sfr.ser1.ct_s)'(2'({$random(s)}));
        if (259 >= k0 && 259 < k1) model.sfr.ser1.per <= type(model.sfr.ser1.per)'(18'({$random(s)}));
        if (260 >= k0 && 260 < k1) model.sfr.ser1.rx_s <= type(model.sfr.ser1.rx_s)'(2'({$random(s)}));
        if (261 >= k0 && 261 < k1) model.sfr.tp_b <= type(model.sfr.tp_b)'(1'({$random(s)}));
        if (262 >= k0 && 262 < k1) model.sfr.wo_b <= type(model.sfr.wo_b)'(8'({$random(s)}));
        if (263 >= k0 && 263 < k1) model.sfr.ww_b <= type(model.sfr.ww_b)'(1'({$random(s)}));
        if (264 >= k0 && 264 < k1) model.state_n <= type(model.state_n)'(6'({$random(s)}));
        if (265 >= k0 && 265 < k1) model.useq.cnt <= type(model.useq.cnt)'(9'({$random(s)}));
        if (266 >= k0 && 266 < k1) model.useq.d1_b <= type(model.useq.d1_b)'(12'({$random(s)}));
        if (267 >= k0 && 267 < k1) model.useq.dc_b <= type(model.useq.dc_b)'(1'({$random(s)}));
        if (268 >= k0 && 268 < k1) model.useq.dr_b <= type(model.useq.dr_b)'(12'({$random(s)}));
        if (269 >= k0 && 269 < k1) model.useq.ecc_b <= type(model.useq.ecc_b)'(1'({$random(s)}));
        if (270 >= k0 && 270 < k1) model.useq.ech_b <= type(model.useq.ech_b)'(12'({$random(s)}));
        if (271 >= k0 && 271 < k1) model.useq.ecr_b <= type(model.useq.ecr_b)'(1'({$random(s)}));
        if (272 >= k0 && 272 < k1) model.useq.ex_b <= type(model.useq.ex_b)'(1'({$random(s)}));
        if (273 >= k0 && 273 < k1) model.useq.ig_b <= type(model.useq.ig_b)'(1'({$random(s)}));
        if (274 >= k0 && 274 < k1) model.useq.il_b <= type(model.useq.il_b)'(8'({$random(s)}));
        if (275 >= k0 && 275 < k1) model.useq.len_b <= type(model.useq.len_b)'(3'({$random(s)}));
        if (276 >= k0 && 276 < k1) model.useq.retr <= type(model.useq.retr)'(12'({$random(s)}));
        if (277 >= k0 && 277 < k1) model.useq.sg_b <= type(model.useq.sg_b)'(1'({$random(s)}));
        if (278 >= k0 && 278 < k1) model.useq.sp_b <= type(model.useq.sp_b)'(1'({$random(s)}));
        if (279 >= k0 && 279 < k1) model.useq.w_b <= type(model.useq.w_b)'(1'({$random(s)}));
        if (280 >= k0 && 280 < k1) model.useq.wk_b <= type(model.useq.wk_b)'(1'({$random(s)}));
        if (281 >= k0 && 281 < k1) model.sfr.st[2][6:0] <= 7'({$random(s)});
        if (282 >= k0 && 282 < k1) model.sfr.st[3][7:0] <= 8'({$random(s)});
        if (283 >= k0 && 283 < k1) model.sfr.st[4][7:0] <= 8'({$random(s)});
        if (284 >= k0 && 284 < k1) model.sfr.st[5][7:0] <= 8'({$random(s)});
        if (285 >= k0 && 285 < k1) model.sfr.st[6][7:0] <= 8'({$random(s)});
        if (286 >= k0 && 286 < k1) model.sfr.st[7][7:0] <= 8'({$random(s)});
        if (287 >= k0 && 287 < k1) model.sfr.st[8][3:0] <= 4'({$random(s)});
        if (288 >= k0 && 288 < k1) model.sfr.st[9][3:0] <= 4'({$random(s)});
        if (289 >= k0 && 289 < k1) model.sfr.st[10][2:0] <= 3'({$random(s)});
        if (290 >= k0 && 290 < k1) model.sfr.st[11][7:0] <= 8'({$random(s)});
        if (291 >= k0 && 291 < k1) model.sfr.st[12][7:0] <= 8'({$random(s)});
        if (292 >= k0 && 292 < k1) model.sfr.st[13][7:0] <= 8'({$random(s)});
        if (293 >= k0 && 293 < k1) model.sfr.st[14][7:0] <= 8'({$random(s)});
        if (294 >= k0 && 294 < k1) model.sfr.st[15][7:0] <= 8'({$random(s)});
        if (295 >= k0 && 295 < k1) model.sfr.st[18][0:0] <= 1'({$random(s)});
        if (296 >= k0 && 296 < k1) model.sfr.st[18][3:3] <= 1'({$random(s)});
        if (297 >= k0 && 297 < k1) model.sfr.st[19][7:0] <= 8'({$random(s)});
        if (298 >= k0 && 298 < k1) model.sfr.st[20][7:0] <= 8'({$random(s)});
        if (299 >= k0 && 299 < k1) model.sfr.st[21][7:0] <= 8'({$random(s)});
        if (300 >= k0 && 300 < k1) model.sfr.st[22][7:0] <= 8'({$random(s)});
        if (301 >= k0 && 301 < k1) model.sfr.st[23][7:0] <= 8'({$random(s)});
        if (302 >= k0 && 302 < k1) model.sfr.st[24][7:0] <= 8'({$random(s)});
        if (303 >= k0 && 303 < k1) model.sfr.st[25][7:0] <= 8'({$random(s)});
        if (304 >= k0 && 304 < k1) model.sfr.st[26][7:0] <= 8'({$random(s)});
        if (305 >= k0 && 305 < k1) model.sfr.st[27][7:0] <= 8'({$random(s)});
        if (306 >= k0 && 306 < k1) model.sfr.st[28][7:0] <= 8'({$random(s)});
        if (307 >= k0 && 307 < k1) model.sfr.st[29][7:0] <= 8'({$random(s)});
        if (308 >= k0 && 308 < k1) model.sfr.st[30][7:0] <= 8'({$random(s)});
        if (309 >= k0 && 309 < k1) model.sfr.st[31][7:0] <= 8'({$random(s)});
        if (310 >= k0 && 310 < k1) model.sfr.st[32][7:0] <= 8'({$random(s)});
        if (311 >= k0 && 311 < k1) model.sfr.st[33][7:0] <= 8'({$random(s)});
        if (312 >= k0 && 312 < k1) model.sfr.st[34][7:0] <= 8'({$random(s)});
        if (313 >= k0 && 313 < k1) model.sfr.st[35][7:0] <= 8'({$random(s)});
        if (314 >= k0 && 314 < k1) model.sfr.st[36][7:0] <= 8'({$random(s)});
        if (315 >= k0 && 315 < k1) model.sfr.st[37][7:0] <= 8'({$random(s)});
        if (316 >= k0 && 316 < k1) model.sfr.st[38][7:0] <= 8'({$random(s)});
        if (317 >= k0 && 317 < k1) model.sfr.st[39][7:0] <= 8'({$random(s)});
        if (318 >= k0 && 318 < k1) model.sfr.st[40][7:0] <= 8'({$random(s)});
        if (319 >= k0 && 319 < k1) model.sfr.st[41][7:0] <= 8'({$random(s)});
        if (320 >= k0 && 320 < k1) model.sfr.st[42][7:0] <= 8'({$random(s)});
        if (321 >= k0 && 321 < k1) model.sfr.st[43][7:0] <= 8'({$random(s)});
        if (322 >= k0 && 322 < k1) model.sfr.st[44][7:0] <= 8'({$random(s)});
        if (323 >= k0 && 323 < k1) model.sfr.st[45][7:0] <= 8'({$random(s)});
        if (324 >= k0 && 324 < k1) model.sfr.st[46][7:0] <= 8'({$random(s)});
        if (325 >= k0 && 325 < k1) model.sfr.st[47][7:0] <= 8'({$random(s)});
        if (326 >= k0 && 326 < k1) model.sfr.st[48][7:0] <= 8'({$random(s)});
        if (327 >= k0 && 327 < k1) model.sfr.st[49][7:0] <= 8'({$random(s)});
        if (328 >= k0 && 328 < k1) model.sfr.st[50][7:0] <= 8'({$random(s)});
        if (329 >= k0 && 329 < k1) model.sfr.st[51][7:0] <= 8'({$random(s)});
        if (330 >= k0 && 330 < k1) model.sfr.st[52][7:0] <= 8'({$random(s)});
        if (331 >= k0 && 331 < k1) model.sfr.st[53][7:0] <= 8'({$random(s)});
        if (332 >= k0 && 332 < k1) model.sfr.st[54][7:0] <= 8'({$random(s)});
        if (333 >= k0 && 333 < k1) model.sfr.st[55][7:0] <= 8'({$random(s)});
        if (334 >= k0 && 334 < k1) model.sfr.st[56][7:0] <= 8'({$random(s)});
        if (335 >= k0 && 335 < k1) model.sfr.st[57][7:0] <= 8'({$random(s)});
        if (336 >= k0 && 336 < k1) model.sfr.st[58][7:0] <= 8'({$random(s)});
        if (337 >= k0 && 337 < k1) model.sfr.st[59][7:4] <= 4'({$random(s)});
        if (338 >= k0 && 338 < k1) model.sfr.st[60][7:0] <= 8'({$random(s)});
        if (339 >= k0 && 339 < k1) model.sfr.st[61][7:0] <= 8'({$random(s)});
        if (340 >= k0 && 340 < k1) model.sfr.st[62][7:0] <= 8'({$random(s)});
        if (341 >= k0 && 341 < k1) model.sfr.st[63][7:0] <= 8'({$random(s)});
        if (342 >= k0 && 342 < k1) model.sfr.st[64][1:1] <= 1'({$random(s)});
        if (343 >= k0 && 343 < k1) model.sfr.st[64][3:3] <= 1'({$random(s)});
        if (344 >= k0 && 344 < k1) model.sfr.st[64][5:5] <= 1'({$random(s)});
        if (345 >= k0 && 345 < k1) model.sfr.st[64][7:7] <= 1'({$random(s)});
        if (346 >= k0 && 346 < k1) model.sfr.st[65][7:0] <= 8'({$random(s)});
        if (347 >= k0 && 347 < k1) model.sfr.st[66][7:0] <= 8'({$random(s)});
        if (348 >= k0 && 348 < k1) model.sfr.st[67][7:0] <= 8'({$random(s)});
        if (349 >= k0 && 349 < k1) model.sfr.st[68][3:3] <= 1'({$random(s)});
        if (350 >= k0 && 350 < k1) model.sfr.st[69][3:3] <= 1'({$random(s)});
        if (351 >= k0 && 351 < k1) model.sfr.st[70][3:3] <= 1'({$random(s)});
        if (352 >= k0 && 352 < k1) model.sfr.st[71][7:0] <= 8'({$random(s)});
        if (353 >= k0 && 353 < k1) model.sfr.st[72][7:0] <= 8'({$random(s)});
        if (354 >= k0 && 354 < k1) model.sfr.st[73][7:0] <= 8'({$random(s)});
        if (355 >= k0 && 355 < k1) model.sfr.st[74][7:0] <= 8'({$random(s)});
        if (356 >= k0 && 356 < k1) model.sfr.st[75][7:0] <= 8'({$random(s)});
        if (357 >= k0 && 357 < k1) model.sfr.st[76][3:3] <= 1'({$random(s)});
        if (358 >= k0 && 358 < k1) model.sfr.st[76][7:7] <= 1'({$random(s)});
        if (359 >= k0 && 359 < k1) model.sfr.st[77][3:0] <= 4'({$random(s)});
        if (360 >= k0 && 360 < k1) model.sfr.st[77][7:7] <= 1'({$random(s)});
        if (361 >= k0 && 361 < k1) model.sfr.st[78][3:0] <= 4'({$random(s)});
        if (362 >= k0 && 362 < k1) model.sfr.st[78][7:7] <= 1'({$random(s)});
        if (363 >= k0 && 363 < k1) model.sfr.st[79][7:0] <= 8'({$random(s)});
        if (364 >= k0 && 364 < k1) model.sfr.st[80][7:0] <= 8'({$random(s)});
        if (365 >= k0 && 365 < k1) model.sfr.st[81][7:0] <= 8'({$random(s)});
        if (366 >= k0 && 366 < k1) model.sfr.st[82][7:0] <= 8'({$random(s)});
        if (367 >= k0 && 367 < k1) model.sfr.st[83][7:0] <= 8'({$random(s)});
        if (368 >= k0 && 368 < k1) model.sfr.st[84][7:0] <= 8'({$random(s)});
        if (369 >= k0 && 369 < k1) model.sfr.st[85][7:0] <= 8'({$random(s)});
        if (370 >= k0 && 370 < k1) model.sfr.st[86][7:0] <= 8'({$random(s)});
        if (371 >= k0 && 371 < k1) model.sfr.st[87][7:0] <= 8'({$random(s)});
        if (372 >= k0 && 372 < k1) model.sfr.st[88][7:0] <= 8'({$random(s)});
        if (373 >= k0 && 373 < k1) model.sfr.st[89][7:0] <= 8'({$random(s)});
        if (374 >= k0 && 374 < k1) model.sfr.st[90][7:0] <= 8'({$random(s)});
        if (375 >= k0 && 375 < k1) model.sfr.st[91][7:0] <= 8'({$random(s)});
        if (376 >= k0 && 376 < k1) model.sfr.st[92][7:0] <= 8'({$random(s)});
        if (377 >= k0 && 377 < k1) model.sfr.st[93][7:0] <= 8'({$random(s)});
        if (378 >= k0 && 378 < k1) model.sfr.st[94][7:0] <= 8'({$random(s)});
        if (379 >= k0 && 379 < k1) model.sfr.st[95][7:0] <= 8'({$random(s)});
        if (380 >= k0 && 380 < k1) model.sfr.st[96][7:0] <= 8'({$random(s)});
        if (381 >= k0 && 381 < k1) model.sfr.st[97][7:0] <= 8'({$random(s)});
        if (382 >= k0 && 382 < k1) model.sfr.st[98][7:0] <= 8'({$random(s)});
        if (383 >= k0 && 383 < k1) model.sfr.st[99][7:0] <= 8'({$random(s)});
        if (384 >= k0 && 384 < k1) model.sfr.st[100][7:0] <= 8'({$random(s)});
        if (385 >= k0 && 385 < k1) model.sfr.st[101][3:3] <= 1'({$random(s)});
        if (386 >= k0 && 386 < k1) model.sfr.st[102][3:3] <= 1'({$random(s)});
        if (387 >= k0 && 387 < k1) model.sfr.st[103][7:0] <= 8'({$random(s)});
        if (388 >= k0 && 388 < k1) model.sfr.st[104][1:1] <= 1'({$random(s)});
        if (389 >= k0 && 389 < k1) model.sfr.st[105][7:4] <= 4'({$random(s)});
        if (390 >= k0 && 390 < k1) model.sfr.st[107][7:0] <= 8'({$random(s)});
        if (391 >= k0 && 391 < k1) model.sfr.st[108][3:3] <= 1'({$random(s)});
        if (392 >= k0 && 392 < k1) model.sfr.st[108][5:5] <= 1'({$random(s)});
        if (393 >= k0 && 393 < k1) model.sfr.st[109][3:0] <= 4'({$random(s)});
        if (394 >= k0 && 394 < k1) model.sfr.st[110][3:1] <= 3'({$random(s)});
        if (395 >= k0 && 395 < k1) model.sfr.st[111][7:0] <= 8'({$random(s)});
        if (396 >= k0 && 396 < k1) model.sfr.st[112][7:0] <= 8'({$random(s)});
        if (397 >= k0 && 397 < k1) model.sfr.st[113][7:0] <= 8'({$random(s)});
        if (398 >= k0 && 398 < k1) model.sfr.st[114][7:0] <= 8'({$random(s)});
        if (399 >= k0 && 399 < k1) model.sfr.st[115][7:0] <= 8'({$random(s)});
        if (400 >= k0 && 400 < k1) model.sfr.st[116][7:0] <= 8'({$random(s)});
        if (401 >= k0 && 401 < k1) model.sfr.st[117][3:3] <= 1'({$random(s)});
        if (402 >= k0 && 402 < k1) model.sfr.st[118][3:3] <= 1'({$random(s)});
        if (403 >= k0 && 403 < k1) model.sfr.st[119][7:0] <= 8'({$random(s)});
        if (404 >= k0 && 404 < k1) model.sfr.st[120][1:1] <= 1'({$random(s)});
        if (405 >= k0 && 405 < k1) model.sfr.st[121][7:4] <= 4'({$random(s)});
        if (406 >= k0 && 406 < k1) model.sfr.st[123][7:0] <= 8'({$random(s)});
        if (407 >= k0 && 407 < k1) model.sfr.st[124][3:3] <= 1'({$random(s)});
        if (408 >= k0 && 408 < k1) model.sfr.st[124][5:5] <= 1'({$random(s)});
        if (409 >= k0 && 409 < k1) model.sfr.st[125][3:0] <= 4'({$random(s)});
        if (410 >= k0 && 410 < k1) model.sfr.st[126][3:1] <= 3'({$random(s)});
        if (411 >= k0 && 411 < k1) model.sfr.st[127][7:0] <= 8'({$random(s)});
        if (412 >= k0 && 412 < k1) model.sfr.st[128][7:0] <= 8'({$random(s)});
        if (413 >= k0 && 413 < k1) model.sfr.st[129][7:0] <= 8'({$random(s)});
        if (414 >= k0 && 414 < k1) model.sfr.st[130][7:0] <= 8'({$random(s)});
        if (415 >= k0 && 415 < k1) model.sfr.st[131][7:0] <= 8'({$random(s)});
        if (416 >= k0 && 416 < k1) model.sfr.st[132][7:0] <= 8'({$random(s)});
        if (417 >= k0 && 417 < k1) model.sfr.st[133][7:0] <= 8'({$random(s)});
        if (418 >= k0 && 418 < k1) model.sfr.st[134][7:0] <= 8'({$random(s)});
        if (419 >= k0 && 419 < k1) model.sfr.st[135][7:0] <= 8'({$random(s)});
        if (420 >= k0 && 420 < k1) model.sfr.st[136][7:0] <= 8'({$random(s)});
        if (421 >= k0 && 421 < k1) model.sfr.st[137][7:0] <= 8'({$random(s)});
        if (422 >= k0 && 422 < k1) model.sfr.st[138][7:0] <= 8'({$random(s)});
        if (423 >= k0 && 423 < k1) model.sfr.st[139][7:0] <= 8'({$random(s)});
        if (424 >= k0 && 424 < k1) model.sfr.st[140][7:0] <= 8'({$random(s)});
        if (425 >= k0 && 425 < k1) model.sfr.st[141][7:0] <= 8'({$random(s)});
        if (426 >= k0 && 426 < k1) model.sfr.st[142][7:0] <= 8'({$random(s)});
        if (427 >= k0 && 427 < k1) model.sfr.st[143][7:0] <= 8'({$random(s)});
        if (428 >= k0 && 428 < k1) model.sfr.st[144][7:0] <= 8'({$random(s)});
        if (429 >= k0 && 429 < k1) model.sfr.st[145][7:0] <= 8'({$random(s)});
        if (430 >= k0 && 430 < k1) model.sfr.st[146][7:0] <= 8'({$random(s)});
        if (431 >= k0 && 431 < k1) model.sfr.st[147][7:0] <= 8'({$random(s)});
        if (432 >= k0 && 432 < k1) model.sfr.st[148][3:3] <= 1'({$random(s)});
        if (433 >= k0 && 433 < k1) model.sfr.st[149][3:3] <= 1'({$random(s)});
        if (434 >= k0 && 434 < k1) model.sfr.st[150][3:3] <= 1'({$random(s)});
        if (435 >= k0 && 435 < k1) model.sfr.st[151][7:0] <= 8'({$random(s)});
        if (436 >= k0 && 436 < k1) model.sfr.st[152][7:0] <= 8'({$random(s)});
        if (437 >= k0 && 437 < k1) model.sfr.st[153][7:0] <= 8'({$random(s)});
        if (438 >= k0 && 438 < k1) model.sfr.st[154][7:0] <= 8'({$random(s)});
        if (439 >= k0 && 439 < k1) model.sfr.st[155][7:0] <= 8'({$random(s)});
        if (440 >= k0 && 440 < k1) model.sfr.st[156][3:3] <= 1'({$random(s)});
        if (441 >= k0 && 441 < k1) model.sfr.st[156][7:7] <= 1'({$random(s)});
        if (442 >= k0 && 442 < k1) model.sfr.st[157][3:0] <= 4'({$random(s)});
        if (443 >= k0 && 443 < k1) model.sfr.st[157][7:7] <= 1'({$random(s)});
        if (444 >= k0 && 444 < k1) model.sfr.st[158][3:0] <= 4'({$random(s)});
        if (445 >= k0 && 445 < k1) model.sfr.st[158][7:7] <= 1'({$random(s)});
        if (446 >= k0 && 446 < k1) model.sfr.st[159][7:0] <= 8'({$random(s)});
        if (447 >= k0 && 447 < k1) model.sfr.st[160][3:2] <= 2'({$random(s)});
        if (448 >= k0 && 448 < k1) model.sfr.st[160][7:6] <= 2'({$random(s)});
        if (449 >= k0 && 449 < k1) model.sfr.st[161][7:0] <= 8'({$random(s)});
        if (450 >= k0 && 450 < k1) model.sfr.st[162][3:2] <= 2'({$random(s)});
        if (451 >= k0 && 451 < k1) model.sfr.st[162][7:6] <= 2'({$random(s)});
        if (452 >= k0 && 452 < k1) model.sfr.st[163][7:0] <= 8'({$random(s)});
        if (453 >= k0 && 453 < k1) model.sfr.st[164][7:0] <= 8'({$random(s)});
        if (454 >= k0 && 454 < k1) model.sfr.st[165][7:0] <= 8'({$random(s)});
        if (455 >= k0 && 455 < k1) model.sfr.st[166][7:0] <= 8'({$random(s)});
        if (456 >= k0 && 456 < k1) model.sfr.st[167][7:0] <= 8'({$random(s)});
        if (457 >= k0 && 457 < k1) model.sfr.st[168][7:0] <= 8'({$random(s)});
        if (458 >= k0 && 458 < k1) model.sfr.st[169][7:0] <= 8'({$random(s)});
        if (459 >= k0 && 459 < k1) model.sfr.st[170][7:0] <= 8'({$random(s)});
        if (460 >= k0 && 460 < k1) model.sfr.st[171][7:0] <= 8'({$random(s)});
        if (461 >= k0 && 461 < k1) model.sfr.st[172][3:3] <= 1'({$random(s)});
        if (462 >= k0 && 462 < k1) model.sfr.st[172][5:5] <= 1'({$random(s)});
        if (463 >= k0 && 463 < k1) model.sfr.st[172][7:7] <= 1'({$random(s)});
        if (464 >= k0 && 464 < k1) model.sfr.st[173][3:0] <= 4'({$random(s)});
        if (465 >= k0 && 465 < k1) model.sfr.st[173][5:5] <= 1'({$random(s)});
        if (466 >= k0 && 466 < k1) model.sfr.st[173][7:7] <= 1'({$random(s)});
        if (467 >= k0 && 467 < k1) model.sfr.st[174][7:0] <= 8'({$random(s)});
        if (468 >= k0 && 468 < k1) model.sfr.st[175][7:0] <= 8'({$random(s)});
        if (469 >= k0 && 469 < k1) model.sfr.st[176][7:0] <= 8'({$random(s)});
        if (470 >= k0 && 470 < k1) model.sfr.st[177][7:0] <= 8'({$random(s)});
        if (471 >= k0 && 471 < k1) model.sfr.st[178][7:0] <= 8'({$random(s)});
        if (472 >= k0 && 472 < k1) model.sfr.st[179][7:0] <= 8'({$random(s)});
        if (473 >= k0 && 473 < k1) model.sfr.st[180][7:0] <= 8'({$random(s)});
        if (474 >= k0 && 474 < k1) model.sfr.st[181][7:0] <= 8'({$random(s)});
        if (475 >= k0 && 475 < k1) model.sfr.st[182][7:0] <= 8'({$random(s)});
        if (476 >= k0 && 476 < k1) model.sfr.st[183][7:0] <= 8'({$random(s)});
        if (477 >= k0 && 477 < k1) model.sfr.st[184][7:0] <= 8'({$random(s)});
        if (478 >= k0 && 478 < k1) model.sfr.st[185][7:0] <= 8'({$random(s)});
        if (479 >= k0 && 479 < k1) model.sfr.st[186][7:0] <= 8'({$random(s)});
        if (480 >= k0 && 480 < k1) model.sfr.st[187][7:0] <= 8'({$random(s)});
        if (481 >= k0 && 481 < k1) model.sfr.st[188][7:0] <= 8'({$random(s)});
        if (482 >= k0 && 482 < k1) model.sfr.st[189][7:0] <= 8'({$random(s)});
        if (483 >= k0 && 483 < k1) model.sfr.st[190][7:0] <= 8'({$random(s)});
        if (484 >= k0 && 484 < k1) model.sfr.st[191][7:0] <= 8'({$random(s)});
        if (485 >= k0 && 485 < k1) model.sfr.st[192][7:0] <= 8'({$random(s)});
        if (486 >= k0 && 486 < k1) model.sfr.st[193][7:0] <= 8'({$random(s)});
        if (487 >= k0 && 487 < k1) model.sfr.st[194][7:0] <= 8'({$random(s)});
        if (488 >= k0 && 488 < k1) model.sfr.st[195][7:0] <= 8'({$random(s)});
        if (489 >= k0 && 489 < k1) model.sfr.st[196][7:0] <= 8'({$random(s)});
        if (490 >= k0 && 490 < k1) model.sfr.st[197][7:0] <= 8'({$random(s)});
        if (491 >= k0 && 491 < k1) model.sfr.st[198][7:0] <= 8'({$random(s)});
        if (492 >= k0 && 492 < k1) model.sfr.st[199][7:0] <= 8'({$random(s)});
        if (493 >= k0 && 493 < k1) model.sfr.st[200][7:0] <= 8'({$random(s)});
        if (494 >= k0 && 494 < k1) model.sfr.st[201][7:0] <= 8'({$random(s)});
        if (495 >= k0 && 495 < k1) model.sfr.st[202][7:0] <= 8'({$random(s)});
        if (496 >= k0 && 496 < k1) model.sfr.st[203][7:0] <= 8'({$random(s)});
        if (497 >= k0 && 497 < k1) model.sfr.st[204][7:0] <= 8'({$random(s)});
        if (498 >= k0 && 498 < k1) model.sfr.st[205][7:0] <= 8'({$random(s)});
        if (499 >= k0 && 499 < k1) model.sfr.st[206][7:0] <= 8'({$random(s)});
        if (500 >= k0 && 500 < k1) model.sfr.st[207][7:0] <= 8'({$random(s)});
        if (501 >= k0 && 501 < k1) model.sfr.st[208][7:0] <= 8'({$random(s)});
        if (502 >= k0 && 502 < k1) model.sfr.st[209][7:0] <= 8'({$random(s)});
        if (503 >= k0 && 503 < k1) model.sfr.st[210][7:0] <= 8'({$random(s)});
        if (504 >= k0 && 504 < k1) model.sfr.st[211][7:0] <= 8'({$random(s)});
        if (505 >= k0 && 505 < k1) model.sfr.st[212][7:0] <= 8'({$random(s)});
        if (506 >= k0 && 506 < k1) model.sfr.st[213][7:0] <= 8'({$random(s)});
        if (507 >= k0 && 507 < k1) model.sfr.st[214][7:0] <= 8'({$random(s)});
        if (508 >= k0 && 508 < k1) model.sfr.st[215][7:0] <= 8'({$random(s)});
        if (509 >= k0 && 509 < k1) model.sfr.st[216][7:0] <= 8'({$random(s)});
        if (510 >= k0 && 510 < k1) model.sfr.st[217][7:0] <= 8'({$random(s)});
        if (511 >= k0 && 511 < k1) model.sfr.st[218][7:0] <= 8'({$random(s)});
        if (512 >= k0 && 512 < k1) model.sfr.st[219][7:0] <= 8'({$random(s)});
        if (513 >= k0 && 513 < k1) model.sfr.st[220][7:0] <= 8'({$random(s)});
        if (514 >= k0 && 514 < k1) model.sfr.st[221][7:0] <= 8'({$random(s)});
        if (515 >= k0 && 515 < k1) model.sfr.st[222][7:0] <= 8'({$random(s)});
        if (516 >= k0 && 516 < k1) model.sfr.st[223][7:0] <= 8'({$random(s)});
        if (517 >= k0 && 517 < k1) model.sfr.st[224][7:0] <= 8'({$random(s)});
        if (518 >= k0 && 518 < k1) model.sfr.st[225][7:0] <= 8'({$random(s)});
        if (519 >= k0 && 519 < k1) model.sfr.st[226][7:0] <= 8'({$random(s)});
        if (520 >= k0 && 520 < k1) model.sfr.st[227][7:0] <= 8'({$random(s)});
        if (521 >= k0 && 521 < k1) model.sfr.st[228][7:0] <= 8'({$random(s)});
        if (522 >= k0 && 522 < k1) model.sfr.st[229][7:0] <= 8'({$random(s)});
        if (523 >= k0 && 523 < k1) model.sfr.st[230][7:0] <= 8'({$random(s)});
        if (524 >= k0 && 524 < k1) model.sfr.st[231][7:0] <= 8'({$random(s)});
        if (525 >= k0 && 525 < k1) model.sfr.st[232][7:0] <= 8'({$random(s)});
        if (526 >= k0 && 526 < k1) model.sfr.st[233][7:0] <= 8'({$random(s)});
        if (527 >= k0 && 527 < k1) model.sfr.st[234][7:0] <= 8'({$random(s)});
        if (528 >= k0 && 528 < k1) model.sfr.st[235][7:0] <= 8'({$random(s)});
        if (529 >= k0 && 529 < k1) model.sfr.st[236][5:0] <= 6'({$random(s)});
        if (530 >= k0 && 530 < k1) model.sfr.st[236][7:7] <= 1'({$random(s)});
        if (531 >= k0 && 531 < k1) model.sfr.st[237][7:0] <= 8'({$random(s)});
        if (532 >= k0 && 532 < k1) model.sfr.st[238][7:0] <= 8'({$random(s)});
        if (533 >= k0 && 533 < k1) model.sfr.st[239][7:0] <= 8'({$random(s)});
        if (534 >= k0 && 534 < k1) model.sfr.st[240][7:0] <= 8'({$random(s)});
        if (535 >= k0 && 535 < k1) model.sfr.st[241][7:0] <= 8'({$random(s)});
        if (536 >= k0 && 536 < k1) model.sfr.st[242][7:0] <= 8'({$random(s)});
        if (537 >= k0 && 537 < k1) model.sfr.st[243][7:0] <= 8'({$random(s)});
        if (538 >= k0 && 538 < k1) model.sfr.st[244][7:0] <= 8'({$random(s)});
        if (539 >= k0 && 539 < k1) model.sfr.st[245][7:0] <= 8'({$random(s)});
        if (540 >= k0 && 540 < k1) model.sfr.st[246][7:0] <= 8'({$random(s)});
        if (541 >= k0 && 541 < k1) model.sfr.st[247][7:0] <= 8'({$random(s)});
        if (542 >= k0 && 542 < k1) model.sfr.st[248][7:0] <= 8'({$random(s)});
        if (543 >= k0 && 543 < k1) model.sfr.st[249][7:0] <= 8'({$random(s)});
        if (544 >= k0 && 544 < k1) model.sfr.st[250][7:0] <= 8'({$random(s)});
        if (545 >= k0 && 545 < k1) model.sfr.st[251][7:0] <= 8'({$random(s)});
        if (546 >= k0 && 546 < k1) model.sfr.st[252][7:0] <= 8'({$random(s)});
        if (547 >= k0 && 547 < k1) model.sfr.st[253][7:0] <= 8'({$random(s)});
        if (548 >= k0 && 548 < k1) model.sfr.st[254][7:0] <= 8'({$random(s)});
        if (549 >= k0 && 549 < k1) model.sfr.st[255][7:0] <= 8'({$random(s)});
        if (550 >= k0 && 550 < k1) model.sfr.pins[31:27] <= 5'({$random(s)});
        if (551 >= k0 && 551 < k1) model.sfr.pins[25:23] <= 3'({$random(s)});
        if (552 >= k0 && 552 < k1) model.sfr.pins[19:19] <= 1'({$random(s)});
        if (553 >= k0 && 553 < k1) model.sfr.pins[16:16] <= 1'({$random(s)});
        if (554 >= k0 && 554 < k1) model.sfr.pins[10:8] <= 3'({$random(s)});
        if (555 >= k0 && 555 < k1) model.sfr.prc[7:7] <= 1'({$random(s)});
        if (556 >= k0 && 556 < k1) model.sfr.prc[5:4] <= 2'({$random(s)});
        if (557 >= k0 && 557 < k1) model.sfr.timer.tmc0[1:1] <= 1'({$random(s)});
        if (558 >= k0 && 558 < k1) model.sfr.timer.tmc1[5:0] <= 6'({$random(s)});
        if (559 >= k0 && 559 < k1) model.sfr.ser1.tio <= 1'({$random(s)});
        if (560 >= k0 && 560 < k1) model.sfr.ser1.sck <= 1'({$random(s)});
        if (561 >= k0 && 561 < k1) model.sfr.ser1.rsck <= 1'({$random(s)});
    endtask
    task automatic ss_env_save(input integer fd);
        $fdisplay(fd, "3 0 %0h", divider_count);
        $fdisplay(fd, "3 1 %0h", x1);
        $fdisplay(fd, "3 2 %0h", run_ticks);
        $fdisplay(fd, "3 3 %0h", x_half);
        $fdisplay(fd, "3 4 %0h", ready_ticks);
        $fdisplay(fd, "3 5 %0h", ready_m_delay);
        $fdisplay(fd, "3 6 %0h", ready_m_hold);
        $fdisplay(fd, "3 7 %0h", ready_m_blocks);
        $fdisplay(fd, "3 8 %0h", run_limit);
        $fdisplay(fd, "3 9 %0h", model_markers);
        $fdisplay(fd, "3 10 %0h", base_levels);
        $fdisplay(fd, "3 11 %0h", model_port_mode);
        $fdisplay(fd, "3 12 %0h", p0_levels);
        $fdisplay(fd, "3 13 %0h", entry_count);
        $fdisplay(fd, "3 14 %0h", intak_enable);
        $fdisplay(fd, "3 15 %0h", int_release);
        $fdisplay(fd, "3 16 %0h", intak_vector);
        $fdisplay(fd, "3 17 %0h", bit_time0);
        $fdisplay(fd, "3 18 %0h", bit_time1);
        $fdisplay(fd, "3 19 %0h", length0);
        $fdisplay(fd, "3 20 %0h", length1);
        $fdisplay(fd, "3 21 %0h", pin_record_mask);
        $fdisplay(fd, "3 22 %0h", ss_st);
        $fdisplay(fd, "3 23 %0h", ss_cnt);
        $fdisplay(fd, "3 24 %0h", ss_next);
        $fdisplay(fd, "3 25 %0h", ss_done);
        $fdisplay(fd, "3 26 %0h", ss_treq);
        $fdisplay(fd, "3 27 %0h", ss_tpk);
        $fdisplay(fd, "3 28 %0h", ss_cpu);
        $fdisplay(fd, "3 29 %0h", ss_how);
        for (int k = 0; k < 16; k++) $fdisplay(fd, "3 %0d %0h", 30 + k, page_map[k * 16 +: 16]);
        $fdisplay(fd, "3 46 %0h", model_lane.pins_meta);
        $fdisplay(fd, "3 47 %0h", model_lane.pins_sync);
        $fdisplay(fd, "3 48 %0h", model_lane.state);
        $fdisplay(fd, "3 49 %0h", model_lane.m_prev);
        $fdisplay(fd, "3 50 %0h", model_lane.m_fall_d);
        $fdisplay(fd, "3 51 %0h", model_lane.m_run);
        $fdisplay(fd, "3 52 %0h", model_lane.m_count);
        $fdisplay(fd, "3 53 %0h", model_lane.ready_m);
        $fdisplay(fd, "3 54 %0h", model_lane.bus_qualified);
        $fdisplay(fd, "3 55 %0h", model_lane.idle_sample_seen);
        $fdisplay(fd, "3 56 %0h", model_lane.start_time);
        $fdisplay(fd, "3 57 %0h", model_lane.strobe_offset);
        $fdisplay(fd, "3 58 %0h", model_lane.row);
        $fdisplay(fd, "3 59 %0h", model_lane.row_a18);
        $fdisplay(fd, "3 60 %0h", model_lane.row_a0);
        $fdisplay(fd, "3 61 %0h", model_lane.row_a19);
        $fdisplay(fd, "3 62 %0h", model_lane.row_refresh);
        $fdisplay(fd, "3 63 %0h", model_lane.strobe_seen);
        $fdisplay(fd, "3 64 %0h", model_lane.cycle_io);
        $fdisplay(fd, "3 65 %0h", model_lane.cycle_read);
        $fdisplay(fd, "3 66 %0h", model_lane.cycle_ube_n);
        $fdisplay(fd, "3 67 %0h", model_lane.col_mux8);
        $fdisplay(fd, "3 68 %0h", model_lane.cycle_address);
        $fdisplay(fd, "3 69 %0h", model_lane.cycle_mapped);
        $fdisplay(fd, "3 70 %0h", model_lane.cycle_data);
        $fdisplay(fd, "3 71 %0h", model_lane.ready_count);
        $fdisplay(fd, "3 72 %0h", model_lane.bus_word);
        $fdisplay(fd, "3 73 %0h", model_lane.write_data);
        $fdisplay(fd, "3 74 %0h", model_lane.write_high);
        $fdisplay(fd, "3 75 %0h", model_lane.write_low);
        $fdisplay(fd, "3 76 %0h", model_lane.read_high);
        $fdisplay(fd, "3 77 %0h", model_lane.read_low);
        $fdisplay(fd, "3 78 %0h", model_lane.pins_meta_r);
        $fdisplay(fd, "3 79 %0h", model_lane.pins_sync_r);
        $fdisplay(fd, "3 80 %0h", model_lane.pins_last);
        $fdisplay(fd, "3 81 %0h", model_lane.pin_head);
        $fdisplay(fd, "3 82 %0h", model_lane.pin_tail);
        $fdisplay(fd, "3 83 %0h", model_lane.pin_used);
        $fdisplay(fd, "3 84 %0h", model_lane.wrote_last);
        $fdisplay(fd, "3 85 %0h", model_lane.data_in);
        $fdisplay(fd, "3 86 %0h", model_lane.data_drive);
        $fdisplay(fd, "3 87 %0h", model_lane.ready);
        $fdisplay(fd, "3 88 %0h", model_lane.result);
        $fdisplay(fd, "3 89 %0h", model_lane.overflow);
        $fdisplay(fd, "3 90 %0h", model_lane.marker_valid);
        $fdisplay(fd, "3 91 %0h", model_lane.marker_data);
        $fdisplay(fd, "3 92 %0h", model_lane.event_valid);
        $fdisplay(fd, "3 93 %0h", model_lane.event_data);
        $fdisplay(fd, "3 94 %0h", model_lane.total_count);
        $fdisplay(fd, "3 95 %0h", model_lane.signature);
        for (int k = 0; k < 8; k++) $fdisplay(fd, "3 %0d %0h", 96 + k, model_lane.pin_queue[k]);
        $fdisplay(fd, "3 104 %0h", model_stim.state);
        $fdisplay(fd, "3 105 %0h", model_stim.pointer);
        $fdisplay(fd, "3 106 %0h", model_stim.word_count);
        $fdisplay(fd, "3 107 %0h", model_stim.serial0_index_word);
        $fdisplay(fd, "3 108 %0h", model_stim.serial1_index_word);
        $fdisplay(fd, "3 109 %0h", model_stim.schedule_q);
        $fdisplay(fd, "3 110 %0h", model_stim.serial0_q);
        $fdisplay(fd, "3 111 %0h", model_stim.serial1_q);
        $fdisplay(fd, "3 112 %0h", model_stim.host_select);
        $fdisplay(fd, "3 113 %0h", model_stim.entry_event);
        $fdisplay(fd, "3 114 %0h", model_stim.entry_serial);
        $fdisplay(fd, "3 115 %0h", model_stim.entry_delay);
        $fdisplay(fd, "3 116 %0h", model_stim.entry_hold);
        $fdisplay(fd, "3 117 %0h", model_stim.entry_mask);
        $fdisplay(fd, "3 118 %0h", model_stim.entry_value);
        $fdisplay(fd, "3 119 %0h", model_stim.count);
        $fdisplay(fd, "3 120 %0h", model_stim.pending);
        $fdisplay(fd, "3 121 %0h", model_stim.pending_event);
        $fdisplay(fd, "3 122 %0h", model_stim.schedule_levels);
        $fdisplay(fd, "3 123 %0h", model_stim.start_serial);
        $fdisplay(fd, "3 124 %0h", model_stim.intak_sync);
        $fdisplay(fd, "3 125 %0h", model_stim.intak_low_last);
        $fdisplay(fd, "3 126 %0h", model_stim.levels);
        $fdisplay(fd, "3 127 %0h", model_stim.vector_drive);
        $fdisplay(fd, "3 128 %0h", model_stim.event_count);
        $fdisplay(fd, "3 129 %0h", model_stim.unmatched_count);
        $fdisplay(fd, "3 130 %0h", model_stim.last_event);
        $fdisplay(fd, "3 131 %0h", model_stim.serial0_active);
        $fdisplay(fd, "3 132 %0h", model_stim.serial1_active);
        $fdisplay(fd, "3 133 %0h", model_stim.serial0_bit);
        $fdisplay(fd, "3 134 %0h", model_stim.serial1_bit);
        $fdisplay(fd, "3 135 %0h", model_stim.serial0_ticks);
        $fdisplay(fd, "3 136 %0h", model_stim.serial1_ticks);
        $fdisplay(fd, "3 137 %0h", model_stim.serial0_word);
        $fdisplay(fd, "3 138 %0h", model_stim.serial1_word);
        for (int k = 0; k < 256; k++) $fdisplay(fd, "3 %0d %0h", 139 + k, model_stim.schedule_ram[k]);
        for (int k = 0; k < 128; k++) $fdisplay(fd, "3 %0d %0h", 395 + k, model_stim.serial0_ram[k]);
        for (int k = 0; k < 128; k++) $fdisplay(fd, "3 %0d %0h", 523 + k, model_stim.serial1_ram[k]);
    endtask
    task automatic ss_env_load();
        if (ss_fe_n != 651) $display("v35 chk: ss: the state file's env has %0d items, not 651", ss_fe_n);
        divider_count <= 8'(ss_fe[0]);
        x1 <= 1'(ss_fe[1]);
        run_ticks <= 32'(ss_fe[2]);
        x_half <= 8'(ss_fe[3]);
        ready_ticks <= 8'(ss_fe[4]);
        ready_m_delay <= 14'(ss_fe[5]);
        ready_m_hold <= 12'(ss_fe[6]);
        ready_m_blocks <= 8'(ss_fe[7]);
        run_limit <= 32'(ss_fe[8]);
        model_markers <= 8'(ss_fe[9]);
        base_levels <= 16'(ss_fe[10]);
        model_port_mode <= 8'(ss_fe[11]);
        p0_levels <= 8'(ss_fe[12]);
        entry_count <= 6'(ss_fe[13]);
        intak_enable <= 1'(ss_fe[14]);
        int_release <= 1'(ss_fe[15]);
        intak_vector <= 8'(ss_fe[16]);
        bit_time0 <= 16'(ss_fe[17]);
        bit_time1 <= 16'(ss_fe[18]);
        length0 <= 12'(ss_fe[19]);
        length1 <= 12'(ss_fe[20]);
        pin_record_mask <= 32'(ss_fe[21]);
        ss_st <= 4'(ss_fe[22]);
        ss_cnt <= 32'(ss_fe[23]);
        ss_next <= 32'(ss_fe[24]);
        ss_done <= 32'(ss_fe[25]);
        ss_treq <= 32'(ss_fe[26]);
        ss_tpk <= 32'(ss_fe[27]);
        ss_cpu <= 32'(ss_fe[28]);
        ss_how <= 2'(ss_fe[29]);
        for (int k = 0; k < 16; k++) page_map[k * 16 +: 16] <= 16'(ss_fe[30 + k]);
        model_lane.pins_meta <= 33'(ss_fe[46]);
        model_lane.pins_sync <= 33'(ss_fe[47]);
        model_lane.state <= 3'(ss_fe[48]);
        model_lane.m_prev <= 1'(ss_fe[49]);
        model_lane.m_fall_d <= 1'(ss_fe[50]);
        model_lane.m_run <= 1'(ss_fe[51]);
        model_lane.m_count <= 13'(ss_fe[52]);
        model_lane.ready_m <= 1'(ss_fe[53]);
        model_lane.bus_qualified <= 1'(ss_fe[54]);
        model_lane.idle_sample_seen <= 1'(ss_fe[55]);
        model_lane.start_time <= 32'(ss_fe[56]);
        model_lane.strobe_offset <= 16'(ss_fe[57]);
        model_lane.row <= 9'(ss_fe[58]);
        model_lane.row_a18 <= 1'(ss_fe[59]);
        model_lane.row_a0 <= 1'(ss_fe[60]);
        model_lane.row_a19 <= 1'(ss_fe[61]);
        model_lane.row_refresh <= 1'(ss_fe[62]);
        model_lane.strobe_seen <= 1'(ss_fe[63]);
        model_lane.cycle_io <= 1'(ss_fe[64]);
        model_lane.cycle_read <= 1'(ss_fe[65]);
        model_lane.cycle_ube_n <= 1'(ss_fe[66]);
        model_lane.col_mux8 <= 1'(ss_fe[67]);
        model_lane.cycle_address <= 20'(ss_fe[68]);
        model_lane.cycle_mapped <= 1'(ss_fe[69]);
        model_lane.cycle_data <= 16'(ss_fe[70]);
        model_lane.ready_count <= 8'(ss_fe[71]);
        model_lane.bus_word <= 15'(ss_fe[72]);
        model_lane.write_data <= 16'(ss_fe[73]);
        model_lane.write_high <= 1'(ss_fe[74]);
        model_lane.write_low <= 1'(ss_fe[75]);
        model_lane.read_high <= 8'(ss_fe[76]);
        model_lane.read_low <= 8'(ss_fe[77]);
        model_lane.pins_meta_r <= 32'(ss_fe[78]);
        model_lane.pins_sync_r <= 32'(ss_fe[79]);
        model_lane.pins_last <= 32'(ss_fe[80]);
        model_lane.pin_head <= 3'(ss_fe[81]);
        model_lane.pin_tail <= 3'(ss_fe[82]);
        model_lane.pin_used <= 4'(ss_fe[83]);
        model_lane.wrote_last <= 1'(ss_fe[84]);
        model_lane.data_in <= 16'(ss_fe[85]);
        model_lane.data_drive <= 1'(ss_fe[86]);
        model_lane.ready <= 1'(ss_fe[87]);
        model_lane.result <= 2'(ss_fe[88]);
        model_lane.overflow <= 1'(ss_fe[89]);
        model_lane.marker_valid <= 1'(ss_fe[90]);
        model_lane.marker_data <= 16'(ss_fe[91]);
        model_lane.event_valid <= 1'(ss_fe[92]);
        model_lane.event_data <= 8'(ss_fe[93]);
        model_lane.total_count <= 32'(ss_fe[94]);
        model_lane.signature <= 32'(ss_fe[95]);
        for (int k = 0; k < 8; k++) model_lane.pin_queue[k] <= 64'(ss_fe[96 + k]);
        model_stim.state <= 3'(ss_fe[104]);
        model_stim.pointer <= 6'(ss_fe[105]);
        model_stim.word_count <= 4'(ss_fe[106]);
        model_stim.serial0_index_word <= 7'(ss_fe[107]);
        model_stim.serial1_index_word <= 7'(ss_fe[108]);
        model_stim.schedule_q <= 16'(ss_fe[109]);
        model_stim.serial0_q <= 16'(ss_fe[110]);
        model_stim.serial1_q <= 16'(ss_fe[111]);
        model_stim.host_select <= 2'(ss_fe[112]);
        model_stim.entry_event <= 8'(ss_fe[113]);
        model_stim.entry_serial <= 2'(ss_fe[114]);
        model_stim.entry_delay <= 24'(ss_fe[115]);
        model_stim.entry_hold <= 24'(ss_fe[116]);
        model_stim.entry_mask <= 14'(ss_fe[117]);
        model_stim.entry_value <= 14'(ss_fe[118]);
        model_stim.count <= 24'(ss_fe[119]);
        model_stim.pending <= 1'(ss_fe[120]);
        model_stim.pending_event <= 8'(ss_fe[121]);
        model_stim.schedule_levels <= 16'(ss_fe[122]);
        model_stim.start_serial <= 2'(ss_fe[123]);
        model_stim.intak_sync <= 2'(ss_fe[124]);
        model_stim.intak_low_last <= 1'(ss_fe[125]);
        model_stim.levels <= 16'(ss_fe[126]);
        model_stim.vector_drive <= 1'(ss_fe[127]);
        model_stim.event_count <= 8'(ss_fe[128]);
        model_stim.unmatched_count <= 8'(ss_fe[129]);
        model_stim.last_event <= 8'(ss_fe[130]);
        model_stim.serial0_active <= 1'(ss_fe[131]);
        model_stim.serial1_active <= 1'(ss_fe[132]);
        model_stim.serial0_bit <= 11'(ss_fe[133]);
        model_stim.serial1_bit <= 11'(ss_fe[134]);
        model_stim.serial0_ticks <= 16'(ss_fe[135]);
        model_stim.serial1_ticks <= 16'(ss_fe[136]);
        model_stim.serial0_word <= 16'(ss_fe[137]);
        model_stim.serial1_word <= 16'(ss_fe[138]);
        for (int k = 0; k < 256; k++) model_stim.schedule_ram[k] <= 16'(ss_fe[139 + k]);
        for (int k = 0; k < 128; k++) model_stim.serial0_ram[k] <= 16'(ss_fe[395 + k]);
        for (int k = 0; k < 128; k++) model_stim.serial1_ram[k] <= 16'(ss_fe[523 + k]);
        ss_tot = 32'(ss_fe[94]);
        model_lane.trace_count <= ss_tot < capture_start ? 12'd0 : ss_tot - capture_start >= 32'd2048 ? 12'd2048 : 12'(ss_tot - capture_start);
        model_lane.capture_enabled <= ss_tot >= capture_start && ss_tot - capture_start < 32'd2048;
    endtask
    // ---- end of the generated tasks
`endif
`endif
    reg [1:0] debug_stage = 2'd0;
    reg debug_accept = 1'b1;
    reg [19:0] saved_address = 20'd0;
    reg [15:0] saved_data = 16'd0;
    reg saved_write = 1'b0;
    wire memory_write = debug_stage == 2'd1 && saved_write &&
                        saved_address[19:16] == 4'h1 && !busy;
    wire [15:0] model_host_data, socket_host_data;
    wire [15:0] model_trace_data, socket_trace_data;
    wire [11:0] model_trace_count, socket_trace_count;
    wire [1:0] model_result, socket_result;
    wire model_overflow, socket_overflow;
    wire [31:0] model_total, socket_total;
    wire [31:0] model_signature, socket_signature;
    wire model_marker_valid, socket_marker_valid;
    wire [15:0] model_marker_data, socket_marker_data;
    wire [2:0] model_lane_state, socket_lane_state;
    wire model_event_valid, socket_event_valid;
    wire [7:0] model_event_data, socket_event_data;
    wire [15:0] socket_lane_data_in;
    wire [15:0] socket_levels;

    // Output pins in the recorder's order (see the map above). The model
    // cores drive none of these yet; a later stage adds them to v35_top.
    wire [31:0] socket_pins = {
        5'd0, socket_r2[0], socket_txd,
        1'b0, socket_p2_out[3], socket_p2_out[4], socket_p2_out[2], 1'b0,
        socket_p2_out[1], socket_p2_out[0], 1'b0,
        socket_t0[1], socket_r2[3], socket_r2[2], socket_t0[0], socket_r2[1], 3'd0,
        socket_p0
    };
`ifdef V35S_CORE_V35
    // (F4) the core v2's output pins, recorded as the socket's are
    wire [31:0] model_pins = model_core_pins;
`else
    wire [31:0] model_pins = 32'd0;
`endif
`ifdef V35S_CORE_V35
    // (F3b) the core v2 drives /INTAK (P13); the lane answers the vector while it is low and
    // the model's R2 bank is announced CPU-driven, as for the socket
    wire model_intak_n = model_core_intak_n;
`else
    wire model_intak_n = 1'b1;
`endif
    // Pins a bank in mode D lets the FPGA see.
    function [31:0] observable;
        input [7:0] modes;
        begin
            observable = 32'h0300_0000;
            if (modes[1:0] == 2'd2) observable = observable | 32'h0000_00ff;   // T2: P0
            if (modes[3:2] == 2'd2) observable = observable | 32'h0400_6800;   // R2
            if (modes[7:6] == 2'd2) observable = observable | 32'h0000_9000;   // T0
            if (modes[5:4] == 2'd2) observable = observable | 32'h0076_0000;   // R0
        end
    endfunction

    // One 52-bit observation per lane for the scope:
    //   [15:0] data bus, [24:16] multiplexed address pins, 25 A18//UBE,
    //   26 A19, 27 A0, 28 R//W, 29 /MREQ, 30 /MSTB, 31 /IOSTB, 32 /REFRQ,
    //   33 X1, 34 /RESET, 35 READY, 36 data driven by the harness,
    //   39:37 lane state, 47:40 P0 (P07 = CLKOUT; the core v2's P0 too: work
    //   order 34, below), 51:48 R2 pins (socket) or
    //   zero (model). Socket data is the actual FPGA input path.
    wire [15:0] model_bus_data = model_data_drive ? model_data_in : model_data_out;
`ifdef V35S_CORE_V35
    // (work order 34) the core v2's P0 as the socket's scope field sees it: the core's pins
    // while the lane's T2 is CPU-driven (D), the host's levels while host-driven (H), else 0
    wire [7:0] model_scope_p0 = model_port_mode[1:0] == 2'd2 ? model_core_pins[7:0]
                              : model_port_mode[1:0] == 2'd0 ? p0_levels : 8'd0;
`else
    wire [7:0] model_scope_p0 = 8'd0;
`endif
    wire [51:0] model_signals = {
        4'd0, model_scope_p0, model_lane_state, model_data_drive, model_ready,
        executing && mode[0], x1, model_refrq_n, model_iostb_n, model_mstb_n,
        model_mreq_n, model_read_write, model_a0, model_a19, model_a18_ube,
        model_mux_address, model_bus_data
    };
    wire [51:0] socket_signals = {
        socket_r2, socket_p0, socket_lane_state, socket_data_drive, socket_ready,
        socket_reset_n, x1, socket_refrq_n, socket_iostb_n, socket_mstb_n,
        socket_mreq_n, socket_read_write, socket_a0, socket_a19, socket_a18_ube,
        socket_mux_address, socket_data_out
    };
    wire [15:0] scope_host_data;
    wire scope_ready, scope_error, scope_busy, scope_start_allowed_live;
    // Registered: the scope interval only changes through earlier debug
    // writes, so the start decision sees the same value one clock later.
    reg scope_start_allowed = 1'b0;
    always @(posedge clock)
        scope_start_allowed <= scope_start_allowed_live;
    wire [1:0] scope_lane;
    wire scope_access = saved_address[19:16] == 4'h5 ||
                        (saved_address < 20'h100 &&
                         ((saved_address >= 20'h2e && saved_address <= 20'h3c) ||
                          (saved_address >= 20'h60 && saved_address < 20'h80)));

    m68000_scope #(.TICK_REPORT(16'd3000)) scope (
        .clock(clock),
        .clear(clear_lanes),
        .running(executing),
        .run_busy(busy),
        .aborted(run_aborted),
        .model_signals(model_signals),
        .socket_signals(socket_signals),
        .timestamp(run_ticks),
        .debug_valid(debug_stage == 3 && scope_access && !saved_address[0]),
        .debug_write(saved_write),
        .debug_address(saved_address),
        .debug_write_data(saved_data),
        .debug_ready(scope_ready),
        .debug_error(scope_error),
        .debug_data(scope_host_data),
        .busy(scope_busy),
        .start_allowed(scope_start_allowed_live),
        .selected_lane(scope_lane)
    );

    // (version 3) READY at each lane's CPU: the lane's (strobe-timed and /MREQ-timed) and the
    // schedule's level 13 (1 = READY held low)
    wire model_lane_ready, socket_lane_ready;
    assign model_ready = model_lane_ready && !model_levels[13];
    assign socket_ready = socket_lane_ready && !socket_levels[13];

    v35s_lane model_lane (
        .clock(clock), .clear(clear_lanes), .running(executing && mode[0]),
        .timestamp(run_ticks), .ready_ticks(ready_ticks),
        .ready_m_delay(ready_m_delay), .ready_m_hold(ready_m_hold),
        .ready_m_blocks(ready_m_blocks),
        .capture_start(capture_start), .page_map(page_map),
        .a0(model_a0), .a19(model_a19), .a18_ube(model_a18_ube),
        .mux_address(model_mux_address), .data_out(model_data_out),
        .mreq_n(model_mreq_n), .mstb_n(model_mstb_n), .iostb_n(model_iostb_n),
        .read_write(model_read_write), .refrq_n(model_refrq_n),
        .data_in(model_lane_data_in), .data_drive(model_data_drive), .ready(), .ready_out(model_lane_ready),
        .result(model_result), .overflow(model_overflow),
        .marker_valid(model_marker_valid), .marker_data(model_marker_data),
        .trace_count(model_trace_count), .total_count(model_total),
        .signature(model_signature), .lane_state(model_lane_state),
        .host_address(saved_address[15:0]), .host_write(memory_write),
        .host_data(saved_data), .host_read_data(model_host_data),
        .trace_address(saved_address[14:1]), .trace_data(model_trace_data),
        .event_valid(model_event_valid), .event_data(model_event_data),
        .pins(model_pins), .pin_mask(pin_record_mask & observable(model_port_mode))
    );

    v35s_lane socket_lane (
        .clock(clock), .clear(clear_lanes), .running(executing && mode[1]),
        .timestamp(run_ticks), .ready_ticks(ready_ticks),
        .ready_m_delay(ready_m_delay), .ready_m_hold(ready_m_hold),
        .ready_m_blocks(ready_m_blocks),
        .capture_start(capture_start), .page_map(page_map),
        .a0(socket_a0), .a19(socket_a19), .a18_ube(socket_a18_ube),
        .mux_address(socket_mux_address), .data_out(socket_data_out),
        .mreq_n(socket_mreq_n), .mstb_n(socket_mstb_n), .iostb_n(socket_iostb_n),
        .read_write(socket_read_write), .refrq_n(socket_refrq_n),
        .data_in(socket_lane_data_in), .data_drive(socket_data_drive), .ready(), .ready_out(socket_lane_ready),
        .result(socket_result), .overflow(socket_overflow),
        .marker_valid(socket_marker_valid), .marker_data(socket_marker_data),
        .trace_count(socket_trace_count), .total_count(socket_total),
        .signature(socket_signature), .lane_state(socket_lane_state),
        .host_address(saved_address[15:0]), .host_write(memory_write),
        .host_data(saved_data), .host_read_data(socket_host_data),
        .trace_address(saved_address[14:1]), .trace_data(socket_trace_data),
        .event_valid(socket_event_valid), .event_data(socket_event_data),
        .pins(socket_pins), .pin_mask(pin_record_mask & observable(port_mode))
    );

    // ------------------------------------------------------------ stimulus
    wire stim_write = debug_stage == 2'd1 && saved_write &&
                      saved_address[19:16] == 4'h6 && saved_address[15:10] == 0 && !busy;
    wire [15:0] socket_stim_host_data, model_stim_host_data;
    wire [15:0] socket_stim_status, model_stim_status;
    wire [7:0] socket_events, model_events, socket_unmatched, model_unmatched;
    wire [7:0] socket_last_event, model_last_event;

    v35s_stim socket_stim (
        .clock(clock), .clear(clear_lanes), .running(executing && mode[1]),
        .base_levels(base_levels),
        .host_word(saved_address[9:1]), .host_write(stim_write),
        .host_data(saved_data), .host_read_data(socket_stim_host_data),
        .entry_count(entry_count), .bit_time0(bit_time0), .bit_time1(bit_time1),
        .length0(length0), .length1(length1), .intak_enable(intak_enable),
        .int_release(int_release), .vector(intak_vector),
        .event_valid(socket_event_valid), .event_number(socket_event_data),
        .intak_n(socket_r2[1]), .intak_observable(port_mode[3:2] == 2'd2),
        .levels(socket_levels), .vector_drive(socket_stim_vector_drive),
        .status(socket_stim_status), .event_count(socket_events),
        .unmatched_count(socket_unmatched), .last_event(socket_last_event)
    );

    v35s_stim model_stim (
        .clock(clock), .clear(clear_lanes), .running(executing && mode[0]),
        .base_levels(base_levels),
        .host_word(saved_address[9:1]), .host_write(stim_write),
        .host_data(saved_data), .host_read_data(model_stim_host_data),
        .entry_count(entry_count), .bit_time0(bit_time0), .bit_time1(bit_time1),
        .length0(length0), .length1(length1), .intak_enable(intak_enable),
        .int_release(int_release), .vector(intak_vector),
        .event_valid(model_event_valid), .event_number(model_event_data),
        .intak_n(model_intak_n), .intak_observable(model_port_mode[3:2] == 2'd2),
        .levels(model_levels), .vector_drive(model_vector_drive),
        .status(model_stim_status), .event_count(model_events),
        .unmatched_count(model_unmatched), .last_event(model_last_event)
    );

    assign input_levels = socket_levels;
    assign socket_vector_drive = socket_stim_vector_drive;
    assign socket_data_in = socket_stim_vector_drive ?
        {socket_lane_data_in[15:8], intak_vector} : socket_lane_data_in;

    wire [15:0] status = {
        7'd0, state == 2'd1 && cold_wait, timed_out,
        model_overflow || socket_overflow,
        socket_result, model_result, complete, busy
    };
    wire lanes_finished = (!mode[0] || model_result != 0) &&
                          (!mode[1] || socket_result != 0);
    // Bank modes 3 are reserved and treated as disabled.
    function [7:0] legal_modes;
        input [7:0] value;
        integer index;
        begin
            for (index = 0; index < 4; index = index + 1)
                legal_modes[index * 2 +: 2] =
                    value[index * 2 +: 2] == 2'd3 ? 2'd1 : value[index * 2 +: 2];
        end
    endfunction

    always @(posedge clock) begin
        clear_lanes <= 1'b0;
`ifdef V35S_CORE_V35
        model_tt_we <= 1'b0;
`endif
        debug_ready <= 1'b0;
        debug_error <= 1'b0;
        if (!debug_valid)
            debug_accept <= 1'b1;

        // Port handoff: the program announces each bank transition with an
        // OUT to the marker port, because internal SFR writes never reach the
        // bus. Only the socket lane's markers move physical banks.
        if (socket_marker_valid && executing) begin
            port_mode <= legal_modes(socket_marker_data[7:0]);
            last_marker <= socket_marker_data;
            socket_markers <= socket_markers + 1'b1;
        end
        if (model_marker_valid && executing) begin
            model_markers <= model_markers + 1'b1;
            model_port_mode <= legal_modes(model_marker_data[7:0]);
        end

        if (state == 2'd1) begin
            if (reset_done) begin
                // Leave reset on an X1 falling edge so both lanes see the
                // same phase relationship on every run.
                if (x_fall) begin
                    run_ticks <= 32'd0;
                    state <= 2'd2;
                end
            end else begin
                reset_count <= reset_count + 1'b1;
            end
        end else if (executing) begin
            run_ticks <= run_ticks + 1'b1;
            if (lanes_finished || run_ticks >= run_limit ||
                model_overflow || socket_overflow) begin
                state <= 2'd0;
                complete <= 1'b1;
                timed_out <= run_ticks >= run_limit;
            end
        end

        case (debug_stage)
            2'd0: begin
                if (debug_valid && debug_accept) begin
                    debug_accept <= 1'b0;
                    saved_address <= debug_address;
                    saved_write <= debug_write;
                    saved_data <= debug_write_data;
                    debug_stage <= 2'd1;
                end
            end
            2'd1: debug_stage <= 2'd2;
            2'd2: debug_stage <= 2'd3;
            2'd3: begin
                debug_stage <= 2'd0;
                debug_ready <= 1'b1;
                debug_read_data <= 16'd0;

                if (scope_access && !saved_address[0]) begin
                    debug_stage <= scope_ready ? 2'd0 : 2'd3;
                    debug_ready <= scope_ready;
                    debug_error <= scope_error;
                    debug_read_data <= scope_host_data;
                end else if (saved_address[0] ||
                    (busy && (saved_write || saved_address >= 20'h10000) &&
                     !(saved_write && saved_address == 4 && saved_data[2]))) begin
                    debug_error <= 1'b1;
                end else if (saved_address < 20'h00100) begin
                    if (saved_write) begin
                        case (saved_address[7:0])
                            8'h04: begin
                                if (saved_data[2]) begin
                                    if (busy) begin
                                        state <= 2'd0;
                                        complete <= 1'b1;
                                        run_aborted <= 1'b1;
                                    end
                                end else if (saved_data[1]) begin
                                    if (saved_data[9:8] == 0 ||
                                        (saved_data[8] && !MODEL_PRESENT) ||
                                        (saved_data[9] && !socket_armed) ||
                                        (scope_lane == 1 && !saved_data[8]) ||
                                        (scope_lane == 2 && !saved_data[9]) ||
                                        !scope_start_allowed) begin
                                        debug_error <= 1'b1;
                                    end else begin
                                        mode <= saved_data[9:8];
                                        complete <= 1'b0;
                                        timed_out <= 1'b0;
                                        run_aborted <= 1'b0;
                                        clear_lanes <= 1'b1;
                                        reset_count <= 32'd0;
                                        port_mode <= start_port_mode;
                                        model_port_mode <= start_port_mode;
                                        socket_markers <= 8'd0;
                                        model_markers <= 8'd0;
                                        state <= 2'd1;
                                    end
                                end else begin
                                    socket_armed <= saved_data[0];
                                    port_mode <= start_port_mode;
                                    complete <= 1'b0;
                                end
                            end
                            8'h08: begin
                                // 16.67 MHz / 2 = 8.33 MHz is the fastest X1;
                                // 16.67 MHz would exceed the uPD70337-8's 16.
                                if (saved_data < 2 || saved_data > 255)
                                    debug_error <= 1'b1;
                                else
                                    x_half <= saved_data[7:0];
                            end
                            8'h0a: begin
                                if (saved_data > 255)
                                    debug_error <= 1'b1;
                                else
                                    ready_ticks <= saved_data[7:0];
                            end
                            8'h0c: run_limit[15:0] <= saved_data;
                            8'h0e: run_limit[31:16] <= saved_data;
                            8'h2a: capture_start[15:0] <= saved_data;
                            8'h2c: capture_start[31:16] <= saved_data;
                            8'h84: reset_ticks[15:0] <= saved_data;
                            8'h86: reset_ticks[31:16] <= saved_data;
                            8'h88: begin
                                start_port_mode <= legal_modes(saved_data[7:0]);
                                port_mode <= legal_modes(saved_data[7:0]);
                                model_port_mode <= legal_modes(saved_data[7:0]);
                            end
                            8'h8c: p0_levels <= saved_data[7:0];
                            8'h8e: base_levels <= saved_data & 16'h3fff;
                            8'hc2: ready_m_delay <= saved_data[13:0];
                            8'hc4: ready_m_hold <= saved_data[11:0];
                            8'hc6: ready_m_blocks <= saved_data[7:0];
                            8'ha0: begin
                                if (saved_data[5:0] > 6'd32)
                                    debug_error <= 1'b1;
                                else begin
                                    entry_count <= saved_data[5:0];
                                    intak_enable <= saved_data[8];
                                    int_release <= saved_data[9];
                                end
                            end
                            8'ha2: intak_vector <= saved_data[7:0];
                            8'ha4: if (saved_data < 2) debug_error <= 1'b1;
                                   else bit_time0 <= saved_data;
                            8'ha6: if (saved_data < 2) debug_error <= 1'b1;
                                   else bit_time1 <= saved_data;
                            8'ha8: if (saved_data > 2048) debug_error <= 1'b1;
                                   else length0 <= saved_data[11:0];
                            8'haa: if (saved_data > 2048) debug_error <= 1'b1;
                                   else length1 <= saved_data[11:0];
                            8'hac: pin_record_mask[15:0] <= saved_data;
                            8'hae: pin_record_mask[31:16] <= saved_data;
`ifdef V35S_CORE_V35
                            8'hc8: begin
                                model_tt_we <= 1'b1;
                                model_tt_a <= saved_data[15:8];
                                model_tt_d <= saved_data[7:0];
                            end
`endif
                            default: begin
                                if (saved_address >= 20'h40 && saved_address < 20'h60)
                                    page_map[saved_address[4:1] * 16 +: 16] <= saved_data;
                                else
                                    debug_error <= 1'b1;
                            end
                        endcase
                    end else begin
                        case (saved_address[7:0])
                            8'h00: debug_read_data <= 16'h7033;
                            8'h02: debug_read_data <= 16'h0003;
                            8'h04: debug_read_data <= {6'd0, mode, 7'd0, socket_armed};
                            8'h06: debug_read_data <= status;
                            8'h08: debug_read_data <= {8'd0, x_half};
                            8'h0a: debug_read_data <= {8'd0, ready_ticks};
                            8'h0c: debug_read_data <= run_limit[15:0];
                            8'h0e: debug_read_data <= run_limit[31:16];
                            8'h10: debug_read_data <= run_ticks[15:0];
                            8'h12: debug_read_data <= run_ticks[31:16];
                            8'h14: debug_read_data <= {4'd0, model_trace_count};
                            8'h16: debug_read_data <= {4'd0, socket_trace_count};
                            8'h18: debug_read_data <= {
                                5'd0, socket_reset_n, x1, socket_refrq_n,
                                socket_iostb_n, socket_mstb_n, socket_mreq_n,
                                socket_read_write, socket_a0, socket_a19,
                                socket_a18_ube, socket_lane_state == 0
                            };
                            8'h1a: debug_read_data <= model_total[15:0];
                            8'h1c: debug_read_data <= model_total[31:16];
                            8'h1e: debug_read_data <= socket_total[15:0];
                            8'h20: debug_read_data <= socket_total[31:16];
                            8'h22: debug_read_data <= model_signature[15:0];
                            8'h24: debug_read_data <= model_signature[31:16];
                            8'h26: debug_read_data <= socket_signature[15:0];
                            8'h28: debug_read_data <= socket_signature[31:16];
                            8'h2a: debug_read_data <= capture_start[15:0];
                            8'h2c: debug_read_data <= capture_start[31:16];
                            8'h84: debug_read_data <= reset_ticks[15:0];
                            8'h86: debug_read_data <= reset_ticks[31:16];
                            8'h88: debug_read_data <= {8'd0, start_port_mode};
                            8'h8a: debug_read_data <= {8'd0, port_mode};
                            8'h8c: debug_read_data <= {8'd0, p0_levels};
                            8'h8e: debug_read_data <= base_levels;
                            8'h90: debug_read_data <= {model_markers, socket_markers};
                            8'h92: debug_read_data <= last_marker;
                            8'h94: debug_read_data <= power_ticks[15:0];
                            8'h96: debug_read_data <= power_ticks[31:16];
                            8'h98: debug_read_data <= {8'd0, socket_p0};
                            8'h9a: debug_read_data <= {7'd0, socket_r2, socket_p2_out};
                            8'ha0: debug_read_data <= {6'd0, int_release, intak_enable,
                                                       2'd0, entry_count};
                            8'ha2: debug_read_data <= {8'd0, intak_vector};
                            8'ha4: debug_read_data <= bit_time0;
                            8'ha6: debug_read_data <= bit_time1;
                            8'ha8: debug_read_data <= {4'd0, length0};
                            8'haa: debug_read_data <= {4'd0, length1};
                            8'hac: debug_read_data <= pin_record_mask[15:0];
                            8'hae: debug_read_data <= pin_record_mask[31:16];
                            8'hb0: debug_read_data <= socket_stim_status;
                            8'hb2: debug_read_data <= model_stim_status;
                            8'hb4: debug_read_data <= {model_events, socket_events};
                            8'hb6: debug_read_data <= {model_unmatched, socket_unmatched};
                            8'hb8: debug_read_data <= {model_last_event, socket_last_event};
                            8'hba: debug_read_data <= socket_pins[15:0];
                            8'hbc: debug_read_data <= socket_pins[31:16];
                            8'hbe: debug_read_data <= socket_levels;
                            8'hc0: debug_read_data <= model_levels;
                            8'hc2: debug_read_data <= {2'd0, ready_m_delay};
                            8'hc4: debug_read_data <= {4'd0, ready_m_hold};
                            8'hc6: debug_read_data <= {8'd0, ready_m_blocks};
                            default: begin
                                if (saved_address >= 20'h40 && saved_address < 20'h60)
                                    debug_read_data <= page_map[saved_address[4:1] * 16 +: 16];
                                else
                                    debug_error <= 1'b1;
                            end
                        endcase
                    end
                end else begin
                    case (saved_address[19:16])
                        4'h1: debug_read_data <= model_host_data;
                        4'h2: begin
                            debug_read_data <= socket_host_data;
                            debug_error <= saved_write;
                        end
                        4'h3: begin
                            debug_read_data <= model_trace_data;
                            debug_error <= saved_write || saved_address[15];
                        end
                        4'h4: begin
                            debug_read_data <= socket_trace_data;
                            debug_error <= saved_write || saved_address[15];
                        end
                        4'h6: begin
                            // Writes were taken at stage 1 (stim_write).
                            debug_read_data <= socket_stim_host_data;
                            debug_error <= saved_address[15:10] != 0;
                        end
                        default: debug_error <= 1'b1;
                    endcase
                end
            end
        endcase
    end
endmodule
