// One simulation time unit is half a 50 MHz clock. Resolve open-drain
// signals at the pads, not through a model of the CPU's MMIO registers.
`default_nettype none
module nano_edid_tb;
    bit clk, hpd, stretch, drive_sda;
    wire scl_release, sda_release, tx, led;
    wire scl = scl_release && !stretch;
    wire sda = sda_release && !drive_sda;
    nano_edid_system dut(.*);
    always #1 clk = ~clk;
    byte unsigned edid[128];
    int received;
    localparam int STACK_TOP = 960 * 2;
    int peak_stack;
    bit sp_initialized;

    // Sample completed r6 writes, including frames that never touch RAM.
    always @(posedge clk) begin
        if (dut.cpu.write_bit && !dut.cpu.store_data && dut.cpu.last && dut.cpu.rd == 6) begin
            int sp;
            sp = int'(dut.cpu.stage_d);
            // Startup builds SP with LUI followed by ORI.
            if (!sp_initialized)
                sp_initialized <= sp == STACK_TOP;
            else begin
                if (sp[0] || sp > STACK_TOP || sp < STACK_TOP - `EDID_MIN_STACK)
                    $fatal(1, "SP %h outside aligned %0d-byte stack", sp, `EDID_MIN_STACK);
                if (STACK_TOP - sp > peak_stack)
                    peak_stack <= STACK_TOP - sp;
            end
        end
    end

    initial #300000000 $fatal(1, "timeout: LED=%b UART bytes=%0d", led, received);
    always @(posedge clk) begin
        if (dut.cpu.mem_valid && dut.cpu.mem_addr != 15'h4000)
            $fatal(1, "unexpected external access %h", {dut.cpu.mem_addr, 1'b0});
        if ((!scl_release || !sda_release) && (!led || !tx))
            $fatal(1, "DDC drive without activity LED or with UART active");
        if (!tx && led) $fatal(1, "LED active during UART output");
    end

    // Firmware promises 5 us per half-period. Measure the bus after stretching,
    // starting at the first falling edge to skip the initial idle level.
    localparam time MIN_SCL_HALF = 500; // 10 ns per simulation time unit
    time min_low = '1, min_high = '1;
    initial begin
        time fall, rise;
        @(negedge scl);
        forever begin
            fall = $time;
            @(posedge scl);
            rise = $time;
            if (rise - fall < MIN_SCL_HALF)
                $fatal(1, "SCL low for only %0d ns", (rise - fall) * 10);
            if (rise - fall < min_low) min_low = rise - fall;
            @(negedge scl);
            if ($time - rise < MIN_SCL_HALF)
                $fatal(1, "SCL high for only %0d ns", ($time - rise) * 10);
            if ($time - rise < min_high) min_high = $time - rise;
        end
    end

    // The banner begins with CR, whose low bit ends the start pulse.
    initial begin
        time start_bit;

        @(negedge tx);
        start_bit = $time;
        @(posedge tx);
        $display("UART clocks/bit: %0d", ($time - start_bit) / 2);
        if ($time - start_bit != 2 * 435)
            $fatal(1, "unexpected UART bit period");
    end

    task automatic uart(input byte unsigned expected);
        byte unsigned value;
        @(negedge tx);
        #434;
        if (tx) $fatal(1, "short start bit");
        for (int i = 0; i < 8; ++i) begin
            #868;
            value[i] = tx;
        end
        #868;
        if (!tx || value != expected)
            $fatal(1, "UART byte %0d: expected %h, got %h stop=%b", received, expected, value, tx);
        ++received;
    endtask

    task automatic message(input string expected);
        for (int i = 0; i < expected.len(); ++i) uart(expected[i]);
    endtask

    task automatic banner;
        message("\r\nRC16 Nano EDID Reader\r\n");
    endtask

    task automatic start_condition;
        @(negedge sda);
        if (!scl) $fatal(1, "missing START");
        @(negedge scl);
    endtask

    task automatic command(input byte unsigned expected, input bit ack);
        byte unsigned value;
        for (int i = 7; i >= 0; --i) begin
            @(posedge scl);
            value[i] = sda;
            @(negedge scl);
        end
        if (value != expected) $fatal(1, "DDC expected %h got %h", expected, value);
        drive_sda = ack;
        @(posedge scl);
        if (!sda_release) $fatal(1, "master did not release SDA for ACK");
        @(negedge scl);
        drive_sda = 0;
    endtask

    task automatic stop_condition;
        @(posedge scl);
        if (sda) $fatal(1, "expected SDA low before STOP");
        @(posedge sda);
        if (!scl) $fatal(1, "missing STOP");
    endtask

    task automatic stuck_sda(input int release_on);
        drive_sda = 1;
        for (int i = 1; i <= 9; ++i) begin
            @(negedge scl);
            if (i == release_on) drive_sda = 0;
            @(posedge scl);
            if (!sda_release) $fatal(1, "master drove SDA during recovery clock %0d", i);
            if (i == release_on) break;
        end
        // The next clock must be STOP, even if the monitor never let go.
        @(posedge scl);
        if (sda_release) $fatal(1, "missing recovery STOP");
        @(posedge sda_release);
        if (!scl) $fatal(1, "recovery STOP with SCL low");
        drive_sda = 0;
        message("DDC error\r\n");
    endtask

    task automatic read_block;
        start_condition();
        command('ha0, 1);
        command(0, 1);
        start_condition();
        command('ha1, 1);
        for (int n = 0; n < 128; ++n) begin
            for (int i = 7; i >= 0; --i) begin
                drive_sda = !edid[n][i];
                if (n == 8 && i == 6) begin
                    stretch = 1;
                    wait (scl_release);
                    #10000;
                    if (!scl_release) $fatal(1, "ignored clock stretch");
                    stretch = 0;
                end
                wait (scl);
                if (!sda_release) $fatal(1, "master driving read data byte=%0d bit=%0d", n, i);
                @(negedge scl);
            end
            drive_sda = 0;
            @(posedge scl);
            if (sda != (n == 127)) $fatal(1, "wrong ACK at byte %0d", n);
            @(negedge scl);
        end
        stop_condition();
    endtask

    initial begin
        for (int i = 0; i < 128; ++i) edid[i] = 0;
        for (int i = 1; i < 7; ++i) edid[i] = 'hff;
        edid[8] = 'h10; edid[9] = 'hac; // DEL
        edid[10] = 'h34; edid[11] = 'h12;
        edid[18] = 1; edid[19] = 4;
        edid[54] = 1; // First detailed timing: 1920 x 1080
        edid[56] = 'h80; edid[58] = 'h71;
        edid[59] = 'h38; edid[61] = 'h40;
        edid[75] = 'hfc;
        edid[77] = "L"; edid[78] = "C"; edid[79] = "D"; edid[80] = 10;
        for (int i = 0; i < 127; ++i) edid[127] -= edid[i];
        #1;
        if (!tx || !scl || !sda) $fatal(1, "invalid power-up pin state");
        banner();
        if (led || !scl || !sda) $fatal(1, "not idle");
        hpd = 1;
        start_condition();
        command('ha0, 0);
        stop_condition();
        message("DDC error\r\n");
        hpd = 0;
        banner();
        stretch = 1;
        hpd = 1;
        message("DDC error\r\n");
        if (!scl_release || !sda_release) $fatal(1, "stuck SCL did not time out");
        stretch = 0;
        banner();
        stuck_sda(0); // Held through all nine clocks and STOP.
        banner();
        stuck_sda(3);
        banner();
        edid[127] ^= 1;
        read_block();
        message("Bad EDID\r\n");

        banner();
        edid[127] ^= 1;
        edid[1] -= 1;
        edid[127] += 1; // malformed header with a valid checksum
        read_block();
        message("Bad EDID\r\n");

        edid[1] += 1;
        edid[127] -= 1;
        // A terminal opened after the first dump must see another full read.
        repeat (2) begin
            banner();
            read_block();
            $display("EDID read complete at %0d clocks", $time / 2);
            message("EDID OK DEL 1234 LCD\r\nFirst timing: 1920x1080\r\n");

            for (int i = 0; i < 128; ++i) begin
                string pair = $sformatf("%02x", edid[i]);
                message(pair.toupper());
                if (i % 16 == 15) message("\r\n");
                else uart(" ");
            end
            // Move the timing to descriptor four without changing the checksum.
            for (int i = 0; i < 18; ++i) begin
                edid[108+i] = edid[54+i];
                edid[54+i] = 0;
            end
        end
        #100000;
        hpd = 0;
        message("Disconnected\r\n");
        banner();
        #100000;
        if (led || !scl || !sda) $fatal(1, "DDC active after disconnect");
        hpd = 1;
        start_condition();
        command('ha0, 1);
        if (peak_stack == 0) $fatal(1, "no stack use observed");
        $display("Peak stack: %0d of %0d reserved bytes", peak_stack, `EDID_MIN_STACK);
        $display("Minimum SCL low/high: %0d/%0d ns", min_low * 10, min_high * 10);
        $display("PASS Nano EDID: NACK, timeout, stretch, SDA recovery, header, checksum, timing descriptors, retry, repeat, hotplug, %0d UART bytes", received);
        $finish;
    end
endmodule
`default_nettype wire
