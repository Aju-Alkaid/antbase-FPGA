`timescale 1ns / 1ps
// Full on at 255, full off at 0. Intermediate codes are duty/256.
// Latch duty at period boundaries. Disabling cancels the current period.
module pwm_light #(
    parameter integer TICKS_PER_SLOT = 128
)(
    input wire clk, rst_n,
    input wire [7:0] duty,
    input wire enable,
    output reg pwm_out
);
    localparam CW = TICKS_PER_SLOT <= 1 ? 1 : $clog2(TICKS_PER_SLOT);
    reg [CW-1:0] ticks;
    reg [7:0] phase, active_duty;
    wire [7:0] level = (phase == 0 && ticks == 0) ? duty : active_duty;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ticks <= 0;
            phase <= 0;
            active_duty <= 0;
            pwm_out <= 0;
        end else if (!enable) begin
            ticks <= 0;
            phase <= 0;
            active_duty <= 0;
            pwm_out <= 0;
        end else begin
            active_duty <= level;
            pwm_out <= (level == 8'hff) || (phase < level);
            if (ticks == TICKS_PER_SLOT - 1) begin
                ticks <= 0;
                phase <= phase + 1'b1;
            end else begin
                ticks <= ticks + 1'b1;
            end
        end
    end
endmodule
