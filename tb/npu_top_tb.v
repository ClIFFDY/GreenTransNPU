`timescale 1ns / 1ps

module npu_top_tb;
    reg clk = 0;
    reg rst = 1;
    reg [31:0] awaddr = 0;
    reg [2:0] awprot = 0;
    reg awvalid = 0;
    reg [31:0] wdata = 0;
    reg [3:0] wstrb = 0;
    reg wvalid = 0;
    reg bready = 0;
    reg [31:0] araddr = 0;
    reg [2:0] arprot = 0;
    reg arvalid = 0;
    reg rready = 0;
    wire awready;
    wire wready;
    wire [1:0] bresp;
    wire bvalid;
    wire arready;
    wire [31:0] rdata;
    wire [1:0] rresp;
    wire rvalid;

    npu_top dut(
        .clk(clk), .rst(rst),
        .awaddr(awaddr), .awprot(awprot), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready),
        .araddr(araddr), .arprot(arprot), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rvalid(rvalid), .rready(rready)
        );

    always #5 clk = ~clk;

    integer errors = 0;
    reg [31:0] rd;
    integer aw_hs, w_hs, timeout;

    task axi_write;
        input [11:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(negedge clk);
            awaddr = {20'd0, addr};
            awprot = 3'd0;
            awvalid = 1'd1;
            wdata = data;
            wstrb = strb;
            wvalid = 1'd1;
            bready = 1'd0;
            aw_hs = 0;
            w_hs = 0;
            while(!(aw_hs && w_hs)) begin
                @(posedge clk);
                if(awvalid && awready) aw_hs = 1;
                if(wvalid && wready) w_hs = 1;
                @(negedge clk);
                if(aw_hs) awvalid = 1'd0;
                if(w_hs) wvalid = 1'd0;
            end
            timeout = 0;
            while(!bvalid && timeout < 50) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if(!bvalid) begin
                $display("[%0t] ERROR: write %0d BVALID timeout", $time, addr);
                errors = errors + 1;
            end
            if(bresp !== 2'b00) begin
                $display("[%0t] ERROR: write %0d bresp=%b", $time, addr, bresp);
                errors = errors + 1;
            end
            bready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            bready = 1'd0;
        end
    endtask

    task axi_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            araddr = {20'd0, addr};
            arprot = 3'd0;
            arvalid = 1'd1;
            rready = 1'd0;
            aw_hs = 0;
            while(!aw_hs) begin
                @(posedge clk);
                if(arvalid && arready) aw_hs = 1;
                @(negedge clk);
                if(aw_hs) arvalid = 1'd0;
            end
            timeout = 0;
            while(!rvalid && timeout < 50) begin
                @(negedge clk);
                timeout = timeout + 1;
            end
            if(!rvalid) begin
                $display("[%0t] ERROR: read %0d RVALID timeout", $time, addr);
                errors = errors + 1;
            end
            if(rresp !== 2'b00) begin
                $display("[%0t] ERROR: read %0d rresp=%b", $time, addr, rresp);
                errors = errors + 1;
            end
            data = rdata;
            rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            rready = 1'd0;
        end
    endtask

    initial begin
        repeat(3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // 4 lanes of word 0
        axi_write(12'h000, 32'h11223344, 4'b1111);
        axi_write(12'h004, 32'h55667788, 4'b1111);
        axi_write(12'h008, 32'h99AABBCC, 4'b1111);
        axi_write(12'h00C, 32'hDDEEFF00, 4'b1111);
        if(dut.u_mailbox.mem[0] !== 128'hDDEEFF00_99AABBCC_55667788_11223344) begin
            $display("[%0t] ERROR: word0 packing mismatch %h", $time, dut.u_mailbox.mem[0]);
            errors = errors + 1;
        end
        axi_read(12'h000, rd);
        if(rd !== 32'h11223344) begin
            $display("[%0t] ERROR: read 0x000 got %h", $time, rd);
            errors = errors + 1;
        end
        axi_read(12'h00C, rd);
        if(rd !== 32'hDDEEFF00) begin
            $display("[%0t] ERROR: read 0x00C got %h", $time, rd);
            errors = errors + 1;
        end

        // byte strobe partial write lane 1: preserve bytes 0 and 2
        axi_write(12'h004, 32'hA1B2C3D4, 4'b0101);
        axi_read(12'h004, rd);
        if(rd !== 32'h55B277D4) begin
            $display("[%0t] ERROR: byte strobe readback got %h", $time, rd);
            errors = errors + 1;
        end

        // high address word 255 lane 3 (0xFFC)
        axi_write(12'hFFC, 32'hCAFEBABE, 4'b1111);
        if(dut.u_mailbox.mem[255][127:96] !== 32'hCAFEBABE) begin
            $display("[%0t] ERROR: high word mismatch %h", $time, dut.u_mailbox.mem[255]);
            errors = errors + 1;
        end
        axi_read(12'hFFC, rd);
        if(rd !== 32'hCAFEBABE) begin
            $display("[%0t] ERROR: high read got %h", $time, rd);
            errors = errors + 1;
        end

        if(errors == 0) $display("=== NPU TOP AXI-MAILBOX ALL PASS ===");
        else $display("=== NPU TOP AXI-MAILBOX FAIL: %0d ===", errors);
        $finish;
    end
endmodule
