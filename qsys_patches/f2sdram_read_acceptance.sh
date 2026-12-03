#!/bin/sh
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

# f2sdram_read_acceptance.sh <build tree> [--check] -- let the generated qsys_top_min_bigmig interconnect keep
# up to 16 reads in flight on the F2SDRAM port instead of one.
#
# The interconnect's AXI slave NI in front of hps_subsys's f2sdram adapter is generated with
# READ_ACCEPTANCE_CAPABILITY = 1, so every read waits for the last beat of the one before.  The 1 is a
# declaration, not the hardware: f2sdram_adapter is wires to agilex_hps's F2SDRAM port, which declares
# readAcceptanceCapability 16 and readDataReorderingDepth 1 (in order).  This patches the generated instance
# parameter, reads only (writes stay at 1).  Run after qsys-generate.
# The generated file has CRLF line ends: no anchors, and the CR is kept.  Idempotent; the first run keeps
# the generated file as <file>.gen-orig.  --check only reports.
set -u
TREE=${1:?the directory holding the generated qsys_top_min_bigmig/, i.e. hps_altera}
F=$(ls "$TREE"/qsys_top_min_bigmig/altera_mm_interconnect_1920/synth/qsys_top_min_bigmig_altera_mm_interconnect_1920_*.v 2>/dev/null | head -1)
[ -n "$F" ] && [ -f "$F" ] || { echo "FAIL: no qsys_top_min_bigmig interconnect under $TREE"; exit 1; }
# exactly one AXI slave NI, the F2SDRAM adapter's, and one read acceptance line
[ "$(grep -c 'altera_merlin_axi_slave_ni_19134_[a-z0-9]* #(' "$F")" = 1 ] || { echo "FAIL: expected exactly one AXI slave NI in $F"; exit 1; }
grep -q ') subsys_hps_f2sdram_adapter_axi4_sub_agent (' "$F" || { echo "FAIL: the F2SDRAM adapter's NI instance is not in $F"; exit 1; }
N=$(grep -c '\.READ_ACCEPTANCE_CAPABILITY  ([0-9]*),' "$F")
[ "$N" = 1 ] || { echo "FAIL: expected one READ_ACCEPTANCE_CAPABILITY line, found $N"; exit 1; }
CUR=$(sed -n 's/.*\.READ_ACCEPTANCE_CAPABILITY  (\([0-9]*\)),.*/\1/p' "$F")
echo "file: $F"
echo "READ_ACCEPTANCE_CAPABILITY now: $CUR   sha256 $(shasum -a 256 "$F" | cut -c1-16)"
[ "${2:-}" = "--check" ] && exit 0
if [ "$CUR" = 16 ]; then echo "OK: already 16"; exit 0; fi
[ "$CUR" = 1 ] || { echo "FAIL: unexpected value $CUR (neither the generated 1 nor the patched 16)"; exit 1; }
[ -f "$F.gen-orig" ] || cp -p "$F" "$F.gen-orig"
sed -i.tmp 's/\.READ_ACCEPTANCE_CAPABILITY  (1),/.READ_ACCEPTANCE_CAPABILITY  (16), \/\/ the HPS F2SDRAM port accepts 16 reads/' "$F" && rm -f "$F.tmp"
[ "$(grep -c 'READ_ACCEPTANCE_CAPABILITY  (16), // the HPS F2SDRAM port accepts 16 reads' "$F")" = 1 ] || { echo "FAIL: the patch did not apply"; exit 1; }
[ "$(wc -l < "$F")" = "$(wc -l < "$F.gen-orig")" ] || { echo "FAIL: the line count changed"; exit 1; }
echo "OK: READ_ACCEPTANCE_CAPABILITY 1 -> 16   sha256 $(shasum -a 256 "$F" | cut -c1-16)   (generated file kept as $F.gen-orig)"
