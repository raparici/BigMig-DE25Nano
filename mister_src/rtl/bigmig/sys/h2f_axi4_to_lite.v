//--------------------------------------------------------------------------//
//  Copyright (C) 2026 Ruben Aparicio (@raparici)                            //
//  Original work for BigMig on the DE25-Nano; GPLv3 like the core it        //
//  serves.                                                                  //
//--------------------------------------------------------------------------//
//  h2f_axi4_to_lite.v -- the Agilex 5 HPS-to-FPGA (h2f) AXI4 master (128-bit, 4-bit IDs) down to
//  the Emu68 chip seam's 32-bit AXI4-Lite slave (axi_seam_slave.v).
//
//   * SINGLE BEAT ONLY.  AxLEN != 0 or AxSIZE > 2 is answered here with SLVERR and never reaches the
//     seam: a write burst's W beats are drained up to WLAST, then one B; a read burst gets AxLEN+1 R
//     beats of SLVERR, RLAST on the last.  Such an access means a mis-mapped (non-Device) window.
//   * LANES.  WDATA/WSTRB are taken from lane AWADDR[3:2]; RDATA is the seam's word replicated into
//     all four lanes, so it sits in lane ARADDR[3:2] whatever that is.
//   * ADDRESS.  The seam decodes window offsets: AxADDR[24:0] passes, the upper bits are dropped, so
//     the seam aliases every 32 MB of the window that reaches it.
//   * IDs are reflected (AWID -> BID, ARID -> RID); one transaction outstanding per direction, which
//     is also the seam's acceptance.
//   * AxBURST, AxLOCK, AxCACHE are ignored: an exclusive access gets OKAY ("exclusive failed"), the
//     answer of a slave without an exclusive monitor.
//
//  The legal path is a combinational pass-through: no cycle is added to a seam access.  The seam
//  asserts AWREADY and WREADY together and only with AWVALID & WVALID, so WVALID is passed only with
//  its AW on the channel.  The SLVERR paths are mutually exclusive with it by construction.
//--------------------------------------------------------------------------//

`default_nettype none

module h2f_axi4_to_lite #(
	parameter integer ID_WIDTH        = 4,     // agilex_hps hps2fpga IDs
	parameter integer H2F_ADDR_WIDTH  = 38,    // agilex_hps.ip H2F_Address_Width
	parameter integer LITE_ADDR_WIDTH = 25     // axi_seam_slave window (32 MB, offsets)
)(
	input  wire                        aclk,
	input  wire                        aresetn,

	// ---- AXI4 slave side (the HPS hps2fpga master), 128-bit -----------------
	input  wire [ID_WIDTH-1:0]         s_awid,
	input  wire [H2F_ADDR_WIDTH-1:0]   s_awaddr,
	input  wire [7:0]                  s_awlen,
	input  wire [2:0]                  s_awsize,
	input  wire [1:0]                  s_awburst,   // ignored
	input  wire                        s_awlock,    // ignored
	input  wire [3:0]                  s_awcache,   // ignored
	input  wire [2:0]                  s_awprot,
	input  wire                        s_awvalid,
	output wire                        s_awready,

	input  wire [127:0]                s_wdata,
	input  wire [15:0]                 s_wstrb,
	input  wire                        s_wlast,
	input  wire                        s_wvalid,
	output wire                        s_wready,

	output wire [ID_WIDTH-1:0]         s_bid,
	output wire [1:0]                  s_bresp,
	output wire                        s_bvalid,
	input  wire                        s_bready,

	input  wire [ID_WIDTH-1:0]         s_arid,
	input  wire [H2F_ADDR_WIDTH-1:0]   s_araddr,
	input  wire [7:0]                  s_arlen,
	input  wire [2:0]                  s_arsize,
	input  wire [1:0]                  s_arburst,   // ignored
	input  wire                        s_arlock,    // ignored
	input  wire [3:0]                  s_arcache,   // ignored
	input  wire [2:0]                  s_arprot,
	input  wire                        s_arvalid,
	output wire                        s_arready,

	output wire [ID_WIDTH-1:0]         s_rid,
	output wire [127:0]                s_rdata,
	output wire [1:0]                  s_rresp,
	output wire                        s_rlast,
	output wire                        s_rvalid,
	input  wire                        s_rready,

	// ---- AXI4-Lite master side (axi_seam_slave), 32-bit -----------------------
	output wire [LITE_ADDR_WIDTH-1:0]  m_awaddr,
	output wire [2:0]                  m_awprot,
	output wire                        m_awvalid,
	input  wire                        m_awready,

	output wire [31:0]                 m_wdata,
	output wire [3:0]                  m_wstrb,
	output wire                        m_wvalid,
	input  wire                        m_wready,

	input  wire [1:0]                  m_bresp,
	input  wire                        m_bvalid,
	output wire                        m_bready,

	output wire [LITE_ADDR_WIDTH-1:0]  m_araddr,
	output wire [2:0]                  m_arsize,    // the seam's chip-RAM window reads by size
	output wire [2:0]                  m_arprot,
	output wire                        m_arvalid,
	input  wire                        m_arready,

	input  wire [31:0]                 m_rdata,
	input  wire [1:0]                  m_rresp,
	input  wire                        m_rvalid,
	output wire                        m_rready
);
	localparam [1:0] RESP_SLVERR = 2'b10;

	// ======================================================================
	// write direction
	// ======================================================================
	wire aw_legal = (s_awlen == 8'd0) && (s_awsize <= 3'd2);

	// error path: 0 idle, 1 draining W beats, 2 answering B
	localparam [1:0] WE_IDLE = 2'd0, WE_DATA = 2'd1, WE_RESP = 2'd2;
	reg  [1:0]          we_st;
	reg  [ID_WIDTH-1:0] we_id;
	reg                 w_pend;     // a legal write is in the seam, its B not yet taken
	reg  [ID_WIDTH-1:0] awid_q;

	wire we_idle  = (we_st == WE_IDLE);
	wire aw_err   = s_awvalid & ~aw_legal & we_idle & ~w_pend;   // accept an illegal AW now

	wire [1:0] wlane = s_awaddr[3:2];

	assign m_awaddr  = s_awaddr[LITE_ADDR_WIDTH-1:0];
	assign m_awprot  = s_awprot;
	assign m_awvalid = s_awvalid & aw_legal & we_idle;
	assign m_wdata   = s_wdata[{wlane, 5'b00000} +: 32];
	assign m_wstrb   = s_wstrb[{wlane, 2'b00}    +: 4];
	assign m_wvalid  = s_wvalid & s_awvalid & aw_legal & we_idle;

	assign s_awready = (aw_legal & we_idle & m_awready) | aw_err;
	assign s_wready  = (we_st == WE_DATA) | (we_idle & m_wready);

	assign s_bvalid  = (we_st == WE_RESP) | (we_idle & m_bvalid);
	assign s_bresp   = (we_st == WE_RESP) ? RESP_SLVERR : m_bresp;
	assign s_bid     = (we_st == WE_RESP) ? we_id       : awid_q;
	assign m_bready  = we_idle & s_bready;

	always @(posedge aclk) begin
		if (~aresetn) begin
			we_st  <= WE_IDLE;
			we_id  <= {ID_WIDTH{1'b0}};
			w_pend <= 1'b0;
			awid_q <= {ID_WIDTH{1'b0}};
		end else begin
			// legal path bookkeeping
			if (m_awvalid & m_awready) begin
				awid_q <= s_awid;
				w_pend <= 1'b1;
			end else if (m_bvalid & m_bready) begin
				w_pend <= 1'b0;
			end

			// SLVERR path
			case (we_st)
				WE_IDLE: if (aw_err) begin
				             we_id <= s_awid;
				             we_st <= WE_DATA;
				         end
				WE_DATA: if (s_wvalid & s_wlast) we_st <= WE_RESP;
				WE_RESP: if (s_bready)           we_st <= WE_IDLE;
				default:                          we_st <= WE_IDLE;
			endcase
		end
	end

	// ======================================================================
	// read direction
	// ======================================================================
	wire ar_legal = (s_arlen == 8'd0) && (s_arsize <= 3'd2);

	reg                 re_act;     // answering an illegal read with SLVERR beats
	reg  [7:0]          re_cnt;     // beats still to send after the current one
	reg  [ID_WIDTH-1:0] re_id;
	reg                 r_pend;     // a legal read is in the seam, its R not yet taken
	reg  [ID_WIDTH-1:0] arid_q;

	wire ar_err = s_arvalid & ~ar_legal & ~re_act & ~r_pend;

	assign m_araddr  = s_araddr[LITE_ADDR_WIDTH-1:0];
	assign m_arsize  = s_arsize;
	assign m_arprot  = s_arprot;
	assign m_arvalid = s_arvalid & ar_legal & ~re_act;

	assign s_arready = (ar_legal & ~re_act & m_arready) | ar_err;

	assign s_rvalid  = re_act | m_rvalid;
	assign s_rid     = re_act ? re_id       : arid_q;
	assign s_rdata   = re_act ? 128'd0      : {4{m_rdata}};
	assign s_rresp   = re_act ? RESP_SLVERR : m_rresp;
	assign s_rlast   = re_act ? (re_cnt == 8'd0) : 1'b1;
	assign m_rready  = ~re_act & s_rready;

	always @(posedge aclk) begin
		if (~aresetn) begin
			re_act <= 1'b0;
			re_cnt <= 8'd0;
			re_id  <= {ID_WIDTH{1'b0}};
			r_pend <= 1'b0;
			arid_q <= {ID_WIDTH{1'b0}};
		end else begin
			if (m_arvalid & m_arready) begin
				arid_q <= s_arid;
				r_pend <= 1'b1;
			end else if (m_rvalid & m_rready) begin
				r_pend <= 1'b0;
			end

			if (ar_err) begin
				re_act <= 1'b1;
				re_cnt <= s_arlen;
				re_id  <= s_arid;
			end else if (re_act & s_rready) begin
				if (re_cnt == 8'd0) re_act <= 1'b0;
				else                re_cnt <= re_cnt - 8'd1;
			end
		end
	end

	// unused inputs, named so a reader sees they were considered
	wire unused_ok = &{1'b0, s_awburst, s_awlock, s_awcache, s_arburst, s_arlock, s_arcache,
	                   s_awaddr[H2F_ADDR_WIDTH-1:LITE_ADDR_WIDTH], s_araddr[H2F_ADDR_WIDTH-1:LITE_ADDR_WIDTH]};

endmodule

`default_nettype wire
