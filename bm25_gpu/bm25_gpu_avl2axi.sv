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

// The fabric GPU's 64-bit Avalon-MM memory port onto the HPS FPGA-to-HPS port (256-bit AXI4), same clock.
//
//  - Full width only (AxSIZE 5, 32-byte beats): the Agilex 5 F2H bridge mishandles narrow reads and
//    narrow write bursts.  An AR/AW covers the 32-byte blocks its words touch; R beats are handed to
//    Avalon a word a clock (RREADY low meanwhile); write words are gathered into a beat with WSTRB.
//  - 4 KB: an AXI burst must not cross a 4 KB boundary; such a command is sent as two parts.
//  - Order: a read waits for the writes in flight that touch its 32-byte blocks (RAW), a write for
//    the reads in flight that do (WAR), so the result is Avalon's in-order semantics.
//  - Fence: wr_pending is high while a write is open or any AW is unanswered; the GPU's fence waits
//    for it, so FENCE_DONE means "in DDR".
// Reads cannot be back-pressured on Avalon, so R is (RREADY); the GPU's L2 reserves room for every read.
// One AXI ID: responses come back in order.  err: sticky, a non-OKAY B or R.  Every register has a
// reset (Agilex ignores power-up values); no initialised block-local variables (Quartus Pro folds them).
// A command is decoded into registers (d_*) in the clock it appears and acted on one clock later, for
// timing; the master holds its command under waitrequest, so the decode is the command's.
`default_nettype none
module bm25_gpu_avl2axi #(
	parameter integer AW = 29,              // Avalon word (8-byte) address width
	parameter integer BCW = 8,              // Avalon burstcount width (bursts of 1 .. 2^BCW - 1 beats)
	parameter integer RQ_LG = 4,            // read bursts in flight (AXI parts), lg
	parameter integer WQ_LG = 2             // write commands in flight (each up to two AW parts), lg
) (
	input  wire              clk,
	input  wire              rst_n,
	// Avalon-MM slave (bm_gpu_top avl_*)
	input  wire [AW-1:0]     avs_address,
	input  wire [BCW-1:0]    avs_burstcount,
	input  wire              avs_read,
	input  wire              avs_write,
	input  wire [63:0]       avs_writedata,
	input  wire [7:0]        avs_byteenable,
	output wire              avs_waitrequest,
	output reg  [63:0]       avs_readdata,
	output reg               avs_readdatavalid,
	output wire              wr_pending,
	output reg               err,
	// AXI4 master (256-bit data, 32-byte beats: AxSIZE 5)
	output reg  [31:0]       axi_awaddr,
	output reg  [7:0]        axi_awlen,
	output reg               axi_awvalid,
	input  wire              axi_awready,
	output wire [255:0]      axi_wdata,
	output wire [31:0]       axi_wstrb,
	output wire              axi_wlast,
	output wire              axi_wvalid,
	input  wire              axi_wready,
	input  wire [1:0]        axi_bresp,
	input  wire              axi_bvalid,
	output wire              axi_bready,
	output wire [2:0]        axi_awsize,
	output wire [2:0]        axi_arsize,
	output reg  [31:0]       axi_araddr,
	output reg  [7:0]        axi_arlen,
	output reg               axi_arvalid,
	input  wire              axi_arready,
	input  wire [255:0]      axi_rdata,
	input  wire [1:0]        axi_rresp,
	input  wire              axi_rlast,
	input  wire              axi_rvalid,
	output wire              axi_rready
);
	localparam [1:0] S_IDLE = 2'd0, S_RD = 2'd1, S_WR = 2'd2;
	reg  [1:0]          st;

	// the command being turned into AXI: its byte address and beats, and the split at 4 KB
	reg  [31:0]         c_addr;             // byte address of the command's first beat
	reg  [BCW:0]        c_beats;            // beats of the whole command
	reg  [BCW:0]        c_len1;             // beats of the first part (= c_beats when there is no split)
	reg                 c_split;
	reg                 c_part2;            // the address phase of part 2 is the one being presented
	// beats to the next 4 KB boundary from a byte address (512 words in 4 KB)
	wire [AW-1:0]       a_word = avs_address;
	wire [9:0]          to4k = 10'd512 - {1'b0, a_word[8:0]};
	wire [BCW:0]        n_beats = {1'b0, avs_burstcount};
	wire [15:0]         n_beats16 = n_beats;
	wire [15:0]         to4k16 = to4k;
	wire                n_split = (n_beats16 > to4k16);
	// the 32-byte blocks [n_lo, n_hi] the command on the Avalon port touches, and the command's own (registered)
	localparam integer  BW = AW - 2;
	wire [AW-1:0]       n_last = avs_address + {{(AW-BCW){1'b0}}, avs_burstcount} - 1'b1;
	wire [BW-1:0]       n_lo = avs_address[AW-1:2];
	wire [BW-1:0]       n_hi = n_last[AW-1:2];
	reg  [BW-1:0]       c_lo, c_hi;
	// the decode stage: the command on the Avalon port last clock, decoded (free-running registers),
	// and d_v = it was there in S_IDLE and not acted on (so it is still the one presented now)
	reg  [AW-1:0]       d_addr;
	reg  [BCW:0]        d_beats, d_len1;
	reg                 d_split, d_rd, d_wr, d_v;
	reg  [BW-1:0]       d_lo, d_hi;
	reg  [BCW:0]        d_p1len;            // the first part's AxLEN (beats of 32 bytes - 1)

	// ---- writes: AW parts and B responses owed --------------------------------------------------------------
	reg  [7:0]          b_owed;             // AW parts accepted and not answered
	reg  [BCW:0]        w_beat;             // beats of the open write accepted so far
	reg                 aw_left;            // AW parts still to issue for the open write (1 = one more after this)
	wire                aw_hs = axi_awvalid & axi_awready;
	wire                b_hs  = axi_bvalid & axi_bready;
	assign axi_bready = 1'b1;
	// the write commands in flight (WQ), from their start to their last B: their blocks, and their AW parts still
	// unanswered (one, or two when split at 4 KB; B comes back in AW order: one AXI ID)
	localparam integer  WQ = 1 << WQ_LG;
	reg  [BW-1:0]       wq_lo [0:WQ-1];
	reg  [BW-1:0]       wq_hi [0:WQ-1];
	reg  [1:0]          wq_parts [0:WQ-1];
	reg  [WQ_LG:0]      wq_wp, wq_rp;
	wire [WQ_LG:0]      wq_n = wq_wp - wq_rp;
	wire                wq_room = (wq_n < WQ);
	wire [WQ_LG-1:0]    wq_head = wq_rp[WQ_LG-1:0];
	// W: the open write's Avalon words gathered into 32-byte beats; a beat is closed by its lane 3 or by its part's
	// last word (WLAST then), and presented on W while Avalon waits (a word is taken only into a free beat buffer, or
	// in the clock the full one leaves)
	wire [BCW:0]        w_last_at = (c_split && w_beat < c_len1) ? c_len1 : c_beats;
	wire [31:0]         w_addr = c_addr + {w_beat[BCW-1:0], 3'b000};
	wire [1:0]          w_lane = w_addr[4:3];
	wire                w_part_end = (w_beat + 1'b1 == w_last_at);  // the word at w_beat ends its part
	reg  [255:0]        wbuf;
	reg  [31:0]         wstrb_r;
	reg                 wacc;               // wbuf holds the first words of a beat
	reg                 wfull;              // wbuf is a closed beat, on W
	reg                 wlast_r;
	assign axi_wvalid = wfull;
	assign axi_wdata  = wbuf;
	assign axi_wstrb  = wstrb_r;
	assign axi_wlast  = wlast_r;
	wire                w_hs = axi_wvalid & axi_wready;
	wire                w_take = (st == S_WR) & avs_write & (!wfull | w_hs);
	wire                w_close = (w_lane == 2'd3) | w_part_end;
	assign wr_pending = (st == S_WR) || wacc || wfull || (b_owed != 8'd0) || axi_awvalid;

	// ---- reads: full 32-byte beats; each part's first word lane and word count, in order ------------------------
	// (an AR covers the 32-byte blocks its words touch: the first word sits at lane ar_lane of the first beat; an AW
	// likewise)
	assign axi_awsize = 3'd5;
	assign axi_arsize = 3'd5;
	localparam integer RQ = 1 << RQ_LG;
	reg  [1:0]          rq_lane [0:RQ-1];
	reg  [BCW:0]        rq_words [0:RQ-1];
	reg  [BW-1:0]       rq_lo [0:RQ-1];     // the blocks of the part's command (both parts carry the whole)
	reg  [BW-1:0]       rq_hi [0:RQ-1];
	reg  [RQ_LG:0]      rq_wp, rq_rp;
	wire [RQ_LG:0]      rq_n = rq_wp - rq_rp;
	wire                rq_room2 = (rq_n <= RQ - 2);

	// the ORDER by blocks -- a read waits for the writes in flight that touch its blocks (RAW), a write for the read
	// parts in flight that do (WAR); an entry is live when it lies between its queue's read and write pointers
	reg                 rd_conflict, wr_conflict;
	integer             qi;
	always @(*) begin
		rd_conflict = 1'b0;
		for (qi = 0; qi < WQ; qi = qi + 1)
			if ({1'b0, qi[WQ_LG-1:0] - wq_rp[WQ_LG-1:0]} < wq_n && d_lo <= wq_hi[qi] && wq_lo[qi] <= d_hi)
				rd_conflict = 1'b1;
		wr_conflict = 1'b0;
		for (qi = 0; qi < RQ; qi = qi + 1)
			if ({1'b0, qi[RQ_LG-1:0] - rq_rp[RQ_LG-1:0]} < rq_n && d_lo <= rq_hi[qi] && rq_lo[qi] <= d_hi)
				wr_conflict = 1'b1;
	end
	reg  [1:0]          ar_lane;            // the AR being presented: its first word's lane, its words
	reg  [BCW:0]        ar_words;
	wire [BCW:0]        p1_words = n_split ? to4k[BCW:0] : n_beats;
	wire [BCW+2:0]      p1_sum = {{(BCW+1){1'b0}}, avs_address[1:0]} + {2'b00, p1_words} + 3'd3;
	wire [BCW:0]        p2_words = c_beats - c_len1;
	wire [BCW+2:0]      p2_sum = {2'b00, p2_words} + 3'd3;
	// the beat being handed out a word a clock (RREADY low meanwhile: readdatavalid cannot be stalled, R can)
	reg  [255:0]        rbuf;
	reg                 rbuf_v, rbuf_last;
	reg  [1:0]          r_lane;             // the next word's lane in rbuf
	reg  [BCW:0]        r_rem;              // words of the part still to hand out, this one included
	reg                 r_mid;              // a part is under way (r_lane / r_rem are its)
	wire                r_done = (r_rem == 1);
	wire                r_bend = r_done || (r_lane == 2'd3);
	assign axi_rready = !rbuf_v || r_bend;
	wire                r_hs = axi_rvalid & axi_rready;
	wire                r_emit = rbuf_v;
	wire                r_newpart = !r_mid || (r_emit && r_done);
	wire [RQ_LG-1:0]    r_head = (r_emit && r_done) ? rq_rp[RQ_LG-1:0] + 1'b1 : rq_rp[RQ_LG-1:0];
	wire                ar_hs = axi_arvalid & axi_arready;

	// S_IDLE acts on the decoded command (a write first)
	wire                go_wr = d_v && d_wr && d_beats != 0 && !axi_awvalid && !wr_conflict && wq_room;
	wire                go_rd = d_v && !go_wr && d_rd && d_beats != 0 && !rd_conflict && rq_room2;
	always @(posedge clk) begin
		d_addr <= avs_address; d_beats <= n_beats; d_split <= n_split;
		d_len1 <= n_split ? to4k[BCW:0] : n_beats;
		d_lo <= n_lo; d_hi <= n_hi;
		d_p1len <= p1_sum[BCW+2:2] - 1'b1;
		d_rd <= avs_read; d_wr <= avs_write;
		if (!rst_n) d_v <= 1'b0;
		else d_v <= (st == S_IDLE) && (avs_read || avs_write) && !go_wr && !go_rd;
	end

	// Avalon handshake: a read is taken with its last AR part's handshake, a write word when the beat buffer takes it
	assign avs_waitrequest = !( (st == S_RD && ar_hs && (!c_split || c_part2)) || w_take );

	always @(posedge clk) begin
		if (!rst_n) begin
			st <= S_IDLE;
			c_addr <= 32'd0; c_beats <= 0; c_len1 <= 0; c_split <= 1'b0; c_part2 <= 1'b0;
			axi_awaddr <= 32'd0; axi_awlen <= 8'd0; axi_awvalid <= 1'b0;
			axi_araddr <= 32'd0; axi_arlen <= 8'd0; axi_arvalid <= 1'b0;
			b_owed <= 8'd0; w_beat <= 0; aw_left <= 1'b0;
			rq_wp <= 0; rq_rp <= 0; r_lane <= 2'd0; r_rem <= 0; r_mid <= 1'b0;
			ar_lane <= 2'd0; ar_words <= 0; rbuf <= 256'd0; rbuf_v <= 1'b0; rbuf_last <= 1'b0;
			wbuf <= 256'd0; wstrb_r <= 32'd0; wacc <= 1'b0; wfull <= 1'b0; wlast_r <= 1'b0;
			avs_readdata <= 64'd0; avs_readdatavalid <= 1'b0; err <= 1'b0;
			wq_wp <= 0; wq_rp <= 0; c_lo <= 0; c_hi <= 0;
		end else begin
			// B: one AW part answered; the oldest write command leaves WQ with its last part's B
			b_owed <= b_owed + (aw_hs ? 8'd1 : 8'd0) - (b_hs ? 8'd1 : 8'd0);
			if (b_hs && axi_bresp != 2'b00) err <= 1'b1;
			if (b_hs) begin
				if (wq_parts[wq_head] <= 2'd1)
					wq_rp <= wq_rp + 1'b1;
				else
					wq_parts[wq_head] <= wq_parts[wq_head] - 2'd1;
			end

			// AW: the open write's parts, whatever state the W side has reached (the slave may take every W beat
			// before an AW: the Avalon side is then back in S_IDLE with an AW still owed)
			if (aw_hs) begin
				if (aw_left) begin
					// part 2 starts on the 4 KB boundary: lane 0
					aw_left <= 1'b0;
					axi_awaddr <= c_addr + {c_len1[BCW-1:0], 3'b000};
					axi_awlen <= p2_sum[BCW+2:2] - 1'b1;
				end else
					axi_awvalid <= 1'b0;
			end

			// R: in order; the held beat hands out one word a clock from its part's lane on, and the next beat is
			// taken in the clock its last word goes (a part's last word, or lane 3). err also flags an RLAST that
			// does not fall on the beat holding the part's last word.
			avs_readdatavalid <= r_emit;
			if (r_emit) begin
				case (r_lane)
					2'd0: avs_readdata <= rbuf[ 63:  0];
					2'd1: avs_readdata <= rbuf[127: 64];
					2'd2: avs_readdata <= rbuf[191:128];
					default: avs_readdata <= rbuf[255:192];
				endcase
				if (r_done) begin
					r_mid <= 1'b0;
					rq_rp <= rq_rp + 1'b1;
					if (!rbuf_last) err <= 1'b1;
				end else begin
					r_rem <= r_rem - 1'b1;
					r_lane <= r_lane + 2'd1;
					if (r_lane == 2'd3 && rbuf_last) err <= 1'b1;
				end
				if (r_bend) rbuf_v <= 1'b0;
			end
			if (r_hs) begin
				rbuf <= axi_rdata; rbuf_v <= 1'b1; rbuf_last <= axi_rlast;
				if (axi_rresp != 2'b00) err <= 1'b1;
				if (r_newpart) begin
					r_mid <= 1'b1;
					r_lane <= rq_lane[r_head];
					r_rem <= rq_words[r_head];
				end
			end

			// W: a word into its lane of the beat buffer (a fresh beat starts with no strobes); a closed beat waits on W
			if (w_take) begin
				case (w_lane)
					2'd0: wbuf[ 63:  0] <= avs_writedata;
					2'd1: wbuf[127: 64] <= avs_writedata;
					2'd2: wbuf[191:128] <= avs_writedata;
					default: wbuf[255:192] <= avs_writedata;
				endcase
				wstrb_r <= (wacc ? wstrb_r : 32'd0) | ({24'd0, avs_byteenable} << {w_lane, 3'b000});
				wfull <= w_close;
				wacc <= !w_close;
				wlast_r <= w_part_end;
				w_beat <= w_beat + 1'b1;
				if (w_beat + 1'b1 == c_beats)
					st <= S_IDLE;
			end else if (w_hs)
				wfull <= 1'b0;

			case (st)
			S_IDLE: begin
				// a write first (its burst is open on the Avalon side) unless a read of its blocks is still out; a read
				// unless a write to its blocks is still unanswered; from the decode stage's registers (d_*)
				if (go_wr) begin
					st <= S_WR;
					c_addr <= {d_addr, 3'b000};
					c_beats <= d_beats;
					c_split <= d_split;
					c_len1 <= d_len1;
					w_beat <= 0;
					axi_awaddr <= {d_addr[AW-1:2], 5'b00000};
					axi_awlen <= d_p1len[7:0];
					axi_awvalid <= 1'b1;
					aw_left <= d_split;
					wq_lo[wq_wp[WQ_LG-1:0]] <= d_lo;
					wq_hi[wq_wp[WQ_LG-1:0]] <= d_hi;
					wq_parts[wq_wp[WQ_LG-1:0]] <= d_split ? 2'd2 : 2'd1;
					wq_wp <= wq_wp + 1'b1;
				end else if (go_rd) begin
					st <= S_RD;
					c_addr <= {d_addr, 3'b000};
					c_beats <= d_beats;
					c_split <= d_split;
					c_len1 <= d_len1;
					c_part2 <= 1'b0;
					c_lo <= d_lo;
					c_hi <= d_hi;
					axi_araddr <= {d_addr[AW-1:2], 5'b00000};
					axi_arlen <= d_p1len[7:0];
					ar_lane <= d_addr[1:0];
					ar_words <= d_len1;
					axi_arvalid <= 1'b1;
				end
			end
			S_RD: begin
				if (ar_hs) begin
					rq_lane[rq_wp[RQ_LG-1:0]] <= ar_lane;
					rq_words[rq_wp[RQ_LG-1:0]] <= ar_words;
					rq_lo[rq_wp[RQ_LG-1:0]] <= c_lo;
					rq_hi[rq_wp[RQ_LG-1:0]] <= c_hi;
					rq_wp <= rq_wp + 1'b1;
					if (c_split && !c_part2) begin
						// part 2 starts on the 4 KB boundary: lane 0
						c_part2 <= 1'b1;
						axi_araddr <= c_addr + {c_len1[BCW-1:0], 3'b000};
						axi_arlen <= p2_sum[BCW+2:2] - 1'b1;
						ar_lane <= 2'd0;
						ar_words <= p2_words;
					end else begin
						axi_arvalid <= 1'b0;
						st <= S_IDLE;
					end
				end
			end
			S_WR: ;                     // the words are taken above (w_take); the last one returns to S_IDLE
			default: st <= S_IDLE;
			endcase
		end
	end
endmodule
`default_nettype wire
