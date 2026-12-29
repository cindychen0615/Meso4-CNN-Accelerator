`timescale 1ns / 1ps
// Conv3 final stage: CHW 32x32x8 INT8 -> CHW 16x16x16 INT8.
// Configure banks 0..4 completely before pulsing start while idle.
// Educational Q8 affine BN and power-of-two requant; not trained calibration.
module conv3_stage_top #(
    parameter integer QUANT_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire [11:0] rd_addr,
    output reg signed [7:0] rd_data,
    output wire busy, done,
    output reg out_valid,
    output reg [3:0] out_filter,
    output reg [4:0] out_x, out_y,
    output reg signed [7:0] out_data,
    output reg [12:0] pool_count,
    output reg [21:0] mac_count
);
    localparam [1:0] IDLE=0, RUN=1, DONE=2;
    reg [1:0] state;
    reg core_done_seen;
    wire conv_busy, conv_done, conv_valid, conv_cfg_ready;
    wire [3:0] conv_filter;
    wire [4:0] conv_x, conv_y;
    wire signed [31:0] conv_data;
    wire conv_start = rst_n && (state == IDLE) && start;
    assign busy = (state != IDLE);
    assign done = (state == DONE);
    assign cfg_ready = rst_n && (state == IDLE) && !start && conv_cfg_ready;
    wire cfg_accept = cfg_we && cfg_ready;

    // 1. Convolution + bias (unchanged Stage 4 RTL).
    // The downstream pipeline accepts one item per clock without stalls.
    conv3_rs_16filters u_conv (
        .clk(clk), .rst_n(rst_n), .start(conv_start),
        .busy(conv_busy), .done(conv_done), .cfg_ready(conv_cfg_ready),
        .ifmap_we(cfg_accept && cfg_bank == 3'd0 && cfg_addr < 16'd8192),
        .ifmap_waddr(cfg_addr[12:0]), .ifmap_wdata(cfg_wdata[7:0]),
        .weight_we(cfg_accept && cfg_bank == 3'd1 && cfg_addr < 16'd3200),
        .weight_waddr(cfg_addr[11:0]), .weight_wdata(cfg_wdata[7:0]),
        .bias_we(cfg_accept && cfg_bank == 3'd2 && cfg_addr < 16'd16),
        .bias_waddr(cfg_addr[3:0]), .bias_wdata(cfg_wdata),
        .out_valid(conv_valid), .out_ready(1'b1),
        .out_filter(conv_filter), .out_x(conv_x), .out_y(conv_y),
        .out_data(conv_data)
    );

    // 2. BN coefficient configuration, Q8, separate per output filter.
    reg signed [31:0] bn_gain_q8 [0:15];
    reg signed [31:0] bn_offset_q8 [0:15];
    always @(posedge clk) begin
        if (cfg_accept && cfg_addr < 16'd16) begin
            if (cfg_bank == 3'd3) bn_gain_q8[cfg_addr[3:0]] <= cfg_wdata;
            if (cfg_bank == 3'd4) bn_offset_q8[cfg_addr[3:0]] <= cfg_wdata;
        end
    end
    wire signed [31:0] bn_data, relu_data;
    bn_fixed_q8 u_bn (
        .in_data(conv_data), .gain_q8(bn_gain_q8[conv_filter]),
        .offset_q8(bn_offset_q8[conv_filter]), .out_data(bn_data)
    );
    relu_int32 u_relu (.in_data(bn_data), .out_data(relu_data));

    // 3. Use new parameterized pooling module (expects 7-bit coordinates).
    // Its line buffer is safe because the core emits filter, y, x order.
    wire pool_valid;
    wire [3:0] pool_filter;
    wire [6:0] pool_x, pool_y;
    wire signed [31:0] pool_data;
    maxpool2x2_param #(.IMG_W(32), .IMG_H(32), .FILTER_W(4)) u_pool (
        .clk(clk), .rst_n(rst_n),
        .in_valid(conv_valid && (state == RUN)),
        .in_filter(conv_filter), .in_x({2'b00,conv_x}), .in_y({2'b00,conv_y}),
        .in_data(relu_data), .out_valid(pool_valid),
        .out_filter(pool_filter), .out_x(pool_x), .out_y(pool_y),
        .out_data(pool_data)
    );

    // 4. Requantization after BN/ReLU/MaxPool.
    wire signed [7:0] quant_data;
    requant_int8 #(.SHIFT(QUANT_SHIFT)) u_quant (
        .in_data(pool_data), .out_data(quant_data)
    );

    // 5. CHW output RAM: address = filter*256 + y*16 + x.
    // Synchronous read, no array reset. Read only initialized locations.
    (* ram_style = "block" *) reg signed [7:0] output_mem [0:4095];
    wire [11:0] pool_wr_addr = {pool_filter,pool_y[3:0],pool_x[3:0]};
    wire pool_write = rst_n && (state == RUN) && pool_valid;
    always @(posedge clk) begin
        rd_data <= output_mem[rd_addr];
        if (pool_write) output_mem[pool_wr_addr] <= quant_data;
    end

    // 6. Output stream and completion. Done only after the final write.
    // mac_count counts 200 scheduled MACs per accepted raw conv output,
    // including padding, not instantaneous activity of individual PEs.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            core_done_seen <= 0;
            out_valid <= 0;
            out_filter <= 0; out_x <= 0; out_y <= 0; out_data <= 0;
            pool_count <= 0; mac_count <= 0;
        end else begin
            out_valid <= 0;
            case (state)
                IDLE: if (conv_start) begin
                    state <= RUN;
                    core_done_seen <= 0;
                    pool_count <= 0; mac_count <= 0;
                end
                RUN: begin
                    if (conv_done) core_done_seen <= 1;
                    if (conv_valid) mac_count <= mac_count + 22'd200;
                    if (pool_write) begin
                        out_valid <= 1;
                        out_filter <= pool_filter;
                        out_x <= pool_x[4:0]; out_y <= pool_y[4:0];
                        out_data <= quant_data;
                        pool_count <= pool_count + 13'd1;
                    end
                    // Account for nonblocking update of pool_count on this edge.
                    if ((core_done_seen || conv_done) &&
                        ((pool_count == 13'd4096) ||
                         (pool_write && pool_count == 13'd4095)))
                        state <= DONE;
                end
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
