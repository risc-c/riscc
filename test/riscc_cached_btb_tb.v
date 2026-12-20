// Focused BTB checks for the RC16/RC32 DSP Cached pipeline.
`default_nettype none
module riscc_cached_btb_tb #(
    parameter integer CASE = 0,
    parameter integer XLEN = 32
);
    localparam integer HIGH_PC = XLEN == 32 ? 32'h7fff_fff8 : 32'h7ff8;
    // Cases 27..30 cross the packed target boundary at either halfword
    // alignment, then correct a fall-through with either extreme rel8.
    localparam BOUNDARY = CASE >= 27;
    localparam integer KEY = CASE == 27 || CASE == 28 ? 510 : 511;
    localparam integer OFFSET = CASE == 27 || CASE == 29 ? -128 : 127;
    localparam integer DEST = KEY + 2 + OFFSET;
    integer i, cycles = 0, commits = 0, previous = 0, errors = 0;
    wire imem_stall = BOUNDARY && cycles % 5 == 2;
    reg clk = 0;
    always #5 clk = !clk;
    reg rst = 1;
    reg irq = 0;
    wire iflush_req;
    integer iflush_wait = 0;
    integer iflush_commits = 0, irq_entries = 0;
    wire iflush_ack = CASE != 14 || iflush_wait >= 64;
    reg [15:0] mem [0:63];
    wire [XLEN-2:0] imem_addr;
    wire imem_cyc, imem_stb;
    reg imem_ack = 0;
    reg [15:0] imem_rdata = 0;
    reg [2:0] case5_delay_q = 0;
    reg case5_delay_used_q = 0;
    wire [XLEN-3:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [3:0] dmem_wmask;
    wire dmem_cyc, dmem_stb, dmem_we;
    reg dmem_ack = 0;
    reg [31:0] dmem_rdata = 32'h1234_5678;

    riscc_cached_pipe #(.XLEN(XLEN),
            .RESET_PC(XLEN'(BOUNDARY ? KEY-1 : CASE == 3 && XLEN == 16 ? 16 : 0))) dut (
        .iflush_req(iflush_req), .iflush_ack(iflush_ack),
        .clk(clk), .rst(rst), .irq(irq),
        .imem_local(),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .imem_cyc(imem_cyc), .imem_stb(imem_stb),
        .imem_stall(imem_stall), .imem_ack(imem_ack),
        .dmem_addr(dmem_addr), .dmem_rdata({dmem_rdata, 32'b0}),
        .dmem_local(1'b0),
        .dmem_wdata(dmem_wdata), .dmem_wmask(dmem_wmask),
        .dmem_we(dmem_we), .dmem_write_local(),
        .dmem_store_addr(),
        .dmem_cyc(dmem_cyc), .dmem_stb(dmem_stb),
        .dmem_stall(1'b0), .dmem_ack(dmem_ack)
    );

    function automatic [15:0] jump(input integer displacement);
        jump = {2'b10, 3'd4, 3'd7, displacement[6:0], displacement[7]};
    endfunction

    function automatic [15:0] branch(
        input [2:0] condition, input integer displacement);
        branch = {2'b10, condition, 3'd7,
                  displacement[6:0], displacement[7]};
    endfunction

    integer allocations = 0, folds = 0;
    integer chain_hits = 0, chain_targets = 0, links = 0;
    localparam integer EXIT_PC = CASE == 18 ? 4 : 5;
`ifdef RISCC_ECP5
    localparam integer CONFLICT_PC = 16;
`else
    localparam integer CONFLICT_PC = 49; // 17 XOR 16 aliases PC1
`endif
    integer visits = 0, misses = 0;
    always @(posedge clk) begin
        if (!rst && dut.g_btb.update) begin
            allocations = allocations + 1;
            if (dut.g_btb.fold &&
                dut.prev_pc_q + (XLEN-1)'(dut.g_btb.chain ? 2 : 1) != dut.x_pc_q)
                $fatal(1, "fold trained across non-sequential PCs");
        end
        if (!rst && dut.x_finish && (dut.x_kind_q <= 4 || dut.chained || dut.x_nt_q))
            folds = folds + 1;
        if (!rst && dut.fold_miss && (dut.x_finish || dut.d_issue || dut.take_irq ||
            dut.x_mul_start || dmem_stb || dut.iflush_start || dut.g_btb.update))
            $fatal(1, "speculative successor escaped recovery");
    end

    always @(posedge clk) begin
        if (!rst && imem_cyc && imem_stb && !imem_stall)
            imem_rdata <= read_instr(imem_addr);
    end
    function automatic [15:0] movi(input [2:0] rd, input [7:0] value);
        movi = {2'b10, rd, 3'd0, value};
    endfunction
    function automatic [15:0] jall(input [2:0] rd, input integer target);
        integer encoded;
        begin
            encoded = 32'h0000_0034 | (rd * 32'd2048) |
                      (((target >> 16) & 31) * 64);
            jall = encoded[15:0];
        end
    endfunction
    function automatic [15:0] regop(
        input [2:0] rd, input [2:0] ra, input [4:0] op, input [2:0] rb
    );
        regop = {2'b11, rd, ra, op, rb};
    endfunction

    function automatic [15:0] store(
        input [2:0] rs, input [2:0] ra, input integer displacement);
        store = XLEN == 32 ? {2'b01, rs, ra, displacement[7:2], displacement[7], 1'b1} :
                             {2'b01, rs, ra, displacement[7:1], 1'b1};
    endfunction
    function automatic [15:0] load(
        input [2:0] rd, input [2:0] ra, input integer displacement);
        load = XLEN == 32 ? {2'b01, rd, ra, displacement[7:2], displacement[7], 1'b0} :
                            {2'b01, rd, ra, displacement[7:1], 1'b0};
    endfunction

    function automatic [15:0] read_instr(input [XLEN-2:0] halfword);
        integer address;
        begin
            address = int'(halfword);
            read_instr = 16'hffff;
            if (CASE < 2) begin
                read_instr = mem[halfword[5:0]];
            end else if (CASE == 2) begin
                case (address)
                    0:    read_instr = movi(3'd1, 8'd5);
                    1:    read_instr = jall(3'd1, 32'h0000_2000);
                    2:    read_instr = 16'h2000;
                    4096: read_instr = jump(1);
                    4098: read_instr = jall(3'd1, 32'h0000_0000);
                    4099: read_instr = 16'h0000;
                    default: read_instr = 16'hffff;
                endcase
            end else if (CASE == 3 && XLEN == 16) begin
                // Header at 0xfffe: payload wraps to zero and link wraps to 2.
                case (address)
                    16: read_instr = jall(1, 32'hfffe);
                    17: read_instr = 16'hfffe;
                    32767: read_instr = jall(1, 32'h0040);
                    0: read_instr = 16'h0040;
                    32: read_instr = regop(0, 1, 5'h1f, 0); // RET S1 -> PC1
                    1: read_instr = jump(14);              // PC1 -> PC16
                    default: read_instr = 16'hffff;
                endcase
            end else if (CASE == 3) begin
                case (address)
                    0:     read_instr = movi(3'd1, 8'd0);
                    1:     read_instr = jall(3'd1, 32'h0000_fffe);
                    2:     read_instr = 16'hfffe;
                    32767: read_instr = jall(3'd1, 32'h0001_0004);
                    32768: read_instr = 16'h0004;
                    32770: read_instr = regop(3'd1, 3'd1, 5'h1f, 3'd1);
                    default: read_instr = 16'hffff;
                endcase
            end else if (CASE == 16) begin
                case (address)
                    0: read_instr = movi(0, 0);
                    1: read_instr = load(1, 0, 0);
                    2: read_instr = regop(1, 1, 5'h1f, 1); // JALR S1,r1
                    3: read_instr = jump(-2);
                    HIGH_PC: read_instr = regop(0, 1, 5'h1f, 0); // RET S1
                    default: read_instr = 16'hffff;
                endcase
            end else if (BOUNDARY) begin
                case (address)
                    KEY-1: read_instr = movi(0, 4);
                    KEY:   read_instr = {2'b10, 3'd0, 3'd2, 8'hff}; // ADDI r0,-1
                    KEY+1: read_instr = branch(0, OFFSET);
                    KEY+2: read_instr = jump(-3);
                    default: read_instr = jump(-1);
                endcase
            end else if (CASE >= 6) begin
                read_instr = mem[halfword[5:0]];
            end else begin
                case (address)
                    0: read_instr = jall(3'd1, 32'h0000_0008);
                    1: read_instr = 16'h0008;
                    2: read_instr = jump(-3);
                    4: read_instr = regop(3'd0, 3'd1, 5'h1f, 3'd0);
                    default: read_instr = 16'hffff;
                endcase
            end
        end
    endfunction

    integer expected_pc = CASE == 3 && XLEN == 16 ? 16 : 0;
    reg saw_case2_branch = 0, saw_case2_pc0 = 0;
    reg case3_link_seen = 0;
    reg case4_jall_seen = 0, case4_jall_hit = 0;
    reg case5_jall_seen = 0;
    integer case_target_count = 0;
    integer case_store_count = 0;
    integer case_r3_writes = 0;
    reg case_branch_not_taken = 0;
    reg case9_fallthrough = 0;
    reg case15_jall_seen = 0;
    reg case15_jall_hit = 0;
    integer link_value;
    initial begin
        for (i = 0; i < 64; i = i + 1) mem[i] = 16'hffff;
        if (CASE == 0) begin
            // Four jumps collapse to a self-hit.
            mem[0] = jump(1);
            mem[2] = jump(1);
            mem[4] = jump(1);
            mem[6] = jump(-7);
        end else if (CASE == 1) begin
            // Exercise an indirect call and RET through the same target.
            mem[0] = movi(3'd1, 8'd8); // r1 = byte target 8
            mem[1] = regop(1, 1, 5'h1f, 1); // JALR S1,r1
            mem[2] = jump(-2);
            mem[4] = regop(0, 1, 5'h1f, 0); // RET S1
        end else if (CASE == 2) begin
            // An 8 KiB-separated JALL target and branch share the low
            // PC+1 XOR index.  Full tags must reject the stale row at PC0.
        end else if (CASE == 3) begin
            // RC32 checks the upper JALL target bit; RC16 wraps payload/link.
        end else if (CASE == 4) begin
            // The aligned JALL header and literal share one 32-bit fetch
            // word; 16-bit mode retains the crossing-payload path.
        end else if (CASE == 5) begin
            // Repeat the aligned JALL flow while delaying its first target
            // response.  The link must still reach the RET target.
        end else if (CASE == 6) begin
            // Train a conditional branch as taken.  Its second, not-taken
            // instance must redirect before the predicted store can execute.
            // Cases 6-9 use ADDI r0,0 to seed history rather than early CC.
            mem[0] = movi(3'd7, 8'h20);
            mem[1] = movi(3'd6, 8'd0);
            mem[2] = movi(3'd1, 8'd42);
            mem[3] = movi(3'd6, 8'd0);
            mem[4] = movi(3'd0, 8'd1);
            mem[5] = {2'b10, 3'd0, 3'd2, 8'h00};
            mem[6] = branch(3'd1, 3); // BNEZ -> 10
            mem[7] = movi(3'd6, 8'd0);
            mem[8] = jump(-1);         // safe not-taken loop
            mem[9] = movi(3'd6, 8'd0);
            mem[10] = store(3'd1, 3'd7, 0);
            mem[11] = movi(3'd6, 8'd0);
            mem[12] = movi(3'd0, 8'd0);
            mem[13] = movi(3'd6, 8'd0);
            mem[14] = jump(-10);       // return to predecessor at PC5
            mem[15] = movi(3'd6, 8'd0);
        end else if (CASE == 7) begin
            // The same trained branch predicts a younger MUL.  The first
            // target MUL is architectural; the second must not execute.
            mem[0] = movi(3'd1, 8'd3);
            mem[1] = movi(3'd6, 8'd0);
            mem[2] = movi(3'd2, 8'd4);
            mem[3] = movi(3'd6, 8'd0);
            mem[4] = movi(3'd0, 8'd1);
            mem[5] = {2'b10, 3'd0, 3'd2, 8'h00};
            mem[6] = branch(3'd1, 3); // BNEZ -> 10
            mem[7] = movi(3'd6, 8'd0);
            mem[8] = jump(-1);
            mem[9] = movi(3'd6, 8'd0);
            mem[10] = regop(3'd3, 3'd1, 5'h07, 3'd2); // MUL r3,r1,r2
            mem[11] = movi(3'd6, 8'd0);
            mem[12] = movi(3'd0, 8'd0);
            mem[13] = movi(3'd6, 8'd0);
            mem[14] = jump(-10);
            mem[15] = movi(3'd6, 8'd0);
        end else if (CASE == 8) begin
            // STI is architectural on the first taken target, then CLI and
            // r0=0 prepare the second not-taken branch.  A predicted younger
            // STI must not re-enable interrupts after recovery.
            mem[0] = movi(3'd0, 8'd1);
            mem[1] = {2'b10, 3'd0, 3'd2, 8'h00};
            mem[2] = branch(3'd1, 3); // BNEZ -> 6
            mem[3] = movi(3'd6, 8'd0);
            mem[4] = jump(-1);
            mem[5] = movi(3'd6, 8'd0);
            mem[6] = regop(3'd7, 3'd0, 5'h1f, 3'd0); // STI
            mem[7] = movi(3'd6, 8'd0);
            mem[8] = regop(3'd2, 3'd0, 5'h1f, 3'd0); // CLI
            mem[9] = movi(3'd6, 8'd0);
            mem[10] = movi(3'd0, 8'd0);
            mem[11] = movi(3'd6, 8'd0);
            mem[12] = jump(-12);       // return to predecessor at PC1
            mem[13] = movi(3'd6, 8'd0);
        end else if (CASE == 9) begin
            // Reach a BEQZ with zero once to train its taken target.  The
            // target then makes r0 nonzero; on the second pass the branch is
            // not taken. A wrong-path XOR would toggle the flags back to zero.
            mem[0] = movi(3'd0, 8'd0);
            mem[1] = movi(3'd6, 8'd0);
            mem[2] = jump(2);
            mem[5] = {2'b10, 3'd0, 3'd2, 8'h00};
            mem[6] = branch(3'd0, 3); // BEQZ -> 10, then not taken
            mem[7] = movi(3'd6, 8'd0);
            mem[8] = jump(-1);
            mem[10] = {2'b10, 3'd0, 3'b110, 8'd1}; // XORI r0,1
            mem[11] = jump(-7); // return to predecessor at PC5
        end else if (CASE == 10 || CASE == 11) begin
            // The producer and BGEZ straddle a tag boundary at both depths.
            // Both transfers (and the JMPL payload) must disappear when warm.
            mem[0] = jump(30);
            mem[31] = movi(0, 0);
            mem[32] = branch(3, 1);
            mem[34] = movi(1, 42);
            mem[35] = CASE == 10 ? jump(-5) : jall(0, 62);
            mem[36] = 62;
        end else if (CASE == 12) begin
            // Warm self-branches must not lose predictions to RAM writes.
            mem[0] = jump(-1);
        end else if (CASE == 13) begin
            // Allocation redirects to the same row; avoid collision starvation.
            mem[0] = jall(3'd1, 0);
            mem[1] = 0;
        end else if (CASE == 14) begin
            // IRQ arrives while IFLUSH waits for the memory frontend. It
            // must enter after synchronization and return to the successor.
            mem[0] = jump(7);
            mem[2] = movi(3'd1, 8'd42);
            mem[3] = regop(3'd5, 3'd0, 5'h1f, 3'd0); // RETI S0
            mem[8] = regop(3'd7, 3'd0, 5'h1f, 3'd0); // STI
            mem[9] = regop(3'd3, 3'd0, 5'h1f, 3'd0); // IFLUSH
            mem[10] = movi(3'd3, 8'h55);
            mem[11] = regop(7, 0, 5'h1f, 0); // STI prevents pairing the idle jump
            mem[12] = jump(-1);
        end else if (CASE == 15) begin
            // PC0 and PC48 conflict in the 32-row XOR index. The
            // second JALL must replace the old row even though the row is
            // already occupied, then hit after the return loop warms it.
            mem[0] = jall(3'd1, 48);
            mem[1] = 48;
            mem[2] = jump(45);             // PC2 -> PC48
            mem[48] = jall(3'd1, 52);
            mem[49] = 52;
            mem[50] = jump(-3);            // PC50 -> PC48
            mem[24] = regop(3'd0, 3'd1, 5'h1f, 3'd0); // RET S1
            mem[26] = regop(3'd0, 3'd1, 5'h1f, 3'd0); // RET S1
        end else if (CASE == 16) begin
            // Warm calls across the full address range must retain one IPC.
            dmem_rdata = 32'hffff_fff0;
        end else if (CASE >= 17 && CASE <= 20) begin
            // Only 17 may fuse. 18 is a short skip, 19 writes S3,
            // and 20 skips more than the JMP8.
            mem[0] = movi(0, 3);
            mem[1] = {2'b10, 3'd0, 3'd2, 8'hff}; // ADDI r0,-1
            mem[2] = branch(0, CASE == 18 ? 1 : 2);
            mem[3] = CASE == 18 || CASE == 20 ? jump(4) : jall(CASE == 19 ? 3 : 0, 16);
            mem[4] = CASE == 18 ? jump(-1) : 16'd16;
            mem[5] = jump(-1);
            mem[8] = movi(1, 42);
            mem[9] = jump(-9);
        end else if (CASE == 21 || CASE == 22) begin
            // A folded JMP8 or a linking call enters JMP8 -> JMPL ->
            // JMP8. Only the original row should be needed on the next lap.
            mem[0] = movi(1, 42);
            mem[1] = CASE == 21 ? jump(6) : jall(3, 16);
            mem[2] = 16;
            mem[8] = jump(3);
            mem[12] = jall(0, 40);
            mem[13] = 40;
            mem[20] = jump(3);
            mem[24] = movi(2, 37);
            mem[25] = jump(-26);
        end else if (CASE == 23) begin
            // Prewarm the JMPL. On re-entry from PC11 the payload is
            // absent; stop extending rather than training on a missing word.
            mem[0] = jall(0, 16);
            mem[1] = 16;
            mem[8] = movi(2, 37);
            mem[9] = movi(1, 42);
            mem[10] = movi(3, 10);
            mem[11] = jump(-12);
        end else if (CASE == 24) begin
            // A self-JMPL keeps extending the predecessor's row until IRQ.
            // RETI resumes at the jump, which can then train its own row.
            mem[0] = jump(7);
            mem[2] = movi(3, 42);
            mem[3] = regop(5, 0, 5'h1f, 0); // RETI S0
            mem[8] = regop(7, 0, 5'h1f, 0); // STI
            mem[9] = movi(1, 42);
            mem[10] = jall(0, 20);
            mem[11] = 20;
        end else if (CASE == 25) begin
            // BLTZ sees N,N,N,T,T,T,T. At visit 4 both predictors miss.
            // At 5 only the old sign is right. Keep the weak row and switch trust.
            mem[0] = movi(0, 3);
            mem[1] = {2'b10, 3'd0, 3'd2, 8'hff}; // ADDI r0,-1
            mem[2] = branch(2, 5);
            mem[3] = movi(1, 42);
            mem[4] = jump(-4);
            mem[8] = movi(1, 37);
            mem[9] = jump(-9);
        end else if (CASE == 26) begin
            // Train a strong not-taken row at PC1. A conflicting linking
            // call must lose once, replace on its next try, then predict.
            mem[0] = movi(0, 3);
            mem[1] = movi(1, 42);
            mem[2] = branch(0, 5);
            mem[3] = {2'b10, 3'd0, 3'd2, 8'hff}; // ADDI r0,-1
            mem[4] = branch(1, -4);
            mem[5] = jump(CONFLICT_PC - 6);
            mem[8] = jump(-1);
            mem[12] = regop(0, 1, 5'h1f, 0); // RET S1
            mem[CONFLICT_PC] = jall(1, 24);
            mem[CONFLICT_PC+1] = 24;
            mem[CONFLICT_PC+2] = jump(-3);
        end else if (!BOUNDARY || CASE > 30) begin
            $fatal(1, "unsupported BTB test case %0d", CASE);
        end
        repeat (4) @(negedge clk);
        rst = 0;
    end

    always @(posedge clk) begin
        cycles <= cycles + 1;
        if (!rst && CASE == 14) begin
            if (iflush_req) begin
                iflush_wait <= iflush_wait + 1;
                if (iflush_wait == 4) irq <= 1;
                if (dut.take_irq) $fatal(1, "IRQ entered during IFLUSH");
            end
            if (dut.take_irq) begin
                if (iflush_commits != 1 || iflush_wait < 64)
                    $fatal(1, "IRQ preceded IFLUSH completion");
                if (dut.x_pc_q != 10 || dut.x_result != 20)
                    $fatal(1, "IRQ saved the wrong post-IFLUSH PC");
                irq_entries <= irq_entries + 1;
                irq <= 0;
            end
            if (dut.x_finish && dut.x_pc_q == 9)
                iflush_commits <= iflush_commits + 1;
            if (dut.x_finish && dut.x_pc_q == 10 && !dut.interrupt_enable_q)
                $fatal(1, "RETI did not restore IE before the post-IFLUSH successor");
        end
        if (rst) begin
            imem_ack <= 0;
            case5_delay_q <= 0;
            case5_delay_used_q <= 0;
        end else if (case5_delay_q != 0) begin
            case5_delay_q <= case5_delay_q - 1'b1;
            imem_ack <= case5_delay_q == 1;
        end else if (!case5_delay_used_q && (CASE == 5 || CASE == 17) &&
                     imem_cyc && imem_stb && imem_addr == 4) begin
            // Delay the first target (5) or JMPL payload (17). The response
            // data loaded by the SRAM model remains stable while waiting.
            case5_delay_q <= 3;
            case5_delay_used_q <= 1;
            imem_ack <= 0;
        end else begin
            imem_ack <= imem_cyc && imem_stb && !imem_stall;
        end
        if (rst)
            dmem_ack <= 0;
        else if (CASE >= 6)
            dmem_ack <= dmem_cyc && dmem_stb;
        else
            dmem_ack <= 0;
        if (!rst && CASE < 6 && dmem_cyc && dmem_stb)
            $fatal(1, "wrong-path data operation");
        if (!rst && CASE >= 6 && dmem_cyc && dmem_stb && dmem_we)
            case_store_count = case_store_count + 1;
        if (!rst && CASE >= 6 && dut.rf_we && dut.w_dst_q == 3)
            case_r3_writes = case_r3_writes + 1;
        if (!rst && dut.x_finish &&
            (((CASE == 6 || CASE == 7 || CASE == 9) && dut.x_pc_q == 10) ||
             (CASE == 8 && dut.x_pc_q == 6)))
            case_target_count = case_target_count + 1;
        if (!rst && dut.fold_miss) begin
            misses = misses + 1;
            if (!imem_stb || int'(imem_addr) != (BOUNDARY ? DEST : CASE == 25 ? 8 :
                    CASE >= 17 ? EXIT_PC : CASE == 8 ? 3 : 7))
                $fatal(1, "fold exit did not immediately fetch the alternate path");
            case_branch_not_taken = 1;
        end
        if (!rst && BOUNDARY && dut.x_finish) begin
            case (int'(dut.x_pc_q))
                KEY-1: if (visits != 0) $fatal(1, "restarted");
                KEY: begin
                    if (visits != 0 && !dut.x_nt_q) $fatal(1, "missed warm fold");
                    visits = visits + 1;
                end
                KEY+1: if (visits != 1) $fatal(1, "unexpected replay");
                KEY+2: begin
                    if (visits > 3) $fatal(1, "wrong-path jump");
                    case_target_count = case_target_count + 1;
                end
                DEST: begin
                    if (visits != 4 || case_target_count != 3 || misses != 1)
                        $fatal(1, "incorrect packed-target recovery");
                    $display("PASS BTB XLEN=%0d CASE=%0d directed PC sequence", XLEN, CASE);
                    $finish;
                end
                default: $fatal(1, "unexpected PC %h", dut.x_pc_q);
            endcase
        end
        if (!rst && CASE == 25 && dut.x_finish) begin
            if (dut.x_pc_q == 1) begin
                visits = visits + 1;
                if (dut.x_kind_q != (visits == 1 ? 7 : visits < 6 ? 15 : 2))
                    $fatal(1, "incorrect fold direction at visit %0d", visits);
                if (visits > 1 && (dut.g_btb.x_trust_q != (visits >= 6) ||
                    dut.g_btb.x_disagree_q != (visits >= 5)))
                    $fatal(1, "stale sign chooser history at visit %0d", visits);
            end
            if (dut.x_pc_q == 2 && visits != 1)
                $fatal(1, "branch issued despite a live fold");
            if ((dut.x_pc_q == 3 && visits > 3) || (dut.x_pc_q == 8 && visits <= 3))
                $fatal(1, "wrong-path instruction committed");
            if (dut.x_pc_q == 8 && visits == 7) begin
                if (misses != 2 || cycles != previous + 1)
                    $fatal(1, "direction change did not converge after two misses");
                $display("PASS BTB XLEN=%0d CASE=%0d directed PC sequence", XLEN, CASE);
                $finish;
            end
        end
        if (!rst && CASE == 26 && dut.x_finish && int'(dut.x_pc_q) == CONFLICT_PC) begin
            visits = visits + 1;
            if (dut.g_btb.update != (visits == 2) || dut.x_predict_q != (visits == 3) ||
                int'(dut.x_result) != 2*(CONFLICT_PC+2))
                $fatal(1, "incorrect replacement or link at visit %0d", visits);
            if (visits == 3) begin
                if (misses != 1)
                    $fatal(1, "unexpected fold miss count before replacement");
                $display("PASS BTB XLEN=%0d CASE=%0d directed PC sequence", XLEN, CASE);
                $finish;
            end
        end
        if (!rst && CASE == 24 && dut.take_irq) begin
            if (!irq || irq_entries != 0 || dut.x_pc_q != 10 || dut.x_result != 20 ||
                dut.x_finish || dut.g_btb.update)
                $fatal(1, "incorrect self-jump IRQ entry");
            irq_entries <= irq_entries + 1;
            irq <= 0;
            expected_pc = 2;
        end
        if (!rst && CASE == 24 && dut.x_finish && dut.x_pc_q == 10) begin
            visits = visits + 1;
            if (visits == 12) begin
                if (!dut.g_btb.shortcut || !dut.g_btb.update)
                    $fatal(1, "IRQ test did not reach repeated shortcut training");
                irq <= 1;
            end
            if (visits > 16 && (irq_entries != 1 || case_r3_writes != 1 ||
                !dut.interrupt_enable_q || !dut.x_predict_q || dut.g_btb.update ||
                cycles != previous + 1))
                $fatal(1, "self-jump did not resume and settle after RETI");
        end
        if (!rst && CASE >= 21 && CASE <= 23 && dut.x_finish) begin
            if (int'(dut.x_pc_q) != expected_pc)
                $fatal(1, "shortcut expected PC%0d, got PC%0d", expected_pc, dut.x_pc_q);
            if (CASE == 23) begin
                if (expected_pc == 0 && commits != 0 &&
                    (!dut.x_predict_q || dut.g_btb.shortcut || dut.g_btb.update))
                    $fatal(1, "predicted JMPL must keep its own row");
                if (expected_pc == 8) chain_targets = chain_targets + 1;
                expected_pc = expected_pc == 0 ? 8 : expected_pc == 8 ? 9 :
                    expected_pc == 9 ? 10 : expected_pc == 11 ? 0 :
                    chain_targets == 1 ? 11 : 0;
            end else begin
                if (expected_pc == 1 && CASE == 22 &&
                    (!dut.x_we_q || dut.x_dst_q != 11 || dut.x_result != 6))
                    $fatal(1, "shortcut corrupted JALL link");
                if (expected_pc == 24) chain_targets = chain_targets + 1;
                case (expected_pc)
                    0: expected_pc = chain_targets == 0 || CASE == 22 ? 1 : 24;
                    1: expected_pc = chain_targets == 0 ? 8 : 24;
                    8: expected_pc = 12;
                    12: expected_pc = 20;
                    20: expected_pc = 24;
                    24: expected_pc = chain_targets == 1 ? 25 : 0;
                    default: expected_pc = 0;
                endcase
            end
            if (chain_targets > 1 && cycles != previous + 1)
                $fatal(1, "warm shortcut inserted a bubble");
        end
        if (!rst && CASE >= 17 && CASE <= 20 && dut.x_finish) begin
            if (CASE != 17 && dut.x_pc_q == 1 && chain_targets != 0 && !dut.x_nt_q)
                $fatal(1, "missing not-taken fold before unfused jump");
            if (dut.chained) begin
                if (dut.x_pc_q != 1 || CASE != 17 || dut.x_kind_q != 9)
                    $fatal(1, "incorrect chained condition or length");
                chain_hits = chain_hits + 1;
            end
            if (dut.x_pc_q == 8) begin
                if (chain_hits == 1 && cycles != previous + 1)
                    $fatal(1, "warm chain did not eliminate both transfers");
                chain_targets = chain_targets + 1;
            end
            if (dut.x_pc_q == 3 && dut.x_we_q && dut.x_dst_q == 11 && dut.x_result == 10)
                links = links + 1;
            if (int'(dut.x_pc_q) == EXIT_PC) begin
                if (chain_targets != 2 || chain_hits != (CASE == 17 ? 2 : 0) ||
                    !case_branch_not_taken || links != (CASE == 19 ? 2 : 0) ||
                    (CASE == 17 && !case5_delay_used_q))
                    $fatal(1, "wrong chain history, exit or link write");
                $display("PASS BTB XLEN=%0d CASE=%0d directed PC sequence", XLEN, CASE);
                $finish;
            end
        end
        if (!rst && (CASE == 10 || CASE == 11) && commits >= 24 && dut.x_finish) begin
            if (cycles != previous + 1 ||
                !((dut.x_pc_q == 31 && dut.x_kind_q == 3) ||
                  (dut.x_pc_q == 34 && dut.x_kind_q == 4)))
                $fatal(1, "expected consecutive folded sign test and jump");
        end
        if (!rst && CASE == 9 && dut.x_finish && dut.x_pc_q == 7)
            case9_fallthrough = 1;
        if (!rst && dut.x_finish) begin
            if ((CASE < 6 || (CASE >= 12 && CASE <= 16) || CASE == 24) &&
                int'(dut.x_pc_q) != expected_pc)
                $fatal(1, "PC sequence: expected %0d actual %0d", expected_pc, dut.x_pc_q);
            if (CASE == 0)
                // The first pass closes the loop at PC0. The coincident
                // read/write misses once, then PC0 predicts itself.
                expected_pc = commits >= 8 || expected_pc == 6 ? 0 : expected_pc + 2;
            else if (CASE == 1)
                expected_pc = expected_pc == 0 || expected_pc == 2 ? 1 :
                              expected_pc == 1 ? 4 : 2;
            else if (CASE == 2)
                expected_pc = expected_pc == 0 ? 1 :
                              expected_pc == 1 ? (saw_case2_branch ? 4098 : 4096) :
                              expected_pc == 4096 ? 4098 : 0;
            else if (CASE == 3 && XLEN == 16)
                expected_pc = expected_pc == 16 ? 32767 :
                              expected_pc == 32767 ? 32 :
                              expected_pc == 32 ? 1 : 16;
            else if (CASE == 3)
                expected_pc = expected_pc == 0 ? 1 :
                              expected_pc == 1 ? 32767 :
                              expected_pc == 32767 ? 32770 : 0;
            else if (CASE == 4 || CASE == 5)
                expected_pc = expected_pc == 0 ? 4 :
                              expected_pc == 4 ? 2 : 0;
            else if (CASE == 14)
                expected_pc = expected_pc == 0 ? 8 : expected_pc == 8 ? 9 :
                    expected_pc == 9 ? 2 : expected_pc == 2 ? 3 :
                    expected_pc == 3 ? 10 : expected_pc == 10 ? 11 : 12;
            else if (CASE == 24)
                expected_pc = expected_pc == 0 ? 8 : expected_pc == 8 ? 9 :
                    expected_pc == 2 ? 3 : 10;
            else if (CASE == 16)
                expected_pc = expected_pc < 2 ? expected_pc + 1 :
                              expected_pc == 2 ? HIGH_PC :
                              expected_pc == HIGH_PC ? 3 : 2;
            else if (CASE == 15)
                expected_pc = expected_pc == 0 ? 24 :
                              expected_pc == 24 ? 2 :
                              expected_pc == 2 ? 48 :
                              expected_pc == 48 ? 26 :
                              expected_pc == 26 ? 50 : 48;
            else if (CASE < 21)
                expected_pc = 0;
            if (CASE == 2 && dut.x_pc_q == 4096)
                saw_case2_branch <= 1;
            if (CASE == 2 && dut.x_pc_q == 0 && saw_case2_branch) begin
                saw_case2_pc0 <= 1;
                if (dut.x_predict_q)
                    $fatal(1, "BTB false hit at PC0 after PC4096 training");
            end
            if (CASE == 3 && dut.x_pc_q == 32767) begin
                case3_link_seen <= 1;
                link_value = {{(32-XLEN){1'b0}}, dut.x_result};
                if (link_value != (XLEN == 32 ? 32'h0001_0002 : 32'h0000_0002))
                    $fatal(1, "JALL crossing link: XLEN=%0d actual=%h", XLEN, dut.x_result);
            end
            if (CASE == 4 && dut.x_pc_q == 0) begin
                link_value = {{(32-XLEN){1'b0}}, dut.x_result};
                if (link_value != 4)
                    $fatal(1, "aligned JALL link: expected 4 actual %0d", link_value);
                if (case4_jall_seen) begin
                    if (!dut.x_predict_q)
                        $fatal(1, "aligned JALL did not hit BTB after warmup");
                    case4_jall_hit <= 1;
                end
                case4_jall_seen <= 1;
            end
            if (CASE == 5 && dut.x_pc_q == 0 && !case5_jall_seen) begin
                link_value = {{(32-XLEN){1'b0}}, dut.x_result};
                if (link_value != 4)
                    $fatal(1, "delayed aligned JALL link: expected 4 actual %0d", link_value);
                case5_jall_seen <= 1;
            end
            if (CASE == 15 && dut.x_pc_q == 48) begin
                link_value = {{(32-XLEN){1'b0}}, dut.x_result};
                if (link_value != 100)
                    $fatal(1, "CASE15 JALL link: expected byte 100 actual %0d",
                           link_value);
                if (case15_jall_seen && dut.x_predict_q)
                    case15_jall_hit <= 1;
                case15_jall_seen <= 1;
            end
            if ((CASE == 0 || CASE == 1 || CASE == 4 || (CASE >= 12 && CASE <= 16)) && commits >= 24 &&
                cycles != previous + 1) begin
                $display("GAP case=%0d pc=%0d gap=%0d", CASE, dut.x_pc_q,
                         cycles - previous);
                errors <= errors + 1;
            end
            if (commits == 100) begin
                if (CASE >= 25)
                    $fatal(1, "direction, replacement or boundary test did not converge");
                if (CASE >= 17 && CASE <= 23 && (CASE <= 20 || chain_targets < 20))
                    $fatal(1, "chain did not reach expected exit or repeat");
                if (CASE == 0 && allocations > 10)
                    $fatal(1, "collapsed loop kept rewriting the BTB");
                if (allocations == 0)
                    $fatal(1, "BTB test did not exercise allocation");
                if ((CASE == 10 || CASE == 11) && folds < 76)
                    $fatal(1, "expected warm folds");

                if (CASE == 14 && (iflush_commits != 1 || irq_entries != 1 ||
                                   case_r3_writes != 1 || !dut.interrupt_enable_q))
                    $fatal(1, "IFLUSH/IRQ did not preserve successor or IE");
                if ((CASE == 0 || CASE == 1 || CASE == 4 || CASE >= 12) && errors != 0)
                    $fatal(1, "warm control transfers inserted bubbles");
                if (CASE == 2 && (!saw_case2_branch || !saw_case2_pc0))
                    $fatal(1, "CASE2 did not observe trained PC4096 then PC0");
                if (CASE == 3 && !case3_link_seen)
                    $fatal(1, "CASE3 did not observe the high JALL link");
                if (CASE == 4 && !case4_jall_hit)
                    $fatal(1, "CASE4 did not observe a warm aligned JALL hit");
                if (CASE == 5 && (!case5_jall_seen || !case5_delay_used_q))
                    $fatal(1, "CASE5 did not exercise delayed aligned JALL flow");
                if (CASE == 6 && (!case_branch_not_taken ||
                                  case_target_count != 1 ||
                                  case_store_count != 1))
                    $fatal(1, "CASE6 expected exactly one store before recovery");
                if (CASE == 7 && (!case_branch_not_taken ||
                                  case_target_count != 1 ||
                                  case_r3_writes != 1))
                    $fatal(1, "CASE7 expected exactly one MUL before recovery");
                if (CASE == 8 && (!case_branch_not_taken ||
                                  case_target_count != 1 ||
                                  dut.interrupt_enable_q))
                    $fatal(1, "CASE8 wrong-path STI issued or changed interrupt enable");
                if (CASE == 9 && (!case_branch_not_taken ||
                                  case_target_count != 1 ||
                                  !case9_fallthrough || dut.r0_zero_q)) begin
                    $fatal(1, "CASE9 expected one target commit and preserved flags");
                end
                if (CASE == 15 && (!case15_jall_seen || !case15_jall_hit))
                    $fatal(1, "CASE15 JALL conflict did not warm a BTB hit");
                if (CASE < 2)
                    $display("PASS BTB XLEN=%0d CASE=%0d warm consecutive commits=76", XLEN, CASE);
                else
                    $display("PASS BTB XLEN=%0d CASE=%0d directed PC sequence", XLEN, CASE);
                $finish;
            end
            commits <= commits + 1;
            previous <= cycles;
        end
        if (cycles > 2000)
            $fatal(1, "BTB test timeout");
    end
endmodule
`default_nettype wire
