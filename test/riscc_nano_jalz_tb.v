`default_nettype none

module riscc_nano_jalz_tb;
    // Place 256 consecutive calls at FE00..FFFE. The final link wraps to zero.
    localparam [15:0] START = 16'hfdfc;
    localparam [15:0] JMP_R7 = 16'hc7f9;
    reg clk = 0, rst = 1;
    reg [15:0] rdata;
    wire [14:0] addr, pc;
    wire oe_n, we, retired;
    wire [15:0] ir, r0, link_reg, sp;
    always #5 clk = !clk;

    riscc_nano #(.RESET_PC(START)) dut (
        .clk(clk), .rst(rst), .irq(1'b0), .mem_addr(addr), .mem_rdata(rdata),
        .mem_oe_n(oe_n), .mem_we(we), .mem_wdata(), .mem_wmask(),
        .trace_valid(retired), .trace_pc(pc), .trace_ir(ir),
        .trace_r0(r0), .trace_r6(sp), .trace_r7(link_reg)
    );

    // Synchronous ROM holds the fetched word throughout a serial pass.
    always @(posedge clk) begin
        if (!oe_n) begin
            case ({addr, 1'b0})
                START:   rdata <= 16'h8035; // LDI R0, 0x35
                START+2: rdata <= 16'hb0c0; // LDI SP, 0xc0
                default: rdata <= addr[14] ? {8'hbf, addr[6:0], addr[7]} : JMP_R7;
            endcase
        end
        if (!rst && we)
            $fatal(1, "unexpected store");
    end

    task expect_retire(input [15:0] instruction, input [15:0] next_pc, input integer cycles);
        integer i;
        begin
            for (i = 1; i <= cycles; i = i+1) begin
                @(negedge clk);
                if (retired !== (i == cycles))
                    $fatal(1, "wrong retirement cycle for %h at cycle %0d", instruction, i);
            end
            if (ir !== instruction || {pc, 1'b0} !== next_pc)
                $fatal(1, "expected %h -> %h, got %h -> %h", instruction, next_pc, ir, {pc, 1'b0});
        end
    endtask

    integer i;
    reg [15:0] link;
    initial begin
        repeat (3) @(negedge clk);
        rst = 0;
        // The trace reports retirement one clock after the last RF write.
        expect_retire(16'h8035, START+2, 20);
        expect_retire(16'hb0c0, START+4, 19);
        for (i = 0; i < 256; i = i+1) begin
            link = 16'hfe02 + 2*i;
            expect_retire({8'hbf, i[6:0], i[7]}, 2*i, 19);
            if (link_reg !== link || r0 !== 16'h35 || sp !== 16'hc0)
                $fatal(1, "target %h: R7=%h expected %h R0=%h SP=%h", 2*i, link_reg, link, r0, sp);
            expect_retire(JMP_R7, link, 35);
        end
        $display("PASS Nano JALZ: 256 targets and returns");
        $finish;
    end
endmodule

`default_nettype wire
