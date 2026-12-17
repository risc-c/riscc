`default_nettype none
module icepi_nano_edid (
    input wire clk, gpdi_hpd,
    inout wire gpdi_sck, gpdi_sda,
    output wire usb_tx,
    output wire [0:0] led
);
    wire scl, sda, scl_release, sda_release;
    TRELLIS_IO #(.DIR("BIDIR")) clock_pad (
        .B(gpdi_sck), .I(1'b0), .T(scl_release), .O(scl));
    TRELLIS_IO #(.DIR("BIDIR")) data_pad (
        .B(gpdi_sda), .I(1'b0), .T(sda_release), .O(sda));
    nano_edid_system system (
        .clk(clk), .hpd(gpdi_hpd),
        .scl(scl), .sda(sda), .scl_release(scl_release), .sda_release(sda_release),
        .tx(usb_tx), .led(led)
    );
endmodule

module nano_edid_system (
    input wire clk, hpd, scl, sda,
    output wire scl_release, sda_release, tx, led
);
    localparam [15359:0] IMAGE =
`include "nano_edid.vh"
    ;
    wire [2:0] pad = {hpd, scl, sda};
    wire [2:0] pins;
    wire [3:0] gpio;
    reg startup = 1'b1;
    wire [15:0] data;
    wire we;
    assign {led, scl_release, sda_release, tx} = gpio;

    // DDC input and tristate registers share the pad clock enable. Each
    // store samples the old bus levels; HPD samples continuously. Only the
    // synchronous EBR scratch write consumes the input registers.
    genvar i;
    generate for (i = 0; i < 3; i = i+1) begin : inputs
        (* syn_useioff = 1, ioff_dir = "input" *)
        TRELLIS_FF #(.CEMUX("CE")) capture(
            .CLK(clk), .LSR(1'b0), .CE(i == 2 ? 1'b1 : we), .DI(pad[i]), .M(), .Q(pins[i]));
    end endgenerate

    // Nano RAM asserts mem_we only for external stores. No address decode.
    generate for (i = 0; i < 4; i = i+1) begin : outputs
        (* syn_useioff = 1, ioff_dir = "output" *)
        TRELLIS_FF #(.REGSET(i == 3 ? "RESET" : "SET"), .CEMUX("CE")) drive(
            .CLK(clk), .LSR(1'b0), .CE(we), .DI(data[i]), .M(), .Q(gpio[i]));
    end endgenerate

    always @(posedge clk) startup <= 1'b0;

    // Hold the sequencer in reset for the first EBR fetch.
    riscc_nano_ecp5_ram #(.INIT(IMAGE)) cpu (
        .clk(clk), .rst(startup), .irq(1'b0),
        .mem_valid(), .mem_ready(1'b1), .mem_we(we),
        .mem_addr(), .mem_wdata(data), .mem_wmask(), .mem_rdata({13'b0, pins})
    );
endmodule
`default_nettype wire
