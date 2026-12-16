# Prebuilt MiSTer Binaries (`bender65816/NeXT-Color_MiSTer`)

Ready-to-run NeXTstation Turbo Color FPGA bitstream, paired `Main_MiSTer` ARM binary, and Rev 3.3 v74 Turbo boot ROM corresponding to consolidated [`MiSTer-devel/NeXT-Color_MiSTer` PR #17](https://github.com/MiSTer-devel/NeXT-Color_MiSTer/pull/17) (`pr/turbo-color-complete`) and `Main_MiSTer` `support/next/` updates (PRs #1461, #1462, and #1463 — all now merged upstream), verified end-to-end on DE10-Nano hardware through a complete two-stage NeXTSTEP 3.3 installation and 1120x832 color Workspace desktop.

## Installation on MiSTer SD Card

1. **Core bitstream**: Copy `NeXT-Color-bender-beta_20261215.rbf` to `/media/fat/_Computer/` (or `/media/fat/_Test/`). It appears in the MiSTer menu as **`NeXT-Color-bender-beta`** alongside any existing `NeXT-Color` core and shares `/media/fat/games/NeXT-Color/`.
2. **Paired `MiSTer` binary** *(includes `Main_MiSTer` PRs #1461, #1462, and #1463, all now merged in `MiSTer-devel/Main_MiSTer`; needed only until the next official MiSTer binary release rolls out)*: Back up `/media/fat/MiSTer`, copy `releases/MiSTer` to `/media/fat/MiSTer`, and reboot MiSTer.
3. **Boot ROM**: Copy `releases/boot0.rom` (NeXTstation Turbo Rev 3.3 v74) to `/media/fat/games/NeXT-Color/boot0.rom`.

## Included Improvements (`NeXT-Color_MiSTer` PR #17)

- **Shared Floppy/SCSI DMA, 53C90 ESP, `bfd` Install Fix & HDD Formatting (`Main_MiSTer` #1461 — merged)**: Fixes `flp_active` overrun handover, `ESPCTRL_RESET` RMW preservation across `bfd` Stage-1 floppy boot and `ESPCTRL_FLUSH` 16-byte tail descriptor pumps, `MODE_DMA=0` multi-sector `TRANSFER PAD` (`0x98`/`0x18`), missing ESP commands (`0x45`, `0x1A`, `0x27`, `0xC1..0xC3`, immediate `MESSAGE REJECT`, `MSG_ABORT`, `MSG_DEVICERESET`), fixed-VHD `conectix` footer stripping, `<32,768`-cylinder 4.3BSD CHS geometry scaling, and HDD formatting/verification CDBs (`FORMAT UNIT`, `MODE SELECT/SENSE 6/10`, `READ DEFECT DATA 10`, `VERIFY`, `WRITE AND VERIFY`, `SYNCHRONIZE CACHE`).
- **8 x 64 KiB HDD Write-Coalescing Cache (`Main_MiSTer` #1462 — merged)**: Coalesces 512-byte synchronous SCSI write bursts with `SYNCHRONIZE CACHE` (`0x35`) flush during `newfs` and `BuildDisk.app` OS installation.
- **CD-ROM Redbook Audio Streaming**: 44.1 kHz stereo CDDA ping-pong playback on CD-ROM slot 3 (`PLAY AUDIO`, `PAUSE/RESUME`, `READ SUB-CHANNEL`) mixed with KMS Sound-Out via a saturating stereo adder.
- **Sound-In CODEC & TDMA Channel 2**: 8,012 Hz G.711 mu-law recording via DE10-Nano LTC2308 ADC + 321-tap M10K FIR anti-aliasing filter (`Input > Audio input: Silence / ADC`) and KMS digital loopback (`$C7`).
- **Switchable 24 KB / 96 KB DSP56001 External SRAM**: OSD option (`Advanced > DSP memory: 24KB / 96KB`) expanding external DSP SRAM to `32K x 24` words in M10Ks with NeXT A15 X/Y/P bank aliasing.
- **Persistent MCCS1850 NVRAM**: Mountable 64-byte `.nvr` image on SD slot 6 (`Advanced > NVRAM` + `Save NVRAM` / `Load NVRAM`) with magic-nibble + 16-bit one's-complement checksum validation and 1 s debounced auto-save.
- **64-Bit DDR3 VRAM Write Coalescing & Full 528-Entry Bt463 RAMDAC**: Coalesces consecutive 32-bit VRAM stores into 64-bit DDR3 QWORD writes (-83% active scan-out write stall overhead) and implements all 528 Bt463 palette entries, 4 cursor colors, 3-byte auto-incrementing `ISR`/`OSR`, and 16 window-type registers.
- **16-Entry KMS Keyboard FIFO & AT&T 7213 Multicast/RX Deferral**: Prevents dropped keystrokes or `KM_OVERRUN` under rapid typing and adds IEEE 802.3 multicast filtering, `!brx_ready` frame deferral, 50 us RX polling, and unified 64-bit DDR staging.
- **Cyclone V Area & Timing Reclamation**: 4-port AP68040 AG regfile, bypass-free Port-A D-cache tag M10Ks, binary cold DMU return FSMs, single-AGU/7-MLAB-stack/epoch-`u_pstore` DSP56001, `SINGLE_CLOCK` Z8530 SCC, shared 1-channel `next_sound_output` (-8 DSPs), 1-byte-lane `next_floppy` serializer, and dual-bank M10K TDMA `Start`/`Stop` pointers — fitting all new hardware in **39,951 / 41,910 ALMs (95.3%, -1,370 ALMs vs upstream)** at `52 / 26 / 78 MHz` (`SEED 5`) with **0.000 TNS** (`+0.211 ns` HDMI setup, `+1.605 ns` `clk_cpu`, `+1.463 ns` `clk_ram`, `+1.025 ns` `clk_sys`, `+0.229 ns` worst hold).

## Checksums

| File | Size | MD5 | SHA-256 |
| --- | --- | --- | --- |
| `NeXT-Color-bender-beta_20261215.rbf` | 4,497,348 B | `02142f92a2508cf6dad4f8e35c284475` | `07dd835f59716dcb906993bcf0f2256edd0301d8d723312cb61b52fdb7dad0d7` |
| `MiSTer` (`Main_MiSTer` #1461–#1463) | 1,481,528 B | `119468f883755c3d3a9982922c5e3e12` | `d290d66977699b466602caee30bfdbb513e158686be1e6365f1424aca7507274` |
| `boot0.rom` (Rev 3.3 v74) | 131,072 B | `dadf3fb6b6b18b2d325eb42b61d83175` | `d6d1bb6ec22eb7e8b5ce847012e46d026fea8088bade3a997f59076b86ae4ba2` |
