`timescale 1ns / 1ps

module npu_mac_bus_tb;
    reg clk = 0;
    reg rst = 1;
    always #5 clk = ~clk;

    reg m_req_valid = 0, m_we = 0, m_rready = 0;
    reg [17:0] m_addr = 0; reg [15:0] m_wstrb = 0; reg [127:0] m_wdata = 0;
    wire m_req_ready, m_rvalid; wire [127:0] m_rdata;

    wire mac_req_valid, mac_we, mac_rready, mac_req_ready, mac_rvalid;
    wire [11:0] mac_addr; wire [15:0] mac_wstrb; wire [127:0] mac_wdata, mac_rdata;
    wire [127:0] c_reg;
    wire mac_irq;

    npu_fabric u_fab(
        .clk(clk), .rst(rst),
        .m_req_valid(m_req_valid), .m_req_ready(m_req_ready), .m_we(m_we),
        .m_addr(m_addr), .m_wstrb(m_wstrb), .m_wdata(m_wdata),
        .m_rvalid(m_rvalid), .m_rready(m_rready), .m_rdata(m_rdata),
        .ub_req_valid(), .ub_req_ready(1'b0), .ub_we(), .ub_addr(), .ub_wstrb(),
        .ub_wdata(), .ub_rvalid(1'b0), .ub_rready(), .ub_rdata(128'd0),
        .mac_req_valid(mac_req_valid), .mac_req_ready(mac_req_ready), .mac_we(mac_we),
        .mac_addr(mac_addr), .mac_wstrb(mac_wstrb), .mac_wdata(mac_wdata),
        .mac_rvalid(mac_rvalid), .mac_rready(mac_rready), .mac_rdata(mac_rdata),
        .vec_req_valid(), .vec_req_ready(1'b0), .vec_we(), .vec_addr(), .vec_wstrb(),
        .vec_wdata(), .vec_rvalid(1'b0), .vec_rready(), .vec_rdata(128'd0),
        .mailbox_req_valid(), .mailbox_req_ready(1'b0), .mailbox_we(), .mailbox_addr(), .mailbox_wstrb(),
        .mailbox_wdata(), .mailbox_rvalid(1'b0), .mailbox_rready(), .mailbox_rdata(128'd0)
    );

    npu_mac_top u_mac(
        .clk(clk), .rst(rst),
        .bus_req_valid(mac_req_valid), .bus_req_ready(mac_req_ready),
        .bus_we(mac_we), .bus_addr(mac_addr), .bus_wstrb(mac_wstrb), .bus_wdata(mac_wdata),
        .bus_rvalid(mac_rvalid), .bus_rready(mac_rready), .bus_rdata(mac_rdata),
        .c_reg(c_reg), .irq(mac_irq)
    );

    integer errors = 0;
    integer i, j, k, sum, exp;
    reg [127:0] rd;
    reg signed [7:0] A [0:3][0:7];
    reg signed [7:0] B [0:7][0:3];

    task m_write;
        input [17:0] addr; input [31:0] data;
        begin
            @(negedge clk);
            m_addr = addr; m_we = 1'd1; m_wstrb = 16'b1111111111111111;
            m_wdata = {96'd0, data}; m_req_valid = 1'd1; m_rready = 1'd0; #1;
            while(!m_req_ready) begin @(posedge clk); @(negedge clk); #1; end
            @(posedge clk); @(negedge clk);
            m_req_valid = 1'd0; m_we = 1'd0; m_wstrb = 16'd0;
        end
    endtask

    task m_read;
        input [17:0] addr; output [31:0] data;
        begin
            @(negedge clk);
            m_addr = addr; m_we = 1'd0; m_req_valid = 1'd1; m_rready = 1'd0; #1;
            while(!m_req_ready) begin @(posedge clk); @(negedge clk); #1; end
            @(posedge clk); @(negedge clk);
            m_req_valid = 1'd0;
            while(!m_rvalid) @(negedge clk);
            data = m_rdata[31:0];
            m_rready = 1'd1; @(posedge clk); @(negedge clk); m_rready = 1'd0;
        end
    endtask

    reg [31:0] stat, cw [0:3];

    initial begin
        #1000;
        $display("WATCHDOG TIMEOUT");
        $finish;
    end

    initial begin
        repeat(2) @(posedge clk);
        @(negedge clk); rst = 1'd0;
        for(i=0;i<4;i=i+1) for(k=0;k<8;k=k+1) A[i][k] = i + 1;
        for(k=0;k<8;k=k+1) for(j=0;j<4;j=j+1) B[k][j] = j + 2;
        m_write(18'd131088, 32'd0); // POST_CFG shift 0 (0x20008)
        // A FIFO push at 0x20040, B at 0x20044
        for(k=0;k<8;k=k+1)
            m_write(18'd131136, {A[3][k], A[2][k], A[1][k], A[0][k]});
        for(k=0;k<8;k=k+1)
            m_write(18'd131140, {B[k][3], B[k][2], B[k][1], B[k][0]});
        // CTRL: k_chunks=1, last_block=1, start=1 -> 1 | (1<<1) | (1<<5) = 35
        m_write(18'd131072, 32'd35);
        stat = 0;
        stat = 0;
        while(!stat[0]) m_read(18'd131076, stat);
        for(i=0;i<4;i=i+1) begin
            m_read(18'd131840 + i*4, cw[i]); // 0x20000+0x300=0x20300=131840
        end
        for(i=0;i<4;i=i+1)
            for(j=0;j<4;j=j+1) begin
                sum = 0;
                for(k=0;k<8;k=k+1) sum = sum + A[i][k]*B[k][j];
                if(sum > 127) sum = 127; else if(sum < -128) sum = -128;
                exp = (cw[i] >> (8*j)) & 255;
                if(exp >= 128) exp = exp - 256;
                if(exp !== sum) begin
                    $display("ERROR C[%0d][%0d] got=%0d exp=%0d", i, j, exp, sum);
                    errors = errors + 1;
                end
            end
        if(errors == 0) $display("=== MAC BUS ALL PASS ===");
        else $display("=== MAC BUS FAIL: %0d ===", errors);
        $finish;
    end
endmodule
