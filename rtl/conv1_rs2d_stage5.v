`timescale 1ns / 1ps
// Stage 5: parameterized RGB Conv1, 8 output filters, kernel 3x3/padding 1.
// Keeps the original physical 3x3 = 9 PE array from Stage 1-4.
// The image has ONE synchronous read port (no impossible 15-port BRAM read).
// A 3x5, 120-bit tile window buffer is assembled over 15 read slots per
// input channel; this is NOT YET a sliding-row line buffer optimization.
// The weight bank has ONE synchronous read port, loaded 9 reads/channel/filter.
// Rows and tiles are scanned without requiring large combinational image muxes.
// IMAGE_W,H must be even and >=4, <=128. Default: actual Meso4 Conv1 128x128.
// Config banks: 0=image (CHW), 1=weight (OIHW), 2=8 int32 conv biases.
// Memory must be completely initialized via cfg before start (not reset).
// No intermediate INT32 conv-output RAM: outputs stream out_valid/out_data.
module conv1_rs2d_stage5 #(
    parameter integer IMG_W = 128,
    parameter integer IMG_H = 128
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [1:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire busy,
    output reg done,
    output reg out_valid,
    output reg [2:0] out_filter,
    output reg [6:0] out_x, out_y,
    output reg signed [31:0] out_data,
    output reg [21:0] mac_count
);
    localparam integer IMG_AREA = IMG_W * IMG_H;
    localparam integer IMG_SIZE = 3 * IMG_AREA;

    // Single-port synchronous image and weight memories (BRAM-friendly access).
    reg signed [7:0] image_mem  [0:IMG_SIZE-1];
    reg signed [7:0] weight_mem [0:215];
    reg signed [31:0] bias_mem [0:7];
    reg signed [7:0] image_rd_data;
    reg signed [7:0] weight_rd_data;

    localparam S_IDLE        = 4'd0,
               S_W_REQ       = 4'd1,
               S_W_CAP       = 4'd2,
               S_LOAD_W      = 4'd3,
               S_CLEAR       = 4'd4,
               S_A_REQ       = 4'd5,
               S_A_CAP       = 4'd6,
               S_LOAD_ACT    = 4'd7,
               S_MAC         = 4'd8,
               S_CAPTURE     = 4'd9,
               S_EMIT        = 4'd10,
               S_ADVANCE     = 4'd11,
               S_DONE        = 4'd12;
    reg [3:0] state, next_state;
    reg [2:0] filter_id;
    reg [6:0] cur_y, tile_x;
    reg [1:0] channel, tap, emit_col;
    reg [3:0] strip_idx; // 0..14 in 3x5 window buffer
    reg [3:0] weight_idx; // 0..8 in 3x3 filter bank

    assign busy = (state != S_IDLE);
    wire load_weights = (state == S_LOAD_W);
    wire load_window  = (state == S_LOAD_ACT);
    wire clear_sum    = (state == S_CLEAR);
    wire mac_valid    = (state == S_MAC);

    // For 128 pixels, last x-tile starts at 126 and only has two outputs.
    // Unlike fixed 5x5 Stage 3, this also supports widths divisible by 3.
    wire [2:0] lane_valid;
    assign lane_valid[0] = 1'b1;
    assign lane_valid[1] = ({1'b0,tile_x} + 8'd1 < IMG_W);
    assign lane_valid[2] = ({1'b0,tile_x} + 8'd2 < IMG_W);
    wire [1:0] last_lane;
    assign last_lane = lane_valid[2] ? 2'd2 : (lane_valid[1] ? 2'd1 : 2'd0);

    // Weighted single-port read request; data available on following cycle.
    wire [7:0] weight_rd_addr;
    assign weight_rd_addr = filter_id*8'd27 + channel*8'd9 + weight_idx;

    // All coordinate arithmetic is INTEGER SIGNED so (0 - PAD) = -1.
    integer src_y, src_x;
    integer image_read_address;
    reg image_read_valid;
    always @(*) begin
        src_y = cur_y + (strip_idx / 5) - 1;
        src_x = tile_x + (strip_idx % 5) - 1;
        image_read_valid = (src_y >= 0 && src_y < IMG_H &&
                            src_x >= 0 && src_x < IMG_W);
        image_read_address = channel*IMG_AREA + src_y*IMG_W + src_x;
    end

    // One read per request. No 15-way asynchronous image-memory mux.
    always @(posedge clk) begin
        if (cfg_we && !busy && cfg_bank == 2'd0 && cfg_addr < IMG_SIZE)
            image_mem[cfg_addr] <= cfg_wdata[7:0];
        else if (state == S_A_REQ && image_read_valid)
            image_rd_data <= image_mem[image_read_address];
    end
    always @(posedge clk) begin
        if (cfg_we && !busy && cfg_bank == 2'd1 && cfg_addr < 16'd216)
            weight_mem[cfg_addr[7:0]] <= cfg_wdata[7:0];
        else if (state == S_W_REQ)
            weight_rd_data <= weight_mem[weight_rd_addr];
    end
    always @(posedge clk) begin
        if (cfg_we && !busy && cfg_bank == 2'd2 && cfg_addr < 16'd8)
            bias_mem[cfg_addr[2:0]] <= cfg_wdata;
    end

    // These 2 local registers hold the current channel's 3x3 weights and
    // 3x5 window. The PE stores them in channel banks during LOAD_W/ACT.
    reg [71:0] weight_rows_flat;
    reg [119:0] input_strips_flat;
    wire [287:0] row_sums_flat;
    wire [95:0] col_psums_flat;
    rs2d_array3x3 u_array (
        .clk(clk), .rst_n(rst_n), .channel(channel),
        .load_weights(load_weights), .load_window(load_window),
        .clear_sum(clear_sum), .mac_valid(mac_valid), .tap(tap),
        .lane_valid(lane_valid),
        .weight_rows_flat(weight_rows_flat),
        .input_strips_flat(input_strips_flat),
        .row_sums_flat(row_sums_flat), .col_psums_flat(col_psums_flat)
    );
    wire signed [31:0] reduced [0:2];
    genvar k;
    generate
        for (k=0; k<3; k=k+1) begin : REDUCE
            assign reduced[k] = bias_mem[filter_id] +
                                $signed(col_psums_flat[32*k +: 32]);
        end
    endgenerate
    reg signed [31:0] tile_results [0:2];

    always @(*) begin
        next_state = state;
        case (state)
            S_IDLE: if (start) next_state = S_W_REQ;
            S_W_REQ: next_state = S_W_CAP;
            S_W_CAP: if (weight_idx == 4'd8) next_state = S_LOAD_W;
                     else next_state = S_W_REQ;
            S_LOAD_W: if (channel == 2'd2) next_state = S_CLEAR;
                      else next_state = S_W_REQ;
            S_CLEAR: next_state = S_A_REQ;
            S_A_REQ: next_state = S_A_CAP;
            S_A_CAP: if (strip_idx == 4'd14) next_state = S_LOAD_ACT;
                     else next_state = S_A_REQ;
            S_LOAD_ACT: if (channel == 2'd2) next_state = S_MAC;
                        else next_state = S_A_REQ;
            S_MAC: if (channel == 2'd2 && tap == 2'd2)
                       next_state = S_CAPTURE;
            S_CAPTURE: next_state = S_EMIT;
            S_EMIT: if (emit_col == last_lane) next_state = S_ADVANCE;
            S_ADVANCE: if (tile_x + 3 >= IMG_W && cur_y == IMG_H-1 && filter_id == 3'd7)
                           next_state = S_DONE;
                       else if (tile_x + 3 >= IMG_W && cur_y == IMG_H-1)
                           next_state = S_W_REQ; // next filter, weights reload
                       else next_state = S_CLEAR; // next spatial tile
            S_DONE: next_state = S_IDLE;
            default: next_state = S_IDLE;
        endcase
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) state <= S_IDLE;
        else state <= next_state;
    end

    integer q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            filter_id <= 3'd0;
            cur_y <= 7'd0; tile_x <= 7'd0;
            channel <= 2'd0; tap <= 2'd0; emit_col <= 2'd0;
            weight_idx <= 4'd0; strip_idx <= 4'd0;
            weight_rows_flat <= 72'd0;
            input_strips_flat <= 120'd0;
            done <= 1'b0; out_valid <= 1'b0;
            out_filter <= 3'd0; out_x <= 7'd0; out_y <= 7'd0;
            out_data <= 32'sd0; mac_count <= 22'd0;
            for (q=0; q<3; q=q+1) tile_results[q] <= 32'sd0;
        end else begin
            done <= 1'b0;
            out_valid <= 1'b0;
            case (state)
                S_IDLE: if (start) begin
                    filter_id <= 3'd0;
                    cur_y <= 7'd0; tile_x <= 7'd0;
                    channel <= 2'd0; tap <= 2'd0; emit_col <= 2'd0;
                    weight_idx <= 4'd0; strip_idx <= 4'd0;
                    mac_count <= 22'd0;
                end
                S_W_REQ: ; // synchronous read occurs in memory always block
                S_W_CAP: begin
                    weight_rows_flat[8*weight_idx +: 8] <= weight_rd_data;
                    if (weight_idx < 4'd8) weight_idx <= weight_idx + 4'd1;
                end
                S_LOAD_W: begin
                    if (channel < 2'd2) begin
                        channel <= channel + 2'd1;
                        weight_idx <= 4'd0;
                    end else begin
                        channel <= 2'd0;
                    end
                end
                S_CLEAR: begin
                    channel <= 2'd0; tap <= 2'd0; emit_col <= 2'd0;
                    strip_idx <= 4'd0;
                end
                S_A_REQ: ; // sync RAM read at this edge, or out-of-bounds zero
                S_A_CAP: begin
                    input_strips_flat[8*strip_idx +: 8] <=
                        image_read_valid ? image_rd_data : 8'sd0;
                    if (strip_idx < 4'd14) strip_idx <= strip_idx + 4'd1;
                end
                S_LOAD_ACT: begin
                    if (channel < 2'd2) begin
                        channel <= channel + 2'd1;
                        strip_idx <= 4'd0;
                    end else begin
                        channel <= 2'd0; tap <= 2'd0;
                    end
                end
                S_MAC: begin
                    // 3 PEs per valid output column, one MAC per PE/clock.
                    if (lane_valid[2]) mac_count <= mac_count + 22'd9;
                    else if (lane_valid[1]) mac_count <= mac_count + 22'd6;
                    else mac_count <= mac_count + 22'd3;
                    if (tap < 2'd2) tap <= tap + 2'd1;
                    else begin
                        tap <= 2'd0;
                        if (channel < 2'd2) channel <= channel + 2'd1;
                    end
                end
                S_CAPTURE: begin
                    for (q=0; q<3; q=q+1) tile_results[q] <= reduced[q];
                end
                S_EMIT: begin
                    out_valid <= 1'b1;
                    out_filter <= filter_id;
                    out_x <= tile_x + emit_col;
                    out_y <= cur_y;
                    out_data <= tile_results[emit_col];
                    emit_col <= emit_col + 2'd1;
                end
                S_ADVANCE: begin
                    if (tile_x + 3 < IMG_W) begin
                        tile_x <= tile_x + 7'd3;
                    end else if (cur_y < IMG_H-1) begin
                        tile_x <= 7'd0;
                        cur_y <= cur_y + 7'd1;
                    end else if (filter_id < 3'd7) begin
                        filter_id <= filter_id + 3'd1;
                        cur_y <= 7'd0; tile_x <= 7'd0;
                        channel <= 2'd0; tap <= 2'd0; emit_col <= 2'd0;
                        weight_idx <= 4'd0; strip_idx <= 4'd0;
                    end
                end
                S_DONE: done <= 1'b1;
                default: ;
            endcase
        end
    end
endmodule
