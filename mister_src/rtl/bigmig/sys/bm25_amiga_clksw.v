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

// Glitch-free switch of the Amiga chipset clocks between a PAL and an NTSC integer PLL pair
//
// Agilex 5 IOPLLs are integer-only, so two PLLs make the two pairs (PAL VCO 2837.5 MHz, C 25/100;
// NTSC VCO 2520 MHz, C 22/88).  Each pair keeps its 4:1 phase-0 relation (bigmig_core.sdc's cp_*
// argument relies on it) and is enabled or disabled only for WHOLE clk_sys periods: the enable
// changes at the clk_114 rise at 3/4 of the period, clk_sys is gated directly and clk_114 through a
// negedge copy, so downstream sees one long period and never a runt pulse.  The gated pairs are ORed
// (the intelclkctrl soft-mux pattern): old pair off, wait for its acknowledge, then the new one on.
// The request (Agnus' PAL bit) is filtered for 8 control clocks; NTSC is used only while its PLL is
// locked, and a dead clock that cannot acknowledge "off" is given up after the timeout.
// cur_ntsc = 1 while the NTSC pair drives and no switch is in flight; nswitch counts switches.
`default_nettype none
module bm25_clksw_pair (
	input  wire c114,          // the pair's raw clk_114
	input  wire csys,          // the pair's raw clk_sys (= c114 / 4, same VCO, phase 0)
	input  wire en_req,        // asynchronous: 1 = drive the outputs
	output wire en_now,        // c114 domain: the enable in force
	output wire g114,          // gated clocks
	output wire gsys
);
	reg       tog = 1'b0;
	always @(posedge csys) tog <= ~tog;

	reg       tq = 1'b0, tq_d = 1'b0;
	reg [1:0] ph = 2'd0;       // after the clk_114 rise at VCO k/4 of the clk_sys period: k
	reg [1:0] rq = 2'b00;
	reg       en = 1'b0;
	reg       sy = 1'b0;          // ph has seen one clk_sys period start
	always @(posedge c114) begin
		tq   <= tog;           // the rise at 1/4 is the first to see the toggle made at 0/4
		tq_d <= tq;
		ph   <= (tq ^ tq_d) ? 2'd2 : ph + 2'd1;
		rq   <= {rq[0], en_req};
		if (tq ^ tq_d) sy <= 1'b1;
		if (ph == 2'd2 && sy)  // this rise is the one at 3/4: clk_sys is low until the period ends
			en <= rq[1];
	end

	reg en_n = 1'b0;           // clk_114 is low from 7/8 to the period's end
	always @(negedge c114) en_n <= en;

	assign en_now = en;
	assign g114   = c114 & en_n;
	assign gsys   = csys & en;
endmodule

module bm25_amiga_clksw (
	input  wire       clk_ctl,      // free-running control clock (CLK_50M)
	input  wire       pal_114,
	input  wire       pal_sys,
	input  wire       pal_locked,
	input  wire       ntsc_114,
	input  wire       ntsc_sys,
	input  wire       ntsc_locked,
	input  wire       want_ntsc,    // asynchronous: 1 = run the NTSC pair
	output wire       clk_114,
	output wire       clk_sys,
	output wire       cur_ntsc,     // clk_ctl
	output reg  [7:0] nswitch = 8'd0
);
	// ---- control (clk_ctl) ----
	reg [1:0] cmd = 2'b01;          // {ntsc, pal}: the enables requested
	reg       cur = 1'b0;           // the pair that drives (or is being turned on)
	reg [1:0] st  = 2'd0;           // 0 idle, 1 old pair off?, 2 new pair on?
	reg [2:0] w_s = 3'b000;         // want_ntsc, synchronised
	reg [1:0] l_s = 2'b00;          // ntsc_locked, synchronised
	reg [3:0] w_stable = 4'd0;
	reg [1:0] a_pal = 2'b00, a_ntsc = 2'b00;
	reg [9:0] tmo = 10'd0;
	wire      en_pal, en_ntsc;
	wire      ack_pal  = a_pal[1];
	wire      ack_ntsc = a_ntsc[1];
	wire      target   = w_s[2] & l_s[1];

	always @(posedge clk_ctl) begin
		w_s    <= {w_s[1:0], want_ntsc};
		l_s    <= {l_s[0], ntsc_locked};
		a_pal  <= {a_pal[0], en_pal};
		a_ntsc <= {a_ntsc[0], en_ntsc};
		w_stable <= (w_s[2] != w_s[1]) ? 4'd0 : (w_stable == 4'd15 ? w_stable : w_stable + 4'd1);
		case (st)
		2'd0: if (target != cur && (w_stable >= 4'd8 || !l_s[1])) begin
				cmd[cur] <= 1'b0;               // the pair in use: off at its next period end
				tmo <= 10'd0;
				st  <= 2'd1;
			end
		2'd1: begin
				tmo <= tmo + 10'd1;
				if (!(cur ? ack_ntsc : ack_pal) || &tmo) begin
					cmd[~cur] <= 1'b1;          // the other pair: on at its next period start
					cur <= ~cur;
					st  <= 2'd2;
				end
			end
		2'd2: if (cur ? ack_ntsc : ack_pal) begin
				nswitch <= nswitch + 8'd1;
				st <= 2'd0;
			end
		default: st <= 2'd0;
		endcase
	end
	assign cur_ntsc = cur & (st == 2'd0);

	// ---- the two pairs ----
	wire g114_pal, gsys_pal, g114_ntsc, gsys_ntsc;
	bm25_clksw_pair u_pal  (.c114(pal_114),  .csys(pal_sys),  .en_req(cmd[0]), .en_now(en_pal),
	                        .g114(g114_pal),  .gsys(gsys_pal));
	bm25_clksw_pair u_ntsc (.c114(ntsc_114), .csys(ntsc_sys), .en_req(cmd[1]), .en_now(en_ntsc),
	                        .g114(g114_ntsc), .gsys(gsys_ntsc));

	// The intelclkctrl pattern: each gated clock its own cell (keep), then the OR. At most one pair is enabled.
	wire [1:0] g114_k /* synthesis keep */;
	wire [1:0] gsys_k /* synthesis keep */;
	assign g114_k = {g114_ntsc, g114_pal};
	assign gsys_k = {gsys_ntsc, gsys_pal};
	assign clk_114 = |g114_k;
	assign clk_sys = |gsys_k;
endmodule
`default_nettype wire
