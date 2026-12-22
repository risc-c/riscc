`timescale 1ns/1ps
`default_nettype none
module riscc_hf_memory_tb;
    reg clk = 0, rst = 1;
    always #5 clk = !clk;
    reg [15:0] insn;
    wire [30:0] pc;
    wire en, we, cyc, stb;
    wire [29:0] addr;
    wire [31:0] data;
    wire [3:0] mask;
    integer cycle, mode, commands, delay, issued, folds, kills, reads, trial;
    wire use_ldpc = trial >= 3;
    reg [31:0] response;
    reg stalled;
    reg [66:0] held;
    wire [66:0] command = {we, addr, mask, we ? data : 32'b0};
    // Mode 0: synchronous SRAM. Mode 1: immediate ACK. Mode 2: stalls
    // and variable latency. An old ACK never acknowledges a new command.
    wire stall = mode == 2 && (cycle % 4 < 2);
    wire fire = stb && !stall;
    wire same = mode == 1 || (mode == 2 && cycle % 3 == 0);
    wire ack = delay == 1 || (delay == 0 && same && fire);
    wire [31:0] worddata = addr == 0 ? 32'h81ab2305 : addr == 1 ? 32'd13 : reads < 5 ? 32'd1 : 32'd0;
    wire [31:0] rdata = !ack ? 32'hxxxxxxxx : delay == 1 ? response : worddata;
    riscc_hf dut (
        .clk(clk), .rst(rst), .irq(1'b0), .iflush_req(), .iflush_ack(1'b1),
        .imem_addr(pc), .imem_en(en), .imem_rdata(insn),
        .dmem_addr(addr), .dmem_rdata(rdata), .dmem_wdata(data), .dmem_wmask(mask),
        .dmem_we(we), .dmem_cyc(cyc), .dmem_stb(stb), .dmem_stall(stall), .dmem_ack(ack));
    always @(posedge clk) if (en) case (pc)
        0: insn <= 16'h8800; // LDI r1,0
        1: insn <= 16'h5100; // LD r2,[r1]
        2: insn <= 16'h9807; // independent LDI r3,7
        3: insn <= 16'he203; // ADD r4,r2,r3, needs simultaneous RF bypass and X forwarding
        4: insn <= 16'h6101; // ST r4,[r1]
        5: insn <= 16'h9a01; // independent ADDI r3,1
        6: insn <= 16'h5104; // LD r2,[r1+4]
        7: insn <= 16'he302; // ADD r4,r3,r2
        8: insn <= 16'h6101;
        9: insn <= 16'h8803;
        10: insn <= 16'hd151; // LDBS r2,[r1]
        11: insn <= 16'h92ff; // ADDI r2,-1
        12: insn <= 16'h8800;
        13: insn <= 16'h5101;
        // Fold BNEZ into both LD and LDPC. The PC-relative load needs
        // byte address 8 while the exit must recover at byte address 32.
        14: insn <= use_ldpc ? 16'h81eb : 16'h4108;
        15: insn <= 16'h8ffd; // BNEZ 14: train and kill speculative read on exit
        16: insn <= 16'h4101;
        17: insn <= 16'h5100;
        18: insn <= 16'h5904; // consecutive LD
        19: insn <= 16'he203;
        20: insn <= 16'h6101;
        // Back-to-back LDPC to the same register, both displacement limits.
        21: insn <= 16'h9101; // 44 - 256 wraps to 0xffffff2c
        22: insn <= 16'h91fe; // 46 + 254 = 300
        // Consecutive narrow and word replies have opposite signs. The
        // first load must not sample the next command's response or lanes.
        23: insn <= 16'ha803; // LDI r5,3
        24: insn <= 16'hd551; // LDBS r2,[r5]
        25: insn <= 16'h5904; // LD r3,[r1+4]
        26: insn <= 16'he203; // ADD r4,r2,r3
        27: insn <= 16'h6101; // ST r4,[r1]
        default: insn <= 16'ha7ff;
    endcase
    task store;
        input [31:0] expect_data;
        begin
            if (we !== 1 || addr !== 0 || mask !== 15 || data !== expect_data)
                $fatal(1, "mode %d cmd %d pc %d store we=%b addr=%x data=%x wanted %x",
                       mode, commands, dut.x_pc, we, addr, data, expect_data);
        end
    endtask
    always @(posedge clk) if (rst) begin
        cycle <= 0; commands <= 0; delay <= 0; stalled <= 0; folds <= 0; kills <= 0; reads <= 0;
    end else begin
        cycle <= cycle + 1;
        if (cycle > 180) $fatal(1, "timeout mode=%d commands=%d", mode, commands);
        if (delay != 0 && (!cyc || (stb && !ack))) $fatal(1, "outstanding transfer lost/duplicated");
        if (stalled && (!stb || held !== command)) $fatal(1, "changed command");
        stalled <= stb && stall; held <= command;
        if (delay != 0) delay <= delay - 1;
        if (mode == 0 && dut.finish) case (dut.x_pc)
            1, 4, 6, 10, 17: issued <= cycle;
            2, 5, 18: if (cycle - issued !== 1) $fatal(1, "independent gap %d pc=%d", cycle - issued, dut.x_pc);
            7, 11: if (cycle - issued !== 2) $fatal(1, "load-use gap %d pc=%d", cycle - issued, dut.x_pc);
        endcase
        if (dut.wrong_fold && dut.x_pc == 14) begin
            if (stb) $fatal(1, "speculative read");
            kills <= kills + 1;
        end
        if (fire) begin
            if (!cyc) $fatal(1, "strobe without cycle");
            if (delay == 1 || !ack) begin response <= worddata; delay <= mode == 2 ? 3 : 1; end
            commands <= commands + 1;
            case (commands)
                0, 4, 13: if (we !== 0 || addr !== 0) $fatal(1, "word 0");
                1: store(32'h81ab230c);
                2, 14: if (we !== 0 || addr !== 1) $fatal(1, "word 1");
                3: store(21);
                5: store(32'hffffff80);
                6, 7, 8, 9, 10, 11: begin
                    if (we !== 0 || addr !== 2) $fatal(1, "r0 load");
                    reads <= reads + 1;
                    if (dut.x_fold) folds <= folds + 1;
                end
                12: store(0);
                15: begin
                    store(32'h81ab2312);
                    if (!folds || kills != 1) $fatal(1, "folds %d kills %d", folds, kills);
                end
                16: if (we !== 0 || addr !== 30'h3fffffcb) $fatal(1, "LDPC -256");
                17: if (we !== 0 || addr !== 75) $fatal(1, "LDPC +254");
                18: if (we !== 0 || addr !== 0 || mask !== 8) $fatal(1, "signed byte");
                19: if (we !== 0 || addr !== 1 || mask !== 15) $fatal(1, "replacement word");
                20: store(32'hffffff8e); // -127 + 13
                default: $fatal(1, "extra command");
            endcase
        end
    end
    initial begin
        for (trial = 0; trial < 6; trial = trial + 1) begin
            mode = trial % 3;
            repeat (3) @(negedge clk);
            rst = 0;
            wait (commands == 21 && delay == 0); @(negedge clk);
            $display("HF memory PASS mode=%0d ldpc=%b cycles=%0d load folds=%0d kills=%0d",
                     mode, use_ldpc, cycle, folds, kills);
            rst = 1;
        end
        $finish;
    end
endmodule
`default_nettype wire
