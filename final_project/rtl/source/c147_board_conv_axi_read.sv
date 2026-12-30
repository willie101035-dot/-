`timescale 1ns/1ps
// Aligned 32-bit AXI4 INCR reader. One outstanding burst, up to 16 beats.
// Output stream transfers on word_valid && word_ready.
// No board-specific address mapping, AXI ID, or SmartDesign wrapper here.
module c147_board_conv_axi_read (
    input  wire        clk_accel, rst, start,
    input  wire [31:0] base_addr, byte_count,
    output wire        busy,
    output logic       done, error,
    output logic [2:0] error_code,
    output wire [31:0] word_data, word_index,
    output wire        word_valid,
    input  wire        word_ready,
    output wire [31:0] m_axi_araddr,
    output wire [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire        m_axi_arvalid,
    input  wire        m_axi_arready,
    input  wire [31:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast, m_axi_rvalid,
    output wire        m_axi_rready
);
    typedef enum logic [2:0] {IDLE, PREPARE, ISSUE_AR, DATA, DRAIN} state_t;
    state_t state;
    logic [31:0] addr_q, remaining, index_q;
    logic [4:0] burst_q, left_q, next_burst;
    wire [32:0] end_addr = {1'b0,base_addr}+{1'b0,byte_count};
    wire [12:0] page_bytes = 13'd4096-{1'b0,addr_q[11:0]};
    wire [10:0] page_words = page_bytes[12:2];
    always_comb begin
        next_burst=5'd16;
        if (remaining<32'd16) next_burst=remaining[4:0];
        if (page_words<{6'd0,next_burst}) next_burst=page_words[4:0];
    end

    assign busy=state!=IDLE;
    assign m_axi_araddr=addr_q;
    assign m_axi_arlen={3'b0,burst_q}-8'd1;
    assign m_axi_arsize=3'd2;
    assign m_axi_arburst=2'b01;
    assign m_axi_arvalid=!rst && state==ISSUE_AR;
    wire bad_resp=m_axi_rresp!=2'b00;
    wire bad_last=m_axi_rlast!=(left_q==5'd1);
    assign word_data=m_axi_rdata;
    assign word_index=index_q;
    // On an erroneous beat, drain it without writing the destination buffer.
    assign word_valid=!rst && state==DATA && m_axi_rvalid && !bad_resp && !bad_last;
    assign m_axi_rready=!rst && ((state==DATA && (word_ready || (m_axi_rvalid && (bad_resp || bad_last)))) || state==DRAIN);

    always_ff @(posedge clk_accel) begin
        if (rst) begin
            state<=IDLE;
            done<=0; error<=0; error_code<=0;
            addr_q<=0; remaining<=0; index_q<=0; burst_q<=0; left_q<=0;
        end else begin
            case (state)
                IDLE: if (start) begin
                    done<=0; error<=0; error_code<=0;
                    addr_q<=base_addr;
                    remaining<={2'd0,byte_count[31:2]};
                    index_q<=0;
                    if (base_addr[1:0]!=0 || byte_count[1:0]!=0 || byte_count==0 || end_addr[32]) begin
                        error<=1; error_code<=3'd1;
                    end else state<=PREPARE;
                end
                PREPARE: begin
                    burst_q<=next_burst;
                    left_q<=next_burst;
                    state<=ISSUE_AR;
                end
                ISSUE_AR: if (m_axi_arvalid && m_axi_arready) state<=DATA;
                DATA: if (m_axi_rvalid && m_axi_rready) begin
                    if (bad_resp || bad_last) begin
                        error<=1;
                        error_code<=bad_resp ? 3'd2 : 3'd3;
                        // The outstanding transaction must terminate before another job.
                        state<=m_axi_rlast ? IDLE : DRAIN;
                    end else begin
                        addr_q<=addr_q+32'd4;
                        index_q<=index_q+1'b1;
                        remaining<=remaining-1'b1;
                        left_q<=left_q-1'b1;
                        if (left_q==5'd1) begin
                            if (remaining==32'd1) begin
                                done<=1;
                                state<=IDLE;
                            end else state<=PREPARE;
                        end
                    end
                end
                DRAIN: if (m_axi_rvalid && m_axi_rready && m_axi_rlast) state<=IDLE;
                default: state<=IDLE;
            endcase
        end
    end
endmodule
