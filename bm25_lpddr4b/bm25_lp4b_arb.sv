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

// Two Avalon masters onto the one LPDDR4B converter (bm25_avl2axi256)
//
//   A = ascal's own buffer: 16-beat bursts, the picture -- it has priority.
//   W = the LW window (bm25_lp4b_win): 2-beat accesses, rare; taken only in a cycle A does not ask,
//       and ascal leaves at least one such cycle between its commands.
// A write burst keeps the grant until its last beat, and a held-off command keeps it until taken
// (Avalon's rule).  Reads are pipelined for both: data returns in command order, so a FIFO of
// (owner, beats) per accepted read steers each readdatavalid; a full FIFO (QD) holds new reads back.
// Every register has a reset; no initialised block-locals.

module bm25_lp4b_arb (
	input              clk,
	input              rst_n,

	input       [29:0] a_address,
	input        [4:0] a_burstcount,
	input              a_read,
	input              a_write,
	input      [127:0] a_writedata,
	input       [15:0] a_byteenable,
	output             a_waitrequest,
	output             a_readdatavalid,

	input       [29:0] w_address,
	input        [4:0] w_burstcount,
	input              w_read,
	input              w_write,
	input      [127:0] w_writedata,
	input       [15:0] w_byteenable,
	output             w_waitrequest,
	output             w_readdatavalid,

	output     [127:0] readdata,          // for both, qualified by their readdatavalid

	output      [29:0] s_address,
	output       [4:0] s_burstcount,
	output             s_read,
	output             s_write,
	output     [127:0] s_writedata,
	output      [15:0] s_byteenable,
	input              s_waitrequest,
	input      [127:0] s_readdata,
	input              s_readdatavalid
);

localparam QD = 16;

reg        wlock;                   // a write burst holds the grant
reg        wlock_w;                 // ... and it is W's
reg  [4:0] wleft;
reg        hold;                    // a command was presented and held off last cycle
reg        hold_w;                  // ... W's
reg        q_own [0:QD-1];          // 1 = W
reg  [4:0] q_len [0:QD-1];
reg  [3:0] q_wp, q_rp;
reg  [4:0] q_n;
reg  [4:0] hbeat;                   // beats already returned for the head entry

wire a_req   = a_read || a_write;
wire w_req   = w_read || w_write;
wire sel_w   = wlock ? wlock_w : hold ? hold_w : (!a_req && w_req);
wire q_full  = (q_n == QD);

wire m_read  = sel_w ? w_read  : a_read;
wire m_write = sel_w ? w_write : a_write;

assign s_address    = sel_w ? w_address    : a_address;
assign s_burstcount = sel_w ? w_burstcount : a_burstcount;
assign s_read       = m_read && !m_write && !wlock && !q_full;
assign s_write      = m_write;
assign s_writedata  = sel_w ? w_writedata  : a_writedata;
assign s_byteenable = sel_w ? w_byteenable : a_byteenable;

wire acc  = (s_read || s_write) && !s_waitrequest;
wire push = s_read && !s_waitrequest;
wire pop  = s_readdatavalid && (hbeat + 5'd1 == q_len[q_rp]);

assign a_waitrequest   = sel_w || !acc;
assign w_waitrequest   = !sel_w || !acc;

wire head_w = q_own[q_rp];
assign readdata        = s_readdata;
assign a_readdatavalid = s_readdatavalid && !head_w;
assign w_readdatavalid = s_readdatavalid &&  head_w;

integer i;
always @(posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		wlock   <= 1'b0;
		wlock_w <= 1'b0;
		wleft   <= 5'd0;
		hold    <= 1'b0;
		hold_w  <= 1'b0;
		q_wp    <= 4'd0;
		q_rp    <= 4'd0;
		q_n     <= 5'd0;
		hbeat   <= 5'd0;
		for (i = 0; i < QD; i = i + 1) begin
			q_own[i] <= 1'b0;
			q_len[i] <= 5'd0;
		end
	end
	else begin
		hold   <= (s_read || s_write) && s_waitrequest;
		hold_w <= sel_w;

		if (s_write && !s_waitrequest) begin
			if (!wlock) begin
				if (s_burstcount > 5'd1) begin
					wlock   <= 1'b1;
					wlock_w <= sel_w;
					wleft   <= s_burstcount - 5'd1;
				end
			end
			else begin
				wleft <= wleft - 5'd1;
				if (wleft == 5'd1) wlock <= 1'b0;
			end
		end

		if (push) begin
			q_own[q_wp] <= sel_w;
			q_len[q_wp] <= s_burstcount;
			q_wp        <= q_wp + 4'd1;
		end
		if (s_readdatavalid) begin
			if (pop) begin
				hbeat <= 5'd0;
				q_rp  <= q_rp + 4'd1;
			end
			else
				hbeat <= hbeat + 5'd1;
		end
		q_n <= q_n + {4'd0, push} - {4'd0, pop};
	end
end

endmodule
