// riscc_nano.v : smallest bit-serial RC16 Nano core.
//
// Nano keeps the RC16 /1 serial datapath shape but removes the expensive
// architectural conveniences: no S-bank, no system/interrupt profile,
// no CMPI, no signed SLT, and JALR writes its link to rd.

`default_nettype none

module riscc_nano #(
    parameter [15:0] RESET_PC = 16'h0000  // byte address
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        irq,        // unused by the Nano profile

    output wire [14:0] mem_addr,   // halfword address
    output wire        mem_oe_n,   // active-low read request
    output wire        mem_we,     // one-cycle write strobe
    output wire [1:0]  mem_wmask,  // byte-lane enables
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

    // ------------------------------------------------------------------
    // State encoding and stored datapath state
    // ------------------------------------------------------------------
    // The encoding is structural: state_q[2] is high throughout the four
    // 16-cycle serial phases, and state_q[0] directly drives the RF schedule.
    localparam [2:0] ST_FETCH_WAIT    = 3'd3;  // issue synchronous fetch
    localparam [2:0] ST_FETCH_CAPTURE = 3'd0;  // capture fetched instruction
    localparam [2:0] ST_DECODE        = 3'd2;
    localparam [2:0] ST_MEM_WAIT      = 3'd1;  // memory read latency
    localparam [2:0] ST_READ_RA       = 3'd6;  // stage ra for all register operations
    localparam [2:0] ST_PREP          = 3'd7;  // address/SLTU prepass
    localparam [2:0] ST_MEM_XFER      = 3'd4;  // load/store data stream
    localparam [2:0] ST_EXECUTE       = 3'd5;

    reg [2:0] state_q;
    reg [15:0] instr_q;
    reg [15:0] pc_q;
    reg [15:0] addr_q;
    reg [15:0] staged_q;
    reg [3:0]  bit_idx_q;
    reg        first_bit_q;
    reg        previous_half_q;
    reg        alu_carry_q;
    reg        pc_carry_q;
    reg        r0_zero_q;
    reg        r0_negative_q;

    wire in_fetch_capture = (state_q == ST_FETCH_CAPTURE);
    wire in_mem_xfer      = (state_q == ST_MEM_XFER);
    wire in_prep          = (state_q == ST_PREP);
    wire in_execute       = (state_q == ST_EXECUTE);

    wire serial_active = state_q[2];
    // Every pass wraps to zero, so only bit zero needs an enable.
    // Its old value supplies the carry into the upper three bits.
    wire [3:0] bit_idx_next = {bit_idx_q[3:1] + {2'b00, bit_idx_q[0]},
                               serial_active & ~bit_idx_q[0]};
    wire last_bit  = &bit_idx_q;

    // ------------------------------------------------------------------
    // Instruction fields and deliberately loose Nano decode
    // ------------------------------------------------------------------
    // ISA notation: ddd is the destination, aaa and bbb are source fields,
    // and f5 is the five-bit register-operation field.
    wire [2:0] ddd = instr_q[13:11];
    wire [2:0] aaa = instr_q[10:8];
    wire [4:0] f5  = instr_q[7:3];
    wire [2:0] bbb = instr_q[2:0];

    wire imm_mem_group   = ~instr_q[15];
    wire immediate_group = instr_q[15] & ~instr_q[14];
    wire register_group  = instr_q[15] & instr_q[14];

    // JALZ occupies condition 111 so ddd selects the Nano ABI link R7.
    wire branch_plane = immediate_group & (aaa == 3'b111);
    wire branch_group = branch_plane & ~(&ddd);

    // JALR aliases the right-shift decode, but jump writeback wins.
    // Undefined Nano encodings may alias implemented instructions.
    wire sltu_op = register_group & ~f5[3] & f5[1] & ~f5[2];
    wire right_shift_op = register_group & f5[3] & f5[2];
    wire arithmetic_shift = f5[0];
    // Keep the serial memory plane deliberately loose. LDX uses 01_000;
    // direct loads use 01_010 and stores use 01_011. Reserved width, signed,
    // and program-memory encodings may alias these paths in Nano.
    wire register_memory_op = register_group & f5[3] & ~f5[2];
    // JALR rd, ra lives in the register-indirect group (11_111, bbb=001);
    // Nano has no S-bank, so ddd names a general register and rd == r0
    // writes no link (plain jump).
    wire jump_op = (register_group & f5[4]) | (branch_plane & ~branch_group);

    // ------------------------------------------------------------------
    // Memory decode and serial read stream
    // ------------------------------------------------------------------
    wire mem_op = imm_mem_group | register_memory_op;
    // f5[0] retains the existing direct load/store distinction. Nano does
    // not inspect the direct-family bbb sub-operation.
    wire mem_store_decode = imm_mem_group ? instr_q[0] : f5[0];
    wire store_op = mem_op & mem_store_decode;
    wire load_op = mem_op & ~mem_store_decode;
    wire byte_access = register_memory_op & f5[1];

    // The held memory word is the instruction until a data read replaces it.
    // Share its bit selector between immediates/branches and load writeback.
    // Repeat the low byte for immediates: LUI uses it in the upper half,
    // and JALZ needs instruction bit 0 again at target bit 8.
    wire lui_op = immediate_group & (aaa == 3'b001);
    wire mem_bit_index_hi = byte_access ? addr_q[0] : (bit_idx_q[3] & ~immediate_group);
`ifdef RISCC_ECP5
    // Explicit hard muxes keep this 16:1 selector at eight LUT4 sites.
    wire [3:0] quads;
    wire [1:0] octets;
    wire mem_data_bit;
    genvar i;
    generate
        for (i = 0; i < 4; i = i+1) begin : quad
            wire [3:0] data = mem_rdata[4*i +: 4];
            PFUMX m(.BLUT(bit_idx_q[0] ? data[1] : data[0]),
                    .ALUT(bit_idx_q[0] ? data[3] : data[2]),
                    .C0(bit_idx_q[1]), .Z(quads[i]));
        end
        for (i = 0; i < 2; i = i+1) begin : octet
            L6MUX21 m(.D0(quads[2*i]), .D1(quads[2*i+1]),
                      .SD(bit_idx_q[2]), .Z(octets[i]));
        end
    endgenerate
    L6MUX21 lane(.D0(octets[0]), .D1(octets[1]),
                 .SD(mem_bit_index_hi), .Z(mem_data_bit));
`else
    wire mem_data_bit = mem_rdata[{mem_bit_index_hi, bit_idx_q[2:0]}];
`endif
    // Nano byte loads are unsigned, so the streamed upper byte is zero.
    wire mem_stream_bit = mem_data_bit &
                          ~(byte_access & bit_idx_q[3]);

    // ------------------------------------------------------------------
    // Synchronous register-file schedule
    // ------------------------------------------------------------------
    // Stage ra first. Request rb on the last READ_RA cycle so that its
    // first bit arrives in PREP or EXECUTE. Shifts and JALR ignore rb.
    wire select_bbb = register_group & (state_q[0] | last_bit);
    // Start reading store data on the last PREP bit. The same selection
    // on the last EXECUTE bit is harmless: FETCH ignores the RF output.
    wire select_ddd = immediate_group | (state_q[0] & last_bit) | in_mem_xfer;
    wire [2:0] rf_read_reg = select_ddd ? ddd :
                             select_bbb ? bbb : aaa;
    // Byte stores repeat the low byte in both lanes; mem_wmask selects
    // the destination. PREP already requests bit zero on its final cycle.
    wire repeat_byte = in_mem_xfer & byte_access;
    wire [3:0] rf_read_bit_idx =
        {bit_idx_next[3] & ~repeat_byte, bit_idx_next[2:0]};
    wire [6:0] rf_raddr = {rf_read_reg, rf_read_bit_idx};

    wire rf_read_bit;
    wire rf_we;
    wire rf_wdata;
    wire [6:0] rf_waddr = {ddd, bit_idx_q};

    riscc_rf #(
        .WIDTH(1),
        .ADDR_WIDTH(7)
    ) regs (
        .clk(clk),
        .raddr(rf_raddr),
        .rdata(rf_read_bit),
        .waddr(rf_waddr),
        .wdata(rf_wdata),
        .we(rf_we)
    );

    // ------------------------------------------------------------------
    // Immediate stream
    // ------------------------------------------------------------------
    // Only ADDI needs a signed ALU immediate. Nano has no CMPI (011),
    // and the branch stream supplies its own sign from instruction bit 0.
    wire sign_extend_imm = imm_mem_group | (~aaa[2] & aaa[1]);
    wire imm_stream_bit =
        lui_op ? (bit_idx_q[3] ? mem_data_bit : 1'b0) :
        bit_idx_q[3] ? (sign_extend_imm & instr_q[7]) :
        mem_data_bit;

    // ------------------------------------------------------------------
    // Bit-serial ALU
    // ------------------------------------------------------------------
    // Register operations add staged ra to streamed rb. Invert rb for
    // SUB/SLTU, or suppress it for direct byte addresses (ra + 0).
    wire use_rf = ~((immediate_group & ~aaa[2] & ~aaa[1]) | byte_access);
    wire subtract = register_group & ~f5[2] & ~f5[3] & f5[0];
    wire rf_bit = (rf_read_bit & use_rf) ^ subtract;
    wire addend = register_group ? staged_q[0] : imm_stream_bit;
    wire [1:0] alu_sum = {1'b0, rf_bit} + {1'b0, addend} + {1'b0, alu_carry_q};
    wire sum_bit = alu_sum[0];
    // SLTU subtracts during PREP; only result bit zero emits the parked borrow.
    wire sltu_result = ~alu_carry_q;

    // Compact memory offsets need carry regardless of the immediate bits.
    // Branches, shifts and jumps ignore the ALU result.
    wire logic_op = instr_q[15] & (instr_q[14] ? f5[2] : aaa[2]);
    // Both logic classes have bit 15 set. With carry-in held at zero,
    // the adder produces XOR and AND; selecting both gives OR.
    wire [1:0] logic_fn = instr_q[14] ? f5[1:0] : aaa[1:0];
    wire logic_result_bit = (sum_bit & (|logic_fn)) |
                            (alu_sum[1] & ~logic_fn[1]);
    wire alu_result_bit = logic_op ? logic_result_bit : sum_bit;

    // ------------------------------------------------------------------
    // Branch, PC, shift, and RF writeback
    // ------------------------------------------------------------------
    wire use_pc_offset = branch_group &
        (ddd[2] | ((ddd[1] ? r0_negative_q : r0_zero_q) ^ ddd[0]));
    // The compact branch field is physically arranged as byte-offset bits
    // 7:1 followed by its sign in bit zero. The forced two-byte step masks
    // that low sign copy, while high serial bits repeat it directly.
    wire branch_offset_bit = bit_idx_q[3] ?
        instr_q[0] : mem_data_bit;
    wire pc_offset_bit = first_bit_q ? 1'b1 :
        (use_pc_offset & branch_offset_bit);
    wire [1:0] pc_sum = {1'b0, pc_q[0]} + {1'b0, pc_offset_bit} +
                        {1'b0, pc_carry_q};
    wire pc_sum_bit = pc_sum[0];

    // Delaying the half selector by one serial clock enables bits 1..8.
    // Hold it across fetch so bit 0 stays clear even on consecutive calls.
    wire page_bit = mem_data_bit & ~previous_half_q;
    wire jump_bit = register_group ? staged_q[0] : page_bit;
    wire next_pc_bit = jump_op ? jump_bit : pc_sum_bit;
    wire link_pc_bit = pc_sum_bit;

    // The final SRAI fill is the source/result sign still in staged_q[0].
    wire shift_result_bit = last_bit ?
                            (arithmetic_shift & staged_q[0]) : staged_q[1];

    wire writes_rd = ~(branch_group | mem_op | (jump_op & ~(|ddd)));
    // Loads write only during MEM_XFER. In EXECUTE the remaining
    // write classes are mutually exclusive, with ALU data as the default.
`ifdef RISCC_ECP5
    // Both choices in each pair already have LUT outputs. Use the slice
    // muxes to combine them without another LUT on the writeback path.
    wire calc_bit;
    PFUMX calc(.BLUT(alu_result_bit),
               .ALUT(f5[2] ? shift_result_bit : (first_bit_q & sltu_result)),
               .C0(right_shift_op | sltu_op), .Z(calc_bit));
    PFUMX writeback(.BLUT(jump_op ? link_pc_bit : calc_bit),
                    .ALUT(mem_stream_bit), .C0(load_op), .Z(rf_wdata));
`else
    assign rf_wdata = jump_op ? link_pc_bit :
                      load_op ? mem_stream_bit :
                      right_shift_op ? shift_result_bit :
                      sltu_op ? (first_bit_q & sltu_result) : alu_result_bit;
`endif
    assign rf_we = (in_execute & writes_rd) | (in_mem_xfer & load_op);
    wire writes_r0 = rf_we & (ddd == 3'd0);

    // ------------------------------------------------------------------
    // Datapath state updates
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (state_q[2] & state_q[0])
            alu_carry_q <= alu_sum[1] & ~logic_op;
        else
            alu_carry_q <= subtract;

        pc_carry_q <= in_execute ? pc_sum[1] : 1'b1;
        if (in_execute) begin
            pc_q <= {next_pc_bit, pc_q[15:1]};
            addr_q <= {next_pc_bit, addr_q[15:1]};
        end else if (in_prep) begin
            addr_q <= {sum_bit, addr_q[15:1]};
        end

        if (serial_active) begin
            staged_q <= {rf_read_bit, staged_q[15:1]};
        end
        if (in_execute) previous_half_q <= bit_idx_q[3];

        // Branches observe only completed writes. The last bit streamed
        // into r0 leaves its sign in r0_negative_q without a separate enable.
        if (writes_r0) begin
            r0_zero_q <= (first_bit_q | r0_zero_q) & ~rf_wdata;
            r0_negative_q <= rf_wdata;
        end

        // Reset assignments are last intentionally: reset has priority.
        // Other datapath registers are overwritten before they are observed.
        if (rst) begin
            previous_half_q <= 1'b1;
            pc_q <= RESET_PC;
            addr_q <= RESET_PC;
            r0_zero_q <= 1'b1;
            r0_negative_q <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // Sequencer
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        case (state_q)
            ST_FETCH_WAIT:    state_q <= ST_FETCH_CAPTURE;
            ST_FETCH_CAPTURE: state_q <= ST_DECODE;
            ST_DECODE:        state_q <= register_group ? ST_READ_RA :
                                          imm_mem_group ? ST_PREP : ST_EXECUTE;
            ST_READ_RA:       if (last_bit)
                                  state_q <= (register_memory_op | sltu_op) ?
                                             ST_PREP : ST_EXECUTE;
            ST_PREP:          if (last_bit)
                                  state_q <= store_op ? ST_MEM_XFER :
                                             mem_op   ? ST_MEM_WAIT : ST_EXECUTE;
            ST_MEM_WAIT:      state_q <= ST_MEM_XFER;
            ST_MEM_XFER:      if (last_bit) state_q <= ST_EXECUTE;
            ST_EXECUTE:       if (last_bit) state_q <= ST_FETCH_WAIT;
        endcase

        bit_idx_q <= bit_idx_next;
        // Nonserial cycles hold the index at zero; serial passes wrap on
        // last_bit. Reuse that boundary instead of decoding zero separately.
        first_bit_q <= ~serial_active | last_bit;

        if (in_fetch_capture) begin
            instr_q <= mem_rdata;
        end

        if (rst) begin
            state_q <= ST_FETCH_WAIT;
            bit_idx_q <= 4'd0;
            first_bit_q <= 1'b1;
        end
    end

    // ------------------------------------------------------------------
    // Memory interface
    // ------------------------------------------------------------------
    // Fixed-latency synchronous SRAM interface. Reads complete one cycle
    // after their address is presented; read data remains stable while Nano
    // serializes it. mem_oe_n is low during read-access states and mem_we is
    // a one-cycle store strobe. The active-low read qualifier is a controller
    // state bit directly, so it needs no separate decode term.
    assign mem_addr  = addr_q[15:1];
    assign mem_we    = in_execute & first_bit_q & store_op;
    assign mem_oe_n  = state_q[2];
    assign mem_wdata = staged_q;
    assign mem_wmask = byte_access ? {addr_q[0], ~addr_q[0]} : 2'b11;

    // ------------------------------------------------------------------
    // Trace interface
    // ------------------------------------------------------------------
`ifdef RISCC_TRACE
    localparam integer RISCC_TRACE_W = 1;
    wire        tr_commit_i = in_execute & last_bit;
    wire [14:0] tr_pc_i = pc_q[15:1];
    wire [15:0] tr_ir_i = instr_q;
    wire        tr_ie_i = 1'b0;
    wire        tr_rf_we_i = rf_we;
    wire        tr_rf_bank_i = 1'b0;
    wire [2:0]  tr_rf_reg_i = rf_waddr[6:4];
    wire [3:0]  tr_rf_lsb_i = rf_waddr[3:0];
    wire [RISCC_TRACE_W-1:0] tr_rf_data_i = rf_wdata;
`include "riscc_trace_state.vh"
`endif
endmodule

`include "rtl/riscc_rf.vh"

`default_nettype wire
