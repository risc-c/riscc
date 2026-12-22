`timescale 1ns/1ps
`default_nettype none
module riscc_hf_units_tb;
    reg clk = 0, rst = 1;
    always #5 clk = !clk;
    reg [15:0] rom [0:1023];
    reg [31:0] expected [0:255];
    reg [15:0] insn;
    wire [30:0] pc;
    wire en, we, cyc, stb;
    wire [29:0] addr;
    wire [31:0] data;
    wire [3:0] mask;
    localparam [31:0] VALUE = 32'h81ab2305;
    integer cycle = 0, delay = 0, stores = 0, folds = 0, kills = 0;
    wire stall = cycle % 7 == 3;
    reg immediate;
    wire ack = immediate ? stb && !stall : delay == 1;
    riscc_hf dut (
        .clk(clk), .rst(rst), .irq(1'b0), .iflush_req(), .iflush_ack(1'b1),
        .imem_addr(pc), .imem_en(en), .imem_rdata(insn),
        .dmem_addr(addr), .dmem_rdata(ack ? VALUE : 32'bx), .dmem_wdata(data), .dmem_wmask(mask),
        .dmem_we(we), .dmem_cyc(cyc), .dmem_stb(stb), .dmem_stall(stall), .dmem_ack(ack));
    always @(posedge clk) if (en) insn <= rom[pc];

    reg [31:0] lane_value;
    integer size = 0, count = 0, n, loop_pc, mul_pc, pair_pc, last_finish;
    task emit;
        input [15:0] op;
        begin rom[size] = op; size = size + 1; end
    endtask
    // Check execution slots independently of bus waits before the shift.
    reg [2:0] shift_slots [0:1023];
    integer elapsed = 0;
    task emit_shift;
        input [15:0] op;
        input integer distance;
        begin
            shift_slots[size] = distance == 0 ? 2 : 1 + (distance + 7) / 8;
            emit(op);
        end
    endtask
    task check_r2;
        input [31:0] value;
        begin
            emit(16'h5705); // ST r2,[r7+4]
            expected[count] = value;
            count = count + 1;
        end
    endtask
    initial begin
        immediate = $test$plusargs("immediate");
        for (n = 0; n < 1024; n = n + 1) shift_slots[n] = 0;
        emit(16'hb800); // LDI r7,0
        // Uninterrupted dependency chain before any memory backpressure.
        emit(16'h8801); emit(16'h9003);
        emit(16'hd279); // SLLI r2,r2,2
        emit(16'hd189); // FSR1 r2,r1
        emit(16'hd239); // MUL r2,r2,r1
        emit(16'hd1a2); // MULLHU r2,r1,r2
        emit(16'hd102); // ADD r2,r1,r2
        emit(16'hd18f); // SRA r2,r1 (zero count)
        // Measure dependent and independent launches without bus stalls.
        emit(16'h9807); // LDI r3,7
        emit(16'he23b); // MUL r4,r2,r3
        emit(16'he93a); // MUL r5,r1,r2
        emit(16'he3a1); // MULLHU r4,r3,r1
        emit(16'he33b); // MUL r4,r3,r3 (high-half consumer)
        check_r2(32'h80000006);
        for (n = 0; n < 8; n = n + 1) begin
            emit(16'h4f00); // LD r1,[r7]
            emit({8'hd1, 5'd12, n[2:0]}); check_r2(VALUE >> (n+1));
            emit({8'hd1, 5'd13, n[2:0]}); check_r2($signed(VALUE) >>> (n+1));
            emit({8'hd1, 5'd15, n[2:0]}); check_r2(VALUE << (n+1));
        end
        // Read old rd from a load, then forward both operands on a rotate.
        emit(16'h5700); emit(16'hd288); check_r2({VALUE[30:0], VALUE[31]});
        emit(16'h5700); emit(16'hd289); emit(16'hd288); check_r2(VALUE);
        emit(16'h9000); emit(16'h4f00); emit(16'hd189); check_r2(32'h80000000);
        emit(16'hd188); check_r2(1);
        emit(16'h9003); emit(16'h4f00); emit(16'hd18a); check_r2(3 << VALUE[4:0]);
        for (n = 0; n < 32; n = n + 1) begin
            // Alternate load-to-value and ALU-to-count dependencies. Set
            // bit five to distinguish modulo counts from saturating shifts.
            emit({8'h88, 3'b001, n[4:0]});
            emit(16'h5700); emit_shift(16'hd18a, n); check_r2(VALUE << n);
            emit(16'h5700); emit({8'h88, 3'b000, n[4:0]});
            emit_shift(16'hd18b, n); check_r2(VALUE >> n);
            emit(16'h5700); emit_shift(16'hd18f, n); check_r2($signed(VALUE) >>> n);
        end
        // Both DSP operands must see the selected, extended load value.
        emit(16'h9807); // LDI r3,7
        for (n = 0; n < 4; n = n + 1) begin
            emit({8'ha0, 6'b0, n[1:0]}); // LDI r4,n
            lane_value = VALUE >> (8*n);
            emit(16'hcc50); emit(16'hd13b); // LDB r1,[r4]; MUL r2,r1,r3
            check_r2(7 * {24'b0, lane_value[7:0]});
            emit(16'hcc51); emit(16'hd339); // LDBS r1,[r4]; MUL r2,r3,r1
            check_r2(7 * {{24{lane_value[7]}}, lane_value[7:0]});
            if (!n[0]) begin
                emit(16'hcc52); emit(16'hd139); // LDH r1,[r4]; MUL r2,r1,r1
                check_r2({16'b0, lane_value[15:0]} * {16'b0, lane_value[15:0]});
                emit(16'hcc53); emit(16'hd13b); // LDHS r1,[r4]; MUL r2,r1,r3
                check_r2(7 * {{16{lane_value[15]}}, lane_value[15:0]});
            end
        end
        // MULLHU writes the low half without advancing X. Neither write
        // may inherit the preceding signed load's top-byte selection.
        emit(16'ha003); emit(16'hcc51); // LDI r4,3; LDBS r1,[r4] = -127
        emit(16'hd1a1); check_r2(32'h00003f01); // MULLHU r2,r1,r1
        emit(16'hd107); check_r2(32'hffffff02); // ADD r2,r1,r7
        // Launch a paired multiply behind an unrelated load, then use its low half.
        emit(16'h880b); emit(16'h6700); // LDI r1,11; LD r4,[r7]
        emit(16'hd1a3); emit(16'hd23b); // MULLHU r2,r1,r3; MUL r2,r2,r3
        check_r2(11 * 7 * 7);
        // Both legal MULLHU source aliases. The immediately following ADD
        // consumes the low RF bypass and high ALU bypass together.
        emit(16'h4f00); emit(16'hd1a1); // MULLHU r2,r1,r1
        emit(16'hd201); check_r2(32'hd7785e19 + 32'h41adebb2);
        emit(16'h8800); emit(16'h8aff); emit(16'h5700);
        emit(16'hd1a2); check_r2(32'h7e54dcfb); // MULLHU r2,r1,r2
        emit(16'hd139); check_r2(32'h81ab2304 * 32'h81ab2304); // MUL r2,r1,r1
        emit(16'h900b); emit(16'h4f00); emit(16'hd13a); check_r2(32'h925a8137);
        emit(16'h8800); emit(16'h8aff); emit(16'hd1a1); check_r2(1);
        emit(16'hd139); check_r2(4); // 0xfffffffe squared, low word
        emit(16'h4f00); emit(16'hd1a1); // MULLHU r2,r1,r1
        emit(16'hd139); check_r2(32'h41adebb2 * 32'h41adebb2); // Use the high half twice.
        // The second MULLHU consumes both halves of the first immediately.
        // Its middle sum carries into the high word; the first's does not.
        emit(16'h4f00); emit(16'hd1a1); // MULLHU r2,r1,r1
        pair_pc = size;
        emit(16'hd1a2); check_r2(32'h3ff76062); // MULLHU r2,r1,r2
        emit(16'hd107); check_r2(32'h3747f29d); // ADD r2,r1,r7
        // On loop exit the folded branch must kill the speculative MUL,
        // leaving 1 * 7 rather than 0 * 7 in r2.
        emit(16'h8008); emit(16'h9807); // LDI r0,8; LDI r3,7
        mul_pc = size;
        emit(16'hd03b); // MUL r2,r0,r3
        emit(16'h82ff); // ADDI r0,-1
        emit(16'h8ffb); // BNEZ mul_pc
        check_r2(7);
        emit(16'h8801); emit(16'h80ff);
        loop_pc = size;
        emit(16'hc18b); // SRL r0,r1
        emit(16'h8ffd); // BNEZ loop; wrong successor is another multicycle shift
        emit(16'h4705); expected[count] = 0; count = count + 1;
        emit(16'ha7ff);
        repeat (4) @(negedge clk);
        rst = 0;
    end
    always @(posedge clk) if (!rst) begin
        cycle <= cycle + 1;
        if (cycle > 2500) $fatal(1, "timeout: pc=%d stores=%d", dut.x_pc, stores);
        if (dut.execute && shift_slots[dut.x_pc] != 0) begin
            if (dut.finish !== (elapsed + 1 == shift_slots[dut.x_pc]))
                $fatal(1, "VSH at %d: slot %d of %d", dut.x_pc, elapsed + 1, shift_slots[dut.x_pc]);
            elapsed <= dut.finish ? 0 : elapsed + 1;
        end
        if (dut.finish) begin
            last_finish <= cycle;
            case (dut.x_pc)
                1, 2, 3, 4, 7: if (cycle - last_finish !== 1) $fatal(1, "unexpected gap at %d", dut.x_pc);
                5, 10, 13: if (cycle - last_finish !== 4) $fatal(1, "Dependent MUL latency");
                6, pair_pc: if (cycle - last_finish !== 5) $fatal(1, "Dependent MULLHU latency");
                11: if (cycle - last_finish !== 4) $fatal(1, "Independent MUL latency");
                12: if (cycle - last_finish !== 5) $fatal(1, "Independent MULLHU latency");
                8: if (cycle - last_finish !== 2) $fatal(1, "VSH zero latency");
            endcase
        end
        if (dut.finish && dut.x_pc == loop_pc && dut.x_fold) folds <= folds + 1;
        if (dut.wrong_fold && (dut.x_pc == loop_pc || dut.x_pc == mul_pc)) kills <= kills + 1;
        if (delay != 0) delay <= delay - 1;
        if (stb && !stall) begin
            if (!cyc || (delay != 0 && !ack)) $fatal(1, "invalid transfer");
            if (!immediate) delay <= 1 + cycle % 3;
            if (we) begin
                if (mask !== 15 || addr !== 1 || data !== expected[stores])
                    $fatal(1, "pc=%d store %d: %x expected %x", dut.x_pc, stores, data, expected[stores]);
                stores <= stores + 1;
                if (stores + 1 == count) begin
                    if (!folds || kills != 2) $fatal(1, "folds=%d kills=%d", folds, kills);
                    $display("HF units PASS: %0d results, %0d cycles, %0d folds, %0d kills", count, cycle, folds, kills);
                    $finish;
                end
            end else if (addr !== 0) $fatal(1, "bad load");
        end
    end
endmodule
`default_nettype wire
