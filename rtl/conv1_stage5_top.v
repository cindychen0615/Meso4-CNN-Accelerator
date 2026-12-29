`timescale 1ns / 1ps
// Stage5 complete Conv1 pipeline, 128x128 default:
// RGB 3x128x128 -> 8 x 128x128 INT32 conv -> folded BN Q8 -> ReLU
// -> MaxPool(2,2) -> signed INT8 requant -> 8x64x64 pool RAM.
// Config bank=0 image INT8, 1 weights INT8, 2 biases INT32,
//             3 BN gain Q8, 4 BN offset Q8.
// Input & weights must be written entirely before asserting start.
// POOL READBACK IS SYNCHRONOUS: drive rd_addr, advance clk, read rd_data.
module conv1_stage5_top #(
    parameter integer IMG_W = 128,
    parameter integer IMG_H = 128,
    parameter integer QUANT_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    input wire [15:0] rd_addr,
    output reg signed [7:0] rd_data,
    output wire busy,
    output reg done,
    output reg out_valid,
    output reg [2:0] out_filter,
    output reg [6:0] out_x, out_y,
    output reg signed [7:0] out_data,
    output reg [15:0] pool_count,
    output wire [21:0] mac_count
);
    localparam integer POOL_W = IMG_W/2;
    localparam integer POOL_H = IMG_H/2;
    localparam integer POOL_SIZE = 8*POOL_W*POOL_H;

    wire conv_busy, conv_done, conv_valid;
    wire [2:0] conv_filter;
    wire [6:0] conv_x, conv_y;
    wire signed [31:0] conv_data;
    wire conv_cfg_we = cfg_we && (cfg_bank <= 3'd2);
    conv1_rs2d_stage5 #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_conv (
        .clk(clk), .rst_n(rst_n), .start(start),
        .cfg_we(conv_cfg_we), .cfg_bank(cfg_bank[1:0]),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .busy(conv_busy), .done(conv_done), .out_valid(conv_valid),
        .out_filter(conv_filter), .out_x(conv_x), .out_y(conv_y),
        .out_data(conv_data), .mac_count(mac_count)
    );
    assign busy = conv_busy;

    reg signed [31:0] bn_gain_q8   [0:7];
    reg signed [31:0] bn_offset_q8 [0:7];
    always @(posedge clk) begin
        if (cfg_we && !busy && cfg_addr < 16'd8) begin
            if (cfg_bank == 3'd3) bn_gain_q8[cfg_addr[2:0]] <= cfg_wdata;
            if (cfg_bank == 3'd4) bn_offset_q8[cfg_addr[2:0]] <= cfg_wdata;
        end
    end

    wire signed [31:0] bn_data;
    wire signed [31:0] relu_data;
    bn_fixed_q8 u_bn (
        .in_data(conv_data),
        .gain_q8(bn_gain_q8[conv_filter]),
        .offset_q8(bn_offset_q8[conv_filter]),
        .out_data(bn_data)
    );
    relu_int32 u_relu (.in_data(bn_data), .out_data(relu_data));

    wire pool_valid;
    wire [2:0] pool_filter;
    wire [6:0] pool_x, pool_y;
    wire signed [31:0] pool_data;
    maxpool2x2_stage5 #(.IMG_W(IMG_W), .IMG_H(IMG_H)) u_pool (
        .clk(clk), .rst_n(rst_n),
        .in_valid(conv_valid), .in_filter(conv_filter),
        .in_x(conv_x), .in_y(conv_y), .in_data(relu_data),
        .out_valid(pool_valid), .out_filter(pool_filter),
        .out_x(pool_x), .out_y(pool_y), .out_data(pool_data)
    );
    wire signed [7:0] quant_data;
    requant_int8 #(.SHIFT(QUANT_SHIFT)) u_quant (
        .in_data(pool_data), .out_data(quant_data)
    );

    // Pooling output memory: 8 * (IMG_W/2) * (IMG_H/2) signed INT8 values.
    // IMPORTANT: Memory accesses use ONLY posedge clk, with no async reset.
    // Read: one synchronous read port; write: one synchronous write port.
    // This is a BRAM-friendly simple-dual-port memory access pattern.
    (* ram_style = "block" *) reg signed [7:0] output_mem [0:POOL_SIZE-1];
    wire [15:0] pool_wr_addr;
    assign pool_wr_addr = pool_filter*(POOL_W*POOL_H) +
                          pool_y*POOL_W + pool_x;

    always @(posedge clk) begin
        rd_data <= output_mem[rd_addr];
        if (rst_n && pool_valid)
            output_mem[pool_wr_addr] <= quant_data;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            done <= 1'b0;
            out_valid <= 1'b0;
            out_filter <= 3'd0;
            out_x <= 7'd0;
            out_y <= 7'd0;
            out_data <= 8'sd0;
            pool_count <= 16'd0;
        end else begin
            done <= conv_done;
            out_valid <= 1'b0;
            if (start && !busy) pool_count <= 16'd0;
            if (pool_valid) begin
                out_valid <= 1'b1;
                out_filter <= pool_filter;
                out_x <= pool_x;
                out_y <= pool_y;
                out_data <= quant_data;
                pool_count <= pool_count + 16'd1;
            end
        end
    end
endmodule
