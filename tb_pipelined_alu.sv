//------------------------------------------------------------------------------
// tb_pipelined_alu.sv
// Self-checking testbench with reference model, scoreboard, latency check and
// SVA. Plusargs: +EXHAUSTIVE (all 2^20 input combinations), +DUMP (VCD).
//------------------------------------------------------------------------------
`timescale 1ns/1ps

module tb_pipelined_alu;
    localparam int LATENCY  = 3;
    localparam int NUM_RAND = 5000;

    logic        clk = 0, rst_n = 0, in_valid = 0;
    logic [3:0]  opcode = 0;
    logic [7:0]  a = 0, b = 0;
    wire         out_valid, zero, negative, carry, overflow, div_by_zero;
    wire  [15:0] result;

    // Stimulus is driven with "<= #1" so it always changes just after the clock
    // edge; results then do not depend on simulator event ordering.
    always #5 clk = ~clk;

    pipelined_alu dut (.*);

    // Scoreboard entry: {cycle, opcode, a, b, result, z, n, c, v, dbz}
    typedef struct packed {
        logic [31:0] cycle;
        logic [3:0]  op;
        logic [7:0]  a, b;
        logic [15:0] result;
        logic        z, n, c, v, dbz;
    } entry_t;

    // Stored as plain vectors: Icarus does not support queues of structs.
    logic [$bits(entry_t)-1:0] sb [$];
    entry_t      e;
    int          errors = 0, checks = 0;
    logic [31:0] cycle = 0;
    int          op_count [16];

    task automatic fail(input string msg);
        errors++;
        if (errors <= 20) $display("[%0t] ERROR: %s", $time, msg);
    endtask

    // ------------------------------------------------------- reference model
    // Written with integer arithmetic and SystemVerilog operators, so it does
    // not share the RTL's adder trick or its division algorithm.
    function automatic entry_t model(input logic [3:0] op, input logic [7:0] x, y);
        entry_t m;
        int ux, uy, sx, sy, r, s;
        bit arith;
        ux = int'(x); uy = int'(y);
        sx = int'($signed(x)); sy = int'($signed(y));
        r = 0; s = 0; arith = 0;
        m = '0;
        case (op)
            4'h0: begin r = ux + uy; s = sx + sy; arith = 1; end
            4'h1: begin r = ux - uy; s = sx - sy; arith = 1; end
            4'h2: r = ux * uy;
            4'h3: r = (uy == 0) ? (ux * 256 + 255) : ((ux % uy) * 256 + ux / uy);
            4'h4: r = int'(x & y);
            4'h5: r = int'(x | y);
            4'h6: r = int'(x ^ y);
            4'h7: r = 255 - ux;
            4'h8: r = 255 - int'(x & y);
            4'h9: r = 255 - int'(x | y);
            4'hA: r = 255 - int'(x ^ y);
            4'hB: r = (ux * (1 << (uy % 8))) % 256;
            4'hC: r = ux / (1 << (uy % 8));
            4'hD: begin                                  // floor(sx / 2^n)
                r = sx;
                for (int n = 0; n < uy % 8; n++) r = (r - (r & 1)) / 2;
            end
            4'hE: begin r = ux + 1; s = sx + 1; arith = 1; end
            4'hF: begin r = ux - 1; s = sx - 1; arith = 1; end
        endcase
        m.op = op; m.a = x; m.b = y;
        m.result = (op == 4'h2 || op == 4'h3) ? r[15:0] : {8'h00, r[7:0]};
        m.z   = (op == 4'h2) ? (r == 0) : (r[7:0] == 0);
        m.n   = (op != 4'h2 && op != 4'h3) && r[7];
        m.c   = arith && (r < 0 || r > 255);
        m.v   = arith && (s < -128 || s > 127);
        m.dbz = (op == 4'h3) && (uy == 0);
        return m;
    endfunction

    // ------------------------------------------------- monitor / scoreboard
    always @(posedge clk) begin
        cycle <= cycle + 1;
        if (!rst_n) sb.delete();
        else begin
            if (out_valid === 1'bx) fail("out_valid is X");
            if (out_valid) begin
                if (sb.size() == 0) fail("unexpected out_valid");
                else begin
                    e = sb.pop_front();
                    checks++;
                    op_count[e.op]++;
                    if (result !== e.result ||
                        {zero, negative, carry, overflow, div_by_zero} !==
                        {e.z, e.n, e.c, e.v, e.dbz})
                        fail($sformatf("op=%h a=%h b=%h: got %h zncvd=%b%b%b%b%b, expected %h %b%b%b%b%b",
                             e.op, e.a, e.b, result, zero, negative, carry, overflow,
                             div_by_zero, e.result, e.z, e.n, e.c, e.v, e.dbz));
                    if (cycle - e.cycle != LATENCY)
                        fail($sformatf("latency %0d, expected %0d", cycle - e.cycle, LATENCY));
                end
            end
            if (in_valid) begin
                e = model(opcode, a, b);
                e.cycle = cycle;
                sb.push_back(e);
            end
        end
    end

    // ------------------------------------------------------------ assertions
    // Icarus Verilog does not support concurrent assertions; the scoreboard
    // above covers the same behaviour there.
`ifndef __ICARUS__
    // out_valid is in_valid delayed by exactly three cycles.
    logic [2:0] v_pipe = 0;
    always @(posedge clk) v_pipe <= rst_n ? {v_pipe[1:0], in_valid} : 3'b000;

    a_valid_align: assert property (@(posedge clk) disable iff (!rst_n)
        out_valid == v_pipe[2]) else fail("SVA: valid misaligned");
    a_reset_clears: assert property (@(posedge clk)
        !rst_n |=> !out_valid) else fail("SVA: out_valid after reset");
    a_dbz_result: assert property (@(posedge clk) disable iff (!rst_n)
        (out_valid && div_by_zero) |-> (result[7:0] == 8'hFF)) else fail("SVA: divide-by-zero result");
    a_known: assert property (@(posedge clk) disable iff (!rst_n)
        out_valid |-> !$isunknown(result)) else fail("SVA: X on result");
`endif

    // ---------------------------------------------------------------- stimulus
    task automatic drive(input logic [3:0] op, input logic [7:0] x, y);
        in_valid <= #1 1; opcode <= #1 op; a <= #1 x; b <= #1 y;
        @(posedge clk);
        in_valid <= #1 0;
    endtask

    task automatic drain(input string name);
        in_valid <= #1 0;
        repeat (LATENCY + 2) @(posedge clk);
        if (sb.size() != 0) begin
            fail($sformatf("%s: %0d results missing", name, sb.size()));
            sb.delete();
        end
        $display("  done: %-28s checks=%0d errors=%0d", name, checks, errors);
    endtask

    // Literal expected values: guards against a mistake in the model itself.
    task automatic known(input logic [3:0] op, input logic [7:0] x, y, input logic [15:0] r);
        drive(op, x, y);
        repeat (LATENCY - 1) @(posedge clk);
        #1;
        if (!out_valid || result !== r)
            fail($sformatf("known op=%h: got %h expected %h", op, result, r));
        @(posedge clk);
    endtask

    localparam logic [79:0] CORNERS = 80'h00_01_02_07_08_55_7F_80_AA_FF;

    initial begin
        foreach (op_count[i]) op_count[i] = 0;
        repeat (4) @(posedge clk);
        #1 if (out_valid !== 0 || result !== 0) fail("outputs not cleared by reset");
        rst_n <= #1 1;
        @(posedge clk);

        // 1. One hand-computed result per operation
        known(4'h0, 8'd200, 8'd100, 16'h002C);   // 300 mod 256
        known(4'h1, 8'd5,   8'd10,  16'h00FB);   // -5
        known(4'h2, 8'd255, 8'd255, 16'hFE01);   // 65025
        known(4'h3, 8'd100, 8'd7,   16'h020E);   // 14 remainder 2
        known(4'h3, 8'h2A,  8'd0,   16'h2AFF);   // divide by zero
        known(4'h4, 8'hF0,  8'h3C,  16'h0030);
        known(4'h5, 8'hF0,  8'h3C,  16'h00FC);
        known(4'h6, 8'hF0,  8'h3C,  16'h00CC);
        known(4'h7, 8'hF0,  8'h00,  16'h000F);
        known(4'h8, 8'hF0,  8'h3C,  16'h00CF);
        known(4'h9, 8'hF0,  8'h3C,  16'h0003);
        known(4'hA, 8'hF0,  8'h3C,  16'h0033);
        known(4'hB, 8'h81,  8'd1,   16'h0002);
        known(4'hC, 8'h81,  8'd1,   16'h0040);
        known(4'hD, 8'h81,  8'd1,   16'h00C0);
        known(4'hE, 8'hFF,  8'h00,  16'h0000);
        known(4'hF, 8'h00,  8'h00,  16'h00FF);
        drain("known answers");

        // 2. Every operation with every pair of corner values, back to back
        for (int op = 0; op < 16; op++)
            for (int i = 0; i < 10; i++)
                for (int j = 0; j < 10; j++)
                    drive(op[3:0], CORNERS[i*8 +: 8], CORNERS[j*8 +: 8]);
        drain("corner cross, all ops");

        // 3. Random operations with random idle cycles
        repeat (NUM_RAND) begin
            drive($urandom, $urandom, $urandom);
            if ($urandom_range(0, 3) == 0) repeat ($urandom_range(1, 4)) @(posedge clk);
        end
        drain("random with bubbles");

        // 4. Reset with 1, 2 and 3 operations in flight: all must be flushed
        for (int n = 1; n <= 3; n++) begin
            repeat (n) drive(4'h2, 8'hFF, 8'hFF);
            rst_n <= #1 0;
            repeat (2) @(posedge clk);
            #1 if (out_valid !== 0 || result !== 0) fail("reset did not clear outputs");
            rst_n <= #1 1;
            repeat (6) @(posedge clk);              // any stale valid is caught here
            drive(4'h0, 8'd1, 8'd2);
            repeat (LATENCY + 1) @(posedge clk);
        end
        drain("reset in flight");

        // 5. Optional: the complete input space
        if ($test$plusargs("EXHAUSTIVE")) begin
            for (int v = 0; v < (1 << 20); v++) drive(v[19:16], v[15:8], v[7:0]);
            drain("exhaustive 2^20");
        end

        foreach (op_count[i])
            if (op_count[i] == 0) fail($sformatf("opcode %0d never checked", i));
        $display("checks=%0d", checks);
        if (errors == 0) $display("TEST PASSED");
        else             $display("TEST FAILED: %0d errors", errors);
        $finish;
    end

    initial begin
        #100ms;
        $display("TEST FAILED: global timeout");
        $finish;
    end

    initial if ($test$plusargs("DUMP")) begin
        $dumpfile("tb_pipelined_alu.vcd");
        $dumpvars(0, tb_pipelined_alu);
    end
endmodule
