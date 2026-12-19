// Sparse RC32 direct-SRAM events, sampled before the fixture advances cycles.
`default_nettype none
module riscc_cached_model_trace (
    input wire clk, rst,
    input wire [63:0] cycles,
    input wire x_finish,
    input wire [30:0] x_pc_q,
    input wire [3:0] x_kind_q,
    input wire redirect, verify_q, fold_miss, update
);
    string trace_path;
    integer trace_fd;
    integer limit, events = 0;
    initial begin
        if (!$value$plusargs("TRACE=%s", trace_path)) $fatal(1, "missing +TRACE");
        if (!$value$plusargs("TRACE_LIMIT=%d", limit)) limit = 0;
        trace_fd = $fopen(trace_path, "w");
        if (trace_fd == 0) $fatal(1, "cannot open %s", trace_path);
    end

    // A failed verification squashes the successor; its payload is undefined.
    wire valid = x_finish && !fold_miss;
    always @(posedge clk) begin
        if (!rst && (x_finish || fold_miss) && (limit == 0 || events < limit)) begin
            $fdisplay(trace_fd, "%0d %0d %0d %0d %0d %0d %0d", cycles,
                      valid ? {x_pc_q, 1'b0} : 32'd0, valid ? x_kind_q : 4'd7,
                      redirect, verify_q, fold_miss, update);
            events <= events + 1;
        end
    end
    final $fclose(trace_fd);
endmodule

bind riscc_cached_pipe riscc_cached_model_trace model_trace (
    .clk(clk), .rst(rst), .cycles(riscc_coremark_tb.cycles),
    .x_finish(x_finish), .x_pc_q(x_pc_q), .redirect(redirect),
`ifdef RISCC_TRACE_PREFOLD
    .x_kind_q(x_hit_q ? {2'b00, x_count_q} : 4'd0),
    .verify_q(1'b0), .fold_miss(1'b0),
`else
    .x_kind_q(x_kind_q), .verify_q(verify_q), .fold_miss(fold_miss),
`endif
    .update(g_btb.update)
);
`default_nettype wire
