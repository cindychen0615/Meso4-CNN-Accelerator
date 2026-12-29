`timescale 1ns / 1ps
// One row PE for the Conv4 5x5 RS-inspired array.
// One kernel row, one output lane; 16 channel contexts, 5 taps each.
module conv4_pe_mac (
    input  wire clk,
    input  wire rst_n,
    input  wire [3:0] channel,
    input  wire load_weights,
    input  wire signed [7:0] w0, w1, w2, w3, w4,
    input  wire load_window,
    input  wire signed [7:0] x0, x1, x2, x3, x4,
    input  wire clear_sum,
    input  wire mac_valid,
    input  wire [2:0] tap,
    input  wire signed [31:0] psum_in,
    output wire signed [31:0] psum_out,
    output reg  signed [31:0] row_sum
);
    // Each array holds one tap for all sixteen input channels.
    reg signed [7:0] wr0 [0:15], wr1 [0:15], wr2 [0:15];
    reg signed [7:0] wr3 [0:15], wr4 [0:15];
    reg signed [7:0] xr0 [0:15], xr1 [0:15], xr2 [0:15];
    reg signed [7:0] xr3 [0:15], xr4 [0:15];

    reg  signed [7:0] selected_w, selected_x;
    wire signed [15:0] product;
    wire signed [31:0] product_ext;
    integer c;

    // Select a tap from the active input-channel context.
    always @(*) begin
        selected_w = 8'sd0;
        selected_x = 8'sd0;
        case (tap)
            3'd0: begin selected_w = wr0[channel]; selected_x = xr0[channel]; end
            3'd1: begin selected_w = wr1[channel]; selected_x = xr1[channel]; end
            3'd2: begin selected_w = wr2[channel]; selected_x = xr2[channel]; end
            3'd3: begin selected_w = wr3[channel]; selected_x = xr3[channel]; end
            3'd4: begin selected_w = wr4[channel]; selected_x = xr4[channel]; end
            default: begin selected_w = 8'sd0; selected_x = 8'sd0; end
        endcase
    end

    assign product = selected_x * selected_w;
    assign product_ext = {{16{product[15]}}, product};

    // Vertical combinational reduction; does not feed back into row_sum.
    assign psum_out = psum_in + row_sum;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            row_sum <= 32'sd0;
            for (c = 0; c < 16; c = c + 1) begin
                wr0[c] <= 8'sd0; wr1[c] <= 8'sd0; wr2[c] <= 8'sd0;
                wr3[c] <= 8'sd0; wr4[c] <= 8'sd0;
                xr0[c] <= 8'sd0; xr1[c] <= 8'sd0; xr2[c] <= 8'sd0;
                xr3[c] <= 8'sd0; xr4[c] <= 8'sd0;
            end
        end else begin
            if (load_weights) begin
                wr0[channel] <= w0; wr1[channel] <= w1; wr2[channel] <= w2;
                wr3[channel] <= w3; wr4[channel] <= w4;
            end
            if (load_window) begin
                xr0[channel] <= x0; xr1[channel] <= x1; xr2[channel] <= x2;
                xr3[channel] <= x3; xr4[channel] <= x4;
            end
            // Clear once per new output tile, never between channels.
            if (clear_sum)
                row_sum <= 32'sd0;
            else if (mac_valid && (tap <= 3'd4))
                row_sum <= row_sum + product_ext;
        end
    end
endmodule
