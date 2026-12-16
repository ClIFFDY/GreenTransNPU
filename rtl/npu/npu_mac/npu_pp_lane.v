`timescale 1ns / 1ps

module npu_pp_lane(
    input signed [31:0] x,
    input signed [31:0] b,
    input [4:0] sh,
    input relu_en,
    output reg [7:0] q_pp
    );

    reg signed [33:0] xr;
    reg signed [33:0] y;

    always @(*) begin
        xr = {{2{x[31]}}, x} + {{2{b[31]}}, b};
        if(sh != 5'd0) begin
            xr = xr + (34'sd1 <<< (sh - 5'd1));
        end
        y = xr >>> sh;
        if(relu_en && (y < 34'sd0)) begin
            y = 34'sd0;
        end
        if(y > 34'sd127) begin
            q_pp = 8'b01111111;
        end
        else if(y < -34'sd128) begin
            q_pp = 8'b10000000;
        end
        else begin
            q_pp = y[7:0];
        end
    end
endmodule
