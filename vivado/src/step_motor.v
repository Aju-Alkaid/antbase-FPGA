`timescale 1ns / 1ps
// Rising PUL edges count steps. After start, give DIR at least DIR_SETUP clocks.
// stop_req is synchronous and cancels the run on the next clock, including any active pulse.
module step_motor #(
    parameter integer PULSE_CYCLES = 128,
    parameter integer DIR_SETUP = 192,
    parameter integer MIN_LOW_CYCLES = 128
)(
    input wire clk, rst_n,
    input wire start_req, stop_req,
    input wire [15:0] steps_in,
    input wire [31:0] period_in,
    input wire dir_in,
    output reg dir_out, pul_out, busy_out
);
    localparam [31:0] MIN_PERIOD = PULSE_CYCLES + MIN_LOW_CYCLES;
    reg [31:0] wait_cycles, low_cycles;
    reg [15:0] steps_left;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dir_out <= 0;
            pul_out <= 0;
            busy_out <= 0;
            wait_cycles <= 0;
            low_cycles <= 0;
            steps_left <= 0;
        end else if (stop_req) begin
            pul_out <= 0;
            busy_out <= 0;
            wait_cycles <= 0;
            steps_left <= 0;
        end else if (!busy_out) begin
            if (start_req && steps_in != 0 && period_in != 0) begin
                steps_left <= steps_in;
                dir_out <= dir_in;
                busy_out <= 1;
                wait_cycles <= DIR_SETUP;
                low_cycles <= (period_in < MIN_PERIOD ? MIN_PERIOD : period_in) - PULSE_CYCLES;
            end
        end else if (wait_cycles > 1) begin
            wait_cycles <= wait_cycles - 1'b1;
        end else if (!pul_out) begin
            pul_out <= 1;
            wait_cycles <= PULSE_CYCLES;
            steps_left <= steps_left - 1'b1;
        end else begin
            pul_out <= 0;
            if (steps_left == 0)
                busy_out <= 0;
            else
                wait_cycles <= low_cycles;
        end
    end
endmodule
