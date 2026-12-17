#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${OUT:-/tmp/tb_tc_timers_tmc}"
mkdir -p "$OUT"

echo "== lint: tc_timers.sv & tc_tmc.sv"
verilator --lint-only -Wall --top-module tc_timers "$ROOT/rtl/tc_timers.sv"
verilator --lint-only -Wall --top-module tc_tmc "$ROOT/rtl/tc_tmc.sv"

echo "== build & run tb_tc_timers_tmc"
verilator --binary --timing -Wno-fatal \
	--top-module tb_tc_timers_tmc -Mdir "$OUT/obj" -o tb_tc_timers_tmc \
	"$ROOT/rtl/tc_timers.sv" "$ROOT/rtl/tc_tmc.sv" "$ROOT/verilator/unit/tb_tc_timers_tmc.sv" > "$OUT/build.log" 2>&1 \
	|| { cat "$OUT/build.log"; exit 1; }
"$OUT/obj/tb_tc_timers_tmc"
