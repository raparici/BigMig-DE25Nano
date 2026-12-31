# BigMig for the DE25-Nano

A **Big Box Amiga** for the Terasic DE25-Nano: the Minimig chipset in the FPGA fabric, driven by a 68k that is not in
the fabric at all.

BigMig's CPU is [Emu68](https://github.com/michalsc/Emu68), Michal Schulz's 68k just-in-time recompiler, running
bare-metal on one of the board's two **Cortex-A76** cores. The Amiga custom chips — Agnus, Denise, Paula, Gary, the
CIAs, Akiko — are the same cycle-accurate Minimig logic they have always been. Only the processor moved.

The result is an Amiga that is **about 3327 MIPS** at 1800 MHz of Host Speed, presented to the system as a **68040**
with its FPU.

It also has a 3D card of its own, **BigMig 3Dx2**: a GPU in the FPGA for Warp3D and MiniGL programs, fed by a 3D engine
that runs bare-metal beside the JIT, behind our own `Warp3D.library` and `minigl.library`. It runs BlitzQuake, GLQuake
and Heretic II at about 70 fps at 1024×768 (see [Measured](#measured)).

And it can have a **PowerPC**: Emu68's PowerPC JIT runs WarpOS programs on the second A76, presented to them as a
PowerPC 750 (G3). It is off by default; one OSD row turns it on.

BigMig runs on **Misterio-DE25**, a MiSTer-like platform for this board: Linux and Main on the two Cortex-A55 cores, the
boot chain, the services that load the core. Every BigMig release carries the Misterio-DE25 files it was tested with,
in the same release, so one installer sets up both.

---

## BigMig, from the DE10-Nano to the DE25-Nano

BigMig began on the DE10-Nano, as [BigMig for MiSTer](https://github.com/raparici/BigMig-Emu68A9) (BigMig-Emu68A9).
There the JIT runs on the Cortex-A9's second core, through an ARMv7 port of Emu68. This repository is the same machine
on a bigger board: the same chipset, the same seam between the ARM and the chip bus, the same 3Dx2 GPU, and a Main that
is a fork of that one. What changes is the processor around it.

* **Emu68 runs in its native AArch64 form.** The DE25-Nano's A76 is a 64-bit core, which is what Emu68 was written for.
* **The ARM cores are split between Linux and the Amiga.** The board has four, and each has a fixed job:

| core | what runs on it |
|---|---|
| Cortex-A55 #0 and #1 | Linux and MiSTer's Main: USB input and the OSD first, then audio, the disks, the file share |
| Cortex-A76 #2 | Emu68, bare-metal: the 68k, and BigMig 3Dx2's 3D engine beside it |
| Cortex-A76 #3 | Emu68's PowerPC, bare-metal, when the PPC is on; otherwise it waits, out of Linux |

Linux never schedules anything on the A76s: they leave Linux when BigMig starts and come back when it stops. Input
is never queued behind the JIT, and the JIT is never interrupted by Linux. That is what makes BigMig fast *and*
comfortable to use — the half of the claim a hybrid Amiga has to earn.

BigMig-DE25Nano is a sibling core of BigMig for the DE10-Nano: a parallel core that shares its Main and its Emu68
firmware.

> **BigMig is a separate core from Minimig, on purpose.** Minimig is excellent and mature, and a core that diverges in
> what it offers has no business overwriting a working Minimig setup. BigMig has its own `.rbf`, its own config and
> its own saves; it shares only the `/games/Amiga` folder, so your disks are found without copying anything.

---

## What it is

| | |
|---|---|
| **CPU** | a **68040**, via the Emu68 JIT — **about 3327 MIPS** at 1800 MHz of Host Speed, on a dedicated Cortex-A76. The 68040 is the CPU upstream Emu68's AArch64 JIT presents; the DE10's 68EC020 and 68060+ modes are not offered on this board |
| **PowerPC** | optional: a **PowerPC 750 (G3)** for WarpOS programs — Emu68's PowerPC JIT on the second A76, with WarpOS's `powerpc.library` in the firmware's ROM. Off by default: OSD → Emu68 → **PPC**, then Reset |
| **FPU** | the 68040's own, 68882-class, double precision — plus a ROM that puts AmigaOS's maths libraries on it |
| **SIMD** | **OMMX2**, the second revision of BigMig's open vector extension of the 68k: sixteen 128-bit registers, every operation in 64- and 128-bit widths, a single-precision float group ([Emu68-A964's `ommx2/`](https://github.com/raparici/Emu68-A964/tree/main/ommx2)) |
| **Chipset** | OCS / ECS / AGA — Minimig's logic, in the fabric; PAL and NTSC. One addition, the **Turbo Blitter**: the blitter also takes the bus slots the CPU leaves idle, so it runs up to twice as fast — on by default, OSD → System → **Turbo Blitter** turns it off (see [Turbo Blitter](#turbo-blitter)). The CIAs carry two fixes found by BigMig for MiSTer's project on the DE10-Nano: a timer, serial or FLAG interrupt that could be lost for good, and a time-of-day counter that could drop a tick when another CIA register was written |
| **Chip RAM** | 2 MB: the CPU reads it from a copy in the ARM's memory that the FPGA keeps current, and writes it through a direct window into the fabric |
| **Fast RAM** | 320 MB on two Zorro III boards (256 + 64 MB), served by the JIT from the HPS memory |
| **RTG** | a **ZZ9000**-compatible card, up to 1920×1080 on HDMI, through MiSTer's scaler |
| **3D** | **BigMig 3Dx2**: two render units in the FPGA (pixel pipelines derived from ToNi3141's RasterIX), clocked at 180 MHz, and a 3D engine on the JIT's Cortex-A76, with our `Warp3D.library` and `minigl.library` |
| **16-bit audio** | **bigmigAHI** — a 16-bit card of our own, with the `bigmigAHI.audio` AHI driver (Toni Wilen's UAESND driver for WinUAE, adapted), mixed on the ARM |
| **MP3** | **MHI** — players that support it (AmigaAMP) hand MP3 decoding to the ARM through `mhibigmig.library` |
| **Hard disk** | **bigmigHD.device** — autoboot, HDF images, raw partition images and PiStorm/Emu68 SD-card images as they are |
| **File sharing** | the **MiSTer Share** (`SHARE:`) |
| **Video / audio / input** | the MiSTer framework, as every other core: HDMI video and audio, USB input. **Zero Lag — Genlock**, an option (off by default): the 1920×1080 HDMI output locked to the Amiga's own frame, with MiSTer-class latency although this board has no fractional PLL (see [Zero Lag: Genlock](#zero-lag-genlock)) |

**Not here, as on the DE10:** no soft CPU (`fx68k` and `TG68K` are not in the fabric), no Gayle IDE (the disks are
`bigmigHD.device`'s), no Amiga-side scandoubler or HQ2x (MiSTer's scaler keeps its own filters), no MMU translation
yet.

---

## Measured

SysInfo 4.4 at 1800 MHz of Host Speed reads **3327 MIPS**. 1800 MHz is an overclock: see [Host Speed](#host-speed).

This release, on our board: BigMig 3Dx2 with its GPU at 180 MHz, 68040, Host Speed **1800 MHz L3 1200**, Turbo Blitter
on, the 1920×1080 output in Genlock, with this release's core, Main, firmware and guest disk on Linux 6.18:

| title | 640×480 | 1024×768 |
|---|---|---|
| **BlitzQuake-3Dx2** (BlitzQuake 1.50 drawing through our `minigl.library`), `timedemo demo1` | **118.3 fps** | — |
| **BlitzQuake for WarpOS**, the PowerPC build, PPC on, the same timedemo | **116.5 fps** | — |
| **Heretic II** (MiniGL), its timedemo | — | **68.3 fps** |

**StoneBench 1.91**: Workbench **17173**, Newschool **22338**, Oldschool **348.0**, Blitter **200.1**, chip memory
**242.3**; it reports a "68040, 1987.1 MHz" and the chipset as "AGA (Alice, Lisa), PAL, real".

The previous release (20261202), on its own core, Main and firmware:

| title | 640×480 | 1024×768 |
|---|---|---|
| **BlitzQuake-3Dx2**, `timedemo demo1` | 117.9 fps | 72.3 fps |
| PiStorm3D's **GLQuake** port, the same timedemo | 116.9 fps | 71.5 fps |
| **Heretic II** (MiniGL), its `standard.hd2` timedemo | 110.6 fps | 71.6 fps |
| **CoW3D** (Warp3D), in its 640×480 window on the 1920×1080 Workbench | 245–251 fps | — |

Each figure is the program's own result: the timedemo line the game prints at the end of the demo (it times the
whole demo on the wall clock, 969 frames for the Quake demos), CoW3D's own frames-per-second counter, StoneBench's own
scores. This release's game figures were within 0.1 fps in two runs each (Heretic II after a cold boot each time). For
the 20261202 figures, an hour of back-to-back Quake timedemos gave the same results to within 1 fps, with no failed run.

### BigMig and the PiStorm

The PiStorm is where Emu68 grew up: Michal Schulz wrote it for the Raspberry Pi, and the PiStorm community made it the
fast, everyday Amiga accelerator it is. BigMig runs the same JIT on a different host, so the comparison is a natural
one, and we make it with gratitude rather than as a contest.

* **CPU.** Emu68 on this core, at 1800 MHz of Host Speed, reads **3327 MIPS** in SysInfo 4.4, and that outperforms
  an overclocked PiStorm with a Compute Module 4 running Emu68.
  What SysInfo calls a MIPS is debatable (the PiStorm project counts its speed test among the least reliable Amiga
  benchmarks, in its [benchmark notes](https://pistorm.github.io/docs/benchmarks)), but it is still a yardstick:
  figures are comparable as long as they come from the same SysInfo version.
* **3D at 1024×768, measured in Heretic II.** The author of the Heretic II Amiga port reported **70 fps** for
  **PiStorm3D** — the PiStorm with its own MiniGL, drawing on the CM4's VideoCore GPU — in the same `standard.hd2`
  timedemo at 1024×768. BigMig ran it at **71.6 fps** in the 20261202 release, and runs it at **68.3 fps** in this
  one, where the 3D engine shares the JIT's core: about the same as PiStorm3D. The other settings of that run are not
  published, so this is a close comparison, not an exact one.
* **In the PiStorm's favour:** the DE25-Nano's HDMI transmitter cannot go above Full HD (1920×1080), whereas a Pi 4 or
  a CM4 can drive higher resolutions.

---

## Zero Lag: Genlock

**In short:** with Genlock on, the HDMI picture follows the Amiga's own frames with well under a frame of delay — the
same class of latency as `vsync_adjust=2` on a DE10-Nano MiSTer — although the DE25-Nano cannot retune its video clock
the way the DE10-Nano does. It is an option, **OFF by default** (see [why](#why-it-is-not-the-default)).

**Where video lag comes from.** The Amiga makes its picture at its own rate, close to 50 frames a second in PAL and to
60 in NTSC, but never exactly the rate of an HDMI mode. Between the two sits MiSTer's scaler: the core writes each frame
into memory, and the HDMI side reads it out. When the two rates differ, the reader slowly drifts against the writer, so
the scaler keeps whole frames in hand (triple buffering) and now and then shows one twice or skips one. Holding a whole
frame is about a frame of delay: 20 ms in PAL.

**What the DE10-Nano MiSTer does (`vsync_adjust=2`).** Main measures the core's real frame rate and retunes the HDMI
pixel clock through the Cyclone V's fractional PLL, until one HDMI frame lasts exactly one core frame. With the two
locked, the scaler drops to a single buffer and reads each line a few lines after the core wrote it. This is
Sorgelig's design, in MiSTer's Main and framework, and it is the reference for low-lag video on MiSTer.

**Why the DE25-Nano cannot do the same.** The Agilex 5's PLLs are integer-only: there is no fractional PLL to nudge the
pixel clock by a few parts per million. Our HDMI pixel clock is fixed at 148.5 MHz, and the output is always 1920×1080.

**Why a constant raster is not enough (`vsync_adjust=1`).** With a fixed clock the one freedom left is how many pixels a
line has. `vsync_adjust=1` picks the constant raster closest to the Amiga's rate, but one pixel more on every line makes
a 1125-line frame 7.6 µs longer (1125 / 148.5 MHz), so the best constant raster can still be up to about 3.8 µs a frame
away from the Amiga, around 200 ppm. That keeps adding up: the reader still drifts, frames still have to be dropped or
repeated, and the scaler keeps its buffer, and its delay.

**What Genlock does.** It keeps the clock and the picture, and adjusts only lines nobody sees:

* A 1080p frame has 1125 lines: 1080 visible and 45 of vertical blanking. Genlock never touches the 1080 visible lines,
  and every frame keeps its 1125 lines.
* The line length is the constant raster closest to the Amiga's rate, as `vsync_adjust=1` picks it. What that leaves
  over (at most half a pixel per line, about 560 pixels a frame) is taken up by a constant trim of the **front porch of
  the 45 blanking lines**, up to about 12 pixels on each. One pixel is one pixel clock, 6.7 ns: about 0.34 ppm of a
  PAL frame and 0.40 ppm of an NTSC one, instead of the 7.6 µs of a whole column.
* Every frame the core compares the phase of its HDMI frame with the Amiga's, and moves each blanking line by up to ±1
  pixel more (about ±15 ppm in PAL, ±18 ppm in NTSC). That loop follows the Amiga's own crystal as it drifts, the way a
  genlock follows its reference.
* Once three frames in a row are locked, the scaler goes to a single buffer, as with `vsync_adjust=2` on the DE10.

**The result.**

* **Measured on our board:** on an RTG Workbench at 59.958 Hz, an Amiga frame lasted 1,667,836 ticks of a 100 MHz
  counter and every HDMI frame 1,667,837 or 1,667,838: locked frame for frame, 10–20 ns apart on a 16.7 ms frame.
* **In simulation of the core's RTL:** a line is shown 0.22 ms (top of the picture) to 1.39 ms (bottom) after the
  chipset wrote it, **0.81 ms** on average, in PAL; 0.22 to 1.01 ms, **0.62 ms** on average, in NTSC. The lock takes
  about 0.75 s in PAL and 0.3 s in NTSC, and comes back by itself after the chipset stops and restarts.

| | DE10-Nano MiSTer, `vsync_adjust=2` | BigMig on the DE25-Nano, Genlock |
|---|---|---|
| HDMI pixel clock | retuned by Main through the Cyclone V's fractional PLL | fixed at 148.5 MHz (integer-only PLLs) |
| what follows the core's frame rate | the pixel clock: every line gets a little longer or shorter | the front porch of the 45 blanking lines; the 1080 visible lines and the 1125-line frame never change |
| output | the configured video mode | always 1920×1080 |
| locked | one HDMI frame per core frame | the same: frame for frame (measured on our board) |
| buffering once locked | a single buffer | a single buffer |
| line latency | a fraction of a frame | 0.81 ms mean in PAL, 0.62 ms in NTSC (simulation) |

**Why not vary the vertical blanking instead?** Changing the number of blanking lines from frame to frame is how VRR and
FreeSync work, and it is the obvious idea. Sorgelig tried a fixed pixel clock with a varying vertical blanking on the
DE10-Nano, and almost no TV accepted it: that is why MiSTer keeps it in its own `vrr_mode`, for VRR displays. We saw the
same: our standard LG monitor goes black on it, but takes Genlock, which keeps every line count fixed and changes only
pixels inside lines nobody sees.

### Why it is not the default

Genlock is not a standard either: no standard covers a number of pixels per line that varies. The monitor we have tried
it on takes it, but yours might not. So it is **OFF by default**, the OSD asks you to confirm before it keeps it, and
neither the installer nor the release's `MiSTer.ini` turns it on.

**How to turn it on.** OSD → Audio & Video → **Zero Lag: Genlock** → **Apply** → **Apply** on the warning page. The
picture switches and you have 15 seconds to move to **Keep** and press Enter; anything else, or nothing, puts it back.
Saved with a config slot, Genlock asks for that confirmation again at the next start. For good, put `vsync_adjust=2` in
`MiSTer.ini` (on a core without Genlock, `2` behaves like `1`); while the ini decides, the row reads *Genlock (ini)*.

---

## Getting started

### Install for Dummies

From a factory-fresh DE25-Nano to BigMig on your screen: three steps, and two small tools of the
[release](https://github.com/raparici/BigMig-DE25Nano/releases/latest) do the work. They set up BigMig and the platform
it runs on, [Misterio-DE25](https://github.com/raparici/Misterio-DE25), together.

**You need:**

* A **Terasic DE25-Nano**, with its **original fan heatsink fitted, connected and unmodified**. The board ships with it,
  and the platform drives it from the chip's temperature, quiet at idle (see [Host Speed](#host-speed)). If you
  disconnected or changed it, put the original back first.
* A **microSD card**: 8 GB at least, **32 GB or more recommended** (a known brand).
* **Your own Kickstart ROM** (we don't provide one), as a file. BigMig is tested with the A1200's Kickstart 3.2.3.
  Without it the card is still made, and you copy the ROM later (see [The Kickstart ROM](#the-kickstart-rom)).
* An HDMI display and a USB keyboard (a mouse or a pad too, if you like).
* Once: a Linux or Windows PC with the free **Quartus Prime Programmer 26.1.1** (Pro), and the board's USB-C cable.
* A macOS or Linux computer (Windows: WSL) on the Internet, with mtools and e2fsprogs
  (`brew install mtools e2fsprogs`, or `sudo apt install mtools e2fsprogs`).

**1. Flash the QSPI image — once per board.** Board off: set the switch **SW5 to JTAG — SW5.1, SW5.2 and SW5.3 all
OFF** (Terasic's manual writes OFF as "1"). Connect the USB-C cable to the PC, power on, and flash
[`Misterio-DE25-qspi-20261114.jic`](https://github.com/raparici/BigMig-DE25Nano/releases/latest/download/Misterio-DE25-qspi-20261114.jic)
with
[`bigmig-de25nano-qspi.sh`](https://github.com/raparici/BigMig-DE25Nano/releases/latest/download/bigmig-de25nano-qspi.sh)
(on Windows, in Git Bash):

```sh
bash bigmig-de25nano-qspi.sh Misterio-DE25-qspi-20261114.jic
```

(or in the Programmer's window: the "DE25-Nano" cable, mode JTAG, add the `.jic`, tick *Program/Configure* and
*Verify*, *Start*). Power off and set **SW5 back to AS Fast — SW5.1 OFF, SW5.2 ON, SW5.3 ON**. Done for good: nothing
ever writes it again.

**2. Make the microSD card.** Download
[`bigmig-de25nano.sh`](https://github.com/raparici/BigMig-DE25Nano/releases/latest/download/bigmig-de25nano.sh) and
run it on your computer, with the card in a reader:

```sh
bash bigmig-de25nano.sh --list                                 # which disk is the card
bash bigmig-de25nano.sh --device <disk> --kickstart KICK.ROM   # your own Kickstart ROM file
```

It downloads everything itself (the platform's base image, the release, and MiSTer's video filters from the
[MiSTer-devel](https://github.com/MiSTer-devel/Filters_MiSTer) repositories), checks every file, writes the card and
reads it back. It writes only a removable or external disk, after you type its name. Windows: run it under WSL with `--output card.img`, then write `card.img` with
balenaEtcher or Win32DiskImager.

**3. Power on and wait.** Card in the board, display and keyboard connected. The first boot installs everything from
the card (no network needed) and restarts into BigMig by itself: several minutes, with the display dark until BigMig
appears. From then on the board starts BigMig. The HPS LED says what it is doing:

| HPS LED | means |
|---|---|
| slow blink | preparing (or, after the restart, starting BigMig) |
| double flash | waiting for the network (only when the release is not on the card) |
| fast flicker | installing: **do not power off** |
| three flashes | failed |
| dark, or dim | restarting, or starting up |
| steady lit | done: BigMig is installed and is the core the board starts with |

**If something goes wrong** (three flashes, or no BigMig after ten minutes): power-cycle the board, it tries again (up to
three times in all); `bigmig/firstboot.log` on the card's FAT partition, read from your computer, says why.

Then install the Amiga side from the guest disk (see [The guest disk](#the-guest-disk)). Updates come later from the
installer itself: log in as `terasic` (password `123`) over ssh, or on the serial console through the USB-C cable, and
run `sudo bash /media/fat/Scripts/bigmig_update.sh`. On the DE25 the OSD's **Check Updates** row does not run it yet;
a later release's Main will.

<details>
<summary><b>Advanced: install by hand, or start from Terasic's own SD image</b></summary>

BigMig's installer is one script, `bigmig_update.sh`: it installs BigMig and the Misterio-DE25 platform from nothing,
updates them, and finishes an install that was left half-done. `bigmig-de25nano.sh --image <file>` also starts from
Terasic's DE25-Nano SD image ("Linux Console" 1.1.0 with Linux 6.12.11, from the
DE25-Nano's [Resources page](https://www.terasic.com.tw/cgi-bin/page/archive.pl?Language=English&No=1384&PartNo=4) for
signed-in members); the installer keeps the kernel it replaces.

**By hand** — or to know what the tools do:

1. **The QSPI image, once.** Flash the release's `Misterio-DE25-qspi-<date>.jic` over JTAG, as Misterio-DE25's
   `boot/qspi/README.md` says, and put the board's configuration switch back to AS (QSPI) afterwards. The image holds
   the HPS boot loader and the HPS I/O configuration, not the core; nothing on the board ever writes it, the installer
   included.
2. **The SD card.** Write Terasic's DE25-Nano SD-card image (above) to the microSD card, put it in the board, connect
   the network and power it on. It boots Terasic's Linux.
3. **Log in.** Over ssh — or on the board's serial console, through the USB-C cable — as Terasic's stock user:
   `terasic`, password `123`. The board's address is the one your router gave it (`ip addr` on the console shows it).
4. **Copy the script and your Kickstart ROM** (named `KICK.ROM`) **to the board**, from your computer:

   ```sh
   scp bigmig_update.sh KICK.ROM terasic@<board address>:
   ```

5. **Install the script and run it**, on the board:

   ```sh
   sudo mkdir -p /media/fat/Scripts /media/fat/games/Amiga
   sudo cp bigmig_update.sh /media/fat/Scripts/
   sudo cp KICK.ROM /media/fat/games/Amiga/
   sudo bash /media/fat/Scripts/bigmig_update.sh
   ```

   It needs the network and a set clock (it waits for the network clock if it has to). It shows what is on the card
   and what is missing, asks you to confirm that the QSPI holds the release's image, asks once, and installs the set.
   It keeps every file it replaces and never touches another core's files or settings. To install from an unzipped
   release instead of the network: `sudo bash /media/fat/Scripts/bigmig_update.sh --from <release dir>`.

**Then:**

6. **Reboot** (`sudo reboot`). The first boot after an install starts BigMig once; if it hangs, a power cycle comes back
   with the previous default. Once BigMig has started, `sudo /media/fat/Scripts/bigmig_update.sh --set-default` makes it
   the core the board starts with.

From then on the script keeps the set current: running `sudo bash /media/fat/Scripts/bigmig_update.sh` again updates
or repairs an install. (The OSD's **Check Updates** row does not run it on the DE25 yet.)

</details>

### The Kickstart ROM

Use your own Kickstart ROM; we don't provide one. It goes where Minimig's does, as on the DE10-Nano: BigMig looks for
`/media/fat/games/Amiga/KICK.ROM` unless you pick another file in its OSD, so a ROM you already keep there for
Minimig is found. `bigmig-de25nano.sh --kickstart <file>` puts it there for you. To add it later, copy it over FTP,
as on MiSTer: connect to `ftp://root:1@<the board's address>` (user `root`, password `1`) and put the file into
`/media/fat/games/Amiga/` as `KICK.ROM`, then reset BigMig from the OSD. The installer says so if `games/Amiga` holds
no ROM.

### What goes where

| from the release | goes to |
|---|---|
| `BigMig.rbf` | `/media/fat/cores/BigMig.rbf` (and a 0-byte `/media/fat/BigMig.rbf`, the entry in Main's core list) |
| `MiSTer_BigMig` | `/media/fat/MiSTer_BigMig` — **do not rename it** |
| `Emu68.img` | `/media/fat/linux/Emu68.img` — the firmware, not a disk image; it also carries `bigmigHD.device`, which the Amiga finds at boot on its own autoconfig ROM board, so the hard-disk driver comes from the SD card and is never installed on an Amiga disk |
| `bigmig-de25.dtb` | `/media/fat/linux/bigmig-de25.dtb` — the firmware's device tree |
| `bigmig_update.sh` | `/media/fat/Scripts/bigmig_update.sh` (it copies itself there) |
| `BigMig_Guest_<date>.hdf` — the current BigMig guest disk, the same for both boards | `/media/fat/games/Amiga/`, with your other hard-disk images — never over a file that is already there |
| `MiSTer.ini` | only its `[BigMig]` section: `main=MiSTer_BigMig`, and `video_mode=9` if the section has none; every other line is left as it is |
| the Misterio-DE25 files in the release | Linux (6.18), its device tree and modules, BL31, the boot script and the services onto the SD card's two partitions; Main as `/media/fat/MiSTer` — Misterio-DE25's README lists them |

⚠ **Do not mix releases.** The core, Main, the firmware and the platform are versioned and tested together; a file
kept from an older set is the first thing to undo if something behaves strangely.

⚠ **The core and the platform go together.** The board accepts only a core whose HPS IO hash matches the QSPI image it
booted. Every BigMig release's core and the Misterio-DE25 files in it carry the same hash, `D921CDF7`.

### The guest disk

`BigMig_Guest_<date>.hdf` carries everything BigMig puts inside the Amiga, laid out like `SYS:`, with an installer.
It is the current BigMig guest disk — the same disk [BigMig for MiSTer](https://github.com/raparici/BigMig-Emu68A9)
ships, universal to both boards: every file on it is the same for the DE10-Nano and the DE25-Nano. Each release
carries the disk as it stands then, with the latest version of every file, so that one download has everything; the
disk's `Contents.txt` lists the version and checksum of each file. Its [README](https://github.com/raparici/BigMig-Emu68A9#the-guest-disk) tells the whole story; in short:

1. On the OSD's **Drives** page, make sure **BigMig HDs Board** is On, put the `.hdf` in a free **Disk** slot, and
   Reset. It appears as **`BMG0:`**, volume **BigMig**, and it never boots, whatever slot it is in.
2. Open it and double-click **Install** — or, from a Shell, `CD BigMig:` then `Execute Install`.
3. Reboot.

Install looks at what your system already has, under any name, and never replaces a file of yours without asking. It
logs to `SHARE:BigMig-Install.log` when the MiSTer Share is mounted, else to `RAM:BigMig-Install.log`.

| on the BigMig disk | Install puts it in | for |
|---|---|---|
| `Devs/AHI/bigmigAHI.audio` + `Devs/AudioModes/bigmigAHI` | `SYS:Devs/AHI/`, `SYS:Devs/AudioModes/` | 16-bit sound — the two go together |
| `AHI6/` — AHI 6.0 | `SYS:Devs/`, `SYS:Prefs/`, … | AHI itself, only if you say yes — offered when yours is older or missing |
| `Libs/Picasso96/ZZ9000.card`, `Devs/Monitors/ZZ9000`, `Devs/Picasso96Settings` | `SYS:Libs/Picasso96/`, `SYS:Devs/Monitors/`, `SYS:Devs/` | RTG — BigMig's screen modes are copied only when you have none |
| `Devs/Networks/ZZ9000Net.device`, `Devs/NetInterfaces/ZZ9000Net` | `SYS:Devs/Networks/`, `SYS:Devs/NetInterfaces/` | Ethernet |
| `Devs/DOSDrivers/CD0` … `CD3` | `SYS:Devs/DOSDrivers/` | the four CD drives |
| `Libs/mhi/mhibigmig.library` | `SYS:Libs/mhi/` | MP3 decoding for MHI players |
| `L/MiSTerFileSystem`, `Devs/dummy.device`, the `SHARE:` entry | `SYS:L/`, `SYS:Devs/`, your `SYS:Devs/MountList` | the MiSTer Share — and, if you say yes, a short block in `S:User-Startup` mounts it at every boot |
| `Utilities/RiVA` | `SYS:Utilities/` | MPEG-1 video; its tooltypes, credits, licence and source are in `Utilities/RiVA-README.txt` |
| `mpega/mpega.library` | `SYS:Libs/`, if you say yes | MP3 decoding in software |
| `WheelDriverAkiko/` | `SYS:WBStartup/`, `SYS:C/`, if you say yes | a wheel mouse, and Akiko's C2P |
| `3Dx2/` — BigMig 3Dx2 | `LIBS:`, if you say yes (or by the drawer's own **install-3dx2**) | 3D for Warp3D and MiniGL programs: our `Warp3D.library` and `minigl.library` |

`bigmigHD.device` is not on this disk: it comes with the firmware, from the SD card (see [What goes where](#what-goes-where)).
Not provided by the disk, and Install says so when it does not find them: **Picasso96** (2.0 is on Aminet,
[`driver/video/Picasso96.lha`](https://aminet.net/package/driver/video/Picasso96)), a **TCP/IP stack** for the
network, and **MUI**, which AHI Prefs 6 needs.

### Settings

BigMig's OSD is BigMig for MiSTer's, and its
[README](https://github.com/raparici/BigMig-Emu68A9#where-the-settings-live) describes every page: the Emu68 page
(Mode, 68882, FPU ROM, OMMX, Host Speed, Chip Speed, Chip Cache, the JIT Settings), the Zorro boards, the drives, the
guest disk and its Install. A row that does not apply to this board says so: `n/a (DE25)`. On this board the OMMX row
turns OMMX2 on or off.

Three rows are new in this release:

* **PPC** (the Emu68 page, under **M68K Mode**): **OFF** (Default) / ON. ON gives WarpOS programs their PowerPC on the
  second A76, from the next Reset. It is saved with the config slot.
* **Turbo Blitter** (the System page): **ON** (Default) / OFF — see [Turbo Blitter](#turbo-blitter).
* **Zero Lag** (the Audio & Video page): OFF, the default, / Genlock — see [Zero Lag: Genlock](#zero-lag-genlock).

### Turbo Blitter

**Turbo Blitter** (System page, **ON by default**) lets the AGA blitter also use the bus slots the CPU leaves idle, so a
big blit runs up to about twice as fast. The stock blitter steps only in the bus slots Agnus gives it; with Turbo on it
may also step in a slot the CPU is not using. Every other DMA channel, BLTPRI ("blitter nasty") and the blitter's own
busy and done signals behave as on the stock chip. StoneBench 1.91's blitter score on our board: **99.7** with the stock
blitter, **200.1** with the Turbo Blitter (five runs each; 200.1 again in this release's own run).

It is ON by default because BigMig is above all for the most demanding Amiga software of today: in our testing, demos
and games made for 68040 and 68060 AGA machines (The Black Lotus' among them) run well with it, and better.
⚠ **Some old demos and games that time themselves against the blitter or the beam break with it ON: switch it OFF for
them** (System page, Turbo Blitter: OFF — the stock, cycle-exact blitter). It applies at once, no Reset, and is saved
with the config slot. While it is ON, BigMig says "Turbo Blitter ON" each time the Amiga starts. It is not part of the
original chipset: the name follows UAE's fast blitter.

### Host Speed

* **Host Speed: 1400 MHz (Default) / 1600 / 1800 / 1800 MHz L3 1200.** The clock of the DE25-Nano's two Cortex-A76
  cores — the JIT's, the 3D engine's and the PowerPC's, so the Amiga speeds up with it; Linux and Main run on the A55s
  and keep their clock. 1400 MHz, the rated clock of this board's part, is the default, and **1800 MHz is the most
  BigMig offers**. Each row also sets the clock of the chip's DSU, the unit that holds the L3 cache and keeps the four
  cores' caches coherent: 933 MHz at 1400 (its rated clock), 800 at 1600, 900 at 1800, and **1200 MHz on "1800 MHz L3
  1200"**, the setting every figure in [Measured](#measured) is taken with. The row is saved per config slot and applied
  at the next Reset. Every power-on starts at 1400 MHz, and if a saved overclock ever stops BigMig from starting, the
  next start uses 1400 MHz by itself.

  ⚠ **Keep the board's own cooling.** The DE25-Nano ships from Terasic with an active heatsink, a fan, fitted: keep it
  fitted, connected and unmodified. The platform drives that fan for you: Main sets its speed from the chip's own
  temperature sensor, so it stays quiet at idle and speeds up only as the chip warms (and runs at full speed while a
  core loads, or if Main ever stops). Left to itself the stock fan runs loud, so if you disconnected, slowed or
  replaced it, put the original back before you run BigMig.

  ⚠ **1600, 1800 and "1800 MHz L3 1200" are an overclock**: the A76s above the 1400 MHz this board's part is rated for,
  and on "1800 MHz L3 1200" the DSU 29 % above its rated 933 MHz. **The DSU is shared by both clusters**: the A55s that
  run Linux and Main use the same L3 cache and the same coherency unit, so the L3 1200 row overclocks the part of the
  chip Linux runs on as well, and if your board is not stable at it, Linux and Main can fail, not only the Amiga. If
  that happens, choose 1800. You use these rows entirely at your own risk and you are solely responsible for any
  consequence; they come with no warranty. For information only, and not a promise about your board: on ours, with
  its original fan, a 31-minute soak of back-to-back benchmark runs at 1800 MHz L3 1200 kept the chip at 41.6 °C at
  most, and the fan stayed at its quiet 30 % floor. Host Speed in the OSD brings the clock back down to 1800, 1600 or
  1400 MHz at the next Reset.

---

## Source

The source and the build scripts of the core are in this repository; [`BUILDING.md`](BUILDING.md) gives their order
(the firmware is in
[Emu68-A964](https://github.com/raparici/Emu68-A964), Main in [Main_MiSTer](https://github.com/raparici/Main_MiSTer),
the platform in [Misterio-DE25](https://github.com/raparici/Misterio-DE25)). Developers who want to build it or
collaborate: reach us on [Discord](https://discord.gg/sJe9tj6cN) or in
[GitHub issues](https://github.com/raparici/BigMig-DE25Nano/issues).

---

## Reporting something that does not work

Reports are useful when we can reproduce them. Please include:

1. **Which release** — the date of the release
2. **Kickstart** and **Workbench** versions
3. **Host Speed** and the **JIT Settings** preset, or "defaults"
4. **WHDLoad** — with its version — or the **ADF** used
5. **What happened**, and a **screenshot** if there is anything to see

---

## Community

Questions, test builds and discussion: Discord — https://discord.gg/sJe9tj6cN

---

## Credits and licences

BigMig stands on other people's work, and most of the Amiga in it is theirs.

| part | authors | licence |
|---|---|---|
| **Minimig** — the original FPGA Amiga | Dennis van Weeren, Jakub Bednarski, Tobias Gubener, Sorgelig (Alexey Melnikov), Rok Krajnc and contributors | GPLv3 |
| **MiSTer framework** (`sys/`) | Sorgelig (Alexey Melnikov) and the MiSTer-devel contributors | each file carries its own licence: GPLv2 or later, GPLv3, and TEMLIB's for `ascal.vhd`; a file with no header falls under this repository's GPLv3, as upstream |
| **Emu68** — the JIT, its PowerPC JIT and the WarpOS `powerpc.library` in its ROM | Michal Schulz | MPL 2.0 |
| **BigMig for MiSTer** (BigMig-Emu68A9) — the DE10-Nano BigMig this core is the port of: the seam, the RTG card model, the 3Dx2 GPU, the hybrid Main | Ruben Aparicio (@raparici) | GPLv3 |
| **Minimig Hybrid** — the first hybrid Minimig, whose register blocks were the start of BigMig's seam | Mark Watson | see the Minimig Hybrid project |
| **ZZ9000** — the RTG card BigMig models, and its drivers | MNT Research GmbH / Lucie L. Hartmann and contributors | GPLv3 or later |
| **PiStorm** — the Emu68 community and PiStorm3D, whose MiniGL interface our `minigl.library` implements | the PiStorm and PiStorm3D developers, Steffen Haeuser among them | see each project |
| **BigMig 3Dx2** (`gpu/`) | the pixel pipeline is **RasterIX** by **ToNi3141**; the AXI crossbar Alex Forencich's `verilog-axi`; the FIFOs Dan Gisselquist's (ZipCPU); the setup units, the dispatcher, the memory ports and the changes to RasterIX are Ruben Aparicio's (@raparici) | GPLv3 (`verilog-axi`: MIT; the ZipCPU FIFOs: Apache 2.0) |
| **bigmigHD.device** and its autoboot ROM | Ruben Aparicio (@raparici), derived from Michal Schulz's `brcm-sdhc.device` and Emu68rom | MPL 2.0, as the originals |
| **bigmigAHI** — the card model and `bigmigAHI.audio` | `bigmigAHI.audio` is **Toni Wilen**'s UAESND AHI driver for WinUAE, adapted for BigMig by Ruben Aparicio (@raparici); the card model in the firmware, which implements the UAESND hardware, is Ruben Aparicio's | `bigmigAHI.audio`: GPLv2 or later, as Toni Wilen's driver; the card model: GPLv3 or later |
| **mhibigmig.library** | Ruben Aparicio (@raparici), after the ZZ9000's MHI driver by **Thomas Wenzel** and **Lucie L. Hartmann** (MNT Research) | GPLv3 or later, as the ZZ9000 MHI driver |
| **minimp3** — the MP3 decoder behind MHI | lieff and contributors | CC0 (public domain) |
| **MiSTer Share handler** (`MiSTerFileSystem`) | Sorgelig (Alexey Melnikov), from Niklas Ekström's a314 original; the fast path is ours | see Minimig for MiSTer |
| **mpega.library** — BigMig's build, on the guest disk | Sigbjørn "CISC" Skjæret's libmad-based clone, with Jarmo Laakkonen and Stephan Rupprecht; libmad by Underbit Technologies (Robert Leslie); the OMMX and OMMX2 synthesis and the one build for every CPU mode are ours | GPLv2 or later (libmad) |
| **RiVA** — the MPEG-1 video player on the guest disk | Stephen Fellner, with László Török and the Apollo Team; Henryk Richter (bax) — the rework, AMMX and the audio; BigMig's changes (OMMX2, OMMX or the 68k code in one program, the shutdown and AHI fixes) by Ruben Aparicio (@raparici) | GPLv2 — source: `Utilities/RiVA-README.txt` |
| **AHI 6.0** on the guest disk | Martin Blom; `paula.audio` and `toccata.audio` are public domain | GPL and LGPL (`AHI6/COPYING`, `COPYING.LIB`, `COPYING.DRIVERS`); Aminet's binaries, unchanged; source on Aminet: [`driver/audio/ahisrc`](https://aminet.net/package/driver/audio/ahisrc) |
| **WheelDriver, FreeWheel, SetAkiko** on the guest disk | Alastair M. Robinson, as Minimig for MiSTer ships them | see the tools' own notes |
| **The DE25-Nano port** — the seam on the A76, the chip-RAM mirror, the PAL/NTSC clock switch, the RTG scan-out, the frame buffer on the fabric LPDDR4 | Ruben Aparicio (@raparici) | GPLv3 |
| **Misterio-DE25** — the platform, its own repository | Ruben Aparicio (@raparici), on MiSTer's framework | GPL-3.0 (GPL-2.0 kernel side) |
| **Quartus Prime Pro fixes** in Minimig and `sys/` files: `sdram_ctrl.v`'s separate tri-state, the block-local initialisers in `userio.v` and `hps_ext.v`, `hps_io.sv`'s PS/2 declarations, `hq2x.sv`'s `Blend.Result`, `osd.v` and `video_mixer.sv` | after **Retro25**'s public patches (worstcasebc) | GPL-3.0-or-later |
| **Main's arm64 layer** (`de25/` in [Main_MiSTer](https://github.com/raparici/Main_MiSTer)) | drew on the public DE25-Nano ports **Retro25** (worstcasebc) and **MiSTer-DE25-Nano** (ahmadexp) | GPL-3.0 |
| **MiSTer's video filters, gamma curves, shadow masks and presets** — `bigmig-de25nano.sh` downloads them from [Filters_MiSTer](https://github.com/MiSTer-devel/Filters_MiSTer), [ShadowMasks_MiSTer](https://github.com/MiSTer-devel/ShadowMasks_MiSTer) and [Presets_MiSTer](https://github.com/MiSTer-devel/Presets_MiSTer) when it makes the card; we do not ship them | the MiSTer-devel contributors | their repositories state no licence: that is why they come from upstream, not from us |
| **Altera** — Quartus, the Agilex 5 HPS, the MIT DE25-Nano baseline design our HPS system is built from, the IP | Altera | MIT-0 where marked; Altera IP: programming of Altera devices only |
| **Terasic** — the DE25-Nano, and its public U-Boot, TF-A and Linux trees, on which the platform is built | Terasic | as each tree |
| **An early MiSTer port to the DE25-Nano**, with a Minimig already partly running on it, which we met along the way | Kasper Olesen | — |

⚠ **The firmware in this repository's releases is a compiled binary.** Its source is in its own repository,
[Emu68-A964](https://github.com/raparici/Emu68-A964), under its own licence (MPL 2.0).

If we have got an attribution wrong or left one out, please tell us — that is a bug like any other.

---

The Amiga side of this core is Minimig's, and we track it. Changes that belong upstream should go upstream.
