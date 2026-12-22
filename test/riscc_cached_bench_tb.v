// Benchmark the core and cache hierarchy with one-clock, native-width SRAM.
`default_nettype none
module riscc_cached_bench_tb #(
    parameter integer XLEN = 32,
    parameter integer MULLHU = 0,
    parameter integer ADDS = 0,
    parameter integer VSH = 0,
    parameter integer CACHED = 1
);
    reg clk = 0;
    always #5 clk = !clk;
    reg rst = 1;
    reg [15:0] memory [0:32767];
    string image_path;
    integer n, cycles = 0, commits = 0, reads = 0, writes = 0;
    integer i_refills = 0, d_refills = 0;
    wire i_refill, d_refill;
    integer max_cycles;
    integer report_write;
    wire [XLEN-3:0] addr;
    wire [31:0] wdata;
    wire [3:0] sel;
    wire we, cyc, stb;
    reg ack = 0;
    reg [31:0] rdata = 0;
    wire commit, folded_jump, folded_branch, folded_chain, result_issued;
    wire chain_start, fold_wrong;
    reg chain_q;
    always @(posedge clk) begin
        if (rst || folded_branch)
            chain_q <= 0;
        if (!rst && commit)
            chain_q <= chain_start;
    end
    // A failed chained prediction skips the jump architecturally too.
    assign folded_chain = folded_branch && chain_q && !fold_wrong;

    // The last word holds the result at byte 0xfffe (RC16) or 0xfffffffc (RC32).
    function automatic is_result(input [XLEN-3:0] word_addr, input [3:0] mask);
        is_result = (&word_addr) && (XLEN == 32 ? (&mask[1:0]) : (&mask[3:2]));
    endfunction
    wire result_write = is_result(addr, sel);
    // TEST_IRQ: write to raise, read to acknowledge (RC16 upper halfword).
    reg irq = 0;
    wire irq_access = XLEN == 32 ? (32'(addr) == 32'h3ffffffd && (&sel[1:0])) :
                                  (32'(addr) == 32'h3ffe && (&sel[3:2]));
    wire ram_access = 32'(addr) < 32'd16384 && !irq_access;
    wire [15:0] result_data = XLEN == 32 ? wdata[15:0] : wdata[31:16];
    reg result_issued_q = 0;
    wire [XLEN-2:0] i_addr;
    wire i_cyc, i_stb;
    reg i_ack = 0;
    reg [15:0] i_rdata = 0;
    generate if (CACHED != 0) begin : cached
        riscc_cached #(.XLEN(XLEN), .MULLHU(MULLHU), .ADDS(ADDS), .VSH(VSH)) dut (
            .clk(clk), .rst(rst), .irq(irq),
            .mem_cacheable(), .mem_addr(addr), .mem_wdata(wdata), .mem_wmask(sel), .mem_we(we),
            .mem_rdata(rdata), .mem_cyc(cyc), .mem_stb(stb), .mem_stall(1'b0), .mem_ack(ack)
        );
        assign commit = dut.cpu.x_finish;
        assign folded_jump = commit && dut.cpu.x_kind_q == 4;
        assign folded_branch = dut.cpu.core_advance && dut.cpu.verify_q;
        assign chain_start = dut.cpu.chained;
        assign fold_wrong = dut.cpu.fold_wrong;
        assign result_issued = dut.cpu.dmem_stb && !dut.cpu.dmem_stall &&
            dut.cpu.dmem_we && is_result(dut.cpu.dmem_addr, dut.cpu.dmem_wmask);
        assign i_addr = 0;
        assign i_cyc = 0;
        assign i_stb = 0;
        assign i_refill = dut.icache.refill_accept && dut.icache.refill_addr_beat == 0;
        assign d_refill = dut.dcache.refill_accept && dut.dcache.refill_addr_beat == 0;
    end else begin : direct
        // Direct SRAM has the same held, one-clock replies as the board SRAM.
        riscc_cached_pipe #(.XLEN(XLEN), .MULLHU(MULLHU), .ADDS(ADDS), .VSH(VSH)) dut (
        .iflush_req(), .iflush_ack(1'b1),
            .clk(clk), .rst(rst), .irq(irq),
            .imem_local(),
            .imem_addr(i_addr), .imem_rdata(i_rdata), .imem_cyc(i_cyc),
            .imem_stb(i_stb), .imem_stall(1'b0), .imem_ack(i_ack),
            .dmem_addr(addr), .dmem_wdata(wdata), .dmem_wmask(sel), .dmem_we(we),
            .dmem_write_local(), .dmem_store_addr(),
            .dmem_rdata({rdata, 32'b0}), .dmem_local(1'b0),
            .dmem_cyc(cyc), .dmem_stb(stb), .dmem_stall(1'b0), .dmem_ack(ack)
        );
        assign commit = dut.x_finish;
        assign folded_jump = commit && dut.x_kind_q == 4;
        assign folded_branch = dut.core_advance && dut.verify_q;
        assign chain_start = dut.chained;
        assign fold_wrong = dut.fold_wrong;
        assign result_issued = cyc && stb && we && result_write;
        assign i_refill = 1'b0;
        assign d_refill = 1'b0;
    end endgenerate
    always @(posedge clk) begin
        if (!rst && i_cyc && i_stb)
            i_rdata <= memory[i_addr & 32767];
    end
    initial begin
        $display("BENCHMARK_FEATURES mullhu=%0d adds=%0d vsh=%0d", MULLHU, ADDS, VSH);
        for (n=0; n<32768; n=n+1) memory[n] = 0;
        if (!$value$plusargs("IMAGE=%s", image_path)) $fatal(1, "missing +IMAGE");
        if (!$value$plusargs("MAX_CYCLES=%d", max_cycles)) max_cycles = 100000;
        if (max_cycles <= 0) $fatal(1, "MAX_CYCLES must be positive");
        if (!$value$plusargs("REPORT_WRITE=%h", report_write)) report_write = -1;
        $readmemh(image_path, memory);
    end
    always @(negedge clk) if (cycles == 4) rst = 0;
    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (cycles > max_cycles) begin
            $display("TIMEOUT after %0d cycles", cycles);
            $fatal(1, "benchmark timeout");
        end
        ack <= !rst && cyc && stb;
        i_ack <= !rst && i_cyc && i_stb;
        // Count the workload before its terminal result store and spin.
        if (!rst && result_issued) result_issued_q <= 1;
        if (!rst && !result_issued_q)
            commits <= commits + int'(commit && !result_issued) +
                int'(folded_jump && !result_issued) + int'(folded_branch) + int'(folded_chain);
        if (!rst && i_refill) i_refills <= i_refills + 1;
        if (!rst && d_refill) d_refills <= d_refills + 1;
        if (!rst && cyc && stb) begin
            if (irq_access) irq <= we;
            rdata <= irq_access ? (32'(irq) << (XLEN == 32 ? 0 : 16)) : ram_access ?
                {memory[{addr[13:0], 1'b1}], memory[{addr[13:0], 1'b0}]} : 0;
            if (we) begin
                writes <= writes + 1;
                if (report_write != -1 && addr == report_write[XLEN-1:2] &&
                    (report_write[1] ? (&sel[3:2]) : (&sel[1:0])))
                    $display("MARKER cycle=%0d value=%0d", cycles,
                        report_write[1] ? wdata[31:16] : wdata[15:0]);
                if (ram_access) begin
                    if (sel[0]) memory[{addr[13:0], 1'b0}][7:0] <= wdata[7:0];
                    if (sel[1]) memory[{addr[13:0], 1'b0}][15:8] <= wdata[15:8];
                    if (sel[2]) memory[{addr[13:0], 1'b1}][7:0] <= wdata[23:16];
                    if (sel[3]) memory[{addr[13:0], 1'b1}][15:8] <= wdata[31:24];
                end
                if (result_write) begin
                    if (result_data != 16'h600d) $fatal(1, "benchmark failed: %h", wdata);
                    $display("PASS XLEN=%0d CACHED=%0d cycles=%0d commits=%0d backing_reads=%0d backing_writes=%0d i_refills=%0d d_refills=%0d", XLEN, CACHED, cycles, commits, reads, writes+1, i_refills, d_refills);
                    $finish;
                end
            end else reads <= reads + 1;
        end
    end
endmodule
`default_nettype wire
