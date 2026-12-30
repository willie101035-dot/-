`timescale 1ns/1ps
// CHW image: 3 planes, each 224x224, signed INT8 bytes.
// Bank=(plane*49)+(row%7)*7+(col%7), depth 32x32=1024.
// Load ordered little-endian 32-bit words. One byte is written per clock.
// Request accepts one coordinate/clock after load; 3 registered read stages.
module c147_board_conv_image_bank (
    input wire clk_accel, rst,
    input wire load_start,
    output logic load_busy, image_loaded,
    input wire [31:0] img_word_data,
    input wire img_word_valid,
    output wire img_word_ready,
    input wire window_req,
    input wire [6:0] out_y, out_x,
    output wire window_ready,
    output logic window_valid,
    output logic [1175:0] window_data
);
    logic held;
    logic [31:0] hold_word;
    logic [1:0] byte_lane, plane;
    logic [2:0] row_mod,col_mod;
    logic [4:0] row_q,col_q;
    wire writing=load_busy && held;
    wire [9:0] write_addr={row_q,col_q};
    wire [7:0] write_byte=hold_word[8*byte_lane+:8];
    logic req_q,col_valid_q;
    assign img_word_ready=load_busy && !held;
    assign window_ready=image_loaded && !load_busy && !load_start;
    wire issue=window_req && window_ready;

    always_ff @(posedge clk_accel) begin
        if(rst) begin
            load_busy<=0; image_loaded<=0; held<=0; hold_word<=0;
            byte_lane<=0; plane<=0; row_mod<=0; col_mod<=0; row_q<=0; col_q<=0;
        end else if(load_start && !load_busy && !req_q && !col_valid_q && !window_valid) begin
            load_busy<=1; image_loaded<=0; held<=0;
            byte_lane<=0; plane<=0; row_mod<=0; col_mod<=0; row_q<=0; col_q<=0;
        end else if(load_busy) begin
            if(img_word_valid && img_word_ready) begin
                hold_word<=img_word_data; byte_lane<=0; held<=1;
            end else if(writing) begin
                if(byte_lane==3) begin held<=0; byte_lane<=0; end
                else byte_lane<=byte_lane+1'b1;
                if(col_mod==6) begin
                    col_mod<=0;
                    if(col_q==31) begin
                        col_q<=0;
                        if(row_mod==6) begin
                            row_mod<=0;
                            if(row_q==31) begin
                                row_q<=0;
                                if(plane==2) begin
                                    load_busy<=0; image_loaded<=1; held<=0;
                                end else plane<=plane+1'b1;
                            end else row_q<=row_q+1'b1;
                        end else row_mod<=row_mod+1'b1;
                    end else col_q<=col_q+1'b1;
                end else col_mod<=col_mod+1'b1;
            end
        end
    end

    // Window top-left is (2*out_y-3, 2*out_x-3). Add 7 before
    // division to eliminate negative modulus. Each bank gets one address.
    wire [8:0] y7={1'b0,out_y,1'b0}+9'd4;
    wire [8:0] x7={1'b0,out_x,1'b0}+9'd4;
    wire [5:0] ydiv=6'(y7/9'd7), xdiv=6'(x7/9'd7);
    wire [2:0] yrem=3'(y7%9'd7), xrem=3'(x7%9'd7);
    wire signed [6:0] bank_row[0:6], bank_col[0:6];
    wire [6:0] row_ok,col_ok;
    for(genvar r=0;r<7;r++) begin : coord
        assign bank_row[r]=$signed({1'b0,ydiv})-7'sd1+((3'(r)<yrem)?7'sd1:7'sd0);
        assign bank_col[r]=$signed({1'b0,xdiv})-7'sd1+((3'(r)<xrem)?7'sd1:7'sd0);
        assign row_ok[r]=bank_row[r]>=0 && bank_row[r]<32;
        assign col_ok[r]=bank_col[r]>=0 && bank_col[r]<32;
    end
    wire [7:0] bank_data[0:2][0:6][0:6];
    for(genvar c=0;c<3;c++) begin : planes
        for(genvar r=0;r<7;r++) begin : rows
            for(genvar k=0;k<7;k++) begin : cols
                // Separate synchronous RAM per bank. No reset on memory or RAM read register.
                logic [7:0] mem[0:1023];
                logic [7:0] read_q;
                wire we=writing && plane==2'(c) && row_mod==3'(r) && col_mod==3'(k);
                wire [9:0] read_addr={bank_row[r][4:0],bank_col[k][4:0]};
                always_ff @(posedge clk_accel) begin
                    if(we && !rst) mem[write_addr]<=write_byte;
                    if(issue && !rst) read_q<=mem[read_addr];
                end
                assign bank_data[c][r][k]=read_q;
            end
        end
    end
    logic [6:0] row_ok_q,col_ok_q;
    logic [2:0] yrem_q,xrem_q,yrem2_q;
    logic [7:0] col_stage[0:2][0:6][0:6];
    // Explicit cyclic reorder, 7-way col mux then 7-way row mux.
    function automatic logic [2:0] rotate(input logic [2:0] remval,input int offset);
        int s;
        s=int'(remval)+offset;
        return 3'(s>=7?s-7:s);
    endfunction
    always_ff @(posedge clk_accel) begin
        if(rst) begin
            req_q<=0; col_valid_q<=0; window_valid<=0;
            row_ok_q<=0; col_ok_q<=0; yrem_q<=0; xrem_q<=0; yrem2_q<=0;
            window_data<=0;
        end else begin
            req_q<=issue;
            col_valid_q<=req_q;
            window_valid<=col_valid_q;
            if(issue) begin
                row_ok_q<=row_ok; col_ok_q<=col_ok; yrem_q<=yrem; xrem_q<=xrem;
            end
            if(req_q) begin
                yrem2_q<=yrem_q;
                for(int c=0;c<3;c++) for(int r=0;r<7;r++) for(int k=0;k<7;k++) begin
                    col_stage[c][r][k]<=row_ok_q[r] && col_ok_q[rotate(xrem_q,k)]
                        ? bank_data[c][r][rotate(xrem_q,k)] : 8'd0;
                end
            end
            if(col_valid_q) begin
                for(int c=0;c<3;c++) for(int r=0;r<7;r++) for(int k=0;k<7;k++) begin
                    window_data[8*(49*c+7*r+k)+:8]<=col_stage[c][rotate(yrem2_q,r)][k];
                end
            end
        end
    end
endmodule
