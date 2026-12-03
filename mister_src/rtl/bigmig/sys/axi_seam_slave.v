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

// h2f AXI4-Lite front-end of the chip seam: the HPS drives Amiga chip cycles through it.
// Register map (byte offsets in the h2f window; the OFF_* localparams are authoritative):
//   0x00 ADDR      (W)  m68k word address (addr>>1), 23 bits
//   0x04 WDATA     (W)  16/32-bit write data, m68k order
//   0x08 CTRL      (W)  bit0 rd, bit1 wr, [3:2] byteen, bit4 longword; writing it triggers the cycle
//   0x0C RESULT    (R)  {busy, cerr, full, ovf, 4'd0, done_cnt[7:0], data[15:0]}; blocks while busy
//   0x10 STATUS    (R)  non-blocking: bit0 busy, bit1 cerr, bit3 full, [11:8] unretired releases
//   0x14 OVL       (W)  bit1 reset strobe; bit0 accepted, unconnected
//   0x18 RDATA_HI  (R)  longword high word (address A)
//   0x1C RSTEPOCH  (RW) split chipset/seam reset + gray epoch
//   0x40 IPL       (R)  bit4 blitter busy, bit3 reset_n view, [2:0] IPL (active-low)
//   0x48 VBR, 0x4C CACR (W)  m68k VBR (32 bits) and CACR (4 bits) mirrors
//   0x0800000-0x09FFFFF  chip-RAM window: a read is one chip access
//   0x1000000-0x1FFFFFF  the m68k address space: exact-size reads, posted writes

module axi_seam_slave
#(
	parameter integer C_S_AXI_ADDR_WIDTH = 25,   // 32 MB window (offset only)
	parameter integer C_S_AXI_DATA_WIDTH = 32,
	// Native-longword switch: 1 serves a longword read as one bridge transaction (emu_bigmig.sv
	// passes 1); the default 0 prunes the burst FSM and serves single words only.
	parameter integer LONGWORD_EN = 0,
	// request-FIFO depth as log2, forwarded to seam_engine; 0 = depth 1, the default.
	parameter integer REQFIFO_LOG2 = 0
)
(
	// ---- AXI4-Lite slave (h2f clock) -----------------------------------
	input                                  S_AXI_ACLK,
	input                                  S_AXI_ARESETN,

	input      [C_S_AXI_ADDR_WIDTH-1:0]    S_AXI_AWADDR,
	input      [2:0]                       S_AXI_AWPROT,
	input                                  S_AXI_AWVALID,
	output                                 S_AXI_AWREADY,

	input      [C_S_AXI_DATA_WIDTH-1:0]    S_AXI_WDATA,
	input      [(C_S_AXI_DATA_WIDTH/8)-1:0] S_AXI_WSTRB,
	input                                  S_AXI_WVALID,
	output                                 S_AXI_WREADY,

	output     [1:0]                       S_AXI_BRESP,
	output                                 S_AXI_BVALID,
	input                                  S_AXI_BREADY,

	input      [C_S_AXI_ADDR_WIDTH-1:0]    S_AXI_ARADDR,
	input      [2:0]                       S_AXI_ARSIZE,   // 0 byte, 1 word, 2 longword (from the h2f master via the adapter)
	input      [2:0]                       S_AXI_ARPROT,
	input                                  S_AXI_ARVALID,
	output                                 S_AXI_ARREADY,

	output reg [C_S_AXI_DATA_WIDTH-1:0]    S_AXI_RDATA,
	output reg [1:0]                       S_AXI_RRESP,
	output                                 S_AXI_RVALID,
	input                                  S_AXI_RREADY,

	// ---- Amiga chip-bus clock domain -----------------------------------
	input                                  sync_clk,      // clk_sys (28 MHz)

	// word-transaction port -> minimig_m68k_hybrid_bridge.v
	output [22:0] hyb_address,
	output        hyb_read,
	output        hyb_write,
	output [15:0] hyb_writedata,
	output [1:0]  hyb_byteenable,
	output        hyb_longword,
	output        hyb_request,
	input  [15:0] hyb_readdata,
	input         hyb_complete,
	input  [15:0] hyb_readdata_hi,   // LW-FUSE: word at A when hyb_lw_done (see seam_engine)
	input         hyb_lw_done,       // 1 = that completion carried BOTH halves
	input         hyb_cerr,       // sticky DTACK-timeout flag from the bridge (28 MHz)

	// IPL / reset readback inputs (from Paula / minimig, 28 MHz domain)
	input  [2:0]  ipl_n,          // Paula IPL, active-low
	input         blt_busy,       // blitter busy (sync_clk domain) -> REG_IPL bit4
	input         cpu_reset_n,    // m68k reset_n (minimig cpu_rst)

	// control-plane outputs
	output [31:0] vbr,            // m68k VBR mirror (28 MHz domain)
	output [3:0]  cacr,           // m68k CACR mirror (28 MHz domain)
	output reg [1:0] ovl,         // raw OVL register (bit0 unconnected, see REG_OVL)
	output        soft_rst,       // stretched seam reset (AXI domain)
	                              //   -> bridge .soft_reset (has its own 2-FF sync)
	output        chip_rst_req,   // chipset reset, 2-FF synced into sync_clk
	                              //   -> emu_bigmig.sv drives minimig._cpu_reset_in with ~chip_rst_req
	output        ipl_irq         // LEVEL: {reset_n, IPL} changed since the last REG_IPL read -> f2h_irq1_in[0]

);

	// ---- window byte-offsets ------------------------------------------
	localparam [24:0] OFF_ADDR    = 25'h0000000;
	localparam [24:0] OFF_WDATA   = 25'h0000004;
	localparam [24:0] OFF_CTRL    = 25'h0000008;
	localparam [24:0] OFF_RESULT  = 25'h000000C;   // folded+BLOCKING; layout at the read
	localparam [24:0] OFF_STATUS  = 25'h0000010;   // non-blocking alias; bit3 FULL is load-bearing
	localparam [24:0] OFF_OVL     = 25'h0000014;
	localparam [24:0] OFF_RDATA_HI= 25'h0000018;   // longword high word
	localparam [24:0] OFF_RSTEPOCH= 25'h000001C;   // reset epoch protocol (see the read)
	// 0x1000000-0x1FFFFFF is the m68k address space (offset = 0x1000000 + A): exact-size reads and
	// posted writes, one AXI transaction per access.  The CPU registers sit in the register block.
	localparam [24:0] OFF_IPL     = 25'h0000040;
	localparam [24:0] OFF_VBR     = 25'h0000048;
	localparam [24:0] OFF_CACR    = 25'h000004C;

	// ================================================================== //
	// AXI4-Lite write channel (single outstanding)                       //
	// ================================================================== //
	reg  axi_awready, axi_wready, axi_bvalid;
	reg  [C_S_AXI_ADDR_WIDTH-1:0] axi_awaddr;

	// writes wait while a window read owns the engine or is being accepted: never two writers.
	wire win_ar_present;
	wire win_owner;
	// a window write (AWADDR[24]) is accepted only when the engine can take it at once; it then
	// owns the engine for its three pushes (ww_owner).
	wire ww_owner;
	wire ww_can_accept;
	reg  [31:0] ww_raw  = 32'd0;     // the W beat, latched with its address
	reg  [3:0]  ww_strb = 4'd0;
	// a window write arriving during the soft reset is accepted at once and dropped (open bus, B OKAY).
	wire write_accept = ~axi_awready & S_AXI_AWVALID & S_AXI_WVALID
	                    & (~axi_bvalid | S_AXI_BREADY)
	                    & ~win_owner & ~win_ar_present & ~ww_owner
	                    & (~S_AXI_AWADDR[24] | ww_can_accept | soft_rst);

	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) begin
			axi_awready <= 1'b0;
			axi_wready  <= 1'b0;
			axi_bvalid  <= 1'b0;
			axi_awaddr  <= {C_S_AXI_ADDR_WIDTH{1'b0}};
		end else begin
			axi_awready <= write_accept;
			axi_wready  <= write_accept;
			if (write_accept) begin
				axi_awaddr <= S_AXI_AWADDR;
				ww_raw     <= S_AXI_WDATA;
				ww_strb    <= S_AXI_WSTRB;
			end

			// BVALID must rise AFTER the AW/W handshake, never in the same beat: the adapter latches AWID then.
			if (axi_awready)                  axi_bvalid <= 1'b1;
			else if (axi_bvalid & S_AXI_BREADY) axi_bvalid <= 1'b0;
		end
	end

	// `do_write` is a one-cycle strobe with axi_awaddr / S_AXI_WDATA valid.
	wire do_write = axi_awready;

	// a window write becomes three engine pushes (ADDR, WDATA, CTRL) from the latched beat.
	// Lanes are byte-invariant (lane k = byte at (A & ~3) + k) and the m68k word puts the lower
	// address in the upper byte, so a word is {lane0, lane1}.  A byte travels in WDATA[7:0] with
	// even = BE_LO = ctrl[2], odd = BE_HI = ctrl[3].  A longword is one push (the engine runs both
	// cycles); any other WSTRB shape is dropped, OKAY.
	localparam [2:0] WW_IDLE = 3'd0, WW_ADDR = 3'd1, WW_DATA = 3'd2, WW_CTRL = 3'd3;
	reg  [2:0]  ww_st    = WW_IDLE;
	reg         ww_write = 1'b0;
	reg  [2:0]  ww_sel   = 3'd0;
	reg  [31:0] ww_wdata = 32'd0;
	reg  [7:0]  ww_cnt   = 8'd0;     // pushes, each retires exactly once: subtracted from DONE
	reg  [22:0] ww_addr; reg [4:0] ww_ctrl; reg [31:0] ww_data; reg ww_valid;
	always @* begin
		ww_valid = 1'b1;
		ww_addr  = {axi_awaddr[23:2], 1'b0};
		ww_ctrl  = 5'b00000;
		ww_data  = 32'd0;
		case (ww_strb)
			4'b1111: begin ww_data = {ww_raw[7:0], ww_raw[15:8], ww_raw[23:16], ww_raw[31:24]}; ww_ctrl = 5'b11110; end
			4'b0011: begin ww_data = {16'd0, ww_raw[7:0], ww_raw[15:8]};   ww_ctrl = 5'b01110; end
			4'b1100: begin ww_addr = {axi_awaddr[23:2], 1'b1};
			               ww_data = {16'd0, ww_raw[23:16], ww_raw[31:24]}; ww_ctrl = 5'b01110; end
			4'b0001: begin ww_data = {24'd0, ww_raw[7:0]};   ww_ctrl = 5'b00110; end
			4'b0010: begin ww_data = {24'd0, ww_raw[15:8]};  ww_ctrl = 5'b01010; end
			4'b0100: begin ww_addr = {axi_awaddr[23:2], 1'b1};
			               ww_data = {24'd0, ww_raw[23:16]}; ww_ctrl = 5'b00110; end
			4'b1000: begin ww_addr = {axi_awaddr[23:2], 1'b1};
			               ww_data = {24'd0, ww_raw[31:24]}; ww_ctrl = 5'b01010; end
			default: ww_valid = 1'b0;
		endcase
	end
	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) begin
			ww_st <= WW_IDLE; ww_write <= 1'b0; ww_sel <= 3'd0; ww_wdata <= 32'd0; ww_cnt <= 8'd0;
		end else begin
			ww_write <= 1'b0;
			case (ww_st)
				WW_IDLE: if (do_write && axi_awaddr[24] && ww_valid && !soft_rst) begin   // in reset -> dropped
				             ww_write <= 1'b1; ww_sel <= 3'd0; ww_wdata <= {9'd0, ww_addr}; ww_st <= WW_ADDR;
				         end
				WW_ADDR: begin ww_write <= 1'b1; ww_sel <= 3'd1; ww_wdata <= ww_data;         ww_st <= WW_DATA; end
				WW_DATA: begin ww_write <= 1'b1; ww_sel <= 3'd2; ww_wdata <= {27'd0, ww_ctrl};
				               ww_cnt <= ww_cnt + 8'd1;                                      ww_st <= WW_CTRL; end
				WW_CTRL: ww_st <= WW_IDLE;   // busy/count move the clock after the push: hold one more
				default: ww_st <= WW_IDLE;
			endcase
		end
	end
	assign ww_owner = (ww_st != WW_IDLE);

	assign S_AXI_AWREADY = axi_awready;
	assign S_AXI_WREADY  = axi_wready;
	assign S_AXI_BVALID  = axi_bvalid;
	assign S_AXI_BRESP   = 2'b00; // OKAY

	// ---- write address decode -> per-block strobes --------------------
	wire [24:0] wa = axi_awaddr[24:0];
	reg        aa_write;   // seam_engine register write
	reg  [2:0] aa_sel;     // 0=ADDR 1=WDATA 2=CTRL
	reg        regs_write; // seam_cpuregs write
	reg  [0:0] regs_addr;  // 0=VBR 1=CACR (1-bit vector: matches VHDL port)

	always @* begin
		aa_write   = 1'b0;
		aa_sel     = 3'b000;
		regs_write = 1'b0;
		regs_addr  = 1'b0;
		if (do_write) begin
			case (wa)
				OFF_ADDR : begin aa_write = 1'b1; aa_sel = 3'b000; end
				OFF_WDATA: begin aa_write = 1'b1; aa_sel = 3'b001; end
				OFF_CTRL : begin aa_write = 1'b1; aa_sel = 3'b010; end
				OFF_VBR  : begin regs_write = 1'b1; regs_addr = 1'b0; end
				OFF_CACR : begin regs_write = 1'b1; regs_addr = 1'b1; end
				default  : ;
			endcase
		end
	end

	// REG_OVL is local.  bit0 ("overlay") is accepted but unconnected: minimig's overlay is internal
	// and re-armed by its CPU reset, so the bit1 reset path (chip_rst_req -> minimig._cpu_reset_in)
	// is the overlay control, the PiStorm ps_pulse_reset() semantic.
	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) ovl <= 2'b00;
		else if (do_write && (wa == OFF_OVL)) ovl <= S_AXI_WDATA[1:0];
	end


	// Self-clearing seam-reset stretcher: OVL[1]=1 or a RSTEPOCH bit (re)triggers soft_rst for
	// 1024 AXI clocks, long enough for the engine flush, the bridge park and a chipset reset with
	// overlay re-arm.  While it is high the seam refuses transactions and REG_IPL bit3 reads low.
	// The external OSD/Ctrl-A-A reset (cpu_reset_n low) holds it too, so no request or parked
	// read beat outlives a reset of the chipset.
	reg [2:0] crn_axi = 3'b111;
	always @(posedge S_AXI_ACLK) crn_axi <= {crn_axi[1:0], cpu_reset_n};
	reg [9:0] srst_cnt;
	reg       srst_lvl;
	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) begin
			srst_cnt <= 10'd0;
			srst_lvl <= 1'b0;
		end else if ((do_write && (wa == OFF_OVL) && S_AXI_WDATA[1]) ||
		             (do_write && (wa == OFF_RSTEPOCH) && (S_AXI_WDATA[1] | S_AXI_WDATA[0])) ||
		             ~crn_axi[2]) begin   // external OSD reset (cpu_reset_n low) -> flush the seam too
			// a chipset reset (RSTEPOCH bit0) must also flush the seam: a stranded parked read beat
			// deadlocks the HPS interconnect.  srst fires on bit0 and bit1, crst (below) on bit0 only.
			srst_cnt <= 10'd1023;               // (re)trigger: OVL[1] | RSTEPOCH.chip | RSTEPOCH.seam
			srst_lvl <= 1'b1;
		end else if (srst_cnt != 10'd0) begin
			srst_cnt <= srst_cnt - 10'd1;
			srst_lvl <= (srst_cnt != 10'd1);    // registered: glitch-free CDC source
		end
	end
	assign soft_rst = srst_lvl;

	// Split chipset-reset stretcher: OVL[1] resets seam and chipset together; RSTEPOCH bit0 resets
	// the chipset only, bit1 the seam only.
	reg [9:0] crst_cnt;
	reg       crst_lvl;
	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) begin
			crst_cnt <= 10'd0;
			crst_lvl <= 1'b0;
		end else if ((do_write && (wa == OFF_OVL) && S_AXI_WDATA[1]) ||
		             (do_write && (wa == OFF_RSTEPOCH) && S_AXI_WDATA[0])) begin
			crst_cnt <= 10'd1023;
			crst_lvl <= 1'b1;
		end else if (crst_cnt != 10'd0) begin
			crst_cnt <= crst_cnt - 10'd1;
			crst_lvl <= (crst_cnt != 10'd1);
		end
	end

	// chip-domain copy of the stretched reset (2-FF; the stretch spans hundreds of chip clocks).
	// emu_bigmig.sv drives minimig._cpu_reset_in low with it.
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS; -name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
	reg [2:0] crst_sync = 3'b000;
	always @(posedge sync_clk) crst_sync <= {crst_sync[1:0], crst_lvl};
	assign chip_rst_req = crst_sync[2];

	// External-reset (OSD / Ctrl-A-A) stretcher: cpu_reset_n pulses low only briefly, so the
	// reset-low that REG_IPL bit3 shows is stretched to ~2.3 ms (2^16 sync_clk) for the firmware's
	// poll to always catch it.
	reg [15:0] extrst_cnt = 16'd0;
	reg        extrst_lvl = 1'b0;
	reg [2:0]  crn_sync    = 3'b111;   // cpu_reset_n into sync_clk (async from the chip domain)
	always @(posedge sync_clk) begin
		crn_sync <= {crn_sync[1:0], cpu_reset_n};
		if (~crn_sync[2])                       // external reset asserted (synced, active-low)
			extrst_cnt <= 16'hFFFF;             // (re)trigger the ~2.3 ms stretch
		else if (extrst_cnt != 16'd0)
			extrst_cnt <= extrst_cnt - 16'd1;
		extrst_lvl <= (extrst_cnt != 16'd0);    // registered -> glitch-free reset-line view
	end

	// ================================================================== //
	// AXI4-Lite read channel (single outstanding)                        //
	// ================================================================== //
	// SEAM_BLOCKING_READ: a read of OFF_RESULT while the cycle is in flight holds RVALID low until
	// it completes and returns the folded result in one beat, so one read replaces a poll loop.
	// the blocking read MUST stay bounded
	// An unanswered Device read wedges the issuing core and the HPS interconnect.  The hold ends at
	// BLK_TIMEOUT or on soft_rst with the live {busy, cerr, data}; busy=1 tells the firmware to re-read.
	localparam SEAM_BLOCKING_READ = 1'b1;
	localparam [10:0] BLK_TIMEOUT = 11'd2047;   // &blk_to saturation ≈ 20.5 us @ 100 MHz

	reg  axi_arready, axi_rvalid;
	reg  [C_S_AXI_ADDR_WIDTH-1:0] axi_araddr;
	reg  blk_pending;   // a blocking OFF_RESULT read is waiting for aa_busy to clear
	reg  [10:0] blk_to; // bounded-hold countdown while blk_pending (see above)

	// ================================================================== //
	// Windows: chip RAM and the m68k address space                       //
	// ================================================================== //
	// Offsets 0x0800000-0x09FFFFF are chip RAM, 0x1000000-0x1FFFFFF the whole m68k space.  A read
	// there becomes a seam_engine request (REG_ADDR, then REG_CTRL) and the R beat is parked until
	// the engine retires it (BLK_TIMEOUT-bounded), so a guest load mapped as Device memory IS the
	// chip access.
	//   S_AXI_ARSIZE : 0 = byte, 1 = word, 2 = longword (needs LONGWORD_EN = 1)
	//   lanes        : lane k carries the byte at (araddr & ~3) + k, so a 4-aligned longword is
	//                  {W1[7:0], W1[15:8], W0[7:0], W0[15:8]}.
	// The chip-RAM window reads whole words and picks the byte here (chip RAM has no read side
	// effects); the m68k-space window reads the exact size, so registers and CIAs are safe there.
	// Ordering: a window read is accepted only with the engine idle, writes are held while it owns
	// the engine, and its retirements are subtracted from DONE (win_cnt).
	// Never SLVERR, never stall (the firmware issues these loads from its data-abort handler, which
	// cannot take a nested external abort): a window read released unretired (timeout or reset)
	// answers OKAY with all ones, like an undriven Minimig bus; one accepted during the reset
	// answers at once and runs no chip cycle; a window write during the reset is dropped.
	// REG_STATUS[11:8] counts the unretired releases (saturating, cleared by the AXI reset).
	localparam [3:0] WIN_HI = 4'b0100;          // araddr[24:21] of the window
	localparam [2:0] W_IDLE = 3'd0, W_ADDR = 3'd1, W_CTRL = 3'd2, W_SETTLE = 3'd3, W_PARK = 3'd4;
	reg  [2:0]  win_st = W_IDLE;
	reg         win_write = 1'b0;               // one-cycle engine register write from the window
	reg  [2:0]  win_sel   = 3'd0;
	reg  [31:0] win_wdata = 32'd0;
	reg  [2:0]  win_size  = 3'd0;
	reg  [7:0]  win_cnt   = 8'd0;               // window retirements, subtracted from DONE
	reg  [3:0]  win_unret = 4'd0;               // window reads released unretired (REG_STATUS[11:8])
	wire        win_hit_ar = (S_AXI_ARADDR[24:21] == WIN_HI) | S_AXI_ARADDR[24];   // chip RAM, or the m68k-space window
	assign win_ar_present = S_AXI_ARVALID & win_hit_ar & ~axi_arready & ~axi_rvalid & ~blk_pending;
	assign win_owner      = (win_st != W_IDLE);
	wire [7:0]  done_seen;                      // DONE net of the window's retirements (assigned below)

	// read-data sources from the register blocks
	wire [15:0] aa_rdata;      // primary/low word (single-word result, or longword A+2)
	wire [15:0] aa_rdata_hi;   // longword high word (addr A); 0 when LONGWORD_EN=0
	wire        aa_busy;
	wire        aa_full;      // request FIFO cannot accept another trigger
	wire        aa_ovf;       // keep the ovf flag in every build: a refused trigger is a lost chip cycle
	wire [7:0]  aa_done_cnt;  // retired transactions -- lets the firmware drop the prime read
	assign done_seen = aa_done_cnt - win_cnt - ww_cnt;   // what the firmware's transport is owed
	assign ww_can_accept = ~aa_busy & ~aa_full & ~soft_rst;
	wire [7:0]  irq_rdata;
	wire [7:0]  epoch_gray;   // gray-coded chipset-reset epoch (seam_ipl)
	// ipl_rd pulses once per served REG_IPL read, on the edge its data is latched, so seam_ipl can
	// tell a read before a change from one after it (set wins when they coincide).
	reg         ipl_rd;

	// hyb_cerr (sticky DTACK-timeout, bridge domain) -> AXI clock: 2-FF synchroniser of a
	// slowly-changing sticky bit, surfaced in REG_STATUS bit1; the attributes keep the chain intact.
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS; -name DONT_MERGE_REGISTER ON; -name PRESERVE_REGISTER ON" *)
	reg [2:0] cerr_sync;
	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) cerr_sync <= 3'b000;
		else                cerr_sync <= {cerr_sync[1:0], hyb_cerr};
	end
	wire cerr_axi = cerr_sync[2];

	always @(posedge S_AXI_ACLK) begin
		if (~S_AXI_ARESETN) begin
			axi_arready <= 1'b0;
			axi_rvalid  <= 1'b0;
			axi_araddr  <= {C_S_AXI_ADDR_WIDTH{1'b0}};
			S_AXI_RDATA <= {C_S_AXI_DATA_WIDTH{1'b0}};
			blk_pending <= 1'b0;
			blk_to      <= 11'd0;
			S_AXI_RRESP <= 2'b00;
			ipl_rd      <= 1'b0;
			win_st      <= W_IDLE;
			win_write   <= 1'b0;
			win_cnt     <= 8'd0;
			win_unret   <= 4'd0;
		end else begin
			ipl_rd <= 1'b0;   // a pulse, re-raised below only on a served REG_IPL read
			// gate a new address accept while a read is parked (single outstanding).  A window read also
			// needs the engine idle and no register write landing -- except during the soft reset, when it
			// is answered as open bus below without the engine.
			if (~axi_arready & S_AXI_ARVALID & ~axi_rvalid & ~blk_pending & ~win_owner & ~ww_owner &
			    (~win_hit_ar | soft_rst | (~aa_busy & ~axi_awready & ~write_accept))) begin
				axi_arready <= 1'b1;
				axi_araddr  <= S_AXI_ARADDR;
				win_size    <= S_AXI_ARSIZE;
			end else begin
				axi_arready <= 1'b0;
			end

			// the window's request push, one engine register write per cycle.
			win_write <= 1'b0;
			case (win_st)
				W_ADDR:   begin win_write <= 1'b1; win_sel <= 3'd2;      // CTRL: read; longword iff size 2;
				                // the chip-RAM window reads whole words, the m68k-space window the EXACT size: a byte with its
				                // one byte enable (even = BE_LO = ctrl[2])
				                win_wdata <= {27'd0, (win_size == 3'd2) ? 5'b11101 :
				                                     (win_size == 3'd1 || ~axi_araddr[24]) ? 5'b01101 :
				                                     (axi_araddr[0] ? 5'b01001 : 5'b00101)};
				                win_st <= W_CTRL; end
				W_CTRL:   win_st <= W_SETTLE;                            // the engine's count moves next clock
				W_SETTLE: begin win_st <= W_PARK; blk_to <= 11'd0; end
				default:  ;
			endcase

			if (axi_arready) begin
				if (((axi_araddr[24:21] == WIN_HI) || axi_araddr[24]) && soft_rst) begin
					// the seam is in reset: open bus, now, and no chip cycle.
					axi_rvalid  <= 1'b1;
					S_AXI_RRESP <= 2'b00;
					S_AXI_RDATA <= 32'hFFFFFFFF;
				end else
				if (((axi_araddr[24:21] == WIN_HI) || axi_araddr[24]) && (LONGWORD_EN == 1 || win_size != 3'd2)) begin
					// window read -> push REG_ADDR now (word address = offset >> 1; the whole 24-bit offset for the
					// m68k-space window), REG_CTRL next cycle, then park until the engine retires it.
					win_write <= 1'b1; win_sel <= 3'd0;
					win_wdata <= axi_araddr[24] ? {9'd0, axi_araddr[23:1]} : {12'd0, axi_araddr[20:1]};
					win_st    <= W_ADDR;
				end else
				if (SEAM_BLOCKING_READ & (axi_araddr[24:0] == OFF_RESULT) & aa_busy) begin
					// cycle still in flight -> PARK: hold RVALID low until it completes
					blk_pending <= 1'b1;
					blk_to      <= 11'd0;
				end else begin
					axi_rvalid  <= 1'b1;
					S_AXI_RRESP <= 2'b00;
					case (axi_araddr[24:0])
						// folded result: busy(31) cerr(30) full(29) ovf(28) done(23:16) data(15:0), DONE net of the windows.
						// poll done_cnt, not busy: busy alone can return the previous transaction
						OFF_RESULT  : S_AXI_RDATA <= {aa_busy, cerr_axi, aa_full, aa_ovf, 4'd0, done_seen, aa_rdata};
						// bit3 FULL is load-bearing: the firmware gates its pushes on it
						// (it polls this register, never OFF_RESULT, which blocks).
						OFF_STATUS  : S_AXI_RDATA <= {20'd0, win_unret, 4'd0, aa_full, 1'd0, cerr_axi, aa_busy};   // [11:8] window reads released unretired
						OFF_RDATA_HI: S_AXI_RDATA <= {16'd0, aa_rdata_hi};       // longword hi
						// Reset epoch protocol: [31:28]=4'hE capability magic,
						// [23:16]=epoch (GRAY, compare-only token), [0]=gate
						// (same wired-OR reset_n view as REG_IPL bit3).
						OFF_RSTEPOCH: S_AXI_RDATA <= {4'hE, 4'd0, epoch_gray, 15'd0, irq_rdata[3]};
						// a served REG_IPL read also pulses ipl_rd, which clears the IPL interrupt in seam_ipl; the data
						// byte is unchanged, so the firmware's read-twice-until-equal never sees a self-inflicted change.
						OFF_IPL     : begin S_AXI_RDATA <= {24'd0, irq_rdata}; ipl_rd <= 1'b1; end
						default     : S_AXI_RDATA <= 32'd0;
					endcase
				end
			end else if (blk_pending) begin
				// Waiting out the in-flight cycle; aa_busy clears on completion (or on the bridge DTACK
				// watchdog, with cerr).  Bounded: BLK_TIMEOUT or the soft reset release the live snapshot,
				// and busy=1 tells the firmware to re-read.
				blk_to <= blk_to + 11'd1;
				if (~aa_busy || (blk_to == BLK_TIMEOUT) || srst_lvl) begin
					axi_rvalid  <= 1'b1;
					S_AXI_RRESP <= 2'b00;
					S_AXI_RDATA <= {aa_busy, cerr_axi, aa_full, aa_ovf, 4'd0, done_seen, aa_rdata};
					blk_pending <= 1'b0;
					blk_to      <= 11'd0;
				end
			end else if (win_st == W_PARK) begin
				// window read: the engine was idle at accept, so the first retirement is ours.  Same bound and
				// releases as above; a release without a retirement answers OKAY with all ones, never SLVERR.
				blk_to <= blk_to + 11'd1;
				if (~aa_busy || (blk_to == BLK_TIMEOUT) || srst_lvl) begin
					axi_rvalid  <= 1'b1;
					S_AXI_RRESP <= 2'b00;
					// completed or timed-out cycles retire in the engine later and are subtracted from DONE; a cycle
					// flushed by the soft reset never retires (the firmware re-seeds its counter after a reset).
					if (~aa_busy || (blk_to == BLK_TIMEOUT)) win_cnt <= win_cnt + 8'd1;
					if (aa_busy) begin                              // released unretired
						S_AXI_RDATA <= 32'hFFFFFFFF;
						if (win_unret != 4'hF) win_unret <= win_unret + 4'd1;
					end else
					case (win_size)
						3'd2:    S_AXI_RDATA <= {aa_rdata[7:0], aa_rdata[15:8], aa_rdata_hi[7:0], aa_rdata_hi[15:8]};
						3'd1:    S_AXI_RDATA <= axi_araddr[1] ? {aa_rdata[7:0], aa_rdata[15:8], 16'h0000}
						                                      : {16'h0000, aa_rdata[7:0], aa_rdata[15:8]};
						// a byte: the 2 MB window read a whole word (pick the lane by A[0]); the
						// full-space window read ONE byte, which the bridge folds into [7:0]
						default: S_AXI_RDATA <= (axi_araddr[24] | axi_araddr[0]) ? {4{aa_rdata[7:0]}} : {4{aa_rdata[15:8]}};
					endcase
					win_st      <= W_IDLE;
					blk_to      <= 11'd0;
				end
			end else if (axi_rvalid & S_AXI_RREADY) begin
				axi_rvalid <= 1'b0;
			end
		end
	end

	assign S_AXI_ARREADY = axi_arready;
	assign S_AXI_RVALID  = axi_rvalid;

	// ================================================================== //
	// Register blocks                                                    //
	// ================================================================== //
	seam_engine #(.LONGWORD_EN(LONGWORD_EN), .REQFIFO_LOG2(REQFIFO_LOG2)) u_seam_engine
	(
		.clk             (S_AXI_ACLK),
		.reset_n         (S_AXI_ARESETN),
		.soft_rst        (soft_rst),          // the soft reset flushes the WHOLE seam
		.reg_write       (aa_write | win_write | ww_write),    // the windows push too
		.reg_sel         (ww_write ? ww_sel   : win_write ? win_sel   : aa_sel),
		.reg_wdata       (ww_write ? ww_wdata : win_write ? win_wdata : S_AXI_WDATA),
		.rdata           (aa_rdata),
		.rdata_hi        (aa_rdata_hi),
		.status_busy     (aa_busy),
		.status_full     (aa_full),
		.status_ovf      (aa_ovf),            // sticky: a chip cycle WAS refused
		.done_count      (aa_done_cnt),

		.sync_clk        (sync_clk),
		.chip_address    (hyb_address),
		.chip_read       (hyb_read),
		.chip_write      (hyb_write),
		.chip_writedata  (hyb_writedata),
		.chip_byteenable (hyb_byteenable),
		.chip_longword   (hyb_longword),
		.chip_request    (hyb_request),
		.chip_readdata   (hyb_readdata),
		.chip_complete   (hyb_complete),
		.chip_readdata_hi(hyb_readdata_hi),
		.chip_lw_done    (hyb_lw_done)
	);

	// bit3 is the m68k RESET-LINE VIEW, wired-OR like a real open-drain RESET: low while minimig
	// asserts the reset, while our own chipset-reset pulse is active, or during the external-reset
	// stretch.  The firmware refuses to transact while it is low and polls it for the reset's end.
	seam_ipl u_seam_ipl
	(
		.clk           (S_AXI_ACLK),
		.reset_n       (S_AXI_ARESETN),
		.readdata      (irq_rdata),
		.epoch_gray    (epoch_gray),
		.rd_clear      (ipl_rd),       // a served REG_IPL read clears the interrupt
		.irq           (ipl_irq),      // level -> f2h_irq1_in[0]
		.sync_clk      (sync_clk),
		.ipl_n         (ipl_n),
		.blt_busy      (blt_busy),
		.chip_reset_n  (cpu_reset_n & ~chip_rst_req & ~extrst_lvl)   // extrst: stretch the EXTERNAL (OSD) reset so the firmware always catches bit3=0
	);

	seam_cpuregs u_seam_cpuregs
	(
		.clk       (S_AXI_ACLK),
		.reset_n   (S_AXI_ARESETN),
		.wr        (regs_write),
		.wr_sel    (regs_addr),
		.wr_data   (S_AXI_WDATA),
		.sync_clk  (sync_clk),
		.vbr       (vbr),
		.cacr      (cacr)
	);

endmodule
