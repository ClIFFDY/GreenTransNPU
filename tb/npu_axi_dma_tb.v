`timescale 1ns / 1ps

module npu_axi_dma_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg bus_req_valid = 0;
    reg bus_rready = 0;
    reg bus_we = 0;
    reg [11:0] bus_addr = 0;
    reg [15:0] bus_wstrb = 0;
    reg [127:0] bus_wdata = 0;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [127:0] bus_rdata;

    wire ub_req_valid;
    wire ub_we;
    wire [18:0] ub_addr;
    wire [15:0] ub_wstrb;
    wire [127:0] ub_wdata;
    wire ub_rready;
    reg ub_req_ready;
    reg ub_rvalid;
    reg [127:0] ub_rdata;

    wire [5:0] awid, wid, bid, arid, rid;
    wire bvalid;
    wire [31:0] awaddr, araddr;
    wire [3:0] awlen, arlen;
    wire [2:0] awsize, arsize;
    wire [1:0] awburst, bresp, arburst, rresp;
    wire [1:0] awlock, arlock;
    wire [3:0] awcache, arcache;
    wire [2:0] awprot, arprot;
    wire awvalid, wlast, wvalid, bready, arvalid, rready, rlast, rvalid;
    wire [63:0] wdata, rdata;
    wire [7:0] wstrb;
    reg awready, wready, arready, rvalid_tb, rlast_tb;
    reg [63:0] rdata_tb;
    reg [1:0] bresp_tb, rresp_tb;
    wire irq;

    reg [127:0] ub_mem [0:4095];
    reg [63:0] ddr_mem [0:8191];
    reg [63:0] ddr_mem2 [0:8191];

    integer errors;
    integer i, k;
    reg [31:0] rd32;

    // AXI3 slave mock
    localparam RS_IDLE = 0, RS_DATA = 1;
    localparam WS_IDLE = 0, WS_DATA = 1, WS_RESP = 2;
    reg [1:0] rs, ws;
    reg [31:0] rbase, wbase;
    reg [3:0] rlen_s, wlen_s;
    reg [4:0] rbeat, wbeat;

    assign rvalid = (rs == RS_DATA);
    assign rdata = rdata_tb;
    assign rlast = rlast_tb;
    assign rresp = rresp_tb;
    assign bvalid = (ws == WS_RESP);
    assign bresp = bresp_tb;
    always @(*) begin
        arready = (rs == RS_IDLE);
        awready = (ws == WS_IDLE);
        wready = (ws == WS_DATA);
    end

    always @(posedge clk) begin
        if(rst) begin
            rs <= RS_IDLE; ws <= WS_IDLE;
            rdata_tb <= 64'd0; rlast_tb <= 1'b0; rresp_tb <= 2'd0;
            bresp_tb <= 2'd0;
            rbase <= 32'd0; rlen_s <= 4'd0; rbeat <= 5'd0;
            wbase <= 32'd0; wlen_s <= 4'd0; wbeat <= 5'd0;
        end
        else begin
            case(rs)
                RS_IDLE: begin
                    if(arvalid && arready) begin
                        rbase <= araddr;
                        rlen_s <= arlen;
                        rbeat <= 5'd0;
                        rdata_tb <= ddr_mem[araddr[15:3]];
                        rlast_tb <= (arlen == 4'd0);
                        rresp_tb <= 2'd0;
                        rs <= RS_DATA;
                    end
                end
                RS_DATA: begin
                    if(rvalid && rready) begin
                        if(rbeat == {1'b0, rlen_s}) begin
                            rs <= RS_IDLE;
                        end
                        else begin
                            rbeat <= rbeat + 5'd1;
                            rdata_tb <= ddr_mem[(rbase[15:3] + rbeat + 5'd1) & 16'h1FFF];
                            rlast_tb <= ((rbeat + 5'd1) == {1'b0, rlen_s});
                        end
                    end
                end
                default: rs <= RS_IDLE;
            endcase
            case(ws)
                WS_IDLE: begin
                    if(awvalid && awready) begin
                        wbase <= awaddr;
                        wlen_s <= awlen;
                        wbeat <= 5'd0;
                        ws <= WS_DATA;
                    end
                end
                WS_DATA: begin
                    if(wvalid && wready) begin
                        ddr_mem[(wbase[15:3] + wbeat) & 16'h1FFF] <= wdata;
                        if(wlast) begin
                            ws <= WS_RESP;
                            bresp_tb <= 2'd0;
                        end
                        else begin
                            wbeat <= wbeat + 5'd1;
                        end
                    end
                end
                WS_RESP: begin
                    if(bvalid && bready) begin
                        ws <= WS_IDLE;
                    end
                end
                default: ws <= WS_IDLE;
            endcase
        end
    end

    // UB slave mock
    integer ubb;
    always @(posedge clk) begin
        if(rst) begin
            ub_rvalid <= 1'b0;
            ub_rdata <= 128'd0;
        end
        else begin
            if(ub_rvalid && ub_rready) begin
                ub_rvalid <= 1'b0;
            end
            if(ub_req_valid && ub_req_ready) begin
                if(ub_we) begin
                    for(ubb = 0; ubb < 16; ubb = ubb + 1) begin
                        if(ub_wstrb[ubb]) ub_mem[ub_addr[18:4]][ubb*8 +: 8] <= ub_wdata[ubb*8 +: 8];
                    end
                end
                else begin
                    ub_rdata <= ub_mem[ub_addr[18:4]];
                    ub_rvalid <= 1'b1;
                end
            end
        end
    end
    always @(*) begin
        ub_req_ready = !ub_rvalid;
    end

    npu_axi_dma dut(
        .clk(clk), .rst(rst),
        .bus_req_valid(bus_req_valid), .bus_rready(bus_rready), .bus_we(bus_we),
        .bus_addr(bus_addr), .bus_wstrb(bus_wstrb), .bus_wdata(bus_wdata),
        .bus_req_ready(bus_req_ready), .bus_rvalid(bus_rvalid), .bus_rdata(bus_rdata),
        .ub_req_valid(ub_req_valid), .ub_we(ub_we), .ub_addr(ub_addr), .ub_wstrb(ub_wstrb),
        .ub_wdata(ub_wdata), .ub_rready(ub_rready), .ub_req_ready(ub_req_ready),
        .ub_rvalid(ub_rvalid), .ub_rdata(ub_rdata),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst),
        .awlock(awlock), .awcache(awcache), .awprot(awprot), .awvalid(awvalid), .awready(awready),
        .wid(wid), .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .arlock(arlock), .arcache(arcache), .arprot(arprot), .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .irq(irq)
    );

    task csr_write;
        input [11:0] addr;
        input [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1; bus_we = 1'b1; bus_addr = addr;
            bus_wstrb = 16'b0000000000001111; bus_wdata = {96'd0, data};
            bus_rready = 1'b1;
            @(posedge clk);
            while(!bus_req_ready) @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'b0; bus_we = 1'b0; bus_wstrb = 16'd0;
        end
    endtask

    task csr_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1; bus_we = 1'b0; bus_addr = addr;
            bus_wstrb = 16'd0; bus_wdata = 128'd0; bus_rready = 1'b0;
            @(posedge clk);
            while(!bus_req_ready) @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'b0; bus_rready = 1'b1;
            @(posedge clk);
            while(!bus_rvalid) @(posedge clk);
            data = bus_rdata[31:0];
            @(negedge clk);
            bus_rready = 1'b0;
        end
    endtask

    task wait_done;
        integer to;
        begin
            to = 0;
            rd32 = 0;
            while(((rd32 & 2) == 0) && (to < 200)) begin
                csr_read(12'd4, rd32);
                to = to + 1;
            end
            if((rd32 & 2) == 0) begin
                $display("FAIL timeout status=%08x", rd32); errors = errors + 1;
            end
            if(rd32 & 4) begin
                $display("FAIL error status=%08x", rd32); errors = errors + 1;
            end
        end
    endtask

    task start_transfer;
        input [31:0] src;
        input [31:0] dst;
        input [31:0] len;
        input [31:0] mode;
        begin
            csr_write(12'd8, src);
            csr_write(12'd12, dst);
            csr_write(12'd16, len);
            csr_write(12'd20, mode);
            csr_write(12'd0, 32'd1);
            wait_done();
            csr_write(12'd0, 32'd2);
        end
    endtask

    initial begin
        errors = 0;
        rd32 = 0;
        for(i = 0; i < 4096; i = i + 1) ub_mem[i] = 128'd0;
        for(i = 0; i < 8192; i = i + 1) ddr_mem[i] = 64'd0;
        repeat(3) @(negedge clk);
        rst = 1'b0;
        @(negedge clk);

        // Test 1: DDR -> UB, 256 bytes = 16 UB words, 32 AXI beats -> 2 bursts
        for(i = 0; i < 32; i = i + 1) begin
            ddr_mem[16 + i] = 64'h1111000000000000 + i;
        end
        start_transfer(32'h00000080, 32'h00000100, 32'd256, 32'd0);
        for(i = 0; i < 16; i = i + 1) begin
            if(ub_mem[16 + i] !== {ddr_mem[16 + 2*i + 1], ddr_mem[16 + 2*i]}) begin
                $display("FAIL D2U word %0d got=%032x exp=%032x", i, ub_mem[16+i],
                         {ddr_mem[16 + 2*i + 1], ddr_mem[16 + 2*i]});
                errors = errors + 1;
            end
        end

        // Test 2: UB -> DDR, 256 bytes from UB 0x0200 to DDR 0x2000
        for(i = 0; i < 16; i = i + 1) begin
            ub_mem[32 + i] = {64'hAAAA000000000000 + i, 64'h5555000000000000 + i};
        end
        start_transfer(32'h00000200, 32'h00002000, 32'd256, 32'd1);
        for(i = 0; i < 16; i = i + 1) begin
            if(ddr_mem[1024 + 2*i] !== {64'h5555000000000000 + i}) begin
                $display("FAIL U2D low %0d got=%016x", i, ddr_mem[1024 + 2*i]); errors = errors + 1;
            end
            if(ddr_mem[1024 + 2*i + 1] !== {64'hAAAA000000000000 + i}) begin
                $display("FAIL U2D high %0d got=%016x", i, ddr_mem[1024 + 2*i + 1]); errors = errors + 1;
            end
        end

        // Test 3: DDR -> UB crossing 4KB boundary at 0x0FE0, 128 bytes
        for(i = 0; i < 32; i = i + 1) begin
            ddr_mem[(32'hFE0 >> 3) + i] = 64'h2222000000000000 + i;
        end
        if(((32'hFE0 >> 3) + 31) < 8192) begin end
        start_transfer(32'h00000FE0, 32'h00000400, 32'd128, 32'd0);
        for(i = 0; i < 8; i = i + 1) begin
            if(ub_mem[32'h40 + i] !== {ddr_mem[(32'hFE0 >> 3) + 2*i + 1], ddr_mem[(32'hFE0 >> 3) + 2*i]}) begin
                $display("FAIL D2U boundary word %0d", i); errors = errors + 1;
            end
        end

        if(errors == 0) $display("PASS: npu_axi_dma_tb");
        else $display("FAIL: npu_axi_dma_tb errors=%0d", errors);
        $finish;
    end
endmodule
