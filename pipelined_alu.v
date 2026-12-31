//------------------------------------------------------------------------------
// pipelined_alu.v
// 8-bit, 16-operation ALU. Three pipeline registers, one operation per cycle.
//
//   Stage 1: register operands, decode opcode into control signals
//   Stage 2: execute (shared adder, multiplier, divider, logic, shifter)
//   Stage 3: compute the zero flag and register all outputs
//
// An operation sampled on clock edge N is visible to logic sampling on edge N+3.
//
// result[15:0]:
//   MUL        : full unsigned 16-bit product
//   DIV        : {remainder[7:0], quotient[7:0]}, unsigned
//   all others : {8'h00, result[7:0]}
//
// Divide by zero: quotient = 8'hFF, remainder = a, div_by_zero = 1.
//------------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module pipelined_alu (
    input  wire        clk,
    input  wire        rst_n,        // synchronous, active low
    input  wire        in_valid,
    input  wire [3:0]  opcode,
    input  wire [7:0]  a,
    input  wire [7:0]  b,            // shifts use b[2:0]
    output reg         out_valid,
    output reg  [15:0] result,
    output reg         zero,         // MUL: whole product is 0, others: result[7:0] is 0
    output reg         negative,     // result[7]; 0 for MUL and DIV (unsigned)
    output reg         carry,        // ADD/INC: carry out, SUB/DEC: borrow
    output reg         overflow,     // signed overflow of ADD/SUB/INC/DEC
    output reg         div_by_zero
);
    localparam [3:0]
        OP_ADD  = 4'h0, OP_SUB  = 4'h1, OP_MUL  = 4'h2, OP_DIV  = 4'h3,
        OP_AND  = 4'h4, OP_OR   = 4'h5, OP_XOR  = 4'h6, OP_NOT  = 4'h7,
        OP_NAND = 4'h8, OP_NOR  = 4'h9, OP_XNOR = 4'hA, OP_SLL  = 4'hB,
        OP_SRL  = 4'hC, OP_SRA  = 4'hD, OP_INC  = 4'hE, OP_DEC  = 4'hF;

    localparam [2:0]
        U_ADD = 3'd0, U_MUL = 3'd1, U_DIV = 3'd2, U_LOGIC = 3'd3, U_SHIFT = 3'd4;

    //--------------------------------------------------------------------------
    // Stage 1: decode and input registration
    //--------------------------------------------------------------------------
    // One adder serves ADD, SUB, INC and DEC by choosing operand 2 and carry in:
    //   ADD: a + b + 0    SUB: a + ~b + 1    INC: a + 0 + 1    DEC: a + FF + 0
    reg [2:0] unit_d;
    reg [7:0] addend_d;
    reg       cin_d;
    reg       borrow_d;

    always @(*) begin
        unit_d   = U_ADD;
        addend_d = b;
        cin_d    = 1'b0;
        borrow_d = 1'b0;
        case (opcode)
            OP_ADD: ;
            OP_SUB: begin addend_d = ~b;    cin_d = 1'b1; borrow_d = 1'b1; end
            OP_INC: begin addend_d = 8'h00; cin_d = 1'b1; end
            OP_DEC: begin addend_d = 8'hFF; borrow_d = 1'b1; end
            OP_MUL: unit_d = U_MUL;
            OP_DIV: unit_d = U_DIV;
            OP_SLL, OP_SRL, OP_SRA: unit_d = U_SHIFT;
            default: unit_d = U_LOGIC;
        endcase
    end

    reg       s1_valid;
    reg [3:0] s1_op;
    reg [2:0] s1_unit;
    reg [7:0] s1_a, s1_b, s1_addend;
    reg       s1_cin, s1_borrow;

    always @(posedge clk) begin
        if (!rst_n) begin
            s1_valid  <= 1'b0;
            s1_op     <= 4'h0;
            s1_unit   <= U_ADD;
            s1_a      <= 8'h00;
            s1_b      <= 8'h00;
            s1_addend <= 8'h00;
            s1_cin    <= 1'b0;
            s1_borrow <= 1'b0;
        end else begin
            s1_valid  <= in_valid;
            s1_op     <= opcode;
            s1_unit   <= unit_d;
            s1_a      <= a;
            s1_b      <= b;
            s1_addend <= addend_d;
            s1_cin    <= cin_d;
            s1_borrow <= borrow_d;
        end
    end

    //--------------------------------------------------------------------------
    // Stage 2: execute
    //--------------------------------------------------------------------------
    // Adder
    wire [8:0] sum     = {1'b0, s1_a} + {1'b0, s1_addend} + {8'h00, s1_cin};
    wire       add_ovf = (s1_a[7] == s1_addend[7]) && (sum[7] != s1_a[7]);

    // Divider: combinational restoring division, returns {remainder, quotient}.
    // With d = 0 the algorithm itself yields quotient FF and remainder n.
    function [15:0] divide;
        input [7:0] n;
        input [7:0] d;
        reg   [8:0] rem;
        reg   [7:0] quo;
        integer     i;
        begin
            rem = 9'd0;
            quo = 8'd0;
            for (i = 7; i >= 0; i = i - 1) begin
                rem = {rem[7:0], n[i]};
                if (rem >= {1'b0, d}) begin
                    rem    = rem - {1'b0, d};
                    quo[i] = 1'b1;
                end
            end
            divide = {rem[7:0], quo};
        end
    endfunction

    // Logic unit
    reg [7:0] logic_res;
    always @(*)
        case (s1_op)
            OP_AND:  logic_res = s1_a & s1_b;
            OP_OR:   logic_res = s1_a | s1_b;
            OP_XOR:  logic_res = s1_a ^ s1_b;
            OP_NOT:  logic_res = ~s1_a;
            OP_NAND: logic_res = ~(s1_a & s1_b);
            OP_NOR:  logic_res = ~(s1_a | s1_b);
            OP_XNOR: logic_res = ~(s1_a ^ s1_b);
            default: logic_res = 8'h00;
        endcase

    // Shifter
    wire signed [7:0] sra_res = $signed(s1_a) >>> s1_b[2:0];
    reg         [7:0] shift_res;
    always @(*)
        case (s1_op)
            OP_SLL:  shift_res = s1_a << s1_b[2:0];
            OP_SRL:  shift_res = s1_a >> s1_b[2:0];
            default: shift_res = sra_res;
        endcase

    // Result select
    reg [15:0] exec_res;
    always @(*)
        case (s1_unit)
            U_ADD:   exec_res = {8'h00, sum[7:0]};
            U_MUL:   exec_res = s1_a * s1_b;
            U_DIV:   exec_res = divide(s1_a, s1_b);
            U_LOGIC: exec_res = {8'h00, logic_res};
            default: exec_res = {8'h00, shift_res};
        endcase

    reg        s2_valid;
    reg [15:0] s2_result;
    reg        s2_is_mul, s2_negative, s2_carry, s2_overflow, s2_dbz;

    always @(posedge clk) begin
        if (!rst_n) begin
            s2_valid    <= 1'b0;
            s2_result   <= 16'h0000;
            s2_is_mul   <= 1'b0;
            s2_negative <= 1'b0;
            s2_carry    <= 1'b0;
            s2_overflow <= 1'b0;
            s2_dbz      <= 1'b0;
        end else begin
            s2_valid    <= s1_valid;
            s2_result   <= exec_res;
            s2_is_mul   <= (s1_unit == U_MUL);
            s2_negative <= exec_res[7] & (s1_unit != U_MUL) & (s1_unit != U_DIV);
            s2_carry    <= (s1_unit == U_ADD) & (sum[8] ^ s1_borrow);
            s2_overflow <= (s1_unit == U_ADD) & add_ovf;
            s2_dbz      <= (s1_unit == U_DIV) & (s1_b == 8'h00);
        end
    end

    //--------------------------------------------------------------------------
    // Stage 3: output registration
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            out_valid   <= 1'b0;
            result      <= 16'h0000;
            zero        <= 1'b0;
            negative    <= 1'b0;
            carry       <= 1'b0;
            overflow    <= 1'b0;
            div_by_zero <= 1'b0;
        end else begin
            out_valid   <= s2_valid;
            result      <= s2_result;
            zero        <= (s2_result[7:0] == 8'h00) &&
                           (!s2_is_mul || s2_result[15:8] == 8'h00);
            negative    <= s2_negative;
            carry       <= s2_carry;
            overflow    <= s2_overflow;
            div_by_zero <= s2_dbz;
        end
    end
endmodule

`default_nettype wire
