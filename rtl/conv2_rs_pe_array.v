`timescale 1ns / 1ps
// Conv2: 5 kernel rows x 5 adjacent output lanes = 25 physical PEs.
// For one input channel, each row broadcasts five weights and a nine-pixel
// strip. PE[r][c] reads strip[r][c .. c+4]. Byte 0 is in the LSBs.
// Column results are raw INT32 convolution sums, WITHOUT bias.
module conv2_rs_pe_array (
    input  wire clk,
    input  wire rst_n,
    input  wire [2:0] channel,
    input  wire load_weights,
    input  wire load_window,
    input  wire clear_sum,
    input  wire mac_valid,
    input  wire [2:0] tap,
    input  wire [4:0] lane_valid,
    input  wire [199:0] weight_rows_flat,   // 5 rows x 5 weights x 8
    input  wire [359:0] input_strips_flat,  // 5 rows x 9 pixels x 8
    output wire [799:0] row_sums_flat,     // 25 local INT32 row sums
    output wire [159:0] col_psums_flat     // 5 final INT32 column sums
);
    // Six vertical levels: zero at the top, final sum at level 5.
    wire signed [31:0] vertical_psum [0:5][0:4];
    genvar r, c;

    generate
        for (c = 0; c < 5; c = c + 1) begin : COL_OUT
            assign vertical_psum[0][c] = 32'sd0;
            assign col_psums_flat[32*c +: 32] = vertical_psum[5][c];
        end

        for (r = 0; r < 5; r = r + 1) begin : PE_ROW
            for (c = 0; c < 5; c = c + 1) begin : PE_COL
                wire signed [31:0] this_sum;

                conv2_pe_mac u_pe (
                    .clk          (clk),
                    .rst_n        (rst_n),
                    .channel      (channel),
                    .load_weights (load_weights),
                    .w0 (weight_rows_flat[8*(r*5+0) +: 8]),
                    .w1 (weight_rows_flat[8*(r*5+1) +: 8]),
                    .w2 (weight_rows_flat[8*(r*5+2) +: 8]),
                    .w3 (weight_rows_flat[8*(r*5+3) +: 8]),
                    .w4 (weight_rows_flat[8*(r*5+4) +: 8]),
                    .load_window  (load_window),
                    .x0 (input_strips_flat[8*(r*9+c+0) +: 8]),
                    .x1 (input_strips_flat[8*(r*9+c+1) +: 8]),
                    .x2 (input_strips_flat[8*(r*9+c+2) +: 8]),
                    .x3 (input_strips_flat[8*(r*9+c+3) +: 8]),
                    .x4 (input_strips_flat[8*(r*9+c+4) +: 8]),
                    .clear_sum    (clear_sum),
                    .mac_valid    (mac_valid && lane_valid[c]),
                    .tap          (tap),
                    .psum_in      (vertical_psum[r][c]),
                    .psum_out     (vertical_psum[r+1][c]),
                    .row_sum      (this_sum)
                );

                assign row_sums_flat[32*(r*5+c) +: 32] = this_sum;
            end
        end
    endgenerate
endmodule
