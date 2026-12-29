`timescale 1ns / 1ps
module bn_fixed_q8(
    input wire signed [31:0] in_data, gain_q8, offset_q8,
    output wire signed [31:0] out_data
);
    wire signed [63:0] product, offset_extended, shifted;
    assign product = in_data * gain_q8;
    assign offset_extended = {{32{offset_q8[31]}}, offset_q8};
    assign shifted = (product + offset_extended) >>> 8;
    assign out_data = (shifted > 64'sd2147483647) ? 32'sh7fffffff :
                      (shifted < -64'sd2147483648) ? 32'sh80000000 : shifted[31:0];
endmodule
