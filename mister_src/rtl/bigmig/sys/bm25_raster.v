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
`default_nettype none
module bm25_raster #(
	parameter integer APPLY = 64,                   // clk_p clocks after the second DE rise that follows ascal's VS rise
	parameter integer STAB  = 32,                   // P2 agreement for a stable rate, clk_p clocks
	parameter [11:0]  HMIN  = 12'd2200,             // a matched htotal is never below CEA 1080p60's 2200 (H <= 67.5 kHz) ...
	parameter [11:0]  HMAX  = 12'd2900,             // ... up to a 47 Hz frame
	parameter integer V1125 = 1                    // 1 = the matched raster keeps vtotal 1125 (htotal-only trim)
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
	output reg  [11:0] htotal,                      // -> ascal (clk_p)
	output reg  [11:0] hsstart,
	output reg  [11:0] hsend,
	output reg  [11:0] vtotal,
	output reg  [11:0] vsstart,
	output reg  [11:0] vsend
);
	// ---- clk_s: the 'h20 burst, judged at its end (rules 1-3) -------------------------------------------------------
	reg        p_has, p_20;                         // a command byte taken / it is 'h20
	reg  [7:0] p_cnt;                               // its words so far (saturating)
	reg [11:0] w_wid, w_hfp, w_hs, w_hbp, w_hei, w_vfp, w_vs, w_vbp;
	reg        p_flag;                              // the first PLL word's bit 15
	reg        p_std;                               // the PLL words seen are 148.5 MHz's
	reg        sel50, mreq;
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
		end else if (~io_uio) begin
			if (p_has & p_20) begin                 // a 'h20 burst just ended
				if (p_cnt >= 8'd8 && ok) begin      // rule 2
					sel50  <= (hsum[11:0] >= 12'd2420);
				end else begin
				end
				if (p_cnt >= 8'd9)                  // rule 3: it carried the first PLL word
					mreq <= p_flag | (ok & (p_cnt >= 8'd26) & ~p_std);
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
						8'd0: w_wid <= io_din[11:0];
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
	always @(posedge clk_p) begin
		sel_p  <= {sel_p[0], sel50};
		mreq_p <= {mreq_p[0], mreq};
		vin_s  <= {vin_s[0], vin};
		vin_q  <= vin_s[1];
		if (rst_p) begin
			fcnt <= 24'd0; per1 <= 24'd0; p2 <= 24'd0; p2a <= 24'd0; p2b <= 24'd0; nfr <= 3'd0;
		end else if (vin_rise) begin
			per1 <= fcnt;
			fcnt <= 24'd1;
			p2   <= p2_new[24] ? 24'hFFFFFF : p2_new[23:0];
			p2a  <= p2;
			p2b  <= p2a;
			if (~&nfr)
				nfr <= nfr + 3'd1;
		end else if (~&fcnt) begin
			fcnt <= fcnt + 24'd1;
		end else begin
			nfr  <= 3'd0;                           // no chipset VS for ~113 ms: no rate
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
	reg [11:0] b_h, b_v, m_h, m_v;
	reg [12:0] b_e;
	reg        b_ok;
	wire [12:0] s_d    = {vlist(s_vi), 1'b0};          // 2 x vtotal
	wire [13:0] s_rn   = {s_rem, s_sh[23]};
	wire        s_ge   = s_rn >= {1'b0, s_d};
	wire [12:0] s_r1   = s_ge ? s_rn[12:0] - s_d : s_rn[12:0];   // the remainder after this bit
	wire [23:0] d_m    = (p2 > m_p2) ? p2 - m_p2 : m_p2 - p2;
	wire        s_go   = mreq_p[1] && stable && !s_run && (!m_done || d_m > {12'd0, m_p2[23:12]});
	always @(posedge clk_p) begin
		if (rst_p || !mreq_p[1]) begin
			s_run  <= 1'b0;
			m_done <= 1'b0;                         // a new request searches afresh
			m_ok   <= 1'b0;
			s_ph   <= PH_DIV; s_vi <= 4'd0; s_k <= 5'd23; s_p2 <= 24'd0; s_sh <= 24'd0; s_q <= 24'd0; s_rem <= 13'd0;
			v_elo <= 13'd0; v_ehi <= 13'd0; v_q <= 24'd0; c_h <= 24'd0; c_e <= 13'd0;
			b_h <= 12'd0; b_v <= 12'd0; b_e <= 13'h1FFF; b_ok <= 1'b0;
			m_h <= 12'd2640; m_v <= 12'd1125; m_p2 <= 24'd0;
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
					if (v_ehi < v_elo) begin c_h <= v_q + 24'd1; c_e <= v_ehi; end
					else               begin c_h <= v_q;         c_e <= v_elo; end
					// A rate that needs htotal < HMIN gets htotal = HMIN at the worst error, so any in-range candidate wins.
					if ((v_ehi < v_elo ? v_q + 24'd1 : v_q) < {12'd0, HMIN}) begin c_h <= {12'd0, HMIN}; c_e <= 13'h1FFE; end
					s_ph <= PH_BEST;
				end
				PH_BEST: begin                      // the least error wins; an earlier vtotal (nearer 1125) on a tie
					if ((c_h >= {12'd0, HMIN}) && (c_h <= {12'd0, HMAX}) && (c_e < b_e)) begin
						b_h  <= c_h[11:0];
						b_v  <= vlist(s_vi);
						b_e  <= c_e;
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
					end
					s_ph <= PH_DIV;
				end
			endcase
		end
	end

	// ---- clk_p: the raster in force, switched at the start of an active line (rules 6, 7) -------------------------
	wire        use_m = mreq_p[1] & m_done & m_ok;
	wire [11:0] tgt_h = use_m ? m_h : (sel_p[1] ? 12'd2640 : 12'd2200);
	wire [11:0] tgt_v = use_m ? m_v : 12'd1125;
	reg         vs_d, de_d;
	reg  [1:0]  dcnt;                               // DE rises since ascal's VS rose (saturating)
	reg  [6:0]  dly;                                // clk_p clocks since the second one (saturating)
	reg [21:0]  since;                              // clk_p clocks since ascal's VS rose (saturating, ~28 ms)
	reg [11:0]  cur_h, cur_v;
	always @(posedge clk_p) begin
		vs_d <= vs_out;
		de_d <= de_out;
		if (rst_p) begin
			since <= 22'd0; dcnt <= 2'd0; dly <= 7'd0;
			cur_h <= 12'd2200; cur_v <= 12'd1125;
			htotal  <= 12'd2200;  hsstart <= 12'd2008;  hsend <= 12'd2052;    // 1920 + 88 / + 44 / + 148
			vtotal  <= 12'd1125;  vsstart <= 12'd1084;  vsend <= 12'd1089;    // 1080 + 4 / + 5 / + 36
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
			if ((dcnt == 2'd2 && dly == APPLY) || &since) begin
				cur_h <= tgt_h;
				cur_v <= tgt_v;
			end
			htotal  <= cur_h;
			hsstart <= cur_h - 12'd192;                 // HS 44 + HBP 148 before the end of the line
			hsend   <= cur_h - 12'd148;
			vtotal  <= cur_v;
			vsstart <= cur_v - 12'd41;                  // VS 5 + VBP 36 before the end of the frame
			vsend   <= cur_v - 12'd36;
		end
	end
endmodule
`default_nettype wire
