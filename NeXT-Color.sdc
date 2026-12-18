derive_pll_clocks
derive_clock_uncertainty

# core specific constraints

# ----------------------------------------------------------------------------
# Pixel-clock domain (rtl/pll_vid.v, 100 MHz) -- asynchronous to everything.
# ----------------------------------------------------------------------------
# sys_top.sdc groups only the main core PLL, so a second PLL would land in no
# group and every framework path touching CLK_VIDEO would be timed against
# unrelated domains (MacQuadra800.sdc and MacLC.sdc learned this).  The
# clk_sys <-> clk_vid crossings are 2FF synchronizers (*_meta) and the
# quasi-static TMC timing registers (tc_vtiming re-samples them).
set_clock_groups -asynchronous -group [get_clocks {emu|pllv|*|divclk}]

set_false_path -to [get_keepers {*_meta*}]

# ----------------------------------------------------------------------------
# The AP68040 on clk_cpu (58 MHz, 2 x clk_sys, same PLL, aligned edges).
# rtl/next_ap68040.sv runs the core's bus, its transfer FSM, the store buffer
# and the snoop presenter on clk_cpu under bclk_en, which is high only in the
# clk_cpu cycles that end on a clk_sys edge.  Every register that talks to
# clk_sys logic (tc_machine) therefore launches and captures only on clk_sys
# edges: the paths between the two clocks are a full clk_sys period, two
# clk_cpu cycles.  The exception is the bclk_en phase detector, whose
# clk_sys -> clk_cpu paths are single-cycle by design.
# derive_pll_clocks names the clocks by PLL counter, so find them by period:
# the main PLL's pair whose periods are exactly 2:1 (clk_ram is 3 x clk_sys).
# (This used to match 17.544/35.088 ns, i.e. 57/28.5 MHz only, so on the
# 66/33 MHz builds the multicycles below were silently dropped.)
# ----------------------------------------------------------------------------
set ntc_cpu_clk ""
set ntc_sys_clk ""
foreach_in_collection c [get_clocks {emu|pll|*divclk}] {
	set pc [get_clock_info -period $c]
	foreach_in_collection s [get_clocks {emu|pll|*divclk}] {
		set ps [get_clock_info -period $s]
		if {abs($ps - 2.0 * $pc) < 0.05} {
			set ntc_cpu_clk [get_clock_info -name $c]
			set ntc_sys_clk [get_clock_info -name $s]
		}
	}
}
if {$ntc_cpu_clk ne ""} {
	post_message -type info "NeXT-Color.sdc: clk_cpu = $ntc_cpu_clk, clk_sys = $ntc_sys_clk"
}
if {$ntc_cpu_clk ne "" && $ntc_sys_clk ne ""} {
	set_multicycle_path -from [get_clocks $ntc_cpu_clk] -to [get_clocks $ntc_sys_clk] -setup -start 2
	set_multicycle_path -from [get_clocks $ntc_cpu_clk] -to [get_clocks $ntc_sys_clk] -hold  -start 1
	set_multicycle_path -from [get_clocks $ntc_sys_clk] -to [get_clocks $ntc_cpu_clk] -setup -end 2
	set_multicycle_path -from [get_clocks $ntc_sys_clk] -to [get_clocks $ntc_cpu_clk] -hold  -end 1
	# the phase detector: clk_sys's toggle seen on the very next clk_cpu edge
	set_multicycle_path -from [get_registers {*|cpu|g_bclk.ph_sys}] -to [get_clocks $ntc_cpu_clk] -setup -end 1
	set_multicycle_path -from [get_registers {*|cpu|g_bclk.ph_sys}] -to [get_clocks $ntc_cpu_clk] -hold  -end 0
	# bus-rate (bclk_en) registers on clk_cpu: BIU bus pins and next_ap68040's
	# bus adapter & store buffer only launch and capture on bclk_en (every 2nd clk_cpu)
	set ntc_bclk_src [get_registers {*|cpu|cpu|biu|a_o[*] *|cpu|cpu|biu|siz[*] *|cpu|cpu|biu|tt[*] *|cpu|cpu|biu|tm[*] *|cpu|cpu|biu|ts_n *|cpu|cpu|biu|rw_n *|cpu|cpu|biu|d_o[*] *|next_ap68040:cpu|cst[*] *|next_ap68040:cpu|xa[*] *|next_ap68040:cpu|xsiz[*] *|next_ap68040:cpu|xrd *|next_ap68040:cpu|xcode *|next_ap68040:cpu|xfc[*] *|next_ap68040:cpu|beat[*] *|next_ap68040:cpu|xlast *|next_ap68040:cpu|xpost *|next_ap68040:cpu|wb_cap *|next_ap68040:cpu|ta_n *|next_ap68040:cpu|store_buffer|*}]
	set ntc_bclk_dst [get_registers {*|next_ap68040:cpu|lq[*] *|next_ap68040:cpu|d_i[*] *|next_ap68040:cpu|ta_n *|next_ap68040:cpu|tea_n *|next_ap68040:cpu|tci_n *|next_ap68040:cpu|avec_n *|next_ap68040:cpu|cst[*] *|next_ap68040:cpu|xa[*] *|next_ap68040:cpu|xsiz[*] *|next_ap68040:cpu|xrd *|next_ap68040:cpu|xcode *|next_ap68040:cpu|xfc[*] *|next_ap68040:cpu|beat[*] *|next_ap68040:cpu|xlast *|next_ap68040:cpu|xpost *|next_ap68040:cpu|wb_cap *|next_ap68040:cpu|fill_stb *|next_ap68040:cpu|fill_line[*] *|next_ap68040:cpu|store_buffer|*}]
	if {[get_collection_size $ntc_bclk_src] > 0 && [get_collection_size $ntc_bclk_dst] > 0} {
		set_multicycle_path -from $ntc_bclk_src -to $ntc_bclk_dst -setup -end 2
		set_multicycle_path -from $ntc_bclk_src -to $ntc_bclk_dst -hold  -end 1
	}
} else {
	post_message -type critical_warning "NeXT-Color.sdc: clk_cpu/clk_sys not found; CPU2X paths are not constrained as multicycle"
}

# ----------------------------------------------------------------------------
# External MiSTer SDR SDRAM (rtl/sdram.sv, phase-shifted outclk_3 -> SDRAM_CLK)
# ----------------------------------------------------------------------------
# outclk_3 (clk_ram_ph) lags clk_ram (outclk_1) by +4.598 ns (+144 deg = 8 VCO
# half-taps @ 870 MHz) and drives SDRAM_CLK via altddio_out (datain_h=1, l=0),
# giving +4.60 ns command/write setup across 128 MB dual-rank nCS inverters and
# a 6.90 ns CL=2 read capture window into FAST_INPUT_REGISTER dout[*].
# All SDRAM_* registers are locked in dedicated I/O silicon (sys/sys.tcl
# FAST_INPUT_REGISTER / FAST_OUTPUT_REGISTER / FAST_OUTPUT_ENABLE_REGISTER),
# so cut un-routable external pad paths to keep Fitter effort on fabric timing.
# ----------------------------------------------------------------------------
set ntc_ram_ph_pin [get_pins {emu|pll|pll_inst|altera_pll_i|general[3].gpll~PLL_OUTPUT_COUNTER|divclk}]
if {[get_collection_size $ntc_ram_ph_pin] > 0} {
	create_generated_clock -name SDRAM_CLK -source $ntc_ram_ph_pin [get_ports {SDRAM_CLK}]
	set_clock_groups -exclusive \
		-group [get_clocks {SDRAM_CLK emu|pll|pll_inst|altera_pll_i|*[*].*|divclk}] \
		-group [get_clocks {emu|pllv|*|divclk}] \
		-group [get_clocks {pll_hdmi|pll_hdmi_inst|altera_pll_i|*[0].*|divclk}] \
		-group [get_clocks {pll_audio|pll_audio_inst|altera_pll_i|*[0].*|divclk}] \
		-group [get_clocks {spi_sck}] \
		-group [get_clocks {hdmi_sck}] \
		-group [get_clocks {*|h2f_user0_clk}] \
		-group [get_clocks {FPGA_CLK1_50}] \
		-group [get_clocks {FPGA_CLK2_50}] \
		-group [get_clocks {FPGA_CLK3_50}]
	set_false_path -from [get_ports {SDRAM_DQ[*]}]
	set_false_path -to   [get_ports {SDRAM_A[*] SDRAM_BA[*] SDRAM_DQML SDRAM_DQMH SDRAM_nCS SDRAM_nRAS SDRAM_nCAS SDRAM_nWE SDRAM_CKE SDRAM_DQ[*]}]
}

# ----------------------------------------------------------------------------
# LTC2308 ADC interface (rtl/next_audio_adc.sv, SCK_DIV=2, LONG_CONVST=1)
# ----------------------------------------------------------------------------
set_max_delay 18.000 -from [get_ports ADC_SDO]
set_min_delay  0.000 -from [get_ports ADC_SDO]
set_max_delay 18.000 -to [get_ports {ADC_SCK ADC_SDI ADC_CONVST}]
set_min_delay  0.000 -to [get_ports {ADC_SCK ADC_SDI ADC_CONVST}]
