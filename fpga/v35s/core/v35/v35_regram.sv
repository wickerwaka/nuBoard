`timescale 1ns/1ps

// V35 register RAM: the eight register banks, which also serve as on-chip data RAM. 256 bytes
// as 128 x 8 even and odd halves, so a 16-bit register is one word and a byte register one
// half. A bank's 32 bytes hold the word registers at slot offsets 1Eh (AW) down to 10h (IY) and
// the segment registers at 0Eh (DS1) down to 08h (DS0); the word address is {RB, slot[4:1]}.
//
// Port A reads and writes (operand / result), port B reads (second operand, EA base, SP), port C
// reads for on-chip data cycles. Each read port has its own copy of the array, so every copy is
// a simple dual-port RAM (one write, one read). Writes land at ce_a, so a word reads what the
// words before it wrote. Reset contents: zero except PS = FFFFh in every bank.
module v35_regram (
    input  wire        clk,
    input  wire        ce_a,
    input  wire        ce_b,          // the CPU clock's second tick
    // port A: read address for the next clock, write (at ce_a)
    input  wire [6:0]  ra_next,     // {bank, slot[4:1]}, read at ce_b
    input  wire [6:0]  ra_early,    // read at ce_a: the next word's port A address
    input  wire [6:0]  rb_early,    // ... port B
    input  wire        wa_en,
    input  wire [6:0]  wa_addr,
    input  wire [1:0]  wa_be,       // byte enables {odd, even}
    input  wire [15:0] wa_data,
    output wire [15:0] ra_data,
    // port B: read address for the next clock
    input  wire [6:0]  rb_next,
    output wire [15:0] rb_data,
    // port C, on-chip data cycles: reads `oc_ra` at every ce_b; the data write lands at ce_b
    // (ce_a belongs to the EU's write) in every copy
    input  wire [6:0]  oc_ra,
    output wire [15:0] oc_rd,
    input  wire        oc_we,
    input  wire [6:0]  oc_wa,
    input  wire [1:0]  oc_be,
    input  wire [15:0] oc_wd,
    // save state: while frozen (no ce_a or ce_b) port C reads word `ss_a` on every fabric clock,
    // and `ss_rw` writes `ss_d` there through the on-chip side of the write port
    input  wire        frz,
    input  wire [6:0]  ss_a,
    input  wire [15:0] ss_d,
    input  wire        ss_rw
);
    reg [7:0] ae [0:127];           // port A's copy, even bytes
    reg [7:0] ao [0:127];           //               odd bytes
    reg [7:0] be [0:127];           // port B's copy
    reg [7:0] bo [0:127];
    reg [7:0] ce [0:127];           // port C's copy
    reg [7:0] co [0:127];
    reg [15:0] rc_d = 16'd0;
    // Ports A and B read twice per CPU clock. The ce_b read (ra_next) is what every tick-B
    // reader (sources, ALU, EA, write port) sees; no write lands between ce_b and the next ce_a,
    // so it is stable for all of tick B. The ce_a read (ra_early, the next word's address) stands
    // through tick A and is captured by the datapath at ce_b. Both reads are read-first; the
    // write landing on the ce_a edge is forwarded by the datapath.
    wire [6:0] ra_addr = ce_a ? ra_early : ra_next;
    wire [6:0] rb_addr = ce_a ? rb_early : rb_next;
    reg [15:0] ra_d = 16'd0;
    reg [15:0] rb_d = 16'd0;

    // PS (slot 0Ch: word 6 of every bank) = FFFFh, the rest 0
    localparam logic [15:0] PS_RESET = 16'hFFFF;
    integer i;
    initial begin
        for (i = 0; i < 128; i = i + 1) begin
            ae[i] = (i[3:0] == 4'd6) ? PS_RESET[7:0] : '0;
            ao[i] = (i[3:0] == 4'd6) ? PS_RESET[15:8] : '0;
            be[i] = (i[3:0] == 4'd6) ? PS_RESET[7:0] : '0;
            bo[i] = (i[3:0] == 4'd6) ? PS_RESET[15:8] : '0;
            ce[i] = (i[3:0] == 4'd6) ? PS_RESET[7:0] : '0;
            co[i] = (i[3:0] == 4'd6) ? PS_RESET[15:8] : '0;
        end
    end

    // One write port, owned by the EU at ce_a and by the on-chip data write at ce_b; while frozen
    // the on-chip side carries the save-state write.
    (* syn_keep = "true" *) wire       o_en = frz ? ss_rw : (ce_b && oc_we);
    (* syn_keep = "true" *) wire [6:0] o_wa = frz ? ss_a : oc_wa;
    (* syn_keep = "true" *) wire [1:0] o_be = frz ? 2'b11 : oc_be;
    (* syn_keep = "true" *) wire [15:0] o_wd = frz ? ss_d : oc_wd;
    wire       w_en = ce_a ? wa_en : o_en;
    wire [6:0] w_a = ce_a ? wa_addr : o_wa;
    wire [1:0] w_be = ce_a ? wa_be : o_be;
    wire [15:0] w_d = ce_a ? wa_data : o_wd;
    always_ff @(posedge clk) begin
        if (ce_a || ce_b || ss_rw) begin
            if (w_en && w_be[0]) begin
                ae[w_a] <= w_d[7:0];
                be[w_a] <= w_d[7:0];
                ce[w_a] <= w_d[7:0];
            end
            if (w_en && w_be[1]) begin
                ao[w_a] <= w_d[15:8];
                bo[w_a] <= w_d[15:8];
                co[w_a] <= w_d[15:8];
            end
        end
        if (ce_b || frz)
            rc_d <= {co[frz ? ss_a : oc_ra], ce[frz ? ss_a : oc_ra]};
        if (ce_a || ce_b) begin
            ra_d <= {ao[ra_addr], ae[ra_addr]};
            rb_d <= {bo[rb_addr], be[rb_addr]};
        end
    end

    assign ra_data = ra_d;
    assign rb_data = rb_d;
    assign oc_rd = rc_d;

endmodule
