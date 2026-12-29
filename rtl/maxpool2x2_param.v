`timescale 1ns / 1ps
// Filter-major, row-major stream; valid gaps allowed. Coordinates <=127.
// One shared line buffer; each filter overwrites it before reading.
module maxpool2x2_param #(
    parameter integer IMG_W=32, IMG_H=32, FILTER_W=4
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
    localparam integer POOL_W=IMG_W/2, POOL_H=IMG_H/2;
    reg signed [31:0] first_in_pair;
    (* ram_style = "distributed" *) reg signed [31:0] upper_pair_max [0:POOL_W-1];
    wire [6:0] pool_idx = in_x >> 1;
    wire input_ok = in_valid && (in_x < POOL_W*2) && (in_y < POOL_H*2);
    wire signed [31:0] horizontal_max = (first_in_pair >= in_data) ? first_in_pair : in_data;
    wire signed [31:0] pooled_max = (upper_pair_max[pool_idx] >= horizontal_max) ? upper_pair_max[pool_idx] : horizontal_max;
    always @(posedge clk) begin
        if (rst_n && input_ok && in_x[0] && !in_y[0])
            upper_pair_max[pool_idx] <= horizontal_max;
    end
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            first_in_pair <= 0; out_valid <= 0; out_filter <= 0;
            out_x <= 0; out_y <= 0; out_data <= 0;
        end else begin
            out_valid <= 0;
            if (input_ok) begin
                if (!in_x[0]) first_in_pair <= in_data;
                else if (in_y[0]) begin
                    out_valid <= 1; out_filter <= in_filter;
                    out_x <= in_x >> 1; out_y <= in_y >> 1; out_data <= pooled_max;
                end
            end
        end
    end
endmodule
