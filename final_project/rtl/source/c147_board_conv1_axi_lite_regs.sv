`timescale 1ns/1ps
// AXI4-Lite 32-bit data, 4 KB local address aperture. AW/W independent.
// Single outstanding write response and single outstanding read response.
module c147_board_conv1_axi_lite_regs (
    input wire clk_accel,rst,
    input wire [11:0] s_axi_awaddr,
    input wire [2:0] s_axi_awprot,
    input wire s_axi_awvalid,
    output wire s_axi_awready,
    input wire [31:0] s_axi_wdata,
    input wire [3:0] s_axi_wstrb,
    input wire s_axi_wvalid,
    output wire s_axi_wready,
    output logic [1:0] s_axi_bresp,
    output logic s_axi_bvalid,
    input wire s_axi_bready,
    input wire [11:0] s_axi_araddr,
    input wire [2:0] s_axi_arprot,
    input wire s_axi_arvalid,
    output wire s_axi_arready,
    output logic [31:0] s_axi_rdata,
    output logic [1:0] s_axi_rresp,
    output logic s_axi_rvalid,
    input wire s_axi_rready,
    output logic start,
    output logic [31:0] input_base,weight_base,output_base,
    input wire busy,done,error,
    input wire [3:0] error_code,
    input wire [31:0] cycle_count,
    output wire irq
);
    localparam logic [1:0] OKAY=2'b00, SLVERR=2'b10, DECERR=2'b11;
    logic aw_pending,w_pending,done_masked;
    logic [11:0] aw_q;
    logic [31:0] data_q;
    logic [3:0] strb_q;
    wire active=busy||start;
    wire status_done=done&&!done_masked&&!start;
    assign irq=status_done||error;
    assign s_axi_awready=!rst&&!aw_pending&&!s_axi_bvalid;
    assign s_axi_wready=!rst&&!w_pending&&!s_axi_bvalid;
    assign s_axi_arready=!rst&&!s_axi_rvalid;

    function automatic logic [31:0] merge_bytes(input logic [31:0] old_value,new_value,input logic [3:0] mask);
        logic [31:0] v;
        v=old_value;
        for(int b=0;b<4;b++) if(mask[b]) v[8*b+:8]=new_value[8*b+:8];
        return v;
    endfunction
    wire [31:0] masked_wdata=merge_bytes(32'd0,data_q,strb_q);

    always_ff @(posedge clk_accel) begin
        if(rst) begin
            aw_pending<=0; w_pending<=0; aw_q<=0; data_q<=0; strb_q<=0;
            s_axi_bvalid<=0; s_axi_bresp<=OKAY;
            s_axi_rvalid<=0; s_axi_rresp<=OKAY; s_axi_rdata<=0;
            start<=0; input_base<=0; weight_base<=0; output_base<=0; done_masked<=0;
        end else begin
            start<=0;
            if(s_axi_awvalid&&s_axi_awready) begin aw_q<=s_axi_awaddr; aw_pending<=1; end
            if(s_axi_wvalid&&s_axi_wready) begin data_q<=s_axi_wdata; strb_q<=s_axi_wstrb; w_pending<=1; end
            if(s_axi_bvalid&&s_axi_bready) s_axi_bvalid<=0;
            if(aw_pending&&w_pending&&!s_axi_bvalid) begin
                aw_pending<=0; w_pending<=0; s_axi_bvalid<=1; s_axi_bresp<=OKAY;
                case(aw_q)
                    12'h000: begin
                        // bit0 START, bit1 clear DONE notification. Error requires coordinated reset.
                        if(masked_wdata[0]) begin
                            if(active||error) s_axi_bresp<=SLVERR;
                            else begin start<=1; done_masked<=0; end
                        end else if(masked_wdata[1] && status_done) done_masked<=1;
                    end
                    12'h008: if(active) s_axi_bresp<=SLVERR;
                        else input_base<=merge_bytes(input_base,data_q,strb_q);
                    12'h010: if(active) s_axi_bresp<=SLVERR;
                        else weight_base<=merge_bytes(weight_base,data_q,strb_q);
                    12'h018: if(active) s_axi_bresp<=SLVERR;
                        else output_base<=merge_bytes(output_base,data_q,strb_q);
                    // Reserved high halves are zero on this 32-bit design.
                    12'h00c,12'h014,12'h01c: if(masked_wdata!=0||active) s_axi_bresp<=SLVERR;
                    12'h004,12'h020,12'h024,12'h028,12'h02c: s_axi_bresp<=SLVERR;
                    default: s_axi_bresp<=DECERR;
                endcase
            end
            if(s_axi_rvalid&&s_axi_rready) s_axi_rvalid<=0;
            if(s_axi_arvalid&&s_axi_arready) begin
                s_axi_rvalid<=1; s_axi_rresp<=OKAY;
                case(s_axi_araddr)
                    12'h000: s_axi_rdata<=0;
                    12'h004: s_axi_rdata<={29'd0,error,status_done,active};
                    12'h008: s_axi_rdata<=input_base;
                    12'h010: s_axi_rdata<=weight_base;
                    12'h018: s_axi_rdata<=output_base;
                    12'h00c,12'h014,12'h01c,12'h024: s_axi_rdata<=0;
                    12'h020: s_axi_rdata<=cycle_count;
                    12'h028: s_axi_rdata<={28'd0,error_code};
                    12'h02c: s_axi_rdata<=32'h0814_7001; // hardware identifier/revision
                    default: begin s_axi_rdata<=0; s_axi_rresp<=DECERR; end
                endcase
            end
        end
    end
endmodule
