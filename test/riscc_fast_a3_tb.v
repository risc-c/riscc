// Check Fast A3 writeback and DSP timing in both the program and pipeline fixtures.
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
    riscc_fast_a3 dut (.*);
endmodule

bind riscc_fast_a3 riscc_fast_a3_checks checks (
    .mac_enable({low_mac.ena[0], high_mac.ena[0]}), .*
);

module riscc_fast_a3_checks (
    input wire clk, rst, mem_cyc, mem_stb, mem_we, mem_stall, mem_ack,
    input wire [31:0] mem_rdata, rf_wdata, write_data, ra, rb,
    input wire [3:0] mem_wmask, rf_waddr, w_addr,
    input wire [30:0] f_pc_q,
    input wire [1:0] mac_enable,
    input wire data_request, op_signed, op_mul, valid, take_irq, again,
    input wire rf_we, w_valid, live_load, w_drain, commit_valid, d_issue
);
    // ACK belongs to the previous request when the bus turns over. Check
    // the physical RF write against the accepted lanes, not X's raw data.
    wire accept = mem_cyc && mem_stb && !mem_stall;
    wire new_load = accept && data_request && !mem_we;
    reg outstanding, pending, load, delayed, sext;
    reg [3:0] dst, lanes;
    reg [31:0] data, result;
    wire [31:0] value = delayed ? mem_rdata : data;
    always @* begin
        case (lanes)
            4'b0001: result = {{24{sext && value[7]}}, value[7:0]};
            4'b0010: result = {{24{sext && value[15]}}, value[15:8]};
            4'b0100: result = {{24{sext && value[23]}}, value[23:16]};
            4'b1000: result = {{24{sext && value[31]}}, value[31:24]};
            4'b0011: result = {{16{sext && value[15]}}, value[15:0]};
            4'b1100: result = {{16{sext && value[31]}}, value[31:16]};
            default: result = value;
        endcase
    end
    always @(posedge clk) begin
        if (rst) begin
            outstanding <= 0;
            pending <= 0;
            delayed <= 0;
        end else begin
            if (!outstanding || mem_ack)
                outstanding <= accept && (outstanding || !mem_ack);
            if (w_valid !== pending || live_load !== delayed)
                $fatal(1, "Incorrect pending writeback tags");
            if (new_load && (!commit_valid || !rf_we))
                $fatal(1, "Accepted load did not enter writeback");
            if (delayed && !mem_ack) begin
                if (w_drain || rf_we || commit_valid || d_issue)
                    $fatal(1, "Pipeline advanced before load ACK");
            end else begin
                if (w_drain !== pending || (pending &&
                    {w_addr, write_data} !== {dst, load ? result : data}))
                    $fatal(1, "Incorrect physical writeback to register %h", dst);
                pending <= rf_we;
                delayed <= new_load && (outstanding || !mem_ack);
                dst <= rf_waddr;
                load <= new_load;
                sext <= op_signed;
                lanes <= mem_wmask;
                data <= new_load ? mem_rdata : rf_wdata;
            end
        end
    end

    // The product-to-W timing exception requires two clocks after the last
    // capture. A stalled first step may capture the same operands again.
    reg [1:0] mul_age;
    reg [63:0] operands;
    reg sampled, last_capture;
    always @(posedge clk) begin
        last_capture <= |mac_enable;
        if (!rst && mac_enable !== {2{again}})
            $fatal(1, "DSP input enables disagree with multiply stage");
        mul_age <= {mul_age[0], !rst && valid && op_mul && !take_irq && !rf_we};
        if (rst || d_issue) sampled <= 0;
        else if (valid && op_mul && !take_irq && again) begin
            operands <= {ra, rb};
            sampled <= 1;
        end
        if (!rst && rf_we && op_mul && !take_irq &&
            (!sampled || mul_age != 2'b11 || operands !== {ra, rb} ||
             |mac_enable || last_capture))
            $fatal(1, "Multiply capture interval violated at PC %h", f_pc_q - 31'd1);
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
