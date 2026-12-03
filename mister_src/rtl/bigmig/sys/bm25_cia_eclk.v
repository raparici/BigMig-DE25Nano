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

// The CIAs' E-clock at the rate the guest's exec believes, whichever chipset clock pair runs
//
// The chipset clock follows the beam (bm25_amiga_clksw), but exec sets EClockFrequency at boot from
// the configured chipset, so a PAL guest on an NTSC beam (or the converse) would keep wrong time.
// When the running pair is the configured one, cia_eclk = eclk[8] unchanged.  Otherwise a fractional
// accumulator stepped on clk7_en makes one-clk7-period pulses at the configured rate:
//   run NTSC (clk7 = 315e6/44 Hz), configured PAL: 709,379 Hz   -> 7803169 / 78750000 a clk7
//   run PAL  (clk7 = 28.375e6/4 Hz), configured NTSC: 315e6/440 Hz -> 252 / 2497 a clk7
// Each pulse is held from one clk7_en to the next, so the CIA timers see it once.  The bus bridge's
// E-cycle timing keeps amiga_clk's eclk; the CIA TOD counters still follow the beam.
// The running pair (cur_ntsc, CLK_50M domain) is synchronised into clk_sys.
`default_nettype none
module bm25_cia_eclk (
	input  wire clk,          // clk_sys (whichever pair runs)
	input  wire clk7_en,
	input  wire eclk_std,     // amiga_clk's eclk[8]: E = clk / 40
	input  wire cfg_ntsc,     // the configured chipset (minimig `ntsc`, latched at reset): what exec believes
	input  wire run_ntsc_a,   // asynchronous: the NTSC pair drives clk (bm25_amiga_clksw cur_ntsc)
	output wire cia_eclk
);
	reg  [1:0]  rs = 2'b00;
	reg  [26:0] acc = 27'd0;
	reg         efrac = 1'b0;
	wire        run_ntsc = rs[1];
	wire        matched  = (run_ntsc == cfg_ntsc);
	wire [26:0] inc  = run_ntsc ? 27'd7803169  : 27'd252;
	wire [26:0] modv = run_ntsc ? 27'd78750000 : 27'd2497;
	wire [27:0] nxt  = {1'b0, acc} + {1'b0, inc};

	always @(posedge clk) begin
		rs <= {rs[0], run_ntsc_a};
		if (matched) begin
			acc   <= 27'd0;
			efrac <= 1'b0;
		end
		else if (clk7_en) begin
			if (nxt >= {1'b0, modv}) begin
				acc   <= nxt[26:0] - modv;
				efrac <= 1'b1;
			end
			else begin
				acc   <= nxt[26:0];
				efrac <= 1'b0;
			end
		end
	end

	assign cia_eclk = matched ? eclk_std : efrac;
endmodule
`default_nettype wire
