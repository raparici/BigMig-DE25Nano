//============================================================================
//  Copyright 2026 Ruben Aparicio (@raparici)
//
//  This program is free software: you can redistribute it and/or modify it under the terms of
//  the GNU General Public License as published by the Free Software Foundation, either version 3
//  of the License, or (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with this program.
//  If not, see <https://www.gnu.org/licenses/>.
//============================================================================

// Copyright 2026 Ruben Aparicio
//
// This file is part of BigMig
//
// BigMig is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 3 of the License, or
// (at your option) any later version.
//
// BigMig is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// The fabric-side LPDDR4B EMIF with its AXI4 mainband for the fabric's masters, and its status word
// The EMIF parameters, the calibration driver and its wiring follow Terasic's DE25-Nano LPDDR4_Test_NiosV demonstration.
//
// The AXI-lite sideband and the mainband run on the system 100 MHz clock (no extra PLL).  ready is the
// synchronised s0_axi4_reset_n ("calibration complete, controller ready").  The IP's PHY_SWIZZLE_MAP is
// solved so that every LPDDR4B_DQ[k] lands on the ball the qsf gives it (Quartus 26.1 enforces the map).
//
// status (clk domain, every input synchronised or born here):
//   [31:24] 8'hB4  tag ("LPDDR4B")
//   [23:16] polls  AXI-lite status reads answered, saturating at 255 (the driver stops polling at cal done)
//   [15:8]  last   low byte of the last IOSSM status read (bit 0 = calibration success, bit 1 = failure)
//   [7:5]   0
//   [4]     cal_fail_seen   a status read ever had bit 1 set
//   [3]     cal_done_rst_n  the driver saw bit 0 -> core_init_n released
//   [2]     axi_ready       s0_axi4_reset_n from the EMIF: "calibration complete, controller ready"
//   [1]     axil_rst_n      the AXI-lite side is out of reset
//   [0]     1               this build carries the LPDDR4B EMIF
module bm25_lpddr4b (
	input  wire         clk,            // system_clk_100_internal, 100 MHz
	input  wire         rst_n,          // system_reset_n (asynchronous; synchronised here)
	output wire         ready,          // calibrated, the mainband usable (status[2])

	// the AXI4 mainband (256-bit), on clk -- bm25_avl2axi256's master side
	input  wire [29:0]  s0_awaddr,
	input  wire [7:0]   s0_awlen,
	input  wire         s0_awvalid,
	output wire         s0_awready,
	input  wire [255:0] s0_wdata,
	input  wire [31:0]  s0_wstrb,
	input  wire         s0_wlast,
	input  wire         s0_wvalid,
	output wire         s0_wready,
	output wire [1:0]   s0_bresp,
	output wire         s0_bvalid,
	input  wire         s0_bready,
	input  wire [29:0]  s0_araddr,
	input  wire [7:0]   s0_arlen,
	input  wire         s0_arvalid,
	output wire         s0_arready,
	output wire [255:0] s0_rdata,
	output wire [1:0]   s0_rresp,
	output wire         s0_rlast,
	output wire         s0_rvalid,
	input  wire         s0_rready,

	input  wire         LPDDR4B_REFCLK_p,
	output wire         LPDDR4B_CS_n,
	output wire [5:0]   LPDDR4B_CA,
	output wire         LPDDR4B_CK,
	output wire         LPDDR4B_CKE,
	output wire         LPDDR4B_CK_n,
	inout  wire [3:0]   LPDDR4B_DM,
	inout  wire [31:0]  LPDDR4B_DQ,
	inout  wire [3:0]   LPDDR4B_DQS,
	inout  wire [3:0]   LPDDR4B_DQS_n,
	output wire         LPDDR4B_RESET_n,
	input  wire         LPDDR4B_RZQ
);

parameter AXIL_DRIVER_ADDRESS_WIDTH = 27;

// reset synchroniser (async assert, sync release)
reg [1:0] rst_sync;
always @(posedge clk or negedge rst_n)
	if (!rst_n) rst_sync <= 2'b00;
	else        rst_sync <= {rst_sync[0], 1'b1};
wire axil_rst_n = rst_sync[1];

// LPDDR4B calibration (AXI-Lite), as in Terasic's demonstration
wire  [AXIL_DRIVER_ADDRESS_WIDTH - 1:0]   LPDDR4B_axil_driver_araddr;
wire  [2:0]                               LPDDR4B_axil_driver_arprot;
wire                                      LPDDR4B_axil_driver_arvalid;
wire                                      LPDDR4B_axil_driver_arready;
wire  [31:0]                              LPDDR4B_axil_driver_rdata;
wire  [1:0]                               LPDDR4B_axil_driver_rresp;
wire                                      LPDDR4B_axil_driver_rvalid;
wire                                      LPDDR4B_axil_driver_rready;
wire  [AXIL_DRIVER_ADDRESS_WIDTH - 1:0]   LPDDR4B_axil_driver_awaddr;
wire  [2:0]                               LPDDR4B_axil_driver_awprot;
wire                                      LPDDR4B_axil_driver_awvalid;
wire                                      LPDDR4B_axil_driver_awready;
wire  [31:0]                              LPDDR4B_axil_driver_wdata;
wire  [3:0]                               LPDDR4B_axil_driver_wstrb;
wire                                      LPDDR4B_axil_driver_wvalid;
wire                                      LPDDR4B_axil_driver_wready;
wire  [1:0]                               LPDDR4B_axil_driver_bresp;
wire                                      LPDDR4B_axil_driver_bvalid;
wire                                      LPDDR4B_axil_driver_bready;
wire                                      LPDDR4B_cal_done_rst_n;
wire                                      LPDDR4B_AXI_Ready_ctrl;

axil_driver_calibration LPDDR4B_axil_driver_calibration_Inst(
	.axil_driver_clk     (clk),
	.axil_driver_rst_n   (axil_rst_n),
	.axil_driver_araddr  (LPDDR4B_axil_driver_araddr),
	.axil_driver_arprot  (LPDDR4B_axil_driver_arprot),
	.axil_driver_arvalid (LPDDR4B_axil_driver_arvalid),
	.axil_driver_arready (LPDDR4B_axil_driver_arready),
	.axil_driver_rdata   (LPDDR4B_axil_driver_rdata),
	.axil_driver_rresp   (LPDDR4B_axil_driver_rresp),
	.axil_driver_rvalid  (LPDDR4B_axil_driver_rvalid),
	.axil_driver_rready  (LPDDR4B_axil_driver_rready),
	.axil_driver_awaddr  (LPDDR4B_axil_driver_awaddr),
	.axil_driver_awprot  (LPDDR4B_axil_driver_awprot),
	.axil_driver_awvalid (LPDDR4B_axil_driver_awvalid),
	.axil_driver_awready (LPDDR4B_axil_driver_awready),
	.axil_driver_wdata   (LPDDR4B_axil_driver_wdata),
	.axil_driver_wstrb   (LPDDR4B_axil_driver_wstrb),
	.axil_driver_wvalid  (LPDDR4B_axil_driver_wvalid),
	.axil_driver_wready  (LPDDR4B_axil_driver_wready),
	.axil_driver_bresp   (LPDDR4B_axil_driver_bresp),
	.axil_driver_bvalid  (LPDDR4B_axil_driver_bvalid),
	.axil_driver_bready  (LPDDR4B_axil_driver_bready),
	.cal_done_rst_n      (LPDDR4B_cal_done_rst_n)
);
defparam LPDDR4B_axil_driver_calibration_Inst.AXIL_DRIVER_ADDRESS_WIDTH = AXIL_DRIVER_ADDRESS_WIDTH;

// The mainband from the ports: one ID (0: the converter relies on in-order R and B), full-width beats
// (size 5 = 32 bytes), INCR bursts, no lock/QoS/user hints, unprivileged data accesses.
wire [6:0] s0_bid_unused, s0_rid_unused;

bm25_emif_lpddr4b u_emif (
	.s0_axi4_clock_in    (clk),                         // the system clock
	.core_init_n         (LPDDR4B_cal_done_rst_n),      // as the demo
	.s0_axi4_reset_n     (LPDDR4B_AXI_Ready_ctrl),
	.s0_axi4_awaddr      (s0_awaddr),
	.s0_axi4_awburst     (2'b01),
	.s0_axi4_awid        (7'd0),
	.s0_axi4_awlen       (s0_awlen),
	.s0_axi4_awlock      (1'b0),
	.s0_axi4_awqos       (4'd0),
	.s0_axi4_awsize      (3'd5),
	.s0_axi4_awvalid     (s0_awvalid),
	.s0_axi4_awuser      (14'd0),
	.s0_axi4_awprot      (3'd0),
	.s0_axi4_awready     (s0_awready),
	.s0_axi4_araddr      (s0_araddr),
	.s0_axi4_arburst     (2'b01),
	.s0_axi4_arid        (7'd0),
	.s0_axi4_arlen       (s0_arlen),
	.s0_axi4_arlock      (1'b0),
	.s0_axi4_arqos       (4'd0),
	.s0_axi4_arsize      (3'd5),
	.s0_axi4_arvalid     (s0_arvalid),
	.s0_axi4_aruser      (14'd0),
	.s0_axi4_arprot      (3'd0),
	.s0_axi4_arready     (s0_arready),
	.s0_axi4_wdata       (s0_wdata),
	.s0_axi4_wstrb       (s0_wstrb),
	.s0_axi4_wlast       (s0_wlast),
	.s0_axi4_wvalid      (s0_wvalid),
	.s0_axi4_wready      (s0_wready),
	.s0_axi4_bready      (s0_bready),
	.s0_axi4_bid         (s0_bid_unused),
	.s0_axi4_bresp       (s0_bresp),
	.s0_axi4_bvalid      (s0_bvalid),
	.s0_axi4_rready      (s0_rready),
	.s0_axi4_rdata       (s0_rdata),
	.s0_axi4_rid         (s0_rid_unused),
	.s0_axi4_rlast       (s0_rlast),
	.s0_axi4_rresp       (s0_rresp),
	.s0_axi4_rvalid      (s0_rvalid),
	.s0_axi4lite_clock   (clk),                         // the system clock
	.s0_axi4lite_reset_n (axil_rst_n),                  // the system reset, synchronised
	.s0_axi4lite_awaddr  (LPDDR4B_axil_driver_awaddr),
	.s0_axi4lite_awprot  (LPDDR4B_axil_driver_awprot),
	.s0_axi4lite_awvalid (LPDDR4B_axil_driver_awvalid),
	.s0_axi4lite_awready (LPDDR4B_axil_driver_awready),
	.s0_axi4lite_araddr  (LPDDR4B_axil_driver_araddr),
	.s0_axi4lite_arprot  (LPDDR4B_axil_driver_arprot),
	.s0_axi4lite_arvalid (LPDDR4B_axil_driver_arvalid),
	.s0_axi4lite_arready (LPDDR4B_axil_driver_arready),
	.s0_axi4lite_wdata   (LPDDR4B_axil_driver_wdata),
	.s0_axi4lite_wstrb   (LPDDR4B_axil_driver_wstrb),
	.s0_axi4lite_wvalid  (LPDDR4B_axil_driver_wvalid),
	.s0_axi4lite_wready  (LPDDR4B_axil_driver_wready),
	.s0_axi4lite_bready  (LPDDR4B_axil_driver_bready),
	.s0_axi4lite_bresp   (LPDDR4B_axil_driver_bresp),
	.s0_axi4lite_bvalid  (LPDDR4B_axil_driver_bvalid),
	.s0_axi4lite_rready  (LPDDR4B_axil_driver_rready),
	.s0_axi4lite_rdata   (LPDDR4B_axil_driver_rdata),
	.s0_axi4lite_rresp   (LPDDR4B_axil_driver_rresp),
	.s0_axi4lite_rvalid  (LPDDR4B_axil_driver_rvalid),
	.mem_0_cs            (LPDDR4B_CS_n),
	.mem_0_ca            (LPDDR4B_CA),
	.mem_0_cke           (LPDDR4B_CKE),
	.mem_0_dq            (LPDDR4B_DQ),
	.mem_0_dqs_t         (LPDDR4B_DQS),
	.mem_0_dqs_c         (LPDDR4B_DQS_n),
	.mem_0_dmi           (LPDDR4B_DM),
	.mem_0_ck_t          (LPDDR4B_CK),
	.mem_0_ck_c          (LPDDR4B_CK_n),
	.mem_0_reset_n       (LPDDR4B_RESET_n),
	.oct_rzqin_0         (LPDDR4B_RZQ),
	.ref_clk             (LPDDR4B_REFCLK_p)
);


// s0_axi4_reset_n comes out of the EMIF on its user clock (= clk here); synchronise anyway.
reg [1:0] axi_ready_sync;
always @(posedge clk or negedge axil_rst_n)
	if (!axil_rst_n) axi_ready_sync <= 2'b00;
	else             axi_ready_sync <= {axi_ready_sync[0], LPDDR4B_AXI_Ready_ctrl};

assign ready  = axi_ready_sync[1];

endmodule
