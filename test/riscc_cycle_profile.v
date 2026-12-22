// Passive RC32 direct-SRAM monitor. Attribute bubbles to the instruction
// that caused the redirect, never to the discarded Execute payload.
`default_nettype none
module riscc_cycle_profile (
    input wire clk, rst, valid, finish, load_wait, redirect, fold_miss,
    input wire multiply, mullhu, vshift, conditional, pair, predict, collision,
    input wire marker, terminal, allocate, blocked, update, shortcut, expire,
    input wire [4:0] row, verify_row,
    input wire [3:0] kind,
    input wire [15:0] pc, key
);
    // Keys are (event, source byte PC, destination byte PC). The first
    // eight events partition time; the others describe overlapping activity.
    typedef enum logic [7:0] {
        ISSUE, LOAD_USE, MUL, MULLHU, VSH, REDIRECT, RECOVERY, STARTUP,
        TAKEN_FOLD, FALL_FOLD, CHAIN_FOLD, JUMP_FOLD, UNPAIRED, COLLISION,
        BLOCKED, EVICT, TARGET_MISS, WRONG_TAKEN, WRONG_FALL, WRONG_CHAIN
    } event_t;
    typedef logic [39:0] key_t;
    longint unsigned counts[key_t];
    bit [15:0] owner[32];
    bit occupied[32];
    bit [15:0] last_pc, cause;
    bit [3:0] last_kind;
    bit started, bubble, recovery, active, stopped, window;
    integer fd;
    string path;
    initial begin
        if (!$value$plusargs("PROFILE=%s", path)) $fatal(1, "missing +PROFILE");
        fd = $fopen(path, "w");
        if (fd == 0) $fatal(1, "cannot open %s", path);
        window = $test$plusargs("WINDOW");
        active = !window;
    end

    task automatic count(input event_t what, input [15:0] src, dst);
        key_t k;
        k = {what, src, dst};
        counts[k] = counts[k] + 1;
    endtask

    // The testbenches read the clock before the active edge. Include the
    // opening marker, exclude the closing marker or final result store.
    always @(posedge clk) begin
        if (!rst && marker && window) begin
            if (active) stopped = 1;
            active = 1;
        end
        if (!rst && terminal) stopped = 1;
        if (active && !stopped) begin
            if (rst || (!started && !finish)) count(STARTUP, 0, 0);
            else if (bubble) begin
                if (valid || finish || redirect) $fatal(1, "expected empty redirect slot");
                count(recovery ? RECOVERY : REDIRECT, cause, cause);
            end else if (fold_miss) begin
                if (finish || !redirect) $fatal(1, "invalid fold squash");
                count(RECOVERY, last_pc + 16'd2, last_pc + 16'd2);
                count(last_kind < 4 ? WRONG_TAKEN : last_kind < 12 ? WRONG_CHAIN : WRONG_FALL,
                      last_pc, last_pc + 16'd2);
            end else if (finish) begin
                count(ISSUE, last_pc, pc);
                if (kind < 4) count(TAKEN_FOLD, pc, pc + 16'd2);
                if (kind == 4) count(JUMP_FOLD, pc, pc + 16'd2);
                if (kind >= 8 && kind < 12) count(CHAIN_FOLD, pc, pc + 16'd2);
                if (kind >= 12) count(FALL_FOLD, pc, pc + 16'd2);
                if (conditional && !pair) count(UNPAIRED, last_pc, pc);
                if (collision) count(COLLISION, last_pc, pc);
                if (predict && redirect) count(TARGET_MISS, pc, pc);
                if (allocate && blocked) count(BLOCKED, owner[row], key);
                if (update && !shortcut && occupied[row] && owner[row] != key)
                    count(EVICT, owner[row], key);
            end else if (valid && load_wait) count(LOAD_USE, last_pc, pc);
            else if (valid && multiply) count(vshift ? VSH : mullhu ? MULLHU : MUL, pc, pc);
            else $fatal(1, "unclassified SRAM cycle at %h", pc);
        end
        if (!rst) begin
            bubble = redirect;
            recovery = fold_miss;
            cause = fold_miss ? last_pc + 16'd2 : pc;
            if (finish) begin
                started = 1;
                last_pc = pc;
                last_kind = kind;
            end
            if (expire) occupied[verify_row] = 0;
            if (update && !shortcut) begin
                occupied[row] = 1;
                owner[row] = key;
            end
        end
    end
    final begin
        foreach (counts[k])
            $fdisplay(fd, "%0d %04x %04x %0d", k[39:32], k[31:16], k[15:0], counts[k]);
        $fclose(fd);
    end
endmodule

bind riscc_cached_pipe riscc_cycle_profile cycle_profile (
    .clk(clk), .rst(rst), .valid(x_valid_q), .finish(x_finish),
    .load_wait(x_load_wait_q), .redirect(redirect), .fold_miss(fold_miss),
    .multiply(x_multiply_q), .mullhu(x_mullhu_q), .vshift(x_vshift_q),
    .conditional(g_btb.conditional), .pair(prev_pair_q), .predict(x_predict_q),
    .collision(x_collision_q || (g_btb.fold && prev_collision_q)),
    .marker(data_accept && ((!dmem_we && dmem_addr == 30'h3ffffff4) ||
                            (dmem_we && dmem_addr == 30'h3ffffffe))),
    .terminal(data_accept && dmem_we && &dmem_addr && &dmem_wmask[1:0]),
    .allocate(g_btb.allocate), .blocked(g_btb.block_row), .update(g_btb.update),
    .shortcut(g_btb.shortcut), .expire(g_btb.expire), .row(g_btb.write_index),
    .verify_row(g_btb.verify_index_q), .kind(x_kind_q),
    .pc({x_pc_q[14:0], 1'b0}), .key({g_btb.key[14:0], 1'b0})
);
`default_nettype wire
