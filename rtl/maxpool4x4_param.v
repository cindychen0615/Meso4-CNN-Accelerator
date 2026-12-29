`timescale 1ns / 1ps
// Non-overlapping 4x4 pooling; filter-major, row-major stream.
// Input coordinates <=127; incomplete right/bottom windows are discarded.
// Valid gaps allowed. Each filter overwrites line maxima before use.
module maxpool4x4_param #(
    parameter integer IMG_W=16, IMG_H=16, FILTER_W=4
)(
    input wire clk, rst_n, in_valid,
    input wire [FILTER_W-1:0] in_filter,
    input wire [6:0] in_x, in_y,
    input wire signed [31:0] in_data,
    output reg out_valid,
    output reg [FILTER_W-1:0] out_filter,
    output reg [6:0] out_x, out_y,
    output reg signed [31:0] out_data
);
    localparam integer POOL_W=IMG_W/4, POOL_H=IMG_H/4;
    reg signed [31:0] row_max;
    (* ram_style = "distributed" *)
    reg signed [31:0] upper_rows_max [0:POOL_W-1];
    wire [6:0] pool_idx = in_x >> 2;
    wire input_ok = in_valid && (in_x < POOL_W*4) && (in_y < POOL_H*4);
    // Include the current input in the comparison before updating row_max.
    wire signed [31:0] horizontal_max =
        (in_x[1:0] == 2'd0 || in_data > row_max) ? in_data : row_max;
    wire signed [31:0] vertical_max =
        (upper_rows_max[pool_idx] >= horizontal_max) ? upper_rows_max[pool_idx] : horizontal_max;

    // First row overwrites stale contents; next two rows accumulate maxima.
    // No RAM reset needed under the documented ordered-stream contract.
    always @(posedge clk) begin
        if (rst_n && input_ok && in_x[1:0] == 2'd3) begin
            case (in_y[1:0])
                2'd0: upper_rows_max[pool_idx] <= horizontal_max;
                2'd1, 2'd2: upper_rows_max[pool_idx] <= vertical_max;
                default: ;
            endcase
        end
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_max <= 0; out_valid <= 0; out_filter <= 0;
            out_x <= 0; out_y <= 0; out_data <= 0;
        end else begin
            out_valid <= 0;
            if (input_ok) begin
                row_max <= horizontal_max;
                if (in_x[1:0] == 2'd3 && in_y[1:0] == 2'd3) begin
                    out_valid <= 1; out_filter <= in_filter;
                    out_x <= in_x >> 2; out_y <= in_y >> 2;
                    out_data <= vertical_max;
                end
            end
        end
    end
endmodule
