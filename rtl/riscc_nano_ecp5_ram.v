// RC16 Nano with 1920 bytes of unified SRAM and eight registers in one ECP5 EBR.
`default_nettype none

module riscc_nano_ecp5_ram #(
    parameter [15:0] RESET_PC = 16'h0000,
    // Little-endian flat image. INIT[15:0] is the halfword at byte address 0.
    parameter [15359:0] INIT = 0
) (
    input  wire clk, rst, irq,
    output wire [14:0] mem_addr,
    output wire [15:0] mem_wdata,
    output wire [1:0] mem_wmask,
    output wire mem_we, mem_valid,
    input  wire mem_ready,
    input  wire [15:0] mem_rdata
`ifdef RISCC_TRACE
    ,
`include "riscc_trace_ports.vh"
`endif
);
    /* verilator lint_off UNUSED */
    wire unused_irq = irq;
    /* verilator lint_on UNUSED */
    localparam [15:0] A = 16'haaaa, B = 16'hcccc, C = 16'hf0f0, D = 16'hff00;
    localparam [15:0] MUX = (~C & A) | (C & B);
    localparam [15:0] XOR3 = A ^ B ^ C, MAJ = (A & B) | ((A | B) & C);
    genvar i;

    wire [15:0] addr, stage, rf;
    wire [17:0] q;
    wire [13:0] ir;
    wire [2:0] rd = ir[13:11];
    wire [2:0] state, next_state;
    wire [3:0] pos, next_pos;
    wire serial = state[2];
    wire hold_data, capture_rd, first, last, advance, run, decode;
    wire shift_addr, write_bit, use_ab, store_data;
    wire byte_op, jump, branch, writes_rd, result;

    // A fetch is followed by a control lookup. The EBR holds this word
    // through execution until a load replaces it with the requested data.
    wire reg_op, not_imm, store, prepass, special, sub, use_rf, logic_op;
    wire pass_sum, pass_carry, signed_imm, non_alu, displaced;
    wire [3:0] function_id;
    assign sub = q[16];
    assign reg_op = q[6];
    assign {store, not_imm} = q[13:12];
    assign use_rf = q[7];
    assign {pass_sum, pass_carry, signed_imm, logic_op, prepass, special} = q[5:0];

    // 00 capture, 01 load, 10 decode, 11 fetch. Serial passes in the
    // same order are transfer, execute, stage A and prepare.
    wire phase_hi, phase_lo;
    // Capture and transfer share the low state bits 00. During
    // transfer, next_state[1] stays low and CE holds the selection.
    TRELLIS_FF #(.CEMUX("CE"), .REGSET("SET")) hold(.CLK(clk), .LSR(next_state[1]),
        .CE(advance), .DI(next_state[0]), .M(), .Q(hold_data));
    TRELLIS_FF #(.CEMUX("INV")) dec(.CLK(clk), .LSR(rst), .CE(state[0]),
        .DI(capture_rd), .M(), .Q(decode));
    LUT4 #(.INIT(~A & ~B & C & D)) end_bit(pos[0], pos[1], pos[2], pos[3], last);
    LUT4 #(.INIT((~A | B) & C)) step_phase(serial, last, run, 1'b0, advance);
    LUT4 #(.INIT((~C & (A ^ B)) | (C & (~A | (B & ~D)))))
        serial_next(state[0], state[1], serial, q[14], next_state[2]);
    LUT4 #(.INIT((~A & ~B & ~C) | (C & ((A & ~B) | (~A & B & D)))))
        state_hi(state[0], state[1], serial, prepass, phase_hi);
    // On decode, selecting a source rather than rd also selects a prepass.
    LUT4 #(.INIT(A & ~B & (C | D))) field(state[1], state[0], serial, not_imm, use_ab);
    PFUMX hi(.BLUT(phase_hi), .ALUT(use_ab), .C0(decode), .Z(next_state[1]));
    LUT4 #(.INIT(C & ~(A & B & D))) low(state[0], state[1], serial, store, phase_lo);
    // op2 inverts the register-format opcode bit. In DECODE the control
    // word sets q[15], so this same LUT selects !reg_op.
    PFUMX lo(.BLUT(phase_lo), .ALUT(function_id[2]), .C0(decode), .Z(next_state[0]));
    generate
        for (i = 0; i < 3; i = i+1) begin : sequencer
            TRELLIS_FF #(.CEMUX("CE"), .REGSET(i == 2 ? "RESET" : "SET")) ff(
                .CLK(clk), .LSR(rst), .CE(advance), .DI(next_state[i]), .M(), .Q(state[i]));
        end
    endgenerate
    // A three-bit de Bruijn sequence visits every bit within a byte:
    // 0,1,2,5,3,7,6,4. Two counter bits are just wires. The bit selectors
    // undo the permutation in their input wiring, not in logic.
    LUT4 #(.INIT(16'h2d00)) feedback(pos[0], pos[1], pos[2], serial, next_pos[0]);
    assign next_pos[2:1] = pos[1:0];
    LUT4 #(.INIT((~A & ~B & C) ^ D)) half(pos[0], pos[1], pos[2], pos[3], next_pos[3]);
    generate
        for (i = 0; i < 4; i = i+1) begin : counter
            TRELLIS_FF #(.CEMUX("CE")) ff(.CLK(clk), .LSR(rst), .CE(run),
                .DI(next_pos[i]), .M(), .Q(pos[i]));
        end
    endgenerate
    // A stalled store must keep the last bit, not restart at bit zero.
    TRELLIS_FF #(.CEMUX("CE"), .LSRMUX("INV"), .REGSET("SET")) begin_bit(.CLK(clk), .LSR(serial),
        .CE(run), .DI(last), .M(), .Q(first));

    // The source index is consumed on DECODE. From then on the same
    // three FFs hold the controls on those pins of the decoder word.
    wire direct_or_store, r0;
    assign {non_alu, direct_or_store, byte_op} = ir[10:8];
    wire use_calc = q[17];
    LUT4 #(.INIT(~(A | B | C))) dest0(rd[0], rd[1], rd[2], 1'b0, r0);
    // Of the defined branch selectors (0..4 and 7), only the call has
    // both outer bits set. Memory operations reach EXEC with a saved PC.
    LUT4 #(.INIT(A & ~B & ~(C & D))) br(direct_or_store, displaced, rd[0], rd[2], branch);
    // The jump LUT also supplies opcode bit 0 during CAPTURE. Derive the
    // write enable separately so the EBR isn't on its half-cycle path.
    LUT4 #(.INIT((A & ~B & ~C) | (C & D))) jmp(non_alu, branch, capture_rd, q[4], jump);
    LUT4 #(.INIT(~A | ~(B | C | D))) we_alu(non_alu, branch, r0, displaced, writes_rd);
    LUT4 #(.INIT(A & ~B & (~C | D))) wb(serial, state[1], state[0], writes_rd, write_bit);

    // Rows 0..959 are local. For an external read port A writes a private
    // scratch row in write-through mode. Thus its output is the response
    // for BOTH address spaces, with no 16-bit return mux or bus register.
    wire high, top_page, external, ext_read;
    LUT4 #(.INIT(A | B | C | D)) page(addr[15], addr[14], addr[13], addr[12], high);
    LUT4 #(.INIT(A & B & C & D)) reserved(addr[10], addr[9], addr[8], addr[7], top_page);
    LUT4 #(.INIT(A | B | C)) outside(high, addr[11], top_page, 1'b0, external);
    // Sample the store decision on entry to transfer and hold it through stalls.
    TRELLIS_FF #(.CEMUX("CE")) writing(
        .CLK(clk), .LSR(next_state[1]), .CE(advance), .DI(store), .M(), .Q(store_data));
    LUT4 #(.INIT(A & B & C & ~D)) write_bus(store_data, last, external, rst, mem_we);
    LUT4 #(.INIT(~A & B & C & ~D)) from_bus(serial, state[0], external, rst, ext_read);
    PFUMX valid(.BLUT(ext_read), .ALUT(mem_we), .C0(serial), .Z(mem_valid));
    LUT4 #(.INIT(~A | B)) accept(mem_valid, mem_ready, 1'b0, 1'b0, run);
    // Loads clear both parity bits: q[17] disables ALU writeback and
    // q[8] restores both byte enables for the destination register.
    LUT4 #(.INIT(~A | ~B | C)) lane0(q[8], addr[0], state[1], 1'b0, mem_wmask[0]);
    LUT4 #(.INIT(~A | B | C)) lane1(q[8], addr[0], state[1], 1'b0, mem_wmask[1]);
    assign mem_addr = addr[15:1];
    assign mem_wdata = stage_d;

    // During PREP the effective address displaces the PC. Shift only the
    // 15 significant PC bits into stage; the penultimate write then has
    // all of them in place, leaving the last clock free to read store data.
    wire pc_access, b_ce, b_we;
    TRELLIS_FF #(.CEMUX("CE")) displaced_ff(.CLK(clk), .LSR(1'b0), .CE(decode),
        .DI(prepass), .M(), .Q(displaced));
    LUT4 #(.INIT(A & B & C & ~D)) spill(serial, state[0], displaced, last, pc_access);
    // Saved-PC passes start on a phase boundary and retain the port enable.
    // Bus requests inhibit B through chip select, independently of ready.
    TRELLIS_FF #(.CLKMUX("INV"), .CEMUX("INV"), .LSRMUX("INV"), .REGSET("SET")) schedule(
        .CLK(clk), .LSR(serial), .CE(pc_access), .DI(last), .M(), .Q(b_ce));
    TRELLIS_FF #(.CLKMUX("INV"), .LSRMODE("PRLD")) strobe(.CLK(clk), .LSR(pc_access),
        .CE(1'b1), .DI(write_bit), .M(state[1]), .Q(b_we));

    // The top 64 words contain 32 control words, eight registers at
    // 11111_rrr_11, their PC aliases at 11111_rrr_10 and bus scratch rows.
    wire [9:0] a, b;
    wire private_page;
    TRELLIS_FF #(.CEMUX("INV"), .LSRMUX("INV")) latch_rd(.CLK(clk),
        .LSR(state[1]), .CE(serial), .DI(state[0]), .M(), .Q(capture_rd));
    LUT4 #(.INIT((~A & ~(B & D)) | (A & (B | C)))) redirect(state[0], serial, external, store_data, private_page);
    // Bank selects settle between the address shift and the RAM clock.
    generate for (i=6;i<10;i=i+1) begin : bank
        TRELLIS_FF #(.CLKMUX("INV"), .REGSET("SET")) ff(.CLK(clk), .LSR(private_page),
            .CE(1'b1), .DI(addr[i+1]), .M(), .Q(a[i]));
    end endgenerate
    assign b[9:5] = a[9:5];
    assign b[1:0] = a[1:0];
    LUT4 #(.INIT((A & ~B) | (B & (~C | D)))) slot5(addr[6], private_page, capture_rd, mem_valid, a[5]);
    LUT4 #(.INIT((A & B) | (~B & C & D))) slot4(addr[5], state[0], q[16], q[15], a[4]);
    LUT4 #(.INIT(MUX | ~D)) plane(q[16], q[3], a[4], capture_rd, function_id[3]);
    LUT4 #(.INIT(MUX ^ C)) op2(q[11], q[6], q[15], 1'b0, function_id[2]);
    LUT4 #(.INIT(MUX | ~D)) op1(q[10], q[5], q[15], capture_rd, function_id[1]);
    wire subop;
    LUT4 #(.INIT(MUX)) op0(q[0], q[9], q[16], 1'b0, subop);
    PFUMX dir(.BLUT(subop), .ALUT(jump), .C0(a[4]), .Z(function_id[0]));
    // Force 11 for the register bank, but never for a scratch write.
    LUT4 #(.INIT((A & ~C) | (C & B & ~D))) slot0(addr[1], function_id[3], private_page, pc_access, a[0]);
    LUT4 #(.INIT((A & ~C) | (C & B & ~D))) slot1(addr[2], function_id[1], private_page, mem_valid, a[1]);
    LUT4 #(.INIT(MUX)) slot2(addr[3], function_id[2], private_page, 1'b0, a[2]);
    L6MUX21 slot3(function_id[0], b[3], state[0], a[3]);

    // Port B reads one source word before each pass. On its last edge
    // the same port writes the completed result or the store payload.
    generate
        for (i=0;i<3;i=i+1) begin : regs
            wire src, dest;
            LUT4 #(.INIT(MUX)) ab(ir[i], ir[8+i], decode, 1'b0, src);
            LUT4 #(.INIT(MUX)) wd(addr[3+i], rd[i], private_page, 1'b0, dest);
            PFUMX pick(.BLUT(dest), .ALUT(src), .C0(use_ab), .Z(b[2+i]));
        end
    endgenerate
    riscc_nano_ecp5_ram_ebr #(.INIT(INIT)) storage(
        .clk(clk), .rst(rst), .run(run), .serial(serial), .decode(decode),
        .bus_access(mem_valid), .bus(mem_rdata), .a(a), .q(q),
        .b(b), .ce(b_ce), .we(b_we), .mask(mem_wmask), .din(stage_d), .rf(rf));

    // The immediate path taps the low byte before the lane mux, keeping
    // the upper EBR outputs out of the ALU and branch paths.
    wire lane, data_bit, rf_bit, load_data, high_byte;
    generate
        for (i=0;i<8;i=i+1) begin : immediate
            TRELLIS_FF #(.CEMUX("INV")) ff(.CLK(clk), .LSR(1'b0),
                .CE(hold_data), .DI(q[i]), .M(), .Q(ir[i]));
        end
        for (i=8;i<11;i=i+1) begin : source
            // Read the full address register even for byte stores. Bit 8
            // takes the byte control only after the register read pass.
            TRELLIS_FF #(.CEMUX("INV"), .REGSET(i == 9 ? "SET" : "RESET")) ff(
                .CLK(clk), .LSR(i == 8 ? use_ab : rst), .CE(i == 8 ? write_bit : serial),
                .DI(q[i+1]), .M(), .Q(ir[i]));
        end
        for (i=11;i<14;i=i+1) begin : destination
            TRELLIS_FF #(.CEMUX("CE")) ff(.CLK(clk), .LSR(1'b0),
                .CE(capture_rd), .DI(q[i+1]), .M(), .Q(ir[i]));
        end
    endgenerate
    // A byte load holds the lane requested in WAIT_DATA; a word follows
    // the bit counter. The same zero mask cuts off byte loads at bit 8
    // and, delayed one bit for a halfword address, direct calls at bit 9.
    TRELLIS_FF #(.LSRMODE("PRLD"), .CEMUX("INV"), .LSRMUX("INV")) load_lane(.CLK(clk),
        .LSR(byte_op), .CE(serial), .DI(mem_wmask[1]), .M(next_pos[3]), .Q(lane));
    TRELLIS_FF #(.LSRMODE("PRLD"), .CEMUX("CE")) pick_byte(.CLK(clk),
        .LSR(direct_or_store), .CE(byte_op), .DI(next_pos[3]), .M(pos[3]), .Q(high_byte));
    riscc_nano_ecp5_ram_select data_stream(
        .word({q[16:9], ir[7:0]}), .pos({lane,pos[2:0]}), .zero(high_byte),
        .bit_out(load_data), .low(data_bit));

    riscc_nano_ecp5_ram_select register_stream(
        .word(rf), .pos(pos), .zero(1'b0), .bit_out(rf_bit), .low());

    // LUI cancels the low byte with XOR and repeats it in the upper byte.
    wire x, y, literal, target, carry, carry_d, sum, cout;
    LUT4 #(.INIT((A & ~B) | (B & C & D))) imm(data_bit, pos[3], signed_imm, ir[7], literal);
    // ALUT keeps its own route to the PC alongside the mux output.
    PFUMX operand(.BLUT(literal), .ALUT(target), .C0(reg_op), .Z(x));
    LUT4 #(.INIT((B & (A ^ C)) | (~B & C & D))) rhs(rf_bit, use_rf, sub, data_bit, y);
    LUT4 #(.INIT(XOR3)) alu_s(x, y, carry, 1'b0, sum);
    LUT4 #(.INIT(MAJ)) alu_c(x, y, carry, 1'b0, cout);
    LUT4 #(.INIT((A & B & ~C) | (~A & D))) seed(state[0], cout, logic_op, sub, carry_d);
    TRELLIS_FF #(.LSRMUX("INV")) alu_ff(.CLK(clk), .LSR(serial), .CE(1'b1),
        .DI(carry_d), .M(), .Q(carry));

    wire zero, negative, condition, displacement, step, pc_carry, pc_sum, pc_cout;
    wire pc_in, addr_in, stage_in, store_bit, shifted_in;

    LUT4 #(.INIT(MUX ^ D)) test_flag(zero, negative, rd[1], rd[0], condition);
    LUT4 #(.INIT(MUX & D)) offset(data_bit, ir[0], pos[3], branch, displacement);
    LUT4 #(.INIT(A | (B & (C | D)))) pc_step(first, displacement, rd[2], condition, step);
    // An aligned PC starts with zero. The first EXEC edge fetches the
    // rest of the saved PC in time for bit one.
    wire pc_bit;
    LUT4 #(.INIT(MUX & ~D)) pc_source(addr[0], rf_bit, displaced, first, pc_bit);
    LUT4 #(.INIT(XOR3)) pc_s(pc_bit, step, pc_carry, 1'b0, pc_sum);
    LUT4 #(.INIT(MAJ)) pc_c(pc_bit, step, pc_carry, 1'b0, pc_cout);
    TRELLIS_FF #(.REGSET("SET"), .CEMUX("CE")) pc_ff(.CLK(clk), .LSR(state[1]),
        .CE(shift_addr), .DI(pc_cout), .M(), .Q(pc_carry));
    LUT4 #(.INIT((A & B) | (~A & C & ~D))) jump_to(reg_op, stage[0], data_bit, first, target);
    LUT4 #(.INIT((A & (~C | D)) | (B & C & ~D))) pc_src(pc_sum, target, jump, displaced, pc_in);
    PFUMX address(.BLUT(pc_in), .ALUT(sum), .C0(state[1]), .Z(addr_in));

    // READ_A and stores share the register stream. Loads retain the
    // accumulator selection from WAIT_DATA; stores override it.
    wire accumulating;
    TRELLIS_FF #(.CLKMUX("INV"), .CEMUX("CE")) select_rf(.CLK(clk), .LSR(store_data),
        .CE(hold_data), .DI(state[0]), .M(), .Q(accumulating));
    LUT4 #(.INIT((A & ~(C & D)) | (B & C & D))) stream(rf_bit, stage[8], byte_op, pos[3], store_bit);
    LUT4 #(.INIT(MUX)) accumulate(result, addr[1], state[1], 1'b0, shifted_in);
    PFUMX stage_src(.BLUT(store_bit), .ALUT(shifted_in), .C0(accumulating), .Z(stage_in));
    TRELLIS_FF #(.CLKMUX("INV"), .LSRMUX("INV")) advance_addr(.CLK(clk), .LSR(serial),
        .CE(1'b1), .DI(state[0]), .M(), .Q(shift_addr));
    wire [15:0] addr_d = {addr_in, addr[15:1]};
    wire [15:0] stage_d = {stage_in, stage[15:1]};
    generate
        for (i = 0; i < 16; i = i+1) begin : chains
            localparam RESET = RESET_PC[i] ? "SET" : "RESET";
            TRELLIS_FF #(.CEMUX("CE"), .REGSET(RESET)) a_ff(.CLK(clk), .LSR(rst),
                .CE(shift_addr), .DI(addr_d[i]), .M(), .Q(addr[i]));
            TRELLIS_FF #(.CEMUX("CE")) s(.CLK(clk), .LSR(1'b0),
                .CE(run), .DI(stage_d[i]), .M(), .Q(stage[i]));
        end
    endgenerate

    wire alu_bit, other_bit, shifted, calc, load_bit, link_or_load;
    wire flags_we, zero_d;
    LUT4 #(.INIT((A & B) | (C & D))) arithmetic(sum, pass_sum, cout, pass_carry, alu_bit);
    LUT4 #(.INIT((A & B & C) | (~A & D))) shift_fill(last, ir[3], stage[0], stage[1], shifted);
    LUT4 #(.INIT((~A & B) | (A & C & ~D))) shift_slt(prepass, shifted, first, carry, other_bit);
    PFUMX calc_mux(.BLUT(alu_bit), .ALUT(other_bit), .C0(special), .Z(calc));
    // The low byte isn't latched until the first transfer edge.
    LUT4 #(.INIT((A & B & ~C) | (D & (~B | C)))) bypass(q[0], first, lane, load_data, load_bit);
    PFUMX bypass_mux(.BLUT(load_bit), .ALUT(pc_sum), .C0(writes_rd), .Z(link_or_load));
    L6MUX21 result_mux(link_or_load, calc, use_calc, result);
    // A non-writing phase clears this enable before every instruction.
    // Stores and control transfers cannot change r0, even on a link.
    TRELLIS_FF #(.CLKMUX("INV"), .CEMUX("INV"), .LSRMUX("INV")) flags(
        .CLK(clk), .LSR(write_bit), .CE(direct_or_store), .DI(r0), .M(), .Q(flags_we));
    LUT4 #(.INIT((A | B) & ~C)) zero_test(first, zero, result, 1'b0, zero_d);
    TRELLIS_FF #(.CEMUX("CE"), .REGSET("SET")) z(.CLK(clk), .LSR(rst),
        .CE(flags_we), .DI(zero_d), .M(), .Q(zero));
    TRELLIS_FF #(.CEMUX("CE")) n(.CLK(clk), .LSR(rst),
        .CE(flags_we), .DI(result), .M(), .Q(negative));

`ifdef RISCC_TRACE
    localparam integer RISCC_TRACE_W = 16;
    wire tr_commit_i = shift_addr & !state[1] & last;
    wire [14:0] tr_pc_i = addr[15:1];
    reg [15:0] tr_ir_i;
    always @(posedge clk) if (capture_rd) tr_ir_i <= {q[16:9], q[7:0]};
    wire tr_ie_i = 1'b0;
    wire tr_rf_we_i = write_bit && !store_data && last;
    wire tr_rf_bank_i = 1'b0;
    wire [2:0] tr_rf_reg_i = rd;
    wire [3:0] tr_rf_lsb_i = 0;
    wire [15:0] tr_rf_data_i = stage_d;
`include "riscc_trace_state.vh"
`endif
endmodule

module riscc_nano_ecp5_ram_select(
    input wire [15:0] word, input wire [3:0] pos, input wire zero,
    output wire bit_out, low
);
    localparam [15:0] MUX = 16'hcaca;
    genvar i;
    wire [15:0] bits;
    generate for (i=0;i<2;i=i+1) begin : permute
        wire [7:0] v = word[8*i +: 8];
        assign bits[8*i +: 8] = {v[5],v[6],v[3],v[7],v[4],v[2],v[1],v[0]};
    end endgenerate
    wire [7:0] pairs;
    wire [3:0] quads;
    wire [1:0] octets;
    generate
        for (i = 0; i < 8; i = i+1) begin : pair
            // Use the fourth LUT input for zero extension on byte loads.
            LUT4 #(.INIT(MUX & 16'h00ff)) sel(bits[2*i], bits[2*i+1], pos[0], zero, pairs[i]);
        end
        for (i = 0; i < 4; i = i+1) begin : quad
            PFUMX sel(.BLUT(pairs[2*i]), .ALUT(pairs[2*i+1]), .C0(pos[1]), .Z(quads[i]));
        end
        for (i = 0; i < 2; i = i+1) begin : octet
            L6MUX21 sel(quads[2*i], quads[2*i+1], pos[2], octets[i]);
        end
    endgenerate
    assign low = octets[0];
    L6MUX21 select_bit(octets[0], octets[1], pos[3], bit_out);
endmodule

module riscc_nano_ecp5_ram_ebr #(
    parameter [15359:0] INIT = 0
) (
    input wire clk, run, serial, decode, bus_access, rst, ce, we,
    input wire [9:0] a, b,
    input wire [1:0] mask,
    input wire [15:0] bus, din,
    output wire [17:0] q,
    output wire [15:0] rf
);
    // Evaluated at elaboration only. The table occupies two INITVALs.
    function [17:0] control;
        input [4:0] row_id;
        reg [4:0] op;
        reg [3:0] f;
        reg [2:0] fn;
        reg r, i, mem, st, byte_op, sltu, shift, call_plane, indirect, logic_op, lui;
        begin
            op = {row_id[4], row_id[0], row_id[2:1], row_id[3]};
            f = {~op[2],op[1:0],op[3]};
            r = op[4];
            i = !r && op[3];
            mem = (!i && !r) || (r && f[3:2] == 2'b10);
            st = mem && (r ? f[0] : op[0]);
            byte_op = r && mem && f[1];
            sltu = r && f == 3;
            shift = r && f[3:2] == 2'b11;
            call_plane = i && &op[2:0];
            indirect = r && &f;
            fn = r ? f[2:0] : op[2:0];
            logic_op = (r || i) && fn[2];
            lui = i && fn == 1;
            control = {!(mem || call_plane || indirect), (r && f[3:2] == 0 && f[0]) || lui,
                1'b1, mem && !st, st, !i, call_plane || indirect || mem, call_plane || st, byte_op,
                byte_op, !(byte_op || (i && fn < 2)), r, !logic_op || |fn[1:0],
                logic_op && !fn[1], (!i && !r) || (i && fn == 2), logic_op || lui,
                mem || sltu, sltu || shift};
        end
    endfunction
`ifdef SYNTHESIS
    localparam [16383:0] IMAGE = {1024'b0, INIT};
    function [319:0] block_init;
        input integer n;
        integer i;
        reg [15:0] w;
        begin
            for (i = 0; i < 16; i = i+1) begin
                w = IMAGE[256*n + 16*i +: 16];
                block_init[20*i +: 20] = (n == 60 || n == 61) ?
                    {2'b0,control({n[0],i[3:0]})} : {3'b0, w[15:8], 1'b0, w[7:0]};
            end
        end
    endfunction
    DP16KD #(
        .DATA_WIDTH_A(18), .DATA_WIDTH_B(18), .REGMODE_A("NOREG"), .REGMODE_B("NOREG"),
        .WRITEMODE_A("WRITETHROUGH"),
        .INITVAL_00(block_init(0)),  .INITVAL_01(block_init(1)),
        .INITVAL_02(block_init(2)),  .INITVAL_03(block_init(3)),
        .INITVAL_04(block_init(4)),  .INITVAL_05(block_init(5)),
        .INITVAL_06(block_init(6)),  .INITVAL_07(block_init(7)),
        .INITVAL_08(block_init(8)),  .INITVAL_09(block_init(9)),
        .INITVAL_0A(block_init(10)), .INITVAL_0B(block_init(11)),
        .INITVAL_0C(block_init(12)), .INITVAL_0D(block_init(13)),
        .INITVAL_0E(block_init(14)), .INITVAL_0F(block_init(15)),
        .INITVAL_10(block_init(16)), .INITVAL_11(block_init(17)),
        .INITVAL_12(block_init(18)), .INITVAL_13(block_init(19)),
        .INITVAL_14(block_init(20)), .INITVAL_15(block_init(21)),
        .INITVAL_16(block_init(22)), .INITVAL_17(block_init(23)),
        .INITVAL_18(block_init(24)), .INITVAL_19(block_init(25)),
        .INITVAL_1A(block_init(26)), .INITVAL_1B(block_init(27)),
        .INITVAL_1C(block_init(28)), .INITVAL_1D(block_init(29)),
        .INITVAL_1E(block_init(30)), .INITVAL_1F(block_init(31)),
        .INITVAL_20(block_init(32)), .INITVAL_21(block_init(33)),
        .INITVAL_22(block_init(34)), .INITVAL_23(block_init(35)),
        .INITVAL_24(block_init(36)), .INITVAL_25(block_init(37)),
        .INITVAL_26(block_init(38)), .INITVAL_27(block_init(39)),
        .INITVAL_28(block_init(40)), .INITVAL_29(block_init(41)),
        .INITVAL_2A(block_init(42)), .INITVAL_2B(block_init(43)),
        .INITVAL_2C(block_init(44)), .INITVAL_2D(block_init(45)),
        .INITVAL_2E(block_init(46)), .INITVAL_2F(block_init(47)),
        .INITVAL_30(block_init(48)), .INITVAL_31(block_init(49)),
        .INITVAL_32(block_init(50)), .INITVAL_33(block_init(51)),
        .INITVAL_34(block_init(52)), .INITVAL_35(block_init(53)),
        .INITVAL_36(block_init(54)), .INITVAL_37(block_init(55)),
        .INITVAL_38(block_init(56)), .INITVAL_39(block_init(57)),
        .INITVAL_3A(block_init(58)), .INITVAL_3B(block_init(59)),
        .INITVAL_3C(block_init(60)), .INITVAL_3D(block_init(61)),
        .INITVAL_3E(block_init(62)), .INITVAL_3F(block_init(63))
    ) ram (
        .CLKA(clk), .CEA(run), .OCEA(1'b1), .WEA(bus_access), .RSTA(1'b0),
        .CSA2(1'b0), .CSA1(decode), .CSA0(serial),
        .ADA13(a[9]), .ADA12(a[8]), .ADA11(a[7]), .ADA10(a[6]),
        .ADA9(a[5]), .ADA8(a[4]), .ADA7(a[3]), .ADA6(a[2]),
        .ADA5(a[1]), .ADA4(a[0]), .ADA3(1'b0), .ADA2(1'b0),
        .ADA1(1'b1), .ADA0(1'b1),
        .DIA17(1'b0), .DIA16(bus[15]), .DIA15(bus[14]), .DIA14(bus[13]),
        .DIA13(bus[12]), .DIA12(bus[11]), .DIA11(bus[10]), .DIA10(bus[9]),
        .DIA9(bus[8]), .DIA8(1'b0), .DIA7(bus[7]), .DIA6(bus[6]),
        .DIA5(bus[5]), .DIA4(bus[4]), .DIA3(bus[3]), .DIA2(bus[2]),
        .DIA1(bus[1]), .DIA0(bus[0]),
        .DOA17(q[17]), .DOA16(q[16]), .DOA15(q[15]), .DOA14(q[14]),
        .DOA13(q[13]), .DOA12(q[12]), .DOA11(q[11]), .DOA10(q[10]),
        .DOA9(q[9]), .DOA8(q[8]), .DOA7(q[7]), .DOA6(q[6]),
        .DOA5(q[5]), .DOA4(q[4]), .DOA3(q[3]), .DOA2(q[2]),
        .DOA1(q[1]), .DOA0(q[0]),
        .CLKB(clk), .CEB(ce), .OCEB(1'b1), .WEB(we), .RSTB(1'b0),
        .CSB2(rst), .CSB1(1'b0), .CSB0(bus_access),
        .ADB13(b[9]), .ADB12(b[8]), .ADB11(b[7]), .ADB10(b[6]),
        .ADB9(b[5]), .ADB8(b[4]), .ADB7(b[3]), .ADB6(b[2]),
        .ADB5(b[1]), .ADB4(b[0]), .ADB3(1'b0), .ADB2(1'b0),
        .ADB1(mask[1]), .ADB0(mask[0]),
        .DIB17(1'b0), .DIB16(din[15]), .DIB15(din[14]), .DIB14(din[13]),
        .DIB13(din[12]), .DIB12(din[11]), .DIB11(din[10]), .DIB10(din[9]),
        .DIB9(din[8]), .DIB8(1'b0), .DIB7(din[7]), .DIB6(din[6]),
        .DIB5(din[5]), .DIB4(din[4]), .DIB3(din[3]), .DIB2(din[2]),
        .DIB1(din[1]), .DIB0(din[0]),
        .DOB16(rf[15]), .DOB15(rf[14]), .DOB14(rf[13]), .DOB13(rf[12]),
        .DOB12(rf[11]), .DOB11(rf[10]), .DOB10(rf[9]), .DOB9(rf[8]),
        .DOB7(rf[7]), .DOB6(rf[6]), .DOB5(rf[5]), .DOB4(rf[4]),
        .DOB3(rf[3]), .DOB2(rf[2]), .DOB1(rf[1]), .DOB0(rf[0])
    );
`else
    wire read_en = run && !serial && !decode;
    wire access_b = ce && !rst && !bus_access;
    reg [17:0] ram [0:1023];
    reg [17:0] qa, qb;
    integer row;
    function [17:0] lanes;
        input [15:0] word;
        lanes = {1'b0,word[15:8],1'b0,word[7:0]};
    endfunction
`ifdef RISCC_TB_NANO_RAM
    import "DPI-C" function int nano_init(input int index);
    import "DPI-C" function void nano_store(input int index, input int value);
`endif
    initial begin
        for (row = 0; row < 960; row = row+1)
`ifdef RISCC_TB_NANO_RAM
            ram[row] = lanes(16'(nano_init(row)));
`else
            ram[row] = lanes(INIT[16*row +: 16]);
`endif
        for (row = 960; row < 992; row = row+1) ram[row] = control(row[4:0]);
        for (row = 992; row < 1024; row = row+1) ram[row] = 0;
    end
    wire [15:0] merged = {mask[1] ? din[15:8] : ram[b][16:9],
                          mask[0] ? din[7:0] : ram[b][7:0]};
    always @(posedge clk) begin
        if (read_en && access_b && a == b && (bus_access || we)) $fatal(1,"EBR collision");
        if (read_en && bus_access) begin
            if (a < 992 || a[1]) $fatal(1,"bad scratch address");
            ram[a] <= lanes(bus);
            qa <= lanes(bus);
        end else if (read_en) qa <= ram[a];
        if (access_b && we) begin
            if (b >= 960 && (b < 992 || !b[1])) $fatal(1,"write to control or scratch");
            ram[b] <= lanes(merged);
`ifdef RISCC_TB_NANO_RAM
            if (b < 960) nano_store(int'(b), int'(merged));
`endif
        end else if (access_b) qb <= ram[b];
    end
    assign q = qa;
    assign rf = {qb[16:9],qb[7:0]};
`endif
endmodule

`default_nettype wire
