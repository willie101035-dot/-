
module conv147_sidebands (
    input wire clk,
    input wire [8:0] awid, arid,
    input wire awvalid, awready, arvalid, arready,
    output reg [8:0] bid, rid,
    input wire [7:0] awlen, arlen,
    input wire [2:0] awsize, arsize,
    input wire [1:0] awburst, arburst, awlock, arlock,
    input wire [3:0] awcache, arcache, awqos, arqos, awregion, arregion,
    input wire awuser, aruser, wuser, wlast,
    input wire [2:0] master_bid, master_rid,
    input wire master_buser, master_ruser,
    output wire unused_response
);
always @(posedge clk) begin
    if (awvalid && awready) bid <= awid;
    if (arvalid && arready) rid <= arid;
end
assign unused_response = ^{awlen, arlen, awsize, arsize, awburst, arburst,
    awlock, arlock, awcache, arcache, awqos, arqos, awregion, arregion,
    awuser, aruser, wuser, wlast, master_bid, master_rid, master_buser, master_ruser};
endmodule
