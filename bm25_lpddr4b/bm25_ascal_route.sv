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

// ascal's Avalon master split by address between the fabric LPDDR4B (its own buffer) and HPS DDR
//
// ascal addresses a 512 MB byte-offset space based at fb_base; its own buffer is offsets 0..32 MB.
//  - Writes go by offset: below 32 MB to LPDDR4B when it is up (l_*), else HPS DDR (h_*).  ascal only
//    ever writes its own buffer.  A write burst keeps the target its first beat chose.
//  - Reads go by mode: fb_rd = 1 (ascal reads a framebuffer surface) -> HPS DDR wherever it sits;
//    else by offset, as writes.  A read is issued only when no read to the OTHER target is outstanding
//    (ascal takes readdatavalid in order); writes and reads to different targets overlap freely.
//  - ascal's reset does not reset its avl_write/avl_read, so with ascal in reset no new command is
//    taken, a write burst in flight is completed with byteenable-0 beats, and read data due for
//    commands issued before the reset is dropped.  a_live follows ascal's avl side: down with a_rst_n
//    at once, up two edges after it rises.  A write beat at another address is a new burst: the old
//    one is completed the same way first.
//  - The drain is bounded: no beat for HEAL_T clocks while beats are owed re-zeroes the bookkeeping,
//    and a beat nobody owes is swallowed, so a short or long answer cannot block reads for good.
// With LPDDR4B down (no calibration) everything goes to HPS DDR.  Every register has a reset.

module bm25_ascal_route #(
	parameter          HEAL_EN = 1'b1,
	parameter [13:0]   HEAL_T  = 14'd8192  // clocks without a beat while beats are owed (82 us at 100 MHz)
) (
	input              clk,
	input              rst_n,
	input              lp_ready,        // LPDDR4B calibrated and its converter out of reset (clk domain)
	input              a_rst_n,         // ascal's reset_na: a register in this clock domain
	input              fb_rd,           // ascal's reads are the framebuffer surface's (never LPDDR4B)

	// ascal's master
	input       [28:0] a_byteoff,       // {avl_address, 4'b0000}
	input        [4:0] a_burstcount,
	input              a_read,
	input              a_write,
	input      [127:0] a_writedata,
	input       [15:0] a_byteenable,
	output             a_waitrequest,
	output     [127:0] a_readdata,
	output             a_readdatavalid,

	// LPDDR4B (byte address)
	output      [29:0] l_address,
	output       [4:0] l_burstcount,
	output             l_read,
	output             l_write,
	output     [127:0] l_writedata,
	output      [15:0] l_byteenable,
	input              l_waitrequest,
	input      [127:0] l_readdata,
	input              l_readdatavalid,

	// HPS DDR (ascal's byte offset; the top adds fb_base)
	output      [28:0] h_byteoff,
	output       [4:0] h_burstcount,
	output             h_read,
	output             h_write,
	output     [127:0] h_writedata,
	output      [15:0] h_byteenable,
	input              h_waitrequest,
	input      [127:0] h_readdata,
	input              h_readdatavalid,

	// status
	output             own_on_l         // a new own-buffer command would go to LPDDR4B now
);

reg  [1:0] alv;
always @(posedge clk or negedge rst_n)
	if (!rst_n) alv <= 2'b00;
	else        alv <= {alv[0] & a_rst_n, a_rst_n};
wire a_live = a_rst_n & alv[1];

reg        wb_active;               // a write burst is in flight (its first beat taken)
reg        wb_fill;                 // ... and ascal was reset in it: the rest are byteenable-0 beats
reg  [4:0] wb_left;                 // beats still due
reg        wb_l;                    // its target
reg [28:0] wb_addr;                 // its address (ascal holds it through the burst)
reg  [9:0] rd_cnt;                  // read beats outstanding
reg        rd_l;                    // their target (only one target has reads outstanding)
reg  [9:0] stale;                   // of rd_cnt, beats issued before ascal's last reset

wire own     = (a_byteoff[28:25] == 4'd0);
wire tgt_l   = own && lp_ready;             // writes: ascal's own buffer, by offset
wire rd_tgt_l = tgt_l && !fb_rd;            // reads: a framebuffer surface is HPS DDR wherever it sits
assign own_on_l = lp_ready;

// writes
wire cut     = !a_live || (a_write && a_byteoff != wb_addr) || (a_read && !a_write);   // (no read inside a burst)
wire fill    = wb_active && (wb_fill || cut);
wire wr_go   = fill || (a_live && a_write);
wire wr_to_l = wb_active ? wb_l : tgt_l;
wire wr_acc  = wr_go && !(wr_to_l ? l_waitrequest : h_waitrequest);

// reads
wire rd_block = (rd_cnt != 10'd0) && (rd_l != rd_tgt_l);
wire rd_go    = !wb_active && a_live && a_read && !a_write && !rd_block;
wire rd_acc   = rd_go && !(rd_tgt_l ? l_waitrequest : h_waitrequest);
wire beat_in  = l_readdatavalid || h_readdatavalid;
// the bounded drain
reg  [13:0] idle_t;                 // clocks without a beat while beats are owed
wire rd_owed  = (rd_cnt != 10'd0);
wire rd_dec   = beat_in && rd_owed;
wire heal     = HEAL_EN && rd_owed && (idle_t == HEAL_T);

assign l_address    = {5'd0, a_byteoff[24:0]};
assign l_burstcount = a_burstcount;
assign l_read       = rd_go && rd_tgt_l;
assign l_write      = wr_go && wr_to_l;
assign l_writedata  = fill ? 128'd0 : a_writedata;
assign l_byteenable = fill ? 16'd0  : a_byteenable;

assign h_byteoff    = a_byteoff;
assign h_burstcount = a_burstcount;
assign h_read       = rd_go && !rd_tgt_l;
assign h_write      = wr_go && !wr_to_l;
assign h_writedata  = l_writedata;
assign h_byteenable = l_byteenable;

assign a_waitrequest   = !a_live || (a_write ? !(wr_acc && !fill) : !rd_acc);
assign a_readdata      = l_readdatavalid ? l_readdata : h_readdata;
assign a_readdatavalid = beat_in && a_live && (stale == 10'd0) && rd_owed;   // an unowed beat is never ascal's

always @(posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		wb_active <= 1'b0;
		wb_fill   <= 1'b0;
		wb_left   <= 5'd0;
		wb_l      <= 1'b0;
		wb_addr   <= 29'd0;
		rd_cnt    <= 10'd0;
		rd_l      <= 1'b0;
		stale     <= 10'd0;
		idle_t    <= 14'd0;
	end
	else begin
		if (wr_acc) begin
			if (!wb_active) begin
				wb_l    <= tgt_l;
				wb_addr <= a_byteoff;
				if (a_burstcount > 5'd1) begin
					wb_active <= 1'b1;
					wb_left   <= a_burstcount - 5'd1;
				end
			end
			else begin
				wb_left <= wb_left - 5'd1;
				if (wb_left == 5'd1) wb_active <= 1'b0;
			end
		end
		if (wr_acc && wb_active && wb_left == 5'd1) wb_fill <= 1'b0;
		else if (wb_active && cut)                  wb_fill <= 1'b1;

		if (rd_acc) begin
			rd_l <= rd_tgt_l;
		end
		// a heal forgets the beats owed (a command taken this very clock starts the count afresh);
		// an unowed beat is not subtracted (rd_cnt never wraps)
		if (heal)  rd_cnt <= rd_acc ? {5'd0, a_burstcount} : 10'd0;
		else       rd_cnt <= rd_cnt + (rd_acc ? {5'd0, a_burstcount} : 10'd0) - {9'd0, rd_dec};

		if (heal)                           stale <= 10'd0;
		else if (!a_live)                   stale <= rd_cnt - {9'd0, rd_dec};
		else if (rd_dec && stale != 10'd0)  stale <= stale - 10'd1;

		if (!rd_owed || beat_in || heal)    idle_t <= 14'd0;
		else if (idle_t != HEAL_T)          idle_t <= idle_t + 14'd1;   // saturates with the heal off
	end
end

endmodule
