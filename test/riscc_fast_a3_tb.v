// Cycle-by-cycle comparison on the same Wishbone responses and interrupts.
// The atom models below are functional subsets, not Quartus simulation libraries.
`default_nettype none
module riscc_fast_a3_tb (
    input wire clk, rst, irq,
    output wire [29:0] mem_addr,
    input wire [31:0] mem_rdata,
    output wire [31:0] mem_wdata,
    output wire [3:0] mem_wmask,
    output wire mem_we, mem_cyc, mem_stb,
    input wire mem_stall, mem_ack
);
    wire [29:0] addr;
    wire [31:0] data;
    wire [3:0] mask;
    wire we, cyc, stb;

    riscc_fast_a3_native dut (.*);
    riscc_fast #(.XLEN(32)) golden (
        .mem_addr(addr), .mem_wdata(data), .mem_wmask(mask),
        .mem_we(we), .mem_cyc(cyc), .mem_stb(stb), .*
    );

    reg previous_write;
    reg [35:0] previous_data;
    always @(posedge clk) begin
        previous_write <= !rst && golden.rf_we;
        previous_data <= {golden.rf_waddr, golden.rf_wdata};
        if (!rst) begin
            if ({cyc, stb} !== {mem_cyc, mem_stb} ||
                (stb && ({addr, mask, we} !== {mem_addr, mem_wmask, mem_we} ||
                         (we && data !== mem_wdata))))
                $fatal(1, "Bus mismatch at PC %h", golden.x_pc_q);
            if ({golden.rf_we, golden.commit_valid, golden.take_irq} !==
                {dut.rf_we, dut.commit_valid, dut.take_irq} ||
                (dut.commit_valid && golden.x_pc_q !== dut.f_pc_q - 31'd1))
                $fatal(1, "Retirement mismatch at PC %h", golden.x_pc_q);
            if (dut.rf_we && {golden.rf_waddr, golden.rf_wdata} !== {dut.rf_waddr, dut.rf_wdata})
                $fatal(1, "Write mismatch at PC %h", golden.x_pc_q);
            if (previous_write !== dut.w_valid ||
                (previous_write && previous_data !== {dut.w_addr, dut.w_data}))
                $fatal(1, "Delayed write mismatch at PC %h", golden.x_pc_q);
        end
    end

    // The product-to-W timing exception requires two clocks after the last
    // capture. A stalled first step may capture the same operands again.
    reg [1:0] mul_age;
    reg [63:0] operands;
    reg sampled, last_capture;
    always @(posedge clk) begin
        last_capture <= dut.low_mac.ena[0] || dut.high_mac.ena[0];
        if (!rst && {dut.low_mac.ena[0], dut.high_mac.ena[0]} !== {2{dut.again}})
            $fatal(1, "DSP input enables disagree with multiply stage");
        mul_age <= {mul_age[0], !rst && dut.valid && dut.op_mul && !dut.take_irq && !dut.rf_we};
        if (rst || dut.d_issue) sampled <= 0;
        else if (dut.valid && dut.op_mul && !dut.take_irq && dut.again) begin
            operands <= {dut.ra, dut.rb};
            sampled <= 1;
        end
        if (!rst && dut.rf_we && dut.op_mul && !dut.take_irq &&
            (!sampled || mul_age != 2'b11 || operands !== {dut.ra, dut.rb} ||
             dut.low_mac.ena[0] || dut.high_mac.ena[0] || last_capture))
            $fatal(1, "Multiply capture interval violated at PC %h", golden.x_pc_q);
    end
endmodule

module tennm_mac #(
    parameter string operation_mode = "", ax_clken = "", ay_scan_in_clken = "",
              bx_clken = "", by_clken = "", second_pipeline_clken = "no_reg",
    parameter integer ax_width = 18, ay_scan_in_width = 18, bx_width = 18, by_width = 18
) (
    input wire clk, sub, negate, accumulate, loadconst,
    input wire [2:0] ena,
    input wire [1:0] clr,
    input wire [ax_width-1:0] ax,
    input wire [ay_scan_in_width-1:0] ay,
    input wire [bx_width-1:0] bx,
    input wire [by_width-1:0] by,
    output wire [63:0] resulta
);
    localparam TWO = operation_mode == "m18x18_sumof2";
    localparam BITS = TWO ? 5 : 27;
    initial if (ax_clken != "0" || ay_scan_in_clken != "0" ||
                second_pipeline_clken != "no_reg" ||
                ax_width != BITS || ay_scan_in_width != BITS ||
                (TWO ? (bx_clken != "0" || by_clken != "0" || bx_width != BITS || by_width != BITS) :
                       operation_mode != "m27x27"))
        $fatal(1, "Unsupported Fast A3 MAC configuration");
    reg [ax_width-1:0] ax_q;
    reg [ay_scan_in_width-1:0] ay_q;
    reg [bx_width-1:0] bx_q;
    reg [by_width-1:0] by_q;
    always @(posedge clk) begin
        if (|clr || sub || negate || accumulate || loadconst)
            $fatal(1, "Unsupported Fast A3 MAC control");
        if (ena[0]) begin
            ax_q <= ax;
            ay_q <= ay;
            bx_q <= bx;
            by_q <= by;
        end
    end
    assign resulta = ax_q * ay_q + (TWO ? bx_q * by_q : 64'b0);
endmodule

module tennm_mlab_cell #(
    parameter integer address_width = 0, data_width = 0, first_bit_number = 0,
                      first_address = 0, last_address = 0, logical_ram_depth = 0, logical_ram_width = 0,
    parameter logical_ram_name = "", mixed_port_feed_through_mode = ""
) (
    input wire clk0, ena0, portabyteenamasks, portadatain,
    input wire [3:0] portaaddr, portbaddr,
    output wire portbdataout
);
    initial if (address_width != 4 || data_width != 1 || first_address != 0 || last_address != 15 ||
                logical_ram_depth != 16 || logical_ram_width != 32 || first_bit_number > 31 ||
                mixed_port_feed_through_mode != "dont care")
        $fatal(1, "Unsupported Fast A3 MLAB configuration");
    reg [15:0] bank;
    always @(posedge clk0)
        if (ena0 && portabyteenamasks) bank[portaaddr] <= portadatain;
    assign portbdataout = bank[portbaddr];
endmodule

module tennm_lcell_comb #(parameter [63:0] lut_mask = 0) (
    input wire dataa, datab, datac, datad, datae, dataf, cin,
    output wire combout, sumout, cout
);
    wire [3:0] index = {datad, datac, datab, dataa};
    wire propagate = lut_mask[{2'b00, index}];
    assign combout = lut_mask[{dataf, datae, index}];
    assign sumout = propagate ^ cin;
    assign cout = propagate ? cin : lut_mask[{2'b01, index}];
endmodule

module tennm_ff(input wire clk, ena, clrn, sclr, d, output reg q);
    always @(posedge clk) begin
        if (!clrn) $fatal(1, "Fast A3 does not use asynchronous clear");
        if (ena) q <= sclr ? 1'b0 : d;
    end
endmodule
`default_nettype wire
