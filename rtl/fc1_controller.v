`timescale 1ns / 1ps

// FC1: 256 features, 16 neurons, 4x4 output-stationary PE array.
// External synchronous memory contract: at each rising edge with mem_rd_en,
// both memories register their addressed words. The PE consumes those words
// at the following rising edge (one-cycle read latency, no response stalls).
module fc1_controller (
    input wire clk, rst_n,
    input wire start,
    output wire busy, done,
    output reg [1:0] group_idx,
    output wire mem_rd_en,
    output wire [5:0] activation_raddr,
    output wire [7:0] weight_raddr,
    output wire clear_sum, mac_valid,
    output wire [3:0] row_valid,
    output reg [5:0] mac_feature_idx,
    output wire group_valid,
    input wire group_ready
);
    localparam [2:0] IDLE=3'd0, CLEAR=3'd1, RUN=3'd2,
                     OUTPUT=3'd3, DONE=3'd4;
    reg [2:0] state;
    // Seven bits are needed to represent 64 issued words.
    reg [6:0] issue_count;
    reg read_pending;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    assign clear_sum = rst_n && (state == CLEAR);
    assign mem_rd_en = rst_n && (state == RUN) && (issue_count < 7'd64);
    assign activation_raddr = issue_count[5:0];
    assign weight_raddr = {group_idx, issue_count[5:0]};
    assign mac_valid = rst_n && (state == RUN) && read_pending;
    assign row_valid = 4'b1111;
    assign group_valid = rst_n && (state == OUTPUT);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            group_idx <= 2'd0;
            issue_count <= 7'd0;
            read_pending <= 1'b0;
            mac_feature_idx <= 6'd0;
        end else begin
            // Pipeline tag and valid match the synchronous memory data.
            read_pending <= mem_rd_en;
            if (mem_rd_en) begin
                mac_feature_idx <= activation_raddr;
                issue_count <= issue_count + 7'd1;
            end
            case (state)
                IDLE: if (start) begin
                    group_idx <= 2'd0;
                    state <= CLEAR;
                end
                CLEAR: begin
                    issue_count <= 7'd0;
                    mac_feature_idx <= 6'd0;
                    state <= RUN;
                end
                RUN: begin
                    // Last response is consumed one edge AFTER last request.
                    if (mac_valid && mac_feature_idx == 6'd63)
                        state <= OUTPUT;
                end
                OUTPUT: if (group_ready) begin
                    if (group_idx == 2'd3)
                        state <= DONE;
                    else begin
                        group_idx <= group_idx + 2'd1;
                        state <= CLEAR;
                    end
                end
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
