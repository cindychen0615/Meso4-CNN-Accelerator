`timescale 1ns / 1ps

// FC2: 16 features, 2 neurons; reuse the 4x4 FC PE array.
// Both external memories have fixed one-cycle synchronous read latency.
module fc2_controller (
    input wire clk, rst_n,
    input wire start,
    output wire busy, done,
    output wire mem_rd_en,
    output wire [1:0] activation_raddr,
    output wire [1:0] weight_raddr,
    output wire clear_sum, mac_valid,
    output wire [3:0] row_valid,
    output reg [1:0] mac_feature_idx,
    output wire group_valid,
    input wire group_ready
);
    localparam [2:0] IDLE   = 3'd0,
                     CLEAR  = 3'd1,
                     RUN    = 3'd2,
                     OUTPUT = 3'd3,
                     DONE   = 3'd4;
    reg [2:0] state;
    reg [2:0] issue_count;
    reg read_pending;

    assign busy = (state != IDLE);
    assign done = rst_n && (state == DONE);
    assign clear_sum = rst_n && (state == CLEAR);
    assign mem_rd_en = rst_n && (state == RUN) && (issue_count < 3'd4);
    assign activation_raddr = issue_count[1:0];
    assign weight_raddr = issue_count[1:0];
    assign mac_valid = rst_n && (state == RUN) && read_pending;
    assign row_valid = 4'b0011;
    assign group_valid = rst_n && (state == OUTPUT);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            issue_count <= 3'd0;
            read_pending <= 1'b0;
            mac_feature_idx <= 2'd0;
        end else begin
            read_pending <= mem_rd_en;
            if (mem_rd_en) begin
                mac_feature_idx <= activation_raddr;
                issue_count <= issue_count + 3'd1;
            end
            case (state)
                IDLE: if (start) state <= CLEAR;
                CLEAR: begin
                    issue_count <= 3'd0;
                    mac_feature_idx <= 2'd0;
                    state <= RUN;
                end
                RUN: if (mac_valid && mac_feature_idx == 2'd3)
                    state <= OUTPUT;
                OUTPUT: if (group_ready) state <= DONE;
                DONE: state <= IDLE;
                default: state <= IDLE;
            endcase
        end
    end
endmodule
