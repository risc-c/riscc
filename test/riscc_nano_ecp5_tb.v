`default_nettype none

// Feed both cores the same instruction stream, independent of control flow.
// Compare every active SRAM transaction and every architectural retirement.
module riscc_nano_ecp5_tb;
    localparam [15:0] START = 16'hffec;
    reg clk = 0, rst = 1;
    reg [15:0] rdata;
    wire [14:0] addr [0:1];
    wire [15:0] wdata [0:1];
    wire [1:0] mask [0:1];
    wire [1:0] oe_n, we, retired;
    wire [158:0] trace [0:1];
    always #5 clk = ~clk;

`define NANO_PORTS(N) \
    .clk(clk), .rst(rst), .irq(1'b0), .mem_rdata(rdata), .mem_addr(addr[N]), \
    .mem_oe_n(oe_n[N]), .mem_we(we[N]), .mem_wdata(wdata[N]), .mem_wmask(mask[N]), \
    .trace_valid(retired[N]), .trace_pc(trace[N][158:144]), .trace_ir(trace[N][143:128]), \
    .trace_r0(trace[N][15:0]), .trace_r1(trace[N][31:16]), \
    .trace_r2(trace[N][47:32]), .trace_r3(trace[N][63:48]), \
    .trace_r4(trace[N][79:64]), .trace_r5(trace[N][95:80]), \
    .trace_r6(trace[N][111:96]), .trace_r7(trace[N][127:112])
    riscc_nano #(.RESET_PC(START)) reference (`NANO_PORTS(0));
    riscc_nano_ecp5 #(.RESET_PC(START)) dut (`NANO_PORTS(1));
`undef NANO_PORTS

    integer count = 0;
    reg [15:0] instruction;
    reg [15:0] load_data;
    reg fetching = 1;
    always @(posedge clk) begin
        if (dut.rf_we && dut.port_a == dut.port_b)
            $fatal(1, "EBR collision at row %h (reset=%b)", dut.port_a, rst);
        if (!rst) begin
            if (oe_n[0] !== oe_n[1] || we[0] !== we[1] || retired[0] !== retired[1])
                $fatal(1, "cycle mismatch at instruction %0d (%h)", count, instruction);
            // Check the EBR tag sequence even on passes without RF writes.
            if (oe_n[0] && reference.bit_idx_q !== dut.tr_rf_lsb_i)
                $fatal(1, "bit position mismatch at %h: %d vs %d", instruction,
                       reference.bit_idx_q, dut.tr_rf_lsb_i);
            if ((!oe_n[0] || we[0]) && addr[0] !== addr[1])
                $fatal(1, "address mismatch at %h: %h vs %h", instruction, addr[0], addr[1]);
            if (we[0] && {mask[0], wdata[0]} !== {mask[1], wdata[1]})
                $fatal(1, "store mismatch at %h", instruction);
            if (retired[0] && trace[0] !== trace[1])
                $fatal(1, "retirement %0d: %h vs %h", count, trace[0], trace[1]);
        end
        if (!oe_n[0]) rdata <= fetching ? instruction : load_data;
        if (oe_n[0]) fetching <= 0;
    end

    task issue_with_data(input [15:0] word, input [15:0] data);
        integer cycles;
        begin
            instruction = word;
            load_data = data;
            fetching = 1;
            // Retirement is reported just after the next fetch request.
            // Change the stream at the end of EXEC, before that request.
            for (cycles = 0; cycles < 80 && !reference.tr_commit_i; cycles = cycles+1)
                @(negedge clk);
            if (cycles == 80) $fatal(1, "timeout at %h", word);
            @(negedge clk);
            count = count + 1;
        end
    endtask

    task issue(input [15:0] word);
        issue_with_data(word, 16'h5ac3 ^ (count * 16'h9e37));
    endtask

    integer i;
    initial begin
        // One synchronous reset edge, with unknown initial SRAM data.
        @(negedge clk);
        rst = 0;
        // Initialize every register before reading it; the portable RF has
        // no specified power-on contents. Cross PC wrap and test every page.
        for (i = 0; i < 8; i = i+1) issue({2'b10, i[2:0], 3'b000, i[7:0]});
        for (i = 0; i < 256; i = i+1) begin
            issue({8'hbf, i[7:0]});
            issue(16'hc7f9); // JMP R7
        end
        for (i = 0; i < 64; i = i+1) begin
            issue({2'b10, i[2:0], 3'b010, ~i[7:0]}); // ADDI
            issue({2'b01, i[2:0], i[5:3], i[6:0], 1'b1}); // ST
            issue({2'b01, i[2:0], i[5:3], i[6:0], 1'b0}); // LD
            issue({2'b11, i[2:0], i[5:3], 8'h58}); // STB
            issue({2'b11, i[2:0], i[5:3], 8'h50}); // LDB
            issue({2'b11, i[2:0], i[5:3], 5'b01000, i[2:0]}); // LDX
            issue({2'b11, i[2:0], i[5:3], 5'b00011, i[2:0]}); // SLTU
            issue({2'b11, i[2:0], i[5:3], 5'b00001, i[2:0]}); // SUB
            issue(16'h8701); // BEQZ backwards after subtraction
        end
        // Check both halves of LUI, and a load whose only set bit is bit 0.
        issue(16'h81ff);
        issue(16'h8702);
        issue(16'h8100);
        issue(16'h8702);
        issue(16'h8801); // R1 = 1 (high byte lane)
        issue_with_data(16'hc150, 16'h01ff); // LDB R0, [R1]
        issue(16'h8702);

        // Switch between lookahead and direct selection for every literal
        // value, including the wrap from bit 7 to bit 0 for LUI.
        for (i = 0; i < 256; i = i+1) begin
            issue({8'h81, i[7:0]}); // LUI R0
            issue(16'h8702);
            issue({8'h82, i[7:0]}); // ADDI R0
            issue_with_data(16'h4000, {i[7:0], ~i[7:0]});
            issue({8'h89, ~i[7:0]}); // LUI R1
            issue({8'h88, i[7:0]}); // Alternate the byte lane at [R1].
            issue_with_data(16'hc150, {~i[7:0], i[7:0]});
            issue({8'h81, i[7:0]});
            issue(16'hc158); // STB R0, [R1]
        end
        // Walk a single set bit through every load destination and read
        // it back through the store path before reusing the RF rows.
        for (i = 0; i < 128; i = i+1) begin
            issue_with_data({2'b01, i[6:4], 3'b000, 8'h00}, 16'h1 << i[3:0]);
            issue({2'b01, i[6:4], 3'b000, 8'h01});
            issue({2'b10, i[6:4], 3'b010, 8'hff});
        end

        // Interrupt a serial pass at each possible bit. A single reset
        // edge must restart both interleaved RF address streams at pair 0.
        for (i = 0; i < 16; i = i+1) begin
            instruction = 16'h80a5;
            fetching = 1;
            repeat (3+i) @(negedge clk);
            rst = 1;
            @(negedge clk);
            rst = 0;
            issue(16'h805a);
            issue(16'h8201);
        end
        repeat (2) @(negedge clk);
        $display("PASS Nano ECP5 lockstep: %0d instructions", count);
        $finish;
    end
endmodule

`default_nettype wire
