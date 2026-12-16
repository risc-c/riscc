`default_nettype none
module riscc_nano_ecp5_ram_tb;
    reg clk = 0, rst = 1, ready = 0;
    reg [15:0] rdata;
    wire valid, we;
    wire [14:0] addr;
    wire [1:0] mask;
    wire [15:0] wdata;
    localparam [15359:0] IMAGE =
`include "nano-ram.vh"
    ;
    riscc_nano_ecp5_ram #(.INIT(IMAGE)) cpu(
        .clk(clk), .rst(rst), .irq(1'b0), .mem_addr(addr), .mem_rdata(rdata),
        .mem_wdata(wdata), .mem_wmask(mask), .mem_we(we),
        .mem_valid(valid), .mem_ready(ready));
    always #5 clk = ~clk;
    initial #40000 $fatal(1, "timeout");
    always @(posedge clk) begin
        if (rst && (valid !== 0 || we !== 0)) $fatal(1, "request in reset");
        if (valid && addr < 15'h3c0) $fatal(1, "local request on bus");
    end

    // Every request, including instruction fetch, must survive wait states.
    task access;
        input [15:0] byte_addr;
        input write;
        input [1:0] lanes;
        input [15:0] data;
        begin
            while (!valid) @(negedge clk);
            repeat (4) begin
                if ({valid,addr,we,mask} !== {1'b1,byte_addr[15:1],write,lanes} ||
                        (write && wdata !== data))
                    $fatal(1, "expected %h we=%b mask=%b data=%h, got %h we=%b mask=%b data=%h",
                        byte_addr,write,lanes,data,{addr,1'b0},we,mask,wdata);
                @(negedge clk);
            end
            rdata = data;
            ready = 1;
            @(negedge clk);
            ready = 0;
            rdata = 16'hxxxx;
            if (valid !== 0) $fatal(1, "duplicate transaction");
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);
        rst = 0;
        // Cancel an unaccepted write, then boot again from the same RAM.
        wait (valid && we);
        @(negedge clk);
        rst = 1;
        repeat (2) @(negedge clk);
        rst = 0;
        access(16'h0780, 1, 3, 16'ha53c);
        access(16'h0780, 1, 1, 16'h5a5a);
        access(16'h0781, 1, 2, 16'h9898);
        access(16'h0781, 0, 2, 16'hbdxx);
        access(16'h0780, 0, 1, 16'hxx9b);
        access(16'h0780, 0, 3, 16'hfffa);
        // Force all high PC bits through the scratch row. The load must
        // preserve that row while the bus response uses the same EBR.
        access(16'h0780, 0, 3, 16'hc4f9); // JALR r0, r4
        access(16'hfffa, 0, 3, 16'h6201); // ST r4, [r2+0]
        access(16'h0780, 1, 3, 16'hfffa);
        access(16'hfffc, 0, 3, 16'h6200); // LD r4, [r2+0]
        access(16'h0780, 0, 3, 16'h1234);
        access(16'hfffe, 0, 3, 16'hc7f9); // JALR r0, r7
        access(16'hfffe, 1, 3, 16'h005a);
        access(16'hfffe, 1, 3, 16'h1234);
        access(16'hfffe, 1, 3, 16'h009b);
        access(16'hfffe, 1, 3, 16'h00bd);
        access(16'hfffe, 1, 3, 16'h0780);
        $display("PASS Nano ECP5 RAM: boot, reset, byte lanes, code/data boundary, high PC, stalled MMIO");
        $finish;
    end
endmodule
`default_nettype wire
