`timescale 1ns/1ps
// One group: 8 filters x 147 signed INT8 weights = 1176 bytes.
// Load 294 little-endian words from AXI reader, in OIHW order.
// Register storage deliberately broadcasts all 9408 bits to the MAC.
module c147_board_conv_weight_group_buf (
    input wire clk_accel,rst,load_start,
    input wire [2:0] load_group,
    output logic load_busy,weights_loaded,
    output logic [2:0] current_group,
    input wire [31:0] weight_word_data,
    input wire weight_word_valid,
    output wire weight_word_ready,
    output wire [9407:0] weight_data
);
    logic [8:0] index_q;
    assign weight_word_ready=load_busy;
    wire take=weight_word_valid && weight_word_ready;
    for(genvar n=0;n<294;n++) begin : word_buf
        logic [31:0] reg_q;
        always_ff @(posedge clk_accel)
            if(!rst && take && index_q==9'(n)) reg_q<=weight_word_data;
        assign weight_data[32*n+:32]=reg_q;
    end
    always_ff @(posedge clk_accel) begin
        if(rst) begin
            index_q<=0; current_group<=0; load_busy<=0; weights_loaded<=0;
        end else if(load_start && !load_busy) begin
            index_q<=0; current_group<=load_group; load_busy<=1; weights_loaded<=0;
        end else if(take) begin
            if(index_q==293) begin load_busy<=0; weights_loaded<=1; end
            else index_q<=index_q+1'b1;
        end
    end
endmodule
