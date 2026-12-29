`timescale 1ns / 1ps

// FC1: 256 signed INT8 inputs -> 16 signed INT32 outputs (bias included).
// Config addresses: activation i; weight neuron*256+i; bias neuron.
// One-cycle synchronous bank reads; four neurons computed per group.
module fc1_16neurons (
    input wire clk, rst_n, start,
    output wire busy, done, cfg_ready,
    input wire activation_we,
    input wire [7:0] activation_waddr,
    input wire signed [7:0] activation_wdata,
    input wire weight_we,
    input wire [11:0] weight_waddr,
    input wire signed [7:0] weight_wdata,
    input wire bias_we,
    input wire [3:0] bias_waddr,
    input wire signed [31:0] bias_wdata,
    output wire out_valid,
    input wire out_ready,
    output wire [3:0] out_neuron,
    output wire signed [31:0] out_data
);
    wire [1:0] group_idx;
    wire mem_rd_en, clear_sum, mac_valid, group_valid, group_ready;
    wire [5:0] activation_raddr, mac_feature_idx;
    wire [7:0] weight_raddr;
    wire [3:0] row_valid;
    wire [31:0] data_flat;
    wire [127:0] weight_flat, neuron_sums_flat;
    wire [511:0] pe_sums_flat;

    assign cfg_ready = rst_n && !busy && !start;

    // Activation banking: bank=i%4, address=i/4.
    genvar c, r;
    generate
        for (c=0; c<4; c=c+1) begin : ACT_BANK
            localparam [1:0] COL = c;
            reg signed [7:0] mem [0:63];
            reg signed [7:0] rd_data;
            always @(posedge clk) begin
                if (cfg_ready && activation_we && activation_waddr[1:0]==COL)
                    mem[activation_waddr[7:2]] <= activation_wdata;
                else if (mem_rd_en)
                    rd_data <= mem[activation_raddr];
            end
            assign data_flat[8*c +: 8] = rd_data;
        end
        // Weight banking: bank=4*(neuron%4)+(i%4),
        // word=(neuron/4)*64+i/4. External order is neuron-major.
        for (r=0; r<4; r=r+1) begin : W_ROW
            for (c=0; c<4; c=c+1) begin : W_COL
                localparam [1:0] ROW = r;
                localparam [1:0] COL = c;
                reg signed [7:0] mem [0:255];
                reg signed [7:0] rd_data;
                always @(posedge clk) begin
                    if (cfg_ready && weight_we &&
                        weight_waddr[9:8]==ROW && weight_waddr[1:0]==COL)
                        mem[{weight_waddr[11:10], weight_waddr[7:2]}] <= weight_wdata;
                    else if (mem_rd_en)
                        rd_data <= mem[weight_raddr];
                end
                assign weight_flat[8*(4*r+c) +: 8] = rd_data;
            end
        end
    endgenerate

    reg signed [31:0] bias_mem [0:15];
    always @(posedge clk) begin
        if (cfg_ready && bias_we)
            bias_mem[bias_waddr] <= bias_wdata;
    end

    fc1_controller u_ctrl (
        .clk(clk), .rst_n(rst_n), .start(start), .busy(busy), .done(done),
        .group_idx(group_idx), .mem_rd_en(mem_rd_en),
        .activation_raddr(activation_raddr), .weight_raddr(weight_raddr),
        .clear_sum(clear_sum), .mac_valid(mac_valid), .row_valid(row_valid),
        .mac_feature_idx(mac_feature_idx), .group_valid(group_valid),
        .group_ready(group_ready)
    );
    fc_pe_array_4x4 u_array (
        .clk(clk), .rst_n(rst_n), .clear_sum(clear_sum), .mac_valid(mac_valid),
        .row_valid(row_valid), .data_flat(data_flat), .weight_flat(weight_flat),
        .pe_sums_flat(pe_sums_flat), .neuron_sums_flat(neuron_sums_flat)
    );

    // Serialize four group sums. Keep the controller in OUTPUT until the
    // fourth neuron is accepted; all PE sums stay stable during stalls.
    reg [1:0] emit_row;
    wire signed [31:0] selected_sum;
    assign out_valid = group_valid;
    assign out_neuron = {group_idx, emit_row};
    assign selected_sum = $signed(neuron_sums_flat[32*emit_row +: 32]);
    // INT32 wraparound, not saturation. Configure bias in accumulator units.
    assign out_data = selected_sum + bias_mem[out_neuron];
    assign group_ready = group_valid && out_ready && (emit_row == 2'd3);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            emit_row <= 2'd0;
        else if (out_valid && out_ready) begin
            if (emit_row == 2'd3)
                emit_row <= 2'd0;
            else
                emit_row <= emit_row + 2'd1;
        end
    end
endmodule
