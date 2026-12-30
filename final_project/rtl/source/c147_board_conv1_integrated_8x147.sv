`timescale 1ns/1ps
// First functional integrated Conv1. One window in flight, 32-bit AXI R/W.
// DDR layout: image CHW, weights OIHW, output INT32 CHW. Aligned addresses.
module c147_board_conv1_integrated_8x147 #(
    parameter int RUN_HEIGHT=112, RUN_WIDTH=112, RUN_GROUPS=8
) (
    input wire clk_accel,rst,start,
    input wire [31:0] input_base,weight_base,output_base,
    output wire busy,
    output logic done,error,
    output logic [3:0] error_code,
    output logic [31:0] cycle_count,
    output wire [31:0] m_axi_araddr,
    output wire [7:0] m_axi_arlen,
    output wire [2:0] m_axi_arsize,
    output wire [1:0] m_axi_arburst,
    output wire m_axi_arvalid,
    input wire m_axi_arready,
    input wire [31:0] m_axi_rdata,
    input wire [1:0] m_axi_rresp,
    input wire m_axi_rlast,m_axi_rvalid,
    output wire m_axi_rready,
    output wire [31:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awvalid,
    input wire m_axi_awready,
    output wire [31:0] m_axi_wdata,
    output wire [3:0] m_axi_wstrb,
    output wire m_axi_wlast,m_axi_wvalid,
    input wire m_axi_wready,
    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready
);
    typedef enum logic [3:0] {IDLE,IMG_START,IMG_WAIT,WGT_START,WGT_WAIT,
        WIN_REQ,MAC_WAIT,OFFER,WRITE_WAIT,FAIL_DRAIN,FAILED} state_t;
    state_t state;
    logic [31:0] input_q,weight_q,output_q,weight_group_addr;
    logic [6:0] y,x;
    logic [2:0] group_q;
    logic [21:0] group_offset,row_offset;
    logic [255:0] write_data;
    wire [175:0] write_offset;
    wire rd_busy,rd_done,rd_error,rd_valid,rd_ready;
    wire [2:0] rd_error_code;
    wire [31:0] rd_data,rd_index;
    wire image_loaded,img_busy,img_ready,win_ready,win_valid;
    wire weights_loaded,wgt_busy,wgt_ready;
    wire [2:0] current_group;
    wire [1175:0] window_data;
    wire [9407:0] weight_data;
    wire [255:0] mac_result;
    wire mac_valid,write_ready,write_error,group_done;
    wire last_x=x==7'(RUN_WIDTH-1),last_y=y==7'(RUN_HEIGHT-1),last_group=group_q==3'(RUN_GROUPS-1);
    assign busy=state!=IDLE && state!=FAILED;

    wire img_phase=state==IMG_START || state==IMG_WAIT;
    wire wgt_phase=state==WGT_START || state==WGT_WAIT;
    assign rd_ready=img_phase ? img_ready : wgt_phase ? wgt_ready : 1'b0;
    c147_board_conv_axi_read reader (
        .clk_accel(clk_accel),.rst(rst),.start(state==IMG_START||state==WGT_START),
        .base_addr(img_phase?input_q:weight_group_addr),.byte_count(img_phase?32'd150528:32'd1176),
        .busy(rd_busy),.done(rd_done),.error(rd_error),.error_code(rd_error_code),
        .word_data(rd_data),.word_index(rd_index),.word_valid(rd_valid),.word_ready(rd_ready),.*
    );
    c147_board_conv_image_bank image (
        .clk_accel(clk_accel),.rst(rst),.load_start(state==IMG_START),.load_busy(img_busy),
        .image_loaded(image_loaded),.img_word_data(rd_data),.img_word_valid(rd_valid&&img_phase),.img_word_ready(img_ready),
        .window_req(state==WIN_REQ && weights_loaded),.out_y(y),.out_x(x),
        .window_ready(win_ready),.window_valid(win_valid),.window_data(window_data)
    );
    c147_board_conv_weight_group_buf weights (
        .clk_accel(clk_accel),.rst(rst),.load_start(state==WGT_START),.load_group(group_q),
        .load_busy(wgt_busy),.weights_loaded(weights_loaded),.current_group(current_group),
        .weight_word_data(rd_data),.weight_word_valid(rd_valid&&wgt_phase),.weight_word_ready(wgt_ready),.weight_data(weight_data)
    );
    c147_board_conv_mac_8x147 mac (
        .clk_accel(clk_accel),.rst(rst),.in_valid(win_valid),.activation(window_data),.weight(weight_data),
        .out_valid(mac_valid),.result(mac_result)
    );
    for(genvar ch=0;ch<8;ch++) begin : addr
        // Constant lane offset avoids synthesis of general multipliers.
        assign write_offset[22*ch+:22]=group_offset+22'(50176*ch)+row_offset+{13'd0,x,2'b00};
    end
    c147_board_conv_axi_write_8 writer (
        .clk(clk_accel),.rst(rst),.output_base(output_q),.write_valid(state==OFFER),
        .write_error(write_error),.*
    );

    wire [32:0] input_end={1'b0,input_base}+33'd150528;
    wire [32:0] weight_end={1'b0,weight_base}+33'd9408;
    wire [32:0] output_end={1'b0,output_base}+33'd3211264;
    wire overlap_weight_output=({1'b0,weight_base}<output_end)&&({1'b0,output_base}<weight_end);
    always_ff @(posedge clk_accel) begin
        if(rst) begin
            state<=IDLE; done<=0; error<=0; error_code<=0; cycle_count<=0;
            input_q<=0; weight_q<=0; output_q<=0; weight_group_addr<=0;
            y<=0; x<=0; group_q<=0; group_offset<=0; row_offset<=0; write_data<=0;
        end else begin
            if(busy) cycle_count<=cycle_count+1'b1;
            case(state)
                IDLE: if(start) begin
                    done<=0; error<=0; error_code<=0; cycle_count<=0;
                    input_q<=input_base; weight_q<=weight_base; output_q<=output_base;
                    weight_group_addr<=weight_base;
                    y<=0; x<=0; group_q<=0; group_offset<=0; row_offset<=0;
                    if(input_base[1:0]!=0 || weight_base[1:0]!=0 || output_base[1:0]!=0 ||
                       input_end[32] || weight_end[32] || output_end[32] || overlap_weight_output) begin
                        error<=1; error_code<=4'd1; state<=FAILED;
                    end else state<=IMG_START;
                end
                IMG_START: state<=IMG_WAIT;
                IMG_WAIT: if(rd_error) begin error<=1; error_code<={1'b0,rd_error_code}+4'd1; state<=FAIL_DRAIN; end
                    else if(rd_done && image_loaded) state<=WGT_START;
                WGT_START: state<=WGT_WAIT;
                WGT_WAIT: if(rd_error) begin error<=1; error_code<={1'b0,rd_error_code}+4'd1; state<=FAIL_DRAIN; end
                    else if(rd_done && weights_loaded) state<=WIN_REQ;
                WIN_REQ: if(win_ready && weights_loaded) state<=MAC_WAIT;
                MAC_WAIT: if(mac_valid) begin write_data<=mac_result; state<=OFFER; end
                OFFER: if(write_error) begin error<=1; error_code<=4'd5; state<=FAILED; end
                    else if(write_ready) state<=WRITE_WAIT;
                WRITE_WAIT: if(write_error) begin error<=1; error_code<=4'd5; state<=FAILED; end
                    else if(group_done) begin
                        if(last_x && last_y && last_group) begin done<=1; state<=IDLE; end
                        else begin
                            state<=WIN_REQ;
                            if(!last_x) x<=x+1'b1;
                            else begin
                                x<=0;
                                if(!last_y) begin y<=y+1'b1; row_offset<=row_offset+22'd448; end
                                else begin
                                    y<=0; row_offset<=0; group_q<=group_q+1'b1;
                                    group_offset<=group_offset+22'd401408;
                                    weight_group_addr<=weight_group_addr+32'd1176;
                                    state<=WGT_START;
                                end
                            end
                        end
                    end
                FAIL_DRAIN: if(!rd_busy) state<=FAILED;
                FAILED: ; // External coordinated reset required after an error.
                default: state<=FAILED;
            endcase
        end
    end
endmodule
