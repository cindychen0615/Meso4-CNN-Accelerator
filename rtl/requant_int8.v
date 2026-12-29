`timescale 1ns / 1ps
module requant_int8 #(parameter SHIFT=4)(
    input wire signed [31:0] in_data, output wire signed [7:0] out_data
);
    wire signed [31:0] scaled;
    assign scaled = in_data >>> SHIFT;
    assign out_data = (scaled > 32'sd127) ? 8'sd127 :
                      (scaled < -32'sd128) ? -8'sd128 : scaled[7:0];
endmodule
