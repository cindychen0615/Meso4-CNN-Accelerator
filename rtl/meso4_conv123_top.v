`timescale 1ns / 1ps
// Reuse the validated Conv1+Conv2 integration; append Conv3.
// Start is a one-clock pulse while idle. All parameters loaded before start.
module meso4_conv123_top #(
    parameter integer CONV1_SHIFT = 4,
    parameter integer CONV2_SHIFT = 4,
    parameter integer CONV3_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [1:0] cfg_layer,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire [11:0] rd_addr,
    output wire signed [7:0] rd_data,
    output wire busy, done,
    output wire out_valid,
    output wire [3:0] out_filter,
    output wire [4:0] out_x, out_y,
    output wire signed [7:0] out_data
);
    localparam [2:0] IDLE=3'd0, RUN12=3'd1,
        COPY_READ=3'd2, COPY_WRITE=3'd3,
        START3=3'd4, RUN3=3'd5, DONE=3'd6;
    reg [2:0] state;
    reg conv12_done_seen;
    reg [12:0] copy_addr;
    reg [13:0] copy_count; // 0..8192 accepted Conv2 -> Conv3 writes

    wire c12_busy, c12_done, c12_ready;
    wire c2_valid;
    wire [2:0] c2_filter;
    wire [5:0] c2_x, c2_y;
    wire signed [7:0] c2_data, c2_rd_data;
    wire c3_busy, c3_done, c3_ready;
    wire [12:0] c3_pool_count;
    wire [21:0] c3_mac_count;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    wire idle_ready = rst_n && (state == IDLE) && !c12_busy && !c3_busy;
    assign cfg_ready = idle_ready && !start && c12_ready && c3_ready;
    wire accept_cfg = cfg_we && cfg_ready;
    wire c12_start = idle_ready && start;
    wire c3_start = rst_n && (state == START3) && !c3_busy;

    // Layer 0 and 1 addresses are checked by the existing integration.
    wire c12_cfg_we = accept_cfg && (cfg_layer < 2'd2);
    wire c3_external_we = accept_cfg && (cfg_layer == 2'd2) &&
        (((cfg_bank == 3'd1) && (cfg_addr < 16'd3200)) ||
         ((cfg_bank >= 3'd2) && (cfg_bank <= 3'd4) && (cfg_addr < 16'd16)));

    // The Conv2 RAM read is synchronous. COPY_READ updates c2_rd_data;
    // COPY_WRITE consumes it at the following rising edge.
    wire copy_write = rst_n && (state == COPY_WRITE) && c3_ready;
    wire c3_cfg_we = copy_write || c3_external_we;
    wire [2:0] c3_cfg_bank = (state == COPY_WRITE) ? 3'd0 : cfg_bank;
    wire [15:0] c3_cfg_addr = (state == COPY_WRITE) ? {3'b000,copy_addr} : cfg_addr;
    wire signed [31:0] c3_cfg_wdata = (state == COPY_WRITE) ?
        {{24{c2_rd_data[7]}},c2_rd_data} : cfg_wdata;

    meso4_conv12_top #(.CONV1_SHIFT(CONV1_SHIFT), .CONV2_SHIFT(CONV2_SHIFT)) u_conv12 (
        .clk(clk), .rst_n(rst_n), .start(c12_start),
        .cfg_we(c12_cfg_we), .cfg_layer(cfg_layer[0]),
        .cfg_bank(cfg_bank), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .cfg_ready(c12_ready), .rd_addr(copy_addr), .rd_data(c2_rd_data),
        .busy(c12_busy), .done(c12_done), .out_valid(c2_valid),
        .out_filter(c2_filter), .out_x(c2_x), .out_y(c2_y), .out_data(c2_data)
    );
    conv3_stage_top #(.QUANT_SHIFT(CONV3_SHIFT)) u_conv3 (
        .clk(clk), .rst_n(rst_n), .start(c3_start),
        .cfg_we(c3_cfg_we), .cfg_bank(c3_cfg_bank), .cfg_addr(c3_cfg_addr),
        .cfg_wdata(c3_cfg_wdata), .cfg_ready(c3_ready),
        .rd_addr(rd_addr), .rd_data(rd_data), .busy(c3_busy), .done(c3_done),
        .out_valid(out_valid), .out_filter(out_filter), .out_x(out_x),
        .out_y(out_y), .out_data(out_data), .pool_count(c3_pool_count),
        .mac_count(c3_mac_count)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            conv12_done_seen <= 1'b0;
            copy_addr <= 13'd0;
            copy_count <= 14'd0;
        end else begin
            case (state)
                IDLE: if (c12_start) begin
                    conv12_done_seen <= 1'b0;
                    copy_addr <= 13'd0;
                    copy_count <= 14'd0;
                    state <= RUN12;
                end
                RUN12: begin
                    if (c12_done) conv12_done_seen <= 1'b1;
                    // Existing Conv12 done guarantees Conv2 RAM is committed.
                    if ((conv12_done_seen || c12_done) && !c12_busy)
                        state <= COPY_READ;
                end
                COPY_READ: state <= COPY_WRITE;
                COPY_WRITE: if (copy_write) begin
                    copy_count <= copy_count + 14'd1;
                    if (copy_addr == 13'd8191)
                        state <= START3;
                    else begin
                        copy_addr <= copy_addr + 13'd1;
                        state <= COPY_READ;
                    end
                end
                START3: if (c3_start) state <= RUN3;
                RUN3: if (c3_done) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
