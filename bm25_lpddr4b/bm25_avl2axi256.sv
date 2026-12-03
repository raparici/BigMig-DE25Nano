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

// ascal's Avalon-MM (128-bit, 16-beat bursts) onto the LPDDR4B EMIF's 256-bit AXI4 mainband
//
// ascal only issues bursts of BLEN = 16 beats, and its own buffer (the only thing routed here) is laid
// out in 256-byte units, so every burst starts 256-byte aligned.  On those two facts:
//   writes: the first beat issues AW (len = beats/2 - 1, 32-byte INCR); beats are packed in pairs, the
//           even one in the low half, each pair one W beat, WLAST on the last.  W may run ahead of AW.
//           B responses are taken and counted (BREADY high).
//   reads:  one AR per command; each R beat becomes two Avalon beats, low half first, RREADY low while
//           the high half waits (readdatavalid cannot be stalled).  One AXI ID: reads return in order.
// An odd beat count or a misaligned start would break the packing; the router sends nothing else here.
// Every register has a reset (Agilex ignores power-up values); no initialised block-locals.
//   wr_issued / wr_done: write bursts taken (at their first Avalon beat) and answered on B, both
//           wrapping; B returns in order, so write n is complete once wr_done reaches n.  A master that
//           must read back its own write (bm25_lp4b_win.sv) waits for that, since AXI orders nothing
//           between its read and write channels.
//   err:    sticky, a B or R response that was not OKAY.

module bm25_avl2axi256 (
	input              clk,
	input              rst_n,

	// Avalon-MM slave
	input       [29:0] avs_address,       // byte address in the LPDDR4B
	input        [4:0] avs_burstcount,    // beats (16)
	input              avs_read,
	input              avs_write,
	input      [127:0] avs_writedata,
	input       [15:0] avs_byteenable,
	output             avs_waitrequest,
	output reg [127:0] avs_readdata,
	output reg         avs_readdatavalid,

	output reg   [7:0] wr_issued,
	output reg   [7:0] wr_done,
	output reg         err,

	// AXI4 master (ID, size, burst, lock, cache, prot, qos, user tied at the instance)
	output reg  [29:0] axi_awaddr,
	output reg   [7:0] axi_awlen,
	output reg         axi_awvalid,
	input              axi_awready,
	output reg [255:0] axi_wdata,
	output reg  [31:0] axi_wstrb,
	output reg         axi_wlast,
	output reg         axi_wvalid,
	input              axi_wready,
	input        [1:0] axi_bresp,
	input              axi_bvalid,
	output             axi_bready,
	output reg  [29:0] axi_araddr,
	output reg   [7:0] axi_arlen,
	output reg         axi_arvalid,
	input              axi_arready,
	input      [255:0] axi_rdata,
	input        [1:0] axi_rresp,
	input              axi_rlast,
	input              axi_rvalid,
	output             axi_rready
);

assign axi_bready = 1'b1;

// ---- writes ----
reg         wr_active;          // inside a burst
reg   [4:0] wr_cnt;             // beats taken in this burst
reg   [4:0] wr_total;
reg         lo_full;
reg [127:0] lo_data;
reg  [15:0] lo_be;

wire aw_free   = !axi_awvalid || axi_awready;
wire w_free    = !axi_wvalid  || axi_wready;
wire beat_odd  = wr_active && wr_cnt[0];
wire w_take    = avs_write && (beat_odd ? w_free : (!lo_full && (wr_active || aw_free)));

// ---- reads ----
reg         hi_pending;
reg [127:0] hi_data;
wire ar_free  = !axi_arvalid || axi_arready;
wire r_take   = avs_read && !avs_write && !wr_active && ar_free;

assign axi_rready      = !hi_pending;
assign avs_waitrequest = avs_write ? !w_take : (avs_read ? !r_take : 1'b0);

always @(posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		wr_active         <= 1'b0;
		wr_cnt            <= 5'd0;
		wr_total          <= 5'd0;
		lo_full           <= 1'b0;
		lo_data           <= 128'd0;
		lo_be             <= 16'd0;
		axi_awaddr        <= 30'd0;
		axi_awlen         <= 8'd0;
		axi_awvalid       <= 1'b0;
		axi_wdata         <= 256'd0;
		axi_wstrb         <= 32'd0;
		axi_wlast         <= 1'b0;
		axi_wvalid        <= 1'b0;
		axi_araddr        <= 30'd0;
		axi_arlen         <= 8'd0;
		axi_arvalid       <= 1'b0;
		hi_pending        <= 1'b0;
		hi_data           <= 128'd0;
		avs_readdata      <= 128'd0;
		avs_readdatavalid <= 1'b0;
		wr_issued         <= 8'd0;
		wr_done           <= 8'd0;
		err               <= 1'b0;
	end
	else begin
		if (w_take && !beat_odd && !wr_active) wr_issued <= wr_issued + 8'd1;
		if (axi_bvalid)                        wr_done   <= wr_done + 8'd1;
		if ((axi_bvalid && axi_bresp != 2'b00) || (axi_rvalid && axi_rready && axi_rresp != 2'b00)) err <= 1'b1;

		// the channels' own handshakes first; a new command below may set them again in the same cycle
		if (axi_awvalid && axi_awready) axi_awvalid <= 1'b0;
		if (axi_wvalid  && axi_wready)  axi_wvalid  <= 1'b0;
		if (axi_arvalid && axi_arready) axi_arvalid <= 1'b0;

		if (w_take) begin
			if (!beat_odd) begin
				if (!wr_active) begin
					axi_awaddr  <= avs_address;
					axi_awlen   <= {4'd0, avs_burstcount[4:1]} - 8'd1;
					axi_awvalid <= 1'b1;
					wr_active   <= 1'b1;
					wr_total    <= avs_burstcount;
					wr_cnt      <= 5'd1;
				end
				else
					wr_cnt <= wr_cnt + 5'd1;
				lo_data <= avs_writedata;
				lo_be   <= avs_byteenable;
				lo_full <= 1'b1;
			end
			else begin
				axi_wdata  <= {avs_writedata, lo_data};
				axi_wstrb  <= {avs_byteenable, lo_be};
				axi_wlast  <= (wr_cnt + 5'd1 == wr_total);
				axi_wvalid <= 1'b1;
				lo_full    <= 1'b0;
				wr_cnt     <= wr_cnt + 5'd1;
				if (wr_cnt + 5'd1 == wr_total) wr_active <= 1'b0;
			end
		end

		if (r_take) begin
			axi_araddr  <= avs_address;
			axi_arlen   <= {4'd0, avs_burstcount[4:1]} - 8'd1;
			axi_arvalid <= 1'b1;
		end

		// the read data: a 256-bit beat in, two 128-bit beats out, low half first
		if (axi_rvalid && axi_rready) begin
			avs_readdata      <= axi_rdata[127:0];
			avs_readdatavalid <= 1'b1;
			hi_data           <= axi_rdata[255:128];
			hi_pending        <= 1'b1;
		end
		else if (hi_pending) begin
			avs_readdata      <= hi_data;
			avs_readdatavalid <= 1'b1;
			hi_pending        <= 1'b0;
		end
		else
			avs_readdatavalid <= 1'b0;
	end
end

endmodule
