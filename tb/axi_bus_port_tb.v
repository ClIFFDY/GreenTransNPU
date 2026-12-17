`timescale 1ns / 1ps

module axi_bus_port_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg [11:0] awid = 0; reg [31:0] awaddr = 0; reg [3:0] awlen = 0;
    reg [2:0] awsize = 3'd2; reg [1:0] awburst = 2'b01; reg [1:0] awlock = 0;
    reg [3:0] awcache = 0; reg [2:0] awprot = 0; reg awvalid = 0;
    wire awready;
    reg [11:0] wid = 0; reg [31:0] wdata = 0; reg [3:0] wstrb = 0;
    reg wlast = 0; reg wvalid = 0; wire wready;
    wire [11:0] bid; wire [1:0] bresp; wire bvalid; reg bready = 0;
    reg [11:0] arid = 0; reg [31:0] araddr = 0; reg [3:0] arlen = 0;
    reg [2:0] arsize = 3'd2; reg [1:0] arburst = 2'b01; reg [1:0] arlock = 0;
    reg [3:0] arcache = 0; reg [2:0] arprot = 0; reg arvalid = 0;
    wire arready;
    wire [11:0] rid; wire [31:0] rdata; wire [1:0] rresp; wire rlast; wire rvalid; reg rready = 0;

    reg mb_req_valid; reg mb_we; reg [11:0] mb_addr; reg [3:0] mb_wstrb; reg [31:0] mb_wdata; reg mb_rready;
    reg mb_req_ready; reg mb_rvalid; reg [31:0] mb_rdata;
    reg sched_req_valid; reg sched_we; reg [11:0] sched_addr; reg [3:0] sched_wstrb; reg [31:0] sched_wdata; reg sched_rready;
    reg sched_req_ready; reg sched_rvalid; reg [31:0] sched_rdata;

    reg [31:0] mb_mem [0:1023];
    reg [31:0] sc_mem [0:1023];
    reg [31:0] wburst [0:15];
    reg [31:0] rburst [0:15];
    integer errors;
    integer i, b;
    integer mb_wr_hs, mb_rd_hs, sc_wr_hs, sc_rd_hs;

    axi_bus_port dut(
        .clk(clk), .rst(rst),
        .awid(awid), .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst),
        .awlock(awlock), .awcache(awcache), .awprot(awprot), .awvalid(awvalid), .awready(awready),
        .wid(wid), .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bid(bid), .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .arid(arid), .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst),
        .arlock(arlock), .arcache(arcache), .arprot(arprot), .arvalid(arvalid), .arready(arready),
        .rid(rid), .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .mb_req_ready(mb_req_ready), .mb_rvalid(mb_rvalid), .mb_rdata(mb_rdata),
        .mb_req_valid(mb_req_valid), .mb_we(mb_we), .mb_addr(mb_addr), .mb_wstrb(mb_wstrb),
        .mb_wdata(mb_wdata), .mb_rready(mb_rready),
        .sched_req_ready(sched_req_ready), .sched_rvalid(sched_rvalid), .sched_rdata(sched_rdata),
        .sched_req_valid(sched_req_valid), .sched_we(sched_we), .sched_addr(sched_addr),
        .sched_wstrb(sched_wstrb), .sched_wdata(sched_wdata), .sched_rready(sched_rready)
    );

    always @(*) begin
        mb_req_ready = (!mb_rvalid) || mb_rready;
        sched_req_ready = (!sched_rvalid) || sched_rready;
    end

    always @(posedge clk) begin
        if(rst) begin
            mb_rvalid <= 1'b0; mb_rdata <= 32'd0;
            sched_rvalid <= 1'b0; sched_rdata <= 32'd0;
            mb_wr_hs <= 0; mb_rd_hs <= 0; sc_wr_hs <= 0; sc_rd_hs <= 0;
        end
        else begin
            if(mb_rvalid && mb_rready) begin
                mb_rvalid <= 1'b0;
            end
            if(mb_req_valid && mb_req_ready) begin
                if(mb_we) begin
                    for(b = 0; b < 4; b = b + 1) begin
                        if(mb_wstrb[b]) mb_mem[mb_addr[11:2]][b*8 +: 8] <= mb_wdata[b*8 +: 8];
                    end
                    mb_wr_hs <= mb_wr_hs + 1;
                end
                else begin
                    mb_rdata <= mb_mem[mb_addr[11:2]];
                    mb_rvalid <= 1'b1;
                    mb_rd_hs <= mb_rd_hs + 1;
                end
            end
            if(sched_rvalid && sched_rready) begin
                sched_rvalid <= 1'b0;
            end
            if(sched_req_valid && sched_req_ready) begin
                if(sched_we) begin
                    for(b = 0; b < 4; b = b + 1) begin
                        if(sched_wstrb[b]) sc_mem[sched_addr[11:2]][b*8 +: 8] <= sched_wdata[b*8 +: 8];
                    end
                    sc_wr_hs <= sc_wr_hs + 1;
                end
                else begin
                    sched_rdata <= sc_mem[sched_addr[11:2]];
                    sched_rvalid <= 1'b1;
                    sc_rd_hs <= sc_rd_hs + 1;
                end
            end
        end
    end

    task axi_write_burst;
        input [11:0] id;
        input [31:0] addr;
        input [3:0] len;
        input [1:0] burst;
        integer k;
        begin
            @(negedge clk);
            awid = id; awaddr = addr; awlen = len; awsize = 3'd2; awburst = burst;
            awvalid = 1'b1;
            @(posedge clk);
            while(!awready) @(posedge clk);
            @(negedge clk);
            awvalid = 1'b0;
            for(k = 0; k <= len; k = k + 1) begin
                wid = id; wdata = wburst[k]; wstrb = 4'hF; wlast = (k == len); wvalid = 1'b1;
                @(posedge clk);
                while(!wready) @(posedge clk);
                @(negedge clk);
                wvalid = 1'b0; wlast = 1'b0;
            end
            bready = 1'b0;
            while(!bvalid) @(negedge clk);
            if(bid !== id) begin $display("FAIL bid got=%0d exp=%0d", bid, id); errors = errors + 1; end
            if(bresp !== 2'b00) begin $display("FAIL bresp=%b", bresp); errors = errors + 1; end
            bready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            bready = 1'b0;
        end
    endtask

    task axi_read_burst;
        input [11:0] id;
        input [31:0] addr;
        input [3:0] len;
        input [1:0] burst;
        integer k;
        begin
            @(negedge clk);
            arid = id; araddr = addr; arlen = len; arsize = 3'd2; arburst = burst;
            arvalid = 1'b1;
            @(posedge clk);
            while(!arready) @(posedge clk);
            @(negedge clk);
            arvalid = 1'b0;
            for(k = 0; k <= len; k = k + 1) begin
                rready = 1'b0;
                while(!rvalid) @(negedge clk);
                if(rid !== id) begin $display("FAIL rid got=%0d exp=%0d", rid, id); errors = errors + 1; end
                if(rresp !== 2'b00) begin $display("FAIL rresp=%b", rresp); errors = errors + 1; end
                if(rlast !== (k == len)) begin $display("FAIL rlast k=%0d got=%b", k, rlast); errors = errors + 1; end
                rburst[k] = rdata;
                rready = 1'b1;
                @(posedge clk);
                @(negedge clk);
                rready = 1'b0;
            end
        end
    endtask

    initial begin
        errors = 0;
        for(i = 0; i < 1024; i = i + 1) begin mb_mem[i] = 32'd0; sc_mem[i] = 32'd0; end
        repeat(3) @(negedge clk);
        rst = 1'b0;
        @(negedge clk);

        // single write / read mailbox
        wburst[0] = 32'h11223344;
        axi_write_burst(12'h123, 32'h0000_0010, 4'd0, 2'b01);
        if(mb_mem[4] !== 32'h11223344) begin $display("FAIL mb single write %08x", mb_mem[4]); errors = errors + 1; end
        if(mb_wr_hs !== 1) begin $display("FAIL mb wr hs %0d", mb_wr_hs); errors = errors + 1; end
        axi_read_burst(12'h456, 32'h0000_0010, 4'd0, 2'b01);
        if(rburst[0] !== 32'h11223344) begin $display("FAIL mb single read %08x", rburst[0]); errors = errors + 1; end

        // 4-beat INCR write burst to sched group
        wburst[0] = 32'hA0000000; wburst[1] = 32'hA0000001;
        wburst[2] = 32'hA0000002; wburst[3] = 32'hA0000003;
        axi_write_burst(12'h321, 32'h0000_1040, 4'd3, 2'b01);
        if(sc_wr_hs !== 4) begin $display("FAIL sc wr hs %0d", sc_wr_hs); errors = errors + 1; end
        for(i = 0; i < 4; i = i + 1) begin
            if(sc_mem[(16 + i)] !== (32'hA0000000 + i)) begin
                $display("FAIL sc burst mem[%0d]=%08x", i, sc_mem[16+i]); errors = errors + 1;
            end
        end
        axi_read_burst(12'h789, 32'h0000_1040, 4'd3, 2'b01);
        for(i = 0; i < 4; i = i + 1) begin
            if(rburst[i] !== (32'hA0000000 + i)) begin
                $display("FAIL sc burst read[%0d]=%08x", i, rburst[i]); errors = errors + 1;
            end
        end
        if(sc_rd_hs !== 4) begin $display("FAIL sc rd hs %0d", sc_rd_hs); errors = errors + 1; end

        // FIXED burst: 3 beats write same address
        wburst[0] = 32'h00000011; wburst[1] = 32'h00000022; wburst[2] = 32'h00000033;
        axi_write_burst(12'h0AA, 32'h0000_0080, 4'd2, 2'b00);
        if(mb_mem[32] !== 32'h00000033) begin $display("FAIL fixed burst %08x", mb_mem[32]); errors = errors + 1; end

        if(errors == 0) $display("PASS: axi_bus_port_tb");
        else $display("FAIL: axi_bus_port_tb errors=%0d", errors);
        $finish;
    end
endmodule
