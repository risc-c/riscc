// Public-port RC32 HF regression. Sweep a held IRQ through the full image's
// marker (as in tools/test_irq_cycles.py), then run the extension self-check.
`timescale 1ns/1ps
`default_nettype none

module riscc_hf_tb;
    localparam [31:0] FLAG = 32'h7e00, DATA = 32'h7e20, MARKER = 32'h7ef0,
                      IRQ_ACK = 32'hfffffff4, RESULT = 32'hfffffffc;
    reg clk = 0, rst = 1;
    always #5 clk = !clk;

    integer cycle, inject_at, marker_cycle;
    reg extensions, acked, done;
    wire irq = !rst && !extensions && !acked &&
               (inject_at < 0 ? marker_cycle >= 0 : cycle >= inject_at);

    wire [30:0] imem_addr;
    wire imem_en, iflush_req;
    reg [15:0] imem_rdata;
    wire [29:0] dmem_addr;
    wire [31:0] dmem_wdata;
    wire [3:0] dmem_wmask;
    wire dmem_cyc, dmem_stb, dmem_we;
    wire [31:0] addr = {dmem_addr, 2'b00};
    integer reply_in, flush_age;
    reg [31:0] reply;
    wire dmem_stall = cycle[1:0] == 1;
    wire dmem_ack = reply_in == 1;
    wire [31:0] dmem_rdata = dmem_ack ? reply : 32'hdeadbeef;
    wire iflush_ack = flush_age == 5;

    riscc_hf dut (.*);

    reg [7:0] image [0:1023];
    reg [31:0] ram [0:8191];
    integer size;
    task automatic load_image(input string path);
        integer fd, i;
        begin
            fd = $fopen(path, "rb");
            if (!fd) $fatal(1, "Cannot open %s", path);
            size = $fread(image, fd);
            if (!size || size[0] || !$feof(fd)) $fatal(1, "Invalid image: %s", path);
            $fclose(fd);
            for (i = 0; i < size; i = i + 4)
                ram[i/4] = {image[i+3], image[i+2], image[i+1], image[i]};
        end
    endtask

    // Synchronous halfword SRAM. Keep the original instruction view until
    // invalidation completes, even after the data port has written the patch.
    reg patched, flushed;
    always @(posedge clk) begin
        if (imem_en) begin
            if (flushed || iflush_ack)
                imem_rdata <= ram[imem_addr[30:1]][16*imem_addr[0] +: 16];
            else
                imem_rdata <= {image[{imem_addr, 1'b1}], image[{imem_addr, 1'b0}]};
        end
        if (rst) begin
            flush_age <= 0;
            flushed <= 0;
        end else if (iflush_req) begin
            if (!extensions || !patched || (flushed && !iflush_ack))
                $fatal(1, "Unexpected IFLUSH at cycle %0d", cycle);
            if (iflush_ack) flushed <= 1;
            else flush_age <= flush_age + 1;
        end else begin
            if (flush_age != 0 && !flushed) $fatal(1, "IFLUSH dropped before ACK");
            flush_age <= 0;
        end
    end

    // Like riscc_test.cpp, snapshot reads and commit side effects on acceptance,
    // not on the delayed response. A reply can coincide with the next request.
    wire offer = dmem_cyc && dmem_stb;
    reg stalled;
    reg [68:0] held;
    wire [68:0] command = {addr, dmem_we, dmem_wmask, dmem_we ? dmem_wdata : 32'b0};
    integer lane, flag_writes, data_writes, data_reads;
    reg result_pending;
    always @(posedge clk) begin
        if (rst) begin
            cycle <= 0;
            marker_cycle <= -1;
            acked <= 0;
            done <= 0;
            result_pending <= 0;
            patched <= 0;
            flag_writes <= 0;
            data_writes <= 0;
            data_reads <= 0;
            reply_in <= 0;
            stalled <= 0;
        end else begin
            cycle <= cycle + 1;
            if (cycle == 5000)
                $fatal(1, "Timeout: extensions=%b irq_at=%0d fetch=%h data=%h acked=%b",
                       extensions, inject_at, {imem_addr, 1'b0}, addr, acked);
            if (stalled && (offer !== 1'b1 || command !== held))
                $fatal(1, "Stalled command changed at cycle %0d irq_at=%0d", cycle, inject_at);
            stalled <= offer && dmem_stall;
            held <= command;
            if (reply_in != 0) begin
                if (dmem_cyc !== 1'b1) $fatal(1, "CYC dropped before ACK at cycle %0d", cycle);
                reply_in <= reply_in - 1;
                if (dmem_ack && result_pending) done <= 1;
            end
            if (offer && !dmem_stall) begin
                if (reply_in > 1) $fatal(1, "Second outstanding request at cycle %0d", cycle);
                reply_in <= 1 + cycle[3:2];
                if (!dmem_we) begin
                    if (addr == IRQ_ACK) begin
                        if (!irq || flag_writes != 1) $fatal(1, "Unexpected IRQ ACK");
                        acked <= 1;
                        reply <= 1;
                    end else if (addr < size || addr == DATA || addr == FLAG) begin
                        if (addr == DATA) data_reads <= data_reads + 1;
                        reply <= ram[dmem_addr];
                    end else $fatal(1, "Unexpected read at %h", addr);
                end else if (addr == RESULT) begin
                    if ({dmem_wmask, dmem_wdata} !== {4'hf, 32'h600d})
                        $fatal(1, "Bad result %h mask=%h extensions=%b irq_at=%0d",
                               dmem_wdata, dmem_wmask, extensions, inject_at);
                    if (extensions ? !flushed :
                        (!acked || flag_writes != 2 || marker_cycle < 0 ||
                         data_writes != 3 || data_reads != 6))
                        $fatal(1, "Premature PASS: extensions=%b irq_at=%0d", extensions, inject_at);
                    result_pending <= 1;
                end else begin
                    if (extensions) begin
                        if (patched || addr >= size || (dmem_wmask !== 3 && dmem_wmask !== 12))
                            $fatal(1, "Unexpected patch at %h mask=%h", addr, dmem_wmask);
                        patched <= 1;
                    end else case (addr)
                        FLAG: begin
                            if (flag_writes > 1 || acked != flag_writes ||
                                dmem_wmask !== 4'hf || dmem_wdata !== flag_writes)
                                $fatal(1, "Bad IRQ flag write %h irq_at=%0d", dmem_wdata, inject_at);
                            flag_writes <= flag_writes + 1;
                        end
                        DATA: begin
                            case (data_writes)
                                0: if (dmem_wmask !== 4'hf || dmem_wdata !== 32'h800080a5)
                                       $fatal(1, "Bad ST");
                                1: if (dmem_wmask !== 4'h1 || dmem_wdata[7:0] !== 8'ha5)
                                       $fatal(1, "Bad STB");
                                2: if (dmem_wmask !== 4'h3 || dmem_wdata[15:0] !== 16'h80a5)
                                       $fatal(1, "Bad STH");
                                default: $fatal(1, "Repeated data store");
                            endcase
                            data_writes <= data_writes + 1;
                        end
                        MARKER: begin
                            if (marker_cycle >= 0 || dmem_wmask !== 4'h3 || dmem_wdata[15:0] !== 0)
                                $fatal(1, "Bad IRQ marker");
                            marker_cycle <= cycle;
                        end
                        default: $fatal(1, "Unexpected write at %h", addr);
                    endcase
                    for (lane = 0; lane < 4; lane = lane + 1)
                        if (dmem_wmask[lane]) ram[dmem_addr][8*lane +: 8] <= dmem_wdata[8*lane +: 8];
                end
            end
        end
    end

    task automatic run(input integer irq_at);
        begin
            inject_at = irq_at;
            repeat (5) @(negedge clk);
            rst = 0;
            while (!done) @(negedge clk);
            rst = 1;
        end
    endtask

    string isa_path, ext_path;
    integer last_cycle, n;
    initial begin
        if (!$value$plusargs("isa=%s", isa_path) || !$value$plusargs("ext=%s", ext_path))
            $fatal(1, "Expected +isa=<rc32-full-isa-irq.bin> +ext=<hf.bin>");
        extensions = 0;
        load_image(isa_path);
        run(-1);
        last_cycle = marker_cycle;
        for (n = 0; n <= last_cycle; n = n + 1) run(n);
        $display("HF RC32 Full IRQ PASS: marker and cycles 0..%0d", last_cycle);
        extensions = 1;
        load_image(ext_path);
        run(-1);
        $display("HF MULLHU/ADDS/VSH/IFLUSH PASS");
        $finish;
    end
endmodule

`default_nettype wire
