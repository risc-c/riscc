// Exercise the real prediction path: no preloaded rows or forced internal state.
`timescale 1ns/1ps
`default_nettype none
module riscc_hf_flow_tb;
    reg clk = 0, rst = 1;
    always #5 clk = !clk;
    initial begin
        repeat (4) @(negedge clk);
        rst = 0;
    end
    wire [30:0] imem_addr;
    wire imem_en, iflush_req, dmem_we, dmem_stb, dmem_cyc;
    wire [29:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [3:0] dmem_wmask;
    reg [15:0] imem_rdata;
    riscc_hf dut (
        .clk(clk), .rst(rst), .irq(1'b0), .iflush_req(iflush_req), .iflush_ack(1'b1),
        .imem_addr(imem_addr), .imem_en(imem_en), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wmask(dmem_wmask),
        .dmem_we(dmem_we), .dmem_stb(dmem_stb), .dmem_cyc(dmem_cyc),
        .dmem_rdata(32'h7ffffffc), .dmem_stall(1'b0), .dmem_ack(dmem_stb));

    // The high subroutine aliases the first loop's fold in all low tag bits.
    // Alternate calls from two sites so a stale last-return target is wrong.
    always @(posedge clk) if (imem_en) case (imem_addr)
        0: imem_rdata <= 16'h8800; // LDI r1,0
        1: imem_rdata <= 16'h8007; // LDI r0,7
        2: imem_rdata <= 16'h4101; // ST r0,[r1]
        3: imem_rdata <= 16'h82ff; // ADDI r0,-1
        4: imem_rdata <= 16'h8ffb; // BNEZ 2; wrong path on exit is a store
        5: imem_rdata <= 16'h9004; // LDI r2,4
        6, 8: imem_rdata <= 16'h3874; // JALL S7,0x10006
        7, 9: imem_rdata <= 16'h0006;
        10: imem_rdata <= 16'h92ff; // ADDI r2,-1
        11: imem_rdata <= 16'h9300; // CMPI r2,0
        12: imem_rdata <= 16'h8ff3; // BNEZ 6
        13: imem_rdata <= 16'hbf20; // JALZ 16; discard the sequential store
        14: imem_rdata <= 16'h4101;
        16, 18: imem_rdata <= 16'h1834; // JALL S3,0x60 from two sites
        17, 19: imem_rdata <= 16'h0060;
        // Overwrite the architectural link before revisiting the warm RET.
        // Its stale prediction must not let the store at PC 22 issue.
        20: imem_rdata <= 16'h3874; // JALL S7,0x10010
        21: imem_rdata <= 16'h0010;
        22: imem_rdata <= 16'h4101;
        // Fold PC 32 into PC 31 across a tag boundary. Keep the saved
        // zero flag set at lookup so loop exit must rewrite the row.
        24: imem_rdata <= 16'h9008; // LDI r2,8
        25: imem_rdata <= 16'h92ff; // ADDI r2,-1
        26: imem_rdata <= 16'h8000; // LDI r0,0
        27, 28, 29, 30: imem_rdata <= 16'h8a00; // ADDI r1,0
        31: imem_rdata <= 16'hc201; // ADD r0,r2,r1
        32: imem_rdata <= 16'h8ff1; // BNEZ 25
        33: imem_rdata <= 16'h8063; // LDI r0,99
        34, 96: imem_rdata <= 16'hd8f8; // IFLUSH before and after the fill
        // Fold both ways across the 2 GiB boundary: both upper tag
        // bits change, but each branch still has an eight-bit offset.
        35: imem_rdata <= 16'h8008; // LDI r0,8
        36: imem_rdata <= 16'h5900; // LD r3,[r1]
        37: imem_rdata <= 16'hc3f9; // JR r3
        'h3ffffffe: imem_rdata <= 16'h82ff; // ADDI r0,-1
        'h3fffffff: imem_rdata <= 16'h8f60; // BNEZ forward
        'h40000030: imem_rdata <= 16'h8a00; // ADDI r1,0
        'h40000031: imem_rdata <= 16'h8f99; // BNEZ backward
        'h40000000: imem_rdata <= 16'h8063; // LDI r0,99
        'h40000001: imem_rdata <= 16'hd8f8; // IFLUSH
        'h40000002: imem_rdata <= 16'hbf80; // JALZ 64
        97: imem_rdata <= 16'h4105; // ST r0,[r1+4]
        // A false hint must replay the jump itself, not apply its displacement.
        'h8003: imem_rdata <= 16'ha702; // JMP8 to 0x1000a
        'h8008: imem_rdata <= 16'h9830; // LDI r3,48
        'h8009: imem_rdata <= 16'hfbfb; // MTS S7,r3
        'h800a: imem_rdata <= 16'ha7f9; // JMP8 to RET S7 at 0x1000e
        48, 49: imem_rdata <= 16'h8a00; // ADDI r1,0
        50: imem_rdata <= 16'hc3f8; // RET S3
        'h8004, 'h8005, 'h8006: imem_rdata <= 16'h8a00; // ADDI r1,0
        'h8007: imem_rdata <= 16'hc7f8; // RET S7
        default: begin
            // Consecutive JALZ sites in one aligned block exercise every BTB row.
            if (imem_addr >= 64 && imem_addr < 96)
                imem_rdata <= {8'hbf, imem_addr[6:0] + 7'd1, 1'b0};
            else
                imem_rdata <= 16'ha7ff; // JMP8 .
        end
    endcase

    localparam CALL_COUNT = 11;
    reg check_repair = 0, repaired = 0;
    reg check_replay = 0, replayed = 0;
    reg s3_hit = 0, stale_link = 0;
    reg [1:0] cold_pipe = 0;
    reg [30:0] cold_target, encoded_target;
    reg cold_long = 0, cold_short = 0;
    reg [31:0] expected_valid;
    reg flushed_full = 0;
    integer forward_folds = 0, backward_folds = 0;
    // Track the architectural key independently of the pipelined row index.
    // Fold verification can write confidence without rewriting the row.
    reg [30:0] last_pc, update_pc;
    always @(posedge clk) if (!rst) begin
        if (dut.finish) last_pc <= dut.x_pc;
        if (dut.finish && dut.x_fold) begin
            if (dut.x_pc == 'h3ffffffe) forward_folds <= forward_folds + 1;
            if (dut.x_pc == 'h40000030) backward_folds <= backward_folds + 1;
        end
        update_pc <= dut.train && dut.jump && !(dut.x_long && dut.x_cc == 0 && dut.previous_valid)
                     ? dut.x_pc : last_pc;
        if (dut.confirm && dut.put_index !== dut.btb_index(update_pc[9:0]))
            $fatal(1, "BTB update index disagrees with PC %h", update_pc);
        if (dut.put && dut.put_row[63:38] !== update_pc[30:5])
            $fatal(1, "BTB update tag disagrees with PC %h", update_pc);
    end
    always @(posedge clk) begin
        if (rst || dut.flush_done) expected_valid <= 0;
        else if (dut.put) expected_valid[dut.put_index] <= 1;
    end
    always @(posedge clk) if (!rst) begin
        if (dut.valid !== expected_valid)
            $fatal(1, "BTB valid bitmap %h expected %h", dut.valid, expected_valid);
        if (dut.flush_done && dut.x_pc == 96) begin
            if (dut.valid !== 32'hffffffff) $fatal(1, "Incomplete BTB fill: %h", dut.valid);
            flushed_full <= 1;
        end
        if (imem_en && dut.next_index !== dut.btb_index(imem_addr[9:0]))
            $fatal(1, "BTB lookup disagrees with fetch PC %h", imem_addr);
        if (dut.d_valid && dut.d_index !== dut.btb_index(dut.d_pc[9:0]))
            $fatal(1, "Decode row disagrees with PC %h", dut.d_pc);
        if (dut.x_valid && dut.x_index !== dut.btb_index(dut.x_pc[9:0]))
            $fatal(1, "Execute row disagrees with PC %h", dut.x_pc);
        if (dut.d_valid && !dut.recover && dut.d_present !== dut.valid[dut.d_index])
            $fatal(1, "Stale BTB valid bit at PC %h", dut.d_pc);
        check_replay <= dut.replay && dut.x_pc == 'h8003;
        if (check_replay) begin
            if (imem_en !== 1 || imem_addr !== 'h8003)
                $fatal(1, "Incorrect jump replay at PC %h", imem_addr);
            replayed <= 1;
        end
        check_repair <= dut.wrong_fold && dut.x_pc == 25;
        if (check_repair) begin
            if (imem_en !== 1 || imem_addr !== 33 || dut.put !== 1 || dut.put_index !== dut.btb_index(31) ||
                dut.put_row[63:38] !== 0 || dut.put_row[37:7] !== 25)
                $fatal(1, "Fold repair: fetch=%h put=%b index=%h row=%h", imem_addr, dut.put, dut.put_index, dut.put_row);
            repaired <= 1;
        end
        if (dut.finish && dut.x_pc == 50 && dut.x_ret && dut.x_hit && !dut.redirect)
            s3_hit <= 1;
        if (dut.finish && dut.x_ret && dut.destination == 24) begin
            if (!dut.x_hit || !dut.redirect || dut.d_pc !== 22)
                $fatal(1, "Incorrect stale-link recovery");
            stale_link <= 1;
        end
        cold_pipe <= {cold_pipe[0], dut.finish && !dut.x_hit && dut.direct};
        if (dut.finish && !dut.x_hit && dut.direct) begin
            // Check the encoded target independently of the fetched PC used for training.
            case (dut.x_pc)
                6, 8: encoded_target = 31'h8003;
                13: encoded_target = 16;
                16, 18: encoded_target = 48;
                20: encoded_target = 31'h8008;
                'h40000002: encoded_target = 64;
                default: begin
                    if (dut.x_pc < 64 || dut.x_pc >= 96) $fatal(1, "Unexpected cold jump at %h", dut.x_pc);
                    encoded_target = dut.x_pc + 1;
                end
            endcase
            if (dut.redirect || dut.f_pc !== encoded_target || dut.destination !== encoded_target)
                $fatal(1, "Cold direct target not fetched in Decode at PC %h", dut.x_pc);
            cold_target <= encoded_target;
            if (dut.x_long) cold_long <= 1;
            if (dut.x_jalz) cold_short <= 1;
        end
        // A partial BTB alias can force replay, but must reach X on time.
        if (cold_pipe[0] && dut.x_valid) $fatal(1, "Issued discarded halfword");
        if (cold_pipe[1] && (!dut.x_valid || dut.x_pc !== cold_target))
            $fatal(1, "Cold jump did not reach X after one empty slot");
    end

    integer cycle = 0, stores = 0, calls = 0, returns = 0, folded = 0;
    integer warm_calls = 0, ras_hits = 0, killed = 0;
    reg preceding = 0;
    always @(posedge clk) if (!rst) begin
        cycle <= cycle + 1;
        if (cycle > 400) $fatal(1, "HF prediction timeout");
        preceding <= dut.finish && dut.x_pc == 3;
        if (dut.finish && dut.x_pc == 2 && preceding) folded <= folded + 1;
        if (dut.wrong_fold && dut.x_pc == 2) begin
            if (dmem_cyc || dmem_stb) $fatal(1, "Wrong-path store");
            killed <= killed + 1;
        end
        if (dut.finish && dut.x_long) begin
            calls <= calls + 1;
            if (dut.x_hit && !dut.redirect) warm_calls <= warm_calls + 1;
        end
        if (dut.finish && dut.x_ret) begin
            returns <= returns + 1;
            if (dut.x_hit && !dut.redirect) ras_hits <= ras_hits + 1;
        end
        if (dmem_stb && dut.x_pc == 36) begin
            if (!dmem_cyc || dmem_we || dmem_addr !== 0 || dmem_wmask !== 15)
                $fatal(1, "Bad indirect jump target load");
        end else if (dmem_stb) begin
            if (!dmem_cyc || !dmem_we || dmem_wmask !== 15) $fatal(1, "Unexpected bus command");
            if (dmem_addr == 0) begin
                if (dmem_wdata !== 7-stores || stores >= 7) $fatal(1, "Bad loop store");
                stores <= stores + 1;
            end else begin
                if (!flushed_full || dut.valid !== 0) $fatal(1, "BTB not empty after IFLUSH");
                if (!cold_long || !cold_short) $fatal(1, "Missing cold direct transfer");
                if (!s3_hit) $fatal(1, "No predicted S3 return");
                if (!stale_link) $fatal(1, "Missing stale-link return");
                if (!replayed) $fatal(1, "Missing jump replay");
                if (forward_folds < 4 || backward_folds < 4)
                    $fatal(1, "Missing high-tag folds: %d forward, %d backward", forward_folds, backward_folds);
                if (!repaired) $fatal(1, "Missing cross-tag fold repair");
                if (dmem_addr !== 1 || dmem_wdata !== 99 || stores != 7 || killed != 1 ||
                    !folded || !warm_calls || !ras_hits || calls != CALL_COUNT || returns != CALL_COUNT)
                    $fatal(1, "stores=%d killed=%d folds=%d calls=%d warm=%d returns=%d ras=%d",
                        stores, killed, folded, calls, warm_calls, returns, ras_hits);
                $display("HF flow PASS: zero-slot folds=%0d killed stores=%0d warm calls=%0d predicted returns=%0d",
                    folded, killed, warm_calls, ras_hits);
                $finish;
            end
        end
    end
endmodule
`default_nettype wire
