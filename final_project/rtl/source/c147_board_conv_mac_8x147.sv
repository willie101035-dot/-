`timescale 1ns/1ps
// INT8 pair. Registered output on both paths. Use CONV147_PORTABLE only
// for simulation without the Microchip PolarFire model library.
module c147_board_conv147_dotp_pair (
    input wire clk,
    input wire signed [7:0] x0, x1, w0, w1,
    output wire signed [16:0] pair_sum
);
`ifdef CONV147_PORTABLE
    logic signed [16:0] sum_q;
    always_ff @(posedge clk)
        sum_q <= x0 * w0 + x1 * w1;
    assign pair_sum = sum_q;
`else
    // DOTP computes (A_low*B_high + A_high*B_low) << 9.
    wire [17:0] a = {x1[7], x1, x0[7], x0};
    wire [17:0] b = {w0[7], w0, w1[7], w1};
    wire [47:0] p;
    MACC_PA dsp (
        .CLK(clk), .AL_N(1'b1), .DOTP(1'b1), .SIMD(1'b0),
        .OVFL_CARRYOUT_SEL(1'b0),
        .A(a), .A_BYPASS(1'b1), .A_EN(1'b1), .A_SRST_N(1'b1),
        .B(b), .B_BYPASS(1'b1), .B_EN(1'b1), .B_SRST_N(1'b1),
        .C(48'd0), .CARRYIN(1'b0), .C_BYPASS(1'b1),
        .C_EN(1'b1), .C_SRST_N(1'b1), .C_ARST_N(1'b1),
        .D(18'd0), .D_BYPASS(1'b1), .D_EN(1'b1),
        .D_SRST_N(1'b1), .D_ARST_N(1'b1),
        .PASUB(1'b0), .PASUB_BYPASS(1'b1), .PASUB_EN(1'b1),
        .PASUB_AD_N(1'b1), .PASUB_SL_N(1'b1), .PASUB_SD_N(1'b1),
        .SUB(1'b0), .SUB_BYPASS(1'b1), .SUB_EN(1'b1),
        .SUB_AD_N(1'b1), .SUB_SL_N(1'b1), .SUB_SD_N(1'b1),
        .ARSHFT17(1'b0), .ARSHFT17_BYPASS(1'b1), .ARSHFT17_EN(1'b1),
        .ARSHFT17_AD_N(1'b1), .ARSHFT17_SL_N(1'b1), .ARSHFT17_SD_N(1'b1),
        .CDIN_FDBK_SEL(2'b00), .CDIN_FDBK_SEL_BYPASS(1'b1),
        .CDIN_FDBK_SEL_EN(1'b1), .CDIN_FDBK_SEL_SL_N(1'b1),
        .CDIN_FDBK_SEL_AD_N(2'b11), .CDIN_FDBK_SEL_SD_N(2'b11),
        .CDIN(48'b0), .CDOUT(), .OVFL_CARRYOUT(),
        .P(p), .P_BYPASS(1'b0), .P_EN(1'b1), .P_SRST_N(1'b1)
    );
    assign pair_sum = p[25:9];
`endif
endmodule


// One RGB window and eight filters per accepted clock. No cross-window accumulation.
module c147_board_conv_mac_8x147 (
    input wire clk_accel, rst, in_valid,
    input wire [1175:0] activation,
    input wire [9407:0] weight,
    output wire out_valid,
    output wire [255:0] result
);
    // Edge 0: registered DOTP. Edges 1..7: registered reduction stages.
    logic [7:0] valid_q;
    always_ff @(posedge clk_accel) begin
        if (rst) valid_q <= '0;
        else valid_q <= {valid_q[6:0], in_valid};
    end
    assign out_valid = valid_q[7];
    wire [1183:0] pixels = {8'd0, activation};
    for (genvar ch=0; ch<8; ch++) begin : channel
        wire [1183:0] weights = {8'd0, weight[1176*ch +: 1176]};
`ifdef CONV147_PORTABLE
        // Behavioral simulation only: avoid elaborating 592 pair submodules.
        // Same registered DOTP arithmetic and latency as the hardware path.
        logic signed [16:0] pairs [0:73];
        always_ff @(posedge clk_accel) if (in_valid && !rst) begin
            for (int k=0; k<74; k++) begin
                pairs[k] <= $signed(pixels[16*k +: 8]) * $signed(weights[16*k +: 8])
                          + $signed(pixels[16*k+8 +: 8]) * $signed(weights[16*k+8 +: 8]);
            end
        end
`else
        wire signed [16:0] pairs [0:73];
        for (genvar k=0; k<74; k++) begin : dot
            c147_board_conv147_dotp_pair u_pair (
                .clk(clk_accel),
                .x0(pixels[16*k +: 8]), .x1(pixels[16*k+8 +: 8]),
                .w0(weights[16*k +: 8]), .w1(weights[16*k+8 +: 8]),
                .pair_sum(pairs[k])
            );
        end
`endif
        logic signed [17:0] s1 [0:36];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[0] && !rst) begin
`endif
            for (int i=0; i<37; i++)
                s1[i] <= pairs[2*i] + pairs[2*i+1];
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [18:0] s2 [0:18];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[1] && !rst) begin
`endif
            for (int i=0; i<18; i++)
                s2[i] <= s1[2*i] + s1[2*i+1];
            s2[18] <= s1[36]; // aligned pass-through
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [19:0] s3 [0:9];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[2] && !rst) begin
`endif
            for (int i=0; i<9; i++)
                s3[i] <= s2[2*i] + s2[2*i+1];
            s3[9] <= s2[18]; // aligned pass-through
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [20:0] s4 [0:4];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[3] && !rst) begin
`endif
            for (int i=0; i<5; i++)
                s4[i] <= s3[2*i] + s3[2*i+1];
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [21:0] s5 [0:2];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[4] && !rst) begin
`endif
            for (int i=0; i<2; i++)
                s5[i] <= s4[2*i] + s4[2*i+1];
            s5[2] <= s4[4]; // aligned pass-through
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [22:0] s6 [0:1];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[5] && !rst) begin
`endif
            for (int i=0; i<1; i++)
                s6[i] <= s5[2*i] + s5[2*i+1];
            s6[1] <= s5[2]; // aligned pass-through
`ifdef CONV147_PORTABLE
            end
`endif
        end
        logic signed [23:0] s7 [0:0];
        always_ff @(posedge clk_accel) begin
`ifdef CONV147_PORTABLE
            if (valid_q[6] && !rst) begin
`endif
            for (int i=0; i<1; i++)
                s7[i] <= s6[2*i] + s6[2*i+1];
`ifdef CONV147_PORTABLE
            end
`endif
        end
        assign result[32*ch +: 32] = {{8{s7[0][23]}}, s7[0]};
    end
endmodule
