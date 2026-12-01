`timescale 1ns/1ps

// V35 effective-address unit, driven by the microinstruction's EA step (v35_ea_e). The address
// is the popped bytes and one add; combinational, in the datapath's second tick:
//   EA_DISP  the popped displacement (the direct [d16] forms)
//   EA_BI    the ModR/M mode's base (port A) + index (port B) + displacement (v35_ea_off)
// bp: the mode is BP-based (default segment SS). The sum goes to the address register; a
// request reads that register a word later (the assembler rejects a posting word with ea=BI),
// so the add never shares a tick with the 20-bit request address.
// Quartus 17.1 reads one import in a module header, so the imports sit in $unit scope
// verilator lint_off IMPORTSTAR
import v35_pkg::*;
import v35_fn_pkg::*;
// verilator lint_on IMPORTSTAR
module v35_ea
(
    input  v35_ea_e    step,
    input  wire [7:0]  modrm,
    input  wire [15:0] base,
    input  wire [15:0] index,
    input  wire [15:0] disp,
    output logic [15:0] off,
    output logic       bp
);
    wire unused = &{1'b0, modrm[5:3]};
    logic [15:0] o;
    logic b;
    always_comb begin
        o = v35_ea_off(modrm[7:6], modrm[2:0], base, modrm[2] ? 16'd0 : index, disp, b);
        case (step)
            EA_DISP: begin
                off = disp;
                bp = 1'b0;
            end
            EA_BI: begin
                off = o;
                bp = b;
            end
            default: begin
                off = 16'd0;
                bp = 1'b0;
            end
        endcase
    end
endmodule
