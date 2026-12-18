//============================================================================
//  tc_rom -- 128 KB boot ROM (Rev 3.3 v74) backed in DDR3 with 4 KB M10K cache.
//
//  The full 128 KB image ($01000000..$0101FFFF) lives in HPS DDR3 at ARM byte
//  address $30200000 (64-bit DDRAM_ADDR $06040000..$06043FFF, immediately
//  above the 2 MB VRAM window at $06000000..$0603FFFF) and is cached on-chip
//  in a 4 KB direct-mapped M10K line cache (256 x 16-byte lines, 6 M10Ks
//  total including tag RAM and loader write FIFO -- saving 122 M10Ks vs a
//  flat 32K x 32 on-chip ROM store).
//
//  Loader path (clk_sys -> 64x32 M10K FIFO -> clk_ram 1-beat DDR3 writes):
//    Big-endian 16-bit halfwords at byte address {waddr[16:1], 1'b0} stream
//    into wf_mem during ioctl_download; ioctl_wait throttles hps_io if 48+
//    entries accumulate.  Once wf_mem drains to DDR3, a 256-cycle sweep
//    clears tag_mem before any CPU ROM fetch proceeds.
//
//  CPU read path (clk_sys, 32-bit big-endian longword at raddr[16:2]):
//    Cache hits complete in 2 clk_sys clocks (identical to flat M10K tc_rom).
//    Cache misses issue a 2-beat (16-byte) DDR3 burst on clk_ram, fill all
//    four longwords into dat_even/dat_odd, update tag_mem, and acknowledge.
//============================================================================

module tc_rom
#(
	parameter [28:0] ROM_BASE = 29'h0604_0000     // ARM byte $30200000 / 8
)
(
	input             clk_sys,
	input             clk_ram,
	input             reset,
	input             ddr_hold,

	// loader: big-endian halfword at byte address {waddr, 1'b0} (clk_sys)
	input             we,
	input      [16:1] waddr,
	input      [15:0] wdata,
	output            ioctl_wait,

	// machine read beat port (clk_sys)
	input             req,
	input      [16:2] raddr,
	output reg [31:0] rdata,
	output reg        ack,

	// DDR3 master port (clk_ram)
	input             DDRAM_BUSY,
	output reg  [7:0] DDRAM_BURSTCNT,
	output reg [28:0] DDRAM_ADDR,
	input      [63:0] DDRAM_DOUT,
	input             DDRAM_DOUT_READY,
	output reg        DDRAM_RD,
	output reg [63:0] DDRAM_DIN,
	output reg  [7:0] DDRAM_BE,
	output reg        DDRAM_WE
);

//----------------------------------------------------------------------------
// Loader write FIFO: 64 x 32 SDP M10K (1 M10K), clk_sys -> clk_ram
//----------------------------------------------------------------------------
reg  [6:0] wf_wp;
reg  [6:0] wf_rp_sys;
reg  [6:0] wf_wp_ram;
reg  [6:0] wf_rp;
wire [31:0] wf_q;

wire [6:0] wf_used  = wf_wp - wf_rp_sys;
wire       wf_empty = (wf_wp == wf_rp_sys);
wire       wf_full  = (wf_wp[5:0] == wf_rp_sys[5:0]) && (wf_wp[6] != wf_rp_sys[6]);
wire       wf_push  = we && !wf_full;
assign     ioctl_wait = (wf_used >= 7'd48);

`ifdef VERILATOR
reg [31:0] wf_mem_m [0:63];
reg [31:0] wf_q_r;
always @(posedge clk_sys) if (wf_push) wf_mem_m[wf_wp[5:0]] <= {waddr, wdata};
always @(posedge clk_ram) wf_q_r <= wf_mem_m[wf_rp[5:0]];
assign wf_q = wf_q_r;
`else
altsyncram wf_mem
(
	.clock0    (clk_sys),
	.wren_a    (wf_push),
	.address_a (wf_wp[5:0]),
	.data_a    ({waddr, wdata}),
	.q_a       (),

	.clock1    (clk_ram),
	.address_b (wf_rp[5:0]),
	.q_b       (wf_q),

	.aclr0(1'b0), .aclr1(1'b0),
	.addressstall_a(1'b0), .addressstall_b(1'b0),
	.byteena_a(1'b1), .byteena_b(1'b1),
	.clocken0(1'b1), .clocken1(1'b1), .clocken2(1'b1), .clocken3(1'b1),
	.data_b({32{1'b1}}), .eccstatus(),
	.rden_a(1'b1), .rden_b(1'b1), .wren_b(1'b0)
);
defparam
	wf_mem.address_aclr_b = "NONE",
	wf_mem.address_reg_b = "CLOCK1",
	wf_mem.clock_enable_input_a = "BYPASS",
	wf_mem.clock_enable_input_b = "BYPASS",
	wf_mem.clock_enable_output_b = "BYPASS",
	wf_mem.intended_device_family = "Cyclone V",
	wf_mem.lpm_type = "altsyncram",
	wf_mem.numwords_a = 64,
	wf_mem.numwords_b = 64,
	wf_mem.operation_mode = "DUAL_PORT",
	wf_mem.outdata_aclr_b = "NONE",
	wf_mem.outdata_reg_b = "UNREGISTERED",
	wf_mem.power_up_uninitialized = "FALSE",
	wf_mem.ram_block_type = "M10K",
	wf_mem.widthad_a = 6,
	wf_mem.widthad_b = 6,
	wf_mem.width_a = 32,
	wf_mem.width_b = 32,
	wf_mem.width_byteena_a = 1;
`endif

//----------------------------------------------------------------------------
// Cache state & handshake declarations
//----------------------------------------------------------------------------
localparam [1:0] C_IDLE = 2'd0, C_LOOKUP = 2'd1, C_FILL = 2'd2;
(* syn_encoding = "user" *) reg [1:0] c_state;
reg [16:2] lat_addr;
reg        c_req_t;
reg        c_done_seen;
reg        c_aborted;
reg        inv_busy;
reg  [7:0] inv_idx;

reg        r_req_seen;
reg        r_done_t;
reg        r_aborted;
reg [31:0] r_rdata;
reg        r_beat;

wire       miss_done   = (c_state == C_FILL) && (r_done_t != c_done_seen);
wire       tag_fill_we = miss_done && !c_aborted && !r_aborted && !reset && !we;
wire       tag_inv_we  = inv_busy && wf_empty && !we;
wire       tag_we      = tag_inv_we || tag_fill_we;
wire [7:0] tag_addr    = tag_inv_we ? inv_idx : tag_fill_we ? lat_addr[11:4] : raddr[11:4];
wire [5:0] tag_wdata   = tag_inv_we ? 6'd0 : {1'b1, lat_addr[16:12]};
wire [5:0] tag_q;

//----------------------------------------------------------------------------
// Cache Tag RAM: 256 x 6 Single-Port M10K (1 M10K, clk_sys)
//----------------------------------------------------------------------------
`ifdef VERILATOR
reg [5:0] tag_mem_m [0:255];
reg [5:0] tag_q_r;
always @(posedge clk_sys) begin
	if (tag_we) tag_mem_m[tag_addr] <= tag_wdata;
	tag_q_r <= tag_mem_m[tag_addr];
end
assign tag_q = tag_q_r;
`else
altsyncram tag_mem
(
	.clock0    (clk_sys),
	.address_a (tag_addr),
	.data_a    (tag_wdata),
	.wren_a    (tag_we),
	.q_a       (tag_q),

	.aclr0(1'b0), .aclr1(1'b0),
	.address_b(1'b1), .addressstall_a(1'b0), .addressstall_b(1'b0),
	.byteena_a(1'b1), .byteena_b(1'b1),
	.clock1(1'b1), .clocken0(1'b1), .clocken1(1'b1), .clocken2(1'b1), .clocken3(1'b1),
	.data_b(1'b1), .eccstatus(), .q_b(),
	.rden_a(1'b1), .rden_b(1'b1), .wren_b(1'b0)
);
defparam
	tag_mem.clock_enable_input_a = "BYPASS",
	tag_mem.clock_enable_output_a = "BYPASS",
	tag_mem.intended_device_family = "Cyclone V",
	tag_mem.lpm_hint = "ENABLE_RUNTIME_MOD=NO",
	tag_mem.lpm_type = "altsyncram",
	tag_mem.numwords_a = 256,
	tag_mem.operation_mode = "SINGLE_PORT",
	tag_mem.outdata_aclr_a = "NONE",
	tag_mem.outdata_reg_a = "UNREGISTERED",
	tag_mem.power_up_uninitialized = "FALSE",
	tag_mem.ram_block_type = "M10K",
	tag_mem.read_during_write_mode_port_a = "NEW_DATA_NO_NBE_READ",
	tag_mem.widthad_a = 8,
	tag_mem.width_a = 6,
	tag_mem.width_byteena_a = 1;
`endif

//----------------------------------------------------------------------------
// Cache Data RAM: 2 x 512 x 32 SDP M10Ks (4 M10Ks total)
//   Port A (clk_ram): 64-bit DDR3 line fill (even [31:0], odd [63:32])
//   Port B (clk_sys): 32-bit ROM cache lookup
//----------------------------------------------------------------------------
localparam [1:0] R_IDLE = 2'd0, R_WF_ISSUE = 2'd1, R_WF_WAIT = 2'd2, R_RD_WAIT = 2'd3;
(* syn_encoding = "user" *) reg [1:0] r_state;

wire        dat_fill_we = !ddr_hold && (r_state == R_RD_WAIT) && DDRAM_DOUT_READY;
wire  [8:0] dat_waddr   = {lat_addr[11:4], r_beat};
wire [31:0] q_even, q_odd;

`ifdef VERILATOR
reg [31:0] dat_even_m [0:511];
reg [31:0] dat_odd_m  [0:511];
reg [31:0] q_even_r, q_odd_r;
always @(posedge clk_ram) if (dat_fill_we) begin
	dat_even_m[dat_waddr] <= DDRAM_DOUT[31:0];
	dat_odd_m[dat_waddr]  <= DDRAM_DOUT[63:32];
end
always @(posedge clk_sys) begin
	q_even_r <= dat_even_m[raddr[11:3]];
	q_odd_r  <= dat_odd_m[raddr[11:3]];
end
assign q_even = q_even_r;
assign q_odd  = q_odd_r;
`else
altsyncram dat_even
(
	.clock0    (clk_ram),
	.wren_a    (dat_fill_we),
	.address_a (dat_waddr),
	.data_a    (DDRAM_DOUT[31:0]),
	.q_a       (),

	.clock1    (clk_sys),
	.address_b (raddr[11:3]),
	.q_b       (q_even),

	.aclr0(1'b0), .aclr1(1'b0),
	.addressstall_a(1'b0), .addressstall_b(1'b0),
	.byteena_a(1'b1), .byteena_b(1'b1),
	.clocken0(1'b1), .clocken1(1'b1), .clocken2(1'b1), .clocken3(1'b1),
	.data_b({32{1'b1}}), .eccstatus(),
	.rden_a(1'b1), .rden_b(1'b1), .wren_b(1'b0)
);
defparam
	dat_even.address_aclr_b = "NONE",
	dat_even.address_reg_b = "CLOCK1",
	dat_even.clock_enable_input_a = "BYPASS",
	dat_even.clock_enable_input_b = "BYPASS",
	dat_even.clock_enable_output_b = "BYPASS",
	dat_even.intended_device_family = "Cyclone V",
	dat_even.lpm_type = "altsyncram",
	dat_even.numwords_a = 512,
	dat_even.numwords_b = 512,
	dat_even.operation_mode = "DUAL_PORT",
	dat_even.outdata_aclr_b = "NONE",
	dat_even.outdata_reg_b = "UNREGISTERED",
	dat_even.power_up_uninitialized = "FALSE",
	dat_even.ram_block_type = "M10K",
	dat_even.widthad_a = 9,
	dat_even.widthad_b = 9,
	dat_even.width_a = 32,
	dat_even.width_b = 32,
	dat_even.width_byteena_a = 1;

altsyncram dat_odd
(
	.clock0    (clk_ram),
	.wren_a    (dat_fill_we),
	.address_a (dat_waddr),
	.data_a    (DDRAM_DOUT[63:32]),
	.q_a       (),

	.clock1    (clk_sys),
	.address_b (raddr[11:3]),
	.q_b       (q_odd),

	.aclr0(1'b0), .aclr1(1'b0),
	.addressstall_a(1'b0), .addressstall_b(1'b0),
	.byteena_a(1'b1), .byteena_b(1'b1),
	.clocken0(1'b1), .clocken1(1'b1), .clocken2(1'b1), .clocken3(1'b1),
	.data_b({32{1'b1}}), .eccstatus(),
	.rden_a(1'b1), .rden_b(1'b1), .wren_b(1'b0)
);
defparam
	dat_odd.address_aclr_b = "NONE",
	dat_odd.address_reg_b = "CLOCK1",
	dat_odd.clock_enable_input_a = "BYPASS",
	dat_odd.clock_enable_input_b = "BYPASS",
	dat_odd.clock_enable_output_b = "BYPASS",
	dat_odd.intended_device_family = "Cyclone V",
	dat_odd.lpm_type = "altsyncram",
	dat_odd.numwords_a = 512,
	dat_odd.numwords_b = 512,
	dat_odd.operation_mode = "DUAL_PORT",
	dat_odd.outdata_aclr_b = "NONE",
	dat_odd.outdata_reg_b = "UNREGISTERED",
	dat_odd.power_up_uninitialized = "FALSE",
	dat_odd.ram_block_type = "M10K",
	dat_odd.widthad_a = 9,
	dat_odd.widthad_b = 9,
	dat_odd.width_a = 32,
	dat_odd.width_b = 32,
	dat_odd.width_byteena_a = 1;
`endif

//----------------------------------------------------------------------------
// Initial power-up values
//----------------------------------------------------------------------------
initial begin
	wf_wp          = 7'd0;
	wf_rp_sys      = 7'd0;
	wf_wp_ram      = 7'd0;
	wf_rp          = 7'd0;
	c_state        = C_IDLE;
	lat_addr       = 15'd0;
	c_req_t        = 1'b0;
	c_done_seen    = 1'b0;
	c_aborted      = 1'b0;
	inv_busy       = 1'b1;
	inv_idx        = 8'd0;
	rdata          = 32'd0;
	ack            = 1'b0;
	r_state        = R_IDLE;
	r_req_seen     = 1'b0;
	r_done_t       = 1'b0;
	r_aborted      = 1'b0;
	r_rdata        = 32'd0;
	r_beat         = 1'b0;
	DDRAM_BURSTCNT = 8'd1;
	DDRAM_ADDR     = 29'd0;
	DDRAM_RD       = 1'b0;
	DDRAM_DIN      = 64'd0;
	DDRAM_BE       = 8'hFF;
	DDRAM_WE       = 1'b0;
end

//----------------------------------------------------------------------------
// clk_sys: loader enqueue, tag invalidation sweep, and cache lookup FSM
//----------------------------------------------------------------------------
always @(posedge clk_sys) begin
	ack       <= 1'b0;
	wf_rp_sys <= wf_rp;

	if (wf_push) begin
		wf_wp    <= wf_wp + 7'd1;
		inv_busy <= 1'b1;
		inv_idx  <= 8'd0;
	end else if (tag_inv_we) begin
		if (inv_idx == 8'hFF) inv_busy <= 1'b0;
		inv_idx <= inv_idx + 8'd1;
	end

	case (c_state)
	C_IDLE: begin
		if (!reset && !we && !inv_busy && wf_empty && req && !ack) begin
			lat_addr <= raddr;
			c_state  <= C_LOOKUP;
		end
	end

	C_LOOKUP: begin
		if (reset || we) begin
			c_state <= C_IDLE;
		end else if (tag_q == {1'b1, lat_addr[16:12]}) begin
			rdata   <= lat_addr[2] ? q_odd : q_even;
			ack     <= 1'b1;
			c_state <= C_IDLE;
		end else begin
			c_aborted <= 1'b0;
			c_req_t   <= ~c_req_t;
			c_state   <= C_FILL;
		end
	end

	C_FILL: begin
		if (reset || we) c_aborted <= 1'b1;
		if (r_done_t != c_done_seen) begin
			c_done_seen <= r_done_t;
			c_state     <= C_IDLE;
			if (!c_aborted && !r_aborted && !reset && !we) begin
				rdata <= r_rdata;
				ack   <= 1'b1;
			end
		end
	end

	default: c_state <= C_IDLE;
	endcase
end

//----------------------------------------------------------------------------
// clk_ram: DDR3 loader drain and 2-beat (16-byte) ROM cache line fill
//----------------------------------------------------------------------------
always @(posedge clk_ram) begin
	wf_wp_ram <= wf_wp;

	if (!DDRAM_BUSY) begin
		DDRAM_RD <= 1'b0;
		DDRAM_WE <= 1'b0;
	end

	if (ddr_hold) begin
		DDRAM_RD <= 1'b0;
		DDRAM_WE <= 1'b0;
		if (r_state == R_RD_WAIT) begin
			r_aborted  <= 1'b1;
			r_req_seen <= c_req_t;
			r_done_t   <= ~r_done_t;
		end
		r_state <= R_IDLE;
	end else begin
		case (r_state)
		R_IDLE: if (!DDRAM_RD && !DDRAM_WE) begin
			if (wf_wp_ram != wf_rp) begin
				r_state <= R_WF_ISSUE;
			end else if (c_req_t != r_req_seen) begin
				DDRAM_ADDR     <= ROM_BASE + {15'd0, lat_addr[16:4], 1'b0};
				DDRAM_BURSTCNT <= 8'd2;
				DDRAM_BE       <= 8'hFF;
				DDRAM_RD       <= 1'b1;
				r_beat         <= 1'b0;
				r_state        <= R_RD_WAIT;
			end
		end

		R_WF_ISSUE: begin
			DDRAM_ADDR     <= ROM_BASE + {15'd0, wf_q[31:18]};
			DDRAM_BURSTCNT <= 8'd1;
			DDRAM_DIN      <= {4{wf_q[15:0]}};
			DDRAM_BE       <= 8'b0011 << {wf_q[17], ~wf_q[16], 1'b0};
			DDRAM_WE       <= 1'b1;
			r_state        <= R_WF_WAIT;
		end

		R_WF_WAIT: if (!DDRAM_BUSY) begin
			wf_rp   <= wf_rp + 7'd1;
			r_state <= R_IDLE;
		end

		R_RD_WAIT: if (DDRAM_DOUT_READY) begin
			if (r_beat == lat_addr[3])
				r_rdata <= lat_addr[2] ? DDRAM_DOUT[63:32] : DDRAM_DOUT[31:0];
			if (!r_beat) begin
				r_beat <= 1'b1;
			end else begin
				r_aborted  <= 1'b0;
				r_req_seen <= c_req_t;
				r_done_t   <= ~r_done_t;
				r_state    <= R_IDLE;
			end
		end
		endcase
	end
end

endmodule
