`timescale 1ns / 1ps
// Sequential Conv1 -> synchronous CHW RAM copy -> Conv2.
// Existing Conv1/Conv2 RTL remains unchanged. Pulse start for one clock.
// Configure layer 0 banks 0..4; layer 1 banks 1..4 (bank 0 is internal).
module meso4_conv12_top #(
    parameter integer CONV1_SHIFT = 4,
    parameter integer CONV2_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we, cfg_layer,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire [12:0] rd_addr,
    output wire signed [7:0] rd_data,
    output wire busy, done,
    output wire out_valid,
    output wire [2:0] out_filter,
    output wire [5:0] out_x, out_y,
    output wire signed [7:0] out_data
);
    localparam [2:0] IDLE=3'd0, RUN1=3'd1,
        COPY_READ=3'd2, COPY_WRITE=3'd3,
        START2=3'd4, RUN2=3'd5, DONE=3'd6;
    reg [2:0] state;
    reg conv1_done_seen;
    reg [14:0] copy_addr;
    reg [15:0] copy_count; // 0..32768 (debug)

    wire c1_busy, c1_done, c1_valid;
    wire [2:0] c1_filter;
    wire [6:0] c1_x, c1_y;
    wire signed [7:0] c1_data, c1_rd_data;
    wire [15:0] c1_pool_count;
    wire [21:0] c1_mac_count;
    wire c2_busy, c2_done, c2_ready;
    wire [13:0] c2_pool_count;
    wire [22:0] c2_mac_count;

    assign busy = (state != IDLE);
    assign done = (state == DONE);
    wire idle_ready = rst_n && (state == IDLE) && !c1_busy && !c2_busy;
    assign cfg_ready = idle_ready && !start && c2_ready;
    wire accept_cfg = cfg_we && cfg_ready;
    wire c1_start = idle_ready && start;
    wire c2_start = rst_n && (state == START2) && !c2_busy;
    wire c1_cfg_we = accept_cfg && !cfg_layer &&
        (((cfg_bank == 3'd0) && (cfg_addr < 16'd49152)) ||
         ((cfg_bank == 3'd1) && (cfg_addr < 16'd216)) ||
         ((cfg_bank >= 3'd2) && (cfg_bank <= 3'd4) && (cfg_addr < 16'd8)));
    wire c2_external_we = accept_cfg && cfg_layer &&
        (((cfg_bank == 3'd1) && (cfg_addr < 16'd1600)) ||
         ((cfg_bank >= 3'd2) && (cfg_bank <= 3'd4) && (cfg_addr < 16'd8)));

    // Conv1 read is synchronous; COPY_READ gives its RAM one rising edge.
    // COPY_WRITE consumes c1_rd_data on the NEXT rising edge.
    wire copy_write = rst_n && (state == COPY_WRITE) && c2_ready;
    wire c2_cfg_we = copy_write || c2_external_we;
    wire [2:0] c2_cfg_bank = (state == COPY_WRITE) ? 3'd0 : cfg_bank;
    wire [15:0] c2_cfg_addr = (state == COPY_WRITE) ? {1'b0,copy_addr} : cfg_addr;
    wire signed [31:0] c2_cfg_wdata = (state == COPY_WRITE) ?
        {{24{c1_rd_data[7]}},c1_rd_data} : cfg_wdata;

    conv1_stage5_top #(.IMG_W(128), .IMG_H(128), .QUANT_SHIFT(CONV1_SHIFT)) u_conv1 (
        .clk(clk), .rst_n(rst_n), .start(c1_start),
        .cfg_we(c1_cfg_we), .cfg_bank(cfg_bank), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .rd_addr({1'b0,copy_addr}), .rd_data(c1_rd_data),
        .busy(c1_busy), .done(c1_done), .out_valid(c1_valid),
        .out_filter(c1_filter), .out_x(c1_x), .out_y(c1_y), .out_data(c1_data),
        .pool_count(c1_pool_count), .mac_count(c1_mac_count)
    );
    conv2_stage_top #(.QUANT_SHIFT(CONV2_SHIFT)) u_conv2 (
        .clk(clk), .rst_n(rst_n), .start(c2_start),
        .cfg_we(c2_cfg_we), .cfg_bank(c2_cfg_bank), .cfg_addr(c2_cfg_addr), .cfg_wdata(c2_cfg_wdata),
        .cfg_ready(c2_ready), .rd_addr(rd_addr), .rd_data(rd_data),
        .busy(c2_busy), .done(c2_done), .out_valid(out_valid),
        .out_filter(out_filter), .out_x(out_x), .out_y(out_y), .out_data(out_data),
        .pool_count(c2_pool_count), .mac_count(c2_mac_count)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            conv1_done_seen <= 1'b0;
            copy_addr <= 15'd0;
            copy_count <= 16'd0;
        end else begin
            case (state)
                IDLE: if (c1_start) begin
                    conv1_done_seen <= 1'b0;
                    copy_addr <= 15'd0;
                    copy_count <= 16'd0;
                    state <= RUN1;
                end
                RUN1: begin
                    if (c1_done) conv1_done_seen <= 1'b1;
                    // Also wait for the final pooled value to be committed.
                    if ((conv1_done_seen || c1_done) && !c1_busy &&
                        (c1_pool_count == 16'd32768))
                        state <= COPY_READ;
                end
                COPY_READ: state <= COPY_WRITE;
                COPY_WRITE: if (copy_write) begin
                    copy_count <= copy_count + 16'd1;
                    if (copy_addr == 15'd32767)
                        state <= START2;
                    else begin
                        copy_addr <= copy_addr + 15'd1;
                        state <= COPY_READ;
                    end
                end
                START2: if (c2_start) state <= RUN2;
                RUN2: if (c2_done) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
