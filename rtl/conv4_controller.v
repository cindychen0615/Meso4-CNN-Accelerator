`timescale 1ns / 1ps
// One tile, one output filter, up to five adjacent output pixels.
// Fixed Conv4 geometry: 16x16 input, 5x5 kernel, stride 1, padding 2.
// External loader supplies one complete channel context when data_valid=1.
// load_req is held until the context is accepted; not a per-cycle request.
module conv4_controller (
    input  wire clk, rst_n,
    input  wire start,
    input  wire [3:0] tile_x, tile_y,
    input  wire reload_weights,
    input  wire data_valid,
    input  wire [359:0] input_strips_raw,

    output wire busy, done,
    output reg  [3:0] active_x, active_y,
    output wire load_req,
    output reg  [3:0] channel,
    output reg  [2:0] tap,
    output wire load_weights, load_window,
    output wire clear_sum, mac_valid,
    output wire [4:0] lane_valid,
    output wire [44:0] pixel_in_bounds,
    output wire [359:0] input_strips_flat
);
    localparam [2:0] IDLE  = 3'd0,
                     CLEAR = 3'd1,
                     LOAD  = 3'd2,
                     MAC   = 3'd3,
                     DONE  = 3'd4;
    reg [2:0] state;
    reg reload_q;

    // Moore-style controls, with the LOAD strobe qualified by data_valid.
    assign busy         = (state != IDLE);
    assign done         = (state == DONE);
    assign clear_sum    = (state == CLEAR);
    assign load_req     = (state == LOAD);
    assign load_window  = load_req && data_valid;
    assign load_weights = load_window && reload_q;
    assign mac_valid    = (state == MAC);

    // A lane is valid when its OUTPUT x coordinate is within the map.
    // Explicit 9-bit signed arithmetic prevents wraparound at boundaries.
    genvar c, r, p;
    generate
        for (c = 0; c < 5; c = c + 1) begin : LANE_MASK
            wire [4:0] out_x;
            assign out_x = {1'b0, active_x} + c;
            assign lane_valid[c] = (out_x < 5'd16);
        end
        // Input strip element (r,p) corresponds to (y+r-2, x+p-2).
        for (r = 0; r < 5; r = r + 1) begin : PAD_ROW
            for (p = 0; p < 9; p = p + 1) begin : PAD_COL
                wire signed [8:0] src_x, src_y;
                assign src_x = $signed({5'b00000, active_x}) + p - 2;
                assign src_y = $signed({5'b00000, active_y}) + r - 2;
                assign pixel_in_bounds[r*9+p] =
                    (src_x >= 9'sd0) && (src_x < 9'sd16) &&
                    (src_y >= 9'sd0) && (src_y < 9'sd16);
                assign input_strips_flat[8*(r*9+p) +: 8] =
                    pixel_in_bounds[r*9+p]
                    ? input_strips_raw[8*(r*9+p) +: 8] : 8'd0;
            end
        end
    endgenerate

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= IDLE;
            channel  <= 4'd0;
            tap      <= 3'd0;
            active_x <= 4'd0;
            active_y <= 4'd0;
            reload_q <= 1'b0;
        end else begin
            case (state)
                IDLE: begin
                    if (start) begin
                        active_x <= tile_x;
                        active_y <= tile_y;
                        reload_q <= reload_weights;
                        channel  <= 4'd0;
                        tap      <= 3'd0;
                        state    <= CLEAR;
                    end
                end
                CLEAR: begin
                    // All 25 row accumulators clear on this edge.
                    channel <= 4'd0;
                    tap     <= 3'd0;
                    state   <= LOAD;
                end
                LOAD: begin
                    // Stay on the current channel until data is valid.
                    if (data_valid) begin
                        if (channel == 4'd15) begin
                            channel <= 4'd0;
                            tap     <= 3'd0;
                            state   <= MAC;
                        end else begin
                            channel <= channel + 4'd1;
                        end
                    end
                end
                MAC: begin
                    // PE registers update on this same edge.
                    if (tap == 3'd4) begin
                        if (channel == 4'd15) begin
                            state <= DONE;
                        end else begin
                            tap     <= 3'd0;
                            channel <= channel + 4'd1;
                        end
                    end else begin
                        tap <= tap + 3'd1;
                    end
                end
                DONE: begin
                    // The final column sums are now valid for a full cycle.
                    state <= IDLE;
                end
                default: begin
                    state   <= IDLE;
                    channel <= 4'd0;
                    tap     <= 3'd0;
                end
            endcase
        end
    end
endmodule
