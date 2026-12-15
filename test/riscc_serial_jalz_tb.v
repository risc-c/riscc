`default_nettype none

module riscc_serial_jalz_tb #(
    parameter integer XLEN = 16,
    parameter integer W = 4,
    parameter integer PROFILE = 0
);
    localparam integer S = XLEN / W;
    localparam integer CALL_CYCLES = (W >= 8 ? 2*S : S) + 2;
    // The last call wraps its link to zero. Carry must not enter the target.
    localparam [XLEN-1:0] START = 32'hffff_fdf8;
    localparam [15:0] RET_S7 = 16'hc7f8, STI = 16'hf8f8, RETI_S0 = 16'he8f8;

    reg clk = 0, rst = 1, irq = 0, ready = 0;
    reg [15:0] rdata = 0;
    wire valid, we;
    wire [XLEN-2:0] addr;
    wire [XLEN-1:0] fetch_pc = {addr, 1'b0};
    wire [XLEN-1:0] r0, sp, s0, s3, s7;

    always #5 clk = !clk;
    riscc_serial #(.XLEN(XLEN), .W(W), .PROFILE(PROFILE), .RESET_PC(START)) dut (
        .clk(clk), .rst(rst), .irq(irq),
        .mem_valid(valid), .mem_ready(ready), .mem_addr(addr), .mem_we(we),
        .mem_rdata(rdata), .mem_wdata(), .mem_wmask(),
        .trace_r0(r0), .trace_r7(sp), .trace_s0(s0), .trace_s3(s3), .trace_s7(s7)
    );

    function [15:0] jalz(input [8:0] target);
        jalz = {8'hbf, target[7:1], target[8]};
    endfunction

    task check_fetch(input [XLEN-1:0] expected);
        if ({valid, we, fetch_pc} !== {1'b1, 1'b0, expected})
            $fatal(1, "expected fetch %h, got %h valid=%b we=%b", expected, fetch_pc, valid, we);
    endtask

    // Drive on falling edges, from one fetch request to the next. Stalled
    // data deliberately differs from the accepted instruction.
    task step(input [XLEN-1:0] pc, input [15:0] ir, input integer stalls,
              input [XLEN-1:0] next_pc);
        integer cycles;
        begin
            repeat (stalls) begin
                check_fetch(pc);
                rdata = ~ir;
                @(negedge clk);
            end
            check_fetch(pc);
            rdata = ir;
            ready = 1;
            cycles = 0;

            do begin
                @(negedge clk);
                ready = 0;
                cycles = cycles + 1;

                if (cycles > 3*S + 2)
                    $fatal(1, "timeout at pc=%h ir=%h", pc, ir);
            end while (!valid);
            check_fetch(next_pc);
            if (ir[15:8] == 8'hbf && !irq && cycles != CALL_CYCLES)
                $fatal(1, "JALZ at %h: %0d cycles, expected %0d", pc, cycles, CALL_CYCLES);
        end
    endtask

    task check_regs(input [XLEN-1:0] link);
        if (r0 !== 'h35 || s3 !== 'h6a || sp !== 'hc0 || s7 !== link)
            $fatal(1, "pc=%h R0=%h S3=%h SP=%h S7=%h expected link=%h",
                   fetch_pc, r0, s3, sp, s7, link);
    endtask

    reg [XLEN-1:0] caller;
    integer target;
    initial begin
        repeat (3) @(negedge clk);
        rst = 0;
        step(START,   16'h8035, 0, START+2);  // LDI R0, 0x35
        step(START+2, 16'h886a, 0, START+4);  // LDI R1, 0x6a
        step(START+4, 16'hd9fb, 0, START+6);  // MTS S3, R1
        step(START+6, 16'hb8c0, 0, START+8);  // LDI SP, 0xc0
        caller = START+8;
        for (target = 0; target < 512; target = target + 2) begin
            step(caller, jalz(target), target[2:1], target);
            check_regs(caller+2);
            step(target, RET_S7, target[4:3], caller+2);
            check_regs(caller+2);
            caller = caller+2;
        end

        if (PROFILE != 0) begin
            // The previous return left S7 pointing at STI, not the interrupted call.
            step(caller, STI, 0, caller+2);
            caller = caller+2;
            irq = 1;
            step(caller, jalz('h1fe), 2, 4);
            irq = 0;
            if (s0 !== caller)
                $fatal(1, "IRQ saved S0=%h, expected %h", s0, caller);
            check_regs(caller-2);
            step(4, RETI_S0, 0, caller);
            check_regs(caller-2);
            step(caller, jalz('h1fe), 0, 'h1fe);
            check_regs(caller+2);
            step('h1fe, RET_S7, 0, caller+2);
            check_regs(caller+2);

            // JALL S7 uses the same buffer but must keep the high address bits.
            caller = caller+2;
            step(caller, XLEN == 32 ? 16'h3ff4 : 16'h3834, 1, caller+2);
            step(caller+2, 16'hfffe, 2, 'h1ffffe);
            check_regs(caller+4);
            step('h1ffffe, RET_S7, 0, caller+4);
        end
        $display("PASS serial JALZ XLEN=%0d W=%0d PROFILE=%0d", XLEN, W, PROFILE);
        $finish;
    end
endmodule

`default_nettype wire
