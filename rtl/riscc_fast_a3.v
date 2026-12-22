// RC32, structural Agilex 3. Addresses on the bus count words; PC counts halves.
`default_nettype none
module riscc_fast_a3 (
    input wire clk, rst, irq,
    output wire [29:0] mem_addr,
    input wire [31:0] mem_rdata,
    output wire [31:0] mem_wdata,
    output wire [3:0] mem_wmask,
    output wire mem_we, mem_cyc, mem_stb,
    input wire mem_stall, mem_ack
);
    // Mask notation: A is the least significant LUT address bit.
    localparam [63:0] A = 64'haaaaaaaaaaaaaaaa, B = 64'hcccccccccccccccc,
                      C = 64'hf0f0f0f0f0f0f0f0, D = 64'hff00ff00ff00ff00,
                      E = 64'hffff0000ffff0000, F = 64'hffffffff00000000;
    localparam [63:0] MUX = (A & ~C) | (B & C), PAIR = (A & B) | (C & D);
    localparam [15:0] U = 16'haaaa, V = 16'hcccc, X = 16'hf0f0, Y = 16'hff00;
    localparam [63:0] ADD = {32'b0, X & Y, X ^ Y};
    localparam Z = 1'b0, H = 1'b1;

    // N2..N6 are truth tables, NF is a clock-enabled flip-flop, and NC
    // is an arithmetic cell with dedicated carry in/out. All masks are
    // constants; only the arguments after the mask are signal pins.
`define N6(n, o, t, a, b, c, d, e, f) \
    tennm_lcell_comb #(.lut_mask(t)) n \
        (.dataa(a), .datab(b), .datac(c), .datad(d), .datae(e), .dataf(f), .combout(o));
`define N5(n, o, t, a, b, c, d, e) `N6(n, o, t, a, b, c, d, e, Z)
`define N4(n, o, t, a, b, c, d) `N6(n, o, t, a, b, c, d, Z, Z)
`define N3(n, o, t, a, b, c) `N6(n, o, t, a, b, c, Z, Z, Z)
`define N2(n, o, t, a, b) `N6(n, o, t, a, b, Z, Z, Z, Z)
`define NF(n, o, v, en, r) \
    tennm_ff n (.clk(clk), .clrn(H), .sclr(r), .ena(en), .d(v), .q(o));
`define NC(n, o, co, t, a, b, c, d, ci) \
    tennm_lcell_comb #(.lut_mask(t)) n \
        (.dataa(a), .datab(b), .datac(c), .datad(d), .cin(ci), .sumout(o), .cout(co));

    genvar i;
    wire valid, take_irq, more, again, in_mul, in_shift, x_shift_start;
    // Decode PC in halfwords. A live Execute slot is always one half behind.
    wire [30:0] f_pc_q;
    wire [31:0] ra, rb, rf_wdata, sum, product, shifted;
    wire [3:0] dest, rf_waddr;
    wire rf_we, commit_valid, run_commit, frontend_flush, capture;
    wire op_mem, op_store, op_mul, op_shift, op_ldi, op_cmp, op_unsigned, op_write;
    wire op_byte, op_signed, x_native_word_q, op_ldpc, op_reg, op_sub, op_sext;
    wire op_rel, op_long, op_short, op_jump, op_ie, op_left, op_asr, op_funnel;
    wire [1:0] fn;
    wire [10:0] arg;

    // A data command leaves Execute on acceptance. Only a delayed load
    // needs a response tag in W; a store simply keeps the bus busy.
    wire busy, fetch_pending_q, live_load, word_valid_q, tail_valid;
    wire step, advance, accept, owes, next_fetch, next_load, offered, data_request;
    wire word_ready, available, full, room, refill, branch, jump, redirect;
    wire ready, retire, early, offered_data, move, pop, save_word, conflict;
    wire push_tail, tail_next, next_valid, early_fetch, word_next;
    wire [31:0] write_data;
    `N2(step_l, step, ~A|B, busy, mem_ack)
    `N2(advance_l, advance, A|B, step, rst)
    `N2(word_l, word_ready, A|B, word_valid_q, fetch_pending_q)
    `N2(avail_l, available, A|B, word_ready, tail_valid)
    `N2(full_l, full, A&B, word_ready, tail_valid)
    `N3(data_l, data_request, A&B&~C, valid, op_mem, take_irq)
    // A buffered successor can issue when a data command is accepted.
    `N3(post_ld, next_load, A&B&~C, owes, data_request, op_store)
    `NF(ld_tag, live_load, next_load, advance, rst)
    `N4(room_l, room, ~A|(~B&(~C|D)), valid, more, op_mem, word_ready)
    `N3(refill_l, refill, ~A|(B&~C), available, room, full)
    `N3(cmd_l, offered, A|B|C, refill, data_request, redirect)
    `N3(stb_l, mem_stb, A&B&~C, offered, step, rst)
    `N3(cyc_l, mem_cyc, A|(B&~C), mem_stb, busy, rst)
    `N2(accept_l, accept, A&~B, mem_stb, mem_stall)
    `N3(owes_l, owes, A&(B|~C), accept, busy, mem_ack)
    `N2(fetch_l, next_fetch, A&~B, owes, data_request)

    `NF(outstanding, busy, owes, advance, rst)
    `NF(fetch_tag, fetch_pending_q, next_fetch, advance, rst)
    `N3(early_l, early, A&~B&C, accept, busy, mem_ack)
    `N2(first_l, early_fetch, A&~B, early, data_request)
    `N2(send_l, offered_data, A&B, accept, data_request)
    `N5(retire_l, retire, A&~B&~C&(~D|E), valid, take_irq, more, op_mem, offered_data)
    `N4(commit_l, commit_valid, A&B&(~C|~D), step, retire, redirect, mem_stall)
    `N3(run_l, run_commit, A&~B&~C, commit_valid, in_mul, in_shift)
    // A redirect always offers a fetch, independent of refill or data.
    wire can_flush;
    `N3(redirect_ok, can_flush, A&~B&~C, step, mem_stall, rst)
    `N2(flush_l, frontend_flush, A&B, redirect, can_flush)
    `N2(ready_l, ready, A|~B, full, mem_stall)
    `N6(move_l, move, A&B&C&D&~(E&F), step, room, available, ready, mem_stall, data_request)
    // Capture Decode speculatively. A load-use hazard discards the
    // latched operands and retries the same halfword on the next step.
    wire d_issue;
    `N2(capture_l, capture, A&~B, move, redirect)
    `N2(issue_l, d_issue, A&~B, capture, conflict)
    `N4(live_l, next_valid, A|(B&~C&~D), d_issue, valid, commit_valid, frontend_flush)
    `NF(exec_valid, valid, next_valid, H, rst)

    // A word can arrive from SRAM or from the skid register. A separate
    // 16-bit tail allows the next word to arrive while the high half issues.
    wire [31:0] skid;
    wire [15:0] tail, ins, hi;
    wire select_hi, select_lo;
    `N2(pop_l, pop, A&~B, d_issue, tail_valid)
    `N2(tail_l, push_tail, A&~B, d_issue, f_pc_q[0])
    `N4(tn_l, tail_next, A|(B&~C&~D), push_tail, tail_valid, d_issue, frontend_flush)
    `N4(wn_l, word_next, A|(B&~C&~D), early_fetch, word_ready, pop, frontend_flush)
    `N3(save_l, save_word, A|(B&C), early_fetch, fetch_pending_q, mem_ack)
    `NF(tail_tag, tail_valid, tail_next, H, rst)
    `NF(word_tag, word_valid_q, word_next, advance, rst)
    `N2(sel_h, select_hi, A&~B, f_pc_q[0], tail_valid)
    `N2(sel_l, select_lo, ~A, f_pc_q[0], Z)
    generate for (i = 0; i < 32; i = i+1) begin: buffer
        `NF(q, skid[i], mem_rdata[i], save_word, Z)
    end endgenerate
    generate for (i = 0; i < 16; i = i+1) begin: unpack
        wire lo;
        `N3(l, lo, MUX, skid[i], mem_rdata[i], fetch_pending_q)
        `N3(h, hi[i], MUX, skid[i+16], mem_rdata[i+16], fetch_pending_q)
        `NF(q, tail[i], hi[i], push_tail, Z)
        `N6(pick, ins[i], PAIR|(E&F), lo, select_lo, hi[i], select_hi, tail[i], tail_valid)
    end endgenerate

    // Decode the four quadrants directly into execution controls. There is
    // no instruction register or global numeric opcode in Execute.
    wire [2:0] rd = ins[13:11], a = ins[10:8], b = ins[2:0], f = ins[5:3];
    wire literal, disp, imm, alu, memory, funnel, sys, typed, shift, mul, cmp;
    wire rel, short_call, ldpc, indexed, store, access, mov, jalr, ret, control;
    wire link, wr, ie_op, imm_cmp, ldi, use_d, use_s, sys_dst, use_r;
    wire b_rd, regjump, is_byte, native_word, signed_shift, left, flip, sign_ext;
    wire [3:0] src1, src2, dst;
    wire [1:0] logic_fn;
    `N2(long_l, literal, ~A&~B, ins[15], ins[14])
    `N2(disp_l, disp, ~A&B, ins[15], ins[14])
    `N2(imm_l, imm, A&~B, ins[15], ins[14])
    `N4(alu_l, alu, A&B&~C&~D, ins[15], ins[14], ins[7], ins[6])
    `N4(memory_l, memory, A&B&~C&D, ins[15], ins[14], ins[7], ins[6])
    `N4(funnel_l, funnel, A&B&C&~D, ins[15], ins[14], ins[7], ins[6])
    `N4(sys_l, sys, A&B&C&D, ins[15], ins[14], ins[7], ins[6])
    `N3(typed_l, typed, A&~B&C, memory, f[2], f[1])
    `N3(indexed_l, indexed, A&~B&~C, memory, f[2], f[1])
    `N2(shift_l, shift, A&B, memory, f[2])
    `N4(mul_l, mul, A&B&C&D, alu, f[2], f[1], f[0])
    `N3(cmp_l, cmp, A&~B&C, alu, f[2], f[1])
    `N4(rel_l, rel, A&B&C&D, imm, a[2], a[1], a[0])
    `N4(short_l, short_call, A&B&C&D, rel, rd[2], rd[1], rd[0])
    `N4(ldpc_l, ldpc, A&~B&~C&D, imm, a[2], a[1], a[0])
    `N4(icmp_l, imm_cmp, A&~B&C&D, imm, a[2], a[1], a[0])
    `N4(ldi_l, ldi, A&~B&~C&~D, imm, a[2], a[1], a[0])
    `N4(store_l, store, PAIR, disp, b[0], typed, f[0])
    `N4(access_l, access, A|B|C|D, disp, typed, indexed, ldpc)
    `N2(byte_l, is_byte, A&~B, typed, b[1])
    `N3(word_size, native_word, A|B|C, disp, ldpc, indexed)
    `N2(mov_l, mov, A&B, sys, b[1])
    `N3(jalr_l, jalr, A&~B&C, sys, b[1], b[0])
    `N3(control_l, control, A&~B&~C, sys, b[1], b[0])
    `N2(ret_l, ret, A&~B, control, rd[1])
    `N3(ie_l, ie_op, A&(B|C), control, rd[1], rd[2])
    `N2(jump_l, regjump, A|B, ret, jalr)
    `N3(link_l, link, A|B|C, literal, short_call, jalr)
    wire no_link;
    `N4(nolink_l, no_link, A&~(B|C|D), link, rd[0], rd[1], rd[2])
    `N5(wr_l, wr, ~(A|B|C|(D&~E)), store, control, no_link, rel, short_call)
    `N4(use_d_l, use_d, A&(~B|(C&~D)), ins[15], ins[14], ins[7], ins[6])
    `N5(use_s_l, use_s, A&B&C&D&~E, ins[15], ins[14], ins[7], ins[6], ins[0])
    `N3(dst_l, sys_dst, A|(B&C), link, sys, b[0])
    `N2(use_r_l, use_r, A|B, alu, indexed)

    // Only stores, register ALU, indexed loads and funnels consume B.
    // Don't wait for the full memory decode to select the store register.
    `N3(b_rd_l, b_rd, ~A|(B&C), ins[15], ins[6], ins[4])
    wire b_funnel;
    `N2(b_funnel_l, b_funnel, A&~B, ins[7], ins[6])
    `N4(flip_l, flip, A|(B&~C&D), imm_cmp, alu, f[2], f[0])
    `N5(sign_l, sign_ext, (A&B)|(C&~D&E), disp, b[1], imm, a[2], ins[7])
    `N3(left_l, left, (A&~B)|(~A&C), funnel, b[0], f[1])
    `N3(asr_l, signed_shift, A&~B&C, shift, f[1], f[0])
    // fn 00 add/sub, 01 AND, 10 OR, 11 XOR. MOV is OR with zero.
    wire logic_r, logic_i;
    `N2(log_r, logic_r, A&B, alu, f[2])
    `N2(log_i, logic_i, A&B, imm, a[2])
    `N4(fn0_l, logic_fn[0], (A&~B)|(C&~D), logic_r, f[0], logic_i, a[0])
    `N6(fn1_l, logic_fn[1], A|(B&(C|D))|(E&F), mov, logic_r, f[0], f[1], logic_i, a[0])
    wire fn_hi;
    `N3(fn_hi_l, fn_hi, A|(B&C), logic_fn[1], logic_i, a[1])
    generate for (i = 0; i < 3; i = i+1) begin: fields
        `N3(source1, src1[i], MUX, a[i], rd[i], use_d)
        `N5(source2, src2[i], (A&B)|(~B&((C&D)|(~D&E))), rd[i], b_rd, a[i], b_funnel, b[i])
        `N2(target, dst[i], A&~B, rd[i], imm_cmp)
    end endgenerate
    assign src1[3] = use_s;
    assign src2[3] = Z;
    assign dst[3] = sys_dst;
    generate for (i = 0; i < 4; i = i+1) begin: destination
        `NF(q, dest[i], dst[i], capture, Z)
        `N2(waddr, rf_waddr[i], i==3 ? (A|B) : (A&~B), dest[i], take_irq)
    end endgenerate
    generate for (i = 0; i < 11; i = i+1) begin: argument
        `NF(q, arg[i], ins[i], capture, Z)
    end endgenerate
    wire sub, shift_class, relative;
    `N2(sub_l, sub, A|B, flip, cmp)
    `N2(sh_l, shift_class, A|B, shift, funnel)
    `N2(relative_l, relative, A&~B, rel, short_call)
    `NF(mem_q, op_mem, access, capture, Z)
    `NF(store_q, op_store, store, capture, Z)
    `NF(mul_q, op_mul, mul, capture, Z)
    `NF(sh_q, op_shift, shift_class, capture, Z)
    `NF(ldi_q, op_ldi, ldi, capture, Z)
    `NF(cmp_q, op_cmp, cmp, capture, Z)
    `NF(write_q, op_write, wr, capture, Z)
    `NF(byte_q, op_byte, is_byte, capture, Z)
    `NF(word_q, x_native_word_q, native_word, capture, Z)
    `NF(ldpc_q, op_ldpc, ldpc, capture, Z)
    `NF(reg_q, op_reg, use_r, capture, Z)
    `NF(sub_q, op_sub, sub, capture, Z)
    `NF(sext_q, op_sext, sign_ext, capture, Z)
    `NF(rel_q, op_rel, relative, capture, Z)
    `NF(long_q, op_long, literal, capture, Z)
    `NF(short_q, op_short, short_call, capture, Z)
    `NF(jump_q, op_jump, regjump, capture, Z)
    `NF(ie_q, op_ie, ie_op, capture, Z)
    `NF(left_q, op_left, left, capture, Z)
    `NF(asr_q, op_asr, signed_shift, capture, Z)
    `NF(funnel_q, op_funnel, funnel, capture, Z)
    `NF(fn_lo_q, fn[0], logic_fn[0], capture, Z)
    `NF(fn_hi_q, fn[1], fn_hi, capture, Z)
    assign op_unsigned = arg[3];
    assign op_signed = arg[0];

    // The pair {more,again} is a unary count of remaining extra clocks.
    // Right shifts by 5, 7 and 8 start on the far tap; 7 continues by 2.
    wire start_more, start_again, next_more, next_again, first_one, first_two;
    wire one, two, next_one, next_two, repeat_q, repeating, recirc, read_a;
    wire fast_right, far_step, next_far;
    `N4(far_l, fast_right, ~A&B&(~D|C), left, b[2], b[1], b[0])
    `N3(next_far_l, next_far, A&B&C, capture, shift, fast_right)
    `NF(far_q, far_step, next_far, step, Z)
    `N6(m1, start_more, A|(B&((C&~F)|(D&~E))), mul, shift, b[2], b[1], b[0], fast_right)
    `N6(m2, start_again, A|(B&C&D&~E&~F), mul, shift, b[2], b[1], b[0], fast_right)
    `N4(n1, next_more, (A&B)|(~A&C&~D), d_issue, start_more, again, take_irq)
    `N2(n2, next_again, A&B, d_issue, start_again)
    `NF(more_q, more, next_more, advance, rst)
    `NF(again_q, again, next_again, advance, rst)
    `N2(s1, first_one, A|~B, funnel, b[0])
    `N3(s2, first_two, ~A&B&~C, funnel, b[0], b[1])
    `N2(ns1, next_one, A&B, capture, first_one)
    `N4(ns2, next_two, (A&B)|(~A&C&D), capture, first_two, one, arg[1])
    `NF(ones, one, next_one, step, Z)
    `NF(twos, two, next_two, step, Z)
    `N3(rep, repeating, A&B&~C, valid, more, take_irq)
    `NF(rep_ff, repeat_q, repeating, advance, rst)
    `N2(mult, in_mul, A&B, repeat_q, op_mul)
    `N2(shifting, in_shift, A&B, repeat_q, op_shift)
    `N3(starts, x_shift_start, A&B&~C, repeating, op_shift, repeat_q)
    `N3(fb, recirc, A&B&C, step, repeating, op_shift)
    `N2(ra_ena, read_a, A|B, capture, recirc)

    // Only the retiring instruction may change IE. A sampled interrupt
    // replaces the next slot and remains selected until its fetch is accepted.
    wire ie, ie_update, ie_next, irq_next, irq_enter;
    `N2(ie_we, ie_update, A&B, op_ie, commit_valid)
    `N4(ie_in, ie_next, MUX&~D, ie, dest[2], ie_update, take_irq)
    `NF(ie_ff, ie, ie_next, H, rst)
    `N5(irq_in, irq_next, (A&B&C)|(D&~E), irq, ie_next, d_issue, take_irq, frontend_flush)
    `NF(irq_ff, take_irq, irq_next, H, rst)
    `N2(irq_wr, irq_enter, A&B, frontend_flush, take_irq)
    `N5(we, rf_we, ~A&(B|(C&D)|E), rst, irq_enter, commit_valid, op_write, recirc)

    // A delayed load owns W until ACK. Forward its result to Decode
    // at the RF write edge, never through the Execute ALU.
    wire w_valid;
    wire [3:0] w_addr;
    wire [31:0] w_data;
    wire drain, w_drain;
    `N2(drain_l, drain, ~A|B, live_load, mem_ack)
    `N3(wport, w_drain, A&B&~C, w_valid, drain, rst)
    `NF(w_en, w_valid, rf_we, drain || rst, rst)
    generate for (i = 0; i < 4; i = i+1) begin: w_dest
        `NF(q, w_addr[i], rf_waddr[i], rf_we, Z)
    end endgenerate

    // Decode compares both sources against X. On issue the result becomes W;
    // a shift continuation always takes its next A input from W.
    wire a_lo, a_hi, b_lo, b_hi, hit_a, hit_b;
    `N4(al, a_lo, ~(A^B)&~(C^D), src1[0], dest[0], src1[1], dest[1])
    `N4(ah, a_hi, ~(A^B)&~(C^D), src1[2], dest[2], src1[3], dest[3])
    `N4(bl, b_lo, ~(A^B)&~(C^D), src2[0], dest[0], src2[1], dest[1])
    `N3(bh, b_hi, ~(A^B)&~C, src2[2], dest[2], dest[3])
    // An issued successor implies that X is completing without a redirect.
    wire producer;
    `N2(producer_l, producer, A&B, valid, op_write)
    `N4(ha, hit_a, A|(B&C&D), recirc, producer, a_lo, a_hi)
    `N3(hb, hit_b, A&B&C, producer, b_lo, b_hi)
    // A simultaneous RF write is one instruction older than the X result.
    wire wa_lo, wa_hi, wb_lo, wb_hi, write_a, write_b;
    `N4(wal, wa_lo, ~(A^B)&~(C^D), src1[0], w_addr[0], src1[1], w_addr[1])
    `N4(wah, wa_hi, ~(A^B)&~(C^D), src1[2], w_addr[2], src1[3], w_addr[3])
    `N4(wbl, wb_lo, ~(A^B)&~(C^D), src2[0], w_addr[0], src2[1], w_addr[1])
    `N3(wbh, wb_hi, ~(A^B)&~C, src2[2], w_addr[2], w_addr[3])
    `N3(wa, write_a, A&B&C, w_valid, wa_lo, wa_hi)
    `N3(wb, write_b, A&B&C, w_valid, wb_lo, wb_hi)

    // Match the instruction fields before the RF address mux. Stores use
    // rd for data, funnels read rd and a, and branches test r0 implicitly.
    wire eq_d = (rd == dest[2:0]);
    wire eq_a = (a == dest[2:0]);
    wire eq_b = (b == dest[2:0]);
    wire needs_d = (imm && !rel && !ldi && !ldpc) || funnel || store;
    assign conflict = data_request && !op_store &&
        ((needs_d && eq_d) || (ins[14] && eq_a) || (use_r && eq_b) ||
         (rel && dest[2:0] == 3'd0));

    // Carry a copy of the value in W when a same-edge RF read may be stale.
    wire forward_a, forward_b, prior_a, prior_b;
    `NF(old_b, prior_b, write_b, capture, Z)
    `NF(old_a, prior_a, write_a, capture, Z)
    `NF(fa, forward_a, hit_a, read_a, Z)
    `NF(fb_q, forward_b, hit_b, capture, Z)
    generate for (i = 0; i < 32; i = i+1) begin: file
        (* dont_retime *) `NF(wb_q, w_data[i], rf_wdata[i], rf_we, Z)
        wire old, data_a, raw_a, data_b, raw_b;
        `NF(old_word, old, write_data[i], capture, Z)
        `NF(a_q, raw_a, data_a, capture, Z)
        `NF(b_q, raw_b, data_b, capture, Z)
        `N5(bypass_a, ra[i], (A&B)|(~A&((C&D)|(~C&E))), forward_a, w_data[i], prior_a, old, raw_a)
        `N5(bypass_b, rb[i], (A&B)|(~A&((C&D)|(~C&E))), forward_b, w_data[i], prior_b, old, raw_b)
        tennm_mlab_cell #(.address_width(4), .data_width(1), .first_address(0), .last_address(15),
            .first_bit_number(i), .logical_ram_depth(16), .logical_ram_width(32),
            .logical_ram_name("a"), .mixed_port_feed_through_mode("dont care")) bank_a (
            .clk0(clk), .ena0(w_drain), .portabyteenamasks(H), .portaaddr(w_addr),
            .portadatain(write_data[i]), .portbaddr(src1), .portbdataout(data_a));
        tennm_mlab_cell #(.address_width(4), .data_width(1), .first_address(0), .last_address(15),
            .first_bit_number(i), .logical_ram_depth(16), .logical_ram_width(32),
            .logical_ram_name("b"), .mixed_port_feed_through_mode("dont care")) bank_b (
            .clk0(clk), .ena0(w_drain), .portabyteenamasks(H), .portaaddr(w_addr),
            .portadatain(write_data[i]), .portbaddr(src2), .portbdataout(data_b));
    end endgenerate

    // Arithmetic mode is a pair of 16-bit tables: propagate below,
    // generate above. Logic functions propagate their value but never
    // generate a carry. Both packed bits share the same two function pins.
    localparam [15:0] P = (~U & ~V & (X^Y)) | (U & ~V & X & Y) |
                         (~U & V & (X|Y)) | (U & V & (X^Y));
    localparam [15:0] G = ~U & ~V & X & Y;
    wire [32:0] ac;
    wire [7:0] imm8;
    wire less, carry_out;
    generate for (i = 0; i < 8; i = i+1) begin: literals
        wire imm_bit;
        `N3(sel, imm_bit, i>=2 ? (A&(B|C)) : (A&B), ins[i], imm, disp)
        `NF(q, imm8[i], imm_bit, capture, Z)
    end endgenerate
    // The first cell injects +1 for subtraction. The last turns carry
    // back into a routable signal for signed and unsigned comparisons.
    `NC(cin0,, ac[0], {32'b0, U, ~U}, op_sub, Z, Z, Z, Z)
    generate for (i = 0; i < 32; i = i+1) begin: alu_slice
        wire y;
        if (i < 8) begin: low
            `N4(operand, y, ((A&B)|C)^D, op_reg, rb[i], imm8[i], op_sub)
        end else begin: high
            `N4(operand, y, ((A&B)|C)^D, op_reg, rb[i], op_sext, op_sub)
        end
        `NC(op, sum[i], ac[i+1], {32'b0, G, P}, fn[0], fn[1], ra[i], y, ac[i])
    end endgenerate
    `NC(cout0, carry_out,, 64'b0, Z, Z, Z, Z, ac[32])
    `N4(slt, less, ~A^(~B&(C^D)), carry_out, op_unsigned, ra[31], rb[31])

    // Row offsets {-4,-1,+2} plus 0, 2 or 6. The last tap supplies
    // right shifts by 5 and 8; a right shift by 7 uses 5 then 2.
    wire sign, lsb, right2;
    wire [37:0] row;
    `N4(msb_l, sign, PAIR, op_asr, ra[31], op_funnel, rb[0])
    `N2(lsb_l, lsb, A&B, op_funnel, rb[31])
    wire pick0, pick2;
    `N2(dir_l, right2, ~(A^B), op_left, two)
    `N3(s0_l, pick0, A&(B|~C), op_shift, far_step, right2)
    `N3(s2_l, pick2, A&(B|C), op_shift, far_step, right2)
    wire [37:0] dist1 = {{5{sign}}, ra, lsb};
    wire [37:0] distl = {2'b0, ra, 4'b0};
    wire [37:0] distr = {{8{sign}}, ra[31:2]};
    generate for (i = 0; i < 38; i = i+1) begin: sh_row
        `N5(sel, row[i], (A&B)|(~A&((C&D)|(~C&E))), one, dist1[i], op_left, distl[i], distr[i])
    end endgenerate
    generate for (i = 0; i < 32; i = i+1) begin: sh_out
        `N5(sel, shifted[i], (A&~B&C)|(~A&B&D)|(A&B&E), pick0, pick2, row[i], row[i+2], row[i+6])
    end endgenerate

    // With riscc_fast_a3.sdc, again enables both DSPs on the first
    // multiply edge. They hold through the second edge. Only the third
    // edge can capture the product in W. A stall may repeat the first
    // sample or extend the hold; it cannot shorten the interval.
    // AB mod 2^32 = Al*Bl + ((Ah*Bl + Al*Bh) << 27) mod 2^32.
    // The second DSP sums the cross terms; only their low five bits matter.
    wire [63:0] ll, hl;
    wire [4:0] mc;
    tennm_mac #(.operation_mode("m27x27"), .ax_width(27), .ay_scan_in_width(27),
        .ax_clken("0"), .ay_scan_in_clken("0")) low_mac (
        .clk(clk), .clr(2'b0), .ena({2'b11, again}), .sub(Z), .negate(Z), .accumulate(Z), .loadconst(Z),
        .ax(ra[26:0]), .ay(rb[26:0]), .resulta(ll));
    tennm_mac #(.operation_mode("m18x18_sumof2"), .ax_width(5), .ay_scan_in_width(5),
        .bx_width(5), .by_width(5), .ax_clken("0"), .ay_scan_in_clken("0"),
        .bx_clken("0"), .by_clken("0")) high_mac (
        .clk(clk), .clr(2'b0), .ena({2'b11, again}), .sub(Z), .negate(Z), .accumulate(Z), .loadconst(Z),
        .ax(ra[31:27]), .ay(rb[4:0]), .bx(rb[31:27]), .by(ra[4:0]), .resulta(hl));
    assign product[26:0] = ll[26:0];
    assign mc[0] = Z;
    generate for (i = 0; i < 5; i = i+1) begin: high_product
        if (i < 4) begin: first
            `NC(sum_l, product[i+27], mc[i+1], ADD, Z, Z, ll[i+27], hl[i], mc[i])
        end else begin: last
            `NC(sum_l, product[i+27],, ADD, Z, Z, ll[i+27], hl[i], mc[i])
        end
    end endgenerate

    // Only an ALU result can feed a branch immediately. A load to r0
    // interlocks the branch until the aligned flags have been saved.
    wire [31:0] r0 = w_data;
    wire [7:0] nz;
    wire low_nz, high_nz, taken, writing_r0, bypass_flags;
    wire older_neg, older_nz, recent_test, older_test;
    `N4(we0, writing_r0, ~(A|B|C|D), rf_waddr[0], rf_waddr[1], rf_waddr[2], rf_waddr[3])
    wire fresh_r0;
    `N2(fresh, fresh_r0, A&B, writing_r0, rf_we)
    `NF(latest, bypass_flags, fresh_r0, drain || rst, rst)
    `NF(neg_q, older_neg, write_data[31], bypass_flags, Z)
    `NF(nz_q, older_nz, |write_data, bypass_flags, Z)
    generate for (i = 0; i < 8; i = i+1) begin: flags
        `N4(reduce_l, nz[i], A|B|C|D, r0[4*i], r0[4*i+1], r0[4*i+2], r0[4*i+3])
    end endgenerate
    `N4(zlo, low_nz, A|B|C|D, nz[0], nz[1], nz[2], nz[3])
    `N4(zhi, high_nz, A|B|C|D, nz[4], nz[5], nz[6], nz[7])
    `N5(test0, recent_test, E^((D&C)|(~D&~(A|B))), low_nz, high_nz, r0[31], dest[1], dest[0])
    `N4(test1, older_test, D^((C&B)|(~C&~A)), older_nz, older_neg, dest[1], dest[0])
    `N4(cond, taken, MUX|D, older_test, recent_test, bypass_flags, dest[2])
    `N3(br_l, branch, A&B&C, valid, op_rel, taken)
    `N4(jmp, jump, A&(B|C|D), valid, op_long, op_short, op_jump)
    `N3(redir, redirect, A|B|C, branch, jump, take_irq)

    // Address engine independent of the integer ALU. Its halfword stride
    // is +2 for a word refill, a rotated displacement for branch/LDPC,
    // +1 for a long link, 0 for a short link, and -1 for EPC.
    wire jump_reg, jump_far, jump_near, use_sum, use_data;
    wire relative_pc, upper, pc_we, half_we, half_d;
    wire [30:0] stride, pc_sum, pc_carry, target;
    wire [30:0] far_target = {11'b0, arg[10:6], ins[15:1]};
    wire [30:0] near_target = {23'b0, arg[0], arg[7:1]};
    // Never drive carry inputs with a late branch decision.
    wire [30:0] sequential;
    wire [29:0] sc;
    assign sc[0] = Z;
    assign sequential[0] = Z;
    generate for (i = 0; i < 30; i = i+1) begin: sequential_pc
        if (i < 29) begin: body
            `NC(s, sequential[i+1], sc[i+1], ADD, Z, Z, f_pc_q[i+1], i==0 ? available : Z, sc[i])
        end else begin: top
            `NC(s, sequential[i+1],, ADD, Z, Z, f_pc_q[i+1], Z, sc[i])
        end
    end endgenerate
    `N2(pc_rel, relative_pc, A|B, op_rel, op_ldpc)
    `N4(pc_stride0, stride[0], A|B|(C&D), take_irq, op_long, relative_pc, arg[1])
    `N3(pc_stride1, stride[1], A|(B&C), take_irq, arg[2], relative_pc)
    `N3(pc_ext, upper, A|(B&C), take_irq, relative_pc, arg[0])
    assign stride[30:7] = {24{upper}};
    generate for (i = 2; i < 7; i = i+1) begin: pc_offset
        `N3(bit_l, stride[i], A|(B&C), take_irq, relative_pc, arg[i+1])
    end endgenerate
    assign pc_carry[0] = Z;
    `N3(jr, jump_reg, A&B&~C, jump, op_jump, take_irq)
    `N3(jf, jump_far, A&B&~C, jump, op_long, take_irq)
    `N3(jn, jump_near, A&B&~C, jump, op_short, take_irq)
    wire use_seq, op_ldpc_active;
    `N2(pc_select, use_sum, ~A&B, take_irq, branch)
    `N3(seq_select, use_seq, ~(A|B|C), branch, jump, take_irq)
    `N2(active_l, op_ldpc_active, A&B, op_ldpc, data_request)
    `N2(addr_select, use_data, A&~B, data_request, op_ldpc)
    `N5(write_pc, pc_we, A|(B&C)|(~B&D&E), rst, redirect, can_flush, d_issue, f_pc_q[0])
    `N4(write_half, half_we, A|(B&C)|(~B&D), rst, redirect, can_flush, d_issue)
    `N3(half, half_d, (A&B)|(~A&~C), redirect, target[0], f_pc_q[0])
    `NF(half_q, f_pc_q[0], half_d, half_we, rst)
    generate for (i = 0; i < 31; i = i+1) begin: pc
        if (i < 30) begin: body
            `NC(adder, pc_sum[i], pc_carry[i+1], ADD, Z, Z, f_pc_q[i], stride[i], pc_carry[i])
        end else begin: top
            `NC(adder, pc_sum[i],, ADD, Z, Z, f_pc_q[i], stride[i], pc_carry[i])
        end
        wire direct;
        `N5(dir, direct, i==1 ? (PAIR|E) : PAIR, far_target[i], jump_far, near_target[i], jump_near, take_irq)
        wire indirect;
        `N3(jmux, indirect, A|(B&C), direct, jump_reg, ra[i+1])
        `N5(mux_l, target[i], A|(B&C)|(D&E), indirect, use_seq, sequential[i], use_sum, pc_sum[i])
        if (i > 0) begin: word
            `NF(q, f_pc_q[i], target[i], pc_we, rst)
            `N5(bus, mem_addr[i-1], (A&B)|(~A&((C&D)|(~C&E))), use_data, sum[i+1], op_ldpc_active, pc_sum[i], target[i])
        end
    end endgenerate

    // The low two bits of a direct address select the lanes. Word
    // commands always use all four, including instruction fetches.
    wire [15:0] half_data;
    wire [7:0] byte_data;
    wire high_lane, odd_byte, byte_load, sign_load, narrow_load, extend, narrow;
    `N2(write_l, mem_we, A&B, data_request, op_store)
    `N2(narrow_l, narrow, A&~B, data_request, x_native_word_q)
    // Capture the lane selection with W. A non-load writer selects the
    // full word. Immediate ACK data is already in W; late data is on the bus.
    `NF(narrow_q, narrow_load, narrow, rf_we, Z)
    `NF(high_q, high_lane, narrow && ra[1], rf_we, Z)
    `NF(byte_w, byte_load, data_request && op_byte, rf_we, Z)
    `NF(odd_q, odd_byte, op_byte && ra[0] && data_request, rf_we, Z)
    `NF(sign_q, sign_load, op_signed, rf_we, Z)
    generate for (i = 0; i < 4; i = i+1) begin: mask
        localparam [63:0] MATCH_H = (i>=2 ? B : ~B), MATCH_B = (i%2==1 ? C : ~C);
        `N4(be, mem_wmask[i], ~A|(MATCH_H&(~D|MATCH_B)), narrow, ra[1], ra[0], op_byte)
    end endgenerate
    generate for (i = 0; i < 16; i = i+1) begin: halfword
        `N6(lane, half_data[i], (A&((B&C)|(~B&D)))|(~A&((B&E)|(~B&F))), high_lane, live_load, mem_rdata[i+16], w_data[i+16], mem_rdata[i], w_data[i])
        `N5(upper_data, write_data[i+16], (A&B)|(~A&((C&D)|(~C&E))), narrow_load, extend, live_load, mem_rdata[i+16], w_data[i+16])
        `N3(upper_out, mem_wdata[i+16], MUX, mem_wdata[i], rb[i+16], x_native_word_q)
    end endgenerate
    generate for (i = 0; i < 8; i = i+1) begin: byte_lane
        `N3(pick, byte_data[i], MUX, half_data[i], half_data[8+i], odd_byte)
        assign write_data[i] = byte_data[i];
        `N3(high, write_data[i+8], MUX, half_data[i+8], extend, byte_load)
        `N3(odd, mem_wdata[i+8], MUX, rb[i+8], rb[i], op_byte)
    end endgenerate
    assign mem_wdata[7:0] = rb[7:0];
    `N4(ext, extend, MUX&D, half_data[15], byte_data[7], byte_load, sign_load)

    // Form the side result in parallel with the ALU carry. Link or EPC
    // overrides both, even when an interrupt displaced a data operation.
    wire use_alu, use_link;
    `N5(alu_en, use_alu, ~(A|B|C|D|E), op_shift, op_mul, op_ldi, op_mem, op_cmp)
    `N2(link_en, use_link, A|B, jump, take_irq)
    wire [31:0] saved_pc = {pc_sum, 1'b0};
    generate for (i = 0; i < 32; i = i+1) begin: result
        wire other;
        if (i < 8) begin: low
            wire alt;
            `N5(extra, alt, i==0 ? (A|(B&C)|(D&E)) : (A|(B&C)), shifted[i], op_ldi, arg[i], less, op_cmp)
            `N5(side, other, A|((B&C)|(D&E)), alt, op_mul, product[i], op_mem, mem_rdata[i])
        end else begin: high
            `N5(side, other, A|((B&C)|(D&E)), shifted[i], op_mul, product[i], op_mem, mem_rdata[i])
        end
        `N5(wb, rf_wdata[i], (A&B)|(~A&(C|(D&E))), use_link, saved_pc[i], other, use_alu, sum[i])
    end endgenerate
`undef N6
`undef N5
`undef N4
`undef N3
`undef N2
`undef NF
`undef NC
endmodule
`default_nettype wire
