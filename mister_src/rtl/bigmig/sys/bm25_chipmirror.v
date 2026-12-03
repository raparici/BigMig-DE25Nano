//--------------------------------------------------------------------------//
//  Copyright (C) 2026 Ruben Aparicio (@raparici)                            //
//  Original work for BigMig on the DE25-Nano; GPLv3 like the core it serves. //
//--------------------------------------------------------------------------//
// Read mirror of the guest's 2 MB of chip RAM in HPS DDR, which Emu68 reads Normal non-cacheable
// instead of crossing the HPS->FPGA bridge to the SDRAM.
//
// The SDRAM stays the master copy.  Every write sdram_ctrl COMMITS (chip port: Agnus DMA and the chip
// bus; CPU port: the seam's Via-B writes) arrives here in commit order and goes to the mirror through
// ONE ordered writer, so the mirror's content is the SDRAM's by construction.  The firmware owns
// read-after-write for its own stores using cpu_landed (published in a 32-byte status line in DDR),
// and the chipset's data through the FENCE: a seam read of DMACONR / INTREQR ($DFF000-$DFF003 /
// $DFF01C-$DFF01F) or of the IPL register (offset 0x40) is answered only once every write committed
// before it has landed.  Beam and CIA reads never wait.  The fence takes two tickets: all commits,
// and the CPU target (CPU-port commits + the one write sdram_ctrl's buffer may still hold, because
// posted Via-B writes complete on the buffer's accept).  Once a fenced read returns, every write the
// firmware issued before it has landed.
//
// Clocks:
//   clk_w  sdram_ctrl's clk_114: the tap, an async FIFO's write side, the commit counters.
//   clk_m  the F2H port's clock: write-combining line buffer, a 128-line FIFO, the 256-bit AXI write
//          master (one beat per transaction, AxSIZE 5 with WSTRB: the Agilex 5 bridge does no narrow
//          bursts), up to MAXOUT writes in flight, B in order (one ID), the status line after the B's.
//   clk_a  the h2f seam clock: the control page and the fence, interposed on the seam's READ channel;
//          control writes are SNOOPED on the seam's write channel (the seam slave ignores them).
//
// Control page, seam offset 0x401000 (a core without the mirror answers 0: ID 0 = no mirror):
//   +0x00 ID      R  {16'h434D "CM", 8'h01 version, 8'h01 CAPS: [0] the mirror}
//   +0x04 CTRL    RW [0] enable (the tap feeds the mirror; the fence is armed), [1] fence off,
//                    [31:21] the mirror's base PA (2 MB aligned). Set the base before the enable.
//   +0x08 SBASE   RW [31:5] the status line's PA (32 bytes; written after B's that landed new writes)
//   +0x0C STATUS  R  [0] Kickstart overlay (Gary), [2:1] chip-RAM config (3 = 2 MB), [3] ram1's write buffer busy,
//                    [4] idle (every commit counted has landed, as far as this clock domain has seen), [5] tap FIFO
//                    overflow (sticky), [6] line FIFO overflow (sticky), [7] AXI error response (sticky),
//                    [8] a fence timed out (sticky), [9] enable as the clk_m side sees it
//   +0x10 CPU_CC  R  CPU-port commits fed to the mirror (32-bit, wraps)     +0x14 CPU_LC  R  ... of them landed
//   +0x18 ALL_CC  R  all commits fed                                         +0x1C ALL_LC  R  ... of them landed
//   +0x20..+0x34  R  0 (statistics words, not built in this core)
// Status line (32 bytes at SBASE, little-endian words): +0 cpu_landed, +4 all_landed, +8 {flags as STATUS[9:0]},
//   +12 its own sequence number.
// Mirror: byte k of chip RAM (after the bridge's chip-size folding) at base + k; byte-invariant, so the
//   big-endian Emu68 reads m68k words as they are.
// Every register has a reset (Agilex ignores power-up values); no initialised block-locals (Quartus Pro folds them).
//--------------------------------------------------------------------------//
`default_nettype none

// ---- a two-flop synchroniser -------------------------------------------------------------------------------------------
module bm25_cm_sync #(parameter integer W = 1) (
	input  wire         clk,
	input  wire [W-1:0] d,
	output reg  [W-1:0] q
);
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg [W-1:0] s;
	always @(posedge clk) begin
		s <= d;
		q <= s;
	end
endmodule

// ---- a bundle snapshot across clocks (req/ack toggle; the data is steady from the toggle until the ack returns) --------
module bm25_cm_snap #(parameter integer W = 32) (
	input  wire         clk_s,
	input  wire         rst_s,
	input  wire [W-1:0] d,
	input  wire         clk_d,
	input  wire         rst_d,
	output reg  [W-1:0] q
);
	reg         req, ack;
	reg [W-1:0] hold;
	wire        ack_s, req_d;
	bm25_cm_sync u_a (.clk(clk_s), .d(ack), .q(ack_s));
	bm25_cm_sync u_r (.clk(clk_d), .d(req), .q(req_d));
	always @(posedge clk_s)
		if (rst_s) begin
			req <= 1'b0; hold <= {W{1'b0}};
		end else if (req == ack_s) begin
			hold <= d; req <= ~req;
		end
	always @(posedge clk_d)
		if (rst_d) begin
			ack <= 1'b0; q <= {W{1'b0}};
		end else if (req_d != ack) begin
			q <= hold; ack <= req_d;
		end
endmodule

// ---- a small asynchronous FIFO (Gray pointers; the read data is combinational from the array) ----------------------------
module bm25_cm_afifo #(parameter integer W = 39, parameter integer LG = 4) (
	input  wire         clk_w,
	input  wire         rst_w,
	input  wire         we,
	input  wire [W-1:0] wd,
	output wire         full,
	input  wire         clk_r,
	input  wire         rst_r,
	input  wire         re,
	output wire [W-1:0] rd,
	output wire         empty
);
	reg  [W-1:0] mem [0:(1<<LG)-1];
	reg  [LG:0]  wb, wg, rb, rg;
	wire [LG:0]  wg_r, rg_w;
	wire [LG:0]  wb1 = wb + 1'b1;
	wire [LG:0]  rb1 = rb + 1'b1;
	bm25_cm_sync #(LG + 1) u_w2r (.clk(clk_r), .d(wg), .q(wg_r));
	bm25_cm_sync #(LG + 1) u_r2w (.clk(clk_w), .d(rg), .q(rg_w));
	assign full  = (wg == {~rg_w[LG:LG-1], rg_w[LG-2:0]});
	assign empty = (rg == wg_r);
	assign rd    = mem[rb[LG-1:0]];
	always @(posedge clk_w)
		if (we && !full) mem[wb[LG-1:0]] <= wd;
	always @(posedge clk_w)
		if (rst_w) begin
			wb <= 0; wg <= 0;
		end else if (we && !full) begin
			wb <= wb1; wg <= wb1 ^ (wb1 >> 1);
		end
	always @(posedge clk_r)
		if (rst_r) begin
			rb <= 0; rg <= 0;
		end else if (re && !empty) begin
			rb <= rb1; rg <= rb1 ^ (rb1 >> 1);
		end
endmodule

// ---- the mirror ----------------------------------------------------------------------------------------------------------
module bm25_chipmirror #(
	parameter integer MAXOUT  = 16,         // AXI writes in flight
	parameter [12:0]  PAGE    = 13'h0401,   // the control page in the seam's 25-bit offset map (0x401000)
	parameter integer FDLY    = 6,          // clk_a clocks between the fenced read's data and its ticket
	parameter integer FTMO    = 8191,       // the fence's timeout, clk_a clocks (82 us)
	parameter integer FENCE_EN = 1          // 0 = the fence never waits (test only)
)(
	// ---- clk_w: the tap (sdram_ctrl's clock) ----
	input  wire         clk_w,
	input  wire         rst_w,
	input  wire         t_wr,
	input  wire         t_cpu,
	input  wire [24:1]  t_addr,
	input  wire [15:0]  t_dat,
	input  wire [1:0]   t_be,
	input  wire [3:0]   t_lvl,              // {write buffer busy, chip config[1:0], overlay}, any clock
	// ---- clk_m: the F2H write master ----
	input  wire         clk_m,
	input  wire         rst_m,
	output wire         m_awvalid,
	output reg  [31:0]  m_awaddr,
	input  wire         m_awready,
	output wire         m_wvalid,
	output reg  [255:0] m_wdata,
	output reg  [31:0]  m_wstrb,
	input  wire         m_wready,
	input  wire         m_bvalid,           // this master's B only (the top routes by BID)
	input  wire [1:0]   m_bresp,
	// ---- clk_a: the seam's read channel (s_ from the demux, d_ to u_vsphase / the emu) and the write snoop ----
	input  wire         clk_a,
	input  wire         rst_a,
	input  wire [24:0]  s_araddr,
	input  wire [2:0]   s_arsize,
	input  wire [2:0]   s_arprot,
	input  wire         s_arvalid,
	output wire         s_arready,
	output wire [31:0]  s_rdata,
	output wire [1:0]   s_rresp,
	output wire         s_rvalid,
	input  wire         s_rready,
	output wire [24:0]  d_araddr,
	output wire [2:0]   d_arsize,
	output wire [2:0]   d_arprot,
	output wire         d_arvalid,
	input  wire         d_arready,
	input  wire [31:0]  d_rdata,
	input  wire [1:0]   d_rresp,
	input  wire         d_rvalid,
	output wire         d_rready,
	input  wire [24:0]  w_awaddr,           // the seam's write channel, observed: AW and W handshakes
	input  wire         w_aw_hs,
	input  wire [31:0]  w_wdata,
	input  wire         w_w_hs
);
	// =====================================================================================================================
	// clk_a: the control registers (written by the snoop) and their crossings
	// =====================================================================================================================
	reg         a_en, a_foff;
	reg  [10:0] a_mbase;                    // PA[31:21]
	reg  [26:0] a_sbase;                    // PA[31:5]
	wire        w_en, m_en;
	wire [10:0] m_mbase;
	wire [26:0] m_sbase;
	// the mirror runs only with both addresses set: a zero base would write the bottom of the DDR
	wire        a_on = a_en && (a_mbase != 11'd0) && (a_sbase != 27'd0);
	bm25_cm_sync #(1)  u_en_w (.clk(clk_w), .d(a_on), .q(w_en));
	bm25_cm_sync #(39) u_cf_m (.clk(clk_m), .d({a_on, a_mbase, a_sbase}), .q({m_en, m_mbase, m_sbase}));

	// =====================================================================================================================
	// clk_w: the tap into the async FIFO, the commit counters
	// =====================================================================================================================
	wire        t_in   = t_wr && (t_addr[24:21] == 4'd0);   // SDRAM bytes < 2 MB: chip RAM
	wire        t_push = t_in && w_en;
	wire        af_full;
	reg         w_ovf;
	reg  [31:0] w_cpu_cc, w_all_cc;
	reg  [15:0] w_cc_g;                     // w_all_cc[15:0] in Gray: the fence's ticket source (steps by one)
	wire [15:0] w_cc_n = w_all_cc[15:0] + 1'b1;
	always @(posedge clk_w)
		if (rst_w) begin
			w_ovf <= 1'b0; w_cpu_cc <= 32'd0; w_all_cc <= 32'd0; w_cc_g <= 16'd0;
		end else if (t_push) begin
			if (af_full) w_ovf <= 1'b1;
			w_all_cc <= w_all_cc + 1'b1;
			w_cc_g   <= w_cc_n ^ (w_cc_n >> 1);
			if (t_cpu) w_cpu_cc <= w_cpu_cc + 1'b1;
		end
	// The CPU TARGET: CPU-port commits counted + the write buffer's uncommitted write (t_lvl[3] = sdram_ctrl's
	// write_req), since posted Via-B writes complete on the buffer's ACCEPT.  At the commit write_req falls one
	// clock after the edge t_push counts, so the sum steps by one and its Gray code crosses safely.
	reg  [15:0] w_tgt, w_tgt_g;
	always @(posedge clk_w)
		if (rst_w) begin
			w_tgt <= 16'd0; w_tgt_g <= 16'd0;
		end else begin
			w_tgt   <= w_cpu_cc[15:0] + {15'd0, t_lvl[3]};
			w_tgt_g <= w_tgt ^ (w_tgt >> 1);
		end

	wire        af_empty;
	wire [38:0] af_rd;
	reg         af_re;
	bm25_cm_afifo #(.W(39), .LG(4)) u_af (
		.clk_w(clk_w), .rst_w(rst_w), .we(t_push), .wd({t_cpu, t_addr[20:1], t_dat, t_be}), .full(af_full),
		.clk_r(clk_m), .rst_r(rst_m), .re(af_re), .rd(af_rd), .empty(af_empty));

	// =====================================================================================================================
	// clk_m: write combining, the line FIFO, the AXI master, the landed counters, the status line
	// =====================================================================================================================
	wire        in_cpu  = af_rd[38];
	wire [20:1] in_wa   = af_rd[37:18];
	wire [15:0] in_dat  = af_rd[17:2];
	wire [1:0]  in_be   = af_rd[1:0];
	wire [15:0] in_line = in_wa[20:5];
	wire [4:0]  in_lane = {in_wa[4:1], 1'b0};
	reg  [31:0] in_strb;
	reg  [255:0] in_data;
	always @* begin
		in_strb = 32'd0;
		in_data = 256'd0;
		in_strb[in_lane]      = in_be[1];
		in_strb[in_lane + 1]  = in_be[0];
		in_data[in_lane*8 +: 8]     = in_dat[15:8];
		in_data[(in_lane+1)*8 +: 8] = in_dat[7:0];
	end

	// the OPEN line: the newest, still merging
	reg          o_v;
	reg  [15:0]  o_line;
	reg  [255:0] o_data;
	reg  [31:0]  o_strb;
	reg  [7:0]   o_nall, o_ncpu;
	// the line FIFO (RAM, 128 x 320) and its head register
	localparam integer LW = 16 + 8 + 8 + 32 + 256;
	reg  [LW-1:0] lram [0:127];
	reg  [LW-1:0] lq;
	reg  [6:0]    lwp, lrp;
	reg  [7:0]    lcnt;                     // lines in the RAM not yet read out
	reg           rd_pend, hv;
	reg  [LW-1:0] h;
	// the AXI write in progress and the writes in flight
	reg           aw_p, w_p;
	reg  [7:0]    oq_nall [0:MAXOUT-1];
	reg  [7:0]    oq_ncpu [0:MAXOUT-1];
	reg           oq_st   [0:MAXOUT-1];
	reg  [5:0]    o_wp, o_rp;
	wire [5:0]    o_cnt = o_wp - o_rp;
	// counters and flags
	reg  [31:0]   lc_all, lc_cpu, st_seq;
	reg           st_dirty, st_out, m_ovf, m_err;

	assign m_awvalid = aw_p;
	assign m_wvalid  = w_p;

	wire slot     = !aw_p && !w_p && (o_cnt < MAXOUT);
	wire issue_st = slot && st_dirty && !st_out && m_en;
	wire issue_h  = slot && !issue_st && hv;
	wire issue_o  = slot && !issue_st && !hv && !rd_pend && (lcnt == 8'd0) && o_v;
	wire pop      = !af_empty;
	wire merge    = pop && o_v && !issue_o && (o_line == in_line) && (o_nall != 8'hFF);
	wire newo     = pop && !merge;
	wire push_ram = newo && o_v && !issue_o;          // the open line is closed into the RAM
	wire ram_we   = push_ram && (lcnt != 8'd128);
	wire drop     = push_ram && (lcnt == 8'd128);     // must never happen (Agnus cannot be stalled): sticky m_ovf
	wire rd_start = !rd_pend && (lcnt != 8'd0) && (!hv || issue_h);
	wire b_hs     = m_bvalid && (o_cnt != 6'd0);
	wire [5:0] o_head = o_rp[5:0] % MAXOUT;
	wire [5:0] o_tail = o_wp[5:0] % MAXOUT;

	always @* af_re = pop;

	always @(posedge clk_m) begin
		if (ram_we) lram[lwp] <= {o_line, o_nall, o_ncpu, o_strb, o_data};
		lq <= lram[lrp];
	end

	integer k;
	always @(posedge clk_m) begin
		if (rst_m) begin
			o_v <= 1'b0; o_line <= 16'd0; o_data <= 256'd0; o_strb <= 32'd0; o_nall <= 8'd0; o_ncpu <= 8'd0;
			lwp <= 7'd0; lrp <= 7'd0; lcnt <= 8'd0; rd_pend <= 1'b0; hv <= 1'b0; h <= {LW{1'b0}};
			aw_p <= 1'b0; w_p <= 1'b0; m_awaddr <= 32'd0; m_wdata <= 256'd0; m_wstrb <= 32'd0;
			o_wp <= 6'd0; o_rp <= 6'd0;
			lc_all <= 32'd0; lc_cpu <= 32'd0; st_seq <= 32'd0;
			st_dirty <= 1'b0; st_out <= 1'b0; m_ovf <= 1'b0; m_err <= 1'b0;
		end else begin
			// ---- AXI handshakes (AW and W are presented together, one beat) ----
			if (aw_p && m_awready) aw_p <= 1'b0;
			if (w_p && m_wready)   w_p  <= 1'b0;
			// ---- B: retire the oldest write in flight ----
			if (b_hs) begin
				if (m_bresp != 2'b00) m_err <= 1'b1;
				if (oq_st[o_head]) st_out <= 1'b0;
				else if (oq_nall[o_head] != 8'd0) st_dirty <= 1'b1;
				o_rp <= o_rp + 1'b1;
			end
			// the landed counters: a B's writes (and a dropped line's, so the counters stay whole after an overflow)
			lc_all <= lc_all + (b_hs ? oq_nall[o_head] : 8'd0) + (drop ? o_nall : 8'd0);
			lc_cpu <= lc_cpu + (b_hs ? oq_ncpu[o_head] : 8'd0) + (drop ? o_ncpu : 8'd0);
			if (drop) m_ovf <= 1'b1;
			// ---- the head register from the RAM ----
			if (rd_pend) begin
				h <= lq; hv <= 1'b1; rd_pend <= 1'b0;
			end else if (issue_h) begin
				hv <= 1'b0;
			end
			if (rd_start) begin
				rd_pend <= 1'b1;
				lrp <= lrp + 1'b1;
			end
			if (ram_we) lwp <= lwp + 1'b1;
			lcnt <= lcnt + (ram_we ? 8'd1 : 8'd0) - (rd_start ? 8'd1 : 8'd0);
			// ---- issue: the status line, else the oldest line (the head, else the open line) ----
			if (issue_st || issue_h || issue_o) begin
				aw_p <= 1'b1; w_p <= 1'b1;
				o_wp <= o_wp + 1'b1;
				oq_st[o_tail] <= issue_st;
				if (issue_st) begin
					m_awaddr <= {m_sbase, 5'd0};
					m_wdata  <= {128'd0, st_seq, {22'd0, m_en, 1'b0, m_err, m_ovf, 6'd0}, lc_all, lc_cpu};
					m_wstrb  <= 32'h0000FFFF;
					oq_nall[o_tail] <= 8'd0; oq_ncpu[o_tail] <= 8'd0;
					st_out <= 1'b1;
					// the line carries lc_* as they are BEFORE this clock's B: a data B now leaves it dirty for the next one
					st_dirty <= b_hs && !oq_st[o_head];
					st_seq <= st_seq + 1'b1;
				end else if (issue_h) begin
					m_awaddr <= {m_mbase, h[LW-1 -: 16], 5'd0};
					m_wdata  <= h[255:0];
					m_wstrb  <= h[287:256];
					oq_nall[o_tail] <= h[LW-17 -: 8]; oq_ncpu[o_tail] <= h[LW-25 -: 8];
				end else begin
					m_awaddr <= {m_mbase, o_line, 5'd0};
					m_wdata  <= o_data;
					m_wstrb  <= o_strb;
					oq_nall[o_tail] <= o_nall; oq_ncpu[o_tail] <= o_ncpu;
				end
			end
			// ---- the incoming write: merge into the open line, or open a new one ----
			if (issue_o) o_v <= 1'b0;
			if (merge) begin
				for (k = 0; k < 32; k = k + 1)
					if (in_strb[k]) o_data[k*8 +: 8] <= in_data[k*8 +: 8];
				o_strb <= o_strb | in_strb;
				o_nall <= o_nall + 1'b1;
				o_ncpu <= o_ncpu + (in_cpu ? 8'd1 : 8'd0);
			end else if (newo) begin
				o_v <= 1'b1;
				o_line <= in_line;
				o_data <= in_data;
				o_strb <= in_strb;
				o_nall <= 8'd1;
				o_ncpu <= in_cpu ? 8'd1 : 8'd0;
			end
		end
	end

	// =====================================================================================================================
	// clk_a: the crossings in, the control page, the fence
	// =====================================================================================================================
	wire [3:0]  a_lvl;
	wire [15:0] a_cc_g;
	bm25_cm_sync #(4)  u_lvl (.clk(clk_a), .d(t_lvl), .q(a_lvl));
	bm25_cm_sync #(16) u_ccg (.clk(clk_a), .d(w_cc_g), .q(a_cc_g));
	wire [15:0] a_tg_g;
	bm25_cm_sync #(16) u_tgg (.clk(clk_a), .d(w_tgt_g), .q(a_tg_g));
	reg  [15:0] a_tg;                       // the CPU target decoded
	reg  [15:0] a_cc;                       // the Gray count decoded
	integer j;
	always @* begin
		a_cc[15] = a_cc_g[15];
		for (j = 14; j >= 0; j = j - 1) a_cc[j] = a_cc[j+1] ^ a_cc_g[j];
		a_tg[15] = a_tg_g[15];
		for (j = 14; j >= 0; j = j - 1) a_tg[j] = a_tg[j+1] ^ a_tg_g[j];
	end
	wire        a_w_ovf;
	wire [31:0] a_cpu_cc, a_all_cc;
	bm25_cm_snap #(65) u_snw (.clk_s(clk_w), .rst_s(rst_w), .d({w_ovf, w_cpu_cc, w_all_cc}),
	                          .clk_d(clk_a), .rst_d(rst_a), .q({a_w_ovf, a_cpu_cc, a_all_cc}));
	wire        a_m_ovf, a_m_err, a_m_en;
	wire [31:0] a_lc_all, a_lc_cpu;
	bm25_cm_snap #(67) u_snm (.clk_s(clk_m), .rst_s(rst_m), .d({m_en, m_ovf, m_err, lc_all, lc_cpu}),
	                          .clk_d(clk_a), .rst_d(rst_a), .q({a_m_en, a_m_ovf, a_m_err, a_lc_all, a_lc_cpu}));

	// ---- the write snoop: CTRL / SBASE ----
	reg        sw_ag, sw_wg, sw_hit;
	reg [5:0]  sw_off;
	reg [31:0] sw_d;
	// ---- the read side ----
	localparam [1:0] A_IDLE = 2'd0, A_LOCAL = 2'd1, A_DOWN = 2'd2;
	reg  [1:0]  a_st;
	reg  [31:0] a_lrd;
	reg         f_on, f_rel, f_tkv, f_to;
	reg  [3:0]  f_dly;
	reg  [15:0] f_tk, f_tkc;               // the tickets: all commits, the CPU target
	reg  [15:0] f_wait;
	wire        hit   = (s_araddr[24:12] == PAGE);
	wire        fz    = (FENCE_EN != 0) && a_on && !a_foff && !a_m_ovf && !a_w_ovf &&
	                    ((s_araddr[24] && (s_araddr[23:2] == 22'h37FC00 || s_araddr[23:2] == 22'h37FC07)) ||
	                     (s_araddr == 25'h0000040));
	wire        hold  = f_on && !f_rel;
	wire        idle  = (a_cc == a_lc_all[15:0]);
	wire [9:0]  stat  = {a_m_en, f_to, a_m_err, a_m_ovf, a_w_ovf, idle, a_lvl};
	wire        dn_hs = (a_st == A_IDLE) && s_arvalid && !hit && d_arready;

	assign d_araddr  = s_araddr;
	assign d_arsize  = s_arsize;
	assign d_arprot  = s_arprot;
	assign d_arvalid = (a_st == A_IDLE) && s_arvalid && !hit;
	assign s_arready = (a_st == A_IDLE) && (hit ? 1'b1 : d_arready);
	assign s_rvalid  = (a_st == A_LOCAL) ? 1'b1 : ((a_st == A_DOWN) && d_rvalid && !hold);
	assign s_rdata   = (a_st == A_LOCAL) ? a_lrd : d_rdata;
	assign s_rresp   = (a_st == A_LOCAL) ? 2'b00 : d_rresp;
	assign d_rready  = (a_st == A_DOWN) && s_rready && !hold;

	always @(posedge clk_a) begin
		if (rst_a) begin
			a_en <= 1'b0; a_foff <= 1'b0; a_mbase <= 11'd0; a_sbase <= 27'd0;
			sw_ag <= 1'b0; sw_wg <= 1'b0; sw_hit <= 1'b0; sw_off <= 6'd0; sw_d <= 32'd0;
			a_st <= A_IDLE; a_lrd <= 32'd0;
			f_on <= 1'b0; f_rel <= 1'b0; f_tkv <= 1'b0; f_to <= 1'b0; f_dly <= 4'd0; f_tk <= 16'd0; f_tkc <= 16'd0; f_wait <= 16'd0;
		end else begin
			// ---- the snoop ----
			if (sw_ag && sw_wg) begin
				sw_ag <= 1'b0; sw_wg <= 1'b0;
				if (sw_hit) case (sw_off)
					6'd1: begin a_en <= sw_d[0]; a_foff <= sw_d[1]; a_mbase <= sw_d[31:21]; end
					6'd2: a_sbase <= sw_d[31:5];
					default: ;
				endcase
			end
			if (w_aw_hs) begin sw_ag <= 1'b1; sw_hit <= (w_awaddr[24:12] == PAGE); sw_off <= w_awaddr[7:2]; end
			if (w_w_hs)  begin sw_wg <= 1'b1; sw_d <= w_wdata; end
			// ---- the read channel ----
			case (a_st)
			A_IDLE: begin
				if (s_arvalid && hit) begin
					a_st <= A_LOCAL;
					case (s_araddr[7:2])
						6'd0:  a_lrd <= {16'h434D, 8'h01, 8'h01};
						6'd1:  a_lrd <= {a_mbase, 19'd0, a_foff, a_en};
						6'd2:  a_lrd <= {a_sbase, 5'd0};
						6'd3:  a_lrd <= {22'd0, stat};
						6'd4:  a_lrd <= a_cpu_cc;
						6'd5:  a_lrd <= a_lc_cpu;
						6'd6:  a_lrd <= a_all_cc;
						6'd7:  a_lrd <= a_lc_all;
						default: a_lrd <= 32'd0;
					endcase
				end else if (dn_hs) begin
					a_st <= A_DOWN;
					f_on <= fz; f_rel <= !fz; f_tkv <= 1'b0; f_dly <= 4'd0; f_wait <= 16'd0;
				end
			end
			A_LOCAL: if (s_rready) a_st <= A_IDLE;
			default: begin      // A_DOWN
				if (hold && d_rvalid) begin
					f_wait <= f_wait + 1'b1;
					if (!f_tkv) begin
						if (f_dly == FDLY[3:0]) begin f_tk <= a_cc; f_tkc <= a_tg; f_tkv <= 1'b1; end
						else f_dly <= f_dly + 1'b1;
					end else if ($signed(a_lc_all[15:0] - f_tk) >= 0 && $signed(a_lc_cpu[15:0] - f_tkc) >= 0) begin
						f_rel <= 1'b1;
					end
					if (f_wait == FTMO[15:0]) begin
						f_rel <= 1'b1; f_to <= 1'b1;
					end
				end
				if (d_rvalid && d_rready) begin
					a_st <= A_IDLE;
					f_on <= 1'b0;
				end
			end
			endcase
		end
	end
endmodule

// ---- the fpga2hps write channels shared by the GPU's bridge (g_, AWID 0) and the mirror (c_, AWID 1) -------------------
// One whole write at a time: a master is granted on its AWVALID (the mirror and the GPU alternate when both wait), and
// keeps the grant until its AW has handshaken AND its W beats up to WLAST (the mirror's single beat) have. So the W
// order is the AW order by construction, whatever order the port takes AW and W in. One idle clock between writes.
// The B channel is routed by BID in the top; the read channels are the GPU's alone.
module bm25_f2h_wr_arb (
	input  wire         clk,
	input  wire         rst,
	input  wire         g_coh,              // the GPU's MEMATTR.COH: its write attributes
	input  wire [31:0]  g_awaddr,
	input  wire [7:0]   g_awlen,
	input  wire [2:0]   g_awsize,
	input  wire         g_awvalid,
	output wire         g_awready,
	input  wire [255:0] g_wdata,
	input  wire [31:0]  g_wstrb,
	input  wire         g_wlast,
	input  wire         g_wvalid,
	output wire         g_wready,
	input  wire [31:0]  c_awaddr,
	input  wire         c_awvalid,
	output wire         c_awready,
	input  wire [255:0] c_wdata,
	input  wire [31:0]  c_wstrb,
	input  wire         c_wvalid,
	output wire         c_wready,
	output wire [4:0]   awid,
	output wire [31:0]  awaddr,
	output wire [7:0]   awlen,
	output wire [2:0]   awsize,
	output wire [3:0]   awcache,
	output wire [1:0]   awdomain,
	output wire         awvalid,
	input  wire         awready,
	output wire [255:0] wdata,
	output wire [31:0]  wstrb,
	output wire         wlast,
	output wire         wvalid,
	input  wire         wready
);
	reg busy, sel, aw_done, w_done, last_c;     // sel: 1 = the mirror
	wire aw_hs = awvalid && awready;
	wire w_end = wvalid && wready && wlast;
	assign awid     = sel ? 5'd1 : 5'd0;
	assign awaddr   = sel ? c_awaddr : g_awaddr;
	assign awlen    = sel ? 8'd0 : g_awlen;
	assign awsize   = sel ? 3'd5 : g_awsize;
	assign awcache  = sel ? 4'b0010 : (g_coh ? 4'b1111 : 4'b0011);
	assign awdomain = sel ? 2'b00 : (g_coh ? 2'b10 : 2'b00);
	assign awvalid  = busy && !aw_done && (sel ? c_awvalid : g_awvalid);
	assign wdata    = sel ? c_wdata : g_wdata;
	assign wstrb    = sel ? c_wstrb : g_wstrb;
	assign wlast    = sel ? 1'b1 : g_wlast;
	assign wvalid   = busy && !w_done && (sel ? c_wvalid : g_wvalid);
	assign g_awready = busy && !sel && !aw_done && awready;
	assign g_wready  = busy && !sel && !w_done && wready;
	assign c_awready = busy && sel && !aw_done && awready;
	assign c_wready  = busy && sel && !w_done && wready;
	always @(posedge clk) begin
		if (rst) begin
			busy <= 1'b0; sel <= 1'b0; aw_done <= 1'b0; w_done <= 1'b0; last_c <= 1'b0;
		end else if (!busy) begin
			aw_done <= 1'b0; w_done <= 1'b0;
			if (c_awvalid && (!g_awvalid || !last_c)) begin
				busy <= 1'b1; sel <= 1'b1;
			end else if (g_awvalid) begin
				busy <= 1'b1; sel <= 1'b0;
			end
		end else begin
			if (aw_hs) aw_done <= 1'b1;
			if (w_end) w_done <= 1'b1;
			if ((aw_done || aw_hs) && (w_done || w_end)) begin
				busy <= 1'b0; last_c <= sel;
			end
		end
	end
endmodule
`default_nettype wire
