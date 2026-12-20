#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${OUT:-/tmp/tb_tc_enet}"
mkdir -p "$OUT"

echo "== lint: tc_enet.sv & tc_tdma.sv & next_floppy.sv"
PAI=(); verilator -Wno-PROCASSINIT -E /dev/null >/dev/null 2>&1 && PAI=(-Wno-PROCASSINIT)
verilator --lint-only -Wall --top-module tc_enet "$ROOT/rtl/tc_enet.sv"
verilator --lint-only -Wall --top-module tc_tdma "$ROOT/rtl/tc_tdma.sv"
verilator --lint-only -Wall -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM "${PAI[@]}" -Wno-WIDTHEXPAND \
	--top-module next_floppy "$ROOT/rtl/next_floppy.sv"

echo "== build & run tb_tc_enet"
verilator --binary --timing -Wno-fatal \
	--top-module tb_tc_enet -Mdir "$OUT/obj" -o tb_tc_enet \
	"$ROOT/rtl/tc_tdma.sv" "$ROOT/rtl/tc_enet.sv" "$ROOT/verilator/unit/tb_tc_enet.sv" > "$OUT/build.log" 2>&1 \
	|| { cat "$OUT/build.log"; exit 1; }
"$OUT/obj/tb_tc_enet"
