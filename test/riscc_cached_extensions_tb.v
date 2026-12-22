// Architectural extension checks for riscc_cached.
//
// The test uses the public backing port only.  Programs write every result to
// an architectural result area, so the checker does not depend on
// pipeline state or extension latency.  MULLHU is enabled by MULLHU, compact
// register-count shifts by VSH, and direct S-register addition by ADDS.

`default_nettype none

module riscc_cached_extensions_tb #(
    parameter integer XLEN = 16,
    parameter integer MULLHU = 0,
    parameter integer VSH = 0,
    parameter integer ADDS = 0
);
    localparam integer MEM_WORDS = 1 << 14;
    // Leave enough low memory for the generated RC32 MULLHU+VSH+ADDS image.
    localparam integer RESULT_BASE = 32'h00004000;
    localparam integer DATA_BASE = 32'h00004400;
    localparam integer DONE_BASE = 32'h00004800;
    localparam integer RESULT_SLOTS = 64;
    localparam integer RESULT_SLOT_BAD = 14;
    localparam integer RESULT_SLOT_IRQ = 15;
    localparam integer RESULT_SLOT_SHIFT = 16;
    localparam integer RESULT_SLOT_DONE = 0;
    localparam integer WORD_BYTES = XLEN == 32 ? 4 : 2;
    localparam [31:0] MUL_A32 = XLEN == 32 ? 32'h10010000 : 32'h0000f0f0;
    localparam [31:0] MUL_B32 = XLEN == 32 ? 32'h00010001 : 32'h000000f0;
    localparam [31:0] SHIFT_VALUE32 = XLEN == 32 ? 32'ha5a50001 : 32'h0000a5a5;
    localparam [31:0] SHIFT_NEG32 = XLEN == 32 ? 32'h80010001 : 32'h00008001;
    localparam [XLEN-1:0] MUL_A = MUL_A32[XLEN-1:0];
    localparam [XLEN-1:0] MUL_B = MUL_B32[XLEN-1:0];
    localparam [XLEN-1:0] SHIFT_VALUE = SHIFT_VALUE32[XLEN-1:0];
    localparam [XLEN-1:0] SHIFT_NEG = SHIFT_NEG32[XLEN-1:0];
    // Every architectural count, explicit masked aliases, and a few
    // deterministic nontrivial operands are covered without widening the
    // result displacement window.
    localparam integer SHIFT_CASES = XLEN + 2;
    localparam integer SHIFT_RANDOM = 4;
    localparam integer SHIFT_TOTAL = SHIFT_CASES + SHIFT_RANDOM;
    localparam integer MUL_VECTORS = 10;
    localparam integer ADDS_VECTORS = 16;
    localparam integer ADDS_RESULTS = ADDS_VECTORS + 2 + MULLHU;
    localparam integer IMMEDIATE_CASES = 16;
    localparam integer STREAMS = 8;
    localparam integer STREAM_CASES = SHIFT_TOTAL;
    localparam integer IRQ_DEFAULT = 180;

    reg clk = 1'b0;
    reg rst = 1'b1;
    reg irq = 1'b0;
    always #1 clk = ~clk;

    wire [XLEN-3:0] mem_addr;
    wire [31:0] mem_rdata;
    wire [31:0] mem_wdata;
    wire [3:0] mem_wmask;
    wire mem_we, mem_cacheable, mem_cyc, mem_stb, mem_ack;
    reg mem_stall;

    reg [31:0] backing [0:MEM_WORDS-1];
    reg [31:0] response_data_q;
    reg response_pending_q;
    reg [15:0] lfsr_q;
    reg [15:0] stall_seed_cfg_q;
    reg stall_enable_q;
    reg stall_cacheable_only_q;
    integer cycle_q;
    integer max_cycles_q;
    integer irq_cycle_q;
    integer irq_entries_q;
    reg irq_done_q;
    integer done_writes_q;
    integer result_writes_q;
    integer bad_writes_q;
    integer failures_q;
    // Fold generated words through an observable sink.  This keeps Verilator
    // from eliding nested-task memory writes in the large RC32 image.
    reg [31:0] codegen_checksum_q;
    integer i;

    reg [31:0] expected [0:RESULT_SLOTS-1];
    reg expected_valid [0:RESULT_SLOTS-1];
    reg seen [0:RESULT_SLOTS-1];
    reg [31:0] stream_expected [0:STREAMS-1][0:STREAM_CASES-1];
    integer stream_seen [0:STREAMS-1];
    reg [31:0] adds_expected [0:ADDS_RESULTS-1];
    integer adds_seen;

    assign mem_ack = response_pending_q;
    assign mem_rdata = response_data_q;

    // The cache may replace a completed beat on the ACK edge.  The optional
    // deterministic stall is applied before acceptance, so ACK and STALL
    // never overlap.
    always @* begin
        mem_stall = 1'b0;
        if (stall_enable_q && mem_cyc && mem_stb &&
            (!stall_cacheable_only_q || mem_cacheable))
            mem_stall = lfsr_q[0];
    end

    riscc_cached #(
        .XLEN(XLEN),
        .MULLHU(MULLHU),
        .VSH(VSH),
        .ADDS(ADDS),
        .RESET_PC(0)
    ) dut (
        .clk(clk), .rst(rst), .irq(irq),
        .mem_cacheable(mem_cacheable), .mem_addr(mem_addr),
        .mem_rdata(mem_rdata), .mem_wdata(mem_wdata),
        .mem_wmask(mem_wmask), .mem_we(mem_we),
        .mem_cyc(mem_cyc), .mem_stb(mem_stb),
        .mem_stall(mem_stall), .mem_ack(mem_ack)
    );

    function automatic [15:0] enc_i(
        input [2:0] rd, input [2:0] op, input [7:0] imm);
        enc_i = {2'b10, rd, op, imm};
    endfunction

    function automatic [15:0] enc_r(
        input [2:0] rd, input [2:0] ra, input [4:0] func,
        input [2:0] rb);
        enc_r = {2'b11, rd, ra, func, rb};
    endfunction

    function automatic [15:0] enc_mem(
        input store, input [2:0] rs, input [2:0] ra, input [7:0] disp);
        begin
            enc_mem = XLEN == 32 ?
                {2'b01, rs, ra, disp[7:2], disp[7], store} :
                {2'b01, rs, ra, disp[7:1], store};
        end
    endfunction

    function automatic [15:0] enc_branch(
        input [2:0] cc, input signed [7:0] relative);
        reg [7:0] rotated;
        begin
            rotated = {relative[6:0], relative[7]};
            enc_branch = enc_i(cc, 3'b111, rotated);
        end
    endfunction

    function automatic integer branch_rel(
        input integer pc, input integer target);
        branch_rel = (target >> 1) - (pc >> 1) - 1;
    endfunction

    function automatic [XLEN-1:0] shift_expected(
        input [XLEN-1:0] value, input integer count, input integer op);
        integer n;
        begin
            n = count & (XLEN == 32 ? 31 : 15);
            case (op)
                2: shift_expected = value << n;
                3: shift_expected = value >> n;
                default: shift_expected = $signed(value) >>> n;
            endcase
        end
    endfunction

    function automatic [7:0] imm8(input integer value);
        begin imm8 = value[7:0]; end
    endfunction

    function automatic [XLEN-1:0] xlen_value(input integer value);
        begin xlen_value = value[XLEN-1:0]; end
    endfunction

    function automatic integer value_count(input [XLEN-1:0] value);
        begin value_count = {{(32-XLEN){1'b0}}, value}; end
    endfunction

    function automatic [XLEN-1:0] mul_vec_a(input integer index);
        reg [31:0] value;
        begin
            if (XLEN == 16) begin
                case (index)
                    0: value = 32'h0000ffff;
                    1: value = 32'h00008001;
                    2: value = 32'h00007fff;
                    3: value = 32'h000000ff;
                    4: value = 32'h00001234;
                    5: value = 32'h0000aaaa;
                    6: value = 32'h00000001;
                    7: value = 32'h0000f001;
                    8: value = 32'h00000101;
                    default: value = 32'h00005555;
                endcase
            end else begin
                case (index)
                    0: value = 32'hffffffff;
                    1: value = 32'h80000001;
                    2: value = 32'h7fffffff;
                    3: value = 32'h00ff00ff;
                    4: value = 32'h12345678;
                    5: value = 32'haaaaaaaa;
                    6: value = 32'h00000001;
                    7: value = 32'hf0000001;
                    8: value = 32'h00010001;
                    default: value = 32'h55555555;
                endcase
            end
            mul_vec_a = value[XLEN-1:0];
        end
    endfunction

    function automatic [XLEN-1:0] mul_vec_b(input integer index);
        reg [31:0] value;
        begin
            if (XLEN == 16) begin
                case (index)
                    0: value = 32'h0000ffff;
                    1: value = 32'h0000ffff;
                    2: value = 32'h00008001;
                    3: value = 32'h0000ff01;
                    4: value = 32'h0000fedc;
                    5: value = 32'h00005555;
                    6: value = 32'h0000ffff;
                    7: value = 32'h00000003;
                    8: value = 32'h00001001;
                    default: value = 32'h0000aaaa;
                endcase
            end else begin
                case (index)
                    0: value = 32'hffffffff;
                    1: value = 32'hffffffff;
                    2: value = 32'h80000001;
                    3: value = 32'hff01ff01;
                    4: value = 32'hfedcba98;
                    5: value = 32'h55555555;
                    6: value = 32'hffffffff;
                    7: value = 32'h00000003;
                    8: value = 32'h10010000;
                    default: value = 32'haaaaaaaa;
                endcase
            end
            mul_vec_b = value[XLEN-1:0];
        end
    endfunction

    function automatic [XLEN-1:0] shift_random_value(input integer index);
        reg [31:0] value;
        begin
            if (XLEN == 16) begin
                case (index)
                    0: value = 32'h00000000;
                    1: value = 32'h00000001;
                    2: value = 32'h00007e81;
                    default: value = 32'h0000c33c;
                endcase
            end else begin
                case (index)
                    0: value = 32'h00000000;
                    1: value = 32'h00000001;
                    2: value = 32'h7e817e81;
                    default: value = 32'hc33cc33c;
                endcase
            end
            shift_random_value = value[XLEN-1:0];
        end
    endfunction

    function automatic integer shift_random_count(input integer index);
        begin
            case (index)
                0: shift_random_count = XLEN + 17;
                1: shift_random_count = 2*XLEN + 5;
                2: shift_random_count = 3*XLEN + 1;
                default: shift_random_count = 127;
            endcase
        end
    endfunction

    task automatic put16(input integer address, input [15:0] value);
        reg [31:0] old_word;
        begin
            if (XLEN == 32 && address < 16)
                codegen_checksum_q = codegen_checksum_q ^ {16'b0, value};
            old_word = backing[address >> 2];
            if (address[1])
                backing[address >> 2] = {value, old_word[15:0]};
            else
                backing[address >> 2] = {old_word[31:16], value};
        end
    endtask

    task automatic put_word(input integer address, input [31:0] value);
        begin backing[address >> 2] = value; end
    endtask

    task automatic emit_i(
        inout [31:0] pc, input [2:0] rd, input [2:0] op, input [7:0] imm);
        reg [15:0] instruction;
        begin
            instruction = enc_i(rd, op, imm);
            if (XLEN == 32 && pc < 40)
                codegen_checksum_q = codegen_checksum_q ^ {16'b0, instruction};
            put16(pc, instruction); pc = pc + 2;
        end
    endtask

    task automatic emit_r(
        inout [31:0] pc, input [2:0] rd, input [2:0] ra,
        input [4:0] func, input [2:0] rb);
        reg [15:0] instruction;
        begin
            instruction = enc_r(rd, ra, func, rb);
            put16(pc, instruction); pc = pc + 2;
        end
    endtask

    task automatic emit_mts(
        inout [31:0] pc, input [2:0] sreg, input [2:0] rs);
        begin
            emit_r(pc, sreg, rs, 5'h1f, 3'd3); // MTS S[sreg], r[rs]
        end
    endtask

    task automatic emit_cli(inout [31:0] pc);
        begin emit_r(pc, 3'd2, 3'd0, 5'h1f, 3'd0); end
    endtask

    task automatic emit_sti(inout [31:0] pc);
        begin emit_r(pc, 3'd7, 3'd0, 5'h1f, 3'd0); end
    endtask

    // The encoding places the S-register on the existing RF A port and the
    // GPR on port B.  Keep the public spelling in the task as ADDS rd, Sa, rb.
    task automatic emit_adds(
        inout [31:0] pc, input [2:0] rd, input [2:0] sreg,
        input [2:0] rb);
        begin
            emit_r(pc, rd, sreg, 5'h18, rb);
        end
    endtask

    task automatic emit_store_base(
        inout [31:0] pc, input [2:0] rs, input [2:0] base,
        input integer slot);
        integer disp;
        begin
            disp = slot * WORD_BYTES;
            put16(pc, enc_mem(1'b1, rs, base, disp[7:0]));
            pc = pc + 2;
        end
    endtask

    task automatic emit_store(
        inout [31:0] pc, input [2:0] rs, input integer slot);
        reg [31:0] next_pc;
        begin
            // Keep the caller PC explicit while composing a nested store.
            next_pc = pc;
            emit_store_base(next_pc, rs, 3'd7, slot);
            pc = next_pc;
        end
    endtask

    task automatic emit_load(
        inout [31:0] pc, input [2:0] rd, input [2:0] base,
        input integer disp);
        begin
            put16(pc, enc_mem(1'b0, rd, base, disp[7:0]));
            pc = pc + 2;
        end
    endtask

    task automatic emit_const(
        inout [31:0] pc, input [2:0] rd, input [XLEN-1:0] value);
        integer shift_count;
        reg [31:0] next_pc;
        begin
            next_pc = pc;
            if (XLEN == 16) begin
                emit_i(next_pc, rd, 3'd1, value[15:8]);
                emit_i(next_pc, rd, 3'd5, value[7:0]);
            end else begin
                emit_i(next_pc, rd, 3'd0, value[XLEN-1 -: 8]);
                for (shift_count = XLEN-16; shift_count >= 0; shift_count = shift_count - 8) begin
                    emit_r(next_pc, rd, rd, 5'h0f, 3'd7); // SLLI by eight
                    // ORI is required here: ADDI sign-extends bytes such as
                    // A5 and corrupts constants with high bytes set.
                    emit_i(next_pc, rd, 3'd5, value[shift_count +: 8]);
                end
            end
            pc = next_pc;
            // Keep nested task PC updates observable in the large RC32 image.
            codegen_checksum_q = codegen_checksum_q ^ pc;
        end
    endtask

    task automatic expect_slot(
        input integer slot, input [XLEN-1:0] value);
        begin
            expected[slot] = {{(32-XLEN){1'b0}}, value};
            expected_valid[slot] = 1'b1;
        end
    endtask

    task automatic expect_stream(
        input integer stream, input integer index,
        input [XLEN-1:0] value);
        begin
            stream_expected[stream][index] = {{(32-XLEN){1'b0}}, value};
        end
    endtask

    task automatic expect_adds(
        input integer index, input [XLEN-1:0] value);
        begin
            adds_expected[index] = {{(32-XLEN){1'b0}}, value};
        end
    endtask

    task automatic emit_branch_bad(
        inout [31:0] pc, input [2:0] cc, input integer bad_slot);
        integer target;
        integer relative;
        reg [31:0] next_pc;
        begin
            next_pc = pc;
            target = next_pc + 4;
            relative = branch_rel(next_pc, target);
            put16(next_pc, enc_branch(cc, relative[7:0]));
            next_pc = next_pc + 2;
            emit_store(next_pc, 3'd0, bad_slot);
            pc = next_pc;
        end
    endtask

    task automatic emit_mullhu(
        inout [31:0] pc, input [2:0] rl, input [2:0] rh, input [2:0] rb,
        input integer low_slot, input integer high_slot);
        reg [2*XLEN-1:0] product;
        reg [XLEN-1:0] va;
        reg [XLEN-1:0] vb;
        reg [31:0] next_pc;
        begin
            next_pc = pc;
            emit_const(next_pc, 3'd4, MUL_A);
            emit_const(next_pc, 3'd2, MUL_B);
            emit_r(next_pc, rl, rh, 5'h14, rb);
            va = rh == 3'd4 ? MUL_A :
                 rh == 3'd2 ? MUL_B : {XLEN{1'b0}};
            vb = rb == 3'd4 ? MUL_A :
                 ((rb == 3'd2) || (rb == 3'd6)) ? MUL_B : {XLEN{1'b0}};
            product = va * vb;
            expect_slot(low_slot, product[XLEN-1:0]);
            expect_slot(high_slot, product[2*XLEN-1:XLEN]);
            pc = next_pc;
        end
    endtask

    task automatic emit_mullhu_vector(
        inout [31:0] pc, input integer index, input [2:0] rl,
        input [2:0] rh, input [2:0] rb);
        reg [XLEN-1:0] va;
        reg [XLEN-1:0] vb;
        reg [XLEN-1:0] source_a;
        reg [XLEN-1:0] source_b;
        reg [2*XLEN-1:0] product;
        integer next_pc;
        begin
            va = mul_vec_a(index);
            vb = mul_vec_b(index);
            next_pc = pc;
            emit_const(next_pc, 3'd4, va);
            emit_const(next_pc, 3'd2, vb);
            emit_r(next_pc, rl, rh, 5'h14, rb);
            source_a = rh == 3'd4 ? va :
                       rh == 3'd2 ? vb : {XLEN{1'b0}};
            source_b = rb == 3'd4 ? va :
                       rb == 3'd2 ? vb : {XLEN{1'b0}};
            product = source_a * source_b;
            stream_expected[3][index] = {{(32-XLEN){1'b0}}, product[XLEN-1:0]};
            stream_expected[4][index] = {{(32-XLEN){1'b0}}, product[2*XLEN-1:XLEN]};
            emit_store(next_pc, rl, 10);
            emit_store(next_pc, rh, 11);
            pc = next_pc;
        end
    endtask

    task automatic emit_immediate_vector(inout [31:0] pc, input integer index);
        integer next_pc;
        reg [XLEN-1:0] value;
        integer count;
        begin
            next_pc = pc;
            count = (index & 7) + 1;
            value = index < 8 ? (SHIFT_VALUE >> 1) : SHIFT_NEG;
            emit_const(next_pc, 3'd1, value);
            emit_r(next_pc, 3'd3, 3'd1, 5'h0f, index[2:0]); // SLLI
            emit_store(next_pc, 3'd3, 24);
            expect_stream(5, index, value << count);
            emit_r(next_pc, 3'd4, 3'd1, 5'h0c, index[2:0]); // SRLI
            emit_store(next_pc, 3'd4, 25);
            expect_stream(6, index, value >> count);
            emit_r(next_pc, 3'd0, 3'd1, 5'h0d, index[2:0]); // SRAI
            emit_branch_bad(next_pc, index < 8 ? 3'd3 : 3'd2, RESULT_SLOT_BAD);
            emit_store(next_pc, 3'd0, 26);
            expect_stream(7, index, $signed(value) >>> count);
            pc = next_pc;
        end
    endtask

    task automatic emit_adds_vector(
        inout [31:0] pc, input integer index, input [2:0] rd,
        input [2:0] ra, input [2:0] sreg);
        reg [XLEN-1:0] gpr_value;
        reg [XLEN-1:0] s_value;
        reg [XLEN-1:0] result;
        reg [31:0] next_pc;
        begin
            case (((index >> 3) + index) & 3)
                0: begin gpr_value = {XLEN{1'b1}}; s_value = {{(XLEN-1){1'b0}}, 1'b1}; end
                1: begin gpr_value = {XLEN{1'b1}}; s_value = {XLEN{1'b1}}; end
                2: begin gpr_value = {1'b1, {(XLEN-1){1'b0}}}; s_value = {{(XLEN-1){1'b0}}, 1'b1}; end
                default: begin gpr_value = {{(XLEN-1){1'b0}}, 1'b1}; s_value = {1'b1, {(XLEN-1){1'b0}}}; end
            endcase
            result = gpr_value + s_value;
            next_pc = pc;
            if ((sreg == 3'd0) || (ra == 3'd7))
                emit_cli(next_pc);
            emit_const(next_pc, ra, gpr_value);
            if (ra == 3'd6)
                emit_const(next_pc, 3'd5, s_value);
            else
                emit_const(next_pc, 3'd6, s_value);
            if (ra == 3'd6)
                emit_mts(next_pc, sreg, 3'd5);
            else
                emit_mts(next_pc, sreg, 3'd6);
            emit_adds(next_pc, rd, sreg, ra);
            if (ra == 3'd7)
                emit_const(next_pc, 3'd7, xlen_value(RESULT_BASE));
            if ((sreg == 3'd0) || (ra == 3'd7))
                emit_sti(next_pc);
            emit_store(next_pc, rd, 27);
            expect_adds(index, result);
            pc = next_pc;
        end
    endtask

    // Keep r7's result copy and IRQ-base restoration explicit before STI.
    task automatic emit_adds_r7_vector(
        inout [31:0] pc, input integer index);
        reg [XLEN-1:0] gpr_value;
        reg [XLEN-1:0] s_value;
        reg [XLEN-1:0] result;
        begin
            case (((index >> 3) + index) & 3)
                0: begin gpr_value = {XLEN{1'b1}}; s_value = {{(XLEN-1){1'b0}}, 1'b1}; end
                1: begin gpr_value = {XLEN{1'b1}}; s_value = {XLEN{1'b1}}; end
                2: begin gpr_value = {1'b1, {(XLEN-1){1'b0}}}; s_value = {{(XLEN-1){1'b0}}, 1'b1}; end
                default: begin gpr_value = {{(XLEN-1){1'b0}}, 1'b1}; s_value = {1'b1, {(XLEN-1){1'b0}}}; end
            endcase
            result = gpr_value + s_value;
            emit_cli(pc);
            emit_const(pc, 3'd6, gpr_value);
            emit_const(pc, 3'd5, s_value);
            emit_mts(pc, 3'd6, 3'd5);
            emit_adds(pc, 3'd7, 3'd6, 3'd6);
            emit_r(pc, 3'd6, 3'd7, 5'h05, 3'd7);
            emit_const(pc, 3'd7, xlen_value(RESULT_BASE));
            emit_sti(pc);
            emit_store(pc, 3'd6, 27);
            expect_adds(index, result);
        end
    endtask

    task automatic build_program;
        integer pc;
        integer target;
        integer k;
        integer counts [0:SHIFT_CASES-1];
        reg [XLEN-1:0] product_low;
        reg [2*XLEN-1:0] product;
        reg [2*XLEN-1:0] product_next;
        reg [XLEN-1:0] funnel_value;
        begin
            for (k = 0; k < XLEN; k = k + 1)
                counts[k] = k;
            counts[XLEN] = XLEN;
            counts[XLEN+1] = 2*XLEN-1;

            // The fixed IRQ vector is byte address four.  Main starts at
            // byte address sixteen, reached through the reset branch.
            put16(0, enc_branch(3'd4, 8'sd7));
            pc = 4;
            emit_store(pc, 3'd0, RESULT_SLOT_IRQ);
            put16(pc, enc_r(3'd5, 3'd0, 5'h1f, 3'd0)); // RETI S0
            pc = 16;

            emit_const(pc, 3'd7, xlen_value(RESULT_BASE));
            emit_const(pc, 3'd5, xlen_value(DATA_BASE));
            emit_i(pc, 3'd1, 3'd0, 8'd1);
            // STI: enable interrupts after architectural setup.
            emit_sti(pc);

            if (MULLHU != 0) begin
                emit_mullhu(pc, 3'd3, 3'd4, 3'd2, 0, 1);
                // Branch flags from each paired output. A failed condition
                // writes the reserved BAD slot and is reported architecturally.
                emit_r(pc, 3'd0, 3'd3, 5'h00, 3'd3);
                emit_branch_bad(pc, 3'd1, RESULT_SLOT_BAD);
                emit_r(pc, 3'd0, 3'd4, 5'h00, 3'd4);
                emit_branch_bad(pc, 3'd1, RESULT_SLOT_BAD);
                emit_store(pc, 3'd3, 0);
                emit_store(pc, 3'd4, 1);

                // rb=rl and rb=rh both require source-before-destination.
                emit_mullhu(pc, 3'd2, 3'd4, 3'd2, 2, 3);
                emit_store(pc, 3'd2, 2);
                emit_store(pc, 3'd4, 3);
                emit_mullhu(pc, 3'd1, 3'd2, 3'd2, 4, 5);
                emit_store(pc, 3'd1, 4);
                emit_store(pc, 3'd2, 5);

                // Deterministic edge/carry vectors, with all legal source /
                // destination overlaps exercised across the sequence.
                for (k = 0; k < MUL_VECTORS; k = k + 1) begin
                    case (k % 6)
                        0: emit_mullhu_vector(pc, k, 3'd3, 3'd4, 3'd2);
                        1: emit_mullhu_vector(pc, k, 3'd2, 3'd4, 3'd2);
                        2: emit_mullhu_vector(pc, k, 3'd1, 3'd2, 3'd2);
                        3: emit_mullhu_vector(pc, k, 3'd4, 3'd2, 3'd4);
                        4: emit_mullhu_vector(pc, k, 3'd6, 3'd4, 3'd2);
                        default: emit_mullhu_vector(pc, k, 3'd1, 3'd2, 3'd4);
                    endcase
                end

                // The second MULLHU consumes both halves of the immediately
                // preceding product.  Its high half aliases that product's
                // low register, so both writes must read old source values.
                emit_const(pc, 3'd4, MUL_A);
                emit_const(pc, 3'd2, MUL_B);
                emit_r(pc, 3'd3, 3'd4, 5'h14, 3'd2);
                product = MUL_A * MUL_B;
                emit_r(pc, 3'd1, 3'd3, 5'h14, 3'd4);
                product_next = product[XLEN-1:0] * product[2*XLEN-1:XLEN];
                expect_slot(12, product_next[XLEN-1:0]);
                expect_slot(13, product_next[2*XLEN-1:XLEN]);
                emit_store(pc, 3'd1, 12);
                emit_store(pc, 3'd3, 13);

                // An accepted load is immediately consumed by the paired
                // multiply; the following stores consume both output halves.
                emit_load(pc, 3'd6, 3'd5, 0);
                emit_const(pc, 3'd4, MUL_A);
                emit_r(pc, 3'd3, 3'd4, 5'h14, 3'd6);
                product = MUL_A * MUL_B;
                expect_slot(6, product[XLEN-1:0]);
                expect_slot(7, product[2*XLEN-1:XLEN]);
                emit_r(pc, 3'd0, 3'd3, 5'h00, 3'd4);
                expect_slot(8, product[XLEN-1:0] + product[2*XLEN-1:XLEN]);
                emit_store(pc, 3'd3, 6);
                emit_store(pc, 3'd4, 7);
                emit_store(pc, 3'd0, 8);

                // Base MUL, ADDI and a funnel shift are deliberately adjacent.
                emit_const(pc, 3'd4, MUL_A);
                emit_const(pc, 3'd2, MUL_B);
                emit_r(pc, 3'd5, 3'd4, 5'h07, 3'd2);
                product_low = MUL_A * MUL_B;
                emit_i(pc, 3'd5, 3'd2, 8'd1);
                funnel_value = (product_low + 1) << 1;
                emit_r(pc, 3'd5, 3'd2, 5'h11, 3'd0); // FSL1
                expect_slot(9, funnel_value |
                            {{(XLEN-1){1'b0}}, MUL_B[XLEN-1]});
                emit_store(pc, 3'd5, 9);
            end else begin
                // Base-configuration regression still exercises the shared
                // multiplier, immediate ALU, and funnel path.
                emit_const(pc, 3'd4, MUL_A);
                emit_const(pc, 3'd2, MUL_B);
                emit_r(pc, 3'd5, 3'd4, 5'h07, 3'd2);
                product_low = MUL_A * MUL_B;
                emit_i(pc, 3'd5, 3'd2, 8'd1);
                funnel_value = (product_low + 1) << 1;
                emit_r(pc, 3'd5, 3'd2, 5'h11, 3'd0);
                expect_slot(0, funnel_value |
                            {{(XLEN-1){1'b0}}, MUL_B[XLEN-1]});
                emit_store(pc, 3'd5, 0);
            end

            if (ADDS != 0) begin
                // Cover every GPR and S-register source.  Interrupts are
                // masked while S0 or r7 is temporarily overwritten; each
                // vector restores the handler base before re-enabling IRQs.
                for (k = 0; k < ADDS_VECTORS; k = k + 1) begin
                    case (k % 8)
                        0: emit_adds_vector(pc, k, 3'd0, 3'd0, 3'd0);
                        1: emit_adds_vector(pc, k, 3'd1, 3'd1, 3'd1);
                        2: emit_adds_vector(pc, k, 3'd2, 3'd2, 3'd2);
                        3: emit_adds_vector(pc, k, 3'd3, 3'd3, 3'd3);
                        4: emit_adds_vector(pc, k, 3'd4, 3'd4, 3'd4);
                        5: emit_adds_vector(pc, k, 3'd5, 3'd5, 3'd5);
                        6: emit_adds_r7_vector(pc, k);
                        default: emit_adds_vector(pc, k, 3'd6, 3'd7, 3'd7);
                    endcase
                end

                // ADDS -> ADD -> store and a sign branch consume the result
                // without an intervening move.  The branch must be taken.
                emit_const(pc, 3'd1, {1'b1, {(XLEN-1){1'b0}}});
                emit_const(pc, 3'd2, {{(XLEN-1){1'b0}}, 1'b1});
                emit_mts(pc, 3'd4, 3'd2);
                emit_adds(pc, 3'd1, 3'd4, 3'd1);
                emit_const(pc, 3'd0, {XLEN{1'b0}});
                emit_r(pc, 3'd0, 3'd1, 5'h00, 3'd0);
                expect_slot(28, {1'b1, {(XLEN-1){1'b0}}} +
                            {{(XLEN-1){1'b0}}, 1'b1});
                emit_store(pc, 3'd0, 28);
                emit_branch_bad(pc, 3'd2, RESULT_SLOT_BAD);

                // A load result is the GPR source of ADDS.  Then load r2
                // while ADDS reads r4 and S2: the same numeric load/S-bank
                // index must not create a false S-bank load-use dependency.
                emit_const(pc, 3'd5, xlen_value(DATA_BASE));
                emit_mts(pc, 3'd3, 3'd2);
                emit_load(pc, 3'd3, 3'd5, 0);
                emit_adds(pc, 3'd4, 3'd3, 3'd3);
                expect_adds(ADDS_VECTORS, MUL_B + {{(XLEN-1){1'b0}}, 1'b1});
                emit_store(pc, 3'd4, 27);
                emit_const(pc, 3'd4, MUL_B);
                emit_const(pc, 3'd1, {XLEN{1'b1}});
                emit_mts(pc, 3'd2, 3'd1);
                emit_load(pc, 3'd2, 3'd5, 0);
                emit_adds(pc, 3'd5, 3'd2, 3'd4);
                expect_adds(ADDS_VECTORS + 1, MUL_B + {XLEN{1'b1}});
                emit_store(pc, 3'd5, 27);

                // A MULLHU completion can immediately feed MTS and then ADDS.
                if (MULLHU != 0) begin
                    emit_const(pc, 3'd4, MUL_A);
                    emit_const(pc, 3'd2, MUL_B);
                    emit_r(pc, 3'd3, 3'd4, 5'h14, 3'd2);
                    emit_mts(pc, 3'd5, 3'd3);
                    emit_adds(pc, 3'd6, 3'd5, 3'd4);
                    product = MUL_A * MUL_B;
                    expect_adds(ADDS_VECTORS + 2,
                                product[XLEN-1:0] + product[2*XLEN-1:XLEN]);
                    emit_store(pc, 3'd6, 27);
                end
            end

            if (VSH != 0) begin
                // Repeated writes to three fixed slots avoid a displacement
                // overflow while checking every count and masked oversized
                // count.  The random tail changes both operand and count.
                for (k = 0; k < SHIFT_TOTAL; k = k + 1) begin
                    if (k < SHIFT_CASES) begin
                        emit_const(pc, 3'd1, SHIFT_VALUE);
                        emit_i(pc, 3'd2, 3'd0, imm8(counts[k]));
                        expect_stream(0, k,
                                      shift_expected(SHIFT_VALUE, counts[k], 2));
                    end else begin
                        emit_const(pc, 3'd1, shift_random_value(k-SHIFT_CASES));
                        emit_i(pc, 3'd2, 3'd0,
                               imm8(shift_random_count(k-SHIFT_CASES)));
                        expect_stream(0, k,
                                      shift_expected(shift_random_value(k-SHIFT_CASES),
                                                     shift_random_count(k-SHIFT_CASES), 2));
                    end
                    emit_r(pc, 3'd1, 3'd2, 5'h11, 3'd2); // SLL
                    emit_store(pc, 3'd1, RESULT_SLOT_SHIFT);
                end
                for (k = 0; k < SHIFT_TOTAL; k = k + 1) begin
                    if (k < SHIFT_CASES) begin
                        emit_const(pc, 3'd1, SHIFT_VALUE);
                        emit_i(pc, 3'd2, 3'd0, imm8(counts[k]));
                        expect_stream(1, k,
                                      shift_expected(SHIFT_VALUE, counts[k], 3));
                    end else begin
                        emit_const(pc, 3'd1, shift_random_value(k-SHIFT_CASES));
                        emit_i(pc, 3'd2, 3'd0,
                               imm8(shift_random_count(k-SHIFT_CASES)));
                        expect_stream(1, k,
                                      shift_expected(shift_random_value(k-SHIFT_CASES),
                                                     shift_random_count(k-SHIFT_CASES), 3));
                    end
                    emit_r(pc, 3'd1, 3'd2, 5'h11, 3'd3); // SRL
                    emit_store(pc, 3'd1, RESULT_SLOT_SHIFT+1);
                end
                for (k = 0; k < SHIFT_TOTAL; k = k + 1) begin
                    if (k < SHIFT_CASES) begin
                        emit_const(pc, 3'd1, SHIFT_NEG);
                        emit_i(pc, 3'd2, 3'd0, imm8(counts[k]));
                        expect_stream(2, k,
                                      shift_expected(SHIFT_NEG, counts[k], 7));
                    end else begin
                        emit_const(pc, 3'd1, shift_random_value(k-SHIFT_CASES));
                        emit_i(pc, 3'd2, 3'd0,
                               imm8(shift_random_count(k-SHIFT_CASES)));
                        expect_stream(2, k,
                                      shift_expected(shift_random_value(k-SHIFT_CASES),
                                                     shift_random_count(k-SHIFT_CASES), 7));
                    end
                    emit_r(pc, 3'd1, 3'd2, 5'h11, 3'd7); // SRA
                    emit_store(pc, 3'd1, RESULT_SLOT_SHIFT+2);
                end

                // Same-register aliases (the VSH value and count operands are
                // rd and ra; bbb is the operation selector, not a register).
                emit_const(pc, 3'd1, {{(XLEN-1){1'b0}}, 1'b1});
                emit_const(pc, 3'd2, {{(XLEN-1){1'b0}}, 1'b1});
                emit_r(pc, 3'd1, 3'd1, 5'h11, 3'd2);
                expect_slot(19, 2);
                emit_store(pc, 3'd1, 19);
                emit_const(pc, 3'd1, SHIFT_VALUE);
                emit_r(pc, 3'd1, 3'd1, 5'h11, 3'd3);
                expect_slot(20, shift_expected(SHIFT_VALUE, value_count(SHIFT_VALUE), 3));
                emit_store(pc, 3'd1, 20);
                emit_const(pc, 3'd1, SHIFT_NEG);
                emit_r(pc, 3'd1, 3'd1, 5'h11, 3'd7);
                expect_slot(21, shift_expected(SHIFT_NEG, value_count(SHIFT_NEG), 7));
                emit_store(pc, 3'd1, 21);

                // Extension -> base immediate shift/ORI consumer.
                emit_const(pc, 3'd1, SHIFT_VALUE);
                emit_const(pc, 3'd2, {{(XLEN-1){1'b0}}, 1'b1});
                emit_r(pc, 3'd1, 3'd2, 5'h11, 3'd2);
                emit_r(pc, 3'd1, 3'd1, 5'h0f, 3'd7);
                emit_i(pc, 3'd1, 3'd5, 8'd3);
                expect_slot(22, ((SHIFT_VALUE << 1) << 8) | 3);
                emit_store(pc, 3'd1, 22);

                // The arithmetic result feeds the sign branch immediately.
                emit_const(pc, 3'd1, SHIFT_NEG);
                emit_i(pc, 3'd2, 3'd0, 8'd1);
                emit_r(pc, 3'd1, 3'd2, 5'h11, 3'd7);
                emit_r(pc, 3'd0, 3'd1, 5'h00, 3'd1);
                emit_branch_bad(pc, 3'd2, RESULT_SLOT_BAD);
            end

            // Every immediate count, with positive and negative operands.
            // A VSH implementation may share the multiplier for some of
            // these instructions; check destinations, forwarding and R0
            // branches across both the direct and multi-cycle paths.
            for (k = 0; k < IMMEDIATE_CASES; k = k + 1)
                emit_immediate_vector(pc, k);

            // One final store is the architectural completion marker.
            emit_i(pc, 3'd6, 3'd0, 8'h6d);
            emit_const(pc, 3'd7, xlen_value(DONE_BASE));
            emit_store(pc, 3'd6, RESULT_SLOT_DONE);
            target = pc;
            put16(target, enc_branch(3'd4, -8'sd1));
        end
    endtask

    task automatic fail(input [8*96-1:0] message);
        begin
            failures_q = failures_q + 1;
            $display("FAIL XLEN=%0d MULLHU=%0d VSH=%0d ADDS=%0d cycle=%0d: %0s",
                     XLEN, MULLHU, VSH, ADDS, cycle_q, message);
            $fatal(1, "cached extension test failed");
        end
    endtask

    integer byte_address;
    integer backing_index;
    integer slot;
    integer stream_id;
    integer stream_index;
    reg [31:0] write_value;
    reg irq_handler_write;
    always @(posedge clk) begin
        if (rst) begin
            response_pending_q <= 1'b0;
            response_data_q <= 32'b0;
            lfsr_q <= stall_seed_cfg_q;
            cycle_q <= 0;
            irq <= 1'b0;
            irq_handler_write = 1'b0;
            irq_done_q <= 1'b0;
            irq_entries_q <= 0;
            done_writes_q <= 0;
            result_writes_q <= 0;
            bad_writes_q <= 0;
        end else begin
            irq_handler_write = 1'b0;
            cycle_q <= cycle_q + 1;
            lfsr_q <= {lfsr_q[14:0], lfsr_q[15] ^ lfsr_q[13] ^
                       lfsr_q[12] ^ lfsr_q[10]};

            if (response_pending_q)
                response_pending_q <= 1'b0;
            if (mem_cyc && mem_stb && !mem_stall &&
                (!response_pending_q || mem_ack)) begin
                response_pending_q <= 1'b1;
                backing_index = {{(32-(XLEN-2)){1'b0}}, mem_addr};
                response_data_q <= backing[backing_index];
                if (mem_we) begin
                    if (mem_wmask[0]) backing[backing_index][7:0] <= mem_wdata[7:0];
                    if (mem_wmask[1]) backing[backing_index][15:8] <= mem_wdata[15:8];
                    if (mem_wmask[2]) backing[backing_index][23:16] <= mem_wdata[23:16];
                    if (mem_wmask[3]) backing[backing_index][31:24] <= mem_wdata[31:24];
                    byte_address = (backing_index << 2) +
                        ((XLEN == 16 && mem_wmask[2]) ? 2 : 0);
                    if (byte_address >= RESULT_BASE &&
                        byte_address < RESULT_BASE + RESULT_SLOTS*WORD_BYTES) begin
                        slot = (byte_address - RESULT_BASE) / WORD_BYTES;
                        if (XLEN == 16)
                            write_value = mem_wmask[2] ?
                                {16'b0, mem_wdata[31:16]} :
                                {16'b0, mem_wdata[15:0]};
                        else
                            write_value = mem_wdata;
                        result_writes_q <= result_writes_q + 1;
                        if (slot == RESULT_SLOT_BAD)
                            bad_writes_q <= bad_writes_q + 1;
                        if (slot == RESULT_SLOT_IRQ)
                            begin
                                irq_entries_q <= irq_entries_q + 1;
                                irq_done_q <= 1'b1;
                                irq_handler_write = 1'b1;
                                irq <= 1'b0;
                            end
                        stream_id = -1;
                        if (slot == 10) stream_id = 3;
                        if (slot == 11) stream_id = 4;
                        if (slot == RESULT_SLOT_SHIFT) stream_id = 0;
                        if (slot == RESULT_SLOT_SHIFT + 1) stream_id = 1;
                        if (slot == RESULT_SLOT_SHIFT + 2) stream_id = 2;
                        if (slot >= 24 && slot <= 26) stream_id = slot - 19;
                        if (slot == 27) begin
                            if (adds_seen >= ADDS_RESULTS)
                                fail("too many repeated ADDS result stores");
                            if (write_value !== adds_expected[adds_seen]) begin
                                $display("ADDS_MISMATCH index=%0d got=%08x expected=%08x",
                                         adds_seen, write_value, adds_expected[adds_seen]);
                                fail("repeated ADDS result mismatch");
                            end
                            adds_seen = adds_seen + 1;
                        end else if (stream_id >= 0) begin
                            stream_index = stream_seen[stream_id];
                            if (stream_index >=
                                (stream_id >= 5 ? IMMEDIATE_CASES :
                                 stream_id >= 3 ? MUL_VECTORS : SHIFT_TOTAL))
                                fail("too many repeated extension result stores");
                            if (write_value !== stream_expected[stream_id][stream_index]) begin
                                $display("STREAM_MISMATCH stream=%0d index=%0d slot=%0d got=%08x expected=%08x",
                                         stream_id, stream_index, slot, write_value,
                                         stream_expected[stream_id][stream_index]);
                                fail("repeated extension result mismatch");
                            end
                            stream_seen[stream_id] = stream_index + 1;
                        end else if (slot != RESULT_SLOT_IRQ && slot != RESULT_SLOT_BAD &&
                                     expected_valid[slot]) begin
                            if (write_value !== expected[slot]) begin
                                $display("SLOT_MISMATCH slot=%0d got=%08x expected=%08x",
                                         slot, write_value, expected[slot]);
                                fail("architectural result mismatch");
                            end
                            seen[slot] <= 1'b1;
                        end
                    end else if (byte_address == DONE_BASE) begin
                        done_writes_q <= done_writes_q + 1;
                        if (XLEN == 16)
                            write_value = mem_wmask[2] ?
                                {16'b0, mem_wdata[31:16]} :
                                {16'b0, mem_wdata[15:0]};
                        else
                            write_value = mem_wdata;
                        if (write_value != 32'h6d)
                            fail("completion marker corrupted");
                    end
                end
            end

            // Hold the request until the handler's architectural marker is
            // observed, exercising deferral through long extension sequences.
            if (!irq_handler_write && irq_cycle_q >= 0 &&
                cycle_q >= irq_cycle_q && !irq_done_q) begin
                irq <= 1'b1;
            end else begin
                irq <= 1'b0;
            end

            if (cycle_q > max_cycles_q)
                fail("timeout");
        end
    end

    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1)
            backing[i] = 32'b0;
        for (i = 0; i < RESULT_SLOTS; i = i + 1) begin
            expected[i] = 32'b0;
            expected_valid[i] = 1'b0;
            seen[i] = 1'b0;
        end
        for (i = 0; i < STREAMS; i = i + 1) begin
            stream_seen[i] = 0;
            for (slot = 0; slot < STREAM_CASES; slot = slot + 1)
                stream_expected[i][slot] = 32'b0;
        end
        adds_seen = 0;
        for (i = 0; i < ADDS_RESULTS; i = i + 1)
            adds_expected[i] = 32'b0;
        put_word(DATA_BASE, MUL_B32);
        codegen_checksum_q = 0;
        build_program();
        if (XLEN == 32) begin
            for (i = 16; i < 80; i = i + 2)
                codegen_checksum_q = codegen_checksum_q ^ backing[i >> 2];
        end
        // Keep the reset and IRQ entries outside the generated program.
        put16(0, enc_branch(3'd4, 8'sd7));
        put16(4, enc_mem(1'b1, 3'd0, 3'd7,
                         imm8(RESULT_SLOT_IRQ*WORD_BYTES)));
        put16(6, enc_r(3'd5, 3'd0, 5'h1f, 3'd0));
        max_cycles_q = 200000;
        irq_cycle_q = IRQ_DEFAULT;
        stall_enable_q = 1'b1;
        stall_cacheable_only_q = 1'b0;
        stall_seed_cfg_q = 16'h1;
        void'($value$plusargs("MAX_CYCLES=%d", max_cycles_q));
        void'($value$plusargs("IRQ_CYCLE=%d", irq_cycle_q));
        if ($test$plusargs("NO_STALL")) stall_enable_q = 1'b0;
        if ($test$plusargs("CACHEABLE_ONLY")) stall_cacheable_only_q = 1'b1;
        if ($value$plusargs("STALL_SEED=%d", i)) stall_seed_cfg_q = i[15:0];
        repeat (5) @(posedge clk);
        rst = 1'b0;
    end

    always @(posedge clk) begin
        if (!rst && done_writes_q != 0) begin
            for (i = 0; i < RESULT_SLOTS; i = i + 1)
                if (expected_valid[i] && !seen[i]) begin
                    $display("MISSING_SLOT slot=%0d expected=%08x", i, expected[i]);
                    fail("expected result store missing");
                end
            if (MULLHU != 0) begin
                if (stream_seen[3] != MUL_VECTORS || stream_seen[4] != MUL_VECTORS)
                    fail("MULLHU vector store missing");
            end
            if (VSH != 0) begin
                if (stream_seen[0] != SHIFT_TOTAL || stream_seen[1] != SHIFT_TOTAL ||
                    stream_seen[2] != SHIFT_TOTAL)
                    fail("variable-shift result store missing");
            end
            if (stream_seen[5] != IMMEDIATE_CASES || stream_seen[6] != IMMEDIATE_CASES ||
                stream_seen[7] != IMMEDIATE_CASES)
                fail("immediate-shift result store missing");
            if (bad_writes_q != 0)
                fail("wrong-path branch store observed");
            if ((MULLHU != 0 || VSH != 0 || ADDS != 0) && irq_cycle_q >= 0 && irq_entries_q == 0)
                fail("IRQ did not reach the architectural handler");
            if (ADDS != 0 && adds_seen != ADDS_RESULTS)
                fail("ADDS result store missing");
            $display("PASS XLEN=%0d MULLHU=%0d VSH=%0d ADDS=%0d cycles=%0d results=%0d irq_entries=%0d stalls=%0d",
                     XLEN, MULLHU, VSH, ADDS, cycle_q, result_writes_q,
                     irq_entries_q, stall_enable_q);
            $finish;
        end
    end

endmodule

`default_nettype wire
