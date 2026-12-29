`timescale 1ns / 1ps
// FC1: 256 INT8 -> 16 INT8. ReLU + power-of-two requant.
// Configure banks 0..2 before start. No output backpressure at this top.
module fc1_stage_top #(
    parameter integer QUANT_SHIFT = 4
)(
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire [3:0] rd_addr,
    output reg signed [7:0] rd_data,
    output wire busy, done,
    output reg out_valid,
    output reg [3:0] out_neuron,
    output reg signed [7:0] out_data,
    output reg [4:0] output_count,
    output reg [12:0] mac_count
);
    localparam [1:0] IDLE=2'd0, RUN=2'd1, DONE=2'd2;
    reg [1:0] state;
    reg core_done_seen;
    wire core_busy, core_done, core_cfg_ready, core_valid;
    wire [3:0] core_neuron;
    wire signed [31:0] core_data;
    wire core_start = rst_n && (state == IDLE) && start;
    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    assign cfg_ready = rst_n && (state == IDLE) && !start && core_cfg_ready;
    wire cfg_accept = cfg_we && cfg_ready;

    fc1_16neurons u_fc (
        .clk(clk), .rst_n(rst_n), .start(core_start),
        .busy(core_busy), .done(core_done), .cfg_ready(core_cfg_ready),
        .activation_we(cfg_accept && cfg_bank==3'd0 && cfg_addr<16'd256),
        .activation_waddr(cfg_addr[7:0]), .activation_wdata(cfg_wdata[7:0]),
        .weight_we(cfg_accept && cfg_bank==3'd1 && cfg_addr<16'd4096),
        .weight_waddr(cfg_addr[11:0]), .weight_wdata(cfg_wdata[7:0]),
        .bias_we(cfg_accept && cfg_bank==3'd2 && cfg_addr<16'd16),
        .bias_waddr(cfg_addr[3:0]), .bias_wdata(cfg_wdata),
        .out_valid(core_valid), .out_ready(1'b1),
        .out_neuron(core_neuron), .out_data(core_data)
    );

    wire signed [31:0] relu_data;
    wire signed [7:0] quant_data;
    relu_int32 u_relu (.in_data(core_data), .out_data(relu_data));
    requant_int8 #(.SHIFT(QUANT_SHIFT)) u_quant (
        .in_data(relu_data), .out_data(quant_data)
    );

    // One address per neuron. Synchronous read; memory is not reset.
    reg signed [7:0] output_mem [0:15];
    wire output_write = rst_n && (state == RUN) && core_valid;
    always @(posedge clk) begin
        rd_data <= output_mem[rd_addr];
        if (output_write)
            output_mem[core_neuron] <= quant_data;
    end

    // Registered output notification: one pulse per written neuron.
    // mac_count credits 256 scheduled MACs per accepted raw output.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            core_done_seen <= 1'b0;
            out_valid <= 1'b0;
            out_neuron <= 4'd0;
            out_data <= 8'sd0;
            output_count <= 5'd0;
            mac_count <= 13'd0;
        end else begin
            out_valid <= 1'b0;
            case (state)
                IDLE: if (core_start) begin
                    state <= RUN;
                    core_done_seen <= 1'b0;
                    output_count <= 5'd0;
                    mac_count <= 13'd0;
                end
                RUN: begin
                    if (core_done) core_done_seen <= 1'b1;
                    if (output_write) begin
                        out_valid <= 1'b1;
                        out_neuron <= core_neuron;
                        out_data <= quant_data;
                        output_count <= output_count + 5'd1;
                        mac_count <= mac_count + 13'd256;
                    end
                    if ((core_done_seen || core_done) &&
                        ((output_count == 5'd16) ||
                         (output_write && output_count == 5'd15)))
                        state <= DONE;
                end
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
