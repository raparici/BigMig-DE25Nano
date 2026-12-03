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

// Read-ahead for ascal's HPS-DDR reads (the RTG surface, Main's console)
//
// The HPS memory controller has no priorities, so under heavy CPU traffic the scan-out's reads can
// be late by more than a line; ascal itself fetches only two bursts ahead.  This module reads ahead:
//   - a ring of 2^SLOT_W 16-beat bursts is kept filled from the address ascal will ask for next, up to
//     OUT_MAX reads in flight (the F2SDRAM port needs qsys_patches/f2sdram_read_acceptance.sh for more
//     than one);
//   - a read at the expected address is served from the ring (hit); a 16-byte aligned read inside what
//     the stream already requested, at most one slot behind the cursor, re-points the delivery cursor
//     (strides that are not a multiple of 256); any other address restarts the stream (beats still due
//     for the old one are dropped by generation);
//   - writes and reads of another length pass through and forget the stream; so do STALE_T clocks
//     without a read, so the ring never serves data read long ago;
//   - a slot's burst never crosses a 4 KB boundary (AXI's rule): such a slot goes out as two commands.
// Downstream sees a well-behaved Avalon master: a refused command is held until taken, and a write
// burst is never interleaved.  EN = 0 builds a wire.  Every register has a reset (the ring RAM
// excepted); no initialised block-locals; every net is declared before its first use.

module bm25_fb_prefetch #(
	parameter          EN      = 1,
	parameter          SLOT_W  = 9,          // ring of 2^SLOT_W bursts of 16 beats (9: 512 x 256 B = 128 KB)
	parameter          OUT_MAX = 12,         // read commands in flight downstream, at most 15
	parameter [13:0]   STALE_T = 14'd16383   // clocks with no read taken before the ring is forgotten (164 us)
) (
	input              clk,
	input              rst_n,

	// upstream: the router's HPS side (absolute byte address)
	input       [31:0] u_address,
	input        [4:0] u_burstcount,
	input              u_read,
	input              u_write,
	input      [127:0] u_writedata,
	input       [15:0] u_byteenable,
	output             u_waitrequest,
	output     [127:0] u_readdata,
	output             u_readdatavalid,

	// downstream: de25_fbram_alsa's master A (fb_ram, f2sdram)
	output      [31:0] d_address,
	output       [4:0] d_burstcount,
	output             d_read,
	output             d_write,
	output     [127:0] d_writedata,
	output      [15:0] d_byteenable,
	input              d_waitrequest,
	input      [127:0] d_readdata,
	input              d_readdatavalid
);

generate
if (EN == 0) begin : g_wire
	assign d_address       = u_address;
	assign d_burstcount    = u_burstcount;
	assign d_read          = u_read;
	assign d_write         = u_write;
	assign d_writedata     = u_writedata;
	assign d_byteenable    = u_byteenable;
	assign u_waitrequest   = d_waitrequest;
	assign u_readdata      = d_readdata;
	assign u_readdatavalid = d_readdatavalid;
end
else begin : g_pf
	localparam [19:0]  SLOTS_N = 20'd1 << SLOT_W;    // ring slots, at the width of the slot counters
	localparam [4:0]   OUT_N   = OUT_MAX;            // ... and at the in-flight count's
	localparam integer RAW   = SLOT_W + 4;            // ring word address: {slot, beat}
	localparam [1:0]   P_NONE = 2'd0, P_PF = 2'd1, P_UP = 2'd2;
	localparam         K_RING = 1'b0, K_PT = 1'b1;

	// ---- state ----
	reg         [7:0] gen;          // stream generation: ring beats of an older one are dropped
	reg               act;          // a stream is live: slot n of the ring is base + 256 n
	reg        [31:0] base;
	reg        [23:0] cur_b;        // the next beat to hand to ascal (the ring is beat-addressed)
	reg        [19:0] iss_n;        // slots requested downstream
	reg        [23:0] wr_b;         // beats written into the ring (this generation)
	reg         [1:0] acc;          // ascal's read commands taken and not yet delivered (ascal keeps two at most)
	reg         [3:0] dl_k;         // beats of ascal's current command handed over
	reg        [31:0] exp_a;        // the address of the read a hit must have
	reg               dl_v;         // a ring beat was read last clock: r_q is ascal's this clock
	reg        [13:0] idle_t;
	reg         [1:0] pres_q;       // the command presented last clock and refused: presented again
	reg         [4:0] wr_left;      // beats of an upstream write burst still to pass
	reg         [9:0] pt_owed;      // pass-through read beats owed to ascal
	reg               sp_h;         // the slot iss_n crosses 4 KB and its first part is out: the second is next
	// downstream read commands in flight, in order: {kind, generation, beats due} (OUT_MAX prefetches + ascal's two
	// pass-through reads at most: 16 deep)
	reg               fq_k [0:15];
	reg         [7:0] fq_g [0:15];
	reg         [4:0] fq_l [0:15];
	reg         [3:0] fq_h, fq_t;
	reg         [4:0] fq_n;
	// the ring: simple dual port, registered read
	reg       [127:0] ring [0:(1<<RAW)-1];
	reg       [127:0] r_q;

	// ---- upstream command ----
	wire        pf_cmd    = u_read && !u_write && (u_burstcount == 5'd16);
	wire        up_pt     = u_write || (u_read && !pf_cmd);
	wire        hit       = act && (u_address == exp_a);
	// a read that is not the next burst but lies in what this stream has already asked for (the next line
	// of a surface whose stride is not a multiple of 256) re-points the delivery cursor: no restart, no refetch
	wire [31:0] off_a     = u_address - base;
	wire [23:0] off_b     = off_a[27:4];
	wire        near_ok   = act && (u_address[3:0] == 4'd0) && (u_address >= base) && (off_a[31:28] == 4'd0)
	                        && (off_b + 24'd16 >= cur_b) && (off_b < {iss_n, 4'd0});
	wire        quiet     = (pt_owed == 10'd0) && (wr_left == 5'd0);
	wire        can_hit   = pf_cmd && hit && (acc != 2'd2) && quiet;
	wire        can_near  = pf_cmd && !hit && near_ok && (acc == 2'd0) && quiet && (pres_q == P_NONE);
	wire        can_rst   = pf_cmd && !hit && !near_ok && (acc == 2'd0) && quiet && (pres_q == P_NONE);
	wire        take_pf   = can_hit || can_rst || can_near;

	// ---- downstream presenter ----
	wire [19:0] ahead     = iss_n - cur_b[23:4];
	// (never in a restart's clock: refused, the command would be held with the NEW stream's address -- Avalon's rule)
	wire        pf_want   = act && (ahead < SLOTS_N - 20'd2) && (fq_n < OUT_N) && (wr_left == 5'd0) && !can_rst;
	wire        up_want   = up_pt && (u_write || ((acc == 2'd0) && !dl_v));
	wire  [1:0] pres      = (pres_q != P_NONE)  ? pres_q :
	                        (wr_left != 5'd0)   ? (u_write ? P_UP : P_NONE) :
	                        up_want             ? P_UP :
	                        pf_want             ? P_PF : P_NONE;
	wire        d_acc     = (pres != P_NONE) && !d_waitrequest;
	wire        rd_acc    = d_acc && ((pres == P_PF) || !u_write);   // a read command taken downstream
	wire [31:0] pf_addr   = base + {4'd0, iss_n, 8'h00};
	// a slot's burst never crosses a 4 KB boundary (the F2SDRAM path does not split it): such a slot goes
	// out as two commands, up to the boundary and from it; the beats return in order, so the ring takes
	// them as one burst
	wire        pf_cross  = (pf_addr[11:8] == 4'hF) && (pf_addr[7:4] != 4'h0);
	wire  [4:0] pf_b1     = 5'd16 - {1'b0, pf_addr[7:4]};               // beats up to the boundary (1..15)
	wire [31:0] pf_a      = sp_h ? {pf_addr[31:12] + 20'd1, 12'h000} : pf_addr;
	wire  [4:0] pf_bc     = !pf_cross ? 5'd16 : (sp_h ? {1'b0, pf_addr[7:4]} : pf_b1);

	assign d_read       = (pres == P_PF) || ((pres == P_UP) && u_read && !u_write);
	assign d_write      = (pres == P_UP) && u_write;
	assign d_address    = (pres == P_PF) ? pf_a : u_address;
	assign d_burstcount = (pres == P_PF) ? pf_bc : u_burstcount;
	assign d_writedata  = u_writedata;
	assign d_byteenable = (pres == P_PF) ? 16'hFFFF : u_byteenable;

	assign u_waitrequest = up_pt ? !((pres == P_UP) && !d_waitrequest) : !take_pf;

	// ---- read beats coming back ----
	wire        rv        = d_readdatavalid && (fq_n != 5'd0);
	wire        rv_ring   = rv && (fq_k[fq_h] == K_RING) && (fq_g[fq_h] == gen);
	wire        rv_pt     = rv && (fq_k[fq_h] == K_PT);
	wire [RAW-1:0] w_addr = wr_b[RAW-1:0];

	// ---- delivery from the ring ----
	wire [23:0] want_b    = cur_b;
	wire        dl_go     = (acc != 2'd0) && (want_b < wr_b);
	wire [RAW-1:0] r_addr = cur_b[RAW-1:0];
	wire        slot_done = dl_go && (dl_k == 4'd15);   // ascal's command complete

	assign u_readdata      = dl_v ? r_q : d_readdata;
	assign u_readdatavalid = dl_v || rv_pt;

	always @(posedge clk) begin
		if (rv_ring) ring[w_addr] <= d_readdata;
		r_q <= ring[r_addr];
	end

	integer i;
	always @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			gen       <= 8'd0;
			act       <= 1'b0;
			base      <= 32'd0;
			cur_b     <= 24'd0;
			iss_n     <= 20'd0;
			wr_b      <= 24'd0;
			acc       <= 2'd0;
			dl_k      <= 4'd0;
			exp_a     <= 32'd0;
			dl_v      <= 1'b0;
			idle_t    <= 14'd0;
			pres_q    <= P_NONE;
			wr_left   <= 5'd0;
			pt_owed   <= 10'd0;
			sp_h      <= 1'b0;
			fq_h      <= 4'd0;
			fq_t      <= 4'd0;
			fq_n      <= 5'd0;
			for (i = 0; i < 16; i = i + 1) begin
				fq_k[i] <= K_RING;
				fq_g[i] <= 8'd0;
				fq_l[i] <= 5'd0;
			end
		end
		else begin
			// the presenter: a refused command stays (Avalon), a taken one frees the port
			pres_q <= d_waitrequest ? pres : P_NONE;

			// an upstream write burst passing through
			if (d_acc && (pres == P_UP) && u_write) begin
				if (wr_left == 5'd0) wr_left <= (u_burstcount > 5'd1) ? u_burstcount - 5'd1 : 5'd0;
				else                 wr_left <= wr_left - 5'd1;
			end

			// the in-flight queue: push a read command taken downstream, pop a command whose last beat came back
			if (rd_acc) begin
				fq_k[fq_t] <= (pres == P_PF) ? K_RING : K_PT;
				fq_g[fq_t] <= gen;
				fq_l[fq_t] <= (pres == P_PF) ? pf_bc : u_burstcount;
				fq_t       <= fq_t + 4'd1;
			end
			if (rv) begin
				if (fq_l[fq_h] == 5'd1) fq_h <= fq_h + 4'd1;
				else                    fq_l[fq_h] <= fq_l[fq_h] - 5'd1;
			end
			fq_n <= fq_n + (rd_acc ? 5'd1 : 5'd0) - ((rv && fq_l[fq_h] == 5'd1) ? 5'd1 : 5'd0);

			// pass-through read beats owed to ascal
			pt_owed <= pt_owed + ((rd_acc && pres == P_UP) ? {5'd0, u_burstcount} : 10'd0) - (rv_pt ? 10'd1 : 10'd0);

			// the ring: beats in, beats out
			if (rv_ring) wr_b <= wr_b + 24'd1;
			dl_v <= dl_go;
			if (dl_go) begin
				cur_b <= cur_b + 24'd1;
				dl_k  <= dl_k + 4'd1;
			end
			if (rd_acc && pres == P_PF) begin
				if (pf_cross && !sp_h) sp_h <= 1'b1;                       // the first part out, the second next
				else begin
					sp_h  <= 1'b0;
					iss_n <= iss_n + 20'd1;
				end
			end

			// ascal's commands
			acc <= acc + (take_pf ? 2'd1 : 2'd0) - (slot_done ? 2'd1 : 2'd0);
			if (can_hit) begin
				exp_a <= exp_a + 32'd256;
			end
			if (can_near) begin
				// the same stream, the cursor moved (acc is 0: nothing is in delivery)
				cur_b <= off_b;
				dl_k  <= 4'd0;
				exp_a <= u_address + 32'd256;
				acc   <= 2'd1;
			end
			if (can_rst) begin
				// a new stream at ascal's address (acc is 0 and nothing is in delivery: the counters restart)
				gen       <= gen + 8'd1;
				act       <= 1'b1;
				base      <= u_address;
				exp_a     <= u_address + 32'd256;
				cur_b     <= 24'd0;
				iss_n     <= 20'd0;
				wr_b      <= 24'd0;
				dl_k      <= 4'd0;
				acc       <= 2'd1;
				sp_h      <= 1'b0;
			end

			// a command passed through forgets the stream (a write may change what the ring holds)
			if (d_acc && pres == P_UP) act <= 1'b0;

			// nothing read for STALE_T clocks: forget the stream (the next read restarts it)
			if (!act || take_pf || acc != 2'd0) idle_t <= 14'd0;
			else if (idle_t == STALE_T) begin
				act     <= 1'b0;
				idle_t  <= 14'd0;
			end
			else idle_t <= idle_t + 14'd1;
		end
	end
end
endgenerate

endmodule
