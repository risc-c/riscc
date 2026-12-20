// Check the architectural PC and RF write streams separately: Cached writes
// back after X, and Wide can fetch the next instruction during writeback.
`default_nettype none

module riscc_jalz_cores_tb #(
    parameter integer XLEN = 16,
    parameter integer PROFILE = 2
);
    localparam [XLEN-1:0] START = 32'hffff_fe00;
    localparam [15:0] RET_S7 = 16'hc7f8, MFS_R2_S7 = 16'hd7fa,
                      MTS_S7_R1 = 16'hf9fb, STI = 16'hf8f8, RETI_S0 = 16'he8f8;
    reg clk = 0, rst = 1, irq = 0;
    always #5 clk = !clk;

    function automatic [15:0] jalz(input [8:0] target);
        jalz = {8'hbf, target[7:1], target[8]};
    endfunction

    reg [15:0] caller [0:255];
    reg [15:0] page [0:256];
    function automatic [15:0] rom(input [XLEN-1:0] pc);
        if (pc >= START) rom = caller[pc[8:1]];
        else if (pc <= 'h200) rom = page[pc[9:1]];
        else rom = 16'hdead;
    endfunction

`ifdef JALZ_FAST
    localparam integer FETCH_BITS = XLEN;
`else
    localparam integer FETCH_BITS = 16;
`endif
    localparam integer FETCH_SHIFT = $clog2(FETCH_BITS/8);
    wire [XLEN-1-FETCH_SHIFT:0] addr;
    wire [XLEN-1:0] fetch_pc = {addr, {FETCH_SHIFT{1'b0}}};
    wire [XLEN-1:0] pc, wdata;
    wire [3:0] dst;
    wire step, we, data_access;
    integer cycle;
    reg stalls;
    wire stall = stalls && (cycle % 7 < 2);

`ifdef JALZ_WIDE
    wire valid, store;
    wire [15:0] ir = rom(fetch_pc);
    riscc_wide #(.XLEN(XLEN), .PROFILE(PROFILE), .RESET_PC(START)) dut (
        .clk(clk), .rst(rst), .irq(irq), .mem_addr(addr), .mem_valid(valid),
        .mem_ready(!stall), .mem_rdata(ir), .mem_we(store), .mem_wdata(), .mem_wmask()
    );
    // Wide does not speculate; exclude the discarded fetch on IRQ entry.
    assign step = valid && !stall && !dut.take_irq;
    assign pc = fetch_pc;
    assign data_access = valid && store;
    assign dst = {dut.write_system, dut.write_reg};
    assign wdata = dut.result;
`else
    wire cyc, stb;
    reg ack;
    reg [FETCH_BITS-1:0] ir;
    always @(posedge clk) ack <= !rst && cyc && stb && !stall;
    if (FETCH_BITS == 32) begin : word_fetch
        always @(posedge clk) ir <= {rom(fetch_pc + 32'd2), rom(fetch_pc)};
    end else begin : halfword_fetch
        always @(posedge clk) ir <= rom(fetch_pc);
    end
`ifdef JALZ_FAST
    wire store;
    riscc_fast #(.XLEN(XLEN), .RESET_PC(START >> 1)) dut (
        .clk(clk), .rst(rst), .irq(irq), .mem_addr(addr), .mem_rdata(ir),
        .mem_cyc(cyc), .mem_stb(stb), .mem_ack(ack), .mem_stall(stall),
        .mem_we(store), .mem_wdata(), .mem_wmask()
    );
    assign data_access = stb && store;
    assign step = dut.commit_valid;
    assign dst = dut.rf_waddr;
`else
    riscc_cached_pipe #(.XLEN(XLEN), .RESET_PC(START >> 1)) dut (
        .clk(clk), .rst(rst), .irq(irq), .iflush_req(), .iflush_ack(1'b1),
        .imem_addr(addr), .imem_local(), .imem_rdata(ir), .imem_cyc(cyc),
        .imem_stb(stb), .imem_ack(ack), .imem_stall(stall),
        .dmem_addr(), .dmem_local(1'b0), .dmem_rdata(64'b0), .dmem_wdata(),
        .dmem_wmask(), .dmem_we(), .dmem_write_local(), .dmem_store_addr(),
        .dmem_cyc(), .dmem_stb(data_access), .dmem_stall(1'b0), .dmem_ack(1'b0)
    );
    assign step = dut.x_finish;
    assign dst = dut.w_dst_q;
`endif
    assign pc = {dut.x_pc_q, 1'b0};
    assign wdata = dut.rf_wdata;
`endif
    assign we = dut.rf_we;

    reg [XLEN-1:0] pcs [0:512];
    reg [XLEN+3:0] writes [0:255];
    integer nsteps, nwrites, seen, written;
    task automatic instruction(input [XLEN-1:0] at_pc, input [15:0] opcode);
        begin
            if (at_pc >= START) caller[at_pc[8:1]] = opcode;
            else page[at_pc[9:1]] = opcode;
            pcs[nsteps] = at_pc;
            nsteps = nsteps + 1;
        end
    endtask
    task automatic write_reg(input [3:0] regno, input [XLEN-1:0] value);
        begin
            writes[nwrites] = {regno, value};
            nwrites = nwrites + 1;
        end
    endtask

    task automatic run_program(input enable_irq);
        begin
            repeat (4) @(negedge clk);
            seen = 0;
            written = 0;
            cycle = 0;
            irq = enable_irq;
            rst = 0;
            while (seen < nsteps || written < nwrites) begin
                @(posedge clk);
                if (data_access || cycle > 10000)
                    $fatal(1, "unexpected data access or timeout: step=%0d writes=%0d", seen, written);
                if (step) begin
                    if (seen >= nsteps || pc !== pcs[seen])
                        $fatal(1, "step %0d PC=%h expected=%h", seen, pc, pcs[seen]);
                    seen = seen + 1;
                end
                if (we) begin
                    if (written >= nwrites || {dst, wdata} !== writes[written])
                        $fatal(1, "write %0d dst:data=%h:%h expected=%h", written, dst, wdata, writes[written]);
                    written = written + 1;
                end
                @(negedge clk);
                if (irq && written >= 3) irq = 0; // S0 saved
                cycle = cycle + 1;
            end
            rst = 1;
            nsteps = 0;
            nwrites = 0;
        end
    endtask

    integer offset, target;
    reg [XLEN-1:0] call_pc;
    initial begin
        stalls = $test$plusargs("STALL");
        nsteps = 0;
        nwrites = 0;
        instruction(START, 16'h8840); // LDI R1, 0x40
        write_reg(1, 'h40);
        instruction(START+2, MTS_S7_R1);
        write_reg(15, 'h40);
        call_pc = START+4;
        if (PROFILE != 0) begin
            // Pending before STI: save the call PC, not its target or link.
            instruction(call_pc, STI);
            call_pc = call_pc+2;
            write_reg(8, call_pc);
            instruction(4, MFS_R2_S7);
            write_reg(2, 'h40);
            instruction(6, RETI_S0);
        end
        instruction(call_pc, jalz('h1fe));
        write_reg(15, call_pc+2);
        instruction('h1fe, MFS_R2_S7);
        write_reg(2, call_pc+2);
        instruction('h200, RET_S7);
        // Adjacent writers to S7, followed immediately by a link consumer.
        instruction(call_pc+2, MTS_S7_R1);
        write_reg(15, 'h40);
        instruction(call_pc+4, jalz('h1fe));
        write_reg(15, call_pc+6);
        instruction('h1fe, MFS_R2_S7);
        write_reg(2, call_pc+6);
        instruction('h200, RET_S7);
        instruction(call_pc+6, MFS_R2_S7);
        write_reg(2, call_pc+6);
        instruction(call_pc+8, RET_S7);
        run_program(PROFILE != 0);

        // Every even target, with an immediate RET and another call at each
        // return address. The last call at XLEN_MAX-1 must link back to zero.
        for (offset = 0; offset < 512; offset = offset + 2) begin
            // Permute the targets independently of the caller's low PC bits.
            call_pc = START + offset;
            target = (offset * 13 + 'h156) & 'h1fe;
            instruction(call_pc, jalz(target));
            write_reg(15, call_pc+2);
            instruction(target, RET_S7);
        end
        instruction(0, RET_S7);
        run_program(0);
        $display("PASS JALZ XLEN=%0d PROFILE=%0d stalls=%b", XLEN, PROFILE, stalls);
        $finish;
    end
endmodule

`default_nettype wire
