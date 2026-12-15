// riscc_nano_ecp5.v : RC16 Nano with a combined ECP5 control store and RF.
`default_nettype none

module riscc_nano_ecp5 #(
    parameter [15:0] RESET_PC = 16'h0000
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        irq,
    output wire [14:0] mem_addr,
    output wire        mem_oe_n,
    output wire        mem_we,
    output wire [1:0]  mem_wmask,
    output wire [15:0] mem_wdata,
    input  wire [15:0] mem_rdata
`ifdef RISCC_TRACE
    ,
`include "riscc_trace_ports.vh"
`endif
);
    /* verilator lint_off UNUSED */
    wire unused_irq = irq;
    /* verilator lint_on UNUSED */

    // LUT input truth tables, least significant address bit first.
    localparam [15:0] A = 16'haaaa, B = 16'hcccc, C = 16'hf0f0, D = 16'hff00;
    localparam [15:0] MUX = (A & ~C) | (B & C);
    localparam [15:0] XOR3 = A ^ B ^ C, MAJ = (A & B) | ((A | B) & C);

    // The SRAM holds the instruction until a load replaces it. Only rd and
    // the decoded controls have to survive that read in the synthesized core.
    wire [15:0] ir = mem_rdata;
    wire [2:0] rd;
    // Physical RF row order: half, Gray-coded pair within the byte, odd.
    wire [3:0] bit_q;
    wire last, page_window;
    wire [15:0] pc, addr, stage;
    wire rf_q, rf_we, result;
    wire [17:0] control;
    wire reg_op, use_calc, store, byte_op, prepass, branch, jump, lui, signed_imm;
    wire use_rf, sub, logic_op, pass_sum, pass_carry, special, byte_store, write_rd, load;
    assign {reg_op, use_calc, store, byte_op, prepass, branch, jump, lui, signed_imm,
            use_rf, sub, logic_op, pass_sum, pass_carry, special, byte_store, write_rd, load} = control;

    // State[2] is the SRAM read qualifier. State[1:0] selects the phase:
    //              00         01         10        11
    // nonserial    CAPTURE    WAIT_DATA  DECODE    FETCH (reset)
    // serial       XFER       EXEC       READ_A    PREP
    wire [2:0] state, next_state;
    wire serial = state[2];
    wire execute, decode, alu_active, first, end_pair, advance;
    assign mem_oe_n = serial;
    LUT4 #(.INIT(A & ~B & C)) exec_phase(state[0], state[1], serial, 1'b0, execute);
    LUT4 #(.INIT(~A & B & ~C)) decode_phase(state[0], state[1], serial, 1'b0, decode);
    LUT4 #(.INIT(A & B)) shift_addr(serial, state[0], 1'b0, 1'b0, alu_active);
    LUT4 #(.INIT(~A | B)) boundary(serial, last, 1'b0, 1'b0, advance);

    // During DECODE the EBR still holds the old control word. Reuse two
    // ALUT outputs from the RF address logic: select_shared is !immediate
    // (state[0] and end_pair are zero), and A[8] is !register. This gives
    // READ_A (110), PREP (111) or EXEC (101) without extra decode LUTs.
    wire phase_hi, phase_lo, select_rd, select_shared;
    wire [9:0] port_a, port_b;
    LUT4 #(.INIT((~C & (A ^ B)) | (C & (~A | (B & ~D)))))
        serial_next(state[0], state[1], serial, load, next_state[2]);
    LUT4 #(.INIT((~A & ~B & ~C) | (C & ((A & ~B) | (~A & B & D)))))
        to_fetch_or_prep(state[0], state[1], serial, prepass, phase_hi);
    PFUMX start_hi(.BLUT(phase_hi), .ALUT(select_shared), .C0(decode), .Z(next_state[1]));
    LUT4 #(.INIT(C & ~(A & B & D)))
        except_store(state[0], state[1], serial, store, phase_lo);
    PFUMX start_lo(.BLUT(phase_lo), .ALUT(port_a[8]), .C0(decode), .Z(next_state[0]));
    genvar i;
    generate
        for (i = 0; i < 3; i = i+1) begin : sequencer
            TRELLIS_FF #(.CEMUX("CE"), .REGSET(i == 2 ? "RESET" : "SET")) ff(
                .CLK(clk), .LSR(rst), .CE(advance), .DI(next_state[i]), .M(), .Q(state[i]));
        end
    endgenerate

    // Port B's output register puts RF requests two clocks ahead of the
    // datapath. CAPTURE and DECODE request bits 0 and 1. Once streaming,
    // each RF row returns its parity and Gray pair with the data. A
    // two-bit step keeps parity and advances pairs 00 -> 01 -> 11 -> 10.
    // At a boundary request bit 1 if entering a serial phase, else bit 0
    // (including PREP -> WAIT_DATA, which adds a cycle before load XFER).
    LUT4 #(.INIT(MUX)) idx0(bit_q[0], next_state[2], advance, 1'b0, port_b[0]);
    LUT4 #(.INIT(A & ~B)) next_pair(serial, bit_q[2], 1'b0, 1'b0, port_b[1]);
    assign port_b[2] = bit_q[1];

    generate
        for (i = 0; i < 3; i = i+1) begin : destination
            TRELLIS_FF #(.CEMUX("CE")) ff(.CLK(clk), .LSR(1'b0), .CE(decode),
                .DI(ir[11+i]), .M(), .Q(rd[i]));
        end
    endgenerate

    // Port A: look up the opcode in CAPTURE, clock the EBR output register
    // in DECODE, then use the same address pins for RF writes. The high bit
    // physically separates all writes from the 512 control words. Compact
    // LD/ST uses bit 0 as its opcode; on the immediate plane replace f[3]
    // with the R6/R7 test (condition 110 is reserved in Nano).
    wire func_hi;
    assign port_a[9] = serial;
    // A[8] selects the plane in CAPTURE, feeds the sequencer in DECODE
    // (the read is discarded), and is always zero for RF writes.
    LUT4 #(.INIT(~D & ((~C & A) | (C & ~(A & B)))))
        plane_hi(ir[15], ir[14], decode, serial, port_a[8]);
    LUT4 #(.INIT(MUX & ~D)) plane_lo(ir[0], ir[14], ir[15], serial, port_a[7]);
    LUT4 #(.INIT((A & B) | (~B & C & D)))
        call_page(ir[6], ir[14], ir[13], ir[12], func_hi);
    // Only XFER and EXEC write the RF. Suppress the half bit in READ_A
    // so the same signal can control byte replication in the staging chain.
    LUT4 #(.INIT((~C & A) | (C & B & ~D)))
        index_hi(func_hi, bit_q[3], serial, state[1], port_a[3]);

    // Tap the ALUT before the slice mux: port A needs aaa for the lookup
    // and rd in XFER/EXEC. Port B can use that same signal for ra and for
    // store data (switch two clocks before XFER). Otherwise take the BLUT:
    // rd for immediates, rb from the last pair of READ_A through PREP/EXEC.
    LUT4 #(.INIT((A & ~B) | (C & D)))
        dest_select(serial, state[1], state[0], end_pair, select_rd);
    LUT4 #(.INIT(~A | (B & ~(C ^ D))))
        src_select(ir[15], ir[14], state[0], end_pair, select_shared);
    generate
        for (i = 0; i < 3; i = i+1) begin : register_index
            wire alt;
            LUT4 #(.INIT(MUX)) index_lo(ir[3+i], bit_q[i], serial, 1'b0, port_a[i]);
            LUT4 #(.INIT(MUX)) ra_rd(ir[8+i], rd[i], select_rd, 1'b0, port_a[4+i]);
            LUT4 #(.INIT(MUX)) rd_rb(ir[11+i], ir[i], ir[14], 1'b0, alt);
            PFUMX read_mux(.BLUT(alt), .ALUT(port_a[4+i]), .C0(select_shared), .Z(port_b[4+i]));
        end
    endgenerate
    // On reset read an unused, zero-filled bank. This flushes the pair
    // feedback without colliding with an in-flight write to the same GPR.
    assign port_b[9:7] = {2'b10, rst};
    // The row tag drives B[3] directly: advancing by two toggles the
    // half on the final pair of each byte, including the wrap to bit 0.
    riscc_nano_ecp5_ebr regs(.clk(clk), .rst(rst), .decode(decode), .a(port_a), .b(port_b),
        .we(rf_we), .data(result), .control(control), .rf_q(rf_q),
        .tags({bit_q[0], first, bit_q[3], page_window, end_pair, last, port_b[3], bit_q[2:1]}));

    // Eight LUTs and the dedicated cascade select a bit without a fabric
    // mux tree. Repeat the low byte for LUI and for bit 8 of JALZ.
    wire [7:0] pairs;
    wire [3:0] quads;
    wire [1:0] octets;
    // The low write mask doubles as the low-octet select. Byte operations
    // use the addressed lane, word loads stream both halves, and word
    // stores enable both lanes.
    wire data_bit;
    LUT4 #(.INIT((A & ~B) | (~A & ~(C & D))))
        low_mask(byte_op, addr[0], load, bit_q[3], mem_wmask[0]);
    LUT4 #(.INIT(~A | B)) high_mask(byte_op, addr[0], 1'b0, 1'b0, mem_wmask[1]);
    generate
        for (i = 0; i < 8; i = i+1) begin : pair
            LUT4 #(.INIT(MUX)) m(ir[2*i], ir[2*i+1], bit_q[0], 1'b0, pairs[i]);
        end
        for (i = 0; i < 4; i = i+1) begin : quad
            // Gray order reverses the pair select in the second quad.
            PFUMX m(.BLUT(pairs[2*i + i%2]), .ALUT(pairs[2*i + 1-i%2]),
                    .C0(bit_q[1]), .Z(quads[i]));
        end
        for (i = 0; i < 2; i = i+1) begin : octet
            L6MUX21 m(quads[2*i], quads[2*i+1], bit_q[2], octets[i]);
        end
    endgenerate
    // Only loads need the last mux. Tap the low octet directly for the
    // ALU and PC so neither adder waits for lane selection.
    wire literal = octets[0];
    L6MUX21 pick_lane(octets[1], literal, mem_wmask[0], data_bit);

    // With carry suppressed, the full adder gives XOR and AND in parallel.
    // The control store enables either or both terms (OR) for writeback.
    wire carry, sum, cout, x, y, imm_bit, target;
    LUT4 #(.INIT((A & ~B) | (B & C & D)))
        immediate(literal, bit_q[3], signed_imm, ir[7], imm_bit);
    // The operand mux selects this ALUT only when target is stage[0].
    // Its unmodified output also feeds pc_src for both JALR and JALZ.
    LUT4 #(.INIT((A & B) | (~A & C & D)))
        jump_target(reg_op, stage[0], literal, page_window, target);
    PFUMX operand(.BLUT(imm_bit), .ALUT(target), .C0(reg_op), .Z(x));
    LUT4 #(.INIT((A & B) ^ C)) source(rf_q, use_rf, sub, 1'b0, y);
    LUT4 #(.INIT(XOR3)) alu_s(x, y, carry, 1'b0, sum);
    LUT4 #(.INIT(MAJ)) alu_c(x, y, carry, 1'b0, cout);
    // Only READ_A can seed a subtraction. At DECODE the EBR output
    // still belongs to the previous instruction.
    wire carry_d;
    LUT4 #(.INIT((A & B & ~C) | (~A & D))) carry_in(state[0], cout, logic_op, sub, carry_d);
    TRELLIS_FF #(.LSRMUX("INV")) alu_ff(.CLK(clk), .LSR(serial), .CE(1'b1),
        .DI(carry_d), .M(), .Q(carry));

    wire zero, negative, pc_carry, pc_sum, pc_cout;
    wire condition, displacement, step;
    LUT4 #(.INIT(MUX ^ D)) test_flag(zero, negative, rd[1], rd[0], condition);
    LUT4 #(.INIT(MUX & D)) offset(literal, ir[0], bit_q[3], branch, displacement);
    LUT4 #(.INIT(A | (B & (C | D)))) pc_step(first, displacement, rd[2], condition, step);
    LUT4 #(.INIT(XOR3)) pc_s(pc[0], step, pc_carry, 1'b0, pc_sum);
    LUT4 #(.INIT(MAJ)) pc_c(pc[0], step, pc_carry, 1'b0, pc_cout);
    // Adding 1+1 on bit zero steps the byte PC by two. The RF row tag
    // gates JALZ to exactly bits 1..8, including on adjacent calls.
    TRELLIS_FF #(.LSRMUX("INV"), .REGSET("SET")) pc_ff(.CLK(clk), .LSR(execute),
        .CE(1'b1), .DI(pc_cout), .M(), .Q(pc_carry));
    wire pc_in, addr_in;
    LUT4 #(.INIT(MUX)) pc_src(pc_sum, target, jump, 1'b0, pc_in);
    // The address chain only clocks during PREP (state[1]) and EXEC.
    LUT4 #(.INIT(MUX)) addr_src(pc_in, sum, state[1], 1'b0, addr_in);

    // All three long chains use the slice clock enables, not feedback LUTs.
    wire [15:0] pc_d = {pc_in, pc[15:1]};
    wire [15:0] addr_d = {addr_in, addr[15:1]};
    // On the second half of STB XFER, recirculate the low byte just read.
    wire stage_in;
    LUT4 #(.INIT((A & B & C) | (~(A & B) & D)))
        repeat_byte(byte_store, port_a[3], stage[8], rf_q, stage_in);
    wire [15:0] stage_d = {stage_in, stage[15:1]};
    generate
        for (i = 0; i < 16; i = i+1) begin : stream
            localparam RESET = RESET_PC[i] ? "SET" : "RESET";
            TRELLIS_FF #(.CEMUX("CE"), .REGSET(RESET)) p(.CLK(clk), .LSR(rst),
                .CE(execute), .DI(pc_d[i]), .M(), .Q(pc[i]));
            TRELLIS_FF #(.CEMUX("CE"), .REGSET(RESET)) a(.CLK(clk), .LSR(rst),
                .CE(alu_active), .DI(addr_d[i]), .M(), .Q(addr[i]));
            TRELLIS_FF #(.CEMUX("CE")) s(.CLK(clk), .LSR(1'b0),
                .CE(serial), .DI(stage_d[i]), .M(), .Q(stage[i]));
        end
    endgenerate

    // Keep the tapped PC sum on the first slice of the L6 cascade.
    wire alu_bit, other_bit, calc, link_or_load, load_bit;
    wire shifted;
    LUT4 #(.INIT((A & B & C) | (~A & D)))
        shift_fill(advance, ir[3], stage[0], stage[1], shifted);
    LUT4 #(.INIT((A & B) | (C & D))) arithmetic(sum, pass_sum, cout, pass_carry, alu_bit);
    // Of the special results, only SLTU takes a prepass.
    LUT4 #(.INIT((~A & B) | (A & C & ~D))) shift_slt(prepass, shifted, first, carry, other_bit);
    PFUMX calc_mux(.BLUT(alu_bit), .ALUT(other_bit), .C0(special), .Z(calc));
    // LUI is the mirror of LDB: repeat one byte but keep the upper half.
    LUT4 #(.INIT(A & ((B & ~C) | (~B & ~D))))
        extend_byte(data_bit, bit_q[3], byte_op, lui, load_bit);
    PFUMX bypass_mux(.BLUT(load_bit), .ALUT(pc_sum), .C0(jump), .Z(link_or_load));
    L6MUX21 result_mux(link_or_load, calc, use_calc, result);

    wire rd_zero, exec_write, load_write, flags_we, zero_d;
    LUT4 #(.INIT(~(A | B | C))) is_r0(rd[0], rd[1], rd[2], 1'b0, rd_zero);
    LUT4 #(.INIT(A & B & ~(C & D))) commit(execute, write_rd, jump, rd_zero, exec_write);
    LUT4 #(.INIT(A & ~B & C)) transfer(serial, state[1], load, 1'b0, load_write);
    PFUMX enable(.BLUT(load_write), .ALUT(exec_write), .C0(state[0]), .Z(rf_we));
    LUT4 #(.INIT(A & B)) update_flags(rf_we, rd_zero, 1'b0, 1'b0, flags_we);

    LUT4 #(.INIT((A | B) & ~C)) accumulate(first, zero, result, 1'b0, zero_d);
    TRELLIS_FF #(.CEMUX("CE"), .REGSET("SET")) z(.CLK(clk), .LSR(rst),
        .CE(flags_we), .DI(zero_d), .M(), .Q(zero));
    TRELLIS_FF #(.CEMUX("CE")) n(.CLK(clk), .LSR(rst),
        .CE(flags_we), .DI(result), .M(), .Q(negative));

    assign mem_addr = addr[15:1];
    assign mem_wdata = stage;
    LUT4 #(.INIT(A & B & C)) strobe(execute, first, store, 1'b0, mem_we);

`ifdef RISCC_TRACE
    localparam integer RISCC_TRACE_W = 1;
    reg [15:0] tr_ir_i;
    always @(posedge clk) if (decode) tr_ir_i <= ir;
    wire tr_commit_i = execute & advance;
    wire [14:0] tr_pc_i = pc[15:1];
    wire tr_ie_i = 1'b0;
    wire tr_rf_we_i = rf_we;
    wire tr_rf_bank_i = 1'b0;
    wire [2:0] tr_rf_reg_i = rd;
    wire [3:0] tr_rf_lsb_i = {bit_q[3:2], ^bit_q[2:1], bit_q[0]};
    wire tr_rf_data_i = result;
`include "riscc_trace_state.vh"
`endif
endmodule

// One 1024 x 18 true dual-port EBR. The decoder below is evaluated only at
// elaboration to construct INITVALs, never as combinational decode logic.
module riscc_nano_ecp5_ebr (
    input wire clk, rst, decode, we, data,
    input wire [9:0] a, b,
    output wire [17:0] control,
    output wire [8:0] tags,
    output wire rf_q
);
    function [17:0] microcode;
        input [8:0] op;
        reg [2:0] imm;
        reg [3:0] f;
        reg [2:0] fn;
        reg r, i, mem, st, byte_op, sltu, shift, branch, jump, logic_op;
        begin
            imm = op[6:4];
            f = op[3:0];
            r = op[8:7] == 2'b11;
            i = op[8:7] == 2'b10;
            mem = !op[8] || (r && f[3:2] == 2'b10);
            st = mem && (r ? f[0] : op[7]);
            byte_op = r && mem && f[1];
            sltu = r && f == 4'b0011;
            shift = r && f[3:2] == 2'b11;
            branch = i && &imm && !f[3];
            jump = (i && &imm && f[3]) || (r && &f);
            fn = r ? f[2:0] : imm;
            logic_op = op[8] && fn[2];
            microcode = {r, !(jump || mem || (i && imm == 1)), st, byte_op, mem || sltu, branch, jump,
                i && imm == 1, !op[8] || (i && imm == 2),
                !(byte_op || (i && imm < 2)), r && f[3:2] == 0 && f[0],
                logic_op, !logic_op || |fn[1:0], logic_op && !fn[1],
                sltu || shift, byte_op && st, !(mem || branch), mem && !st};
        end
    endfunction

    // ADA[1:0] = 01 writes only the low 9 bits. The upper 9 bits
    // permanently identify the row, regardless of which GPR is read.
    function [17:0] rf_row;
        input [3:0] row;
        reg [3:0] pos;
        begin
            pos = {row[3:2], ^row[2:1], row[0]};
            rf_row = {row[0], (pos == 0), pos[3], (pos >= 1 && pos <= 8), &pos[3:1],
                      &pos, pos[3] ^ (&pos[2:1]), row[2:1], 9'b0};
        end
    endfunction

`ifdef SYNTHESIS
    // Each group contains sixteen 18-bit rows padded to 20 bits by Trellis.
    function [319:0] init_block;
        input [5:0] block_id;
        integer row;
        begin
            for (row = 0; row < 16; row = row+1)
                init_block[20*row +: 20] = {2'b00, block_id[5] ? rf_row(row[3:0]) :
                    microcode({block_id[4:0], row[3:0]})};
        end
    endfunction
    localparam [319:0] RF_INIT = init_block(32);
    DP16KD #(
        .DATA_WIDTH_A(18), .DATA_WIDTH_B(18), .REGMODE_A("OUTREG"), .REGMODE_B("OUTREG"),
        .INITVAL_00(init_block(0)),  .INITVAL_01(init_block(1)),
        .INITVAL_02(init_block(2)),  .INITVAL_03(init_block(3)),
        .INITVAL_04(init_block(4)),  .INITVAL_05(init_block(5)),
        .INITVAL_06(init_block(6)),  .INITVAL_07(init_block(7)),
        .INITVAL_08(init_block(8)),  .INITVAL_09(init_block(9)),
        .INITVAL_0A(init_block(10)), .INITVAL_0B(init_block(11)),
        .INITVAL_0C(init_block(12)), .INITVAL_0D(init_block(13)),
        .INITVAL_0E(init_block(14)), .INITVAL_0F(init_block(15)),
        .INITVAL_10(init_block(16)), .INITVAL_11(init_block(17)),
        .INITVAL_12(init_block(18)), .INITVAL_13(init_block(19)),
        .INITVAL_14(init_block(20)), .INITVAL_15(init_block(21)),
        .INITVAL_16(init_block(22)), .INITVAL_17(init_block(23)),
        .INITVAL_18(init_block(24)), .INITVAL_19(init_block(25)),
        .INITVAL_1A(init_block(26)), .INITVAL_1B(init_block(27)),
        .INITVAL_1C(init_block(28)), .INITVAL_1D(init_block(29)),
        .INITVAL_1E(init_block(30)), .INITVAL_1F(init_block(31)),
        .INITVAL_20(RF_INIT), .INITVAL_21(RF_INIT), .INITVAL_22(RF_INIT), .INITVAL_23(RF_INIT),
        .INITVAL_24(RF_INIT), .INITVAL_25(RF_INIT), .INITVAL_26(RF_INIT), .INITVAL_27(RF_INIT)
    ) ram (
        .CLKA(clk), .CEA(1'b1), .OCEA(decode), .WEA(we), .RSTA(1'b0),
        .CSA2(1'b0), .CSA1(1'b0), .CSA0(1'b0), .DIA0(data),
        .ADA13(a[9]), .ADA12(a[8]), .ADA11(a[7]), .ADA10(a[6]), .ADA9(a[5]),
        .ADA8(a[4]), .ADA7(a[3]), .ADA6(a[2]), .ADA5(a[1]), .ADA4(a[0]),
        .ADA3(1'b0), .ADA2(1'b0), .ADA1(1'b0), .ADA0(1'b1),
        .DOA17(control[17]), .DOA16(control[16]), .DOA15(control[15]),
        .DOA14(control[14]), .DOA13(control[13]), .DOA12(control[12]),
        .DOA11(control[11]), .DOA10(control[10]), .DOA9(control[9]),
        .DOA8(control[8]), .DOA7(control[7]), .DOA6(control[6]),
        .DOA5(control[5]), .DOA4(control[4]), .DOA3(control[3]),
        .DOA2(control[2]), .DOA1(control[1]), .DOA0(control[0]),
        .CLKB(clk), .CEB(1'b1), .OCEB(1'b1), .WEB(1'b0), .RSTB(rst),
        .CSB2(1'b0), .CSB1(1'b0), .CSB0(1'b0), .DOB0(rf_q),
        .DOB17(tags[8]), .DOB16(tags[7]), .DOB15(tags[6]),
        .DOB14(tags[5]), .DOB13(tags[4]), .DOB12(tags[3]),
        .DOB11(tags[2]), .DOB10(tags[1]), .DOB9(tags[0]),
        .ADB13(b[9]), .ADB12(b[8]), .ADB11(b[7]), .ADB10(b[6]), .ADB9(b[5]),
        .ADB8(b[4]), .ADB7(b[3]), .ADB6(b[2]), .ADB5(b[1]), .ADB4(b[0]),
        .ADB3(1'b0), .ADB2(1'b0), .ADB1(1'b0), .ADB0(1'b0)
    );
`else
    // Yosys supplies a black box for DP16KD. Model both ports, including
    // the extra output register and its enable, at the same physical addresses.
    reg [17:0] ram [0:1023];
    reg [17:0] read_a, out_a;
    reg [9:0] read_b, out_b;
    integer row;
    initial for (row = 0; row < 1024; row = row+1)
        ram[row] = row < 512 ? microcode(row[8:0]) :
                   row < 640 ? rf_row(row[3:0]) : 18'b0;
    always @(posedge clk) begin
        if (we) ram[a][0] <= data;
        else read_a <= ram[a];
        if (decode) out_a <= read_a;
        // Before the first fetch the GPR number can be X. All eight
        // copies have identical tags, so only RF data depends on b[6:4].
        read_b <= b[7] ? 10'b0 : {ram[{6'b100000, b[3:0]}][17:9], ram[b][0]};
        out_b <= rst ? 10'b0 : read_b;
    end
    assign control = out_a;
    assign {tags, rf_q} = out_b;
`endif
endmodule

`default_nettype wire
