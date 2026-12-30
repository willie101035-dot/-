`timescale 1ns/1ps
// Standalone copy for simulation. Reuse the existing module in Libero.
module c147_board_conv_axi_write_8 (
    input wire clk, rst,
    input wire [31:0] output_base,
    input wire write_valid,
    output wire write_ready,
    input wire [175:0] write_offset,
    input wire [255:0] write_data,
    output logic group_done, write_error,
    output wire [31:0] m_axi_awaddr,
    output wire [7:0] m_axi_awlen,
    output wire [2:0] m_axi_awsize,
    output wire [1:0] m_axi_awburst,
    output wire m_axi_awvalid,
    input wire m_axi_awready,
    output wire [31:0] m_axi_wdata,
    output wire [3:0] m_axi_wstrb,
    output wire m_axi_wlast, m_axi_wvalid,
    input wire m_axi_wready,
    input wire [1:0] m_axi_bresp,
    input wire m_axi_bvalid,
    output wire m_axi_bready
);
    typedef enum logic [1:0] {IDLE, SEND, WAIT_B} state_t;
    state_t state;
    logic [31:0] saved_base;
    logic [175:0] saved_offset;
    logic [255:0] saved_data;
    logic [2:0] lane;
    logic aw_sent, w_sent;
    assign write_ready = !rst && state == IDLE && !write_error;
    assign m_axi_awaddr = saved_base + {10'b0, saved_offset[22*lane +: 22]};
    assign m_axi_awlen = 0;
    assign m_axi_awsize = 3'd2;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awvalid = !rst && state == SEND && !aw_sent;
    assign m_axi_wdata = saved_data[32*lane +: 32];
    assign m_axi_wstrb = 4'hf;
    assign m_axi_wlast = 1'b1;
    assign m_axi_wvalid = !rst && state == SEND && !w_sent;
    assign m_axi_bready = !rst && state == WAIT_B;
    wire aw_fire = m_axi_awvalid && m_axi_awready;
    wire w_fire = m_axi_wvalid && m_axi_wready;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            saved_base <= 0;
            saved_offset <= 0;
            saved_data <= 0;
            lane <= 0;
            aw_sent <= 0;
            w_sent <= 0;
            group_done <= 0;
            write_error <= 0;
        end else begin
            group_done <= 0;
            case (state)
                IDLE: if (write_valid && write_ready) begin
                    saved_base <= output_base;
                    saved_offset <= write_offset;
                    saved_data <= write_data;
                    lane <= 0;
                    aw_sent <= 0;
                    w_sent <= 0;
                    state <= SEND;
                end
                SEND: begin
                    if (aw_fire) aw_sent <= 1;
                    if (w_fire) w_sent <= 1;
                    if ((aw_sent || aw_fire) && (w_sent || w_fire))
                        state <= WAIT_B;
                end
                WAIT_B: if (m_axi_bvalid && m_axi_bready) begin
                    if (m_axi_bresp != 2'b00) begin
                        write_error <= 1;
                        state <= IDLE;
                    end else if (lane == 7) begin
                        group_done <= 1;
                        state <= IDLE;
                    end else begin
                        lane <= lane + 1'b1;
                        aw_sent <= 0;
                        w_sent <= 0;
                        state <= SEND;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule
