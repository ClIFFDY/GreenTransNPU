`timescale 1ns / 1ps

module soc_vtop(
    input clk,
    input resetn,
    output reg exit_req,
    output reg [31:0] exit_code,
    input [31:0] trace_start,
    input [31:0] trace_end,
    input trace_events
    );

    wire npu_rst = ~resetn;
    reg [31:0] ram [0:262143];

    reg [31:0] cycles = 0;
    reg [31:0] npu_run_cycles = 0;
    reg [31:0] npu_starts = 0;
    reg [31:0] npu_done_cnt = 0;
    reg [31:0] axi_w_cnt = 0;
    reg [31:0] axi_r_cnt = 0;
    reg prev_irq = 1'd0;

    wire        npu_irq;
    wire        mem_valid;
    wire        mem_instr;
    wire        mem_ready;
    wire [31:0] mem_addr;
    wire [31:0] mem_wdata;
    wire [ 3:0] mem_wstrb;
    reg  [31:0] mem_rdata;
    wire        trap;

    picorv32 #(
        .ENABLE_COUNTERS(1),
        .ENABLE_COUNTERS64(1),
        .ENABLE_REGS_DUALPORT(1),
        .ENABLE_FAST_MUL(1),
        .ENABLE_DIV(1),
        .ENABLE_IRQ(1)
    ) u_cpu (
        .clk(clk),
        .resetn(resetn),
        .trap(trap),
        .mem_valid(mem_valid),
        .mem_instr(mem_instr),
        .mem_ready(mem_ready),
        .mem_addr(mem_addr),
        .mem_wdata(mem_wdata),
        .mem_wstrb(mem_wstrb),
        .mem_rdata(mem_rdata),
        .pcpi_wr(1'b0),
        .pcpi_rd(32'd0),
        .pcpi_wait(1'b0),
        .pcpi_ready(1'b0),
        .irq({31'd0, npu_irq})
    );

    wire sel_ram = (mem_addr[31:20] == 12'd0);
    wire sel_npu = (mem_addr[31:16] == 16'h4000);
    wire sel_dbg = (mem_addr[31:8] == 24'h500000);

    wire npu_cpu_valid = mem_valid && sel_npu;
    wire npu_cpu_ready;
    wire [31:0] npu_cpu_rdata;

    wire [11:0] npu_awid;
    wire [31:0] npu_awaddr;
    wire [3:0] npu_awlen;
    wire [2:0] npu_awsize;
    wire [1:0] npu_awburst;
    wire [1:0] npu_awlock;
    wire [3:0] npu_awcache;
    wire [2:0] npu_awprot;
    wire npu_awvalid;
    wire npu_awready;
    wire [11:0] npu_wid;
    wire [31:0] npu_wdata;
    wire [3:0] npu_wstrb;
    wire npu_wlast;
    wire npu_wvalid;
    wire npu_wready;
    wire [11:0] npu_bid;
    wire [1:0] npu_bresp;
    wire npu_bvalid;
    wire npu_bready;
    wire [11:0] npu_arid;
    wire [31:0] npu_araddr;
    wire [3:0] npu_arlen;
    wire [2:0] npu_arsize;
    wire [1:0] npu_arburst;
    wire [1:0] npu_arlock;
    wire [3:0] npu_arcache;
    wire [2:0] npu_arprot;
    wire npu_arvalid;
    wire npu_arready;
    wire [11:0] npu_rid;
    wire [31:0] npu_rdata;
    wire [1:0] npu_rresp;
    wire npu_rlast;
    wire npu_rvalid;
    wire npu_rready;

    picorv32_axi3_bridge u_bridge(
        .clk(clk),
        .resetn(resetn),
        .cpu_valid(npu_cpu_valid),
        .cpu_addr(mem_addr),
        .cpu_wdata(mem_wdata),
        .cpu_wstrb(mem_wstrb),
        .cpu_ready(npu_cpu_ready),
        .cpu_rdata(npu_cpu_rdata),
        .awid(npu_awid),
        .awaddr(npu_awaddr),
        .awlen(npu_awlen),
        .awsize(npu_awsize),
        .awburst(npu_awburst),
        .awlock(npu_awlock),
        .awcache(npu_awcache),
        .awprot(npu_awprot),
        .awvalid(npu_awvalid),
        .awready(npu_awready),
        .wid(npu_wid),
        .wdata(npu_wdata),
        .wstrb(npu_wstrb),
        .wlast(npu_wlast),
        .wvalid(npu_wvalid),
        .wready(npu_wready),
        .bid(npu_bid),
        .bresp(npu_bresp),
        .bvalid(npu_bvalid),
        .bready(npu_bready),
        .arid(npu_arid),
        .araddr(npu_araddr),
        .arlen(npu_arlen),
        .arsize(npu_arsize),
        .arburst(npu_arburst),
        .arlock(npu_arlock),
        .arcache(npu_arcache),
        .arprot(npu_arprot),
        .arvalid(npu_arvalid),
        .arready(npu_arready),
        .rid(npu_rid),
        .rdata(npu_rdata),
        .rresp(npu_rresp),
        .rlast(npu_rlast),
        .rvalid(npu_rvalid),
        .rready(npu_rready)
    );

    // ==================== AXI3 HP slave model (64-bit, backed by ram) ====================
    wire [5:0] hp_awid;
    wire [31:0] hp_awaddr;
    wire [3:0] hp_awlen;
    wire [2:0] hp_awsize;
    wire [1:0] hp_awburst;
    wire [1:0] hp_awlock;
    wire [3:0] hp_awcache;
    wire [2:0] hp_awprot;
    wire hp_awvalid;
    reg hp_awready;
    wire [5:0] hp_wid;
    wire [63:0] hp_wdata;
    wire [7:0] hp_wstrb;
    wire hp_wlast;
    wire hp_wvalid;
    reg hp_wready;
    reg [5:0] hp_bid;
    reg [1:0] hp_bresp;
    reg hp_bvalid;
    wire hp_bready;
    wire [5:0] hp_arid;
    wire [31:0] hp_araddr;
    wire [3:0] hp_arlen;
    wire [2:0] hp_arsize;
    wire [1:0] hp_arburst;
    wire [1:0] hp_arlock;
    wire [3:0] hp_arcache;
    wire [2:0] hp_arprot;
    wire hp_arvalid;
    reg hp_arready;
    reg [5:0] hp_rid;
    reg [63:0] hp_rdata;
    reg [63:0] hp_rdata_r;
    reg [1:0] hp_rresp;
    reg hp_rlast;
    reg hp_rvalid;
    wire hp_rready;

    reg [1:0] hp_rstate;
    reg [31:0] hp_raddr;
    reg [5:0] hp_rid_r;
    reg [3:0] hp_rlen;
    reg [4:0] hp_rbeat;

    reg [1:0] hp_wstate;
    reg [31:0] hp_waddr;
    reg [3:0] hp_wlen;
    reg [4:0] hp_wbeat;
    reg [5:0] hp_wid_r;
    reg hp_wr_pulse;
    reg [31:0] hp_wr_addr_c;
    reg [63:0] hp_wr_data_c;
    reg [7:0] hp_wr_strb_c;
    reg [17:0] hp_rd_widx;
    reg [17:0] hp_wr_widx;

    always @(*) begin
        hp_arready = (hp_rstate == 2'd0);
        hp_rid = hp_rid_r;
        hp_rdata = hp_rdata_r;
        hp_rresp = 2'd0;
        hp_rlast = (hp_rbeat == {1'b0, hp_rlen});
        hp_rvalid = (hp_rstate == 2'd1);
        hp_awready = (hp_wstate == 2'd0);
        hp_wready = (hp_wstate == 2'd1);
        hp_bid = hp_wid_r;
        hp_bresp = 2'd0;
        hp_bvalid = (hp_wstate == 2'd3);
    end

    // HP AXI3 slave state machines
    always @(posedge clk) begin
        if(!resetn) begin
            hp_rstate <= 2'd0;
            hp_raddr <= 32'd0;
            hp_rid_r <= 6'd0;
            hp_rlen <= 4'd0;
            hp_rbeat <= 5'd0;
            hp_rdata_r <= 64'd0;
            hp_wstate <= 2'd0;
            hp_waddr <= 32'd0;
            hp_wlen <= 4'd0;
            hp_wbeat <= 5'd0;
            hp_wid_r <= 6'd0;
            hp_wr_pulse <= 1'b0;
            hp_wr_addr_c <= 32'd0;
            hp_wr_data_c <= 64'd0;
            hp_wr_strb_c <= 8'd0;
        end
        else begin
            hp_wr_pulse <= 1'b0;
            case(hp_rstate)
                2'd0: begin
                    if(hp_arvalid && hp_arready) begin
                        hp_raddr <= hp_araddr;
                        hp_rid_r <= hp_arid;
                        hp_rlen <= hp_arlen;
                        hp_rbeat <= 5'd0;
                        hp_rd_widx = hp_araddr[19:2];
                        hp_rdata_r <= {ram[hp_rd_widx + 18'd1], ram[hp_rd_widx]};
                        hp_rstate <= 2'd1;
                    end
                end
                2'd1: begin
                    if(hp_rvalid && hp_rready) begin
                        if(hp_rbeat == {1'b0, hp_rlen}) begin
                            hp_rstate <= 2'd0;
                        end
                        else begin
                            hp_rbeat <= hp_rbeat + 5'd1;
                            hp_raddr <= hp_raddr + 32'd8;
                            hp_rd_widx = hp_raddr[19:2] + 18'd2;
                            hp_rdata_r <= {ram[hp_rd_widx + 18'd1], ram[hp_rd_widx]};
                        end
                    end
                end
                default: hp_rstate <= 2'd0;
            endcase
            case(hp_wstate)
                2'd0: begin
                    if(hp_awvalid && hp_awready) begin
                        hp_waddr <= hp_awaddr;
                        hp_wlen <= hp_awlen;
                        hp_wbeat <= 5'd0;
                        hp_wid_r <= hp_awid;
                        hp_wstate <= 2'd1;
                    end
                end
                2'd1: begin
                    if(hp_wvalid && hp_wready) begin
                        hp_wr_pulse <= 1'b1;
                        hp_wr_addr_c <= hp_waddr;
                        hp_wr_data_c <= hp_wdata;
                        hp_wr_strb_c <= hp_wstrb;
                        hp_waddr <= hp_waddr + 32'd8;
                        if(hp_wbeat == {1'b0, hp_wlen}) begin
                            hp_wstate <= 2'd2;
                        end
                        else begin
                            hp_wbeat <= hp_wbeat + 5'd1;
                        end
                    end
                end
                2'd2: begin
                    hp_wstate <= 2'd3;
                end
                2'd3: begin
                    if(hp_bvalid && hp_bready) begin
                        hp_wstate <= 2'd0;
                    end
                end
                default: hp_wstate <= 2'd0;
            endcase
        end
    end

    npu_top u_npu (
        .clk(clk),
        .rst(npu_rst),
        .awid(npu_awid),
        .awaddr(npu_awaddr),
        .awlen(npu_awlen),
        .awsize(npu_awsize),
        .awburst(npu_awburst),
        .awlock(npu_awlock),
        .awcache(npu_awcache),
        .awprot(npu_awprot),
        .awvalid(npu_awvalid),
        .awready(npu_awready),
        .wid(npu_wid),
        .wdata(npu_wdata),
        .wstrb(npu_wstrb),
        .wlast(npu_wlast),
        .wvalid(npu_wvalid),
        .wready(npu_wready),
        .bid(npu_bid),
        .bresp(npu_bresp),
        .bvalid(npu_bvalid),
        .bready(npu_bready),
        .arid(npu_arid),
        .araddr(npu_araddr),
        .arlen(npu_arlen),
        .arsize(npu_arsize),
        .arburst(npu_arburst),
        .arlock(npu_arlock),
        .arcache(npu_arcache),
        .arprot(npu_arprot),
        .arvalid(npu_arvalid),
        .arready(npu_arready),
        .rid(npu_rid),
        .rdata(npu_rdata),
        .rresp(npu_rresp),
        .rlast(npu_rlast),
        .rvalid(npu_rvalid),
        .rready(npu_rready),
        .hp_awid(hp_awid),
        .hp_awaddr(hp_awaddr),
        .hp_awlen(hp_awlen),
        .hp_awsize(hp_awsize),
        .hp_awburst(hp_awburst),
        .hp_awlock(hp_awlock),
        .hp_awcache(hp_awcache),
        .hp_awprot(hp_awprot),
        .hp_awvalid(hp_awvalid),
        .hp_awready(hp_awready),
        .hp_wid(hp_wid),
        .hp_wdata(hp_wdata),
        .hp_wstrb(hp_wstrb),
        .hp_wlast(hp_wlast),
        .hp_wvalid(hp_wvalid),
        .hp_wready(hp_wready),
        .hp_bid(hp_bid),
        .hp_bresp(hp_bresp),
        .hp_bvalid(hp_bvalid),
        .hp_bready(hp_bready),
        .hp_arid(hp_arid),
        .hp_araddr(hp_araddr),
        .hp_arlen(hp_arlen),
        .hp_arsize(hp_arsize),
        .hp_arburst(hp_arburst),
        .hp_arlock(hp_arlock),
        .hp_arcache(hp_arcache),
        .hp_arprot(hp_arprot),
        .hp_arvalid(hp_arvalid),
        .hp_arready(hp_arready),
        .hp_rid(hp_rid),
        .hp_rdata(hp_rdata),
        .hp_rresp(hp_rresp),
        .hp_rlast(hp_rlast),
        .hp_rvalid(hp_rvalid),
        .hp_rready(hp_rready),
        .irq(npu_irq)
    );

    wire npu_ready_sel = sel_npu && npu_cpu_ready;
    assign mem_ready = mem_valid && (sel_ram || sel_dbg || npu_ready_sel);

    always @(*) begin
        if (sel_ram) begin
            mem_rdata = ram[mem_addr[19:2]];
        end
        else if (sel_dbg) begin
            case (mem_addr[7:2])
                6'd2: mem_rdata = cycles;
                6'd3: mem_rdata = npu_run_cycles;
                6'd4: mem_rdata = npu_starts;
                6'd5: mem_rdata = axi_w_cnt;
                6'd6: mem_rdata = axi_r_cnt;
                6'd7: mem_rdata = npu_done_cnt;
                default: mem_rdata = 32'd0;
            endcase
        end
        else if (sel_npu) begin
            mem_rdata = npu_cpu_rdata;
        end
        else begin
            mem_rdata = 32'd0;
        end
    end

    always @(posedge clk) begin
        if (resetn) begin
            if (mem_valid && sel_ram && (mem_wstrb != 4'd0)) begin
                if (mem_wstrb[0]) ram[mem_addr[19:2]][7:0]   <= mem_wdata[7:0];
                if (mem_wstrb[1]) ram[mem_addr[19:2]][15:8]  <= mem_wdata[15:8];
                if (mem_wstrb[2]) ram[mem_addr[19:2]][23:16] <= mem_wdata[23:16];
                if (mem_wstrb[3]) ram[mem_addr[19:2]][31:24] <= mem_wdata[31:24];
            end
            if (hp_wr_pulse) begin
                hp_wr_widx = hp_wr_addr_c[19:2];
                if (hp_wr_strb_c[0]) ram[hp_wr_widx][7:0]   <= hp_wr_data_c[7:0];
                if (hp_wr_strb_c[1]) ram[hp_wr_widx][15:8]  <= hp_wr_data_c[15:8];
                if (hp_wr_strb_c[2]) ram[hp_wr_widx][23:16] <= hp_wr_data_c[23:16];
                if (hp_wr_strb_c[3]) ram[hp_wr_widx][31:24] <= hp_wr_data_c[31:24];
                if (hp_wr_strb_c[4]) ram[hp_wr_widx + 18'd1][7:0]   <= hp_wr_data_c[39:32];
                if (hp_wr_strb_c[5]) ram[hp_wr_widx + 18'd1][15:8]  <= hp_wr_data_c[47:40];
                if (hp_wr_strb_c[6]) ram[hp_wr_widx + 18'd1][23:16] <= hp_wr_data_c[55:48];
                if (hp_wr_strb_c[7]) ram[hp_wr_widx + 18'd1][31:24] <= hp_wr_data_c[63:56];
            end
            if (mem_valid && sel_dbg && (mem_wstrb != 4'd0)) begin
                if (mem_addr == 32'h50000000) begin
                    exit_req <= 1'd1;
                    exit_code <= mem_wdata;
                    $display("EXIT code=%0d cycles=%0d npu_run=%0d starts=%0d done=%0d axi_w=%0d axi_r=%0d",
                             $signed(mem_wdata), cycles, npu_run_cycles, npu_starts,
                             npu_done_cnt, axi_w_cnt, axi_r_cnt);
                end
                else if (mem_addr == 32'h50000004) begin
                    $display("LOG %0d 0x%08x", $signed(mem_wdata), mem_wdata);
                end
                else if (mem_addr == 32'h50000030) begin
                    $write("%c", mem_wdata[7:0]);
                end
            end
        end
    end

    always @(posedge clk) begin
        if (!resetn) begin
            cycles         <= 32'd0;
            npu_run_cycles <= 32'd0;
            npu_starts     <= 32'd0;
            npu_done_cnt   <= 32'd0;
            axi_w_cnt      <= 32'd0;
            axi_r_cnt      <= 32'd0;
            exit_req       <= 1'd0;
            prev_irq       <= 1'd0;
            exit_code      <= 32'd0;
        end
        else begin
            cycles <= cycles + 32'd1;
            if (!u_npu.u_mac.u_ctrl.arr_rst) npu_run_cycles <= npu_run_cycles + 32'd1;
            if (u_npu.u_mac.u_ctrl.start_req) npu_starts <= npu_starts + 32'd1;
            if (u_npu.u_mac.u_ctrl.irq && !prev_irq) npu_done_cnt <= npu_done_cnt + 32'd1;
            prev_irq <= u_npu.u_mac.u_ctrl.irq;
            if (npu_awvalid && npu_awready) axi_w_cnt <= axi_w_cnt + 32'd1;
            if (npu_arvalid && npu_arready) axi_r_cnt <= axi_r_cnt + 32'd1;
        end
    end

    initial begin
        $readmemh("firmware.hex", ram);
    end

    reg tr_prev_mac_irq = 1'd0;
    reg tr_prev_vec_irq = 1'd0;
    always @(posedge clk) begin
        if(!resetn) begin
            tr_prev_mac_irq <= 1'd0;
            tr_prev_vec_irq <= 1'd0;
        end
        else begin
            if(trace_events) begin
                if(u_npu.u_sched.start_wr) begin
                    $display("EVT SCHED_START %0d", cycles);
                end
                if(u_npu.u_mac.u_ctrl.start_req) begin
                    $display("EVT MAC_START %0d", cycles);
                end
                if(u_npu.u_mac.u_ctrl.irq && !tr_prev_mac_irq) begin
                    $display("EVT MAC_IRQ %0d", cycles);
                end
                if(u_npu.u_vec.ctrl_calc_start) begin
                    $display("EVT VEC_CALC %0d op=%0d", cycles, u_npu.u_vec.ctrl_op);
                end
                if(u_npu.u_vec.irq && !tr_prev_vec_irq) begin
                    $display("EVT VEC_IRQ %0d", cycles);
                end
            end
            tr_prev_mac_irq <= u_npu.u_mac.u_ctrl.irq;
            tr_prev_vec_irq <= u_npu.u_vec.irq;
            if((trace_start != 32'd0) && (cycles >= trace_start) && (cycles < trace_end)) begin
                $display("TR %0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d,%0d",
                    cycles,
                    u_npu.u_sched.pc,
                    u_npu.u_sched.running,
                    u_npu.u_sched.dec_op,
                    u_npu.u_sched.dec_is_dma,
                    u_npu.u_sched.dec_is_wait,
                    u_npu.u_sched.wait_hit,
                    u_npu.u_sched.dma_busy,
                    u_npu.u_sched.dma_fire,
                    u_npu.u_sched.uop_op,
                    u_npu.u_sched.u_dma.state,
                    u_npu.fab_req_valid,
                    u_npu.fab_req_ready,
                    u_npu.fab_we,
                    u_npu.fab_addr,
                    u_npu.ub_req_valid,
                    u_npu.ub_req_ready,
                    u_npu.ub_we,
                    u_npu.ub_addr,
                    u_npu.u_mac.u_ctrl.state,
                    u_npu.u_mac.u_ctrl.arr_rst,
                    u_npu.u_mac.u_ctrl.issue_cnt,
                    u_npu.u_mac.u_ctrl.k_chunks,
                    u_npu.u_mac.u_ctrl.last_block,
                    u_npu.u_mac.u_array.cnt,
                    u_npu.u_mac.u_array.chunk,
                    u_npu.u_mac.u_array.issue_en,
                    u_npu.u_mac.u_array.v1,
                    u_npu.u_mac.u_array.block_done,
                    u_npu.u_mac.u_post.state,
                    u_npu.u_mac.u_post.sb,
                    u_npu.u_mac.u_post.que_vld,
                    u_npu.u_mac.u_post.pull_done,
                    u_npu.u_mac.u_post.out_valid,
                    u_npu.u_mac.u_ctrl.irq,
                    u_npu.u_vec.ctrl_state,
                    u_npu.u_vec.ctrl_op,
                    u_npu.u_vec.u_ln.phase,
                    u_npu.u_vec.u_ln.cnt,
                    u_npu.u_vec.u_softmax.state,
                    u_npu.u_vec.irq,
                    u_npu.u_axi_dma.state,
                    u_npu.hp_arvalid,
                    u_npu.hp_awvalid,
                    u_npu.hp_wvalid,
                    u_npu.hp_rvalid,
                    (npu_cpu_valid || npu_awvalid || npu_arvalid || npu_wvalid),
                    u_npu.u_vec.u_ctrl.state,
                    u_npu.u_sched.cur_task,
                    u_npu.u_sched.u_task.task_ready,
                    u_npu.u_sched.u_task.task_free,
                    u_npu.u_sched.u_task.task_running,
                    u_npu.u_sched.u_task.task_waiting,
                    u_npu.u_sched.task_switch_en,
                    u_npu.u_sched.switch_target);
            end
        end
    end
endmodule
