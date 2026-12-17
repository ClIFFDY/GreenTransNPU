`timescale 1ns / 1ps

module npu_sched_pc(
    input clk, rst,
    // ==================== task context select ====================
    input [1:0] cur_task,
    // ==================== host start load ====================
    input load,
    input [9:0] load_pc,
    // ==================== normal fetch / branch update ====================
    input [9:0] next_pc,
    // ==================== task switch ====================
    input switch_en,
    input [9:0] switch_save_pc,
    // ==================== new task start in a slot ====================
    input task_start_en,
    input [1:0] task_start_slot,
    input [9:0] task_start_pc,
    output reg [9:0] pc
    );

    // One PC per task context: task 0 is the dispatcher, task 1..3 are workers.
    reg [9:0] task_pc [0:3];
    integer i;

    always @(*) begin
        if(rst) begin
            pc = 10'd0;
        end
        else begin
            pc = task_pc[cur_task];
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            for(i = 0; i < 4; i = i + 1) begin
                task_pc[i] <= 10'd0;
            end
        end
        else begin
            if(task_start_en) begin
                task_pc[task_start_slot] <= task_start_pc;
            end
            if(load) begin
                task_pc[0] <= load_pc;
            end
            else if(switch_en) begin
                task_pc[cur_task] <= switch_save_pc;
            end
            else begin
                task_pc[cur_task] <= next_pc;
            end
        end
    end
endmodule
