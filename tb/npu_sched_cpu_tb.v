`timescale 1ns / 1ps

module npu_sched_cpu_tb;

    reg clk;
    reg rst;
    reg bus_req_valid;
    reg bus_we;
    reg [11:0] bus_addr;
    reg [3:0] bus_wstrb;
    reg [31:0] bus_wdata;
    reg bus_rready;
    wire bus_req_ready;
    wire bus_rvalid;
    wire [31:0] bus_rdata;
    reg [15:0] evt;
    reg m_req_ready;
    reg m_rvalid;
    reg [127:0] m_rdata;
    wire m_req_valid;
    wire m_we;
    wire [19:0] m_addr;
    wire [15:0] m_wstrb;
    wire [127:0] m_wdata;
    wire m_rready;

    reg [31:0] rd_val;
    reg [31:0] status;
    integer poll;
    integer errors;

    npu_schedunit_top dut(
        .clk(clk),
        .rst(rst),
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

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    function [63:0] enc_addi;
        input [2:0] rd;
        input [2:0] rs1;
        input [31:0] imm;
        begin
            enc_addi = {5'd7, rd, rs1, 3'd0, imm, 18'd0};
        end
    endfunction

    task bus_write;
        input [11:0] addr;
        input [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1;
            bus_we = 1'b1;
            bus_addr = addr;
            bus_wstrb = 4'hF;
            bus_wdata = data;
            bus_rready = 1'b1;
            while(!bus_req_ready) begin
                @(negedge clk);
            end
            @(negedge clk);
            bus_req_valid = 1'b0;
            bus_we = 1'b0;
        end
    endtask

    task bus_read;
        input [11:0] addr;
        output [31:0] data;
        begin
            @(negedge clk);
            bus_req_valid = 1'b1;
            bus_we = 1'b0;
            bus_addr = addr;
            bus_wstrb = 4'd0;
            bus_rready = 1'b0;
            while(!bus_req_ready) begin
                @(negedge clk);
            end
            @(negedge clk);
            bus_req_valid = 1'b0;
            bus_rready = 1'b1;
            data = bus_rdata;
            @(negedge clk);
            bus_rready = 1'b0;
        end
    endtask

    task inst_write64;
        input [7:0] idx;
        input [63:0] instr;
        begin
            bus_write({1'b0, idx, 3'b000}, instr[31:0]);
            bus_write({1'b0, idx, 3'b100}, instr[63:32]);
        end
    endtask

    initial begin
        rst = 1'b1;
        bus_req_valid = 1'b0;
        bus_we = 1'b0;
        bus_addr = 12'd0;
        bus_wstrb = 4'd0;
        bus_wdata = 32'd0;
        bus_rready = 1'b0;
        evt = 16'd0;
        m_req_ready = 1'b0;
        m_rvalid = 1'b0;
        m_rdata = 128'd0;
        errors = 0;

        repeat(4) @(negedge clk);
        rst = 1'b0;

        // Program: R1=5, R2=R1+7=12, R3=R2-3=9, then zero word stops core.
        inst_write64(8'd0, enc_addi(3'd1, 3'd0, 32'd5));
        inst_write64(8'd1, enc_addi(3'd2, 3'd1, 32'd7));
        inst_write64(8'd2, enc_addi(3'd3, 3'd2, 32'hFFFFFFFD));
        inst_write64(8'd3, {5'd5, 59'd0});

        bus_write(12'h80C, 32'd0);
        bus_write(12'h800, 32'd1);

        status = 32'd0;
        poll = 0;
        while(((status & 32'd1) == 32'd0) && (poll < 50)) begin
            bus_read(12'h804, status);
            poll = poll + 1;
        end

        if((status & 32'd1) == 32'd0) begin
            $display("FAIL: timeout waiting for done, status=%08x", status);
            errors = errors + 1;
        end

        if(dut.u_regfile.regs[1] !== 32'd5) begin
            $display("FAIL: R1=%08x expected 00000005", dut.u_regfile.regs[1]);
            errors = errors + 1;
        end
        if(dut.u_regfile.regs[2] !== 32'd12) begin
            $display("FAIL: R2=%08x expected 0000000c", dut.u_regfile.regs[2]);
            errors = errors + 1;
        end
        if(dut.u_regfile.regs[3] !== 32'd9) begin
            $display("FAIL: R3=%08x expected 00000009", dut.u_regfile.regs[3]);
            errors = errors + 1;
        end
        if(dut.u_pc.pc !== 8'd4) begin
            $display("FAIL: PC=%02x expected 04", dut.u_pc.pc);
            errors = errors + 1;
        end
        if((status & 32'd2) !== 32'd0) begin
            $display("FAIL: busy still set, status=%08x", status);
            errors = errors + 1;
        end

        if(errors == 0) begin
            $display("PASS: npu_sched_cpu_tb R1=%0d R2=%0d R3=%0d PC=%0d",
                     dut.u_regfile.regs[1], dut.u_regfile.regs[2],
                     dut.u_regfile.regs[3], dut.u_pc.pc);
        end
        else begin
            $display("FAIL: npu_sched_cpu_tb errors=%0d", errors);
        end
        $finish;
    end
endmodule
