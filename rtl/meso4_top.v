`timescale 1ns / 1ps
// Complete Meso4, sequential layers. Configure all memories before start.
module meso4_top #(
    parameter integer CONV1_SHIFT = 4,
    parameter integer CONV2_SHIFT = 4,
    parameter integer CONV3_SHIFT = 4,
    parameter integer CONV4_SHIFT = 4,
    parameter integer FC1_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [2:0] cfg_layer,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire rd_addr,
    output wire signed [31:0] rd_data,
    output wire busy, done,
    output wire out_valid,
    output wire out_neuron,
    output wire signed [31:0] out_data,
    output wire predicted_class,
    output wire class_valid
);
    localparam [2:0] IDLE=3'd0, RUN5=3'd1,
        COPY_READ=3'd2, COPY_WRITE=3'd3,
        START_FC2=3'd4, RUN_FC2=3'd5, DONE=3'd6;
    reg [2:0] state;
    reg backbone_done_seen;
    reg [3:0] copy_addr;
    reg [4:0] copy_count; // 0..16 accepted FC1 -> FC2 writes

    wire c5_busy, c5_done, c5_ready;
    wire fc1_valid;
    wire [3:0] fc1_neuron;
    wire signed [7:0] fc1_data, fc1_rd_data;
    wire fc2_busy, fc2_done, fc2_ready, fc2_class_valid;
    wire [1:0] fc2_output_count;
    wire [5:0] fc2_mac_count;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    // The child class is registered before the parent DONE state.
    assign class_valid = done;
    wire idle_ready = rst_n && (state == IDLE) && !c5_busy && !fc2_busy;
    assign cfg_ready = idle_ready && !start && c5_ready && fc2_ready;
    wire accept_cfg = cfg_we && cfg_ready;
    wire c5_start = idle_ready && start;
    wire fc2_start = rst_n && (state == START_FC2) && !fc2_busy;

    // External layer 5: only FC2 weights and biases.
    wire c5_cfg_we = accept_cfg && (cfg_layer < 3'd5);
    wire fc2_external_we = accept_cfg && (cfg_layer == 3'd5) &&
        (((cfg_bank == 3'd1) && (cfg_addr < 16'd32)) ||
         ((cfg_bank == 3'd2) && (cfg_addr < 16'd2)));

    // Internal activation transfer, 1-clock synchronous read latency.
    wire copy_write = rst_n && (state == COPY_WRITE) && fc2_ready;
    wire fc2_cfg_we = copy_write || fc2_external_we;
    wire [2:0] fc2_cfg_bank = (state == COPY_WRITE) ? 3'd0 : cfg_bank;
    wire [15:0] fc2_cfg_addr = (state == COPY_WRITE) ? {12'b0,copy_addr} : cfg_addr;
    wire signed [31:0] fc2_cfg_wdata = (state == COPY_WRITE) ?
        {{24{fc1_rd_data[7]}},fc1_rd_data} : cfg_wdata;

    meso4_conv1234_fc1_top #(
        .CONV1_SHIFT(CONV1_SHIFT), .CONV2_SHIFT(CONV2_SHIFT),
        .CONV3_SHIFT(CONV3_SHIFT), .CONV4_SHIFT(CONV4_SHIFT), .FC1_SHIFT(FC1_SHIFT)
    ) u_backbone (
        .clk(clk), .rst_n(rst_n), .start(c5_start),
        .cfg_we(c5_cfg_we), .cfg_layer(cfg_layer), .cfg_bank(cfg_bank),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_ready(c5_ready),
        .rd_addr(copy_addr), .rd_data(fc1_rd_data),
        .busy(c5_busy), .done(c5_done), .out_valid(fc1_valid),
        .out_neuron(fc1_neuron), .out_data(fc1_data)
    );

    fc2_stage_top u_fc2 (
        .clk(clk), .rst_n(rst_n), .start(fc2_start),
        .cfg_we(fc2_cfg_we), .cfg_bank(fc2_cfg_bank), .cfg_addr(fc2_cfg_addr),
        .cfg_wdata(fc2_cfg_wdata), .cfg_ready(fc2_ready),
        .rd_addr(rd_addr), .rd_data(rd_data), .busy(fc2_busy), .done(fc2_done),
        .out_valid(out_valid), .out_neuron(out_neuron), .out_data(out_data),
        .output_count(fc2_output_count), .mac_count(fc2_mac_count),
        .predicted_class(predicted_class), .class_valid(fc2_class_valid)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            backbone_done_seen <= 1'b0;
            copy_addr <= 4'd0;
            copy_count <= 5'd0;
        end else begin
            case (state)
                IDLE: if (c5_start) begin
                    backbone_done_seen <= 1'b0;
                    copy_addr <= 4'd0;
                    copy_count <= 5'd0;
                    state <= RUN5;
                end
                RUN5: begin
                    if (c5_done) backbone_done_seen <= 1'b1;
                    if ((backbone_done_seen || c5_done) && !c5_busy)
                        state <= COPY_READ;
                end
                COPY_READ: state <= COPY_WRITE;
                COPY_WRITE: if (copy_write) begin
                    copy_count <= copy_count + 5'd1;
                    if (copy_addr == 4'd15)
                        state <= START_FC2;
                    else begin
                        copy_addr <= copy_addr + 4'd1;
                        state <= COPY_READ;
                    end
                end
                START_FC2: if (fc2_start) state <= RUN_FC2;
                RUN_FC2: if (fc2_done) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
