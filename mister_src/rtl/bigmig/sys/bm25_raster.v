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

// HDMI raster for ascal: CEA 1080p50 / 1080p60 from MiSTer.ini's video_mode, or, when vsync_adjust
// asks for a matched rate, one constant raster at the fixed 148.5 MHz whose rate matches the chipset's.
//
// The DE25's pixel clock is a fixed 148.5 MHz, so a rate match is a constant (htotal, vtotal) near CEA,
// like a modeline; nothing varies per frame.  Rules:
//  1. A 'h20 burst (UIO_SET_VIDEO) is judged when it ends, never half-written.
//  2. A burst describing 1920x1080 (all porch/sync words non-zero, totals inside 12 bits) sets video_mode:
//     htotal >= 2420 (between CEA's 2200 and 2640) -> 1080p50, else 1080p60.  Other bursts (integer-scaled
//     modes, 720p, probes) never set it.
//  3. The match request: on when the first PLL word's bit 15 is set, or when a 1920x1080 burst asks for a
//     pixel clock other than 148.5 MHz (M 8 / C 3 / K 0xE8F5C28F); off otherwise.
//  4. The chipset's rate is measured here from the core's own VS: P2 = pixel clocks of two frames, stable
//     once four P2 in a row agree within STAB clocks.
//  5. Matched raster: vtotal 1125 (V1125 = 1; else 1122..1135), htotal HMIN..HMAX minimising
//     |2 x htotal x vtotal - P2|.  Searched again only when P2 moves by more than 1/4096.
//  6. Applied at the start of an active line (APPLY clocks after the second DE rise after ascal's VS),
//     so every line is wholly one mode; with no raster for ~28 ms it is applied at once.
//  7. Power-up: 1080p60 until a burst says otherwise.
// The burst is parsed here from the UIO bus because this block needs its end and the PLL words.
//
// RULE 8 -- VRR / LOW LATENCY.
// Upstream's 'h20 word 0 bit 14 (`vrr_mode`, sys_top.v:423) asks for a variable refresh. Upstream hands it to ascal's
// own VRR (.vrr/.vrrmax, ascal.vhd OSWEEP: the front porch is cut short at the INPUT's VS, triple-buffered: about one
// input frame of lag) and moves the HDMI PLL for the rate range. Here the pixel clock is fixed and the goal is the
// DE10's vsync_adjust=2 lag, so the DE25 delta does the same thing -- a front porch stretched until the input asks for
// the next frame -- from OUTSIDE ascal (whose VRR port stays 0), at a phase chosen for a SINGLE buffer:
//  a. the base raster is CEA's: 1080p50 (2640 x 1125) when the chipset's measured rate is below 55 Hz, else 1080p60
//     (2200 x 1125); before a stable rate, video_mode's choice (rule 2). vtotal starts every frame at VMAX = 1125 +
//     VEXT (the slowest frame) and is cut when the trigger comes: the frame then ends 43 lines after the line the
//     trigger found (VS 2 lines later, VS 5 + VBP 36), never below 1123 (VFP 2; CEA has 4). ascal reads vtotal / vsstart /
//     vsend only in its sweep (vcpt_pre3 wrap, vsv): a cut while the sweep is in the front porch is a normal frame of
//     that length. A PAL Amiga (49.92 Hz) gives 1126 / 1127-line frames on the 1080p50 base, NTSC (59.41) ~1136 on
//     1080p60: CEA timing with 1-12 extra VFP lines, what a FreeSync sink expects (FreeSync stretches the VFP).
//  b. the trigger's phase: the output must never read a source line before the input wrote it, and should read it as
//     soon as possible after. From the last frames (clk_p clocks): S_in/E_in = the core VS -> its first / last DE,
//     S_out/E_out = ascal's VS -> the first / last pixel of the output IMAGE (o_de & ~o_brd: the AR window, the RTG,
//     Main's console alike). The output VS goes at W = max(S_in + MT - S_out, E_in + MB - E_out) after the core's VS
//     (upstream pll_hdmi_adj's rule: align the image starts when the output image is the longer, the ends when it is the
//     shorter, plus a margin of ~4 input lines for ascal's read-ahead and the polyphase taps), the trigger J = 2.5
//     lines before it, modulo the input period.
//  c. `lowlat` (-> ascal mode[3] = 0, single buffer: upstream's lowlat) once three frames in a row ended on a trigger
//     inside the stretch; any other frame drops it again (triple buffering is then the safe fallback).
//  d. vrr off: rules 1-7 exactly as before. The 'h20 word 0 bit 14 is taken from any complete burst.
//
// RULE 9 -- GENLOCK (Line Fit). The 4th Zero Lag
// value (Off / VRR / Frame Lock / Genlock), for displays that refuse a vblank varying per frame (rule 8). Requested by
// the 'h20 word 0 bit 13 (unused in upstream's {HDMI_PR, vrr_mode, 2'b00, WIDTH}); bit 14 (rule 8) wins if both are set.
// No SPD (Main's business). Main sees the capability in the 'h20 command answer, bit 2 (golden_top).
//  a. the raster is rule 5's matched one (forced on, as if a match were requested): vtotal 1125 (V1125) and htotal h on
//     EVERY active line, constant. Only the 45 vblank lines (sweep lines 1080..1124) change length.
//  b. static fit: the search's remainder r = P2/2 - 1125 h (|r| <= 562 px: the nearest h) is spread over the vblank
//     lines, q px on each and one more on the first s (d = 45 q + s); under Genlock the search re-runs when P2 moves by
//     1/131072 (~22 px a frame) instead of 1/4096, so r follows the crystals' drift.
//  c. genlock: at rule 8's trigger (the same W, J and trigger), the phase error e = J - (ascal's next VS - now), in 64-clock
//     ticks; the next frame's vblank gets d = r + clamp(e, -45, 45) px: +-1 px on up to 45 vblank lines. -LFJ <= e <=
//     LFE: a locked frame (rule 8 c's lowlat after three); the early side is tight because rule 8's target leaves ~90
//     ticks before the single buffer tears (it tears from 92 ticks early; an interlaced input's fields alternate
//     e by +-38), so the target is LFB = 24 ticks (10 us) later than rule 8's and a locked frame is at most 64 ticks
//     early. |e| > LFJ:
//     ACQUIRE -- the frames run rule 8's stretch (VMAX, cut at
//     the trigger) until one cut lands, then vtotal is 1125 again: the only frames whose vtotal differs (at the start and
//     after a chipset stop). The +-1 px alone would need up to 11 minutes to pull half a frame.
//  d. no stable rate, or a rate the matched raster clamps (htotal < HMIN: input above ~60 Hz): no genlock (the constant
//     matched / CEA raster, lowlat 0). The bit clear: rules 1-8 bit-identical (ln = cur_h, the search's old threshold).
`default_nettype none
module bm25_raster #(
	parameter integer APPLY = 64,                   // clk_p clocks after the second DE rise that follows ascal's VS rise
	parameter integer STAB  = 32,                   // P2 agreement for a stable rate, clk_p clocks
	parameter [11:0]  HMIN  = 12'd2200,             // a matched htotal is never below CEA 1080p60's 2200 (H <= 67.5 kHz) ...
	parameter [11:0]  HMAX  = 12'd2900,             // ... up to a 47 Hz frame
	parameter integer V1125 = 1,                    // 1 = the matched raster keeps vtotal 1125 (htotal-only trim)
	parameter [11:0]  VEXT  = 12'd46,               // rule 8: the longest stretch, lines (1171: 48.04 Hz on 1080p50, 57.6 on p60)
	parameter [17:0]  VMT   = 18'd625,              // rule 8 b: the margins, 64-clock ticks (40000 clk_p = 269 us = 4.2 PAL lines)
	parameter [17:0]  VMB   = 18'd625,
	parameter integer LINEFIT = 1,                  // rule 9 (Genlock) built in (it needs V1125: 45 vblank lines)
	parameter [17:0]  LFJ   = 18'd192,              // rule 9 c: |phase error| above this (ticks, ~4.7 p50 lines) -> acquire
	parameter [17:0]  LFB   = 18'd24,               // rule 9 c: the target, this much LATER than rule 8's (ticks, 10 us)
	parameter [17:0]  LFE   = 18'd88                // rule 9 c: a locked frame: e <= this (LFE - LFB = 64 ticks, 27.6 us, early)
)(
	input  wire        clk_s,                       // clk_sys: the UIO bus
	input  wire        rst_s,                       // synchronous, high
	input  wire        io_uio,
	input  wire        io_strobe,
	input  wire [15:0] io_din,
	input  wire        clk_p,                       // vpg_pclk = ascal's o_clk
	input  wire        rst_p,                       // synchronous, high
	input  wire        vs_out,                      // ascal's o_vs (clk_p)
	input  wire        de_out,                      // ascal's o_de (clk_p)
	input  wire        vin,                         // the core's own VS (the native video), asynchronous here
	input  wire        din,                         // rule 8: the core's own DE, asynchronous here
	input  wire        brd_out,                     // rule 8: ascal's o_brd (clk_p): outside the image window
	output reg  [11:0] htotal,                      // -> ascal (clk_p)
	output reg  [11:0] hsstart,
	output reg  [11:0] hsend,
	output reg  [11:0] vtotal,
	output reg  [11:0] vsstart,
	output reg  [11:0] vsend,
	output reg         lowlat                       // rule 8 c: -> ascal mode[3] = ~lowlat (clk_p)
);
	// ---- clk_s: the 'h20 burst, judged at its end (rules 1-3) -------------------------------------------------------
	reg        p_has, p_20;                         // a command byte taken / it is 'h20
	reg  [7:0] p_cnt;                               // its words so far (saturating)
	reg [11:0] w_wid, w_hfp, w_hs, w_hbp, w_hei, w_vfp, w_vs, w_vbp;
	reg        p_flag;                              // the first PLL word's bit 15
	reg        p_std;                               // the PLL words seen are 148.5 MHz's
	reg        sel50, mreq;
	reg        w_vrr, vrrreq;                       // rule 8: word 0 bit 14 of the burst being read / of the last complete one
	reg        w_lf, lfreq;                         // rule 9: word 0 bit 13, the same way
	wire [12:0] hsum = {1'b0, w_wid} + w_hfp + w_hbp + w_hs;
	wire [12:0] vsum = {1'b0, w_hei} + w_vfp + w_vbp + w_vs;
	wire        ok   = (w_wid == 12'd1920) && (w_hei == 12'd1080) && (w_hfp != 12'd0) && (w_hs != 12'd0) &&
	                   (w_hbp != 12'd0) && (w_vfp != 12'd0) && (w_vs != 12'd0) && (w_vbp != 12'd0) &&
	                   !hsum[12] && !vsum[12];
	always @(posedge clk_s) begin
		if (rst_s) begin
			p_has  <= 1'b0;
			p_20   <= 1'b0;
			p_cnt  <= 8'd0;
			w_wid  <= 12'd0; w_hfp <= 12'd0; w_hs <= 12'd0; w_hbp <= 12'd0;
			w_hei  <= 12'd0; w_vfp <= 12'd0; w_vs <= 12'd0; w_vbp <= 12'd0;
			p_flag <= 1'b0;
			p_std  <= 1'b1;
			sel50  <= 1'b0;                         // rule 7: 1080p60 until a burst says otherwise
			mreq   <= 1'b0;
			w_vrr  <= 1'b0;
			vrrreq <= 1'b0;                         // rule 8: no VRR until a burst asks for it
			w_lf   <= 1'b0;
			lfreq  <= 1'b0;
		end else if (~io_uio) begin
			if (p_has & p_20) begin                 // a 'h20 burst just ended
				if (p_cnt >= 8'd8 && ok) begin      // rule 2
					sel50  <= (hsum[11:0] >= 12'd2420);
				end else begin
				end
				if (p_cnt >= 8'd9)                  // rule 3: it carried the first PLL word
					mreq <= p_flag | (ok & (p_cnt >= 8'd26) & ~p_std);
				if (p_cnt >= 8'd8) begin            // rule 8 d: a complete set of timing words
					vrrreq <= w_vrr;
					lfreq  <= w_lf;                 // rule 9
				end
			end
			p_has <= 1'b0;
			p_20  <= 1'b0;
		end else if (io_strobe) begin
			if (!p_has) begin
				p_has  <= 1'b1;
				p_20   <= (io_din[7:0] == 8'h20);
				p_cnt  <= 8'd0;
				p_flag <= 1'b0;
				p_std  <= 1'b1;
			end else begin
				if (~&p_cnt)
					p_cnt <= p_cnt + 8'd1;
				if (p_20)
					case (p_cnt)                    // golden_top's vm_* decode: the same words, the same bits
						8'd0: begin w_wid <= io_din[11:0]; w_vrr <= io_din[14]; w_lf <= io_din[13]; end   // upstream {HDMI_PR, vrr_mode, WIDTH}; 13: rule 9
						8'd1: w_hfp <= io_din[11:0];
						8'd2: w_hs  <= io_din[11:0];
						8'd3: w_hbp <= io_din[11:0];
						8'd4: w_hei <= io_din[11:0];
						8'd5: w_vfp <= io_din[11:0];
						8'd6: w_vs  <= io_din[11:0];
						8'd7: w_vbp <= io_din[11:0];
						// Main's PLL items (video.cpp setPLL): 9 (word 8, | 0x4000, | 0x8000 = the match flag), 10 = M
						// (words 9-10), 14 = C (15-16), 20 = K (24-25); 148.5 MHz = M 0x0404, C 0x20201, K 0xE8F5C28F
						8'd8:  p_flag <= io_din[15];
						8'd9:  if (io_din != 16'h0404) p_std <= 1'b0;
						8'd15: if (io_din != 16'h0201) p_std <= 1'b0;
						8'd16: if (io_din != 16'h0002) p_std <= 1'b0;
						8'd24: if (io_din != 16'hC28F) p_std <= 1'b0;
						8'd25: if (io_din != 16'hE8F5) p_std <= 1'b0;
						default: ;
					endcase
			end
		end
	end

	// ---- clk_p: the chipset's frame (rule 4) ------------------------------------------------------------------------
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg  [1:0] sel_p, mreq_p;                       // quasi-static: they change once a burst
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg  [1:0] vin_s;
	reg        vin_q;
	reg [23:0] fcnt, per1, p2, p2a, p2b;            // clk_p clocks: this frame so far, the last one, the last pairs
	reg  [2:0] nfr;                                 // pairs measured since the rate last broke (saturating)
	wire       vin_rise = vin_s[1] & ~vin_q;
	wire [24:0] p2_new  = {1'b0, fcnt} + {1'b0, per1};
	wire [23:0] d_ab    = (p2  > p2a) ? p2  - p2a : p2a - p2;
	wire [23:0] d_bc    = (p2a > p2b) ? p2a - p2b : p2b - p2a;
	wire       stable   = (nfr >= 3'd4) && (d_ab <= STAB) && (d_bc <= STAB);
	// rule 8 b: the input image in this frame -- clk_p clocks from the core's VS rise to its first and last DE
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg  [1:0] din_s;
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg  [1:0] vrr_s;                               // quasi-static, like sel_p
	(* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
	reg  [1:0] lf_s;                                // rule 9, the same
	localparam LF_OK = (LINEFIT != 0) && (V1125 != 0);
	wire       lf_p  = LF_OK && lf_s[1] && !vrr_s[1];   // rule 9 requested (rule 8 wins)
	reg        si_got;
	reg [15:0] si_cur, ei_cur;                     // rule 8 b: 64-clock ticks (fcnt[21:6]: a frame < 4.19 M clocks); they
	                                                // hold the finished frame's values well past the W pipeline (the next DE)
	always @(posedge clk_p) begin
		sel_p  <= {sel_p[0], sel50};
		mreq_p <= {mreq_p[0], mreq};
		vrr_s  <= {vrr_s[0], vrrreq};
		lf_s   <= {lf_s[0], lfreq};
		vin_s  <= {vin_s[0], vin};
		vin_q  <= vin_s[1];
		din_s  <= {din_s[0], din};
		if (rst_p) begin
			fcnt <= 24'd0; per1 <= 24'd0; p2 <= 24'd0; p2a <= 24'd0; p2b <= 24'd0; nfr <= 3'd0;
			si_got <= 1'b0; si_cur <= 16'd0; ei_cur <= 16'd0;
		end else if (vin_rise) begin
			per1 <= fcnt;
			fcnt <= 24'd1;
			p2   <= p2_new[24] ? 24'hFFFFFF : p2_new[23:0];
			p2a  <= p2;
			p2b  <= p2a;
			if (~&nfr)
				nfr <= nfr + 3'd1;
			si_got <= 1'b0;
		end else begin
			if (~&fcnt)
				fcnt <= fcnt + 24'd1;
			else
				nfr  <= 3'd0;                       // no chipset VS for ~113 ms: no rate
			if (din_s[1]) begin
				ei_cur <= fcnt[21:6];
				if (!si_got) begin
					si_cur <= fcnt[21:6];
					si_got <= 1'b1;
				end
			end
		end
	end

	// ---- clk_p: the matched raster's search (rule 5) ----------------------------------------------------------------
	// For each vtotal of the list (1125 first, then outward): h = P2 / (2 vtotal) by a restoring division, 24 steps, the
	// remainder giving the error of h and of h + 1 without a multiplier; the least error wins, an earlier vtotal on a tie.
	function [11:0] vlist(input [3:0] i);
		case (i)
			4'd0: vlist = 12'd1125;  4'd1: vlist = 12'd1124;  4'd2:  vlist = 12'd1126;  4'd3:  vlist = 12'd1123;
			4'd4: vlist = 12'd1127;  4'd5: vlist = 12'd1122;  4'd6:  vlist = 12'd1128;  4'd7:  vlist = 12'd1129;
			4'd8: vlist = 12'd1130;  4'd9: vlist = 12'd1131;  4'd10: vlist = 12'd1132;  4'd11: vlist = 12'd1133;
			4'd12: vlist = 12'd1134; default: vlist = 12'd1135;
		endcase
	endfunction
	localparam [3:0] NV = (V1125 != 0) ? 4'd0 : 4'd13;  // the last index (0 = 1125 only)
// Pipelined for 148.5 MHz: the dividend shifts out MSB first and the quotient shifts in; each vtotal's
// result is weighed over three registered phases.  It runs once per match request or rate change.
	localparam [2:0] PH_DIV = 3'd0, PH_ERR = 3'd1, PH_PICK = 3'd2, PH_BEST = 3'd3, PH_END = 3'd4;
	reg        s_run, m_done, m_ok;
	reg  [2:0] s_ph;
	reg  [3:0] s_vi;
	reg  [4:0] s_k;                                 // division steps left - 1
	reg [23:0] s_p2, s_sh, s_q, m_p2;               // P2 searched; the dividend, shifting; the quotient, shifting in
	reg [12:0] s_rem;
	reg [12:0] v_elo, v_ehi;                        // PH_ERR: the errors of h = q and of h = q + 1
	reg [23:0] v_q;
	reg [23:0] c_h;                                 // PH_PICK: the better of the two
	reg [12:0] c_e;
	reg        c_lo, b_lo, m_lo;                    // rule 9 b: the winner is h = q (P2 >= 2 h v: r >= 0)
	reg [11:0] m_e;                                 // rule 9 b: the winner's |2 h v - P2| / 2 = |r|, px a frame
	reg [11:0] b_h, b_v, m_h, m_v;
	reg [12:0] b_e;
	reg        b_ok;
	wire [12:0] s_d    = {vlist(s_vi), 1'b0};          // 2 x vtotal
	wire [13:0] s_rn   = {s_rem, s_sh[23]};
	wire        s_ge   = s_rn >= {1'b0, s_d};
	wire [12:0] s_r1   = s_ge ? s_rn[12:0] - s_d : s_rn[12:0];   // the remainder after this bit
	wire [23:0] d_m    = (p2 > m_p2) ? p2 - m_p2 : m_p2 - p2;
	wire        mq     = mreq_p[1] | lf_p;          // rule 9 a: Genlock forces the match on
	wire [23:0] d_thr  = lf_p ? {17'd0, m_p2[23:17]} : {12'd0, m_p2[23:12]};   // rule 9 b: re-search at ~22 px a frame
	wire        s_go   = mq && stable && !s_run && (!m_done || d_m > d_thr);
	always @(posedge clk_p) begin
		if (rst_p || !mq) begin
			s_run  <= 1'b0;
			m_done <= 1'b0;                         // a new request searches afresh
			m_ok   <= 1'b0;
			s_ph   <= PH_DIV; s_vi <= 4'd0; s_k <= 5'd23; s_p2 <= 24'd0; s_sh <= 24'd0; s_q <= 24'd0; s_rem <= 13'd0;
			v_elo <= 13'd0; v_ehi <= 13'd0; v_q <= 24'd0; c_h <= 24'd0; c_e <= 13'd0;
			b_h <= 12'd0; b_v <= 12'd0; b_e <= 13'h1FFF; b_ok <= 1'b0;
			m_h <= 12'd2640; m_v <= 12'd1125; m_p2 <= 24'd0;
			c_lo <= 1'b0; b_lo <= 1'b0; m_lo <= 1'b0; m_e <= 12'hFFF;
		end else if (s_go) begin
			s_run <= 1'b1;
			s_p2  <= p2;
			s_sh  <= p2;
			s_ph  <= PH_DIV; s_vi <= 4'd0; s_k <= 5'd23; s_q <= 24'd0; s_rem <= 13'd0;
			b_e   <= 13'h1FFF; b_ok <= 1'b0;
		end else if (s_run) begin
			case (s_ph)
				PH_DIV: begin                       // one quotient bit a clock, 24 of them
					s_rem <= s_r1;
					s_q   <= {s_q[22:0], s_ge};
					s_sh  <= {s_sh[22:0], 1'b0};
					if (s_k == 5'd0) s_ph <= PH_ERR; else s_k <= s_k - 5'd1;
				end
				PH_ERR: begin                       // h = q leaves the remainder, h = q + 1 the divisor minus it
					v_elo <= s_rem;
					v_ehi <= s_d - s_rem;
					v_q   <= s_q;
					s_ph  <= PH_PICK;
				end
				PH_PICK: begin
					if (v_ehi < v_elo) begin c_h <= v_q + 24'd1; c_e <= v_ehi; c_lo <= 1'b0; end
					else               begin c_h <= v_q;         c_e <= v_elo; c_lo <= 1'b1; end
					// A rate that needs htotal < HMIN gets htotal = HMIN at the worst error, so any in-range candidate wins.
					if ((v_ehi < v_elo ? v_q + 24'd1 : v_q) < {12'd0, HMIN}) begin c_h <= {12'd0, HMIN}; c_e <= 13'h1FFE; end
					s_ph <= PH_BEST;
				end
				PH_BEST: begin                      // the least error wins; an earlier vtotal (nearer 1125) on a tie
					if ((c_h >= {12'd0, HMIN}) && (c_h <= {12'd0, HMAX}) && (c_e < b_e)) begin
						b_h  <= c_h[11:0];
						b_v  <= vlist(s_vi);
						b_e  <= c_e;
						b_lo <= c_lo;
						b_ok <= 1'b1;
					end
					s_rem <= 13'd0; s_q <= 24'd0; s_k <= 5'd23; s_sh <= s_p2;
					if (s_vi == NV) s_ph <= PH_END;
					else begin s_vi <= s_vi + 4'd1; s_ph <= PH_DIV; end
				end
				default: begin                      // PH_END: the winner, or no match (a rate outside)
					s_run  <= 1'b0;
					m_done <= 1'b1;
					m_p2   <= s_p2;
					m_ok   <= b_ok;
					if (b_ok) begin
						m_h <= b_h;
						m_v <= b_v;
						m_e <= b_e[12:1];
						m_lo <= b_lo;
					end
					s_ph <= PH_DIV;
				end
			endcase
		end
	end

	// ---- clk_p: the raster in force, switched at the start of an active line (rules 6, 7) -------------------------
	// rule 8 a: with vrr requested, the CEA base by the chipset's rate (P2 > 5.4 M clocks = a frame below 55 Hz) and
	// every frame starting at the longest vtotal (the trigger cuts it, below)
	localparam [11:0] VMAX = 12'd1125 + VEXT;
	// the shortest frame: VS 2 lines after the porch's first line = 1123 (VFP 2, CEA's is 4): an input up to 0.18 % faster
	// than the base (an interlaced Amiga's 312/313-line fields average exactly 50.000 Hz, with no margin at 1125)
	localparam [11:0] VMIN = 12'd1123;
	wire        vrr_p  = vrr_s[1];
	reg         b50_r, b50_ok;                      // the base by the last stable rate (kept while the chipset stops)
	always @(posedge clk_p) begin
		if (rst_p) begin
			b50_r  <= 1'b0;
			b50_ok <= 1'b0;
		end else if (stable) begin
			b50_r  <= (p2 > 24'd5400000);
			b50_ok <= 1'b1;
		end
	end
	wire        base50 = b50_ok ? b50_r : sel_p[1];
	wire        use_m = mq & m_done & m_ok;
	// rule 9: Genlock on (a valid remainder: not an HMIN-clamped match), acquiring (rule 8's stretch) or locked (lfx)
	reg         acq;
	wire        lf_on = lf_p & use_m & (m_e[11:10] == 2'b00);   // HMIN's clamp leaves 0x1FFE
	wire        lfa   = lf_on & acq;
	wire        lfx   = lf_on & ~acq;
	wire [11:0] tgt_h = vrr_p ? (base50 ? 12'd2640 : 12'd2200) : use_m ? m_h : (sel_p[1] ? 12'd2640 : 12'd2200);
	wire [11:0] tgt_v = vrr_p ? VMAX : use_m ? (lfa ? VMAX : m_v) : 12'd1125;
	reg         vs_d, de_d;
	reg  [1:0]  dcnt;                               // DE rises since ascal's VS rose (saturating)
	reg  [6:0]  dly;                                // clk_p clocks since the second one (saturating)
	reg [21:0]  since;                              // clk_p clocks since ascal's VS rose (saturating, ~28 ms)
	reg [11:0]  cur_h, cur_v;
	// rule 8: where ascal's sweep is (o_vcpt, ~14 clk_p late): lines counted from ascal's own DE, then from a line
	// counter that keeps running through the blanking; the trigger, its pending flag, the lock
	reg [11:0]  hc;                                 // clk_p clocks into the line (re-aligned at every DE rise)
	reg [11:0]  vl;                                 // DE rises since ascal's VS rose (saturating)
	reg [11:0]  yl;                                 // the line ascal's sweep is on (o_vcpt)
	reg         trig;                               // one clk_p: the trigger (the W block below)
	reg         t_pend, jumped, jearly;
	reg  [1:0]  good;                               // frames in a row that ended on a trigger inside the stretch
	// rule 9: the frame's q / s, the line's length, the last
	// output frame (ticks)
	reg  [4:0]  lq;
	reg  [5:0]  ls;
	reg [11:0]  ln;                                 // the length of the line being swept (cur_h unless a Genlock vblank line)
	reg [15:0]  po;
	reg         pov;                                // po is a whole m_v-line frame's
	reg         lf_hit, lf_big;                     // one clk_p each, from the rule 9 block below
	reg [11:0]  nz_s;                               // rule 9: d, being normalised to 45 q + s (signed)
	reg  [4:0]  nz_q;
	wire        nz_ok   = !nz_s[11] && (nz_s < 12'd45);
	wire  [5:0] vbk     = yl[5:0] - 6'd56;           // rule 9: the vblank line's index (yl - 1080, 6 bits)
	wire        lxg     = lfx && (yl >= 12'd1080);   // rule 9: a vblank line under Genlock gets q, + 1 on the first s
	wire  [4:0] lxq     = lxg ? lq : 5'd0;
	wire        lxc     = lxg && (vbk < ls);
	wire        de_rise = de_out & ~de_d;
	wire        vs_rise = vs_out & ~vs_d;
	wire        in_fp   = (vl >= 12'd1080) && (yl >= 12'd1080) && !de_out;   // ascal's sweep in the front porch
	wire [12:0] y43     = {1'b0, yl} + 13'd43;     // the frame's length if cut now: VS 2 lines on, then VS 5 + VBP 36
	always @(posedge clk_p) begin
		vs_d <= vs_out;
		de_d <= de_out;
		if (rst_p) begin
			since <= 22'd0; dcnt <= 2'd0; dly <= 7'd0;
			cur_h <= 12'd2200; cur_v <= 12'd1125;
			htotal  <= 12'd2200;  hsstart <= 12'd2008;  hsend <= 12'd2052;    // 1920 + 88 / + 44 / + 148
			vtotal  <= 12'd1125;  vsstart <= 12'd1084;  vsend <= 12'd1089;    // 1080 + 4 / + 5 / + 36
			hc <= 12'd0; vl <= 12'd0; yl <= 12'd0;
			t_pend <= 1'b0; jumped <= 1'b0; jearly <= 1'b0; good <= 2'd0; lowlat <= 1'b0;
			acq <= 1'b0; ln <= 12'd2200; lq <= 5'd0; ls <= 6'd0; po <= 16'd0; pov <= 1'b0;
		end else begin
			if (vs_out & ~vs_d) begin
				since <= 22'd0; dcnt <= 2'd0; dly <= 7'd0;
			end else begin
				if (~&since)
					since <= since + 22'd1;
				if (de_out & ~de_d & ~&dcnt)
					dcnt <= dcnt + 2'd1;
				if (dcnt == 2'd2 && ~&dly)
					dly <= dly + 7'd1;
			end
			// rule 8: the sweep's line
			if (de_rise) begin
				hc <= 12'd0;
				yl <= vl;                               // the k-th DE of the frame is line k - 1
				if (~&vl) vl <= vl + 12'd1;
			end else begin
				if (hc >= ln - 12'd1) begin
					hc <= 12'd0;
					if (~&yl) yl <= yl + 12'd1;
				end else
					hc <= hc + 12'd1;
			end
			if (vs_rise) begin
				vl <= 12'd0;
				// rule 8 c: the lock, judged once a frame
				if (jumped && !jearly) begin
					if (~&good) good <= good + 2'd1;
				end else
					good <= 2'd0;
				lowlat <= (vrr_p | lf_on) && (good == 2'd3) && jumped && !jearly;
				po     <= since[21:6];                  // rule 9: the frame that ends here
				pov    <= (cur_v == m_v);
				jumped <= 1'b0;
				jearly <= 1'b0;
				t_pend <= 1'b0;                         // a trigger that came too late for this frame is dropped
			end
			if (trig) begin
				t_pend <= 1'b1;
				if (!lfx && !in_fp && (vl < 12'd1076 || yl < 12'd1076))
					jearly <= 1'b1;                     // more than 4 lines before the porch: late, not a locked frame
			end
			// rule 8 a: the cut -- the first clock the sweep is in the front porch with a trigger pending. A trigger that
			// finds the sweep in the picture, more than 8 lines from its end, came LATE: cutting at the shortest frame
			// would gain only VMIN lines - the input period a frame (32 us at PAL on 1080p50: minutes to lock), so it is
			// dropped and this frame runs to VMAX, which moves the next trigger 46 lines (more than its own drift) towards
			// the stretch: locked within P_in / (VMAX - P_in) frames (26 at PAL, ~0.5 s). In the last 8 lines (jitter, an
			// interlaced field one line short): cut at the porch's start, VMIN = 1123 (VFP 2), never below.
			if ((vrr_p | lfa) && t_pend && !jumped && !vs_rise) begin
				if (in_fp) begin
					t_pend <= 1'b0;
					if (y43 <= {1'b0, VMAX}) begin
						jumped <= 1'b1;
						cur_v  <= (y43 < {1'b0, VMIN}) ? VMIN : y43[11:0];
						acq    <= 1'b0;                 // rule 9 c: the cut landed: m_v lines again from the next frame
					end
				end else if (vl < 12'd1072 || yl < 12'd1072)
					t_pend <= 1'b0;                     // in the picture (or its back porch): wait for the next one
			end
			// rule 9 c: a locked Genlock frame = a trigger with a small phase error; a large one acquires
			if (lf_hit) jumped <= 1'b1;
			if (lf_big) acq <= 1'b1;
			if (!lf_on) acq <= 1'b0;
			if (!(vrr_p | lf_on))
				lowlat <= 1'b0;
			// rule 9: each line's length, precomputed early in the line (ascal's sweep, ~14 clocks ahead, is far from
			// hsstart): the register holds the whole length (one adder, written once a line). The apply below writes the
			// new cur_h too (it lands on line 1, an active line: no extra).
			if (hc == 12'd32)
				ln <= cur_h + {{7{lxq[4]}}, lxq} + {11'd0, lxc};
			if ((dcnt == 2'd2 && dly == APPLY) || &since) begin
				cur_h <= tgt_h;
				ln    <= tgt_h;
				cur_v <= tgt_v;
				if (nz_ok) begin                        // rule 9 b/c: this frame's vblank pattern
					lq <= nz_q;
					ls <= nz_s[5:0];
				end
			end
			htotal  <= ln;
			hsstart <= ln - 12'd192;                    // HS 44 + HBP 148 before the end of the line
			hsend   <= ln - 12'd148;
			vtotal  <= cur_v;
			vsstart <= cur_v - 12'd41;                  // VS 5 + VBP 36 before the end of the frame
			vsend   <= cur_v - 12'd36;
		end
	end

	// ---- clk_p: rule 8 b, the output image in its frame and the trigger's phase ------------------------------------
	// Everything here counts 64-clock ticks (0.43 us, 1/41 of a 1080p50 line): 16-bit times, 18-bit sums (wider sums
	// do not fit the device).
	reg         so_got;
	reg [21:0]  ocnt;                               // clk_p clocks from ascal's VS rise (saturating)
	reg [15:0]  so_cur, eo_cur, s_out, e_out;       // ticks from ascal's VS rise
	reg  [2:0]  w_st;                               // the W pipeline's stage after a core VS (0 = idle)
	reg         armed;
	reg [17:0]  wa, wb;                             // two's complement, ticks (wa also carries stages 2 and 3)
	reg [15:0]  wt;                                 // the trigger: this many ticks after the core's VS rise
	wire        img_out = de_out & ~brd_out;
	wire [17:0] jj      = base50 ? 18'd103 : 18'd86;   // J = 2.5 lines (2640 / 2200 clocks): a cut's VS comes 1.9-2.9 later
	wire [17:0] per_s   = {2'b00, per1[21:6]};
	always @(posedge clk_p) begin
		trig <= 1'b0;
		if (rst_p) begin
			so_got <= 1'b0; ocnt <= 22'd0; so_cur <= 16'd0; eo_cur <= 16'd0; s_out <= 16'd0; e_out <= 16'd0;
			w_st <= 3'd0; armed <= 1'b0; wa <= 18'd0; wb <= 18'd0; wt <= 16'd0;
		end else begin
			if (vs_rise) begin
				ocnt   <= 22'd1;
				s_out  <= so_cur;
				e_out  <= eo_cur;
				so_got <= 1'b0;
			end else begin
				if (~&ocnt)
					ocnt <= ocnt + 22'd1;
				if (img_out) begin
					eo_cur <= ocnt[21:6];
					if (!so_got) begin
						so_cur <= ocnt[21:6];
						so_got <= 1'b1;
					end
				end
			end
			// W, from the frame just measured (si_cur / ei_cur; per1 latches on the vin_rise), in four clocks
			case (w_st)
				3'd1: begin
					wa   <= {2'b00, si_cur} + VMT - {2'b00, s_out};
					wb   <= {2'b00, ei_cur} + VMB - {2'b00, e_out};
					w_st <= 3'd2;
				end
				3'd2: begin
					wa   <= (($signed(wa) > $signed(wb)) ? wa : wb) - jj;
					w_st <= 3'd3;
				end
				3'd3: begin                             // modulo the input period
					if (wa[17])               wa <= wa + per_s;
					else if (wa >= per_s)     wa <= wa - per_s;
					w_st <= 3'd4;
				end
				3'd4: begin                             // a trigger within 4 ticks of the next VS fires at once instead
					wt    <= (wa[17] || (wa + 18'd4 >= per_s)) ? 16'd0 : wa[15:0];
					armed <= vrr_p | lf_on;
					w_st  <= 3'd0;
				end
				default: ;
			endcase
			if (vin_rise) begin
				w_st  <= 3'd1;
				armed <= 1'b0;
			end else if (armed && fcnt[21:6] >= wt) begin
				trig  <= 1'b1;
				armed <= 1'b0;
			end
		end
	end
	// ---- clk_p: rule 9 c, the Genlock phase error and the next frame's vblank pattern ------------------------------
	reg  [1:0]  lf_st;
	// e is kept in 12 bits, saturated at +-2047 ticks: its range is +-half an output frame (up to ~24,200 ticks at
	// 1171 lines of 2640), but every use below
	// only asks |e| > LFJ (192), e <= LFE (88) and clamp(e, -45, 45), all decided the same on the saturated value. A
	// truncated one would not do: an aliased large e can look small and lock at the wrong phase.
	reg [11:0]  lf_e;                               // two's complement, ticks: J - (ascal's next VS - the trigger)
	reg  [6:0]  lf_n;                               // clamp(e, -45, 45)
	reg         lf_b, lf_k;                         // acquire / a locked frame (not too early)
	wire [17:0] lf_a  = {2'b00, since[21:6]} + jj + LFB;   // e = J + LFB - (ascal's next VS - now)
	wire [17:0] lf_w  = (lf_a < {3'b000, po[15:1]}) ? lf_a : lf_a - {2'b00, po};   // e, full width
	wire        lf_ov = (lf_w[17:11] != 7'h00) && (lf_w[17:11] != 7'h7F);        // |e| > 2047
	wire [11:0] lf_d0 = m_lo ? {1'b0, m_e[10:0]} : 12'd0 - {1'b0, m_e[10:0]};   // r, px a frame
	always @(posedge clk_p) begin
		lf_hit <= 1'b0;
		lf_big <= 1'b0;
		if (rst_p || !lf_on) begin
			lf_st <= 2'd0; lf_e <= 12'd0; lf_n <= 7'd0; lf_b <= 1'b0; lf_k <= 1'b0; nz_s <= 12'd0; nz_q <= 5'd0;
		end else begin
			case (lf_st)
				2'd1: begin
					lf_b  <= ($signed(lf_e) > $signed(LFJ[11:0])) || ($signed(lf_e) < -$signed(LFJ[11:0]));
					lf_k  <= ($signed(lf_e) <= $signed(LFE[11:0]));
					lf_n  <= ($signed(lf_e) > 12'sd45) ? 7'd45 : ($signed(lf_e) < -12'sd45) ? 7'h53 : lf_e[6:0];   // 7'h53 = -45
					lf_st <= 2'd2;
				end
				2'd2: begin
					if (lf_b) lf_big <= 1'b1;
					else begin
						lf_hit <= lf_k;                 // too early: pulled, but triple-buffered until it is not
						nz_s   <= lf_d0 + {{5{lf_n[6]}}, lf_n};
						nz_q   <= 5'd0;
					end
					lf_st <= 2'd0;
				end
				default: begin
					if (trig && lfx && pov) begin       // the wrap: a VS more than half a frame ago means the next one
						lf_e  <= lf_ov ? {lf_w[17], {11{~lf_w[17]}}} : lf_w[11:0];
						lf_st <= 2'd1;
					end
				end
			endcase
			if (lf_st != 2'd2) begin                    // normalise d to 45 q + s, 0 <= s < 45 (<= 14 clocks)
				if (nz_s[11]) begin
					nz_s <= nz_s + 12'd45; nz_q <= nz_q - 5'd1;
				end else if (nz_s >= 12'd45) begin
					nz_s <= nz_s - 12'd45; nz_q <= nz_q + 5'd1;
				end
			end
		end
	end
endmodule
`default_nettype wire
