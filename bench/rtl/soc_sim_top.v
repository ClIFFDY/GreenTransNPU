`timescale 1ns / 1ps

// Simulation SoC: picorv32 CPU + 64KB RAM + NPU (AXI4-Lite slave) + debug/exit ports
// CPU memory map:
//   0x0000_0000 - 0x0000_FFFF : RAM (64KB, word addressed)
//   0x4000_0000 - 0x4000_1FFF : NPU AXI-Lite windows (0x0000 mailbox, 0x1000 schedunit)
//   0x5000_0000               : EXIT (write ends simulation)
//   0x5000_0004               : PRINT (write prints a value)
//   0x5000_0008               : read total cycles
//   0x5000_000C               : read NPU active cycles (arr_rst == 0)
//   0x5000_0010               : read NPU start count
//   0x5000_0014               : read AXI write transaction count
//   0x5000_0018               : read AXI read transaction count
//   0x5000_001C               : read NPU ctrl done count
module soc_sim_top;
    reg clk = 0;
    reg resetn = 0;
    always #5 clk = ~clk;

    wire npu_rst = ~resetn;

    reg [31:0] ram [0:16383];
    reg [31:0] cycles = 0;
    reg [31:0] npu_run_cycles = 0;
    reg [31:0] npu_starts = 0;
    reg [31:0] npu_done_cnt = 0;
    reg [31:0] axi_w_cnt = 0;
    reg [31:0] axi_r_cnt = 0;
    reg prev_irq = 1'd0;

    // ---------------- CPU native memory interface ----------------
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
        .ENABLE_DIV(1)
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
        .irq(32'd0)
    );

    wire sel_ram = (mem_addr[31:16] == 16'd0);
    wire sel_npu = (mem_addr[31:16] == 16'h4000);
    wire sel_dbg = (mem_addr[31:8] == 24'h500000);

    // ---------------- AXI-Lite master bridge ----------------
    localparam BR_IDLE  = 3'd0;
    localparam BR_WR    = 3'd1;
    localparam BR_WB    = 3'd2;
    localparam BR_BWAIT = 3'd3;
    localparam BR_RD    = 3'd4;
    localparam BR_RWAIT = 3'd5;
    localparam BR_RDATA = 3'd6;
    localparam BR_DONE  = 3'd7;

    reg [2:0] br_state = BR_IDLE;
    reg [12:0] br_addr = 13'd0;
    reg [31:0] br_wdata = 32'd0;
    reg [3:0] br_wstrb = 4'd0;
    reg [31:0] br_rdata = 32'd0;
    reg awvalid_r = 1'd0;
    reg wvalid_r = 1'd0;
    reg arvalid_r = 1'd0;
    reg bready_r = 1'd0;
    reg rready_r = 1'd0;
    reg aw_done = 1'd0;
    reg w_done = 1'd0;

    wire [31:0] npu_awaddr = {19'd0, br_addr};
    wire [31:0] npu_araddr = {19'd0, br_addr};
    wire        npu_awready;
    wire        npu_wready;
    wire [ 1:0] npu_bresp;
    wire        npu_bvalid;
    wire        npu_arready;
    wire [31:0] npu_rdata;
    wire [ 1:0] npu_rresp;
    wire        npu_rvalid;
    wire [31:0] npu_status_unused;
    wire [511:0] npu_creg_unused;

    npu_top u_npu (
        .clk(clk),
        .rst(npu_rst),
        .awaddr(npu_awaddr),
        .awprot(3'd0),
        .awvalid(awvalid_r),
        .awready(npu_awready),
        .wdata(br_wdata),
        .wstrb(br_wstrb),
        .wvalid(wvalid_r),
        .wready(npu_wready),
        .bresp(npu_bresp),
        .bvalid(npu_bvalid),
        .bready(bready_r),
        .araddr(npu_araddr),
        .arprot(3'd0),
        .arvalid(arvalid_r),
        .arready(npu_arready),
        .rdata(npu_rdata),
        .rresp(npu_rresp),
        .rvalid(npu_rvalid),
        .rready(rready_r)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            br_state  <= BR_IDLE;
            br_addr   <= 13'd0;
            br_wdata  <= 32'd0;
            br_wstrb  <= 4'd0;
            br_rdata  <= 32'd0;
            awvalid_r <= 1'd0;
            wvalid_r  <= 1'd0;
            arvalid_r <= 1'd0;
            bready_r  <= 1'd0;
            rready_r  <= 1'd0;
            aw_done   <= 1'd0;
            w_done    <= 1'd0;
        end
        else if (br_state == BR_IDLE) begin
            if (mem_valid && sel_npu) begin
                br_addr  <= mem_addr[12:0];
                br_wdata <= mem_wdata;
                br_wstrb <= mem_wstrb;
                if (mem_wstrb != 4'd0) begin
                    awvalid_r <= 1'd1;
                    wvalid_r  <= 1'd1;
                    aw_done   <= 1'd0;
                    w_done    <= 1'd0;
                    br_state  <= BR_WR;
                end
                else begin
                    arvalid_r <= 1'd1;
                    br_state  <= BR_RD;
                end
            end
        end
        else if (br_state == BR_WR) begin
            if (awvalid_r && npu_awready) begin
                awvalid_r <= 1'd0;
                aw_done   <= 1'd1;
            end
            if (wvalid_r && npu_wready) begin
                wvalid_r <= 1'd0;
                w_done   <= 1'd1;
            end
            if ((aw_done || (awvalid_r && npu_awready)) &&
                (w_done  || (wvalid_r  && npu_wready))) begin
                br_state <= BR_WB;
            end
        end
        else if (br_state == BR_WB) begin
            if (npu_bvalid) begin
                bready_r <= 1'd1;
                br_state <= BR_BWAIT;
            end
        end
        else if (br_state == BR_BWAIT) begin
            bready_r <= 1'd0;
            br_state <= BR_DONE;
        end
        else if (br_state == BR_RD) begin
            if (arvalid_r && npu_arready) begin
                arvalid_r <= 1'd0;
                br_state  <= BR_RWAIT;
            end
        end
        else if (br_state == BR_RWAIT) begin
            if (npu_rvalid) begin
                br_rdata <= npu_rdata;
                rready_r <= 1'd1;
                br_state <= BR_RDATA;
            end
        end
        else if (br_state == BR_RDATA) begin
            rready_r <= 1'd0;
            br_state <= BR_DONE;
        end
        else if (br_state == BR_DONE) begin
            br_state <= BR_IDLE;
        end
    end

    // CPU ready: RAM and debug regs respond same cycle, NPU via bridge
    wire npu_done_ready = (br_state == BR_DONE) && sel_npu;
    assign mem_ready = mem_valid && (sel_ram || sel_dbg || npu_done_ready);

    always @(*) begin
        if (sel_ram) begin
            mem_rdata = ram[mem_addr[15:2]];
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
        else if (sel_npu && (br_state == BR_DONE)) begin
            mem_rdata = br_rdata;
        end
        else begin
            mem_rdata = 32'd0;
        end
    end

    // RAM writes + debug writes
    always @(posedge clk) begin
        if (resetn) begin
            if (mem_valid && sel_ram && (mem_wstrb != 4'd0)) begin
                if (mem_wstrb[0]) ram[mem_addr[15:2]][7:0]   <= mem_wdata[7:0];
                if (mem_wstrb[1]) ram[mem_addr[15:2]][15:8]  <= mem_wdata[15:8];
                if (mem_wstrb[2]) ram[mem_addr[15:2]][23:16] <= mem_wdata[23:16];
                if (mem_wstrb[3]) ram[mem_addr[15:2]][31:24] <= mem_wdata[31:24];
            end
            if (mem_valid && sel_dbg && (mem_wstrb != 4'd0)) begin
                if (mem_addr == 32'h50000000) begin
                    $display("EXIT code=%0d cycles=%0d npu_run=%0d starts=%0d done=%0d axi_w=%0d axi_r=%0d",
                             $signed(mem_wdata), cycles, npu_run_cycles, npu_starts,
                             npu_done_cnt, axi_w_cnt, axi_r_cnt);
                    $finish;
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

    // Performance counters
    always @(posedge clk) begin
        if (!resetn) begin
            cycles         <= 32'd0;
            npu_run_cycles <= 32'd0;
            npu_starts     <= 32'd0;
            npu_done_cnt   <= 32'd0;
            axi_w_cnt      <= 32'd0;
            axi_r_cnt      <= 32'd0;
            prev_irq       <= 1'd0;
        end
        else begin
            cycles <= cycles + 32'd1;
            if (!u_npu.u_mac.u_ctrl.arr_rst) npu_run_cycles <= npu_run_cycles + 32'd1;
            if (u_npu.u_mac.u_ctrl.start_req) npu_starts <= npu_starts + 32'd1;
            if (u_npu.u_mac.u_ctrl.irq && !prev_irq) npu_done_cnt <= npu_done_cnt + 32'd1;
            prev_irq <= u_npu.u_mac.u_ctrl.irq;
            if (br_state == BR_BWAIT) axi_w_cnt <= axi_w_cnt + 32'd1;
            if (br_state == BR_RDATA) axi_r_cnt <= axi_r_cnt + 32'd1;
        end
    end

    initial begin
        $readmemh("firmware.hex", ram);
        resetn = 1'b0;
        repeat (10) @(posedge clk);
        @(negedge clk);
        resetn = 1'b1;
    end

    initial begin
        #50000000;
        $display("TIMEOUT cycles=%0d npu_run=%0d starts=%0d done=%0d axi_w=%0d axi_r=%0d",
                 cycles, npu_run_cycles, npu_starts, npu_done_cnt, axi_w_cnt, axi_r_cnt);
        $finish;
    end
endmodule
