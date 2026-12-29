`timescale 1ns / 1ps

// FC2 final stage: raw INT32 logits, synchronous readback and signed argmax.
module fc2_stage_top (
    input wire clk, rst_n, start,
    input wire cfg_we,
    input wire [2:0] cfg_bank,
    input wire [15:0] cfg_addr,
    input wire signed [31:0] cfg_wdata,
    output wire cfg_ready,
    input wire rd_addr,
    output reg signed [31:0] rd_data,
    output wire busy, done,
    output reg out_valid,
    output reg out_neuron,
    output reg signed [31:0] out_data,
    output reg [1:0] output_count,
    output reg [5:0] mac_count,
    output reg predicted_class,
    output wire class_valid
);
    localparam [1:0] IDLE=2'd0, RUN=2'd1,
                     CLASSIFY=2'd2, DONE=2'd3;
    reg [1:0] state;
    reg core_done_seen;
    wire core_busy, core_done, core_cfg_ready;
    wire core_valid, core_neuron;
    wire signed [31:0] core_data;
    wire core_start = rst_n && (state == IDLE) && start;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    assign class_valid = done;
    assign cfg_ready = rst_n && (state == IDLE) && !start && core_cfg_ready;
    wire cfg_accept = cfg_we && cfg_ready;

    // Reuse the Stage 2 core without modification.
    fc2_2neurons u_fc (
        .clk(clk), .rst_n(rst_n), .start(core_start),
        .busy(core_busy), .done(core_done), .cfg_ready(core_cfg_ready),
        .activation_we(cfg_accept && cfg_bank==3'd0 && cfg_addr<16'd16),
        .activation_waddr(cfg_addr[3:0]),
        .activation_wdata(cfg_wdata[7:0]),
        .weight_we(cfg_accept && cfg_bank==3'd1 && cfg_addr<16'd32),
        .weight_waddr(cfg_addr[4:0]),
        .weight_wdata(cfg_wdata[7:0]),
        .bias_we(cfg_accept && cfg_bank==3'd2 && cfg_addr<16'd2),
        .bias_waddr(cfg_addr[0]), .bias_wdata(cfg_wdata),
        .out_valid(core_valid), .out_ready(1'b1),
        .out_neuron(core_neuron), .out_data(core_data)
    );

    // No reset on memory; read data is meaningful after completed inference.
    reg signed [31:0] logit_mem [0:1];
    wire output_write = rst_n && (state == RUN) && core_valid;
    always @(posedge clk) begin
        rd_data <= logit_mem[rd_addr];
        if (output_write)
            logit_mem[core_neuron] <= core_data;
    end

    // Signed comparison, without subtraction (no comparator overflow).
    // Equal logits select class 0. Both logits must have the same scale.
    wire argmax_class = ($signed(logit_mem[1]) > $signed(logit_mem[0]));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            core_done_seen <= 1'b0;
            out_valid <= 1'b0;
            out_neuron <= 1'b0;
            out_data <= 32'sd0;
            output_count <= 2'd0;
            mac_count <= 6'd0;
            predicted_class <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            case (state)
                IDLE: if (core_start) begin
                    state <= RUN;
                    core_done_seen <= 1'b0;
                    output_count <= 2'd0;
                    mac_count <= 6'd0;
                end
                RUN: begin
                    if (core_done) core_done_seen <= 1'b1;
                    if (output_write) begin
                        out_valid <= 1'b1;
                        out_neuron <= core_neuron;
                        out_data <= core_data;
                        output_count <= output_count + 2'd1;
                        // Scheduled MACs represented by completed neurons.
                        mac_count <= mac_count + 6'd16;
                    end
                    if ((core_done_seen || core_done) &&
                        ((output_count == 2'd2) ||
                         (output_write && output_count == 2'd1)))
                        state <= CLASSIFY;
                end
                CLASSIFY: begin
                    predicted_class <= argmax_class;
                    state <= DONE;
                end
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
