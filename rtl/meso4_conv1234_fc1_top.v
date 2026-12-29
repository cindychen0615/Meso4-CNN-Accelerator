`timescale 1ns / 1ps
// Reuse the validated Conv1..Conv4 integration; append FC1.
// Start is a one-clock pulse while idle. All parameters loaded before start.
module meso4_conv1234_fc1_top #(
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
    input wire [3:0] rd_addr,
    output wire signed [7:0] rd_data,
    output wire busy, done,
    output wire out_valid,
    output wire [3:0] out_neuron,
    output wire signed [7:0] out_data
);
    localparam [2:0] IDLE=3'd0, RUN1234=3'd1,
        COPY_READ=3'd2, COPY_WRITE=3'd3,
        START_FC1=3'd4, RUN_FC1=3'd5, DONE=3'd6;
    reg [2:0] state;
    reg conv1234_done_seen;
    reg [7:0] copy_addr;
    reg [8:0] copy_count; // 0..256 accepted Conv4 -> FC1 writes

    wire c1234_busy, c1234_done, c1234_ready;
    wire c4_valid;
    wire [3:0] c4_filter;
    wire [3:0] c4_x, c4_y;
    wire signed [7:0] c4_data, c4_rd_data;
    wire fc1_busy, fc1_done, fc1_ready;
    wire [4:0] fc1_output_count;
    wire [12:0] fc1_mac_count;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    wire idle_ready = rst_n && (state == IDLE) && !c1234_busy && !fc1_busy;
    assign cfg_ready = idle_ready && !start && c1234_ready && fc1_ready;
    wire accept_cfg = cfg_we && cfg_ready;
    wire c1234_start = idle_ready && start;
    wire fc1_start = rst_n && (state == START_FC1) && !fc1_busy;

    // Layers 0..3 use the existing convolution integration; layer 4 is FC1.
    // Only FC1 weights and biases may be configured externally.
    wire c1234_cfg_we = accept_cfg && (cfg_layer < 3'd4);
    wire fc1_external_we = accept_cfg && (cfg_layer == 3'd4) &&
        (((cfg_bank == 3'd1) && (cfg_addr < 16'd4096)) ||
         ((cfg_bank == 3'd2) && (cfg_addr < 16'd16)));

    // Conv4 CHW RAM address already equals FC1 flattened feature index.
    // COPY_READ updates the synchronous RAM output; COPY_WRITE consumes it.
    wire copy_write = rst_n && (state == COPY_WRITE) && fc1_ready;
    wire fc1_cfg_we = copy_write || fc1_external_we;
    wire [2:0] fc1_cfg_bank = (state == COPY_WRITE) ? 3'd0 : cfg_bank;
    wire [15:0] fc1_cfg_addr = (state == COPY_WRITE) ? {8'b0,copy_addr} : cfg_addr;
    wire signed [31:0] fc1_cfg_wdata = (state == COPY_WRITE) ?
        {{24{c4_rd_data[7]}},c4_rd_data} : cfg_wdata;

    meso4_conv1234_top #(
        .CONV1_SHIFT(CONV1_SHIFT), .CONV2_SHIFT(CONV2_SHIFT),
        .CONV3_SHIFT(CONV3_SHIFT), .CONV4_SHIFT(CONV4_SHIFT)
    ) u_conv1234 (
        .clk(clk), .rst_n(rst_n), .start(c1234_start),
        .cfg_we(c1234_cfg_we), .cfg_layer(cfg_layer[1:0]),
        .cfg_bank(cfg_bank), .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata),
        .cfg_ready(c1234_ready), .rd_addr(copy_addr), .rd_data(c4_rd_data),
        .busy(c1234_busy), .done(c1234_done), .out_valid(c4_valid),
        .out_filter(c4_filter), .out_x(c4_x), .out_y(c4_y), .out_data(c4_data)
    );

    fc1_stage_top #(.QUANT_SHIFT(FC1_SHIFT)) u_fc1 (
        .clk(clk), .rst_n(rst_n), .start(fc1_start),
        .cfg_we(fc1_cfg_we), .cfg_bank(fc1_cfg_bank), .cfg_addr(fc1_cfg_addr),
        .cfg_wdata(fc1_cfg_wdata), .cfg_ready(fc1_ready),
        .rd_addr(rd_addr), .rd_data(rd_data), .busy(fc1_busy), .done(fc1_done),
        .out_valid(out_valid), .out_neuron(out_neuron), .out_data(out_data),
        .output_count(fc1_output_count), .mac_count(fc1_mac_count)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            conv1234_done_seen <= 1'b0;
            copy_addr <= 8'd0;
            copy_count <= 9'd0;
        end else begin
            case (state)
                IDLE: if (c1234_start) begin
                    conv1234_done_seen <= 1'b0;
                    copy_addr <= 8'd0;
                    copy_count <= 9'd0;
                    state <= RUN1234;
                end
                RUN1234: begin
                    if (c1234_done) conv1234_done_seen <= 1'b1;
                    // Existing Conv1234 done guarantees Conv4 RAM is committed.
                    if ((conv1234_done_seen || c1234_done) && !c1234_busy)
                        state <= COPY_READ;
                end
                COPY_READ: state <= COPY_WRITE;
                COPY_WRITE: if (copy_write) begin
                    copy_count <= copy_count + 9'd1;
                    if (copy_addr == 8'd255)
                        state <= START_FC1;
                    else begin
                        copy_addr <= copy_addr + 8'd1;
                        state <= COPY_READ;
                    end
                end
                START_FC1: if (fc1_start) state <= RUN_FC1;
                RUN_FC1: if (fc1_done) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
