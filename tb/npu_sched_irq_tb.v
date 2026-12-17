`timescale 1ns / 1ps

module npu_sched_irq_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg bus_req_valid = 0;
    reg bus_we = 0;
    reg [11:0] bus_addr = 0;
    reg [3:0] bus_wstrb = 0;
    reg [31:0] bus_wdata = 0;
    reg bus_rready = 0;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [31:0] bus_rdata;

    reg [15:0] evt = 0;
    wire irq;

    wire m_req_valid;
    wire m_we;
    wire [19:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rready;

    npu_schedunit_top dut(
        .clk(clk), .rst(rst),
        .bus_req_valid(bus_req_valid),
        .bus_we(bus_we),
        .bus_addr(bus_addr),
        .bus_wstrb(bus_wstrb),
        .bus_wdata(bus_wdata),
        .bus_rready(bus_rready),
        .bus_req_ready(bus_req_ready),
        .bus_rvalid(bus_rvalid),
        .bus_rdata(bus_rdata),
        .evt(evt),
        .m_req_ready(1'b1),
        .m_rvalid(1'b0),
        .m_rdata(128'd0),
        .m_req_valid(m_req_valid),
        .m_we(m_we),
        .m_addr(m_addr),
        .m_wstrb(m_wstrb),
        .m_wdata(m_wdata),
        .m_rready(m_rready),
        .irq(irq)
        );

    integer errors = 0;
    reg [31:0] rd;

    task bus_write;
        input [11:0] addr;
        input [31:0] data;
        input [3:0] strb;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd1;
            bus_addr = addr;
            bus_wstrb = strb;
            bus_wdata = data;
            bus_rready = 1'd0;
            #1;
            while(!bus_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'd0;
            bus_we = 1'd0;
            bus_wstrb = 4'd0;
        end
    endtask

    task bus_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'd1;
            bus_we = 1'd0;
            bus_addr = addr;
            bus_wstrb = 4'd0;
            bus_rready = 1'd0;
            #1;
            while(!bus_req_ready) begin
                @(posedge clk);
                @(negedge clk);
                #1;
            end
            @(posedge clk);
            @(negedge clk);
            bus_req_valid = 1'd0;
            while(!bus_rvalid) @(negedge clk);
            data = bus_rdata;
            bus_rready = 1'd1;
            @(posedge clk);
            @(negedge clk);
            bus_rready = 1'd0;
        end
    endtask

    task inst_write;
        input [63:0] ins;
        begin
            bus_write(12'd0, ins[31:0], 4'b1111);
            bus_write(12'd4, ins[63:32], 4'b1111);
        end
    endtask

    task csr_write;
        input [11:0] addr;
        input [31:0] data;
        begin
            bus_write(12'd2048 + addr, data, 4'b1111);
        end
    endtask

    task csr_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            bus_read(12'd2048 + addr, data);
        end
    endtask

    task check;
        input cond;
        input [8*64-1:0] msg;
        begin
            if(!cond) begin
                $display("FAIL: %0s", msg);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        repeat(4) @(posedge clk);
        rst = 1'd0;
        repeat(2) @(posedge clk);

        // Program: END at PC0.
        inst_write({5'd5, 3'd0, 18'd0, 32'd0, 6'd0});
        csr_read(12'h028, rd);
        check(rd == 32'd0, "IRQ_STATUS reset value");
        check(irq == 1'b0, "irq reset low");

        // Run END with interrupts disabled: status latches but irq stays low.
        csr_write(12'h000, 32'd1);
        repeat(8) @(posedge clk);
        csr_read(12'h028, rd);
        check(rd[16] == 1'b1, "done latch set with IRQ_EN=0");
        check(irq == 1'b0, "irq gated by IRQ_EN");
        csr_read(12'h004, rd);
        check(rd[0] == 1'b1, "STATUS done sticky");

        // Enable scheduler-done interrupt: pending latch drives irq high.
        csr_write(12'h02C, 32'h00010000);
        @(negedge clk);
        check(irq == 1'b1, "irq asserts when enabled with pending done");
        csr_read(12'h02C, rd);
        check(rd[16] == 1'b1, "IRQ_EN readback");

        // W1C clears status and irq; done_sticky remains until CTRL clear.
        csr_write(12'h028, 32'h00010000);
        @(negedge clk);
        check(irq == 1'b0, "irq clears after W1C");
        csr_read(12'h028, rd);
        check(rd[16] == 1'b0, "done latch cleared");
        csr_read(12'h004, rd);
        check(rd[0] == 1'b1, "done_sticky independent of IRQ_STATUS");
        csr_write(12'h000, 32'd2);
        repeat(2) @(posedge clk);

        // Hardware event bit2 (AXI DMA irq) source.
        csr_write(12'h02C, 32'h00000004);
        @(negedge clk);
        evt = 16'h0004;
        @(negedge clk);
        evt = 16'h0000;
        @(negedge clk);
        check(irq == 1'b1, "evt bit2 rising sets irq");
        csr_read(12'h028, rd);
        check(rd[2] == 1'b1 && rd[16] == 1'b0, "IRQ_STATUS bit2 latched");
        csr_write(12'h028, 32'h00000004);
        @(negedge clk);
        check(irq == 1'b0, "evt irq clear after W1C");

        // Software token bit5 is not forwarded to CPU IRQ.
        csr_write(12'h02C, 32'h00000020);
        @(negedge clk);
        evt = 16'h0020;
        @(negedge clk);
        evt = 16'h0000;
        @(negedge clk);
        csr_read(12'h028, rd);
        check(rd[4:0] == 5'd0, "evt bit5 software token not latched");
        check(irq == 1'b0, "evt bit5 does not raise irq");

        if(errors == 0) begin
            $display("PASS: npu_sched_irq_tb");
        end
        else begin
            $display("FAIL: npu_sched_irq_tb errors=%0d", errors);
        end
        $finish;
    end
endmodule
