`timescale 1ns / 1ps
// Conv4: 16x16x16 -> 16x16x16, K=5, stride=1, pad=2.
// One 5x5 PE array reused across all tiles and filters.
// Configuration writes only when cfg_ready=1. Memories are NOT reset.
// Initialize all input/weight/bias addresses before start.
module conv4_rs_16filters (
    input wire clk, rst_n,
    input wire start,
    output wire busy, done,
    output wire cfg_ready,
    input wire ifmap_we,
    input wire [11:0] ifmap_waddr,
    input wire signed [7:0] ifmap_wdata,
    input wire weight_we,
    input wire [12:0] weight_waddr,
    input wire signed [7:0] weight_wdata,
    input wire bias_we,
    input wire [3:0] bias_waddr,
    input wire signed [31:0] bias_wdata,
    output wire out_valid,
    input wire out_ready,
    output wire [3:0] out_filter,
    output wire [3:0] out_x, out_y,
    output wire signed [31:0] out_data
);
    // CHW input layout; OIHW weight layout; no output frame buffer.
    (* ram_style = "block" *) reg signed [7:0] ifmap_mem [0:4095];
    (* ram_style = "block" *) reg signed [7:0] weight_mem [0:6399];
    reg signed [31:0] bias_mem [0:15];

    localparam [2:0] IDLE=0, LAUNCH=1, WAIT_TILE=2, EMIT=3, DONE=4;
    reg [2:0] state;
    reg [3:0] tile_x, tile_y;
    reg [3:0] filter_idx;
    reg [2:0] emit_lane;
    reg [159:0] tile_result;
    reg [4:0] tile_mask;

    assign cfg_ready = rst_n && (state == IDLE) && !start;
    assign busy = (state != IDLE);
    assign done = (state == DONE);
    wire ctrl_start = (state == LAUNCH);
    // Each filter is loaded once, at its first tile.
    wire reload_filter = (tile_x == 0 && tile_y == 0);

    wire ctrl_busy, ctrl_done, ctrl_load_req;
    wire [3:0] active_x, active_y;
    wire [3:0] channel;
    wire [2:0] tap;
    wire ctrl_load_weights, ctrl_load_window, ctrl_clear, ctrl_mac;
    wire [4:0] lane_valid;
    wire [44:0] pixel_in_bounds;
    wire [359:0] padded_strips;
    wire [799:0] row_sums;
    wire [159:0] col_psums;
    reg [359:0] input_strips_raw;
    reg [199:0] weight_rows_flat;

    // Loader FSM. Issue one synchronous activation read per clock,
    // and simultaneously capture the preceding response.
    localparam [1:0] L_IDLE=0, L_FETCH=1, L_SEND=2;
    reg [1:0] load_state;
    reg [5:0] issue_count, capture_count;
    reg [2:0] issue_row;
    reg [3:0] issue_col;
    reg read_pending;
    reg signed [7:0] act_rd_data, weight_rd_data;
    wire data_valid = (load_state == L_SEND) && ctrl_load_req;
    wire issue_act = (load_state == L_FETCH) && (issue_count < 6'd45);
    wire issue_weight = issue_act && reload_filter && (issue_count < 6'd25);

    // Signed coordinates: avoid wrapping -2 or 16 to a valid address.
    wire signed [8:0] src_x = $signed({5'b0, active_x}) + $signed({5'b0, issue_col}) - 9'sd2;
    wire signed [8:0] src_y = $signed({5'b0, active_y}) + $signed({6'b0, issue_row}) - 9'sd2;
    wire read_in_bounds = (src_x >= 0 && src_x < 16 && src_y >= 0 && src_y < 16);
    // c*256 + y*16 + x (only use this address when in bounds).
    wire [11:0] ifmap_raddr = {channel, src_y[3:0], src_x[3:0]};
    // f*400 + c*25 + row*5 + tap; issue_count = row*5+tap here.
    wire [12:0] weight_raddr = filter_idx * 13'd400 + channel * 13'd25 + issue_count;

    // Single-port synchronous read/write templates, no array reset.
    // Padding bypasses the memory and never issues an out-of-range read.
    always @(posedge clk) begin
        if (cfg_ready && ifmap_we)
            ifmap_mem[ifmap_waddr] <= ifmap_wdata;
        else if (issue_act && read_in_bounds)
            act_rd_data <= ifmap_mem[ifmap_raddr];
        if (cfg_ready && weight_we && weight_waddr < 13'd6400)
            weight_mem[weight_waddr] <= weight_wdata;
        else if (issue_weight)
            weight_rd_data <= weight_mem[weight_raddr];
        if (cfg_ready && bias_we)
            bias_mem[bias_waddr] <= bias_wdata;
    end
    // Track validity of the activation read in parallel with its data.
    reg act_rd_in_bounds;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) act_rd_in_bounds <= 1'b0;
        else if (issue_act) act_rd_in_bounds <= read_in_bounds;
    end
    wire [7:0] captured_act = act_rd_in_bounds ? act_rd_data : 8'd0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            load_state <= L_IDLE;
            issue_count <= 0; capture_count <= 0;
            issue_row <= 0; issue_col <= 0; read_pending <= 0;
            input_strips_raw <= 0; weight_rows_flat <= 0;
        end else begin
            case (load_state)
                L_IDLE: begin
                    if (ctrl_load_req) begin
                        issue_count <= 0; capture_count <= 0;
                        issue_row <= 0; issue_col <= 0;
                        read_pending <= 0;
                        input_strips_raw <= 0;
                        if (reload_filter) weight_rows_flat <= 0;
                        load_state <= L_FETCH;
                    end
                end
                L_FETCH: begin
                    read_pending <= issue_act;
                    if (issue_act) begin
                        issue_count <= issue_count + 1'b1;
                        if (issue_col == 4'd8) begin
                            issue_col <= 0;
                            issue_row <= issue_row + 1'b1;
                        end else issue_col <= issue_col + 1'b1;
                    end
                    if (read_pending) begin
                        // After 45 shifts, pixel 0 occupies bits [7:0].
                        input_strips_raw <= {captured_act, input_strips_raw[359:8]};
                        if (reload_filter && capture_count < 6'd25)
                            weight_rows_flat <= {weight_rd_data, weight_rows_flat[199:8]};
                        if (capture_count == 6'd44) begin
                            load_state <= L_SEND;
                        end else capture_count <= capture_count + 1'b1;
                    end
                end
                L_SEND: begin
                    // Controller and PEs sample complete buses on this edge.
                    if (ctrl_load_req) load_state <= L_IDLE;
                end
                default: load_state <= L_IDLE;
            endcase
        end
    end

    conv4_controller u_controller (
        .clk(clk), .rst_n(rst_n), .start(ctrl_start),
        .tile_x(tile_x), .tile_y(tile_y), .reload_weights(reload_filter),
        .data_valid(data_valid), .input_strips_raw(input_strips_raw),
        .busy(ctrl_busy), .done(ctrl_done), .active_x(active_x), .active_y(active_y),
        .load_req(ctrl_load_req), .channel(channel), .tap(tap),
        .load_weights(ctrl_load_weights), .load_window(ctrl_load_window),
        .clear_sum(ctrl_clear), .mac_valid(ctrl_mac), .lane_valid(lane_valid),
        .pixel_in_bounds(pixel_in_bounds), .input_strips_flat(padded_strips)
    );
    conv4_rs_pe_array u_array (
        .clk(clk), .rst_n(rst_n), .channel(channel), .tap(tap),
        .load_weights(ctrl_load_weights), .load_window(ctrl_load_window),
        .clear_sum(ctrl_clear), .mac_valid(ctrl_mac), .lane_valid(lane_valid),
        .weight_rows_flat(weight_rows_flat), .input_strips_flat(padded_strips),
        .row_sums_flat(row_sums), .col_psums_flat(col_psums)
    );

    // Bias is added once per valid output; signed INT32 wrap semantics.
    wire signed [31:0] selected_psum = $signed(tile_result[32*emit_lane +: 32]);
    assign out_valid = (state == EMIT) && tile_mask[emit_lane];
    assign out_filter = filter_idx;
    // Only valid lanes are emitted. Use a widened sum for the row-end test.
    wire [4:0] emit_x = {1'b0, tile_x} + {2'b0, emit_lane};
    assign out_x = emit_x[3:0];
    assign out_y = tile_y;
    assign out_data = selected_psum + bias_mem[filter_idx];

    // Outer FSM: filter -> y -> x (5 pixels at a time) -> emit lanes.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            tile_x <= 0; tile_y <= 0; filter_idx <= 0; emit_lane <= 0;
            tile_result <= 0; tile_mask <= 0;
        end else begin
            case (state)
                IDLE: if (start) begin
                    tile_x <= 0; tile_y <= 0; filter_idx <= 0; emit_lane <= 0;
                    state <= LAUNCH;
                end
                LAUNCH: if (!ctrl_busy) state <= WAIT_TILE;
                WAIT_TILE: if (ctrl_done) begin
                    tile_result <= col_psums;
                    tile_mask <= lane_valid;
                    emit_lane <= 0;
                    state <= EMIT;
                end
                EMIT: if (out_valid && out_ready) begin
                    // Last tile starts at x=15 and emits only lane 0.
                    if (emit_lane == 3'd4 || emit_x == 5'd15) begin
                        emit_lane <= 0;
                        if (tile_x == 4'd15) begin
                            tile_x <= 0;
                            if (tile_y == 4'd15) begin
                                tile_y <= 0;
                                if (filter_idx == 4'd15) state <= DONE;
                                else begin
                                    filter_idx <= filter_idx + 1'b1;
                                    state <= LAUNCH;
                                end
                            end else begin
                                tile_y <= tile_y + 1'b1;
                                state <= LAUNCH;
                            end
                        end else begin
                            tile_x <= tile_x + 4'd5;
                            state <= LAUNCH;
                        end
                    end else emit_lane <= emit_lane + 1'b1;
                end
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
