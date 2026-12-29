`timescale 1ns / 1ps
// STAGE 1: one 1D row-convolution primitive used inside a 2D PE array.
// A PE owns one row of 3 weights / activations per input channel.
// It contains exactly ONE signed 8x8 multiplier and ONE 32-bit row psum.
// Clear row_sum once per OUTPUT TILE, never between channels.
module rs2d_pe (
    input wire clk,
    input wire rst_n,
    input wire [1:0] channel, // 0,1,2
    input wire load_weights,
    input wire signed [7:0] w0, w1, w2,
    input wire load_window,
    input wire signed [7:0] x0, x1, x2,
    input wire clear_sum,
    input wire mac_valid,
    input wire [1:0] tap,     // 0,1,2
    input wire signed [31:0] psum_in, // vertical psum from PE above
    output wire signed [31:0] psum_out,
    output reg signed [31:0] row_sum
);
    reg signed [7:0] wr0 [0:2], wr1 [0:2], wr2 [0:2];
    reg signed [7:0] xr0 [0:2], xr1 [0:2], xr2 [0:2];
    reg signed [7:0] selected_x, selected_w;
    wire signed [15:0] product;
    wire signed [31:0] product_ext;

    // Select a 1D-convolution tap within the active input channel.
    always @(*) begin
        selected_x = 8'sd0;
        selected_w = 8'sd0;
        case (tap)
            2'd0: begin selected_x = xr0[channel]; selected_w = wr0[channel]; end
            2'd1: begin selected_x = xr1[channel]; selected_w = wr1[channel]; end
            2'd2: begin selected_x = xr2[channel]; selected_w = wr2[channel]; end
            default: begin selected_x = 8'sd0; selected_w = 8'sd0; end
        endcase
    end

    assign product = selected_x * selected_w;
    assign product_ext = {{16{product[15]}}, product};
    // Combinational vertical partial-sum forwarding (educational).
    // Wait until local row_sum is complete before consuming psum_out.
    assign psum_out = psum_in + row_sum;

    integer c;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (c = 0; c < 3; c = c + 1) begin
                wr0[c] <= 8'sd0; wr1[c] <= 8'sd0; wr2[c] <= 8'sd0;
                xr0[c] <= 8'sd0; xr1[c] <= 8'sd0; xr2[c] <= 8'sd0;
            end
            row_sum <= 32'sd0;
        end else begin
            if (load_weights) begin
                wr0[channel] <= w0;
                wr1[channel] <= w1;
                wr2[channel] <= w2;
            end
            if (load_window) begin
                xr0[channel] <= x0;
                xr1[channel] <= x1;
                xr2[channel] <= x2;
            end
            if (clear_sum)
                row_sum <= 32'sd0;
            else if (mac_valid)
                row_sum <= row_sum + product_ext;
        end
    end
endmodule
