# Prebuilt MiSTer Binaries (`bender65816/NeXT-Color_MiSTer`)

Ready-to-run NeXTstation Turbo Color FPGA bitstream, paired `Main_MiSTer` ARM binary, and Rev 3.3 v74 Turbo boot ROM corresponding to consolidated [`MiSTer-devel/NeXT-Color_MiSTer` PR #17](https://github.com/MiSTer-devel/NeXT-Color_MiSTer/pull/17) (`pr/turbo-color-complete`) and `Main_MiSTer` `support/next/` updates (PRs #1461, #1462, and #1463 — all now merged upstream), verified end-to-end on DE10-Nano hardware through a complete two-stage NeXTSTEP 3.3 installation and 1120x832 color Workspace desktop.

## Installation on MiSTer SD Card

1. **Core bitstream**: Copy `NeXT-Color-bender-beta_20261216.rbf` to `/media/fat/_Computer/` (or `/media/fat/_Test/`). It appears in the MiSTer menu as **`NeXT-Color-bender-beta`** alongside any existing `NeXT-Color` core and shares `/media/fat/games/NeXT-Color/`.
2. **Paired `MiSTer` binary** *(includes `Main_MiSTer` PRs #1461, #1462, and #1463, all now merged in `MiSTer-devel/Main_MiSTer`; needed only until the next official MiSTer binary release rolls out)*: Back up `/media/fat/MiSTer`, copy `releases/MiSTer` to `/media/fat/MiSTer`, and reboot MiSTer.
3. **Boot ROM**: Copy `releases/boot0.rom` (NeXTstation Turbo Rev 3.3 v74) to `/media/fat/games/NeXT-Color/boot0.rom`.

## Included Improvements (`NeXT-Color_MiSTer` PR #17)

- **Shared Floppy/SCSI DMA, 53C90 ESP, `bfd` Install Fix & HDD Formatting (`Main_MiSTer` #1461 — merged)**: Fixes `flp_active` overrun handover, `ESPCTRL_RESET` RMW preservation across `bfd` Stage-1 floppy boot and `ESPCTRL_FLUSH` 16-byte tail descriptor pumps, `MODE_DMA=0` multi-sector `TRANSFER PAD` (`0x98`/`0x18`), missing ESP commands (`0x45`, `0x1A`, `0x27`, `0xC1..0xC3`, immediate `MESSAGE REJECT`, `MSG_ABORT`, `MSG_DEVICERESET`), fixed-VHD `conectix` footer stripping, `<32,768`-cylinder 4.3BSD CHS geometry scaling, and HDD formatting/verification CDBs (`FORMAT UNIT`, `MODE SELECT/SENSE 6/10`, `READ DEFECT DATA 10`, `VERIFY`, `WRITE AND VERIFY`, `SYNCHRONIZE CACHE`).
- **8 x 64 KiB HDD Write-Coalescing Cache (`Main_MiSTer` #1462 — merged)**: Coalesces 512-byte synchronous SCSI write bursts with `SYNCHRONIZE CACHE` (`0x35`) flush during `newfs` and `BuildDisk.app` OS installation.
- **CD-ROM Redbook Audio Streaming**: 44.1 kHz stereo CDDA ping-pong playback on CD-ROM slot 3 (`PLAY AUDIO`, `PAUSE/RESUME`, `READ SUB-CHANNEL`) mixed with KMS Sound-Out via a saturating stereo adder.
- **Sound-In CODEC & TDMA Channel 2**: 8,012 Hz G.711 mu-law recording via DE10-Nano LTC2308 ADC + 321-tap M10K FIR anti-aliasing filter (`Input > Audio input: Silence / ADC`) and KMS digital loopback (`$C7`).
- **Switchable 24 KB / 96 KB DSP56001 External SRAM**: OSD option (`Advanced > DSP memory: 24KB / 96KB`) expanding external DSP SRAM to `32K x 24` words in M10Ks with NeXT A15 X/Y/P bank aliasing.
- **Persistent MCCS1850 NVRAM**: Mountable 64–512 byte `.nvr`/`.ram` image on SD slot 6 (`Advanced > NVRAM` + `Save NVRAM` / `Load NVRAM`) with non-NVRAM file overwrite protection, selective OSD field patching on `Apply and reset`, magic-nibble + 16-bit one's-complement checksum validation, and 1 s debounced auto-save.
- **64-Bit DDR3 VRAM Write Coalescing & Full 528-Entry Bt463 RAMDAC**: Coalesces consecutive 32-bit VRAM stores into 64-bit DDR3 QWORD writes (-83% active scan-out write stall overhead) and implements all 528 Bt463 palette entries, 4 cursor colors, 3-byte auto-incrementing `ISR`/`OSR`, and 16 window-type registers.
- **16-Entry KMS Keyboard FIFO & AT&T 7213 Multicast/RX Deferral**: Prevents dropped keystrokes or `KM_OVERRUN` under rapid typing and adds IEEE 802.3 multicast filtering, `!brx_ready` frame deferral, 50 us RX polling, and unified 64-bit DDR staging.
- **56 MHz CPU / 28 MHz System / 84 MHz +90-deg Phase-Shifted SDRAM**: 4th PLL output (`outclk_3` at `+2.98 ns`) driving `SDRAM_CLK` via `altddio_out` with 4-corner timing closure (`SEED 1`, **0.000 TNS** across all 4 corners on 100% stock `sys/`).
- **Authentic Brooktree Bt463 RAMDAC Scan-Out Pipeline**: Multi-lane bus serializer, dual-clock `528 x 24` palette RAMs, `16 x 24` Window Type Table, read/blink plane masks, overlay plane colors, and hardware cursor priority in a 2-stage `100 MHz` `clk_vid` pipeline (`+0.733 ns` setup slack).
- **DSP56001 44.1 kHz SSI Digital Audio & 3-Way Stereo Mixer**: Full 16-bit `CRA`/`CRB`, `8/12/16/24`-bit word lengths, `SHFD`, `SSISR`, all 4 SSI interrupt vectors (`P:$000C..$0012` including `ROE`/`TUE` exception vectors), wideband `44.1 kHz` ADC input tap, 3-way saturating stereo mixer (`KMS` + `CDDA` + `DSP SSI`), and phase-accumulated `44.1 -> 48 kHz` linear audio interpolator.
- **Online Virtual NeXT 400/300 DPI Laser Printer (`$0200F000` + `C_PRINTER` TDMA)**: Full `"COPY. NeXT 1987"` identification, Canon serial status responder (`Letter` / `A4` / `Off` OSD cassette selection), and `C_PRINTER` raster DMA page pacing for end-to-end NeXTSTEP `np0` / `npd` / `lpr` Display PostScript printing.
- **Bus, Timer, SCC, Ethernet, Storage & NVRAM Accuracy**: 68040 `RESET` instruction peripheral warm-reset, live decrementing Hardclock + CSR-write IRQ clear, sub-longword device bus errors, Z8530 `10 MHz` clock mux + `RR1[6]` framing error + BRG zero-count + `UART_RTS/CTS/DTR/DSR`, AT&T 7213 `!EN_EOP` TX scatter-gather + IEEE 802.3 FCS CRC-32, 53C90 bus-reset CDDA stop + `READ/WRITE(12)`, 82077AA `MT=1` multi-track rollover + runtime `fdform`, unified `16 x 17` M10K KMS event FIFO + M10K keymap + `$C7` `ASNDOUT`, OSD `Boot display` (`Graphical` / `Verbose`), and ROM-MAC seeded default NVRAM with automatic blank `.nvr` save.
- **Cyclone V Area & Timing Fit (100% Stock `sys/`)**: Fits all NeXTstation Turbo Color peripherals in **41,343 / 41,910 ALMs (98.6%)** and **473 / 553 M10Ks (85.5%)** at `56 / 28 / 84 MHz` (`SEED 1`) with **0.000 TNS** across all 4 corners (`+0.106 ns` HDMI setup, `+0.086 ns` `clk_cpu`, `+0.782 ns` `clk_ram`, `+0.765 ns` `clk_sys`, `+0.733 ns` `clk_vid`, `+0.059 ns` worst hold).

## Checksums

| File | Size | MD5 | SHA-256 |
| --- | --- | --- | --- |
| `NeXT-Color-bender-beta_20261216.rbf` | 4,555,040 B | `eddbbb61765e245523a9decdcf730957` | `284b7397d398671dd78de63b257864b073d564736e5c381eca5d84b03dab835c` |
| `MiSTer` (`Main_MiSTer` #1461–#1463) | 1,481,528 B | `119468f883755c3d3a9982922c5e3e12` | `d290d66977699b466602caee30bfdbb513e158686be1e6365f1424aca7507274` |
| `boot0.rom` (Rev 3.3 v74) | 131,072 B | `dadf3fb6b6b18b2d325eb42b61d83175` | `d6d1bb6ec22eb7e8b5ce847012e46d026fea8088bade3a997f59076b86ae4ba2` |
