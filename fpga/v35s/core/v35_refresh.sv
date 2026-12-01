`timescale 1ns/1ps

// V35S refresh controller.
//
// A free-running 7-bit counter: a refresh request is the rising edge of counter bit RFT + 3
// (a period of 16 << RFT clocks), compared every clock against the previous clock's selected
// bit, so a write of RFT that selects a bit already high while the old one was low raises a
// request at once. A request is raised only with RFEN set and none pending (a period elapsing
// meanwhile is not counted twice); it clears when the arbiter starts the refresh cycle. An RFM
// store takes effect FIT_RFM_DELAY clocks after its issue: RFEN, RFT and, through
// rfm_load/rfm_value, the bus unit's refresh cycle length RFW. Clearing RFEN drops a pending
// request.
//
// `ce` marks the end of a CPU clock; the registers hold the state at the end of the last clock.
// Phase R is combinational from them (`pending`, `rfm_load`, `rfm_value`, `state_r`); the
// clock's phase X inputs (`start`, `wr`) give the end-of-clock state.
module v35_refresh #(
    parameter int STATE_W = 24              // $bits(v35_rst_t), checked below
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        ce,                  // end of a CPU clock

    input  wire        en,                  // the controller runs at all; off, no RFM store reaches the bus unit
    input  wire [7:0]  rfm,                 // RFM at reset (RFEN, RFT)
    input  wire [6:0]  init_counter,        // the counter at clock 0

    // phase X
    input  wire        start,               // the arbiter starts the refresh cycle
    input  wire        wr,                  // the EU's RFM store issued ...
    input  wire [7:0]  wr_value,            // ... with this value

    // phase R
    output wire        pending,             // a refresh request is pending
    output wire        rfm_load,            // an RFM write takes effect (the bus unit's RFW)
    output wire [7:0]  rfm_value,
    output wire [STATE_W-1:0] state_r,      // after R
    output wire [STATE_W-1:0] state_e       // the end of the clock
`ifdef V35S_STATE_DUMP
    ,
    output wire [STATE_W-1:0] state_dump    // as registered at the last ce
`endif
);
    // FIT_REFRESH_INTERVAL: clocks per refresh period at RFT=0. FIT_RFM_DELAY: clocks from an
    // RFM store's issue to its effect.
    localparam int FIT_REFRESH_INTERVAL = 16;
    localparam int FIT_RFM_DELAY = 3;

    // RFM.RFEN; RFM.RFT is bits 1-0
    function automatic logic v35_refresh_on(input logic [7:0] value);
        v35_refresh_on = value[4];
    endfunction

    // the counter bit of the half interval: refresh_interval = 16 << RFT, bit 3 + RFT
    localparam int BIT0 = $clog2(FIT_REFRESH_INTERVAL) - 1;

    typedef struct packed {
        logic [6:0] counter;        // the clock just ended
        logic       prev_v;         // prev_bit is set (not on clock 0) ...
        logic       prev_bit;       // ... the selected bit on the last clock
        logic [1:0] rft;            // RFM.RFT
        logic       on;             // RFM.RFEN
        logic       pending;        // a request is pending
        logic       wv;             // an RFM store waits to take effect ...
        logic [1:0] w_off;          // ... in w_off clocks
        logic [7:0] w_value;        // ... with this value
    } v35_rst_t;

`ifndef SYNTHESIS    // elaboration checks ($error is not synthesisable everywhere)
    generate
    if ($bits(v35_rst_t) != STATE_W) begin : g_state_width
        $error("v35_refresh: the state is %0d bits, STATE_W %0d", $bits(v35_rst_t), STATE_W);
    end
    if (BIT0 + 3 > 6 || (1 << (BIT0 + 1)) != FIT_REFRESH_INTERVAL
            || FIT_RFM_DELAY < 1 || FIT_RFM_DELAY > 3) begin : g_fit
        $error("v35_refresh: refresh_interval or rfm_delay out of the controller's range");
    end
    endgenerate
`endif

    v35_rst_t r;                            // the end of the last clock
    v35_rst_t s_r, s_e;
    logic     load;
    logic [7:0] lval;

    always_comb begin
        v35_rst_t s;
        logic bit_, rise;
        s = r;
        load = 1'b0;
        lval = 8'd0;
        s.counter = r.counter + 7'd1;
        if (s.wv) begin
            s.w_off = r.w_off - 2'd1;
            if (s.w_off == 2'd0 && en) begin
                // the RFM store takes effect: RFEN, RFT, the bus unit's RFW
                load = 1'b1;
                lval = r.w_value;
                s.on = v35_refresh_on(r.w_value);
                s.rft = r.w_value[1:0];
                if (!s.on)
                    s.pending = 1'b0;
                s.wv = 1'b0;
                s.w_off = 2'd0;
                s.w_value = 8'd0;
            end
        end
        // request on the selected bit's rising edge
        bit_ = s.counter[BIT0 + int'(s.rft)];
        rise = bit_ && s.prev_v && !s.prev_bit;
        s.prev_v = 1'b1;
        s.prev_bit = bit_;
        if (rise && s.on && en && !s.pending)
            s.pending = 1'b1;
        s_r = s;
    end

    // phase X: refresh start, RFM store (a process of its own: X reads phase R)
    always_comb begin
        v35_rst_t s;
        s = s_r;
        if (start)
            s.pending = 1'b0;
        if (wr && en) begin
            s.wv = 1'b1;
            s.w_off = 2'(FIT_RFM_DELAY);
            s.w_value = wr_value;
        end
        s_e = s;
    end

    assign pending = s_r.pending;
    assign rfm_load = load;
    assign rfm_value = lval;
    assign state_r = s_r;
    assign state_e = s_e;

    always @(posedge clk) begin
        if (!reset_n) begin
            r <= '0;
            r.counter <= init_counter - 7'd1;
            r.rft <= rfm[1:0];
            r.on <= en && v35_refresh_on(rfm);
        end else if (ce) begin
            r <= s_e;
        end
    end

`ifdef V35S_STATE_DUMP
    assign state_dump = r;
`endif
endmodule
