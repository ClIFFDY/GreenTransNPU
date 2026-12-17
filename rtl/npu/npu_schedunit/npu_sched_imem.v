`timescale 1ns / 1ps

module npu_sched_imem(
    input clk, rst,
    // ==================== unified schedunit bus slave port ====================
    input bus_req_valid,
    input bus_req_ready,
    input bus_we,
    input [11:0] bus_addr,
    input [3:0] bus_wstrb,
    input [31:0] bus_wdata,
    // ==================== host page select ====================
    input [1:0] imem_page,
    // ==================== core fetch read port ====================
    input [9:0] pc_addr,
    output reg [63:0] inst_out
    );

    // 1024 x 64-bit instruction RAM: four 256-instruction pages.
    // Host bus is 32-bit, so inst_half selects the low/high 32-bit bank.
    (*ram_style = "distributed"*) reg [31:0] mem_lo [0:1023];
    (*ram_style = "distributed"*) reg [31:0] mem_hi [0:1023];

    reg inst_we;
    reg [9:0] inst_addr;
    reg inst_half;
    reg [31:0] inst_wdata;

    always @(*) begin
        inst_we = bus_req_valid && bus_req_ready && bus_we &&
                  (bus_addr[11] == 1'b0) && (&bus_wstrb);
        inst_addr = {imem_page, bus_addr[10:3]};
        inst_half = bus_addr[2];
        inst_wdata = bus_wdata;
    end

    always @(posedge clk) begin
        if(inst_we) begin
            if(inst_half == 1'b0) begin
                mem_lo[inst_addr] <= inst_wdata;
            end
            else begin
                mem_hi[inst_addr] <= inst_wdata;
            end
        end
    end

    always @(*) begin
        if(rst) begin
            inst_out = 64'd0;
        end
        else begin
            inst_out = {mem_hi[pc_addr], mem_lo[pc_addr]};
        end
    end
endmodule
