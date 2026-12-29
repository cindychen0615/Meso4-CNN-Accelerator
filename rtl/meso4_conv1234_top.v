`timescale 1ns / 1ps
// Reuse the validated Conv1+Conv2+Conv3 integration; append Conv4.
// Start is a one-clock pulse while idle. All parameters loaded before start.
module meso4_conv1234_top #(
    parameter integer CONV1_SHIFT = 4,
    parameter integer CONV2_SHIFT = 4,
    parameter integer CONV3_SHIFT = 4,
    parameter integer CONV4_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [1:0] cfg_layer,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire [7:0] rd_addr,
    output wire signed [7:0] rd_data,
    output wire busy, done,
    output wire out_valid,
    output wire [3:0] out_filter,
    output wire [3:0] out_x, out_y,
    output wire signed [7:0] out_data
);
    localparam [2:0] IDLE=3'd0, RUN123=3'd1,
        COPY_READ=3'd2, COPY_WRITE=3'd3,
        START4=3'd4, RUN4=3'd5, DONE=3'd6;
    reg [2:0] state;
    reg conv123_done_seen;
    reg [11:0] copy_addr;
    reg [12:0] copy_count; // 0..4096 accepted Conv3 -> Conv4 writes

    wire c123_busy, c123_done, c123_ready;
    wire c3_valid;
    wire [3:0] c3_filter;
    wire [4:0] c3_x, c3_y;
    wire signed [7:0] c3_data, c3_rd_data;
    wire c4_busy, c4_done, c4_ready;
    wire [8:0] c4_pool_count;
    wire [20:0] c4_mac_count;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    wire idle_ready = rst_n && (state == IDLE) && !c123_busy && !c4_busy;
    assign cfg_ready = idle_ready && !start && c123_ready && c4_ready;
    wire accept_cfg = cfg_we && cfg_ready;
    wire c123_start = idle_ready && start;
    wire c4_start = rst_n && (state == START4) && !c4_busy;

    // Layers 0..2 use the existing integration; layer 3 is Conv4.
    wire c123_cfg_we = accept_cfg && (cfg_layer < 2'd3);
    wire c4_external_we = accept_cfg && (cfg_layer == 2'd3) &&
        (((cfg_bank == 3'd1) && (cfg_addr < 16'd6400)) ||
         ((cfg_bank >= 3'd2) && (cfg_bank <= 3'd4) && (cfg_addr < 16'd16)));

    // The Conv3 RAM read is synchronous. COPY_READ updates c3_rd_data;
    // COPY_WRITE consumes it at the following rising edge.
    wire copy_write = rst_n && (state == COPY_WRITE) && c4_ready;
    wire c4_cfg_we = copy_write || c4_external_we;
    wire [2:0] c4_cfg_bank = (state == COPY_WRITE) ? 3'd0 : cfg_bank;
    wire [15:0] c4_cfg_addr = (state == COPY_WRITE) ? {4'b0000,copy_addr} : cfg_addr;
    wire signed [31:0] c4_cfg_wdata = (state == COPY_WRITE) ?
        {{24{c3_rd_data[7]}},c3_rd_data} : cfg_wdata;

    meso4_conv123_top #(.CONV1_SHIFT(CONV1_SHIFT), .CONV2_SHIFT(CONV2_SHIFT),
                         .CONV3_SHIFT(CONV3_SHIFT)) u_conv123 (
        .clk(clk), .rst_n(rst_n), .start(c123_start),
        .cfg_we(c123_cfg_we), .cfg_layer(cfg_layer),
        .cfg_bank(cfg_bank), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .cfg_ready(c123_ready), .rd_addr(copy_addr), .rd_data(c3_rd_data),
        .busy(c123_busy), .done(c123_done), .out_valid(c3_valid),
        .out_filter(c3_filter), .out_x(c3_x), .out_y(c3_y), .out_data(c3_data)
    );
    conv4_stage_top #(.QUANT_SHIFT(CONV4_SHIFT)) u_conv4 (
        .clk(clk), .rst_n(rst_n), .start(c4_start),
        .cfg_we(c4_cfg_we), .cfg_bank(c4_cfg_bank), .cfg_addr(c4_cfg_addr),
        .cfg_wdata(c4_cfg_wdata), .cfg_ready(c4_ready),
        .rd_addr(rd_addr), .rd_data(rd_data), .busy(c4_busy), .done(c4_done),
        .out_valid(out_valid), .out_filter(out_filter), .out_x(out_x),
        .out_y(out_y), .out_data(out_data), .pool_count(c4_pool_count),
        .mac_count(c4_mac_count)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            conv123_done_seen <= 1'b0;
            copy_addr <= 12'd0;
            copy_count <= 13'd0;
        end else begin
            case (state)
                IDLE: if (c123_start) begin
                    conv123_done_seen <= 1'b0;
                    copy_addr <= 12'd0;
                    copy_count <= 13'd0;
                    state <= RUN123;
                end
                RUN123: begin
                    if (c123_done) conv123_done_seen <= 1'b1;
                    // Existing Conv123 done guarantees Conv3 RAM is committed.
                    if ((conv123_done_seen || c123_done) && !c123_busy)
                        state <= COPY_READ;
                end
                COPY_READ: state <= COPY_WRITE;
                COPY_WRITE: if (copy_write) begin
                    copy_count <= copy_count + 13'd1;
                    if (copy_addr == 12'd4095)
                        state <= START4;
                    else begin
                        copy_addr <= copy_addr + 12'd1;
                        state <= COPY_READ;
                    end
                end
                START4: if (c4_start) state <= RUN4;
                RUN4: if (c4_done) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
