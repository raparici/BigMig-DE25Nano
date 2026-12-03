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

// Scan-out state readback for the firmware's display guard: which framebuffer base ascal latched
// at its last VS edge, which one it will latch next, the edge count and the phase.
//
// ascal copies o_fb_base into its read offsets only at the falling edge of its output VS, in avl_clk.
// All three parts run on avl_clk (= the h2f bridge's clock), so the readback crosses no clock:
//  1. The selected base crosses from clk_s with a req/ack toggle handshake into FBX.
//  2. ascal's o_fb_base is FBV: FBX, except inside a window around ascal's VS edge, where it is held.
//     This block sees o_vs 8-11 avl clocks AFTER ascal's own edge, never before, so the value held
//     from the window's start to that edge is what ascal copied: LAT <= FBV there.  The window opens
//     WIN clocks before the predicted edge (when two frames agree within 64 clocks), else it is the
//     whole VS pulse; a base arriving inside it waits one frame.
//  3. An AXI4-Lite read responder interposed on the seam's read channel at offset PAGE (0x400000; a
//     core without it reads ID = 0).  One read at a time: the seam is not offered an address while
//     this block owes a response, and this block takes none while the seam owes one.  Writes pass.
//
// Words (32 bits, read-only; the rest of the page reads 0):
//   +0x00 ID     {16'h5653 "VS", 8'h01 version, 8'h07 CAPS}  CAPS: [0] this readback, [1] rtg.v commits the base at the
//                LO write (a hi/lo shadow), [2] ascal's base staged in avl_clk and held around the edge (part 2)
//   +0x04 FBX    the absolute base that has reached avl_clk (rtg.v's, or Main's LFB; 0 = none)
//   +0x08 NXT    the absolute base the next edge latches (= FBX outside the window)
//   +0x0C LAT    the absolute base latched at the last edge, while ascal reads a framebuffer (o_avl_fb_rd); else 0
//   +0x10 CNT    latch edges since reset (32 bits)
//   +0x14 SINCE  avl clocks since the last edge (saturating)
//   +0x18 FRAME  avl clocks between the last two edges (0 before two)
//   +0x1C FLAGS  [0] fb_rd, [1] in the VS pulse, [2] in the window, [3] FRAME predicts, [5:4] LAT's source,
//                [7:6] NXT's, [9:8] FBX's (0 none, 1 the core's RTG, 2 Main's LFB), [23:16] arrivals (FBX updates)
//   +0x20 CLK    CLK_HZ, the clock SINCE / FRAME count
// Read FBX, then NXT, then LAT: in pipeline order no base the scaler can read is missed between reads.
`default_nettype none
module bm25_vsphase #(
	parameter [12:0] PAGE   = 13'h0400,         // the block's 4 KB page in the seam's 25-bit offset map
	parameter [31:0] CLK_HZ = 32'd100_000_000,  // clk_a
	parameter integer WIN   = 256               // the latch window before the predicted edge, clk_a clocks
)(
	// clk_s: the emu's clk_sys, golden_top's fbm_* mux
	input  wire        clk_s,
	input  wire        rst_s,           // synchronous, high
	input  wire [31:0] s_off,           // fbm_base: the offset from fb_base ascal gets
	input  wire [31:0] s_abs,           // the same base, absolute
	input  wire [1:0]  s_src,           // 0 none, 1 the core's RTG, 2 Main's LFB
	// clk_a: ascal's avl_clk = the h2f bridge's clock
	input  wire        clk_a,
	input  wire        rst_a,           // synchronous, high
	input  wire        vs_out,          // ascal's o_vs (o_clk), asynchronous here
	input  wire        fb_rd,           // ascal's o_avl_fb_rd (avl_clk): it reads a framebuffer, latched at an edge
	output wire [31:0] a_fb_base,       // -> ascal's o_fb_base
	// the seam's AXI4-Lite read channel: s_* from the bridge side, m_* to the seam slave
	input  wire [24:0] s_araddr,  input  wire [2:0] s_arsize, input  wire [2:0] s_arprot,
	input  wire        s_arvalid, output wire       s_arready,
	output wire [31:0] s_rdata,   output wire [1:0] s_rresp,  output wire       s_rvalid, input  wire s_rready,
	output wire [24:0] m_araddr,  output wire [2:0] m_arsize, output wire [2:0] m_arprot,
	output wire        m_arvalid, input  wire       m_arready,
	input  wire [31:0] m_rdata,   input  wire [1:0] m_rresp,  input  wire       m_rvalid, output wire m_rready
);
	// ---- 1. clk_s -> clk_a: the selected base, a req/ack toggle handshake --------------------------------------------
	// {src, abs, off}: loaded only while no transfer is in flight (req == the returned ack), so it is steady from the
	// edge that toggles req until clk_a has taken it.
	reg        cs_req;
	reg [65:0] cs_dat;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg [1:0]  cs_ack_s;
	reg        ca_ack;
	always @(posedge clk_s) begin
		cs_ack_s <= {cs_ack_s[0], ca_ack};
		if (rst_s) begin
			cs_req <= 1'b0;
			cs_dat <= 66'd0;
		end else if (cs_req == cs_ack_s[1] && {s_src, s_abs, s_off} != cs_dat) begin
			cs_dat <= {s_src, s_abs, s_off};
			cs_req <= ~cs_req;
		end
	end

	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg [1:0]  ca_req_s;
	reg [65:0] fbx;                     // arrived
	reg [7:0]  arr;                     // arrivals
	always @(posedge clk_a) begin
		ca_req_s <= {ca_req_s[0], cs_req};
		if (rst_a) begin
			ca_ack <= 1'b0;
			fbx    <= 66'd0;
			arr    <= 8'd0;
		end else if (ca_req_s[1] != ca_ack) begin
			fbx    <= cs_dat;           // quasi-static: held by clk_s since before the toggle (the async clock groups cut it)
			ca_ack <= ca_req_s[1];
			arr    <= arr + 8'd1;
		end
	end

	// ---- 2. the latch window and the edge ----------------------------------------------------------------------------
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg [1:0]  vs_s;
	reg        vs_q;
	reg [65:0] fbv;                     // the base the next edge latches; ascal's o_fb_base
	reg [31:0] lat_abs;
	reg [1:0]  lat_src;
	reg [31:0] cnt, since, frame, frame_p;
	wire       vs_hi   = vs_s[1];
	wire       vs_fall = vs_q & ~vs_s[1];
	wire [31:0] fdiff  = frame - frame_p;
	wire       frame_ok = (frame != 32'd0) && (frame_p != 32'd0) && ((fdiff + 32'd64) < 32'd128);   // |frame - frame_p| < 64
	wire       win     = vs_hi & (~frame_ok | ({1'b0, since} + WIN >= {1'b0, frame}));
	always @(posedge clk_a) begin
		vs_s <= {vs_s[0], vs_out};
		vs_q <= vs_s[1];
		if (rst_a) begin
			fbv     <= 66'd0;
			lat_abs <= 32'd0;
			lat_src <= 2'd0;
			cnt     <= 32'd0;
			since   <= 32'd0;
			frame   <= 32'd0;
			frame_p <= 32'd0;
		end else begin
			if (!win)
				fbv <= fbx;             // outside the window the next latch follows the arrivals
			if (vs_fall) begin          // E': ascal copied fbv at E, 8-11 clocks ago, and fbv has not moved since
				lat_abs <= fbv[63:32];
				lat_src <= fbv[65:64];
				cnt     <= cnt + 32'd1;
				frame_p <= frame;
				frame   <= since + 32'd1;
				since   <= 32'd0;
			end else if (~&since) begin
				since   <= since + 32'd1;
			end
		end
	end
	assign a_fb_base = fbv[31:0];

	// ---- 3. the readback ---------------------------------------------------------------------------------------------
	wire        hit    = (s_araddr[24:12] == PAGE);
	reg         r_pend;                 // our R beat is out
	reg         m_owed;                 // the seam owes an R beat
	reg  [31:0] r_dat;
	wire        our_ar = s_arvalid & hit & ~r_pend & ~m_owed;
	reg  [31:0] rd;
	always @* begin
		rd = 32'd0;
		if (s_araddr[11:6] == 6'd0)
			case (s_araddr[5:2])
				4'd0: rd = {16'h5653, 8'h01, 8'h07};
				4'd1: rd = fbx[63:32];
				4'd2: rd = fbv[63:32];
				4'd3: rd = fb_rd ? lat_abs : 32'd0;
				4'd4: rd = cnt;
				4'd5: rd = since;
				4'd6: rd = frame;
				4'd7: rd = {8'd0, arr, 6'd0, fbx[65:64], fbv[65:64], lat_src, frame_ok, win, vs_hi, fb_rd};
				4'd8: rd = CLK_HZ;
				default: rd = 32'd0;
			endcase
	end
	always @(posedge clk_a) begin
		if (rst_a) begin
			r_pend <= 1'b0;
			m_owed <= 1'b0;
			r_dat  <= 32'd0;
		end else begin
			m_owed <= (m_owed & ~(m_rvalid & s_rready)) | (m_arvalid & m_arready);
			if (our_ar) begin
				r_pend <= 1'b1;
				r_dat  <= rd;
			end else if (r_pend & s_rready) begin
				r_pend <= 1'b0;
			end
		end
	end
	assign m_araddr  = s_araddr;
	assign m_arsize  = s_arsize;
	assign m_arprot  = s_arprot;
	assign m_arvalid = s_arvalid & ~hit & ~r_pend;
	assign s_arready = (m_arvalid & m_arready) | our_ar;
	assign m_rready  = s_rready;
	assign s_rvalid  = m_rvalid | r_pend;
	assign s_rdata   = r_pend ? r_dat : m_rdata;
	assign s_rresp   = r_pend ? 2'b00 : m_rresp;
endmodule
`default_nettype wire
