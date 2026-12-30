# Building the core

Quartus Prime Pro 26.1.1 Build 130. Device `A5EB013BB23BE4SCS`. Project `golden_top.qpf` (this directory), revision
`golden_top_bigmig_hf`. The MiSTer framework files are in `mister_src/sys/`.

## Altera baseline files

From `altera-fpga/agilex5-ed-hps-baseline`, tag `QPDS26.1.1_REL_GSRD_PR` (MIT), DE25-Nano design, into `hps_altera/`:

| from the baseline | to `hps_altera/` |
|---|---|
| `hps_subsys.qsys` | `hps_subsys.qsys` |
| `ip/hps_subsys/agilex_hps.ip` | `ip/hps_subsys/agilex_hps.ip` |
| `ip/hps_subsys/emif_io96b_hps.ip` | `ip/hps_subsys/emif_io96b_hps.ip` |
| `custom_ip/` | `custom_ip/` |
| `ip/fabric_subsys/f2sdram_adapter.ip` | `ip/hps_subsys/f2sdram_adapter.ip` |

## Order

```sh
cd hps_altera
qsys-script --script=../de25/hps/de25_hps_subsys_altera.tcl --quartus-project=../golden_top.qpf
qsys-script --script=../de25/hps/de25_hps_system_altera.tcl --quartus-project=../golden_top.qpf --search-path='custom_ip/**/*,$'
qsys-script --script=../de25/ip/de25_plls.tcl --quartus-project=../golden_top.qpf
qsys-generate qsys_top_min_bigmig.qsys --synthesis=VERILOG '--family=Agilex 5' --part=A5EB013BB23BE4SCS
qsys-generate ip_pll/<name>/<name>.ip --synthesis=VERILOG '--family=Agilex 5' --part=A5EB013BB23BE4SCS   # each of the five PLLs
cd ..
sh qsys_patches/f2sdram_read_acceptance.sh hps_altera
tclsh de25/build_id.tcl                       # BM25_BUILD_DATE=yymmdd reproduces a given build
quartus_syn golden_top -c golden_top_bigmig_hf
quartus_fit golden_top -c golden_top_bigmig_hf
quartus_asm golden_top -c golden_top_bigmig_hf
quartus_sta golden_top -c golden_top_bigmig_hf
quartus_pfg -c output_files/golden_top_bigmig_hf.sof output_files/golden_top_bigmig_hf_hps_merged.sof \
    -o hps_path=<u-boot-spl-dtb.hex>          # Misterio-DE25 boot/qspi/build-spl.sh
quartus_pfg -c output_files/golden_top_bigmig_hf_hps_merged.sof output_files/golden_top_bigmig_hf.core.rbf -o hps=ON
```

Output: `golden_top_bigmig_hf.core.core.rbf` (the core, `BigMig.rbf`) and `golden_top_bigmig_hf.core.hps.rbf`.

## Checks

- HPS IO hash of `.core.hps.rbf` (`quartus_pfg -i`, or Misterio-DE25 `boot/qspi/hpsio-hash.py`): `D921CDF7`. A core
  with another hash stops the board when it is loaded.
- `quartus_sta`: no negative slack on any clock (TNS 0).
- This release's core: Linux host, fitter seed 1 (`set_global_assignment -name SEED 1`), four fitter threads,
  `BM25_BUILD_DATE=261220` (20261202's: seed 4, `261117`). Another seed, thread count, date or host can place the
  design differently.

The Emu68 firmware ([Emu68-A964](https://github.com/raparici/Emu68-A964)) and Main
([Main_MiSTer](https://github.com/raparici/Main_MiSTer), `TARGET=de25`) are built in their own repositories.
