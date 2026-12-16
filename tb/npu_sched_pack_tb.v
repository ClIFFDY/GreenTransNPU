`timescale 1ns / 1ps

module npu_sched_pack_tb;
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

    wire m_req_valid;
    wire m_we;
    wire [17:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rready;
    reg m_req_ready = 0;
    reg m_rvalid = 0;
    reg [127:0] m_rdata = 0;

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
        .m_req_ready(m_req_ready),
        .m_rvalid(m_rvalid),
        .m_rdata(m_rdata),
        .m_req_valid(m_req_valid),
        .m_we(m_we),
        .m_addr(m_addr),
        .m_wstrb(m_wstrb),
        .m_wdata(m_wdata),
        .m_rready(m_rready)
        );

    // Simple TB slave: 1KB memory (addr[9:4]) + 1KB device regs.
    reg [127:0] mem [0:63];
    reg [31:0] dev_regs [0:255];
    reg [31:0] dev_log [0:255];
    reg [17:0] read_addr;
    reg read_pend;
    integer dev_write_count;
    integer b;

    always @(*) begin
        m_req_ready = (!rst) && (!m_rvalid) && (!read_pend);
    end

    always @(posedge clk) begin
        if(rst) begin
            read_addr <= 18'd0;
            read_pend <= 1'b0;
            m_rvalid <= 1'b0;
            m_rdata <= 128'd0;
        end
        else begin
            if(m_rvalid && m_rready) begin
                m_rvalid <= 1'b0;
            end
            if(read_pend) begin
                if(read_addr[17:10] == 8'd0) begin
                    m_rdata <= mem[read_addr[9:4]];
                end
                else begin
                    m_rdata <= {96'd0, dev_regs[read_addr[9:2]]};
                end
                m_rvalid <= 1'b1;
                read_pend <= 1'b0;
            end
            if(m_req_valid && m_req_ready) begin
                if(m_we) begin
                    if(m_addr[17:10] == 8'd0) begin
                        for(b = 0; b < 16; b = b + 1) begin
                            if(m_wstrb[b]) begin
                                mem[m_addr[9:4]][b*8 +: 8] <= m_wdata[b*8 +: 8];
                            end
                        end
                    end
                    else begin
                        dev_regs[m_addr[9:2]] <= m_wdata[31:0];
                        dev_log[dev_write_count] <= m_wdata[31:0];
                        dev_write_count <= dev_write_count + 1;
                    end
                end
                else begin
                    read_addr <= m_addr;
                    read_pend <= 1'b1;
                end
            end
        end
    end

    function [63:0] mk_m;
        input [4:0] f_op;
        input [2:0] f_mode;
        input [17:0] f_src;
        input [17:0] f_dst;
        input [12:0] f_len;
        input [6:0] f_aux;
        begin
            mk_m = {f_op, f_mode, f_src, f_dst, f_len, f_aux};
        end
    endfunction

    function [63:0] mk_i;
        input [4:0] f_op;
        input [2:0] f_mode;
        input [17:0] f_addr;
        input [31:0] f_imm;
        input [5:0] f_aux;
        begin
            mk_i = {f_op, f_mode, f_addr, f_imm, f_aux};
        end
    endfunction

    integer errors = 0;
    integer timeout;
    integer cnt_base;
    integer ok;
    integer r;
    integer k;
    integer j;
    integer q;
    reg [31:0] stat;
    reg [31:0] exp;
    reg [127:0] expw;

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
        input [7:0] addr;
        input [31:0] data;
        begin
            bus_write(12'd2048 + {4'd0, addr}, data, 4'b1111);
        end
    endtask

    task csr_read;
        input [7:0] addr;
        output [31:0] data;
        begin
            bus_read(12'd2048 + {4'd0, addr}, data);
        end
    endtask

    task wait_done;
        output integer done_ok;
        integer n;
        reg [31:0] st;
        begin
            done_ok = 0;
            n = 0;
            while(!done_ok && n < 200) begin
                csr_read(8'd4, st);
                if(st[0]) done_ok = 1;
                n = n + 1;
            end
            if(!done_ok) begin
                $display("[%0t] ERROR: wait_done timeout", $time);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        for(r = 0; r < 64; r = r + 1) mem[r] = 128'd0;
        for(r = 0; r < 256; r = r + 1) begin
            dev_regs[r] = 32'd0;
            dev_log[r] = 32'd0;
        end
        dev_write_count = 0;

        // Source rows at 0x100, stride 0x20: row r byte k = r*16 + k.
        for(r = 0; r < 4; r = r + 1) begin
            for(k = 0; k < 16; k = k + 1) begin
                mem[16 + 2*r][8*k +: 8] = r*16 + k;
            end
        end

        repeat(3) @(posedge clk);
        @(negedge clk);
        rst = 1'd0;

        // Configure PACK_STRIDE = 32 at CSR 0x808.
        csr_write(8'd8, 32'd32);
        csr_read(8'd8, stat);
        if(stat !== 32'd32) begin
            $display("[%0t] ERROR: PACK_STRIDE readback %0d", $time, stat);
            errors = errors + 1;
        end

        // Test 1: PACK4 mode 0 (fixed FIFO dst) 16 words -> device 0x400.
        cnt_base = dev_write_count;
        inst_write(mk_m(5'd6, 3'd0, 18'd256, 18'd1024, 13'd15, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        if(dev_write_count !== cnt_base + 16) begin
            $display("[%0t] ERROR: PACK4 FIFO write count %0d", $time, dev_write_count - cnt_base);
            errors = errors + 1;
        end
        for(k = 0; k < 16; k = k + 1) begin
            exp = ((48 + k) << 24) | ((32 + k) << 16) | ((16 + k) << 8) | k;
            if(dev_log[cnt_base + k] !== exp) begin
                $display("[%0t] ERROR: PACK4 FIFO word %0d got %h exp %h",
                         $time, k, dev_log[cnt_base + k], exp);
                errors = errors + 1;
            end
        end
        csr_write(8'd0, 32'd2);

        // Test 2: PACK4 mode 1 (packed 128b memory write) 64 words -> mem[24..27].
        inst_write(mk_m(5'd6, 3'd1, 18'd256, 18'd384, 13'd15, 7'd0));
        inst_write(mk_i(5'd5, 3'd0, 18'd0, 32'd0, 6'd0));
        wait_done(ok);
        for(j = 0; j < 4; j = j + 1) begin
            expw = 128'd0;
            for(q = 0; q < 4; q = q + 1) begin
                k = 4*j + q;
                exp = ((48 + k) << 24) | ((32 + k) << 16) | ((16 + k) << 8) | k;
                expw[32*q +: 32] = exp;
            end
            if(mem[24 + j] !== expw) begin
                $display("[%0t] ERROR: PACK4 MEM word %0d got %h exp %h",
                         $time, j, mem[24 + j], expw);
                errors = errors + 1;
            end
        end
        csr_write(8'd0, 32'd2);

        if(errors == 0) $display("=== SCHED PACK4 ALL PASS ===");
        else $display("=== SCHED PACK4 FAIL: %0d ===", errors);
        $finish;
    end

    initial begin
        #2000000;
        $display("WATCHDOG TIMEOUT");
        $finish;
    end
endmodule
