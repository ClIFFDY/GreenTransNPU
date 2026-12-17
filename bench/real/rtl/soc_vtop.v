`timescale 1ns / 1ps

module soc_vtop(
    input clk,
    input resetn,
    output reg exit_req,
    output reg [31:0] exit_code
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
        .rready(npu_rready)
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
endmodule
