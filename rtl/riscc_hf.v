// Four-stage RC32 Full: MULLHU, VSH, ADDS and IFLUSH.
// Separate synchronous instruction and single-outstanding data ports; no caches.
`default_nettype none
module riscc_hf (
    input wire clk, rst,
    input wire irq,
    output wire [30:0] imem_addr,
    output wire imem_en,
    input wire [15:0] imem_rdata,
    output wire [29:0] dmem_addr,
    input wire [31:0] dmem_rdata,
    output wire [31:0] dmem_wdata,
    output wire [3:0] dmem_wmask,
    output wire dmem_we, dmem_cyc, dmem_stb,
    input wire dmem_stall, dmem_ack,
    output wire iflush_req,
    input wire iflush_ack
);
    reg d_valid, x_valid;
    reg [30:0] f_pc, d_pc;
    (* dont_retime *) reg [30:0] x_pc;
    reg [15:0] d_insn;

    // Decode selects the RF banks and prepares both PC-relative and link values.
    wire [2:0] rd = d_insn[13:11], ra = d_insn[10:8], rb = d_insn[2:0];
    wire [4:0] fn = d_insn[7:3];
    // Substitute an unpredicted call at D/X, not after a command is
    // offered. Forward CLI/STI/RETI's new IE across this same boundary.
    reg irq_q, ie, x_irq, x_ie_write, x_flush;
    reg [2:0] x_cc;
    wire inject = irq_q && (x_ie_write ? x_cc[2] : ie);
    wire disp = !inject && d_insn[15:14] == 1;
    wire imm = !inject && d_insn[15:14] == 2;
    wire rr = !inject && d_insn[15:14] == 3;
    wire control = rr && fn == 31 && rb == 0;
    wire cmp = imm && ra == 3, rel = imm && ra == 7 && rd <= 4;
    wire less = rr && fn[4:1] == 1, sub = cmp || (rr && fn == 1);
    wire adds = rr && fn == 24, move = rr && fn == 31 && rb[2:1] == 1;
    wire long_jump = !inject && d_insn[15:14] == 0;
    wire jalz = imm && ra == 7 && rd == 7;
    wire jalr = rr && fn == 31 && rb == 1;
    wire ret = control && (rd == 0 || rd == 5);
    wire link = long_jump || jalz || jalr || inject;
    wire pair = rr && fn == 20;
    wire multiply = pair || (rr && fn == 7);
    wire compact = rr && fn == 17;
    wire shift_imm = rr && (fn == 12 || fn == 13 || fn == 15);
    wire left = compact ? !rb[0] : fn[1];
    reg [3:0] src_a, src_b;
    reg use_b, d_load, d_ldpc, d_ldi;
    wire typed = rr && fn[4:1] == 5;
    wire indexed = rr && fn == 8;
    wire ldpc = imm && ra == 1;
    wire memory = typed || indexed || ldpc || disp;
    wire store = (disp && rb[0]) || (typed && fn[0]);

    reg x_byte, x_half, x_extend;
    wire [3:0] dst = {link || (move && rb[0]), (cmp || inject) ? 3'd0 : rd};
    wire [1:0] func = imm ? ra[1:0] : fn[1:0];
    wire logical = imm ? ra[2] && ra != 7 : rr && fn[4:2] == 1 && fn != 7;
    wire writes = inject || (link && rd != 0) || (memory && !store) || (imm && ra != 7) ||
                  (rr && fn <= 7) || pair || adds || move || compact || shift_imm;
    wire [8:0] literal = {ra[2:1] == 1 && d_insn[7], d_insn[7:0]};
    // LDPC adds the signed byte displacement plus two. Set bit zero
    // and carry-in for the +2, including the +256 endpoint.
    wire [8:0] pc_disp = {d_insn[0], d_insn[7:1], 1'b1};
    wire [8:0] displacement = {d_insn[1], d_insn[7:2], 2'b0};
    // A false tag hint replays this PC, not its successor. Reuse
    // the same zero increment as interrupt entry for that checkpoint.
    // A predicted-taken fold needs PC+4 on recovery, just like a
    // two-halfword call's link. A not-taken fold saves the BTB target.
    reg d_alias, d_fold, d_taken;
    reg [30:0] d_alt;
    wire skip_half = long_jump || (!inject && d_fold && d_taken);
    wire [30:0] offset = d_alias ? 0 : rel ? {{24{d_insn[0]}}, d_insn[7:1]} : {30'b0, skip_half};
    wire use_alt = d_fold && !d_taken && !inject;
`ifdef RISCC_FMAX_HF
    // Above the displacement, both adjacent arithmetic bits can share
    // the PC select and offset sign. Fold the PC mux into the carry LUTs.
    wire [30:0] relative;
    wire [31:0] link_carry;
    localparam [15:0] SEL = 16'haaaa, OFF = 16'hcccc, PC = 16'hf0f0, ALT = 16'hff00;
    localparam [15:0] BASE = (SEL & ALT) | (~SEL & PC);
    tennm_lcell_comb #(.lut_mask({32'b0, SEL, ~SEL})) link_in (
        .dataa(!inject && !d_alias && !use_alt), .datab(1'b0), .datac(1'b0), .datad(1'b0),
        .cin(1'b0), .cout(link_carry[0]));
    genvar p;
    generate for (p = 0; p < 31; p = p + 1) begin : link_add
        if (p < 7) begin : low
            tennm_lcell_comb #(.lut_mask({32'b0, PC & ALT, PC ^ ALT})) add (
                .dataa(1'b0), .datab(1'b0), .datac(use_alt ? d_alt[p] : d_pc[p]), .datad(offset[p]),
                .cin(link_carry[p]), .sumout(relative[p]), .cout(link_carry[p+1]));
        end else begin : high
            tennm_lcell_comb #(.lut_mask({32'b0, BASE & OFF, BASE ^ OFF})) add (
                .dataa(use_alt), .datab(offset[p]), .datac(d_pc[p]), .datad(d_alt[p]),
                .cin(link_carry[p]), .sumout(relative[p]), .cout(link_carry[p+1]));
        end
    end endgenerate
`else
    wire [30:0] relative = (use_alt ? d_alt : d_pc) + {30'b0, !inject && !d_alias && !use_alt} + offset;
`endif
    reg x_link, x_long, x_jalz, x_indirect, x_ret;
    reg ras_valid;
    reg [30:0] ras_pc;
    reg x_we, x_mem, x_store, x_sub, x_add, x_signed, x_less, x_rel;
    reg [1:0] x_op;
    (* maxfan = 12 *) reg x_ldi;
    (* maxfan = 12 *) reg x_reg_b;
    (* maxfan = 12 *) reg [8:0] x_literal;
    reg [3:0] x_dst;
    reg [30:0] x_relative;
    reg wb;
    (* maxfan = 12 *) reg forward_a, forward_b;
    reg pending, m_load, m_byte, m_word;
    reg recover;
    reg [31:0] immediate_data;
    wire [31:0] rf_data;
    (* maxfan = 80 *) wire advance;
    wire ready = !pending || dmem_ack;
    wire rf_write = wb && ready && !rst;
    wire step;
    reg [3:0] wb_dst;
    wire capture = ready && (!x_valid || !x_mem || !dmem_stall);
`ifdef RISCC_FMAX_HF
    wire [31:0] wb_data;
`else
    reg [31:0] wb_data;
`endif

    // D bypasses a simultaneous M/W write. Only the previous ALU result
    // needs forwarding into X; the load-use interlock covers memory data.
    wire [31:0] raw_a, raw_b;
    (* dont_retime *) reg [31:0] saved_a, saved_b;
`ifdef RISCC_FMAX_HF
    genvar r;
    generate for (r = 0; r < 32; r = r + 1) begin : rf
        tennm_mlab_cell #(.address_width(4), .data_width(1), .first_bit_number(r),
            .first_address(0), .last_address(15), .logical_ram_depth(16), .logical_ram_width(32),
            .logical_ram_name("regs_a"), .mixed_port_feed_through_mode("dont care")) bank_a (
            .clk0(clk), .ena0(rf_write), .portabyteenamasks(1'b1), .portaaddr(wb_dst),
            .portadatain(rf_data[r]), .portbaddr(src_a), .portbdataout(raw_a[r]));
        tennm_mlab_cell #(.address_width(4), .data_width(1), .first_bit_number(r),
            .first_address(0), .last_address(15), .logical_ram_depth(16), .logical_ram_width(32),
            .logical_ram_name("regs_b"), .mixed_port_feed_through_mode("dont care")) bank_b (
            .clk0(clk), .ena0(rf_write), .portabyteenamasks(1'b1), .portaaddr(wb_dst),
            .portadatain(rf_data[r]), .portbaddr(src_b), .portbdataout(raw_b[r]));
    end endgenerate
`else
    reg [31:0] regs[0:15];
    always @(posedge clk) if (rf_write) regs[wb_dst] <= rf_data;
    assign raw_a = regs[src_a];
    assign raw_b = regs[src_b];
`endif
    // Stores and compact shifts use the raw RF bypass, even while the
    // adder uses a displacement or zero. Only nine literal bits cross D/X.
    wire [31:0] a = forward_a ? wb_data : saved_a & {32{!x_ldi}};
    wire [31:0] raw_rhs = forward_b ? wb_data : saved_b;
    // Register operations use a zero literal, or all ones for subtraction.
    // Decode folds the inversion into that mask to keep a five-input B mux.
    wire [31:0] b = (raw_rhs & {32{x_reg_b}}) ^ {{24{x_literal[8]}}, x_literal[7:0]};
    wire [32:0] sum;
`ifdef RISCC_FMAX_HF
    // Two function pins are common to adjacent ALM bits. Logic operations
    // propagate their result but never generate a carry, starting at zero.
    localparam [15:0] U = 16'haaaa, V = 16'hcccc, X = 16'hf0f0, Y = 16'hff00;
    localparam [15:0] PROP = (~U & ~V & (X ^ Y)) | (U & ~V & X & Y) |
                             (~U & V & (X | Y)) | (U & V & (X ^ Y));
    localparam [15:0] GEN = ~U & ~V & X & Y;
    wire [32:0] carry;
    tennm_lcell_comb #(.lut_mask({32'b0, U, ~U})) carry_in (
        .dataa(x_sub), .datab(1'b0), .datac(1'b0), .datad(1'b0), .cin(1'b0), .cout(carry[0]));
    genvar j;
    generate for (j = 0; j < 32; j = j + 1) begin : alu
        tennm_lcell_comb #(.lut_mask({32'b0, GEN, PROP})) op (
            .dataa(x_op[0]), .datab(x_op[1]), .datac(a[j]), .datad(b[j]),
            .cin(carry[j]), .sumout(sum[j]), .cout(carry[j+1]));
    end endgenerate
    tennm_lcell_comb #(.lut_mask(64'b0)) carry_out (
        .dataa(1'b0), .datab(1'b0), .datac(1'b0), .datad(1'b0), .cin(carry[32]), .sumout(sum[32]));
`else
    assign sum = x_op == 1 ? {1'b0, a & b} : x_op == 2 ? {1'b0, a | b} :
                 x_op == 3 ? {1'b0, a ^ b} : {1'b0, a} + {1'b0, b} + {32'b0, x_sub};
`endif

    // Immediate shifts and funnels use one X slot. Variable shifts first
    // register the count, then feed the partial result back via the ALU bypass.
    reg x_left, x_arithmetic, x_funnel, x_shift;
    // During a multicycle hold only VSH's count slot uses the adder.
    wire x_count = x_add;
    reg [2:0] x_offset;
    // One bit per extra X clock, including the variable-count slot.
    // The first shift handles the residual distance, then groups of eight.
    reg [3:0] remaining;
    wire [2:0] count_minus_one = raw_rhs[2:0] - 3'd1;
    wire [31:0] shifted;
`ifdef RISCC_FMAX_HF
    localparam [63:0] A = 64'haaaaaaaaaaaaaaaa, B = 64'hcccccccccccccccc,
        C = 64'hf0f0f0f0f0f0f0f0, D = 64'hff00ff00ff00ff00,
        E = 64'hffff0000ffff0000, F = 64'hffffffff00000000;
    // Coarse displacements -8,-4,+1,+5 followed by 0..3 select all
    // sixteen nonzero distances in two 4:1 LUT levels.
    localparam [63:0] MUX4 = (~F & ((~E & A) | (E & B))) | (F & ((~E & C) | (E & D)));
    wire fill = x_funnel ? raw_rhs[0] : x_arithmetic && a[31];
    wire [47:0] padded = {{8{fill}}, a, x_funnel && raw_rhs[31], 7'b0};
    wire [34:0] coarse;
    genvar s;
    generate for (s = 0; s < 35; s = s + 1) begin : shift_coarse
        tennm_lcell_comb #(.lut_mask(MUX4)) select4 (
            .dataa(padded[s+9]), .datab(padded[s+13]), .datac(padded[s]), .datad(padded[s+4]),
            .datae(x_offset[2]), .dataf(x_left), .combout(coarse[s]));
    end endgenerate
    generate for (s = 0; s < 32; s = s + 1) begin : shift_fine
        tennm_lcell_comb #(.lut_mask(MUX4)) select4 (
            .dataa(coarse[s]), .datab(coarse[s+1]), .datac(coarse[s+2]), .datad(coarse[s+3]),
            .datae(x_offset[0]), .dataf(x_offset[1]), .combout(shifted[s]));
    end endgenerate
`else
    riscc_fast_shift #(.XLEN(32)) shifter (
        .value(a), .other(raw_rhs), .offset(x_offset), .left(x_left),
        .arithmetic(x_arithmetic), .funnel(x_funnel), .result(shifted));
`endif

    // Capture both operands before either destination changes. Register the
    // two diagonal products and the DSP cross sum separately, then split the
    // final addition at the word boundary. Only MULLHU needs the high slot.
    reg x_mul, x_pair;
    reg [2:0] x_high_dst;
`ifdef RISCC_FMAX_HF
    wire [31:0] low_product, high_product;
    wire [32:0] cross_sum;
    tennm_mac #(.operation_mode("m18x18_full"), .ax_width(16), .ay_scan_in_width(16),
        .bx_width(16), .by_width(16), .result_a_width(32), .result_b_width(32),
        .ax_clken("0"), .ay_scan_in_clken("0"), .bx_clken("0"), .by_clken("0"),
        .second_pipeline_clken("0"), .output_clken("0")) diagonal (
        .clk(clk), .ena(3'b111), .clr(2'b00), .sub(1'b0), .negate(1'b0),
        .accumulate(1'b0), .loadconst(1'b0), .ax(a[15:0]), .ay(b[15:0]),
        .bx(a[31:16]), .by(b[31:16]), .resulta(low_product), .resultb(high_product));
    tennm_mac #(.operation_mode("m18x18_sumof2"), .ax_width(16), .ay_scan_in_width(16),
        .bx_width(16), .by_width(16), .result_a_width(33),
        .ax_clken("0"), .ay_scan_in_clken("0"), .bx_clken("0"), .by_clken("0"),
        .second_pipeline_clken("0"), .output_clken("0")) off_diagonal (
        .clk(clk), .ena(3'b111), .clr(2'b00), .sub(1'b0), .negate(1'b0),
        .accumulate(1'b0), .loadconst(1'b0), .ax(a[15:0]), .ay(b[31:16]),
        .bx(a[31:16]), .by(b[15:0]), .resulta(cross_sum));
`else
    reg [31:0] mul_a, mul_b, pipe_a, pipe_b, low_product, high_product;
    reg [32:0] cross_sum;
    always @(posedge clk) begin
        pipe_a <= a; pipe_b <= b;
        mul_a <= pipe_a; mul_b <= pipe_b;
        low_product <= mul_a[15:0] * mul_b[15:0];
        high_product <= mul_a[31:16] * mul_b[31:16];
        cross_sum <= mul_a[15:0] * mul_b[31:16] + mul_a[31:16] * mul_b[15:0];
    end
`endif
    wire [16:0] middle = {1'b0, low_product[31:16]} + {1'b0, cross_sum[15:0]};
    wire low_slot = x_pair && remaining[0] && !remaining[1];
    wire [31:0] low_word = {middle[15:0], low_product[15:0]};

    // A reply occupies the single normal write port. A zero-wait slave's
    // response must be sampled on acceptance, not one cycle later.
    // Sample the bus independently of the command enables. M/W selects
    // that sample for an immediate load, the live bus for a pending
    // load, and the ALU result for all other writes.
    always @(posedge clk)
        immediate_data <= dmem_rdata;
    wire [31:0] reply = m_load ? (pending ? dmem_rdata : immediate_data) : wb_data;
    // Register the lane even for MULLHU's low result, which does not step X.
    reg [1:0] lane;
    always @(posedge clk) if (capture)
        lane <= {a[1] && (x_byte || x_half), a[0] && x_byte};
    wire [15:0] halfword = lane[1] ? reply[31:16] : reply[15:0];
    wire [7:0] lo_byte = lane[0] ? halfword[15:8] : halfword[7:0];
    wire [7:0] mid = halfword[15:8];
    // Select the sign byte in X, independently of response alignment.
    reg [3:0] sign_lane;
    always @(posedge clk) if (capture)
        sign_lane <= x_extend && (x_byte || x_half) ? dmem_wmask & {1'b1, x_byte, 1'b1, x_byte} : 0;
    wire [3:0] late_sign = {dmem_rdata[31], dmem_rdata[23], dmem_rdata[15], dmem_rdata[7]};
    wire [3:0] early_sign = {immediate_data[31], immediate_data[23], immediate_data[15], immediate_data[7]};
    wire sign = pending ? |(sign_lane & late_sign) : |(sign_lane & early_sign);
    assign rf_data = {{16{sign}} | (reply[31:16] & {16{m_word}}),
                      m_byte ? {8{sign}} : mid, lo_byte};
    // A sign-extended value is zero iff all selected source bytes are zero.
    // Test them without waiting for lane selection and extension.
    reg [3:0] m_mask;
    always @(posedge clk) if (capture) m_mask <= dmem_wmask;
    wire [3:0] nonzero = {|reply[31:24], |reply[23:16], |reply[15:8], |reply[7:0]};
    wire commit_z = !(|(nonzero & m_mask));

    // MULLHU uses the ordinary adder in its final slot. Only the low
    // product needs a separate input to the writeback mux.
    wire [31:0] side = x_mul ? low_word : x_link ? {x_relative, 1'b0} : shifted;
    wire use_side = x_mul || x_shift || x_link;
    wire [31:0] result;
`ifdef RISCC_FMAX_HF
    wire upper_path = x_mul || x_add;
    wire integer_path = x_link || x_add;
    genvar i;
    // A comparison only writes bit zero. Clear the upper registers
    // synchronously instead of qualifying both inputs after the carry.
    wire clear_upper = !x_add && !use_side;
    tennm_ff bit_zero (.clk(clk), .clrn(1'b1), .sclr(1'b0), .ena(capture),
                       .d(result[0]), .q(wb_data[0]));
    generate for (i = 1; i < 32; i = i + 1) begin : writeback
        assign result[i] = upper_path ? (integer_path ? sum[i] : low_word[i]) :
                                        (integer_path ? x_relative[i-1] : shifted[i]);
        tennm_ff value (.clk(clk), .clrn(1'b1), .sclr(clear_upper), .ena(capture),
                        .d(result[i]), .q(wb_data[i]));
    end endgenerate
    tennm_lcell_comb #(.lut_mask((A & B) | (C & (D ^ E)) | F)) low_bit(
        .dataa(x_add), .datab(sum[0]), .datac(x_less), .datad(!(x_signed && (a[31] == b[31]))),
        .datae(sum[32]), .dataf(!x_add && use_side && side[0]), .combout(result[0]));
`else
    wire lt = !sum[32] ^ (x_signed && (a[31] == b[31]));
    assign result[31:1] = (side[31:1] & {31{!x_add && use_side}}) | (sum[31:1] & {31{x_add}});
    assign result[0] = (!x_add && use_side && side[0]) || (sum[0] && x_add) || (x_less && lt);
    always @(posedge clk) if (capture) wb_data <= result;
`endif
    reg saved_z, saved_n;
    reg w0;
    wire zero = w0 ? wb_data == 0 : saved_z;
    wire negative = w0 ? wb_data[31] : saved_n;
    wire branch_taken = x_cc[2] || ((x_cc[1] ? negative : zero) ^ x_cc[0]);
    reg verify, test_sign, mismatch;
    // A wrong fold restarts at the saved alternate. A non-folded
    // transfer can reuse that register for its own redirect target.
    reg [30:0] restart;
    reg repair_taken;
    reg previous_valid, preserves;
    reg [1:0] condition;
    reg expected, vote;
    // Check forwarded Z in parallel with the saved and sign conditions.
    (* keep *) wire check_wb_z = verify && !test_sign && w0;
    (* keep *) wire other_miss = verify && (test_sign ? negative == mismatch : !w0 && saved_z == mismatch);
    wire bad_prediction = other_miss || (check_wb_z && ((wb_data == 0) == mismatch));

    reg d_skip, x_skip, x_fold, x_taken, d_vote, x_vote;
    reg [1:0] d_cond, x_cond;
    reg x_alias, redo, plain;

    // Compare the returning F instruction with the load in D. These bits
    // advance together, even across stalls. A dependency holds F/D for
    // one slot, leaving X empty as the load reaches M/W.
    wire [2:0] next_rd = imem_rdata[13:11], next_ra = imem_rdata[10:8], next_rb = imem_rdata[2:0];
    wire [4:0] next_fn = imem_rdata[7:3];
    wire next_rr = imem_rdata[15:14] == 3;
    wire next_imm = imem_rdata[15:14] == 2;
    wire next_disp = imem_rdata[15:14] == 1;
    // Predecode RF addresses beside the load-use check. IRQ substitution
    // reads neither port, so it need not feed the RF or bypass selectors.
    wire next_compact = next_rr && next_fn == 17;
    wire next_store = (next_disp && next_rb[0]) || (next_rr && next_fn == 11);
    wire next_s = next_rr && (next_fn == 24 || (next_fn == 31 && (next_rb == 0 || next_rb == 2)));
    always @(posedge clk) if (advance) begin
        src_a <= {next_s, (next_imm || next_compact) ? next_rd : next_ra};
        src_b <= {1'b0, next_store ? next_rd : next_compact ? next_ra : next_rb};
        use_b <= next_rr && (next_fn <= 8 || next_fn == 20 || next_fn == 24);
        d_ldpc <= next_imm && next_ra == 1;
        d_ldi <= next_imm && next_ra == 0;
        d_load <= (next_disp && !next_rb[0]) || (next_imm && next_ra == 1) ||
                  (next_rr && (next_fn == 8 || next_fn == 10));
    end
    wire read_ra = next_disp || (next_rr && (next_fn <= 8 || next_fn[4:1] == 5 ||
                    next_fn[4:2] == 3 || next_fn == 17 || next_fn == 20 ||
                    (next_fn == 31 && (next_rb == 1 || next_rb == 3))));
    wire read_rd = next_store || next_compact ||
                  (next_imm && next_ra >= 2 && next_ra <= 6);
    wire read_rb = next_rr && (next_fn <= 8 || next_fn == 20 || next_fn == 24);
    wire read_flags = next_imm && next_ra == 7 && !next_rd[2];
    // Do not retime the load decode into the high-fanout stage enables.
    (* preserve, dont_retime *) reg hazard;
    always @(posedge clk) if (advance)
        hazard <= d_load && ((read_ra && rd == next_ra) || (read_rd && rd == next_rd) ||
                 (read_rb && rd == next_rb) || ((read_flags || d_fold) && rd == 0));
    wire bubble = x_valid && hazard && !x_irq;
    // A folded load into R0 needs the committed flags, not the ALU bypass.
    // The bubble also keeps the predicted successor in D for rollback.
    wire defer_check = m_load && !x_valid;
    wire wrong_fold = ready && !defer_check && bad_prediction;
    wire replay = ready && x_valid && x_alias && !bad_prediction;
    wire execute = ready && x_valid && !x_alias && !bad_prediction;

    // With an outstanding request, ACK belongs to it. A new accepted
    // command on that edge always needs a subsequent reply.
    wire offer = x_valid && x_mem && !x_alias;
    assign dmem_stb = !rst && ready && offer && !bad_prediction;
    assign dmem_cyc = (!rst && pending) || dmem_stb;
    assign dmem_we = x_store;
    assign dmem_addr = sum[31:2];
    assign dmem_wdata = x_byte ? {4{raw_rhs[7:0]}} : x_half ? {2{raw_rhs[15:0]}} : raw_rhs;
    assign dmem_wmask = x_byte ? 4'b0001 << a[1:0] : x_half ? (a[1] ? 4'b1100 : 4'b0011) : 4'b1111;
    assign iflush_req = !rst && execute && x_flush;
    wire flush_done = iflush_req && iflush_ack;
    wire busy = remaining[0];
    wire write_low = execute && low_slot;
    // Factor the bus waits out of the high-fanout pipeline enables.
    (* keep *) wire blocked = busy || (x_mem && dmem_stall) || (x_flush && !iflush_ack);
    assign step = ready && (!x_valid || !blocked);
    assign advance = ready && (!x_valid || (!blocked && !bubble));
    wire finish = execute && step;
    wire x_hit = x_skip;
    wire direct = x_long || x_jalz;
    wire jump = x_indirect || direct;
    wire indirect_miss = x_indirect && (!x_hit || d_pc != a[31:1]);
    wire miss = (direct && !x_hit) || indirect_miss;
    wire redirect = wrong_fold || (ready && x_valid && (x_alias || (x_flush && iflush_ack) ||
                    (x_rel && branch_taken) || x_irq || indirect_miss));
    // Decode has fetched a cold direct jump's target before X trains it.
    wire [30:0] destination = x_indirect ? a[31:1] : x_irq ? 31'd2 :
                            direct ? {11'b0, f_pc[19:0]} : x_relative;

    assign imem_en = !rst && advance;
    // The upper tag plus the scrambled row still uniquely identifies the PC.
    function [4:0] btb_index;
        input [9:0] pc;
        begin
            btb_index = pc[4:0] ^ {pc[5], pc[8:6], pc[9]};
        end
    endfunction
    reg put;
    reg [4:0] put_index;
    wire [31:0] valid;
    // Set only the addressed entry; reset and IFLUSH clear the
    // entire bitmap independently of a concurrent row write.
    wire [7:0] col = 8'd1 << put_index[2:0];
    wire [3:0] group = 4'd1 << put_index[4:3];
    genvar v;
    generate for (v = 0; v < 32; v = v + 1) begin : active
        reg live;
        always @(posedge clk)
            if (rst || flush_done) live <= 0;
            else if (put && group[v/8] && col[v%8]) live <= 1;
        assign valid[v] = live;
    end endgenerate
    (* ramstyle="MLAB, no_rw_check" *) reg [59:0] rows[0:31];
    integer k;
    initial for (k = 0; k < 32; k = k + 1) rows[k] = 0;
    reg [59:0] row;
    // Unconditional transfers use the condition field for the two
    // highest tag bits. Only Bcc rows need a condition. Their target
    // is within 130 halfwords of the predecessor, so bits 28:27
    // distinguish carry and borrow across bit 29, including PC wrap.
    wire [23:0] tag_low;
    wire [30:0] target;
    wire [1:0] cc;
    wire [2:0] kind;
    assign {tag_low, target, cc, kind} = row;
    wire uncond = kind[2] && kind[0];
    wire return_row = uncond && kind[1];
    wire present = |kind;
    wire carry_page = tag_low[23:22] == 3 && target[28:27] == 0;
    wire borrow_page = tag_low[23:22] == 0 && target[28:27] == 3;
    wire [1:0] high_tag = target[30:29] ^
        {(carry_page && !target[29]) || (borrow_page && target[29]), carry_page || borrow_page};
    wire [25:0] tag = {uncond ? cc : high_tag, tag_low};
    reg last_write, d_blind, x_blind, d_present;
    reg [4:0] last_index, lookup_index;
    // The row travels with its PC instead of rehashing it in D and X.
    reg [4:0] d_index, x_index;
    always @(posedge clk) if (advance) begin
        d_index <= lookup_index;
        x_index <= d_index;
    end
    wire collision = last_write && last_index == lookup_index;
    wire usable = present && !collision && !plain;
    wire hit = valid[lookup_index] && usable && tag == f_pc[30:5];
    (* keep *) wire hint0 = tag[2:0] == f_pc[7:5];
    (* keep *) wire hint1 = tag[5:3] == f_pc[10:8];
    (* keep *) wire hint2 = tag[8:6] == f_pc[13:11];
    wire steer = usable && hint0 && hint1 && hint2;
    wire flag_vote = (cc[1] ? saved_n : saved_z) ^ cc[0];
    wire taken = kind[0] || (kind[1] && flag_vote);
    // A normal fetch at an even halfword stays in the same word.
    wire [29:0] pair_next = f_pc[30:1] + {29'b0, steer || f_pc[0]};
    wire [30:0] linear = {pair_next, f_pc[0] == steer};
    // A cold JALL already has its payload on the returning fetch port.
    // Predecode the transfer in F; IRQ substitution still redirects in X.
    reg d_cold, d_long;
    always @(posedge clk) if (advance) begin
        d_long <= imem_rdata[15:14] == 0;
        d_cold <= !steer && (imem_rdata[15:14] == 0 || imem_rdata[15:8] == 8'hbf);
    end
    wire cold = d_valid && d_cold && !recover;
    wire [30:0] cold_pc = d_long ? {11'b0, d_insn[10:6], imem_rdata[15:1]} :
                          {23'b0, d_insn[0], d_insn[7:1]};
    wire restart_pc = recover || cold;
    wire [30:0] forced_pc = recover ? restart : cold_pc;
    wire [30:0] redirect_pc = ({31{restart_pc}} & forced_pc) |
                              ({31{!restart_pc && return_row && ras_valid}} & ras_pc) |
                              ({31{!restart_pc && !(return_row && ras_valid)}} & target);
    assign imem_addr = restart_pc || (steer && taken) ? redirect_pc : linear;

    // Hash each candidate in parallel with the final PC selection.
    wire [4:0] pred_index = return_row && ras_valid ? btb_index(ras_pc[9:0]) : btb_index(target[9:0]);
    // Increment the hash inputs in parallel with the tag check.
    wire [8:0] next_pair = f_pc[9:1] + 9'd1;
    (* keep *) wire [4:0] seq_index = f_pc[0] ? btb_index({next_pair, 1'b0}) : btb_index({f_pc[9:1], 1'b1});
    (* keep *) wire [4:0] fold_index = taken ? pred_index : btb_index({next_pair, f_pc[0]});
    wire [4:0] next_index = restart_pc ? btb_index(forced_pc[9:0]) : steer ? fold_index : seq_index;
    // The hint can only steer F. A false hit replays the same full PC
    // with steering disabled, including for a two-halfword instruction.
    wire train = execute && !x_irq && ((x_rel && previous_valid) || miss);
    wire learn_jump = jump && !(x_long && x_cc == 0 && previous_valid);
    reg [4:0] previous_index;
    // A predecessor already owns the tag on a short branch or JMPL.
    reg x_predecessor;
    always @(posedge clk) if (advance) x_predecessor <= rel || (long_jump && rd == 0);
    wire update = train || wrong_fold;
    // Encode the prediction directly. After a miss, use the flags if
    // they would have predicted the right direction, else reverse the vote.
    wire [2:0] feedback = vote != expected ? 3'b010 : expected ? 3'b100 : 3'b001;
    wire [2:0] fresh = jump || x_cc[2] ? {1'b1, x_ret, 1'b1} :
                       preserves ? 3'b010 : branch_taken ? 3'b001 : 3'b100;
    // A branch folding into its predecessor uses the tag already
    // captured for that instruction. Keep the index separate: a
    // correct fold can update confidence as the next tag arrives.
    reg [8:0] hint_tag;
    (* dont_retime *) reg [16:0] check_tag;
    wire [25:0] put_tag = {check_tag, hint_tag};
    // 000 is empty, 001/100 predict taken/not taken, 010 tests flags.
    // 101/111 denote jumps and returns.
    reg [2:0] put_kind;
    reg [1:0] put_cc;
    wire put_jump = put_kind[2] && put_kind[0];
    wire [63:7] put_row = {put_tag, repair_taken ? x_pc : restart};
    wire [59:0] packed_row = {put_row[61:7], put_jump ? put_row[63:62] : put_cc, put_kind};
    // A correct fold protects its row against one conflicting allocation.
    // Update confidence on the write side, outside the fetch path.
    reg x_strong, prev_strong, confirm, promote;
    wire confidence;
`ifdef RISCC_FMAX_HF
    tennm_mlab_cell #(.address_width(5), .data_width(1), .first_bit_number(0),
        .first_address(0), .last_address(31), .logical_ram_depth(32), .logical_ram_width(1),
        .logical_ram_name("strength"), .mixed_port_feed_through_mode("dont care")) strength (
        .clk0(clk), .ena0(confirm), .portabyteenamasks(1'b1), .portaaddr(put_index),
        .portadatain(promote), .portbaddr(d_index), .portbdataout(confidence));
`else
    reg strong_row[0:31];
    always @(posedge clk) if (confirm) strong_row[put_index] <= promote;
    assign confidence = strong_row[d_index];
`endif
    wire protect = wrong_fold ? vote == expected && prev_strong :
                   !x_hit && (learn_jump ? x_strong : prev_strong);
    always @(posedge clk) begin
        // Reuse the valid read in Fetch. A row installed while Decode
        // is held becomes visible on the following cycle as usual.
        if (advance) d_present <= valid[lookup_index] || (put && lookup_index == put_index);
        else if (put && d_index == put_index) d_present <= 1;
        if (advance) x_strong <= confidence && d_present && !(confirm && d_index == put_index);
        if (finish) prev_strong <= x_strong;
        confirm <= !rst && (update || (verify && ready && !defer_check));
        promote <= !update || (!wrong_fold && x_rel && branch_taken && !protect);
    end
    // Only the valid bitmap authorizes a prediction. A concurrent reset or
    // IFLUSH invalidates the write without gating the physical MLAB enable.
    always @(posedge clk) if (!rst && put) rows[put_index] <= packed_row;
    always @(posedge clk) begin
        put <= !rst && update && !protect;
        // Only a new standalone jump uses its own key. Both fold
        // verification and predecessor training use the previous index.
        put_index <= train && learn_jump ? x_index : previous_index;
        if (step && x_valid && !bad_prediction && !(x_predecessor && previous_valid))
            {check_tag, hint_tag} <= x_pc[30:5];
        // On a predicted-taken miss, the rejected successor is the BTB
        // target. X stays invalid while the row consumes that PC.
        repair_taken <= wrong_fold && expected;
        put_cc <= wrong_fold ? condition : x_cc[1:0];
        put_kind <= wrong_fold ? feedback : fresh;
        // Only the valid bit waits for fold verification. Never use a
        // speculative link from a cancelled call as a return prediction.
        if (x_valid && x_link && x_cc[1:0] == 2'b11) ras_pc <= x_relative;
        if (rst || flush_done) ras_valid <= 0;
        else if (x_valid && x_link && x_cc[1:0] == 2'b11) ras_valid <= finish;
        else if (finish && x_ret) ras_valid <= 0;
        if (rst) begin
            recover <= 1; restart <= 0; verify <= 0; previous_valid <= 0; redo <= 0; plain <= 1;
        end else begin
            if (advance) begin
                row <= rows[next_index];
                plain <= redo;
                // Don't retrain after a blind lookup: in a load/branch
                // polling loop the write would mask every subsequent hit.
                last_write <= put; last_index <= put_index; lookup_index <= next_index;
                d_blind <= collision; x_blind <= d_blind;
                d_skip <= hit; x_skip <= d_skip && !inject;
                d_fold <= hit && !uncond; d_cond <= cc; d_taken <= taken; d_vote <= flag_vote;
                d_alt <= target; d_alias <= steer && !hit;
                x_fold <= d_fold && !inject; x_cond <= d_cond; x_taken <= d_taken; x_vote <= d_vote;
                x_alias <= d_alias && !inject;
            end
            recover <= redirect;
            redo <= replay;
            if (ready && x_valid && !bad_prediction)
                restart <= x_alias ? x_relative : destination;
            if (ready && !defer_check) verify <= finish && x_fold;
            if (finish || redirect)
                previous_valid <= finish && !x_rel && !jump && !x_skip && !x_blind && !x_ie_write && !x_flush;
            if (step && x_valid) begin
                previous_index <= x_index;
                preserves <= !x_we || (x_dst != 0 && !(x_pair && x_cc == 0));
                condition <= x_cond; expected <= x_taken; vote <= x_vote;
                test_sign <= x_cond[1]; mismatch <= !(x_cond[0] ^ x_taken);
            end
        end
    end

    always @(posedge clk) begin
        irq_q <= irq;
        if (rst) ie <= 0;
        else if (finish && x_ie_write) ie <= x_cc[2];
    end

    // A redirect must invalidate a younger memory slot even if it would otherwise stall.
    always @(posedge clk) begin
        if (rst || redirect) x_valid <= 0;
        else if (step) x_valid <= d_valid && !recover && !bubble;
        // Forward only live changes to IE, including IRQ substitution.
        if (rst || redirect) x_ie_write <= 0;
        else if (step) x_ie_write <= d_valid && !recover && !bubble &&
            (inject || (control && (rd == 2 || rd == 5 || rd == 7)));
    end

    // M/W drains on ACK even if a replacement command stalls. X holds
    // its operand registers and ALU bypass until that command is accepted.
    always @(posedge clk) begin
        pending <= !rst && ((pending && !dmem_ack) ||
                          (offer && !dmem_stall && (pending || !dmem_ack) && !bad_prediction));
        if (rst) m_load <= 0;
        else if (ready) m_load <= offer && !dmem_stall && !x_store && !bad_prediction;
        if (capture) begin
            m_byte <= x_byte; m_word <= !x_byte && !x_half;
        end

        if (advance) begin
            x_op <= logical ? func + 2'd1 : 2'b00;
            x_reg_b <= use_b;
            x_literal <= (disp ? displacement : d_ldpc ? pc_disp : imm ? literal : 9'b0) ^ {9{sub || less}};
            x_ldi <= d_ldi;
            x_add <= (rr && fn <= 1) || logical || adds || (imm && (ra == 0 || ra[2:1] == 1)) ||
                     move || (compact && rb[1]);
            forward_a <= !d_ldi && !d_ldpc && x_valid && x_we && x_dst == src_a;
            x_left <= left; x_arithmetic <= compact ? rb[2] : fn[0];
            x_funnel <= compact && !rb[1];
            x_shift <= shift_imm || compact;
            x_offset <= (compact ? 3'b0 : rb) ^ {3{left}};
            x_mul <= multiply; x_pair <= pair; x_high_dst <= ra;
            x_dst <= dst;
            remaining <= {pair, multiply, multiply, multiply || (compact && rb[1])};
        end else if (ready && x_valid && busy) begin
            // These are private X registers. A misprediction discards this
            // slot; only the write enables need to wait for verification.
            if (low_slot) begin
                x_dst <= {1'b0, x_high_dst};
                x_add <= 1;
            end
            // A shift feeds back the partial word. The high multiply
            // slot instead reads both captured DSP terms.
            forward_a <= !x_pair;
            if (x_count) begin
                x_add <= raw_rhs[4:0] == 0;
                x_offset <= count_minus_one ^ {3{x_left}};
                remaining <= {1'b0, raw_rhs[4:0] > 24, raw_rhs[4:0] > 16, raw_rhs[4:0] > 8};
            end else begin
                x_offset <= {3{!x_left}};
                remaining <= {1'b0, remaining[3:1]};
            end
        end
        if (rst) begin
            wb <= 0; w0 <= 0; saved_z <= 1; saved_n <= 0;
        end else if (ready) begin
            wb <= (finish && x_we) || write_low;
            wb_dst <= x_dst;
            w0 <= ((finish && x_we) || write_low) && x_dst == 0;
            if (w0) begin saved_z <= commit_z; saved_n <= rf_data[31]; end
        end
    end
    // Both DSP outputs and the low-word carry are available together
    // while Decode is held. Capture them before the low destination writes.
    wire take_product = x_valid && low_slot;
    always @(posedge clk) if (advance || take_product) begin
        x_sub <= take_product ? middle[16] : sub || less || d_ldpc;
        saved_a <= take_product ? {15'b0, cross_sum[32:16]} :
                   d_ldpc ? {d_pc, 1'b0} : wb && wb_dst == src_a ? rf_data : raw_a;
        saved_b <= take_product ? high_product : wb && wb_dst == src_b ? rf_data : raw_b;
        forward_b <= !take_product && x_valid && x_we && x_dst == src_b;
    end
    always @(posedge clk) begin
        if (rst) begin
            d_valid <= 0;
        end else if (advance) begin
            f_pc <= imem_addr;
            d_valid <= !recover && !cold; d_pc <= f_pc; d_insn <= imem_rdata;
            if (!wrong_fold) x_pc <= d_pc;
            x_we <= writes;
            x_irq <= inject;
            x_flush <= control && rd == 3;
            x_link <= link; x_long <= long_jump; x_jalz <= jalz || inject; x_indirect <= ret || jalr;
            x_ret <= ret && ra[1:0] == 2'b11 && rd == 0;
            x_byte <= typed && !rb[1]; x_half <= typed && rb[1]; x_extend <= rb[0];
            x_mem <= memory; x_store <= store; x_rel <= rel; x_cc <= inject ? 3'd0 : rd; x_relative <= relative;
            x_signed <= !fn[0]; x_less <= less;
        end
    end
endmodule
`default_nettype wire
