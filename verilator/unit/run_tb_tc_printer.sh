#!/usr/bin/env bash
# Lint rtl/tc_printer.sv and rtl/tc_tdma.sv (verilator -Wall) and build + run
# verilator/unit/tb_tc_printer.sv.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${OUT:-/tmp/tb_tc_printer}"
mkdir -p "$OUT"

echo "== lint: verilator --lint-only -Wall rtl/tc_printer.sv"
verilator --lint-only -Wall --top-module tc_printer "$ROOT/rtl/tc_printer.sv"

echo "== lint: verilator --lint-only -Wall rtl/tc_tdma.sv"
verilator --lint-only -Wall --top-module tc_tdma "$ROOT/rtl/tc_tdma.sv"

echo "== build tb_tc_printer"
verilator --binary --timing --timescale 1ns/1ps -Wno-fatal \
	--top-module tb_tc_printer -Mdir "$OUT/obj" -o tb_tc_printer \
	"$ROOT/rtl/tc_printer.sv" "$ROOT/rtl/tc_tdma.sv" \
	"$ROOT/verilator/unit/tb_tc_printer.sv" > "$OUT/build.log" 2>&1 \
	|| { cat "$OUT/build.log"; exit 1; }

echo "== run"
"$OUT/obj/tb_tc_printer"
