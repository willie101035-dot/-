```
`timescale 1 ns / 1 ps

module led_counter_v1_0_S00_AXI #
(
    parameter integer CLK_FREQ_HZ = 100000000,
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 4
)
(
    input  wire       btn,
    output wire [3:0] led,
    output wire       interrupt,

    input  wire S_AXI_ACLK,
    input  wire S_AXI_ARESETN,

    input  wire [C_S_AXI_ADDR_WIDTH-1:0] S_AXI_AWADDR,
    input  wire [2:0] S_AXI_AWPROT,
    input  wire S_AXI_AWVALID,
    output wire S_AXI_AWREADY,

    input  wire [C_S_AXI_DATA_WIDTH-1:0] S_AXI_WDATA,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] S_AXI_WSTRB,
    input  wire S_AXI_WVALID,
    output wire S_AXI_WREADY,

    output wire [1:0] S_AXI_BRESP,
    output wire S_AXI_BVALID,
    input  wire S_AXI_BREADY,

    input  wire [C_S_AXI_ADDR_WIDTH-1:0] S_AXI_ARADDR,
    input  wire [2:0] S_AXI_ARPROT,
    input  wire S_AXI_ARVALID,
    output wire S_AXI_ARREADY,

    output wire [C_S_AXI_DATA_WIDTH-1:0] S_AXI_RDATA,
    output wire [1:0] S_AXI_RRESP,
    output wire S_AXI_RVALID,
    input  wire S_AXI_RREADY
);

    // =====================================================
    // AXI write address and data buffers
    // =====================================================

    reg [C_S_AXI_ADDR_WIDTH-1:0] awaddr_hold;
    reg [C_S_AXI_DATA_WIDTH-1:0] wdata_hold;
    reg [(C_S_AXI_DATA_WIDTH/8)-1:0] wstrb_hold;

    reg aw_pending;
    reg w_pending;
    reg bvalid_reg;

    wire write_commit;
    wire reset_command;

    assign S_AXI_AWREADY =
        S_AXI_ARESETN && !aw_pending && !bvalid_reg;

    assign S_AXI_WREADY =
        S_AXI_ARESETN && !w_pending && !bvalid_reg;

    assign S_AXI_BRESP  = 2'b00;
    assign S_AXI_BVALID = bvalid_reg;

    assign write_commit =
        aw_pending && w_pending && !bvalid_reg;

    // Offset 0x00, bit 0 = 1:
    // reset LED count, restart timing, clear interrupt.
    assign reset_command =
        write_commit &&
        (awaddr_hold[C_S_AXI_ADDR_WIDTH-1:2] == 0) &&
        wstrb_hold[0] &&
        wdata_hold[0];

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            awaddr_hold <= 0;
            wdata_hold  <= 0;
            wstrb_hold  <= 0;

            aw_pending <= 1'b0;
            w_pending  <= 1'b0;
            bvalid_reg <= 1'b0;
        end
        else begin
            // Accept write address.
            if (S_AXI_AWVALID && S_AXI_AWREADY) begin
                awaddr_hold <= S_AXI_AWADDR;
                aw_pending <= 1'b1;
            end

            // Accept write data independently.
            if (S_AXI_WVALID && S_AXI_WREADY) begin
                wdata_hold <= S_AXI_WDATA;
                wstrb_hold <= S_AXI_WSTRB;
                w_pending <= 1'b1;
            end

            // Execute when address and data are available.
            if (write_commit) begin
                aw_pending <= 1'b0;
                w_pending  <= 1'b0;
                bvalid_reg <= 1'b1;
            end
            else if (bvalid_reg && S_AXI_BREADY) begin
                bvalid_reg <= 1'b0;
            end
        end
    end

    // =====================================================
    // Two-stage button synchronizer
    // =====================================================

    (* ASYNC_REG = "TRUE" *) reg btn_meta;
    (* ASYNC_REG = "TRUE" *) reg btn_sync;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            btn_meta <= 1'b0;
            btn_sync <= 1'b0;
        end
        else begin
            btn_meta <= btn;
            btn_sync <= btn_meta;
        end
    end

    // =====================================================
    // Button debounce: 20 ms
    // =====================================================

    localparam integer DEBOUNCE_CYCLES =
        (CLK_FREQ_HZ / 50 < 1) ? 1 : CLK_FREQ_HZ / 50;

    reg [31:0] debounce_count;
    reg btn_stable;
    reg btn_stable_d;

    wire button_press;

    // One-cycle pulse on a debounced rising edge.
    assign button_press = btn_stable && !btn_stable_d;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            debounce_count <= 0;
            btn_stable     <= 1'b0;
            btn_stable_d   <= 1'b0;
        end
        else begin
            btn_stable_d <= btn_stable;

            if (btn_sync == btn_stable) begin
                debounce_count <= 0;
            end
            else if (debounce_count == DEBOUNCE_CYCLES - 1) begin
                btn_stable <= btn_sync;
                debounce_count <= 0;
            end
            else begin
                debounce_count <= debounce_count + 1'b1;
            end
        end
    end

    // =====================================================
    // Interrupt pending flag
    // =====================================================

    reg irq_pending;

    assign interrupt = irq_pending;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            irq_pending <= 1'b0;
        end
        else begin
            if (reset_command)
                irq_pending <= 1'b0;

            // A new event takes priority over clearing.
            if (button_press)
                irq_pending <= 1'b1;
        end
    end

    // =====================================================
    // One-second timer and 4-bit LED counter
    // =====================================================

    reg [31:0] second_count;
    reg [3:0] led_count;

    assign led = led_count;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            second_count <= 0;
            led_count    <= 4'd0;
        end
        else if (reset_command) begin
            second_count <= 0;
            led_count    <= 4'd0;
        end
        else if (second_count == CLK_FREQ_HZ - 1) begin
            second_count <= 0;
            led_count    <= led_count + 1'b1;
        end
        else begin
            second_count <= second_count + 1'b1;
        end
    end

    // =====================================================
    // AXI read response
    //
    // 0x00: command register, reads as zero
    // 0x04: LED count [3:0]
    // 0x08: interrupt pending [0]
    // 0x0C: debounced button state [0]
    // =====================================================

    reg [C_S_AXI_DATA_WIDTH-1:0] rdata_reg;
    reg rvalid_reg;

    assign S_AXI_ARREADY = S_AXI_ARESETN && !rvalid_reg;
    assign S_AXI_RDATA   = rdata_reg;
    assign S_AXI_RRESP   = 2'b00;
    assign S_AXI_RVALID  = rvalid_reg;

    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            rdata_reg  <= 0;
            rvalid_reg <= 1'b0;
        end
        else begin
            if (S_AXI_ARVALID && S_AXI_ARREADY) begin
                rvalid_reg <= 1'b1;

                case (S_AXI_ARADDR[C_S_AXI_ADDR_WIDTH-1:2])
                    0: rdata_reg <= 32'd0;
                    1: rdata_reg <= {28'd0, led_count};
                    2: rdata_reg <= {31'd0, irq_pending};
                    3: rdata_reg <= {31'd0, btn_stable};
                    default: rdata_reg <= 32'd0;
                endcase
            end
            else if (rvalid_reg && S_AXI_RREADY) begin
                rvalid_reg <= 1'b0;
            end
        end
    end

endmodule
```
