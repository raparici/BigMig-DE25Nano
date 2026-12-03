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

# The fabric GPU's own clock (u_gpu_pll, 180 MHz), asynchronous to every other clock.
#
# It clocks bm_gpu_top's clk_g, bm25_gpu_avl2axi AND the HPS's fpga2hps port, so the GPU's memory path
# is timed inside its own clock.  The only fabric crossings are the register block's (bm_gpu_regs), whose
# routing bigmig_core.sdc bounds with set_net_delay (a clock-group cut outranks set_max_delay, not
# set_net_delay), and the reset synchroniser's first stage.  Nothing here depends on the PLL's frequency.
# A separate file because the cut needs every clock to exist: listed after bigmig_core.sdc and before
# async_clocks.sdc (which must stay last).  Without BIGMIG_GPU the collection is empty and nothing here is set.
set bm25_gpu_clks [get_clocks -nowarn {u_gpu_pll|*outclk* u_gpu_pll|*_cnt_clk}]
if { [get_collection_size $bm25_gpu_clks] > 0 } {
  set_clock_groups -asynchronous -group $bm25_gpu_clks -group [remove_from_collection [all_clocks] $bm25_gpu_clks]
}
# CLOCK2_50 feeds pll_inst and this PLL, and the first IP SDC read names the pin's clock.  If it is this
# PLL's (u_gpu_pll|bm25_gpu_pll_refclk: the qsf lists this IP before pll.ip), async_clocks.sdc's pll_inst
# group no longer holds the 50 MHz logic, so the same cut is made here: that clock asynchronous to the
# AV_PLL's and the Amiga PLL's.  With the qsf's normal order this finds nothing.
set bm25_ref50 [get_clocks -nowarn {u_gpu_pll|bm25_gpu_pll_refclk}]
if { [get_collection_size $bm25_ref50] > 0 } {
  set bm25_groups [list -group $bm25_ref50]
  foreach pat { {u_AV_PLL|iopll_0_outclk0 u_AV_PLL|iopll_0_outclk1 u_AV_PLL|iopll_0_refclk u_AV_PLL|iopll_0_m_cnt_clk
                 u_AV_PLL|iopll_0_n_cnt_clk} {u_emu|pll|*outclk* u_emu|pll|*_cnt_clk} } {
    set c [get_clocks -nowarn $pat]
    if { [get_collection_size $c] > 0 } { lappend bm25_groups -group $c }
  }
  if { [llength $bm25_groups] >= 4 } { eval set_clock_groups -asynchronous $bm25_groups }
}
