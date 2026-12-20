//============================================================================
//  tc_vram -- the Turbo Color's 2 MB VRAM in DDR3, and the video scan-out.
//
//  VRAM ($0C000000, 2 MB, hardware-summary 3.1/3.4/3.5) is far too big for
//  M10K, so it lives in the HPS DDR3 at byte address $30000000 (the scaler
//  uses $20000000..$217FFFFF).  Three clock domains:
//
//  clk_sys (33 MHz)  the machine's beat port (memsel VRAM): one longword at
//                    a time, level req, 1-cycle ack; writes are posted
//                    through an eight-entry queue (acked as they enter).
//  clk_ram (99 MHz)  DDRAM_CLK.  Exactly 3x clk_sys from the same PLL, phase
//                    aligned (rtl/pll), so the CPU request/done crossing is a
//                    plain timed multi-rate path (toggles, no synchronisers).
//                    Serves CPU beats and the scan-out's line fetches, one
//                    DDR3 transaction at a time, alternating when both wait.
//  clk_vid (100 MHz) the pixel clock (rtl/pll_vid.v): timing (tc_vtiming),
//                    line buffer read, Bt463 lookup, VGA out.
//
//  CPU side (after NeXT_MiSTer rtl/next/next_ddram.sv): a read miss fetches
//  the aligned 16-byte line (2-beat burst) and keeps it; later reads from
//  that line are served without DDR3; a write is one beat with byte
//  enables and updates the kept line.  Writes are queued (posted) and a
//  read waits until the queue has drained.  Byte order: the machine is big
//  endian, DDR3 little endian: bytes are swapped within each 32-bit half,
//  the even longword in DOUT[31:0].
//
//  Scan-out: 16 bpp RRRRGGGGBBBBxxxx, 2 pixels per long, left pixel in the
//  high word, rowbytes = 2 x visible width (2240 at 1120), frame at VRAM
//  offset 0 (hardware-summary 3.5, vid_init_color_1120x832 $0100b9e6).
//  A two-line buffer (dual-clock M10K, 2 x 512 x 64): the fetch engine
//  keeps it filled up to two lines ahead of the last line displayed; lines
//  0 and 1 are fetched during the vertical blank.  Each 4-bit channel
//  value n picks Bt463 palette entry n<<4 of that channel (tc_bt463.sv),
//  so the ROM's gamma/brightness palette is honoured.  Video disabled
//  (TMC $02200080 ENABLE clear) outputs black.
//============================================================================

module tc_vram
(
	input             clk_sys,
	input             clk_ram,
	input             clk_vid,
	input             reset,          // clk_sys domain (machine reset)
	input             reset_vid,      // clk_vid domain
	input             ddr_hold,       // clk_ram: Main's core reset; start no DDR3
	                                  // transaction and drop any wait (see top)

	// CPU beats (clk_sys)
	input             req,
	input             we,
	input      [20:2] addr,
	input       [3:0] be,
	input      [31:0] wdata,
	output reg        ack,
	output reg [31:0] rdata,

	// direct write push (clk_sys, tc_machine's store path): one write per
	// cycle into the queue with no handshake; the caller pushes only while
	// wq_room was high in the cycle it decided
	input             wp_valid,
	input      [20:2] wp_addr,
	input       [3:0] wp_be,
	input      [31:0] wp_data,
	output            wq_room,        // at least three free slots

	// the kept line, copied to clk_sys when a read completes (tc_machine
	// answers later reads of it in one cycle, like the SDRAM bridge's line)
	output            vl_ok,          // vl_data holds VRAM line vl_tag
	output reg [20:4] vl_tag,
	output reg [127:0] vl_data,

	// video control (clk_sys, quasi-static)
	input      [31:0] hreg,
	input      [31:0] vreg,
	input             video_enable,
	input       [2:0] pal_we,
	input       [9:0] pal_n,
	input       [7:0] pal_d,
	input             wtt_we,
	input       [3:0] wtt_n,
	input      [23:0] wtt_d,
	input      [20:0] bt_cfg,
	output reg        vbl_pulse,

	// video out (clk_vid)
	output reg  [7:0] vga_r,
	output reg  [7:0] vga_g,
	output reg  [7:0] vga_b,
	output reg        vga_hs,         // active high
	output reg        vga_vs,         // active high
	output reg        vga_de,

	// DDR3 (clk_ram)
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

localparam [28:0] VRAM_BASE = 29'h0600_0000;     // byte $30000000 / 8
// words per scan-out burst (280 = 17 x 16 + 8).  Short, so a CPU read
// waits at most one 16-beat burst behind the scan-out.
localparam  [7:0] FETCH_BURST = 8'd16;

function [31:0] bswap;
	input [31:0] x;
	bswap = {x[7:0], x[15:8], x[23:16], x[31:24]};
endfunction

//============================================================================
// CPU request, clk_sys side
//============================================================================
reg        c_req_t = 0;        // toggles once per read
reg [20:2] c_addr;
reg        c_busy;
reg        r_done_t = 0;       // clk_ram: toggles when a read completes
reg [31:0] r_rdata;
reg        c_done_seen = 0;
// the kept CPU line (clk_ram; copied to vl_data on clk_sys, below)
reg [127:0] line;
reg  [20:4] line_tag;
reg         line_valid = 0;

// The posted-write queue (sdram_beat32's FIFO): eight entries on clk_sys,
// fed by the beat port and by tc_machine's direct push; beat writes are
// acked as they enter -- a DDR3 VRAM write cannot fault, and nothing else
// reaches VRAM except through this port.  clk_ram drains them back to back
// (several per turn against the scan-out) and frees a slot once DDR3 has
// taken the write and the kept line is updated.  A read waits until the
// queue is empty, so it sees every earlier write.  Entries are written on
// clk_sys and read on clk_ram only after the write pointer that publishes
// them has crossed (wq_pend_n).  The pointers are never reset: queued
// writes drain across a machine reset.
// The posted-write queue (eight 64-bit QWORD entries on clk_sys, preceded by
// a 1-QWORD write-combining register wc_*): consecutive 32-bit or byte/word
// writes to the same aligned 64-bit QWORD addr[20:3] coalesce on clk_sys and
// drain to DDR3 as a single 64-bit write transaction, doubling VRAM fill/blit
// DDR3 write bandwidth and effective queue capacity.
wire [89:0] wq_q;
wire        wq_full, wq_empty;
reg   [3:0] wq_wp = 0;             // clk_sys: next free slot (bit 3 = wrap)
reg   [3:0] wq_rp = 0;             // clk_ram: next slot to drain

// Single-QWORD write-combining stage ahead of the 8-entry MLAB queue:
//   - Back-to-back 32-bit/sub-word stores to the same aligned 64-bit QWORD
//     (in_addr[20:3] == wc_qaddr) merge in place into {wc_d0, wc_d1, wc_be0, wc_be1}.
//   - On an idle clk_sys (!in_push) or a store to a different QWORD (!wc_same),
//     wc_* drains into the 8-entry queue (provided !wq_full) in the same clock
//     that the new store loads wc_*, sustaining 1 store/clk_sys throughput.
//   - Coherency: kept read line vl_valid is invalidated immediately on in_push
//     (before wc_* even enters wq), and CPU read misses wait on (!wq_empty || wc_valid)
//     until all older stores have drained to DDR3.
reg         wc_valid = 0;
reg  [20:3] wc_qaddr = 0;
reg  [31:0] wc_d0 = 0, wc_d1 = 0;
reg   [3:0] wc_be0 = 0, wc_be1 = 0;

// a beat write waits out the cycle a direct push takes the input, or if a
// QWORD flush needs a queue slot and the queue is currently full
wire [20:2] in_addr      = wp_valid ? wp_addr : addr;
wire [31:0] in_data      = wp_valid ? wp_data : wdata;
wire  [3:0] in_be        = wp_valid ? wp_be   : be;
wire        wc_same      = wc_valid && (in_addr[20:3] == wc_qaddr);
wire        wq_push_bus  = !reset && !wp_valid && req && we && !c_busy && !ack &&
                           (!wq_full || wc_same || !wc_valid);
wire        in_push      = wp_valid || wq_push_bus;
wire        wq_push      = wc_valid && !wq_full && (in_push ? !wc_same : 1'b1);
wire [89:0] wq_push_data = {wc_qaddr, wc_d0, wc_d1, wc_be0, wc_be1};
`ifdef VERILATOR
reg [89:0] wq_mem_model [0:7];
integer wq_model_i;
initial for (wq_model_i = 0; wq_model_i < 8; wq_model_i = wq_model_i + 1) wq_mem_model[wq_model_i] = 90'd0;
always @(posedge clk_sys) if (wq_push) wq_mem_model[wq_wp[2:0]] <= wq_push_data;
assign wq_q = wq_mem_model[wq_rp[2:0]];
`else
altdpram #(
	.width(90), .widthad(3), .numwords(8),
	.intended_device_family("Cyclone V"), .ram_block_type("MLAB"),
	.indata_aclr("OFF"), .wraddress_aclr("OFF"), .wrcontrol_aclr("OFF"),
	.indata_reg("INCLOCK"), .wraddress_reg("INCLOCK"),
	.wrcontrol_reg("INCLOCK"), .rdaddress_reg("UNREGISTERED"),
	.rdcontrol_reg("UNREGISTERED"), .outdata_reg("UNREGISTERED"),
	.read_during_write_mode_mixed_ports("NEW_DATA")
) wq_mem (
	.wren(wq_push), .data(wq_push_data), .wraddress(wq_wp[2:0]),
	.inclock(clk_sys), .inclocken(1'b1),
	.rden(1'b1), .rdaddress(wq_rp[2:0]),
	.wraddressstall(1'b0), .rdaddressstall(1'b0), .byteena(1'b1),
	.outclock(1'b1), .outclocken(1'b1), .aclr(1'b0), .sclr(1'b0), .q(wq_q)
);
`endif

// wq_wp compared with the drain pointer on clk_ram's falling edge ("a
// published write is waiting"), and wq_rp handed back the same way, then
// through one clk_sys register that full/empty are computed from (the
// extra clock only overstates the fill).
reg        wq_pend_n = 0;
reg  [3:0] wq_rp_handoff = 0;
reg  [3:0] wq_rp_sys = 0;
always @(negedge clk_ram) begin
	wq_pend_n     <= (wq_wp != wq_rp);
	wq_rp_handoff <= wq_rp;
end
always @(posedge clk_sys) wq_rp_sys <= wq_rp_handoff;
assign wq_full  = (wq_wp[2:0] == wq_rp_sys[2:0]) && (wq_wp[3] != wq_rp_sys[3]);
assign wq_empty = (wq_wp == wq_rp_sys);
// three free slots: one for wc_*, one for a push already decided, one for this decision
wire  [3:0] wq_used = wq_wp - wq_rp_sys;
assign wq_room  = (wq_used <= 4'd5);

// The clk_sys copy of the kept line (vl_*).  Loaded from the clk_ram line
// when a read completes: the engine set line and r_done_t on the same
// clk_ram edge, and a read is only sent with the queue empty and blocks the
// beat port, so nothing changes the line before the copy (the same timed
// multi-rate path as r_rdata).  A write queued to that line drops the copy
// as it enters the queue; vl_ok also masks a direct push in its push cycle,
// so a read right behind a store never sees the old data.
reg         vl_valid = 0;
wire [20:4] in_tag = in_addr[20:4];
assign vl_ok = vl_valid && !(wp_valid && wp_addr[20:4] == vl_tag);

always @(posedge clk_sys) begin
	ack <= 0;
	if (wq_push) wq_wp <= wq_wp + 4'd1;
	if (wq_push_bus) ack <= 1;
	if (in_push && in_tag == vl_tag) vl_valid <= 0;

	if (in_push) begin
		if (wc_same) begin
			if (!in_addr[2]) begin
				if (in_be[3]) wc_d0[31:24] <= in_data[31:24];
				if (in_be[2]) wc_d0[23:16] <= in_data[23:16];
				if (in_be[1]) wc_d0[15:8]  <= in_data[15:8];
				if (in_be[0]) wc_d0[7:0]   <= in_data[7:0];
				wc_be0 <= wc_be0 | in_be;
			end else begin
				if (in_be[3]) wc_d1[31:24] <= in_data[31:24];
				if (in_be[2]) wc_d1[23:16] <= in_data[23:16];
				if (in_be[1]) wc_d1[15:8]  <= in_data[15:8];
				if (in_be[0]) wc_d1[7:0]   <= in_data[7:0];
				wc_be1 <= wc_be1 | in_be;
			end
		end else begin
			// !wc_valid or wq_push flushed the previous wc_* this clock
			wc_valid <= 1'b1;
			wc_qaddr <= in_addr[20:3];
			wc_d0    <= in_data;
			wc_d1    <= in_data;
			wc_be0   <= in_addr[2] ? 4'b0000 : in_be;
			wc_be1   <= in_addr[2] ? in_be   : 4'b0000;
		end
	end else if (wq_push) begin
		wc_valid <= 1'b0;
	end

	if (reset) begin
		c_busy <= 0;
		c_done_seen <= r_done_t;
		vl_valid <= 0;
	end
	else begin
		if (!c_busy) c_done_seen <= r_done_t;
		if (req && !we && !c_busy && !ack && !wc_valid && wq_empty) begin
			c_addr  <= addr;
			c_req_t <= ~c_req_t;
			c_busy  <= 1;
		end
		if (c_busy && (r_done_t != c_done_seen)) begin
			c_done_seen <= r_done_t;
			c_busy <= 0;
			ack    <= 1;
			rdata  <= r_rdata;
			vl_data  <= line;
			vl_tag   <= c_addr[20:4];
			vl_valid <= !(in_push && in_tag == c_addr[20:4]);
		end
	end
end

//============================================================================
// clk_vid: timing, line bookkeeping for the fetch engine
//============================================================================
reg [31:0] hreg_v, vreg_v;
reg        ven_meta, ven_v;
reg [20:0] bt_cfg_meta, bt_cfg_v;
always @(posedge clk_vid) begin
	ven_meta    <= video_enable;
	ven_v       <= ven_meta;
	bt_cfg_meta <= bt_cfg;
	bt_cfg_v    <= bt_cfg_meta;
end

wire        t_hs, t_vs, t_hbl, t_vbl, t_frame, t_vbl_start, t_line_pre;
wire [11:0] t_x, t_y;
wire [13:0] t_hact;
wire [11:0] t_vact;
tc_vtiming vtiming (
	.clk_vid(clk_vid),
	.reset(reset_vid),
	.hreg(hreg),
	.vreg(vreg),
	.hs(t_hs),
	.vs(t_vs),
	.hblank(t_hbl),
	.vblank(t_vbl),
	.x(t_x),
	.y(t_y),
	.line_pre(t_line_pre),
	.frame_start(t_frame),
	.vbl_start(t_vbl_start),
	.h_active(t_hact),
	.v_active(t_vact)
);

// last completely displayed line: set at the end of every visible line,
// reset to "none" (all ones) when the vertical blank starts.  Published to
// clk_ram with a toggle (it changes once per line, so the value is stable
// long before the toggle is seen).
reg [11:0] v_done_line = 12'hFFF;
reg        v_done_t = 0;
reg        hbl_d = 1;
reg        v_frame_t = 0;
reg [11:0] v_lines;                 // visible lines, captured with the line
reg [13:0] v_width;                 // visible pixels
always @(posedge clk_vid) begin
	hbl_d <= t_hbl;
	if (reset_vid) begin
		v_done_line <= 12'hFFF;
		v_done_t    <= 0;
	end
	else if (t_vbl_start) begin
		v_done_line <= 12'hFFF;
		v_done_t    <= ~v_done_t;
		v_frame_t   <= ~v_frame_t;
		v_lines     <= t_vact;
		v_width     <= t_hact;
	end
	else if (t_hbl && !hbl_d && !t_vbl) begin     // end of a visible line
		v_done_line <= t_y;
		v_done_t    <= ~v_done_t;
	end
end

// frame interrupt to clk_sys (tc_tmc): the vertical-blank toggle
reg [2:0] vbl_sync = 0;
always @(posedge clk_sys) begin
	vbl_sync  <= {vbl_sync[1:0], v_frame_t};
	vbl_pulse <= vbl_sync[2] ^ vbl_sync[1];
end

//============================================================================
// clk_ram: DDR3 engine (no reset: power-up values; the machine reset does
// not need to reach it, it only ever finishes the transaction in flight).
// ddr_hold is the exception: while Main's core reset is up, the DDRAM port's
// safe terminator swallows new transactions, so the engine starts none and
// abandons a burst it is waiting for (its remaining beats, if any, arrive
// while it idles and are ignored); the frame restarts at line 0 after.
//============================================================================
// CPU request (multi-rate path from clk_sys, see header)
reg        r_req_seen = 0;
// line bookkeeping from clk_vid
reg  [2:0] r_done_sync = 0;
reg [11:0] r_done_line = 12'hFFF;
reg [11:0] r_lines = 12'd832;
reg [13:0] r_width = 14'd1120;
reg        r_newframe = 0;
always @(posedge clk_ram) begin
	r_done_sync <= {r_done_sync[1:0], v_done_t};
	r_newframe  <= 0;
	if (r_done_sync[2] != r_done_sync[1]) begin
		r_done_line <= v_done_line;
		r_lines     <= v_lines;
		r_width     <= v_width;
		r_newframe  <= (v_done_line == 12'hFFF);
	end
end

// the kept CPU line (declared with the clk_sys request state above)

// fetch engine: fetches whole lines, in bursts, into the line buffer half
// line[0].  Allowed up to two lines past the last one displayed (none at
// the start of a frame: lines 0 and 1; 12'hFFF + 2 wraps to 1).
reg  [11:0] f_line = 0;             // line being / next to be fetched
reg   [8:0] f_word = 0;             // next word of that line
reg  [20:3] f_base = 0;             // word address of line f_line
reg         f_active = 0;           // a line is partly fetched
reg         f_restart = 0;          // a new frame began: back to line 0
reg   [9:0] f_ptr = 0;              // line buffer write pointer
wire  [8:0] f_words  = r_width[10:2];
wire [11:0] f_limit  = r_done_line + 12'd2;
wire  [8:0] f_remain = f_words - f_word;
wire  [7:0] f_burst  = (f_remain > {1'b0, FETCH_BURST}) ? FETCH_BURST : f_remain[7:0];
wire        f_want   = !f_restart && (f_line < r_lines) && (f_line <= f_limit) && (f_words != 0);

// line buffer write port
reg         lb_we = 0;
reg   [9:0] lb_waddr = 0;
reg  [63:0] lb_wdata;

localparam E_IDLE = 2'd0, E_CPU_RD = 2'd1, E_CPU_WR = 2'd2, E_FETCH = 2'd3;
reg  [1:0] e_state = E_IDLE;
reg  [7:0] e_beats = 0;             // beats left in the burst
reg        e_turn = 0;              // 1: the CPU goes next when both wait
reg        e_beat = 0;              // CPU line fill: second beat
reg  [1:0] e_want = 0;
reg  [2:0] e_wcnt = 0;              // queued QWORD writes taken in this CPU turn
reg [20:3] h_qaddr;                 // the queued 64-bit QWORD write in flight
reg [31:0] h_d0, h_d1;
reg  [3:0] h_be0, h_be1;

wire cpu_pend = (c_req_t != r_req_seen);

initial begin
	DDRAM_RD = 0;
	DDRAM_WE = 0;
	DDRAM_BURSTCNT = 8'd1;
end

// synthesis translate_off
always @(posedge clk_ram)
	if (!ddr_hold && e_state == E_CPU_RD && DDRAM_DOUT_READY && e_beat &&
	    DDRAM_ADDR[17:1] != c_addr[20:4]) begin
		$display("FAIL: tc_vram: DDRAM_ADDR %h no longer holds the read's line %h", DDRAM_ADDR, c_addr[20:4]);
		$finish;
	end
// synthesis translate_on
always @(posedge clk_ram) begin
	lb_we <= 0;
	if (!DDRAM_BUSY) begin
		DDRAM_RD <= 0;
		DDRAM_WE <= 0;
	end
	if (r_newframe) f_restart <= 1;

	if (ddr_hold) begin
		if (e_state != E_IDLE) begin
			// a CPU beat completes with whatever was read: the machine is in
			// reset too, and its side absorbs the toggle
			if (e_state == E_CPU_RD) r_done_t <= ~r_done_t;
			f_restart <= 1;
		end
		e_state <= E_IDLE;
	end
	else case (e_state)
	E_IDLE: if (!DDRAM_RD && !DDRAM_WE) begin
		if (f_restart) begin
			// between bursts: drop whatever line was in progress
			f_restart <= 0;
			f_active  <= 0;
			f_line    <= 0;
			f_word    <= 0;
			f_base    <= 0;
		end
		else if (wq_pend_n && (e_turn || !f_want)) begin
			// a queued 64-bit QWORD write; the CPU keeps its turn for up to eight of them
			e_wcnt         <= e_wcnt + 3'd1;
			if (e_wcnt == 3'd7) e_turn <= 0;
			h_qaddr        <= wq_q[89:72];
			h_d0           <= wq_q[71:40];
			h_d1           <= wq_q[39:8];
			h_be0          <= wq_q[7:4];
			h_be1          <= wq_q[3:0];
			DDRAM_ADDR     <= VRAM_BASE + {10'd0, wq_q[89:72]};
			DDRAM_BURSTCNT <= 8'd1;
			DDRAM_DIN      <= {bswap(wq_q[39:8]), bswap(wq_q[71:40])};
			DDRAM_BE       <= {wq_q[0], wq_q[1], wq_q[2], wq_q[3],
			                   wq_q[4], wq_q[5], wq_q[6], wq_q[7]};
			DDRAM_WE       <= 1;
			e_state        <= E_CPU_WR;
		end
		else if (cpu_pend && (e_turn || !f_want)) begin
			// a read (the queue is empty: clk_sys only sends one then)
			r_req_seen <= c_req_t;
			e_turn     <= 0;
			if (line_valid && line_tag == c_addr[20:4]) begin
				r_rdata  <= (c_addr[3:2] == 2'd0) ? line[127:96] :
				            (c_addr[3:2] == 2'd1) ? line[95:64]  :
				            (c_addr[3:2] == 2'd2) ? line[63:32]  : line[31:0];
				r_done_t <= ~r_done_t;
			end
			else begin
				DDRAM_ADDR     <= VRAM_BASE + {10'd0, c_addr[20:4], 1'b0};
				DDRAM_BURSTCNT <= 8'd2;
				DDRAM_BE       <= 8'hFF;
				DDRAM_RD       <= 1;
				line_valid     <= 0;
				e_beat         <= 0;
				e_want         <= c_addr[3:2];
				e_state        <= E_CPU_RD;
			end
		end
		else if (f_want) begin
			// one burst of the line
			e_turn         <= 1;
			e_wcnt         <= 0;
			f_active       <= 1;
			DDRAM_ADDR     <= VRAM_BASE + {10'd0, f_base} + {20'd0, f_word};
			DDRAM_BURSTCNT <= f_burst;
			DDRAM_BE       <= 8'hFF;
			DDRAM_RD       <= 1;
			e_beats        <= f_burst;
			f_ptr          <= {f_line[0], f_word};
			e_state        <= E_FETCH;
		end
	end
	E_CPU_WR: if (!DDRAM_BUSY) begin
		// DDR3 has it: update both halves of the kept line, free the slot
		if (line_valid && line_tag == h_qaddr[20:4]) begin
			if (!h_qaddr[3]) begin
				if (h_be0[3]) line[127:120] <= h_d0[31:24];
				if (h_be0[2]) line[119:112] <= h_d0[23:16];
				if (h_be0[1]) line[111:104] <= h_d0[15:8];
				if (h_be0[0]) line[103:96]  <= h_d0[7:0];
				if (h_be1[3]) line[95:88]   <= h_d1[31:24];
				if (h_be1[2]) line[87:80]   <= h_d1[23:16];
				if (h_be1[1]) line[79:72]   <= h_d1[15:8];
				if (h_be1[0]) line[71:64]   <= h_d1[7:0];
			end else begin
				if (h_be0[3]) line[63:56] <= h_d0[31:24];
				if (h_be0[2]) line[55:48] <= h_d0[23:16];
				if (h_be0[1]) line[47:40] <= h_d0[15:8];
				if (h_be0[0]) line[39:32] <= h_d0[7:0];
				if (h_be1[3]) line[31:24] <= h_d1[31:24];
				if (h_be1[2]) line[23:16] <= h_d1[23:16];
				if (h_be1[1]) line[15:8]  <= h_d1[15:8];
				if (h_be1[0]) line[7:0]   <= h_d1[7:0];
			end
		end
		wq_rp   <= wq_rp + 4'd1;
		e_state <= E_IDLE;
	end
	E_CPU_RD: if (DDRAM_DOUT_READY) begin
		if (!e_beat) begin
			line[127:64] <= {bswap(DDRAM_DOUT[31:0]), bswap(DDRAM_DOUT[63:32])};
			e_beat <= 1;
			if (!e_want[1]) r_rdata <= e_want[0] ? bswap(DDRAM_DOUT[63:32]) : bswap(DDRAM_DOUT[31:0]);
		end
		else begin
			line[63:0] <= {bswap(DDRAM_DOUT[31:0]), bswap(DDRAM_DOUT[63:32])};
			if (e_want[1]) r_rdata <= e_want[0] ? bswap(DDRAM_DOUT[63:32]) : bswap(DDRAM_DOUT[31:0]);
			// the line's address from DDRAM_ADDR (loaded from c_addr when
			// the read was issued, untouched until E_IDLE), not c_addr
			// itself: that copy was a bare clk_sys -> clk_ram register
			// path, the shortest crossing in the core, and failed hold on
			// some placements (the copy was safe -- c_addr is held while
			// c_busy -- but the analysis cannot know it)
			line_tag   <= DDRAM_ADDR[17:1];
			line_valid <= 1;
			r_done_t   <= ~r_done_t;
			e_state    <= E_IDLE;
		end
	end
	E_FETCH: if (DDRAM_DOUT_READY) begin
		lb_we    <= 1;
		lb_waddr <= f_ptr;
		lb_wdata <= DDRAM_DOUT;
		f_ptr    <= f_ptr + 10'd1;
		f_word   <= f_word + 9'd1;
		e_beats  <= e_beats - 8'd1;
		if (e_beats == 8'd1) begin
			e_state <= E_IDLE;
			if (f_word + 9'd1 >= f_words) begin
				// the line is complete; the next one starts rowbytes/8 = width/4 words on
				f_active <= 0;
				f_word   <= 0;
				f_line   <= f_line + 12'd1;
				f_base   <= f_base + {6'd0, r_width[13:2]};
			end
		end
	end
	endcase
end

//============================================================================
// the line buffer: 2 lines x 512 words x 64 bits, write clk_ram, read clk_vid
//============================================================================
wire [63:0] lb_q;
reg   [9:0] lb_raddr;

tc_dpram_dc #(.AW(10), .DW(64)) linebuf (
	.wclk(clk_ram), .we(lb_we), .waddr(lb_waddr), .wdata(lb_wdata),
	.rclk(clk_vid), .raddr(lb_raddr), .q(lb_q)
);

//============================================================================
// clk_vid: pixel pipeline
//   c0: timing outputs (t_*)       -> line buffer address
//   c1: RAM address registered     -> q valid at c2
//   c2: pixel select: the channel nibbles address the palette RAMs
//   c3: palette bytes valid        -> VGA registers at c4
//
// The Bt463 display palette (16 entries per channel, tc_bt463.sv) lives in
// three dual-clock M10K RAMs, written from clk_sys by the Bt463's palette
// writes and read here by the pixel's R, G and B nibbles: no copy of the
// table in flip-flops and no multi-bit clock crossing.
//============================================================================
wire  [7:0] pal_r, pal_g, pal_b;
reg   [9:0] pr, pg, pb;
wire [23:0] wtt_q;

reg   [1:0] px1, px2;
reg   [2:0] x1, x2, x_p3;
reg  [15:0] pix_p3;
reg   [4:0] hs_p, vs_p, de_p;
reg         de_p2_d, line_seed;
reg  [23:0] wtt_p4;
reg   [3:0] wt_p4, ovl_raw4_p4;
reg  [11:0] rgb_m_p4;
reg  [23:0] shifted_p4;
reg         load_up_p4;
reg         byp_en_p5;
reg  [23:0] byp_rgb_p5;
reg         zero_r_p5, zero_g_p5, zero_b_p5;

wire [15:0] pix = (px2 == 2'd0) ? {lb_q[7:0],   lb_q[15:8]}  :
                  (px2 == 2'd1) ? {lb_q[23:16], lb_q[31:24]} :
                  (px2 == 2'd2) ? {lb_q[39:32], lb_q[47:40]} :
                                  {lb_q[55:48], lb_q[63:56]};

tc_dpram_dc #(.AW(4), .DW(24)) wtt_ram (
	.wclk(clk_sys), .we(wtt_we), .waddr(wtt_n), .wdata(wtt_d),
	.rclk(clk_vid), .raddr(pix[3:0]), .q(wtt_q));

tc_dpram_dc #(.AW(10), .DW(8)) pal_ram_r (
	.wclk(clk_sys), .we(pal_we[0]), .waddr(pal_n), .wdata(pal_d),
	.rclk(clk_vid), .raddr(pr), .q(pal_r));
tc_dpram_dc #(.AW(10), .DW(8)) pal_ram_g (
	.wclk(clk_sys), .we(pal_we[1]), .waddr(pal_n), .wdata(pal_d),
	.rclk(clk_vid), .raddr(pg), .q(pal_g));
tc_dpram_dc #(.AW(10), .DW(8)) pal_ram_b (
	.wclk(clk_sys), .we(pal_we[2]), .waddr(pal_n), .wdata(pal_d),
	.rclk(clk_vid), .raddr(pb), .q(pal_b));

function automatic [3:0] compact4(input [3:0] in4, input [3:0] m4);
	reg [2:0] cnt;
	reg [3:0] res;
	integer k;
	begin
		cnt = 3'd0;
		res = 4'd0;
		for (k = 0; k < 4; k = k + 1) begin
			if (m4[k]) begin
				res[cnt[1:0]] = in4[k];
				cnt = cnt + 3'd1;
			end
		end
		compact4 = res;
	end
endfunction

function automatic [9:0] pmask10(input [3:0] n);
	case (n)
		4'd0:    pmask10 = 10'h000;
		4'd1:    pmask10 = 10'h001;
		4'd2:    pmask10 = 10'h003;
		4'd3:    pmask10 = 10'h007;
		4'd4:    pmask10 = 10'h00F;
		4'd5:    pmask10 = 10'h01F;
		4'd6:    pmask10 = 10'h03F;
		4'd7:    pmask10 = 10'h07F;
		4'd8:    pmask10 = 10'h0FF;
		default: pmask10 = 10'h1FF;
	endcase
endfunction

wire  [1:0] cr0_mux = bt_cfg_v[20:19];
wire  [6:0] cr1_v   = bt_cfg_v[18:12];
wire  [3:0] eff_b   = bt_cfg_v[11:8];
wire  [3:0] eff_g   = bt_cfg_v[7:4];
wire  [3:0] eff_r   = bt_cfg_v[3:0];

reg         c4_byp_en;
reg  [23:0] c4_byp_rgb;
reg         c4_zr, c4_zg, c4_zb;
wire        first_vis_p3 = de_p[2] && !de_p2_d;
wire        cur_seed     = first_vis_p3 ? (wtt_q[4:0] == 5'd4) : line_seed;
wire        load_up_c3   = cur_seed ^ ((cr0_mux == 2'd1) ? x_p3[2] :
                                       (cr0_mux == 2'd2) ? x_p3[0] : x_p3[1]);

// Stage c3: shift masked pixel & precompute overlay source bits right after wtt_ram read
wire  [3:0] b_m_c3       = pix_p3[7:4]   & eff_b;
wire  [3:0] g_m_c3       = pix_p3[11:8]  & eff_g;
wire  [3:0] r_m_c3       = pix_p3[15:12] & eff_r;
wire [27:0] masked_c3    = {4'h0, b_m_c3, 4'h0, g_m_c3, 4'h0, r_m_c3, 4'h0};
wire [27:0] shifted_c3   = (wtt_q[4:0] < 5'd28) ? (masked_c3 >> wtt_q[4:0]) : 28'd0;
wire  [5:0] ovl_sh_c3    = {1'b0, wtt_q[4:0]} + {2'b00, wtt_q[8:5]};
wire [27:0] ovl_shv_c3   = (ovl_sh_c3 < 6'd28) ? (masked_c3 >> ovl_sh_c3[4:0]) : 28'd0;
wire  [3:0] ovl_raw4_c3  = !wtt_q[12]           ? (cr1_v[5] ? g_m_c3 : 4'h0) :
                           (wtt_q[11:9] == 3'd1) ? ovl_shv_c3[3:0] :
                           cr1_v[5]              ? {r_m_c3[1], 1'b0, 1'b0, r_m_c3[0]} :
                                                   {shifted_c3[17], shifted_c3[0], shifted_c3[8], shifted_c3[16]};

// Stage c4: decode Window Type, overlay, cursor, and palette RAM addresses
always @(*) begin : bt_pipe_c4
	reg  [3:0] wt;
	reg  [4:0] shift;
	reg  [3:0] planes;
	reg  [2:0] mode;
	reg  [3:0] ovl_mask;
	reg  [9:0] start, pstart, pmsk;
	reg        bypass;
	reg        cr1_und, cr1_8pl, cr1_cont, cr1_ovc;
	reg  [1:0] cr1_cfg;
	reg [23:0] masked, shifted;
	reg  [3:0] ovl_comp4;
	reg  [7:0] ovl_val;
	reg        pix_zero, ovl_take, cur0_take, cur1_take, valid_wtt;
	reg  [9:0] ovl_addr, idx_ps;

	wt       = wt_p4;
	shift    = wtt_p4[4:0];
	planes   = wtt_p4[8:5];
	mode     = wtt_p4[11:9];
	ovl_mask = wtt_p4[16:13];
	start    = {wtt_p4[22:17], 4'h0};
	bypass   = wtt_p4[23];
	pmsk     = pmask10(planes);

	cr1_cfg  = cr1_v[1:0];
	cr1_und  = cr1_v[2];
	cr1_8pl  = cr1_v[4];
	cr1_cont = cr1_v[5];
	cr1_ovc  = cr1_v[6];

	masked   = {rgb_m_p4[11:8], 4'h0, rgb_m_p4[7:4], 4'h0, rgb_m_p4[3:0], 4'h0};
	shifted  = shifted_p4;
	pstart   = cr1_8pl ? 10'h100 : start;

	pr        = 10'd0;
	pg        = 10'd0;
	pb        = 10'd0;
	c4_byp_en = 1'b0;
	c4_byp_rgb= 24'd0;
	c4_zr     = 1'b0;
	c4_zg     = 1'b0;
	c4_zb     = 1'b0;

	valid_wtt = (start <= 10'h200) && (!cr1_8pl || (start == 10'h100 && (mode == 3'd0 || mode == 3'd1))) &&
	            (shift <= 5'd27);

	if ((wt >= 4'hE) && ((cr1_v & 7'h1B) == 7'h0A)) begin
		pr = wt[0] ? 10'h211 : 10'h210;
		pg = pr;
		pb = pr;
	end
	else if (!valid_wtt) begin
		c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1;
	end
	else begin
		ovl_comp4 = compact4(ovl_raw4_p4, ovl_mask);
		ovl_val   = cr1_8pl ? {wt, ovl_comp4} : {4'h0, ovl_comp4};

		case (mode)
		3'd0: pix_zero = bypass   ? (shifted[23:0] == 24'd0) :
		                 cr1_cont ? (((({6'd0, masked[3:0]} | {6'd0, masked[11:8]} | {6'd0, masked[7:4]}) & pmsk)) == 10'd0) :
		                            ((((({2'd0, shifted[7:0]} | {2'd0, shifted[15:8]} | {2'd0, shifted[23:16]}) & pmsk))) == 10'd0);
		3'd1: pix_zero = ((shifted[9:0] & (bypass ? 10'h0FF : pmsk)) == 10'd0);
		3'd4: pix_zero = load_up_p4 ? ({masked[23:20], masked[15:12], masked[7:4]} == 12'd0)
		                            : ({masked[19:16], masked[11:8],  masked[3:0]} == 12'd0);
		3'd5: pix_zero = load_up_p4 ? ({masked[15:12], masked[7:4]} == 8'd0)
		                            : ({masked[11:8],  masked[3:0]} == 8'd0);
		default: pix_zero = 1'b0;
		endcase

		cur0_take = (mode != 3'd2) && ((cr1_cfg == 2'd1 && ovl_val[0]) || (cr1_cfg == 2'd2 && ovl_val[1:0] == 2'b01));
		cur1_take = (mode != 3'd2) && (cr1_cfg == 2'd2 && ovl_val[1]);
		ovl_take  = (mode != 3'd2) && (cr1_cfg != 2'd3) && (ovl_val != 8'd0) &&
		            (!cr1_und || (ovl_val[3:0] != 4'd0 && ovl_val[3]) || pix_zero);

		ovl_addr  = cr1_8pl ? {2'b00, ovl_val} :
		            (cr1_ovc || pstart < 10'h010) ? (10'h200 + {6'd0, ovl_val[3:0]}) :
		                                            (pstart - 10'h010 + {6'd0, ovl_val[3:0]});

		if (mode != 3'd2 && cr1_cfg == 2'd3) begin
			c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1;
		end
		else if (cur0_take || cur1_take) begin
			pr = cur1_take ? 10'h211 : 10'h210;
			pg = pr;
			pb = pr;
		end
		else if (ovl_take) begin
			pr = ovl_addr; pg = ovl_addr; pb = ovl_addr;
			if (ovl_addr >= 10'h210) begin c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1; end
		end
		else case (mode)
		3'd0: begin
			if (bypass) begin
				c4_byp_en  = 1'b1;
				c4_byp_rgb = {shifted[7:0], shifted[15:8], shifted[23:16]};
			end
			else if (cr1_cont) begin
				pr = pstart + ({6'd0, masked[3:0]}  & pmsk);
				pg = pstart + ({6'd0, masked[11:8]} & pmsk);
				pb = pstart + ({6'd0, masked[7:4]}  & pmsk);
				c4_zr = (pr >= 10'h210); c4_zg = (pg >= 10'h210); c4_zb = (pb >= 10'h210);
			end
			else begin
				pr = pstart + ({2'd0, shifted[7:0]}   & pmsk);
				pg = pstart + ({2'd0, shifted[15:8]}  & pmsk);
				pb = pstart + ({2'd0, shifted[23:16]} & pmsk);
				c4_zr = (pr >= 10'h210); c4_zg = (pg >= 10'h210); c4_zb = (pb >= 10'h210);
			end
		end
		3'd1: begin
			if (bypass) begin
				c4_byp_en  = 1'b1;
				c4_byp_rgb = {3{shifted[7:0]}};
			end
			else begin
				idx_ps = pstart + (shifted[9:0] & pmsk);
				pr = idx_ps; pg = idx_ps; pb = idx_ps;
				if (idx_ps >= 10'h210) begin c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1; end
			end
		end
		3'd2: begin
			idx_ps = pstart + ((shifted[9:0] & pmsk) | (10'(ovl_comp4) << planes));
			pr = idx_ps; pg = idx_ps; pb = idx_ps;
			if (bypass || idx_ps >= 10'h210) begin c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1; end
		end
		3'd4: begin
			pr = pstart + {6'd0, load_up_p4 ? masked[7:4]   : masked[3:0]};
			pg = pstart + {6'd0, load_up_p4 ? masked[15:12] : masked[11:8]};
			pb = pstart + {6'd0, load_up_p4 ? masked[23:20] : masked[19:16]};
			if (bypass || cr0_mux == 2'd0) begin c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1; end
			else begin c4_zr = (pr >= 10'h210); c4_zg = (pg >= 10'h210); c4_zb = (pb >= 10'h210); end
		end
		3'd5: begin
			idx_ps = pstart + {2'd0, load_up_p4 ? masked[15:12] : masked[11:8], load_up_p4 ? masked[7:4] : masked[3:0]};
			pr = idx_ps; pg = idx_ps; pb = idx_ps;
			if (bypass || cr0_mux == 2'd0 || idx_ps >= 10'h210) begin c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1; end
		end
		default: begin
			c4_zr = 1'b1; c4_zg = 1'b1; c4_zb = 1'b1;
		end
		endcase
	end
end

always @(posedge clk_vid) begin
	lb_raddr   <= {t_y[0], t_x[10:2]};
	px1        <= t_x[1:0];
	x1         <= t_x[2:0];
	hs_p[0]    <= t_hs;
	vs_p[0]    <= t_vs;
	de_p[0]    <= !(t_hbl | t_vbl);

	px2        <= px1;
	x2         <= x1;
	hs_p[1]    <= hs_p[0];
	vs_p[1]    <= vs_p[0];
	de_p[1]    <= de_p[0];

	pix_p3     <= pix;
	x_p3       <= x2;
	hs_p[2]    <= hs_p[1];
	vs_p[2]    <= vs_p[1];
	de_p[2]    <= de_p[1];
	de_p2_d    <= de_p[2];
	if (first_vis_p3) line_seed <= (wtt_q[4:0] == 5'd4);

	hs_p[3]     <= hs_p[2];
	vs_p[3]     <= vs_p[2];
	de_p[3]     <= de_p[2];
	wtt_p4      <= wtt_q;
	wt_p4       <= pix_p3[3:0];
	rgb_m_p4    <= {b_m_c3, g_m_c3, r_m_c3};
	shifted_p4  <= shifted_c3[23:0];
	ovl_raw4_p4 <= ovl_raw4_c3;
	load_up_p4  <= load_up_c3;

	hs_p[4]    <= hs_p[3];
	vs_p[4]    <= vs_p[3];
	de_p[4]    <= de_p[3];
	byp_en_p5  <= c4_byp_en;
	byp_rgb_p5 <= c4_byp_rgb;
	zero_r_p5  <= c4_zr;
	zero_g_p5  <= c4_zg;
	zero_b_p5  <= c4_zb;
end

always @(posedge clk_vid) begin
	vga_hs <= hs_p[4];
	vga_vs <= vs_p[4];
	vga_de <= de_p[4];
	if (de_p[4] && ven_v) begin
		vga_r <= byp_en_p5 ? byp_rgb_p5[23:16] : zero_r_p5 ? 8'd0 : pal_r;
		vga_g <= byp_en_p5 ? byp_rgb_p5[15:8]  : zero_g_p5 ? 8'd0 : pal_g;
		vga_b <= byp_en_p5 ? byp_rgb_p5[7:0]   : zero_b_p5 ? 8'd0 : pal_b;
	end
	else {vga_r, vga_g, vga_b} <= 24'd0;
end

endmodule
