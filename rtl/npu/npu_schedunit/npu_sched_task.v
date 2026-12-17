`timescale 1ns / 1ps

module npu_sched_task(
    input clk, rst,
    input clear_all,
    // ==================== current task / events ====================
    input [1:0] cur_task,
    input [15:0] evt_pending,
    // ==================== task state transitions ====================
    input yield_en,
    input wait_en,
    input [15:0] wait_mask,
    input end_en,
    input start_en,
    input [1:0] start_slot,
    input dispatch_en,
    input [1:0] dispatch_slot,
    // ==================== task state masks ====================
    output reg [3:0] task_ready,
    output reg [3:0] task_free,
    output reg [3:0] task_running,
    output reg [3:0] task_waiting
    );

    localparam ST_FREE = 2'd0;
    localparam ST_READY = 2'd1;
    localparam ST_RUNNING = 2'd2;
    localparam ST_WAITING = 2'd3;

    reg [1:0] state [0:3];
    reg [15:0] wait_mask_r [0:3];
    integer i;
    integer t;

    always @(*) begin
        task_ready = 4'd0;
        task_free = 4'd0;
        task_running = 4'd0;
        task_waiting = 4'd0;
        for(t = 1; t < 4; t = t + 1) begin
            task_free[t] = (state[t] == ST_FREE);
            task_running[t] = (state[t] == ST_RUNNING);
            task_waiting[t] = (state[t] == ST_WAITING);
            if(state[t] == ST_READY) begin
                task_ready[t] = 1'b1;
            end
            else if((state[t] == ST_WAITING) &&
                    ((wait_mask_r[t] & evt_pending) != 16'd0)) begin
                task_ready[t] = 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        if(rst) begin
            for(i = 0; i < 4; i = i + 1) begin
                state[i] <= ST_FREE;
                wait_mask_r[i] <= 16'd0;
            end
        end
        else if(clear_all) begin
            for(i = 0; i < 4; i = i + 1) begin
                state[i] <= ST_FREE;
                wait_mask_r[i] <= 16'd0;
            end
        end
        else begin
            if(start_en && (start_slot != 2'd0)) begin
                state[start_slot] <= ST_READY;
                wait_mask_r[start_slot] <= 16'd0;
            end
            if(dispatch_en && (dispatch_slot != 2'd0)) begin
                state[dispatch_slot] <= ST_RUNNING;
                wait_mask_r[dispatch_slot] <= 16'd0;
            end
            if(yield_en && (cur_task != 2'd0)) begin
                state[cur_task] <= ST_READY;
                wait_mask_r[cur_task] <= 16'd0;
            end
            if(wait_en && (cur_task != 2'd0)) begin
                state[cur_task] <= ST_WAITING;
                wait_mask_r[cur_task] <= wait_mask;
            end
            if(end_en && (cur_task != 2'd0)) begin
                state[cur_task] <= ST_FREE;
                wait_mask_r[cur_task] <= 16'd0;
            end
        end
    end
endmodule
