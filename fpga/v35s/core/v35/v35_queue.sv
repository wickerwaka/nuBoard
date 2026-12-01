`timescale 1ns/1ps

// V35 prefetch queue: a self-contained byte FIFO.
//
// The decoder pops bytes from the head (`pop_n`), flushes the queue on a transfer (loading the
// new stream's offset) and can suspend prefetching. The bus unit samples `fetch_req` once a
// clock, at the end of tick A, and reports a fetch's start (`fetch_go`) and its word's delivery
// (`dlv_v`). An odd fetch address fetches the whole word and drops the low byte.
//
// The request line is driven from the occupancy `ob` (bytes fetched and not yet released by the
// loader): it is up while the occupancy after this clock's releases is at most 4, and held low on
// a flush, for the four clocks after it, and while suspended.
//
// Two ticks: tick A (ce_a) computes the window, the counts after delivery and pops, and the
// request line; the ce_a update reads tick A's inputs through registers captured at ce_b.
module v35_queue
    import v35_front_pkg::*;
(
    input  wire        clk,
    input  wire        reset_n,
    input  wire        ce_a,
    input  wire        ce_b,
    // the bus unit
    output wire        fetch_req,       // request a fetch (a level, sampled at the end of tick A)
    output wire [19:0] fetch_addr,      // {PS, 0} + prefetch pointer
    input  wire        fetch_go,        // a fetch issued now
    input  wire        dlv_v,           // a fetch's word is delivered now
    input  wire [15:0] dlv_data,
    // the delivered word's byte tags (high byte's, low byte's): stored beside each byte, opaque
    // to the queue (the loader forms and reads them)
    input  wire [2*QTAG_W-1:0] dlv_tag,
    // the decoder
    output wire [7:0]  vb0, vb1,        // the head window, this clock's delivery bypassed in
    output wire [2:0]  avail,           // valid bytes in the window, this clock's delivery included
    output reg  [15:0] hip,             // the head byte's offset in PS (the instruction pointer)
    output wire [2:0]  stored,          // the bytes stored (not this clock's delivery)
    // registered queue state read by the loader's head-byte decode: the first stored byte, the
    // in-flight word's parity
    output wire [7:0]  h_q0,
    output wire        h_odd,
    output wire [QTAG_W-1:0] h_q0t,     // the first stored byte's tag
    // next values (tick B: what the coming ce_a loads) of the stored count, the in-flight word's
    // parity and the discard of a flushed word in flight
    output wire [2:0]  stored_nx,
    output wire        odd_nx,
    output wire        discard_nx,
    input  wire [1:0]  pop_n,           // bytes leaving the head this clock, 0 to 2 (tick A)
    input  wire        flush,           // clear the queue, the stream from flush_addr (tick A)
    input  wire [15:0] flush_addr,      // the new stream's offset (the EU's flush target)
    input  wire [15:0] reset_ip,        // in reset: the first fetch's offset
    input  wire        susp,            // suspend prefetch: the request line held low (tick A)
    // the bytes released from the occupancy this clock (tick A)
    input  wire [2:0]  rls,
    // occupancy compares for the bus unit's pacing: this clock's after its releases (tick A) and
    // the next clock's before them (tick B), with and without a delivery
    output v35_lvq_t   lv_q,
    output v35_lvn_t   lv_nx,
    input  wire [19:0] ps_base,         // {PS, 0} (after this clock's far transfer)
    // Translation table (secure mode): 256 bytes written from the load port at any fabric clock
    // (tt_we writes tt_d at tt_a). `tq` is the table's reading of the window's first two bytes
    // (vb0 in [7:0], vb1 in [15:8]), read one tick early. dlv_nx is the bus unit's datum
    // register's D: the delivered word as the coming ce_a leaves it in dlv_data
    input  wire [15:0] dlv_nx,
    input  wire        tt_we,
    input  wire [7:0]  tt_a,
    input  wire [7:0]  tt_d,
    output wire [15:0] tq
);
    // Storage: seven bytes. The occupancy never exceeds 7 (a fetch starts at most at 5).
    localparam int QN = QUEUE_BYTES + 1;
    wire [2:0]  rd = {1'b0, pop_n};

    // ------------------------------------------------------------ registered state
    reg [7:0]  q [0:QN-1];
    reg [2:0]  cnt = 3'd0;
    reg [15:0] pfp = 16'd0;
    initial hip = 16'd0;
    reg        inflight = 1'b0;
    reg        discard = 1'b0;
    reg        odd = 1'b0;
    reg [QTAG_W-1:0] q_t [0:QN-1];

    integer i;
    initial for (i = 0; i < QN; i = i + 1) q[i] = 8'h00;
    initial for (i = 0; i < QN; i = i + 1) q_t[i] = '0;

    // ------------------------------------------------------------ the delivery
    wire       arrive = dlv_v && !discard;
    wire [7:0] a0 = odd ? dlv_data[15:8] : dlv_data[7:0];
    wire [7:0] a1 = dlv_data[15:8];
    // the window: the stored bytes, then the delivered ones
    wire [2:0] n_arr = !arrive ? 3'd0 : (odd ? 3'd1 : 3'd2);
    wire [3:0] cnt_s = {1'b0, cnt};
    wire [3:0] avail_w = cnt_s + {1'b0, n_arr};
    assign avail = avail_w > 4'd7 ? 3'd7 : avail_w[2:0];
    assign stored = cnt;
    assign h_q0 = q[0];
    assign h_odd = odd;
    assign h_q0t = q_t[0];
    wire [QTAG_W-1:0] a0t = odd ? dlv_tag[QTAG_W +: QTAG_W] : dlv_tag[0 +: QTAG_W];
    wire [QTAG_W-1:0] a1t = dlv_tag[QTAG_W +: QTAG_W];

    function automatic logic [7:0] seqb(input logic [3:0] k);
        if (k < {1'b0, cnt})
            seqb = q[k[2:0]];
        else if (k == cnt_s)
            seqb = a0;
        else
            seqb = a1;
    endfunction
    function automatic logic [QTAG_W-1:0] seqt(input logic [3:0] k);
        if (k < {1'b0, cnt})
            seqt = q_t[k[2:0]];
        else if (k == cnt_s)
            seqt = a0t;
        else
            seqt = a1t;
    endfunction
    assign vb0 = seqb(4'd0);
    assign vb1 = seqb(4'd1);

    // ------------------------------------------------------------ tick A: the request line
    reg  [2:0] flw = 3'd0;              // clocks of the post-flush wait left
    // The occupancy: bytes fetched and not released, this clock's delivery not yet counted (two's
    // complement). Each clock it gains the delivered bytes and loses the releases; a flush
    // empties it.
    reg  signed [4:0] ob = 5'sd0;
    wire signed [4:0] n_ab = {2'b00, n_arr};
`ifndef SYNTHESIS
    wire signed [4:0] occ = ob + n_ab - $signed({2'b00, rls});
`endif
    // The line: the occupancy after this clock's releases at most 4; lv_q.r5 allows 5 on the
    // clock after a fetch's last clock (the bus unit decides whether to use it). None during the
    // flush wait or while suspended.
    // On the flush's own clock a back-to-back fetch of the old stream may still start (r5); its
    // word is discarded (`fdb`: a flushed stream's back-to-back fetch in flight, the line low while
    // it runs) and the target's fetch waits three clocks after its delivery (flw reloaded with 2).
    reg        fdb = 1'b0;
    wire       pv = !flush && flw == 3'd0 && !fdb;
    wire       pvf = flush && flw == 3'd0 && !fdb;
    // The compares are formed without the sum: `occ <= T` is `rls >= ob + n_ab - T`, and the
    // right-hand side is computed in tick B from the next values of ob and odd and registered at
    // ce_a, once for no delivery (`*n`) and once for a delivered word (`*a`); the delivery
    // selects. A bound is kept as {<= 0, > 7, its low three bits} (`v35_qk_t`).
    typedef struct packed {
        logic       z, b;
        logic [2:0] v;
    } v35_qk_t;
    function automatic v35_qk_t qk_f(input logic signed [5:0] k);
        qk_f.z = k <= 6'sd0;
        qk_f.b = k > 6'sd7;
        qk_f.v = k[2:0];
    endfunction
    function automatic logic qge(input logic [2:0] r, input v35_qk_t k);
        qge = k.z || (!k.b && r >= k.v);
    endfunction
    v35_qk_t   k4n, k4a, k5a, kfn, kfa;
    wire       le4 = arrive ? qge(rls, k4a) : qge(rls, k4n);
    assign fetch_req = pv && le4 && !susp;
    assign lv_q.r5 = (pv || pvf) && qge(rls, k5a) && arrive && !susp;
    assign lv_q.c4 = pv && le4;
    assign lv_q.cf = pv && (arrive ? qge(rls, kfa) : qge(rls, kfn));
    assign lv_q.nrl = rls == 3'd0;
    // The stream's segment base ({PS, 0}) is held here, loaded the clock after a flush: a fetch
    // of the old stream issued up to and on the flush's clock goes out at the old PS, even though
    // a far transfer writes PS before its flush.
    reg  [19:0] fps = 20'hFFFF0;
    wire [19:0] fa_n = fps + {4'd0, pfp};
    assign fetch_addr = fa_n;
`ifndef SYNTHESIS
    // the direct arithmetic: the reference of `+v35_chk`
    wire       freq_x = !flush && flw == 3'd0 && !fdb && !susp && $signed(ob + n_ab - $signed({2'b00, rls})) <= 5'sd4;
    wire [15:0] pfp_x = pfp;
    wire [19:0] faddr_x = fps + {4'd0, pfp_x};
`endif

    // ------------------------------------------------------------ the ce_b registers
    reg  [2:0]  rd_r = 3'd0;
    reg         flush_r = 1'b0, go_r = 1'b0;
    reg  [15:0] faddr_r = 16'd0;
    always @(posedge clk) begin
        if (ce_b) begin
            rd_r <= rd;
            flush_r <= flush;
            rls_r <= rls;
            go_r <= fetch_go;
            faddr_r <= flush_addr;
        end
    end

    // ------------------------------------------------------------ next state (ce_a)
    wire [2:0]  reads = rd_r;
    wire [3:0]  cnt_e = flush_r ? 4'd0 : avail_w - {1'b0, reads};
    wire [15:0] pfp_g = flush_r ? faddr_r : pfp;
    assign stored_nx = cnt_e[2:0];
    wire        unused_e3 = cnt_e[3];    // never set (the chk's overflow test reads it)
    assign odd_nx = go_r ? pfp_g[0] : odd;
    wire        fdb_nx = (go_r && flush_r) ? 1'b1 : dlv_v ? 1'b0 : fdb;
    wire [2:0]  flw_nx = flush_r ? 3'd4 : (fdb && dlv_v) ? 3'd2 : flw != 3'd0 ? flw - 3'd1 : 3'd0;
    wire       pv_nx = flw_nx == 3'd0 && !fdb_nx;          // the flush wait over on the next clock
    // the occupancy on the next clock before its releases, and its compares
    reg  [2:0]  rls_r = 3'd0;
    wire signed [4:0] ob_nx = flush_r ? 5'sd0 : ob + n_ab - $signed({2'b00, rls_r});
    wire signed [4:0] ar_nx = odd_nx ? 5'sd1 : 5'sd2;      // a delivered word's bytes then
    function automatic v35_lvc_t lvc_f(input logic signed [4:0] o, input logic dl);
        lvc_f.c4 = pv_nx && o <= 5'sd4;
        lvc_f.c5 = pv_nx && o <= 5'sd5;
        lvc_f.cf = pv_nx && o + ar_nx <= 5'sd5;
        lvc_f.b4 = dl && o <= 5'sd4;
        lvc_f.lt3 = o < 5'sd3;
        lvc_f.lt2 = o < 5'sd2;
    endfunction
    assign lv_nx.n = lvc_f(ob_nx, 1'b0);
    // the bounds as the coming ce_a leaves ob and odd (in reset: ob 0, odd 0)
    function automatic logic [24:0] qkb_f(input logic signed [4:0] o, input logic signed [4:0] ar);
        logic signed [5:0] sn, sa, a6;
        sn = {o[4], o};
        a6 = {ar[4], ar};
        sa = sn + a6;
        qkb_f = {qk_f(sn - 6'sd4),             // k4n
                 qk_f(sa - 6'sd4),             // k4a
                 qk_f(sa - 6'sd5),             // k5a
                 qk_f(sn + a6 - 6'sd5),        // kfn
                 qk_f(sa + a6 - 6'sd5)};       // kfa
    endfunction
    wire [24:0] qkb_nx = qkb_f(ob_nx, ar_nx);
    localparam logic [24:0] QKB_RST = qkb_f(5'sd0, 5'sd2);
    initial {k4n, k4a, k5a, kfn, kfa} = QKB_RST;
    assign lv_nx.a = discard_nx ? lvc_f(ob_nx, 1'b0) : lvc_f(ob_nx + ar_nx, 1'b1);
    assign discard_nx = go_r ? flush_r : (flush_r && inflight && !dlv_v) ? 1'b1 : dlv_v ? 1'b0
                      : discard;
    always @(posedge clk) begin
        if (!reset_n) begin
            cnt <= 3'd0;
            ob <= 5'sd0;
            {k4n, k4a, k5a, kfn, kfa} <= QKB_RST;
            flw <= 3'd0;
            pfp <= reset_ip;
            fps <= ps_base;
            hip <= reset_ip;
            inflight <= 1'b0;
            discard <= 1'b0;
            fdb <= 1'b0;
            odd <= 1'b0;
        end else if (ce_a) begin
            for (i = 0; i < QN; i = i + 1) begin
                q[i] <= seqb(4'(i) + {1'b0, reads});
                q_t[i] <= seqt(4'(i) + {1'b0, reads});
            end
            cnt <= stored_nx;
            ob <= ob_nx;
            {k4n, k4a, k5a, kfn, kfa} <= qkb_nx;
            // the flush wait: the line low four clocks after the flush's
            flw <= flw_nx;
            fdb <= fdb_nx;
            // the head's offset: a flush's target, else counted by the pops
            hip <= flush_r ? faddr_r : hip + {13'd0, reads};
            if (flush_r)
                fps <= ps_base;
            if (go_r) begin
                inflight <= 1'b1;
                odd <= pfp_g[0];
                // the old stream's continuation granted on the flush's clock: its word
                // discarded, the stream from the flush's offset
                pfp <= flush_r ? faddr_r : (pfp_g | 16'd1) + 16'd1;
                discard <= flush_r;
            end else begin
                if (dlv_v)
                    inflight <= 1'b0;
                if (flush_r)
                    pfp <= faddr_r;
                if (dlv_v)
                    discard <= 1'b0;
                if (flush_r && inflight && !dlv_v)
                    discard <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------------ the translation table
    // Two copies of the 256 x 8 table (one read port each), written together. No initial
    // contents and no reset: an unloaded table is whatever the block RAM powers up with. The read
    // addresses are the next clock's head bytes, formed in tick B from the next values of the
    // queue state and the datum register's D, and registered at ce_a, so `tq` is
    // {T[vb1], T[vb0]} through the whole of the next clock.
    reg [7:0]  tt0 [0:255];
    reg [7:0]  tt1 [0:255];
    reg [7:0]  tq0, tq1;                // the read ports' registers (the block RAM's own)
    always @(posedge clk) begin
        if (tt_we) begin
            tt0[tt_a] <= tt_d;
            tt1[tt_a] <= tt_d;
        end
    end
    wire [7:0] dn0 = odd_nx ? dlv_nx[15:8] : dlv_nx[7:0];      // the next clock's a0
    wire [7:0] tn0 = stored_nx != 3'd0 ? seqb({1'b0, reads}) : dn0;
    wire [7:0] tn1 = stored_nx > 3'd1 ? seqb(4'd1 + {1'b0, reads})
                   : stored_nx == 3'd1 ? dn0 : dlv_nx[15:8];
    always @(posedge clk) begin
        if (ce_a) begin
            tq0 <= tt0[tn0];
            tq1 <= tt1[tn1];
        end
    end
    assign tq = {tq1, tq0};

`ifndef SYNTHESIS
    // +v35_diag: more than seven bytes held
    reg diag = 1'b0;
    reg ovf = 1'b0;
    initial diag = $test$plusargs("v35_diag");
    always @(posedge clk) begin
        if (reset_n && ce_a && !ovf && cnt_e > 4'(QN)) begin
            ovf <= 1'b1;
            if (diag)
                $display("v35: queue overflow");
        end
    end
    // +v35_qdbg=FILE: the queue's state each clock
    integer qfd = 0;
    string qfn;
    integer qt = 0;
    initial if ($value$plusargs("v35_qdbg=%s", qfn)) qfd = $fopen(qfn, "w");
    always @(posedge clk) begin
        if (qfd != 0 && reset_n && ce_a) begin
            $fdisplay(qfd, "q %0d cnt %0d inf %0d dlv %0d rd %0d occ %0d req %0d susp %0d go %0d rls %0d",
                      qt, cnt, inflight, dlv_v, rd_r, $signed(occ), fetch_req, susp, go_r, rls);
            qt <= qt + 1;
        end
    end
    // +v35_chk: the ce_b registers against their sources at ce_a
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
            if (rd_r !== rd || flush_r !== flush || go_r !== fetch_go || faddr_r !== flush_addr || rls_r !== rls
                || fetch_req !== freq_x || fetch_addr !== faddr_x
                || cnt_e > 4'(QN)) begin
                chk_n = chk_n + 1;
                if (chk_n <= 20)
                    $display("v35 chk: queue: a tick A input changed in tick B at %0t", $time);
            end
        end
    end
    // the registered bounds against the direct arithmetic, every clock
    integer tqk_n = 0;
    wire signed [4:0] occ_x = occ;
    always @(posedge clk) begin
        if (chk_ck && reset_n
            && (fetch_req !== (pv && occ_x <= 5'sd4 && !susp)
                || lv_q.r5 !== ((pv || pvf) && occ_x <= 5'sd5 && dlv_v && !discard && !susp)
                || lv_q.c4 !== (pv && occ_x <= 5'sd4)
                || lv_q.cf !== (pv && occ_x + (odd ? 5'sd1 : 5'sd2) <= 5'sd5))) begin
            tqk_n = tqk_n + 1;
            if (tqk_n <= 20)
                $display("v35 chk: queue: the registered bounds off the count at %0t", $time);
        end
    end
    final if (chk_on && tqk_n != 0)
        $display("v35 chk: queue: %0d clocks with the bounds off the count", tqk_n);
    final if (chk_on && chk_n != 0)
        $display("v35 chk: queue: %0d changes in tick B", chk_n);
    // +v35_chk at ce_b (where the loader registers its reading): each valid head byte's table
    // reading against the memory
    integer ttc_n = 0;
    always @(posedge clk) begin
        if (chk_ck && reset_n && ce_b
            && ((avail != 3'd0 && tq0 !== tt0[vb0]) || (avail > 3'd1 && tq1 !== tt1[vb1])
                || tt0[vb0] !== tt1[vb0] || tt0[vb1] !== tt1[vb1])) begin
            ttc_n = ttc_n + 1;
            if (ttc_n <= 20)
                $display("v35 chk: queue: the table's reading off the head bytes at %0t", $time);
        end
    end
    final if (chk_on && ttc_n != 0)
        $display("v35 chk: queue: %0d clocks with the table's reading off the head bytes", ttc_n);
    /* verilator lint_on BLKSEQ */
`endif
endmodule
