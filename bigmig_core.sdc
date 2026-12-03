#============================================================================
#  Copyright 2026 Ruben Aparicio (@raparici)
#
#  This program is free software: you can redistribute it and/or modify it under the terms of
#  the GNU General Public License as published by the Free Software Foundation, either version 3
#  of the License, or (at your option) any later version.
#
#  This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
#  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
#  See the GNU General Public License for more details.
#
#  You should have received a copy of the GNU General Public License along with this program.
#  If not, see <https://www.gnu.org/licenses/>.
#============================================================================

# Copyright 2026 Ruben Aparicio
#
# This file is part of BigMig
#
# BigMig is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 3 of the License, or
# (at your option) any later version.
#
# BigMig is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# The BigMig core's timing constraints on the DE25-Nano. Listed in the qsf BEFORE async_clocks.sdc (which must stay last).
#
# Carried from the DE10 BigMig core's constraints, re-rooted to this design:
#  - hierarchy: the top instantiates `emu u_emu`, so emu| becomes u_emu|;
#  - clocks: the seam's AXI clock is the h2f bridge clock, pll_inst|iopll_0_outclk0 (100 MHz); the Amiga clocks are
#    lab_pal_pll's outclk0 (clk_114, 113.5 MHz) and outclk1 (clk_sys, 28.375 MHz), and lab_ntsc_pll's for NTSC;
#  - no derive_pll_clocks / derive_clock_uncertainty: Quartus Pro does both itself;
#  - no ascal multicycles: ascal runs on the AV_PLL's clock, already cut from the emu's by async_clocks.sdc;
#  - no soft-CPU lines: BigMig has no soft CPU.
# async_clocks.sdc puts the 100 MHz and the emu-PLL clocks in asynchronous groups, which outrank set_max_delay: the
# set_net_delay bounds below are what actually bound the seam's CDC payload. Check them in the STA net-delay report.
#
# THE cp_* FALSE PATH BELOW IS LEGAL ONLY IF clk_sys's NEGEDGE COINCIDES WITH A clk_114 POSEDGE (same VCO, 4:1).
#   lab_pal_pll (de25/ip/de25_plls.tcl) feeds both outputs from ONE VCO, phase 0, 50 % duty from even dividers:
#   outclk_0 = clk_114 (113.50064 MHz), outclk_1 = clk_sys (28.37516 MHz), exactly 4:1. So both clocks share edge 0
#   and clk_sys's negedge lands exactly on clk_114's 3rd posedge of the period. lab_ntsc_pll keeps the same relation
#   (see the end of this file). A change to either PLL must keep it.

# ---------------------------------------------------------------------------------------------
# The chip bus: chipset -> ram1 multicycles, ram1 <-> seam bridge
# ---------------------------------------------------------------------------------------------

set_multicycle_path -from {u_emu|amiga_clk|cck*} -to {u_emu|ram1|*} -setup 2
set_multicycle_path -from {u_emu|amiga_clk|cck*} -to {u_emu|ram1|*} -hold 1
set_multicycle_path -from {u_emu|minimig|*} -to {u_emu|ram1|*} -setup 2
set_multicycle_path -from {u_emu|minimig|*} -to {u_emu|ram1|*} -hold 1

# chip_write_retry samples the SAME chip-data bus as ram1 (stable for a full 7M period), so it needs the SAME
# multicycle 2. Applied only while the buffer has registers (bypassed, as in the default build, the fitter drops it).
if {[get_collection_size [get_registers -nowarn {u_emu|u_chip_write_retry|*}]] > 0} {
set_multicycle_path -from {u_emu|amiga_clk|cck*} -to {u_emu|u_chip_write_retry|*} -setup 2
set_multicycle_path -from {u_emu|amiga_clk|cck*} -to {u_emu|u_chip_write_retry|*} -hold 1
set_multicycle_path -from {u_emu|minimig|*}      -to {u_emu|u_chip_write_retry|*} -setup 2
set_multicycle_path -from {u_emu|minimig|*}      -to {u_emu|u_chip_write_retry|*} -hold 1
}

# ram1 (clk_114) <-> hybrid bridge (negedge clk_sys). The PLL makes clk_sys edges COINCIDE with clk_114 posedges
# (same VCO, 4:1), so the analyser sees a near-zero single-cycle relationship across this interface.
#
# ram1 -> bridge: held-LEVEL handshakes polled by the bridge FSM (one-poll-late is protocol-absorbed) and the
# 16-bit cpuRD bus is re-captured one negedge AFTER ramready (bridge VB_CAP stage). Multicycle setup 2 = one full
# clk_sys window (a 35 ns bound keeps the router honest -- deliberately NOT a false path); hold stays at the
# coincident edge.
set_multicycle_path -from {u_emu|ram1|*} -to {u_emu|u_hybrid_bridge|*} -setup 2
set_multicycle_path -from {u_emu|ram1|*} -to {u_emu|u_hybrid_bridge|*} -hold 1
# bridge cp_* -> ram1: the payload registers (cp_addr/cp_wdata/cp_state/cp_u/
# cp_l) latch one negedge BEFORE cp_cs arms (bridge VB_REQ arm pass), so every
# ram1-side sample sees a payload that has been stable >= 4 clk_114 cycles, and
# cp_cs itself is a held level whose one-cycle sampling skew only shifts the
# poll. Ordering is by CONSTRUCTION, hence a full false path (setup AND the
# failing coincident-edge hold). cp_wdata is a dedicated register precisely so
# this pattern cannot catch the wd_r/chip_din chip-bus datapath.
# (The clock relation this rests on: see the header.)
set_false_path -from {u_emu|u_hybrid_bridge|cp_*} -to {u_emu|ram1|*}

set_false_path -from {u_emu|minimig|USERIO1|cpu_config*}
set_false_path -from {u_emu|minimig|USERIO1|ide_config*}
set_false_path -from {u_emu|minimig|USERIO1|bootrom}
set_false_path -from {u_emu|minimig|CPU1|halt}

#these constraints aren't really correct, but help fitting.
#28MHz pixel clock might be affected when scandoubler fx is used.
# Applied only while the scandoubler's Hq2x exists (`define BIGMIG_SCANDOUBLER; not in the default build).
if {[get_collection_size [get_registers -nowarn {*Hq2x*}]] > 0} {
set_multicycle_path -to {*Hq2x*} -setup 2
set_multicycle_path -to {*Hq2x*} -hold 1
}

# ---------------------------------------------------------------------------------------------
# The seam's clock-domain crossings (AXI clock <-> chip clock)
# ---------------------------------------------------------------------------------------------

set AXI_PERIOD  10.0    ;# bridge clock 100 MHz -> AXI-domain launch (AXI->SYNC payload)
set SYNC_PERIOD 35.0    ;# clk_sys ~28.4 MHz   -> chip-domain launch (SYNC->AXI readback)

# 1. seam_engine REQ/ACK toggle handshake (the primary seam CDC): 1-bit Gray toggles into a
#    2-FF chain, metastability-safe by construction -> false path launch -> first FF.
set_false_path -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|req_tgl}] \
               -to   [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|req_sync[0]}]
set_false_path -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|done_tgl_sync}] \
               -to   [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|done_sync[0]}]

# 2. seam_engine PAYLOAD buses (qualified by the toggles): bound the per-bit skew to one AXI
#    launch period so no torn value can be captured.
set_max_delay -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|live_addr[*] \
                                    u_emu|u_axi_seam_slave|u_seam_engine|live_wdata[*] \
                                    u_emu|u_axi_seam_slave|u_seam_engine|live_ctrl[*]}] \
              -to   [get_clocks {u_emu|pll|lab_pal_pll_outclk* u_emu|pll_ntsc|lab_ntsc_pll_outclk*}] $AXI_PERIOD

# Read data returns SYNC->AXI, qualified by done_tgl: ONE *AXI* period, not one SYNC period (the capture happens
# 2-3 AXI clocks after done_tgl toggles). readdata_hi_sync / rdhi_axi are seam_engine.v's names for the longword's
# high word and its AXI copy (bounded here and in the net-delay lines below).
set_max_delay -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|readdata_sync[*] \
                                    u_emu|u_axi_seam_slave|u_seam_engine|readdata_hi_sync[*]}] \
              -to   [get_clocks {pll_inst|iopll_0_outclk0}] $AXI_PERIOD

# 3. axi_seam_slave cerr resync (bridge sticky DTACK-timeout -> AXI): false path to first FF.
set_false_path -from [get_registers {u_emu|u_hybrid_bridge|cerr}] \
               -to   [get_registers {u_emu|u_axi_seam_slave|cerr_sync[0]}]

# 4. seam soft-reset resync (stretched REG_OVL[1], AXI -> chip clk), three 2-FF sinks.
set_false_path -from [get_registers {u_emu|u_axi_seam_slave|srst_lvl}] \
               -to   [get_registers {u_emu|u_hybrid_bridge|srst_sync[0] \
                                     u_emu|u_axi_seam_slave|u_seam_engine|srst_sync[0] \
                                     u_emu|u_axi_seam_slave|crst_sync[0]}]

# 5. seam_ipl IPL / reset_n resync (Paula, chip clk -> AXI): irq word skew bounded to one AXI period (the RTL
#    publishes IPL only after two equal AXI samples).
set_max_delay -from [get_registers {u_emu|u_axi_seam_slave|u_seam_ipl|ipl_src[*]}] \
              -to   [get_clocks {pll_inst|iopll_0_outclk0}] $AXI_PERIOD

# rst_s is a genuine single-bit level (cannot tear): a false path.
set_false_path -from [get_registers {u_emu|u_axi_seam_slave|u_seam_ipl|rst_src}] \
               -to   [get_registers {u_emu|u_axi_seam_slave|u_seam_ipl|rst_m1}]

# 6. seam_cpuregs VBR / CACR: no constraint (fitter-swept, no consumer).

# The clock-group cut outranks set_max_delay, so these net-delay bounds are the ones that actually hold.
set_net_delay -max $AXI_PERIOD  -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|live_addr[*] u_emu|u_axi_seam_slave|u_seam_engine|live_wdata[*] u_emu|u_axi_seam_slave|u_seam_engine|live_ctrl[*]}] -to [get_registers {u_emu|u_hybrid_bridge|*}]
# live_ctrl[4] (the longword bit) also feeds seam_engine's own sync-domain FSM: bound it like the other payload nets.
# (live_ctrl reaches those registers only through logic, so the analyser may report no path for this one.)
set_net_delay -max $AXI_PERIOD  -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|live_ctrl[*]}] -to [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|sstate* u_emu|u_axi_seam_slave|u_seam_engine|word_sel* u_emu|u_axi_seam_slave|u_seam_engine|readdata_hi_sync[*] u_emu|u_axi_seam_slave|u_seam_engine|hreq*}]
set_net_delay -max $AXI_PERIOD  -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|readdata_sync[*] u_emu|u_axi_seam_slave|u_seam_engine|readdata_hi_sync[*]}] -to [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|rdata_axi[*] u_emu|u_axi_seam_slave|u_seam_engine|rdhi_axi[*]}]
set_net_delay -max $AXI_PERIOD  -from [get_registers {u_emu|u_axi_seam_slave|u_seam_ipl|ipl_src[*]}] -to [get_registers {u_emu|u_axi_seam_slave|u_seam_ipl|ipl_m1[*]}]

# ---------------------------------------------------------------------------------------------
# The seam's two per-transaction toggles stay false paths for timing analysis, but the fitter must keep
# them short: a long toggle route makes every seam register read slower. 1.5 ns is a target carried from the Cyclone V.
# ---------------------------------------------------------------------------------------------
set_net_delay -max 1.5 -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|req_tgl}] \
                       -to   [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|req_sync[0]}]
set_net_delay -max 1.5 -from [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|done_tgl_sync}] \
                       -to   [get_registers {u_emu|u_axi_seam_slave|u_seam_engine|done_sync[0]}]

# ---------------------------------------------------------------------------------------------
# The HPS's h2f_reset (the HPS internal oscillator's domain) enters a 2-FF synchroniser in system_clk_50; the first
# stage is asynchronous by design.
set_false_path -to [get_registers {h2f_rst_sync[0]}]

# ascal's reset_na (system_reset_n & fb_valid & ~reset_req: an asynchronous HPS reset, a 100 MHz flag and a 50 MHz
# register) enters a 2-FF synchroniser in avl_clk's domain (system_clk_100); the first stage is asynchronous by design.
set_false_path -to [get_registers {asc_rst_sync[0]}]

# The HDMI health counters (CLOCK2_50, the pll_inst refclk domain) read through the LW window's GPI in the 100 MHz
# domain: slow words sampled by software, tearing acceptable, not timed paths. Guarded: the default build has no such
# registers on the read path (an empty -from is a warning, not a constraint).
if {[get_collection_size [get_registers -nowarn {hdmi_int_fall_cnt[*]}]] > 0} {
set_false_path -from [get_registers {hdmi_int_fall_cnt[*] av_lock_loss_cnt[*] v_locked_s[*] hdmi_tx_int_q}] \
               -to   [get_registers {lw_regs|loc_rdata[*]}]
set_false_path -from [get_registers {u_board_i2c|*}] -to [get_registers {lw_regs|loc_rdata[*]}]   ;# the board I2C master's words
}

# The HDMI pointer overlay (rtg_hdmi_osd_sprite.v): the first stage of each crossing
# (*_a: the $B80C00 state into clk_sys; *_m: the step FSM's results, the geometry, the origin, enable and colours
# into vpg_pclk; hmin_s..vmax_s: ascal's window, vpg_pclk/clk_sys registers, into clk_sys) is asynchronous by design --
# the clock groups of async_clocks.sdc already cut most of them, these state the intent. The step FSM's snapshot (p_*)
# is load-enabled from quasi-static inputs and re-checked by the change detector: two setup cycles. Image RAM: a
# dual-clock inferred RAM, no register path.
set_false_path -to [get_registers {*u_rtg_hdmi_osd_sprite|*_a}]
set_false_path -to [get_registers {*u_rtg_hdmi_osd_sprite|*_a[*]}]
set_false_path -to [get_registers {*u_rtg_hdmi_osd_sprite|*_m}]
set_false_path -to [get_registers {*u_rtg_hdmi_osd_sprite|*_m[*]}]
set_false_path -to [get_registers {*u_rtg_hdmi_osd_sprite|hmin_s[*] *u_rtg_hdmi_osd_sprite|hmax_s[*] *u_rtg_hdmi_osd_sprite|vmin_s[*] *u_rtg_hdmi_osd_sprite|vmax_s[*]}]
set_multicycle_path -setup -to [get_registers {*u_rtg_hdmi_osd_sprite|p_*}] 2
set_multicycle_path -hold  -to [get_registers {*u_rtg_hdmi_osd_sprite|p_*}] 1

# The fabric GPU's register crossing (bm_gpu_regs: the h2f side's request / ack toggles and the address / data / read
# word around them). The GPU side runs on its own clock (bm25_gpu_pll), cut from every other clock by bm25_gpu.sdc:
# these net-delay bounds are what times the crossing.
set_net_delay -max 1.5  -from [get_registers {u_gpu|regs|req_t}]   -to [get_registers {u_gpu|regs|req_s[0]}]
set_net_delay -max 1.5  -from [get_registers {u_gpu|regs|ack_t}]   -to [get_registers {u_gpu|regs|ack_s[0]}]
set_net_delay -max 1.5  -from [get_registers {u_gpu|regs|g_alive}] -to [get_registers {u_gpu|regs|alive_s[0]}]
set_net_delay -max 10.0 -from [get_registers {u_gpu|regs|a_h[*] u_gpu|regs|d_h[*] u_gpu|regs|rd_h}] \
                        -to   [get_registers {u_gpu|regs|ga[*] u_gpu|regs|dg[*] u_gpu|regs|wg}]
set_net_delay -max 10.0 -from [get_registers {u_gpu|regs|rd_g[*]}] -to [get_registers {u_gpu|regs|rdata[*]}]
# The GPU's reset (gpu_rst_sync: ~hps_h2f_reset, the HPS internal oscillator's domain, into a 2-FF synchroniser in
# clk_gpu, with the PLL's lock): the first stage is asynchronous by design, as h2f_rst_sync[0] above.
set_false_path -to [get_registers {gpu_rst_sync[0]}]

# bm25_chipmirror's crossings. Its three clocks (the emu's clk_114 = DDRAM_CLK, clk_gpu, system_clk_100_internal) are
# cut from each other by async_clocks.sdc / bm25_gpu.sdc, so these bounds are what times them: the Gray counts and
# pointers (one bit moves at a time; skew must stay under a destination period), the snapshot bundles and the async
# FIFO's array (held from their toggle / pointer until the destination has synchronised it: two destination clocks,
# 11.1 ns at the GPU's 180 MHz -- above the 10.0 ns bounds below and bm_gpu_regs' 10.0 ns ones, so they stay sound while
# clk_gpu < 200 MHz; the 3.0 ns skew bounds are below one period, 5.56 ns), the quasi-static control word.
# clk_w is the SWITCHED chipset clk_114 (bm25_amiga_clksw: PAL or NTSC, both cut from everything else); a switch only
# stops it for whole periods (no runt edge), so a stopped source leaves its Gray counts / toggles / FIFO pointer steady,
# and the bounds are clock-independent net delays.
set_net_delay -max 3.0  -from [get_registers {u_chipmirror|w_cc_g[*] u_chipmirror|w_tgt_g[*]}] \
                        -to   [get_registers {u_chipmirror|u_ccg|s[*] u_chipmirror|u_tgg|s[*]}]
set_net_delay -max 3.0  -from [get_registers {u_chipmirror|u_af|wg[*]}] -to [get_registers {u_chipmirror|u_af|u_w2r|s[*]}]
set_net_delay -max 3.0  -from [get_registers {u_chipmirror|u_af|rg[*]}] -to [get_registers {u_chipmirror|u_af|u_r2w|s[*]}]
set_net_delay -max 10.0 -from [get_registers {u_chipmirror|u_snw|hold[*] u_chipmirror|u_snm|hold[*]}] \
                        -to   [get_registers {u_chipmirror|u_snw|q[*] u_chipmirror|u_snm|q[*]}]
set_net_delay -max 3.0  -from [get_registers {u_chipmirror|u_snw|req u_chipmirror|u_snm|req u_chipmirror|u_snw|ack u_chipmirror|u_snm|ack}] \
                        -to   [get_registers {u_chipmirror|u_snw|u_r|s[*] u_chipmirror|u_snm|u_r|s[*] u_chipmirror|u_snw|u_a|s[*] u_chipmirror|u_snm|u_a|s[*]}]
set_net_delay -max 10.0 -from [get_registers {u_chipmirror|u_af|mem*}] -to [get_registers {u_chipmirror|*}]
set_net_delay -max 10.0 -from [get_registers {u_chipmirror|a_en u_chipmirror|a_mbase[*] u_chipmirror|a_sbase[*]}] \
                        -to   [get_registers {u_chipmirror|u_en_w|s[*] u_chipmirror|u_cf_m|s[*]}]
# its resets' first stages (system_reset_n, asynchronous by design, as gpu_rst_sync[0] above)
set_false_path -to [get_registers {cm_rst_m_sync[0] cm_rst_w_sync[0]}]
# ---------------------------------------------------------------------------------------------
# The NTSC chipset PLL, u_emu|pll_ntsc (lab_ntsc_pll, VCO 2520, C 22 / 88 -> 114.545454 / 28.636363 MHz, phase 0, even
# C): the same 4:1 relation the cp_* false path rests on. bm25_amiga_clksw ORs the gated PAL and NTSC pairs into the
# emu's clk_114 / clk_sys, so every chipset register sees both pairs' clocks; only one pair runs at a time, and a
# switch leaves a pause of whole periods between the last edge of one and the first of the other, so PAL <-> NTSC
# paths are never real: the NTSC clocks are asynchronous to every other clock (one -group: exclusive of all others).
# async_clocks.sdc's emu group (u_emu|pll|*) does not match these names; PAL vs the rest is set there.
set bm25_ntsc_clks [get_clocks -nowarn {u_emu|pll_ntsc|*}]
if { [get_collection_size $bm25_ntsc_clks] > 0 } {
  set_clock_groups -asynchronous -group $bm25_ntsc_clks
}
# bm25_amiga_clksw's synchronisers (2-FF, single-bit levels): the control clock (CLK_50M) <-> each pair's clk_114, and
# the beam select from the chipset's clk_sys -> CLK_50M. Their first stages are false paths.
set bm25_clksw_sync [get_registers -nowarn {u_emu|clksw|u_pal|rq[0] u_emu|clksw|u_ntsc|rq[0] u_emu|clksw|w_s[0] \
                                            u_emu|clksw|l_s[0] u_emu|clksw|a_pal[0] u_emu|clksw|a_ntsc[0]}]
if { [get_collection_size $bm25_clksw_sync] > 0 } {
  set_false_path -to $bm25_clksw_sync
}

# The ADV7513 interrupt level (hdmi_tx_int_q, CLOCK2_50) reaches the LW window's read register (lw_regs) through
# mailbox_gp_in[20]: a quasi-static level Main polls, not a timed path.
set bm25_hdmi_int_src [get_registers -nowarn {hdmi_tx_int_q}]
set bm25_lw_rd        [get_registers -nowarn {lw_regs|loc_rdata[*]}]
if { [get_collection_size $bm25_hdmi_int_src] > 0 && [get_collection_size $bm25_lw_rd] > 0 } {
  set_false_path -from $bm25_hdmi_int_src -to $bm25_lw_rd
}
