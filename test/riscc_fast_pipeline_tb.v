// Focused cycle-level checks for riscc_fast.
//
// This is deliberately self contained so it can be run without an image
// builder.  The memory model accepts at most one request.  The default mode
// presents a registered response during the following cycle; +WAIT adds a
// deterministic delay, +STALL applies B4 request backpressure, +ZERO returns
// an accepted read on the acceptance edge, and +MIX alternates early and
// delayed responses while also stalling requests.

`default_nettype none

module riscc_fast_pipeline_tb #(
    parameter integer XLEN = 16
);
    // Instructions and architectural PCs are indexed in halfwords, even
    // when an RC32 fetch returns two instructions on the same edge.
    localparam integer MEM_WORDS = 65536;
    localparam integer LANES = XLEN / 8;
    localparam integer ADDR_BITS = XLEN - $clog2(LANES);
    localparam integer HALF_BITS = $clog2(LANES) - 1;
    localparam [XLEN-1:0] IDLE_DATA = {XLEN/16{16'hdead}};
`ifdef RISCC_FAST_SOFT_MUL
    localparam integer MUL_CYCLES = 1 + XLEN/2;
`elsif RISCC_ECP5
    localparam integer MUL_CYCLES = 2;
`else
    localparam integer MUL_CYCLES = 3;
`endif
    localparam integer DATA_BYTE = 16'h0080;
    localparam integer RESULT_BYTE = 16'h00a0;
    localparam integer DONE_BYTE = 16'h00c0;
    localparam integer DATA_HALF = DATA_BYTE >> 1;
    localparam integer RESULT_HALF = RESULT_BYTE >> 1;
    localparam integer DONE_HALF = DONE_BYTE >> 1;
    localparam [15:0] DONE_VALUE = 16'h005a;
    localparam integer CALL_TARGET = XLEN == 32 ? 32'h10040 : 32'h0040;

    reg clk;
    reg rst;
    reg irq;
    wire [ADDR_BITS-1:0] mem_addr;
    wire [XLEN-1:0] mem_rdata;
    wire [XLEN-1:0] mem_wdata;
    wire [LANES-1:0] mem_wmask;
    wire [XLEN-2:0] mem_half = mem_addr << HALF_BITS;
    wire mem_we;
    wire mem_cyc;
    wire mem_stb;
    wire mem_stall;
    wire mem_ack;

    reg [15:0] mem [0:MEM_WORDS-1];
    function automatic [XLEN-1:0] native_word(input integer half_addr);
        native_word = {mem[half_addr + 1], mem[half_addr]};
    endfunction

    integer expected_gap [0:MEM_WORDS-1];
`ifdef RISCC_FAST_SOFT_MUL
    localparam integer FACTOR_HALF = (DONE_BYTE + 4) >> 1;
    reg [31:0] expected_product [0:63];
`endif
    reg [LANES-1:0] expected_mask [0:MEM_WORDS-1];
    reg response_pending_q;
    reg [XLEN-1:0] response_data_q;
    reg [2:0] response_wait_q;
    reg [31:0] cycle_q;
    reg wait_mode;
    reg stall_mode;
    reg idle_stall_mode;
    reg zero_mode;
    reg mix_mode;
    reg ack_high_mode;
    reg mix_early_q;
    reg [31:0] test_case;

    reg done_seen_q;
    reg [3:0] done_age_q;
    reg failed_q;

    integer i;
    integer accepted_count;
    integer response_count;
    integer write_count;
    integer expected_writes;
    integer commit_count;
    integer commit_run;
    integer max_commit_run;
    integer last_commit_cycle;
    integer have_last_commit;
    integer last_commit_pc;
    integer expected_pc;
    integer expected_reads;
    integer read_count;
    reg data_seen_q;
    integer lane;
    integer literal_reads;
    integer call_commits;
    integer loop_taken;
    integer loop_exits;
    integer negative_not_taken;
    integer negative_taken;
    integer wanted_gap;
    integer early_ack_count;
    integer ack_stall_count;
    integer stalled_count;
    integer stable_stall_count;
    integer response_drop_count;
    integer ack_idle_count;
    wire strict_timing = !wait_mode && !stall_mode && !zero_mode &&
                         !mix_mode && !ack_high_mode;
    integer call_pc;
    integer irq_take_count;
    integer irq_epc_errors;
    integer reti_count;
    integer main_data_accepts;
    integer irq_shift_entry_errors;
    integer alias_data_accepts;
    integer alias_addr_errors;
    integer alias_irq_entry_errors;
    reg irq_raised_q;
    reg irq_withdrawn_q;
    localparam integer IRQ_MAIN_LOAD_PC = 12;
    localparam integer IRQ_MAIN_RETURN_PC = IRQ_MAIN_LOAD_PC + 1;
    localparam integer IRQ_SHIFT_RETURN_PC = 16;
`ifdef RISCC_TEST_FAST_A3
    localparam POST_LOADS = 1;
`elsif RISCC_ECP5
    localparam POST_LOADS = 0;
`elsif RISCC_FAST_SOFT_MUL
    localparam POST_LOADS = 0;
`else
    localparam POST_LOADS = XLEN == 32;
`endif
    localparam integer IRQ_ALIAS_SECOND_PC = 16;
    wire shift_irq_case = test_case == 7 || test_case == 9;
    wire irq_case = shift_irq_case || test_case == 5 || test_case == 8;
    wire [31:0] irq_return_pc = test_case == 5 ? IRQ_MAIN_RETURN_PC :
                                shift_irq_case ? IRQ_SHIFT_RETURN_PC : IRQ_ALIAS_SECOND_PC + POST_LOADS;
    reg stall_seen_q;
    reg [ADDR_BITS-1:0] stall_addr_q;
    reg [XLEN-1:0] stall_wdata_q;
    reg [LANES-1:0] stall_wmask_q;
    reg stall_we_q;
    reg stall_cyc_q;
    reg stall_stb_q;
    reg response_drop_q;
    reg [XLEN-1:0] last_response_data_q;

`ifdef RISCC_TEST_FAST_A3
    riscc_fast_a3 dut (
`else
    riscc_fast #(.XLEN(XLEN), .RESET_PC(0)) dut (
`endif
        .clk(clk), .rst(rst), .irq(irq),
        .mem_addr(mem_addr), .mem_rdata(mem_rdata),
        .mem_wdata(mem_wdata), .mem_wmask(mem_wmask), .mem_we(mem_we),
        .mem_cyc(mem_cyc), .mem_stb(mem_stb),
        .mem_stall(mem_stall),
        .mem_ack(mem_ack)
    );

`ifdef RISCC_TEST_FAST_A3
    wire [30:0] execute_pc = dut.f_pc_q - 31'd1;
    wire waiting_data = dut.live_load && !mem_ack;
    wire alias_irq_slot = dut.op_reg && !dut.op_mem; // ADD after the two loads
`else
    wire [XLEN-2:0] execute_pc = dut.x_pc_q;
    wire waiting_data = dut.data_pending || (dut.load_pending_q && !mem_ack);
    wire alias_irq_slot = POST_LOADS ? (!dut.x_memory && dut.x_run_rf_b_q) : dut.x_native_word_q;
`endif

    // ISA encoders used by the programs below (see doc/RISC-C-ISA.md).
    function automatic [15:0] enc_i(
        input [2:0] rd, input [2:0] op, input [7:0] imm);
        enc_i = {2'b10, rd, op, imm};
    endfunction

    function automatic [15:0] enc_mem(
        input store, input [2:0] rs, input [2:0] ra, input [7:0] disp);
        enc_mem = {2'b01, rs, ra, disp[7:1], store};
    endfunction

    function automatic [15:0] enc_r(
        input [2:0] rd, input [2:0] ra, input [4:0] func, input [2:0] rb);
        enc_r = {2'b11, rd, ra, func, rb};
    endfunction

    function automatic [15:0] enc_branch(
        input [2:0] cc, input signed [7:0] relative);
        reg [7:0] rotated;
        begin
            rotated = {relative[7:1], relative[0]};
            // The ISA stores rel8 bit 7 in instruction bit 0 and rel8 bits
            // 6:0 in bits 7:1.
            rotated = {relative[6:0], relative[7]};
            enc_branch = enc_i(cc, 3'b111, rotated);
        end
    endfunction

    task automatic put_i(
        input integer address, input [2:0] rd, input [2:0] op,
        input [7:0] imm);
        begin mem[address] = enc_i(rd, op, imm); end
    endtask

    task automatic expect_data(input integer address, input store);
        begin
            expected_mask[address] = {LANES{1'b1}};
            if (!POST_LOADS) expected_gap[address] = store && XLEN == 32 ? 1 : 2;
            // In the lane test every load is followed by a dependent store
            // or another transfer that has to wait for a refill.
            else if (!store && test_case == 2) expected_gap[address+1] = 2;
            if (store) expected_writes = expected_writes + 1;
            else expected_reads = expected_reads + 1;
        end
    endtask

    task automatic put_mem(
        input integer address, input store, input [2:0] rs,
        input [2:0] ra, input integer disp);
        begin
            mem[address] = enc_mem(store, rs, ra, disp[7:0]);
            expect_data(address, store);
        end
    endtask

    function automatic integer shift_cycles(input integer bits, input right);
`ifdef RISCC_ECP5
        shift_cycles = (bits + 1) / 2;
`else
`ifdef RISCC_TEST_FAST_A3
        if (right) shift_cycles = (bits == 3 || bits == 6 || bits == 7) ? 2 : 1;
        else
`endif
        case (bits)
            1, 2, 4: shift_cycles = 1;
            7:       shift_cycles = 3;
            default: shift_cycles = 2;
        endcase
`endif
    endfunction

    task automatic put_r(
        input integer address, input [2:0] rd, input [2:0] ra,
        input [4:0] func, input [2:0] rb);
        begin
            mem[address] = enc_r(rd, ra, func, rb);
            case (func)
                5'h07: expected_gap[address] = MUL_CYCLES;
                5'h08, 5'h0a, 5'h0b: expect_data(address, func == 5'h0b);
                5'h0c, 5'h0d, 5'h0f: expected_gap[address] = shift_cycles(rb + 1, func != 5'h0f);
                default: ;
            endcase
        end
    endtask

    task automatic put_typed(
        input integer address, input [2:0] rd, input [2:0] ra,
        input [4:0] func, input [2:0] kind, input [LANES-1:0] mask);
        begin
            put_r(address, rd, ra, func, kind);
            expected_mask[address] = mask;
        end
    endtask

    task automatic fail(input [8*96-1:0] message);
        begin
            if (!failed_q) begin
                failed_q = 1'b1;
                $display("FAIL CASE %0d XLEN=%0d: %0s", test_case, XLEN,
                         message);
                $fatal(1, "CASE %0d XLEN=%0d: %0s", test_case, XLEN,
                       message);
            end
        end
    endtask

    // Programs use r7 as a base.  They deliberately finish with a store to
    // DONE_BYTE so the test can stop without depending on a non-ISA halt.
    task automatic init_program;
        integer pc, count;
`ifdef RISCC_FAST_SOFT_MUL
        integer factor, limit;
`endif
        begin
            // Distinct bytes expose swapped lanes and truncated native loads.
            mem[DATA_HALF] = 16'h80a5;
            mem[DATA_HALF + 1] = 16'h1234;
            mem[DATA_HALF + 2] = 16'h0203;
            mem[DATA_HALF + 3] = 16'h0000;
            pc = 0;
            if (test_case == 0) begin
                // Independent operations: after fill, commits must remain
                // adjacent until the first data transaction.
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1; // LDI
                put_i(pc, 3'd1, 3'd0, 8'h11); pc = pc + 1;
                put_i(pc, 3'd2, 3'd0, 8'h22); pc = pc + 1;
                repeat (4) begin
                put_r(pc, 3'd3, 3'd1, 5'h00, 3'd2); pc = pc + 1; // ADD
                put_r(pc, 3'd4, 3'd1, 5'h06, 3'd2); pc = pc + 1; // XOR
                put_r(pc, 3'd5, 3'd1, 5'h04, 3'd2); pc = pc + 1; // AND
                put_r(pc, 3'd6, 3'd1, 5'h05, 3'd2); pc = pc + 1; // OR
                end
                put_mem(pc, 1'b1, 3'd3, 3'd7, RESULT_BYTE-DATA_BYTE);
                pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7, DONE_BYTE-DATA_BYTE);
            end else if (test_case == 1) begin
                // Every ADDI consumes the preceding result.  Write-first RF
                // forwarding is required for this to produce 34.
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd1, 3'd0, 8'd1); pc = pc + 1;
                repeat (16) begin
                    put_i(pc, 3'd1, 3'd2, 8'd1); pc = pc + 1;
                end
                put_r(pc, 3'd1, 3'd1, 5'h00, 3'd1); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd1, 3'd7, RESULT_BYTE-DATA_BYTE);
                pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7, DONE_BYTE-DATA_BYTE);
            end else if (call_pc != 0) begin
                // A load holds JALL in Decode. On RC32 the literal either
                // shares the header word or crosses into the return word.
                put_i(0, 3'd7, 3'd0, DATA_BYTE);
                if (call_pc == 3) put_i(1, 3'd1, 3'd0, 0);
                put_mem(call_pc-1, 1'b0, 3'd3, 3'd7, 0);
                mem[call_pc] = 16'h0034 | (5 << 11) |
                               ((CALL_TARGET >> 16) << 6); // JALL S5
                mem[call_pc+1] = CALL_TARGET[15:0];
                put_r(call_pc+2, 3'd1, 3'd5, 5'h1f, 3'd2); // MFS r1, S5
                put_mem(call_pc+3, 1'b1, 3'd1, 3'd7, RESULT_BYTE-DATA_BYTE);
                put_i(call_pc+4, 3'd6, 3'd0, DONE_VALUE[7:0]);
                put_mem(call_pc+5, 1'b1, 3'd6, 3'd7, DONE_BYTE-DATA_BYTE);
                put_r(CALL_TARGET >> 1, 3'd0, 3'd5, 5'h1f, 3'd0); // RET S5
                // If the return's younger fetch escapes its flush, this
                // uncounted write makes the exactly-once assertion fail.
                mem[(CALL_TARGET >> 1) + 1] =
                    enc_mem(1'b1, 3'd3, 3'd7, RESULT_BYTE-DATA_BYTE);
            end else if (test_case == 4) begin
                // Two backward BNEZ branches and one fall-through exercise
                // the zero flag after r0 writes. BLTZ must fall through for
                // zero, then take after r0 becomes negative.
                put_i(0, 3'd7, 3'd0, DATA_BYTE);
                put_i(1, 3'd0, 3'd0, 8'd3);
                put_i(2, 3'd0, 3'd2, 8'hff); // ADDI r0, -1
                mem[3] = enc_branch(3'd1, -8'sd2); // BNEZ -> 2
                mem[4] = enc_branch(3'd4, 8'sd2); // JMP -> 7
                mem[5] = enc_mem(1'b1, 3'd0, 3'd7, RESULT_BYTE-DATA_BYTE);
                mem[6] = mem[5];
                put_i(7, 3'd0, 3'd0, 8'd0); // LDI r0, 0; clear N
                mem[8] = enc_branch(3'd2, 8'sd1); // BLTZ -> 10, not taken
                put_i(9, 3'd0, 3'd2, 8'hff); // ADDI r0, -1; set N
                mem[10] = enc_branch(3'd2, 8'sd1); // BLTZ -> 12
                mem[11] = enc_mem(1'b1, 3'd0, 3'd7,
                                  RESULT_BYTE-DATA_BYTE);
                put_r(12, 3'd1, 3'd0, 5'h00, 3'd0);
                put_mem(13, 1'b1, 3'd1, 3'd7, RESULT_BYTE-DATA_BYTE);
                put_i(14, 3'd6, 3'd0, DONE_VALUE[7:0]);
                put_mem(15, 1'b1, 3'd6, 3'd7, DONE_BYTE-DATA_BYTE);
            end else if (test_case == 5) begin
                // IRQ vector at halfword 2.  The vector jump leaves room for
                // the handler and starts mainline at halfword 8.  The
                // handler saves the interrupted r0, records one entry,
                // restores r0, and returns through S0. Raise IRQ on the
                // single acceptance of the mainline indexed load.
                mem[0] = enc_branch(3'd4, 8'sd7); // JMP8 -> 8
                mem[2] = enc_r(3'd1, 3'd0, 5'h1f, 3'd3); // MTS S1, r0
                put_i(3, 3'd0, 3'd0, 8'd1);             // LDI r0, 1
                put_mem(4, 1'b1, 3'd0, 3'd7,
                        RESULT_BYTE-DATA_BYTE+4);       // entry flag
                mem[5] = enc_r(3'd0, 3'd1, 5'h1f, 3'd2); // MFS r0, S1
                mem[6] = enc_r(3'd5, 3'd0, 5'h1f, 3'd0); // RETI S0
                put_i(8, 3'd7, 3'd0, DATA_BYTE);
                put_i(9, 3'd0, 3'd0, 0); // LDX index
                pc = 10;
                mem[pc] = enc_r(3'd2, 3'd0, 5'h1f, 3'd0); // CLI
                pc = pc + 1;
                mem[pc] = enc_r(3'd7, 3'd0, 5'h1f, 3'd0); // STI
                pc = pc + 1;
                put_r(pc, 3'd1, 3'd7, 5'h08, 3'd0); // LDX
                pc = pc + 1;
                put_mem(pc, 1'b1, 3'd1, 3'd7,
                        RESULT_BYTE-DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7,
                        DONE_BYTE-DATA_BYTE);
            end else if (test_case == 6) begin
                // Check every encoded count, then consume the final shift
                // immediately in MUL and forward its product to a store.
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd1, 3'd0, 8'h41); pc = pc + 1;
                for (count = 1; count <= 8; count = count + 1) begin
                    put_r(pc, 3'd4, 3'd1, 5'h0f, count-1); pc = pc + 1;
                end
                put_r(pc, 3'd3, 3'd4, 5'h07, 3'd1); // MUL 0x4100 by 0x41
`ifdef RISCC_FAST_SOFT_MUL
                if (XLEN == 32) expected_gap[pc] = 10;
`endif
                pc = pc + 1;
                put_mem(pc, 1'b1, 3'd3, 3'd7,
                        RESULT_BYTE-DATA_BYTE); pc = pc + 1;
                for (count = 1; count <= 8; count = count + 1) begin
                    put_r(pc, 3'd2, 3'd4, 5'h0c, count-1); pc = pc + 1;
                    put_r(pc, 3'd2, 3'd4, 5'h0d, count-1); pc = pc + 1;
                end
`ifdef RISCC_FAST_SOFT_MUL
                // Both sides of each signed-width boundary, with rd = ra.
                if (XLEN == 32) for (count = 0; count < 12; count = count + 1) begin
                    limit = count < 4 ? 32 : count < 8 ? 512 : 32768;
                    factor = (count[1] ? -limit : limit) - count[0];
                    {mem[FACTOR_HALF+2*count+1], mem[FACTOR_HALF+2*count]} = factor;
                    put_mem(pc, 0, 4, 7, 2*FACTOR_HALF-DATA_BYTE+4*count); pc = pc + 1;
                    put_r(pc, 4, 4, 5'h07, 1);
                    expected_product[pc] = factor * 65;
                    expected_gap[pc] = factor >= -32 && factor < 32 ? 5 :
                        factor >= -512 && factor < 512 ? 7 :
                        factor >= -32768 && factor < 32768 ? 10 : 17;
                    pc = pc + 1;
                end
`endif
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7,
                        DONE_BYTE-DATA_BYTE);
            end else if (test_case == 7 || test_case == 9) begin
                // Raise IRQ as the in-place shift enters X. Its successor
                // is a low half so its issue also launches a refill on RC32.
                // Case 9 holds that refill through IRQ withdrawal.
                mem[0] = enc_branch(3'd4, 8'sd7); // JMP8 -> 8
                put_mem(2, 1'b1, 3'd3, 3'd7,
                        RESULT_BYTE-DATA_BYTE+4);       // handler observes r3
                mem[3] = enc_r(3'd5, 3'd0, 5'h1f, 3'd0); // RETI S0
                pc = 8;
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd1, 3'd0, 8'h40); pc = pc + 1;
                put_i(pc, 3'd2, 3'd0, 8'd1); pc = pc + 1;
                mem[pc] = enc_r(3'd2, 3'd0, 5'h1f, 3'd0); pc = pc + 1; // CLI
                mem[pc] = enc_r(3'd7, 3'd0, 5'h1f, 3'd0); pc = pc + 1; // STI
                put_r(pc, 3'd1, 3'd1, 5'h0c, 3'd2); pc = pc + 1; // 64 >> 3
                // Interrupt a multi-step shift (7) or a byte shift (8).
                count = test_case == 7 ? 7 : 8;
                put_r(pc, 3'd3, 3'd1, 5'h0f, count-4); pc = pc + 1;
                put_r(pc, 3'd3, 3'd3, 5'h0c, count-1); pc = pc + 1;
                put_r(pc, 3'd4, 3'd3, 5'h00, 3'd2); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd4, 3'd7,
                        RESULT_BYTE-DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7,
                        DONE_BYTE-DATA_BYTE);
            end else if (test_case == 8) begin
                // LD aliases its base and LDX aliases its index. When LD
                // posts, LDX has issued before the interrupt pin rises.
                mem[0] = enc_branch(3'd4, 8'sd7); // JMP8 -> 8
                mem[2] = enc_r(3'd1, 3'd0, 5'h1f, 3'd3); // MTS S1, r0
                put_i(3, 3'd0, 3'd0, 8'd1);             // LDI r0, 1
                put_mem(4, 1'b1, 3'd0, 3'd5,
                        RESULT_BYTE-DATA_BYTE+4);       // entry flag
                mem[5] = enc_r(3'd0, 3'd1, 5'h1f, 3'd2); // MFS r0, S1
                mem[6] = enc_r(3'd5, 3'd0, 5'h1f, 3'd0); // RETI S0
                pc = 8;
                // Poison every EPC bit so a partial-width IRQ write fails.
                put_i(pc, 3'd0, 3'd0, 8'd0); pc = pc + 1;
                put_i(pc, 3'd0, 3'd2, 8'hff); pc = pc + 1; // ADDI r0,-1
                put_r(pc, 3'd0, 3'd0, 5'h1f, 3'd3); pc = pc + 1; // MTS S0,r0
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd5, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, 8'd4); pc = pc + 1;
                mem[pc] = enc_r(3'd7, 3'd0, 5'h1f, 3'd0); pc = pc + 1; // STI
                put_mem(pc, 1'b0, 3'd7, 3'd7, 0); pc = pc + 1; // LD r7,[r7]
                put_r(pc, 3'd6, 3'd5, 5'h08, 3'd6); pc = pc + 1; // LDX r6,[r5+r6]
                put_r(pc, 3'd1, 3'd7, 5'h00, 3'd6); pc = pc + 1; // ADD r1,r7,r6
                put_mem(pc, 1'b1, 3'd1, 3'd5,
                        RESULT_BYTE-DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd0, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd0, 3'd5,
                        DONE_BYTE-DATA_BYTE);
            end else begin
                // All accesses are one native bus beat, including subwords.
                put_i(pc, 3'd7, 3'd0, DATA_BYTE); pc = pc + 1;
                put_i(pc, 3'd6, 3'd0, DATA_BYTE + 1); pc = pc + 1;
                put_i(pc, 3'd0, 3'd0, 8'd0); pc = pc + 1; // LDX rb
                put_typed(pc, 1, 7, 5'h0a, 0, 1); pc = pc + 1; // LDB
                put_mem(pc, 1'b1, 3'd1, 3'd7, RESULT_BYTE-DATA_BYTE);
                pc = pc + 1;
                put_typed(pc, 2, 7, 5'h0a, 1, 1); pc = pc + 1; // LDBS
                put_mem(pc, 1'b1, 3'd2, 3'd7, RESULT_BYTE-DATA_BYTE+4);
                pc = pc + 1;
                put_typed(pc, 3, 6, 5'h0a, 0, 2); pc = pc + 1; // odd LDB
                put_mem(pc, 1'b1, 3'd3, 3'd7, RESULT_BYTE-DATA_BYTE+8);
                pc = pc + 1;
                put_typed(pc, 4, 6, 5'h0a, 1, 2); pc = pc + 1; // odd LDBS
                put_mem(pc, 1'b1, 3'd4, 3'd7, RESULT_BYTE-DATA_BYTE+12);
                pc = pc + 1;
                put_typed(pc, 1, 6, 5'h0b, 0, 2); pc = pc + 1; // STB odd
                put_mem(pc, 1'b0, 3'd5, 3'd7, 0); pc = pc + 1; // LD
                put_r(pc, 3'd5, 3'd7, 5'h08, 3'd0); pc = pc + 1; // LDX
                put_mem(pc, 1'b1, 3'd5, 3'd7, RESULT_BYTE-DATA_BYTE+16);
                pc = pc + 1;
                if (XLEN == 32) begin
                    put_typed(pc, 5, 7, 5'h0a, 2, 3); pc = pc + 1; // LDH
                    put_mem(pc, 1'b1, 3'd5, 3'd7, RESULT_BYTE-DATA_BYTE+24);
                    pc = pc + 1; // native check of LDH
                    put_typed(pc, 5, 7, 5'h0a, 3, 3); pc = pc + 1; // LDHS
                    put_mem(pc, 1'b1, 3'd5, 3'd7, RESULT_BYTE-DATA_BYTE+28);
                    pc = pc + 1;
                    put_typed(pc, 5, 7, 5'h0b, 2, 3); pc = pc + 1; // STH
                    // Exercise the upper byte lanes independently, then as
                    // a halfword. Keep the low half intact throughout.
                    put_i(pc, 6, 0, DATA_BYTE+3); pc = pc + 1;
                    put_typed(pc, 1, 6, 5'h0b, 0, 8); pc = pc + 1;
                    put_typed(pc, 3, 6, 5'h0a, 1, 8); pc = pc + 1;
                    put_mem(pc, 1, 3, 7, RESULT_BYTE-DATA_BYTE+20); pc = pc + 1;
                    put_i(pc, 6, 0, DATA_BYTE+2); pc = pc + 1;
                    put_typed(pc, 3, 6, 5'h0a, 3, 12); pc = pc + 1;
                    put_mem(pc, 1, 3, 7, RESULT_BYTE-DATA_BYTE+36); pc = pc + 1;
                    put_typed(pc, 4, 6, 5'h0b, 0, 4); pc = pc + 1;
                    put_typed(pc, 3, 6, 5'h0a, 2, 12); pc = pc + 1;
                    put_mem(pc, 1, 3, 7, RESULT_BYTE-DATA_BYTE+40); pc = pc + 1;
                    // The preceding high-half store used the refill slot.
                    put_typed(pc, 5, 6, 5'h0b, 2, 12);
                    expected_gap[pc + POST_LOADS] = 2; pc = pc + 1;
                    // LDPC uses the sequential halfword PC, not the next
                    // refill word. The positive displacement fits rel7.
                    put_i(pc, 3, 1, (DATA_HALF+2-pc-1) << 1);
                    expect_data(pc, 0); pc = pc + 1;
                    put_mem(pc, 1, 3, 7, RESULT_BYTE-DATA_BYTE+44); pc = pc + 1;
                    put_mem(pc, 1, 1, 7, RESULT_BYTE-DATA_BYTE+48); pc = pc + 1;
                    // Two posted stores consume the buffered word. The
                    // next low-half store has to wait for its response.
                    put_mem(pc, 1, 4, 7, RESULT_BYTE-DATA_BYTE+52);
                    expected_gap[pc + POST_LOADS] = 2; pc = pc + 1;
                end
                // The marker is after all checks and is always native-width.
                put_i(pc, 3'd6, 3'd0, DONE_VALUE[7:0]); pc = pc + 1;
                put_mem(pc, 1'b1, 3'd6, 3'd7, DONE_BYTE-DATA_BYTE);
            end
        end
    endtask

    // STALL is independent of ACK.  In particular, the old response may be
    // acknowledged while a replacement command is being held.  The response
    // has priority on the read-data bus; an early response reads the array
    // directly, and an idle bus deliberately drives an invalid value so a
    // core cannot accidentally consume stale SRAM data.
    wire stall_pattern = (cycle_q[2:0] == 3'd2) ||
                         (cycle_q[2:0] == 3'd3);
    // An idle STALL must not prevent Decode from draining a full IF queue.
    assign mem_stall = (idle_stall_mode && !mem_stb) ||
                       (stall_mode && mem_cyc && mem_stb &&
                        ((response_pending_q && response_wait_q == 2'd1) || stall_pattern));
    wire mem_accept = mem_cyc && mem_stb && !mem_stall;
    wire early_response = !response_pending_q && mem_accept &&
                          (zero_mode || ack_high_mode ||
                           (mix_mode && mix_early_q));
    wire data_accept = mem_accept && dut.data_request;
    assign mem_ack = ack_high_mode ||
                     (response_pending_q && (response_wait_q == 2'd1)) ||
                     early_response;
    assign mem_rdata = response_pending_q ? response_data_q :
                       early_response ? native_word(mem_half) : IDLE_DATA;

    // A response is sampled by the CPU at the edge following acceptance.
    // Updating response_data_q at acceptance leaves it stable throughout the
    // response cycle, and accepting on an ACK edge supports replacement.
    always @(posedge clk) begin
        if (rst) begin
            response_pending_q <= 1'b0;
            data_seen_q <= 0;
            read_count <= 0;
            response_data_q <= 0;
            response_wait_q <= 0;
            cycle_q <= 0;
            mix_early_q <= 1'b1;
            accepted_count <= 0;
            response_count <= 0;
            write_count <= 0;
            literal_reads <= 0;
            done_seen_q <= 1'b0;
            done_age_q <= 0;
            early_ack_count <= 0;
            ack_stall_count <= 0;
            stalled_count <= 0;
            stable_stall_count <= 0;
            response_drop_count <= 0;
            ack_idle_count <= 0;
            stall_seen_q <= 1'b0;
            response_drop_q <= 1'b0;
            last_response_data_q <= IDLE_DATA;
            irq_take_count <= 0;
            irq_epc_errors <= 0;
            reti_count <= 0;
            main_data_accepts <= 0;
            irq_shift_entry_errors <= 0;
            alias_data_accepts <= 0;
            alias_addr_errors <= 0;
            alias_irq_entry_errors <= 0;
            irq_raised_q <= 1'b0;
            irq_withdrawn_q <= 1'b0;
        end else begin
            cycle_q <= cycle_q + 1'b1;
            // A pending fetch reserves the held-word slot, separate from
            // the high half already queued in Decode on RC32.
            if ((int'(dut.word_valid_q) + int'(dut.fetch_pending_q)) > 1)
                fail("fetch response and held instruction exceed the Decode slot");

            // Raise the pin just after issue, even for a single-step shift.
            if (shift_irq_case && dut.d_issue && execute_pc == IRQ_SHIFT_RETURN_PC-2 &&
                !irq_raised_q) begin
                irq_raised_q <= 1'b1;
                irq <= 1'b1;
            end

            // Once IRQ entry has been selected, withdraw the pin while an
            // older fetch still delays the vector request. Entry must finish.
            if (test_case == 9 && dut.take_irq && dut.fetch_pending_q &&
                !mem_ack && !irq_withdrawn_q) begin
                irq <= 1'b0;
                irq_withdrawn_q <= 1'b1;
            end

            // Check the original base and index at acceptance, before
            // either can be overwritten by its own load result.
            if (test_case == 8 && data_accept && !mem_we) begin
                if (mem_half != DATA_HALF + 2*alias_data_accepts ||
                    execute_pc != IRQ_ALIAS_SECOND_PC - 1 + alias_data_accepts ||
                    irq_take_count != (POST_LOADS ? 0 : alias_data_accepts))
                    alias_addr_errors <= alias_addr_errors + 1;
                alias_data_accepts <= alias_data_accepts + 1;
                if (alias_data_accepts == 0 && !irq_raised_q) begin
                    irq_raised_q <= 1'b1;
                    irq <= 1'b1;
                end
            end

            if (test_case == 5 && data_accept && !mem_we) begin
                if (mem_half != DATA_HALF || execute_pc != IRQ_MAIN_LOAD_PC)
                    fail("unexpected indexed load before IRQ");
                main_data_accepts <= main_data_accepts + 1;
                irq <= 1'b1;
            end
            if (dut.take_irq && dut.frontend_flush) begin
                if (!irq_case || dut.commit_valid || waiting_data ||
                    last_commit_pc != irq_return_pc-1 || execute_pc != irq_return_pc)
                    fail("IRQ entered outside the expected instruction boundary");
                irq_take_count <= irq_take_count + 1;
                irq <= 1'b0;
                if (shift_irq_case && (dut.in_shift || dut.x_shift_start))
                    irq_shift_entry_errors <= irq_shift_entry_errors + 1;
                if (test_case == 8 && XLEN == 32 && !alias_irq_slot)
                    alias_irq_entry_errors <= alias_irq_entry_errors + 1;
                if (!dut.rf_we || dut.rf_waddr !== 4'h8 ||
                    dut.rf_wdata !== (irq_return_pc << 1)) begin
                    irq_epc_errors <= irq_epc_errors + 1;
                end
            end

            if ((response_pending_q && mem_ack) || early_response)
                response_count <= response_count + 1;

            if (ack_high_mode && mem_ack && (!mem_cyc || !mem_stb))
                ack_idle_count <= ack_idle_count + 1;

            if (early_response)
                early_ack_count <= early_ack_count + 1;
            if (response_pending_q && mem_ack && mem_stall &&
                mem_cyc && mem_stb)
                ack_stall_count <= ack_stall_count + 1;
            if (mem_stall && mem_cyc && mem_stb)
                stalled_count <= stalled_count + 1;

            // A response must belong either to the one accepted command or
            // to the command accepted on this edge.  ACK does not imply that
            // STALL is low: a slave may complete the old command while
            // withholding the replacement.
            if (!ack_high_mode && mem_ack && !response_pending_q &&
                !early_response)
                fail("ACK without an accepted request");
            if (!ack_high_mode && mem_ack && !response_pending_q &&
                !mem_accept)
                fail("early ACK without request acceptance");

            // DAT_O is meaningful only on writes. A concurrent RF write
            // can change its idle value while a fetch is stalled.
            if (stall_seen_q &&
                (stall_addr_q != mem_addr ||
                 (stall_we_q && stall_wdata_q != mem_wdata) ||
                 stall_wmask_q != mem_wmask ||
                 stall_we_q != mem_we ||
                 stall_cyc_q != mem_cyc ||
                 stall_stb_q != mem_stb))
                fail("stalled command changed before acceptance");
            if (mem_stall && mem_cyc && mem_stb) begin
                if (stall_seen_q)
                    stable_stall_count <= stable_stall_count + 1;
                stall_addr_q <= mem_addr;
                stall_wdata_q <= mem_wdata;
                stall_wmask_q <= mem_wmask;
                stall_we_q <= mem_we;
                stall_cyc_q <= mem_cyc;
                stall_stb_q <= mem_stb;
                stall_seen_q <= 1'b1;
            end else begin
                stall_seen_q <= 1'b0;
            end

            // Invalidate an acknowledged response without a replacement,
            // catching accidental reuse of its data on later edges.
            if (response_drop_q && !response_pending_q && !mem_ack &&
                mem_rdata == last_response_data_q) begin
                fail("read response remained valid after ACK");
            end
            response_drop_q <= 1'b0;

            if (response_pending_q && !mem_cyc)
                fail("CYC dropped before the response");

            // At most one request can be in flight.  The only legal overlap
            // is a replacement on the cycle that presents the old ACK.
            if (mem_accept && response_pending_q && !mem_ack)
                fail("accepted a second request before the response");

            // Posted writes retire on acceptance; a delayed load retains
            // ownership through its response. Neither can issue twice.
            if (data_accept) begin
                if (data_seen_q || execute_pc != expected_pc || !expected_mask[expected_pc])
                    fail("duplicate or unexpected data request");
                if (mem_wmask !== expected_mask[expected_pc])
                    fail("incorrect data byte enables");
                if (!mem_we) read_count <= read_count + 1;
                data_seen_q <= 1'b1;
            end
            if (dut.commit_valid) begin
                if ((data_seen_q || data_accept) != (expected_mask[expected_pc] != 0))
                    fail("data instruction did not transfer exactly once");
                data_seen_q <= 1'b0;
            end

            if (mem_accept) begin
                if (mem_half >= MEM_WORDS) fail("address outside test memory");
                if (!dut.data_request && (mem_we || !(&mem_wmask)))
                    fail("fetch must read a full native word");
                // A cross-word literal shares the return word on RC32;
                // fetching it again after RET is not a second literal read.
                if (call_pc != 0 && !call_commits && !dut.data_request &&
                    mem_addr == ((call_pc + 1) >> HALF_BITS))
                    literal_reads <= literal_reads + 1;
                accepted_count <= accepted_count + 1;
                response_pending_q <= 1'b1;
                response_data_q <= native_word(mem_half);
                if (!response_pending_q && early_response) begin
                    // Same-cycle ACK has already completed this request.
                    response_pending_q <= 1'b0;
                    response_wait_q <= 0;
                end else begin
                    // A replacement accepted with an old ACK cannot itself
                    // complete on this edge: the response bus belongs to the
                    // old request.  It therefore gets the next registered
                    // response slot.
                    response_wait_q <= (test_case == 9 && !dut.data_request) ? 3'd5 :
                                       wait_mode ? 3'd2 : 3'd1;
                end
                if (mix_mode && !response_pending_q)
                    mix_early_q <= ~mix_early_q;
                if (mem_we) begin
                    write_count <= write_count + 1;
                    for (lane = 0; lane < LANES; lane = lane + 1)
                        if (mem_wmask[lane])
                            mem[mem_half + lane/2][(lane%2)*8 +: 8] <= mem_wdata[lane*8 +: 8];
                    if (mem_half == DONE_HALF && mem_wdata == DONE_VALUE) begin
                        done_seen_q <= 1'b1;
                        done_age_q <= 0;
                    end
                end
            end else if (response_pending_q && mem_ack) begin
                last_response_data_q <= response_data_q;
                response_drop_q <= 1'b1;
                response_drop_count <= response_drop_count + 1;
                response_pending_q <= 1'b0;
                response_wait_q <= 0;
            end else if (response_pending_q && response_wait_q > 1) begin
                response_wait_q <= response_wait_q - 1'b1;
            end

            if (done_seen_q && done_age_q != 4'hf)
                done_age_q <= done_age_q + 1'b1;
        end
    end

    // Commit counters use the internal X stage metadata, which avoids adding
    // test-only ports to the production core.  A run of adjacent commits is
    // the direct observable for one IPC on this in-order machine.
    always @(posedge clk) begin
        if (!rst) begin
            if (dut.take_irq && dut.frontend_flush) expected_pc <= 2;
            if (dut.commit_valid && !dut.run_commit && !dut.in_shift && !dut.in_mul)
                fail("ordinary instruction committed without run_commit");
            if (dut.commit_valid) begin
                if (!have_last_commit && strict_timing &&
                    (test_case == 0 || test_case == 1) && cycle_q != 2)
                    fail("compact fetch startup did not take three edges");
                // Follow the program, not the refill address: a posted
                // store can preselect a word beyond its actual successor.
                if (execute_pc !== expected_pc) begin
                    $display("PC expected=%0d actual=%0d", expected_pc, execute_pc);
                    fail("unexpected commit PC");
                end
                expected_pc <= expected_pc + 1;
                if (call_pc != 0 && expected_pc == call_pc) begin
                    call_commits <= call_commits + 1;
                    expected_pc <= CALL_TARGET >> 1;
                end else if (call_pc != 0 && expected_pc == (CALL_TARGET >> 1))
                    expected_pc <= call_pc + 2;
                else if (irq_case && expected_pc == 0)
                    expected_pc <= 8;
                else if (irq_case && expected_pc == (shift_irq_case ? 3 : 6)) begin
                    reti_count <= reti_count + 1;
                    expected_pc <= irq_return_pc;
                end else if (test_case == 4) begin
                    if (expected_pc == 3 && loop_taken < 2) expected_pc <= 2;
                    if (expected_pc == 4) expected_pc <= 7;
                    if (expected_pc == 10) expected_pc <= 12;
                end
                if (test_case == 6 && expected_pc >= 2 && expected_pc <= 9 &&
                    (!dut.rf_we || dut.rf_waddr != 4 ||
                     dut.rf_wdata !== (32'h41 << (expected_pc-1)) ||
                     dut.in_shift != (expected_gap[expected_pc] > 1)))
                    fail("incorrect shift result or continuation state");
`ifdef RISCC_FAST_SOFT_MUL
                if (test_case == 6 && XLEN == 32 && dut.in_mul && expected_pc != 10 &&
                    (!dut.rf_we || dut.rf_waddr != 4 || dut.rf_wdata !== expected_product[expected_pc]))
                    fail("incorrect signed-width boundary product");
`endif
                if (test_case == 4 && have_last_commit && last_commit_pc == 3) begin
                    if (execute_pc == 2) loop_taken <= loop_taken + 1;
                    else if (execute_pc == 4) loop_exits <= loop_exits + 1;
                    else fail("conditional branch committed an unexpected PC");
                end
                if (test_case == 4 && have_last_commit && last_commit_pc == 8) begin
                    if (execute_pc == 9)
                        negative_not_taken <= negative_not_taken + 1;
                    else
                        fail("BLTZ did not fall through for nonnegative r0");
                end
                if (test_case == 4 && have_last_commit && last_commit_pc == 10) begin
                    if (execute_pc == 12)
                        negative_taken <= negative_taken + 1;
                    else
                        fail("BLTZ did not take after the preceding r0 write");
                end
                commit_count <= commit_count + 1;
                if (have_last_commit && cycle_q == last_commit_cycle + 1)
                    commit_run <= commit_run + 1;
                else
                    commit_run <= 1;
                if (have_last_commit && cycle_q == last_commit_cycle + 1 &&
                    commit_run + 1 > max_commit_run)
                    max_commit_run <= commit_run + 1;
                if (have_last_commit && strict_timing && test_case != 9) begin
                    wanted_gap = expected_gap[expected_pc];
                    // A taken redirect costs one bubble. IRQ also displaces
                    // the instruction that would otherwise have retired.
                    if (irq_case && expected_pc == 2) begin
                        wanted_gap = wanted_gap + 2;
                        // A posted load commits one edge before its ACK.
                        if (POST_LOADS && (test_case == 5 || test_case == 8))
                            wanted_gap = wanted_gap + 1;
                    end
                    else if (expected_pc != last_commit_pc + 1) wanted_gap = wanted_gap + 1;
                    if (cycle_q - last_commit_cycle != wanted_gap) begin
                        $display("GAP pc=%0d expected=%0d actual=%0d", execute_pc,
                                 wanted_gap, cycle_q-last_commit_cycle);
                        fail("commit latency did not match the contract");
                    end
                end
                have_last_commit <= 1;
                last_commit_cycle <= cycle_q;
                last_commit_pc <= execute_pc;
            end
        end
    end

    task automatic check_results;
        begin
            if (!done_seen_q)
                fail("program did not reach completion marker");
            if (response_count > accepted_count ||
                accepted_count - response_count > 1)
                fail("memory response was lost or duplicated");
            if (write_count != expected_writes || read_count != expected_reads || data_seen_q)
                fail("unexpected number of native data transfers");
            if (native_word(DONE_HALF) !== DONE_VALUE)
                fail("completion marker write is incorrect");
            if (test_case == 0) begin
                if (native_word(RESULT_HALF) !== 16'h0033)
                    fail("independent ALU result mismatch");
                if (zero_mode && max_commit_run < 4)
                    fail("same-cycle ACK did not sustain simple-op IPC");
            end else if (test_case == 1) begin
                if (native_word(RESULT_HALF) !== 16'h0022)
                    fail("dependent ALU forwarding result mismatch");
                if (zero_mode && max_commit_run < 4)
                    fail("same-cycle ACK did not sustain dependent-op IPC");
            end else if (call_pc != 0) begin
                if (native_word(RESULT_HALF) !== (call_pc + 2) * 2)
                    fail("JALL link/return PC mismatch");
                if (literal_reads != 1 || call_commits != 1)
                    fail("JALL header or literal processed more than once");
            end else if (test_case == 4) begin
                if (mem[RESULT_HALF] !== 16'hfffe ||
                    (XLEN == 32 && mem[RESULT_HALF + 1] !== 16'hffff))
                    fail("conditional branch loop result mismatch");
                if (loop_taken != 2 || loop_exits != 1)
                    fail("conditional branch loop took the wrong path");
                if (negative_not_taken != 1)
                    fail("negative branch did not fall through for nonnegative r0");
                if (negative_taken != 1)
                    fail("negative branch did not take the dependent path");
            end else if (test_case == 5) begin
                if (native_word(RESULT_HALF) !== XLEN'(32'h123480a5))
                    fail("IRQ interrupted native load result mismatch");
                if (native_word(RESULT_HALF + 2) !== 1)
                    fail("IRQ handler did not record exactly one entry");
                if (main_data_accepts != 1)
                    fail("load was replayed or lost around IRQ");
                if (irq_take_count != 1 || irq_epc_errors != 0)
                    fail("IRQ did not save the next instruction EPC");
                if (reti_count != 1)
                    fail("IRQ handler did not return through RETI");
            end else if (test_case == 6) begin
                if (native_word(RESULT_HALF) !== XLEN'(32'h00108100))
                    fail("shift or multiply result mismatch");
                if (ack_high_mode && !ack_idle_count)
                    fail("ACK_HIGH did not remain asserted while idle");
            end else if (test_case == 7 || test_case == 9) begin
                if (native_word(RESULT_HALF) !== 2 ||
                    native_word(RESULT_HALF + 2) !== 1)
                    fail("shift feedback or dependent result mismatch");
                if (irq_take_count != 1 || irq_epc_errors != 0 ||
                    irq_shift_entry_errors != 0)
                    fail("IRQ was not deferred until shift completion");
                if (reti_count != 1)
                    fail("shift IRQ handler did not return through RETI");
                if (test_case == 9 && !irq_withdrawn_q)
                    fail("IRQ was not withdrawn during a pending redirect");
            end else if (test_case == 8) begin
                if (native_word(RESULT_HALF) !== XLEN'(32'h123482a8))
                    fail("aliased load or dependent result mismatch");
                if (native_word(RESULT_HALF + 2) !== 1)
                    fail("aliased-load IRQ handler did not record one entry");
                if (alias_data_accepts != 2 || alias_addr_errors != 0)
                    fail("aliased native loads used incorrect addresses or order");
                if (irq_take_count != 1 || irq_epc_errors != 0 ||
                    alias_irq_entry_errors != 0)
                    fail("aliased-load IRQ saved the wrong EPC");
                if (reti_count != 1)
                    fail("aliased-load IRQ handler did not return through RETI");
            end else begin
                if (native_word(RESULT_HALF) !== 16'h00a5 ||
                    native_word(RESULT_HALF + 2) !== XLEN'(32'hffffffa5) ||
                    native_word(RESULT_HALF + 4) !== 16'h0080 ||
                    native_word(RESULT_HALF + 6) !== XLEN'(32'hffffff80))
                    fail("byte load or sign extension mismatch");
                if (native_word(RESULT_HALF + 8) !== XLEN'(32'h1234a5a5))
                    fail("native/indexed load mismatch");
                if (XLEN == 32) begin
                    if (native_word(RESULT_HALF + 10) !== 32'hffffffa5 ||
                        native_word(RESULT_HALF + 12) !== 32'h0000a5a5 ||
                        native_word(RESULT_HALF + 14) !== 32'hffffa5a5 ||
                        native_word(RESULT_HALF + 18) !== 32'hffffa534 ||
                        native_word(RESULT_HALF + 20) !== 32'h0000a580 ||
                        native_word(DATA_HALF) !== 32'ha5a5a5a5)
                        fail("RC32 byte or halfword lane mismatch");
                    if (native_word(RESULT_HALF + 22) !== 32'h00000203 ||
                        native_word(RESULT_HALF + 24) !== 32'h000000a5 ||
                        native_word(RESULT_HALF + 26) !== 32'hffffff80)
                        fail("LDPC or consecutive stores mismatch");
                end
            end
            $display("PASS CASE %0d XLEN=%0d cycles=%0d commits=%0d max_ipc_run=%0d accepts=%0d responses=%0d early_acks=%0d ack_stalls=%0d stalls=%0d stable_stalls=%0d response_drops=%0d ack_idle=%0d",
                     test_case, XLEN, cycle_q, commit_count, max_commit_run,
                     accepted_count, response_count, early_ack_count,
                     ack_stall_count, stalled_count, stable_stall_count,
                     response_drop_count, ack_idle_count);
            $finish(0);
        end
    endtask

    initial begin
        clk = 1'b0;
        rst = 1'b1;
        irq = 1'b0;
        wait_mode = $test$plusargs("WAIT");
        mix_mode = $test$plusargs("MIX");
        ack_high_mode = $test$plusargs("ACK_HIGH");
        stall_mode = $test$plusargs("STALL") || mix_mode;
        idle_stall_mode = $test$plusargs("IDLE_STALL");
        zero_mode = $test$plusargs("ZERO");
        if (!$value$plusargs("CASE=%d", test_case))
            test_case = 0;
        call_pc = test_case == 3 ? 2 : test_case == 10 ? 3 : 0;
        for (i = 0; i < MEM_WORDS; i = i + 1) begin
            mem[i] = 16'h8000; // LDI r0, 0: defined filler
            expected_gap[i] = 1;
            expected_mask[i] = 0;
        end
        expected_reads = 0;
        expected_writes = 0;
        loop_taken = 0;
        loop_exits = 0;
        negative_not_taken = 0;
        negative_taken = 0;
        wanted_gap = 0;
        init_program();
        accepted_count = 0;
        response_count = 0;
        commit_count = 0;
        commit_run = 0;
        max_commit_run = 0;
        last_commit_cycle = 0;
        have_last_commit = 0;
        last_commit_pc = 0;
        expected_pc = 0;
        call_commits = 0;
        failed_q = 1'b0;

        stall_seen_q = 1'b0;
        response_drop_q = 1'b0;
        early_ack_count = 0;
        ack_stall_count = 0;
        stalled_count = 0;
        stable_stall_count = 0;
        response_drop_count = 0;
        ack_idle_count = 0;
        mix_early_q = 1'b1;
        last_response_data_q = IDLE_DATA;
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst = 1'b0;
        forever begin
            @(posedge clk);
            if (done_seen_q && done_age_q >= 4)
                check_results();
            if (cycle_q > 10000)
                fail("watchdog expired");
        end
    end

    always #1 clk = ~clk;
endmodule

`default_nettype wire
