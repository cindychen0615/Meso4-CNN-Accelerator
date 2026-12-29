`timescale 1ns / 1ps

// Shared FC1/FC2 PE: signed INT8 MAC, local INT32 partial sum.
module fc_pe_mac (
    input  wire clk,
    input  wire rst_n,
    input  wire clear_sum,
    input  wire mac_valid,
    input  wire signed [7:0] data_in,
    input  wire signed [7:0] weight_in,
    output reg  signed [31:0] row_sum
);
    wire signed [15:0] product;
    wire signed [31:0] product_ext;

    assign product = data_in * weight_in;
    assign product_ext = {{16{product[15]}}, product};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            row_sum <= 32'sd0;
        else if (clear_sum)
            row_sum <= 32'sd0;
        else if (mac_valid)
            row_sum <= row_sum + product_ext;
    end
endmodule
