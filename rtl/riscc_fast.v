// riscc_fast.v : three-stage RC16/RC32 Full pipeline.
//
// IF, Decode/RF and Execute share an XLEN-wide Wishbone port with byte
// enables and one outstanding request. On RC32, a held high halfword lets
// IF refill one aligned word ahead of Decode and overlap stores with issue.
//
// Fabric shifts use 1/2-bit steps on ECP5 and 1/2/4 elsewhere. Only MUL uses DSPs.
// Define RISCC_FAST_SOFT_MUL for a DSP-free core with iterative multiplication.

`default_nettype none

module riscc_fast #(
    parameter integer XLEN = 16,
    parameter [XLEN-1:0] RESET_PC = 0  // halfword address
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        irq,        // level-sensitive; sampled between instructions

    output wire [XLEN-1-$clog2(XLEN/8):0] mem_addr, // native word address
    input  wire [XLEN-1:0] mem_rdata,
    output wire [XLEN-1:0] mem_wdata,
    output wire [XLEN/8-1:0] mem_wmask,  // byte-lane enables
    output wire        mem_we,
    output wire        mem_cyc,    // Wishbone cycle, including pending response
    output wire        mem_stb,    // command valid until accepted
    input  wire        mem_stall,  // target cannot accept this command
    input  wire        mem_ack     // response, including on the acceptance edge
);
    localparam WIDE = XLEN == 32;
`ifdef RISCC_ECP5
    localparam ECP5 = 1;
`else
    localparam ECP5 = 0;
`endif
`ifdef RISCC_FAST_BLOCK_RF
    localparam ADDR_RF = 0;
`else
    localparam ADDR_RF = WIDE || !ECP5;
`endif
`ifndef RISCC_FAST_SOFT_MUL
    localparam PIPE_MUL = !ECP5;
`endif
    initial begin
        if (XLEN != 16 && XLEN != 32)
            $error("riscc_fast: XLEN must be 16 or 32");
    end

    // ------------------------------------------------------------------
    // Pipeline state and side-state control
    // ------------------------------------------------------------------
    localparam [1:0] ST_RUN   = 2'd0;
    localparam [1:0] ST_SHIFT = 2'd1;
    localparam [1:0] ST_MUL   = 2'd2;
    (* syn_encoding = "user" *) reg [1:0] state_q;
    wire in_run   = state_q == ST_RUN;
    wire in_shift = state_q == ST_SHIFT;
    wire in_mul   = state_q == ST_MUL;

    reg interrupt_enable_q;
    reg interrupt_request_q;

    // ------------------------------------------------------------------
    // IF and Decode/RF stages
    // ------------------------------------------------------------------
    // One accepted request may await a response. ACK can complete it while
    // the next command is offered; STALL controls only that next acceptance.
    // Immediate replies use the existing Decode and writeback data paths.
    // Normally the Decode PC (X PC+1). A low-half store can preselect the
    // next word while its high-half successor remains in Decode.
    reg [XLEN-2:0] f_pc_q;
    reg bus_pending_q, fetch_pending_q, posted_q;
    wire d_issue, data_request;
    wire core_advance = !bus_pending_q || mem_ack;
    // An overlapped store still owes an ACK, but X has moved on.
    wire data_pending = bus_pending_q && !fetch_pending_q && !posted_q;

    // When head_valid_q is set, Decode holds the previous word's high
    // half and the IF slot can already contain the following aligned word.
    reg [15:0] head_q;
    reg head_valid_q, word_valid_q;
    reg [31:0] held_word_q;
    wire [31:0] read_word = {{(32-XLEN){1'b0}}, mem_rdata};
    wire word_live = word_valid_q || fetch_pending_q;
    wire [31:0] if_word = fetch_pending_q ? read_word : held_word_q;
    wire d_valid = head_valid_q || word_live;
    wire use_high = WIDE && f_pc_q[0];
    wire [15:0] d_instr = ({16{head_valid_q}} & head_q) |
        ({16{!head_valid_q && use_high}} & if_word[31:16]) |
        ({16{!use_high}} & if_word[15:0]);

    // ISA notation: ddd is the destination, aaa and bbb are source fields,
    // and f5 is the five-bit register-operation field. Prefixes identify the
    // Decode (d_) and Execute (x_) stages.
    wire [1:0] d_class = d_instr[15:14];
    wire [2:0] d_ddd = d_instr[13:11];
    wire [2:0] d_aaa = d_instr[10:8];
    wire [4:0] d_f5 = d_instr[7:3];
    wire [2:0] d_bbb = d_instr[2:0];

    wire d_imm_memory = ~d_class[1] & d_class[0];
    wire d_imm_store = d_imm_memory & d_instr[0];
    wire d_immediate = d_class[1] & ~d_class[0];
    wire d_register = &d_class;
    wire d_branch = d_immediate & (d_aaa == 3'b111);
    wire d_ldpc = (XLEN == 32) && d_immediate && d_aaa == 1;
    wire d_imm_alu = d_immediate & ~d_branch & ~d_ldpc;
    wire d_reg_alu_group = d_register & (d_f5[4:3] == 2'b00);
    wire d_reg_mem = d_register & (d_f5[4:3] == 2'b01);
    wire d_system = d_register & d_f5[4] & d_f5[3];
    // 0101S wwE: S selects a store, ww the width and E sign extension.
    wire d_typed = d_reg_mem & ~d_f5[2] & d_f5[1];
    wire d_reg_store = d_typed & d_f5[0];
    wire d_multiply = d_reg_alu_group & (&d_f5[2:0]);
    // FSL1/FSR1 use f5=10_001 with ooo[0] selecting right versus left.
    // Reserved functions in the group-10 plane may alias the same paths.
    wire d_funnel = d_register & d_f5[4] & ~d_f5[3];
    wire d_shift_right = d_reg_mem & d_f5[2] & ~d_f5[1];
    wire d_shift_left = d_reg_mem & (&d_f5[2:0]);
    wire d_shift = d_shift_right | d_shift_left;
    // LDX uses ra+rb. Direct typed accesses use ra.
    wire d_native_load = d_reg_mem & ~d_f5[2] &
                         ~d_f5[1] & ~d_f5[0];
    wire d_indexed_memory = d_native_load;
    wire d_reg_memory = d_native_load | d_typed;
    wire d_memory = d_imm_memory | d_reg_memory | d_ldpc;
    wire d_store = d_imm_store | d_reg_store;
    wire d_load = d_memory & ~d_store;
    wire d_jal = d_system & ~d_bbb[2] & ~d_bbb[1] & d_bbb[0];
    wire d_control_plane = d_system & ~d_bbb[1] & ~d_bbb[0];
    // JALL is the only defined quadrant-00 instruction at either width.
    // Other encodings in this quadrant are undefined in the base ISA.
    wire d_jall = ~|d_class;
    // JALZ encodes its S7 destination in ddd. Only JALL adds a literal.
    wire d_jalz = d_branch & (&d_ddd);
    wire d_direct = d_jall | d_jalz;
    wire d_link_jump = d_jal | d_direct;
    // RET/RETI and CLI/STI share bbb=000. ddd[1] selects a return versus a
    // direct IE operation; ddd[2] and ddd[0] duplicate the selected IE value.
    wire d_return = d_control_plane & ~d_ddd[1];
    wire d_move = d_system & ~d_bbb[2] & d_bbb[1];
    // Both final controls are predecoded to keep the packed selector off the
    // Execute instruction fanout.
    wire d_control_ie_value = d_ddd[2];
    wire d_ie_write = d_control_plane &
                      (d_ddd[1] | d_control_ie_value);
    // Defined byte and halfword selectors differ in bbb[1]. The remaining
    // selectors are reserved and need not enter the width-control cone.
    wire d_load_byte = d_typed & ~d_bbb[1];
    wire d_cmpi = d_imm_alu & (d_aaa == 3'b011);

    // Compact funnels read old rd on A and ra on B before writing rd.
    wire [3:0] d_src_a = {d_system & ~d_bbb[0],
        (d_immediate | d_funnel) ? d_ddd : d_aaa};
    // B is consumed only by stores (ddd), funnels (aaa), and register
    // arithmetic/LDX (bbb). LDX shares the memory plane with typed stores.
    wire d_src_b_is_ddd = ~d_class[1] | (d_f5[3] & d_f5[0]);
    wire [3:0] d_src_b = {1'b0,
        d_src_b_is_ddd ? d_ddd : d_f5[4] ? d_aaa : d_bbb};

    wire d_result_we = d_imm_alu | d_shift | d_funnel |
                       d_reg_alu_group |
                       d_move | (d_link_jump & (|d_ddd));
    wire d_we = d_load | d_result_we;
    wire d_result_system = (d_system & d_bbb[0]) | d_direct;
    wire [3:0] d_dst = {
        d_result_system,
        d_ddd & {3{~d_cmpi}}
    };

    // ------------------------------------------------------------------
    // Execute stage and factored instruction decode
    // ------------------------------------------------------------------
    reg        x_valid_q;
    // The monitor accounts for the word preselected on a store.
    // This architectural PC view is only used by simulation monitors; the
    // datapath uses f_pc_q directly and needs no Execute PC register.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [XLEN-2:0] x_pc_q;
    /* verilator lint_on UNUSEDSIGNAL */
    /* verilator lint_off UNUSEDSIGNAL */
    reg [13:0] x_instr_q;
    /* verilator lint_on UNUSEDSIGNAL */
    reg [3:0]  x_dst_q;
    reg        x_we_q;

    // Factored D-stage controls. Registering these removes raw major-opcode
    // decode from the Execute adder/result path without introducing a broad
    // 32-way operation selector.
    reg x_branch_q;
    reg x_imm_alu_q;
    reg x_multiply_q;
    // Predecode bit operations and shift continuation.
    reg x_bitop_q;
    reg shift_more_q;
    reg x_shift_left_q;
    reg x_pc_operand_q, x_offset_sign_q, x_native_word_q;
    reg [1:0] x_offset_low_q;

    reg x_memory_q;
    reg x_store_q;
    reg x_load_byte_q;
    reg x_signed_byte_q;
    reg x_indirect_q;
    reg x_direct_q;
    reg [1:0] x_logic_op_q;
    reg x_logic_upper_q;
    reg x_ie_write_q;
    // Decode also registers the result and arithmetic operand selects.
    reg x_use_offset_q;
    reg x_run_rf_b_q;
    reg x_run_short_imm_q;
    // Bit 1 selects subtraction; bit 0 selects an arithmetic result.
    // 00 bypass, 01 add, 11 subtract, 10 compare. No extra control state.
    reg [1:0] x_alu_kind_q;

`ifdef RISCC_FAST_SOFT_MUL
    wire [2:0] x_ddd = x_instr_q[13:11];
`else
    wire [2:0] x_ddd = x_dst_q[2:0];
`endif
    wire x_upper_imm = x_instr_q[8];
    wire x_function_bit = x_instr_q[3];

    wire x_branch = x_branch_q;
    wire x_imm_alu = x_imm_alu_q;
    wire x_multiply = x_multiply_q;
    wire x_bitop = x_bitop_q;
    // Registering direction keeps ooo decode out of the Execute shifter and
    // improves both DSP and fabric timing.
    wire x_shift_left = x_shift_left_q;
    wire x_memory = x_memory_q;
    wire x_store = x_store_q;
    wire x_load_byte = x_load_byte_q;
    wire x_signed_byte = x_signed_byte_q;
    wire x_indirect = x_indirect_q;
    wire x_direct = x_direct_q;
    wire x_ie_write = x_ie_write_q;

    wire [XLEN-1:0] rf_a;
    wire [XLEN-1:0] rf_b;
    wire [XLEN-1:0] alu_result;
    wire x_mul_start, data_accept, x_finish;
    // Account for a retiring CLI/STI before preselecting a store's next word.
    wire run_x = in_run & x_valid_q;
    wire issue_ie = run_x && x_ie_write ? x_ddd[2] : interrupt_enable_q;
    wire issue_irq = irq && issue_ie;

    // Hold the decision through a stalled interrupt redirect.
`ifdef RISCC_ECP5
    // Qualify the request at issue to shorten the LUT4 address and RF paths.
    wire take_irq = interrupt_request_q;
`else
    reg irq_window_q;
    wire take_irq = irq_window_q && interrupt_request_q && interrupt_enable_q;
`endif
    wire normal_x = run_x & ~take_irq;

    // Branch/LDPC encode the sign in bit 0, native word offsets in bit 1.
    // Decode aligns those two bits and preselects the extension. The other
    // six bits come straight from the instruction register.
    wire d_relative = d_branch | d_ldpc;
    wire d_word_offset = (XLEN == 32) && d_imm_memory;
    wire d_use_offset = (d_immediate & ~d_jalz) | d_imm_memory;
    wire d_offset_sign = d_relative ? d_instr[0] :
                         d_word_offset ? d_instr[1] : d_instr[7];
    wire [XLEN-1:0] x_imm_z = {{(XLEN-8){1'b0}}, x_instr_q[7:0]};
    wire [7:0] x_offset = {x_instr_q[7:2] & {6{x_use_offset_q}}, x_offset_low_q};
    wire [XLEN-1:0] x_imm_u = {{(XLEN-16){1'b0}}, x_instr_q[7:0], 8'h00};
    reg [XLEN-1:0] side_data_q;

    // Logic and arithmetic share the low-byte operand selector. For
    // logic the upper immediate bits are zero: ANDI clears them, while
    // ORI and XORI copy A. Use the same pass-through operation as a move.
    wire [1:0] x_upper_op = x_imm_alu ? 2'b11 : x_logic_op_q;
    wire [7:0] x_low_rhs = x_run_rf_b_q ? rf_b[7:0] : x_offset;
    wire [XLEN-1:0] x_logic_rhs = {rf_b[XLEN-1:8], x_low_rhs};
    wire [XLEN-1:0] x_logic_hi = {{(XLEN-8){x_upper_op[1]}}, {8{x_logic_op_q[1]}}};
    wire [XLEN-1:0] x_logic_lo = {{(XLEN-8){x_upper_op[0]}}, {8{x_logic_op_q[0]}}};
    // Per bit {hi,lo}: 00 AND, 01 OR, 10 XOR, 11 pass A. ANDI's
    // upper zeros are supplied by the bypass mask, not a fifth function.
    wire [XLEN-1:0] x_logic_result =
        (~x_logic_hi & ((rf_a & x_logic_rhs) | (x_logic_lo & (rf_a | x_logic_rhs)))) |
        (x_logic_hi & (rf_a ^ (~x_logic_lo & x_logic_rhs)));

    wire side_shift_endpoint = x_instr_q[7] ? rf_b[0] : (x_function_bit & rf_a[XLEN-1]);
    wire left_endpoint = x_instr_q[7] & rf_b[XLEN-1];
`ifdef RISCC_ECP5
    // bbb encodes count minus one. Take the odd bit first, then pairs.
    // Shift out one continuation bit per advancing clock, never on a held reply.
    reg shift_one_q;
    reg [1:0] shift_tail_q;
    always @(posedge clk) begin
        if (d_issue) begin
            shift_one_q <= d_funnel || !d_bbb[0];
            shift_more_q <= d_shift && (|d_bbb[2:1]);
            shift_tail_q <= {&d_bbb[2:1], d_bbb[2]};
        end else if (core_advance) begin
            shift_one_q <= 0;
            shift_more_q <= shift_more_q && shift_tail_q[0];
            shift_tail_q <= {1'b0, shift_tail_q[1]};
        end
    end
    wire [XLEN:0] window = x_shift_left ? {rf_a[XLEN-2:0], left_endpoint, 1'b0} :
                                        {{2{side_shift_endpoint}}, rf_a[XLEN-1:1]};
    wire [XLEN-1:0] shift_result = {XLEN{x_bitop}} &
        ((x_shift_left == shift_one_q) ? window[XLEN:1] : window[XLEN-1:0]);
`else
    // bbb encodes count minus one. Apply the smallest step first;
    // only seven needs three steps (1+2+4). Eight uses 4+4.
    reg shift_one_q, shift_two_q, shift_tail_q;
    always @(posedge clk) begin
        if (d_issue) begin
            shift_one_q <= d_funnel || !d_bbb[0];
            shift_two_q <= !d_funnel && d_bbb[0] && !d_bbb[1];
            shift_more_q <= d_shift && (d_bbb[2] || d_bbb[1:0] == 2'b10);
            shift_tail_q <= d_bbb == 3'd6;
        end else if (core_advance) begin
            shift_two_q <= shift_one_q && x_instr_q[1];
            shift_one_q <= 0;
            shift_more_q <= shift_more_q && shift_tail_q;
            shift_tail_q <= 0;
        end
    end
    // The six signed distances are {-4,-1,+2} plus either 0 or 2.
    wire [XLEN+1:0] window = shift_one_q ? {side_shift_endpoint, rf_a, left_endpoint} :
        x_shift_left ? {rf_a[XLEN-3:0], 4'b0} : {{4{side_shift_endpoint}}, rf_a[XLEN-1:2]};
    wire [XLEN-1:0] shift_result = {XLEN{x_bitop}} &
        ((x_shift_left ^ shift_two_q) ? window[XLEN-1:0] : window[XLEN+1:2]);
`endif

`ifdef RISCC_FAST_SOFT_MUL
    localparam integer COUNT_BITS = $clog2(XLEN/2);
    reg [COUNT_BITS-1:0] side_count_q;
    // MUL visits XLEN/2 radix-4 Booth digits, from high to low. Each step
    // doubles the accumulator twice and adds 0, +/-ra, or +/-2*ra. Only
    // the low XLEN bits matter. X selects the first digit; each multiply
    // cycle selects the next, keeping that decode off the carry path.
    wire [COUNT_BITS-1:0] next_mul_digit = in_mul ? side_count_q - 1'b1 : {COUNT_BITS{1'b1}};
    // Adjacent radix-4 digits overlap by one bit. Carry that bit
    // forward instead of selecting it from the register file again.
    wire [XLEN-1:0] multiplier_bits = {rf_b[XLEN-2:0], 1'b0};
    reg booth_overlap_q;
    wire [2:0] next_booth = {in_mul ? booth_overlap_q : rf_b[XLEN-1],
        multiplier_bits[{next_mul_digit, 1'b0} +: 2]};
    wire mul_finish = in_mul && !(|side_count_q);
    // Clear the digit on exit so the shared adder needs no MUL gate.
    wire next_booth_valid = !rst && (x_mul_start || (in_mul && !mul_finish));
    reg booth_one_q, booth_two_q, booth_negative_q;
    always @(posedge clk)
        if (rst || core_advance) begin
            booth_overlap_q <= next_booth[0];
            booth_one_q <= next_booth_valid && (next_booth[1] ^ next_booth[0]);
            booth_two_q <= next_booth_valid &&
                           ((next_booth == 3'b011) || (next_booth == 3'b100));
            booth_negative_q <= next_booth_valid && next_booth[2];
        end
    wire [XLEN-1:0] mul_addend =
        (rf_a & {XLEN{booth_one_q}}) |
        ({rf_a[XLEN-2:0], 1'b0} & {XLEN{booth_two_q}});
    wire [XLEN-1:0] mul_step = alu_result;
`else
    // Register the MLAB outputs before the DSP. On ECP5 a direct product
    // saves a cycle. The RF operands remain stable throughout ST_MUL.
    reg [XLEN-1:0] mul_a_q, mul_b_q;
    reg mul_ready_q;
    always @(posedge clk) begin
        mul_a_q <= rf_a;
        mul_b_q <= rf_b;
        if (rst) mul_ready_q <= 0;
        else if (core_advance) mul_ready_q <= in_mul;
    end
    wire [XLEN-1:0] mul_a = PIPE_MUL ? mul_a_q : rf_a;
    wire [XLEN-1:0] mul_b = PIPE_MUL ? mul_b_q : rf_b;
    wire [XLEN-1:0] x_mul_result, saved_data;
    wire capture_product = PIPE_MUL || (!rst && core_advance && x_mul_start);
    always @(posedge clk)
        if (capture_product) side_data_q <= x_mul_result;
    generate if (WIDE) begin : gen_mul32
        // The high-high term starts at bit 36. Only 14 bits of each
        // cross product can contribute to the low 32 bits.
        wire [13:0] ab = mul_a[31:18] * mul_b[13:0];
        wire [13:0] ba = mul_a[13:0] * mul_b[31:18];
        reg [13:0] cross_q;
        always @(posedge clk)
            if (capture_product) cross_q <= ab + ba;
        assign x_mul_result = mul_a[17:0] * mul_b[17:0];
        assign saved_data = {side_data_q[31:18] + cross_q, side_data_q[17:0]};
    end else begin : gen_mul16
        assign x_mul_result = mul_a * mul_b;
        assign saved_data = side_data_q;
    end endgenerate
`endif

    // Arithmetic and addresses use the adder; other results bypass it.

    // Calls and IRQ entry have no ordinary ALU work. They use the same
    // PC operand path as branches and LDPC, with no separate PC adder.
    wire pc_write = take_irq || x_indirect || x_direct;
    wire alu_a_is_pc = x_pc_operand_q || take_irq;
    // Non-arithmetic instructions do not consume the ALU result. Keeping
    // ra as the default removes a full-width zeroing gate on the input.
    wire [XLEN-1:0] ordinary_alu_a = alu_a_is_pc ? {f_pc_q, 1'b0} : rf_a;

    wire [XLEN-1:0] immediate_result = x_upper_imm ? x_imm_u : x_imm_z;
    // IRQ subtracts two bytes from the sequential PC to save EPC.
    wire [XLEN-1:0] ordinary_alu_b = {
        (rf_b[XLEN-1:8] & {(XLEN-8){x_run_rf_b_q && !take_irq}}) |
        {(XLEN-8){x_offset_sign_q && !take_irq}},
        take_irq ? 8'd2 : x_low_rhs};

    wire ordinary_subtract =
        take_irq || x_alu_kind_q[1];
`ifdef RISCC_FAST_SOFT_MUL
    // MUL shares the adder, selecting its accumulator and digit only
    // during the iterative steps. Other instructions use the ordinary ALU.
    wire [XLEN-1:0] alu_a = in_mul ?
        {side_data_q[XLEN-3:0], 2'b00} : ordinary_alu_a;
    // MUL selects neither a register nor an offset for the ordinary RHS.
    wire [XLEN-1:0] alu_b = mul_addend | ordinary_alu_b;
    wire alu_subtract = ordinary_subtract | booth_negative_q;
`else
    wire [XLEN-1:0] alu_a = ordinary_alu_a;
    wire [XLEN-1:0] alu_b = ordinary_alu_b;
    wire alu_subtract = ordinary_subtract;
`endif
    wire alu_carry_in = alu_subtract;
    wire [XLEN-1:0] adjusted_alu_b = alu_b ^ {XLEN{alu_subtract}};
    wire [XLEN:0] alu_sum = {1'b0, alu_a} +
                          {1'b0, adjusted_alu_b} +
                          {{XLEN{1'b0}}, alu_carry_in};
    assign alu_result = alu_sum[XLEN-1:0];
    wire x_compare = x_alu_kind_q[1] && !x_alu_kind_q[0];

    reg r0_negative_q;
    // Register a LUT-sized reduction per nibble to keep the full zero
    // test off the adder and writeback path. Branches combine the flags.
    localparam integer LANE = 4;
    reg [XLEN/LANE-1:0] r0_nonzero_q;
    wire r0_zero_q = !(|r0_nonzero_q);
    integer lane;
    wire x_branch_taken = x_ddd[2] |
        ((x_ddd[1] ? r0_negative_q : r0_zero_q) ^ x_ddd[0]);

    // ------------------------------------------------------------------
    // X side-state starts, completion, redirects, and Decode issue
    // ------------------------------------------------------------------
    wire x_shift_start = normal_x && shift_more_q;
    wire shift_commit = in_shift && !shift_more_q;
    assign x_mul_start = normal_x & x_multiply;
    wire x_side_start = x_shift_start | x_mul_start;
    // Older replies are qualified by core_advance at every consuming edge.
    wire data_complete = data_pending || (!bus_pending_q && data_accept && mem_ack);
    // X may release a store on acceptance if D already has a successor.
    // A load always retains X through its result cycle.
    wire low_half = WIDE && !f_pc_q[0];
    wire next_buffered = head_valid_q && word_live;
    assign x_pc_q = f_pc_q - {{(XLEN-3){1'b0}}, x_store && next_buffered && !take_irq, 1'b1};
    wire pair_store = x_store && (low_half || next_buffered) && d_valid;
    wire run_commit = normal_x && !x_side_start &&
        (!x_memory || data_complete || (pair_store && !mem_stall));
    // Decide which command to offer without using its own immediate ACK.
    wire run_slot_ready = normal_x && !x_side_start &&
        (!x_memory || pair_store || data_pending);
`ifdef RISCC_FAST_SOFT_MUL
    wire mul_commit = mul_finish;
`else
    wire mul_commit = in_mul && (!PIPE_MUL || mul_ready_q);
`endif
    wire x_complete = run_commit | shift_commit | mul_commit;
    wire commit_valid = core_advance && x_finish;
    // Control transfers are RUN instructions with no side state or data
    // transaction. Their redirect does not depend on memory completion logic.
    wire x_redirect = normal_x &&
        ((x_branch && x_branch_taken) || x_indirect || x_direct);
    // For direct calls the registered link increment is zero for JALZ
    // and two bytes for JALL. It also holds the target select across stalls.
    wire [31:0] x_direct_target = x_offset_low_q[1] ?
        {11'b0, x_instr_q[10:6], d_instr} :
        {23'b0, x_instr_q[0], x_instr_q[7:1], 1'b0};
    wire redirect = take_irq | x_redirect;
    wire frontend_flush = core_advance && !mem_stall && redirect;

    // Keep a stalled redirect's target and link operands in Execute.
    assign x_finish = x_complete && (!redirect || !mem_stall);

    // An outstanding reply also holds the pre-execution boundary.
`ifndef RISCC_ECP5
    // Register the pre-execution boundary off the IRQ-to-adder path. Only a
    // stalled redirect or unaccepted data command can retain an open window.
    always @(posedge clk)
        if (rst) irq_window_q <= 0;
        else if (core_advance)
            irq_window_q <= d_issue || (irq_window_q && mem_stall &&
                                        (redirect || x_memory));
`endif

    wire x_slot_available = !x_valid_q || run_slot_ready || shift_commit || mul_commit;
    // A buffered instruction can issue without offering a bus command.
    wire issue_ready = !mem_stall || (next_buffered && !data_request);
    assign d_issue = core_advance && issue_ready && d_valid && x_slot_available && !redirect;
    wire pop_word = d_issue && !head_valid_q;

    // ------------------------------------------------------------------
    // Load response and architectural writeback
    // ------------------------------------------------------------------
    // Typed accesses use ra directly. Native words ignore both low bits.
    wire [15:0] load_half = WIDE && !x_native_word_q && rf_a[1] ?
                            read_word[31:16] : read_word[15:0];
    wire [7:0] accepted_load_byte = rf_a[0] ? load_half[15:8] : load_half[7:0];
    wire load_sign = x_signed_byte && (x_load_byte ? accepted_load_byte[7] : load_half[15]);
    wire [15:0] typed_load = x_load_byte ? {{8{load_sign}}, accepted_load_byte} : load_half;
    wire [15:0] load_high = x_native_word_q ? read_word[31:16] : {16{load_sign}};
    wire [31:0] load_result = {load_high, typed_load};
`ifdef RISCC_FAST_SOFT_MUL
    // The iterative multiplier writes directly from the shared adder.
    wire mul_from_alu = in_mul;
    wire mul_from_side = 1'b0;
    wire [XLEN-1:0] side_result = load_result[XLEN-1:0];
`else
    wire mul_from_alu = 1'b0;
    wire mul_from_side = in_mul;
    wire [XLEN-1:0] side_result = in_mul ? saved_data : load_result[XLEN-1:0];
`endif

    // ACK controls state enables, not the operand/result selectors. Their
    // values are immaterial while the pipeline and RF write port are held.
    // Shifts write every step, multiplies only the last. Only calls both
    // redirect and write, so branch flags need not gate the RF bypass.
    wire run_write = normal_x && x_we_q && !x_multiply &&
        (!x_memory || data_complete) && (!(x_indirect || x_direct) || !mem_stall);
    wire rf_we = !rst && core_advance &&
                 ((take_irq && !mem_stall) || run_write || mul_commit || in_shift);
    wire [3:0] rf_waddr = take_irq ? 4'h8 : x_dst_q;
    // Calls and interrupts share the PC writeback path. IRQ saves PC;
    // short and long calls save PC+1 and PC+2 halfwords respectively.
    wire [XLEN-1:0] pc_write_data = alu_result;
    // Signed and unsigned order differ only when the operand signs differ.
    wire compare_value = !alu_sum[XLEN] ^
        ((rf_a[XLEN-1] ^ rf_b[XLEN-1]) && !x_function_bit);
    // Put shifts on the last writeback level, after the ALU selection.
    // Suppress the displaced instruction's shift result on IRQ entry.
    wire write_arithmetic = pc_write || x_alu_kind_q[0] || mul_from_alu;
    wire use_side = x_memory || mul_from_side;
    wire use_logic = !x_bitop && !x_run_short_imm_q && !x_compare && !use_side;
    wire [XLEN-1:0] bypass_result =
        (immediate_result & {XLEN{x_run_short_imm_q}}) |
        (x_logic_result & {{(XLEN-8){use_logic && x_logic_upper_q}}, {8{use_logic}}}) |
        {{(XLEN-1){1'b0}}, x_compare && compare_value};
    wire [XLEN-1:0] non_shift = write_arithmetic ? alu_result :
        (side_result[XLEN-1:0] & {XLEN{use_side}}) | bypass_result;

    wire [XLEN-1:0] rf_wdata = non_shift | (shift_result & {XLEN{!take_irq}});

    // Branch conditions observe the last architectural write to r0.
    // Updating alongside RF writeback forwards directly to a following branch.
    always @(posedge clk)
        if (rf_we && !(|rf_waddr)) begin
            r0_negative_q <= rf_wdata[XLEN-1];
            for (lane = 0; lane < XLEN/LANE; lane = lane + 1)
                r0_nonzero_q[lane] <= |rf_wdata[lane*LANE +: LANE];
        end

    wire shift_feedback = core_advance && (x_shift_start || in_shift);
    wire [3:0] read_a = (x_shift_start || (in_shift && (shift_more_q || !issue_ready || !d_valid)))
                      ? x_dst_q : d_src_a;
    generate if (ADDR_RF) begin : gen_addr_rf
        // Distributed RAM sees a same-edge write at the registered read
        // address without forwarding muxes. X holds writes during stalls.
`ifdef RISCC_ECP5
        (* ram_style = "distributed" *) reg [XLEN-1:0] mem_a [0:15];
        (* ram_style = "distributed" *) reg [XLEN-1:0] mem_b [0:15];
`else
        (* ramstyle = "MLAB, no_rw_check" *) reg [XLEN-1:0] mem_a [0:15];
        (* ramstyle = "MLAB, no_rw_check" *) reg [XLEN-1:0] mem_b [0:15];
`endif
        reg [3:0] addr_a_q, addr_b_q;
        assign rf_a = mem_a[addr_a_q];
        assign rf_b = mem_b[addr_b_q];
        always @(posedge clk) begin
            if ((d_issue || shift_feedback) && !rst) addr_a_q <= read_a;
            if (d_issue && !rst) addr_b_q <= d_src_b;
            if (rf_we) begin
                mem_a[rf_waddr] <= rf_wdata;
                mem_b[rf_waddr] <= rf_wdata;
            end
        end
    end else begin : gen_sync_rf
        riscc_fast_rf #(.XLEN(XLEN)) regs (
            .clk(clk),
            .read_en_a((d_issue || shift_feedback) && !rst),
            .read_en_b(d_issue && !rst),
            .raddr_a(read_a),
            .rdata_a(rf_a),
            .raddr_b(d_src_b),
            .rdata_b(rf_b),
            .waddr(rf_waddr),
            .wdata(rf_wdata),
            .we(rf_we)
        );
    end endgenerate

    // ------------------------------------------------------------------
    // Unified memory and IF bookkeeping
    // ------------------------------------------------------------------
    // Command selection is independent of STALL and immediate ACK. A reply
    // belongs to the older accepted request, or to this command if none is pending.
    assign data_request = normal_x && x_memory && !data_pending;
    // With no queued successor, issue can fetch the next aligned word
    // even on a low half. Data and redirects take priority over refill.
    wire fetch_space = !d_valid || (x_slot_available && !next_buffered);
    assign mem_stb = !rst && core_advance && (redirect || data_request || fetch_space);
    assign mem_cyc = !rst && (bus_pending_q || mem_stb);
    wire command_accept = mem_stb && !mem_stall;
    wire fetch_accept = command_accept && !data_request;
    // A data request always asserts STB on an advancing cycle. Keep the
    // fetch-space/side-counter path out of immediate load writeback.
    assign data_accept = !rst && core_advance && data_request && !mem_stall;
    wire early_fetch_reply = !bus_pending_q && fetch_accept && mem_ack;
    wire fetch_reply = fetch_pending_q && mem_ack;
    wire [XLEN-2:0] alu_address = alu_result[XLEN-1:1];
    // A single incrementer serves sequential refill and PC word crossing.
    // Before the first fetch the PC already points at RESET_PC.
    wire [XLEN-3:0] next_word = f_pc_q[XLEN-2:1] + {{(XLEN-3){1'b0}}, d_valid};
    wire [XLEN-2:0] next_pc = WIDE ? {next_word, ~f_pc_q[0]} :
        f_pc_q + {{(XLEN-2){1'b0}}, d_valid};
    wire jump_reg = normal_x && x_indirect;
    wire jump_direct = normal_x && x_direct;
    wire [XLEN-2:0] other_address =
        (next_pc & {XLEN-1{!(take_irq || jump_reg || jump_direct)}}) |
        (rf_a[XLEN-1:1] & {XLEN-1{jump_reg}}) |
        (x_direct_target[XLEN-1:1] & {XLEN-1{jump_direct}}) |
        {{(XLEN-3){1'b0}}, take_irq, 1'b0};
    wire [XLEN-2:0] bus_pc = (data_request || (x_redirect && x_branch)) ?
                      alu_address : other_address;
    assign mem_addr = bus_pc[XLEN-2:(WIDE ? 1 : 0)];
    assign mem_we = data_request && x_store;
    generate if (WIDE) begin : gen_word_port
        // Unselected lanes are don't-cares; duplicate only the subword payload.
        wire [7:0] store_odd = x_load_byte ? rf_b[7:0] : rf_b[15:8];
        assign mem_wdata = {x_native_word_q ? rf_b[31:16] : {store_odd, rf_b[7:0]},
                            store_odd, rf_b[7:0]};
        assign mem_wmask = !data_request || x_native_word_q ? 4'b1111 :
                           x_load_byte ? (4'b0001 << rf_a[1:0]) : rf_a[1] ? 4'b1100 : 4'b0011;
    end else begin : gen_half_port
        assign mem_wdata = x_load_byte ? {2{rf_b[7:0]}} : rf_b;
        assign mem_wmask = (data_request && x_load_byte) ?
                           {rf_a[0], ~rf_a[0]} : 2'b11;
    end endgenerate

    always @(posedge clk) begin
        if (rst) begin
            bus_pending_q <= 0;
            posted_q <= 0;
            fetch_pending_q <= 0;
            f_pc_q <= RESET_PC[XLEN-2:0];
            interrupt_request_q <= 0;
        end else if (core_advance) begin
`ifdef RISCC_ECP5
            // Hold a stalled IRQ redirect even if the source withdraws it.
            if (!mem_stall || (next_buffered && !take_irq)) interrupt_request_q <= d_issue && issue_irq;
`else
            if (!mem_stb || !mem_stall) interrupt_request_q <= irq;
`endif
            bus_pending_q <= command_accept && (bus_pending_q || !mem_ack);
            fetch_pending_q <= fetch_accept && (bus_pending_q || !mem_ack);
            posted_q <= data_accept && pair_store;
            // A low store may need the bus while its high successor issues.
            // Capture the refill address now; on that store only toggle the
            // halfword bit. All other word crossings use the bus directly.
            if (frontend_flush || (d_issue && !data_request &&
                    (!low_half || (d_store && !issue_irq)))) f_pc_q <= bus_pc;
            else if (d_issue) f_pc_q[0] <= ~f_pc_q[0];
        end
    end

    always @(posedge clk) begin
        if (rst) begin
            head_valid_q <= 0;
            word_valid_q <= 0;
        end else if (core_advance) begin
            if (frontend_flush) head_valid_q <= 0;
            else if (d_issue) head_valid_q <= low_half;
            if (d_issue && low_half) head_q <= if_word[31:16];
            // Same-edge data belongs to the new fetch. A pending response
            // belongs to the old path and is discarded on a redirect.
            word_valid_q <= early_fetch_reply || (word_live && !pop_word && !frontend_flush);
            if (early_fetch_reply || fetch_reply) held_word_q <= read_word;
        end
    end

    // ------------------------------------------------------------------
    // Pipeline and side-state updates
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst && core_advance) begin
            // RF read addresses and Execute controls advance together.
            if (d_issue) begin
                x_instr_q <= d_instr[13:0];
                x_dst_q <= d_dst;
                x_we_q <= d_we;
                x_branch_q <= d_branch & ~d_jalz;
                x_imm_alu_q <= d_imm_alu;
                x_multiply_q <= d_multiply;
                x_bitop_q <= d_shift | d_funnel;
                x_shift_left_q <= d_f5[1] | (d_f5[4] & ~d_bbb[0]);
                x_pc_operand_q <= d_relative | d_return | d_link_jump;
                x_native_word_q <= (XLEN == 32) && (d_imm_memory || d_native_load || d_ldpc);
                x_memory_q <= d_memory;
                x_store_q <= d_store;
                x_load_byte_q <= d_load_byte;
                x_signed_byte_q <= d_bbb[0];
                x_indirect_q <= d_return | d_jal;
                x_direct_q <= d_direct;

                x_logic_op_q <= d_move ? 2'b11 :
                                d_imm_alu ? d_aaa[1:0] : d_f5[1:0];
                x_logic_upper_q <= !d_imm_alu || (|d_aaa[1:0]);
                x_ie_write_q <= d_ie_write;
                x_use_offset_q <= d_use_offset;
                x_offset_sign_q <= d_use_offset & d_offset_sign;
                // JALL adds another halfword for the inline literal.
                x_offset_low_q[1] <= d_jall |
                    (d_use_offset & ~d_word_offset & d_instr[1]);
                x_offset_low_q[0] <= d_use_offset & ~d_word_offset &
                                     ~d_relative & d_instr[0];
                x_run_rf_b_q <= (d_reg_alu_group & ~d_multiply) | d_indexed_memory;
                x_run_short_imm_q <= d_imm_alu & ~d_aaa[2] & ~d_aaa[1];
                x_alu_kind_q <= {
                    (d_imm_alu & ~d_aaa[2] & d_aaa[1] & d_aaa[0]) |
                    (d_reg_alu_group & ~d_f5[2] & (|d_f5[1:0])),
                    (d_imm_alu & ~d_aaa[2] & d_aaa[1]) |
                    (d_reg_alu_group & ~d_f5[2] & ~d_f5[1])
                };
            end

            if (frontend_flush) begin
                state_q <= ST_RUN;
                x_valid_q <= 1'b0;
            end else if (x_shift_start) begin
                state_q <= ST_SHIFT;
            end else if (x_mul_start) begin
                state_q <= ST_MUL;
`ifdef RISCC_FAST_SOFT_MUL
                side_data_q <= 0;
                side_count_q <= {COUNT_BITS{1'b1}};
            end else if (in_mul & ~mul_finish) begin
                side_data_q <= mul_step;
                side_count_q <= side_count_q - 1'b1;
`endif
            end else if (x_finish | ~x_valid_q) begin
                state_q <= ST_RUN;
                x_valid_q <= d_issue;
            end

            // Architectural IE changes only at completed instruction boundaries.
            if (frontend_flush && take_irq)
                interrupt_enable_q <= 1'b0;
            else if (x_finish && run_commit && x_ie_write)
                interrupt_enable_q <= x_ddd[2];
        end
        if (rst) begin
            state_q <= ST_RUN;
            interrupt_enable_q <= 0;
            x_valid_q <= 0;
        end
    end

endmodule

`default_nettype wire
