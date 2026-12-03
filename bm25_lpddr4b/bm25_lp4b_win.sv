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

// A 64 MB window of the fabric LPDDR4B for the HPS, behind the LW bridge
// (LW 0x0400_0000-0x07FF_FFFF = HPS 0x2400_0000-0x27FF_FFFF -> LPDDR4B 0x0000_0000-0x03FF_FFFF)
//
// Used by Main's screenshot (ascal's buffer lives here) and for memory tests from Linux.
// One 32-bit access at a time, as the LW periph issues them:
//   read:  one 2-beat (32-byte, aligned) Avalon read; the word is picked from the beat its address falls in.
//   write: one 2-beat write whose byteenables select only the word's bytes; answered only once the EMIF
//          has answered it on B (ticket = wr_issued at its first beat; B is in order), so a following
//          read cannot overtake it (AXI orders nothing between its read and write channels).
// It never hangs the LW bridge: with LPDDR4B down a request is answered at once (0xDEAD0000); one that
// takes 2^TIMEOUT_LOG2 cycles is answered with 0xDEAD10CC while the transaction finishes in the
// background, and until it has, further requests get 0xDEAD57CC.
// Byte order: little-endian end to end (the first byte at an address is bits [7:0] of beat 0).
// Every register has a reset; no initialised block-locals.

module bm25_lp4b_win #(
	parameter TIMEOUT_LOG2 = 16                 // 655 us at 100 MHz
) (
	input              clk,
	input              rst_n,
	input              lp_ready,

	// from de25_lw_regs: one-cycle strobes, answered by one done strobe
	input              req_read,
	input              req_write,
	input       [25:2] req_addr,
	input       [31:0] req_wdata,
	input        [3:0] req_wstrb,
	output reg         done,
	output reg  [31:0] rdata,

	// Avalon master (bm25_lp4b_arb W)
	output      [29:0] m_address,
	output       [4:0] m_burstcount,
	output reg         m_read,
	output reg         m_write,
	output reg [127:0] m_writedata,
	output reg  [15:0] m_byteenable,
	input              m_waitrequest,
	input              m_readdatavalid,
	input      [127:0] m_readdata,
	input        [7:0] wr_issued,
	input        [7:0] wr_done,

	output reg         timeouts,                // sticky: a request was answered by the timeout
	output reg         busy                     // a transaction is in flight (answered or not)
);

localparam [2:0] S_IDLE  = 3'd0,
                 S_RCMD  = 3'd1,                // m_read until taken
                 S_RDATA = 3'd2,                // the two beats
                 S_WB0   = 3'd3,                // m_write, beat 0, until taken
                 S_WB1   = 3'd4,                // beat 1
                 S_WDRN  = 3'd5;                // wait for B to reach the ticket

reg  [2:0] state;
reg [25:2] addr;
reg  [3:0] wstrb;
reg        answered;                            // the requester already has its done (timeout)
reg        beat;                                // read: which beat comes next
reg  [7:0] ticket;                              // write: wr_done once B has answered it
reg [TIMEOUT_LOG2-1:0] tmo;
wire [7:0] tdiff = wr_done - ticket;            // >= 0 (bit 7 clear): reached

assign m_address    = {4'd0, addr[25:5], 5'd0};
assign m_burstcount = 5'd2;

wire [15:0] be_word = {12'd0, wstrb} << {addr[3:2], 2'b00};
wire        tmo_hit = &tmo;

always @(posedge clk or negedge rst_n) begin
	if (!rst_n) begin
		state        <= S_IDLE;
		addr         <= 24'd0;
		wstrb        <= 4'd0;
		answered     <= 1'b0;
		beat         <= 1'b0;
		ticket       <= 8'd0;
		tmo          <= {TIMEOUT_LOG2{1'b0}};
		done         <= 1'b0;
		rdata        <= 32'd0;
		m_read       <= 1'b0;
		m_write      <= 1'b0;
		m_writedata  <= 128'd0;
		m_byteenable <= 16'd0;
		timeouts     <= 1'b0;
		busy         <= 1'b0;
	end
	else begin
		done <= 1'b0;

		// a request while one is still finishing (after a timeout), or with LPDDR4B down: answered at once
		if ((req_read || req_write) && (state != S_IDLE || !lp_ready)) begin
			done  <= 1'b1;
			rdata <= (state != S_IDLE) ? 32'hDEAD57CC : 32'hDEAD0000;
		end

		if (state == S_IDLE) begin
			tmo      <= {TIMEOUT_LOG2{1'b0}};
			answered <= 1'b0;
			busy     <= 1'b0;
		end
		else begin
			tmo <= tmo + {{(TIMEOUT_LOG2-1){1'b0}}, 1'b1};
			if (tmo_hit && !answered) begin
				done     <= 1'b1;
				rdata    <= 32'hDEAD10CC;
				answered <= 1'b1;
				timeouts <= 1'b1;
			end
		end

		case (state)
			S_IDLE:
				if (lp_ready && req_read) begin
					addr   <= req_addr;
					m_read <= 1'b1;
					beat   <= 1'b0;
					busy   <= 1'b1;
					state  <= S_RCMD;
				end
				else if (lp_ready && req_write) begin
					addr         <= req_addr;
					wstrb        <= req_wstrb;
					m_write      <= 1'b1;
					m_writedata  <= {4{req_wdata}};
					m_byteenable <= req_addr[4] ? 16'd0 : ({12'd0, req_wstrb} << {req_addr[3:2], 2'b00});
					busy         <= 1'b1;
					state        <= S_WB0;
				end

			S_RCMD:
				if (!m_waitrequest) begin
					m_read <= 1'b0;
					state  <= S_RDATA;
				end

			S_RDATA:
				if (m_readdatavalid) begin
					if (beat == addr[4] && !answered) begin
						rdata <= m_readdata[{addr[3:2], 5'd0} +: 32];
						done  <= 1'b1;
					end
					beat <= 1'b1;
					if (beat) state <= S_IDLE;
				end

			S_WB0:
				if (!m_waitrequest) begin                // the converter counts this burst now
					ticket       <= wr_issued + 8'd1;
					m_byteenable <= addr[4] ? be_word : 16'd0;
					state        <= S_WB1;
				end

			S_WB1:
				if (!m_waitrequest) begin
					m_write      <= 1'b0;
					m_byteenable <= 16'd0;
					state        <= S_WDRN;
				end

			S_WDRN:
				if (!tdiff[7]) begin
					if (!answered) done <= 1'b1;
					state <= S_IDLE;
				end

			default: state <= S_IDLE;
		endcase
	end
end

endmodule
