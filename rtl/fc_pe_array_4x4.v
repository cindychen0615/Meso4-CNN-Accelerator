`timescale 1ns / 1ps

// Four neuron rows, four feature lanes. Partial sums stay in each PE.
module fc_pe_array_4x4 (
    input wire clk, rst_n,
    input wire clear_sum, mac_valid,
    input wire [3:0] row_valid,
    input wire [31:0] data_flat,
    input wire [127:0] weight_flat,
    output wire [511:0] pe_sums_flat,
    output wire [127:0] neuron_sums_flat
);
    wire signed [31:0] pe_sum [0:3][0:3];
    genvar r, c;
    generate
        for (r=0; r<4; r=r+1) begin : PE_ROW
            for (c=0; c<4; c=c+1) begin : PE_COL
                fc_pe_mac u_pe (
                    .clk(clk), .rst_n(rst_n),
                    .clear_sum(clear_sum),
                    .mac_valid(mac_valid && row_valid[r]),
                    .data_in(data_flat[8*c +: 8]),
                    .weight_in(weight_flat[8*(4*r+c) +: 8]),
                    .row_sum(pe_sum[r][c])
                );
                assign pe_sums_flat[32*(4*r+c) +: 32] = pe_sum[r][c];
            end
            // Balanced, combinational reduction; no bias yet.
            wire signed [31:0] sum01, sum23, neuron_sum;
            assign sum01 = pe_sum[r][0] + pe_sum[r][1];
            assign sum23 = pe_sum[r][2] + pe_sum[r][3];
            assign neuron_sum = sum01 + sum23;
            assign neuron_sums_flat[32*r +: 32] = neuron_sum;
        end
    endgenerate
endmodule
