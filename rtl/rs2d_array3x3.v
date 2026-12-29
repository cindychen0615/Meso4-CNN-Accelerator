`timescale 1ns / 1ps
// STAGE 1: 3 (kernel rows) x 3 (neighboring output columns) = 9 PEs.
// For each kernel row r, all three PE columns share ONE 5-pixel input strip:
//   PE[r][0] gets strip[r][0..2]
//   PE[r][1] gets strip[r][1..3]
//   PE[r][2] gets strip[r][2..4]
// All PE columns in row r also see the same 3 weight inputs.
// This implements horizontal activation / weight broadcast in a 2D array.
// Packing convention: lowest 8 bits are element 0.
module rs2d_array3x3 (
    input wire clk, rst_n,
    input wire [1:0] channel,
    input wire load_weights, load_window, clear_sum, mac_valid,
    input wire [1:0] tap,
    input wire [2:0] lane_valid, // output-column PE enable
    input wire [71:0] weight_rows_flat, // 3 rows * 3 weights * 8 bits
    input wire [119:0] input_strips_flat, // 3 rows * 5 pixels * 8 bits
    output wire [287:0] row_sums_flat, // 3x3 signed 32-bit row psums
    output wire [95:0] col_psums_flat  // 3 final vertical psums
);
    // 4 levels: row0 receives zero, row3 is the final column psum.
    // Connect each PE row directly to the PE below in the same column.
    wire signed [31:0] vertical_psum [0:3][0:2];
    genvar r, c;
    generate
        for (c=0; c<3; c=c+1) begin : COL_OUT
            assign vertical_psum[0][c] = 32'sd0;
            assign col_psums_flat[32*c +: 32] = vertical_psum[3][c];
        end
        for (r = 0; r < 3; r = r + 1) begin : PE_ROW
            for (c = 0; c < 3; c = c + 1) begin : PE_COL
                wire signed [31:0] this_sum;
                rs2d_pe u_pe (
                    .clk(clk), .rst_n(rst_n), .channel(channel),
                    .load_weights(load_weights),
                    .w0(weight_rows_flat[8*(r*3+0) +: 8]),
                    .w1(weight_rows_flat[8*(r*3+1) +: 8]),
                    .w2(weight_rows_flat[8*(r*3+2) +: 8]),
                    .load_window(load_window),
                    .x0(input_strips_flat[8*(r*5+c+0) +: 8]),
                    .x1(input_strips_flat[8*(r*5+c+1) +: 8]),
                    .x2(input_strips_flat[8*(r*5+c+2) +: 8]),
                    .clear_sum(clear_sum),
                    .mac_valid(mac_valid && lane_valid[c]),
                    .tap(tap),
                    .psum_in(vertical_psum[r][c]),
                    .psum_out(vertical_psum[r+1][c]),
                    .row_sum(this_sum)
                );
                assign row_sums_flat[32*(r*3+c) +: 32] = this_sum;
            end
        end
    endgenerate
endmodule
